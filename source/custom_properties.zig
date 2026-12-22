//! Custom properties and var() substitution (CSS Variables 1 §2-3), run
//! once after the cascade.
//!
//! The cascade gives each element its own declared custom properties
//! (`Storage.custom_properties`, first declaration wins) and, for every
//! declaration whose value contains var(), the property fields it won
//! (`Storage.pending`; they hold `unset` meanwhile). This pass visits the
//! document in tree order:
//!
//! - an element's computed custom properties are its parent's (inherited,
//!   already computed) plus its own with var() substituted against them.
//!   A reference cycle, or a var() with no value and no fallback, makes the
//!   property invalid at computed-value time: the guaranteed-invalid value,
//!   so the name is treated as undefined (§2.3, §3.1);
//! - each pending declaration's value is substituted and then parsed by its
//!   property's parser; if substitution or parsing fails the declaration is
//!   invalid at computed-value time and its fields stay `unset` (§3.1).
//!
//! Registered custom properties (CSS Properties and Values API 1,
//! `Environment.registered`, `registered_properties`): the root starts from
//! their initial values; a non-inherited one takes its initial value on every
//! element that does not declare it (`inheritedMap`); a declared value of a
//! typed syntax is computed (lengths in px against the element's font size,
//! colors as rgb(), ...) or, if it does not match, is invalid at computed-value
//! time — the parent's value if the property inherits, else the initial value
//! (§2.4); var() of it reads the computed value. A font-relative value needs the
//! element's computed font size, made here from the cascaded `font` values
//! (`StyleComputer.computedFontSize`); a `font-size` that refers back to such a
//! value is a cycle and both are invalid (Chromium, measured).
//!
//! The CSS-wide keywords apply to custom properties too (CSS Cascade 5 §7.3):
//! `initial` is the initial value (the guaranteed-invalid value for an
//! unregistered property), `inherit` the parent's value, `unset` (and
//! `revert`, as no user or UA sheet declares a custom property) either by the
//! registration. Not done: `revert-layer` (it acts as `unset`).
//!
//! ::before / ::after storages are resolved against their element.
//! Parsed values are shared between elements with the same property and
//! substituted text, and across cascade runs (`Environment.substituted_blocks`).
const std = @import("std");
const Allocator = std.mem.Allocator;
const zss = @import("zss.zig");
const Environment = zss.Environment;
const NodeId = Environment.NodeId;
const Storage = zss.cascade.Database.Storage;
const Declarations = zss.Declarations;
const registered = zss.registered_properties;
const StyleComputer = zss.Layout.StyleComputer;
const tokenize = @import("syntax/tokenize.zig");
const Token = zss.syntax.Token;
const TokenLocation = std.meta.Tag(zss.syntax.SourceCode.Location);

pub const Map = std.StringHashMapUnmanaged([]const u8);

/// A map slot: the key, the value and a metadata byte (the table's metadata
/// array is counted apart; `std.hash_map` keeps no public slot type).
pub const map_slot_bytes = 2 * @sizeOf([]const u8) + 1;

/// An element that `resolveSubtrees` resolved again without a restyle of its own
/// (a descendant of an element whose computed custom properties changed, or a
/// restyled element that kept its declarations) whose var() now substitute other
/// text: what the declarations' properties change (`cascade.groupChange`). A
/// change in its ::before / ::after / ::marker values is a `layout` change of it.
pub const VarChange = struct {
    node: NodeId,
    kind: zss.cascade.ChangeKind,
    /// For a host's log: a declaration whose substitution changed (one that changes
    /// layout, if any), with its unsubstituted value.
    property: zss.property.Property,
    text: []const u8,
};

/// Where `resolveSubtrees` reports a `VarChange`.
pub const Report = struct {
    allocator: Allocator,
    list: *std.ArrayListUnmanaged(VarChange),
};

/// The computed value of the custom property `name` (without the `--`) on `node`,
/// or null when it has none (the guaranteed-invalid value). `node` may be an
/// element without cascaded values of its own. With `inherit_from_node`, the
/// value is that of a child of `node` without values of its own (a
/// pseudo-element without them).
pub fn valueOf(env: *const Environment, node: NodeId, name: []const u8, inherit_from_node: bool) ?[]const u8 {
    var through = inherit_from_node;
    var n: ?NodeId = node;
    while (n) |x| : (n = x.parent(env)) {
        if (env.cascade_db.getStorage(x)) |storage| {
            if (through) if (env.registered.get(name)) |r| if (!r.inherits) return r.initial;
            const map = storage.computed_custom orelse return null;
            return map.get(name);
        }
        through = true;
    }
    return if (env.registered.get(name)) |r| r.initial else null;
}

pub fn resolve(env: *Environment) !void {
    const root = env.root_node orelse return;
    var resolver: Resolver = .{ .env = env, .arena = env.cascade_db.custom_arena.promote(env.allocator), .scratch = .init(env.allocator) };
    defer resolver.deinit();
    try resolveSubtree(&resolver, root, null);
}

