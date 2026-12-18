//! The boxes of a `details` element (HTML §15.5.4). The element is expected to
//! have a shadow tree of two slots: the first takes its first `summary` child —
//! or holds a default summary, with implementation-defined text — and the second,
//! which matches `::details-content`, takes the other children and has the style
//! `display: block; content-visibility: hidden` while the element has no `open`
//! attribute, `display: block` while it has one.
//!
//! zss makes that tree in the box tree's view of the document
//! (`Environment.boxFirstChild` / `boxNextSibling` / `boxParent`): the element's
//! children are its summary (or the default summary, a pseudo node with the text
//! "Details", as Chromium) and the ::details-content pseudo node, which holds the
//! other children in tree order. `update` makes or refreshes them when the walk of
//! `zss.counters` reaches the element (before it goes down into it), `prune`
//! drops those of elements the walk did not reach.
//!
//! Not done: `::details-content` in selectors (rejected: author rules cannot
//! style the slot, so the children inherit from it what they would from the
//! element), the default summary's text in other languages.

const std = @import("std");
const Allocator = std.mem.Allocator;

const zss = @import("zss.zig");
const Environment = zss.Environment;
const NodeId = Environment.NodeId;

/// The UA styles of the nodes made here: the second slot's style attribute, and
/// HTML §15.5.4's `:host summary` / `:host([open]) summary` for the default summary.
const Ua = enum(u2) {
    content_closed,
    content_open,
    summary_closed,
    summary_open,

    const css = [4][]const u8{
        "display: block; content-visibility: hidden",
        "display: block",
        "display: list-item; counter-increment: list-item 0; list-style: disclosure-closed inside",
        "display: list-item; counter-increment: list-item 0; list-style: disclosure-open inside",
    };
};

/// The type names the walk compares elements with, interned once a run.
pub const Names = struct {
    details: Environment.TypeName,
    summary: Environment.TypeName,

    pub fn init(env: *Environment) !Names {
        return .{
            .details = try env.typeNameFromString("details"),
            .summary = try env.typeNameFromString("summary"),
        };
    }

    pub fn isDetails(names: Names, env: *const Environment, node: NodeId) bool {
        return env.getNodeProperty(.type, node).name == names.details;
    }
};

fn eql(a: ?NodeId, b: ?NodeId) bool {
    if (a == null or b == null) return a == null and b == null;
    return a.?.value == b.?.value and a.?.group == b.?.group;
}

/// Make or refresh the nodes of `details` element `element`. Appends to `changed`
/// the element and its ::details-content when they came or changed: their boxes
/// are not taken over from the layout before.
pub fn update(env: *Environment, names: Names, element: NodeId, allocator: Allocator, changed: ?*std.ArrayListUnmanaged(NodeId)) !void {
    const open = env.nodeHasAttributeByName(element, "open");
    var summary: ?NodeId = null;
    var child = element.firstChild(env);
    while (child) |c| : (child = c.nextSibling(env)) {
        if (env.getNodeProperty(.category, c) == .element and env.getNodeProperty(.type, c).name == names.summary) {
            summary = c;
            break;
        }
    }
    var d: Environment.Details = if (env.details.get(element.value)) |old| blk: {
        if (old.open == open and eql(old.summary, summary)) return;
        break :blk old;
    } else .{ .content = try env.createPseudoNode(element, .details_content, null), .summary = null, .default_summary = null, .open = open };
    if (summary == null and d.default_summary == null) {
        d.default_summary = try env.createPseudoNode(element, .default_summary, try env.addTextFromString("Details"));
    } else if (summary != null) if (d.default_summary) |s| {
        env.discardDefaultSummary(s);
        d.default_summary = null;
    };
    d.summary = summary;
    d.open = open;
    const blocks = try uaBlocks(env);
    try setStorage(env, d.content, blocks[@intFromEnum(if (open) Ua.content_open else Ua.content_closed)]);
    if (d.default_summary) |s| try setStorage(env, s, blocks[@intFromEnum(if (open) Ua.summary_open else Ua.summary_closed)]);
    try env.details.put(env.allocator, element.value, d);
    if (changed) |list| {
        try list.append(allocator, element);
        try list.append(allocator, d.content);
    }
}

/// Drop the nodes of the `details` elements not in `seen` (by value).
pub fn prune(env: *Environment, seen: *const std.AutoHashMapUnmanaged(usize, void), arena: Allocator, allocator: Allocator, changed: ?*std.ArrayListUnmanaged(NodeId)) !void {
    if (env.details.count() == seen.count()) return;
    var gone: std.ArrayListUnmanaged(usize) = .empty;
    var it = env.details.keyIterator();
    while (it.next()) |value| if (!seen.contains(value.*)) try gone.append(arena, value.*);
    for (gone.items) |value| {
        const content = env.details.get(value).?.content;
        if (changed) |list| try list.append(allocator, content);
        const element: NodeId = (env.pseudoLink(content) orelse continue).parent;
        env.discardDetails(element);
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

fn uaBlocks(env: *Environment) ![4]zss.Declarations.Block {
    if (env.details_ua_blocks) |b| return b;
    var blocks: [4]zss.Declarations.Block = undefined;
    inline for (Ua.css, 0..) |css, i| blocks[i] = try zss.counters.parseBlock(env, css);
    env.details_ua_blocks = blocks;
    return blocks;
}
