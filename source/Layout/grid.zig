//! CSS Grid Layout (CSS Grid 2, https://drafts.csswg.org/css-grid-2/) for the items of
//! one grid container. The items are boxes already: block layout made them at the
//! container's width, and this lays them out again in their grid areas.
//!
//!   §7.1 … §7.3   the explicit grid: track lists with `repeat()` (integer and
//!                 auto-fill / auto-fit), line names, `grid-template-areas`
//!   §7.5 … §7.7   the implicit grid: `grid-auto-rows` / `-columns`, `grid-auto-flow`
//!   §8.3 … §8.5   line-based placement and the auto-placement algorithm
//!   §10           alignment of the items in their areas (`justify-self`,
//!                 `align-self`), `justify-content` for the columns
//!   §12           the track sizing algorithm, with items that span tracks
//!
//! Not done (a declaration that needs it is not parsed, or it is said here):
//! `subgrid`; `align-content` (the rows are packed at the start, auto rows
//! stretch); baseline alignment (as `start`); `order`; an absolutely positioned
//! child's grid area as its containing block (§9: it takes the container's padding
//! box); `masonry`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zss = @import("../zss.zig");
const BoxTree = zss.BoxTree;
const Layout = zss.Layout;
const Unit = zss.math.Unit;
const types = zss.values.types;

const Subtree = BoxTree.Subtree;
const BoxGen = @import("./BoxGen.zig");
const GridContainerInfo = BoxGen.GridContainerInfo;
const intrinsic = @import("./intrinsic.zig");
const relayout = @import("./relayout.zig");
const sizing = @import("./sizing.zig");
const solve = @import("./solve.zig");

const infinity: Unit = std.math.maxInt(Unit);

const Axis = enum { column, row };

/// The space the tracks of one axis are sized for (§12.1): a definite available
/// size, or one of the intrinsic sizing constraints (an `auto` height is the
/// max-content one).
const Space = union(enum) {
    definite: Unit,
    min_content,
    max_content,
};

/// A track sizing function with its lengths resolved.
const Breadth = union(enum) {
    auto,
    min_content,
    max_content,
    fr: f32,
    fixed: Unit,

    fn isIntrinsic(self: Breadth) bool {
        return self == .auto or self == .min_content or self == .max_content;
    }
};

const Track = struct {
    min: Breadth = .auto,
    max: Breadth = .auto,
    /// The resolved argument of `fit-content()`.
    fit_content: ?Unit = null,
    base: Unit = 0,
    limit: Unit = infinity,
    planned: Unit = 0,
    incurred: Unit = 0,
    /// How far the track may grow in the distribution under way.
    room: Unit = 0,
    /// An item of the phase under way has this track as an affected track.
    touched: bool = false,
    infinitely_growable: bool = false,
    /// An empty track of `repeat(auto-fit, …)` (§7.2.3.2): zero wide, and its
    /// gutters collapse.
    collapsed: bool = false,
    /// The number of tracks of a set (`TrackSets`): its sizes are those of all of
    /// them together. A track is a set of one.
    count: Unit = 1,
    /// The used size reported as the resolved value of the track list (§7.2.6):
    /// the size of its set divided by its count, truncated (Blink drops the
    /// remainder there; layout keeps it, `TrackSets.expand`).
    reported: Unit = 0,

    fn flex(self: Track) f32 {
        return switch (self.max) {
            .fr => |factor| factor,
            else => 0,
        };
    }

    fn isFlexible(self: Track) bool {
        return self.max == .fr;
    }
};

/// An item's place in one axis: the first track (null until it is placed) and the
/// number of tracks.
const AxisPlacement = struct {
    start: ?i32 = null,
    span: u32 = 1,

    fn end(self: AxisPlacement) i32 {
        return self.start.? + @as(i32, @intCast(self.span));
    }
};

const Item = struct {
    box: Subtree.Size,
    column: AxisPlacement = .{},
    row: AxisPlacement = .{},
    placed: bool = false,

    fn place(item: *Item, axis: Axis) *AxisPlacement {
        return switch (axis) {
            .column => &item.column,
            .row => &item.row,
        };
    }
};

const Contribution = struct {
    min_content: Unit = 0,
    max_content: Unit = 0,
    minimum: Unit = 0,
};

const Grid = struct {
    layout: *Layout,
    arena: Allocator,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    info: *const GridContainerInfo,
    /// The content width when the columns run right to left (`direction: rtl`):
    /// column areas are mirrored in it (`areaExtent`).
    mirror_width: ?Unit = null,
    items: []Item = &.{},
    /// The used column and row gap.
    gaps: [2]Unit = .{ 0, 0 },
    /// The number of repetitions of each axis's auto-repeat.
    column_repetitions: usize = 1,
    row_repetitions: usize = 1,
    /// The number of tracks of the explicit grid.
    explicit_columns: usize = 0,
    explicit_rows: usize = 0,
    /// The implicit tracks before the explicit grid: an item's track index is in the
    /// implicit grid once placement is done.
    columns_before: usize = 0,
    rows_before: usize = 0,
    column_count: usize = 0,
    row_count: usize = 0,

    fn list(g: *const Grid, axis: Axis) ?*const types.GridTrackList {
        return switch (axis) {
            .column => g.info.columns,
            .row => g.info.rows,
        };
    }

    fn autoList(g: *const Grid, axis: Axis) ?*const types.GridTrackList {
        return switch (axis) {
            .column => g.info.auto_columns,
            .row => g.info.auto_rows,
        };
    }

    fn repetitions(g: *const Grid, axis: Axis) usize {
        return switch (axis) {
            .column => g.column_repetitions,
            .row => g.row_repetitions,
        };
    }

    fn explicitCount(g: *const Grid, axis: Axis) usize {
        return switch (axis) {
            .column => g.explicit_columns,
            .row => g.explicit_rows,
        };
    }

    fn before(g: *const Grid, axis: Axis) usize {
        return switch (axis) {
            .column => g.columns_before,
            .row => g.rows_before,
        };
    }

    fn gap(g: *const Grid, axis: Axis) Unit {
        return switch (axis) {
            .column => g.gaps[0],
            .row => g.gaps[1],
        };
    }

    /// The used gaps (CSS Box Alignment 3 §8.1): a percentage is of the content
    /// box in its axis, zero while that is indefinite.
    fn resolveGaps(g: *Grid, width: ?Unit, height: ?Unit) void {
        g.gaps = .{
            solve.gap(g.env(), g.info.column_gap, g.fontBasis(), width),
            solve.gap(g.env(), g.info.row_gap, g.fontBasis(), height),
        };
    }

    fn env(g: *const Grid) *const zss.Environment {
        return g.layout.inputs.env;
    }

    fn fontBasis(g: *const Grid) types.FontBasis {
        return .{ .font_size = g.info.font_size_px, .root_font_size = g.info.root_font_size_px, .metrics = g.info.metrics };
    }
};

// ---------------------------------------------------------------------------
// Entry points
// ---------------------------------------------------------------------------

/// Lay out the items of grid container `index` (a block of `subtree`), whose content
/// box is `container_width` wide and `container_height` high (null: `auto`). Returns
/// the height of the grid: the container's `auto` content height.
pub fn layoutGrid(
    layout: *Layout,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    skip: Subtree.Size,
    container_width: Unit,
    container_height: ?Unit,
    info: *const GridContainerInfo,
) Unit {
    var arena_state = std.heap.ArenaAllocator.init(layout.allocator);
    defer arena_state.deinit();
    return layoutGridInner(layout, arena_state.allocator(), subtree, subtree_id, index, skip, container_width, container_height, info) catch 0;
}

