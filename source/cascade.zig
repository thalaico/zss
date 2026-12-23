const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const zss = @import("zss.zig");
const selectors = zss.selectors;
const Block = zss.Declarations.Block;
const Environment = zss.Environment;
const Importance = zss.Declarations.Importance;

/// The list of all cascade sources, grouped by their cascade origin.
///
/// You can affect the CSS cascade by inserting nodes into/removing nodes from the `user`, `author`, or `user_agent` lists.
/// Each list is independent of each other.
/// Nodes earlier in each list are considered to have a higher cascade order than later nodes in the same list.
///
/// During the cascade, each node is visited in the following way:
/// - If the node is a leaf node, its cascade source is applied.
/// - If the node is an inner node, each of its child nodes are visited in order, recursively.
pub const List = struct {
    user: []const *const Node = &.{},
    author: []const *const Node = &.{},
    user_agent: []const *const Node = &.{},
    /// The animation origin (CSS Cascade 4 §6.1): the declarations animations
    /// apply to their elements, above the normal author declarations and below
    /// every important one. A host puts sources here whose normal style
    /// attribute blocks hold each animated element's current values.
    animation: []const *const Node = &.{},
    /// The transitions origin (CSS Cascade 4 §6.1, CSS Transitions 1 §4): the current
    /// values of running transitions, above every other declaration, important ones
    /// included. As `animation`, sources here hold normal style attribute blocks.
    transition: []const *const Node = &.{},
};

pub const Origin = enum { user, author, user_agent, animation, transition };

pub const Node = union(enum) {
    leaf: *const Source,
    inner: []const *const Node,
};

/// Contains the data necessary for a document to participate in the CSS cascade.
/// Every document that contains CSS style information should produce one of these.
///
/// During the cascade (if this cascade source participates in it), this cascade source will get applied.
/// Applying a cascade source means to assign all of its style information to the appropriate elements in the document tree.
pub const Source = struct {
    /// Pairs of elements and important declaration blocks.
    /// These declaration blocks must be the results of parsing [style attributes](https://www.w3.org/TR/css-style-attr/),
    /// or some equivalent mechanism by which the document applies style information directly to a specific element.
    style_attrs_important: std.AutoHashMapUnmanaged(zss.Environment.NodeId, Block) = .empty,
    /// Pairs of elements and normal declaration blocks.
    /// These declaration blocks must be the results of parsing [style attributes](https://www.w3.org/TR/css-style-attr/),
    /// or some equivalent mechanism by which the document applies style information directly to a specific element.
    style_attrs_normal: std.AutoHashMapUnmanaged(zss.Environment.NodeId, Block) = .empty,
    /// Pairs of elements and normal declaration blocks from HTML presentational attributes
    /// (e.g. width="100%", bgcolor="#fff"). Per CSS Cascading §6.4.2, these have specificity 0
    /// and must lose to any CSS selector declaration. Applied after selectors in the cascade.
    presentational_attrs_normal: std.AutoHashMapUnmanaged(zss.Environment.NodeId, Block) = .empty,
    /// Pairs of complex selectors and important declaration blocks.
    /// This list must be sorted such that selectors with higher cascade order appear earlier.
    selectors_important: std.MultiArrayList(SelectorBlock) = .empty,
    /// Pairs of complex selectors and normal declaration blocks.
    /// This list must be sorted such that selectors with higher cascade order appear earlier.
    selectors_normal: std.MultiArrayList(SelectorBlock) = .empty,
    selector_data: std.ArrayList(selectors.Data) = .empty,
    /// The conditions of the source's `@container` rules (CSS Conditional 5 §5); a
    /// `SelectorBlock.condition` is an index + 1. Their names and queries are in
    /// `container_arena`.
    container_conditions: std.ArrayListUnmanaged(zss.containers.Condition) = .empty,
    container_arena: std.heap.ArenaAllocator.State = .{},
    /// The tree scope this source's selectors apply in (CSS Scoping 1): 0 is
    /// the document tree, another value a shadow tree's id (see
    /// `Environment.nodeScope`). `any_scope` (UA sheets, and every document
    /// without shadow trees) applies to nodes of any scope.
    scope: u32 = any_scope,
    /// The last author source of a document with shadow trees: the source holding
    /// the document's presentational hints, which this one applies after its rules.
    hints_from: ?*const Source = null,
    /// The source holding the hints leaves them to the last author source.
    hints_elsewhere: bool = false,

    pub const any_scope = std.math.maxInt(u32);

    /// The presentational hints of `node` this source applies. They are in the author
    /// presentational hint origin (CSS Cascade 5 §6.2), below every author declaration
    /// of every tree: so they come after the rules of the last author source (Chromium
    /// measured: a shadow tree's `svg { width: 1.25em }` beats its `<svg width=24>`,
    /// an inner `:host` or `::slotted()` rule beats the hint of the host or the
    /// slotted element).
    pub fn hintsFor(source: *const Source, node: Environment.NodeId) ?Block {
        if (source.hints_from) |holder| return holder.presentational_attrs_normal.get(node);
        if (source.hints_elsewhere) return null;
        return source.presentational_attrs_normal.get(node);
    }

    /// Whether the source has presentational hints to apply.
    fn hasHints(source: *const Source) bool {
        if (source.hints_elsewhere) return false;
        const holder = source.hints_from orelse source;
        return holder.presentational_attrs_normal.count() != 0;
    }

    pub const SelectorBlock = struct {
        selector: selectors.Data.ListIndex,
        block: Block,
        /// The `@container` condition the rule stands under (0: none): the block
        /// applies to an element the selector matches only if it holds for the
        /// element (`zss.containers.holds`).
        condition: zss.containers.Condition.Id = 0,
        /// The selector's specificity and cascade layer: the list's sort keys,
        /// kept because a host that appends a style sheet sorts it again
        /// (`zss.Stylesheet.appendSheets`).
        specificity: selectors.Specificity = .{},
        layer: u32 = 0,
    };

    /// The user-action pseudo-classes any selector of this source observes
    /// (see `selectors.UserActionMask`).
    pub fn userActionMask(source: *const Source) selectors.UserActionMask {
        var mask: selectors.UserActionMask = .none;
        for (source.selectors_normal.items(.selector)) |sel| {
            mask = mask.merge(selectors.complexSelectorUserActionMask(source.selector_data.items, sel));
        }
        for (source.selectors_important.items(.selector)) |sel| {
            mask = mask.merge(selectors.complexSelectorUserActionMask(source.selector_data.items, sel));
        }
        return mask;
    }

    /// Add what this source's selectors observe (`selectors.InvalidationFeatures`).
    pub fn addInvalidationFeatures(source: *const Source, features: *selectors.InvalidationFeatures, allocator: Allocator, env: *Environment) !void {
        for (source.selectors_normal.items(.selector)) |sel| try features.addSelector(allocator, env, source.selector_data.items, sel);
        for (source.selectors_important.items(.selector)) |sel| try features.addSelector(allocator, env, source.selector_data.items, sel);
    }

    pub fn deinit(source: *Source, allocator: Allocator) void {
        source.style_attrs_important.deinit(allocator);
        source.style_attrs_normal.deinit(allocator);
        source.presentational_attrs_normal.deinit(allocator);
        source.selectors_important.deinit(allocator);
        source.selectors_normal.deinit(allocator);
        source.selector_data.deinit(allocator);
        source.container_conditions.deinit(allocator);
        var arena = source.container_arena.promote(allocator);
        arena.deinit();
        source.container_arena = .{};
    }
};

