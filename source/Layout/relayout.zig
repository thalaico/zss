//! Relayout of an already generated block subtree at a new containing-block
//! inline size.
//!
//! Box generation lays a subtree out once, against the containing block it
//! saw. Some formatting contexts only learn a box's final containing block
//! later: a table cell's width is known after every cell of the table has
//! been measured (CSS 2.1 §17.5.2). Relayout recomputes the subtree from the
//! retained box tree and the specified-size facts stored on each block
//! (`Subtree.Block.intrinsic`, `percent_width`), without regenerating boxes:
//!
//! - width and inline margins per CSS 2.1 §10.3.3 (block-level, non-replaced,
//!   in normal flow): `auto` width fills the containing block minus margins,
//!   borders and padding; a fixed width keeps its used value; a percentage
//!   resolves against the new containing block; auto margins of a non-auto
//!   width share the remaining space.
//! - inline formatting contexts re-split their lines at the new width;
//! - flex, grid and table containers rerun their own algorithm;
//! - `auto` heights are recomputed bottom-up from the relaid children.
//!
//! Flex and grid items are sized by their container's algorithm, which
//! calls back into `resizeItem` / `relayoutChild` here, so every
//! formatting context relays out through the same rules.
//!
//! A BFC root whose formatting context has floats is relaid by `bfc.zig`.
//!
//! Known limits (documented, not approximated): padding percentages are not
//! re-resolved.
const std = @import("std");
const zss = @import("../zss.zig");
const Unit = zss.math.Unit;
const Layout = zss.Layout;
const BoxTree = zss.BoxTree;
const Subtree = BoxTree.Subtree;
const BoxGen = Layout.BoxGen;

const flow = @import("./flow.zig");
const solve = @import("./solve.zig");
const grid = @import("./grid.zig");
const markers = @import("./markers.zig");
const flex = @import("./flex.zig");
const table = @import("./table.zig");
const bfc = @import("./bfc.zig");
const multicol = @import("./multicol.zig");
const line_clamp = @import("./line_clamp.zig");
const inline_layout = @import("./inline.zig");
const replaced = @import("./replaced.zig");
const sizing = @import("./sizing.zig");

/// Used inline size and inline margins of a block-level box.
pub const InlineSize = struct {
    margin_left: Unit,
    margin_right: Unit,
    content_w: Unit,
};

/// The used width and inline margins of block `index` in a containing block
/// of inline size `cb_width`, per CSS 2.1 §10.3.3 (block-level, non-replaced,
/// in normal flow). Grid items with `justify-self: normal` resolve the same
/// way against their grid area (CSS Grid 1 §6.2, CSS Box Alignment 3 §6.1).
///
/// A `<box-size>` keyword of `width` (CSS Sizing 3 §3.2) is its length in this
/// containing block, and the width is then not `auto`: the auto margins take the
/// rest. Keywords of `min-width` / `max-width` become lengths first.
pub fn usedInlineSize(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, cb_width: Unit) InlineSize {
    return usedInlineSizeIn(layout, subtree, subtree_id, index, cb_width, cb_width);
}

/// `usedInlineSize` in `cb_width` of space, with percentages of the inline size
/// resolved against `percent_base`: the containing block's width when the space
/// is less (a box beside floats, `bfc.zig`).
pub fn usedInlineSizeIn(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, cb_width: Unit, percent_base: Unit) InlineSize {
    const env = layout.inputs.env;
    sizing.resolvePercentLimits(subtree, index, percent_base);
    const keyword_w = sizing.keywordInlineSize(layout, subtree, subtree_id, index, cb_width);
    const bo = subtree.items(.box_offsets)[index];
    const margins = subtree.items(.margins)[index];
    const flags = subtree.items(.intrinsic)[index];
    const edges = bo.border_size.w -| bo.content_size.w;

    // Start from the specified margins: the used margin at the containing block's
    // end (the right one, the left in `rtl`: `solve.inlineMargins`) of an
    // over-constrained block absorbed the old leftover space. Percentage margins
    // (stored as 0) keep their used value.
    const specified = subtree.items(.specified_margins)[index];
    // (A table's used end margin took the space its columns left: not kept. Not
    // done: a percentage end margin on a table, which is lost here.)
    const keep_end = flags.width == .auto and !table.isTable(layout, subtree_id, index);
    const keep_left = !flags.cb_rtl or keep_end;
    const keep_right = flags.cb_rtl or keep_end;
    var margin_left: Unit = if (flags.margin_start_auto) 0 else if (specified[0] != 0) specified[0] else if (keep_left) margins.left else 0;
    var margin_right: Unit = if (flags.margin_end_auto) 0 else if (specified[1] != 0) specified[1] else if (keep_right) margins.right else 0;
    // Percentage margins are of this containing block (CSS 2.1 §8.3).
    if (flags.percent_edges) if (percentInlineMargins(layout, subtree, index, percent_base)) |m| {
        if (m[0]) |v| margin_left = v;
        if (m[1]) |v| margin_right = v;
    };
    var content_w: Unit = switch (flags.width) {
        // (Limits that depend on the containing block or the content limit the
        // specified width anew: the width the box has was limited by the last.)
        // A width that fills the containing block (`width_fills_cb`) fills the new one.
        .fixed => if (flags.width_fills_cb)
            @max(0, cb_width -| edges -| margin_left -| margin_right)
        else if (flags.inlineLimitsVary() and flags.specified_inline_size >= 0) flags.specified_inline_size else bo.content_size.w,
        .percentage => blk: {
            const resolved: Unit = switch (subtree.items(.percent_width)[index]) {
                .percentage => |p| solve.percentage(p, percent_base),
                .calc => |c| solve.positiveCalc(env, c, percent_base).?,
            };
            break :blk @max(0, if (flags.border_box) resolved -| edges else resolved);
        },
        .auto => @max(0, cb_width -| edges -| margin_left -| margin_right),
        .min_content, .max_content, .fit_content, .stretch => keyword_w.?,
    };
    // CSS 2.1 §10.4: a width outside min/max-width is computed again with
    // the limit as the specified width — auto margins included.
    const clamped_w = solve.clampSize(content_w, subtree.items(.min_inline_size)[index], subtree.items(.max_inline_size)[index]);
    const clamped = clamped_w != content_w;
    content_w = clamped_w;
    if (flags.width != .auto or clamped) {
        // CSS 2.1 §10.3.3: auto margins take the remaining space (equally
        // when both are auto); with neither auto the end margin is ignored.
        const m = solve.inlineMargins(cb_width -| content_w -| edges, flags.margin_start_auto, flags.margin_end_auto, margin_left, margin_right, flags.cb_rtl);
        margin_left = m[0];
        margin_right = m[1];
    }
    return .{ .margin_left = margin_left, .margin_right = margin_right, .content_w = content_w };
}