fn layoutGridInner(
    layout: *Layout,
    arena: Allocator,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    skip: Subtree.Size,
    container_width: Unit,
    container_height: ?Unit,
    info: *const GridContainerInfo,
) !Unit {
    var g: Grid = .{ .layout = layout, .arena = arena, .subtree = subtree, .subtree_id = subtree_id, .index = index, .info = info };
    const offsets = subtree.items(.offset);
    const box_offsets = subtree.items(.box_offsets);

    // An out-of-flow child or a white-space-only text run is no grid item (§6.1).
    {
        var child = index + 1;
        while (child < index + skip) : (child += subtree.items(.skip)[child]) {
            if (!isGridItem(layout.box_tree.ptr, subtree, child)) offsets[child] = .{ .x = 0, .y = 0 };
        }
    }

    const min_height = subtree.items(.min_block_size)[index];
    const max_height = subtree.items(.max_block_size)[index];
    g.resolveGaps(container_width, container_height);
    try collectItems(&g, skip);
    neutralizePercentInlineLimits(&g);
    g.column_repetitions = autoRepetitions(&g, .column, container_width, null, 0);
    g.row_repetitions = autoRepetitions(&g, .row, container_height, if (max_height == infinity) null else max_height, min_height);
    try placeItems(&g);

    // §12.1 step 1: the columns.
    const columns = try makeTracks(&g, .column, container_width);
    _ = try sizeTracks(&g, .column, columns, .{ .definite = container_width }, if (stretchesTracks(info.justify_content)) container_width else null);
    // In `rtl` the columns are placed from the right (`areaExtent` mirrors them):
    // `left` / `right` are then the end / start of the axis.
    const column_content: types.JustifyContent = if (!info.rtl) info.justify_content else switch (info.justify_content) {
        .left => .end,
        .right => .start,
        else => |v| v,
    };
    g.mirror_width = if (info.rtl) container_width else null;
    const column_positions = try trackPositions(&g, .column, columns, container_width, column_content, .none);

    // The items in their columns (§10.3): the grid area is the containing block.
    for (g.items) |*item| {
        const area = areaExtent(&g, .column, columns, column_positions, item.column);
        // `justify-self: normal` / `stretch` sizes a non-replaced item like a block
        // in flow (auto width stretches, auto margins absorb the free space); its
        // content is laid out again at the resolved width.
        resolvePercentInlineLimits(&g, item.box, area.size);
        relayout.relayoutChild(layout, subtree, subtree_id, item.box, area.size);
        // Any other `justify-self` (Box Alignment 3 §6.1): an auto width is the
        // fit-content size in the area, and the margin box is aligned in it.
        offsets[item.box].x = area.start +| justifyItem(layout, subtree, subtree_id, item.box, area.size, info.justify_items, info.rtl);
        // A percentage height is `auto` until the rows are sized (the area is the
        // containing block, §11.1; CSS 2.1 §10.5).
        if (heightDependsOnArea(&g, item.box)) relayout.heightAsAuto(layout, subtree, subtree_id, item.box);
    }

    // §12.1 step 2: the rows, from the heights the items have at those widths.
    const rows = try makeTracks(&g, .row, container_height);
    const row_stretch: ?Unit = if (container_height != null and stretchesTracks(info.align_content)) container_height.? else null;
    var grid_height = try sizeTracks(&g, .row, rows, if (container_height) |h| .{ .definite = h } else .max_content, row_stretch);
    if (container_height == null) {
        // An `auto` height that `min-height` / `max-height` limits, or percentage
        // rows (§7.2.1: `auto` while the height depends on them, then resolved
        // against it): the rows are sized again for that height.
        // Size containment on both axes (CSS Contain 2 §3.1): the height of the
        // empty grid — its explicit rows without items —, or the explicit intrinsic
        // height (CSS Sizing 4 §5.2).
        const content = if (info.contain != .size) grid_height else if (info.explicit_height >= 0) info.explicit_height else try emptyRowsExtent(&g);
        const used = solve.clampSize(content, min_height, max_height);
        if (used != grid_height or listHasPercentage(g.list(.row)) or listHasPercentage(g.autoList(.row))) {
            const again = try makeTracks(&g, .row, used);
            _ = try sizeTracks(&g, .row, again, .{ .definite = used }, if (stretchesTracks(info.align_content)) used else null);
            @memcpy(rows, again);
            // The container keeps that height (§7.2.1: the percentages resolve
            // against the size they were `auto` for); the rows may overflow it.
            grid_height = used;
        }
    }
    // A percentage row gap is zero while the rows give the `auto` height, and then
    // of that height, which stays (measured against Chromium).
    if (container_height == null) g.resolveGaps(container_width, grid_height);
    const row_positions = try trackPositions(&g, .row, rows, container_height orelse grid_height, info.align_content, info.align_content_overflow);

    // The items in their rows (§10.4, Box Alignment 3 §6.2).
    for (g.items) |*item| {
        const box = item.box;
        const area = areaExtent(&g, .row, rows, row_positions, item.row);
        offsets[box].y = area.start;
        // §11.1: the grid area is the item's containing block, and its height is
        // definite now: a percentage height resolves against it (CSS 2.1 §10.5).
        if (subtree.items(.type)[box] == .block) resolve: {
            const node = subtree.items(.node)[box] orelse break :resolve;
            const heights = layout.computer.committedValue(.box_gen, .content_height, node) orelse break :resolve;
            const before = box_offsets[box];
            const item_flags = subtree.items(.intrinsic)[box];
            const edges_h = before.border_size.h -| before.content_size.h;
            const box_edges: Unit = if (item_flags.border_box) edges_h else 0;
            // `min-height` / `max-height` (stored for the content box).
            var limits_changed = false;
            if (areaDependentSize(&g, node, heights.min_height, area.size)) |resolved| {
                subtree.items(.min_block_size)[box] = @max(0, resolved -| box_edges);
                limits_changed = true;
            }
            if (areaDependentSize(&g, node, heights.max_height, area.size)) |resolved| {
                subtree.items(.max_block_size)[box] = @max(0, resolved -| box_edges);
                limits_changed = true;
            }
            // CSS Sizing 3 §4.2: `stretch` is the height at which the margin box
            // fills the area.
            if (item_flags.min_height_keyword == .stretch or item_flags.max_height_keyword == .stretch) {
                const fit = sizing.stretchFit(area.size, edges_h, before.border_pos.y +| subtree.items(.margins)[box].bottom);
                if (item_flags.min_height_keyword == .stretch) subtree.items(.min_block_size)[box] = fit;
                if (item_flags.max_height_keyword == .stretch) subtree.items(.max_block_size)[box] = fit;
                limits_changed = true;
            }
            const min_h = subtree.items(.min_block_size)[box];
            const max_h = subtree.items(.max_block_size)[box];
            if (areaDependentSize(&g, node, heights.height, area.size)) |resolved| {
                subtree.items(.intrinsic)[box].percent_height_auto = false;
                relayout.setContentHeight(subtree, box, solve.clampSize(@max(0, resolved -| box_edges), min_h, max_h));
                // A box with a preferred aspect ratio and an automatic width that is
                // not stretched takes its width from the height, now definite (CSS
                // Sizing 4 §4), and is aligned in its columns again.
                const inline_align = columnAlignment(layout, subtree, box, item_flags.justify_self, info.justify_items);
                const auto_margins = item_flags.margin_start_auto or item_flags.margin_end_auto;
                if (!item_flags.ratio.none() and item_flags.width == .auto and (inline_align != .stretch or auto_margins)) {
                    const height = box_offsets[box].content_size.h;
                    const edges_w = before.border_size.w -| before.content_size.w;
                    relayout.resizeItem(layout, subtree, subtree_id, box, relayout.clampBorderInlineSize(subtree, box, item_flags.ratio.inlineSize(height, edges_w, edges_h) +| edges_w));
                    relayout.setContentHeight(subtree, box, height);
                    const column_area = areaExtent(&g, .column, columns, column_positions, item.column);
                    offsets[box].x = column_area.start +| alignInColumns(layout, subtree, box, column_area.size, inline_align, info.rtl);
                }
                relayout.contentHeightBecameDefinite(layout, subtree, subtree_id, box);
            } else if (limits_changed) {
                // (A limit does not make an `auto` height definite.)
                const clamped = solve.clampSize(before.content_size.h, min_h, max_h);
                if (clamped != before.content_size.h) relayout.setContentHeight(subtree, box, clamped);
            }
        }
        const bo = box_offsets[box];
        const align_value = subtree.items(.align_self)[box].resolve(info.align_items);
        var self_align = selfAlignment(layout, subtree, box, align_value, .block);
        // A box with a preferred aspect ratio is stretched in one axis: when the
        // inline axis is not (`justify-self` other than `normal` / `stretch`, or an
        // auto margin), `align-self: normal` stretches it as `stretch` does and its
        // automatic width follows from that height (CSS Sizing 4 §4; measured
        // against Chromium, WPT grid-item-aspect-ratio-justify-self-001).
        const ratio_from_height = subtree.items(.type)[box] == .block and blk: {
            const f = subtree.items(.intrinsic)[box];
            if (f.ratio.none() or f.width != .auto or !f.stretchesBlock()) break :blk false;
            break :blk f.margin_start_auto or f.margin_end_auto or
                columnAlignment(layout, subtree, box, f.justify_self, info.justify_items) != .stretch;
        };
        if (ratio_from_height and align_value == .normal) self_align = .stretch;
        // CSS Sizing 3 §4.2: `height: stretch` fills the grid area, the item's
        // containing block, whatever its alignment, auto margins taken as zero.
        const fills = subtree.items(.type)[box] == .block and subtree.items(.intrinsic)[box].height_keyword == .stretch;
        if (fills) self_align = .stretch;
        const free = area.size -| bo.border_pos.y -| bo.border_size.h -| subtree.items(.margins)[box].bottom;
        if (subtree.items(.type)[box] == .block and !fills) {
            // §10.2: an auto margin takes the positive free space, and the item is
            // not stretched (Box Alignment 3 §6.1 "stretch").
            const flags = subtree.items(.intrinsic)[box];
            if (flags.margin_top_auto or flags.margin_bottom_auto) {
                const positive = @max(0, free);
                if (flags.margin_top_auto) offsets[box].y +|= if (flags.margin_bottom_auto) @divFloor(positive, 2) else positive;
                continue;
            }
        }
        if (self_align != .stretch) {
            offsets[box].y +|= switch (self_align) {
                // (`left` / `right` are inline-axis values only.)
                .stretch, .start, .left, .right => 0,
                .center => @divFloor(free, 2),
                .end => free,
            };
            continue;
        }
        // `normal` behaves as `stretch` for a non-replaced item with an auto height:
        // the area's height minus the item's margins.
        // (A content keyword of `height` is sized as `auto` and is not stretched.)
        if (subtree.items(.type)[box] != .block or !subtree.items(.intrinsic)[box].stretchesBlockAsItem()) continue;
        const target = area.size -| bo.border_pos.y -| subtree.items(.margins)[box].bottom -| (bo.border_size.h -| bo.content_size.h);
        const stretched = solve.clampSize(@max(0, target), subtree.items(.min_block_size)[box], subtree.items(.max_block_size)[box]);
        // The stretched height is definite (§6.2): percentage heights in the item
        // resolve against it, and an item that is a flex or grid container lays its
        // own items out in it — again only if that changes anything when the height
        // is the one it has.
        if (stretched == bo.content_size.h and relayout.isFlexOrGridContainer(layout, subtree_id, box)) {
            relayout.contentHeightNowDefinite(layout, subtree, subtree_id, box);
        } else {
            relayout.setContentHeight(subtree, box, stretched);
            relayout.contentHeightBecameDefinite(layout, subtree, subtree_id, box);
        }
        if (ratio_from_height) {
            const f = subtree.items(.intrinsic)[box];
            const height = box_offsets[box].content_size.h;
            const edges_w = bo.border_size.w -| bo.content_size.w;
            relayout.resizeItem(layout, subtree, subtree_id, box, relayout.clampBorderInlineSize(subtree, box, f.ratio.inlineSize(height, edges_w, bo.border_size.h -| bo.content_size.h) +| edges_w));
            relayout.setContentHeight(subtree, box, height);
            const column_area = areaExtent(&g, .column, columns, column_positions, item.column);
            offsets[box].x = column_area.start +| alignInColumns(layout, subtree, box, column_area.size, columnAlignment(layout, subtree, box, f.justify_self, info.justify_items), info.rtl);
            continue;
        }
        // A box with a preferred aspect ratio that `align-self: stretch` stretches
        // (not `normal`) and whose width is automatic with `justify-self: normal`
        // takes its width from the stretched height (CSS Sizing 4 §4.2: the height
        // is definite, the inline axis ratio-dependent), as Chromium does.
        // (A replaced element's or form control's own width is automatic too, and its
        // natural ratio counts: Chromium measured, a 40×20 image stretched to 100px is
        // 200px wide.)
        const item_flags = subtree.items(.intrinsic)[box];
        if ((item_flags.width == .auto or (item_flags.width == .fixed and item_flags.own_width_auto)) and
            subtree.items(.align_self)[box].resolve(info.align_items) == .stretch and
            item_flags.justify_self.resolve(info.justify_items) == .normal)
        {
            const height = box_offsets[box].content_size.h;
            if (@import("flex.zig").stretchedRatioWidth(layout, subtree, box, box_offsets[box].border_size.h)) |w| {
                relayout.resizeItem(layout, subtree, subtree_id, box, w);
                relayout.setContentHeight(subtree, box, height);
            }
        }
    }

    // The used tracks: the resolved value of `grid-template-columns` / `-rows`.
    if (subtree.items(.node)[index]) |node| {
        const box_tree = layout.box_tree.ptr;
        const entry = try box_tree.grid_tracks.getOrPut(box_tree.allocator, node);
        if (entry.found_existing) entry.value_ptr.deinit(box_tree.allocator) else entry.value_ptr.* = .{};
        entry.value_ptr.columns = try usedSizes(box_tree.allocator, columns);
        entry.value_ptr.rows = try usedSizes(box_tree.allocator, rows);
        entry.value_ptr.columns_before = @intCast(g.columns_before);
        entry.value_ptr.rows_before = @intCast(g.rows_before);
        entry.value_ptr.explicit_columns = @intCast(g.explicit_columns);
        entry.value_ptr.explicit_rows = @intCast(g.explicit_rows);
        entry.value_ptr.column_repetitions = @intCast(g.column_repetitions);
        entry.value_ptr.row_repetitions = @intCast(g.row_repetitions);
    }

    return grid_height;
}

fn usedSizes(allocator: Allocator, tracks: []const Track) ![]Unit {
    const sizes = try allocator.alloc(Unit, tracks.len);
    for (sizes, tracks) |*size, track| size.* = track.reported;
    return sizes;
}

/// The min-content and max-content inline sizes of the content box of grid container
/// `index` (§5.2): its columns sized under each constraint.
/// The extent of the rows of the grid without its items (CSS Contain 2 §3.1): the
/// explicit rows sized under a max-content constraint.
fn emptyRowsExtent(g: *const Grid) !Unit {
    var empty = g.*;
    empty.items = &.{};
    try placeItems(&empty);
    const rows = try makeTracks(&empty, .row, null);
    _ = try sizeTracks(&empty, .row, rows, .max_content, null);
    return tracksExtent(&empty, .row, rows);
}