/// `resolve` after `cascade.restyle` gave the elements `roots` new cascaded
/// values (they kept the computed custom properties they had). Each of them is
/// resolved against its parent's computed custom properties; its descendants
/// inherit from it, so they are resolved again too — but only when its computed
/// custom properties are not what they were: a var() in a descendant reads
/// nothing else of it. (An ancestor in a selector with `:has()` is restyled for
/// most changes below it and seldom changes: resolving the document under it each
/// time was 12-24 ms of a relayout on nextjs.org.) A root inside a subtree that
/// was resolved again is covered by that. An element whose var() substitute other
/// text than they did goes to `report` (`VarChange`).
pub fn resolveSubtrees(env: *Environment, roots: []const NodeId, report: ?Report) !void {
    var resolver: Resolver = .{ .env = env, .arena = env.cascade_db.custom_arena.promote(env.allocator), .scratch = .init(env.allocator), .report = report };
    defer resolver.deinit();
    // Ancestors first: a root's parent is resolved before it.
    const Entry = struct { node: NodeId, depth: u32 };
    var order: std.ArrayListUnmanaged(Entry) = .empty;
    defer order.deinit(env.allocator);
    for (roots) |r| {
        if (env.getNodeProperty(.category, r) != .element) continue;
        var depth: u32 = 0;
        var ancestor = r.parent(env);
        while (ancestor) |a| : (ancestor = a.parent(env)) depth += 1;
        try order.append(env.allocator, .{ .node = r, .depth = depth });
    }
    std.mem.sort(Entry, order.items, {}, struct {
        fn lessThan(_: void, a: Entry, b: Entry) bool {
            return a.depth < b.depth;
        }
    }.lessThan);
    var resolved_again: std.AutoHashMapUnmanaged(NodeId, void) = .empty;
    defer resolved_again.deinit(env.allocator);
    outer: for (order.items) |entry| {
        const r = entry.node;
        if (resolved_again.count() != 0) {
            var ancestor = r.parent(env);
            while (ancestor) |a| : (ancestor = a.parent(env)) {
                if (resolved_again.contains(a)) continue :outer;
            }
        }
        // The map of the nearest ancestor with values of its own (`element` and
        // `resolveSubtree` make the inherited map of it: `inheritedMap` of an
        // inherited map is the same map).
        const parent_map: ?*const Map = blk: {
            var ancestor = r.parent(env);
            while (ancestor) |a| : (ancestor = a.parent(env)) {
                if (env.cascade_db.getStorage(a)) |ps| break :blk ps.computed_custom;
            }
            break :blk null;
        };
        const storage = env.cascade_db.getStorage(r) orelse {
            try resolveSubtree(&resolver, r, parent_map);
            try resolved_again.put(env.allocator, r, {});
            continue;
        };
        const before = storage.computed_custom;
        resolver.var_change = null;
        const map = try resolver.element(storage, parent_map, r.parent(env));
        try resolvePseudoElements(&resolver, r, map);
        try resolver.reportVarChange(r);
        if (mapsEqual(before, map)) {
            // The descendants hold `before` (the ones without custom properties of
            // their own): it stays the element's map.
            storage.computed_custom = before;
            continue;
        }
        // Only registered properties that do not inherit changed (an `inherits: false`
        // property in a transition): a child gets their initial values, whatever the
        // element's are (§3.1 "inherits"; `inheritedMap`), unless it declares one of them
        // `inherit` (CSS Cascade 5 §7.3.3: the parent's value; `childInheritsChanged`). A
        // child that does not passes none of the element's values on, so no value or var()
        // substitution of the subtree changes. The element keeps its new map; a restyled
        // descendant is a root of its own (not `resolved_again`). Resolved again, each
        // descendant with custom properties of its own took a new map at every frame
        // (vuetifyjs.com: 25 `--v-elevation-overlay` transitions, 19 ms of each
        // relayout, and the arena those maps filled made every fourth relayout a full
        // cascade of ~115 ms, s132).
        if (sameForDescendants(env, before, map) and !childInheritsChanged(env, r, before, map)) continue;
        var child = r.firstChild(env);
        while (child) |c| : (child = c.nextSibling(env)) try resolveSubtree(&resolver, c, map);
        try resolved_again.put(env.allocator, r, {});
    }
}

/// Whether `node`'s computed custom properties `after` (resolved again after a restyle,
/// `resolveSubtrees`) give every other element the values that `before` gave: they are
/// equal, or they differ only in registered properties that do not inherit (CSS
/// Properties and Values API 1 §3.1 "inherits") and no child declares one of those
/// `inherit` (CSS Cascade 5 §7.3.3). In no other case does `resolveSubtrees` leave the
/// node's descendants as they were. (Its ::before / ::after / ::marker are resolved
/// again in every case: what changes there is the node's `VarChange`.)
pub fn sameForOtherElements(env: *const Environment, node: NodeId, before: ?*const Map, after: ?*const Map) bool {
    if (mapsEqual(before, after)) return true;
    return sameForDescendants(env, before, after) and !childInheritsChanged(env, node, before, after);
}

/// Whether the computed custom properties `a` and `b` of an element give its children the
/// same values: they differ, if at all, only in registered properties that do not inherit.
fn sameForDescendants(env: *const Environment, a: ?*const Map, b: ?*const Map) bool {
    if (env.registered.count() == 0) return false;
    const empty: Map = .empty;
    const x: *const Map = a orelse &empty;
    const y: *const Map = b orelse &empty;
    var it = x.iterator();
    while (it.next()) |e| {
        if (inheritsNot(env, e.key_ptr.*)) continue;
        const other = y.get(e.key_ptr.*) orelse return false;
        if (!std.mem.eql(u8, e.value_ptr.*, other)) return false;
    }
    var it_b = y.iterator();
    while (it_b.next()) |e| {
        if (inheritsNot(env, e.key_ptr.*)) continue;
        if (!x.contains(e.key_ptr.*)) return false;
    }
    return true;
}

