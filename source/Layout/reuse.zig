//! Incremental layout: box generation takes over an element's boxes from
//! the previous layout of the same document instead of generating them
//! again, when nothing that determines them changed (the LayoutNG idea of
//! reusing a clean subtree's fragments).
//!
//! An element's boxes are a contiguous range of blocks in a subtree (the
//! element's block and its descendants', `skip` long), the inline
//! formatting contexts of its `ifc_container` blocks and the child subtrees
//! of its `subtree_proxy` blocks, recursively. Taking them over copies the
//! block range to the end of the current subtree and moves the inline
//! formatting contexts and child subtrees to the new tree, renumbering what
//! refers to them: block indices (an IFC's parent block and its inline-block
//! glyphs), IFC and subtree ids, background image handles and the
//! node-to-box map.
//!
//! The copy is what generating the element again would produce when:
//! - neither the element, nor a descendant, nor an ancestor's style changed
//!   (`Incremental.blocked`, from the host's change records) — except an
//!   ancestor's change that gives no other element other computed values and
//!   whose effect on a descendant's layout is checked here
//!   (`cascade.changeReach` `.own_layout`: its vertical edges, height, insets,
//!   transform, filter or paint values, none of which a child declares
//!   `inherit`, and its width stays, `cascade.keepsInlineSize`): that
//!   ancestor's boxes are generated again, and what the element's layout takes
//!   from it is checked below — the containing block (its width; its height
//!   when definite, which changes with a border-box height), the margins a
//!   `stretch` block size counts as zero, out-of-flow boxes whose containing
//!   block it is (a transformed or filtered ancestor is one for fixed boxes
//!   too: a range with a fixed box is never taken), floats around (its own
//!   margins collapse through the parent's top or bottom edge in the parent's
//!   layout, `flow.offsetChildBlocks`, which places the copy anew);
//! - it is generated in normal flow against the containing block it was last
//!   laid out in (`containing_block`, which `relayout.relayoutBlock` writes
//!   too), and no ancestor is a grid or table container, a float or an
//!   inline-level box, whose algorithms size their contents in ways a copy
//!   does not follow (`intrinsic.zig`). Under a flex item or an out-of-flow
//!   box, which are given their widths after generation and lay their
//!   content out again in them (`relayout.zig`), the root may have been laid
//!   out in another width than the one generation gives: the blocks from
//!   that item down to the root's parent are then laid out again whatever
//!   their width (`IntrinsicFlags.content_width_stale`);
//! - no float is in its block formatting context, now or in the previous
//!   layout (`bfc.zig` lays such contexts out again);
//! - its range holds no float and no out-of-flow box that leaves it: a
//!   fixed-position box (its containing block is the viewport, its static
//!   position the document's) or an absolutely positioned box whose
//!   containing block — its nearest positioned ancestor — is not in the
//!   range. An out-of-flow box whose containing block is in the range keeps
//!   the place the layout before gave it (`positioned.run` does not place it
//!   again: `place` starts from the state generation leaves). Its `offset`
//!   keeps its static position (`positioned.place` writes the rest of the
//!   place into `insets`), so a relayout of the range in the width it had
//!   (under a flex item) leaves it where it was; a range laid out in another
//!   width than before holds boxes in other places than the ones taken
//!   over: with an out-of-flow box the layout is `State.stale` (as when a
//!   float comes into its formatting context after it was taken,
//!   `bfc.layoutBfc`), without one the host is told (`Range.changed`,
//!   `checkWidths`: its geometry is not the range's before, moved).
//! A stacking context in a range is no reason against taking it: zss keeps no
//! stacking context tree (the painting order is the host's, from computed
//! styles).
//! A parent places its children after generating them
//! (`flow.offsetChildBlocks`, which only writes their offsets), so the
//! element's position follows its new siblings.
const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const zss = @import("../zss.zig");
const Environment = zss.Environment;
const NodeId = Environment.NodeId;
const BoxTree = zss.BoxTree;
const BlockRef = BoxTree.BlockRef;
const GeneratedBox = BoxTree.GeneratedBox;
const Ifc = BoxTree.InlineFormattingContext;
const Subtree = BoxTree.Subtree;

const Layout = @import("../Layout.zig");
const BoxGen = Layout.BoxGen;
const relayout = @import("./relayout.zig");

pub const Incremental = struct {
    /// The previous layout of the document. `Layout.run` consumes it: the
    /// parts it takes over move to the new tree, the rest is freed.
    previous: *BoxTree,
    /// By node value: the node's boxes or computed values may differ from
    /// the previous layout's (`markBlocked`). Values past the end count as
    /// blocked.
    blocked: []const bool,
    /// Elements whose only changes are to groups that do not affect layout
    /// (`cascade.classifyChange` `.paint`, and `repaintNeedsLayout` false):
    /// not blocked; their taken-over boxes get the new colors (`repaint`).
    repaint: []const Repaint = &.{},
};

pub const Repaint = struct {
    node: NodeId,
    /// `color` changed: it inherits, and `currentColor` reaches borders and
    /// backgrounds, so the element's descendants are repainted too.
    color: bool,
    border_colors: bool,
    /// The `transform` group changed (`cascade.classifyChange`): the element's
    /// matrix is computed again; its boxes hold only while it stays transformed or
    /// untransformed (`Layout.repaintInPlace` checks it).
    transform: bool = false,
    /// `z-index` changed: the painting order and which boxes stack (hit boxes).
    stacking: bool = false,
    /// The SVG painting properties changed: they inherit, so the descendants'
    /// values are computed again too (nothing of a box changes).
    svg_paint: bool = false,
    /// `text-shadow` changed: it inherits (as `svg_paint`).
    text_shadow: bool = false,
    /// The change gives no other element other values and what a descendant's layout
    /// takes from it is checked by `tryReuse` (`cascade.changeReach` `.own_layout`): when
    /// the element is laid out again (a `transform` change outside
    /// `Layout.repaintInPlace`), its descendants' boxes can be taken over.
    own_layout: bool = false,
};

