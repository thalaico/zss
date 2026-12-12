//! Flex layout: CSS Flexible Box Layout Module Level 1, written from the
//! specification section by section (https://www.w3.org/TR/css-flexbox-1/).
//!
//!   §4      flex items: every in-flow child, a run of text as an anonymous item,
//!           white space alone as none; §4.1 the static position of an absolutely
//!           positioned child (`positioned.zig`); §4.5 the automatic minimum size
//!   §5      `flex-direction` (all four), `flex-wrap` (all three), `order`
//!   §6      flex lines, `row-gap` / `column-gap` by axis (Box Alignment 3 §8)
//!   §7      `flex-grow`, `flex-shrink`, `flex-basis` (`auto`, `content`, lengths,
//!           percentages, math functions)
//!   §8      auto margins, `justify-content`, `align-items` / `align-self`
//!           (first-baseline alignment in a row container), `align-content`
//!   §9.2-9.7 the layout algorithm, step by step
//!   §9.8    definite sizes: a flexed or stretched size is definite for the
//!           percentages inside the item
//!
//! The horizontal-tb, left-to-right writing mode is the only one: the main axis of
//! a row container is x, of a column container y.
//!
//! Rounding follows Blink, measured (Chromium 145, 245 cases in 1/64 px): free
//! space goes to the flexible items from the last to the first, each taking
//! round(what is left × its factor / the factors still to serve); a distributed
//! `justify-content` truncates its leading space and puts round(k × space) before
//! the k-th item; `align-content: stretch` gives every line the truncated share.
//!
//! Not done: `visibility: collapse` items are hidden, not struts (§4.4; so does
//! Blink); `last baseline`; the baseline of an item that is itself a flex or grid
//! container is its first child's in tree order (§8.5 asks for the first item of
//! its first line); `safe` / `unsafe` (rejected by the parser); fragmentation
//! (§10); writing modes and `direction`; a percentage `row-gap` of a container with
//! an `auto` height is zero.

const std = @import("std");
const Allocator = std.mem.Allocator;

const zss = @import("../zss.zig");
const BoxTree = zss.BoxTree;
const Layout = zss.Layout;
const Unit = zss.math.Unit;
const types = zss.values.types;

const Subtree = BoxTree.Subtree;
const flow = @import("./flow.zig");
const BoxGen = @import("./BoxGen.zig");
const FlexContainerInfo = BoxGen.FlexContainerInfo;
const intrinsic = @import("./intrinsic.zig");
const sizing = @import("./sizing.zig");
const relayout = @import("./relayout.zig");
const replaced_layout = @import("./replaced.zig");
const solve = @import("./solve.zig");

const infinity: Unit = std.math.maxInt(Unit);

/// `align-self` as the cross-axis alignment uses it (§8.3): relative to the cross
/// start and end of the line.
pub const Alignment = enum { flex_start, flex_end, center, stretch, baseline };

/// `justify-content` relative to the main start (§8.2).
pub const Justification = enum { flex_start, flex_end, center, space_between, space_around, space_evenly };

const Item = struct {
    box: Subtree.Size,
    is_block: bool,
    order: i32 = 0,
    grow: f64 = 0,
    shrink: f64 = 1,
    alignment: Alignment = .stretch,
    /// The margins in each axis, the left / top one first; an `auto` one is zero
    /// until alignment gives it free space (§8.1).
    margin_main: [2]Unit = .{ 0, 0 },
    margin_cross: [2]Unit = .{ 0, 0 },
    auto_main: [2]bool = .{ false, false },
    auto_cross: [2]bool = .{ false, false },
    /// Padding and borders in the main axis.
    edges: Unit = 0,
    /// §9.2 step 3: the flex base size (border box; may be less than `edges`).
    base: Unit = 0,
    /// The post-flexing main size is definite whatever the container's (§9.8).
    basis_definite: bool = false,
    hypothetical: Unit = 0,
    /// The used min and max main size (border box, §4.5).
    min: Unit = 0,
    max: Unit = infinity,
    /// A column item of definite height and automatic minimum: its content size
    /// suggestion is measured only when the line shrinks.
    lazy_min: bool = false,
    target: Unit = 0,
    frozen: bool = false,
    /// The hypothetical cross size (border box, §9.4 step 7).
    cross: Unit = 0,
    /// A baseline-aligned item: its outer cross-start edge to its baseline.
    ascent: Unit = 0,
    /// Where its margin box starts in the main axis, from the left / top edge of
    /// the container's content box.
    main_pos: Unit = 0,
    /// The outer cross-start position, from the line's cross start.
    cross_pos: Unit = 0,

    fn marginsMain(item: *const Item) Unit {
        return item.margin_main[0] +| item.margin_main[1];
    }

    fn marginsCross(item: *const Item) Unit {
        return item.margin_cross[0] +| item.margin_cross[1];
    }
};

const Line = struct {
    start: usize,
    end: usize,
    cross: Unit = 0,
    /// The largest ascent and descent of its baseline-aligned items.
    max_ascent: Unit = 0,
    max_descent: Unit = 0,
    /// Its cross-start edge, from the container's cross start.
    pos: Unit = 0,
};

const Flex = struct {
    layout: *Layout,
    arena: Allocator,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    info: *const FlexContainerInfo,
    column: bool,
    /// The main / cross axis runs against its physical axis (`mainFlipped`,
    /// `crossFlipped`): the positions are mirrored.
    reverse: bool,
    wrap_reverse: bool,
    /// The main-start / cross-start is not the writing mode's start (`-reverse`,
    /// `wrap-reverse`): what `start` / `end` mean (Box Alignment 3 §4.2).
    start_reverse: bool,
    start_wrap_reverse: bool,
    multi_line: bool,
    /// The container's content box: its width, and its height when definite.
    width: Unit,
    height: ?Unit,
    min_height: Unit,
    max_height: Unit,
    items: []Item = &.{},

    fn mainSize(f: *const Flex) ?Unit {
        return if (f.column) f.height else f.width;
    }

    fn crossSize(f: *const Flex) ?Unit {
        return if (f.column) f.width else f.height;
    }
};

/// Lay out the flex container at block `index`, whose content box is
/// `container_width` wide and, when its height is definite, `container_height`
/// high (`min_height` / `max_height`: the limits of an `auto` height). Sizes and
/// places its items; returns the content height its content gives it.
pub fn layoutFlex(
    layout: *Layout,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    skip: Subtree.Size,
    container_width: Unit,
    container_height: ?Unit,
    min_height: Unit,
    max_height: Unit,
    info: *const FlexContainerInfo,
) Unit {
    var arena_state = std.heap.ArenaAllocator.init(layout.allocator);
    defer arena_state.deinit();
    var f: Flex = .{
        .layout = layout,
        .arena = arena_state.allocator(),
        .subtree = subtree,
        .subtree_id = subtree_id,
        .index = index,
        .info = info,
        .column = info.isColumn(),
        .reverse = info.mainFlipped(),
        .wrap_reverse = info.crossFlipped(),
        .start_reverse = info.isReverse(),
        .start_wrap_reverse = info.wrap == .wrap_reverse,
        .multi_line = info.wrap != .nowrap,
        .width = container_width,
        .height = container_height,
        .min_height = min_height,
        .max_height = max_height,
    };
    return layoutInner(&f, skip) catch 0;
}