pub fn intrinsicInlineSizes(
    layout: *Layout,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    skip: Subtree.Size,
    info: *const GridContainerInfo,
) intrinsic.Sizes {
    // Within one outermost measurement nothing is laid out, so a grid's sizes stay
    // what they were the first time (`Layout.grid_intrinsic_cache`).
    const key: BoxGen.GridContainerKey = .{ .subtree_id = subtree_id, .block_idx = index };
    if (layout.grid_intrinsic_cache.get(key)) |sizes| return sizes;
    layout.grid_intrinsic_depth += 1;
    defer {
        layout.grid_intrinsic_depth -= 1;
        if (layout.grid_intrinsic_depth == 0) layout.grid_intrinsic_cache.clearRetainingCapacity();
    }
    var arena_state = std.heap.ArenaAllocator.init(layout.allocator);
    defer arena_state.deinit();
    var g: Grid = .{ .layout = layout, .arena = arena_state.allocator(), .subtree = subtree, .subtree_id = subtree_id, .index = index, .info = info };
    const sizes = intrinsicInner(&g, skip) catch return .{ .min = 0, .max = 0 };
    layout.grid_intrinsic_cache.put(layout.allocator, key, sizes) catch {};
    return sizes;
}

fn intrinsicInner(g: *Grid, skip: Subtree.Size) !intrinsic.Sizes {
    g.resolveGaps(null, null);
    // Size containment on the inline axis (CSS Contain 2 §3.1): the grid as if empty.
    if (g.info.contain == .normal) try collectItems(g, skip);
    neutralizePercentInlineLimits(g);
    // §7.2.3.2: the width is indefinite here; a definite `max-width` or `min-width`
    // gives the number of repetitions.
    const max_width = g.subtree.items(.max_inline_size)[g.index];
    g.column_repetitions = autoRepetitions(g, .column, null, if (max_width == infinity) null else max_width, g.subtree.items(.min_inline_size)[g.index]);
    try placeItems(g);
    var result: [2]Unit = undefined;
    for ([_]Space{ .min_content, .max_content }, &result) |space, *size| {
        const columns = try makeTracks(g, .column, null);
        _ = try sizeTracks(g, .column, columns, space, null);
        size.* = tracksExtent(g, .column, columns);
    }
    return .{ .min = result[0], .max = result[1] };
}

// ---------------------------------------------------------------------------
// Items
// ---------------------------------------------------------------------------

/// Whether in-flow child `child` of a grid container is a grid item (§6.1): element
/// children are; a contiguous run of child text is wrapped in an anonymous block
/// container item — the anonymous inline formatting context generated for it —
/// unless it holds only white space, in which case it is not rendered. Out-of-flow
/// children are not items.
fn isGridItem(box_tree: *BoxTree, subtree: Subtree.View, child: Subtree.Size) bool {
    if (subtree.items(.out_of_flow)[child]) return false;
    return switch (subtree.items(.type)[child]) {
        .ifc_container => |ifc_id| box_tree.getIfc(ifc_id).has_visible_content,
        else => true,
    };
}

fn collectItems(g: *Grid, skip: Subtree.Size) !void {
    var items: std.ArrayListUnmanaged(Item) = .empty;
    const skips = g.subtree.items(.skip);
    var child = g.index + 1;
    while (child < g.index + skip) : (child += skips[child]) {
        if (!isGridItem(g.layout.box_tree.ptr, g.subtree, child)) continue;
        try items.append(g.arena, .{ .box = child });
    }
    // §6.3: the items are placed in order-modified document order.
    var ordered = false;
    const orders = try g.arena.alloc(i32, g.index + skip);
    for (items.items) |item| {
        orders[item.box] = 0;
        if (g.subtree.items(.node)[item.box]) |node| {
            if (g.layout.computer.committedValue(.box_gen, .box_style, node)) |style| orders[item.box] = style.order;
        }
        ordered = ordered or orders[item.box] != 0;
    }
    if (ordered) std.mem.sort(Item, items.items, orders, struct {
        fn lessThan(by: []const i32, a: Item, b: Item) bool {
            return by[a.box] < by[b.box];
        }
    }.lessThan);
    g.items = items.items;
}

// ---------------------------------------------------------------------------
// The explicit grid (§7)
// ---------------------------------------------------------------------------

/// Whether the rows of a grid with an `auto` height come out differently once that
/// height, the rows' own extent, is taken as definite: percentage rows (§7.2.1),
/// flexible ones (§12.7.1 finds the fr size from the free space then), an automatic
/// repetition (§7.2.3.2) and a percentage row gap.
pub fn rowsDependOnHeight(info: *const GridContainerInfo) bool {
    if (info.row_gap == .percentage or info.row_gap == .calc) return true;
    for ([_]?*const types.GridTrackList{ info.rows, info.auto_rows }) |list| {
        if (listHasPercentage(list)) return true;
        const l = list orelse continue;
        if (l.auto_repeat != .none) return true;
        for ([_][]const types.GridTrackSize{ l.leading, l.repeated, l.trailing }) |section| {
            for (section) |track| if (track.max == .fr or track.min == .fr) return true;
        }
    }
    return false;
}

fn listHasPercentage(list: ?*const types.GridTrackList) bool {
    const l = list orelse return false;
    for ([_][]const types.GridTrackSize{ l.leading, l.repeated, l.trailing }) |section| {
        for (section) |track| {
            if (breadthHasPercentage(track.min) or breadthHasPercentage(track.max)) return true;
            if (track.fit_content) |limit| if (limit == .percentage or limit == .calc) return true;
        }
    }
    return false;
}

fn breadthHasPercentage(breadth: types.GridBreadth) bool {
    return switch (breadth) {
        .size => |size| size == .percentage or size == .calc,
        else => false,
    };
}

/// A <length-percentage> of a track in layout units; null when it is a percentage
/// of an indefinite size.
fn resolveSize(g: *const Grid, size: types.LengthPercentage, base: ?Unit) ?Unit {
    return switch (size.resolveEm(g.fontBasis())) {
        .px => |px| solve.positiveLength(.px, px),
        .em, .rem => unreachable,
        .percentage => |percentage| if (base) |b| solve.positivePercentage(percentage, b) else null,
        .calc => |calc| if (base == null and solve.calcHasPercentage(g.env(), calc)) null else solve.positiveCalc(g.env(), calc, base),
    };
}

/// A track sizing function with its lengths resolved against `base`, the size of the
/// container's content box in the axis (null: indefinite, a percentage is `auto`,
/// §7.2.1).
fn resolveBreadth(g: *const Grid, breadth: types.GridBreadth, base: ?Unit) Breadth {
    return switch (breadth) {
        .auto => .auto,
        .min_content => .min_content,
        .max_content => .max_content,
        .fr => |factor| .{ .fr = factor },
        .size => |size| if (resolveSize(g, size, base)) |units| .{ .fixed = units } else .auto,
    };
}

fn resolveTrack(g: *const Grid, size: types.GridTrackSize, base: ?Unit) Track {
    var track: Track = .{ .min = resolveBreadth(g, size.min, base), .max = resolveBreadth(g, size.max, base) };
    if (size.fit_content) |limit| track.fit_content = resolveSize(g, limit, base);
    // §7.2.1: a max below the min is ignored.
    if (track.min == .fixed and track.max == .fixed and track.max.fixed < track.min.fixed) track.max = track.min;
    // A percentage that is `auto` as the min of a flexible track stays a min; as the
    // max beside a flexible min it cannot be (a <flex> is never a min).
    return track;
}

/// The number of repetitions of the auto-repeat of `axis` (§7.2.3.2): with a definite
/// size (or max size) the most that do not overflow the content box, else with a
/// definite min size the fewest that fill it, else one. A track counts with its max
/// track sizing function if that is definite, else with its min.
fn autoRepetitions(g: *const Grid, axis: Axis, size: ?Unit, max_size: ?Unit, min_size: Unit) usize {
    const l = g.list(axis) orelse return 1;
    if (l.auto_repeat == .none) return 1;
    const available = size orelse max_size;
    const base = size;
    var fixed: Unit = 0;
    for (l.leading) |track| fixed +|= definiteTrackSize(g, track, base);
    for (l.trailing) |track| fixed +|= definiteTrackSize(g, track, base);
    var repeated: Unit = 0;
    for (l.repeated) |track| repeated +|= definiteTrackSize(g, track, base);
    const gutter = g.gap(axis);
    const others: Unit = @intCast(l.leading.len + l.trailing.len);
    const per: Unit = @intCast(l.repeated.len);
    // total(n) = fixed + n * repeated + gutter * (others + n * per - 1)
    const step = @max(1, repeated +| gutter *| per);
    const constant = fixed +| gutter *| (others - 1);
    const max_repetitions = @max(1, (types.grid_max_tracks -| (l.leading.len + l.trailing.len)) / @max(1, l.repeated.len));
    var count: usize = 1;
    if (available) |a| {
        const room = a -| constant;
        if (room > 0) count = @intCast(@max(1, @divFloor(room, step)));
    } else if (min_size > 0) {
        const need = min_size -| constant;
        if (need > 0) count = @intCast(@max(1, @divFloor(need +| (step - 1), step)));
    }
    return @min(count, max_repetitions);
}

fn definiteTrackSize(g: *const Grid, size: types.GridTrackSize, base: ?Unit) Unit {
    const track = resolveTrack(g, size, base);
    if (track.max == .fixed) {
        return if (track.min == .fixed) @max(track.max.fixed, track.min.fixed) else track.max.fixed;
    }
    if (track.min == .fixed) return track.min.fixed;
    return 0;
}

/// The lines of `axis` that have the name `text`, as zero-based line indexes of the
/// explicit grid in ascending order (§8.3): the lines named so in the track list,
/// and for `<area>-start` / `<area>-end` the edges of that named area (§7.3.2).
fn namedLines(g: *const Grid, axis: Axis, text: []const u8, out: *std.ArrayListUnmanaged(i32)) !void {
    out.clearRetainingCapacity();
    if (text.len == 0) return;
    if (g.list(axis)) |l| {
        if (g.env().findGridIdent(text)) |id| {
            const reps = g.repetitions(axis);
            for (l.names) |name| {
                if (name.name != id) continue;
                switch (name.section) {
                    .leading => try out.append(g.arena, name.line),
                    .repeated => for (0..reps) |r| try out.append(g.arena, @intCast(l.leading.len + r * l.repeated.len + name.line)),
                    .trailing => try out.append(g.arena, @intCast(l.leading.len + reps * l.repeated.len + name.line)),
                }
            }
        }
    }
    if (g.info.areas) |areas| {
        const Edge = enum { start, end };
        for ([_]struct { []const u8, Edge }{ .{ "-start", .start }, .{ "-end", .end } }) |suffix| {
            if (!std.mem.endsWith(u8, text, suffix[0])) continue;
            const area_name = g.env().findGridIdent(text[0 .. text.len - suffix[0].len]) orelse continue;
            const area = areas.find(area_name) orelse continue;
            try out.append(g.arena, switch (axis) {
                .column => if (suffix[1] == .start) area.column_start else area.column_end,
                .row => if (suffix[1] == .start) area.row_start else area.row_end,
            });
        }
    }
    std.mem.sort(i32, out.items, {}, std.sort.asc(i32));
    // A line named twice is one line.
    var kept: usize = 0;
    for (out.items) |line| {
        if (kept != 0 and out.items[kept - 1] == line) continue;
        out.items[kept] = line;
        kept += 1;
    }
    out.shrinkRetainingCapacity(kept);
}