/// A paint-only change that still needs layout: a table's collapsing border
/// model resolves cell and table edge colors from the cells' border colors
/// (CSS 2.1 §17.6.2), so a border-color change on such a block, or a
/// `color` change (currentColor) over one, relays the table out.
pub fn repaintNeedsLayout(previous: *const BoxTree, node: NodeId, change: Repaint) bool {
    if (!change.color and !change.border_colors) return false;
    if (!previous.has_collapsed_borders) return false;
    const gen = previous.node_to_generated_box.get(node) orelse return false;
    const ref = switch (gen) {
        .block_ref => |r| r,
        // An inline box's descendants are not one block range.
        else => return change.color,
    };
    const view = previous.getSubtree(ref.subtree).view();
    if (view.items(.collapsed_borders)[ref.index]) return true;
    if (!change.color) return false;
    return rangeHasCollapsedBorders(previous, view, ref.index, view.items(.skip)[ref.index]);
}

fn rangeHasCollapsedBorders(previous: *const BoxTree, view: Subtree.View, index: Subtree.Size, skip: Subtree.Size) bool {
    const types = view.items(.type);
    const flags = view.items(.collapsed_borders);
    for (index..index + skip) |i| {
        if (flags[i]) return true;
        switch (types[i]) {
            .subtree_proxy => |id| {
                const child = previous.getSubtree(id);
                if (rangeHasCollapsedBorders(previous, child.view(), 0, child.size())) return true;
            },
            else => {},
        }
    }
    return false;
}

/// After box generation: give the paint-only changed elements whose boxes
/// were taken over (not generated again) their new colors — computed
/// values and the boxes' cosmetic fields, as box generation writes them.
pub fn repaint(layout: *Layout) !void {
    const inc = layout.incremental orelse return;
    if (!layout.reuse_state.active) return;
    try repaintList(layout, inc.repaint);
}

/// `repaint` for a list of changes; `Layout.repaintInPlace` runs it over a
/// tree no box was generated for.
pub fn repaintList(layout: *Layout, changes: []const Repaint) !void {
    const env = layout.inputs.env;
    for (changes) |r| {
        if (!r.color and !r.svg_paint and !r.text_shadow) {
            try repaintNode(layout, r.node);
            // A descendant that takes a paint value with `inherit` follows the
            // element (tree order: its parent is current first).
            var it = SubtreeIterator{ .env = env, .root = r.node, .next_node = r.node };
            _ = it.next();
            while (it.next()) |n| if (inheritsPaintExplicitly(env, n)) try repaintNode(layout, n);
            continue;
        }
        // Tree order: each element's parent entry is current first.
        var it = SubtreeIterator{ .env = env, .root = r.node, .next_node = r.node };
        while (it.next()) |n| try repaintNode(layout, n);
    }
}

/// Whether `node` is an element whose cascaded values take a paint-only value
/// with `inherit` (`cascade.inheritsPaintGroup`).
fn inheritsPaintExplicitly(env: *const Environment, node: NodeId) bool {
    if (env.getNodeProperty(.category, node) != .element) return false;
    const storage = env.cascade_db.getStorage(node) orelse return false;
    return zss.cascade.inheritsPaintGroup(storage);
}

/// Whether a descendant of `root` takes a paint-only value with `inherit`: a
/// repaint of `root` changes it too (`repaintList`), and what it stacks.
pub fn inheritsPaintBelow(env: *const Environment, root: NodeId) bool {
    var it = SubtreeIterator{ .env = env, .root = root, .next_node = root };
    _ = it.next();
    while (it.next()) |n| if (inheritsPaintExplicitly(env, n)) return true;
    return false;
}

fn repaintNode(layout: *Layout, node: NodeId) !void {
    const env = layout.inputs.env;
    if (env.getNodeProperty(.category, node) != .element) return;
    // Generated again in this layout: already current.
    if (layout.computer.visitedNode(.box_gen, node)) return;
    layout.computer.refreshPaintValues(.box_gen, node);
    // The element whose lengths (`rem` in a background position) are resolved.
    layout.computer.current = .{ .node = node, .cascaded_values = env.cascade_db.getStorage(node) orelse &.{} };
    const tree = layout.box_tree.ptr;
    const gen = tree.node_to_generated_box.get(node) orelse return;
    switch (gen) {
        .block_ref => |ref| try repaintBlock(layout, ref, node),
        .inline_box => |b| @import("inline.zig").writeInlineBoxCosmetic(layout, tree.getIfc(b.ifc_id), b.index, node),
        .text => {},
    }
    // The root and the body element share a background (CSS Backgrounds 3 §2.11.2:
    // `BoxGen.backgroundSource`): a change of either one's values rewrites both.
    const other = blk: {
        const parent = node.parent(env) orelse break :blk BoxGen.propagatingBody(layout, node);
        if (parent.parent(env) != null) break :blk null;
        const body = BoxGen.propagatingBody(layout, parent) orelse break :blk null;
        break :blk if (body.value == node.value) parent else null;
    } orelse return;
    const other_ref = switch (tree.node_to_generated_box.get(other) orelse return) {
        .block_ref => |r| r,
        else => return,
    };
    const view = tree.getSubtree(other_ref.subtree).view();
    if (view.items(.type)[other_ref.index] != .block) return;
    const old_images = view.items(.background)[other_ref.index].images;
    defer keepImageList(tree, old_images, &view.items(.background)[other_ref.index].images);
    layout.computer.current = .{ .node = other, .cascaded_values = env.cascade_db.getStorage(other) orelse &.{} };
    try BoxGen.writeBlockBackground(layout, view, other_ref.index, other);
}