fn layoutInner(f: *Flex, skip: Subtree.Size) !Unit {
    const layout = f.layout;
    const subtree = f.subtree;

    // §9.1, §4, §5.4: the flex items, in order-modified document order.
    try collectItems(f, skip);
    const items = f.items;
    if (items.len == 0) return 0;

    // A column item's main size (its height) follows from its cross size: the
    // width is settled first (§9.2 step 3E, §9.8).
    if (f.column) settleColumnItemWidths(f);
    resolvePercentageHeights(f);

    // §9.2 step 3: the flex base size and the hypothetical main size.
    for (items) |*item| {
        item.base = flexBaseSize(f, item);
        mainLimits(f, item);
        item.hypothetical = @max(solve.clampSize(item.base, item.min, item.max), item.edges);
    }

    // §9.2 step 2: the available main space; an `auto` height is infinite, within
    // `max-height`.
    const main_gap = f.info.mainGap(f.mainSize());
    const break_limit: Unit = f.mainSize() orelse f.max_height;

    // §9.3 step 5: collect the items into lines.
    var lines: std.ArrayListUnmanaged(Line) = .empty;
    if (!f.multi_line) {
        try lines.append(f.arena, .{ .start = 0, .end = items.len });
    } else {
        var start: usize = 0;
        var extent: Unit = 0;
        for (items, 0..) |*item, i| {
            const outer = item.hypothetical +| item.marginsMain();
            const with_gap: Unit = if (i > start) main_gap else 0;
            if (i > start and extent +| with_gap +| outer > break_limit) {
                try lines.append(f.arena, .{ .start = start, .end = i });
                start = i;
                extent = outer;
            } else extent +|= with_gap +| outer;
        }
        try lines.append(f.arena, .{ .start = start, .end = items.len });
    }

    // §9.2 step 4: the container's main size. The automatic block size of a column
    // container is its max-content size: its longest line, within its limits.
    var content_main: Unit = 0;
    for (lines.items) |line| content_main = @max(content_main, lineExtent(items[line.start..line.end], main_gap, .hypothetical));
    const inner_main: Unit = f.mainSize() orelse solve.clampSize(content_main, f.min_height, f.max_height);

    // §9.3 step 6 (§9.7): the used main sizes.
    for (lines.items) |line| resolveFlexibleLengths(f, items[line.start..line.end], inner_main, main_gap);

    // §9.4 step 7: each item is laid out at its used main size; its cross size after
    // that is its hypothetical cross size.
    for (items) |*item| applyMainSize(f, item);
    if (f.mainSize() == null) {
        content_main = 0;
        for (lines.items) |line| content_main = @max(content_main, lineExtent(items[line.start..line.end], main_gap, .target));
    }

    // §9.4 step 8: the cross size of each line.
    const cross_definite = f.crossSize();
    if (!f.multi_line and cross_definite != null) {
        lines.items[0].cross = cross_definite.?;
        baselines(f, &lines.items[0]);
    } else for (lines.items) |*line| {
        baselines(f, line);
        var largest: Unit = line.max_ascent +| line.max_descent;
        for (items[line.start..line.end]) |*item| {
            if (item.alignment == .baseline) continue;
            largest = @max(largest, item.cross +| item.marginsCross());
        }
        line.cross = @max(0, largest);
        // A single line is kept within the container's min and max cross size.
        if (!f.multi_line and !f.column) line.cross = solve.clampSize(line.cross, f.min_height, f.max_height);
    }

    // §9.4 step 9: `align-content: stretch`.
    const cross_gap = f.info.crossGap(cross_definite);
    const line_count: Unit = @intCast(lines.items.len);
    var lines_extent: Unit = cross_gap *| (line_count - 1);
    for (lines.items) |line| lines_extent +|= line.cross;
    const content_cross = lines_extent;
    // The space is what the container's cross size leaves (§8.4) — also that of an
    // `auto` height which `min-height` made larger than the lines, as in Chromium
    // (measured).
    if (f.multi_line and (f.info.align_content == .normal or f.info.align_content == .stretch)) {
        const cross = cross_definite orelse solve.clampSize(lines_extent, f.min_height, f.max_height);
        if (cross > lines_extent) {
            const share = @divTrunc(cross - lines_extent, line_count);
            for (lines.items) |*line| line.cross +|= share;
            lines_extent +|= share *| line_count;
        }
    }

    // §9.4 step 11: the used cross size of each item.
    for (lines.items) |line| {
        for (items[line.start..line.end]) |*item| {
            if (f.height == null) crossStretch(f, item, line.cross);
            stretchItem(f, item, line.cross);
        }
    }

    // §9.5: main-axis alignment.
    for (lines.items) |line| alignMain(f, items[line.start..line.end], inner_main, main_gap);

    // §9.6 steps 13-14: cross-axis alignment in the line.
    for (lines.items) |line| {
        for (items[line.start..line.end]) |*item| alignCross(f, item, &line);
    }

    // §9.6 step 15: the container's cross size; step 16: `align-content`.
    const inner_cross: Unit = cross_definite orelse solve.clampSize(content_cross, f.min_height, f.max_height);
    alignLines(f, lines.items, inner_cross, lines_extent, cross_gap);

    // The positions, in the box tree's coordinates: an item's margin box, from the
    // container's content box.
    for (lines.items) |line| {
        for (items[line.start..line.end]) |*item| {
            const outer_cross = item.cross +| item.marginsCross();
            const main = item.main_pos;
            const cross_logical = line.pos +| item.cross_pos;
            const cross: Unit = if (f.wrap_reverse) inner_cross -| cross_logical -| outer_cross else cross_logical;
            subtree.items(.offset)[item.box] = if (f.column) .{ .x = cross, .y = main } else .{ .x = main, .y = cross };
        }
    }
    _ = layout;

    // The content height: of a row container its lines, of a column container its
    // longest line.
    return if (f.column) content_main else content_cross;
}

// ---------------------------------------------------------------------------
// Flex items (§4, §5.4)
// ---------------------------------------------------------------------------

fn collectItems(f: *Flex, skip: Subtree.Size) !void {
    const subtree = f.subtree;
    const box_tree = f.layout.box_tree.ptr;
    const skips = subtree.items(.skip);
    const block_types = subtree.items(.type);
    var items: std.ArrayListUnmanaged(Item) = .empty;
    var ordered = false;
    var child = f.index + 1;
    while (child < f.index + skip) : (child += skips[child]) {
        // §4: an out-of-flow child is no flex item, nor is a run of white space.
        if (subtree.items(.out_of_flow)[child]) {
            subtree.items(.offset)[child] = .{ .x = 0, .y = 0 };
            continue;
        }
        switch (block_types[child]) {
            .ifc_container => |ifc_id| if (!box_tree.getIfc(ifc_id).has_visible_content) {
                subtree.items(.offset)[child] = .{ .x = 0, .y = 0 };
                continue;
            },
            else => {},
        }
        var item: Item = .{ .box = child, .is_block = block_types[child] == .block };
        item.grow = subtree.items(.flex_grow)[child];
        item.shrink = subtree.items(.flex_shrink)[child];
        if (subtree.items(.node)[child]) |node| {
            if (f.layout.computer.committedValue(.box_gen, .box_style, node)) |style|
                item.order = if (f.info.webkit_box) @intCast(@min(style.box_ordinal_group, std.math.maxInt(i32))) else style.order;
        }
        // An anonymous item of a legacy box has `-webkit-box-flex: 0` (`flow.webkitBox`).
        if (f.info.webkit_box and !item.is_block) {
            item.grow = 0;
            item.shrink = 0;
        }
        ordered = ordered or item.order != 0;
        item.alignment = itemAlignment(subtree.items(.align_self)[child], f.info.align_items, f.start_wrap_reverse, f.column and subtree.items(.intrinsic)[child].direction_differs);

        // An auto margin is zero until alignment gives it free space (§9.5 step 12,
        // §9.6 step 13); an earlier layout may have left its share in it.
        if (item.is_block) {
            // §4.2: percentage margins and padding of an item are of the container's
            // content box (the width it was generated in may be another).
            relayout.resolvePercentEdges(f.layout, subtree, child, f.width);
            const flags = subtree.items(.intrinsic)[child];
            // CSS Sizing 3 §3.2: keywords of `min-width` / `max-width` in the space
            // the item has, the container's content box.
            sizing.updateInlineLimits(f.layout, subtree, f.subtree_id, child, f.width);
            const m = subtree.items(.margins)[child];
            const horizontal: [2]bool = .{ flags.margin_start_auto, flags.margin_end_auto };
            const vertical: [2]bool = .{ flags.margin_top_auto, flags.margin_bottom_auto };
            if (horizontal[0] or horizontal[1]) setHorizontalMargins(subtree, child, if (horizontal[0]) 0 else m.left, if (horizontal[1]) 0 else m.right);
            if (vertical[0] or vertical[1]) setVerticalMargins(subtree, child, if (vertical[0]) 0 else m.top, if (vertical[1]) 0 else m.bottom);
            item.auto_main = if (f.column) vertical else horizontal;
            item.auto_cross = if (f.column) horizontal else vertical;
        }
        const m = subtree.items(.margins)[child];
        item.margin_main = if (f.column) .{ m.top, m.bottom } else .{ m.left, m.right };
        item.margin_cross = if (f.column) .{ m.left, m.right } else .{ m.top, m.bottom };
        const bo = subtree.items(.box_offsets)[child];
        item.edges = if (!item.is_block) 0 else if (f.column) bo.border_size.h -| bo.content_size.h else bo.border_size.w -| bo.content_size.w;
        try items.append(f.arena, item);
    }
    // §5.4: items are laid out in order-modified document order.
    if (ordered) std.mem.sort(Item, items.items, {}, struct {
        fn lessThan(_: void, a: Item, b: Item) bool {
            return a.order < b.order;
        }
    }.lessThan);
    f.items = items.items;
}

/// The cross-axis alignment an item's `align-self` asks for (§8.3, Box Alignment 3
/// §6.2): `auto` is the container's `align-items`; `normal` behaves as `stretch`;
/// `start` / `end` are the edges of the container, whichever of them the cross
/// start is.
/// `swapped`: the cross axis is the inline axis (a column) and the item's `direction`
/// differs from the container's (`self-start` / `self-end`, `AlignSelf.resolveIn`).
pub fn itemAlignment(self: types.AlignSelf, align_items: types.AlignItems, wrap_reverse: bool, swapped: bool) Alignment {
    const value: types.AlignItems = switch (self) {
        .self_start, .self_end => self.resolveIn(align_items, swapped),
        .auto => align_items,
        // (`justify-self` values: no `align-self` has them.)
        .left => .start,
        .right => .end,
        .normal => .normal,
        .stretch => .stretch,
        .flex_start => .flex_start,
        .flex_end => .flex_end,
        .start => .start,
        .end => .end,
        .center => .center,
        .baseline => .baseline,
    };
    return switch (value) {
        .normal, .stretch => .stretch,
        .flex_start => .flex_start,
        .flex_end => .flex_end,
        .start => if (wrap_reverse) .flex_end else .flex_start,
        .end => if (wrap_reverse) .flex_start else .flex_end,
        .center => .center,
        .baseline => .baseline,
    };
}

