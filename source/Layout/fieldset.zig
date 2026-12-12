//! The `fieldset` element and its rendered legend (HTML §15.3.12), as Blink lays them out
//! (`FieldsetLayoutAlgorithm::LayoutLegend`, `FieldsetPaintInfo`; measured,
//! `tests/playwright/fieldset-legend-probe.cjs`).
//!
//! A fieldset establishes a new block formatting context. Its rendered legend is its
//! first child box that is a `legend` element, not floated and not absolutely
//! positioned. The legend:
//! - is blockified (its computed `display` unchanged: `BoxGen.analyzeNode`), establishes
//!   a formatting context of its own, and is fit-content wide when its `width` is
//!   `auto`, placed in the inline direction as a block is (margins, auto margins) in the
//!   fieldset's content box — inline padding kept;
//! - is out of the fieldset's flow (`IntrinsicFlags.legend`, as a list marker is) and
//!   placed by it (`place`): its border box starts at the fieldset's border box top, or
//!   is centred over the block-start border when the border is thicker (Blink:
//!   `(border - legend) / 2` in layout units); its block-start margin is ignored (Blink).
//!
//! The fieldset's block-start border space is the larger of its border and the end of
//! the legend's margin box (`blockStartSpace`); its content (the anonymous fieldset
//! content box of the spec: its padding, then its children) starts below it. A
//! specified block size loses what the legend spills past the border (HTML: "subtracted
//! from the block-size"). The border keeps its width (`clientTop`): the painter moves
//! the block-start border and the background down by half the legend's excess over it
//! and clips the border out behind the legend's border box (`paintOutset`,
//! `legendBox`).
//!
//! Not done (the legend stays an ordinary child): a fieldset whose `display` is flex or
//! grid (the spec makes its anonymous content box the flex or grid container), vertical
//! writing modes; `overflow` and percentage padding of
//! the anonymous content box.

const std = @import("std");

const zss = @import("../zss.zig");
const Unit = zss.math.Unit;
const NodeId = zss.Environment.NodeId;
const BoxTree = zss.BoxTree;
const Subtree = BoxTree.Subtree;

/// The fieldset state of a block being generated (`BoxGen.BlockInfo.fieldset`).
pub const State = enum { no, awaiting_legend, has_legend };

/// Whether `node` is a `fieldset` element (not a pseudo-element).
pub fn isFieldset(env: *const zss.Environment, node: NodeId) bool {
    return !env.isPseudoElement(node) and env.nodeTagEql(node, "fieldset");
}

/// Whether element `node`, a child box of a fieldset that has no rendered legend yet
/// (`fieldset`), is its rendered legend: a `legend` element whose parent in the box
/// tree is the fieldset, not floated and not absolutely positioned (HTML §15.3.12).
pub fn isRenderedLegend(env: *const zss.Environment, fieldset: NodeId, node: NodeId, box_style: BoxTree.BoxStyle, float: zss.values.types.Float) bool {
    if (box_style.position == .absolute or box_style.position == .fixed or float != .none) return false;
    if (env.isPseudoElement(node) or !env.nodeTagEql(node, "legend")) return false;
    return env.boxParent(node) == fieldset;
}

/// The legend is blockified (HTML §15.3.12: "as if its computed value was blockified";
/// CSS Display 3 §2.7): the box style its `display` gives, as a block-level box.
pub fn blockified(box_style: BoxTree.BoxStyle) BoxTree.BoxStyle {
    var result = box_style;
    switch (box_style.outer) {
        .@"inline" => |inner| result.outer = .{ .block = switch (inner) {
            .@"inline" => .flow,
            .block => |b| b,
            // (A text box is no element's.)
            .text => return box_style,
        } },
        else => {},
    }
    return result;
}

/// The rendered legend of fieldset block `index` (`skip` blocks with its
/// descendants): its index among the direct children, flagged `legend`.
pub fn legendOf(subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size) ?Subtree.Size {
    var child = index + 1;
    const end = index + skip;
    while (child < end) : (child += subtree.items(.skip)[child]) {
        if (subtree.items(.type)[child] == .block and subtree.items(.intrinsic)[child].legend) return child;
    }
    return null;
}

/// Blink `LayoutLegend`: the block offset of the legend's border box from the
/// fieldset's border box top — centred over a block-start border thicker than it.
fn legendBlockOffset(border_top: Unit, legend_h: Unit) Unit {
    const space_left = border_top -| legend_h;
    return if (space_left > 0) @divTrunc(space_left, 2) else 0;
}

/// The block-start border space of fieldset block `index` whose block-start border is
/// `border_top`: the larger of the border and the end of its rendered legend's margin
/// box (the legend's block-start margin ignored, Blink). `border_top` without one.
pub fn blockStartSpace(subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size, border_top: Unit) Unit {
    const legend = legendOf(subtree, index, skip) orelse return border_top;
    const bo = subtree.items(.box_offsets)[legend];
    const end = legendBlockOffset(border_top, bo.border_size.h) +| bo.border_size.h +| subtree.items(.margins)[legend].bottom;
    return @max(border_top, end);
}

/// Place the rendered legend of fieldset block `index`, whose content box is final:
/// its margin box offset from that content box (`offset` is of the margin box).
pub fn place(subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size) void {
    const legend = legendOf(subtree, index, skip) orelse return;
    const fbo = subtree.items(.box_offsets)[index];
    const border_top = subtree.items(.borders)[index].top;
    const lbo = subtree.items(.box_offsets)[legend];
    const top = legendBlockOffset(border_top, lbo.border_size.h);
    subtree.items(.offset)[legend] = .{ .x = justifyOffset(subtree, legend, fbo.content_size.w), .y = top -| lbo.border_pos.y -| fbo.content_pos.y };
}