/// The line a `<grid-line>` that is no span names, as a zero-based line index of the
/// explicit grid (negative: an implicit line before it), §8.3.
fn resolveLine(g: *const Grid, axis: Axis, line: types.GridLine, edge: enum { start, end }, scratch: *std.ArrayListUnmanaged(i32)) !i32 {
    const count: i32 = @intCast(g.explicitCount(axis));
    const text = g.env().gridIdentText(line.name);
    var number: i32 = line.number;
    if (number == 0) {
        // <custom-ident>: the edge of the named area (the first line named
        // `<ident>-start` / `-end`), else as `1 <ident>`.
        const suffixed = try std.fmt.allocPrint(g.arena, "{s}{s}", .{ text, if (edge == .start) "-start" else "-end" });
        try namedLines(g, axis, suffixed, scratch);
        if (scratch.items.len != 0) return scratch.items[0];
        number = 1;
    }
    if (line.name == 0) return if (number > 0) number - 1 else count + 1 + number;
    // The Nth line with the name; when there are fewer, the implicit lines on that
    // side all have it.
    try namedLines(g, axis, text, scratch);
    const named: i32 = @intCast(scratch.items.len);
    if (number > 0) {
        if (number <= named) return scratch.items[@intCast(number - 1)];
        return count + (number - named);
    }
    const from_end = -number;
    if (from_end <= named) return scratch.items[@intCast(named - from_end)];
    return -(from_end - named);
}

/// The line a span reaches from the definite line `from` (§8.3): `forward` for an end
/// line, backward for a start line.
fn resolveSpan(g: *const Grid, axis: Axis, span: types.GridLine, from: i32, forward: bool, scratch: *std.ArrayListUnmanaged(i32)) !i32 {
    const n: i32 = @max(1, span.number);
    if (span.name == 0) return if (forward) from + n else from - n;
    const count: i32 = @intCast(g.explicitCount(axis));
    try namedLines(g, axis, g.env().gridIdentText(span.name), scratch);
    var left = n;
    if (forward) {
        for (scratch.items) |line| {
            if (line <= from) continue;
            left -= 1;
            if (left == 0) return line;
        }
        return @max(count, from) + left;
    }
    var i = scratch.items.len;
    while (i > 0) {
        i -= 1;
        const line = scratch.items[i];
        if (line >= from) continue;
        left -= 1;
        if (left == 0) return line;
    }
    return @min(0, from) - left;
}

/// An item's place in one axis from its two <grid-line>s (§8.3, with the conflict
/// handling of §8.3.1).
fn resolveAxis(g: *const Grid, axis: Axis, start: types.GridLine, end: types.GridLine, scratch: *std.ArrayListUnmanaged(i32)) !AxisPlacement {
    const s: ?i32 = if (start.kind == .line) try resolveLine(g, axis, start, .start, scratch) else null;
    const e: ?i32 = if (end.kind == .line) try resolveLine(g, axis, end, .end, scratch) else null;
    if (s != null and e != null) {
        // Lines the wrong way round are swapped; equal lines keep the start.
        const first = @min(s.?, e.?);
        const last = @max(s.?, e.?);
        return .{ .start = first, .span = @intCast(@max(1, last - first)) };
    }
    if (s) |first| {
        const last = if (end.kind == .span) try resolveSpan(g, axis, end, first, true, scratch) else first + 1;
        return .{ .start = first, .span = @intCast(@max(1, last - first)) };
    }
    if (e) |last| {
        const first = if (start.kind == .span) try resolveSpan(g, axis, start, last, false, scratch) else last - 1;
        return .{ .start = first, .span = @intCast(@max(1, last - first)) };
    }
    // Automatic position: a span of the start line, else of the end line; a span
    // to a named line is a span of 1.
    const span = if (start.kind == .span) start else if (end.kind == .span) end else return .{};
    return .{ .span = if (span.name != 0) 1 else @intCast(@max(1, span.number)) };
}

// ---------------------------------------------------------------------------
// Placement (§8.5)
// ---------------------------------------------------------------------------

/// The occupied cells of the implicit grid, by major track (the axis the auto flow
/// adds tracks to) and minor track.
const Occupancy = struct {
    allocator: Allocator,
    majors: std.ArrayListUnmanaged(std.DynamicBitSetUnmanaged) = .empty,

    fn isFree(o: *const Occupancy, major: usize, major_span: usize, minor: usize, minor_span: usize) bool {
        var m = major;
        while (m < major + major_span and m < o.majors.items.len) : (m += 1) {
            const bits = &o.majors.items[m];
            var i = minor;
            while (i < minor + minor_span and i < bits.bit_length) : (i += 1) {
                if (bits.isSet(i)) return false;
            }
        }
        return true;
    }

    fn occupy(o: *Occupancy, major: usize, major_span: usize, minor: usize, minor_span: usize) !void {
        while (o.majors.items.len < major + major_span) try o.majors.append(o.allocator, .{});
        for (o.majors.items[major .. major + major_span]) |*bits| {
            if (bits.bit_length < minor + minor_span) try bits.resize(o.allocator, minor + minor_span, false);
            bits.setRangeValue(.{ .start = minor, .end = minor + minor_span }, true);
        }
    }
};

fn placeItems(g: *Grid) !void {
    // The explicit grid: the tracks of the track lists and of the named areas.
    const areas: types.GridAreas = if (g.info.areas) |a| a.* else .{};
    g.explicit_columns = @max(if (g.list(.column)) |l| l.trackCount(g.column_repetitions) else 0, areas.columns);
    g.explicit_rows = @max(if (g.list(.row)) |l| l.trackCount(g.row_repetitions) else 0, areas.rows);

    var scratch: std.ArrayListUnmanaged(i32) = .empty;
    for (g.items) |*item| {
        const placement: BoxGen.GridItemPlacement = if (g.subtree.items(.type)[item.box] == .ifc_container)
            .{}
        else
            g.layout.box_tree.ptr.grid_items.get(.{ .subtree_id = g.subtree_id, .block_idx = item.box }) orelse .{};
        item.column = try resolveAxis(g, .column, placement.column_start, placement.column_end, &scratch);
        item.row = try resolveAxis(g, .row, placement.row_start, placement.row_end, &scratch);
        item.placed = false;
    }

    // Implicit tracks before the explicit grid come only from definite positions:
    // every index becomes one of the implicit grid.
    var first_column: i32 = 0;
    var first_row: i32 = 0;
    for (g.items) |item| {
        if (item.column.start) |start| first_column = @min(first_column, start);
        if (item.row.start) |start| first_row = @min(first_row, start);
    }
    g.columns_before = @intCast(-first_column);
    g.rows_before = @intCast(-first_row);
    for (g.items) |*item| {
        if (item.column.start) |*start| start.* -= first_column;
        if (item.row.start) |*start| start.* -= first_row;
    }

    const major: Axis = if (g.info.auto_flow.column) .column else .row;
    const minor: Axis = if (g.info.auto_flow.column) .row else .column;
    const dense = g.info.auto_flow.dense;
    var occupancy: Occupancy = .{ .allocator = g.arena };

    // 1. The items with a definite position in both axes.
    for (g.items) |*item| {
        const a = item.place(major);
        const b = item.place(minor);
        if (a.start == null or b.start == null) continue;
        try occupancy.occupy(@intCast(a.start.?), a.span, @intCast(b.start.?), b.span);
        item.placed = true;
    }

    // 2. The items locked to a major track: the first free minor position in it,
    //    past the items this step placed in that track before (not with `dense`).
    var cursors: std.AutoHashMapUnmanaged(i32, usize) = .empty;
    for (g.items) |*item| {
        const a = item.place(major);
        const b = item.place(minor);
        if (item.placed or a.start == null) continue;
        var position: usize = if (dense) 0 else cursors.get(a.start.?) orelse 0;
        while (!occupancy.isFree(@intCast(a.start.?), a.span, position, b.span)) position += 1;
        b.start = @intCast(position);
        try occupancy.occupy(@intCast(a.start.?), a.span, position, b.span);
        try cursors.put(g.arena, a.start.?, position + b.span);
        item.placed = true;
    }

    // 3. The minor tracks of the implicit grid: the explicit ones, those the items
    //    with a definite minor position need, and the widest span among the others.
    var minor_count: usize = g.explicitCount(minor) + g.before(minor);
    for (g.items) |*item| {
        const b = item.place(minor);
        minor_count = @max(minor_count, if (b.start) |start| @as(usize, @intCast(start)) + b.span else b.span);
    }

    // 4. The remaining items, at the auto-placement cursor.
    var cursor_major: usize = 0;
    var cursor_minor: usize = 0;
    for (g.items) |*item| {
        if (item.placed) continue;
        const a = item.place(major);
        const b = item.place(minor);
        if (b.start) |start| {
            const position: usize = @intCast(start);
            if (dense) {
                cursor_major = 0;
            } else if (position < cursor_minor) cursor_major += 1;
            cursor_minor = position;
            while (!occupancy.isFree(cursor_major, a.span, cursor_minor, b.span)) cursor_major += 1;
        } else {
            if (dense) {
                cursor_major = 0;
                cursor_minor = 0;
            }
            search: while (true) {
                while (cursor_minor + b.span <= minor_count) : (cursor_minor += 1) {
                    if (occupancy.isFree(cursor_major, a.span, cursor_minor, b.span)) break :search;
                }
                cursor_major += 1;
                cursor_minor = 0;
            }
            b.start = @intCast(cursor_minor);
        }
        a.start = @intCast(cursor_major);
        try occupancy.occupy(cursor_major, a.span, cursor_minor, b.span);
        item.placed = true;
    }

    var major_count: usize = g.explicitCount(major) + g.before(major);
    for (g.items) |*item| major_count = @max(major_count, @as(usize, @intCast(item.place(major).end())));
    switch (major) {
        .row => {
            g.row_count = major_count;
            g.column_count = minor_count;
        },
        .column => {
            g.column_count = major_count;
            g.row_count = minor_count;
        },
    }
}

// ---------------------------------------------------------------------------
// Tracks
// ---------------------------------------------------------------------------

/// The tracks of `axis` with their sizing functions (§7.2, §7.6): explicit tracks
/// from the track list, the others from `grid-auto-rows` / `-columns` (its pattern
/// repeats, and ends at the track before the explicit grid). `base` is the size of
/// the container's content box in the axis, for percentages.
fn makeTracks(g: *Grid, axis: Axis, base: ?Unit) ![]Track {
    const count = switch (axis) {
        .column => g.column_count,
        .row => g.row_count,
    };
    const tracks = try g.arena.alloc(Track, count);
    const l = g.list(axis);
    const reps = g.repetitions(axis);
    const listed: usize = if (l) |list| list.trackCount(reps) else 0;
    const pattern: []const types.GridTrackSize = if (g.autoList(axis)) |auto| auto.leading else &.{types.GridTrackSize.auto};
    const first: usize = g.before(axis);
    for (tracks, 0..) |*track, i| {
        if (i >= first and i - first < listed) {
            track.* = resolveTrack(g, l.?.track(i - first, reps), base);
        } else if (i < first) {
            const from_end = first - i;
            track.* = resolveTrack(g, pattern[(pattern.len - (from_end % pattern.len)) % pattern.len], base);
        } else {
            track.* = resolveTrack(g, pattern[(i - first - listed) % pattern.len], base);
        }
    }
    // §7.2.3.2: an empty track of `repeat(auto-fit, …)` collapses.
    if (l) |list| if (list.auto_repeat == .auto_fit) {
        for (tracks, 0..) |*track, i| {
            if (i < first or !list.isAutoRepeated(i - first, reps)) continue;
            const occupied = for (g.items) |*item| {
                const place = item.place(axis);
                if (place.start.? <= i and i < place.end()) break true;
            } else false;
            if (!occupied) track.* = .{ .min = .{ .fixed = 0 }, .max = .{ .fixed = 0 }, .collapsed = true };
        }
    };
    return tracks;
}

/// The gutter before track `i`: none before the first track that is not collapsed
/// and none before a collapsed one (§7.2.3.2: its gutters collapse).
fn gutterBefore(g: *const Grid, axis: Axis, tracks: []const Track, i: usize) Unit {
    if (tracks[i].collapsed) return 0;
    for (tracks[0..i]) |track| {
        if (!track.collapsed) return g.gap(axis);
    }
    return 0;
}