/// `justify-content` relative to the main start (§8.2, Box Alignment 3 §5.1):
/// `normal` and `stretch` behave as `flex-start`; `start` / `end` / `left` /
/// `right` are edges of the container, whichever of them the main start is.
/// `reverse`: the main-start is the writing mode's end (`-reverse`); `flipped`: it
/// is the physical right or bottom (`FlexContainerInfo.mainFlipped`).
pub fn justification(value: types.JustifyContent, column: bool, reverse: bool, flipped: bool) Justification {
    const at_start: Justification = if (reverse) .flex_end else .flex_start;
    const at_end: Justification = if (reverse) .flex_start else .flex_end;
    const at_left: Justification = if (flipped) .flex_end else .flex_start;
    const at_right: Justification = if (flipped) .flex_start else .flex_end;
    return switch (value) {
        // (`baseline` is a value of `align-content` only; aligned as `start`.)
        .normal, .stretch, .flex_start, .baseline => .flex_start,
        .flex_end => .flex_end,
        .center => .center,
        .space_between => .space_between,
        .space_around => .space_around,
        .space_evenly => .space_evenly,
        .start => at_start,
        .end => at_end,
        // Only a row's main axis is the left-right one; elsewhere they are `start`.
        .left => if (column) at_start else at_left,
        .right => if (column) at_start else at_right,
    };
}

// ---------------------------------------------------------------------------
// Sizes before flexing (§9.2, §4.5)
// ---------------------------------------------------------------------------

/// §9.2 step 3E, §9.8: a column item's cross size. A stretched item (auto width,
/// no auto margin) of a single-line container fills the container's width, which
/// is definite; any other auto width is fit-content; a definite width is kept. The
/// content is laid out at that width with its natural height.
fn settleColumnItemWidths(f: *Flex) void {
    const layout = f.layout;
    const subtree = f.subtree;
    for (f.items) |*item| {
        if (!item.is_block) continue;
        const box = item.box;
        const flags = subtree.items(.intrinsic)[box];
        const bo = subtree.items(.box_offsets)[box];
        const available = @max(0, f.width -| item.marginsCross());
        const width_kind: @TypeOf(flags.width) = if (autoWidth(f, box)) .auto else flags.width;
        // `min-width` / `max-width` against the container's content box: a
        // percentage (CSS 2.1 §10.4), a keyword (CSS Sizing 3 §3.2).
        sizing.resolvePercentLimits(subtree, box, f.width);
        sizing.updateInlineLimits(layout, subtree, f.subtree_id, box, f.width);
        const border_w = switch (width_kind) {
            .auto => blk: {
                const stretch = item.alignment == .stretch and !f.multi_line and !item.auto_cross[0] and !item.auto_cross[1];
                const w = if (stretch) available else @min(available, intrinsic.blockBorderBoxSizes(layout, subtree, f.subtree_id, box).max);
                break :blk relayout.clampBorderInlineSize(subtree, box, w);
            },
            .fixed => if (flags.inlineLimitsVary() and flags.specified_inline_size >= 0)
                relayout.clampBorderInlineSize(subtree, box, flags.specified_inline_size +| (bo.border_size.w -| bo.content_size.w))
            else
                bo.border_size.w,
            .percentage => relayout.usedInlineSize(layout, subtree, f.subtree_id, box, f.width).content_w +| (bo.border_size.w -| bo.content_size.w),
            // CSS Sizing 3 §3.2: a keyword in the container's content box. The
            // width is not `auto`: `align-self: stretch` does not apply.
            .min_content, .max_content, .fit_content, .stretch => sizing.borderBoxInlineSize(layout, subtree, f.subtree_id, box, f.width),
        };
        // An earlier flex layout may have changed the height: the item's own is the
        // natural one again before it is measured.
        if (flags.replaced_auto_height) {
            // A replaced element's ratio-derived height follows its width.
            relayout.resizeItem(layout, subtree, f.subtree_id, box, border_w);
            relayout.relayoutContent(layout, subtree, f.subtree_id, box, subtree.items(.box_offsets)[box].content_size.w);
            continue;
        }
        if (flags.flexed_block) {
            relayout.unresolvePercentHeights(layout, subtree, f.subtree_id, box);
            relayout.relayoutContent(layout, subtree, f.subtree_id, box, bo.content_size.w);
            subtree.items(.intrinsic)[box].flexed_block = false;
        } else if (!flags.height_auto and flags.specified_block_size >= 0) {
            relayout.setContentHeight(subtree, box, solve.clampSize(flags.specified_block_size, subtree.items(.min_block_size)[box], subtree.items(.max_block_size)[box]));
            relayout.resolvePercentHeights(layout, subtree, f.subtree_id, box);
        }
        relayout.resizeItem(layout, subtree, f.subtree_id, box, border_w);
    }
}

/// An item's percentage `height` is of the container's content height when that is
/// definite — also one the container got after box generation (a stretched or
/// flexed item that is itself a flex container) — and `auto` otherwise (CSS 2.1
/// §10.5). In a column container this is the item's preferred main size.
fn resolvePercentageHeights(f: *Flex) void {
    const layout = f.layout;
    const subtree = f.subtree;
    for (f.items) |*item| {
        if (!item.is_block) continue;
        const box = item.box;
        const flags = subtree.items(.intrinsic)[box];
        // CSS 2.1 §10.7: percentage `min-height` / `max-height` likewise.
        if (flags.relative_height_limits) relayout.resolveHeightLimits(layout, subtree, box, f.height);
        if (!relayout.hasPercentHeight(flags)) continue;
        if (f.height) |h| {
            const bo = subtree.items(.box_offsets)[box];
            const resolved = relayout.percentHeightAgainst(layout, subtree, box, h).?;
            const content = solve.clampSize(
                if (flags.border_box) @max(0, resolved -| (bo.border_size.h -| bo.content_size.h)) else resolved,
                subtree.items(.min_block_size)[box],
                subtree.items(.max_block_size)[box],
            );
            subtree.items(.intrinsic)[box].percent_height_resolved = true;
            subtree.items(.intrinsic)[box].percent_height_auto = false;
            if (content != bo.content_size.h) {
                relayout.setContentHeight(subtree, box, content);
                relayout.contentHeightBecameDefinite(layout, subtree, f.subtree_id, box);
            }
        } else if (flags.percent_height_resolved) {
            relayout.heightAsAuto(layout, subtree, f.subtree_id, box);
            subtree.items(.intrinsic)[box].percent_height_resolved = false;
            subtree.items(.intrinsic)[box].percent_height_auto = true;
        }
    }
}

/// Whether block item `box`'s `flex-basis` resolves against the container's main
/// size (§7.2.3): a percentage, a math function with one, or `stretch`.
pub fn basisDependsOnMainSize(layout: *Layout, subtree: Subtree.View, box: Subtree.Size) bool {
    const node = subtree.items(.node)[box] orelse return false;
    const style = layout.computer.committedValue(.box_gen, .box_style, node) orelse return false;
    return switch (style.flex_basis) {
        .percentage, .stretch => true,
        .calc => |c| solve.calcHasPercentage(layout.inputs.env, c),
        else => false,
    };
}

/// §9.2 step 3: the flex base size (border box). Sets `basis_definite`.
fn flexBaseSize(f: *Flex, item: *Item) Unit {
    const layout = f.layout;
    const subtree = f.subtree;
    const box = item.box;
    if (!item.is_block) return contentMainSize(f, item, false);
    const env = layout.inputs.env;
    const flags = subtree.items(.intrinsic)[box];
    const bo = subtree.items(.box_offsets)[box];

    var basis: types.FlexBasis = .auto;
    const node = subtree.items(.node)[box];
    if (node) |n| {
        if (layout.computer.committedValue(.box_gen, .box_style, n)) |style| basis = style.flex_basis;
    }
    // §7.2.3: a percentage is of the container's inner main size, and `content`
    // while that is indefinite.
    const main = f.mainSize();
    const specified: ?Unit = switch (basis) {
        .auto, .content => null,
        // A content keyword is indefinite (CSS Sizing 3 §2); `stretch` is a
        // length where the container's main size is definite (§4.2).
        .min_content, .max_content, .fit_content => null,
        .stretch => if (main) |m| sizing.stretchFit(m, item.edges, item.marginsMain()) +| (if (flags.border_box) item.edges else 0) else null,
        .px => |v| solve.length(.px, v),
        .em => |v| solve.length(.px, v * layout.computer.resolvedFontSizePxForNode(.box_gen, node.?)),
        .rem => |v| solve.length(.px, v * f.info.root_font_size_px),
        .percentage => |p| if (main) |m| solve.percentage(p, m) else null,
        .calc => |c| blk: {
            if (main == null and solve.calcHasPercentage(env, c)) break :blk null;
            break :blk solve.positiveCalc(env, layout.computer.fontBasisForNode(.box_gen, node.?).calc(c), main);
        },
    };
    // A: a definite used flex basis. Under `box-sizing: border-box` its content box
    // is floored at zero (CSS Box Sizing 3 §4.1, as for `width`; Chromium measured:
    // `flex: 1 1 0` on a box with 18px of borders and padding starts at 18px).
    // A content-box size holds the scrollbar gutters in the main axis (CSS Overflow 3
    // §5.2; Chromium, measured: they are in `edges` but not added to it).
    const gutters: Unit = if (f.column) 0 else blk: {
        const g = flow.boxScrollbarGutters(layout, subtree, box);
        break :blk g[0] +| g[1];
    };
    if (specified) |value| {
        item.basis_definite = true;
        return if (flags.border_box) @max(value, item.edges) else value +| item.edges -| @min(gutters, value);
    }
    if (basis == .auto) {
        // §7.2.3: `auto` is the main size property.
        if (f.column) {
            // The box has its definite height (a length, or a percentage of a
            // definite container height); an `auto` one is `content`.
            if (!flags.height_auto and (flags.specified_block_size >= 0 or flags.percent_height_resolved)) {
                item.basis_definite = true;
                return bo.border_size.h;
            }
        } else switch (flags.width) {
            .auto => {},
            // A width box generation gave a replaced element or a form control is its
            // `auto` one: the basis is `content` (§9.2 step 3B with a stretched cross
            // size, else its max-content size, that width).
            .fixed => if (flags.specified_inline_size >= 0 and !flags.own_width_auto) {
                item.basis_definite = true;
                return flags.specified_inline_size +| item.edges -| @min(gutters, flags.specified_inline_size);
            },
            .percentage => {
                item.basis_definite = true;
                return relayout.usedInlineSize(layout, subtree, f.subtree_id, box, f.width).content_w +| item.edges;
            },
            // §9.2 step 3E: sized into the available space with its main size
            // property, a `<box-size>` keyword (CSS Sizing 3 §3.2).
            .min_content, .max_content, .fit_content, .stretch => return sizing.borderBoxInlineSize(layout, subtree, f.subtree_id, box, f.width),
        }
    }
    // `flex-basis: min-content | max-content | fit-content` (CSS Sizing 3 §3.2):
    // the item's intrinsic sizes in a row; in a column a content keyword is the
    // automatic size (`content`).
    if (!f.column and item.is_block and basis.keyword() != .none) {
        const content = sizing.contentSizes(layout, subtree, f.subtree_id, box);
        const stretch = sizing.stretchFit(main orelse f.width, item.edges, item.marginsMain());
        return sizing.keywordSize(basis.keyword(), content, stretch) +| item.edges;
    }
    return contentMainSize(f, item, basis == .content or basis.keyword() != .none);
}