/// The legend's inline offset in the fieldset's content box `content_w` wide by its
/// `justify-self` (HTML §15.3.12 "positioned in the inline direction as is normal for
/// blocks (e.g., taking into account margins and the 'justify-self' property)"; the UA
/// rules give `legend[align]` its `justify-self`): an auto margin takes the free space
/// first (as block layout placed it); else `right` ends the border box at the content
/// box's end, both margins ignored (`align=right` with `margin: 0 10px` ends at the
/// content edge), and `center` moves it from after its start margin by half of the
/// content width less its border box, neither margin counted (`margin: 0 30px 0 10px`:
/// 10 + (300 − w) / 2) — Blink `ComputeLegendInlineOffset`, measured. Only `left`, `center` and `right`
/// count (Blink, measured: `justify-self: end` leaves the legend at the start; it has no
/// `justify-self` for block-level boxes, #80).
///
/// In logical terms (Blink): the border box is at its start margin from the content
/// box's inline start, `center` adds half the free space, and the side at the inline
/// end (`right` in `ltr`, `left` in an `rtl` fieldset: CSS Writing Modes 4 §2.1) puts
/// it at the end, margins ignored. An `rtl` fieldset's inline start is its right edge
/// (measured: its legend is at the right; `text-align` does not move it).
fn justifyOffset(subtree: Subtree.View, legend: Subtree.Size, content_w: Unit) Unit {
    const flags = subtree.items(.intrinsic)[legend];
    if (flags.margin_start_auto or flags.margin_end_auto) return 0;
    const lbo = subtree.items(.box_offsets)[legend];
    const margins = subtree.items(.margins)[legend];
    const rtl = flags.cb_rtl;
    const w = lbo.border_size.w;
    // (The margin at the containing block's end was solved by §10.3.3: the start one
    // is as specified.)
    const start_margin = if (rtl) margins.right else margins.left;
    const at_end = if (rtl) flags.justify_self == .left else flags.justify_self == .right;
    const start: Unit = if (at_end)
        content_w -| w
    else if (flags.justify_self == .center)
        start_margin +| @divTrunc(content_w -| w, 2)
    else
        start_margin;
    // The border box's left edge, and the margin box's offset from it.
    const border_x = if (rtl) content_w -| start -| w else start;
    return border_x -| lbo.border_pos.x;
}

/// After box generation of fieldset block `index` with a rendered legend: give back its
/// block-start border width (`border_top`; its box was generated with the whole
/// block-start space as that border), flag it, and place the legend.
pub fn finish(subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size, border_top: Unit) void {
    subtree.items(.borders)[index].top = border_top;
    subtree.items(.intrinsic)[index].fieldset_legend = true;
    place(subtree, index, skip);
}

/// A relayout of fieldset block `index` at content width `content_w`: its legend is out
/// of flow (no relayout of the children reaches it), so it is laid out again here, and
/// the content box moves with the block-start space. An `auto` block size follows the
/// content (the caller); a specified one keeps its border box.
pub fn relayoutLegend(layout: *zss.Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, skip: Subtree.Size, content_w: Unit) void {
    const legend = legendOf(subtree, index, skip) orelse return;
    const relayout = @import("./relayout.zig");
    const border_top = subtree.items(.borders)[index].top;
    const before = blockStartSpace(subtree, index, skip, border_top);
    relayout.relayoutChild(layout, subtree, subtree_id, legend, content_w);
    const after = blockStartSpace(subtree, index, skip, border_top);
    if (after != before) {
        const bo = &subtree.items(.box_offsets)[index];
        const delta = after - before;
        bo.content_pos.y +|= delta;
        if (subtree.items(.intrinsic)[index].height_auto) {
            bo.border_size.h +|= delta;
        } else {
            bo.content_size.h = @max(0, bo.content_size.h -| delta);
        }
    }
    place(subtree, index, skip);
}

/// Painting (Blink `FieldsetPaintInfo`, horizontal-tb): the block-start outset of the
/// background and border of fieldset block `index` — half the legend's excess over the
/// block-start border — and the legend's border box (x and width from the fieldset's
/// border box left; its block extent is the cut-out's: from the border box top, the
/// larger of the legend's and the border's height). Null without a rendered legend.
pub const Paint = struct { outset_top: Unit, cut_x: Unit, cut_w: Unit, cut_h: Unit };

pub fn paintInfo(subtree: Subtree.View, index: Subtree.Size) ?Paint {
    if (!subtree.items(.intrinsic)[index].fieldset_legend) return null;
    const legend = legendOf(subtree, index, subtree.items(.skip)[index]) orelse return null;
    const fbo = subtree.items(.box_offsets)[index];
    const lbo = subtree.items(.box_offsets)[legend];
    const border_top = subtree.items(.borders)[index].top;
    const excess = lbo.border_size.h -| border_top;
    return .{
        .outset_top = if (excess > 0) @divTrunc(excess, 2) else 0,
        .cut_x = fbo.content_pos.x +| subtree.items(.offset)[legend].x +| lbo.border_pos.x,
        .cut_w = lbo.border_size.w,
        .cut_h = @max(lbo.border_size.h, border_top),
    };
}