/// The gutters inside the span `start .. end`.
fn guttersIn(g: *const Grid, axis: Axis, tracks: []const Track, start: usize, end: usize) Unit {
    var visible: Unit = 0;
    for (tracks[start..end]) |track| {
        if (!track.collapsed) visible +|= track.count;
    }
    return if (visible > 1) g.gap(axis) *| (visible - 1) else 0;
}

/// The size of the grid in `axis`: the tracks and the gutters between them.
fn tracksExtent(g: *const Grid, axis: Axis, tracks: []const Track) Unit {
    var total: Unit = guttersIn(g, axis, tracks, 0, tracks.len);
    for (tracks) |track| total +|= track.base;
    return total;
}

fn stretchesTracks(content: types.JustifyContent) bool {
    return content == .normal or content == .stretch;
}

/// The start edge of every track in the container's content box, with the tracks
/// distributed along the axis by `content` (Box Alignment 3 §5.1, CSS Grid 2 §10.5).
fn trackPositions(g: *const Grid, axis: Axis, tracks: []const Track, container: Unit, content: types.JustifyContent, overflow: types.OverflowPosition) ![]Unit {
    const positions = try g.arena.alloc(Unit, tracks.len);
    var visible: Unit = 0;
    for (tracks) |track| {
        if (!track.collapsed) visible += 1;
    }
    const free = container -| tracksExtent(g, axis, tracks);
    var start: Unit = 0;
    var between: Unit = 0;
    if (visible > 0) switch (content) {
        .normal, .stretch, .start, .flex_start, .left, .baseline => {},
        // Overflowing tracks do not move before the start edge with a distribution
        // (its fallback is `start`), they do with `center` and `end`.
        .end, .flex_end, .right => start = free,
        .center => start = @divFloor(free, 2),
        .space_between => if (free > 0 and visible > 1) {
            between = @divFloor(free, visible - 1);
        },
        .space_around => if (free > 0) {
            between = @divFloor(free, visible);
            start = @divFloor(between, 2);
        },
        .space_evenly => if (free > 0) {
            between = @divFloor(free, visible + 1);
            start = between;
        },
    };
    // `safe` (CSS Box Alignment 3 §4.4): overflowing tracks start at the start edge.
    if (overflow == .safe and free < 0) start = 0;
    var position = start;
    var seen = false;
    for (tracks, positions) |track, *out| {
        if (!track.collapsed) {
            if (seen) position +|= g.gap(axis) +| between;
            seen = true;
        }
        out.* = position;
        position +|= track.base;
    }
    return positions;
}

/// The start and size of the grid area `place` in `axis`.
fn areaExtent(g: *const Grid, axis: Axis, tracks: []const Track, positions: []const Unit, place: AxisPlacement) struct { start: Unit, size: Unit } {
    const first: usize = @intCast(place.start.?);
    const last: usize = @min(tracks.len, first + place.span) - 1;
    const start = positions[first];
    const size = @max(0, positions[last] +| tracks[last].base -| start);
    // Columns in `rtl` run from the right edge of the content box.
    if (axis == .column) if (g.mirror_width) |w| return .{ .start = w -| start -| size, .size = size };
    return .{ .start = start, .size = size };
}

// ---------------------------------------------------------------------------
// Item contributions (§12.5 "min-content contribution", "minimum contribution")
// ---------------------------------------------------------------------------

/// What grid item `item` asks of the tracks it spans in `axis`: the outer
/// min-content and max-content sizes, and the minimum contribution — the outer size
/// its minimum size gives, where `min-width` / `min-height: auto` is the automatic
/// minimum of §6.6.
fn contribution(g: *const Grid, item: *const Item, axis: Axis, tracks: []const Track) Contribution {
    const subtree = g.subtree;
    const box = item.box;
    const bo = subtree.items(.box_offsets)[box];
    const place = switch (axis) {
        .column => item.column,
        .row => item.row,
    };
    const first: usize = @intCast(place.start.?);
    const spanned = tracks[first..@min(tracks.len, first + place.span)];

    // §6.6: the automatic minimum size is content-based only for an item that is no
    // scroll container, spans a track with an `auto` min track sizing function and,
    // if it spans several tracks, no flexible one.
    var spans_auto_min = false;
    var spans_flexible = false;
    var fixed_max: ?Unit = 0;
    for (spanned) |track| {
        if (track.min == .auto) spans_auto_min = true;
        if (track.isFlexible()) spans_flexible = true;
        if (fixed_max) |*sum| switch (track.max) {
            .fixed => |size| sum.* +|= size,
            else => fixed_max = null,
        };
    }
    const content_based = spans_auto_min and !(spanned.len > 1 and spans_flexible);

    switch (axis) {
        .column => switch (subtree.items(.type)[box]) {
            .block => {
                const flags = subtree.items(.intrinsic)[box];
                const margins = subtree.items(.specified_margins)[box];
                const margin_sum: Unit = margins[0] +| margins[1];
                // A percentage padding is zero here (CSS Sizing 3 §5.2.1c): the item's
                // area, its containing block, is what the tracks are being sized for.
                const edges = relayout.contributionInlineEdges(g.layout, subtree, box) orelse bo.border_size.w -| bo.content_size.w;
                var sizes = intrinsic.blockBorderBoxSizes(g.layout, subtree, g.subtree_id, box);
                if (flags.width != .fixed) {
                    sizes.min = relayout.clampBorderInlineSize(subtree, box, sizes.min);
                    sizes.max = relayout.clampBorderInlineSize(subtree, box, sizes.max);
                }
                // (After the limits, which hold for the used edges.)
                sizes = intrinsic.withoutPercentPadding(g.layout, subtree, box, sizes);
                var result: Contribution = .{ .min_content = sizes.min +| margin_sum, .max_content = sizes.max +| margin_sum };
                result.minimum = if (flags.width == .fixed)
                    // A definite preferred size: the min-content contribution.
                    result.min_content
                else if (!flags.min_width_auto)
                    subtree.items(.min_inline_size)[box] +| edges +| margin_sum
                else if (!content_based or subtree.items(.overflow)[box].scrollContainer())
                    edges +| margin_sum
                else blk: {
                    // The content size suggestion, clamped by `max-width` and, where
                    // every spanned track has a fixed max, by what fits the area.
                    const content_sizes = intrinsic.contentBorderBoxSizes(g.layout, subtree, g.subtree_id, box);
                    const clamped = relayout.clampBorderInlineSize(subtree, box, content_sizes.min);
                    var content = intrinsic.withoutPercentPadding(g.layout, subtree, box, .{ .min = clamped, .max = clamped }).min;
                    if (fixed_max) |sum| {
                        const area = sum +| guttersIn(g, axis, tracks, first, first + spanned.len);
                        content = @min(content, @max(edges, area -| margin_sum));
                    }
                    break :blk content +| margin_sum;
                };
                return result;
            },
            else => {
                const sizes = intrinsic.childSizes(g.layout, subtree, g.subtree_id, box);
                return .{ .min_content = sizes.min, .max_content = sizes.max, .minimum = if (content_based) sizes.min else 0 };
            },
        },
        .row => {
            // The item is laid out at its width: its outer height is both content
            // sizes (the top margin is `border_pos.y`).
            const margin_sum = bo.border_pos.y +| subtree.items(.margins)[box].bottom;
            const outer = margin_sum +| bo.border_size.h;
            var result: Contribution = .{ .min_content = outer, .max_content = outer, .minimum = outer };
            if (subtree.items(.type)[box] == .block) {
                const flags = subtree.items(.intrinsic)[box];
                const edges = bo.border_size.h -| bo.content_size.h;
                if (flags.height_auto) {
                    if (!flags.min_height_auto) {
                        result.minimum = @min(outer, subtree.items(.min_block_size)[box] +| edges +| margin_sum);
                    } else if (!content_based or subtree.items(.overflow)[box].scrollContainer()) {
                        result.minimum = edges +| margin_sum;
                    }
                }
            } else if (!content_based) result.minimum = 0;
            return result;
        },
    }
}

/// A contribution limited by the fixed max track sizing functions of the tracks the
/// item spans, and no less than its minimum contribution (§12.5).
fn limited(g: *const Grid, axis: Axis, tracks: []const Track, first: usize, span: usize, size: Unit, minimum: Unit) Unit {
    var sum: Unit = guttersIn(g, axis, tracks, first, first + span);
    for (tracks[first .. first + span]) |track| switch (track.max) {
        .fixed => |max| sum +|= max *| track.count,
        // The argument of `fit-content()` is such a limit.
        else => sum +|= track.fit_content orelse return @max(size, minimum),
    };
    return @max(@min(size, sum), minimum);
}

// ---------------------------------------------------------------------------
// The track sizing algorithm (§12.3)
// ---------------------------------------------------------------------------

const Phase = enum {
    /// Base sizes of tracks with an intrinsic min track sizing function, for the
    /// items' minimum contributions.
    intrinsic_minimums,
    /// Base sizes of tracks with a `min-content` or `max-content` min, for the
    /// min-content contributions.
    content_minimums,
    /// Base sizes of tracks with a `max-content` min (and `auto` under a max-content
    /// constraint), for the max-content contributions.
    max_content_minimums,
    /// Growth limits of tracks with an intrinsic max, for the min-content contributions.
    intrinsic_maximums,
    /// Growth limits of tracks with a `max-content` or `auto` max, for the
    /// max-content contributions.
    max_content_maximums,

    fn affectsBase(phase: Phase) bool {
        return switch (phase) {
            .intrinsic_minimums, .content_minimums, .max_content_minimums => true,
            .intrinsic_maximums, .max_content_maximums => false,
        };
    }
};