/// §9.2 step 3 B-E: the flex base size of an item whose used flex basis is
/// `content`: from its definite cross size through its aspect ratio, else its
/// max-content main size (with its cross size as fit-content).
fn contentMainSize(f: *Flex, item: *Item, explicit_content: bool) Unit {
    const layout = f.layout;
    const subtree = f.subtree;
    const box = item.box;
    const box_tree = layout.box_tree.ptr;
    if (f.column) {
        // Laid out at its cross size with its natural height (`settleColumnItemWidths`).
        const flags = subtree.items(.intrinsic)[box];
        if (item.is_block and explicit_content and !flags.height_auto) return measureAutoHeight(f, box);
        return subtree.items(.box_offsets)[box].border_size.h;
    }
    if (ratioBaseSize(f, item)) |base| return base;
    if (f.info.webkit_box) {
        // A legacy box's row item: its fit-content width in the container (Chromium
        // measured: a paragraph is as wide as the box, not its max-content).
        const sizes: intrinsic.Sizes = switch (subtree.items(.type)[box]) {
            .block => if (explicit_content)
                intrinsic.contentBorderBoxSizes(layout, subtree, f.subtree_id, box)
            else
                intrinsic.blockBorderBoxSizes(layout, subtree, f.subtree_id, box),
            .ifc_container => |ifc_id| intrinsic.ifcSizes(layout, box_tree.getIfc(ifc_id), subtree, f.subtree_id),
            .subtree_proxy => |id| intrinsic.blockBorderBoxSizes(layout, box_tree.getSubtree(id).view(), id, 0),
        };
        return @min(sizes.max, @max(sizes.min, f.width -| item.marginsMain()));
    }
    return switch (subtree.items(.type)[box]) {
        .block => if (explicit_content)
            intrinsic.contentBorderBoxSizes(layout, subtree, f.subtree_id, box).max
        else
            intrinsic.blockBorderBoxSizes(layout, subtree, f.subtree_id, box).max,
        .ifc_container => |ifc_id| intrinsic.ifcSizes(layout, box_tree.getIfc(ifc_id), subtree, f.subtree_id).max,
        .subtree_proxy => |id| intrinsic.blockBorderBoxSizes(layout, box_tree.getSubtree(id).view(), id, 0).max,
    };
}

/// §9.2 step 3B for a row item stretched in a single line of definite cross size:
/// that cross size is definite (§9.8), and the base size follows from it through
/// the item's preferred aspect ratio.
fn ratioBaseSize(f: *Flex, item: *const Item) ?Unit {
    if (f.column or f.multi_line or !item.is_block) return null;
    const cross = f.height orelse return null;
    if (item.alignment != .stretch or item.auto_cross[0] or item.auto_cross[1]) return null;
    return stretchedRatioWidth(f.layout, f.subtree, item.box, cross -| item.marginsCross());
}

/// The border-box width of block `box` stretched to the border-box height
/// `outer_h` (its margins taken off), through its preferred aspect ratio: null
/// when its width is not `auto`, its height is not stretched or it has no ratio.
pub fn stretchedRatioWidth(layout: *Layout, subtree: Subtree.View, box: Subtree.Size, outer_h: Unit) ?Unit {
    const flags = subtree.items(.intrinsic)[box];
    if (!(flags.width == .auto or (flags.width == .fixed and flags.own_width_auto)) or !flags.stretchesBlockAsItem()) return null;
    const bo = subtree.items(.box_offsets)[box];
    const edges_w = bo.border_size.w -| bo.content_size.w;
    const edges_h = bo.border_size.h -| bo.content_size.h;
    const content_h = @max(0, outer_h -| edges_h);
    const clamped = solve.clampSize(content_h, subtree.items(.min_block_size)[box], subtree.items(.max_block_size)[box]);
    if (!flags.ratio.none()) return flags.ratio.inlineSize(clamped, edges_w, edges_h) +| edges_w;
    // A replaced element's natural ratio (`flags.ratio` holds only one that differs
    // from it): of the content box (Blink, measured: 100px through 16:9 is
    // 177.765625, `MulDiv` truncating).
    const node = subtree.items(.node)[box] orelse return null;
    if (layout.inputs.env.getNodeProperty(.replaced, node) != .object) return null;
    const r = replaced_layout.natural(layout.inputs.env, node, flags).ratio orelse return null;
    return r.widthFor(clamped) +| edges_w;
}

/// §9.9.1 with §9.8: the max-content contribution of item `child` of the
/// single-line row flex container `container`, whose content height is definite
/// (`content_h`), when it is stretched to it: that height through the item's
/// ratio, with its inline margins (Chromium measured: an `inline-flex` 100px high
/// around a 40×20 image is 200px wide). Null for any other item.
pub fn stretchedItemContribution(layout: *Layout, subtree: Subtree.View, child: Subtree.Size, info: *const FlexContainerInfo, content_h: Unit) ?Unit {
    if (info.isColumn() or info.wrap != .nowrap) return null;
    if (subtree.items(.type)[child] != .block) return null;
    const flags = subtree.items(.intrinsic)[child];
    if (flags.margin_top_auto or flags.margin_bottom_auto) return null;
    if (itemAlignment(subtree.items(.align_self)[child], info.align_items, false, false) != .stretch) return null;
    const margins = subtree.items(.specified_margins)[child];
    const m = subtree.items(.margins)[child];
    const w = stretchedRatioWidth(layout, subtree, child, content_h -| m.top -| m.bottom) orelse return null;
    return w +| margins[0] +| margins[1];
}

/// The border-box height block `box` has with `height: auto`, at its width. The
/// box keeps its height.
fn measureAutoHeight(f: *Flex, box: Subtree.Size) Unit {
    const subtree = f.subtree;
    const saved = subtree.items(.box_offsets)[box].content_size.h;
    relayout.heightAsAuto(f.layout, subtree, f.subtree_id, box);
    const height = subtree.items(.box_offsets)[box].border_size.h;
    relayout.setContentHeight(subtree, box, saved);
    relayout.contentHeightBecameDefinite(f.layout, subtree, f.subtree_id, box);
    return height;
}

/// Whether the computed `width` of block `box` is `auto`. Box generation gives a
/// replaced element or a form control with an `auto` width its own, as a fixed
/// width (`own_width_auto`).
fn autoWidth(f: *const Flex, box: Subtree.Size) bool {
    const flags = f.subtree.items(.intrinsic)[box];
    return flags.width == .auto or (flags.width == .fixed and flags.own_width_auto);
}

fn isReplaced(f: *const Flex, box: Subtree.Size) bool {
    const node = f.subtree.items(.node)[box] orelse return false;
    return f.layout.inputs.env.getNodeProperty(.replaced, node) == .object;
}