/// A padding of the box in layout units when it depends on the containing block
/// (`base`: its width; null: a length, which stays as it is).
fn percentPadding(env: *const zss.Environment, value: zss.values.types.Padding, base: Unit) ?Unit {
    return switch (value) {
        .percentage => |p| solve.positivePercentage(p, base),
        .calc => |c| solve.positiveCalc(env, c, base).?,
        else => null,
    };
}

/// A margin of the box in layout units when it depends on the containing block.
fn percentMargin(env: *const zss.Environment, value: zss.values.types.Margin, base: Unit) ?Unit {
    return switch (value) {
        .percentage => |p| solve.percentage(p, base),
        .calc => |c| solve.calc(env, c, base).?,
        else => null,
    };
}

/// The start and end margins of block `index` that are percentages or math
/// functions, against `base` (null: a length or `auto`; null for both: none).
fn percentInlineMargins(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, base: Unit) ?[2]?Unit {
    const node = subtree.items(.node)[index] orelse return null;
    const h = layout.computer.committedValue(.box_gen, .horizontal_edges, node) orelse return null;
    const env = layout.inputs.env;
    return .{ percentMargin(env, h.margin_left, base), percentMargin(env, h.margin_right, base) };
}

/// The end margin of block `index` as specified, a percentage of `base` (its
/// containing block's width); an `auto` one is 0. (The used one may have taken the
/// space an over-constrained width left.)
/// The left margin of block `index` as specified (a percentage of `base`).
pub fn startMargin(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, base: Unit) Unit {
    if (subtree.items(.intrinsic)[index].percent_edges) if (percentInlineMargins(layout, subtree, index, base)) |m| if (m[0]) |v| return v;
    return subtree.items(.specified_margins)[index][0];
}

pub fn endMargin(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, base: Unit) Unit {
    if (subtree.items(.intrinsic)[index].percent_edges) if (percentInlineMargins(layout, subtree, index, base)) |m| if (m[1]) |v| return v;
    return subtree.items(.specified_margins)[index][1];
}

/// CSS 2.1 §8.3 and §8.4 (CSS Box 4 §5.1, §6.1): percentage margins and padding, in
/// both axes, are of the width of the containing block — the one block `index` is
/// laid out in now, not the one it was generated in: a shrink-to-fit container's
/// final width, a grid item's area (CSS Grid 2 §6.4), a flex container's content box
/// (CSS Flexbox 1 §4.2). The padding and the block-axis margins are written to the
/// box (its content box keeps its size; under `box-sizing: border-box` a fixed
/// width or height keeps its border box, and the stored limits follow), and so are
/// the margins (a relayout in flow solves the inline ones again with the width,
/// `usedInlineSizeIn`).
pub fn resolvePercentEdges(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, base: Unit) void {
    if (subtree.items(.type)[index] != .block) return;
    const flags = subtree.items(.intrinsic)[index];
    if (!flags.percent_edges) return;
    const node = subtree.items(.node)[index] orelse return;
    const h = layout.computer.committedValue(.box_gen, .horizontal_edges, node) orelse return;
    const v = layout.computer.committedValue(.box_gen, .vertical_edges, node) orelse return;
    const env = layout.inputs.env;
    const bo = &subtree.items(.box_offsets)[index];
    const b = subtree.items(.borders)[index];

    const old_edges_w = bo.border_size.w -| bo.content_size.w;
    const old_edges_h = bo.border_size.h -| bo.content_size.h;
    const old_pl = bo.content_pos.x -| b.left;
    const old_pt = bo.content_pos.y -| b.top;
    const pl = percentPadding(env, h.padding_left, base) orelse old_pl;
    const pr = percentPadding(env, h.padding_right, base) orelse (old_edges_w -| old_pl -| b.left -| b.right);
    const pt = percentPadding(env, v.padding_top, base) orelse old_pt;
    const pb = percentPadding(env, v.padding_bottom, base) orelse (old_edges_h -| old_pt -| b.top -| b.bottom);
    const edges_w = b.left +| pl +| pr +| b.right;
    const edges_h = b.top +| pt +| pb +| b.bottom;
    bo.content_pos = .{ .x = b.left +| pl, .y = b.top +| pt };
    if (edges_w != old_edges_w) {
        if (flags.border_box) borderBoxSizesAgain(layout, subtree, index, node, .inline_axis, edges_w);
        bo.border_size.w = bo.content_size.w +| edges_w;
    }
    if (edges_h != old_edges_h) {
        if (flags.border_box) borderBoxSizesAgain(layout, subtree, index, node, .block_axis, edges_h);
        bo.border_size.h = bo.content_size.h +| edges_h;
    }

    const margins = &subtree.items(.margins)[index];
    if (percentMargin(env, h.margin_left, base)) |m| {
        margins.left = m;
        bo.border_pos.x = m;
    }
    if (percentMargin(env, h.margin_right, base)) |m| margins.right = m;
    // The block-axis margins: the box's own (`block_margins`) and the used ones where
    // nothing collapsed into them.
    const own = &subtree.items(.block_margins)[index];
    if (!flags.margin_top_auto) if (percentMargin(env, v.margin_top, base)) |m| {
        if (bo.border_pos.y == own[0]) bo.border_pos.y = m;
        if (margins.top == own[0]) margins.top = m;
        own[0] = m;
    };
    if (!flags.margin_bottom_auto) if (percentMargin(env, v.margin_bottom, base)) |m| {
        if (margins.bottom == own[1]) margins.bottom = m;
        own[1] = m;
    };
}