/// Sizes `tracks` (§12.3 – §12.8), and with `stretch` (the container's size in the
/// axis) also stretches its `auto` tracks (§12.8). Returns the extent of the tracks
/// before stretching.
///
/// The algorithm runs on track sets, as Blink runs it (`GridSizingTrackCollection`):
/// the tracks are cut into ranges at the lines where an item starts or ends and at
/// the edges of each repeater (a `repeat()`, the auto-repeat, the implicit tracks; a
/// track written out is a repeater of its own), and a range has one set per track
/// definition of its repeater. A set has the sizes of all of its tracks together,
/// shares of free space are weighted by its track count, and a track is the size of
/// its set divided by the count (measured, grid-layout-probe "track sets": the 12
/// columns of `repeat(12, minmax(0, 1fr))` in 752px are 2602 units each, written out
/// they are 2602, 2603, 2603, …). The items always cover whole ranges, so their
/// areas keep the full size of the sets.
fn sizeTracks(g: *Grid, axis: Axis, tracks: []Track, space: Space, stretch: ?Unit) !Unit {
    if (tracks.len == 0) return 0;

    const contributions = try g.arena.alloc(Contribution, g.items.len);
    for (g.items, contributions) |*item, *out| out.* = contribution(g, item, axis, tracks);
    const ts = try TrackSets.build(g, axis, tracks);
    const sets = ts.sets;
    const places = ts.places;

    // §12.4 Initialize track sizes.
    for (sets) |*set| {
        set.base = switch (set.min) {
            .fixed => |size| size *| set.count,
            else => 0,
        };
        set.limit = switch (set.max) {
            .fixed => |size| size *| set.count,
            else => infinity,
        };
        if (set.limit < set.base) set.limit = set.base;
        set.infinitely_growable = false;
    }

    // §12.5 Resolve intrinsic track sizes.
    // 2. The items that span one track.
    for (places, contributions) |place, c| {
        if (place.tracks != 1) continue;
        const track = &sets[place.start];
        // The items of a flexible track are taken with those that span one (step 4).
        if (track.isFlexible()) continue;
        switch (track.min) {
            .min_content => track.base = @max(track.base, c.min_content),
            .max_content => track.base = @max(track.base, c.max_content),
            .auto => track.base = @max(track.base, switch (space) {
                .definite => c.minimum,
                // Under a min-content / max-content constraint: the limited
                // min-content contribution.
                .min_content, .max_content => limited(g, axis, sets, place.start, 1, c.min_content, c.minimum),
            }),
            .fixed, .fr => {},
        }
        switch (track.max) {
            .min_content => track.limit = maxLimit(track.limit, c.min_content),
            .max_content, .auto => {
                track.limit = maxLimit(track.limit, c.max_content);
                // `fit-content()`: the growth limit is clamped by its argument.
                if (track.fit_content) |limit| track.limit = @min(track.limit, limit);
            },
            .fixed, .fr => {},
        }
        if (track.limit < track.base) track.limit = track.base;
    }

    // 3. The items that span several tracks, none of them flexible, by the number
    //    of tracks they span (not of sets: Blink's `SpanSize`).
    var span: u32 = 2;
    while (true) {
        var next_span: ?u32 = null;
        var any = false;
        for (places) |place| {
            if (place.tracks < span or spansFlexible(sets, place)) continue;
            if (place.tracks == span) any = true else next_span = if (next_span) |n| @min(n, place.tracks) else place.tracks;
        }
        if (any) try accommodate(g, axis, sets, places, contributions, space, span, false);
        span = next_span orelse break;
    }
    // 4. The items that span a flexible track, together: only the flexible tracks grow.
    try accommodate(g, axis, sets, places, contributions, space, 0, true);

    // 5. A growth limit that is still infinite is the base size.
    for (sets) |*set| {
        if (set.limit == infinity) set.limit = set.base;
    }

    // §12.6 Maximize tracks.
    try maximize(g, axis, sets, space);

    // §12.7 Expand flexible tracks.
    expandFlexible(g, axis, sets, places, contributions, space);

    const extent = tracksExtent(g, axis, sets);
    if (stretch) |container| try stretchAutoTracks(g, axis, sets, container);
    ts.expand(tracks);
    return extent;
}

/// Where an item lies in the track sets: its first set, the number of sets and the
/// number of tracks it spans.
const SetPlace = struct {
    start: usize,
    span: usize,
    tracks: u32,
};

const TrackSets = struct {
    sets: []Track,
    ranges: []const Range,
    /// Per item of the grid.
    places: []const SetPlace,

    const Range = struct {
        start: usize,
        len: usize,
        first_set: usize,
        set_count: usize,
    };

    fn build(g: *Grid, axis: Axis, tracks: []const Track) !TrackSets {
        const n = tracks.len;
        const cut = try g.arena.alloc(bool, n + 1);
        @memset(cut, false);
        cut[0] = true;
        cut[n] = true;
        const first = g.before(axis);
        const reps = g.repetitions(axis);
        const l = g.list(axis);
        const listed: usize = if (l) |list| list.trackCount(reps) else 0;
        cut[@min(n, first)] = true;
        cut[@min(n, first + listed)] = true;
        cut[@min(n, first + g.explicitCount(axis))] = true;
        if (l) |list| {
            // Every line of the track list cuts, but the lines inside a repeater.
            for (0..listed + 1) |i| cut[@min(n, first + i)] = true;
            for (list.repeats) |r| {
                const s = sectionStart(list, r.section, reps) + r.start;
                for (s + 1..s + @as(usize, r.size) * r.count) |i| cut[@min(n, first + i)] = false;
            }
            if (list.auto_repeat != .none) {
                const s = list.leading.len;
                for (s + 1..s + list.repeated.len * reps) |i| cut[@min(n, first + i)] = false;
            }
        }
        for (g.items) |*item| {
            const place = item.place(axis).*;
            const start: usize = @intCast(place.start.?);
            cut[@min(n, start)] = true;
            cut[@min(n, start + place.span)] = true;
        }

        var range_count: usize = 0;
        for (cut[1..]) |c| {
            if (c) range_count += 1;
        }
        const ranges = try g.arena.alloc(Range, range_count);
        const range_of = try g.arena.alloc(u32, n);
        var set_total: usize = 0;
        {
            var a: usize = 0;
            var r: usize = 0;
            for (1..n + 1) |b| {
                if (!cut[b]) continue;
                const size = repeaterSize(g, axis, l, listed, a);
                ranges[r] = .{ .start = a, .len = b - a, .first_set = set_total, .set_count = @min(size, b - a) };
                set_total += ranges[r].set_count;
                @memset(range_of[a..b], @intCast(r));
                r += 1;
                a = b;
            }
        }
        const sets = try g.arena.alloc(Track, set_total);
        for (ranges) |range| {
            const size = repeaterSize(g, axis, l, listed, range.start);
            for (0..range.set_count) |i| {
                // Set `i` has the definition of the range's track `i`: the repeater's
                // definitions in order from the range's offset in it.
                var set = tracks[range.start + i];
                set.count = @intCast(range.len / size + @intFromBool(i < range.len % size));
                if (set.fit_content) |fit| set.fit_content = fit *| set.count;
                sets[range.first_set + i] = set;
            }
        }
        const places = try g.arena.alloc(SetPlace, g.items.len);
        for (g.items, places) |*item, *out| {
            const place = item.place(axis).*;
            const start: usize = @intCast(place.start.?);
            const end = @min(n, start + place.span);
            const first_range = ranges[range_of[start]];
            const last_range = ranges[range_of[end - 1]];
            out.* = .{
                .start = first_range.first_set,
                .span = last_range.first_set + last_range.set_count - first_range.first_set,
                .tracks = @intCast(end - start),
            };
        }
        return .{ .sets = sets, .ranges = ranges, .places = places };
    }

    /// The number of track definitions of the repeater that track `a` is in.
    fn repeaterSize(g: *const Grid, axis: Axis, l: ?*const types.GridTrackList, listed: usize, a: usize) usize {
        const first = g.before(axis);
        if (a >= first and a - first < listed) {
            const list = l.?;
            const reps = g.repetitions(axis);
            const i = a - first;
            for (list.repeats) |r| {
                const s = sectionStart(list, r.section, reps) + r.start;
                if (i >= s and i < s + @as(usize, r.size) * r.count) return r.size;
            }
            if (list.auto_repeat != .none and i >= list.leading.len and i < list.leading.len + list.repeated.len * reps) return list.repeated.len;
            return 1;
        }
        // The implicit tracks: `grid-auto-rows` / `-columns` is one repeater.
        return if (g.autoList(axis)) |auto| @max(1, auto.leading.len) else 1;
    }

    fn sectionStart(list: *const types.GridTrackList, section: types.GridTrackList.Section, reps: usize) usize {
        return switch (section) {
            .leading => 0,
            .repeated => list.leading.len,
            .trailing => list.leading.len + list.repeated.len * reps,
        };
    }

    /// The sizes of the tracks from those of their sets: each the size of its set
    /// divided by its count, truncated; layout gives what that drops in a range to
    /// its last track, so that a range keeps the size of its sets (Blink's set
    /// offsets) — no item ends inside a range.
    fn expand(ts: TrackSets, tracks: []Track) void {
        for (ts.ranges) |range| {
            const sets = ts.sets[range.first_set..][0..range.set_count];
            var total: Unit = 0;
            for (sets) |set| total +|= set.base;
            var given: Unit = 0;
            for (0..range.len) |j| {
                const set = sets[j % sets.len];
                const size = @divTrunc(set.base, set.count);
                const track = &tracks[range.start + j];
                track.base = size;
                track.limit = if (set.limit == infinity) infinity else @divTrunc(set.limit, set.count);
                track.reported = size;
                given +|= size;
            }
            tracks[range.start + range.len - 1].base +|= total -| given;
        }
    }
};

fn maxLimit(limit: Unit, size: Unit) Unit {
    return if (limit == infinity) size else @max(limit, size);
}

fn spansFlexible(sets: []const Track, place: SetPlace) bool {
    for (sets[place.start..][0..place.span]) |track| {
        if (track.isFlexible()) return true;
    }
    return false;
}

/// §12.5 steps 3 and 4: grow the tracks for the items of span `span` that cross no
/// flexible track, or (`flexible`) for all items that cross one.
fn accommodate(g: *Grid, axis: Axis, tracks: []Track, places: []const SetPlace, contributions: []const Contribution, space: Space, span: u32, flexible: bool) !void {
    const phases = [_]Phase{ .intrinsic_minimums, .content_minimums, .max_content_minimums, .intrinsic_maximums, .max_content_maximums };
    for (phases) |phase| {
        // An item that crosses a flexible track distributes to base sizes only.
        if (flexible and !phase.affectsBase()) continue;
        for (tracks) |*track| {
            track.planned = 0;
            track.touched = false;
        }
        var any = false;
        for (places, contributions) |place, c| {
            if (flexible) {
                if (!spansFlexible(tracks, place)) continue;
            } else if (place.tracks != span or spansFlexible(tracks, place)) continue;
            const first = place.start;
            const spanned = tracks[first..][0..place.span];
            const size = switch (phase) {
                .intrinsic_minimums => switch (space) {
                    .definite => c.minimum,
                    .min_content, .max_content => limited(g, axis, tracks, first, spanned.len, c.min_content, c.minimum),
                },
                .content_minimums, .intrinsic_maximums => c.min_content,
                .max_content_minimums => if (space == .max_content) limited(g, axis, tracks, first, spanned.len, c.max_content, c.minimum) else c.max_content,
                .max_content_maximums => c.max_content,
            };
            if (try distribute(g, axis, tracks, first, spanned.len, size, phase, space, flexible)) any = true;
        }
        if (!any) continue;
        for (tracks) |*track| {
            if (!track.touched) continue;
            if (phase.affectsBase()) {
                track.base +|= track.planned;
                continue;
            }
            // An infinite growth limit becomes the base size plus the planned
            // increase; such a track is infinitely growable in the next phase.
            const was_infinite = track.limit == infinity;
            track.limit = (if (was_infinite) track.base else track.limit) +| track.planned;
            if (phase == .intrinsic_maximums) track.infinitely_growable = was_infinite;
        }
        if (phase == .max_content_minimums) {
            for (tracks) |*track| {
                if (track.limit < track.base) track.limit = track.base;
            }
        }
    }
    for (tracks) |*track| track.infinitely_growable = false;
}

fn isAffected(track: Track, phase: Phase, space: Space, flexible: bool) bool {
    if (flexible and !track.isFlexible()) return false;
    return switch (phase) {
        .intrinsic_minimums => track.min.isIntrinsic(),
        .content_minimums => track.min == .min_content or track.min == .max_content,
        .max_content_minimums => track.min == .max_content or (space == .max_content and track.min == .auto),
        .intrinsic_maximums => track.max.isIntrinsic(),
        .max_content_maximums => track.max == .max_content or track.max == .auto,
    };
}