/// §9.2 step 3 (the hypothetical main size) and §4.5: the item's used min and max
/// main size (border box). An automatic minimum of a box that is no scroll
/// container is its content-based minimum size: the content size suggestion,
/// with the transferred size suggestion (the smaller of the two for a replaced
/// element, the larger otherwise), capped by the specified size suggestion and by
/// the maximum.
fn mainLimits(f: *Flex, item: *Item) void {
    const layout = f.layout;
    const subtree = f.subtree;
    const box = item.box;
    const box_tree = layout.box_tree.ptr;
    const bo = subtree.items(.box_offsets)[box];
    if (f.info.webkit_box) {
        // A legacy box's item has no automatic minimum size (Chromium measured: it
        // shrinks below its min-content size); a `min-*` length is kept.
        const flags = subtree.items(.intrinsic)[box];
        const is_block = subtree.items(.type)[box] == .block;
        if (f.column) {
            const max_h = if (is_block) subtree.items(.max_block_size)[box] else infinity;
            item.max = if (max_h == infinity) infinity else max_h +| item.edges;
            item.min = if (is_block and !flags.min_height_auto) subtree.items(.min_block_size)[box] +| item.edges else 0;
        } else {
            const max_w = if (is_block) subtree.items(.max_inline_size)[box] else infinity;
            item.max = if (max_w == infinity) infinity else max_w +| item.edges;
            item.min = if (is_block and !flags.min_width_auto) subtree.items(.min_inline_size)[box] +| item.edges else 0;
        }
        return;
    }
    switch (subtree.items(.type)[box]) {
        .block => {},
        .ifc_container => |ifc_id| {
            // An anonymous item's content size suggestion: its longest word, or its
            // height.
            item.min = if (f.column) bo.border_size.h else intrinsic.ifcSizes(layout, box_tree.getIfc(ifc_id), subtree, f.subtree_id).min;
            return;
        },
        .subtree_proxy => return,
    }
    const flags = subtree.items(.intrinsic)[box];
    const scroll = subtree.items(.overflow)[box].scrollContainer();
    const replaced = isReplaced(f, box);
    if (f.column) {
        const max_h = subtree.items(.max_block_size)[box];
        item.max = if (max_h == infinity) infinity else max_h +| item.edges;
        if (!flags.min_height_auto) {
            item.min = subtree.items(.min_block_size)[box] +| item.edges;
        } else if (scroll) {
            item.min = 0;
        } else if (replaced) {
            // The content size suggestion of a replaced element: the height its
            // width gives it through the ratio; a specified height caps it.
            const node = subtree.items(.node)[box].?;
            const content = replaced_layout.heightForWidth(layout.inputs.env, node, flags, bo.content_size.w, subtree.items(.min_block_size)[box], max_h, flags.ratio, .ofBox(bo)) +| item.edges;
            item.min = @min(@min(content, bo.border_size.h), item.max);
        } else if (flags.height_auto) {
            // The content size suggestion: the min-content height, which is the
            // laid-out one.
            item.min = @min(bo.border_size.h, item.max);
        } else {
            // A definite height is the specified size suggestion; the content's
            // height, which caps it, is measured when the item has to shrink.
            item.lazy_min = true;
            item.min = 0;
        }
        return;
    }
    const max_w = subtree.items(.max_inline_size)[box];
    item.max = if (max_w == infinity) infinity else max_w +| item.edges;
    if (!flags.min_width_auto) {
        item.min = subtree.items(.min_inline_size)[box] +| item.edges;
        return;
    }
    if (scroll) {
        item.min = 0;
        return;
    }
    const edges_h = bo.border_size.h -| bo.content_size.h;
    const min_h = subtree.items(.min_block_size)[box];
    const max_h = subtree.items(.max_block_size)[box];
    var minimum: Unit = if (replaced)
        replacedMinimum(f, item)
    else if (flags.own_width_auto and flags.specified_inline_size >= 0)
        // A form control's content size suggestion is its own width (Chromium
        // measured: an `input` keeps its 185px in a 50px container).
        flags.specified_inline_size +| item.edges
    else
        intrinsic.contentBorderBoxSizes(layout, subtree, f.subtree_id, box).min;
    if (!flags.ratio.none() and !replaced) {
        // The content size suggestion is kept within the definite min and max cross
        // sizes, converted through the ratio.
        if (max_h != infinity) minimum = @min(minimum, flags.ratio.inlineSize(max_h, item.edges, edges_h) +| item.edges);
        if (min_h > 0) minimum = @max(minimum, flags.ratio.inlineSize(min_h, item.edges, edges_h) +| item.edges);
        // The transferred size suggestion: the definite preferred cross size
        // through the ratio.
        if (!flags.height_auto and flags.specified_block_size >= 0) {
            const transferred = flags.ratio.inlineSize(solve.clampSize(flags.specified_block_size, min_h, max_h), item.edges, edges_h) +| item.edges;
            minimum = @max(minimum, transferred);
        }
    }
    // The specified size suggestion.
    switch (flags.width) {
        .auto => {},
        // (A width box generation filled in is `auto`: no specified size.)
        .fixed => if (flags.specified_inline_size >= 0 and !flags.own_width_auto) {
            minimum = @min(minimum, flags.specified_inline_size +| item.edges);
        },
        .percentage => minimum = @min(minimum, relayout.usedInlineSize(layout, subtree, f.subtree_id, box, f.width).content_w +| item.edges),
        // A content keyword is not a definite size: no specified size suggestion.
        .min_content, .max_content, .fit_content => {},
        // `stretch` is one: the container's main size is definite here (CSS Sizing 3 §4.2).
        .stretch => minimum = @min(minimum, sizing.stretchFit(f.width, item.edges, item.marginsMain()) +| item.edges),
    }
    item.min = @min(minimum, item.max);
}

/// §4.5 for a replaced row item: its content size suggestion — the width it has
/// with `width: auto` (its natural one, or its definite height through the
/// ratio), within the definite min and max heights converted through the ratio —
/// and its transferred size suggestion, the smaller of the two (border box).
fn replacedMinimum(f: *Flex, item: *const Item) Unit {
    const layout = f.layout;
    const subtree = f.subtree;
    const box = item.box;
    const env = layout.inputs.env;
    const node = subtree.items(.node)[box].?;
    const flags = subtree.items(.intrinsic)[box];
    const bo = subtree.items(.box_offsets)[box];
    // Its preferred ratio from the computed value: `intrinsic.ratio` holds one only
    // where the height follows the width.
    const natural_ratio = replaced_layout.natural(env, node, flags).ratio;
    const ratio = if (layout.computer.committedValue(.box_gen, .content_width, node)) |cw|
        replaced_layout.preferredRatio(cw.aspect_ratio, cw.box_sizing, natural_ratio)
    else
        replaced_layout.ratioOf(flags.ratio, natural_ratio);
    const edges: replaced_layout.Edges = .ofBox(bo);
    const height_definite = if (layout.computer.committedValue(.box_gen, .content_height, node)) |sizes| sizes.height != .auto else false;
    const min_h = subtree.items(.min_block_size)[box];
    const max_h = subtree.items(.max_block_size)[box];
    const through = struct {
        fn width(height: Unit, r: Subtree.Ratio, e: replaced_layout.Edges) Unit {
            return zss.math.unitsFromFloat(@round(replaced_layout.widthThrough(r, @floatFromInt(height), e)));
        }
    }.width;
    // Stretched in a single line of definite cross size: the definite cross size
    // through the ratio (§9.8, the item's min-content size there).
    const stretched: ?Unit = if (ratioBaseSize(f, item)) |base| base -| (bo.border_size.w -| bo.content_size.w) else null;
    var content: Unit = if (stretched) |w|
        w
    else if (autoWidth(f, box))
        // Box generation gave it that width.
        bo.content_size.w
    else if (height_definite and ratio != null)
        through(bo.content_size.h, ratio.?, edges)
    else
        replaced_layout.naturalWidth(env, node, flags) orelse 0;
    if (ratio) |r| {
        if (max_h != infinity) content = @min(content, through(max_h, r, edges));
        if (min_h > 0) content = @max(content, through(min_h, r, edges));
        if (height_definite) content = @min(content, through(solve.clampSize(bo.content_size.h, min_h, max_h), r, edges));
    }
    return content +| item.edges;
}

const SizeKind = enum { hypothetical, target };

/// The sum of the outer sizes of a line's items and the gaps between them.
fn lineExtent(items: []const Item, gap: Unit, kind: SizeKind) Unit {
    var extent: Unit = if (items.len > 1) gap *| @as(Unit, @intCast(items.len - 1)) else 0;
    for (items) |*item| extent +|= (if (kind == .target) item.target else item.hypothetical) +| item.marginsMain();
    return extent;
}

// ---------------------------------------------------------------------------
// §9.7 Resolving flexible lengths
// ---------------------------------------------------------------------------