/// A structure capable of storing the cascaded values of all CSS properties for every document node.
pub const Database = struct {
    /// Node value -> storage id (`no_storage`: none), 4 bytes a node. The
    /// storages themselves are dense, one per node that has cascaded values
    /// (elements and pseudo-elements), in `storage_blocks`: indexed by every
    /// node value, a full Storage (640 B) per slot cost a text node as much as
    /// an element.
    node_index: []u32 = &.{},
    /// `Storage`s in fixed-size blocks: appending a storage never moves the
    /// ones before it, so a `*Storage` stays valid while the database lives.
    storage_blocks: std.ArrayListUnmanaged([]Storage) = .empty,
    storage_count: u32 = 0,
    /// What `getStorage` answers for a node without storage: an empty storage,
    /// as the per-node array always gave. Read only - never written.
    empty_storage: Storage = .{},
    /// Cascaded values for pseudo-elements (::before/::after) keyed by (node, pseudo).
    pseudo_map: std.AutoHashMapUnmanaged(PseudoKey, Storage) = .empty,
    arena: std.heap.ArenaAllocator.State = .{},
    /// Computed custom properties and substituted values
    /// (`zss.custom_properties`).
    custom_arena: std.heap.ArenaAllocator.State = .{},
    /// Every computed custom property map ever made (`zss.custom_properties`):
    /// their tables are the database's allocator's, not the arena's, so the sweep
    /// can free the ones no storage references any more.
    computed_maps: std.ArrayListUnmanaged(*anyopaque) = .empty,
    /// Maps left by the last sweep (the sweep runs when the registry holds
    /// more than twice as many), and table bytes it freed / left.
    maps_live: usize = 0,
    map_bytes_freed: usize = 0,
    map_bytes_live: usize = 0,
    /// The group structs a restyle replaced: a released block is reused by the
    /// next allocation of its size instead of piling up in `arena`.
    pool: Pool = .{},

    /// Free lists of released blocks by size class (8 bytes), as their
    /// addresses. A block is poisoned when released: a reader of replaced
    /// values traps instead of rendering them.
    pub const Pool = struct {
        lists: [class_count]std.ArrayListUnmanaged(usize) = [_]std.ArrayListUnmanaged(usize){.empty} ** class_count,
        /// Blocks handed out from a free list / taken from the arena.
        hits: usize = 0,
        misses: usize = 0,

        pub const class_count = 128;
        const max_pooled = 8 * class_count;
        const unit = 8;

        fn classOf(len: usize) usize {
            return (len + unit - 1) / unit;
        }

        fn deinit(pool: *Pool, allocator: Allocator) void {
            for (&pool.lists) |*list| list.deinit(allocator);
            pool.* = .{};
        }

        /// A block for `T`: one released before, else from the arena.
        fn alloc(db: *Database, allocator: Allocator, comptime T: type) !*T {
            comptime assert(@alignOf(T) <= @alignOf(usize));
            if (comptime @sizeOf(T) > max_pooled) {
                var arena = db.arena.promote(allocator);
                defer db.arena = arena.state;
                return arena.allocator().create(T);
            }
            const list = &db.pool.lists[classOf(@sizeOf(T))];
            if (list.pop()) |address| {
                db.pool.hits += 1;
                return @ptrFromInt(address);
            }
            db.pool.misses += 1;
            var arena = db.arena.promote(allocator);
            defer db.arena = arena.state;
            // The whole class, so any block of the class serves any request in it.
            const bytes = try arena.allocator().alignedAlloc(u8, .of(usize), classOf(@sizeOf(T)) * unit);
            return @ptrCast(bytes.ptr);
        }

        /// An array of `n` `T`: a released block of its size, else from the arena.
        fn allocSlice(db: *Database, allocator: Allocator, comptime T: type, n: usize) ![]T {
            comptime assert(@alignOf(T) <= @alignOf(usize));
            if (n == 0) return &.{};
            const requested = n * @sizeOf(T);
            if (requested > max_pooled) {
                var arena = db.arena.promote(allocator);
                defer db.arena = arena.state;
                return arena.allocator().alloc(T, n);
            }
            const list = &db.pool.lists[classOf(requested)];
            if (list.pop()) |address| {
                db.pool.hits += 1;
                return @as([*]T, @ptrFromInt(address))[0..n];
            }
            db.pool.misses += 1;
            var arena = db.arena.promote(allocator);
            defer db.arena = arena.state;
            const bytes = try arena.allocator().alignedAlloc(u8, .of(usize), classOf(requested) * unit);
            return @as([*]T, @ptrCast(bytes.ptr))[0..n];
        }

        /// Return `ptr` to its size class.
        fn free(db: *Database, allocator: Allocator, ptr: anytype) !void {
            const T = @typeInfo(@TypeOf(ptr)).pointer.child;
            if (comptime @sizeOf(T) > max_pooled) return;
            const bytes: [*]u8 = @ptrCast(@constCast(ptr));
            @memset(bytes[0 .. classOf(@sizeOf(T)) * unit], 0xAA);
            try db.pool.lists[classOf(@sizeOf(T))].append(allocator, @intFromPtr(ptr));
        }

        /// Return a slice to its size class.
        fn freeSlice(db: *Database, allocator: Allocator, slice: anytype) !void {
            const T = @typeInfo(@TypeOf(slice)).pointer.child;
            const requested = slice.len * @sizeOf(T);
            if (requested == 0 or requested > max_pooled) return;
            const bytes: [*]u8 = @ptrCast(@constCast(slice.ptr));
            @memset(bytes[0 .. classOf(requested) * unit], 0xAA);
            try db.pool.lists[classOf(requested)].append(allocator, @intFromPtr(slice.ptr));
        }
    };

    pub const PseudoKey = struct {
        node: Environment.NodeId,
        pseudo: selectors.PseudoElement,
    };

    pub fn initNodes(db: *Database, allocator: Allocator, node_count: u32) !void {
        db.node_index = try allocator.alloc(u32, node_count);
        @memset(db.node_index, no_storage);
    }

    /// The bytes the database's arenas hold (cascaded and custom property
    /// values, live and superseded).
    pub fn arenaBytes(db: *const Database) usize {
        var arena = db.arena.promote(std.heap.page_allocator);
        var custom = db.custom_arena.promote(std.heap.page_allocator);
        return arena.queryCapacity() + custom.queryCapacity();
    }

    /// Make room for `node_count` nodes, keeping the cascaded values held.
    pub fn ensureNodes(db: *Database, allocator: Allocator, node_count: u32) !void {
        if (db.node_index.len >= node_count) return;
        const old = db.node_index.len;
        db.node_index = try allocator.realloc(db.node_index, @max(node_count, old + old / 2));
        @memset(db.node_index[old..], no_storage);
    }

    pub fn deinit(db: *Database, allocator: Allocator) void {
        for (0..db.storage_blocks.items.len) |b| {
            const block = db.storageBlock(b) orelse break;
            for (block) |*storage| storage.custom_properties.deinit(allocator);
        }
        for (db.storage_blocks.items) |block| allocator.free(block);
        db.storage_blocks.deinit(allocator);
        db.storage_count = 0;
        var pseudo_it = db.pseudo_map.valueIterator();
        while (pseudo_it.next()) |storage| {
            storage.custom_properties.deinit(allocator);
        }

        allocator.free(db.node_index);
        db.node_index = &.{};
        db.pseudo_map.deinit(allocator);
        zss.custom_properties.freeMaps(db, allocator);
        db.pool.deinit(allocator);

        var arena = db.arena.promote(allocator);
        defer db.arena = arena.state;
        arena.deinit();
        var custom_arena = db.custom_arena.promote(allocator);
        defer db.custom_arena = custom_arena.state;
        custom_arena.deinit();
    }

    pub const storage_block = 256;
    pub const no_storage = std.math.maxInt(u32);

    /// The id-th storage (its address is stable).
    pub fn storageAt(db: *const Database, id: u32) *Storage {
        return &db.storage_blocks.items[id / storage_block][id % storage_block];
    }

    /// The used storages of block `b` (`storage_count` bounds the last block),
    /// or null past the last used one.
    pub fn storageBlock(db: *const Database, b: usize) ?[]Storage {
        const first = b * storage_block;
        if (first >= db.storage_count) return null;
        return db.storage_blocks.items[b][0..@min(storage_block, db.storage_count - first)];
    }

    /// The storage of `node` for writing: the one it has, or a new one.
    pub fn addStorage(db: *Database, allocator: Allocator, node: Environment.NodeId) !*Storage {
        const value: u32 = @intCast(node.value);
        if (value >= db.node_index.len) {
            const old = db.node_index.len;
            db.node_index = try allocator.realloc(db.node_index, @max(@as(usize, value) + 1, old + old / 2));
            @memset(db.node_index[old..], no_storage);
        }
        if (db.node_index[value] != no_storage) return db.storageAt(db.node_index[value]);
        const id = db.storage_count;
        if (id == db.storage_blocks.items.len * storage_block) {
            const block = try allocator.alloc(Storage, storage_block);
            @memset(block, .{});
            try db.storage_blocks.append(allocator, block);
        }
        db.storage_count = id + 1;
        db.node_index[value] = id;
        return db.storageAt(id);
    }

    /// The storage of `node`, or an empty one it never had (`empty_storage`,
    /// for reading only), or null past the node values the database covers.
    pub fn getStorage(db: *const Database, node: Environment.NodeId) ?*Storage {
        return db.ownStorage(node) orelse @constCast(&db.empty_storage);
    }

    /// The storage of `node` if it has one (for a writer or a releaser).
    pub fn ownStorage(db: *const Database, node: Environment.NodeId) ?*Storage {
        const value: u32 = @intCast(node.value);
        if (value >= db.node_index.len) return null;
        const id = db.node_index[value];
        if (id == no_storage) return null;
        return db.storageAt(id);
    }

    pub fn addPseudoStorage(db: *Database, allocator: Allocator, node: Environment.NodeId, pseudo: selectors.PseudoElement) !*Storage {
        const key = PseudoKey{ .node = node, .pseudo = pseudo };
        const gop = try db.pseudo_map.getOrPut(allocator, key);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        return gop.value_ptr;
    }

    pub fn getPseudoStorage(db: *const Database, node: Environment.NodeId, pseudo: selectors.PseudoElement) ?*Storage {
        const key = PseudoKey{ .node = node, .pseudo = pseudo };
        return db.pseudo_map.getPtr(key);
    }

    /// Stores the cascaded values of all CSS properties for a single document node.
    /// Pointers to cascaded values are not stable.
    pub const Storage = struct {
        /// Maps each value group to its cascaded values.
        group_map: Map = .{},
        /// The cascaded value for the 'all' CSS property.
        all: ?CssWideKeyword = null,
        /// Custom properties (CSS variables) declared on this element.
        /// Keys are property names (without --), values are unparsed token sequences.
        custom_properties: std.StringHashMapUnmanaged([]const u8) = .{},
        /// The element's computed custom properties (CSS Variables 1 §2.2:
        /// inherited ones plus its own, var() substituted), set by
        /// `zss.custom_properties.resolve`. Shared with the parent when the
        /// element declares none.
        computed_custom: ?*const std.StringHashMapUnmanaged([]const u8) = null,
        /// var()-containing declarations that won the cascade for `mask`'s
        /// fields of their property (those fields hold `unset` until
        /// `zss.custom_properties.resolve` substitutes and parses them).
        pending: std.ArrayListUnmanaged(PendingValue) = .{},
        /// CSS Logical 1 §4 / Cascade 5 §6.4: the cascaded values of the flow-relative
        /// groups (`Declarations.isFlowGroup`) as an element whose `direction` is
        /// `rtl` has them (blocks applied with their `rtl_headers`). Allocated only
        /// from the first block that declares a logical property (`startRtl`; until
        /// then both are the same). Most elements never declare one, and a full
        /// Map is 272 bytes of the 640 a Storage costs.
        rtl_map: ?*Map = null,
        rtl_active: bool = false,
        /// `pending` as the `rtl` cascade has it (the fields it won in `rtl_map`;
        /// those of a logical property mirrored, `rtlField`).
        rtl_pending: std.ArrayListUnmanaged(PendingValue) = .{},
        /// A hash of the declaration blocks applied, in cascade order (0:
        /// none). The same blocks give the same cascaded values, so
        /// `restyle` reports an element as changed only when this changes.
        applied_hash: u64 = 0,
        /// The Author Origin declares a property that disables native appearance
        /// for widgets (CSS UI 4 §7.2.1): a devolvable widget is devolved. NOT
        /// DONE: a value rolled back by `revert` / `revert-layer` still counts.
        devolved: bool = false,

        pub const PendingValue = struct {
            property: zss.property.Property,
            text: []const u8,
            mask: u32,
            /// The declaration block `zss.custom_properties` parsed `text` into
            /// the last time it resolved this declaration: a later resolve that
            /// gives the same block gives the same cascaded values, and one
            /// that does not is reported (`custom_properties.VarChange`). The
            /// block is interned by property and text (`substituted_blocks`),
            /// so equal blocks are equal texts.
            resolved: Resolved = .none,

            pub const Resolved = union(enum) {
                /// Not resolved since the cascade gave the element its values.
                none,
                /// Invalid at computed-value time (CSS Variables 1 §3.1).
                invalid,
                /// The block the substituted text parsed to.
                block: zss.Declarations.Block,

                pub fn eql(a: Resolved, b: Resolved) bool {
                    return switch (a) {
                        .none => b == .none,
                        .invalid => b == .invalid,
                        .block => |id| b == .block and id == b.block,
                    };
                }
            };

            /// The same declaration, for the same fields.
            fn sameDeclaration(a: PendingValue, b: PendingValue) bool {
                return a.property == b.property and a.mask == b.mask and a.text.ptr == b.text.ptr and a.text.len == b.text.len;
            }
        };

        /// After a restyle that applied the same declaration blocks as before: what the
        /// pending declarations substituted before (`PendingValue.resolved`), taken from
        /// `old`, the pending list before the restyle.
        fn keepResolved(list: []PendingValue, old: []const PendingValue) void {
            if (list.len != old.len) return;
            for (list, old) |*now, before| {
                if (!now.sameDeclaration(before)) return;
            }
            for (list, old) |*now, before| now.resolved = before.resolved;
        }

        pub const Map = std.EnumMap(groups.Tag, usize);

        const CssWideKeyword = zss.values.types.CssWideKeyword;
        const groups = zss.values.groups;

        /// The main operation performed during the CSS cascade is "applying a declaration".
        ///
        /// To apply a declaration "decl" to a destination value "destValue" means the following:
        ///     1. If "destValue" is NOT equal to `.undeclared`, do nothing and return.
        ///     2. If "decl" is affected by the CSS 'all' property, then copy the value of the 'all' property into "destValue" and return.
        ///     3. Copy "decl" into "destValue".
        ///
        /// You can also apply an entire declaration block to a destination storage
        /// (where "destination storage" is some arbitrary data structure than can hold cascaded values).
        ///
        /// To apply a declaration block "block" to a destination storage "destStorage" means the following:
        ///     1. For each declaration "decl" within "block", apply "decl" to the corresponding value within "destStorage".
        ///
        /// Declaration blocks must be passed to this function in cascade order.
        pub fn applyDeclBlock(
            storage: *Storage,
            /// The `Database` that `storage` belongs to.
            db: *Database,
            /// The database's allocator.
            allocator: Allocator,
            decls: *const zss.Declarations,
            block: zss.Declarations.Block,
            importance: Importance,
        ) !void {
            // TODO: The 'all' property does not affect some properties
            if (storage.all != null) return;

            if (!storage.rtl_active and decls.hasRtl(block)) try storage.startRtl(db, allocator);
            const block_id = @intFromEnum(block);
            // var()-containing declarations win the fields still undeclared.
            if (decls.pending_map.get(block_id)) |pending| {
                for (pending.items) |pd| {
                    if (pd.importance != importance) continue;
                    const won = storage.undeclaredFields(pd.property, pd.mask);
                    if (won == 0) continue;
                    try storage.appendPending(db, allocator, .{ .property = pd.property, .text = pd.text, .mask = won });
                }
                if (storage.rtl_active) for (pending.items) |pd| {
                    if (pd.importance != importance) continue;
                    const won = storage.undeclaredFieldsRtl(pd.property, pd.mask);
                    if (won == 0) continue;
                    try appendList(db, allocator, &storage.rtl_pending, &.{.{ .property = pd.property, .text = pd.text, .mask = won }});
                };
            }

            if (decls.getAll(block, importance)) |all| storage.all = all;

            var iterator = decls.groupIterator(block, importance);
            while (iterator.next()) |group| {
                const needs_init = !storage.group_map.contains(group);
                const map_value = if (needs_init) storage.group_map.putUninitialized(group) else storage.group_map.getPtrAssertContains(group);

                switch (group) {
                    inline else => |comptime_group| {
                        const CascadedValues = comptime_group.CascadedValues();
                        const cascaded_values: *CascadedValues = switch (comptime canFitWithinUsize(CascadedValues)) {
                            true => blk: {
                                const values: *CascadedValues = @ptrCast(map_value);
                                if (needs_init) values.* = .{};
                                break :blk values;
                            },
                            false => blk: {
                                if (needs_init) {
                                    const values = try Database.Pool.alloc(db, allocator, CascadedValues);
                                    values.* = .{};
                                    map_value.* = @intFromPtr(values);
                                }
                                break :blk @ptrFromInt(map_value.*);
                            },
                        };
                        decls.apply(comptime_group, block, importance, cascaded_values);
                        if (comptime zss.Declarations.isFlowGroup(comptime_group)) if (storage.rtl_active) {
                            decls.applyRtl(comptime_group, block, importance, try storage.rtlGroupValues(db, allocator, comptime_group));
                        };
                    },
                }
            }

            // Custom properties (CSS Variables 1 §2): blocks come in cascade
            // order, so the first declaration of a name wins.
            if (decls.custom_props_map.get(block_id)) |custom_props| {
                for (custom_props.items) |prop| {
                    if (prop.importance != importance) continue;
                    const gop = try storage.custom_properties.getOrPut(allocator, prop.name);
                    if (!gop.found_existing) gop.value_ptr.* = prop.value;
                }
            }
        }

        /// The fields of `property` in `mask` (bits as in
        /// `Declarations.Pending`) that have no cascaded value yet.
        pub fn undeclaredFields(storage: *const Storage, property: zss.property.Property, mask: u32) u32 {
            switch (property) {
                .all => return 0,
                inline else => |p| {
                    var result: u32 = 0;
                    var bit: u5 = 0;
                    inline for (comptime p.affectedFields()) |group_fields| {
                        const values = storage.getPtr(group_fields[0]);
                        inline for (group_fields[1]) |field| {
                            if (mask & (@as(u32, 1) << bit) != 0) {
                                const undeclared = if (values) |v| @field(v, @tagName(field)) == .undeclared else true;
                                if (undeclared) result |= @as(u32, 1) << bit;
                            }
                            bit +%= 1;
                        }
                    }
                    return result;
                },
            }
        }

        /// Set the fields of `property` in `mask` to `value` (`.undeclared`
        /// to let a later block declare them, `.unset` for invalid at
        /// computed-value time); with `only_undeclared` only those that are
        /// undeclared.
        pub fn setFields(storage: *Storage, db: *Database, allocator: Allocator, property: zss.property.Property, mask: u32, comptime value: enum { undeclared, unset }, only_undeclared: bool) !void {
            switch (property) {
                .all => {},
                inline else => |p| {
                    var bit: u5 = 0;
                    inline for (comptime p.affectedFields()) |group_fields| {
                        const values = try storage.groupValues(db, allocator, group_fields[0]);
                        inline for (group_fields[1]) |field| {
                            if (mask & (@as(u32, 1) << bit) != 0) {
                                const dest = &@field(values, @tagName(field));
                                if (!only_undeclared or dest.* == .undeclared) dest.* = switch (value) {
                                    .undeclared => .undeclared,
                                    .unset => .unset,
                                };
                            }
                            bit +%= 1;
                        }
                    }
                },
            }
        }

        /// The cascaded values of `group`, created (all undeclared) if absent.
        fn groupValues(storage: *Storage, db: *Database, allocator: Allocator, comptime group: groups.Tag) !*group.CascadedValues() {
            const needs_init = !storage.group_map.contains(group);
            const map_value = if (needs_init) storage.group_map.putUninitialized(group) else storage.group_map.getPtrAssertContains(group);
            const CascadedValues = group.CascadedValues();
            switch (comptime canFitWithinUsize(CascadedValues)) {
                true => {
                    const values: *CascadedValues = @ptrCast(map_value);
                    if (needs_init) values.* = .{};
                    return values;
                },
                false => {
                    if (needs_init) {
                        const values = try Database.Pool.alloc(db, allocator, CascadedValues);
                        values.* = .{};
                        map_value.* = @intFromPtr(values);
                    }
                    return @ptrFromInt(map_value.*);
                },
            }
        }

        /// Start the `rtl` cascade (`rtl_map`): a copy of the flow-relative groups and
        /// of the pending declarations cascaded so far.
        fn startRtl(storage: *Storage, db: *Database, allocator: Allocator) !void {
            storage.rtl_active = true;
            if (storage.rtl_map == null) {
                storage.rtl_map = try Database.Pool.alloc(db, allocator, Map);
                storage.rtl_map.?.* = .{};
            }
            inline for (comptime std.enums.values(groups.Tag)) |group| {
                if (comptime !zss.Declarations.isFlowGroup(group)) continue;
                if (storage.getPtr(group)) |from| (try storage.rtlGroupValues(db, allocator, group)).* = from.*;
            }
            try appendList(db, allocator, &storage.rtl_pending, storage.pending.items);
        }

        /// The `rtl` cascaded values of flow-relative `group`, created (all undeclared)
        /// if absent.
        pub fn rtlGroupValues(storage: *Storage, db: *Database, allocator: Allocator, comptime group: groups.Tag) !*group.CascadedValues() {
            if (storage.rtl_map == null) {
                storage.rtl_map = try Database.Pool.alloc(db, allocator, Map);
                storage.rtl_map.?.* = .{};
            }
            const map = storage.rtl_map.?;
            const needs_init = !map.contains(group);
            const map_value = if (needs_init) map.putUninitialized(group) else map.getPtrAssertContains(group);
            const CascadedValues = group.CascadedValues();
            switch (comptime canFitWithinUsize(CascadedValues)) {
                true => {
                    const values: *CascadedValues = @ptrCast(map_value);
                    if (needs_init) values.* = .{};
                    return values;
                },
                false => {
                    if (needs_init) {
                        const values = try Database.Pool.alloc(db, allocator, CascadedValues);
                        values.* = .{};
                        map_value.* = @intFromPtr(values);
                    }
                    return @ptrFromInt(map_value.*);
                },
            }
        }

        /// The `rtl` cascaded values of flow-relative `group` (`rtl_map`), or null.
        pub fn getPtrRtl(storage: *const Storage, comptime group: groups.Tag) ?*const group.CascadedValues() {
            const map = storage.rtl_map orelse return null;
            const map_value_ptr = map.getPtrConst(group) orelse return null;
            const CascadedValues = group.CascadedValues();
            return switch (comptime canFitWithinUsize(CascadedValues)) {
                true => @ptrCast(map_value_ptr),
                false => @ptrFromInt(map_value_ptr.*),
            };
        }

        /// The field of `rtl_map` a declaration of `property` sets for `field`: mirrored
        /// when the property is flow-relative.
        fn rtlField(comptime property: zss.property.Property, comptime group: groups.Tag, comptime field: group.FieldEnum()) group.FieldEnum() {
            @setEvalBranchQuota(1_000_000);
            return if (comptime zss.property.isFlowRelative(property)) zss.Declarations.flipField(group, field) else field;
        }

        /// `undeclaredFields` in the `rtl` cascade: of the flow-relative groups only
        /// (the others are the same in both).
        pub fn undeclaredFieldsRtl(storage: *const Storage, property: zss.property.Property, mask: u32) u32 {
            switch (property) {
                .all => return 0,
                inline else => |p| {
                    var result: u32 = 0;
                    var bit: u5 = 0;
                    inline for (comptime p.affectedFields()) |group_fields| {
                        const group = group_fields[0];
                        const values = storage.getPtrRtl(group);
                        inline for (group_fields[1]) |field| {
                            if (comptime zss.Declarations.isFlowGroup(group)) if (mask & (@as(u32, 1) << bit) != 0) {
                                const undeclared = if (values) |v| @field(v, @tagName(rtlField(p, group, field))) == .undeclared else true;
                                if (undeclared) result |= @as(u32, 1) << bit;
                            };
                            bit +%= 1;
                        }
                    }
                    return result;
                },
            }
        }

        /// `setFields` in the `rtl` cascade (flow-relative groups only).
        pub fn setFieldsRtl(storage: *Storage, db: *Database, allocator: Allocator, property: zss.property.Property, mask: u32, comptime value: enum { undeclared, unset }, only_undeclared: bool) !void {
            switch (property) {
                .all => {},
                inline else => |p| {
                    var bit: u5 = 0;
                    inline for (comptime p.affectedFields()) |group_fields| {
                        const group = group_fields[0];
                        inline for (group_fields[1]) |field| {
                            if (comptime zss.Declarations.isFlowGroup(group)) if (mask & (@as(u32, 1) << bit) != 0) {
                                const values = try storage.rtlGroupValues(db, allocator, group);
                                const dest = &@field(values, @tagName(rtlField(p, group, field)));
                                if (!only_undeclared or dest.* == .undeclared) dest.* = switch (value) {
                                    .undeclared => .undeclared,
                                    .unset => .unset,
                                };
                            };
                            bit +%= 1;
                        }
                    }
                },
            }
        }

        /// The flow-relative groups of `block` applied to `rtl_map` only (a pending
        /// declaration's substituted block, `zss.custom_properties`).
        pub fn applyDeclBlockRtl(storage: *Storage, db: *Database, allocator: Allocator, decls: *const zss.Declarations, block: zss.Declarations.Block, importance: Importance) !void {
            var iterator = decls.groupIterator(block, importance);
            while (iterator.next()) |group| switch (group) {
                inline else => |g| if (comptime zss.Declarations.isFlowGroup(g)) {
                    decls.applyRtl(g, block, importance, try storage.rtlGroupValues(db, allocator, g));
                },
            };
        }

        /// If there is a cascaded value for the value group `group`, returns a pointer to it. Otherwise returns `null`.
        pub fn getPtr(storage: *const Storage, comptime group: groups.Tag) ?*const group.CascadedValues() {
            const map_value_ptr = storage.group_map.getPtrConst(group) orelse return null;
            const CascadedValues = group.CascadedValues();
            return switch (comptime canFitWithinUsize(CascadedValues)) {
                true => @ptrCast(map_value_ptr),
                false => @ptrFromInt(map_value_ptr.*),
            };
        }

        /// Give `storage` (which has none for `group`) a copy of `src`'s cascaded
        /// values of `group`; returns the copy, or null when `src` has none.
        pub fn copyGroup(storage: *Storage, db: *Database, allocator: Allocator, src: *const Storage, comptime group: groups.Tag) !?*group.CascadedValues() {
            const from = src.getPtr(group) orelse return null;
            const CascadedValues = group.CascadedValues();
            const map_value = storage.group_map.putUninitialized(group);
            switch (comptime canFitWithinUsize(CascadedValues)) {
                true => {
                    const values: *CascadedValues = @ptrCast(map_value);
                    values.* = from.*;
                    return values;
                },
                false => {
                    const values = try Database.Pool.alloc(db, allocator, CascadedValues);
                    values.* = from.*;
                    map_value.* = @intFromPtr(values);
                    return values;
                },
            }
        }

        pub fn canFitWithinUsize(comptime T: type) bool {
            return (@alignOf(T) <= @alignOf(usize) and @sizeOf(T) <= @sizeOf(usize));
        }

        /// Return to the pool the group structs `storage` holds (what a restyle
        /// replaces), emptying the maps: the caller then applies the new
        /// declaration blocks.
        pub fn releaseGroups(storage: *Storage, db: *Database, allocator: Allocator) !void {
            inline for (.{&storage.group_map}) |map| {
                inline for (comptime std.enums.values(groups.Tag)) |tag| {
                    if (map.getPtr(tag)) |value| {
                        const CascadedValues = tag.CascadedValues();
                        if (comptime !canFitWithinUsize(CascadedValues)) {
                            try Database.Pool.free(db, allocator, @as(*CascadedValues, @ptrFromInt(value.*)));
                        }
                    }
                }
                map.* = .{};
            }
            if (storage.rtl_map) |map| {
                inline for (comptime std.enums.values(groups.Tag)) |tag| {
                    if (map.getPtr(tag)) |value| {
                        const CascadedValues = tag.CascadedValues();
                        if (comptime !canFitWithinUsize(CascadedValues)) {
                            try Database.Pool.free(db, allocator, @as(*CascadedValues, @ptrFromInt(value.*)));
                        }
                    }
                }
                map.* = .{};
                try Database.Pool.free(db, allocator, map);
                storage.rtl_map = null;
            }
            storage.rtl_active = false;
        }

        /// Return to the pool everything `storage` holds (what a restyle
        /// replaces): its group structs and its pending lists' buffers.
        pub fn release(storage: *Storage, db: *Database, allocator: Allocator) !void {
            try releaseGroups(storage, db, allocator);
            try releaseList(db, allocator, &storage.pending);
            try releaseList(db, allocator, &storage.rtl_pending);
        }

        /// Return a pending list's buffer to the pool.
        pub fn releaseList(db: *Database, allocator: Allocator, list: *std.ArrayListUnmanaged(PendingValue)) !void {
            if (list.capacity != 0) try Database.Pool.freeSlice(db, allocator, list.allocatedSlice());
            list.* = .{};
        }

        /// Append to a pending list: its buffer grows from the pool, and the
        /// old one goes back there (the list's holders keep none).
        fn appendList(db: *Database, allocator: Allocator, list: *std.ArrayListUnmanaged(PendingValue), values: []const PendingValue) !void {
            const needed = list.items.len + values.len;
            if (needed > list.capacity) {
                var capacity: usize = if (list.capacity == 0) 8 else list.capacity;
                while (capacity < needed) capacity += capacity / 2 + 1;
                const new = try Database.Pool.allocSlice(db, allocator, PendingValue, capacity);
                @memcpy(new[0..list.items.len], list.items);
                if (list.capacity != 0) try Database.Pool.freeSlice(db, allocator, list.allocatedSlice());
                list.items = new[0..list.items.len];
                list.capacity = capacity;
            }
            list.appendSliceAssumeCapacity(values);
        }

        fn appendPending(storage: *Storage, db: *Database, allocator: Allocator, value: PendingValue) !void {
            try appendList(db, allocator, &storage.pending, &.{value});
        }

        pub fn reset(storage: *Storage) void {
            storage.pending = .{};
            storage.rtl_pending = .{};
            // Its block: `releaseGroups` before this (returns it to the pool).
            storage.rtl_map = null;
            storage.rtl_active = false;
            storage.computed_custom = null;
            storage.custom_properties.clearRetainingCapacity();
            storage.group_map = .{}; // its structs: `releaseGroups` before this
            storage.all = null;
        }
    };
};

pub const SelectorKey = union(enum) {
    id: Environment.IdName,
    class: Environment.ClassName,
    type_name: Environment.TypeName,
    universal,
    /// The compound's only constraint is a non-negated `:root` (Selectors 4 §13.1):
    /// the root element alone matches it.
    root,
};

/// The key of a complex selector's rightmost compound: what an element must have
/// to match it (`Targets`). A host that appends a style sheet uses it to find the
/// elements new or removed rules can restyle.
pub fn extractRightmostKey(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) SelectorKey {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing_idx].trailing;
    const start = trailing.compound_selector_start;
    const end = last_trailing_idx;

    var found_id: ?Environment.IdName = null;
    var found_class: ?Environment.ClassName = null;
    var found_type: ?Environment.TypeName = null;
    var found_root = false;

    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            // Negated and relative selectors put no requirement on this element.
            inline .not, .has => |_, tag| {
                idx += 1;
                idx = selectors.nestedListEnd(data, selectors.nestedList(data[idx], tag)) - 1;
            },
            .has_anchor => {},
            .id => {
                idx += 1;
                found_id = data[idx].id_selector;
            },
            .class => {
                idx += 1;
                if (found_class == null) found_class = data[idx].class_selector;
            },
            .type => {
                idx += 1;
                const et = data[idx].type_selector;
                if (et.name != .any and et.name != .anonymous) found_type = et.name;
            },
            .attribute => |op_case| {
                idx += 1; // skip attribute_selector
                if (op_case != null) idx += 1; // skip attribute_selector_value
            },
            .pseudo_class => {
                idx += 1;
                if (data[idx].pseudo_class_selector == .root) found_root = true;
                idx += selectors.pseudoClassPayload(data[idx].pseudo_class_selector);
            },
            .pseudo_element => {
                idx += 1;
            },
            .is => {
                idx += 1;
                const list = data[idx].is_selector_list;
                if (list.count == 1) {
                    const nested_key = extractRightmostKey(data, list.start);
                    switch (nested_key) {
                        .id => |id| {
                            if (found_id == null) found_id = id;
                        },
                        .class => |cls| {
                            if (found_class == null) found_class = cls;
                        },
                        .type_name => |tn| {
                            if (found_type == null) found_type = tn;
                        },
                        .universal, .root => {},
                    }
                }
                var skip_idx = list.start;
                for (0..list.count) |_| {
                    skip_idx = data[skip_idx].next_complex_selector;
                }
                idx = skip_idx - 1;
            },
            .where => {
                idx += 1;
                const list = data[idx].where_selector_list;
                if (list.count == 1) {
                    const nested_key = extractRightmostKey(data, list.start);
                    switch (nested_key) {
                        .id => |id| {
                            if (found_id == null) found_id = id;
                        },
                        .class => |cls| {
                            if (found_class == null) found_class = cls;
                        },
                        .type_name => |tn| {
                            if (found_type == null) found_type = tn;
                        },
                        .universal, .root => {},
                    }
                }
                var skip_idx = list.start;
                for (0..list.count) |_| {
                    skip_idx = data[skip_idx].next_complex_selector;
                }
                idx = skip_idx - 1;
            },
        }
    }

    if (found_id) |id| return .{ .id = id };
    if (found_class) |cls| return .{ .class = cls };
    if (found_type) |tn| return .{ .type_name = tn };
    if (found_root) return .root;
    return .universal;
}

const PseudoTag = enum(u3) { none, before, after, marker, placeholder, slotted, unrecognized };
const SelectorEntry = struct {
    selector: selectors.Data.ListIndex,
    block: Block,
    source_order: u32,
    pseudo: PseudoTag,
    fast_match: bool,
    importance: Importance,
    ancestor_hashes: ?AncestorHashes,
    alt_ancestor_hashes: ?[]const AncestorHashes = null,
    /// The rule's `@container` condition (0: none), see `Source.SelectorBlock`.
    condition: zss.containers.Condition.Id = 0,

    /// Whether the entry's `@container` condition holds for `node`.
    fn conditionHolds(entry: *const SelectorEntry, env: *const Environment, source: *const Source, node: Environment.NodeId, allocator: Allocator) bool {
        if (entry.condition == 0) return true;
        return zss.containers.holds(env, source.container_conditions.items, entry.condition, node, entry.pseudo == .before or entry.pseudo == .after or entry.pseudo == .marker or entry.pseudo == .placeholder, allocator);
    }
};

