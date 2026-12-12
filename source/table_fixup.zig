//! Anonymous table objects: CSS 2.1 §17.2.1, in the terms of CSS Tables 3 §2.2.1
//! ("Fixup").
//!
//! zss makes them in the box tree's view of the document (`Environment.boxFirstChild`
//! / `boxNextSibling` / `boxParent`): an anonymous box is a wrapper node
//! (`PseudoLink.Kind.table_wrapper`) that takes the place, among its parent's
//! box-tree children, of the run of consecutive children it holds
//! (`Environment.TableWrapper`). Wrappers nest: an anonymous row made in an anonymous
//! table holds the same run. `update` runs when the walk of `zss.counters` reaches a
//! box, before it goes down into it, and makes the wrappers of the box's children:
//!
//! - Stage 1, remove irrelevant boxes: a white-space-only anonymous inline (a run of
//!   text nodes with only document white space) between two table-non-root siblings,
//!   or the first or last child of a tabular container whose sibling is a
//!   table-non-root box or none, generates no box. It is wrapped by nothing (box
//!   generation makes an empty line box of it where it is).
//! - Stage 2, generate missing child wrappers: in a table each run of children that
//!   are not proper table children gets an anonymous table-row; in a row group each
//!   run of children that are not rows an anonymous row; in a row each run of
//!   children that are not cells an anonymous table-cell.
//! - Stage 3, generate missing parents: in any other block container each run of
//!   table-non-root children (cells, rows, row groups, columns, column groups,
//!   captions: all misparented there) gets an anonymous table, in an inline box an
//!   anonymous inline-table (CSS Tables 3 §2.2.1 3.2: "If the box's parent is an
//!   inline box, then an inline-table box must be generated"). The table's own
//!   `update` then wraps its cells in anonymous rows (stage 3.1 and 3.2 together: the
//!   runs are the same).
//!
//! "Consecutive" boxes may have a removed white-space-only inline between them. The
//! displays are those after blockification (CSS Display 3 §2.7): a float or an
//! absolutely positioned table part is a block, and the children of a flex or grid
//! container are blockified (no fixup there). An anonymous box takes only its
//! display (`Ua`): the properties that are not inherited have their initial values,
//! the inherited ones come from its parent (§2.2.2; `PseudoLink.parent` is the
//! box it is in).
//!
//! Not done: the children of a `display: contents` element (the element is left out of the runs: neither
//! wrapped nor seen through), the children of columns and column groups (stage 1
//! rules 1-2), ruby.

const std = @import("std");
const Allocator = std.mem.Allocator;

const zss = @import("zss.zig");
const Environment = zss.Environment;
const NodeId = Environment.NodeId;
const Storage = zss.cascade.Database.Storage;
const types = zss.values.types;
const Kind = Environment.TableWrapper.Kind;

/// The UA styles of the anonymous boxes: their display only.
const Ua = struct {
    const css = [4][]const u8{ "display: table", "display: table-row", "display: table-cell", "display: inline-table" };
};

/// A box-tree child as the fixup sees it.
const Cat = enum {
    white_space,
    other,
    /// A `display: contents` element: in no run.
    contents,
    cell,
    row,
    row_group,
    column,
    column_group,
    caption,

    /// CSS Tables 3 §2.1.1 "table-non-root box".
    fn tableNonRoot(c: Cat) bool {
        return switch (c) {
            .cell, .row, .row_group, .column, .column_group, .caption => true,
            .white_space, .other, .contents => false,
        };
    }

    /// "proper table child".
    fn properTableChild(c: Cat) bool {
        return switch (c) {
            .row, .row_group, .column, .column_group, .caption => true,
            .cell, .white_space, .other, .contents => false,
        };
    }
};

/// What a box's children are fixed up as: `block` a block container's, `inline` an
/// inline box's (stage 3 in both).
const Context = enum { none, table, row_group, row, block, @"inline" };

/// One box: a run of text nodes (an anonymous inline) or an element.
const Item = struct {
    /// Its first and last nodes, as indexes into the children list.
    first: u32,
    last: u32,
    cat: Cat,
    removed: bool = false,
};

const Wanted = struct { kind: Kind, first: u32, last: u32 };

/// CSS Display 3 §2.7: a float, an absolutely positioned box, a flex or grid item
/// has a blockified display. For the fixup only this matters: a table part becomes
/// a block, an inline a block container.
fn blockified(storage: ?*const Storage, parent_display: types.Display) bool {
    switch (parent_display) {
        .flex, .inline_flex, .grid, .inline_grid => return true,
        else => {},
    }
    if (field(.box_style, "float", storage, types.Float.none) != .none) return true;
    return switch (field(.box_style, "position", storage, types.Position.static)) {
        .absolute, .fixed => true,
        else => false,
    };
}