fn resolveFlexibleLengths(f: *Flex, items: []Item, inner_main: Unit, gap: Unit) void {
    if (items.len == 0) return;
    const gaps: i64 = if (items.len > 1) @as(i64, gap) * @as(i64, @intCast(items.len - 1)) else 0;

    // Step 1: the used flex factor.
    const growing = lineExtent(items, gap, .hypothetical) < inner_main;

    // A column item of definite height that may shrink: its content-based minimum
    // (§4.5) is the smaller of that height and its content's.
    if (!growing) for (items) |*item| {
        if (!item.lazy_min or item.shrink == 0) continue;
        item.min = @min(@min(measureAutoHeight(f, item.box), item.hypothetical), item.max);
        item.lazy_min = false;
    };

    // Steps 2-3: every item starts at its flex base size; the inflexible ones are
    // frozen at their hypothetical main size.
    for (items) |*item| {
        const factor = if (growing) item.grow else item.shrink;
        item.frozen = factor == 0 or (if (growing) item.base > item.hypothetical else item.base < item.hypothetical);
        item.target = if (item.frozen) item.hypothetical else item.base;
    }

    // Step 4: the initial free space.
    const initial_free = freeSpace(items, inner_main, gaps);

    // Step 5.
    var rounds: usize = 0;
    while (rounds <= items.len) : (rounds += 1) {
        // a. Check for flexible items.
        var factor_sum: f64 = 0;
        var unfrozen: usize = 0;
        for (items) |*item| {
            if (item.frozen) continue;
            unfrozen += 1;
            factor_sum += if (growing) item.grow else item.shrink;
        }
        if (unfrozen == 0) break;

        // b. The remaining free space; a sum of flex factors below one takes only
        // that fraction of the initial free space.
        var remaining = freeSpace(items, inner_main, gaps);
        if (factor_sum < 1) {
            const scaled: i64 = @intFromFloat(@round(@as(f64, @floatFromInt(initial_free)) * factor_sum));
            if (@abs(scaled) < @abs(remaining)) remaining = scaled;
        }

        // c. Distribute it in proportion to the flex factors (a shrink factor is
        // scaled by the inner flex base size). An item grows only by positive
        // space and shrinks only by negative space.
        for (items) |*item| {
            if (!item.frozen) item.target = item.base;
        }
        if ((growing and remaining > 0) or (!growing and remaining < 0)) {
            var weight_sum: f64 = 0;
            for (items) |*item| {
                if (!item.frozen) weight_sum += weight(item, growing);
            }
            // Blink's rounding: from the last item to the first, each takes its
            // rounded share of what is left among the items still to be served.
            var left: i64 = @intCast(@abs(remaining));
            var i = items.len;
            while (i > 0 and weight_sum > 0) {
                i -= 1;
                const item = &items[i];
                if (item.frozen) continue;
                const w = weight(item, growing);
                const share: i64 = @min(left, @as(i64, @intFromFloat(@floor(@as(f64, @floatFromInt(left)) * w / weight_sum + 0.5))));
                left -= share;
                weight_sum -= w;
                const delta: Unit = @intCast(@min(share, @as(i64, infinity)));
                item.target = if (growing) item.base +| delta else item.base -| delta;
            }
        }

        // d. Fix min / max violations (the content box is never negative).
        var total_violation: i64 = 0;
        for (items) |*item| {
            if (item.frozen) continue;
            const clamped = @max(solve.clampSize(item.target, item.min, item.max), item.edges);
            total_violation += @as(i64, clamped) - @as(i64, item.target);
        }
        // e. Freeze over-flexed items.
        for (items) |*item| {
            if (item.frozen) continue;
            const clamped = @max(solve.clampSize(item.target, item.min, item.max), item.edges);
            const violation = @as(i64, clamped) - @as(i64, item.target);
            if (total_violation == 0 or (total_violation > 0 and violation > 0) or (total_violation < 0 and violation < 0)) {
                item.target = clamped;
                item.frozen = true;
            }
        }
    }
    // Step 6: the used main size is the target main size.
}

fn weight(item: *const Item, growing: bool) f64 {
    if (growing) return item.grow;
    return item.shrink * @as(f64, @floatFromInt(@max(0, item.base -| item.edges)));
}

/// The container's inner main size less the outer sizes of the line's items (a
/// frozen item's target main size, any other's flex base size) and the gaps.
fn freeSpace(items: []const Item, inner_main: Unit, gaps: i64) i64 {
    var free: i64 = @as(i64, inner_main) - gaps;
    for (items) |*item| free -= @as(i64, if (item.frozen) item.target else item.base) + @as(i64, item.marginsMain());
    return free;
}

// ---------------------------------------------------------------------------
// §9.4 Cross sizes
// ---------------------------------------------------------------------------

/// §9.4 step 7: lay the item out at its used main size. A flexed main size is
/// definite when the container's is, or the item's flex basis (§9.8).
fn applyMainSize(f: *Flex, item: *Item) void {
    const layout = f.layout;
    const subtree = f.subtree;
    const box = item.box;
    if (!f.column) {
        // The hypothetical cross size: a `stretch` in the cross axis fills nothing yet.
        crossStretch(f, item, null);
        const unchanged = subtree.items(.box_offsets)[box].border_size.w == item.target;
        // A stretched height of an earlier layout is not the item's own.
        const restore = item.is_block and subtree.items(.intrinsic)[box].flexed_block;
        if (restore) relayout.unresolvePercentHeights(layout, subtree, f.subtree_id, box);
        relayout.resizeItem(layout, subtree, f.subtree_id, box, item.target);
        if (restore) {
            if (unchanged) relayout.relayoutContent(layout, subtree, f.subtree_id, box, subtree.items(.box_offsets)[box].content_size.w);
            subtree.items(.intrinsic)[box].flexed_block = false;
        }
        if (f.height) |height| crossStretch(f, item, height);
        item.cross = subtree.items(.box_offsets)[box].border_size.h;
        return;
    }
    const bo = subtree.items(.box_offsets)[box];
    item.cross = bo.border_size.w;
    if (!item.is_block) {
        item.target = bo.border_size.h;
        return;
    }
    const flexed = bo.border_size.h != item.target;
    if (flexed) {
        relayout.setContentHeight(subtree, box, @max(0, item.target -| item.edges));
        if (subtree.items(.intrinsic)[box].height_auto) subtree.items(.intrinsic)[box].flexed_block = true;
    }
    if (f.height != null or item.basis_definite) {
        if (flexed) relayout.contentHeightBecameDefinite(layout, subtree, f.subtree_id, box) else relayout.contentHeightNowDefinite(layout, subtree, f.subtree_id, box);
    }
}

/// §9.4 step 8, first part: the baseline-aligned items of a line (no auto cross
/// margin), and the largest distances from their baselines to their outer edges.
fn baselines(f: *Flex, line: *Line) void {
    for (f.items[line.start..line.end]) |*item| {
        if (item.alignment != .baseline) continue;
        if (item.auto_cross[0] or item.auto_cross[1]) {
            item.alignment = .flex_start;
            continue;
        }
        // An item without a baseline has one synthesized from its border box: its
        // bottom edge. In a column container the cross axis is the items' inline
        // axis, where they have none: §8.3 makes the value `flex-start` there, Blink
        // lines up the start edges of the border boxes (measured; WPT
        // align-self-baseline-with-flex-wrap) — the same thing unless the items'
        // cross-start margins differ.
        const baseline = if (f.column) 0 else firstBaseline(f.layout, f.subtree, item.box) orelse item.cross;
        item.ascent = item.margin_cross[0] +| baseline;
        line.max_ascent = @max(line.max_ascent, item.ascent);
        line.max_descent = @max(line.max_descent, item.cross +| item.marginsCross() -| item.ascent);
    }
}

/// The distance from the top of the border box of block `index` to its first
/// baseline: that of its first line box in tree order (CSS Box Alignment 3 §9.1).
pub fn firstBaseline(layout: *Layout, subtree: Subtree.View, index: Subtree.Size) ?Unit {
    const box_tree = layout.box_tree.ptr;
    switch (subtree.items(.type)[index]) {
        .ifc_container => |ifc_id| {
            const ifc = box_tree.getIfc(ifc_id);
            if (!ifc.has_visible_content or ifc.line_boxes.items.len == 0) return null;
            return ifc.line_boxes.items[0].baseline;
        },
        .subtree_proxy => |id| {
            const view = box_tree.getSubtree(id).view();
            if (view.len == 0) return null;
            return firstBaseline(layout, view, 0);
        },
        .block => {
            // CSS Contain 2 §3.2 item 7: a layout containment box has no baseline.
            if (subtree.items(.intrinsic)[index].layout_contained) return null;
            const bo = subtree.items(.box_offsets)[index];
            const end = index + subtree.items(.skip)[index];
            var child = index + 1;
            while (child < end) : (child += subtree.items(.skip)[child]) {
                if (subtree.items(.out_of_flow)[child]) continue;
                const baseline = firstBaseline(layout, subtree, child) orelse continue;
                return bo.content_pos.y +| subtree.items(.offset)[child].y +| subtree.items(.box_offsets)[child].border_pos.y +| baseline;
            }
            return null;
        },
    }
}

/// CSS Sizing 3 §4.2 in the cross axis of a row container: `stretch` in the
/// `height`, `min-height` or `max-height` of an item fills `available` — the
/// container's cross size when that is definite, else the cross size of the item's
/// line, whatever its `align-self` (as Blink: measured). While that is not known
/// (`available` null: the hypothetical cross size, §9.4 step 7) the three behave as
/// `auto`, 0 and `none`.
fn crossStretch(f: *Flex, item: *Item, available: ?Unit) void {
    if (f.column or !item.is_block) return;
    const layout = f.layout;
    const subtree = f.subtree;
    const box = item.box;
    const flags = subtree.items(.intrinsic)[box];
    const min_stretch = flags.min_height_keyword == .stretch;
    const max_stretch = flags.max_height_keyword == .stretch;
    if (!min_stretch and !max_stretch and flags.height_keyword != .stretch) return;
    const bo = subtree.items(.box_offsets)[box];
    const edges = bo.border_size.h -| bo.content_size.h;
    const fit: ?Unit = if (available) |space| sizing.stretchFit(space, edges, item.marginsCross()) else null;
    const old_min = subtree.items(.min_block_size)[box];
    const old_max = subtree.items(.max_block_size)[box];
    if (min_stretch) subtree.items(.min_block_size)[box] = fit orelse 0;
    if (max_stretch) subtree.items(.max_block_size)[box] = fit orelse infinity;
    const min = subtree.items(.min_block_size)[box];
    const max = subtree.items(.max_block_size)[box];

    if (flags.height_keyword == .stretch) {
        // The height the content gives comes back with the next layout (`flexed_block`).
        const height = solve.clampSize(fit orelse return, min, max);
        subtree.items(.intrinsic)[box].flexed_block = flags.height_auto;
        if (height != bo.content_size.h) {
            relayout.setContentHeight(subtree, box, height);
            relayout.contentHeightBecameDefinite(layout, subtree, f.subtree_id, box);
        } else relayout.contentHeightNowDefinite(layout, subtree, f.subtree_id, box);
    } else if (!flags.height_auto and flags.specified_block_size >= 0) {
        const height = solve.clampSize(flags.specified_block_size, min, max);
        if (height != bo.content_size.h) {
            relayout.setContentHeight(subtree, box, height);
            relayout.contentHeightBecameDefinite(layout, subtree, f.subtree_id, box);
        }
    } else if (fit == null) {
        // An automatic height: the content's, within the new limits (`applyMainSize`
        // lays the content out again).
        if (min != old_min or max != old_max) subtree.items(.intrinsic)[box].flexed_block = true;
    } else {
        const height = solve.clampSize(bo.content_size.h, min, max);
        if (height != bo.content_size.h) {
            relayout.setContentHeight(subtree, box, height);
            subtree.items(.intrinsic)[box].flexed_block = true;
        }
    }
    item.cross = subtree.items(.box_offsets)[box].border_size.h;
}