const BLOOM_SIZE = 256;
const AncestorBloom = struct {
    counts: [BLOOM_SIZE]u8 = [_]u8{0} ** BLOOM_SIZE,

    fn hash1(val: u32) u8 {
        return @truncate(val);
    }
    fn hash2(val: u32) u8 {
        return @truncate(val >> 8);
    }
    fn addVal(self: *AncestorBloom, val: u32) void {
        self.counts[hash1(val)] +|= 1;
        self.counts[hash2(val)] +|= 1;
    }
    fn removeVal(self: *AncestorBloom, val: u32) void {
        self.counts[hash1(val)] -|= 1;
        self.counts[hash2(val)] -|= 1;
    }
    fn mightContain(self: *const AncestorBloom, val: u32) bool {
        return self.counts[hash1(val)] > 0 and self.counts[hash2(val)] > 0;
    }

    fn addNode(self: *AncestorBloom, env: *const Environment, node: Environment.NodeId) void {
        const element_type = env.getNodeProperty(.type, node);
        if (element_type.name != .any and element_type.name != .anonymous)
            self.addVal(@intFromEnum(element_type.name));
        if (env.nodes_to_classes.get(node)) |classes| {
            for (classes) |cls| self.addVal(@intFromEnum(cls));
        }
        if (env.nodes_to_ids.get(node)) |id| self.addVal(@intFromEnum(id));
    }

    fn removeNode(self: *AncestorBloom, env: *const Environment, node: Environment.NodeId) void {
        const element_type = env.getNodeProperty(.type, node);
        if (element_type.name != .any and element_type.name != .anonymous)
            self.removeVal(@intFromEnum(element_type.name));
        if (env.nodes_to_classes.get(node)) |classes| {
            for (classes) |cls| self.removeVal(@intFromEnum(cls));
        }
        if (env.nodes_to_ids.get(node)) |id| self.removeVal(@intFromEnum(id));
    }
};

const MAX_ANCESTOR_HASHES = 4;
const AncestorHashes = struct {
    hashes: [MAX_ANCESTOR_HASHES]u32 = undefined,
    len: u8 = 0,

    fn add(self: *AncestorHashes, val: u32) void {
        if (self.len < MAX_ANCESTOR_HASHES) {
            self.hashes[self.len] = val;
            self.len += 1;
        }
    }

    fn mightMatchBloom(self: *const AncestorHashes, bloom: *const AncestorBloom) bool {
        for (self.hashes[0..self.len]) |h| {
            if (!bloom.mightContain(h)) return false;
        }
        return true;
    }
};

fn canMatchStatic(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) bool {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    var trailing_idx = last_trailing_idx;
    while (true) {
        const trailing = data[trailing_idx].trailing;
        const start = trailing.compound_selector_start;
        if (!compoundCanMatchStatic(data, start, trailing_idx)) return false;
        if (start <= complex_selector_index + 1) break;
        trailing_idx = start - 1;
    }
    return true;
}

/// True if the selector's verdict for its subject element can differ between
/// siblings that share type, classes, attributes and parent: a structural
/// pseudo-class or `:empty` in the rightmost compound, or a sibling
/// combinator directly to its left. Position-dependence in ancestor compounds
/// is shared by all siblings (they have the same ancestors) and so is fine.
fn rightmostCompoundIsPositional(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) bool {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing_idx].trailing;
    const start = trailing.compound_selector_start;
    if (start > complex_selector_index + 1) {
        switch (data[start - 1].trailing.combinator) {
            .next_sibling, .subsequent_sibling => return true,
            else => {},
        }
    }
    return compoundIsPositional(data, start, last_trailing_idx);
}

/// True if the rightmost compound's verdict depends on host-owned element
/// state (`:checked`, `:enabled`, `:disabled`), which two elements with equal
/// type, classes and attributes may still differ in — the L1 sibling key must
/// then carry the state (`elementStateBits`).
/// Whether the rightmost compound of the complex selector holds `:host`.
fn rightmostCompoundHasHost(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) bool {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    var idx = data[last_trailing_idx].trailing.compound_selector_start;
    while (idx < last_trailing_idx) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .has, .has_anchor => {
                if (data[idx].simple_selector_tag == .has) {
                    idx += 1;
                    idx = selectors.nestedListEnd(data, data[idx].has_selector_list) - 1;
                }
            },
            .pseudo_class => {
                idx += 1;
                const pc = data[idx].pseudo_class_selector;
                if (pc == .host) return true;
                idx += selectors.pseudoClassPayload(pc);
            },
            .type, .id, .class, .pseudo_element => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            inline .is, .where, .not => |_, tag| {
                idx += 1;
                const list = selectors.nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| sel_idx = data[sel_idx].next_complex_selector;
                idx = sel_idx - 1;
            },
        }
    }
    return false;
}

fn rightmostCompoundHasElementState(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) bool {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const start = data[last_trailing_idx].trailing.compound_selector_start;
    var idx = start;
    while (idx < last_trailing_idx) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .has, .has_anchor => {
                // The :has() argument describes other elements; siblings never
                // share a verdict through it (see compoundIsPositional).
                if (data[idx].simple_selector_tag == .has) {
                    idx += 1;
                    idx = selectors.nestedListEnd(data, data[idx].has_selector_list) - 1;
                }
            },
            .pseudo_class => {
                idx += 1;
                const pc = data[idx].pseudo_class_selector;
                switch (pc) {
                    .checked, .enabled, .disabled, .hover, .active, .focus, .focus_within, .focus_visible, .target, .indeterminate, .placeholder_shown, .valid, .invalid, .in_range, .out_of_range => return true,
                    else => {},
                }
                idx += selectors.pseudoClassPayload(pc);
            },
            .type, .id, .class, .pseudo_element => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            inline .is, .where, .not => |_, tag| {
                idx += 1;
                const list = selectors.nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| {
                    if (rightmostCompoundHasElementState(data, sel_idx)) return true;
                    sel_idx = data[sel_idx].next_complex_selector;
                }
                idx = sel_idx - 1;
            },
        }
    }
    return false;
}

/// True if the rightmost compound uses a constraint-validation pseudo-class
/// (`:valid`, `:invalid`, `:in-range`, `:out-of-range`). Answering them
/// costs the host a script call per control, so the sharing key only
/// carries them for sheets that use them (`elementStateBits`).
fn rightmostCompoundHasConstraintState(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) bool {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const start = data[last_trailing_idx].trailing.compound_selector_start;
    var idx = start;
    while (idx < last_trailing_idx) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .has, .has_anchor => {
                if (data[idx].simple_selector_tag == .has) {
                    idx += 1;
                    idx = selectors.nestedListEnd(data, data[idx].has_selector_list) - 1;
                }
            },
            .pseudo_class => {
                idx += 1;
                const pc = data[idx].pseudo_class_selector;
                switch (pc) {
                    .valid, .invalid, .in_range, .out_of_range => return true,
                    else => {},
                }
                idx += selectors.pseudoClassPayload(pc);
            },
            .type, .id, .class, .pseudo_element => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            inline .is, .where, .not => |_, tag| {
                idx += 1;
                const list = selectors.nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| {
                    if (rightmostCompoundHasConstraintState(data, sel_idx)) return true;
                    sel_idx = data[sel_idx].next_complex_selector;
                }
                idx = sel_idx - 1;
            },
        }
    }
    return false;
}

/// What the state pseudo-classes can observe about an element. Only form
/// controls can carry control state (`:enabled`/`:disabled` are gated on
/// `isFormElement`, `:checked` on input/option, `:placeholder-shown` on text
/// controls), so every other element gets a constant without asking the host
/// — the host's answer for `.disabled` walks the ancestor chain (disabled
/// fieldsets), which must not be paid per element.
fn elementStateBits(env: *const Environment, node: Environment.NodeId, constraint: bool) u64 {
    const stateful = inline for (.{ "input", "button", "select", "textarea", "fieldset", "option", "optgroup", "form" }) |tag| {
        if (env.nodeTagEql(node, tag)) break true;
    } else false;
    var bits: u64 = 0;
    // Every element can be hovered, active, focused, contain focus or be
    // the URL's target.
    if (env.nodeState(node, .hover)) bits |= 8;
    if (env.nodeState(node, .active)) bits |= 16;
    if (env.nodeState(node, .focus)) bits |= 32;
    if (env.nodeState(node, .focus_within)) bits |= 64;
    if (env.nodeState(node, .focus_visible)) bits |= 128;
    if (env.nodeState(node, .target)) bits |= 256;
    if (stateful) {
        if (env.nodeState(node, .checked)) bits |= 1;
        if (env.nodeState(node, .selected)) bits |= 2;
        if (env.nodeState(node, .disabled)) bits |= 4;
        if (env.nodeState(node, .indeterminate)) bits |= 512;
        if (env.nodeState(node, .placeholder_shown)) bits |= 1024;
        if (constraint) {
            if (env.nodeState(node, .valid)) bits |= 2048;
            if (env.nodeState(node, .invalid)) bits |= 4096;
            if (env.nodeState(node, .in_range)) bits |= 8192;
            if (env.nodeState(node, .out_of_range)) bits |= 16384;
        }
    }
    return bits;
}

/// True if the rightmost compound's verdict is the same for every element of
/// the same type and classes: no attribute selectors, and no pseudo-class
/// beyond the ones that are constant per type (`:root`, `:link`) or never
/// match (`:visited`). Such selectors may be shared through the L2 cache.
fn rightmostCompoundIsSelfInvariant(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) bool {
    if (rightmostCompoundIsPositional(data, complex_selector_index)) return false;
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const start = data[last_trailing_idx].trailing.compound_selector_start;
    var idx = start;
    while (idx < last_trailing_idx) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .has, .has_anchor => return false,
            .pseudo_class => {
                idx += 1;
                const pc = data[idx].pseudo_class_selector;
                switch (pc) {
                    .root, .link, .visited, .unrecognized => {},
                    else => return false,
                }
                idx += selectors.pseudoClassPayload(pc);
            },
            .attribute => return false,
            .type, .id, .class, .pseudo_element => idx += 1,
            inline .is, .where, .not => |_, tag| {
                idx += 1;
                const list = selectors.nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| {
                    if (!rightmostCompoundIsSelfInvariant(data, sel_idx)) return false;
                    sel_idx = data[sel_idx].next_complex_selector;
                }
                idx = sel_idx - 1;
            },
        }
    }
    return true;
}

fn compoundIsPositional(data: []const selectors.Data, start: selectors.Data.ListIndex, end: selectors.Data.ListIndex) bool {
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            // :has() looks at descendants and following siblings, which differ
            // between siblings like their position does.
            .has, .has_anchor => return true,
            .pseudo_class => {
                idx += 1;
                const pc = data[idx].pseudo_class_selector;
                switch (pc) {
                    .first_child, .last_child, .only_child, .first_of_type, .last_of_type, .only_of_type, .nth_child, .nth_last_child, .nth_of_type, .nth_last_of_type, .empty => return true,
                    else => {},
                }
                idx += selectors.pseudoClassPayload(pc);
            },
            .type, .id, .class, .pseudo_element => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            inline .is, .where, .not => |_, tag| {
                idx += 1;
                const list = selectors.nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| {
                    // The nested selector's subject is this same element.
                    if (rightmostCompoundIsPositional(data, sel_idx)) return true;
                    sel_idx = data[sel_idx].next_complex_selector;
                }
                idx = sel_idx - 1;
            },
        }
    }
    return false;
}

/// What the positional pseudo-classes can observe about an element: its
/// index among its element siblings and among same-type siblings, from both
/// ends, and whether it is `:empty`.
fn positionalFacts(env: *const Environment, node: Environment.NodeId) [5]u64 {
    const my_type = env.getNodeProperty(.type, node);
    var prev: u64 = 0;
    var prev_same: u64 = 0;
    var next: u64 = 0;
    var next_same: u64 = 0;
    var sib = node.previousSibling(env);
    while (sib) |s| : (sib = s.previousSibling(env)) {
        if (env.getNodeProperty(.category, s) != .element) continue;
        prev += 1;
        const t = env.getNodeProperty(.type, s);
        if (t.namespace == my_type.namespace and t.name == my_type.name) prev_same += 1;
    }
    sib = node.nextSibling(env);
    while (sib) |s| : (sib = s.nextSibling(env)) {
        if (env.getNodeProperty(.category, s) != .element) continue;
        next += 1;
        const t = env.getNodeProperty(.type, s);
        if (t.namespace == my_type.namespace and t.name == my_type.name) next_same += 1;
    }
    var non_empty: u64 = 0;
    var child = node.firstChild(env);
    while (child) |ch| : (child = ch.nextSibling(env)) {
        switch (env.getNodeProperty(.category, ch)) {
            .element => non_empty = 1,
            .text => if (env.getText(env.getNodeProperty(.text, ch)).len > 0) {
                non_empty = 1;
            },
        }
        if (non_empty == 1) break;
    }
    return .{ prev, prev_same, next, next_same, non_empty };
}

/// What the style sharing caches of `runCascade` must find equal in two elements
/// before one is given the other's matched rules. The caches are keyed by a hash
/// of these facts; a hash only picks the bucket — two elements whose hashes
/// collide (an `a.x` and a `div.y` whose type and class ids differ by the same
/// multiple) must not share, so every hit compares the facts themselves.
const SharingFacts = struct {
    /// The element the cached verdict was computed for.
    node: Environment.NodeId,
    /// Its sibling position facts (zero when no selector reads them).
    position: [5]u64,
    /// Its element state bits (zero when no selector reads them).
    state: u64,
};

/// Same element type and the same class list: the L2 (cross-parent) sharing
/// condition, under which the element-only selectors answer alike.
fn sameTypeAndClasses(env: *const Environment, a: Environment.NodeId, b: Environment.NodeId) bool {
    const ta = env.getNodeProperty(.type, a);
    const tb = env.getNodeProperty(.type, b);
    if (ta.name != tb.name or ta.namespace != tb.namespace) return false;
    const ca: []const Environment.ClassName = env.nodes_to_classes.get(a) orelse &.{};
    const cb: []const Environment.ClassName = env.nodes_to_classes.get(b) orelse &.{};
    return std.mem.eql(Environment.ClassName, ca, cb);
}

/// The attributes `relevant` says a selector can read, in document order, are
/// the same names, namespaces and values in `a` and `b`.
fn sameReadAttributes(env: *const Environment, a: Environment.NodeId, b: Environment.NodeId, ctx: anytype, rule_index: anytype) bool {
    const aa: []const Environment.NodeAttribute = env.nodes_to_attributes.get(a) orelse &.{};
    const ab: []const Environment.NodeAttribute = env.nodes_to_attributes.get(b) orelse &.{};
    var i: usize = 0;
    var j: usize = 0;
    while (true) {
        while (i < aa.len and !(rule_index.tested_attributes.contains(aa[i].name) or ctx.readByPseudoClasses(aa[i].name))) i += 1;
        while (j < ab.len and !(rule_index.tested_attributes.contains(ab[j].name) or ctx.readByPseudoClasses(ab[j].name))) j += 1;
        if (i == aa.len or j == ab.len) return i == aa.len and j == ab.len;
        if (aa[i].name != ab[j].name or aa[i].value != ab[j].value or aa[i].namespace != ab[j].namespace) return false;
        i += 1;
        j += 1;
    }
}

fn hashFacts(position: [5]u64, state: u64) u64 {
    var h: u64 = 0x9e3779b97f4a7c15;
    inline for (0..5) |k| h = (h ^ position[k]) *% 0x100000001b3;
    return h ^ ((state +% 1) *% 0xd6e8feb86659fd93);
}

fn compoundCanMatchStatic(data: []const selectors.Data, start: selectors.Data.ListIndex, end: selectors.Data.ListIndex) bool {
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            inline .not, .has => |_, tag| {
                idx += 1;
                idx = selectors.nestedListEnd(data, selectors.nestedList(data[idx], tag)) - 1;
            },
            .has_anchor => {},
            .pseudo_class => {
                idx += 1;
                switch (data[idx].pseudo_class_selector) {
                    // `:visited` never matches (no history); an unrecognized
                    // pseudo-class matches nothing. The user-action
                    // pseudo-classes are answered by the host's element-state
                    // hook, so their rules stay in the index.
                    .visited, .unrecognized => return false,
                    else => {},
                }
                idx += selectors.pseudoClassPayload(data[idx].pseudo_class_selector);
            },
            .type, .id, .class, .pseudo_element => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            .is => {
                idx += 1;
                const list = data[idx].is_selector_list;
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
            .where => {
                idx += 1;
                const list = data[idx].where_selector_list;
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
        }
    }
    return true;
}

fn isFastMatch(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex, key: SelectorKey) bool {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing_idx].trailing;
    if (trailing.compound_selector_start != complex_selector_index + 1) return false;
    const start = trailing.compound_selector_start;
    const end = last_trailing_idx;
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .type => {
                idx += 1;
                const et = data[idx].type_selector;
                // A namespace prefix other than `*|` is a test of its own
                // (Selectors 4 §5.2): the key holds the local name only.
                if (et.namespace != .any) return false;
                switch (key) {
                    .type_name => |tn| if (et.name == tn) continue,
                    else => {},
                }
                if (et.name != .any and et.name != .anonymous) return false;
            },
            .class => {
                idx += 1;
                switch (key) {
                    .class => |cls| if (data[idx].class_selector == cls) continue,
                    else => {},
                }
                return false;
            },
            .id => {
                idx += 1;
                switch (key) {
                    .id => |id_name| if (data[idx].id_selector == id_name) continue,
                    else => {},
                }
                return false;
            },
            .is => {
                idx += 1;
                const list = data[idx].is_selector_list;
                if (list.count != 1) return false;
                if (!isFastMatch(data, list.start, key)) return false;
                const skip_idx: selectors.Data.ListIndex = data[list.start].next_complex_selector;
                idx = skip_idx - 1;
            },
            .where => {
                idx += 1;
                const list = data[idx].where_selector_list;
                if (list.count != 1) return false;
                if (!isFastMatch(data, list.start, key)) return false;
                const skip_idx: selectors.Data.ListIndex = data[list.start].next_complex_selector;
                idx = skip_idx - 1;
            },
            else => return false,
        }
    }
    return true;
}

/// Collect the class/type/id hashes of the compounds of a complex selector that are of
/// its subject or of the subject's ancestors (`collectAllHashes`).
/// Used to intersect requirements across :where/:is alternatives.
const MAX_COLLECTED_HASHES = 16;
const CollectedHashes = struct {
    buf: [MAX_COLLECTED_HASHES]u32 = undefined,
    len: u8 = 0,

    fn add(self: *CollectedHashes, val: u32) void {
        if (self.len < MAX_COLLECTED_HASHES) {
            self.buf[self.len] = val;
            self.len += 1;
        }
    }
    fn contains(self: *const CollectedHashes, val: u32) bool {
        for (self.buf[0..self.len]) |h| {
            if (h == val) return true;
        }
        return false;
    }
};

fn collectAllHashes(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) CollectedHashes {
    var result = CollectedHashes{};
    const next_complex = data[complex_selector_index].next_complex_selector;
    var trailing_idx = next_complex - 1;
    while (true) {
        const trailing = data[trailing_idx].trailing;
        const start = trailing.compound_selector_start;
        // A compound left of `+` / `~` is of a sibling of the selector's subject (or of
        // one of its ancestors), not of an ancestor: `:where(.d + .a) .c` asks for no
        // ancestor with class `d`. (The compounds further left, behind a descendant or
        // child combinator, are ancestors again: a sibling's ancestors are the subject's.)
        const of_sibling = trailing_idx != next_complex - 1 and switch (trailing.combinator) {
            .next_sibling, .subsequent_sibling => true,
            else => false,
        };
        var idx = if (of_sibling) trailing_idx else start;
        while (idx < trailing_idx) : (idx += 1) {
            switch (data[idx].simple_selector_tag) {
                // Negated and relative selectors put no requirement on this element.
                inline .not, .has => |_, tag| {
                    idx += 1;
                    idx = selectors.nestedListEnd(data, selectors.nestedList(data[idx], tag)) - 1;
                },
                .has_anchor => {},
                .type => {
                    idx += 1;
                    const et = data[idx].type_selector;
                    if (et.name != .any and et.name != .anonymous)
                        result.add(@intFromEnum(et.name));
                },
                .class => {
                    idx += 1;
                    result.add(@intFromEnum(data[idx].class_selector));
                },
                .id => {
                    idx += 1;
                    result.add(@intFromEnum(data[idx].id_selector));
                },
                .attribute => |op_case| {
                    idx += 1;
                    if (op_case != null) idx += 1;
                },
                .pseudo_element => idx += 1,
                .pseudo_class => idx += 1 + selectors.pseudoClassPayload(data[idx + 1].pseudo_class_selector),
                .is => {
                    idx += 1;
                    const list = data[idx].is_selector_list;
                    var skip_idx = list.start;
                    for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                    idx = skip_idx - 1;
                },
                .where => {
                    idx += 1;
                    const list = data[idx].where_selector_list;
                    var skip_idx = list.start;
                    for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                    idx = skip_idx - 1;
                },
            }
        }
        if (start <= complex_selector_index + 1) break;
        trailing_idx = start - 1;
    }
    return result;
}