/// HTML §15.5.3 and §15.3.12: a `button`, a `fieldset` and a fieldset's legend
/// whose display is a table type are laid out as `flow-root` (the table display
/// is "expected to act as" a block); they are no table parts here.
pub fn tableDisplayIgnored(env: *const Environment, node: NodeId) bool {
    if (env.getNodeProperty(.category, node) != .element or env.pseudoLink(node) != null) return false;
    if (env.nodeTagEql(node, "button") or env.nodeTagEql(node, "fieldset")) return true;
    if (!env.nodeTagEql(node, "legend")) return false;
    const parent = node.parent(env) orelse return false;
    return env.getNodeProperty(.category, parent) == .element and env.nodeTagEql(parent, "fieldset");
}

fn contextOf(display: types.Display) Context {
    return switch (display) {
        .table, .inline_table => .table,
        .table_row_group, .table_header_group, .table_footer_group => .row_group,
        .table_row => .row,
        .block, .inline_block, .table_cell, .table_caption, .list_item, .flow_root => .block,
        .@"inline" => .@"inline",
        // A flex or grid container's children are blockified; a column's or column
        // group's children are not rendered.
        .flex, .inline_flex, .webkit_box, .webkit_inline_box, .grid, .inline_grid, .table_column, .table_column_group, .contents, .none => .none,
    };
}

fn catOf(display: types.Display) Cat {
    return switch (display) {
        .table_cell => .cell,
        .table_row => .row,
        .table_row_group, .table_header_group, .table_footer_group => .row_group,
        .table_column => .column,
        .table_column_group => .column_group,
        .table_caption => .caption,
        else => .other,
    };
}

/// Document white space (CSS 2.1 §16.6.1 / CSS Text 3 §4.1.1).
fn isWhiteSpace(text: []const u8) bool {
    for (text) |c| switch (c) {
        ' ', '\t', '\n', '\r', 0x0c => {},
        else => return false,
    };
    return true;
}

/// Make or refresh the anonymous table objects among the box-tree children of
/// `parent`, whose display is `display` (as the walk computed it: not blockified)
/// and whose box parent has display `parent_display`. Appends `parent` to
/// `changed` when its wrappers came, went or changed.
pub fn update(
    env: *Environment,
    parent: NodeId,
    display: types.Display,
    parent_display: types.Display,
    arena: Allocator,
    allocator: Allocator,
    changed: ?*std.ArrayListUnmanaged(NodeId),
) !void {
    const own = env.table_wrappers.get(parent.value);
    const context: Context = if (own) |w| switch (w.kind) {
        .table, .inline_table => .table,
        .row => .row,
        .cell => .block,
    } else if (env.getNodeProperty(.replaced, parent) != .no)
        .none
    else if (tableDisplayIgnored(env, parent)) switch (contextOf(display)) {
        .none => .none,
        else => .block,
    } else blk: {
        const c = contextOf(display);
        if (c == .none) break :blk .none;
        if (blockified(env.cascade_db.getStorage(parent), parent_display)) break :blk switch (display) {
            .table, .inline_table => .table,
            .flex, .inline_flex, .grid, .inline_grid, .contents, .none => .none,
            else => .block,
        };
        break :blk c;
    };

    const existing: []const NodeId = if (env.table_wrapper_children.get(parent.value)) |l| l.list.items else &.{};
    // A block container or an inline box: nothing to do unless a child is a table part.
    if ((context == .block or context == .@"inline") and existing.len == 0 and own == null) {
        var child = env.rawBoxFirstChild(parent);
        const any = while (child) |c| : (child = env.rawBoxNextSibling(c)) {
            if (env.getNodeProperty(.category, c) != .element) continue;
            if (catOf(field(.box_style, "display", env.cascade_db.getStorage(c), display)) != .other and !tableDisplayIgnored(env, c)) break true;
        } else false;
        if (!any) return;
    }
    if (context == .none and existing.len == 0) return;

    var wanted: std.ArrayListUnmanaged(Wanted) = .empty;
    var children: std.ArrayListUnmanaged(NodeId) = .empty;
    if (context != .none) {
        if (own) |w| {
            try children.appendSlice(arena, w.run.items);
        } else {
            var child = env.rawBoxFirstChild(parent);
            while (child) |c| : (child = env.rawBoxNextSibling(c)) try children.append(arena, c);
        }
        try findRuns(env, context, display, children.items, arena, &wanted);
    }

    // The wrappers it has: kept when they are the same.
    if (existing.len == wanted.items.len) same: {
        for (existing, wanted.items) |w, want| {
            const rec = env.table_wrappers.get(w.value).?;
            if (rec.kind != want.kind) break :same;
            const run = children.items[want.first .. want.last + 1];
            if (rec.run.items.len != run.len) break :same;
            for (rec.run.items, run) |a, b| if (!a.eql(b)) break :same;
        }
        return;
    }

    env.discardTableWrappersOf(parent);
    if (wanted.items.len != 0) {
        const blocks = try uaBlocks(env);
        for (wanted.items) |want| try env.addTableWrapper(parent, want.kind, children.items[want.first .. want.last + 1], blocks[@intFromEnum(want.kind)]);
    }
    if (changed) |list| try list.append(allocator, parent);
}