/// Under `box-sizing: border-box` the stored content-box sizes of block `index` that
/// come from lengths — a fixed width or height and the limits — are those lengths
/// less its new edges (`edges`, borders and padding, in the axis).
fn borderBoxSizesAgain(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, node: zss.Environment.NodeId, axis: enum { inline_axis, block_axis }, edges: Unit) void {
    const flags = &subtree.items(.intrinsic)[index];
    const bo = &subtree.items(.box_offsets)[index];
    const less = struct {
        fn f(px: f32, e: Unit) Unit {
            return @max(0, solve.length(.px, px) -| e);
        }
    }.f;
    switch (axis) {
        .inline_axis => {
            const w = layout.computer.committedValue(.box_gen, .content_width, node) orelse return;
            const min = &subtree.items(.min_inline_size)[index];
            const max = &subtree.items(.max_inline_size)[index];
            if (w.min_width == .px) min.* = less(w.min_width.px, edges);
            if (w.max_width == .px) max.* = less(w.max_width.px, edges);
            if (w.width == .px and flags.width == .fixed and !flags.own_width_auto) {
                const content = less(w.width.px, edges);
                if (flags.specified_inline_size >= 0) flags.specified_inline_size = content;
                bo.content_size.w = solve.clampSize(content, min.*, max.*);
            }
        },
        .block_axis => {
            const h = layout.computer.committedValue(.box_gen, .content_height, node) orelse return;
            const min = &subtree.items(.min_block_size)[index];
            const max = &subtree.items(.max_block_size)[index];
            if (h.min_height == .px) min.* = less(h.min_height.px, edges);
            if (h.max_height == .px) max.* = less(h.max_height.px, edges);
            if (h.height == .px and !flags.height_auto) {
                const content = less(h.height.px, edges);
                if (flags.specified_block_size >= 0) flags.specified_block_size = content;
                bo.content_size.h = solve.clampSize(content, min.*, max.*);
            }
        },
    }
}

/// The border-box width a block `index` with a fixed `box-sizing: border-box` width
/// contributes: that width, or its borders and padding where they are wider (null:
/// the width is no length).
pub fn borderBoxFixedWidth(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, edges: Unit) ?Unit {
    const node = subtree.items(.node)[index] orelse return null;
    const w = layout.computer.committedValue(.box_gen, .content_width, node) orelse return null;
    if (w.width != .px) return null;
    return @max(solve.length(.px, w.width.px), edges);
}

/// The inline-axis borders and padding of block `index` with its percentage
/// padding resolved against zero (CSS Sizing 3 §5.2.1c: what it contributes to its
/// container's intrinsic sizes); null when no padding is a percentage.
pub fn contributionInlineEdges(layout: *Layout, subtree: Subtree.View, index: Subtree.Size) ?Unit {
    if (!subtree.items(.intrinsic)[index].percent_edges) return null;
    const node = subtree.items(.node)[index] orelse return null;
    const h = layout.computer.committedValue(.box_gen, .horizontal_edges, node) orelse return null;
    if (h.padding_left != .percentage and h.padding_left != .calc and h.padding_right != .percentage and h.padding_right != .calc) return null;
    const env = layout.inputs.env;
    const bo = subtree.items(.box_offsets)[index];
    const b = subtree.items(.borders)[index];
    const used_pl = bo.content_pos.x -| b.left;
    const used_pr = bo.border_size.w -| bo.content_size.w -| used_pl -| b.left -| b.right;
    const pl = percentPadding(env, h.padding_left, 0) orelse used_pl;
    const pr = percentPadding(env, h.padding_right, 0) orelse used_pr;
    return b.left +| pl +| pr +| b.right;
}

/// Relayout block `index` for a containing block of inline size `cb_width`:
/// its used width and margins, then its content. The content is only laid
/// out again when the content box width changed (it depends on nothing
/// else that a relayout can change).
pub fn relayoutBlock(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, cb_width: Unit) void {
    relayoutBlockIn(layout, subtree, subtree_id, index, cb_width, cb_width);
}

/// `relayoutBlock` in `cb_width` of space, percentages against `percent_base`
/// (`usedInlineSizeIn`).
pub fn relayoutBlockIn(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, cb_width: Unit, percent_base: Unit) void {
    resolvePercentEdges(layout, subtree, index, percent_base);
    // The width the block is laid out in now (`reuse.tryReuse` compares the one of
    // the layout before with the one generation gives; `reuse.checkWidths`): -2, no
    // width generation gives, when the percentages are of another one.
    subtree.items(.containing_block)[index][0] = if (cb_width == percent_base) cb_width else -2;
    const used = usedInlineSizeIn(layout, subtree, subtree_id, index, cb_width, percent_base);
    const bo = &subtree.items(.box_offsets)[index];
    const margins = &subtree.items(.margins)[index];
    const edges = bo.border_size.w -| bo.content_size.w;
    const own_flags = &subtree.items(.intrinsic)[index];
    const changed = used.content_w != bo.content_size.w or own_flags.content_width_stale;
    own_flags.content_width_stale = false;
    margins.left = used.margin_left;
    margins.right = used.margin_right;
    bo.border_pos.x = used.margin_left;
    bo.border_size.w = used.content_w +| edges;
    bo.content_size.w = used.content_w;

    if (changed) relayoutContent(layout, subtree, subtree_id, index, used.content_w);
    // A table's width is its columns' (`table.relayoutTable`), not the one solved
    // above for an `auto` width: §10.3.3 is solved again with it (as
    // `table.layoutTable` does at generation; not done: legacy `text-align`
    // alignment, which no relayout redoes).
    if (bo.content_size.w != used.content_w and table.isTable(layout, subtree_id, index)) {
        const flags = subtree.items(.intrinsic)[index];
        const m = solve.inlineMargins(cb_width -| bo.border_size.w, flags.margin_start_auto, flags.margin_end_auto, margins.left, margins.right, flags.cb_rtl);
        margins.left = m[0];
        margins.right = m[1];
        bo.border_pos.x = margins.left;
    }
}

