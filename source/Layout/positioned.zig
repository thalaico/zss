//! Absolutely positioned boxes (CSS 2.1 §10.1, §10.3.7, §10.6.4; CSS
//! Position 3 §4): their final size and position, once every box is laid
//! out and every containing block has its size.
//!
//! Box generation lays an absolutely positioned box out like a block in
//! normal flow (its children in tree order), sized against its containing
//! block's padding width, and records its static position — where its
//! margin box would be in flow — as its `offset` (`flow.offsetChildBlocks`).
//! This pass walks the box tree the way the renderer does — the same
//! origins, the same containing-block origin for out-of-flow boxes (the
//! padding box of the nearest positioned ancestor) — and for each
//! out-of-flow box:
//!   - gives an auto width its used value: stretched between `left` and
//!     `right` when both are set, else shrink-to-fit (§10.3.7);
//!   - gives an auto height the space between `top` and `bottom` when both
//!     are set (§10.6.4);
//!   - places the margin box: `left`, else `right` from the containing
//!     block's right padding edge, else the static position; likewise
//!     vertically. `position: fixed` boxes use the viewport, or the padding
//!     box of the nearest transformed ancestor (CSS Transforms 1 §2: a
//!     transform establishes a containing block for all descendants).
//! The position is written as `insets` relative to the containing-block
//! origin the renderer uses for the box (cb_origin + insets + border_pos).

const std = @import("std");

const zss = @import("../zss.zig");
const math = zss.math;
const Unit = math.Unit;
const Layout = zss.Layout;
const BoxTree = zss.BoxTree;
const Subtree = BoxTree.Subtree;
const types = zss.values.types;

const flex = @import("./flex.zig");
const flow = @import("./flow.zig");
const solve = @import("./solve.zig");
const intrinsic = @import("./intrinsic.zig");
const sizing = @import("./sizing.zig");
const relayout = @import("./relayout.zig");

const Cb = struct {
    /// Padding-box origin, in the renderer's coordinates.
    origin: math.Vector,
    /// Padding-box size.
    size: math.Size,
    /// Where the containing block starts right of `origin` (which is where the
    /// renderer places the out-of-flow boxes from): the inline-start scrollbar gutter
    /// of a scroll container, or the viewport's (CSS Overflow 3 §5.2). `size` leaves
    /// the gutters out.
    start: Unit = 0,
};

pub fn run(layout: *Layout) void {
    const box_tree = layout.box_tree.ptr;
    if (box_tree.subtrees.items.len == 0) return;
    const cv = layout.containingViewport();
    const viewport: Cb = .{ .origin = .{ .x = 0, .y = 0 }, .size = cv.size, .start = cv.x };
    const root_id: Subtree.Id = @enumFromInt(0);
    const view = box_tree.getSubtree(root_id).view();
    if (view.len == 0) return;
    var it: Subtree.Iterator = .{ .current = 0, .end = view.items(.skip)[0] };
    while (it.next(view)) |index| visit(layout, view, root_id, index, null, .{ .x = 0, .y = 0 }, viewport, viewport);
}