/// For :where/:is with multiple alternatives, find hashes common to ALL alternatives.
fn extractCommonHashesFromSelectorList(data: []const selectors.Data, list_start: selectors.Data.ListIndex, list_count: usize, hashes: *AncestorHashes) void {
    if (list_count == 0) return;
    // Collect hashes from first alternative
    const first_hashes = collectAllHashes(data, list_start);
    if (first_hashes.len == 0) return;

    // Check each hash from first alt against all other alternatives
    const alt_idx = data[list_start].next_complex_selector;
    for (first_hashes.buf[0..first_hashes.len]) |h| {
        var common = true;
        var check_idx = alt_idx;
        for (1..list_count) |_| {
            const alt_hashes = collectAllHashes(data, check_idx);
            if (!alt_hashes.contains(h)) {
                common = false;
                break;
            }
            check_idx = data[check_idx].next_complex_selector;
        }
        if (common) hashes.add(h);
    }
}

fn extractAncestorHashes(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) ?AncestorHashes {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing_idx].trailing;
    if (trailing.compound_selector_start == complex_selector_index + 1) {
        return extractAncestorHashesFromWrappedPseudo(data, complex_selector_index);
    }
    var hashes = AncestorHashes{};
    var ti = trailing.compound_selector_start - 1;
    while (ti > complex_selector_index) {
        const t = data[ti].trailing;
        switch (t.combinator) {
            .descendant, .child => {
                const start = t.compound_selector_start;
                const end = ti;
                var idx = start;
                while (idx < end) : (idx += 1) {
                    switch (data[idx].simple_selector_tag) {
                        // Negated and relative selectors put no requirement on this element.
                        inline .not, .has => |_, tag| {
                            idx += 1;
                            idx = selectors.nestedListEnd(data, selectors.nestedList(data[idx], tag)) - 1;
                        },
                        .has_anchor => {},
                        .type => {
                            idx += 1;
                            const et = data[idx].type_selector;
                            if (et.name != .any and et.name != .anonymous)
                                hashes.add(@intFromEnum(et.name));
                        },
                        .class => {
                            idx += 1;
                            hashes.add(@intFromEnum(data[idx].class_selector));
                        },
                        .id => {
                            idx += 1;
                            hashes.add(@intFromEnum(data[idx].id_selector));
                        },
                        .attribute => |op_case| {
                            idx += 1;
                            if (op_case != null) idx += 1;
                        },
                        .pseudo_class => {
                            idx += 1;
                            idx += selectors.pseudoClassPayload(data[idx].pseudo_class_selector);
                        },
                        .pseudo_element => idx += 1,
                        .is => {
                            idx += 1;
                            const list = data[idx].is_selector_list;
                            if (list.count == 1) {
                                const nested = collectAllHashes(data, list.start);
                                for (nested.buf[0..nested.len]) |h| hashes.add(h);
                            } else if (list.count >= 2) {
                                extractCommonHashesFromSelectorList(data, list.start, list.count, &hashes);
                            }
                            var skip_idx = list.start;
                            for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                            idx = skip_idx - 1;
                        },
                        .where => {
                            idx += 1;
                            const list = data[idx].where_selector_list;
                            if (list.count == 1) {
                                const nested = collectAllHashes(data, list.start);
                                for (nested.buf[0..nested.len]) |h| hashes.add(h);
                            } else if (list.count >= 2) {
                                extractCommonHashesFromSelectorList(data, list.start, list.count, &hashes);
                            }
                            var skip_idx = list.start;
                            for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                            idx = skip_idx - 1;
                        },
                    }
                }
            },
            else => {},
        }
        if (t.compound_selector_start <= complex_selector_index + 1) break;
        ti = t.compound_selector_start - 1;
    }
    if (hashes.len == 0) return null;
    return hashes;
}

fn extractAncestorHashesFromWrappedPseudo(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) ?AncestorHashes {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing_idx].trailing;
    const start = trailing.compound_selector_start;
    const end = last_trailing_idx;
    var hashes = AncestorHashes{};
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            // Negated and relative selectors put no requirement on this element.
            inline .not, .has => |_, tag| {
                idx += 1;
                idx = selectors.nestedListEnd(data, selectors.nestedList(data[idx], tag)) - 1;
            },
            .has_anchor => {},
            .is => {
                idx += 1;
                const list = data[idx].is_selector_list;
                if (list.count == 1) return extractAncestorHashes(data, list.start);
                if (list.count >= 2) {
                    extractCommonHashesFromSelectorList(data, list.start, list.count, &hashes);
                }
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
            .where => {
                idx += 1;
                const list = data[idx].where_selector_list;
                if (list.count == 1) return extractAncestorHashes(data, list.start);
                if (list.count >= 2) {
                    extractCommonHashesFromSelectorList(data, list.start, list.count, &hashes);
                }
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
            .type, .class, .id, .pseudo_element => idx += 1,
            .pseudo_class => idx += 1 + selectors.pseudoClassPayload(data[idx + 1].pseudo_class_selector),
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
        }
    }
    if (hashes.len > 0) return hashes;
    return null;
}

const MAX_ALT_HASHES = 8;

fn extractAltAncestorHashes(
    data: []const selectors.Data,
    complex_selector_index: selectors.Data.ListIndex,
    alloc: Allocator,
) !?[]const AncestorHashes {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing_idx].trailing;

    if (trailing.compound_selector_start == complex_selector_index + 1) {
        return extractAltAncestorHashesWrapped(data, complex_selector_index, alloc);
    }

    var found_list_start: ?selectors.Data.ListIndex = null;
    var found_list_count: usize = 0;
    var multi_where_count: u32 = 0;

    var ti = trailing.compound_selector_start - 1;
    while (ti > complex_selector_index) {
        const t = data[ti].trailing;
        switch (t.combinator) {
            .descendant, .child => {
                const start = t.compound_selector_start;
                const end = ti;
                var idx = start;
                while (idx < end) : (idx += 1) {
                    switch (data[idx].simple_selector_tag) {
                        // Negated and relative selectors put no requirement on this element.
                        inline .not, .has => |_, tag| {
                            idx += 1;
                            idx = selectors.nestedListEnd(data, selectors.nestedList(data[idx], tag)) - 1;
                        },
                        .has_anchor => {},
                        .is => {
                            idx += 1;
                            const list = data[idx].is_selector_list;
                            if (list.count >= 2) {
                                multi_where_count += 1;
                                found_list_start = list.start;
                                found_list_count = list.count;
                            }
                            var skip_idx = list.start;
                            for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                            idx = skip_idx - 1;
                        },
                        .where => {
                            idx += 1;
                            const list = data[idx].where_selector_list;
                            if (list.count >= 2) {
                                multi_where_count += 1;
                                found_list_start = list.start;
                                found_list_count = list.count;
                            }
                            var skip_idx = list.start;
                            for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                            idx = skip_idx - 1;
                        },
                        .type, .class, .id, .pseudo_element => idx += 1,
                        .pseudo_class => idx += 1 + selectors.pseudoClassPayload(data[idx + 1].pseudo_class_selector),
                        .attribute => |op_case| {
                            idx += 1;
                            if (op_case != null) idx += 1;
                        },
                    }
                }
            },
            else => {},
        }
        if (t.compound_selector_start <= complex_selector_index + 1) break;
        ti = t.compound_selector_start - 1;
    }

    if (multi_where_count != 1) return null;
    const list_start = found_list_start orelse return null;
    if (found_list_count > MAX_ALT_HASHES) return null;

    const result = try alloc.alloc(AncestorHashes, found_list_count);
    var alt_start = list_start;
    for (0..found_list_count) |i| {
        const alt_hashes = collectAllHashes(data, alt_start);
        if (alt_hashes.len == 0) return null;
        var ah = AncestorHashes{};
        for (alt_hashes.buf[0..alt_hashes.len]) |h| ah.add(h);
        result[i] = ah;
        alt_start = data[alt_start].next_complex_selector;
    }

    return result;
}

fn extractAltAncestorHashesWrapped(
    data: []const selectors.Data,
    complex_selector_index: selectors.Data.ListIndex,
    alloc: Allocator,
) !?[]const AncestorHashes {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing_idx].trailing;
    const start = trailing.compound_selector_start;
    const end = last_trailing_idx;

    var found_list_start: ?selectors.Data.ListIndex = null;
    var found_list_count: usize = 0;
    var multi_where_count: u32 = 0;

    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            // Negated and relative selectors put no requirement on this element.
            inline .not, .has => |_, tag| {
                idx += 1;
                idx = selectors.nestedListEnd(data, selectors.nestedList(data[idx], tag)) - 1;
            },
            .has_anchor => {},
            .is => {
                idx += 1;
                const list = data[idx].is_selector_list;
                if (list.count >= 2) {
                    multi_where_count += 1;
                    found_list_start = list.start;
                    found_list_count = list.count;
                }
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
            .where => {
                idx += 1;
                const list = data[idx].where_selector_list;
                if (list.count >= 2) {
                    multi_where_count += 1;
                    found_list_start = list.start;
                    found_list_count = list.count;
                }
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
            .type, .class, .id, .pseudo_element => idx += 1,
            .pseudo_class => idx += 1 + selectors.pseudoClassPayload(data[idx + 1].pseudo_class_selector),
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
        }
    }

    if (multi_where_count != 1) return null;
    const list_start = found_list_start orelse return null;
    if (found_list_count > MAX_ALT_HASHES) return null;

    const result = try alloc.alloc(AncestorHashes, found_list_count);
    var alt_start = list_start;
    for (0..found_list_count) |i| {
        const ah = extractAncestorHashes(data, alt_start) orelse return null;
        result[i] = ah;
        alt_start = data[alt_start].next_complex_selector;
    }

    return result;
}

const DocHashes = std.AutoHashMapUnmanaged(u32, void);

fn selectorCanMatchInDoc(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex, doc_hashes: *const DocHashes) bool {
    var trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    while (true) {
        const trailing = data[trailing_idx].trailing;
        if (!compoundCanMatchInDoc(data, trailing.compound_selector_start, trailing_idx, doc_hashes)) return false;
        if (trailing.compound_selector_start <= complex_selector_index + 1) break;
        trailing_idx = trailing.compound_selector_start - 1;
    }
    return true;
}

fn compoundCanMatchInDoc(data: []const selectors.Data, start: selectors.Data.ListIndex, end: selectors.Data.ListIndex, doc_hashes: *const DocHashes) bool {
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            inline .not, .has => |_, tag| {
                idx += 1;
                idx = selectors.nestedListEnd(data, selectors.nestedList(data[idx], tag)) - 1;
            },
            .has_anchor => {},
            .type => {
                idx += 1;
                const et = data[idx].type_selector;
                if (et.name != .any and et.name != .anonymous) {
                    if (!doc_hashes.contains(@intFromEnum(et.name))) return false;
                }
            },
            .class => {
                idx += 1;
                if (!doc_hashes.contains(@intFromEnum(data[idx].class_selector))) return false;
            },
            .id => {
                idx += 1;
                if (!doc_hashes.contains(@intFromEnum(data[idx].id_selector))) return false;
            },
            .is => {
                idx += 1;
                const list = data[idx].is_selector_list;
                if (!selectorListCanMatchInDoc(data, list.start, list.count, doc_hashes)) return false;
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
            .where => {
                idx += 1;
                const list = data[idx].where_selector_list;
                if (!selectorListCanMatchInDoc(data, list.start, list.count, doc_hashes)) return false;
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            .pseudo_element => idx += 1,
            .pseudo_class => idx += 1 + selectors.pseudoClassPayload(data[idx + 1].pseudo_class_selector),
        }
    }
    return true;
}

fn selectorListCanMatchInDoc(data: []const selectors.Data, list_start: selectors.Data.ListIndex, list_count: usize, doc_hashes: *const DocHashes) bool {
    var alt_start = list_start;
    for (0..list_count) |_| {
        if (selectorCanMatchInDoc(data, alt_start, doc_hashes)) return true;
        alt_start = data[alt_start].next_complex_selector;
    }
    return false;
}

fn filterDeadSelectors(list: *std.ArrayListUnmanaged(SelectorEntry), data: []const selectors.Data, doc_hashes: *const DocHashes) usize {
    var write: usize = 0;
    var killed: usize = 0;
    for (list.items) |entry| {
        if (!entry.fast_match and !selectorCanMatchInDoc(data, entry.selector, doc_hashes)) {
            killed += 1;
            continue;
        }
        list.items[write] = entry;
        write += 1;
    }
    list.items = list.items[0..write];
    return killed;
}

fn isElementOnly(data: []const selectors.Data, complex_selector_index: selectors.Data.ListIndex) bool {
    const last_trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing_idx].trailing;
    if (trailing.compound_selector_start != complex_selector_index + 1) return false;
    return compoundIsElementOnly(data, trailing.compound_selector_start, last_trailing_idx);
}

fn compoundIsElementOnly(data: []const selectors.Data, start: selectors.Data.ListIndex, end: selectors.Data.ListIndex) bool {
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .has, .has_anchor => return false,
            .type, .class, .id => idx += 1,
            .pseudo_element => idx += 1,
            .attribute, .pseudo_class => return false,
            .is => {
                idx += 1;
                const list = data[idx].is_selector_list;
                var alt_start = list.start;
                for (0..list.count) |_| {
                    if (!isElementOnly(data, alt_start)) return false;
                    alt_start = data[alt_start].next_complex_selector;
                }
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
            .not => {
                idx += 1;
                const list = data[idx].not_selector_list;
                var alt_start = list.start;
                for (0..list.count) |_| {
                    if (!isElementOnly(data, alt_start)) return false;
                    alt_start = data[alt_start].next_complex_selector;
                }
                idx = selectors.nestedListEnd(data, list) - 1;
            },
            .where => {
                idx += 1;
                const list = data[idx].where_selector_list;
                var alt_start = list.start;
                for (0..list.count) |_| {
                    if (!isElementOnly(data, alt_start)) return false;
                    alt_start = data[alt_start].next_complex_selector;
                }
                var skip_idx = list.start;
                for (0..list.count) |_| skip_idx = data[skip_idx].next_complex_selector;
                idx = skip_idx - 1;
            },
        }
    }
    return true;
}

/// A source's selectors (of the given importances) bucketed by the key of
/// their rightmost compound — ID, class, type or universal — each with its
/// precomputed match facts.
const RuleIndex = struct {
    id_index: std.AutoArrayHashMapUnmanaged(Environment.IdName, std.ArrayListUnmanaged(SelectorEntry)) = .empty,
    class_index: std.AutoArrayHashMapUnmanaged(Environment.ClassName, std.ArrayListUnmanaged(SelectorEntry)) = .empty,
    type_index: std.AutoArrayHashMapUnmanaged(Environment.TypeName, std.ArrayListUnmanaged(SelectorEntry)) = .empty,
    universal: std.ArrayListUnmanaged(SelectorEntry) = .{},
    /// Whether any selector's verdict for an element depends on where the
    /// element sits among its siblings (see rightmostCompoundIsPositional).
    /// When it does, the L1 sibling-sharing key must carry the position.
    positional_selectors: bool = false,
    /// Likewise for host-owned element state (see rightmostCompoundHasElementState).
    state_selectors: bool = false,
    /// Whether some selector uses a constraint-validation pseudo-class.
    constraint_selectors: bool = false,
    /// The attribute names some selector tests: the only attributes that
    /// can tell two siblings' verdicts apart (the L1 sharing key).
    tested_attributes: std.AutoHashMapUnmanaged(Environment.AttributeName, void) = .empty,
    /// Whether some rule stands under an `@container` condition: an element's own
    /// query container facts then tell its pseudo-elements' verdicts apart (L1 key).
    container_conditions: bool = false,

    /// Build the index in `allocator` (an arena: nothing is freed).
    fn build(source: *const Source, importances: []const Importance, allocator: Allocator) !RuleIndex {
        const data = source.selector_data.items;
        var index: RuleIndex = .{};
        for (importances) |importance| {
            const selector_list = switch (importance) {
                .important => source.selectors_important,
                .normal => source.selectors_normal,
            };
            const sel_items = selector_list.items(.selector);
            const blk_items = selector_list.items(.block);
            const cond_items = selector_list.items(.condition);

            for (sel_items, blk_items, cond_items, 0..) |selector, block, condition, i| {
                if (!canMatchStatic(data, selector)) continue;
                const pe = selectors.extractPseudoElement(data, selector);
                // ::slotted() rules apply to other elements than the one the
                // selector's compounds match: the scope's slotted pass handles them.
                if (pe == .slotted) continue;
                const key = extractRightmostKey(data, selector);
                const ah = extractAncestorHashes(data, selector);
                const entry = SelectorEntry{
                    .selector = selector,
                    .block = block,
                    .source_order = @intCast(i),
                    .pseudo = if (pe) |p| switch (p) {
                        .before => .before,
                        .after => .after,
                        .marker => .marker,
                        .placeholder => .placeholder,
                        .slotted => .slotted,
                        .unrecognized => .unrecognized,
                    } else .none,
                    .fast_match = isFastMatch(data, selector, key),
                    .importance = importance,
                    .ancestor_hashes = ah,
                    .alt_ancestor_hashes = if (ah == null) try extractAltAncestorHashes(data, selector, allocator) else null,
                    .condition = condition,
                };
                if (condition != 0) index.container_conditions = true;
                if (!entry.fast_match and rightmostCompoundIsPositional(data, selector)) index.positional_selectors = true;
                if (rightmostCompoundHasElementState(data, selector)) index.state_selectors = true;
                if (rightmostCompoundHasConstraintState(data, selector)) index.constraint_selectors = true;
                try selectors.collectAttributeNames(data, selector, &index.tested_attributes, allocator);
                switch (key) {
                    .id => |id| {
                        const gop = try index.id_index.getOrPut(allocator, id);
                        if (!gop.found_existing) gop.value_ptr.* = .{};
                        try gop.value_ptr.append(allocator, entry);
                    },
                    .class => |cls| {
                        const gop = try index.class_index.getOrPut(allocator, cls);
                        if (!gop.found_existing) gop.value_ptr.* = .{};
                        try gop.value_ptr.append(allocator, entry);
                    },
                    .type_name => |tn| {
                        const gop = try index.type_index.getOrPut(allocator, tn);
                        if (!gop.found_existing) gop.value_ptr.* = .{};
                        try gop.value_ptr.append(allocator, entry);
                    },
                    // A `:root`-only selector matches only the root: the matcher tests it.
                    .universal, .root => try index.universal.append(allocator, entry),
                }
            }
        }
        return index;
    }

    /// The entries that can match `node` (by its type, classes and ID, and
    /// the universal ones) in `out`, in cascade order: important before
    /// normal, then by order of appearance (the source's lists are sorted
    /// winner-first).
    fn candidates(index: *const RuleIndex, env: *const Environment, node: Environment.NodeId, out: *std.ArrayListUnmanaged(SelectorEntry), allocator: Allocator) !void {
        out.clearRetainingCapacity();
        if (index.type_index.get(env.getNodeProperty(.type, node).name)) |entries| try out.appendSlice(allocator, entries.items);
        if (env.nodes_to_classes.get(node)) |classes| {
            for (classes) |cls| {
                if (index.class_index.get(cls)) |entries| try out.appendSlice(allocator, entries.items);
            }
        }
        if (env.nodes_to_ids.get(node)) |id| {
            if (index.id_index.get(id)) |entries| try out.appendSlice(allocator, entries.items);
        }
        try out.appendSlice(allocator, index.universal.items);
        std.mem.sortUnstable(SelectorEntry, out.items, {}, struct {
            fn lessThan(_: void, a: SelectorEntry, b: SelectorEntry) bool {
                if (a.importance != b.importance)
                    return @intFromEnum(a.importance) > @intFromEnum(b.importance);
                return a.source_order < b.source_order;
            }
        }.lessThan);
    }
};