/// Relayout in-flow child `index` (a block, an anonymous inline formatting
/// context or a subtree proxy) for a containing block of inline size
/// `cb_width`.
pub fn relayoutChild(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, cb_width: Unit) void {
    switch (subtree.items(.type)[index]) {
        .block => relayoutBlock(layout, subtree, subtree_id, index, cb_width),
        .ifc_container => |ifc_id| relayoutIfc(layout, subtree, subtree_id, index, ifc_id, cb_width),
        .subtree_proxy => |child_id| {
            // The root of the child subtree is a block or, for the lines of
            // a shrink-to-fit block, an inline formatting context.
            const child_subtree = layout.box_tree.ptr.getSubtree(child_id).view();
            relayoutChild(layout, child_subtree, child_id, 0, cb_width);
            syncProxy(subtree, index, child_subtree);
        },
    }
}

/// Give flex or grid item `index` the border-box inline size `border_w`
/// chosen by its container's sizing algorithm, and lay out its content at
/// that size.
pub fn resizeItem(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, border_w: Unit) void {
    switch (subtree.items(.type)[index]) {
        .block => {
            const bo = &subtree.items(.box_offsets)[index];
            const flags = &subtree.items(.intrinsic)[index];
            if (bo.border_size.w == border_w and !flags.content_width_stale) return;
            flags.content_width_stale = false;
            const content_w = @max(0, border_w -| (bo.border_size.w -| bo.content_size.w));
            bo.border_size.w = border_w;
            bo.content_size.w = content_w;
            relayoutContent(layout, subtree, subtree_id, index, content_w);
        },
        .ifc_container => |ifc_id| {
            if (subtree.items(.box_offsets)[index].border_size.w == border_w) return;
            relayoutIfc(layout, subtree, subtree_id, index, ifc_id, border_w);
        },
        .subtree_proxy => |child_id| {
            const child_subtree = layout.box_tree.ptr.getSubtree(child_id).view();
            resizeItem(layout, child_subtree, child_id, 0, border_w);
            syncProxy(subtree, index, child_subtree);
        },
    }
}

/// Re-split the lines of the inline formatting context at child `index` for
/// a content width of `width`.
fn relayoutIfc(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, ifc_id: BoxTree.InlineFormattingContext.Id, width: Unit) void {
    const ifc = layout.box_tree.ptr.getIfc(ifc_id);
    // The atomic inlines were sized in the width the lines had (CSS 2.1 §10.3.9).
    if (subtree.items(.box_offsets)[index].content_size.w != width) inline_layout.resizeInlineBlocks(layout, subtree, subtree_id, ifc, width);
    ifc.line_boxes.clearRetainingCapacity();
    const result = inline_layout.splitIntoLineBoxes(layout, subtree, ifc, width, null) catch return;
    // The longest line box (what intrinsic widths and shrink-to-fit read), as at
    // generation (`inline.zig`).
    ifc.longest_line_box_length = result.longest_line_box_length;
    // CSS 2.1 §9.2.2.1: an IFC with no visible content (inter-element white
    // space) contributes no height — the same rule inline.endMode applies at
    // generation.
    const height: Unit = if (ifc.has_visible_content) result.height else 0;
    const bo = &subtree.items(.box_offsets)[index];
    bo.border_size = .{ .w = width, .h = height };
    bo.content_size = .{ .w = width, .h = height };
}

/// A subtree proxy's box is its child subtree root's border box.
fn syncProxy(subtree: Subtree.View, index: Subtree.Size, child_subtree: Subtree.View) void {
    const root_bo = child_subtree.items(.box_offsets)[0];
    const proxy_bo = &subtree.items(.box_offsets)[index];
    proxy_bo.border_size = root_bo.border_size;
    proxy_bo.content_size = root_bo.border_size;
}

/// Relayout the content of block `index`, whose content box is now
/// `content_w` wide, and recompute its auto height.
pub fn relayoutContent(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, content_w: Unit) void {
    const ratio = subtree.items(.intrinsic)[index].ratio;
    if (ratio.none() or subtree.items(.intrinsic)[index].replaced_auto_height) {
        relayoutContentAuto(layout, subtree, subtree_id, index, content_w);
        return;
    }
    // A ratio-dependent height follows the new width (CSS Sizing 4 §4.2). It is
    // definite for the children's percentage heights, which resolve against it
    // before the content is laid out, as at box generation (`settleRatioBlockSize`).
    const edges_w = subtree.items(.box_offsets)[index].border_size.w -| subtree.items(.box_offsets)[index].content_size.w;
    const edges_h = subtree.items(.box_offsets)[index].border_size.h -| subtree.items(.box_offsets)[index].content_size.h;
    const min_h = subtree.items(.min_block_size)[index];
    const max_h = subtree.items(.max_block_size)[index];
    const from_width = ratio.usedBlockSize(content_w, edges_w, edges_h, 0, min_h, max_h);
    if (from_width != subtree.items(.box_offsets)[index].content_size.h) {
        setContentHeight(subtree, index, from_width);
        resolvePercentHeights(layout, subtree, subtree_id, index);
    }
    relayoutContentAuto(layout, subtree, subtree_id, index, content_w);
    // The content's height, just computed, is its automatic minimum (§4.3).
    const used = ratio.usedBlockSize(content_w, edges_w, edges_h, subtree.items(.box_offsets)[index].content_size.h, min_h, max_h);
    setContentHeight(subtree, index, used);
    if (used != from_width) resolvePercentHeights(layout, subtree, subtree_id, index);
}