fn visit(
    layout: *Layout,
    view: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    /// The block `index` is a child of, when it is in the same subtree.
    parent: ?Subtree.Size,
    parent_content: math.Vector,
    cb: Cb,
    /// The containing block of a `position: fixed` box here.
    viewport: Cb,
) void {
    // A range taken over from the previous layout (`reuse.zig`): its out-of-flow
    // boxes have their containing blocks in it, and with them the sizes and places
    // that layout gave them. They are not placed again: `place` starts from the
    // state box generation leaves (used margins, sizes), which a placed box no
    // longer has. A range laid out again at another width since is no layout of
    // the document then: `reuse.checkWidths` makes the layout stale.
    const taken = &layout.reuse_state.range_roots;
    if (layout.reuse_state.active and taken.count() != 0 and taken.contains(.{ .subtree = subtree_id, .index = index })) return;
    const block_type = view.items(.type)[index];
    // An outside list marker is out of flow but placed by its list item (`markers.zig`).
    const out_of_flow = view.items(.out_of_flow)[index] and !view.items(.intrinsic)[index].placedByParent();
    if (out_of_flow and block_type == .block) place(layout, view, subtree_id, index, parent, parent_content, cb, viewport);

    const bo = view.items(.box_offsets)[index];
    const offset = view.items(.offset)[index];
    const insets = view.items(.insets)[index];
    const origin = if (out_of_flow) cb.origin else parent_content;
    const border_origin: math.Vector = .{
        .x = origin.x +| offset.x +| insets.x +| bo.border_pos.x,
        .y = origin.y +| offset.y +| insets.y +| bo.border_pos.y,
    };
    const content: math.Vector = .{ .x = border_origin.x +| bo.content_pos.x, .y = border_origin.y +| bo.content_pos.y };
    // A transform (CSS Transforms 1 §2) and layout / paint containment (CSS Contain 2
    // §3.2 item 4, §3.4 item 2) make the containing block of fixed-position
    // descendants too.
    const flags = view.items(.intrinsic)[index];
    // So does a filter (CSS Filter Effects 1 §5), and will-change naming any of them.
    const transformed = block_type == .block and flags.fixedCb();
    const positioned = block_type == .block and (out_of_flow or view.items(.creates_absolute_cb)[index] or transformed or flags.will_change_cb != .none);
    const child_cb: Cb = if (positioned) blk: {
        const borders = view.items(.borders)[index];
        const gutters = flow.boxScrollbarGutters(layout, view, index);
        break :blk .{
            .origin = .{ .x = border_origin.x +| borders.left, .y = border_origin.y +| borders.top },
            .size = .{
                .w = bo.border_size.w -| borders.left -| borders.right -| gutters[0] -| gutters[1],
                .h = bo.border_size.h -| borders.top -| borders.bottom,
            },
            .start = gutters[0],
        };
    } else cb;
    const child_fixed_cb = if (transformed) child_cb else viewport;

    switch (block_type) {
        .subtree_proxy => |child_id| {
            const child_view = layout.box_tree.ptr.getSubtree(child_id).view();
            if (child_view.len > 0) visit(layout, child_view, child_id, 0, null, border_origin, child_cb, child_fixed_cb);
        },
        else => {
            var it: Subtree.Iterator = .{ .current = index + 1, .end = index + view.items(.skip)[index] };
            while (it.next(view)) |child| visit(layout, view, subtree_id, child, index, content, child_cb, child_fixed_cb);
        },
    }
}