/// The paint fields of an element's block (`BoxGen.writeBlockCosmetic`'s
/// colors and backgrounds) and the text color of the IFCs directly in it.
fn repaintBlock(layout: *Layout, ref: BlockRef, node: NodeId) !void {
    const tree = layout.box_tree.ptr;
    const view = tree.getSubtree(ref.subtree).view();
    if (view.items(.type)[ref.index] != .block) return;
    const entry = layout.computer.box_gen_stage.nodes[@intCast(node.value)];
    const color = entry.color orelse return;
    const solve = @import("solve.zig");
    _, const used_color = solve.colorProperty(color);
    if (entry.opacity) |opacity| view.items(.opacity)[ref.index] = solve.opacity(opacity);
    if (!view.items(.collapsed_borders)[ref.index]) {
        if (entry.border_colors) |bc| view.items(.border_colors)[ref.index] = solve.borderColors(bc, used_color);
    }
    {
        const old_images = view.items(.background)[ref.index].images;
        defer keepImageList(tree, old_images, &view.items(.background)[ref.index].images);
        try BoxGen.writeBlockBackground(layout, view, ref.index, node);
    }
    // The IFCs of its own content (anonymous blocks among its children).
    const types = view.items(.type);
    const skips = view.items(.skip);
    var child = ref.index + 1;
    const end = ref.index + skips[ref.index];
    while (child < end) : (child += skips[child]) {
        switch (types[child]) {
            .ifc_container => |id| tree.getIfc(id).font_color = used_color,
            else => {},
        }
    }
}


/// A repainted block got a new list of background images (`new.*`, the last
/// one allocated): when its list from before has as many, the new images go
/// there and the new list is given back — a tree repainted many times
/// (`Layout.repaintInPlace`, an animated color) does not grow.
fn keepImageList(tree: *BoxTree, old: BoxTree.BackgroundImages.Handle, new: *BoxTree.BackgroundImages.Handle) void {
    if (old == .invalid or new.* == .invalid or old == new.*) return;
    const bi = &tree.background_images;
    const new_index = @intFromEnum(new.*) - 1;
    const old_index = @intFromEnum(old) - 1;
    if (new_index != bi.slices.items.len - 1 or old_index >= new_index) return;
    const new_slice = bi.slices.items[new_index];
    const old_slice = bi.slices.items[old_index];
    if (new_slice.end != bi.images.items.len or new_slice.end - new_slice.begin != old_slice.end - old_slice.begin) return;
    @memcpy(bi.images.items[old_slice.begin..old_slice.end], bi.images.items[new_slice.begin..new_slice.end]);
    bi.images.shrinkRetainingCapacity(new_slice.begin);
    bi.slices.shrinkRetainingCapacity(new_index);
    new.* = old;
}

/// Per-layout bookkeeping of what was taken from the previous tree.
pub const State = struct {
    active: bool = false,
    /// By old id: moved to the new tree, with its new id.
    taken_ifcs: std.ArrayListUnmanaged(bool) = .empty,
    new_ifc: std.ArrayListUnmanaged(Ifc.Id) = .empty,
    taken_subtrees: std.ArrayListUnmanaged(bool) = .empty,
    new_subtree: std.ArrayListUnmanaged(Subtree.Id) = .empty,
    /// Elements taken over in this layout (statistics for the host).
    reused_elements: u32 = 0,
    reused_blocks: u32 = 0,
    /// The elements whose boxes were taken over, and their blocks in the
    /// new tree. Hosts that keep derived geometry can move it with them.
    ranges: std.ArrayListUnmanaged(Range) = .empty,
    /// By node value: 1 + the index in `ranges` of the range whose boxes
    /// the node's boxes are part of, or 0.
    node_range: std.ArrayListUnmanaged(u32) = .empty,
    /// By old IFC id: 1 + the index of the range it was taken with.
    ifc_range: std.ArrayListUnmanaged(u32) = .empty,
    /// The root blocks of the ranges taken over, in the new tree, and whether
    /// the range holds an out-of-flow box.
    range_roots: std.AutoHashMapUnmanaged(BlockRef, bool) = .empty,
    /// A range with an out-of-flow box was laid out again after it was taken
    /// (`noteLaidOutAgain`): the box tree is not the layout of the document.
    stale: bool = false,

    pub const Range = struct {
        root: NodeId,
        block: BlockRef,
        /// The width of the containing block the root was laid out in, in the
        /// layout before (`containing_block`; -2: not one generation gives).
        laid_out_width: zss.math.Unit,
        /// Laid out in another width now (`checkWidths`): its boxes are not in
        /// the places they had, moved with the root.
        changed: bool = false,
    };

    pub fn deinit(state: *State, allocator: Allocator) void {
        state.ranges.deinit(allocator);
        state.node_range.deinit(allocator);
        state.ifc_range.deinit(allocator);
        state.range_roots.deinit(allocator);
        state.taken_ifcs.deinit(allocator);
        state.new_ifc.deinit(allocator);
        state.taken_subtrees.deinit(allocator);
        state.new_subtree.deinit(allocator);
    }

    pub fn begin(state: *State, allocator: Allocator, previous: *const BoxTree, node_count: usize) !void {
        state.ranges.clearRetainingCapacity();
        state.range_roots.clearRetainingCapacity();
        state.stale = false;
        try state.node_range.resize(allocator, node_count);
        @memset(state.node_range.items, 0);
        try state.ifc_range.resize(allocator, previous.ifcs.items.len);
        try state.taken_ifcs.resize(allocator, previous.ifcs.items.len);
        @memset(state.taken_ifcs.items, false);
        try state.new_ifc.resize(allocator, previous.ifcs.items.len);
        try state.taken_subtrees.resize(allocator, previous.subtrees.items.len);
        @memset(state.taken_subtrees.items, false);
        try state.new_subtree.resize(allocator, previous.subtrees.items.len);
        state.reused_elements = 0;
        state.reused_blocks = 0;
        state.active = true;
    }

    /// Free what the new tree did not take over of `previous`. Its root
    /// subtree's block storage (copied from, never taken over) goes to
    /// `new_tree` as spare storage for the next layout.
    pub fn releasePrevious(state: *State, previous: *BoxTree, new_tree: *BoxTree) void {
        if (previous.subtrees.items.len > 0 and !(state.active and state.taken_subtrees.items[0])) {
            const root = previous.subtrees.items[0];
            root.blocks.shrinkRetainingCapacity(0);
            new_tree.spare_blocks.deinit(new_tree.allocator);
            new_tree.spare_blocks = root.blocks;
            root.blocks = .{};
        }
        if (state.active) {
            previous.deinitExcept(state.taken_subtrees.items, state.taken_ifcs.items);
        } else {
            previous.deinit();
        }
        state.active = false;
    }
};