fn relayoutContentAuto(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, content_w: Unit) void {
    const box_tree = layout.box_tree.ptr;
    const bo = &subtree.items(.box_offsets)[index];
    const skip = subtree.items(.skip)[index];
    // An `auto` height, or a percentage one that computes to `auto` (CSS 2.1 §10.5),
    // is the content's.
    const height_auto = takesContentHeight(subtree.items(.intrinsic)[index]);

    // A replaced element has no content to lay out; its ratio-derived height follows
    // the new width (CSS 2.1 §10.6.2).
    if (subtree.items(.intrinsic)[index].replaced_auto_height) {
        if (subtree.items(.node)[index]) |node| {
            setContentHeight(subtree, index, replaced.heightForWidth(layout.inputs.env, node, subtree.items(.intrinsic)[index], content_w, subtree.items(.min_block_size)[index], subtree.items(.max_block_size)[index], subtree.items(.intrinsic)[index].ratio, .ofBox(bo.*)));
        }
        return;
    }
    // (One of a height of its own: nothing follows the width.)
    if (subtree.items(.node)[index]) |node| {
        if (layout.inputs.env.getNodeProperty(.replaced, node) == .object) return;
    }

    if (table.relayoutTable(layout, subtree, subtree_id, index, content_w)) |height| {
        setContentHeight(subtree, index, height);
        return;
    }

    if (layout.box_tree.ptr.grid_containers.getPtr(.{ .subtree_id = subtree_id, .block_idx = index })) |info| {
        const container_height: ?Unit = if (height_auto) null else bo.content_size.h;
        const height = grid.layoutGrid(layout, subtree, subtree_id, index, skip, content_w, container_height, info);
        contentLaidOut(subtree, index, height);
        if (height_auto) setAutoHeight(subtree, index, height);
        return;
    }

    if (layout.box_tree.ptr.flex_containers.getPtr(.{ .subtree_id = subtree_id, .block_idx = index })) |info| {
        // The flex algorithm sizes each item and lays out its content at
        // the size it was given (`resizeItem`).
        const container_height: ?Unit = if (height_auto) null else bo.content_size.h;
        const height = flex.layoutFlex(layout, subtree, subtree_id, index, skip, content_w, container_height, subtree.items(.min_block_size)[index], subtree.items(.max_block_size)[index], info);
        contentLaidOut(subtree, index, height);
        if (height_auto) setAutoHeight(subtree, index, height);
        return;
    }

    // A fieldset's rendered legend, and the content box below it (HTML §15.3.12).
    if (subtree.items(.intrinsic)[index].fieldset_legend) @import("./fieldset.zig").relayoutLegend(layout, subtree, subtree_id, index, skip, content_w);

    // A multicol container (CSS Multi-column 1, `multicol.zig`): its children at the
    // column width, in one strip, cut into columns.
    if (subtree.items(.intrinsic)[index].multicol) if (subtree.items(.node)[index]) |node| if (multicol.styleOf(layout, node)) |m| {
        const cols = multicol.columns(layout.inputs.env, m.multicol, m.gap, m.basis, content_w);
        var child = index + 1;
        while (child < index + skip) : (child += subtree.items(.skip)[child]) {
            if (subtree.items(.out_of_flow)[child]) continue;
            relayoutChild(layout, subtree, subtree_id, child, cols.width);
        }
        const strip_end = if (subtree.items(.bfc_floats)[index]) parts: {
            const parts = bfc.layoutBfcParts(layout, subtree, subtree_id, index, skip, cols.width);
            break :parts @max(parts.content, parts.floats);
        } else flow.offsetChildBlocks(subtree, index, skip, cols.width, 1, box_tree).auto_height;
        const height = multicol.layOut(layout, subtree, index, skip, cols, strip_end, if (height_auto) null else bo.content_size.h, subtree.items(.max_block_size)[index]);
        contentLaidOut(subtree, index, height);
        flow.setContentExtent(subtree, index, height);
        if (height_auto) setAutoHeight(subtree, index, height);
        return;
    };

    // A formatting context with floats is laid out top-down (bfc.zig).
    if (subtree.items(.bfc_floats)[index]) {
        const parts = bfc.layoutBfcParts(layout, subtree, subtree_id, index, skip, content_w);
        var height = @max(@max(parts.content, parts.floats), markers.place(layout, subtree, index, skip, subtree.items(.box_offsets)[index].content_pos.x, subtree.items(.box_offsets)[index].border_size.w, null));
        const clamp_lines = subtree.items(.intrinsic)[index].line_clamp;
        if (clamp_lines != 0) if (line_clamp.clamp(layout, subtree, index, line_clamp.stored(subtree, index), clamp_lines, false)) |h| {
            height = @max(h, parts.floats);
        };
        contentLaidOut(subtree, index, height);
        flow.setContentExtent(subtree, index, height);
        if (height_auto) setContentHeight(subtree, index, height);
        return;
    }

    // Flow: each child against this content box.
    var child = index + 1;
    while (child < index + skip) : (child += subtree.items(.skip)[child]) {
        if (subtree.items(.out_of_flow)[child]) continue;
        relayoutChild(layout, subtree, subtree_id, child, content_w);
    }

    // Vertical positions and the auto height (CSS 2.1 §10.6.3). A BFC root's
    // first child margin cannot escape (§8.3.1).
    const parent_edge = positioningEdge(subtree, index);
    const bfc_root = subtree.items(.is_bfc)[index] or subtree.items(.out_of_flow)[index];
    var result = flow.offsetChildBlocks(subtree, index, skip, content_w, parent_edge, box_tree);
    // A line-clamp container: its content ends at the clamp point (CSS Overflow 4 §5.1.1).
    const clamp_lines = subtree.items(.intrinsic)[index].line_clamp;
    if (clamp_lines != 0) if (line_clamp.clamp(layout, subtree, index, line_clamp.stored(subtree, index), clamp_lines, true)) |h| {
        contentLaidOut(subtree, index, h);
        if (height_auto) setAutoHeight(subtree, index, h);
        return;
    };
    // An outside list marker (CSS Lists 3 §3.5), against the new first line.
    const marker_floor = markers.place(layout, subtree, index, skip, subtree.items(.box_offsets)[index].content_pos.x, subtree.items(.box_offsets)[index].border_size.w, &result);
    const end_edges = bo.border_size.h -| bo.content_pos.y -| bo.content_size.h;
    const auto_height = @max(flow.autoHeight(bfc_root, height_auto, end_edges, result), marker_floor);
    contentLaidOut(subtree, index, auto_height);
    if (!height_auto) {
        flow.setContentExtent(subtree, index, auto_height);
        return;
    }
    // The last child's bottom margin collapses with this block's (§8.3.1): it is
    // not part of the content, and neither for content alignment.
    if (marker_floor == 0 and flow.collapsesBottomMargin(bfc_root, subtree.items(.intrinsic)[index].ratio.none(), end_edges, result, subtree.items(.min_block_size)[index], subtree.items(.max_block_size)[index])) {
        setContentHeight(subtree, index, result.content_end);
        flow.setContentExtent(subtree, index, result.content_end);
        subtree.items(.margins)[index].bottom = result.trailing.with(subtree.items(.block_margins)[index][1]).sum();
        return;
    }
    flow.setContentExtent(subtree, index, auto_height);
    setAutoHeight(subtree, index, auto_height);
}

