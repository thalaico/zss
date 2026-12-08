//! Line clamping (CSS Overflow 4 §5), as Chromium lays out the legacy
//! `-webkit-line-clamp` (§5.1.1: `continue: -webkit-legacy`): a box with `display:
//! -webkit-box` (or `-webkit-inline-box`), `-webkit-box-orient: vertical` and an integer
//! `-webkit-line-clamp` is a line-clamp container (`solve.lineClampContainer`: it computes
//! to `flow-root` / `inline-block`, an independent formatting context).
//!
//! Measured against Chromium 145 (`tests/playwright/line-clamp-probe.cjs`); where Blink
//! differs from §5.3's `collapse`, Blink is followed:
//! - The lines counted are the line boxes of the container's formatting context in
//!   document order, through descendant block containers; the lines inside a nested
//!   independent formatting context (a flow-root, an inline-block, a flex, grid or
//!   table box) are not counted. A block without lines counts none.
//! - Each block container on the way (the container among them) takes as its content
//!   height the offset, in its content box, of the first point where the count of lines
//!   left reaches zero or less: the bottom of that line box, or the bottom of the border
//!   box of the child block in which it happened — its own padding and border then
//!   come on top. A block after the clamp point has lines past the count from its first
//!   line on: it is as tall as its first line (Chromium: `b@60h20` for five lines). A
//!   block in which the count never reaches zero keeps its height. Its siblings are
//!   placed again after the heights changed.
//! - Not §5.3: the content after the clamp point is laid out, painted (with `overflow:
//!   visible`) and counted in the scrollable overflow — it is not visually suppressed.
//! - A `height` other than `auto` keeps the container's height; `min-height` /
//!   `max-height` limit the clamped one.
//! The ellipsis Blink draws at the end of the last line before the clamp point is
//! painted by the host (paint only: the text keeps its geometry), from the line this
//! records (`Ifc.clamp_line`).
const std = @import("std");

const zss = @import("../zss.zig");
const Unit = zss.math.Unit;
const BoxTree = zss.BoxTree;
const Subtree = BoxTree.Subtree;
const Layout = zss.Layout;
const flow = @import("./flow.zig");
const relayout = @import("./relayout.zig");

/// Clamp the content of line-clamp container `index` to `max_lines` lines. Heights and
/// offsets of the blocks inside it are set anew (unless `relayout_children` is false:
/// then nothing is changed). Returns the container's clamped content height, or null
/// when its content has no line at or past the count.
/// `container` is the container's extent and its content box's width and top edge
/// (`relayout.positioningEdge`), passed in: at box generation they are not stored yet.
pub fn clamp(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, container: Container, max_lines: u32, relayout_children: bool) ?Unit {
    var state: State = .{ .remaining = max_lines, .relayout_children = relayout_children };
    const height = clampBlock(layout, subtree, index, container, &state);
    // Blink's ellipsis goes on the last line before the clamp point when lines follow.
    if (relayout_children) if (state.found) |f| {
        if (state.remaining < 0) f.ifc.clamp_line = f.line;
    };
    return height;
}

pub const Container = struct { skip: Subtree.Size, content_w: Unit, edge: Unit };

/// The container's figures as stored (a relayout).
pub fn stored(subtree: Subtree.View, index: Subtree.Size) Container {
    return .{ .skip = subtree.items(.skip)[index], .content_w = subtree.items(.box_offsets)[index].content_size.w, .edge = relayout.positioningEdge(subtree, index) };
}

const State = struct {
    /// Lines left before the clamp point (≤ 0: past it).
    remaining: i64,
    relayout_children: bool,
    /// The line where `remaining` first reached zero.
    found: ?struct { ifc: *BoxTree.InlineFormattingContext, line: u32 } = null,
};

/// The offset in block `index`'s content box of the first point where the count of
/// lines left reached zero or less, its descendants' heights clamped first; null when
/// it has no such point.
fn clampBlock(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, block: Container, state: *State) ?Unit {
    const box_tree = layout.box_tree.ptr;
    const skips = subtree.items(.skip);
    const skip = block.skip;
    var record: ?struct { child: Subtree.Size, line_end: ?Unit } = null;
    var changed = false;
    var child = index + 1;
    while (child < index + skip) : (child += skips[child]) {
        if (subtree.items(.out_of_flow)[child] or subtree.items(.float_side)[child] != .none) continue;
        switch (subtree.items(.type)[child]) {
            .ifc_container => |ifc_id| {
                const ifc = box_tree.getIfc(ifc_id);
                if (state.relayout_children) ifc.clamp_line = null;
                if (!ifc.has_visible_content) continue;
                for (ifc.line_boxes.items, 0..) |line, i| {
                    if (line.phantom) continue;
                    state.remaining -= 1;
                    if (state.remaining > 0) continue;
                    if (state.found == null) state.found = .{ .ifc = ifc, .line = @intCast(i) };
                    if (record == null) record = .{ .child = child, .line_end = line.baseline +| line.below };
                }
            },
            .block => {
                // Lines of a nested independent formatting context are not counted.
                if (subtree.items(.is_bfc)[child] or subtree.items(.inner_block)[child] != .flow) continue;
                const reached = clampBlock(layout, subtree, child, stored(subtree, child), state) orelse continue;
                if (state.relayout_children and subtree.items(.intrinsic)[child].height_auto) {
                    const before = subtree.items(.box_offsets)[child].border_size.h;
                    relayout.setAutoHeight(subtree, child, reached);
                    if (subtree.items(.box_offsets)[child].border_size.h != before) changed = true;
                }
                if (record == null) record = .{ .child = child, .line_end = null };
            },
            .subtree_proxy => {},
        }
    }
    const r = record orelse return null;
    if (changed) _ = flow.offsetChildBlocks(subtree, index, skip, block.content_w, block.edge, box_tree);
    const bo = subtree.items(.box_offsets)[r.child];
    const top = subtree.items(.offset)[r.child].y +| bo.border_pos.y;
    return top +| (r.line_end orelse bo.border_size.h);
}