/// Whether a child of `node` declares `inherit` for a registered property that does not
/// inherit and has other values in `a` and `b` (the computed custom properties of `node`
/// before and after): the child's value is then `node`'s (`Resolver.computeOwn`). Only a
/// child can take such a value of `node`'s: one that does not declare it `inherit` has
/// the initial value or its own, and so passes nothing of `node`'s to its children.
fn childInheritsChanged(env: *const Environment, node: NodeId, a: ?*const Map, b: ?*const Map) bool {
    var child = node.firstChild(env);
    while (child) |c| : (child = c.nextSibling(env)) {
        if (env.getNodeProperty(.category, c) != .element) continue;
        const storage = env.cascade_db.getStorage(c) orelse continue;
        var it = storage.custom_properties.iterator();
        while (it.next()) |e| {
            if (!inheritsNot(env, e.key_ptr.*)) continue;
            if (!std.ascii.eqlIgnoreCase(std.mem.trim(u8, e.value_ptr.*, " \t\r\n\x0c"), "inherit")) continue;
            const before: ?[]const u8 = if (a) |m| m.get(e.key_ptr.*) else null;
            const after: ?[]const u8 = if (b) |m| m.get(e.key_ptr.*) else null;
            if (before == null or after == null) {
                if (before != null or after != null) return true;
            } else if (!std.mem.eql(u8, before.?, after.?)) return true;
        }
    }
    return false;
}

fn inheritsNot(env: *const Environment, name: []const u8) bool {
    const reg = env.registered.get(name) orelse return false;
    return !reg.inherits;
}

fn mapsEqual(a: ?*const Map, b: ?*const Map) bool {
    if (a == b) return true;
    const x = a orelse return b.?.count() == 0;
    const y = b orelse return x.count() == 0;
    if (x.count() != y.count()) return false;
    var it = x.iterator();
    while (it.next()) |e| {
        const other = y.get(e.key_ptr.*) orelse return false;
        if (!std.mem.eql(u8, e.value_ptr.*, other)) return false;
    }
    return true;
}

/// The ::before / ::after storages of `node`, against its computed custom properties.
fn resolvePseudoElements(resolver: *Resolver, node: NodeId, map: ?*const Map) !void {
    const env = resolver.env;
    resolver.in_pseudo = true;
    defer resolver.in_pseudo = false;
    inline for (.{ .before, .after, .marker }) |pseudo| {
        // Before `Environment.createPseudoNodes` the values are keyed by
        // element; after it (an element a restyle kept), they are the
        // pseudo-element node's.
        const pseudo_storage = env.cascade_db.getPseudoStorage(node, pseudo) orelse
            if (env.pseudoElementNode(node, pseudo)) |pseudo_node| env.cascade_db.getStorage(pseudo_node) else null;
        if (pseudo_storage) |ps| _ = try resolver.element(ps, map, node);
    }
}

fn resolveSubtree(resolver: *Resolver, root: NodeId, root_parent_map: ?*const Map) !void {
    const env = resolver.env;
    const Entry = struct { node: NodeId, parent_map: ?*const Map };
    var stack: std.ArrayListUnmanaged(Entry) = .empty;
    defer stack.deinit(env.allocator);
    try stack.append(env.allocator, .{ .node = root, .parent_map = root_parent_map });
    while (stack.pop()) |entry| {
        if (env.getNodeProperty(.category, entry.node) != .element) continue;
        resolver.var_change = null;
        const map = if (env.cascade_db.getStorage(entry.node)) |storage|
            try resolver.element(storage, entry.parent_map, entry.node.parent(env))
        else
            try resolver.inheritedMap(entry.parent_map);
        try resolvePseudoElements(resolver, entry.node, map);
        try resolver.reportVarChange(entry.node);
        // Children in reverse so they pop in document order.
        var child = entry.node.lastChild(env);
        while (child) |c| : (child = c.previousSibling(env)) {
            try stack.append(env.allocator, .{ .node = c, .parent_map = map });
        }
    }
}

/// Frees the computed maps no storage references any more: marks every map a
/// storage slot holds (the maps of a parent are held by its descendants' slots
/// too, and a map's table is never read through another), frees the rest. Runs
/// between resolves (`cascade.restyle`), when no `Change` list, resolver or
/// cached parent map holds one. The values of the maps stay in the arena.
pub fn sweepMaps(db: *zss.cascade.Database, allocator: Allocator, temp: Allocator) !void {
    if (db.computed_maps.items.len <= 2 * db.maps_live) return;
    var marked: std.AutoHashMapUnmanaged(usize, void) = .empty;
    for (0..db.storage_blocks.items.len) |b| {
        const block = db.storageBlock(b) orelse break;
        for (block) |*s| if (s.computed_custom) |m| try marked.put(temp, @intFromPtr(m), {});
    }
    var it = db.pseudo_map.valueIterator();
    while (it.next()) |s| if (s.computed_custom) |m| try marked.put(temp, @intFromPtr(m), {});
    var live: usize = 0;
    var kept: usize = 0;
    var i: usize = 0;
    while (i < db.computed_maps.items.len) {
        const map: *Map = @ptrCast(@alignCast(db.computed_maps.items[i]));
        const bytes = @sizeOf(Map) + map.capacity() * map_slot_bytes;
        if (marked.contains(@intFromPtr(map))) {
            live += bytes;
            kept += 1;
            i += 1;
        } else {
            db.map_bytes_freed += bytes;
            map.deinit(allocator);
            allocator.destroy(map);
            _ = db.computed_maps.swapRemove(i);
        }
    }
    db.map_bytes_live = live;
    db.maps_live = kept;
}