const RunContext = struct {
    arena: std.heap.ArenaAllocator,
    element_to_decl_block_list: std.AutoArrayHashMapUnmanaged(Environment.NodeId, std.ArrayListUnmanaged(BlockImportance)) = .empty,
    /// Pseudo-element declaration blocks, collected during cascade and applied at the end.
    pseudo_to_decl_block_list: std.AutoArrayHashMapUnmanaged(Database.PseudoKey, std.ArrayListUnmanaged(BlockImportance)) = .empty,
    cascade_node_stack: zss.Stack([]const *const Node) = .{},
    document_node_stack: zss.Stack(?Environment.NodeId) = .{},
    doc_hashes: DocHashes = .empty,
    doc_hashes_built: bool = false,
    /// The attributes the matcher's pseudo-classes read (:checked, :lang(),
    /// :link, :placeholder-shown, ...), interned by `run`.
    pseudo_class_attributes: [pseudo_class_attribute_names.len]Environment.AttributeName = undefined,
    /// The origin whose sources are being traversed (`BlockImportance.author`).
    origin: Origin = .user_agent,

    const pseudo_class_attribute_names = [_][]const u8{ "checked", "selected", "disabled", "href", "placeholder", "value", "readonly", "required", "lang", "type", "contenteditable" };

    fn readByPseudoClasses(ctx: *const RunContext, name: Environment.AttributeName) bool {
        for (ctx.pseudo_class_attributes) |a| if (a == name) return true;
        return false;
    }

    const BlockImportance = struct {
        block: Block,
        importance: Importance,
        /// The block is of the Author Origin (rules, style attributes,
        /// presentational hints).
        author: bool = false,
        /// The block is of the transitions origin: it goes before every other block.
        transition: bool = false,
    };

    fn appendDeclBlock(ctx: *RunContext, node: zss.Environment.NodeId, block: Block, importance: Importance) !void {
        const allocator = ctx.arena.allocator();
        const gop = try ctx.element_to_decl_block_list.getOrPut(allocator, node);
        if (!gop.found_existing) {
            gop.value_ptr.* = .{};
        }
        try gop.value_ptr.append(allocator, .{ .block = block, .importance = importance, .author = ctx.origin == .author, .transition = ctx.origin == .transition });
    }

    fn appendPseudoDeclBlock(ctx: *RunContext, node: zss.Environment.NodeId, pseudo: selectors.PseudoElement, block: Block, importance: Importance) !void {
        const allocator = ctx.arena.allocator();
        const key = Database.PseudoKey{ .node = node, .pseudo = pseudo };
        const gop = try ctx.pseudo_to_decl_block_list.getOrPut(allocator, key);
        if (!gop.found_existing) {
            gop.value_ptr.* = .{};
        }
        try gop.value_ptr.append(allocator, .{ .block = block, .importance = importance });
    }

    /// A `::placeholder` node (`Environment.placeholder_nodes`) takes the
    /// `::placeholder` declarations of its parent instead of what was matched
    /// against itself (CSS Pseudo-Elements 4 §4.2: the selectors of the page
    /// reach a pseudo-element only through its originating element).
    fn substitutePlaceholders(ctx: *RunContext, env: *const Environment) !void {
        if (env.placeholder_nodes.count() == 0) return;
        const allocator = ctx.arena.allocator();
        var it = env.placeholder_nodes.keyIterator();
        while (it.next()) |node_ptr| {
            const node = node_ptr.*;
            const own = try ctx.element_to_decl_block_list.getOrPut(allocator, node);
            own.value_ptr.* = .{};
            const host = node.parent(env) orelse continue;
            const blocks = ctx.pseudo_to_decl_block_list.get(.{ .node = host, .pseudo = .placeholder }) orelse continue;
            try own.value_ptr.appendSlice(allocator, blocks.items);
        }
    }

    fn ensureDocHashes(ctx: *RunContext, env: *const Environment) !void {
        if (ctx.doc_hashes_built) return;
        ctx.doc_hashes_built = true;
        const alloc = ctx.arena.allocator();
        var cls_it = env.nodes_to_classes.valueIterator();
        while (cls_it.next()) |classes| {
            for (classes.*) |cls| try ctx.doc_hashes.put(alloc, @intFromEnum(cls), {});
        }
        var id_it = env.nodes_to_ids.valueIterator();
        while (id_it.next()) |id| try ctx.doc_hashes.put(alloc, @intFromEnum(id.*), {});
        // Type selectors: every compound containing one is checked against the
        // doc hashes by compoundCanMatchInDoc, so tag names must be present too.
        // Without this, any selector mentioning a tag name is dropped by
        // filterDeadSelectors unless it is a lone type selector.
        for (env.node_properties.nodes) |np| {
            const t = np.type;
            if (t.name != .any and t.name != .anonymous)
                try ctx.doc_hashes.put(alloc, @intFromEnum(t.name), {});
        }
    }
};

/// Runs the CSS cascade.
pub fn run(list: *const List, env: *Environment, temp_allocator: Allocator) !void {
    const t0 = std.time.milliTimestamp();
    var ctx = RunContext{ .arena = .init(temp_allocator) };
    defer ctx.arena.deinit();
    for (RunContext.pseudo_class_attribute_names, &ctx.pseudo_class_attributes) |name, *id| id.* = try env.addAttributeNameFromString(name);

    // CSS Cascading §6.1 cascade order (highest to lowest priority):
    // 0. Transitions           (first in `applyInCascadeOrder`'s sort)
    // 1. UA important
    // 2. User important
    // 3. Author important  ─┐ merged: one DOM walk per source
    // 4. Animations         │ (collected before the author sources: the stable
    // 5. Author normal     ─┘  sort in `applyInCascadeOrder` puts every important
    // 6. User normal           block ahead, and the animation blocks stay ahead
    // 7. UA normal             of the normal author ones)
    try traverseList(&ctx, list, env, .transition, .normal);
    try traverseList(&ctx, list, env, .user_agent, .important);
    try traverseList(&ctx, list, env, .user, .important);
    try traverseList(&ctx, list, env, .animation, .normal);
    try traverseListMerged(&ctx, list, env, .author);
    try traverseList(&ctx, list, env, .user, .normal);
    try traverseList(&ctx, list, env, .user_agent, .normal);

    const t_traverse = std.time.milliTimestamp();

    try ctx.substitutePlaceholders(env);

    var element_iterator = ctx.element_to_decl_block_list.iterator();
    while (element_iterator.next()) |entry| {
        const node = entry.key_ptr.*;
        const cascaded_values = try env.cascade_db.addStorage(env.allocator, node);
        cascaded_values.reset();

        // Custom properties inherit in `zss.custom_properties.resolve`,
        // which visits the document in tree order.
        try applyInCascadeOrder(env, cascaded_values, entry.value_ptr.items);
    }

    const t_apply = std.time.milliTimestamp();

    // Apply pseudo-element cascaded values
    var pseudo_iterator = ctx.pseudo_to_decl_block_list.iterator();
    while (pseudo_iterator.next()) |entry| {
        const key = entry.key_ptr.*;
        // ::placeholder values went to the placeholder node (`substitutePlaceholders`).
        if (key.pseudo == .placeholder) continue;
        const cascaded_values = try env.cascade_db.addPseudoStorage(env.allocator, key.node, key.pseudo);
        cascaded_values.reset();
        try applyInCascadeOrder(env, cascaded_values, entry.value_ptr.items);
    }
    const t_end = std.time.milliTimestamp();
    std.debug.print("[CASCADE] traverse={d}ms apply={d}ms pseudo={d}ms total={d}ms elements={d}\n", .{
        t_traverse - t0,
        t_apply - t_traverse,
        t_end - t_apply,
        t_end - t0,
        ctx.element_to_decl_block_list.count(),
    });
}

/// Recompute the cascaded values of `nodes` and of their ::before / ::after,
/// keeping every other element's (after a document change, with the
/// elements it can affect — `selectors.InvalidationFeatures`). Each gets the
/// declaration blocks `run` would give it, in the same order; non-elements
/// are skipped. The caller either removes the elements' ::before / ::after
/// nodes beforehand (`Environment.discardPseudoNodesOf`), or keeps them and
/// removes after it those that no longer generate a box
/// (`Environment.discardStalePseudoNodesOf`); then it calls
/// `Environment.createPseudoNodes`, which gives a kept node its new values.
/// A restyled element whose cascaded values may differ from before
/// (`restyle`), with what it had before.
pub const Change = struct {
    node: Environment.NodeId,
    /// The element's previous cascaded values (the values a larger group
    /// points to stay in the database's arena), or null when they cannot be
    /// compared: it has or had ::before / ::after values.
    previous: ?Previous,

    pub const Previous = struct {
        group_map: Database.Storage.Map,
        all: ?zss.values.types.CssWideKeyword,
        /// The flow-relative groups as an `rtl` element has them (`Database.Storage.rtl_map`,
        /// kept when `rtl_active`; `sameGroup`).
        rtl_map: Database.Storage.Map = .{},
        rtl_active: bool = false,
        /// The element's computed custom properties before the restyle (the maps stay
        /// in the custom property arena): `changeReach` compares them with the ones
        /// `custom_properties.resolveSubtrees` gives it.
        computed_custom: ?*const std.StringHashMapUnmanaged([]const u8) = null,
        /// Copies of the group structs `group_map` / `rtl_map` point to, in one
        /// buffer of the allocator `init` took: the database reuses the
        /// originals for the next restyle (`Database.Pool`).
        owned: []align(group_align) u8 = &.{},

        const group_align = blk: {
            var a: usize = 1;
            for (std.enums.values(zss.values.groups.Tag)) |tag| a = @max(a, @alignOf(tag.CascadedValues()));
            break :blk a;
        };

        pub fn init(allocator: Allocator, storage: *const Database.Storage) !Previous {
            var self: Previous = .{
                .group_map = storage.group_map,
                .all = storage.all,
                .rtl_map = if (storage.rtl_map) |m| m.* else .{},
                .rtl_active = storage.rtl_active,
                .computed_custom = storage.computed_custom,
            };
            const maps: [2]*Database.Storage.Map = .{ &self.group_map, &self.rtl_map };
            var size: usize = 0;
            for (maps) |map| {
                inline for (comptime std.enums.values(zss.values.groups.Tag)) |tag| {
                    const CascadedValues = tag.CascadedValues();
                    if (comptime !Database.Storage.canFitWithinUsize(CascadedValues)) {
                        if (map.getPtr(tag) != null) size = std.mem.alignForward(usize, size, @alignOf(CascadedValues)) + @sizeOf(CascadedValues);
                    }
                }
            }
            if (size == 0) return self;
            self.owned = try allocator.alignedAlloc(u8, std.mem.Alignment.fromByteUnits(group_align), size);
            var offset: usize = 0;
            for (maps) |map| {
                inline for (comptime std.enums.values(zss.values.groups.Tag)) |tag| {
                    const CascadedValues = tag.CascadedValues();
                    if (comptime !Database.Storage.canFitWithinUsize(CascadedValues)) {
                        if (map.getPtr(tag)) |value| {
                            offset = std.mem.alignForward(usize, offset, @alignOf(CascadedValues));
                            const copy: *CascadedValues = @ptrCast(@alignCast(&self.owned[offset]));
                            copy.* = @as(*const CascadedValues, @ptrFromInt(value.*)).*;
                            value.* = @intFromPtr(copy);
                            offset += @sizeOf(CascadedValues);
                        }
                    }
                }
            }
            return self;
        }

        pub fn deinit(previous: *Previous, allocator: Allocator) void {
            if (previous.owned.len != 0) allocator.free(previous.owned);
            previous.owned = &.{};
        }
    };

    pub fn deinit(change: *Change, allocator: Allocator) void {
        if (change.previous) |*previous| previous.deinit(allocator);
        change.previous = null;
    }
};

/// The computed `animation-*` values of `node` (CSS Animations 1 §4) from its
/// cascaded values: `inherit` takes the parent's computed value; the group is
/// not inherited otherwise.
pub fn computedAnimation(env: *const Environment, node: Environment.NodeId) zss.values.groups.Animation {
    return computedListGroup(.animation, env, node);
}

/// The computed `transition-*` values of `node` (CSS Transitions 1 §2), as
/// `computedAnimation`.
pub fn computedTransition(env: *const Environment, node: Environment.NodeId) zss.values.groups.Transition {
    return computedListGroup(.transition, env, node);
}

fn computedListGroup(comptime tag: zss.values.groups.Tag, env: *const Environment, node: Environment.NodeId) tag.Value() {
    const Group = tag.Value();
    var result = Group.initial_values;
    const storage = env.cascade_db.getStorage(node) orelse return result;
    const cascaded = storage.getPtr(tag) orelse return result;
    var parent: ?Group = null;
    inline for (comptime std.meta.fieldNames(Group)) |field| {
        switch (@field(cascaded, field)) {
            .declared => |value| @field(result, field) = value,
            .inherit => {
                if (parent == null) parent = if (node.parent(env)) |p| computedListGroup(tag, env, p) else Group.initial_values;
                @field(result, field) = @field(parent.?, field);
            },
            .undeclared, .initial, .unset => {},
        }
    }
    return result;
}

/// What a `Change` changed, compared once its new values are complete
/// (after `custom_properties.resolveSubtrees`).
pub const ChangeKind = union(enum) {
    /// Something that can change layout, or cannot be compared.
    layout,
    /// Only the groups that do not affect layout: `color`,
    /// `background-color`, `background-clip`, `background`, `border-*-color`,
    /// `opacity`, `box-shadow`, and the `transform` group (`transform: true`): a
    /// transform moves no box but the element's own (its matrix, read after box
    /// layout) — as long as the element stays transformed or untransformed (a
    /// transformed box is a containing block and a stacking context): the host
    /// checks that against its boxes (`Layout.repaintInPlace`).
    /// `text_shadow`: it inherits (as `svg_paint`), the descendants' values are
    /// computed again; nothing of a box changes (CSS Text Decoration 3 §4: no
    /// effect on layout).
    /// `stacking`: `z-index` changed (the painting order; the host builds the hit
    /// boxes again).
    paint: struct { color: bool, border_colors: bool, transform: bool = false, svg_paint: bool = false, text_shadow: bool = false, stacking: bool = false },
};

/// What a change of `group`'s cascaded values on an element changes.
pub const GroupChange = enum {
    layout,
    /// Paint only, with nothing more to recompute than the element's box.
    paint,
    color,
    border_colors,
    transform,
    svg_paint,
    text_shadow,
    stacking,
};

pub fn groupChange(comptime tag: zss.values.groups.Tag) GroupChange {
    return switch (tag) {
        .color => .color,
        // SVG content has no boxes (the SVG painter reads the values).
        .svg_paint => .svg_paint,
        .text_shadow => .text_shadow,
        .border_colors => .border_colors,
        .transform => .transform,
        // `z-index` decides the painting order (CSS 2.1 §9.9.1, Appendix E) and
        // whether a positioned box or a flex / grid item stacks: no box or size
        // depends on it. The painter and the hit test ranks read it from computed
        // values; the hit boxes are built again (which boxes stack: `stacking`).
        .z_index => .stacking,
        // `animation-*` and `transition-*` change neither layout nor paint by
        // themselves (CSS Animations 1 §3, CSS Transitions 1 §2: they decide what
        // later style changes animate): the host's animations and transitions read
        // the new values from the cascade (`computedTransition`) and change what
        // they animate.
        // `opacity` is a field of the element's box, read by the painter
        // only (no box, stacking context or geometry depends on it here).
        // `box-shadow` is ink overflow only (§6.1.3: no effect on layout or
        // scrollable overflow).
        // `mask-*`: paint only (CSS Masking 1 §7: no effect on geometry or hit
        // testing); the stacking context it makes is read from computed values.
        // Text decorations are drawn over the text (CSS Text Decoration 3 §2:
        // no effect on layout); the painter reads them from computed values.
        // Outlines take no space (CSS UI 4 §5) and are painted from computed values.
        // `object-fit` / `object-position` place a replaced element's content in
        // its content box (CSS Images 3 §5.5: the box's size does not depend on it).
        .background_color, .background_clip, .background, .animation, .transition, .opacity, .box_shadow, .mask, .text_decoration, .outline, .object, .svg_stop => .paint,
        else => .layout,
    };
}

/// `kind` with a change of a group of kind `change` added.
pub fn addGroupChange(kind: *ChangeKind, change: GroupChange) void {
    const p = switch (kind.*) {
        .layout => return,
        .paint => |*p| p,
    };
    switch (change) {
        .layout => kind.* = .layout,
        .paint => {},
        .color => p.color = true,
        .border_colors => p.border_colors = true,
        .transform => p.transform = true,
        .svg_paint => p.svg_paint = true,
        .text_shadow => p.text_shadow = true,
        .stacking => p.stacking = true,
    }
}

/// What a change of `property`'s cascaded values changes: `groupChange` of each
/// group it sets (`all`: layout).
pub fn propertyChange(property: zss.property.Property) ChangeKind {
    const table = comptime blk: {
        @setEvalBranchQuota(200_000);
        var t = std.EnumArray(zss.property.Property, ChangeKind).initFill(.{ .paint = .{ .color = false, .border_colors = false } });
        for (std.enums.values(zss.property.Property)) |p| {
            if (p == .all) {
                t.set(p, .layout);
                continue;
            }
            var kind = t.get(p);
            for (p.affectedFields()) |group_fields| addGroupChange(&kind, groupChange(group_fields[0]));
            t.set(p, kind);
        }
        break :blk t;
    };
    return table.get(property);
}

/// An element's own declared custom properties are not compared: a custom
/// property changes what is rendered only through var() (CSS Variables 1 §3),
/// and what the element's own var() substitute is in its new values.
/// `custom_properties.resolveSubtrees` reports the descendants whose var()
/// substitute something else (`custom_properties.VarChange`).
pub fn classifyChange(env: *const Environment, change: *const Change) ChangeKind {
    const previous = change.previous orelse return .layout;
    const storage = env.cascade_db.getStorage(change.node) orelse return .layout;
    if (!std.meta.eql(previous.all, storage.all)) return .layout;
    var kind: ChangeKind = .{ .paint = .{ .color = false, .border_colors = false } };
    inline for (comptime std.enums.values(zss.values.groups.Tag)) |tag| {
        if (!sameGroup(tag, &previous, storage)) {
            addGroupChange(&kind, comptime groupChange(tag));
            if (kind == .layout) return .layout;
        }
    }
    return kind;
}

/// What makes `classifyChange` answer `.layout` for `change`, for a host's log:
/// the first group whose cascaded values differ, or null if none does.
pub fn layoutChangeName(env: *const Environment, change: *const Change) ?[]const u8 {
    const previous = change.previous orelse return "no previous values";
    const storage = env.cascade_db.getStorage(change.node) orelse return "no values";
    if (!std.meta.eql(previous.all, storage.all)) return "all";
    inline for (comptime std.enums.values(zss.values.groups.Tag)) |tag| {
        if (comptime groupChange(tag) == .layout) {
            if (!sameGroup(tag, &previous, storage)) return @tagName(tag);
        }
    }
    return null;
}

/// Whether `storage` gives a field of a paint-only group (`groupChange` not
/// `.layout`) the value `inherit`, or `all` is `inherit`: its computed value is
/// then its parent's (CSS Cascade 4 §7.3.2), also for a property that does not
/// inherit, so a repaint of the parent reaches it (`Layout.reuse.repaintList`).
pub fn inheritsPaintGroup(storage: *const Database.Storage) bool {
    if (storage.all) |all| if (all == .inherit) return true;
    inline for (comptime std.enums.values(zss.values.groups.Tag)) |tag| {
        if (comptime groupChange(tag) != .layout) if (storage.group_map.getPtrConst(tag)) |value| {
            const CascadedValues = tag.CascadedValues();
            const values: *const CascadedValues = if (comptime Database.Storage.canFitWithinUsize(CascadedValues))
                @ptrCast(value)
            else
                @ptrFromInt(value.*);
            inline for (std.meta.fields(CascadedValues)) |field| {
                if (@field(values, field.name) == .inherit) return true;
            }
        };
    }
    return false;
}

/// What a restyled element's change (`Change`, its new values complete: after
/// `custom_properties.resolveSubtrees`) can change besides the element: what the host
/// compares again (CSS Transitions 1 §3: a transition starts only where an element's
/// before-change and after-change computed values differ) and lays out again
/// (`Layout.reuse.markBlocked`).
pub const Reach = enum {
    /// Other elements may get other computed values (its descendants inherit from it):
    /// they are compared and laid out again with it.
    subtree,
    /// No other element gets other computed values: every group that changed is an
    /// `ownValuesGroup`, no element that inherits from it declares a property of one of
    /// them `inherit`, and its computed custom properties give its descendants theirs
    /// (`custom_properties.sameForOtherElements`). A descendant's layout may still
    /// depend on what changed in a way `Layout.reuse.tryReuse` does not check (a group
    /// that is no `ownLayoutGroup`): its descendants are laid out again.
    own_values,
    /// As `own_values`, every group that changed is an `ownLayoutGroup`, and the element
    /// keeps its used width (`keepsInlineSize`): the element is laid out again with its
    /// ancestors, its descendants' boxes can be taken over.
    own_layout,
    /// As `own_layout`, and the element's computed custom properties reach its
    /// descendants (CSS Variables 1 §2: custom properties inherit): their custom values
    /// may differ, and a `transition-property` may name one of them (CSS Transitions 1
    /// §3), so the host still compares the subtree. Their standard computed values
    /// change only where their var() substitutes other text
    /// (`custom_properties.VarChange` names each of those, laid out with its subtree).
    own_layout_custom,

    /// Whether the element is laid out again with its ancestors while its descendants'
    /// boxes can be taken over (`own_layout`, `own_layout_custom`).
    pub fn ownLayout(self: Reach) bool {
        return self == .own_layout or self == .own_layout_custom;
    }

    /// Whether another element may get other computed values: by inheritance
    /// (`subtree`), or through the custom properties (`own_layout_custom`).
    pub fn reachesDescendants(self: Reach) bool {
        return self == .subtree or self == .own_layout_custom;
    }
};

/// What `change` can change besides `change.node` (`Reach`). Its element takes the
/// changed values of its own; another element takes them only by inheritance (CSS
/// Cascade 5 §7.2) — of an inherited property, or of any property it declares `inherit`
/// (§7.3.3), for the property or through `all` — and only an element whose inheritance
/// parent `change.node` is can (`childDeclaresInherit`): one that does not declare it
/// has no value of the node's to pass on (it has the initial value, or its own).
pub fn changeReach(env: *const Environment, change: *const Change) Reach {
    const previous = change.previous orelse return .subtree;
    const storage = env.cascade_db.getStorage(change.node) orelse return .subtree;
    if (!std.meta.eql(previous.all, storage.all)) return .subtree;
    var changed: GroupSet = .initEmpty();
    var layout_checked = true;
    inline for (comptime std.enums.values(zss.values.groups.Tag)) |tag| {
        if (!sameGroup(tag, &previous, storage)) {
            if (comptime !ownValuesGroup(tag)) return .subtree;
            changed.insert(tag);
            if (comptime !ownLayoutGroup(tag)) layout_checked = false;
        }
    }
    if (changed.count() != 0 and childDeclaresInherit(env, change.node, changed)) return .subtree;
    const own_layout = layout_checked and keepsInlineSize(storage, changed);
    // A custom property inherits (CSS Variables 1 §2): its new value reaches every
    // descendant that does not shadow it, so a descendant's custom values can change,
    // and with them what its var() substitutes and what a `transition-property` of one
    // of them compares (`custom_properties.VarChange` names each element whose
    // substitution changed, and the host lays each of those out with its subtree). A
    // descendant whose substitution did not change has the computed values it had,
    // its boxes can be taken over: for layout the element alone is blocked, as with
    // `.own_layout`; the transitions still compare the subtree.
    const custom_reaches = !zss.custom_properties.sameForOtherElements(env, change.node, previous.computed_custom, storage.computed_custom);
    if (custom_reaches) return if (own_layout) .own_layout_custom else .subtree;
    return if (own_layout) .own_layout else .own_values;
}