/// The nodes whose boxes or computed values may have changed since the
/// previous layout, for `Incremental.blocked`: `restyled` elements and
/// their descendants (computed values inherit), and the ancestors of those
/// and of the `changed` nodes (an element whose children or text changed,
/// a text node whose data changed, an element restyled with a change that
/// gives no other element other computed values and whose effect on a
/// descendant's layout `tryReuse` checks, `cascade.changeReach`
/// `.own_layout`). Returns a table indexed by node value.
pub fn markBlocked(env: *const Environment, allocator: Allocator, restyled: []const NodeId, changed: []const NodeId) ![]bool {
    const blocked = try allocator.alloc(bool, env.node_count);
    @memset(blocked, false);
    // The subtrees first: an element marked as an ancestor of one restyled
    // element is not thereby marked with its own subtree when it is restyled
    // too (the list is in no tree order).
    for (restyled) |root| {
        if (root.value >= blocked.len or blocked[root.value]) continue;
        var it = SubtreeIterator{ .env = env, .root = root, .next_node = root };
        while (it.next()) |n| {
            if (n.value < blocked.len) blocked[n.value] = true;
        }
    }
    for (restyled) |root| markAncestors(env, blocked, root);
    for (changed) |node| {
        if (node.value < blocked.len) blocked[node.value] = true;
        markAncestors(env, blocked, node);
    }
    return blocked;
}

fn markAncestors(env: *const Environment, blocked: []bool, node: NodeId) void {
    var n = env.boxParent(node);
    while (n) |p| : (n = env.boxParent(p)) {
        if (p.value >= blocked.len) continue;
        if (blocked[p.value]) {
            // Its ancestors were marked with it — unless it was marked as
            // a descendant of a restyled element, whose own ancestors were
            // marked too.
            return;
        }
        blocked[p.value] = true;
    }
}

/// A node and its descendants in the box tree's view of the document
/// (::before and ::after included), in tree order.
const SubtreeIterator = struct {
    env: *const Environment,
    root: NodeId,
    next_node: ?NodeId,

    fn next(it: *SubtreeIterator) ?NodeId {
        const n = it.next_node orelse return null;
        it.next_node = it.successor(n);
        return n;
    }

    fn successor(it: *const SubtreeIterator, n: NodeId) ?NodeId {
        if (it.env.boxFirstChild(n)) |child| return child;
        var cur = n;
        while (!eqlNode(cur, it.root)) {
            if (it.env.boxNextSibling(cur)) |sibling| return sibling;
            cur = it.env.boxParent(cur) orelse return null;
        }
        return null;
    }
};

fn eqlNode(a: NodeId, b: NodeId) bool {
    return a.value == b.value and a.group == b.group;
}

/// Box generation is at `node`, an element in normal flow about to be
/// generated as a block: take over its boxes from the previous layout if
/// that gives the same result. Returns whether it did; the element's node
/// has then been passed.
/// Why `tryReuse` took nothing over, counted per refusal site (`refuse(k)`, the
/// k-th in the function): the `[reuse] refused` info log of a relayout reads and
/// clears them (`ZEN_REUSE_WHY`).
pub var refusals: [48]u32 = @splat(0);

fn refuse(comptime k: usize) bool {
    refusals[k] += 1;
    return false;
}