/// Stages 1 and 2 / 3 over the children of one box.
fn findRuns(
    env: *Environment,
    context: Context,
    display: types.Display,
    children: []const NodeId,
    arena: Allocator,
    wanted: *std.ArrayListUnmanaged(Wanted),
) !void {
    // The boxes: text nodes in a row are one anonymous inline; elements that
    // generate no box are left out.
    var items: std.ArrayListUnmanaged(Item) = .empty;
    var any_table_part = false;
    for (children, 0..) |c, i| {
        const index: u32 = @intCast(i);
        switch (env.getNodeProperty(.category, c)) {
            .text => {
                const ws = isWhiteSpace(env.getText(env.getNodeProperty(.text, c)));
                if (items.items.len > 0) {
                    const prev = &items.items[items.items.len - 1];
                    if (prev.cat == .white_space or (prev.cat == .other and env.getNodeProperty(.category, children[prev.last]) == .text)) {
                        prev.last = index;
                        if (!ws) prev.cat = .other;
                        continue;
                    }
                }
                try items.append(arena, .{ .first = index, .last = index, .cat = if (ws) .white_space else .other });
            },
            .element => {
                if (env.pseudoLink(c)) |link| if (link.kind == .marker) {
                    try items.append(arena, .{ .first = index, .last = index, .cat = .other });
                    continue;
                };
                const storage = env.cascade_db.getStorage(c);
                var d = field(.box_style, "display", storage, display);
                if (d == .contents and zss.Layout.StyleComputer.displayContentsIsNone(env, c)) d = .none;
                const cat: Cat = switch (d) {
                    .none => continue,
                    .contents => .contents,
                    else => if (catOf(d) != .other and (blockified(storage, display) or tableDisplayIgnored(env, c))) .other else catOf(d),
                };
                if (cat.tableNonRoot()) any_table_part = true;
                try items.append(arena, .{ .first = index, .last = index, .cat = cat });
            },
        }
    }
    if ((context == .block or context == .@"inline") and !any_table_part) return;

    // Stage 1.
    const tabular = context == .table or context == .row_group or context == .row;
    for (items.items, 0..) |*item, i| {
        if (item.cat != .white_space) continue;
        const prev: ?Cat = if (i > 0) items.items[i - 1].cat else null;
        const next: ?Cat = if (i + 1 < items.items.len) items.items[i + 1].cat else null;
        // 3: between two table-non-root siblings.
        if (prev != null and next != null and prev.?.tableNonRoot() and next.?.tableNonRoot()) item.removed = true;
        // 4: the first and/or last child of a tabular container, its sibling (if any)
        // a table-non-root box.
        if (tabular and (i == 0 or i + 1 == items.items.len)) {
            const first_ok = i != 0 or next == null or next.?.tableNonRoot();
            const last_ok = i + 1 != items.items.len or prev == null or prev.?.tableNonRoot();
            if (first_ok and last_ok) item.removed = true;
        }
    }

    // Stage 2 (a table, a row group, a row) or 3 (a block container).
    const kind: Kind = switch (context) {
        .table, .row_group => .row,
        .row => .cell,
        .block => .table,
        .@"inline" => .inline_table,
        .none => unreachable,
    };
    var run: ?Wanted = null;
    for (items.items) |item| {
        if (item.removed) continue;
        const want = switch (context) {
            .table => !item.cat.properTableChild() and item.cat != .contents,
            .row_group => item.cat != .row and item.cat != .contents,
            .row => item.cat != .cell and item.cat != .contents,
            .block, .@"inline" => item.cat.tableNonRoot(),
            .none => unreachable,
        };
        if (want) {
            if (run) |*r| r.last = item.last else run = .{ .kind = kind, .first = item.first, .last = item.last };
        } else if (run) |r| {
            try wanted.append(arena, r);
            run = null;
        }
    }
    if (run) |r| try wanted.append(arena, r);
}

fn uaBlocks(env: *Environment) ![4]zss.Declarations.Block {
    if (env.table_wrapper_ua_blocks) |b| return b;
    var blocks: [4]zss.Declarations.Block = undefined;
    inline for (Ua.css, 0..) |css, i| blocks[i] = try zss.counters.parseBlock(env, css);
    env.table_wrapper_ua_blocks = blocks;
    return blocks;
}

/// Drop the wrappers of the boxes not in `seen` (by value): the walk did not reach them.
pub fn prune(env: *Environment, seen: *const std.AutoHashMapUnmanaged(usize, void), arena: Allocator) !void {
    if (env.table_wrapper_children.count() == 0) return;
    var gone: std.ArrayListUnmanaged(NodeId) = .empty;
    var it = env.table_wrapper_children.iterator();
    while (it.next()) |entry| if (!seen.contains(entry.key_ptr.*)) try gone.append(arena, entry.value_ptr.parent);
    // (A wrapper nested in one that goes is gone with it.)
    for (gone.items) |parent| env.discardTableWrappersOf(parent);
}

/// The specified value of one property from a node's cascaded values (as
/// `zss.counters`).
const field = zss.counters.field;