/// Whether the element of `storage`, restyled with a change of the groups `changed` (each
/// an `ownLayoutGroup`), keeps its used width, so that none of its descendants gets
/// another containing block width from the change. A block size, a vertical edge or a
/// vertical inset sets the inline size only through a preferred aspect ratio (CSS Sizing
/// 4 §5.1: an `auto` inline size from a definite block size, also of an absolutely
/// positioned box, CSS Position 3 §4.1); an inset sets the width of an absolutely
/// positioned or fixed box whose width or width limit is `auto` or a keyword (CSS 2.1
/// §10.3.7: shrink-to-fit in the space the insets leave, or that space; CSS Sizing 3
/// §4.2: `stretch` and `fit-content` are sized in the inset-modified containing block),
/// not one of a length or percentage (it only places it). A `CssWideKeyword` `inherit`
/// counts as possibly either. (A range under a flex item or an out-of-flow box laid out
/// in another width than before is laid out again by `Layout/relayout.zig`, whose result
/// is not in every field the one generation gives: reuse-fresh-probe, s134.)
fn keepsInlineSize(storage: *const Database.Storage, changed: GroupSet) bool {
    if (!changed.contains(.vertical_edges) and !changed.contains(.content_height) and !changed.contains(.insets)) return true;
    const width = storage.getPtr(.content_width);
    if (width) |w| switch (w.aspect_ratio) {
        .undeclared, .initial, .unset => {},
        .inherit => return false,
        .declared => |ratio| if (ratio.ratio != null) return false,
    };
    if (!changed.contains(.insets)) return true;
    const box_style = storage.getPtr(.box_style) orelse return true;
    switch (box_style.position) {
        .undeclared, .initial, .unset => return true,
        .inherit => {},
        .declared => |position| if (position != .absolute and position != .fixed) return true,
    }
    const w = width orelse return false;
    switch (w.width) {
        .undeclared, .initial, .unset, .inherit => return false,
        .declared => |size| if (size == .auto or size.keyword() != .none) return false,
    }
    switch (w.min_width) {
        .undeclared, .initial, .unset => {},
        .inherit => return false,
        .declared => |size| if (size.keyword() != .none) return false,
    }
    switch (w.max_width) {
        .undeclared, .initial, .unset => {},
        .inherit => return false,
        .declared => |size| if (size.keyword() != .none) return false,
    }
    return true;
}

/// The value groups (`zss.values.groups.Tag`) as a set.
pub const GroupSet = std.EnumSet(zss.values.groups.Tag);

/// Whether `change`'s element has other cascaded values in some group, and in no group
/// outside `allowed` (nor in `all`).
pub fn changesOnly(env: *const Environment, change: *const Change, allowed: GroupSet) bool {
    const previous = change.previous orelse return false;
    const storage = env.cascade_db.getStorage(change.node) orelse return false;
    if (!std.meta.eql(previous.all, storage.all)) return false;
    var any = false;
    inline for (comptime std.enums.values(zss.values.groups.Tag)) |tag| {
        if (!sameGroup(tag, &previous, storage)) {
            if (!allowed.contains(tag)) return false;
            any = true;
        }
    }
    return any;
}

/// Whether a change of `tag`'s cascaded values on an element can give another element
/// other computed values only through `inherit` (`changeReach` checks those): the group
/// is not inherited (CSS Cascade 5 §7.2), and no computed value of another element is
/// derived from it. `Layout.StyleComputer` reads another element's values only through
/// inheritance (`InheritedValue`: the inherited groups, `inherit`, `unset` of an
/// inherited property, `all: inherit`), the root element's `font` (`rem`, the root
/// metrics of `rex` / `rch` / ...: an inherited group), the parent's `color` (a
/// `currentcolor` in `color`: inherited) and its box parent's `display`
/// (`parentBlockifies`: CSS Display 3 §2.7, the children of a flex or grid container are
/// blockified; `BoxGen` does the same) — so not `box_style`, which holds `display`. A
/// percentage computes to itself and a font-relative length resolves against the
/// element's own font (CSS Values 4 §6.1): neither reads an ancestor's box. (`counters`
/// change the text of other elements' ::before / ::after / ::marker, not their computed
/// values: `counters.run` compares and reports those texts.)
pub fn ownValuesGroup(comptime tag: zss.values.groups.Tag) bool {
    if (comptime tag.inheritanceType() == .inherited) return false;
    return tag != .box_style;
}

/// Whether what a descendant's layout can take from a change of `tag` on an element is
/// checked by `Layout.reuse.tryReuse` for each range of boxes it takes over under the
/// element (`Reach.own_layout`, with `keepsInlineSize`; the element itself and its
/// ancestors are laid out again):
/// - the groups that change no layout (`groupChange` other than `.layout`: colors,
///   backgrounds, `opacity`, `z-index`, shadows, outlines, masks, text decorations,
///   `object-*`, `animation-*`, `transition-*`, SVG stops): no box depends on them (the
///   painter and the hit test order read them from computed values);
/// - `transform` and `filter`: a transformed or filtered box is the containing block of
///   its absolutely positioned and fixed descendants (CSS Transforms 1 §2, Filter Effects
///   1 §5) and nothing else of their layout reads them (Transforms 1 §1: no effect on
///   the flow). A range that holds a fixed box, or an absolutely positioned box whose
///   containing block is outside it, is not taken (`selfContainedIfcCount`); the
///   out-of-flow boxes not taken are generated again against the containing blocks
///   their ancestors make now;
/// - the block-axis edges and sizes (`vertical_edges`, `content_height`) and `insets`:
///   they set the element's height and place (and, through an aspect ratio or as the
///   insets of an absolutely positioned box, its width: `keepsInlineSize` must hold). A
///   child's layout takes from that box its containing block's height when definite
///   (`containing_block`: a range generated in another one is refused, refusal 18),
///   the margins a `stretch` block size counts as zero (refusal 35), and the margin
///   collapsing through its edges and the floats of its formatting context, which the
///   element's own layout decides (it is generated again; `bfc_has_floats`).
/// Not: the inline-axis edges and sizes (`horizontal_edges`, `content_width`): they set
/// the width the element's children are laid out in; in normal flow a range at another
/// width is refused (refusal 33), but under a flex item or an out-of-flow box it is laid
/// out again by `Layout/relayout.zig`, which gives not every box what generation does
/// (reuse-fresh-probe, s134: a fixed-width absolutely positioned box does not lay such a
/// range out again at all; a relayout keeps a last child's margin collapsed through its
/// parent in the parent's content extent; the longest line of a line box list stays the
/// one generation measured). Nor `border_styles` (a `none` style zeroes the used width,
/// and the collapsing border model resolves a table cell's borders with its neighbours',
/// CSS 2.1 §17.6.2), `border_radii` and `clip_path` (the clip of the descendants' hit
/// boxes: those of a range taken over are its previous ones, moved), `grid_template`
/// and `multicol` (they place the children), `generated_content` and `counters`
/// (generated boxes and text).
pub fn ownLayoutGroup(comptime tag: zss.values.groups.Tag) bool {
    return switch (comptime groupChange(tag)) {
        .layout => switch (tag) {
            .vertical_edges, .content_height, .insets, .filter => true,
            else => false,
        },
        else => true,
    };
}

/// Whether an element that inherits from `node` (CSS Cascade 5 §7.2: its children in
/// the document — `StyleComputer` inherits through `NodeId.parent` — and the
/// pseudo-element nodes of its box tree's view: ::marker, ::before, ::after) declares a
/// property of a group in `tags` `inherit`, itself or through `all: inherit`.
pub fn childDeclaresInherit(env: *const Environment, node: Environment.NodeId, tags: GroupSet) bool {
    var child = node.firstChild(env);
    while (child) |c| : (child = c.nextSibling(env)) {
        if (declaresInherit(env, c, tags)) return true;
    }
    var box_child = env.boxFirstChild(node);
    while (box_child) |c| : (box_child = env.boxNextSibling(c)) {
        if (env.pseudoLink(c) != null and declaresInherit(env, c, tags)) return true;
    }
    return false;
}

fn declaresInherit(env: *const Environment, node: Environment.NodeId, tags: GroupSet) bool {
    if (env.getNodeProperty(.category, node) != .element) return false;
    const storage = env.cascade_db.getStorage(node) orelse return false;
    if (storage.all) |all| if (all == .inherit) return true;
    inline for (comptime std.enums.values(zss.values.groups.Tag)) |tag| {
        if (tags.contains(tag)) {
            if (groupDeclaresInherit(tag, storage.group_map)) return true;
            // (An `rtl` element's flow-relative groups as it has them.)
            if (comptime zss.Declarations.isFlowGroup(tag)) if (storage.rtl_active and storage.rtl_map != null and groupDeclaresInherit(tag, storage.rtl_map.?.*)) return true;
        }
    }
    return false;
}

fn groupDeclaresInherit(comptime tag: zss.values.groups.Tag, map: Database.Storage.Map) bool {
    const value = map.getPtrConst(tag) orelse return false;
    const CascadedValues = tag.CascadedValues();
    const values: *const CascadedValues = if (comptime Database.Storage.canFitWithinUsize(CascadedValues))
        @ptrCast(value)
    else
        @ptrFromInt(value.*);
    inline for (std.meta.fields(CascadedValues)) |field| {
        if (@field(values, field.name) == .inherit) return true;
    }
    return false;
}

/// Whether `group` has the same cascaded values in the two maps (values
/// that hold slices compare their pointers: a copy counts as different).
/// Whether a restyled element (`storage`, with its values before the restyle in
/// `previous`) has the same cascaded values of `tag` as before: in the group map, and for
/// a flow-relative group (`Declarations.isFlowGroup`) also as an `rtl` element has them
/// (`Database.Storage.rtl_map` once a block declares a logical property, else the group
/// map; CSS Logical 1 §4). One of the two can stay the same where the other changes: a
/// logical declaration replaced by the physical one it maps to in `ltr` (`inset-inline-start:
/// 5px` by `left: 5px`) moves an `rtl` element.
fn sameGroup(comptime tag: zss.values.groups.Tag, previous: *const Change.Previous, storage: *const Database.Storage) bool {
    if (!groupEql(tag, previous.group_map, storage.group_map)) return false;
    if (comptime !zss.Declarations.isFlowGroup(tag)) return true;
    if (!previous.rtl_active and !storage.rtl_active) return true;
    const before = if (previous.rtl_active) previous.rtl_map else previous.group_map;
    const after = if (storage.rtl_active) (if (storage.rtl_map) |m| m.* else Database.Storage.Map{}) else storage.group_map;
    return groupEql(tag, before, after);
}

fn groupEql(comptime tag: zss.values.groups.Tag, a: Database.Storage.Map, b: Database.Storage.Map) bool {
    const a_value = a.getPtrConst(tag);
    const b_value = b.getPtrConst(tag);
    if (a_value == null or b_value == null) return a_value == null and b_value == null;
    const CascadedValues = tag.CascadedValues();
    if (comptime Database.Storage.canFitWithinUsize(CascadedValues)) {
        const av: *const CascadedValues = @ptrCast(a_value.?);
        const bv: *const CascadedValues = @ptrCast(b_value.?);
        return std.meta.eql(av.*, bv.*);
    }
    const av: *const CascadedValues = @ptrFromInt(a_value.?.*);
    const bv: *const CascadedValues = @ptrFromInt(b_value.?.*);
    return av == bv or std.meta.eql(av.*, bv.*);
}

/// The origins and importances in the order `run` traverses them.
const restyle_phases = [_]struct { origin: Origin, importances: []const Importance }{
    .{ .origin = .transition, .importances = &.{.normal} },
    .{ .origin = .user_agent, .importances = &.{.important} },
    .{ .origin = .user, .importances = &.{.important} },
    .{ .origin = .animation, .importances = &.{.normal} },
    .{ .origin = .author, .importances = &.{ .important, .normal } },
    .{ .origin = .user, .importances = &.{.normal} },
    .{ .origin = .user_agent, .importances = &.{.normal} },
};

/// The rule indexes `restyle` matches elements against, built once for a
/// cascade list. They stay valid while the list's sources keep their
/// selectors and the `Environment` they were interned in lives (a host that
/// changes a style sheet builds a new environment, and new indexes).
pub const RestyleIndexes = struct {
    arena: std.heap.ArenaAllocator,
    /// Per `restyle_phases` entry, the indexes of its sources in order.
    phases: [restyle_phases.len][]const SourceIndex,

    const SourceIndex = struct { source: *const Source, index: RuleIndex };

    /// Whether some selector of the list tests the attribute `name` (anywhere: in a
    /// compound, a nested list, a `:has()` argument). When none does, a change of that
    /// attribute changes no selector match.
    pub fn testsAttribute(indexes: *const RestyleIndexes, name: Environment.AttributeName) bool {
        for (indexes.phases) |sources| {
            for (sources) |*entry| if (entry.index.tested_attributes.contains(name)) return true;
        }
        return false;
    }

    pub fn init(list: *const List, allocator: Allocator) !RestyleIndexes {
        var indexes: RestyleIndexes = .{ .arena = .init(allocator), .phases = undefined };
        errdefer indexes.arena.deinit();
        const arena = indexes.arena.allocator();
        var sources: std.ArrayListUnmanaged(*const Source) = .{};
        for (restyle_phases, &indexes.phases) |phase, *out| {
            sources.clearRetainingCapacity();
            const roots = switch (phase.origin) {
                .user => list.user,
                .animation => list.animation,
                .transition => list.transition,
                .author => list.author,
                .user_agent => list.user_agent,
            };
            for (roots) |root| try collectSources(root, &sources, arena);
            const entries = try arena.alloc(SourceIndex, sources.items.len);
            for (sources.items, entries) |source, *entry| {
                entry.* = .{ .source = source, .index = try RuleIndex.build(source, phase.importances, arena) };
            }
            out.* = entries;
        }
        return indexes;
    }

    pub fn deinit(indexes: *RestyleIndexes) void {
        indexes.arena.deinit();
    }
};

/// Re-run the cascade for `nodes` against `indexes` (built for the same
/// cascade list and environment).
/// `changed`, if not null, receives the elements among `nodes` whose
/// cascaded values may differ from before: their applied declaration
/// blocks changed, or they have or had ::before / ::after values.
pub fn restyle(indexes: *const RestyleIndexes, env: *Environment, requested: []const Environment.NodeId, temp_allocator: Allocator, changed: ?*std.ArrayListUnmanaged(Change)) !void {
    // The computed custom property maps no storage references any more: freed
    // before this restyle replaces more (`zss.custom_properties.sweepMaps`).
    try zss.custom_properties.sweepMaps(&env.cascade_db, env.allocator, temp_allocator);
    var ctx = RunContext{ .arena = .init(temp_allocator) };
    defer ctx.arena.deinit();
    const allocator = ctx.arena.allocator();
    const nodes = try withPlaceholders(env, requested, allocator);

    var candidates: std.ArrayListUnmanaged(SelectorEntry) = .{};
    for (restyle_phases, indexes.phases) |phase, sources| {
        ctx.origin = phase.origin;
        for (sources) |entry_source| {
            const source = entry_source.source;
            const index = &entry_source.index;
            const data = source.selector_data.items;
            // A source of a shadow tree (CSS Scoping 1): its rules apply in its own
            // tree scope; its `:host` rules to the host and its `::slotted()` rules
            // to the elements assigned to its slots, as in `applySourceImpl`.
            const shadow_scoped = source.scope != Source.any_scope and source.scope != 0;
            const scope_host: ?Environment.NodeId = if (shadow_scoped) env.scopeHost(source.scope) else null;
            var assignments: std.ArrayListUnmanaged(Environment.SlotAssignment) = .empty;
            if (shadow_scoped) try env.scopeSlotAssignments(source.scope, &assignments, allocator);
            for (nodes) |node| {
                if (env.getNodeProperty(.category, node) != .element) continue;
                // A ::placeholder node takes its parent's ::placeholder declarations.
                if (env.placeholder_nodes.contains(node)) continue;
                // As in `applySourceImpl`: style attributes, then rules,
                // then presentational hints.
                for (phase.importances) |importance| {
                    const style_attrs = switch (importance) {
                        .important => source.style_attrs_important,
                        .normal => source.style_attrs_normal,
                    };
                    if (style_attrs.get(node)) |block| try ctx.appendDeclBlock(node, block, importance);
                }
                // A scoped source's rules apply to the elements of its own tree scope only.
                const in_scope = source.scope == Source.any_scope or env.nodeScope(node) == source.scope;
                if (in_scope) {
                    try index.candidates(env, node, &candidates, allocator);
                    for (candidates.items) |*entry| {
                        if (!zss.selectors.matchElementInScope(data, entry.selector, env, node, allocator, source.scope)) continue;
                        if (!entry.conditionHolds(env, source, node, allocator)) continue;
                        switch (entry.pseudo) {
                            .none => try ctx.appendDeclBlock(node, entry.block, entry.importance),
                            .before => try ctx.appendPseudoDeclBlock(node, .before, entry.block, entry.importance),
                            .after => try ctx.appendPseudoDeclBlock(node, .after, entry.block, entry.importance),
                            .marker => try ctx.appendPseudoDeclBlock(node, .marker, entry.block, entry.importance),
                            .placeholder => try ctx.appendPseudoDeclBlock(node, .placeholder, entry.block, entry.importance),
                            .unrecognized, .slotted => {},
                        }
                    }
                }
                if (shadow_scoped) for (phase.importances) |importance| {
                    const list = switch (importance) {
                        .important => source.selectors_important,
                        .normal => source.selectors_normal,
                    };
                    // :host rules (§3.1), on the shadow host.
                    if (scope_host) |host| if (std.meta.eql(host, node)) {
                        for (list.items(.selector), list.items(.block), list.items(.condition)) |sel, block, condition| {
                            if (!rightmostCompoundHasHost(data, sel)) continue;
                            if (selectors.extractPseudoElement(data, sel) != null) continue;
                            if (!zss.selectors.matchElementInScope(data, sel, env, host, allocator, source.scope)) continue;
                            if (condition != 0 and !zss.containers.holds(env, source.container_conditions.items, condition, host, false, allocator)) continue;
                            try ctx.appendDeclBlock(host, block, importance);
                        }
                    };
                    // ::slotted() rules (§3.2), on an element assigned to a slot of this tree.
                    for (assignments.items) |a| {
                        if (!std.meta.eql(a.node, node)) continue;
                        for (list.items(.selector), list.items(.block), list.items(.condition)) |sel, block, condition| {
                            if (selectors.extractPseudoElement(data, sel) != .slotted) continue;
                            if (!zss.selectors.matchElementInScope(data, sel, env, a.slot, allocator, source.scope)) continue;
                            if (!zss.selectors.matchSlottedArgument(data, sel, env, a.node, allocator)) continue;
                            if (condition != 0 and !zss.containers.holds(env, source.container_conditions.items, condition, a.node, false, allocator)) continue;
                            try ctx.appendDeclBlock(a.node, block, importance);
                        }
                    }
                };
                for (phase.importances) |importance| {
                    if (importance != .normal) continue;
                    if (source.hintsFor(node)) |block| try ctx.appendDeclBlock(node, block, importance);
                }
            }
        }
    }

    try env.cascade_db.ensureNodes(env.allocator, env.node_count);
    for (nodes) |node| {
        if (env.getNodeProperty(.category, node) != .element) continue;
        const storage = try env.cascade_db.addStorage(env.allocator, node);
        const old_hash = storage.applied_hash;
        var previous: ?Change.Previous = null;
        if (changed != null) previous = try .init(temp_allocator, storage);
        // The computed custom properties stay until they are resolved again:
        // `custom_properties.resolveSubtrees` compares the new ones with them.
        const computed_custom = storage.computed_custom;
        // The lists' buffers go back to the pool after `keepResolved` reads them.
        const old_pending = storage.pending;
        const old_rtl_pending = storage.rtl_pending;
        // Its structs go back to the pool (the `Previous` above has copies).
        try Database.Storage.releaseGroups(storage, &env.cascade_db, env.allocator);
        storage.reset();
        storage.computed_custom = computed_custom;
        storage.applied_hash = 0;
        const own_blocks = if (!env.placeholder_nodes.contains(node))
            ctx.element_to_decl_block_list.getPtr(node)
        else if (node.parent(env)) |host|
            ctx.pseudo_to_decl_block_list.getPtr(.{ .node = host, .pseudo = .placeholder })
        else
            null;
        if (own_blocks) |blocks| try applyInCascadeOrder(env, storage, blocks.items);
        // The element's ::before / ::after: whether what applies to them changed
        // (the declarations applied, in order: `applied_hash`), or one came or
        // went. Unchanged ones say nothing about the element's own change.
        var pseudo_changed = false;
        inline for (.{ .before, .after, .marker }) |pseudo| {
            const key: Database.PseudoKey = .{ .node = node, .pseudo = pseudo };
            // A ::before / ::after that generated a box has its values on its node
            // (`Environment.createPseudoNodes`; a restyle keeps the node). A ::marker's
            // stay keyed by the element: its node's are built by `zss.counters`.
            const old_pseudo_hash: ?u64 = if (env.cascade_db.getPseudoStorage(node, pseudo)) |ps|
                ps.applied_hash
            else if (comptime pseudo == .marker)
                null
            else if (env.pseudoElementNode(node, pseudo)) |pseudo_node|
                if (env.cascade_db.getStorage(pseudo_node)) |ps| ps.applied_hash else null
            else
                null;
            if (ctx.pseudo_to_decl_block_list.getPtr(key)) |blocks| {
                const pseudo_storage = try env.cascade_db.addPseudoStorage(env.allocator, node, pseudo);
                try Database.Storage.release(pseudo_storage, &env.cascade_db, env.allocator);
                pseudo_storage.reset();
                pseudo_storage.applied_hash = 0;
                try applyInCascadeOrder(env, pseudo_storage, blocks.items);
                if (old_pseudo_hash == null or old_pseudo_hash.? != pseudo_storage.applied_hash) pseudo_changed = true;
            } else if (env.cascade_db.pseudo_map.fetchRemove(key)) |removed| {
                var storage_copy = removed.value;
                storage_copy.custom_properties.deinit(env.allocator);
                try Database.Storage.release(&storage_copy, &env.cascade_db, env.allocator);
                pseudo_changed = true;
            } else if (old_pseudo_hash != null) {
                // Its node stays until `Environment.discardStalePseudoNodesOf`.
                pseudo_changed = true;
            }
        }
        // The same blocks: no `Change` says that what its var() substitute differs
        // (an ancestor's custom properties changed), so `custom_properties`
        // compares that with what it substituted before.
        if (storage.applied_hash == old_hash) {
            Database.Storage.keepResolved(storage.pending.items, old_pending.items);
            Database.Storage.keepResolved(storage.rtl_pending.items, old_rtl_pending.items);
        }
        if (old_pending.capacity != 0) try Database.Pool.freeSlice(&env.cascade_db, env.allocator, old_pending.allocatedSlice());
        if (old_rtl_pending.capacity != 0) try Database.Pool.freeSlice(&env.cascade_db, env.allocator, old_rtl_pending.allocatedSlice());
        if (changed) |list_out| {
            if (pseudo_changed or storage.applied_hash != old_hash) {
                if (pseudo_changed) {
                    if (previous) |*p| p.deinit(temp_allocator);
                    previous = null;
                }
                try list_out.append(temp_allocator, .{ .node = node, .previous = previous });
                previous = null;
            }
        }
        // No `Change` took it: its copies go.
        if (previous) |*p| p.deinit(temp_allocator);
    }
}