/// §9.4 step 11: a stretched item (an `auto` cross size, no auto cross margin)
/// takes its line's cross size, within its min and max cross sizes; its contents
/// are laid out again with that size as definite.
fn stretchItem(f: *Flex, item: *Item, line_cross: Unit) void {
    if (item.alignment != .stretch or !item.is_block or item.auto_cross[0] or item.auto_cross[1]) return;
    const layout = f.layout;
    const subtree = f.subtree;
    const box = item.box;
    const flags = subtree.items(.intrinsic)[box];
    const bo = subtree.items(.box_offsets)[box];
    const outer = @max(0, line_cross -| item.marginsCross());
    if (f.column) {
        // A single line's cross size is the container's, given in `settleColumnItemWidths`.
        if (!autoWidth(f, box) or !f.multi_line) return;
        const width = relayout.clampBorderInlineSize(subtree, box, outer);
        if (width == bo.border_size.w) return;
        relayout.resizeItem(layout, subtree, f.subtree_id, box, width);
        // This step does not change the main size.
        relayout.setContentHeight(subtree, box, @max(0, item.target -| item.edges));
        item.cross = width;
        return;
    }
    // A content keyword of `height` is sized as `auto` but is not `auto`: the
    // item is not stretched (§9.4 step 11, CSS Sizing 3 §3.2). A replaced element
    // or a form control with `height: auto` is (Chromium measured).
    if (!flags.stretchesBlockAsItem()) return;
    const edges = bo.border_size.h -| bo.content_size.h;
    const content = solve.clampSize(@max(0, outer -| edges), subtree.items(.min_block_size)[box], subtree.items(.max_block_size)[box]);
    item.cross = content +| edges;
    subtree.items(.intrinsic)[box].flexed_block = true;
    if (content == bo.content_size.h) {
        // The size is the content's own, but definite now (§9.8).
        relayout.contentHeightNowDefinite(layout, subtree, f.subtree_id, box);
        return;
    }
    relayout.setContentHeight(subtree, box, content);
    relayout.contentHeightBecameDefinite(layout, subtree, f.subtree_id, box);
}

// ---------------------------------------------------------------------------
// §9.5 Main-axis alignment
// ---------------------------------------------------------------------------

fn alignMain(f: *Flex, items: []Item, inner_main: Unit, gap: Unit) void {
    const subtree = f.subtree;
    var free: i64 = @as(i64, inner_main) - @as(i64, lineExtent(items, gap, .target));
    // Blink places the items from the physical start of the axis (the main end of a
    // reversed one), and its rounding shows it: measured.
    const last = items.len - 1;

    // Step 12: positive free space goes to the auto margins of the line, in equal
    // parts — the k-th of them ends at round(k × part) — and none is left for
    // `justify-content`.
    var auto_count: i64 = 0;
    for (items) |*item| auto_count += @as(i64, @intFromBool(item.auto_main[0])) + @intFromBool(item.auto_main[1]);
    if (auto_count > 0 and free > 0) {
        var k: i64 = 0;
        var given: i64 = 0;
        for (0..items.len) |n| {
            const item = &items[if (f.reverse) last - n else n];
            if (!item.auto_main[0] and !item.auto_main[1]) continue;
            for (0..2) |side| {
                if (!item.auto_main[side]) continue;
                k += 1;
                const upto = @divFloor(2 * k * free + auto_count, 2 * auto_count);
                item.margin_main[side] = @intCast(upto - given);
                given = upto;
            }
            if (f.column) setVerticalMargins(subtree, item.box, item.margin_main[0], item.margin_main[1]) else setHorizontalMargins(subtree, item.box, item.margin_main[0], item.margin_main[1]);
        }
        free = 0;
    }

    // `justify-content` (§8.2). With negative free space `center` and `flex-end`
    // keep their alignment and overflow the main-start edge; the distributed
    // values fall back to `flex-start` (`space-between`) and a safe `center`.
    const logical = justification(f.info.justify_content, f.column, f.start_reverse, f.reverse);
    const physical: Justification = if (!f.reverse) logical else switch (logical) {
        .flex_start => .flex_end,
        .flex_end => .flex_start,
        else => logical,
    };
    const count: i64 = @intCast(items.len);
    var spaces: i64 = 0;
    const lead: i64 = switch (physical) {
        .flex_start => 0,
        .flex_end => free,
        .center => @divTrunc(free, 2),
        .space_between => blk: {
            if (free > 0 and count > 1) spaces = count - 1;
            break :blk 0;
        },
        .space_around => blk: {
            if (free <= 0) break :blk if (f.reverse) free else 0;
            spaces = count;
            break :blk @divTrunc(free, 2 * count);
        },
        .space_evenly => blk: {
            if (free <= 0) break :blk if (f.reverse) free else 0;
            spaces = count + 1;
            break :blk @divTrunc(free, count + 1);
        },
    };
    // The leading space is truncated, and the k-th item has round(k × space) more
    // before it.
    var cursor: i64 = if (physical == .space_between and free <= 0 and f.reverse) free else lead;
    for (0..items.len) |k| {
        const item = &items[if (f.reverse) last - k else k];
        const shared: i64 = if (spaces > 0) @divFloor(2 * @as(i64, @intCast(k)) * free + spaces, 2 * spaces) else 0;
        item.main_pos = @intCast(std.math.clamp(cursor + shared, -@as(i64, infinity), @as(i64, infinity)));
        cursor += @as(i64, item.target) + @as(i64, item.marginsMain()) + @as(i64, gap);
    }
}

// ---------------------------------------------------------------------------
// §9.6 Cross-axis alignment
// ---------------------------------------------------------------------------

fn alignCross(f: *Flex, item: *Item, line: *const Line) void {
    const subtree = f.subtree;
    // Step 13: auto cross margins take the free cross space; an item that overflows
    // its line keeps them at zero and starts at the line's start edge.
    if (item.auto_cross[0] or item.auto_cross[1]) {
        const free = line.cross -| item.cross -| item.marginsCross();
        if (free > 0) {
            const both = item.auto_cross[0] and item.auto_cross[1];
            const first: Unit = if (!item.auto_cross[0]) 0 else if (both) @divTrunc(free, 2) else free;
            if (item.auto_cross[0]) item.margin_cross[0] = first;
            if (item.auto_cross[1]) item.margin_cross[1] = free - first;
            if (f.column) setHorizontalMargins(subtree, item.box, item.margin_cross[0], item.margin_cross[1]) else setVerticalMargins(subtree, item.box, item.margin_cross[0], item.margin_cross[1]);
            item.cross_pos = 0;
            return;
        }
        // The margins are physical: with a reversed cross axis the start edge of
        // the box is at the line's end.
        item.cross_pos = if (f.wrap_reverse) line.cross -| item.cross -| item.marginsCross() else 0;
        return;
    }
    // Step 14: `align-self`. An item larger than its line overflows it (both ways
    // for `center`).
    const outer = item.cross +| item.marginsCross();
    item.cross_pos = switch (item.alignment) {
        .flex_start, .stretch => 0,
        .flex_end => line.cross -| outer,
        .center => @divTrunc(line.cross -| outer, 2),
        // The baselines meet, and the group lies at the line's cross-start edge.
        .baseline => if (f.wrap_reverse) line.max_descent -| (outer -| item.ascent) else line.max_ascent -| item.ascent,
    };
}

/// §9.6 step 16: `align-content` (§8.4, Box Alignment 3 §5.1) places the lines in
/// the container's cross size.
fn alignLines(f: *Flex, lines: []Line, inner_cross: Unit, lines_extent: Unit, gap: Unit) void {
    const count: i64 = @intCast(lines.len);
    const free: i64 = if (f.multi_line) @as(i64, inner_cross) - @as(i64, lines_extent) else 0;
    var spaces: i64 = 0;
    const at_start: types.JustifyContent = if (f.start_wrap_reverse) .flex_end else .flex_start;
    const at_end: types.JustifyContent = if (f.start_wrap_reverse) .flex_start else .flex_end;
    const value: types.JustifyContent = switch (f.info.align_content) {
        .start, .left => at_start,
        .end, .right => at_end,
        else => |v| v,
    };
    const lead: i64 = if (f.info.align_content_overflow == .safe and free < 0) 0 else switch (value) {
        .normal, .stretch, .flex_start, .start, .end, .left, .right, .baseline => 0,
        .flex_end => free,
        .center => @divTrunc(free, 2),
        .space_between => blk: {
            if (free > 0 and count > 1) spaces = count - 1;
            break :blk 0;
        },
        .space_around => blk: {
            if (free <= 0) break :blk 0;
            spaces = count;
            break :blk @divTrunc(free, 2 * count);
        },
        .space_evenly => blk: {
            if (free <= 0) break :blk 0;
            spaces = count + 1;
            break :blk @divTrunc(free, count + 1);
        },
    };
    var cursor: i64 = lead;
    for (lines, 0..) |*line, k| {
        const shared: i64 = if (spaces > 0) @divFloor(2 * @as(i64, @intCast(k)) * free + spaces, 2 * spaces) else 0;
        line.pos = @intCast(std.math.clamp(cursor + shared, -@as(i64, infinity), @as(i64, infinity)));
        cursor += @as(i64, line.cross) + @as(i64, gap);
    }
}