fn place(
    layout: *Layout,
    view: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    parent: ?Subtree.Size,
    parent_content: math.Vector,
    renderer_cb: Cb,
    viewport: Cb,
) void {
    const node = view.items(.node)[index] orelse return;
    const computer = &layout.computer;
    const box_style = computer.committedValue(.box_gen, .box_style, node) orelse return;
    const specified = computer.committedValue(.box_gen, .insets, node) orelse return;
    const env = layout.inputs.env;
    const cb: Cb = if (box_style.position == .fixed) viewport else renderer_cb;

    const left = inset(env, specified.left, cb.size.w);
    const right = inset(env, specified.right, cb.size.w);
    const top = inset(env, specified.top, cb.size.h);
    const bottom = inset(env, specified.bottom, cb.size.h);

    // Auto margins are 0 here (§10.3.7, §10.6.4: when an inset is auto);
    // with all three of the inline properties set they would share the
    // leftover — not modelled, they stay 0.
    const flags = view.items(.intrinsic)[index];
    const specified_margins = view.items(.specified_margins)[index];
    const margins = &view.items(.margins)[index];
    const ml: Unit = if (flags.margin_start_auto) 0 else specified_margins[0];
    const mr: Unit = if (flags.margin_end_auto) 0 else specified_margins[1];
    const mt = margins.top;
    const mb = margins.bottom;

    // CSS Sizing 4 §4.2: a box with a preferred aspect ratio and an automatic
    // height takes its height from its width; when only the insets give a size
    // in the block axis (top and bottom, no width and not both left and right),
    // the width is that height through the ratio.
    const width_from_ratio = !flags.ratio.none() and flags.stretchesBlock() and flags.width == .auto and
        top != null and bottom != null and !(left != null and right != null);

    // The static-position rectangle (CSS Position 3 §3.5.1), from the containing
    // block's origin: the content box of a flex container parent (Flexbox §4.1),
    // else the point where the margin box was laid out in flow, start-aligned.
    const flow_offset = view.items(.offset)[index];
    var static_x: StaticRange = .{ .lo = parent_content.x +| flow_offset.x -| cb.origin.x -| cb.start };
    var static_y: StaticRange = .{ .lo = parent_content.y +| flow_offset.y -| cb.origin.y };
    static_x.hi = static_x.lo;
    static_y.hi = static_y.lo;
    if (parent) |p| if (layout.box_tree.ptr.flex_containers.getPtr(.{ .subtree_id = subtree_id, .block_idx = p })) |info| {
        const container = view.items(.box_offsets)[p].content_size;
        const edges = flex.staticAlignment(info, view.items(.align_self)[index], info.isColumn() and view.items(.intrinsic)[index].direction_differs);
        static_x.hi = static_x.lo +| container.w;
        static_x.edge = edges[0];
        static_y.hi = static_y.lo +| container.h;
        static_y.edge = edges[1];
    };
    // The inset-modified containing block (§3.1, §3.5.1): what the insets leave of
    // the containing block, an axis with both `auto` taken from the static position.
    const available_w = insetModified(cb.size.w, left, right, static_x);
    const available_h = insetModified(cb.size.h, top, bottom, static_y);

    // Width.
    // CSS Sizing 3 §3.2, §4.2: a `<box-size>` keyword of `width`, `min-width` or
    // `max-width` is sized in the inset-modified containing block — `stretch`
    // fills it, `fit-content` is the shrink-to-fit width of §10.3.7. A percentage
    // limit is of the containing block (CSS 2.1 §10.4).
    sizing.resolvePercentLimits(view, index, cb.size.w);
    if (flags.width.keyword() != .none) {
        relayout.resizeItem(layout, view, subtree_id, index, sizing.borderBoxInlineSize(layout, view, subtree_id, index, available_w));
    } else sizing.updateInlineLimits(layout, view, subtree_id, index, available_w);
    if (flags.width.keyword() != .none) {
        // Sized above.
    } else if (flags.width == .fixed) {
        // A specified width within limits that follow the space, or content
        // laid out at another width that a reuse left in the box
        // (`content_width_stale`: `resizeItem` lays it out again).
        if (flags.specified_inline_size >= 0 and (flags.inlineLimitsVary() or flags.content_width_stale)) {
            const bo_w = view.items(.box_offsets)[index];
            relayout.resizeItem(layout, view, subtree_id, index, relayout.clampBorderInlineSize(view, index, flags.specified_inline_size +| (bo_w.border_size.w -| bo_w.content_size.w)));
        }
    } else if (flags.width == .percentage) {
        // A percentage is of the containing block's padding box (CSS 2.1 §10.2,
        // §10.1 rule 4) as it is now: box generation resolved it against what was
        // known then (a flex item's width is not, before its container's layout).
        const bo_w = view.items(.box_offsets)[index];
        const content_w = relayout.usedInlineSize(layout, view, subtree_id, index, cb.size.w).content_w;
        relayout.resizeItem(layout, view, subtree_id, index, content_w +| (bo_w.border_size.w -| bo_w.content_size.w));
    } else if (width_from_ratio) {
        const bo_r = view.items(.box_offsets)[index];
        const edges_w = bo_r.border_size.w -| bo_r.content_size.w;
        const edges_h = bo_r.border_size.h -| bo_r.content_size.h;
        const content_h = @max(0, cb.size.h -| top.? - bottom.? - mt -| mb -| edges_h);
        relayout.resizeItem(layout, view, subtree_id, index, flags.ratio.inlineSize(content_h, edges_w, edges_h) +| edges_w);
    } else if (flags.width == .auto) {
        const border_w = if (left != null and right != null)
            @max(0, cb.size.w -| left.? - right.? - ml -| mr)
        else blk: {
            const available = @max(0, available_w -| ml -| mr);
            const sizes = intrinsic.blockBorderBoxSizes(layout, view, subtree_id, index);
            break :blk @min(@max(sizes.min, available), sizes.max);
        };
        // §10.4: the used width is limited by `min-width` / `max-width` after §10.3.7 solved it.
        relayout.resizeItem(layout, view, subtree_id, index, relayout.clampBorderInlineSize(view, index, border_w));
    }
    // Height.
    const bo = &view.items(.box_offsets)[index];
    // CSS Sizing 3 §4.2: `stretch` fills the inset-modified containing block, whose
    // height is definite for an absolutely positioned box.
    const stretch_h = sizing.stretchFit(available_h, bo.border_size.h -| bo.content_size.h, mt +| mb);
    const block_limits_stretch = flags.min_height_keyword == .stretch or flags.max_height_keyword == .stretch;
    // CSS 2.1 §10.7: percentage limits of the containing block's height (its padding
    // box, definite here).
    if (flags.relative_height_limits) relayout.resolveHeightLimits(layout, view, index, cb.size.h);
    if (flags.min_height_keyword == .stretch) view.items(.min_block_size)[index] = stretch_h;
    if (flags.max_height_keyword == .stretch) view.items(.max_block_size)[index] = stretch_h;
    if (flags.height_keyword == .stretch and (flags.ratio.none() or width_from_ratio)) {
        const border_h = @max(0, available_h -| mt -| mb);
        const edges = bo.border_size.h -| bo.content_size.h;
        const content_h = solve.clampSize(@max(0, border_h -| edges), view.items(.min_block_size)[index], view.items(.max_block_size)[index]);
        bo.border_size.h = content_h +| edges;
        bo.content_size.h = content_h;
        relayout.contentHeightBecameDefinite(layout, view, subtree_id, index);
    } else if (!flags.height_auto) {
        // A percentage height, likewise against the final containing block
        // (§10.5: it has a height here even when the block's own is auto).
        if (computer.committedValue(.box_gen, .content_height, node)) |ch| {
            const percent: ?Unit = switch (ch.height) {
                .percentage => |p| solve.positivePercentage(p, cb.size.h),
                .calc => |c| if (solve.calcHasPercentage(env, c)) solve.positiveCalc(env, c, cb.size.h) else null,
                else => null,
            };
            if (percent) |resolved| {
                const edges = bo.border_size.h -| bo.content_size.h;
                // `box-sizing: border-box` sizes (and their limits) are of the border box.
                const box_edges: Unit = if (flags.border_box) edges else 0;
                const min_h: Unit = switch (ch.min_height) {
                    .px => |v| solve.positiveLength(.px, v),
                    .percentage => |p| solve.positivePercentage(p, cb.size.h),
                    .calc => |c| solve.positiveCalc(env, c, cb.size.h) orelse 0,
                    .stretch => stretch_h +| box_edges,
                    else => 0,
                };
                const max_h: Unit = switch (ch.max_height) {
                    .px => |v| solve.positiveLength(.px, v),
                    .percentage => |p| solve.positivePercentage(p, cb.size.h),
                    .calc => |c| solve.positiveCalc(env, c, cb.size.h) orelse std.math.maxInt(Unit),
                    .stretch => stretch_h +| box_edges,
                    else => std.math.maxInt(Unit),
                };
                const content_h = solve.clampSize(
                    @max(0, resolved -| box_edges),
                    @max(0, min_h -| box_edges),
                    if (max_h == std.math.maxInt(Unit)) max_h else @max(0, max_h -| box_edges),
                );
                bo.content_size.h = content_h;
                bo.border_size.h = content_h +| edges;
                relayout.contentHeightBecameDefinite(layout, view, subtree_id, index);
            } else if ((block_limits_stretch or flags.relative_height_limits) and flags.specified_block_size >= 0) {
                // A specified height within limits that follow the space.
                relayout.setContentHeight(view, index, solve.clampSize(flags.specified_block_size, view.items(.min_block_size)[index], view.items(.max_block_size)[index]));
            }
        }
    } else if (flags.stretchesBlock() and top != null and bottom != null and (flags.ratio.none() or width_from_ratio)) {
        const border_h = @max(0, cb.size.h -| top.? - bottom.? - mt -| mb);
        const edges = bo.border_size.h -| bo.content_size.h;
        // §10.7: `min-height` / `max-height` limit the height §10.6.4 solved.
        const content_h = solve.clampSize(@max(0, border_h -| edges), view.items(.min_block_size)[index], view.items(.max_block_size)[index]);
        bo.border_size.h = content_h +| edges;
        bo.content_size.h = content_h;
        // CSS Position 3 §4.2: the height is definite; a flex or grid container
        // aligns its items in it, percentage heights inside resolve against it.
        relayout.contentHeightBecameDefinite(layout, view, subtree_id, index);
    } else if ((block_limits_stretch or flags.relative_height_limits) and flags.height_auto) {
        // The content's height (§10.6.4), within the limits as they are now.
        relayout.relayoutContent(layout, view, subtree_id, index, bo.content_size.w);
    }

    margins.left = ml;
    margins.right = mr;
    bo.border_pos = .{ .x = ml, .y = mt };

    // The static position: the margin box where it was laid out in flow.
    var static_pos_x = parent_content.x +| flow_offset.x;
    var static_pos_y = parent_content.y +| flow_offset.y;
    // Flexbox §4.1: in a flex container the static position is where the box would
    // be as the container's sole flex item, both boxes of their used size.
    if (parent) |p| if (layout.box_tree.ptr.flex_containers.getPtr(.{ .subtree_id = subtree_id, .block_idx = p })) |info| {
        const position = flex.staticPosition(
            info,
            view.items(.align_self)[index],
            info.isColumn() and view.items(.intrinsic)[index].direction_differs,
            view.items(.box_offsets)[p].content_size,
            .{ .w = ml +| bo.border_size.w +| mr, .h = mt +| bo.border_size.h +| mb },
        );
        static_pos_x +|= position.x;
        static_pos_y +|= position.y;
    };
    // CSS Grid 2 §10.2 (auto placement; not done: a grid area as the containing
    // block): in a grid container the static position is that of the sole grid item
    // in an area that is the container's content box, aligned by its `justify-self`
    // and `align-self` (`normal` and `stretch` as `start`). In an `rtl` container the
    // inline start is the right edge (Writing Modes 4 §2.1); `left` / `right` are
    // physical (Box Alignment 3 §6.1).
    if (parent) |p| if (layout.box_tree.ptr.grid_containers.getPtr(.{ .subtree_id = subtree_id, .block_idx = p })) |info| {
        const area = view.items(.box_offsets)[p].content_size;
        const outer = zss.math.Size{ .w = ml +| bo.border_size.w +| mr, .h = mt +| bo.border_size.h +| mb };
        const free_x = area.w -| outer.w;
        static_pos_x +|= switch (flags.justify_self) {
            .left => 0,
            .right => free_x,
            else => blk: {
                const offset = gridStaticOffset(flags.justify_self.resolveIn(info.justify_items, flags.direction_differs), free_x);
                break :blk if (info.rtl) free_x -| offset else offset;
            },
        };
        static_pos_y +|= gridStaticOffset(view.items(.align_self)[index].resolve(info.align_items), area.h -| outer.h);
    };

    const x: Unit = if (left) |l|
        cb.origin.x +| cb.start +| l
    else if (right) |r|
        cb.origin.x +| cb.start +| cb.size.w -| r -| (ml +| bo.border_size.w +| mr)
    else
        static_pos_x;
    const y: Unit = if (top) |t|
        cb.origin.y +| t
    else if (bottom) |b|
        cb.origin.y +| cb.size.h -| b -| (mt +| bo.border_size.h +| mb)
    else
        static_pos_y;

    // The renderer places the box at renderer_cb.origin + offset + insets. `offset`
    // keeps the static position (`flow.offsetChildBlocks`): a relayout of the
    // content the box is in (under a flex item, `relayout.zig`) writes it again, the
    // same at the same width, and the sum stays the place. Saturating: an inset
    // clamped near the limit of a `Unit` less a static position overflows.
    const offset = view.items(.offset)[index];
    view.items(.insets)[index] = .{ .x = x -| renderer_cb.origin.x -| offset.x, .y = y -| renderer_cb.origin.y -| offset.y };
}