pub fn tryReuse(box_gen: *BoxGen, node: NodeId, box_style: BoxTree.BoxStyle) !bool {
    const layout = box_gen.getLayout();
    const state = &layout.reuse_state;
    if (!state.active) return refuse(0);
    // The body element's background depends on the root's (CSS Backgrounds 3
    // §2.11.2, `BoxGen.backgroundSource`), and the root's on the body's values,
    // which only a visit of the body brings up to date.
    {
        const env = layout.inputs.env;
        if (node.parent(env)) |parent| if (parent.parent(env) == null and env.nodeTagEql(node, "body")) return refuse(1);
    }
    const inc = layout.incremental.?;
    if (node.value >= inc.blocked.len or inc.blocked[node.value]) return refuse(2);
    // A relatively positioned or sticky element is in normal flow (CSS Position 3 §3.4,
    // §3.5): its insets come from its own values and its containing block's size
    // (`BoxGen.solveInsetsRelative`; a sticky offset is the host's, at the scroll
    // positions), both unchanged for a range taken over (`containing_block`, below), and
    // the absolutely positioned boxes it holds have it as their containing block
    // (`selfContainedIfcCount`). An absolutely positioned or fixed one is placed after
    // layout (`positioned.zig`).
    if (box_style.position == .absolute or box_style.position == .fixed) return refuse(3);
    if (box_style.outer != .block) return refuse(4);
    if (layout.computer.box_gen_stage.current_index != node.value) return refuse(5);

    // Every enclosing formatting context is normal flow, and every ancestor
    // a plain flow block.
    {
        const modes = &box_gen.stacks.mode;
        if (modes.top != .flow) return refuse(6);
        for (modes.rest.items) |m| if (m != .flow) return refuse(7);
    }
    const infos = &box_gen.stacks.block_info;
    // [0] is the initial containing block.
    if (infos.rest.items.len == 0) return refuse(8);
    // Under a flex container: its algorithm lays its items' content out again at
    // their flexed sizes (`flex.zig` -> `relayout.zig`), from the box tree alone; the
    // out-of-flow boxes of a range are placed again after (`positioned.run`). What a
    // copy cannot give it is a percentage height of the root (below).
    var under_flex = false;
    {
        var i: usize = 1;
        while (i <= infos.rest.items.len) : (i += 1) {
            const info = if (i == infos.rest.items.len) &infos.top.? else &infos.rest.items[i];
            if (info.table_role != .none) return refuse(9);
            if (info.is_grid_container) return refuse(28);
            // An absolutely positioned or fixed box is sized and placed after box
            // generation (`positioned.place`): its content is laid out again at its used
            // width, as a flex item's is (`relayout.zig`, from the box tree alone): the
            // same rules as under a flex container.
            if (info.out_of_flow) under_flex = true;
            if (info.float_side != .none) return refuse(30);
            if (info.fit_content_available != null) return refuse(31);
            if (info.stf_available != null) return refuse(32);
            if (info.is_flex_container) under_flex = true;
        }
    }
    // The element itself is no flex item (it is generated by the flex container's
    // algorithm, `BoxGen` flex item setup).
    if (infos.top.?.is_flex_container) return refuse(10);

    // A fieldset's child: which of them is its rendered legend is decided as they are
    // generated (HTML §15.3.12, `fieldset.zig`).
    if (infos.top.?.fieldset != .no) return refuse(11);

    const previous = inc.previous;
    const ref = switch (previous.node_to_generated_box.get(node) orelse return refuse(12)) {
        .block_ref => |r| r,
        else => return refuse(13),
    };
    const ref_subtree: usize = @intFromEnum(ref.subtree);
    if (state.taken_subtrees.items[ref_subtree]) return refuse(14);
    const old_view = previous.getSubtree(ref.subtree).view();
    if (old_view.items(.type)[ref.index] != .block) return refuse(15);
    const old_node = old_view.items(.node)[ref.index] orelse return refuse(16);
    if (!eqlNode(old_node, node)) return refuse(17);
    // The containing block the root was last laid out in (box generation writes
    // it, `relayout.relayoutBlock` again).
    const cb = box_gen.containingBlockSize();
    const old_cb = old_view.items(.containing_block)[ref.index];
    if (old_cb[1] != (cb.height orelse -1)) return refuse(18);
    // In another width: under a flex item or an out-of-flow box the root was laid out
    // again in the box's used width, which is not the one generation gives the box
    // (below: the blocks down to the root are laid out again once the box has its
    // width); anywhere else the containing block changed.
    const at_other_width = old_cb[0] != cb.width;
    if (at_other_width and !under_flex) return refuse(33);
    // A `stretch` block size in a definite containing block height counts the root's
    // block margins as zero where its parent has no border or padding at that edge (CSS
    // Sizing 3 §4.2, `flow.inFlowStretchMargins`): a parent whose vertical edges changed
    // (its own restyle: its children are not blocked, `markBlocked`) gives the root
    // another size in a containing block of the same height. (Without such a keyword the
    // margins are not read: the copy gets the ones generation would record, below.)
    const stretch_margins = @import("flow.zig").inFlowStretchMargins(box_gen);
    if (cb.height != null) {
        const flags = old_view.items(.intrinsic)[ref.index];
        if (flags.height_keyword == .stretch or flags.min_height_keyword == .stretch or flags.max_height_keyword == .stretch) {
            if (flags.stretch_margins[0] != stretch_margins.start or flags.stretch_margins[1] != stretch_margins.end) return refuse(35);
        }
    }

    // No floats in its block formatting context (that of the nearest BFC
    // root among its ancestors, as `BoxGen.markFloat` finds it), nor in the
    // formatting contexts around that one: a block-level BFC root beside
    // floats is narrowed to the space they leave and its content laid out
    // again at that width (`bfc.zig`, CSS 2.1 §9.5), so what is in it has
    // the width of the floats of the layout before.
    {
        var i: usize = infos.rest.items.len + 1;
        while (i > 1) {
            i -= 1;
            const info = if (i == infos.rest.items.len) &infos.top.? else &infos.rest.items[i];
            // The roots `BoxGen.markFloat` marks: a flex item is one before it is
            // popped (its `is_bfc` is set then).
            if (!BoxGen.floatsRoot(info, &infos.rest.items[i - 1], i)) continue;
            if (info.bfc_has_floats) return refuse(19);
            const root_ref = switch (previous.node_to_generated_box.get(info.node) orelse return refuse(20)) {
                .block_ref => |r| r,
                else => return refuse(21),
            };
            if (state.taken_subtrees.items[@intFromEnum(root_ref.subtree)]) return refuse(22);
            if (previous.getSubtree(root_ref.subtree).view().items(.bfc_floats)[root_ref.index]) return refuse(23);
        }
    }

    const skip = old_view.items(.skip)[ref.index];
    var holds_out_of_flow = false;
    var holds_grid = false;
    const range_ifcs = selfContainedIfcCount(previous, ref.subtree, old_view, ref.index, skip, false, &holds_out_of_flow, &holds_grid) orelse return refuse(24);
    // A grid container laid out again in another width than the one it was laid out
    // in before gives other rows than one generated in that width (reuse-fresh-probe
    // document 5, s131k, at HEAD too: the track sizing of `grid.zig`'s relayout reads
    // what the layout before left): not taken over in another width.
    if (at_other_width and holds_grid) return refuse(34);
    // A height (or a height limit) of the root that is a percentage of its containing
    // block's: generation leaves it unresolved for the flex algorithm to resolve once
    // the item's size is definite (§9.8), the copy holds the one the layout before
    // resolved. Inside the range a percentage is of a box of the range, as definite
    // now as when it was generated: only a chain from the root changes with the item.
    if (under_flex) {
        const flags = old_view.items(.intrinsic)[ref.index];
        if (relayout.hasPercentHeight(flags) or flags.relative_height_limits) return refuse(26);
    }

    const new_tree = layout.box_tree.ptr;
    const new_subtree = new_tree.getSubtree(box_gen.currentSubtree());
    const start = new_subtree.blocks.len;
    if (start + skip > std.math.maxInt(Subtree.Size)) return refuse(27);

    // Take it over.
    const allocator = new_tree.allocator;
    // Room for the range and, as a guess, the rest of the old subtree after
    // it (unchanged siblings that follow are taken over too): growing a
    // large subtree copies all of it.
    const following = old_view.len - ref.index;
    try new_subtree.blocks.ensureTotalCapacity(allocator, @min(start + following + following / 8, std.math.maxInt(Subtree.Size)));
    try new_subtree.blocks.resize(allocator, start + skip);
    const new_view = new_subtree.view();
    inline for (comptime std.enums.values(Subtree.List.Field)) |field| {
        @memcpy(new_view.items(field)[start..][0..skip], old_view.items(field)[ref.index..][0..skip]);
    }
    const delta: i32 = @as(i32, @intCast(start)) - @as(i32, ref.index);
    new_view.items(.intrinsic)[start].stretch_margins = .{ stretch_margins.start, stretch_margins.end };
    try state.ranges.append(layout.allocator, .{ .root = node, .block = .{ .subtree = new_subtree.id, .index = @intCast(start) }, .laid_out_width = old_cb[0] });
    if (at_other_width) {
        // The root was laid out in the width a flex item or an out-of-flow box had in
        // the layout before. Generation gives that box another width, and its
        // relayout in its used width (`relayout.resizeItem`, `relayoutBlock`) stops
        // at a block whose width did not change: the blocks from the innermost such
        // box down to the root's parent are laid out again whatever their width.
        var i: usize = infos.rest.items.len;
        while (i >= 1) : (i -= 1) {
            const info = if (i == infos.rest.items.len) &infos.top.? else &infos.rest.items[i];
            info.sizes.intrinsic.content_width_stale = true;
            if (info.out_of_flow or infos.rest.items[i - 1].is_flex_container) break;
        }
    }
    try state.range_roots.put(layout.allocator, .{ .subtree = new_subtree.id, .index = @intCast(start) }, holds_out_of_flow);
    // Reserved once, sparing the lists' growth copies.
    try new_tree.ifcs.ensureUnusedCapacity(allocator, range_ifcs);
    try takeBlocks(box_gen, previous, ref.subtree, new_subtree, @intCast(start), skip, delta);

    // An in-flow block-level child (CSS Text 3 §8.1: no first formatted line after it).
    if (old_view.items(.float_side)[ref.index] == .none and box_style.position != .absolute and box_style.position != .fixed)
        infos.top.?.has_flow_child = true;
    layout.computer.keepCurrentNode(.box_gen);
    box_gen.addSkip(skip);
    layout.advanceNode();
    state.reused_elements += 1;
    state.reused_blocks += skip;
    return true;
}