/// §12.5.1 Distribute extra space across spanned tracks: the planned increase of
/// each affected track takes the largest increase an item asks of it. Returns
/// whether a track is affected.
fn distribute(g: *Grid, axis: Axis, tracks: []Track, first: usize, count: usize, size: Unit, phase: Phase, space: Space, flexible: bool) !bool {
    const spanned = tracks[first .. first + count];
    const affected = try g.arena.alloc(*Track, count);
    const others = try g.arena.alloc(*Track, count);
    var n: usize = 0;
    var m: usize = 0;
    // 1. The space to distribute: the contribution less the sizes of all spanned
    //    tracks (an infinite growth limit counts with the base size) and gutters.
    var extra: Unit = size -| guttersIn(g, axis, tracks, first, first + count);
    for (spanned) |*track| {
        track.incurred = 0;
        const affected_size = if (phase.affectsBase() or track.limit == infinity) track.base else track.limit;
        extra -|= affected_size;
        const limit = distributionLimit(track.*, phase);
        track.room = if (limit == infinity) infinity else @max(0, limit -| affected_size);
        if (isAffected(track.*, phase, space, flexible)) {
            track.touched = true;
            affected[n] = track;
            n += 1;
        } else {
            others[m] = track;
            m += 1;
        }
    }
    if (n == 0) return false;
    if (extra <= 0) return true;

    // 2. Up to the limits, equally among the affected tracks — by flex factor among
    //    flexible tracks whose factors sum to at least one (§12.5 step 4).
    var flex_sum: f64 = 0;
    if (flexible) {
        for (affected[0..n]) |track| flex_sum += track.flex() * @as(f64, @floatFromInt(track.count));
    }
    extra = shareOut(affected[0..n], extra, if (flex_sum >= 1) flex_sum else null);

    // 3. What is left goes into the spanned tracks that are not affected, up to
    //    their limits: it is taken, and no size of theirs changes.
    if (extra > 0 and m != 0 and !flexible) {
        extra = shareOut(others[0..m], extra, null);
        for (others[0..m]) |track| track.incurred = 0;
    }

    // 4. Beyond the limits: for base sizes the affected tracks with an intrinsic max
    //    track sizing function (a `max-content` one when it is max-content
    //    contributions) if there are any, else all of them; for growth limits all
    //    of them. A `fit-content()` track counts as such a track until it reaches
    //    its argument.
    if (extra > 0) {
        const targets = try g.arena.alloc(*Track, n);
        var preferred: usize = 0;
        for (affected[0..n]) |track| {
            if (growsBeyondLimit(track.*, phase)) preferred += 1;
        }
        var t: usize = 0;
        var capped = false;
        for (affected[0..n]) |track| {
            if (preferred != 0 and !growsBeyondLimit(track.*, phase)) continue;
            const grown = (if (phase.affectsBase() or track.limit == infinity) track.base else track.limit) +| track.incurred;
            track.room = if (track.fit_content) |fit| @max(0, fit -| grown) else infinity;
            if (track.fit_content != null) capped = true;
            targets[t] = track;
            t += 1;
        }
        extra = shareOut(targets[0..t], extra, null);
        // Every track of them is a `fit-content()` track at its argument, which has
        // a fixed max from there: for base sizes the space then goes to all
        // affected tracks; a growth limit does not pass the argument.
        if (extra > 0 and capped and phase.affectsBase()) {
            for (affected[0..n]) |track| track.room = infinity;
            extra = shareOut(affected[0..n], extra, null);
        }
    }

    // 5. The planned increase is the largest increase asked.
    for (affected[0..n]) |track| track.planned = @max(track.planned, track.incurred);
    return true;
}

fn growsBeyondLimit(track: Track, phase: Phase) bool {
    return switch (phase) {
        .intrinsic_minimums, .content_minimums => track.max.isIntrinsic(),
        .max_content_minimums => track.max == .max_content or (track.max == .auto and track.fit_content != null),
        .intrinsic_maximums, .max_content_maximums => true,
    };
}

/// The limit of a track's affected size in step 2 of §12.5.1.
fn distributionLimit(track: Track, phase: Phase) Unit {
    if (phase.affectsBase()) {
        const limit = track.limit;
        return if (track.fit_content) |fit| @min(limit, @max(fit, track.base)) else limit;
    }
    if (track.limit != infinity and !track.infinitely_growable) return track.limit;
    return if (track.fit_content) |fit| @max(fit, track.base) else infinity;
}

fn lessRoom(_: void, a: *Track, b: *Track) bool {
    return a.room < b.room;
}

/// Give `extra` to `targets` in equal shares — by flex factor when `flex_sum` is
/// given — with no track growing by more than its `room`: "distributing equally,
/// freezing a track as it reaches its limit". The tracks are taken by increasing
/// room, each getting its share of what is left then, so one pass does it; a
/// layout unit that does not divide goes to the later tracks, as in Blink
/// (`DistributeExtraSpaceToSets`). Adds to each track's `incurred` and takes from
/// its `room`; returns what could not be given.
fn shareOut(targets: []*Track, extra_in: Unit, flex_sum: ?f64) Unit {
    std.mem.sort(*Track, targets, {}, lessRoom);
    var extra = extra_in;
    var flex_left: f64 = flex_sum orelse 0;
    // A set's share is weighted by its track count; the last set takes what is left.
    var count_left: i64 = 0;
    for (targets) |track| count_left += track.count;
    for (targets) |track| {
        if (extra <= 0) break;
        var share: Unit = if (flex_sum != null) blk: {
            const factor: f64 = track.flex() * @as(f64, @floatFromInt(track.count));
            const part = if (flex_left > 0) @as(f64, @floatFromInt(extra)) * factor / flex_left else 0;
            flex_left -= factor;
            break :blk @min(extra, zss.math.unitsFromFloat(@as(f32, @floatCast(part))));
        } else if (track.count >= count_left)
            extra
        else
            @intCast(@divFloor(@as(i64, extra) * track.count, count_left));
        count_left -= track.count;
        share = @min(share, track.room);
        track.incurred +|= share;
        if (track.room != infinity) track.room -= share;
        extra -= share;
    }
    return extra;
}

/// §12.6 Maximize tracks: the free space goes to the base sizes equally, up to the
/// growth limits. Under a max-content constraint the free space is infinite, under a
/// min-content constraint zero.
fn maximize(g: *const Grid, axis: Axis, tracks: []Track, space: Space) !void {
    switch (space) {
        .min_content => return,
        .max_content => {
            for (tracks) |*track| {
                if (track.limit != infinity) track.base = @max(track.base, track.limit);
            }
            return;
        },
        .definite => |available| {
            const free = available -| tracksExtent(g, axis, tracks);
            if (free <= 0) return;
            const targets = try g.arena.alloc(*Track, tracks.len);
            for (tracks, targets) |*track, *target| {
                track.incurred = 0;
                track.room = if (track.limit == infinity) 0 else @max(0, track.limit -| track.base);
                target.* = track;
            }
            _ = shareOut(targets, free, null);
            for (tracks) |*track| track.base +|= track.incurred;
        },
    }
}

/// §12.7.1 Find the size of an `fr` for `tracks` in `space_to_fill`.
fn findFrSize(g: *const Grid, axis: Axis, all: []const Track, first: usize, count: usize, space_to_fill: Unit) f64 {
    const tracks = all[first .. first + count];
    // The flexible tracks a restart treats as inflexible (step 4); the loop restarts
    // at most `count` times.
    var treat_inflexible = std.bit_set.DynamicBitSetUnmanaged.initEmpty(g.arena, count) catch return 0;
    while (true) {
        var leftover: f64 = @floatFromInt(space_to_fill -| guttersIn(g, axis, all, first, first + count));
        var flex_sum: f64 = 0;
        for (tracks, 0..) |track, i| {
            if (track.isFlexible() and !treat_inflexible.isSet(i)) {
                flex_sum += track.flex() * @as(f64, @floatFromInt(track.count));
            } else leftover -= @floatFromInt(track.base);
        }
        if (flex_sum < 1) flex_sum = 1;
        const hypothetical = @max(0, leftover) / flex_sum;
        var restart = false;
        for (tracks, 0..) |track, i| {
            if (!track.isFlexible() or treat_inflexible.isSet(i)) continue;
            if (hypothetical * track.flex() * @as(f64, @floatFromInt(track.count)) < @as(f64, @floatFromInt(track.base))) {
                treat_inflexible.set(i);
                restart = true;
            }
        }
        if (!restart) return hypothetical;
    }
}

/// §12.7 Expand flexible tracks.
fn expandFlexible(g: *const Grid, axis: Axis, tracks: []Track, places: []const SetPlace, contributions: []const Contribution, space: Space) void {
    var any = false;
    for (tracks) |track| {
        if (track.isFlexible()) any = true;
    }
    if (!any) return;
    const fraction: f64 = switch (space) {
        // Under a min-content constraint the flex fraction is zero.
        .min_content => return,
        .definite => |available| findFrSize(g, axis, tracks, 0, tracks.len, available),
        // An indefinite free space: the largest of what each flexible track's base
        // size and each item that crosses one ask.
        .max_content => blk: {
            var largest: f64 = 0;
            for (tracks) |track| {
                if (!track.isFlexible()) continue;
                // Per track of the set (spec over Chromium: Blink divides a set's
                // base size by its flex factor clamped to at most its track count).
                const base: f64 = @as(f64, @floatFromInt(track.base)) / @as(f64, @floatFromInt(track.count));
                largest = @max(largest, if (track.flex() > 1) base / track.flex() else base);
            }
            for (places, contributions) |place, c| {
                if (!spansFlexible(tracks, place)) continue;
                largest = @max(largest, findFrSize(g, axis, tracks, place.start, place.span, c.max_content));
            }
            break :blk largest;
        },
    };
    // A track's size is a whole number of layout units: the part that is cut off
    // goes to the next flexible track, so the tracks fill the space. In single
    // precision, as Blink does it: the sizes of `repeat(3, 1fr)` in 580px (12373
    // units each, one unit left over) and in 560px (11946, 11947, 11947) come out
    // the same only so (measured, grid-layout-probe "fr remainders").
    const fr: f32 = @floatCast(fraction);
    var carry: f32 = 0;
    for (tracks) |*track| {
        if (!track.isFlexible()) continue;
        const share: f32 = fr * track.flex() * @as(f32, @floatFromInt(track.count)) + carry;
        const floored = @floor(share);
        if (floored >= @as(f32, @floatFromInt(infinity))) continue;
        const size: Unit = @intFromFloat(floored);
        if (size >= track.base) {
            track.base = size;
            carry = @max(0, share - floored);
        }
    }
}

/// §12.8 Stretch `auto` tracks: with `normal` / `stretch` content distribution the
/// positive free space is divided equally among the tracks with an `auto` max track
/// sizing function.
fn stretchAutoTracks(g: *const Grid, axis: Axis, tracks: []Track, container: Unit) !void {
    const free = container -| tracksExtent(g, axis, tracks);
    if (free <= 0) return;
    const targets = try g.arena.alloc(*Track, tracks.len);
    var n: usize = 0;
    for (tracks) |*track| {
        if (track.max != .auto or track.collapsed or track.fit_content != null) continue;
        track.incurred = 0;
        track.room = infinity;
        targets[n] = track;
        n += 1;
    }
    if (n == 0) return;
    // Shares by track count, the last set taking what is left (Blink's
    // `DistributeExtraSpaceToSetsEqually` for free space).
    _ = shareOut(targets[0..n], free, null);
    for (targets[0..n]) |track| track.base +|= track.incurred;
}

// ---------------------------------------------------------------------------
// Alignment of an item in its area (§10.3, §10.4)
// ---------------------------------------------------------------------------

const SelfAlignment = enum { stretch, start, center, end, left, right };

/// How grid item `item` is aligned in one axis of its area for the resolved
/// `justify-self` / `align-self` value `value` (CSS Box Alignment 3 §6.1, §6.2; CSS
/// Grid 2 §6.2). `normal` is `stretch`, except in the block axis for a box whose
/// height its preferred aspect ratio gives (CSS Sizing 4 §4.2) and for a replaced
/// element, which behave as `start`. Baseline alignment is not built: `start`.
fn isReplacedBox(layout: *Layout, subtree: Subtree.View, box: Subtree.Size) bool {
    const node = subtree.items(.node)[box] orelse return false;
    return layout.inputs.env.getNodeProperty(.replaced, node) == .object;
}