/// The offset of a margin box aligned by `value` in `free` space (Box Alignment 3
/// §6: `normal`, `stretch` and `baseline` as `start` for the static position).
fn gridStaticOffset(value: zss.values.types.AlignItems, free: Unit) Unit {
    return switch (value) {
        .center => @divTrunc(free, 2),
        .end, .flex_end => free,
        .normal, .stretch, .start, .flex_start, .baseline => 0,
    };
}

/// The static-position rectangle in one axis, from the containing block's start
/// edge, and the edge of it the box is aligned to.
const StaticRange = struct {
    lo: Unit,
    hi: Unit = 0,
    edge: flex.StaticEdge = .start,
};

/// CSS Position 3 §3.1, §3.5.1: the size of the inset-modified containing block in
/// one axis of a containing block `size` long. One `auto` inset is zero. With both
/// `auto` the box is aligned in its static-position rectangle: to its start (the
/// space from there to the containing block's end), to its end (the space from the
/// containing block's start to there), or to its centre (the largest space centred
/// there that the containing block holds).
fn insetModified(size: Unit, start: ?Unit, end: ?Unit, static: StaticRange) Unit {
    if (start != null or end != null) return @max(0, size -| (start orelse 0) -| (end orelse 0));
    return @max(0, switch (static.edge) {
        .start => size -| static.lo,
        .end => static.hi,
        .center => blk: {
            const centre = @divTrunc(static.lo +| static.hi, 2);
            break :blk 2 *| @min(centre, size -| centre);
        },
    });
}

/// A used inset, or null for `auto`.
fn inset(env: *const zss.Environment, value: types.LengthPercentageAuto, base: Unit) ?Unit {
    return switch (value) {
        .px => |v| solve.length(.px, v),
        .percentage => |p| solve.percentage(p, base),
        .calc => |c| solve.calc(env, c, base).?,
        .auto => null,
        .em => unreachable,
        .rem => unreachable,
    };
}