/// Whether some rule of the author sources of `list` stands under an `@container`
/// condition: the document's styles then depend on its layout (`zss.containers`).
/// `nodes` with the ::placeholder node of each of them and the parent of each
/// ::placeholder node among them: the two are restyled together (the node's
/// declarations are its parent's ::placeholder ones).
fn withPlaceholders(env: *const Environment, nodes: []const Environment.NodeId, arena: Allocator) ![]const Environment.NodeId {
    if (env.placeholder_nodes.count() == 0) return nodes;
    var set: std.AutoHashMapUnmanaged(Environment.NodeId, void) = .empty;
    for (nodes) |node| try set.put(arena, node, {});
    var extra: std.ArrayListUnmanaged(Environment.NodeId) = .empty;
    var it = env.placeholder_nodes.keyIterator();
    while (it.next()) |node_ptr| {
        const node = node_ptr.*;
        const host = node.parent(env) orelse continue;
        const has_node = set.contains(node);
        const has_host = set.contains(host);
        if (has_node and !has_host) try extra.append(arena, host);
        if (has_host and !has_node) try extra.append(arena, node);
    }
    if (extra.items.len == 0) return nodes;
    const all = try arena.alloc(Environment.NodeId, nodes.len + extra.items.len);
    @memcpy(all[0..nodes.len], nodes);
    @memcpy(all[nodes.len..], extra.items);
    return all;
}

pub fn listHasContainerConditions(list: *const List) bool {
    for (list.author) |node| if (nodeHasContainerConditions(node)) return true;
    return false;
}

fn nodeHasContainerConditions(node: *const Node) bool {
    switch (node.*) {
        .leaf => |source| return source.container_conditions.items.len != 0,
        .inner => |children| {
            for (children) |child| if (nodeHasContainerConditions(child)) return true;
            return false;
        },
    }
}

/// The leaf sources under `node`, in the order `traverseList` visits them.
fn collectSources(node: *const Node, out: *std.ArrayListUnmanaged(*const Source), allocator: Allocator) !void {
    switch (node.*) {
        .leaf => |source| try out.append(allocator, source),
        .inner => |children| for (children) |child| try collectSources(child, out, allocator),
    }
}

/// Apply one element's declaration blocks, collected origin by origin (transitions, UA
/// important, user important, animations, author, user normal, UA normal) and within an
/// origin style attributes, then rules in specificity order, then
/// presentational hints. Applying is first-wins, so the blocks go in
/// cascade order (CSS Cascade 4 §6.1): transitions first, then important ones before
/// normal ones — an author `!important` rule beats a normal style attribute. The sort
/// is stable, so the order within each rank is kept.
fn applyInCascadeOrder(env: *Environment, storage: *Database.Storage, items: []RunContext.BlockImportance) !void {
    std.sort.insertion(RunContext.BlockImportance, items, {}, struct {
        fn rank(x: RunContext.BlockImportance) u2 {
            return if (x.transition) 0 else if (x.importance == .important) 1 else 2;
        }
        fn lessThan(_: void, a: RunContext.BlockImportance, b: RunContext.BlockImportance) bool {
            return rank(a) < rank(b);
        }
    }.lessThan);
    var hasher = std.hash.Wyhash.init(0);
    storage.devolved = false;
    for (items) |item| {
        if (item.author and env.decls.disablesNativeAppearance(item.block)) storage.devolved = true;
        try storage.applyDeclBlock(&env.cascade_db, env.allocator, &env.decls, item.block, item.importance);
        hasher.update(std.mem.asBytes(&@as(u64, @intFromEnum(item.block))));
        hasher.update(&.{@intFromEnum(item.importance)});
    }
    // 0 is reserved for "no blocks".
    storage.applied_hash = if (items.len == 0) 0 else hasher.final() | 1;
}

fn traverseList(ctx: *RunContext, list: *const List, env: *const Environment, origin: Origin, importance: Importance) !void {
    ctx.origin = origin;
    const node_list = switch (origin) {
        .user => list.user,
        .animation => list.animation,
        .transition => list.transition,
        .author => list.author,
        .user_agent => list.user_agent,
    };
    const allocator = ctx.arena.allocator();

    assert(ctx.cascade_node_stack.top == null);
    ctx.cascade_node_stack.top = node_list;
    while (ctx.cascade_node_stack.top) |*top| {
        if (top.*.len == 0) {
            _ = ctx.cascade_node_stack.pop();
            continue;
        }
        const node: *const Node = top.*[0];
        top.* = top.*[1..];

        switch (node.*) {
            .inner => |inner| try ctx.cascade_node_stack.push(allocator, inner),
            .leaf => |source| try applySource(ctx, source, env, importance),
        }
    }
}

fn traverseListMerged(ctx: *RunContext, list: *const List, env: *const Environment, origin: Origin) !void {
    ctx.origin = origin;
    const node_list = switch (origin) {
        .user => list.user,
        .animation => list.animation,
        .transition => list.transition,
        .author => list.author,
        .user_agent => list.user_agent,
    };
    const allocator = ctx.arena.allocator();

    assert(ctx.cascade_node_stack.top == null);
    ctx.cascade_node_stack.top = node_list;
    while (ctx.cascade_node_stack.top) |*top| {
        if (top.*.len == 0) {
            _ = ctx.cascade_node_stack.pop();
            continue;
        }
        const node: *const Node = top.*[0];
        top.* = top.*[1..];

        switch (node.*) {
            .inner => |inner| try ctx.cascade_node_stack.push(allocator, inner),
            .leaf => |source| try applySourceMerged(ctx, source, env),
        }
    }
}

fn applySource(ctx: *RunContext, source: *const Source, env: *const Environment, importance: Importance) !void {
    const selector_list = switch (importance) {
        .important => source.selectors_important,
        .normal => source.selectors_normal,
    };
    const style_attrs = switch (importance) {
        .important => source.style_attrs_important,
        .normal => source.style_attrs_normal,
    };
    if (selector_list.len == 0 and style_attrs.count() == 0 and
        (importance != .normal or !source.hasHints()))
        return;
    const importances: []const Importance = &.{importance};
    try applySourceImpl(ctx, source, env, importances);
}

fn applySourceMerged(ctx: *RunContext, source: *const Source, env: *const Environment) !void {
    const importances: []const Importance = &.{ .important, .normal };
    try applySourceImpl(ctx, source, env, importances);
}

fn applySourceImpl(ctx: *RunContext, source: *const Source, env: *const Environment, importances: []const Importance) !void {
    const t0 = std.time.milliTimestamp();
    for (importances) |importance| {
        const style_attrs = switch (importance) {
            .important => source.style_attrs_important,
            .normal => source.style_attrs_normal,
        };
        var it = style_attrs.iterator();
        while (it.next()) |entry| {
            const node = entry.key_ptr.*;
            switch (env.getNodeProperty(.category, node)) {
                .text => unreachable,
                .element => {},
            }
            const block = entry.value_ptr.*;
            try ctx.appendDeclBlock(node, block, importance);
        }
    }

    const t_attrs = std.time.milliTimestamp();
    const allocator = ctx.arena.allocator();
    const data = source.selector_data.items;

    var rule_index = try RuleIndex.build(source, importances, allocator);
    const id_index = &rule_index.id_index;
    const class_index = &rule_index.class_index;
    const type_index = &rule_index.type_index;
    const universal = &rule_index.universal;
    const positional_selectors = rule_index.positional_selectors;
    const state_selectors = rule_index.state_selectors;
    const constraint_selectors = rule_index.constraint_selectors;

    const t_index = std.time.milliTimestamp();

    // Document-level pre-filter: eliminate selectors whose requirements
    // can never be satisfied by any element in this document.
    try ctx.ensureDocHashes(env);
    var killed_total: usize = 0;
    {
        killed_total += filterDeadSelectors(universal, data, &ctx.doc_hashes);
        var cls_it = class_index.iterator();
        while (cls_it.next()) |entry| {
            killed_total += filterDeadSelectors(entry.value_ptr, data, &ctx.doc_hashes);
        }
        var type_it = type_index.iterator();
        while (type_it.next()) |entry| {
            killed_total += filterDeadSelectors(entry.value_ptr, data, &ctx.doc_hashes);
        }
        var id_it = id_index.iterator();
        while (id_it.next()) |entry| {
            killed_total += filterDeadSelectors(entry.value_ptr, data, &ctx.doc_hashes);
        }
    }
    const t_filter = std.time.milliTimestamp();

    // Two-level cache:
    // L1 (full_cache): keyed by (tag, classes, parent) — full sharing for siblings
    // L2 (cross_cache): keyed by (tag, classes) — fast_match blocks shared cross-parent,
    //                    dependent candidates re-evaluated per element
    // The keys are hashes: a hit is taken only once `facts`/`node` compare equal
    // (`SharingFacts`).
    const FullCacheResult = struct {
        facts: SharingFacts,
        element_blocks: []const RunContext.BlockImportance,
        pseudo_before_blocks: []const RunContext.BlockImportance,
        pseudo_after_blocks: []const RunContext.BlockImportance,
        pseudo_marker_blocks: []const RunContext.BlockImportance,
        pseudo_placeholder_blocks: []const RunContext.BlockImportance,
    };
    // Blocks are applied first-wins in cascade-priority order (the selector
    // lists arrive sorted winner-first), so an L2 hit must re-merge the shared
    // fast entries with the re-evaluated dependents by that same order rather
    // than appending fast blocks first — the entries, not just their blocks,
    // are cached for that.
    const CrossCacheData = struct {
        node: Environment.NodeId,
        fast_entries: []const SelectorEntry,
        dependent_candidates: []const SelectorEntry,
    };
    const entryLessThan = struct {
        fn lessThan(_: void, a: SelectorEntry, b: SelectorEntry) bool {
            if (a.importance != b.importance)
                return @intFromEnum(a.importance) > @intFromEnum(b.importance);
            return a.source_order < b.source_order;
        }
    }.lessThan;
    var full_cache = std.AutoArrayHashMapUnmanaged(u64, FullCacheResult).empty;
    var cross_cache = std.AutoArrayHashMapUnmanaged(u64, CrossCacheData).empty;
    var full_hit_count: u32 = 0;
    var cross_hit_count: u32 = 0;
    var dep_match_count: u32 = 0;
    var dep_bloom_reject: u32 = 0;
    var dep_alt_bloom_reject: u32 = 0;
    var dep_no_bloom: u32 = 0;
    var dep_match_elem: u32 = 0;
    var element_collect = std.ArrayListUnmanaged(RunContext.BlockImportance){};
    var pseudo_before_collect = std.ArrayListUnmanaged(RunContext.BlockImportance){};
    var pseudo_after_collect = std.ArrayListUnmanaged(RunContext.BlockImportance){};
    var pseudo_marker_collect = std.ArrayListUnmanaged(RunContext.BlockImportance){};
    var pseudo_placeholder_collect = std.ArrayListUnmanaged(RunContext.BlockImportance){};
    var fast_entries_collect = std.ArrayListUnmanaged(SelectorEntry){};
    var dependent_collect = std.ArrayListUnmanaged(SelectorEntry){};
    var hit_merged = std.ArrayListUnmanaged(SelectorEntry){};

    var merged = std.ArrayListUnmanaged(SelectorEntry){};
    var bloom = AncestorBloom{};
    var ancestor_node_stack = std.ArrayListUnmanaged(Environment.NodeId){};
    var node_count: u32 = 0;
    assert(ctx.document_node_stack.top == null);
    ctx.document_node_stack.top = env.root_node;
    while (ctx.document_node_stack.top) |*top| {
        const node = top.* orelse {
            _ = ctx.document_node_stack.pop();
            if (ancestor_node_stack.pop()) |parent| {
                bloom.removeNode(env, parent);
            }
            continue;
        };
        top.* = node.nextSibling(env);
        switch (env.getNodeProperty(.category, node)) {
            .text => continue,
            .element => {},
        }
        if (node.firstChild(env)) |first_child| {
            bloom.addNode(env, node);
            try ancestor_node_stack.append(allocator, node);
            try ctx.document_node_stack.push(allocator, first_child);
        }

        // A scoped source applies to the elements of its own tree scope only.
        if (source.scope != Source.any_scope and env.nodeScope(node) != source.scope) continue;

        node_count += 1;
        const element_type = env.getNodeProperty(.type, node);
        const has_id = env.nodes_to_ids.get(node) != null;

        // Compute keys for both cache levels
        var cross_key: u64 = @intFromEnum(element_type.name) ^ (@as(u64, @intFromEnum(element_type.namespace)) << 40);
        if (env.nodes_to_classes.get(node)) |cls_list| {
            for (cls_list) |cls| cross_key = cross_key *% 31 +% @intFromEnum(cls);
        }
        var full_key: u64 = cross_key;
        if (node.parent(env)) |p| {
            const parent_bits: u128 = @bitCast(p);
            full_key ^= @as(u64, @truncate(parent_bits)) *% 0x9e3779b97f4a7c15;
            full_key ^= @as(u64, @truncate(parent_bits >> 64)) *% 0x517cc1b727220a95;
        }
        // L1 shares the *whole* verdict between siblings, including the
        // dependent (non-fast) selectors — so two siblings may share only if
        // everything those selectors can look at is equal: the attributes
        // they test ([attr], and the ones pseudo-classes such as :checked
        // and :lang read) and, when the sheet has sibling-sensitive
        // selectors, their position among their siblings.
        if (env.nodes_to_attributes.get(node)) |attrs| {
            for (attrs) |attr| {
                if (!rule_index.tested_attributes.contains(attr.name) and !ctx.readByPseudoClasses(attr.name)) continue;
                full_key = full_key *% 0x100000001b3 +% (@as(u64, @intFromEnum(attr.name)) << 32) +% @intFromEnum(attr.value);
                if (attr.namespace != .none) full_key = full_key *% 0x100000001b3 +% @intFromEnum(attr.namespace);
            }
        }
        const facts: SharingFacts = .{
            .node = node,
            .position = if (positional_selectors) positionalFacts(env, node) else @splat(0),
            .state = if (state_selectors) elementStateBits(env, node, constraint_selectors) else 0,
        };
        full_key ^= hashFacts(facts.position, facts.state);
        // Siblings have one set of ancestors, so one query container — but for
        // their pseudo-elements, whose container may be the element itself.
        if (rule_index.container_conditions) full_key ^= zss.containers.ownSignature(env, node) *% 0x9e3779b97f4a7c15;

        if (!has_id) {
            // L1: same-parent full sharing (siblings skip all matching)
            const l1: ?FullCacheResult = if (full_cache.get(full_key)) |c| (if (std.meta.eql(c.facts.position, facts.position) and
                c.facts.state == facts.state and
                std.meta.eql(c.facts.node.parent(env), node.parent(env)) and
                sameTypeAndClasses(env, c.facts.node, node) and
                sameReadAttributes(env, c.facts.node, node, ctx, &rule_index) and
                (!rule_index.container_conditions or zss.containers.sameOwn(env, c.facts.node, node))) c else null) else null;
            if (l1) |cached| {
                for (cached.element_blocks) |bi| {
                    try ctx.appendDeclBlock(node, bi.block, bi.importance);
                }
                for (cached.pseudo_before_blocks) |bi| {
                    try ctx.appendPseudoDeclBlock(node, .before, bi.block, bi.importance);
                }
                for (cached.pseudo_after_blocks) |bi| {
                    try ctx.appendPseudoDeclBlock(node, .after, bi.block, bi.importance);
                }
                for (cached.pseudo_marker_blocks) |bi| {
                    try ctx.appendPseudoDeclBlock(node, .marker, bi.block, bi.importance);
                }
                for (cached.pseudo_placeholder_blocks) |bi| {
                    try ctx.appendPseudoDeclBlock(node, .placeholder, bi.block, bi.importance);
                }
                full_hit_count += 1;
                continue;
            }

            // L2: cross-parent sharing (fast entries shared, dependents re-evaluated)
            const l2: ?CrossCacheData = if (cross_cache.get(cross_key)) |c| (if (sameTypeAndClasses(env, c.node, node)) c else null) else null;
            if (l2) |cached| {
                hit_merged.clearRetainingCapacity();
                try hit_merged.appendSlice(allocator, cached.fast_entries);
                for (cached.dependent_candidates) |*entry| {
                    dep_match_count += 1;
                    const matched = blk: {
                        if (entry.ancestor_hashes) |ah| {
                            if (!ah.mightMatchBloom(&bloom)) {
                                dep_bloom_reject += 1;
                                break :blk false;
                            }
                        } else if (entry.alt_ancestor_hashes) |alts| {
                            var any_alt_match = false;
                            for (alts) |ah| {
                                if (ah.mightMatchBloom(&bloom)) {
                                    any_alt_match = true;
                                    break;
                                }
                            }
                            if (!any_alt_match) {
                                dep_alt_bloom_reject += 1;
                                break :blk false;
                            }
                        } else {
                            dep_no_bloom += 1;
                        }
                        dep_match_elem += 1;
                        break :blk zss.selectors.matchElementInScope(data, entry.selector, env, node, allocator, source.scope) and
                            entry.conditionHolds(env, source, node, allocator);
                    };
                    if (matched) try hit_merged.append(allocator, entry.*);
                }
                // Same first-wins order as the full-miss path.
                std.mem.sortUnstable(SelectorEntry, hit_merged.items, {}, entryLessThan);

                element_collect.clearRetainingCapacity();
                pseudo_before_collect.clearRetainingCapacity();
                pseudo_after_collect.clearRetainingCapacity();
                pseudo_marker_collect.clearRetainingCapacity();
                pseudo_placeholder_collect.clearRetainingCapacity();
                for (hit_merged.items) |entry| {
                    const bi = RunContext.BlockImportance{ .block = entry.block, .importance = entry.importance };
                    switch (entry.pseudo) {
                        .none => {
                            try ctx.appendDeclBlock(node, entry.block, entry.importance);
                            try element_collect.append(allocator, bi);
                        },
                        .before => {
                            try ctx.appendPseudoDeclBlock(node, .before, entry.block, entry.importance);
                            try pseudo_before_collect.append(allocator, bi);
                        },
                        .after => {
                            try ctx.appendPseudoDeclBlock(node, .after, entry.block, entry.importance);
                            try pseudo_after_collect.append(allocator, bi);
                        },
                        .marker => {
                            try ctx.appendPseudoDeclBlock(node, .marker, entry.block, entry.importance);
                            try pseudo_marker_collect.append(allocator, bi);
                        },
                        .placeholder => {
                            try ctx.appendPseudoDeclBlock(node, .placeholder, entry.block, entry.importance);
                            try pseudo_placeholder_collect.append(allocator, bi);
                        },
                        .unrecognized, .slotted => {},
                    }
                }
                // Populate L1 for this (tag, classes, attributes, position, parent) combo
                const duped_elem = try allocator.dupe(RunContext.BlockImportance, element_collect.items);
                const duped_before = try allocator.dupe(RunContext.BlockImportance, pseudo_before_collect.items);
                const duped_after = try allocator.dupe(RunContext.BlockImportance, pseudo_after_collect.items);
                const duped_marker = try allocator.dupe(RunContext.BlockImportance, pseudo_marker_collect.items);
                const duped_placeholder = try allocator.dupe(RunContext.BlockImportance, pseudo_placeholder_collect.items);
                try full_cache.put(allocator, full_key, .{
                    .facts = facts,
                    .element_blocks = duped_elem,
                    .pseudo_before_blocks = duped_before,
                    .pseudo_after_blocks = duped_after,
                    .pseudo_marker_blocks = duped_marker,
                    .pseudo_placeholder_blocks = duped_placeholder,
                });
                cross_hit_count += 1;
                continue;
            }
        }

        // Full miss: collect candidates and match
        try rule_index.candidates(env, node, &merged, allocator);

        element_collect.clearRetainingCapacity();
        pseudo_before_collect.clearRetainingCapacity();
        pseudo_after_collect.clearRetainingCapacity();
        pseudo_marker_collect.clearRetainingCapacity();
        pseudo_placeholder_collect.clearRetainingCapacity();
        fast_entries_collect.clearRetainingCapacity();
        dependent_collect.clearRetainingCapacity();

        for (merged.items) |entry| {
            const matched = (entry.fast_match or blk: {
                if (entry.ancestor_hashes) |ah| {
                    if (!ah.mightMatchBloom(&bloom)) break :blk false;
                } else if (entry.alt_ancestor_hashes) |alts| {
                    var any_alt_match = false;
                    for (alts) |ah| {
                        if (ah.mightMatchBloom(&bloom)) {
                            any_alt_match = true;
                            break;
                        }
                    }
                    if (!any_alt_match) break :blk false;
                }
                break :blk zss.selectors.matchElementInScope(data, entry.selector, env, node, allocator, source.scope);
            }) and entry.conditionHolds(env, source, node, allocator);
            // Classify for cross_cache:
            // - fast_match / element_only matched → shared blocks (no re-eval on L2 hit)
            // - ancestor-dependent → dependent_candidates (re-eval per L2 hit)
            // An element-only selector is shareable across the L2 key (tag +
            // classes) only if nothing in it can tell two such elements apart
            // — attributes and the structural/state pseudo-classes can.
            // A rule under `@container` depends on the element's ancestors (its query
            // container) whatever its selector.
            if (entry.condition == 0 and (entry.fast_match or (isElementOnly(data, entry.selector) and rightmostCompoundIsSelfInvariant(data, entry.selector)))) {
                if (matched) try fast_entries_collect.append(allocator, entry);
            } else {
                try dependent_collect.append(allocator, entry);
            }
            if (matched) {
                const bi = RunContext.BlockImportance{ .block = entry.block, .importance = entry.importance };
                switch (entry.pseudo) {
                    .none => {
                        try ctx.appendDeclBlock(node, entry.block, entry.importance);
                        try element_collect.append(allocator, bi);
                    },
                    .before => {
                        try ctx.appendPseudoDeclBlock(node, .before, entry.block, entry.importance);
                        try pseudo_before_collect.append(allocator, bi);
                    },
                    .after => {
                        try ctx.appendPseudoDeclBlock(node, .after, entry.block, entry.importance);
                        try pseudo_after_collect.append(allocator, bi);
                    },
                    .marker => {
                        try ctx.appendPseudoDeclBlock(node, .marker, entry.block, entry.importance);
                        try pseudo_marker_collect.append(allocator, bi);
                    },
                    .placeholder => {
                        try ctx.appendPseudoDeclBlock(node, .placeholder, entry.block, entry.importance);
                        try pseudo_placeholder_collect.append(allocator, bi);
                    },
                    .unrecognized, .slotted => {},
                }
            }
        }

        if (!has_id) {
            // Populate L1 (full cache) for same-parent siblings
            const duped_elem = try allocator.dupe(RunContext.BlockImportance, element_collect.items);
            const duped_before = try allocator.dupe(RunContext.BlockImportance, pseudo_before_collect.items);
            const duped_after = try allocator.dupe(RunContext.BlockImportance, pseudo_after_collect.items);
            const duped_marker = try allocator.dupe(RunContext.BlockImportance, pseudo_marker_collect.items);
            const duped_placeholder = try allocator.dupe(RunContext.BlockImportance, pseudo_placeholder_collect.items);
            try full_cache.put(allocator, full_key, .{
                .facts = facts,
                .element_blocks = duped_elem,
                .pseudo_before_blocks = duped_before,
                .pseudo_after_blocks = duped_after,
                .pseudo_marker_blocks = duped_marker,
                .pseudo_placeholder_blocks = duped_placeholder,
            });
            // Populate L2 (cross cache) if first encounter of this (tag, classes)
            if (!cross_cache.contains(cross_key)) {
                const duped_fast = try allocator.dupe(SelectorEntry, fast_entries_collect.items);
                const duped_dep = try allocator.dupe(SelectorEntry, dependent_collect.items);
                try cross_cache.put(allocator, cross_key, .{
                    .node = node,
                    .fast_entries = duped_fast,
                    .dependent_candidates = duped_dep,
                });
            }
        }
    }
    // :host rules (CSS Scoping 1 §3.1) apply to the shadow host, an element of
    // the outer scope that the node loop above skipped for this source.
    if (source.scope != Source.any_scope and source.scope != 0) {
        if (env.scopeHost(source.scope)) |host| {
            for (importances) |importance| {
                const list = switch (importance) {
                    .important => source.selectors_important,
                    .normal => source.selectors_normal,
                };
                for (list.items(.selector), list.items(.block), list.items(.condition)) |sel, block, condition| {
                    if (!rightmostCompoundHasHost(data, sel)) continue;
                    if (selectors.extractPseudoElement(data, sel) != null) continue;
                    if (!zss.selectors.matchElementInScope(data, sel, env, host, allocator, source.scope)) continue;
                    if (condition != 0 and !zss.containers.holds(env, source.container_conditions.items, condition, host, false, allocator)) continue;
                    try ctx.appendDeclBlock(host, block, importance);
                }
            }
        }
    }
    // ::slotted() rules (CSS Scoping 1 §3.2): the selector matches a slot of
    // this tree; the declarations apply to the elements assigned to it that
    // match the pseudo-element's argument.
    if (source.scope != Source.any_scope and source.scope != 0) {
        var assignments: std.ArrayListUnmanaged(Environment.SlotAssignment) = .empty;
        try env.scopeSlotAssignments(source.scope, &assignments, allocator);
        if (assignments.items.len > 0) {
            for (importances) |importance| {
                const list = switch (importance) {
                    .important => source.selectors_important,
                    .normal => source.selectors_normal,
                };
                for (list.items(.selector), list.items(.block), list.items(.condition)) |sel, block, condition| {
                    if (selectors.extractPseudoElement(data, sel) != .slotted) continue;
                    var last_slot: ?Environment.NodeId = null;
                    var slot_matches = false;
                    for (assignments.items) |a| {
                        if (last_slot == null or !std.meta.eql(last_slot.?, a.slot)) {
                            last_slot = a.slot;
                            slot_matches = zss.selectors.matchElementInScope(data, sel, env, a.slot, allocator, source.scope);
                        }
                        if (!slot_matches) continue;
                        if (!zss.selectors.matchSlottedArgument(data, sel, env, a.node, allocator)) continue;
                        if (condition != 0 and !zss.containers.holds(env, source.container_conditions.items, condition, a.node, false, allocator)) continue;
                        try ctx.appendDeclBlock(a.node, block, importance);
                    }
                }
            }
        }
    }
    const t_dom = std.time.milliTimestamp();
    std.debug.print("[CASCADE-SRC] attrs={d}ms index={d}ms filter={d}ms(killed={d} doc_hashes={d}) dom_walk={d}ms nodes={d} L1_hit={d}/{d} L2_hit={d}/{d} dep={d}(bloom_rej={d} alt_bloom_rej={d} no_bloom={d} match_elem={d})\n", .{
        t_attrs - t0,
        t_index - t_attrs,
        t_filter - t_index,
        killed_total,
        ctx.doc_hashes.count(),
        t_dom - t_filter,
        node_count,
        full_hit_count,
        full_cache.count(),
        cross_hit_count,
        cross_cache.count(),
        dep_match_count,
        dep_bloom_reject,
        dep_alt_bloom_reject,
        dep_no_bloom,
        dep_match_elem,
    });

    for (importances) |importance| {
        if (importance == .normal) {
            const holder = source.hints_from orelse source;
            var it = holder.presentational_attrs_normal.iterator();
            while (it.next()) |entry| {
                const node = entry.key_ptr.*;
                switch (env.getNodeProperty(.category, node)) {
                    .text => unreachable,
                    .element => {},
                }
                const block = source.hintsFor(node) orelse continue;
                try ctx.appendDeclBlock(node, block, importance);
            }
        }
    }
}

