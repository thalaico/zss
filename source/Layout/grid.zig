const std = @import("std");
const assert = std.debug.assert;
const zss = @import("../zss.zig");
const BoxTree = zss.BoxTree;
const Unit = zss.math.Unit;
const types = zss.values.types;

const Subtree = BoxTree.Subtree;
const flow = @import("./flow.zig");
const relayout = @import("./relayout.zig");
const solve = @import("./solve.zig");

/// Resolved track sizes in pixels (layout units).
const MAX_TRACKS = types.MAX_GRID_TRACKS;

/// Lay out children of a grid container using CSS Grid Level 1 (subset).
///
/// Supports:
/// - Explicit track sizing: fixed, fr, min-content, auto, minmax()
/// - Named grid areas (grid-template-areas + grid-area)
/// - Auto-placement for children without explicit grid-area
///
/// Returns the total height of the grid in layout units.
pub fn layoutGridChildren(
    layout: *@import("../zss.zig").Layout,
    subtree: Subtree.View,
    index: Subtree.Size,
    skip: Subtree.Size,
    container_width: Unit,
    container_height: ?Unit,
    column_gap: Unit,
    row_gap: Unit,
    template_columns: types.GridTrackList,
    template_rows: types.GridTrackList,
    template_areas: types.GridAreas,
    child_area_hashes: []const u32,
    child_count: u8,
) Unit {
    const subtree_id = layout.box_gen.currentSubtree();
    return layoutGridChildrenInSubtree(
        layout,
        subtree,
        subtree_id,
        index,
        skip,
        container_width,
        container_height,
        column_gap,
        row_gap,
        template_columns,
        template_rows,
        template_areas,
        child_area_hashes,
        child_count,
    );
}