/// Frees every computed map (the database is going away).
pub fn freeMaps(db: *zss.cascade.Database, allocator: Allocator) void {
    for (db.computed_maps.items) |p| {
        const map: *Map = @ptrCast(@alignCast(p));
        map.deinit(allocator);
        allocator.destroy(map);
    }
    db.computed_maps.deinit(allocator);
    db.computed_maps = .empty;
    db.map_bytes_freed = 0;
    db.map_bytes_live = 0;
    db.maps_live = 0;
}

const Resolver = struct {
    env: *Environment,
    /// Computed custom property maps and substituted strings (they live as
    /// long as the cascade database's values reference them).
    arena: std.heap.ArenaAllocator,
    /// The substituted text of the pending declarations, which nothing keeps
    /// (`PendingValue.Resolved` holds the block): dropped with the resolver.
    scratch: std.heap.ArenaAllocator,
    /// Whether what is substituted now goes to `scratch` (resolving pending
    /// declarations) instead of `arena` (computed custom property values).
    scratch_output: bool = false,
    /// `inheritedMap` per parent map (by address; 0 for none).
    inherited_maps: std.AutoHashMapUnmanaged(usize, ?*const Map) = .empty,
    /// Computed font sizes of elements, for font-relative registered values.
    font_facts: std.AutoHashMapUnmanaged(NodeId, StyleComputer.FontSizeFacts) = .empty,
    /// Where an element whose var() substitute other text goes (`VarChange`).
    report: ?Report = null,
    /// What the pending declarations of the element being resolved (and of its
    /// pseudo-elements, `in_pseudo`) changed: null for nothing.
    var_change: ?zss.cascade.ChangeKind = null,
    /// The declaration `VarChange` names.
    var_change_by: struct { property: zss.property.Property, text: []const u8 } = .{ .property = .all, .text = "" },
    in_pseudo: bool = false,

    fn reportVarChange(r: *Resolver, node: NodeId) !void {
        const kind = r.var_change orelse return;
        r.var_change = null;
        const report = r.report orelse return;
        try report.list.append(report.allocator, .{ .node = node, .kind = kind, .property = r.var_change_by.property, .text = r.var_change_by.text });
    }

    /// A pending declaration of `property` substitutes other text than before.
    fn noteVarChange(r: *Resolver, property: zss.property.Property, text: []const u8) void {
        if (r.var_change == null or (r.var_change.? != .layout and (r.in_pseudo or zss.cascade.propertyChange(property) == .layout)))
            r.var_change_by = .{ .property = property, .text = text };
        // A pseudo-element's nodes and boxes are its element's to make again.
        if (r.in_pseudo) {
            r.var_change = .layout;
            return;
        }
        const change = zss.cascade.propertyChange(property);
        const kind = if (r.var_change) |*k| k else {
            r.var_change = change;
            return;
        };
        switch (change) {
            .layout => kind.* = .layout,
            .paint => |p| if (kind.* == .paint) {
                const q = &kind.paint;
                q.color = q.color or p.color;
                q.border_colors = q.border_colors or p.border_colors;
                q.transform = q.transform or p.transform;
                q.svg_paint = q.svg_paint or p.svg_paint;
                q.text_shadow = q.text_shadow or p.text_shadow;
            },
        }
    }

    /// Give `pending`'s fields of `storage` (its `rtl_map` ones when `rtl`) the
    /// declaration's value with its var() substituted as `text` — null, or a value
    /// the property's parser rejects, is invalid at computed-value time: `unset`
    /// (CSS Variables 1 §3.1). The fields may hold the value of a resolve before
    /// (an element resolved again without a restyle): every field is written.
    fn settle(r: *Resolver, storage: *Storage, pending: *Storage.PendingValue, text: ?[]const u8, comptime rtl: bool) !void {
        // Read once: applying the block can append to the list `pending` is in.
        const property = pending.property;
        const mask = pending.mask;
        const env = r.env;
        const db = &env.cascade_db;
        const setFields = if (rtl) Storage.setFieldsRtl else Storage.setFields;
        // The block is what is kept: the text it came from is scratch.
        const block = if (text) |t| try r.parse(property, t) else null;
        const now: Storage.PendingValue.Resolved = if (block) |b| .{ .block = b } else .invalid;
        if (pending.resolved != .none and !pending.resolved.eql(now)) r.noteVarChange(property, pending.text);
        pending.resolved = now;
        if (block) |b| {
            try setFields(storage, db, env.allocator, property, mask, .undeclared, false);
            if (rtl)
                try storage.applyDeclBlockRtl(db, env.allocator, &env.decls, b, .normal)
            else
                try storage.applyDeclBlock(db, env.allocator, &env.decls, b, .normal);
            // A value its parser rejects is invalid at computed-value time.
            try setFields(storage, db, env.allocator, property, mask, .unset, true);
        } else {
            try setFields(storage, db, env.allocator, property, mask, .unset, false);
        }
    }

    fn deinit(r: *Resolver) void {
        // The maps and strings stay referenced by the storages: the cascade
        // database owns them.
        r.env.cascade_db.custom_arena = r.arena.state;
        r.scratch.deinit();
        r.inherited_maps.deinit(r.env.allocator);
        r.font_facts.deinit(r.env.allocator);
    }

    /// What an element without declarations of its own gets from a parent with the
    /// computed custom properties `parent_map` (null: the root's parent): the same
    /// values, but a registered property that does not inherit has its initial
    /// value (none for a universal one without), and at the root every registered
    /// property has its initial value.
    fn inheritedMap(r: *Resolver, parent_map: ?*const Map) !?*const Map {
        const env = r.env;
        if (env.registered.count() == 0) return parent_map;
        const key: usize = if (parent_map) |p| @intFromPtr(p) else 0;
        if (r.inherited_maps.get(key)) |m| return m;
        const result: ?*const Map = blk: {
            if (parent_map) |p| {
                var same = true;
                for (env.registered.keys(), env.registered.values()) |name, reg| {
                    if (reg.inherits) continue;
                    const now = p.get(name);
                    if (now == null and reg.initial == null) continue;
                    if (now != null and reg.initial != null and (now.?.ptr == reg.initial.?.ptr or std.mem.eql(u8, now.?, reg.initial.?))) continue;
                    same = false;
                    break;
                }
                if (same) break :blk p;
            }
            const allocator = r.env.allocator;
            const map = try allocator.create(Map);
            try registerMap(r, map);
            map.* = .empty;
            if (parent_map) |p| {
                var it = p.iterator();
                while (it.next()) |e| try map.put(allocator, e.key_ptr.*, e.value_ptr.*);
            }
            for (env.registered.keys(), env.registered.values()) |name, reg| {
                if (parent_map != null and reg.inherits) continue;
                if (reg.initial) |initial| try map.put(allocator, name, initial) else _ = map.remove(name);
            }
            if (parent_map == null and map.count() == 0) break :blk null;
            break :blk map;
        };
        try r.inherited_maps.put(env.allocator, key, result);
        return result;
    }

    /// A new computed map is the database's (`Database.computed_maps`), not the
    /// arena's: the sweep frees the ones no storage references any more. Its
    /// values (slices) stay in the arena.
    fn registerMap(r: *Resolver, map: *Map) !void {
        try r.env.cascade_db.computed_maps.append(r.env.allocator, @ptrCast(map));
    }

    /// Resolve one element's (or pseudo-element's) custom properties and pending
    /// declarations. `font_parent` is the element its font is inherited from.
    fn element(r: *Resolver, storage: *Storage, parent_map: ?*const Map, font_parent: ?NodeId) !?*const Map {
        const base = try r.inheritedMap(parent_map);
        const env = r.env;
        const done = try env.allocator.alloc(bool, storage.pending.items.len);
        defer env.allocator.free(done);
        @memset(done, false);
        var el: ElementState = .{ .storage = storage, .font_parent = font_parent, .pending_done = done };
        const map: ?*const Map = if (storage.custom_properties.count() == 0) base else blk: {
            const allocator = r.env.allocator;
            const computed = try allocator.create(Map);
            try registerMap(r, computed);
            computed.* = .empty;
            if (base) |p| {
                var it = p.iterator();
                while (it.next()) |e| try computed.put(allocator, e.key_ptr.*, e.value_ptr.*);
            }
            var own: OwnValues = .{ .raw = &storage.custom_properties, .inherited = base, .parent = parent_map, .el = &el };
            defer own.deinit(env.allocator);
            var it = storage.custom_properties.iterator();
            while (it.next()) |e| {
                if (try r.ownValue(&own, e.key_ptr.*)) |value| {
                    try computed.put(allocator, e.key_ptr.*, value);
                } else {
                    // Guaranteed-invalid: the name is undefined here.
                    _ = computed.remove(e.key_ptr.*);
                }
            }
            break :blk computed;
        };
        storage.computed_custom = map;

        // By index, the pointer taken again after each call: settling a
        // declaration can append to the list (a substituted block with
        // pending declarations of its own) and its buffer may move.
        const pending_count = storage.pending.items.len;
        // Their substituted text is kept by nothing (the block is): scratch.
        r.scratch_output = true;
        defer r.scratch_output = false;
        for (0..pending_count) |i| {
            if (done[i]) continue;
            const text = try r.substitute(storage.pending.items[i].text, .{ .computed = map });
            try r.settle(storage, &storage.pending.items[i], text, false);
        }
        // The `rtl` cascade's (`Storage.rtl_map`; its flow-relative groups only).
        const rtl_count = storage.rtl_pending.items.len;
        for (0..rtl_count) |i| {
            const text = try r.substitute(storage.rtl_pending.items[i].text, .{ .computed = map });
            try r.settle(storage, &storage.rtl_pending.items[i], text, true);
        }
        return map;
    }

    /// What the custom properties of one element know of its font.
    const ElementState = struct {
        storage: *Storage,
        font_parent: ?NodeId,
        /// Pending declarations already applied (the font ones, for a font-relative value).
        pending_done: []bool,
        font: enum { unresolved, resolving, cycle, resolved } = .unresolved,
    };

    const OwnValues = struct {
        raw: *const Map,
        /// What the element inherits (`inheritedMap` of the parent's).
        inherited: ?*const Map,
        /// The parent's computed values (for `inherit`).
        parent: ?*const Map,
        el: *ElementState,
        state: std.StringHashMapUnmanaged(union(enum) { resolving, done: ?[]const u8 }) = .empty,
        /// The names being resolved, outermost first.
        stack: std.ArrayListUnmanaged([]const u8) = .empty,
        /// The names found in a reference cycle (§2.3: every one of them is
        /// invalid at computed-value time, fallbacks or not).
        cyclic: std.StringHashMapUnmanaged(void) = .empty,

        fn deinit(own: *OwnValues, allocator: std.mem.Allocator) void {
            own.state.deinit(allocator);
            own.stack.deinit(allocator);
            own.cyclic.deinit(allocator);
        }
    };

    /// The computed value of the element's own custom property `name`, or
    /// null if it is invalid (a cycle, or an unresolvable var()).
    fn ownValue(r: *Resolver, own: *OwnValues, name: []const u8) error{OutOfMemory}!?[]const u8 {
        if (own.state.get(name)) |state| return switch (state) {
            .resolving => {
                // A cycle (§2.3): the names from this one to the innermost.
                // Met while the element's font declarations are resolved for a
                // font-relative value: the font is in it too.
                if (own.el.font == .resolving) own.el.font = .cycle;
                var i = own.stack.items.len;
                while (i > 0) {
                    i -= 1;
                    try own.cyclic.put(r.env.allocator, own.stack.items[i], {});
                    if (std.mem.eql(u8, own.stack.items[i], name)) break;
                }
                return null;
            },
            .done => |value| value,
        };
        const raw = own.raw.get(name) orelse return if (own.inherited) |p| p.get(name) else null;
        try own.state.put(r.env.allocator, name, .resolving);
        try own.stack.append(r.env.allocator, name);
        var value = try r.computeOwn(own, name, raw);
        _ = own.stack.pop();
        if (own.cyclic.contains(name)) value = r.invalidValue(own, name);
        try own.state.put(r.env.allocator, name, .{ .done = value });
        return value;
    }

    /// What a value invalid at computed-value time comes to (§2.4): the
    /// guaranteed-invalid value unregistered, else as `unset`.
    fn invalidValue(r: *Resolver, own: *OwnValues, name: []const u8) ?[]const u8 {
        const reg = r.env.registered.get(name) orelse return null;
        if (!reg.inherits) return reg.initial;
        return if (own.parent) |p| p.get(name) else reg.initial;
    }

    fn computeOwn(r: *Resolver, own: *OwnValues, name: []const u8, raw: []const u8) error{OutOfMemory}!?[]const u8 {
        const env = r.env;
        const reg = env.registered.get(name);
        const parent_value: ?[]const u8 = if (own.parent) |p| p.get(name) else if (reg) |g| g.initial else null;
        const initial_value: ?[]const u8 = if (reg) |g| g.initial else null;
        // What an invalid value, and `unset`, come to.
        const unset_value = if (reg == null or reg.?.inherits) parent_value else initial_value;
        const trimmed = std.mem.trim(u8, raw, " \t\r\n\x0c");
        if (std.ascii.eqlIgnoreCase(trimmed, "initial")) return initial_value;
        if (std.ascii.eqlIgnoreCase(trimmed, "inherit")) return parent_value;
        if (std.ascii.eqlIgnoreCase(trimmed, "unset") or std.ascii.eqlIgnoreCase(trimmed, "revert") or std.ascii.eqlIgnoreCase(trimmed, "revert-layer")) return unset_value;
        const text = (try r.substitute(raw, .{ .own = own })) orelse return if (reg != null) unset_value else null;
        const registration = reg orelse return text;
        if (registration.syntax.universal) return text;
        var request: FontRequest = .{ .r = r, .own = own };
        var ctx: registered.Context = .{
            .arena = r.outputAllocator(),
            .gpa = env.allocator,
            .env = env,
            .viewport_width_px = @floatFromInt(env.viewport_width_px),
            .viewport_height_px = @floatFromInt(env.viewport_height_px),
            .fonts = .{ .ptr = &request, .get = FontRequest.get },
        };
        return (try registered.compute(&ctx, registration.syntax, text)) orelse unset_value;
    }

    const FontRequest = struct {
        r: *Resolver,
        own: *OwnValues,

        /// The element's computed font size and the root's; null if the element's
        /// font size depends on the value asking for it.
        fn get(ptr: *anyopaque) error{OutOfMemory}!?[2]f32 {
            const req: *FontRequest = @ptrCast(@alignCast(ptr));
            const r = req.r;
            const el = req.own.el;
            switch (el.font) {
                .resolving => {
                    el.font = .cycle;
                    return null;
                },
                .cycle, .resolved => {},
                .unresolved => {
                    // The element's own font declarations with var() first.
                    el.font = .resolving;
                    const count = el.storage.pending.items.len;
                    for (0..count) |i| {
                        const property = el.storage.pending.items[i].property;
                        if (property != .font and property != .@"font-size") continue;
                        if (el.pending_done[i]) continue;
                        el.pending_done[i] = true;
                        const lookup: Lookup = .{ .own = req.own };
                        const text = try r.substitute(el.storage.pending.items[i].text, lookup);
                        // A font that took part in a cycle stays unset (inherited).
                        r.settle(el.storage, &el.storage.pending.items[i], if (el.font == .cycle) null else text, false) catch |err| switch (err) {
                            error.OutOfMemory => return error.OutOfMemory,
                            else => zss.log.warn("custom properties: a font declaration not applied: {}", .{err}),
                        };
                    }
                    if (el.font == .cycle) {
                        el.font = .resolved;
                        return null;
                    }
                    el.font = .resolved;
                },
            }
            const facts = try r.fontFacts(el.storage, el.font_parent);
            return .{ facts.px, try r.rootFontPx() };
        }
    };

    /// The computed font size facts of the element with cascaded values `storage`
    /// (null: none) whose font is inherited from `parent`.
    fn fontFacts(r: *Resolver, storage: ?*const Storage, parent: ?NodeId) error{OutOfMemory}!StyleComputer.FontSizeFacts {
        const parent_facts = if (parent) |p| try r.nodeFontFacts(p) else StyleComputer.initial_font_size_facts;
        const initial = zss.values.groups.Font.initial_values;
        var size: zss.values.types.FontSize = .{ .px = parent_facts.px };
        var info = parent_facts.info;
        var mono = parent_facts.mono;
        if (storage) |s| {
            if (s.all != null and s.all.? == .initial) {
                size = initial.font_size;
                info = initial.font_size_info;
                mono = initial.generic_monospace;
            }
            if (s.getPtr(.font)) |cascaded| {
                switch (cascaded.font_size) {
                    .declared => |v| size = v,
                    .initial => size = initial.font_size,
                    else => {},
                }
                switch (cascaded.font_size_info) {
                    .declared => |v| info = v,
                    .initial => info = initial.font_size_info,
                    else => {},
                }
                switch (cascaded.generic_monospace) {
                    .declared => |v| mono = v,
                    .initial => mono = initial.generic_monospace,
                    else => {},
                }
            }
        }
        const root_px: f32 = if ((size == .rem or size == .calc) and parent != null) try r.rootFontPx() else 16;
        // A math-function size here has no font metrics (they need the fonts, which
        // this resolver runs without): its `ex`, `ch`, `cap`, `ic` and `lh` terms count 0.
        const calc_px: f32 = switch (size) {
            .calc => |c| r.env.calc.eval(c.id, .{ .font_size = parent_facts.px, .root_font_size = root_px }, parent_facts.px) orelse 0,
            else => 0,
        };
        return StyleComputer.computedFontSize(size, info, mono, parent_facts, root_px, calc_px);
    }

    fn nodeFontFacts(r: *Resolver, node: NodeId) error{OutOfMemory}!StyleComputer.FontSizeFacts {
        if (r.font_facts.get(node)) |f| return f;
        const facts = try r.fontFacts(r.env.cascade_db.getStorage(node), node.parent(r.env));
        try r.font_facts.put(r.env.allocator, node, facts);
        return facts;
    }

    fn rootFontPx(r: *Resolver) error{OutOfMemory}!f32 {
        const root = r.env.root_node orelse return 16;
        return (try r.nodeFontFacts(root)).px;
    }

    const Lookup = union(enum) {
        own: *OwnValues,
        computed: ?*const Map,

        fn get(lookup: Lookup, r: *Resolver, name: []const u8) !?[]const u8 {
            return switch (lookup) {
                .own => |own| r.ownValue(own, name),
                .computed => |map| if (map) |m| m.get(name) else null,
            };
        }
    };

    /// Where substituted text and computed registered values go: the scratch
    /// arena while resolving pending declarations, else the database's arena.
    fn outputAllocator(r: *Resolver) Allocator {
        return if (r.scratch_output) r.scratch.allocator() else r.arena.allocator();
    }

    /// CSS Variables 1 §3.1: replace each var(--name [, fallback]) in
    /// `text` by the value of --name, or by its substituted fallback; null
    /// if a reference has neither.
    fn substitute(r: *Resolver, text: []const u8, lookup: Lookup) error{OutOfMemory}!?[]const u8 {
        if (std.ascii.indexOfIgnoreCase(text, "var(") == null) return text;
        const allocator = r.outputAllocator();
        var out: std.ArrayListUnmanaged(u8) = .empty;
        var i: usize = 0;
        while (i < text.len) {
            const ch = text[i];
            if (ch == '"' or ch == '\'') {
                const start = i;
                i += 1;
                while (i < text.len and text[i] != ch) : (i += 1) {
                    if (text[i] == '\\') i += 1;
                }
                i = @min(i + 1, text.len);
                try out.appendSlice(allocator, text[start..i]);
                continue;
            }
            const at_function = i + 4 <= text.len and std.ascii.eqlIgnoreCase(text[i .. i + 4], "var(") and
                (i == 0 or !isNameChar(text[i - 1]));
            if (!at_function) {
                try out.append(allocator, ch);
                i += 1;
                continue;
            }
            // The arguments, up to the matching ")".
            const args_start = i + 4;
            var depth: usize = 0;
            var j = args_start;
            var comma: ?usize = null;
            while (j < text.len) : (j += 1) {
                switch (text[j]) {
                    '(' => depth += 1,
                    ')' => {
                        if (depth == 0) break;
                        depth -= 1;
                    },
                    ',' => if (depth == 0 and comma == null) {
                        comma = j;
                    },
                    '"', '\'' => |q| {
                        j += 1;
                        while (j < text.len and text[j] != q) : (j += 1) {
                            if (text[j] == '\\') j += 1;
                        }
                    },
                    else => {},
                }
            }
            if (j >= text.len) return null; // unterminated
            const name = std.mem.trim(u8, text[args_start .. comma orelse j], " \t\r\n");
            if (name.len < 3 or !std.mem.startsWith(u8, name, "--")) return null;
            if (try lookup.get(r, name[2..])) |value| {
                try appendSeparated(allocator, &out, std.mem.trim(u8, value, " \t\r\n"));
            } else if (comma) |c| {
                const fallback = std.mem.trim(u8, text[c + 1 .. j], " \t\r\n");
                const substituted = (try r.substitute(fallback, lookup)) orelse return null;
                try appendSeparated(allocator, &out, substituted);
            } else return null;
            i = j + 1;
            // The tokens after the reference stay apart from its value (a next
            // reference separates itself).
            const rest = text[i..];
            const next_is_reference = rest.len >= 4 and std.ascii.eqlIgnoreCase(rest[0..4], "var(");
            if (!next_is_reference and out.items.len > 0) if (lastToken(out.items)) |a| if (firstToken(rest)) |b| if (needsComment(a, b))
                try out.appendSlice(allocator, "/**/");
        }
        return out.items;
    }

    /// CSS Variables 1 §3.1 substitutes tokens, not text: a reference's value
    /// sits between the tokens around the var() without merging with them
    /// (`var(--size)/var(--lh)var(--family)` is `1.65` then `system-ui`, not
    /// the dimension `1.65system-ui`). Text that is tokenized again keeps those
    /// tokens apart with an empty comment where CSS Syntax 3 §9.1
    /// ("Serialization") requires one between the two tokens — as Blink
    /// serializes a substituted value (`NeedsInsertedComment`; measured:
    /// `--c: var(--a)var(--b)` with 1 and px computes to `1/**/px`, with 1 and
    /// `-` to `1-`).
    fn appendSeparated(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), value: []const u8) !void {
        if (value.len == 0) return;
        if (out.items.len > 0) if (lastToken(out.items)) |a| if (firstToken(value)) |b| if (needsComment(a, b))
            try out.appendSlice(allocator, "/**/");
        try out.appendSlice(allocator, value);
    }

    /// The last token of `text` (null at a tokenizer error or for no token).
    fn lastToken(text: []const u8) ?Token {
        var location: TokenLocation = 0;
        var last: ?Token = null;
        while (true) {
            const token = tokenize.nextToken(text, &location) catch return null;
            if (token == .token_eof) return last;
            last = token;
        }
    }

    fn firstToken(text: []const u8) ?Token {
        var location: TokenLocation = 0;
        const token = tokenize.nextToken(text, &location) catch return null;
        return if (token == .token_eof) null else token;
    }

    /// CSS Syntax 3 §9.1: the pairs of adjacent tokens that need a comment
    /// between them to tokenize as two.
    fn needsComment(a: Token, b: Token) bool {
        const b_ident_like = switch (b) {
            .token_ident, .token_function, .token_url, .token_bad_url => true,
            else => false,
        };
        const b_numeric = switch (b) {
            .token_integer, .token_number, .token_percentage, .token_dimension => true,
            else => false,
        };
        const b_minus = isDelim(b, '-');
        return switch (a) {
            .token_ident => b_ident_like or b_minus or b_numeric or b == .token_cdc or b == .token_left_paren,
            .token_at_keyword, .token_hash_unrestricted, .token_hash_id, .token_dimension => b_ident_like or b_minus or b_numeric or b == .token_cdc,
            .token_delim => |c| switch (c) {
                '#', '-' => b_ident_like or b_minus or b_numeric,
                '@' => b_ident_like or b_minus,
                '.', '+' => b_numeric,
                '/' => isDelim(b, '*'),
                else => false,
            },
            .token_integer, .token_number => b_ident_like or b_numeric or isDelim(b, '%'),
            else => false,
        };
    }

    fn isDelim(token: Token, codepoint: u21) bool {
        return switch (token) {
            .token_delim => |c| c == codepoint,
            else => false,
        };
    }

    fn isNameChar(ch: u8) bool {
        return std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch >= 0x80;
    }

    /// Parse `property: text` as a declaration block, or null if it has no
    /// valid declaration.
    fn parse(r: *Resolver, property: zss.property.Property, text: []const u8) !?Declarations.Block {
        const env = r.env;
        const source_text = try std.fmt.allocPrint(env.allocator, "x{{{s}:{s}}}", .{ @tagName(property), text });
        const gop = env.substituted_blocks.getOrPut(env.allocator, source_text[2 .. source_text.len - 1]) catch |err| {
            env.allocator.free(source_text);
            return err;
        };
        if (gop.found_existing) {
            env.allocator.free(source_text);
            return gop.value_ptr.*;
        }
        // The key keeps the whole allocation alive; `Environment.deinit`
        // frees it (see `substituted_blocks`).
        gop.value_ptr.* = null;

        const source = zss.syntax.SourceCode.init(source_text) catch return null;
        var parser = zss.syntax.Parser.init(source, env.allocator);
        defer parser.deinit();
        var ast, const rule_list = parser.parseCssStylesheet(env.allocator) catch return null;
        defer ast.deinit(env.allocator);
        var rules = rule_list.children(ast);
        while (rules.nextSkipSpaces(ast)) |rule| {
            if (rule.tag(ast) != .qualified_rule) continue;
            const prelude = ast.qualifiedRulePrelude(rule);
            const last_declaration = prelude.end.extra(ast).index;
            var buffer: [zss.property.recommended_buffer_size]u8 = undefined;
            var urls = zss.values.parse.Urls.init(env);
            defer urls.deinit(env.allocator);
            const block = try zss.property.parseDeclarationsFromAst(env, ast, source, &buffer, last_declaration, urls.toManaged(env.allocator, env));
            urls.recordTexts(env, source);
            urls.commit(env);
            if (env.decls.hasValues(block, .normal)) gop.value_ptr.* = block;
            break;
        }
        return gop.value_ptr.*;
    }
};
