//! The boxes of a `select` element rendered as a drop-down box (HTML §15.5.16:
//! no `multiple` attribute and a display size of 1). The box is "an
//! 'inline-block' box containing a single line of text": the select's label —
//! the label of its displayed option (§4.10.7: the last option of its list of
//! options with selectedness true; with none, the first option that is not
//! disabled, as the selectedness setting algorithm would choose). Its options
//! render nothing inside it (Chromium: no boxes, `getBoundingClientRect` all 0).
//!
//! zss makes that line in the box tree's view of the document
//! (`Environment.boxFirstChild` / `boxNextSibling`): the element's only child is
//! a label pseudo node (`PseudoLink.Kind.select_label`) with a text child, styled
//! as Chromium's inner element — `display: block`, Blink's internal padding (4px
//! inline start, 16px inline end, 1px above and below, measured; none under
//! `appearance: none`), vertically centred in the select's content box
//! (`flow.setContentAlignment`). `update` makes or refreshes it when the walk of
//! `zss.counters` reaches the element, `prune` drops those of elements the walk
//! did not reach.
//!
//! A list box (`multiple`, or a display size above 1) keeps its options as boxes:
//! they are its rows.
//!
//! A list box's height is its display size in rows (`displaySize`,
//! `flow.listBoxHeight`).
//!
//! Not done: an option's own font in the label, the label box of an `optgroup` in
//! a list box (`::-internal-optgroup-label`), `appearance: base-select`, `::picker()`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const zss = @import("zss.zig");
const Environment = zss.Environment;
const NodeId = Environment.NodeId;

/// The UA styles of the label node: with the select's native appearance, and
/// without (`appearance: none`: no internal padding).
const Ua = enum(u1) {
    native,
    plain,

    const css = [2][]const u8{
        "display: block; padding: 1px 16px 1px 4px",
        "display: block",
    };
};

/// Whether `node` is a `select` element rendered as a drop-down box (HTML
/// §15.5.16): no `multiple` attribute and a display size (§4.10.7, the `size`
/// attribute by the rules for parsing non-negative integers) of at most 1.
pub fn isDropDown(env: *const Environment, node: NodeId) bool {
    if (env.getNodeProperty(.category, node) != .element) return false;
    if (!env.nodeTagEql(node, "select")) return false;
    if (env.nodeHasAttributeByName(node, "multiple")) return false;
    return (sizeAttribute(env, node) orelse 1) <= 1;
}

/// HTML §4.10.7's display size of select `node`: its `size` attribute by the rules
/// for parsing non-negative integers when that gives more than 0, else 4 with a
/// `multiple` attribute and 1 without. At most 65535 here.
/// Is `node` clipped as a drop-down's control (Blink `LayoutMenuList::ControlClipRect`:
/// the intersection of the select's content box and its label's)? The select and its
/// label pseudo node each clip their content to their content box, in paint and in
/// scrollable overflow; any appearance.
pub fn controlClips(env: *const Environment, node: NodeId) bool {
    if (env.pseudoLink(node)) |link| return link.kind == .select_label;
    return env.selects.count() != 0 and env.selects.contains(node.value);
}

pub fn displaySize(env: *const Environment, node: NodeId) u16 {
    if (sizeAttribute(env, node)) |size| if (size > 0) return @intCast(@min(size, std.math.maxInt(u16)));
    return if (env.nodeHasAttributeByName(node, "multiple")) 4 else 1;
}

/// The `size` attribute of `node` by the rules for parsing non-negative integers;
/// null when absent or an error.
fn sizeAttribute(env: *const Environment, node: NodeId) ?u32 {
    var buf: [32]u8 = undefined;
    const text = attributeText(env, node, "size", &buf) orelse return null;
    var i: usize = 0;
    while (i < text.len and isAsciiWhitespace(text[i])) : (i += 1) {}
    if (i < text.len and text[i] == '+') i += 1;
    var value: u32 = 0;
    var digits: usize = 0;
    while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) {
        digits += 1;
        if (value < 1_000_000) value = value * 10 + (text[i] - '0');
    }
    return if (digits == 0) null else value;
}