/// Whether block `flags`' `height` resolves against its containing block's height: a
/// percentage, or a math function with one (CSS 2.1 §10.5).
pub fn hasPercentHeight(flags: Subtree.IntrinsicFlags) bool {
    return flags.height_percentage != null or flags.height_calc_percentage;
}

/// The `height` of block `index` against a containing block `base` high (CSS 2.1
/// §10.5), not yet clamped by its limits and of the box `box-sizing` names; null
/// when it does not depend on the containing block's height.
pub fn percentHeightAgainst(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, base: Unit) ?Unit {
    const flags = subtree.items(.intrinsic)[index];
    if (flags.height_percentage) |p| return solve.positivePercentage(p, base);
    if (!flags.height_calc_percentage) return null;
    const node = subtree.items(.node)[index] orelse return null;
    const heights = layout.computer.committedValue(.box_gen, .content_height, node) orelse return null;
    return switch (heights.height) {
        .calc => |c| solve.positiveCalc(layout.inputs.env, layout.computer.fontBasisForNode(.box_gen, node).calc(c), base),
        else => null,
    };
}

/// Whether block `flags`' height is its content's: `auto`, or a percentage that
/// computes to `auto` (CSS 2.1 §10.5).
pub fn takesContentHeight(flags: Subtree.IntrinsicFlags) bool {
    return flags.height_auto or flags.percent_height_auto;
}

/// The content of block `index` was laid out and is `content_height` high: the
/// content keywords of `min-height` / `max-height` (CSS Sizing 3 §3.2) are that
/// height, and a specified height is limited by them anew.
fn contentLaidOut(subtree: Subtree.View, index: Subtree.Size, content_height: Unit) void {
    const flags = subtree.items(.intrinsic)[index];
    if (!flags.min_height_keyword.intrinsic() and !flags.max_height_keyword.intrinsic()) return;
    sizing.updateBlockLimits(subtree, index, content_height);
    if (!flags.height_auto and flags.specified_block_size >= 0) {
        setContentHeight(subtree, index, solve.clampSize(flags.specified_block_size, subtree.items(.min_block_size)[index], subtree.items(.max_block_size)[index]));
    }
}

/// Whether the children of block `index` are laid out by an algorithm of their own
/// (flex, grid, table, floats) rather than as normal flow.
fn laysOutItsOwnChildren(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) bool {
    return layout.box_tree.ptr.grid_containers.contains(.{ .subtree_id = subtree_id, .block_idx = index }) or
        layout.box_tree.ptr.flex_containers.contains(.{ .subtree_id = subtree_id, .block_idx = index }) or
        subtree.items(.bfc_floats)[index] or table.isTable(layout, subtree_id, index);
}

/// CSS 2.1 §10.7: the `min-height` / `max-height` of block `index`
/// (`relative_height_limits`) against the containing block height `base` — 0 / `none`
/// for a percentage while it is null — as content-box limits.
pub fn resolveHeightLimits(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, base: ?Unit) void {
    const node = subtree.items(.node)[index] orelse return;
    const ch = layout.computer.committedValue(.box_gen, .content_height, node) orelse return;
    const env = layout.inputs.env;
    const flags = subtree.items(.intrinsic)[index];
    const bo = subtree.items(.box_offsets)[index];
    const edges: Unit = if (flags.border_box) bo.border_size.h -| bo.content_size.h else 0;
    switch (ch.min_height) {
        .percentage => |p| subtree.items(.min_block_size)[index] = if (base) |b| @max(0, solve.positivePercentage(p, b) -| edges) else 0,
        .calc => |c| if (solve.calcHasPercentage(env, c)) {
            subtree.items(.min_block_size)[index] = if (solve.positiveCalc(env, c, base)) |v| @max(0, v -| edges) else 0;
        },
        else => {},
    }
    switch (ch.max_height) {
        .percentage => |p| subtree.items(.max_block_size)[index] = if (base) |b| @max(0, solve.positivePercentage(p, b) -| edges) else std.math.maxInt(Unit),
        .calc => |c| if (solve.calcHasPercentage(env, c)) {
            subtree.items(.max_block_size)[index] = if (solve.positiveCalc(env, c, base)) |v| @max(0, v -| edges) else std.math.maxInt(Unit);
        },
        else => {},
    }
}

/// Block `index`, whose height is not a percentage, got new `min-height` /
/// `max-height` limits: an `auto` height is its content's within them (a flex or grid
/// container lays its items out in it), a length is limited by them.
pub fn limitsChanged(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) void {
    const flags = subtree.items(.intrinsic)[index];
    const w = subtree.items(.box_offsets)[index].content_size.w;
    if (flags.height_auto) return relayoutContentAuto(layout, subtree, subtree_id, index, w);
    if (flags.specified_block_size < 0) return;
    const h = solve.clampSize(flags.specified_block_size, subtree.items(.min_block_size)[index], subtree.items(.max_block_size)[index]);
    if (h == subtree.items(.box_offsets)[index].content_size.h) return;
    setContentHeight(subtree, index, h);
    contentHeightBecameDefinite(layout, subtree, subtree_id, index);
}