/// The number of IFCs in the blocks [index, index + skip) of `view` and
/// the subtrees their proxies reach, or null if the range is not
/// self-contained: it holds a float, a fixed-position box, or an absolutely
/// positioned box whose containing block (CSS 2.1 §10.1 rule 4: the nearest
/// positioned ancestor) is outside it. `inside_cb`: the blocks are inside a
/// positioned box of the range (a subtree reached through a proxy).
/// `holds_out_of_flow` is set when the range has an out-of-flow box.
fn selfContainedIfcCount(previous: *const BoxTree, subtree_id: Subtree.Id, view: Subtree.View, index: Subtree.Size, skip: Subtree.Size, inside_cb: bool, holds_out_of_flow: *bool, holds_grid: *bool) ?usize {
    const types = view.items(.type);
    const skips = view.items(.skip);
    const cbs = view.items(.creates_absolute_cb);
    const out_of_flow = view.items(.out_of_flow);
    const fixed = view.items(.fixed_position);
    const floats = view.items(.float_side);
    var ifcs: usize = 0;
    // Blocks are in tree order: a positioned block met earlier whose
    // descendants end after `i` is an ancestor of `i`.
    var cb_until: usize = 0;
    for (index..index + skip) |i| {
        if (floats[i] != .none or fixed[i]) return null;
        if (out_of_flow[i] and !view.items(.intrinsic)[i].placedByParent()) {
            if (!(inside_cb or i < cb_until)) return null;
            holds_out_of_flow.* = true;
        }
        if (cbs[i] or view.items(.intrinsic)[i].fixedCb() or view.items(.intrinsic)[i].will_change_cb != .none) cb_until = @max(cb_until, i + skips[i]);
        if (previous.grid_containers.count() != 0 and previous.grid_containers.contains(.{ .subtree_id = subtree_id, .block_idx = @intCast(i) })) holds_grid.* = true;
        switch (types[i]) {
            .block => {},
            .ifc_container => ifcs += 1,
            .subtree_proxy => |id| {
                const child = previous.getSubtree(id);
                ifcs += selfContainedIfcCount(previous, id, child.view(), 0, child.size(), inside_cb or i < cb_until, holds_out_of_flow, holds_grid) orelse return null;
            },
        }
    }
    return ifcs;
}

/// The blocks [root, root + skip) of a subtree are laid out again after box
/// generation made them (a block formatting context that came to hold a
/// float): a range with an out-of-flow box taken over among them makes the
/// layout stale — the box, not placed again (`positioned.visit`), may have
/// another place now.
pub fn noteLaidOutAgain(state: *State, subtree: Subtree.Id, root: Subtree.Size, skip: Subtree.Size) void {
    if (state.stale or state.range_roots.count() == 0) return;
    var it = state.range_roots.iterator();
    while (it.next()) |kv| {
        if (!kv.value_ptr.*) continue;
        const ref = kv.key_ptr.*;
        if (ref.subtree == subtree and ref.index >= root and ref.index - root < skip) {
            state.stale = true;
            return;
        }
    }
}