// ---------------------------------------------------------------------------
// §4.1 The static position of an absolutely positioned child
// ---------------------------------------------------------------------------

/// CSS Position 3 §3.5.1: how the static-position rectangle of an absolutely
/// positioned child of a flex container (the container's content box) aligns the
/// child, per physical axis (x, then y): `justify-content` in the main axis, the
/// child's `align-self` in the cross axis.
pub const StaticEdge = enum { start, center, end };

/// `swapped`: as `itemAlignment`'s, for the child.
pub fn staticAlignment(info: *const FlexContainerInfo, align_self: types.AlignSelf, swapped: bool) [2]StaticEdge {
    const column = info.isColumn();
    const wrap_reverse = info.wrap == .wrap_reverse;
    const main_logical: StaticEdge = switch (justification(info.justify_content, column, info.isReverse(), info.mainFlipped())) {
        .flex_start, .space_between => .start,
        .flex_end => .end,
        .center, .space_around, .space_evenly => .center,
    };
    const cross_logical: StaticEdge = switch (itemAlignment(align_self, info.align_items, wrap_reverse, swapped)) {
        .flex_start, .stretch => .start,
        .flex_end => .end,
        .center => .center,
        .baseline => if (wrap_reverse) .end else .start,
    };
    const main = if (info.mainFlipped()) flipEdge(main_logical) else main_logical;
    const cross = if (info.crossFlipped()) flipEdge(cross_logical) else cross_logical;
    return if (column) .{ cross, main } else .{ main, cross };
}

fn flipEdge(edge: StaticEdge) StaticEdge {
    return switch (edge) {
        .start => .end,
        .center => .center,
        .end => .start,
    };
}

/// Where the margin box of an absolutely positioned child of a flex container
/// starts, from the container's content box: as the sole flex item of the
/// container, both boxes of their used size (`outer`: the child's margin box).
/// `justify-content` in the main axis (a distributed value as its fallback
/// alignment), the child's `align-self` in the cross axis.
pub fn staticPosition(info: *const FlexContainerInfo, align_self: types.AlignSelf, swapped: bool, container: zss.math.Size, outer: zss.math.Size) zss.math.Vector {
    const column = info.isColumn();
    const reverse = info.isReverse();
    const wrap_reverse = info.wrap == .wrap_reverse;
    const main_free = if (column) container.h -| outer.h else container.w -| outer.w;
    const cross_free = if (column) container.w -| outer.w else container.h -| outer.h;
    const main_logical: Unit = switch (justification(info.justify_content, column, reverse, info.mainFlipped())) {
        .flex_start, .space_between => 0,
        .flex_end => main_free,
        .center, .space_around, .space_evenly => @divTrunc(main_free, 2),
    };
    const cross_logical: Unit = switch (itemAlignment(align_self, info.align_items, wrap_reverse, swapped)) {
        .flex_start, .stretch => 0,
        .flex_end => cross_free,
        .center => @divTrunc(cross_free, 2),
        // A box alone in its baseline-sharing group is `start`-aligned (Box
        // Alignment 3 §6.2: the fallback alignment of first baseline).
        .baseline => if (wrap_reverse) cross_free else 0,
    };
    const main = if (info.mainFlipped()) main_free -| main_logical else main_logical;
    const cross = if (info.crossFlipped()) cross_free -| cross_logical else cross_logical;
    return if (column) .{ .x = cross, .y = main } else .{ .x = main, .y = cross };
}

// ---------------------------------------------------------------------------

/// Set an item's used horizontal margins (its border box starts after the left one).
fn setHorizontalMargins(subtree: Subtree.View, child: Subtree.Size, left: Unit, right: Unit) void {
    subtree.items(.margins)[child].left = left;
    subtree.items(.margins)[child].right = right;
    subtree.items(.box_offsets)[child].border_pos.x = left;
}

fn setVerticalMargins(subtree: Subtree.View, child: Subtree.Size, top: Unit, bottom: Unit) void {
    subtree.items(.margins)[child].top = top;
    subtree.items(.margins)[child].bottom = bottom;
    subtree.items(.box_offsets)[child].border_pos.y = top;
}

test "§9.7: free space goes to the items from the last to the first, each share rounded" {
    // Three items of `flex: 1 1 0` in 100px: 6400 units. Blink: the last item takes
    // round(6400 / 3) = 2133, the second round(4267 / 2) = 2134, the first the rest.
    var items = [_]Item{
        .{ .box = 0, .is_block = true, .grow = 1 },
        .{ .box = 1, .is_block = true, .grow = 1 },
        .{ .box = 2, .is_block = true, .grow = 1 },
    };
    var f: Flex = undefined;
    resolveFlexibleLengths(&f, &items, 100 * zss.math.units_per_pixel, 0);
    const upp = zss.math.units_per_pixel;
    try std.testing.expectEqual(@as(Unit, 100 * upp), items[0].target + items[1].target + items[2].target);
    try std.testing.expectEqual(@divFloor(2 * 100 * upp + 3, 6), items[2].target);
    try std.testing.expectEqual(items[2].target + 1, items[1].target);
    try std.testing.expectEqual(items[2].target, items[0].target);
}

test "§9.7: a maximum freezes an item and its share is distributed again" {
    const upp = zss.math.units_per_pixel;
    var items = [_]Item{
        .{ .box = 0, .is_block = true, .grow = 1, .max = 10 * upp },
        .{ .box = 1, .is_block = true, .grow = 1 },
        .{ .box = 2, .is_block = true, .grow = 2 },
    };
    var f: Flex = undefined;
    resolveFlexibleLengths(&f, &items, 100 * upp, 0);
    try std.testing.expectEqual(@as(Unit, 10 * upp), items[0].target);
    try std.testing.expectEqual(@as(Unit, 30 * upp), items[1].target);
    try std.testing.expectEqual(@as(Unit, 60 * upp), items[2].target);
}

test "§9.7: shrink factors are scaled by the inner flex base size; a sum below one takes a fraction" {
    const upp = zss.math.units_per_pixel;
    // 100 + 300 in 200: the overflow of 200 is shared 1 : 3.
    var items = [_]Item{
        .{ .box = 0, .is_block = true, .base = 100 * upp, .hypothetical = 100 * upp },
        .{ .box = 1, .is_block = true, .base = 300 * upp, .hypothetical = 300 * upp },
    };
    var f: Flex = undefined;
    resolveFlexibleLengths(&f, &items, 200 * upp, 0);
    try std.testing.expectEqual(@as(Unit, 50 * upp), items[0].target);
    try std.testing.expectEqual(@as(Unit, 150 * upp), items[1].target);

    // flex-grow 0.25 + 0.25 in 100px of free space: each takes a quarter of it.
    var grow = [_]Item{
        .{ .box = 0, .is_block = true, .grow = 0.25 },
        .{ .box = 1, .is_block = true, .grow = 0.25 },
    };
    resolveFlexibleLengths(&f, &grow, 100 * upp, 0);
    try std.testing.expectEqual(@as(Unit, 25 * upp), grow[0].target);
    try std.testing.expectEqual(@as(Unit, 25 * upp), grow[1].target);
}

test "alignment values against a reversed axis" {
    // §8.2: `start` / `end` are edges of the container, `flex-start` / `flex-end`
    // of the main axis.
    try std.testing.expectEqual(Justification.flex_end, justification(.start, false, true, true));
    try std.testing.expectEqual(Justification.flex_start, justification(.end, false, true, true));
    try std.testing.expectEqual(Justification.flex_start, justification(.flex_start, false, true, true));
    try std.testing.expectEqual(Justification.flex_end, justification(.right, false, false, false));
    try std.testing.expectEqual(Justification.flex_start, justification(.right, false, true, true));
    // `left` / `right` are `start` in a column.
    try std.testing.expectEqual(Justification.flex_start, justification(.right, true, false, false));
    try std.testing.expectEqual(Justification.flex_start, justification(.normal, false, false, false));
    // A row in `direction: rtl`: the main-start is the right and the writing mode's start.
    try std.testing.expectEqual(Justification.flex_start, justification(.start, false, false, true));
    try std.testing.expectEqual(Justification.flex_end, justification(.left, false, false, true));
    try std.testing.expectEqual(Justification.flex_start, justification(.right, false, false, true));
    // `row-reverse` in rtl: the main-start is the left, the writing mode's end.
    try std.testing.expectEqual(Justification.flex_end, justification(.start, false, true, false));
    try std.testing.expectEqual(Justification.flex_start, justification(.left, false, true, false));
    // §8.3: `auto` is the container's align-items; `start` follows wrap-reverse.
    try std.testing.expectEqual(Alignment.center, itemAlignment(.auto, .center, false, false));
    try std.testing.expectEqual(Alignment.stretch, itemAlignment(.auto, .normal, false, false));
    try std.testing.expectEqual(Alignment.flex_end, itemAlignment(.start, .center, true, false));
    try std.testing.expectEqual(Alignment.flex_start, itemAlignment(.flex_start, .center, true, false));
}