/// The text of attribute `name` of `node`, case kept, in `buf`; null when it is
/// absent or longer than `buf`.
pub fn attributeText(env: *const Environment, node: NodeId, name: []const u8, buf: []u8) ?[]const u8 {
    const value = env.nodeAttributeValueByName(node, name) orelse return null;
    const interner = switch (env.case_options.attribute_values) {
        .insensitive => &env.attribute_values_insensitive,
        .sensitive => &env.attribute_values_sensitive,
    };
    var it = interner.iterator(@intFromEnum(value));
    var len: usize = 0;
    while (it.next()) |segment| {
        if (len + segment.len > buf.len) return null;
        @memcpy(buf[len .. len + segment.len], segment);
        len += segment.len;
    }
    return buf[0..len];
}

fn isAsciiWhitespace(ch: u8) bool {
    return switch (ch) {
        ' ', '\t', '\n', '\r', 0x0c => true,
        else => false,
    };
}

/// HTML §4.10.7's list of options of `select`: its `option` children and the
/// `option` children of its `optgroup` children, in tree order. `in_group` is set
/// for an option in an optgroup.
pub const Options = struct {
    env: *const Environment,
    select: NodeId,
    /// The child of the select the walk is at.
    child: ?NodeId,
    /// The child of an optgroup the walk is at, inside `child`.
    grandchild: ?NodeId = null,

    pub const Item = struct { option: NodeId, in_group: bool };

    pub fn init(env: *const Environment, select: NodeId) Options {
        return .{ .env = env, .select = select, .child = env.document_tree_vtable.nodeRelative(env, select, .first_child) };
    }

    pub fn next(it: *Options) ?Item {
        const env = it.env;
        while (true) {
            if (it.grandchild) |g| {
                it.grandchild = env.document_tree_vtable.nodeRelative(env, g, .next_sibling);
                if (isElementNamed(env, g, "option")) return .{ .option = g, .in_group = true };
                continue;
            }
            const c = it.child orelse return null;
            it.child = env.document_tree_vtable.nodeRelative(env, c, .next_sibling);
            if (isElementNamed(env, c, "option")) return .{ .option = c, .in_group = false };
            if (isElementNamed(env, c, "optgroup")) it.grandchild = env.document_tree_vtable.nodeRelative(env, c, .first_child);
        }
    }
};

fn isElementNamed(env: *const Environment, node: NodeId, name: []const u8) bool {
    return env.getNodeProperty(.category, node) == .element and env.nodeTagEql(node, name);
}

/// HTML §4.10.10: an option is disabled if it has a `disabled` attribute or is a
/// child of an optgroup that has one.
fn optionDisabled(env: *const Environment, option: NodeId, in_group: bool) bool {
    if (env.nodeHasAttributeByName(option, "disabled")) return true;
    if (!in_group) return false;
    const group = env.document_tree_vtable.nodeRelative(env, option, .parent) orelse return false;
    return env.nodeHasAttributeByName(group, "disabled");
}

/// The option whose label a drop-down box shows: the last option of the list of
/// options with selectedness true (the host's selectedness setting algorithm
/// leaves one; a document without a host has its `selected` attributes), else
/// the first that is not disabled.
pub fn displayedOption(env: *const Environment, select: NodeId) ?NodeId {
    var last_selected: ?NodeId = null;
    var first_enabled: ?NodeId = null;
    var it = Options.init(env, select);
    while (it.next()) |item| {
        if (env.nodeState(item.option, .selected)) last_selected = item.option;
        if (first_enabled == null and !optionDisabled(env, item.option, item.in_group)) first_enabled = item.option;
    }
    return last_selected orelse first_enabled;
}

/// Appends HTML §4.10.10's label of `option` to `out`: its `label` attribute when
/// present and not empty, else its text — the text of its descendant text nodes
/// in tree order (not those inside a `script`), with ASCII whitespace stripped
/// and collapsed. `indent` puts Blink's four spaces before an option in an
/// optgroup (`TextIndentedToRespectGroupLabel`; measured in a menu list's width).
pub fn appendLabel(env: *const Environment, option: NodeId, indent: bool, allocator: Allocator, out: *std.ArrayListUnmanaged(u8)) !void {
    if (indent) try out.appendSlice(allocator, "    ");
    var buf: [1024]u8 = undefined;
    if (attributeText(env, option, "label", &buf)) |label| if (label.len != 0) {
        try out.appendSlice(allocator, label);
        return;
    };
    const start = out.items.len;
    var pending_space = false;
    try appendCollapsedText(env, option, allocator, out, start, &pending_space);
}