/// Renumber what the blocks [start, start + count) of `subtree` (copied
/// from the previous tree, `delta` places later) refer to, moving their
/// inline formatting contexts and child subtrees to the new tree.
fn takeBlocks(box_gen: *BoxGen, previous: *BoxTree, old_subtree: Subtree.Id, subtree: *Subtree, start: Subtree.Size, count: Subtree.Size, delta: i32) !void {
    const layout = box_gen.getLayout();
    const new_tree = layout.box_tree.ptr;
    const state = &layout.reuse_state;
    // Nothing below resizes `subtree`'s blocks.
    const view = subtree.view();
    const types = view.items(.type);
    const nodes = view.items(.node);
    const backgrounds = view.items(.background);
    if (std.mem.indexOfScalar(bool, view.items(.collapsed_borders)[start..][0..count], true) != null) {
        new_tree.has_collapsed_borders = true;
    }
    for (start..start + count) |i| {
        const here: BlockRef = .{ .subtree = subtree.id, .index = @intCast(i) };
        // Box generation's records of the block (a flex or grid container, a grid
        // item) go with it.
        {
            const old_key: BoxGen.FlexContainerKey = .{ .subtree_id = old_subtree, .block_idx = @intCast(@as(i32, @intCast(i)) - delta) };
            const new_key: BoxGen.FlexContainerKey = .{ .subtree_id = subtree.id, .block_idx = @intCast(i) };
            if (previous.flex_containers.get(old_key)) |info| try new_tree.flex_containers.put(new_tree.allocator, new_key, info);
            const old_grid: BoxGen.GridContainerKey = .{ .subtree_id = old_key.subtree_id, .block_idx = old_key.block_idx };
            const new_grid: BoxGen.GridContainerKey = .{ .subtree_id = new_key.subtree_id, .block_idx = new_key.block_idx };
            if (previous.grid_containers.get(old_grid)) |info| try new_tree.grid_containers.put(new_tree.allocator, new_grid, info);
            if (previous.grid_items.get(old_grid)) |placement| try new_tree.grid_items.put(new_tree.allocator, new_grid, placement);
        }
        switch (types[i]) {
            .block => {},
            .ifc_container => |old_id| {
                const ifc = previous.getIfc(old_id);
                const new_id_int = std.math.cast(std.meta.Tag(Ifc.Id), new_tree.ifcs.items.len) orelse return error.SizeLimitExceeded;
                new_tree.ifcs.appendAssumeCapacity(ifc);
                state.taken_ifcs.items[@intFromEnum(old_id)] = true;
                state.new_ifc.items[@intFromEnum(old_id)] = @enumFromInt(new_id_int);
                state.ifc_range.items[@intFromEnum(old_id)] = @intCast(state.ranges.items.len);
                ifc.id = @enumFromInt(new_id_int);
                ifc.parent_block = here;
                if (delta != 0 and (ifc.has_inline_blocks or ifc.has_out_of_flow)) shiftInlineBlocks(ifc, delta);
                types[i] = .{ .ifc_container = ifc.id };
            },
            .subtree_proxy => |old_id| {
                const child = previous.getSubtree(old_id);
                const new_id_int = std.math.cast(std.meta.Tag(Subtree.Id), new_tree.subtrees.items.len) orelse return error.SizeLimitExceeded;
                try new_tree.subtrees.append(new_tree.allocator, child);
                state.taken_subtrees.items[@intFromEnum(old_id)] = true;
                state.new_subtree.items[@intFromEnum(old_id)] = @enumFromInt(new_id_int);
                child.id = @enumFromInt(new_id_int);
                child.parent = here;
                types[i] = .{ .subtree_proxy = child.id };
                try takeBlocks(box_gen, previous, old_id, child, 0, child.size(), 0);
            },
        }
        // The background and node are active on ordinary blocks only.
        if (types[i] != .block) continue;
        if (nodes[i]) |n| {
            // The node's entry, if it names this block.
            const old_ref: BlockRef = .{ .subtree = old_subtree, .index = @intCast(@as(i32, @intCast(i)) - delta) };
            if (previous.node_to_generated_box.get(n)) |old| switch (old) {
                .block_ref => |r| if (std.meta.eql(r, old_ref)) {
                    try layout.box_tree.ptr.node_to_generated_box.putNoClobber(new_tree.allocator, n, .{ .block_ref = here });
                    // A grid container's used tracks go with its box.
                    if (previous.grid_tracks.fetchRemove(n)) |tracks| try new_tree.grid_tracks.put(new_tree.allocator, n, tracks.value);
                    if (n.value < state.node_range.items.len) state.node_range.items[n.value] = @intCast(state.ranges.items.len);
                },
                else => {},
            };
        }
        const background = &backgrounds[i];
        if (previous.background_images.get(background.images)) |images| {
            const handle, const copy = try layout.box_tree.allocBackgroundImages(@intCast(images.len));
            @memcpy(copy, images);
            background.images = handle;
        }
    }
}

/// An IFC's inline-block and out-of-flow glyphs name their block by index
/// in the IFC's parent subtree.
fn shiftInlineBlocks(ifc: *Ifc, delta: i32) void {
    const indices = ifc.glyphs.items(.index);
    var g: usize = 0;
    while (g < indices.len) {
        if (indices[g] != 0) {
            g += 1;
            continue;
        }
        var special = Ifc.Special.decode(indices[g + 1]);
        if (special.kind == .InlineBlock or special.kind == .OutOfFlowInline or special.kind == .OutOfFlowBlock or special.kind == .Float) {
            special.data = @intCast(@as(i32, special.data) + delta);
            indices[g + 1] = @bitCast(special);
        }
        g += 2;
    }
}

/// After box generation: the node-to-box entries of the inline boxes and
/// text in the inline formatting contexts taken over, renumbered (block
/// entries are carried over as their blocks are copied, `takeBlocks`).
pub fn finish(layout: *Layout) void {
    const state = &layout.reuse_state;
    if (!state.active) return;
    const previous = layout.incremental.?.previous;
    const new_entries = layout.box_tree.ptr.node_to_generated_box.entries;
    const map = &layout.box_tree.ptr.node_to_generated_box;
    for (previous.node_to_generated_box.entries, 0..) |maybe_old, value| {
        const old = maybe_old orelse continue;
        const old_ifc: Ifc.Id = switch (old) {
            .block_ref => continue,
            .inline_box => |b| b.ifc_id,
            .text => |id| id,
        };
        const new: GeneratedBox = switch (old) {
            .block_ref => unreachable,
            .inline_box => |b| if (state.taken_ifcs.items[@intFromEnum(b.ifc_id)])
                .{ .inline_box = .{ .ifc_id = state.new_ifc.items[@intFromEnum(b.ifc_id)], .index = b.index } }
            else
                continue,
            .text => |id| if (state.taken_ifcs.items[@intFromEnum(id)])
                .{ .text = state.new_ifc.items[@intFromEnum(id)] }
            else
                continue,
        };
        // Taken-over content is never generated again in the same layout.
        if (value >= new_entries.len or new_entries[value] != null) continue;
        new_entries[value] = new;
        map.len += 1;
        if (value < state.node_range.items.len) state.node_range.items[value] = state.ifc_range.items[@intFromEnum(old_ifc)];
    }
    // The `br` elements of the inline formatting contexts taken over: no box of their
    // own (a `LineBreak` glyph names them, `Ifc.line_break_nodes`), but in the range all
    // the same: the host moves a node's previous rect only when `node_range` names its
    // range (a `br` of a taken `position: relative` block had no rect after a relayout
    // that moved it: client-rects-probe "br with an id (moved)").
    for (state.taken_ifcs.items, 0..) |taken, i| {
        if (!taken) continue;
        const ifc = layout.box_tree.ptr.getIfc(state.new_ifc.items[i]);
        for (ifc.line_break_nodes.items) |br| {
            if (br.value < state.node_range.items.len) state.node_range.items[br.value] = state.ifc_range.items[i];
        }
    }
}