/// The inline-axis alignment of grid item `item`: `selfAlignment` of its resolved
/// `justify-self`, with `left` / `right` kept physical (Box Alignment 3 §6.1).
fn columnAlignment(layout: *Layout, subtree: Subtree.View, item: Subtree.Size, justify_self: types.AlignSelf, justify_items: types.AlignItems) SelfAlignment {
    return switch (justify_self) {
        .left => .left,
        .right => .right,
        else => selfAlignment(layout, subtree, item, justify_self.resolveIn(justify_items, subtree.items(.intrinsic)[item].direction_differs), .inline_axis),
    };
}

fn selfAlignment(layout: *Layout, subtree: Subtree.View, item: Subtree.Size, value: types.AlignItems, axis: enum { inline_axis, block }) SelfAlignment {
    return switch (value) {
        .stretch => .stretch,
        .normal => blk: {
            // Only a block has a node of its own (an anonymous item's column is
            // not set).
            if (axis == .inline_axis or subtree.items(.type)[item] != .block) break :blk .stretch;
            if (!subtree.items(.intrinsic)[item].ratio.none()) break :blk .start;
            if (subtree.items(.node)[item]) |node| {
                if (layout.inputs.env.getNodeProperty(.replaced, node) == .object) break :blk .start;
            }
            break :blk .stretch;
        },
        .start, .flex_start, .baseline => .start,
        .end, .flex_end => .end,
        .center => .center,
    };
}

/// The inline-axis alignment of grid item `child` in an area `cell_width` wide, when
/// it is not stretched: a block with an auto width takes its fit-content size (CSS
/// Grid 2 §6.2), and then either its auto margins take the positive free space
/// (§10.2; the used left margin is written to the box) or `justify-self` moves its
/// margin box — the result is that distance from the area's start edge.
fn justifyItem(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, child: Subtree.Size, cell_width: Unit, justify_items: types.AlignItems, rtl: bool) Unit {
    if (subtree.items(.type)[child] != .block) return 0;
    const flags = subtree.items(.intrinsic)[child];
    const auto_margins = flags.margin_start_auto or flags.margin_end_auto;
    const self_align = columnAlignment(layout, subtree, child, flags.justify_self, justify_items);
    // Box Alignment 3 §6.1: `stretch` stretches a box only if neither margin is auto
    // and its width is `auto`; else it is aligned as `start` (its fallback).
    if (self_align == .stretch and !auto_margins and (flags.width == .auto or flags.own_width_auto)) {
        // A form control's own width is its `auto` one, and it is not replaced: it
        // is stretched (Chromium measured: an `input` fills a 400px column). The
        // used end margin took the space it left: the specified one again.
        if (flags.own_width_auto and !isReplacedBox(layout, subtree, child)) {
            const specified = subtree.items(.specified_margins)[child];
            subtree.items(.margins)[child].right = specified[1];
            const start = subtree.items(.box_offsets)[child].border_pos.x;
            relayout.resizeItem(layout, subtree, subtree_id, child, relayout.clampBorderInlineSize(subtree, child, @max(0, cell_width -| start -| specified[1])));
        }
        return 0;
    }
    const margin_left: Unit = if (flags.margin_start_auto) 0 else subtree.items(.box_offsets)[child].border_pos.x;
    const margin_right = relayout.endMargin(layout, subtree, child, cell_width);
    if (flags.width == .auto) {
        const available = @max(0, cell_width -| margin_left -| margin_right);
        const sizes = intrinsic.blockBorderBoxSizes(layout, subtree, subtree_id, child);
        relayout.resizeItem(layout, subtree, subtree_id, child, relayout.clampBorderInlineSize(subtree, child, @min(@max(sizes.min, available), sizes.max)));
    }
    return alignInColumns(layout, subtree, child, cell_width, self_align, rtl);
}

/// A size of an item that depends on its grid area, the item's containing block
/// (§11.1) — a percentage, or a math function with one — resolved against `base`;
/// null for any other value.
fn areaDependentSize(g: *const Grid, node: zss.Environment.NodeId, value: anytype, base: Unit) ?Unit {
    return switch (value) {
        .percentage => |p| solve.positivePercentage(p, base),
        .calc => |c| blk: {
            const env = g.layout.inputs.env;
            if (!solve.calcHasPercentage(env, c)) break :blk null;
            break :blk solve.positiveCalc(env, g.layout.computer.fontBasisForNode(.box_gen, node).calc(c), base);
        },
        else => null,
    };
}

fn dependsOnArea(g: *const Grid, value: anytype) bool {
    return switch (value) {
        .percentage => true,
        .calc => |c| solve.calcHasPercentage(g.layout.inputs.env, c),
        else => false,
    };
}

/// Whether the height of item `box` is a percentage of its grid area: `auto` until
/// the rows are sized (CSS 2.1 §10.5).
fn heightDependsOnArea(g: *const Grid, box: Subtree.Size) bool {
    if (g.subtree.items(.type)[box] != .block) return false;
    const node = g.subtree.items(.node)[box] orelse return false;
    const heights = g.layout.computer.committedValue(.box_gen, .content_height, node) orelse return false;
    return dependsOnArea(g, heights.height);
}

/// `min-width` / `max-width` of an item that depend on its grid area, which the
/// track sizes depend on: while the columns are sized they are none (CSS Sizing 3
/// §5.2.1: a cyclic percentage is `auto` / `none`).
fn neutralizePercentInlineLimits(g: *const Grid) void {
    for (g.items) |item| {
        if (g.subtree.items(.type)[item.box] != .block) continue;
        const node = g.subtree.items(.node)[item.box] orelse continue;
        const widths = g.layout.computer.committedValue(.box_gen, .content_width, node) orelse continue;
        if (dependsOnArea(g, widths.min_width)) g.subtree.items(.min_inline_size)[item.box] = 0;
        if (dependsOnArea(g, widths.max_width)) g.subtree.items(.max_inline_size)[item.box] = infinity;
    }
}

/// The same limits of item `box`, for its `area_width` wide grid area (as stored: of
/// the content box).
fn resolvePercentInlineLimits(g: *const Grid, box: Subtree.Size, area_width: Unit) void {
    if (g.subtree.items(.type)[box] != .block) return;
    const node = g.subtree.items(.node)[box] orelse return;
    const widths = g.layout.computer.committedValue(.box_gen, .content_width, node) orelse return;
    const bo = g.subtree.items(.box_offsets)[box];
    const edges: Unit = if (g.subtree.items(.intrinsic)[box].border_box) bo.border_size.w -| bo.content_size.w else 0;
    if (areaDependentSize(g, node, widths.min_width, area_width)) |resolved| g.subtree.items(.min_inline_size)[box] = @max(0, resolved -| edges);
    if (areaDependentSize(g, node, widths.max_width, area_width)) |resolved| g.subtree.items(.max_inline_size)[box] = @max(0, resolved -| edges);
}

/// The offset of item `child`, at its used width, from the start of its `cell_width`
/// wide grid area in the inline axis: auto margins take the positive free space
/// (§10.2, written to the item), else `self_align` places the margin box.
fn alignInColumns(layout: *Layout, subtree: Subtree.View, child: Subtree.Size, cell_width: Unit, self_align: SelfAlignment, rtl: bool) Unit {
    const flags = subtree.items(.intrinsic)[child];
    const auto_margins = flags.margin_start_auto or flags.margin_end_auto;
    // A grid item's margins are as specified (§10.3.3's over-constrained solving is
    // for blocks in flow): the margin box is what is aligned.
    const margin_left: Unit = if (flags.margin_start_auto) 0 else relayout.startMargin(layout, subtree, child, cell_width);
    if (!auto_margins) subtree.items(.box_offsets)[child].border_pos.x = margin_left;
    const margin_right = relayout.endMargin(layout, subtree, child, cell_width);
    const free = cell_width -| margin_left -| subtree.items(.box_offsets)[child].border_size.w -| margin_right;
    if (auto_margins) {
        const positive = @max(0, free);
        subtree.items(.box_offsets)[child].border_pos.x = margin_left +| (if (!flags.margin_start_auto) 0 else if (flags.margin_end_auto) @divFloor(positive, 2) else positive);
        return 0;
    }
    // In `rtl` the start is the right (`left` / `right` are physical: `columnAlignment`).
    return switch (self_align) {
        .stretch, .start => if (rtl) free else 0,
        .center => @divFloor(free, 2),
        .end => if (rtl) 0 else free,
        .left => 0,
        .right => free,
    };
}

test "items placed by span in twelve flexible columns (Tailwind grid-cols-12)" {
    const allocator = std.testing.allocator;
    const source_code = try zss.syntax.SourceCode.init(
        \\* (display: block) {
        \\  @name(g) * (display: grid; width: 600px; grid-template-columns: repeat(12, minmax(0, 1fr)); column-gap: 24px; row-gap: 5px) {
        \\    @name(a) * (display: block; height: 10px; grid-column: span 4 / span 4) {}
        \\    @name(b) * (display: block; height: 30px; grid-column: span 8 / span 8) {}
        \\    @name(c) * (display: block; height: 20px; grid-column: span 6 / span 6) {}
        \\    @name(d) * (display: block; height: 20px; grid-column: -4 / -1; grid-row: 1 / 3) {}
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
    var layout = Layout.init(&document.env, allocator, 800, 600, &images, &fonts);
    defer layout.deinit();
    var tree = try layout.run(allocator);
    defer tree.deinit();

    const ns = struct {
        const Rect = struct { x: Unit, y: Unit, w: Unit, h: Unit };
        fn rect(doc: *const zss.zml.Document, box_tree: *const BoxTree, name: []const u8) !Rect {
            const node = doc.named_nodes.get(name).?.toZssNode(doc);
            const ref = switch (box_tree.node_to_generated_box.get(node) orelse return error.TestFailure) {
                .block_ref => |ref| ref,
                else => return error.TestFailure,
            };
            const view = box_tree.getSubtree(ref.subtree).view();
            const bo = view.items(.box_offsets)[ref.index];
            const offset = view.items(.offset)[ref.index];
            return .{ .x = offset.x + bo.border_pos.x, .y = offset.y + bo.border_pos.y, .w = bo.border_size.w, .h = bo.border_size.h };
        }
    };
    const px = zss.math.units_per_pixel;
    // (600 - 11 * 24) / 12 = 28 a column; `d` takes the last three columns of rows
    // 1 and 2, so `b` (8 columns) does not fit beside `a` in the 9 left and
    // starts row 2, and `c` (6 columns) goes to row 3.
    try std.testing.expectEqual(ns.Rect{ .x = 0, .y = 0, .w = 184 * px, .h = 10 * px }, try ns.rect(&document, &tree, "a"));
    try std.testing.expectEqual(ns.Rect{ .x = 0, .y = 15 * px, .w = 392 * px, .h = 30 * px }, try ns.rect(&document, &tree, "b"));
    try std.testing.expectEqual(ns.Rect{ .x = 0, .y = 50 * px, .w = 288 * px, .h = 20 * px }, try ns.rect(&document, &tree, "c"));
    try std.testing.expectEqual(ns.Rect{ .x = 468 * px, .y = 0, .w = 132 * px, .h = 20 * px }, try ns.rect(&document, &tree, "d"));

    // The used tracks are kept with the tree (the resolved value of
    // grid-template-columns / -rows).
    const tracks = tree.grid_tracks.get(document.named_nodes.get("g").?.toZssNode(&document)).?;
    try std.testing.expectEqual(@as(usize, 12), tracks.columns.len);
    for (tracks.columns) |column| try std.testing.expectEqual(@as(Unit, 28 * px), column);
    try std.testing.expectEqualSlices(Unit, &.{ 10 * px, 30 * px, 20 * px }, tracks.rows);
}