fn appendCollapsedText(env: *const Environment, node: NodeId, allocator: Allocator, out: *std.ArrayListUnmanaged(u8), start: usize, pending_space: *bool) !void {
    var child = env.document_tree_vtable.nodeRelative(env, node, .first_child);
    while (child) |c| : (child = env.document_tree_vtable.nodeRelative(env, c, .next_sibling)) {
        switch (env.getNodeProperty(.category, c)) {
            .text => for (env.getText(env.getNodeProperty(.text, c))) |ch| {
                if (isAsciiWhitespace(ch)) {
                    pending_space.* = true;
                    continue;
                }
                if (pending_space.* and out.items.len > start) try out.append(allocator, ' ');
                pending_space.* = false;
                try out.append(allocator, ch);
            },
            .element => if (!env.nodeTagEql(c, "script")) try appendCollapsedText(env, c, allocator, out, start, pending_space),
        }
    }
}

/// The type names the walk compares elements with, interned once a run.
pub const Names = struct {
    select: Environment.TypeName,

    pub fn init(env: *Environment) !Names {
        return .{ .select = try env.typeNameFromString("select") };
    }

    pub fn isSelect(names: Names, env: *const Environment, node: NodeId) bool {
        return env.getNodeProperty(.type, node).name == names.select;
    }
};

/// Make or refresh the label node of `select` (a drop-down box; the caller has
/// checked `isDropDown`), whose native appearance is `native`. Appends to
/// `changed` the element and its label node when they came or changed: their
/// boxes are not taken over from the layout before.
pub fn update(env: *Environment, select: NodeId, native: bool, arena: Allocator, allocator: Allocator, changed: ?*std.ArrayListUnmanaged(NodeId)) !void {
    var label: std.ArrayListUnmanaged(u8) = .empty;
    if (displayedOption(env, select)) |option| try appendLabel(env, option, false, arena, &label);
    if (env.selects.getPtr(select.value)) |s| {
        const text_node = (env.pseudoLink(s.node) orelse unreachable).child.?;
        const same_text = std.mem.eql(u8, env.getText(env.getNodeProperty(.text, text_node)), label.items);
        if (same_text and s.native == native) return;
        if (!same_text) try env.setNodeProperty(.text, text_node, try env.addTextFromString(label.items));
        if (s.native != native) {
            s.native = native;
            try setStorage(env, s.node, (try uaBlocks(env))[@intFromEnum(if (native) Ua.native else Ua.plain)]);
        }
        if (changed) |list| {
            try list.append(allocator, select);
            try list.append(allocator, s.node);
        }
        return;
    }
    const node = try env.createPseudoNode(select, .select_label, try env.addTextFromString(label.items));
    try setStorage(env, node, (try uaBlocks(env))[@intFromEnum(if (native) Ua.native else Ua.plain)]);
    try env.selects.put(env.allocator, select.value, .{ .node = node, .native = native });
    if (changed) |list| {
        try list.append(allocator, select);
        try list.append(allocator, node);
    }
}

/// Drop the label nodes of the selects not in `seen` (by value).
pub fn prune(env: *Environment, seen: *const std.AutoHashMapUnmanaged(usize, void), arena: Allocator, allocator: Allocator, changed: ?*std.ArrayListUnmanaged(NodeId)) !void {
    if (env.selects.count() == seen.count()) return;
    var gone: std.ArrayListUnmanaged(usize) = .empty;
    var it = env.selects.keyIterator();
    while (it.next()) |value| if (!seen.contains(value.*)) try gone.append(arena, value.*);
    for (gone.items) |value| {
        const node = env.selects.get(value).?.node;
        const element: NodeId = (env.pseudoLink(node) orelse continue).parent;
        if (changed) |list| try list.append(allocator, element);
        env.discardSelect(element);
    }
}

fn setStorage(env: *Environment, node: NodeId, block: zss.Declarations.Block) !void {
    const db = &env.cascade_db;
    const slot = &db.node_storage[@intCast(node.value)];
    slot.custom_properties.deinit(env.allocator);
    try zss.cascade.Database.Storage.releaseGroups(slot, db, env.allocator);
    slot.* = .{};
    try slot.applyDeclBlock(db, env.allocator, &env.decls, block, .normal);
}

fn uaBlocks(env: *Environment) ![2]zss.Declarations.Block {
    if (env.select_ua_blocks) |b| return b;
    var blocks: [2]zss.Declarations.Block = undefined;
    inline for (Ua.css, 0..) |css, i| blocks[i] = try zss.counters.parseBlock(env, css);
    env.select_ua_blocks = blocks;
    return blocks;
}