test "sibling-dependent selectors are not shared between look-alike siblings" {
    const allocator = std.testing.allocator;

    // Four identical <p> siblings — the style-sharing caches' favourite case.
    const doc_source = try zss.syntax.SourceCode.init(
        \\root {
        \\  p {}
        \\  p {}
        \\  p {}
        \\  p {}
        \\}
    );
    var document = try zss.zml.parseAndCreateDocument(allocator, doc_source);
    defer document.deinit(allocator);
    const env = &document.env;

    const css = try zss.syntax.SourceCode.init(
        \\p { z-index: 0; }
        \\p:last-child { z-index: 1; }
        \\p:nth-child(odd) { z-index: 2; }
    );
    var stylesheet = try zss.Stylesheet.parseAndCreate(allocator, css, env);
    defer stylesheet.deinit(allocator);

    const cascade_list: List = .{ .author = &.{&.{ .leaf = &stylesheet.cascade_source }} };
    try run(&cascade_list, env, allocator);

    const expected = [_]i32{ 2, 0, 2, 1 };
    var actual: [4]i32 = undefined;
    var child = document.rootNode().?.firstChild(&document);
    var i: usize = 0;
    while (child) |node| : (child = node.nextSibling(&document)) {
        const zss_node = node.toZssNode(&document);
        const storage = env.cascade_db.getStorage(zss_node) orelse return error.TestFailure;
        const z = storage.getPtr(.z_index) orelse return error.TestFailure;
        actual[i] = z.z_index.declared.integer;
        i += 1;
    }
    try std.testing.expectEqual(@as(usize, 4), i);
    // Before the fix the L1/L2 sharing caches handed every look-alike sibling
    // the first one's verdict ([2, 2, 2, 2]), then applied the shared `p {}`
    // block ahead of the re-evaluated dependents ([2, 0, 0, 0]).
    try std.testing.expectEqualSlices(i32, &expected, &actual);
}

test "elements whose sharing keys collide do not share a verdict" {
    const allocator = std.testing.allocator;

    // developer.mozilla.org: `a.menu__tab-link` took `div.page-layout__banner`'s
    // rules. The sharing caches were keyed by `type * 31 + class` alone, so a
    // div and an a whose type ids differ by d and class ids by 31·d shared.
    const doc_source = try zss.syntax.SourceCode.init(
        \\root {
        \\  div {}
        \\  a {}
        \\}
    );
    var document = try zss.zml.parseAndCreateDocument(allocator, doc_source);
    defer document.deinit(allocator);
    const env = &document.env;

    const div_node = document.rootNode().?.firstChild(&document).?.toZssNode(&document);
    const a_node = document.rootNode().?.firstChild(&document).?.nextSibling(&document).?.toZssNode(&document);
    const div_type = env.getNodeProperty(.type, div_node);
    const a_type = env.getNodeProperty(.type, a_node);
    const oldKey = struct {
        fn f(t: Environment.ElementType, class: Environment.ClassName) u64 {
            const base: u64 = @intFromEnum(t.name) ^ (@as(u64, @intFromEnum(t.namespace)) << 40);
            return base *% 31 +% @intFromEnum(class);
        }
    }.f;
    var classes: [2048]Environment.ClassName = undefined;
    for (&classes, 0..) |*c, k| {
        var buf: [16]u8 = undefined;
        c.* = try env.addClassNameFromString(try std.fmt.bufPrint(&buf, "k{d}", .{k}));
    }
    const pair: [2]Environment.ClassName = found: for (classes) |cd| {
        for (classes) |ca| if (oldKey(div_type, cd) == oldKey(a_type, ca)) break :found .{ cd, ca };
    } else return error.NoCollidingClasses;
    try env.registerClasses(div_node, try env.allocator.dupe(Environment.ClassName, pair[0..1]));
    try env.registerClasses(a_node, try env.allocator.dupe(Environment.ClassName, pair[1..2]));

    const css = try zss.syntax.SourceCode.init(
        \\div { z-index: 1; }
        \\a { z-index: 2; }
    );
    var stylesheet = try zss.Stylesheet.parseAndCreate(allocator, css, env);
    defer stylesheet.deinit(allocator);
    const cascade_list: List = .{ .author = &.{&.{ .leaf = &stylesheet.cascade_source }} };
    try run(&cascade_list, env, allocator);

    const zOf = struct {
        fn f(e: *const Environment, node: Environment.NodeId) !i32 {
            const storage = e.cascade_db.getStorage(node) orelse return error.TestFailure;
            const z = storage.getPtr(.z_index) orelse return error.TestFailure;
            return z.z_index.declared.integer;
        }
    }.f;
    try std.testing.expectEqual(@as(i32, 1), try zOf(env, div_node));
    try std.testing.expectEqual(@as(i32, 2), try zOf(env, a_node));
}

test "Source.userActionMask names the user-action pseudo-classes a sheet observes" {
    const allocator = std.testing.allocator;
    const doc_source = try zss.syntax.SourceCode.init("body { div {} }");
    var document = try zss.zml.parseAndCreateDocument(allocator, doc_source);
    defer document.deinit(allocator);
    const env = &document.env;

    const Case = struct { css: []const u8, mask: selectors.UserActionMask };
    const cases = [_]Case{
        .{ .css = "div { color: red; } a.x > span { color: blue; }", .mask = .none },
        .{ .css = "a:hover { color: red; }", .mask = .{ .hover = true } },
        // The pseudo-class on a non-rightmost compound still observes the state.
        .{ .css = "li:hover > a { color: red; }", .mask = .{ .hover = true } },
        .{ .css = "input:focus { color: red; } :is(.a, .b:active) span { color: blue; }", .mask = .{ .focus = true, .active = true } },
        .{ .css = "div:not(:focus-within) { color: red; } p:focus-visible::before { content: 'x'; }", .mask = .{ .focus_within = true, .focus_visible = true } },
        .{ .css = ":checked, :disabled { color: red; }", .mask = .none },
    };
    for (cases) |case| {
        const css = try zss.syntax.SourceCode.init(case.css);
        var stylesheet = try zss.Stylesheet.parseAndCreate(allocator, css, env);
        defer stylesheet.deinit(allocator);
        try std.testing.expectEqual(case.mask, stylesheet.cascade_source.userActionMask());
    }
}

test "descendant and sibling combinators backtrack over candidates" {
    const allocator = std.testing.allocator;

    // Acid3 test 42's two shapes. Chain: #div1 > div2 > div3 > div4 > div5 > div6.
    // `#div1 > div div > div` must match div4, div5 AND div6 — for div5 the
    // middle `div` has to anchor at div2 (a child of #div1), not at the nearest
    // ancestor div3. Siblings: `#div1 ~ div div + div > div` matches only the
    // deepest element in the third sibling's subtree.
    const doc_source = try zss.syntax.SourceCode.init(
        \\body {
        \\  div #div1 {
        \\    div { div { div { div { div {} } } } }
        \\  }
        \\  div {}
        \\  div {
        \\    div {
        \\      div {}
        \\      div { div {} }
        \\    }
        \\  }
        \\}
    );
    var document = try zss.zml.parseAndCreateDocument(allocator, doc_source);
    defer document.deinit(allocator);
    const env = &document.env;

    const css = try zss.syntax.SourceCode.init(
        \\div { z-index: 0; }
        \\#div1 > div div > div { z-index: 1; }
        \\#div1 ~ div div + div > div { z-index: 2; }
    );
    var stylesheet = try zss.Stylesheet.parseAndCreate(allocator, css, env);
    defer stylesheet.deinit(allocator);

    const cascade_list: List = .{ .author = &.{&.{ .leaf = &stylesheet.cascade_source }} };
    try run(&cascade_list, env, allocator);

    const Z = struct {
        fn of(e: *const Environment, doc: *const zss.zml.Document, node: zss.zml.Document.Node) !i32 {
            const storage = e.cascade_db.getStorage(node.toZssNode(doc)) orelse return error.TestFailure;
            const z = storage.getPtr(.z_index) orelse return error.TestFailure;
            return z.z_index.declared.integer;
        }
    };

    const body = document.rootNode().?;
    const div1 = body.firstChild(&document).?;
    // Chain under #div1.
    const expected_chain = [_]i32{ 0, 0, 1, 1, 1 };
    var node = div1.firstChild(&document);
    var i: usize = 0;
    while (node) |n| : (node = n.firstChild(&document)) {
        try std.testing.expectEqual(expected_chain[i], try Z.of(env, &document, n));
        i += 1;
    }
    try std.testing.expectEqual(expected_chain.len, i);
    try std.testing.expectEqual(@as(i32, 0), try Z.of(env, &document, div1));

    // Siblings: div1, div2, div3 > div31 > (div310, div311 > div3111).
    const div2 = div1.nextSibling(&document).?;
    const div3 = div2.nextSibling(&document).?;
    const div31 = div3.firstChild(&document).?;
    const div310 = div31.firstChild(&document).?;
    const div311 = div310.nextSibling(&document).?;
    const div3111 = div311.firstChild(&document).?;
    try std.testing.expectEqual(@as(i32, 0), try Z.of(env, &document, div2));
    try std.testing.expectEqual(@as(i32, 0), try Z.of(env, &document, div3));
    try std.testing.expectEqual(@as(i32, 0), try Z.of(env, &document, div31));
    try std.testing.expectEqual(@as(i32, 0), try Z.of(env, &document, div310));
    try std.testing.expectEqual(@as(i32, 0), try Z.of(env, &document, div311));
    try std.testing.expectEqual(@as(i32, 2), try Z.of(env, &document, div3111));
}

test "document-level pre-filter keeps selectors containing type selectors" {
    const allocator = std.testing.allocator;

    const source_code = try zss.syntax.SourceCode.init(
        \\root #alice {
        \\  first {}
        \\  second {
        \\    grandchild {}
        \\  }
        \\  ""
        \\  third #bob {}
        \\}
    );
    var document = try zss.zml.parseAndCreateDocument(allocator, source_code);
    defer document.deinit(allocator);
    const env = &document.env;

    var ctx = RunContext{ .arena = .init(allocator) };
    defer ctx.arena.deinit();
    try ctx.ensureDocHashes(env);

    const Check = struct {
        fn expect(kept: bool, input: []const u8, environment: *Environment, alloc: Allocator, doc_hashes: *const DocHashes) !void {
            const sc = try zss.syntax.SourceCode.init(input);
            var ast, const component_list_index = blk: {
                var parser = zss.syntax.Parser.init(sc, alloc);
                defer parser.deinit();
                break :blk try parser.parseListOfComponentValues(alloc);
            };
            defer ast.deinit(alloc);

            var parser = selectors.Parser.init(environment, alloc, sc, ast, &.{});
            defer parser.deinit();
            var data_list: std.ArrayList(selectors.Data) = .empty;
            defer data_list.deinit(alloc);
            try parser.parseComplexSelectorList(&data_list, alloc, component_list_index.children(ast));

            try std.testing.expectEqual(kept, selectorCanMatchInDoc(data_list.items, 0, doc_hashes));
        }
    };

    // Every selector that mentions a type name that exists in the document must
    // survive the pre-filter, not just lone type selectors. Before the
    // ensureDocHashes fix, all of these (except "first") were dropped.
    try Check.expect(true, "first", env, allocator, &ctx.doc_hashes);
    try Check.expect(true, "root first", env, allocator, &ctx.doc_hashes);
    try Check.expect(true, "root > first", env, allocator, &ctx.doc_hashes);
    try Check.expect(true, "#alice > first", env, allocator, &ctx.doc_hashes);
    try Check.expect(true, "second grandchild", env, allocator, &ctx.doc_hashes);
    try Check.expect(true, "#alice first second", env, allocator, &ctx.doc_hashes);
    try Check.expect(true, "first + second", env, allocator, &ctx.doc_hashes);
    try Check.expect(true, "first ~ third", env, allocator, &ctx.doc_hashes);

    // ...but names genuinely absent from the document must still be filtered.
    // (No id-based negatives here: doc_hashes intentionally shares one u32
    // keyspace across the type/class/id interners — a collision can only
    // keep a selector, never drop one, so it is accepted by design, exactly
    // like the AncestorBloom mixing.)
    try Check.expect(false, "nosuchtag", env, allocator, &ctx.doc_hashes);
    try Check.expect(false, "root nosuchtag", env, allocator, &ctx.doc_hashes);
    try Check.expect(false, "first nosuchtag", env, allocator, &ctx.doc_hashes);
}