/// After the out-of-flow boxes are placed (`positioned.run`, which lays the content
/// of each out-of-flow box out again in its used width): a range whose root was
/// laid out in another width than in the layout before has its boxes in other places
/// than the ones taken over. With an out-of-flow box (which is not placed again) the
/// layout is stale; without one the host is told (`Range.changed`): the range's
/// geometry is not its geometry before, moved with the root.
pub fn checkWidths(layout: *Layout) void {
    const state = &layout.reuse_state;
    if (!state.active or state.stale) return;
    for (state.ranges.items) |*range| {
        const now = layout.box_tree.ptr.getSubtree(range.block.subtree).view().items(.containing_block)[range.block.index][0];
        if (now == range.laid_out_width and now != -2) continue;
        if (state.range_roots.get(range.block) orelse false) {
            state.stale = true;
            return;
        }
        range.changed = true;
    }
}

test "an incremental layout takes over unchanged boxes and matches a fresh one" {
    const allocator = std.testing.allocator;
    const source_code = try zss.syntax.SourceCode.init(
        \\@name(root) * (display: block) {
        \\  @name(a) * (display: block; padding-top: 3px) {
        \\    * (display: block; height: 10px) {}
        \\    "some text"
        \\  }
        \\  @name(b) * (display: block; margin-top: 5px) {
        \\    "more text" * (display: inline; padding-left: 2px) { "inline" }
        \\  }
        \\}
    );
    var document = try zss.zml.parseAndCreateDocument(allocator, source_code);
    defer document.deinit(allocator);
    const cascade_list: zss.cascade.List = .{ .author = &.{&.{ .leaf = &document.cascade_source }} };
    try zss.cascade.run(&cascade_list, &document.env, allocator);

    var images = zss.Images.init();
    defer images.deinit(allocator);
    var fonts = zss.Fonts.init();
    defer fonts.deinit();

    const named = struct {
        fn get(doc: *const zss.zml.Document, name: []const u8) NodeId {
            return doc.named_nodes.get(name).?.toZssNode(doc);
        }
    };
    const root = named.get(&document, "root");
    const a = named.get(&document, "a");

    for ([_]?NodeId{ null, a }) |restyled| {
        var fresh_layout = Layout.init(&document.env, allocator, 800, 600, &images, &fonts);
        defer fresh_layout.deinit();
        var fresh = try fresh_layout.run(allocator);
        defer fresh.deinit();

        var first_layout = Layout.init(&document.env, allocator, 800, 600, &images, &fonts);
        defer first_layout.deinit();
        var previous = try first_layout.run(allocator);

        const restyled_list: []const NodeId = if (restyled) |r| &.{r} else &.{};
        const blocked = try markBlocked(&document.env, allocator, restyled_list, &.{});
        defer allocator.free(blocked);
        try std.testing.expect(blocked[root.value] == (restyled != null));

        var layout = Layout.init(&document.env, allocator, 800, 600, &images, &fonts);
        defer layout.deinit();
        layout.incremental = .{ .previous = &previous, .blocked = blocked };
        var incremental = try layout.run(allocator);
        defer incremental.deinit();

        // With nothing changed, the root element's children are taken over;
        // with `a` restyled, `b` still is.
        try std.testing.expect(layout.reuse_state.reused_elements >= 1);

        try std.testing.expectEqual(fresh.subtrees.items.len, incremental.subtrees.items.len);
        try std.testing.expectEqual(fresh.ifcs.items.len, incremental.ifcs.items.len);
        for (fresh.subtrees.items, incremental.subtrees.items) |f, i| {
            const fv = f.view();
            const iv = i.view();
            try std.testing.expectEqual(fv.len, iv.len);
            for (0..fv.len) |k| {
                try std.testing.expectEqual(fv.items(.skip)[k], iv.items(.skip)[k]);
                try std.testing.expectEqual(fv.items(.offset)[k], iv.items(.offset)[k]);
                try std.testing.expectEqual(fv.items(.box_offsets)[k], iv.items(.box_offsets)[k]);
                try std.testing.expectEqual(std.meta.activeTag(fv.items(.type)[k]), std.meta.activeTag(iv.items(.type)[k]));
            }
        }
        for (fresh.ifcs.items, incremental.ifcs.items) |f, i| {
            try std.testing.expectEqual(f.line_boxes.items.len, i.line_boxes.items.len);
            try std.testing.expectEqual(f.glyphs.len, i.glyphs.len);
            try std.testing.expectEqual(f.parent_block, i.parent_block);
        }
        try std.testing.expectEqual(fresh.node_to_generated_box.count(), incremental.node_to_generated_box.count());
        for (fresh.node_to_generated_box.entries, 0..) |entry, value| {
            const node: NodeId = .{ .group = root.group, .value = value };
            try std.testing.expect(std.meta.eql(entry, incremental.node_to_generated_box.get(node)));
        }
        const fresh_a = fresh.computed_styles.get(a) orelse return error.TestFailure;
        const inc_a = incremental.computed_styles.get(a) orelse return error.TestFailure;
        try std.testing.expectEqual(fresh_a.vertical_edges.?.padding_top.px, inc_a.vertical_edges.?.padding_top.px);
    }
}