/// Internal entry that takes the explicit subtree id (so it can be invoked
/// from relayout.zig for a grid container in another subtree).
pub fn layoutGridChildrenInSubtree(
    layout: *@import("../zss.zig").Layout,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    skip: Subtree.Size,
    container_width: Unit,
    container_height: ?Unit,
    column_gap: Unit,
    row_gap: Unit,
    template_columns: types.GridTrackList,
    template_rows: types.GridTrackList,
    template_areas: types.GridAreas,
    child_area_hashes: []const u32,
    child_count: u8,
) Unit {
    const skips = subtree.items(.skip);
    const alignment: struct { align_items: types.AlignItems = .normal, justify_items: types.AlignItems = .normal } =
        if (layout.box_gen.grid_containers.get(.{ .subtree_id = subtree_id, .block_idx = index })) |info|
            .{ .align_items = info.align_items, .justify_items = info.justify_items }
        else
            .{};
    const box_offsets = subtree.items(.box_offsets);
    const offsets = subtree.items(.offset);
    const block_types = subtree.items(.type);
    const end = index + skip;

    // --- Phase 1: Determine grid dimensions ---
    var num_cols: u8 = template_columns.count;
    var num_rows: u8 = template_rows.count;

    // If no explicit template, count children for auto-grid
    if (num_cols == 0) {
        // Count the grid items
        var inflow_count: u32 = 0;
        var child = index + 1;
        while (child < end) {
            if (isGridItem(layout.box_tree.ptr, subtree, child)) inflow_count += 1;
            child += skips[child];
        }
        if (inflow_count == 0) return 0;
        // Default: single column if no template
        num_cols = 1;
        num_rows = @intCast(@min(inflow_count, MAX_TRACKS));
    }

    // Derive grid dimensions from named areas when explicit tracks are missing.
    // E.g., grid-template-columns: 1fr; grid-template-areas: 'a' 'b' 'c';
    // gives 1 column and 3 rows even though grid-template-rows isn't set.
    if (template_areas.count > 0) {
        var max_area_row: u8 = 0;
        var max_area_col: u8 = 0;
        for (template_areas.entries[0..template_areas.count]) |area| {
            if (area.row_end > max_area_row) max_area_row = area.row_end;
            if (area.col_end > max_area_col) max_area_col = area.col_end;
        }
        if (max_area_row > num_rows) num_rows = max_area_row;
        if (max_area_col > num_cols) num_cols = max_area_col;
    }

    if (num_cols == 0) num_cols = 1;
    if (num_rows == 0) num_rows = 1;

    // --- Phase 1b: Pre-place items and measure intrinsic column widths ---
    // CSS Grid §12.4: Intrinsic track sizes must be resolved before fr distribution.
    // We need to know which items go in which columns to measure min-content widths.
    var intrinsic_col_sizes: [MAX_TRACKS]Unit = [_]Unit{0} ** MAX_TRACKS;
    var has_intrinsic_tracks = false;
    for (0..num_cols) |i| {
        const track = if (i < template_columns.count) template_columns.tracks[i] else types.GridTrackSize{};
        if (track.kind == .min_content or track.kind == .max_content or track.kind == .auto or
            (track.kind == .minmax and (track.max_kind == .auto or track.max_kind == .min_content or track.max_kind == .max_content)))
        {
            has_intrinsic_tracks = true;
            break;
        }
    }

    if (has_intrinsic_tracks) {
        // Pre-scan: determine column placement for each grid item
        var pre_idx: u8 = 0;
        var pre_child = index + 1;
        while (pre_child < end) {
            if (!isGridItem(layout.box_tree.ptr, subtree, pre_child)) {
                pre_child += skips[pre_child];
                continue;
            }
            var col: u8 = 0;
            // An anonymous item (a text run) has no `grid-area`; only
            // element children consume an area hash.
            if (block_types[pre_child] != .ifc_container) {
                if (pre_idx < child_count and pre_idx < child_area_hashes.len) {
                    const area_hash = child_area_hashes[pre_idx];
                    if (area_hash != 0) {
                        if (template_areas.findArea(area_hash)) |area| {
                            col = area.col_start;
                        }
                    }
                }
                pre_idx +|= 1;
            }

            // Check if this column needs intrinsic measurement
            if (col < num_cols) {
                const track = if (col < template_columns.count) template_columns.tracks[col] else types.GridTrackSize{};
                const needs_measure = track.kind == .min_content or track.kind == .max_content or track.kind == .auto or
                    (track.kind == .minmax and (track.max_kind == .auto or track.max_kind == .min_content or track.max_kind == .max_content));
                if (needs_measure) {
                    // Measure intrinsic width of this item
                    const item_w = measureGridItemWidth(layout.box_tree.ptr, subtree, pre_child);
                    if (item_w > intrinsic_col_sizes[col]) {
                        intrinsic_col_sizes[col] = item_w;
                    }
                }
            }
            pre_child += skips[pre_child];
        }
    }

    // --- Phase 2: Resolve column track sizes ---
    var col_sizes: [MAX_TRACKS]Unit = [_]Unit{0} ** MAX_TRACKS;
    resolveTrackSizes(&col_sizes, num_cols, &template_columns, container_width, column_gap, &intrinsic_col_sizes, true);

    // --- Phase 3: Resolve row track sizes ---
    // For rows, we need content heights. First pass: use specified sizes.
    // min-content and auto rows will be sized after children are laid out.
    const available_height = container_height orelse 0;
    var row_sizes: [MAX_TRACKS]Unit = [_]Unit{0} ** MAX_TRACKS;
    // Auto rows are stretched only after their content sized them (below).
    resolveTrackSizes(&row_sizes, num_rows, &template_rows, available_height, row_gap, null, false);

    // --- Phase 4: Place children and size rows ---
    // Record placement info so we can reposition after row sizes are finalized.
    // Row sizes start at 0 for auto/min-content/fr tracks and are updated as
    // children are placed, but children placed in DOM order may reference rows
    // whose occupants haven't been processed yet. A second positioning pass
    // using final row sizes is required.
    const PlacementInfo = struct {
        child_idx: Subtree.Size, // index into subtree
        placed_row: u8,
        placed_col: u8,
        span_rows: u8,
        span_cols: u8,
    };
    var placements: [128]PlacementInfo = undefined;
    var placement_count: u8 = 0;

    var auto_row: u8 = 0;
    var auto_col: u8 = 0;
    var child_index: u8 = 0; // index into child_area_hashes

    var child = index + 1;
    while (child < end) {
        // Out-of-flow boxes and white-space-only anonymous inline
        // formatting contexts (inter-element white space) are not grid
        // items (CSS Grid 1 §6.1); they take no cell and no space.
        if (!isGridItem(layout.box_tree.ptr, subtree, child)) {
            offsets[child] = .{ .x = 0, .y = 0 };
            child += skips[child];
            continue;
        }

        var placed_row: u8 = auto_row;
        var placed_col: u8 = auto_col;
        var span_rows: u8 = 1;
        var span_cols: u8 = 1;

        // Try named area placement. An anonymous item (a text run wrapped
        // in an anonymous block container, §6.1) has no `grid-area` and is
        // auto-placed; only element children consume an area hash.
        var named_placement = false;
        if (block_types[child] != .ifc_container) {
            if (child_index < child_count and child_index < child_area_hashes.len) {
                const area_hash = child_area_hashes[child_index];
                if (area_hash != 0) {
                    if (template_areas.findArea(area_hash)) |area| {
                        placed_row = area.row_start;
                        placed_col = area.col_start;
                        span_rows = area.row_end -| area.row_start;
                        span_cols = area.col_end -| area.col_start;
                        named_placement = true;

                        // Extend grid if named area exceeds explicit dimensions
                        if (area.row_end > num_rows and area.row_end <= MAX_TRACKS) {
                            for (num_rows..area.row_end) |r| {
                                row_sizes[r] = 0;
                            }
                            num_rows = area.row_end;
                        }
                        if (area.col_end > num_cols and area.col_end <= MAX_TRACKS) {
                            num_cols = area.col_end;
                        }
                    }
                }
            }
            child_index +|= 1;
        }

        if (!named_placement) {
            // Auto-placement: advance to next empty cell
            if (auto_row >= num_rows) {
                if (num_rows < MAX_TRACKS) {
                    num_rows += 1;
                    row_sizes[num_rows - 1] = 0;
                } else {
                    child += skips[child];
                    continue;
                }
            }

            placed_row = auto_row;
            placed_col = auto_col;

            // Advance auto-placement cursor
            auto_col +|= 1;
            if (auto_col >= num_cols) {
                auto_col = 0;
                auto_row +|= 1;
            }
        }

        // Set child width from column track sizes
        var cell_width: Unit = 0;
        for (0..span_cols) |sc| {
            const col_idx = placed_col + @as(u8, @intCast(sc));
            if (col_idx < num_cols) {
                cell_width +|= col_sizes[col_idx];
                if (sc > 0) cell_width +|= column_gap;
            }
        }
        // CSS Grid 1 §6.2: the grid area is the item's containing block;
        // `justify-self: normal` sizes a non-replaced item like a block in
        // flow (auto width stretches, auto margins absorb the free space).
        // Its content is laid out again at the resolved width.
        if (cell_width > 0) relayout.relayoutChild(layout, subtree, subtree_id, child, cell_width);
        // Any other `justify-self` (Box Alignment 3 §6.1): an auto width is the
        // fit-content size in the area, and the margin box is aligned in it.
        const justify_shift = justifyItem(layout, subtree, subtree_id, child, cell_width, alignment.justify_items);

        // Track actual child height for auto-sized rows.
        // Only use non-spanning items (span_rows == 1) for row sizing.
        // Spanning items' contributions are complex (CSS Grid §11.5) and
        // would require distributing their height across spanned tracks.
        // Skipping them is safe when non-spanning items exist in those rows.
        // The item's outer (margin-box) height (CSS Grid 1 §11.5): its
        // top margin is `border_pos.y`.
        const child_border_h = box_offsets[child].border_pos.y + box_offsets[child].border_size.h + subtree.items(.margins)[child].bottom;
        if (span_rows == 1) {
            if (row_sizes[placed_row] == 0 or (template_rows.count > placed_row and template_rows.tracks[placed_row].kind == .auto) or (template_rows.count > placed_row and template_rows.tracks[placed_row].kind == .min_content)) {
                // Auto or min-content row: grow to fit content
                if (child_border_h > row_sizes[placed_row]) {
                    row_sizes[placed_row] = child_border_h;
                }
            }
        }

        // Record placement for repositioning pass
        if (placement_count < 128) {
            placements[placement_count] = .{
                .child_idx = child,
                .placed_row = placed_row,
                .placed_col = placed_col,
                .span_rows = span_rows,
                .span_cols = span_cols,
            };
            placement_count += 1;
        }

        // Set X position (column positions don't change)
        var x: Unit = 0;
        for (0..placed_col) |c| {
            x +|= col_sizes[c];
            x +|= column_gap;
        }
        offsets[child].x = x +| justify_shift;

        child += skips[child];
    }

    // CSS Grid 1 §12.8 "Stretch auto Tracks" (`align-content: normal`, the
    // only value — it is not parsed — behaves as stretch): with a definite
    // container height, divide the positive free space left after content
    // sizing equally among the rows with an auto max sizing function.
    if (container_height != null) stretchAutoRows(&row_sizes, num_rows, &template_rows, available_height, row_gap);

    // --- Phase 5: Reposition children using finalized row sizes ---
    // Row sizes are now correct (auto-sized from content). Recompute Y positions.
    for (placements[0..placement_count]) |p| {
        var y: Unit = 0;
        for (0..p.placed_row) |r| {
            y +|= row_sizes[r];
            y +|= row_gap;
        }
        offsets[p.child_idx].y = y;
    }

    // --- Phase 5b: Stretch items to their grid area (CSS Grid 1 §6.2, Box
    // Alignment 3 §6.1: `normal` behaves as `stretch` for non-replaced
    // items with an auto height; the area height minus the item's margins).
    // A spanning item keeps a taller content height: row sizing does not
    // distribute spanning contributions yet (§11.5).
    // Any other `align-self` (§6.2) aligns the item's margin box in its area.
    for (placements[0..placement_count]) |p| {
        const item = p.child_idx;
        var area_h: Unit = 0;
        const first_row: usize = p.placed_row;
        for (first_row..@min(@as(usize, num_rows), first_row + p.span_rows)) |r| {
            area_h +|= row_sizes[r];
            if (r > first_row) area_h +|= row_gap;
        }
        const bo = box_offsets[item];
        const self_align = selfAlignment(layout, subtree, item, subtree.items(.align_self)[item].resolve(alignment.align_items), .block);
        if (self_align != .stretch) {
            const flags = subtree.items(.intrinsic)[item];
            if (flags.margin_top_auto or flags.margin_bottom_auto) continue;
            const free = area_h -| bo.border_pos.y -| bo.border_size.h -| subtree.items(.margins)[item].bottom;
            offsets[item].y +|= switch (self_align) {
                .stretch, .start => 0,
                .center => @divFloor(free, 2),
                .end => free,
            };
            continue;
        }
        if (subtree.items(.type)[item] != .block or !subtree.items(.intrinsic)[item].height_auto) continue;
        const target = area_h - bo.border_pos.y - subtree.items(.margins)[item].bottom - (bo.border_size.h - bo.content_size.h);
        if (p.span_rows == 1 or target > bo.content_size.h) relayout.setContentHeight(subtree, item, solve.clampSize(@max(0, target), subtree.items(.min_block_size)[item], subtree.items(.max_block_size)[item]));
        // A box with a preferred aspect ratio that `align-self: stretch` stretches
        // (not `normal`) and whose width is automatic with `justify-self: normal`
        // takes its width from the stretched height (CSS Sizing 4 §4.2: the height
        // is definite, the inline axis ratio-dependent), as Chromium does.
        const item_flags = subtree.items(.intrinsic)[item];
        if (item_flags.ratio.value != 0 and item_flags.width == .auto and
            subtree.items(.align_self)[item].resolve(alignment.align_items) == .stretch and
            item_flags.justify_self.resolve(alignment.justify_items) == .normal)
        {
            const edges_w = bo.border_size.w - bo.content_size.w;
            const edges_h = bo.border_size.h - bo.content_size.h;
            relayout.resizeItem(layout, subtree, subtree_id, item, item_flags.ratio.inlineSize(@max(0, target), edges_w, edges_h) +| edges_w);
        }
    }

    // --- Phase 6: Compute total grid height ---
    var total_height: Unit = 0;
    for (0..num_rows) |r| {
        total_height +|= row_sizes[r];
        if (r > 0) total_height +|= row_gap;
    }

    // DIAGNOSTIC: dump grid container track sizes and item widths.
    // Enable with ZSS_DUMP_GRID=1
    return total_height;
}