/// The content height of block `index` has become definite (a flexed or stretched
/// flex item, CSS Flexbox §9.8 and §9.4 step 11): its in-flow block children's
/// percentage heights resolve against it (CSS 2.1 §10.5) and the children are
/// positioned again. A child that is a flex, grid or table container, or has floats, lays
/// its own children out for the height it got. Items of such a container as `index`
/// itself are not resolved.
pub fn resolvePercentHeights(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) void {
    if (laysOutItsOwnChildren(layout, subtree, subtree_id, index)) return;
    const skip = subtree.items(.skip)[index];
    const bo = subtree.items(.box_offsets)[index];
    var any = false;
    var child = index + 1;
    while (child < index + skip) : (child += subtree.items(.skip)[child]) {
        if (subtree.items(.out_of_flow)[child] or subtree.items(.type)[child] != .block) continue;
        const flags = subtree.items(.intrinsic)[child];
        if (flags.relative_height_limits) {
            // CSS 2.1 §10.7: percentage limits of the height that is definite now.
            resolveHeightLimits(layout, subtree, child, bo.content_size.h);
            if (!hasPercentHeight(flags)) {
                any = true;
                limitsChanged(layout, subtree, subtree_id, child);
                continue;
            }
        }
        const resolved = percentHeightAgainst(layout, subtree, child, bo.content_size.h) orelse continue;
        any = true;
        subtree.items(.intrinsic)[child].percent_height_auto = false;
        const cbo = subtree.items(.box_offsets)[child];
        const content = if (flags.border_box) @max(0, resolved -| (cbo.border_size.h -| cbo.content_size.h)) else resolved;
        setContentHeight(subtree, child, solve.clampSize(content, subtree.items(.min_block_size)[child], subtree.items(.max_block_size)[child]));
        if (laysOutItsOwnChildren(layout, subtree, subtree_id, child)) {
            relayoutContentAuto(layout, subtree, subtree_id, child, cbo.content_size.w);
        } else resolvePercentHeights(layout, subtree, subtree_id, child);
    }
    if (any) {
        _ = flow.offsetChildBlocks(subtree, index, skip, bo.content_size.w, positioningEdge(subtree, index), layout.box_tree.ptr);
        flow.alignBlockContent(subtree, index);
    }
}

/// Block `index` got a definite content height from the grid it is an item of (a
/// stretched item, or a percentage height resolved against its grid area): what
/// depends on that height inside it is laid out for it. A flex or grid container
/// lays its items out again in the definite height; any other block resolves its
/// children's percentage heights.
pub fn contentHeightBecameDefinite(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) void {
    if (isFlexOrGridContainer(layout, subtree_id, index)) return layOutInDefiniteHeight(layout, subtree, subtree_id, index);
    resolvePercentHeights(layout, subtree, subtree_id, index);
    flow.alignBlockContent(subtree, index);
}

/// Block `index` keeps the content height it has, which is definite now (a flex
/// item whose flexed or stretched size equals its content's, CSS Flexbox §9.8 and
/// §9.4 step 11): its children's percentage heights resolve against it, and a flex
/// or grid container lays its items out in it — its own flexed items' sizes and
/// stretched items' sizes become definite in turn (measured against Chromium:
/// `height: 100%` in a `flex: 1 0 0%` item of a column flex container that is a
/// stretched grid item resolves).
///
/// A container is laid out again only when that can change something
/// (`definiteHeightMatters`): every nested container laid out twice per layout of
/// its parent made a chain of them exponential in its depth.
pub fn contentHeightNowDefinite(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) void {
    if (isFlexOrGridContainer(layout, subtree_id, index)) {
        if (definiteHeightMatters(layout, subtree, subtree_id, index)) layOutInDefiniteHeight(layout, subtree, subtree_id, index);
        return;
    }
    resolvePercentHeights(layout, subtree, subtree_id, index);
}

/// Whether flex or grid container `index`, laid out with an indefinite height,
/// lays its items out differently in the same height taken as definite. With the
/// height equal to its content's there is no free space to distribute, so only
/// what resolves against the height changes:
/// - a grid: percentage or flexible rows, `repeat(auto-fill | auto-fit)` rows and a
///   percentage row gap (its items are sized in their grid areas, which are
///   definite either way — CSS Grid 2 §6.2, §7.2.1);
/// - a row flex container: an item's percentage height, or a percentage gap (its
///   stretched items are definite either way, CSS Flexbox §9.8 rule 3);
/// - a column flex container: also a percentage flex basis, and what the items'
///   post-flexing sizes — definite now (§9.8 rule 2) — resolve: a percentage height
///   of an item's child, or the same question for an item that is a container.
pub fn definiteHeightMatters(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) bool {
    const key: BoxGen.GridContainerKey = .{ .subtree_id = subtree_id, .block_idx = index };
    if (layout.box_tree.ptr.grid_containers.getPtr(key)) |info| return grid.rowsDependOnHeight(info);
    const info = layout.box_tree.ptr.flex_containers.getPtr(.{ .subtree_id = subtree_id, .block_idx = index }) orelse return false;
    if (gapIsPercentage(info.row_gap) or gapIsPercentage(info.column_gap)) return true;
    const column = info.isColumn();
    const skip = subtree.items(.skip)[index];
    var child = index + 1;
    while (child < index + skip) : (child += subtree.items(.skip)[child]) {
        if (subtree.items(.out_of_flow)[child] or subtree.items(.type)[child] != .block) continue;
        if (hasPercentHeight(subtree.items(.intrinsic)[child])) return true;
        if (!column) continue;
        if (flex.basisDependsOnMainSize(layout, subtree, child)) return true;
        if (isFlexOrGridContainer(layout, subtree_id, child)) {
            if (definiteHeightMatters(layout, subtree, subtree_id, child)) return true;
        } else if (!laysOutItsOwnChildren(layout, subtree, subtree_id, child) and hasPercentHeightChild(subtree, child)) return true;
    }
    return false;
}

fn gapIsPercentage(gap: zss.values.types.Gap) bool {
    return gap == .percentage or gap == .calc;
}