const SelfAlignment = enum { stretch, start, center, end };

/// How grid item `item` is aligned in one axis of its area for the resolved
/// `justify-self` / `align-self` value `value` (CSS Box Alignment 3 §6.1, §6.2; CSS
/// Grid 1 §6.2). `normal` is `stretch`, except in the block axis for a box whose
/// height its preferred aspect ratio gives (CSS Sizing 4 §4.2) and for a replaced
/// element, which behave as `start`. Baseline alignment is not built: `start`.
fn selfAlignment(layout: *@import("../zss.zig").Layout, subtree: Subtree.View, item: Subtree.Size, value: types.AlignItems, axis: enum { inline_axis, block }) SelfAlignment {
    return switch (value) {
        .stretch => .stretch,
        .normal => blk: {
            // Only a block has a node of its own (an anonymous item's column is
            // not set).
            if (axis == .inline_axis or subtree.items(.type)[item] != .block) break :blk .stretch;
            if (subtree.items(.intrinsic)[item].ratio.value != 0) break :blk .start;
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

/// `justify-self` of grid item `child` in an area `cell_width` wide, when it is not
/// `stretch`: a block with an auto width takes its fit-content size (CSS Grid 1
/// §6.2), and the result is the distance its margin box moves from the area's start
/// edge. An item with an auto inline margin is left as laid out: its margins take
/// the free space (§10.2), which the block layout of the item did.
fn justifyItem(layout: *@import("../zss.zig").Layout, subtree: Subtree.View, subtree_id: Subtree.Id, child: Subtree.Size, cell_width: Unit, justify_items: types.AlignItems) Unit {
    if (cell_width <= 0 or subtree.items(.type)[child] != .block) return 0;
    const flags = subtree.items(.intrinsic)[child];
    const self_align = selfAlignment(layout, subtree, child, flags.justify_self.resolve(justify_items), .inline_axis);
    if (self_align == .stretch or flags.margin_start_auto or flags.margin_end_auto) return 0;
    const specified = subtree.items(.specified_margins)[child];
    const margin_left = subtree.items(.box_offsets)[child].border_pos.x;
    const margin_right = specified[1];
    if (flags.width == .auto) {
        const available = @max(0, cell_width -| margin_left -| margin_right);
        const sizes = @import("intrinsic.zig").blockBorderBoxSizes(layout, subtree, subtree_id, child);
        relayout.resizeItem(layout, subtree, subtree_id, child, @min(@max(sizes.min, available), sizes.max));
    }
    const free = cell_width -| margin_left -| subtree.items(.box_offsets)[child].border_size.w -| margin_right;
    return switch (self_align) {
        .stretch, .start => 0,
        .center => @divFloor(free, 2),
        .end => free,
    };
}

/// Whether in-flow child `child` of a grid container is a grid item (CSS
/// Grid 1 §6.1): element children are; a contiguous run of child text is
/// wrapped in an anonymous block container item — the anonymous inline
/// formatting context generated for it — unless it holds only white
/// space, in which case it is not rendered (same as a flex container's
/// anonymous items, Flexbox §4). Out-of-flow children are not items.
fn isGridItem(box_tree: *BoxTree, subtree: Subtree.View, child: Subtree.Size) bool {
    if (subtree.items(.out_of_flow)[child]) return false;
    return switch (subtree.items(.type)[child]) {
        .ifc_container => |ifc_id| box_tree.getIfc(ifc_id).has_visible_content,
        else => true,
    };
}

/// Resolve track sizes for one dimension (columns or rows).
/// Handles: fixed, fr, min-content, max-content, auto, minmax().
fn resolveTrackSizes(
    sizes: *[MAX_TRACKS]Unit,
    count: u8,
    template: *const types.GridTrackList,
    available_space: Unit,
    gap_size: Unit,
    intrinsic_sizes: ?*const [MAX_TRACKS]Unit,
    /// Grow auto tracks into the leftover space here (columns: their
    /// intrinsic sizes are already known). Rows pass false: they are
    /// content-sized after placement, and `stretchAutoRows` runs then.
    stretch_auto: bool,
) void {
    if (count == 0) return;

    // Total gap space
    const total_gaps = gap_size * @as(Unit, @intCast(if (count > 1) count - 1 else 0));
    var remaining = available_space -| total_gaps;
    if (remaining < 0) remaining = 0;

    // First pass: resolve fixed sizes and count fr units
    var total_fr: f32 = 0;
    var fixed_total: Unit = 0;
    var fr_count: u8 = 0;
    var auto_count: u8 = 0;

    for (0..count) |i| {
        const track = if (i < template.count) template.tracks[i] else types.GridTrackSize{};
        switch (track.kind) {
            .fixed => {
                sizes[i] = track.value;
                fixed_total +|= track.value;
            },
            .fr => {
                total_fr += track.frValue();
                fr_count += 1;
                sizes[i] = 0; // Will be resolved in second pass
            },
            .min_content, .auto => {
                auto_count += 1;
                // Use pre-measured intrinsic width if available
                const intrinsic = if (intrinsic_sizes) |is| is[i] else 0;
                sizes[i] = intrinsic;
                fixed_total +|= intrinsic;
            },
            .max_content => {
                const intrinsic = if (intrinsic_sizes) |is| is[i] else 0;
                sizes[i] = intrinsic;
                fixed_total +|= intrinsic;
                auto_count += 1;
            },
            .minmax => {
                // minmax(min, max): resolve based on max track sizing function
                sizes[i] = track.value; // start at min value
                switch (track.max_kind) {
                    .fr => {
                        // minmax(fixed, fr): participate in fr distribution (pass 2)
                        fixed_total +|= track.value;
                        total_fr += track.maxFrValue();
                        fr_count += 1;
                    },
                    .fixed => {
                        // minmax(fixed, fixed): start at MIN. The Maximize Tracks
                        // pass below grows it up to max only if there is space.
                        // Old behaviour clamped to max immediately, which overflows
                        // the container when available_space < sum of maxes
                        // (e.g. Wikipedia's nested .mw-body grid inside
                        // .mw-page-container-inner). CSS Grid §12.6.
                        fixed_total +|= track.value;
                    },
                    .auto, .min_content, .max_content => {
                        // minmax(fixed, auto/content): use intrinsic width with floor
                        const intrinsic = if (intrinsic_sizes) |is| is[i] else 0;
                        const resolved = @max(intrinsic, track.value);
                        sizes[i] = resolved;
                        fixed_total +|= resolved;
                        auto_count += 1;
                    },
                    .minmax => {
                        // Nested minmax not valid CSS; treat as fixed at min
                        fixed_total +|= track.value;
                    },
                }
            },
        }
    }

    // Second pass — Maximize Tracks (CSS Grid §12.6).
    // Grow minmax(fixed, fixed) tracks from their min toward their max,
    // bounded by the leftover space after pass 1's fixed bases. Runs before
    // fr distribution so fr tracks only consume what minmax-fixed didn't claim.
    // For fully-constrained cases (leftover >= total headroom), every
    // minmax-fixed track reaches its max. For under-constrained cases
    // (leftover < total headroom), distribute proportional to each track's
    // headroom — matches Chrome's behavior on Wikipedia's nested grids.
    {
        var used_for_max: Unit = 0;
        for (0..count) |i| used_for_max +|= sizes[i];
        const max_leftover = remaining -| used_for_max;
        if (max_leftover > 0) {
            var total_headroom: Unit = 0;
            for (0..count) |i| {
                const track = if (i < template.count) template.tracks[i] else types.GridTrackSize{};
                if (track.kind == .minmax and track.max_kind == .fixed) {
                    const headroom = track.max_value -| sizes[i];
                    if (headroom > 0) total_headroom +|= headroom;
                }
            }
            if (total_headroom > 0) {
                if (max_leftover >= total_headroom) {
                    for (0..count) |i| {
                        const track = if (i < template.count) template.tracks[i] else types.GridTrackSize{};
                        if (track.kind == .minmax and track.max_kind == .fixed) {
                            const headroom = track.max_value -| sizes[i];
                            if (headroom > 0) {
                                sizes[i] +|= headroom;
                                fixed_total +|= headroom;
                            }
                        }
                    }
                } else {
                    for (0..count) |i| {
                        const track = if (i < template.count) template.tracks[i] else types.GridTrackSize{};
                        if (track.kind == .minmax and track.max_kind == .fixed) {
                            const headroom = track.max_value -| sizes[i];
                            if (headroom <= 0) continue;
                            const grow_f: f32 = @as(f32, @floatFromInt(max_leftover)) *
                                @as(f32, @floatFromInt(headroom)) / @as(f32, @floatFromInt(total_headroom));
                            const grow: Unit = zss.math.unitsFromFloat(grow_f);
                            sizes[i] +|= grow;
                            fixed_total +|= grow;
                        }
                    }
                }
            }
        }
    }

    // Third pass: distribute remaining space to fr tracks
    const space_for_flex = remaining -| fixed_total;
    if (space_for_flex > 0 and total_fr > 0) {
        for (0..count) |i| {
            const track = if (i < template.count) template.tracks[i] else types.GridTrackSize{};
            switch (track.kind) {
                .fr => {
                    const fraction = track.frValue();
                    sizes[i] = zss.math.unitsFromFloat(@as(f32, @floatFromInt(space_for_flex)) * fraction / total_fr);
                },
                .minmax => {
                    if (track.max_kind == .fr) {
                        const fraction = track.maxFrValue();
                        const fr_size: Unit = zss.math.unitsFromFloat(@as(f32, @floatFromInt(space_for_flex)) * fraction / total_fr);
                        // minmax: use max of min and fr allocation
                        if (fr_size > sizes[i]) {
                            sizes[i] = fr_size;
                        }
                    }
                },
                else => {},
            }
        }
    }

    // Third pass, CSS Grid 1 §12.8 "Stretch auto Tracks": the positive free space
    // left is divided equally among the tracks with an `auto` max track sizing
    // function, each growing by its share (`min-content` / `max-content` tracks
    // keep their size).
    if (stretch_auto) {
        var used: Unit = 0;
        var stretchable: Unit = 0;
        for (0..count) |i| {
            const track = if (i < template.count) template.tracks[i] else types.GridTrackSize{};
            if (track.kind == .minmax and track.max_kind == .auto and track.value > sizes[i]) sizes[i] = track.value;
            used +|= sizes[i];
            if (stretchesAsAuto(track)) stretchable += 1;
        }
        const auto_space = remaining -| used;
        if (auto_space > 0 and stretchable > 0) {
            const per_auto = @divFloor(auto_space, stretchable);
            for (0..count) |i| {
                const track = if (i < template.count) template.tracks[i] else types.GridTrackSize{};
                if (stretchesAsAuto(track)) sizes[i] +|= per_auto;
            }
        }
    }
}

/// Whether a track has an `auto` max track sizing function (`auto`, `minmax(x, auto)`).
fn stretchesAsAuto(track: types.GridTrackSize) bool {
    return track.kind == .auto or (track.kind == .minmax and track.max_kind == .auto);
}

fn stretchAutoRows(sizes: *[MAX_TRACKS]Unit, count: u8, template: *const types.GridTrackList, available: Unit, gap: Unit) void {
    if (count == 0) return;
    var used: Unit = gap * @as(Unit, count - 1);
    var auto_rows: Unit = 0;
    for (0..count) |i| {
        used +|= sizes[i];
        if (hasAutoMax(template, i)) auto_rows +|= 1;
    }
    const free = available -| used;
    if (free <= 0 or auto_rows == 0) return;
    const share = @divFloor(free, auto_rows);
    for (0..count) |i| {
        if (hasAutoMax(template, i)) sizes[i] +|= share;
    }
}

/// The track's max track sizing function is auto (an implicit track's is:
/// `grid-auto-rows` is not parsed, its initial value is auto).
fn hasAutoMax(template: *const types.GridTrackList, i: usize) bool {
    const track = if (i < template.count) template.tracks[i] else types.GridTrackSize{};
    return track.kind == .auto or (track.kind == .minmax and track.max_kind == .auto);
}

/// Measure the intrinsic content width of a grid item.
/// Uses the same approach as flex measureContentMainSize:
/// for blocks, recurse to find the maximum content width of children;
/// for IFC containers, measure the widest line.
fn measureGridItemWidth(box_tree: *BoxTree, subtree: Subtree.View, child_idx: Subtree.Size) Unit {
    const bo = subtree.items(.box_offsets)[child_idx];
    const child_skip = subtree.items(.skip)[child_idx];
    const child_end = child_idx + child_skip;
    const types_slice = subtree.items(.type);

    // IFC container: compute max-content from shaped glyphs
    switch (types_slice[child_idx]) {
        .ifc_container => |ifc_id| {
            const ifc = box_tree.getIfc(ifc_id);
            if (ifc.glyphs.len == 0) return 0;
            const inline_layout = @import("./inline.zig");
            const max_content = inline_layout.computeMaxContentWidth(ifc, subtree);
            const left_edge = bo.content_pos.x;
            return max_content +| left_edge * 2;
        },
        else => {},
    }

    // Block container: recurse to find max intrinsic child width
    var max_child_intrinsic: Unit = 0;
    var has_children = false;
    var gc = child_idx +| 1;
    while (gc < child_end) {
        if (!subtree.items(.out_of_flow)[gc]) {
            has_children = true;
            const w = measureGridItemWidth(box_tree, subtree, gc);
            max_child_intrinsic = @max(max_child_intrinsic, w);
        }
        gc += subtree.items(.skip)[gc];
    }

    if (!has_children) {
        return bo.border_size.w;
    }

    // Add this block's own edges
    const left_edge = bo.content_pos.x;
    const right_edge = bo.border_size.w -| bo.content_pos.x -| bo.content_size.w;
    const child_based = left_edge +| max_child_intrinsic +| right_edge;

    // CSS Grid §6.6: a grid item's min-content contribution is the larger of
    // the size derived from its content and the size derived from its own
    // declared sizing (width). border_size.w was set during initial block
    // layout from the cascade, so it reflects an explicit `width` if present.
    // Without this max, items with `width: 15.5rem` and short text content
    // (e.g. Wikipedia's .vector-column-end) shrink the column to ~text
    // width and the explicit declared width is lost.
    return @max(child_based, bo.border_size.w);
}