/// Whether an in-flow block child of block `index` has a percentage height.
fn hasPercentHeightChild(subtree: Subtree.View, index: Subtree.Size) bool {
    const skip = subtree.items(.skip)[index];
    var child = index + 1;
    while (child < index + skip) : (child += subtree.items(.skip)[child]) {
        if (subtree.items(.out_of_flow)[child] or subtree.items(.type)[child] != .block) continue;
        if (hasPercentHeight(subtree.items(.intrinsic)[child])) return true;
    }
    return false;
}

pub fn isFlexOrGridContainer(layout: *Layout, subtree_id: Subtree.Id, index: Subtree.Size) bool {
    return layout.box_tree.ptr.grid_containers.contains(.{ .subtree_id = subtree_id, .block_idx = index }) or
        layout.box_tree.ptr.flex_containers.contains(.{ .subtree_id = subtree_id, .block_idx = index });
}

/// Flex or grid container `index` lays its items out again in its current content
/// height, as a definite one.
fn layOutInDefiniteHeight(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) void {
    // `relayoutContentAuto` gives a container its definite height only when the
    // height is not `auto`.
    const height = subtree.items(.box_offsets)[index].content_size.h;
    const was_auto = subtree.items(.intrinsic)[index].height_auto;
    const was_percent_auto = subtree.items(.intrinsic)[index].percent_height_auto;
    subtree.items(.intrinsic)[index].height_auto = false;
    subtree.items(.intrinsic)[index].percent_height_auto = false;
    relayoutContentAuto(layout, subtree, subtree_id, index, subtree.items(.box_offsets)[index].content_size.w);
    subtree.items(.intrinsic)[index].height_auto = was_auto;
    subtree.items(.intrinsic)[index].percent_height_auto = was_percent_auto;
    setContentHeight(subtree, index, height);
}

/// Block `index` has a height that depends on a base not known (again): a grid item
/// with a percentage height, or a math function with one, before its rows are
/// sized. It takes its content's height, as `auto` does (CSS 2.1 §10.5), at its
/// current width.
pub fn heightAsAuto(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) void {
    unresolvePercentHeights(layout, subtree, subtree_id, index);
    subtree.items(.intrinsic)[index].height_auto = true;
    relayoutContent(layout, subtree, subtree_id, index, subtree.items(.box_offsets)[index].content_size.w);
    subtree.items(.intrinsic)[index].height_auto = false;
}

/// The inverse: block `index` is measured for its natural height again, so the
/// percentage heights of its children that `resolvePercentHeights` made definite
/// are `auto` and take their content's height.
pub fn unresolvePercentHeights(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) void {
    if (laysOutItsOwnChildren(layout, subtree, subtree_id, index)) return;
    const skip = subtree.items(.skip)[index];
    var child = index + 1;
    while (child < index + skip) : (child += subtree.items(.skip)[child]) {
        if (subtree.items(.out_of_flow)[child] or subtree.items(.type)[child] != .block) continue;
        const flags = subtree.items(.intrinsic)[child];
        if (flags.relative_height_limits) {
            resolveHeightLimits(layout, subtree, child, null);
            if (!hasPercentHeight(flags)) {
                limitsChanged(layout, subtree, subtree_id, child);
                continue;
            }
        }
        if (!hasPercentHeight(flags)) continue;
        unresolvePercentHeights(layout, subtree, subtree_id, child);
        // Its percentage computes to `auto` until a definite height resolves it.
        subtree.items(.intrinsic)[child].percent_height_auto = true;
        relayoutContentAuto(layout, subtree, subtree_id, child, subtree.items(.box_offsets)[child].content_size.w);
    }
}

/// border_block_start + padding_block_start of block `index`, as `offsetChildBlocks`
/// takes it: a BFC root's first child margin cannot escape (CSS 2.1 §8.3.1).
pub fn positioningEdge(subtree: Subtree.View, index: Subtree.Size) Unit {
    const edge = subtree.items(.box_offsets)[index].content_pos.y;
    const bfc_root = subtree.items(.is_bfc)[index] or subtree.items(.out_of_flow)[index];
    return if (bfc_root and edge == 0) 1 else edge;
}

/// Set an `auto` content height, limited by `min-height` / `max-height`
/// (CSS 2.1 §10.7); a relayout recomputes the height from the content.
pub fn setAutoHeight(subtree: Subtree.View, index: Subtree.Size, content_height: Unit) void {
    // Size containment on the block axis: the height of a box without content, or its
    // explicit intrinsic height (CSS Sizing 4 §5.2).
    const flags = subtree.items(.intrinsic)[index];
    const height = if (flags.list_box_rows != 0) flow.listBoxHeight(subtree, index, subtree.items(.skip)[index], flags) else if (flags.contain == .size) flow.containedHeight(flags, content_height) else content_height;
    setContentHeight(subtree, index, solve.clampSize(height, subtree.items(.min_block_size)[index], subtree.items(.max_block_size)[index]));
}

/// The border-box inline size `border_w` of a box whose width was shrunk to fit or
/// stretched, limited by `min-width` / `max-width` (CSS 2.1 §10.4; the stored limits
/// are of the content box).
pub fn clampBorderInlineSize(subtree: Subtree.View, index: Subtree.Size, border_w: Unit) Unit {
    const bo = subtree.items(.box_offsets)[index];
    const edges = bo.border_size.w -| bo.content_size.w;
    const content = @max(0, border_w -| edges);
    return solve.clampSize(content, subtree.items(.min_inline_size)[index], subtree.items(.max_inline_size)[index]) +| edges;
}

/// Set the content height of block `index`, keeping its block-axis edges.
pub fn setContentHeight(subtree: Subtree.View, index: Subtree.Size, height: Unit) void {
    const bo = &subtree.items(.box_offsets)[index];
    const top = bo.content_pos.y;
    const bottom = bo.border_size.h -| bo.content_pos.y -| bo.content_size.h;
    bo.content_size.h = height;
    bo.border_size.h = top +| height +| bottom;
    flow.alignBlockContent(subtree, index);
}
