const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const zss = @import("../zss.zig");
const NodeId = zss.Environment.NodeId;
const StyleComputer = zss.Layout.StyleComputer;
const Unit = zss.math.Unit;
const selectors = zss.selectors;

const BoxGen = zss.Layout.BoxGen;
const BlockComputedSizes = BoxGen.BlockComputedSizes;
const BlockUsedSizes = BoxGen.BlockUsedSizes;
const SctBuilder = BoxGen.StackingContextTreeBuilder;
const SizeMode = BoxGen.SizeMode;
const BlockInfo = BoxGen.BlockInfo;

const solve = @import("./solve.zig");
const replaced = @import("./replaced.zig");
const @"inline" = @import("./inline.zig");
const form_controls = @import("./form_controls.zig");
const relayout = @import("./relayout.zig");
const intrinsic = @import("./intrinsic.zig");

const groups = zss.values.groups;
const SpecifiedValues = groups.Tag.SpecifiedValues;
const ComputedValues = groups.Tag.ComputedValues;

const BoxTree = zss.BoxTree;
const BoxStyle = BoxTree.BoxStyle;
const Subtree = BoxTree.Subtree;

pub fn beginMode(box_gen: *BoxGen) !void {
    const allocator = box_gen.getLayout().allocator;
    try box_gen.bfc_stack.push(allocator, 1);
}

fn endMode(box_gen: *BoxGen) void {
    const depth = box_gen.bfc_stack.pop();
    assert(depth == 0);
}

pub fn blockElement(box_gen: *BoxGen, node: NodeId, inner_block: BoxStyle.InnerBlock, position: BoxStyle.Position) !void {
    const computer = &box_gen.getLayout().computer;
    switch (inner_block) {
        .flow, .flex, .grid => {
            // An absolutely positioned box is sized against its containing
            // block (CSS 2.1 §10.3.7), not its parent.
            const containing_block_size = switch (position) {
                .absolute, .fixed => box_gen.absoluteContainingBlockSize(position),
                else => box_gen.containingBlockSize(),
            };
            const parent_is_flex_row = if (box_gen.stacks.block_info.top) |parent_info|
                parent_info.is_flex_container and !parent_info.flex_is_column
            else
                false;
            const parent_is_flex_column = if (box_gen.stacks.block_info.top) |parent_info|
                parent_info.is_flex_container and parent_info.flex_is_column
            else
                false;
            const parent_is_flex_or_grid = if (box_gen.stacks.block_info.top) |parent_info|
                parent_info.is_flex_container or parent_info.is_grid_container
            else
                false;
            const box_style_specified = computer.getSpecifiedValue(.box_gen, .box_style);
            const layout_width: ContainingBlockWidth = if (parent_is_flex_row) blk: {
                break :blk .{ .normal = containing_block_size.width };
            } else
                .{ .normal = containing_block_size.width };
            // A grid item's containing block is its grid area (CSS Grid 2 §11.1), whose
            // height is known only when the rows are sized: a percentage height is
            // `auto` until then (CSS 2.1 §10.5) and resolved by the grid layout.
            const parent_is_grid = position != .absolute and position != .fixed and
                (if (box_gen.stacks.block_info.top) |parent_info| parent_info.is_grid_container else false);
            const containing_height: ?Unit = if (parent_is_grid) null else containing_block_size.height;
            var sizes = solveAllSizes(computer, position, layout_width, containing_height, parent_is_flex_or_grid);
            form_controls.applyIntrinsicSizes(box_gen.getLayout(), node, &sizes);
            if (!parent_is_flex_or_grid and position != .absolute) {
                if (box_gen.stacks.block_info.top) |parent| alignToParentTextAlign(&sizes, containing_block_size.width, parent.text_align);
            }
            const stacking_context = solveStackingContext(computer, position);
            const font_specified = computer.computedFont(.box_gen);
            computer.setComputedValue(.box_gen, .font, font_specified);

            computer.setComputedValue(.box_gen, .color, computer.getSpecifiedValue(.box_gen, .color));
            computer.setComputedValue(.box_gen, .border_colors, computer.getSpecifiedValue(.box_gen, .border_colors));
            computer.setComputedValue(.box_gen, .border_radii, computer.computedBorderRadii(.box_gen));
            computer.setComputedValue(.box_gen, .background_color, computer.getSpecifiedValue(.box_gen, .background_color));
            computer.setComputedValue(.box_gen, .background_clip, computer.getSpecifiedValue(.box_gen, .background_clip));
            computer.setComputedValue(.box_gen, .background, computer.getSpecifiedValue(.box_gen, .background));
            computer.setComputedValue(.box_gen, .opacity, computer.getSpecifiedValue(.box_gen, .opacity));
            computer.commitNode(.box_gen);

            try pushBlock(box_gen, node, sizes, stacking_context, position);
            box_gen.stacks.block_info.top.?.text_align = font_specified.text_align;
            setupContainer(box_gen, inner_block, box_style_specified);
            // Store per-block flex item properties and float/clear/BFC state
            {
                const info = &box_gen.stacks.block_info.top.?;
                info.flex_grow = box_style_specified.flex_grow;
                info.flex_shrink = box_style_specified.flex_shrink;
                info.align_self = box_style_specified.align_self;
                info.justify_self = box_style_specified.justify_self;
                // §9.2: Resolve flex-basis to layout units.
                //   - Definite flex-basis → use directly.
                //   - flex-basis: auto + definite width (row) → use width (§9.2D).
                //   - flex-basis: auto + width: auto → -1 (content measurement).
                info.flex_basis_px = switch (box_style_specified.flex_basis) {
                    // In a column the main size property is `height`, which the
                    // item's laid-out height already is: measure it.
                    .auto => if (parent_is_flex_column) @as(i32, -1) else blk: {
                        const cw = computer.getSpecifiedValue(.box_gen, .content_width);
                        break :blk switch (cw.width) {
                            .px => |v| solve.length(.px, v),
                            .em => |v| solve.length(.px, v * computer.resolvedFontSizePx(.box_gen)),
                            .rem => |v| solve.length(.px, v * computer.resolvedRootFontSizePx(.box_gen)),
                            // CSS Flexbox §7.2 + §9.2A: flex-basis:auto uses the main
                            // size property. width:<percentage> resolved against a
                            // definite containing block is itself definite, so the
                            // flex base size = pct * container_main. This matches
                            // Chrome; falling back to content here caused e.g.
                            // Wikipedia's .mw-header (width:100%) to shrink to its
                            // intrinsic content width inside .vector-header-container.
                            .percentage => |pct| solve.percentage(pct, containing_block_size.width),
                            .calc => |c| solve.positiveCalc(computer.env, .{ .id = c.id, .font_size = computer.resolvedFontSizePx(.box_gen), .root_font_size = computer.resolvedRootFontSizePx(.box_gen) }, containing_block_size.width) orelse -1,
                            .auto => @as(i32, -1),
                        };
                    },
                    .px => |v| solve.length(.px, v),
                    .em => |v| solve.length(.px, v * computer.resolvedFontSizePx(.box_gen)),
                    .rem => |v| solve.length(.px, v * computer.resolvedRootFontSizePx(.box_gen)),
                    // A percentage basis resolves against the container's main
                    // size; an indefinite one makes it `content` (§7.2.1).
                    .percentage => |pct| if (!parent_is_flex_column)
                        solve.percentage(pct, containing_block_size.width)
                    else if (containing_block_size.height) |h| solve.percentage(pct, h) else @as(i32, -1),
                };
                info.grid_placement = .{
                    .row_start = box_style_specified.grid_row_start,
                    .column_start = box_style_specified.grid_column_start,
                    .row_end = box_style_specified.grid_row_end,
                    .column_end = box_style_specified.grid_column_end,
                };
                // CSS spec: float and clear have no effect on flex/grid items.
                // Suppress them when parent is a flex or grid container.
                if (parent_is_flex_or_grid) {
                    info.float_side = .none;
                    info.clear_side = .none;
                } else {
                    info.float_side = box_style_specified.float;
                    info.clear_side = box_style_specified.clear;
                }
                if (info.float_side != .none) {
                    info.is_bfc = true;
                }
                // CSS Overflow 3 §3.1: a scroll container establishes a
                // block formatting context (`clip` does not).
                if (box_style_specified.overflow.scrollContainer()) {
                    info.is_bfc = true;
                }
                // CSS Conditional 5 §5.1: a size query container establishes an
                // independent formatting context.
                if (sizes.intrinsic.contain != .normal) {
                    info.is_bfc = true;
                }
            }
        },
    }
}

/// Record the flex or grid container facts of the block just pushed
/// (block_info.top) from its specified box style: block-level containers
/// here, inline-level ones from `inline.inlineElement`.
pub fn setupContainer(box_gen: *BoxGen, inner_block: BoxStyle.InnerBlock, box_style_specified: anytype) void {
    const computer = &box_gen.getLayout().computer;
    if (inner_block == .flex and (box_style_specified.flex_direction == .row or box_style_specified.flex_direction == .column)) {
        const info = &box_gen.stacks.block_info.top.?;
        info.is_flex_container = true;
        info.flex_is_column = (box_style_specified.flex_direction == .column);
        info.flex_justify = switch (box_style_specified.justify_content) {
            // `normal` and `stretch` behave as `flex-start` (Flexbox §8.2).
            .normal, .stretch, .flex_start, .start => .flex_start,
            .center => .center,
            .flex_end, .end => .flex_end,
            .space_between => .space_between,
            // KNOWN: not distributed in a flex container yet (as `flex-start`).
            .space_around, .space_evenly => .flex_start,
        };
        info.flex_align = flexAlign(box_style_specified.align_items, box_style_specified.flex_wrap == .wrap_reverse);
        info.flex_gap = solve.length(.px, box_style_specified.column_gap.resolvePx(computer.resolvedFontSizePx(.box_gen), computer.resolvedRootFontSizePx(.box_gen)));
        info.flex_wrap = box_style_specified.flex_wrap;
    }
    if (inner_block == .grid) {
        const info = &box_gen.stacks.block_info.top.?;
        info.is_grid_container = true;
        const template = computer.getSpecifiedValue(.box_gen, .grid_template);
        const font_size_px = computer.resolvedFontSizePx(.box_gen);
        const root_font_size_px = computer.resolvedRootFontSizePx(.box_gen);
        info.grid = .{
            .column_gap = solve.length(.px, box_style_specified.column_gap.resolvePx(font_size_px, root_font_size_px)),
            .row_gap = solve.length(.px, box_style_specified.row_gap.resolvePx(font_size_px, root_font_size_px)),
            .columns = template.columns,
            .rows = template.rows,
            .areas = template.areas,
            .auto_flow = template.auto_flow,
            .auto_columns = template.auto_columns,
            .auto_rows = template.auto_rows,
            .justify_content = box_style_specified.justify_content,
            .font_size_px = font_size_px,
            .root_font_size_px = root_font_size_px,
            .align_items = box_style_specified.align_items,
            .justify_items = box_style_specified.justify_items,
        };
    }
}

pub fn nullNode(box_gen: *BoxGen) ?void {
    popBlock(box_gen) orelse {
        endMode(box_gen);
        return {};
    };
    return null;
}

pub fn afterFlowMode() noreturn {
    unreachable;
}

pub fn beforeInlineMode() SizeMode {
    return .normal;
}

pub fn afterInlineMode() void {}

pub fn afterStfMode() noreturn {
    unreachable;
}

fn pushBlock(
    box_gen: *BoxGen,
    node: NodeId,
    sizes: BlockUsedSizes,
    stacking_context: SctBuilder.Type,
    position: BoxStyle.Position,
) !void {
    // The operations here must have corresponding reverse operations in `popBlock`.
    box_gen.bfc_stack.top.? += 1;
    const box_style = BoxStyle{ .outer = .{ .block = .flow }, .position = position };
    const cb = box_gen.containingBlockSize();
    const ref = try box_gen.pushFlowBlock(box_style, sizes, .normal, stacking_context, node);
    box_gen.getLayout().box_tree.ptr.getSubtree(ref.subtree).blocks.items(.containing_block)[ref.index] = .{ cb.width, cb.height orelse -1 };
    try box_gen.getLayout().box_tree.setGeneratedBox(node, .{ .block_ref = ref });
    try box_gen.getLayout().pushNode();
}

fn popBlock(box_gen: *BoxGen) ?void {
    // The operations here must be the reverse of the ones in `pushBlock`.
    const bfc_depth = &box_gen.bfc_stack.top.?;
    bfc_depth.* -= 1;
    if (bfc_depth.* == 0) {
        box_gen.registerFloatLeaf();
        return null;
    }
    box_gen.popFlowBlock(.normal);
    box_gen.getLayout().popNode();
}

pub const ContainingBlockWidth = union(SizeMode) {
    normal: Unit,
    stf,
};

/// Resolve all em values in block sizes to px using the element's computed font-size.
/// Called before passing sizes to solve functions which expect only px/percentage/auto.
pub fn resolveBlockEm(sizes: BlockComputedSizes, fs: f32, rfs: f32) BlockComputedSizes {
    return .{
        .content_width = .{
            .width = sizes.content_width.width.resolveEm(fs, rfs),
            .min_width = sizes.content_width.min_width.resolveEm(fs, rfs),
            .max_width = sizes.content_width.max_width.resolveEm(fs, rfs),
            .box_sizing = sizes.content_width.box_sizing,
            .aspect_ratio = sizes.content_width.aspect_ratio,
        },
        .horizontal_edges = .{
            .margin_left = sizes.horizontal_edges.margin_left.resolveEm(fs, rfs),
            .margin_right = sizes.horizontal_edges.margin_right.resolveEm(fs, rfs),
            .padding_left = sizes.horizontal_edges.padding_left.resolveEm(fs, rfs),
            .padding_right = sizes.horizontal_edges.padding_right.resolveEm(fs, rfs),
            .border_left = sizes.horizontal_edges.border_left.resolveEm(fs, rfs),
            .border_right = sizes.horizontal_edges.border_right.resolveEm(fs, rfs),
        },
        .content_height = .{
            .height = sizes.content_height.height.resolveEm(fs, rfs),
            .min_height = sizes.content_height.min_height.resolveEm(fs, rfs),
            .max_height = sizes.content_height.max_height.resolveEm(fs, rfs),
        },
        .vertical_edges = .{
            .margin_top = sizes.vertical_edges.margin_top.resolveEm(fs, rfs),
            .margin_bottom = sizes.vertical_edges.margin_bottom.resolveEm(fs, rfs),
            .padding_top = sizes.vertical_edges.padding_top.resolveEm(fs, rfs),
            .padding_bottom = sizes.vertical_edges.padding_bottom.resolveEm(fs, rfs),
            .border_top = sizes.vertical_edges.border_top.resolveEm(fs, rfs),
            .border_bottom = sizes.vertical_edges.border_bottom.resolveEm(fs, rfs),
        },
        .insets = .{
            .top = sizes.insets.top.resolveEm(fs, rfs),
            .right = sizes.insets.right.resolveEm(fs, rfs),
            .bottom = sizes.insets.bottom.resolveEm(fs, rfs),
            .left = sizes.insets.left.resolveEm(fs, rfs),
        },
    };
}
/// Blink's legacy alignment of block-level children (CSS 2.1 §10.3.3 plus
/// LayoutBox::ComputeInlineDirectionMargins): when the parent's text-align
/// is -webkit-center/-right/-left and the child has a non-auto width and no
/// auto inline margins, its margin box is centered / right / left aligned
/// in the containing block instead of the end margin absorbing the rest.
pub fn alignToParentTextAlign(sizes: *BlockUsedSizes, cb_width: Unit, parent_align: zss.values.types.TextAlign) void {
    switch (parent_align) {
        .@"-webkit-center", .@"-webkit-right", .@"-webkit-left" => {},
        else => return,
    }
    if (sizes.intrinsic.width == .auto or sizes.intrinsic.margin_start_auto or sizes.intrinsic.margin_end_auto) return;
    const width = sizes.get(.inline_size) orelse return;
    const edges = sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end;
    const start = sizes.specified_margins[0];
    const end = sizes.specified_margins[1];
    const leftover = cb_width -| width -| edges -| start -| end;
    if (leftover <= 0) return;
    const new_start: Unit = switch (parent_align) {
        .@"-webkit-center" => start + @divFloor(leftover, 2),
        .@"-webkit-right" => start + leftover,
        else => start,
    };
    sizes.setValue(.margin_inline_start, new_start);
    sizes.setValue(.margin_inline_end, cb_width -| width -| edges -| new_start);
}

/// The specified-value kinds `Layout/intrinsic.zig` needs: whether `width`
/// is auto, a fixed length or a percentage, and which inline margins are
/// auto (they contribute zero).
pub fn intrinsicFlags(env: *const zss.Environment, specified: BlockComputedSizes) BoxTree.Subtree.IntrinsicFlags {
    return .{
        .width = switch (specified.content_width.width) {
            .auto => .auto,
            .percentage => .percentage,
            // A math function with a percentage is cyclic like one (CSS
            // Sizing 3 §5.2.1).
            .calc => |c| if (solve.calcHasPercentage(env, c)) .percentage else .fixed,
            else => .fixed,
        },
        .margin_start_auto = specified.horizontal_edges.margin_left == .auto,
        .margin_end_auto = specified.horizontal_edges.margin_right == .auto,
        .margin_top_auto = specified.vertical_edges.margin_top == .auto,
        .margin_bottom_auto = specified.vertical_edges.margin_bottom == .auto,
        .height_auto = specified.content_height.height == .auto,
        .height_percentage = switch (specified.content_height.height) {
            .percentage => |v| v,
            else => null,
        },
        .border_box = specified.content_width.box_sizing == .border_box,
        .min_width_auto = specified.content_width.min_width == .auto,
        .min_height_auto = specified.content_height.min_height == .auto,
    };
}

/// Specified inline margins in layout units; auto and percentages are 0
/// (CSS Sizing 3 §5.2.1: percentage margins contribute zero to intrinsic
/// sizes).
pub fn specifiedMargins(env: *const zss.Environment, specified: BlockComputedSizes) [2]Unit {
    const conv = struct {
        fn f(e: *const zss.Environment, m: zss.values.types.Margin) Unit {
            return switch (m) {
                .px => |px| solve.length(.px, px),
                // Percentages resolve against zero here.
                .calc => |c| solve.calc(e, c, 0).?,
                else => 0,
            };
        }
    };
    return .{ conv.f(env, specified.horizontal_edges.margin_left), conv.f(env, specified.horizontal_edges.margin_right) };
}

pub fn percentWidth(env: *const zss.Environment, specified: BlockComputedSizes) BoxTree.Subtree.PercentWidth {
    return switch (specified.content_width.width) {
        .percentage => |p| .{ .percentage = p },
        .calc => |c| if (solve.calcHasPercentage(env, c)) .{ .calc = c } else .{ .percentage = .{ .number = 0 } },
        else => .{ .percentage = .{ .number = 0 } },
    };
}

/// The width the constraint equation of CSS 2.1 §10.3.3 gives an element of
/// `sizes` in a containing block `cbw` wide, its auto margins taken as 0.
pub fn stretchWidth(sizes: BlockUsedSizes, cbw: Unit) Unit {
    return @max(0, cbw -| (sizes.border_inline_start +| sizes.border_inline_end +|
        sizes.padding_inline_start +| sizes.padding_inline_end +|
        (sizes.get(.margin_inline_start) orelse 0) +| (sizes.get(.margin_inline_end) orelse 0)));
}

/// The percentage base of a containing block width: none while shrinking to fit.
fn cbwBase(containing_block_width: ContainingBlockWidth) ?Unit {
    return switch (containing_block_width) {
        .normal => |cbw| cbw,
        .stf => null,
    };
}

/// CSS Sizing 4 §4.2: a non-replaced box with a preferred aspect ratio takes an
/// automatic size from the other axis as a replaced element with a natural ratio and
/// no natural size does (CSS 2.1 §10.3.2, §10.6.2). Runs in the size solvers after
/// the specified sizes are resolved and before auto margins are.
///
/// A definite height with an `auto` width: the width is the height through the
/// ratio. An `auto` height: the block axis is ratio-dependent (`intrinsic.ratio`;
/// the height follows the used width — `settleRatioBlockSize`, `solveUsedHeight`,
/// `relayout.relayoutContent`).
///
/// Not done: the automatic minimum *width* of §4.3 (the min-content width of a box
/// whose width comes from its height).
pub fn applyAspectRatio(computer: *StyleComputer, specified_sizes: BlockComputedSizes, sizes: *BlockUsedSizes) void {
    const aspect = specified_sizes.content_width.aspect_ratio;
    // A replaced element's ratio is `replaced.applyNaturalSize`'s; an image of no
    // known size is sized like any other box.
    if (computer.env.getNodeProperty(.replaced, computer.current.node) == .object) return;
    sizes.intrinsic.ratio = .{};
    const ratio_value = aspect.preferred(null) orelse return;
    const edges_w = sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end;
    const edges_h = sizes.border_block_start +| sizes.border_block_end +| sizes.padding_block_start +| sizes.padding_block_end;
    var ratio: BoxTree.Subtree.Ratio = .{
        .value = ratio_value,
        .border_box = aspect.usesBoxSizing() and specified_sizes.content_width.box_sizing == .border_box,
    };
    const width_auto = sizes.isAuto(.inline_size);
    if (sizes.get(.block_size)) |h| {
        if (!width_auto) return;
        // The inline axis is ratio-dependent: the used height (within its own
        // min/max) through the ratio.
        const used_h = solve.clampSize(h, sizes.min_block_size, sizes.max_block_size);
        sizes.setValue(.inline_size, ratio.inlineSize(used_h, edges_w, edges_h));
        sizes.intrinsic.width = .fixed;
        return;
    }
    // The block axis is ratio-dependent.
    const min_h_auto = specified_sizes.content_height.min_height == .auto;
    ratio.content_min = min_h_auto and !computer.getSpecifiedValue(.box_gen, .box_style).overflow.scrollContainer();
    sizes.intrinsic.ratio = ratio;
    if (!width_auto) return;
    // §4.4: a definite minimum, then a definite maximum, of the block axis is
    // transferred to an indefinite one of the inline axis, whose size is automatic.
    const max_w_none = sizes.max_inline_size == std.math.maxInt(Unit);
    const max_h_none = sizes.max_block_size == std.math.maxInt(Unit);
    if (specified_sizes.content_width.min_width == .auto and !min_h_auto and sizes.min_block_size > 0) {
        sizes.min_inline_size = @min(ratio.inlineSize(sizes.min_block_size, edges_w, edges_h), sizes.max_inline_size);
    }
    if (max_w_none and !max_h_none) {
        sizes.max_inline_size = @max(ratio.inlineSize(sizes.max_block_size, edges_w, edges_h), sizes.min_inline_size);
    }
}

/// The ratio-dependent height of a box whose width is known is definite (CSS Sizing
/// 4 §4.2): percentages of its children resolve against it, and it is not `auto` for
/// margin collapsing (§4.2.1). The content can still make the box taller
/// (`solveUsedHeight`).
pub fn settleRatioBlockSize(sizes: *BlockUsedSizes) void {
    if (sizes.intrinsic.ratio.value == 0 or sizes.get(.block_size) != null) return;
    const w = sizes.get(.inline_size) orelse return;
    sizes.setValue(.block_size, sizes.intrinsic.ratio.usedBlockSize(
        w,
        sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end,
        sizes.border_block_start +| sizes.border_block_end +| sizes.padding_block_start +| sizes.padding_block_end,
        0,
        sizes.min_block_size,
        sizes.max_block_size,
    ));
}

pub fn solveAllSizes(
    computer: *StyleComputer,
    position: BoxTree.BoxStyle.Position,
    containing_block_width: ContainingBlockWidth,
    containing_block_height: ?Unit,
    parent_is_flex_or_grid: bool,
) BlockUsedSizes {
    const border_styles = computer.getSpecifiedValue(.box_gen, .border_styles);
    // Get element's computed font-size for em resolution.
    const font_size_px = computer.resolvedFontSizePx(.box_gen);

    // Resolve em values in specified sizes using element's computed font-size.
    const specified_sizes = resolveBlockEm(BlockComputedSizes{
        .content_width = computer.getSpecifiedValue(.box_gen, .content_width),
        .horizontal_edges = computer.getSpecifiedValue(.box_gen, .horizontal_edges),
        .content_height = computer.getSpecifiedValue(.box_gen, .content_height),
        .vertical_edges = computer.getSpecifiedValue(.box_gen, .vertical_edges),
        .insets = computer.getSpecifiedValue(.box_gen, .insets),
    }, font_size_px, computer.resolvedRootFontSizePx(.box_gen));
    const percentage_base_unit = switch (containing_block_width) {
        .normal => |value| value,
        .stf => 0,
    };

    var computed_sizes: BlockComputedSizes = undefined;
    var sizes: BlockUsedSizes = undefined;
    sizes.was_auto_inline_size = false;
    sizes.intrinsic = intrinsicFlags(computer.env, specified_sizes);
    sizes.intrinsic.contain = containment(computer);
    sizes.percent_width = percentWidth(computer.env, specified_sizes);
    sizes.specified_margins = specifiedMargins(computer.env, specified_sizes);
    const env = computer.env;
    solveWidthAndHorizontalMargins(env, specified_sizes, containing_block_width, &computed_sizes, &sizes);
    solveHorizontalBorderPadding(env, specified_sizes.horizontal_edges, percentage_base_unit, border_styles, &computed_sizes.horizontal_edges, &sizes);
    solveHeight(env, specified_sizes.content_height, containing_block_height, &computed_sizes.content_height, &sizes);
    solveVerticalEdges(env, specified_sizes.vertical_edges, percentage_base_unit, border_styles, &computed_sizes.vertical_edges, &sizes);
    // box-sizing: border-box — specified width/height includes padding and border.
    // Subtract them to get content-box dimensions that the layout engine uses internally.
    if (specified_sizes.content_width.box_sizing == .border_box) {
        // The sizes were clamped as border-box sizes when set; from here on the
        // limits are the content box's.
        borderBoxMinMax(&sizes);
        if (sizes.get(.inline_size)) |w| {
            const h_adjustment = sizes.border_inline_start +| sizes.border_inline_end +|
                sizes.padding_inline_start +| sizes.padding_inline_end;
            sizes.setValue(.inline_size, @max(0, w -| h_adjustment));
        }
        if (sizes.get(.block_size)) |h| {
            const v_adjustment = sizes.border_block_start +| sizes.border_block_end +|
                sizes.padding_block_start +| sizes.padding_block_end;
            sizes.setValue(.block_size, @max(0, h -| v_adjustment));
        }
    }
    // A replaced element's auto sizes come from its natural size (CSS 2.1
    // §10.3.2, §10.6.2), before auto margins are resolved (§10.3.4).
    replaced.applyNaturalSize(computer.env, computer.current.node, &sizes, sizes.isAuto(.inline_size), switch (containing_block_width) {
        .normal => |cbw| stretchWidth(sizes, cbw),
        .stf => null,
    }, specified_sizes.content_width.aspect_ratio);
    applyAspectRatio(computer, specified_sizes, &sizes);
    switch (containing_block_width) {
        .normal => {
            // Save auto flags before adjustWidthAndMargins clears them
            const was_auto = .{
                .inline_size = sizes.isAuto(.inline_size),
                .margin_inline_start = sizes.isAuto(.margin_inline_start),
                .margin_inline_end = sizes.isAuto(.margin_inline_end),
            };
            sizes.was_auto_inline_size = was_auto.inline_size;
            if (parent_is_flex_or_grid) {
                // CSS Flexbox §8.1 / Grid §11.3: flex/grid items do NOT use
                // the block-level overconstrained rule (CSS 2.1 §10.3.3).
                // Auto margins resolve to 0 here; the flex algorithm handles
                // free-space distribution via auto margins during positioning.
                if (was_auto.margin_inline_start) sizes.setValue(.margin_inline_start, 0);
                if (was_auto.margin_inline_end) sizes.setValue(.margin_inline_end, 0);
                if (was_auto.inline_size) {
                    sizes.setValue(.inline_size, percentage_base_unit -|
                        (sizes.border_inline_start +| sizes.border_inline_end +|
                         sizes.padding_inline_start +| sizes.padding_inline_end +|
                         sizes.margin_inline_start_untagged +| sizes.margin_inline_end_untagged));
                }
                sizes.setValueFlagOnly(.margin_inline_start);
                sizes.setValueFlagOnly(.margin_inline_end);
                sizes.setValueFlagOnly(.inline_size);
            } else {
                adjustWidthAndMargins(&sizes, percentage_base_unit);
            }
            // TODO: Do this in adjustWidthAndMargins
            const width_before_clamp = sizes.get(.inline_size).?;
            sizes.inline_size_untagged = solve.clampSize(width_before_clamp, sizes.min_inline_size, sizes.max_inline_size);
            // CSS2.2§10.4: when max-width constrains an auto width,
            // re-compute auto margins as if width were a fixed value.
            if (was_auto.inline_size) {
                if (was_auto.margin_inline_start or was_auto.margin_inline_end) {
                    const width_margin_space = percentage_base_unit -|
                        (sizes.border_inline_start +| sizes.border_inline_end +|
                         sizes.padding_inline_start +| sizes.padding_inline_end);
                    const shr_amount = @intFromBool(was_auto.margin_inline_start and was_auto.margin_inline_end);
                    const leftover_margin = @max(0, width_margin_space -|
                        (sizes.inline_size_untagged +| sizes.margin_inline_start_untagged +| sizes.margin_inline_end_untagged));
                    if (was_auto.margin_inline_start) sizes.setValue(.margin_inline_start, leftover_margin >> shr_amount);
                    if (was_auto.margin_inline_end) sizes.setValue(.margin_inline_end, (leftover_margin >> shr_amount) +| @mod(leftover_margin, 2));
                }
            }
        },
        .stf => {},
    }
    if (sizes.get(.block_size)) |block_size| {
        sizes.block_size_untagged = solve.clampSize(block_size, sizes.min_block_size, sizes.max_block_size);
        sizes.intrinsic.specified_block_size = sizes.block_size_untagged;
    } else settleRatioBlockSize(&sizes);
    if (sizes.intrinsic.width != .auto and sizes.get(.inline_size) != null) sizes.intrinsic.specified_inline_size = sizes.inline_size_untagged;

    computed_sizes.insets = solve.insets(specified_sizes.insets);
    solveInsets(computed_sizes.insets, position, &sizes);

    // solveWidthAndHorizontalMargins fills width/min/max only; the computed
    // value of box-sizing is its specified value (it is not a length).
    computed_sizes.content_width.box_sizing = specified_sizes.content_width.box_sizing;
    computed_sizes.content_width.aspect_ratio = specified_sizes.content_width.aspect_ratio;
    computer.setComputedValue(.box_gen, .content_width, computed_sizes.content_width);
    computer.setComputedValue(.box_gen, .horizontal_edges, computed_sizes.horizontal_edges);
    computer.setComputedValue(.box_gen, .content_height, computed_sizes.content_height);
    computer.setComputedValue(.box_gen, .vertical_edges, computed_sizes.vertical_edges);
    computer.setComputedValue(.box_gen, .insets, computed_sizes.insets);
    computer.setComputedValue(.box_gen, .border_styles, border_styles);

    return sizes;
}

/// Solves the following list of properties according to CSS2§10.2, CSS2§10.3.3, and CSS2§10.4.
/// Properties: 'min-width', 'max-width', 'width', 'margin-left', 'margin-right'
fn solveWidthAndHorizontalMargins(
    env: *const zss.Environment,
    specified: BlockComputedSizes,
    containing_block_width: ContainingBlockWidth,
    computed: *BlockComputedSizes,
    sizes: *BlockUsedSizes,
) void {
    // TODO: Also use the logical properties ('inline-size', 'border-inline-start', etc.) to determine lengths.

    switch (containing_block_width) {
        .normal => |cbw| assert(cbw >= 0),
        .stf => {},
    }

    switch (specified.content_width.min_width) {
        .auto => {
            computed.content_width.min_width = .auto;
            sizes.min_inline_size = 0;
        },
        .px => |value| {
            computed.content_width.min_width = .{ .px = value };
            sizes.min_inline_size = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.content_width.min_width = .{ .percentage = value };
            sizes.min_inline_size = switch (containing_block_width) {
                .normal => |cbw| solve.positivePercentage(value, cbw),
                .stf => 0,
            };
        },
        .calc => |value| {
            computed.content_width.min_width = .{ .calc = value };
            sizes.min_inline_size = solve.positiveCalc(env, value, cbwBase(containing_block_width)) orelse 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.content_width.max_width) {
        .px => |value| {
            computed.content_width.max_width = .{ .px = value };
            sizes.max_inline_size = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.content_width.max_width = .{ .percentage = value };
            sizes.max_inline_size = switch (containing_block_width) {
                .normal => |cbw| solve.positivePercentage(value, cbw),
                .stf => std.math.maxInt(Unit),
            };
        },
        .calc => |value| {
            computed.content_width.max_width = .{ .calc = value };
            sizes.max_inline_size = solve.positiveCalc(env, value, cbwBase(containing_block_width)) orelse std.math.maxInt(Unit);
        },
        .none => {
            computed.content_width.max_width = .none;
            sizes.max_inline_size = std.math.maxInt(Unit);
        },
        .em => unreachable,
        .rem => unreachable,
    }

    switch (specified.content_width.width) {
        .px => |value| {
            computed.content_width.width = .{ .px = value };
            sizes.setValue(.inline_size, solve.positiveLength(.px, value));
        },
        .percentage => |value| {
            computed.content_width.width = .{ .percentage = value };
            switch (containing_block_width) {
                .normal => |cbw| sizes.setValue(.inline_size, solve.positivePercentage(value, cbw)),
                .stf => sizes.setAuto(.inline_size),
            }
        },
        .calc => |value| {
            computed.content_width.width = .{ .calc = value };
            if (solve.positiveCalc(env, value, cbwBase(containing_block_width))) |w|
                sizes.setValue(.inline_size, w)
            else
                sizes.setAuto(.inline_size);
        },
        .auto => {
            computed.content_width.width = .auto;
            sizes.setAuto(.inline_size);
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.horizontal_edges.margin_left) {
        .px => |value| {
            computed.horizontal_edges.margin_left = .{ .px = value };
            sizes.setValue(.margin_inline_start, solve.length(.px, value));
        },
        .percentage => |value| {
            computed.horizontal_edges.margin_left = .{ .percentage = value };
            switch (containing_block_width) {
                .normal => |cbw| sizes.setValue(.margin_inline_start, solve.percentage(value, cbw)),
                .stf => sizes.setAuto(.margin_inline_start),
            }
        },
        .calc => |value| {
            computed.horizontal_edges.margin_left = .{ .calc = value };
            if (solve.calc(env, value, cbwBase(containing_block_width))) |m|
                sizes.setValue(.margin_inline_start, m)
            else
                sizes.setAuto(.margin_inline_start);
        },
        .auto => {
            computed.horizontal_edges.margin_left = .auto;
            sizes.setAuto(.margin_inline_start);
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.horizontal_edges.margin_right) {
        .px => |value| {
            computed.horizontal_edges.margin_right = .{ .px = value };
            sizes.setValue(.margin_inline_end, solve.length(.px, value));
        },
        .percentage => |value| {
            computed.horizontal_edges.margin_right = .{ .percentage = value };
            switch (containing_block_width) {
                .normal => |cbw| sizes.setValue(.margin_inline_end, solve.percentage(value, cbw)),
                .stf => sizes.setAuto(.margin_inline_end),
            }
        },
        .calc => |value| {
            computed.horizontal_edges.margin_right = .{ .calc = value };
            if (solve.calc(env, value, cbwBase(containing_block_width))) |m|
                sizes.setValue(.margin_inline_end, m)
            else
                sizes.setAuto(.margin_inline_end);
        },
        .auto => {
            computed.horizontal_edges.margin_right = .auto;
            sizes.setAuto(.margin_inline_end);
        },
        .em => unreachable,
        .rem => unreachable,
    }
}

fn solveHorizontalBorderPadding(
    env: *const zss.Environment,
    specified: SpecifiedValues(.horizontal_edges),
    containing_block_width: Unit,
    border_styles: SpecifiedValues(.border_styles),
    computed: *ComputedValues(.horizontal_edges),
    sizes: *BlockUsedSizes,
) void {
    assert(containing_block_width >= 0);

    {
        const multiplier = solve.borderWidthMultiplier(border_styles.left);
        switch (specified.border_left) {
            .px => |value| {
                const width = value * multiplier;
                computed.border_left = .{ .px = width };
                sizes.border_inline_start = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.border_left = .{ .px = width };
                sizes.border_inline_start = solve.positiveLength(.px, width);
            },
        }
    }
    {
        const multiplier = solve.borderWidthMultiplier(border_styles.right);
        switch (specified.border_right) {
            .px => |value| {
                const width = value * multiplier;
                computed.border_right = .{ .px = width };
                sizes.border_inline_end = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.border_right = .{ .px = width };
                sizes.border_inline_end = solve.positiveLength(.px, width);
            },
        }
    }

    switch (specified.padding_left) {
        .px => |value| {
            computed.padding_left = .{ .px = value };
            sizes.padding_inline_start = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.padding_left = .{ .percentage = value };
            sizes.padding_inline_start = solve.positivePercentage(value, containing_block_width);
        },
        .calc => |value| {
            computed.padding_left = .{ .calc = value };
            sizes.padding_inline_start = solve.positiveCalc(env, value, containing_block_width).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.padding_right) {
        .px => |value| {
            computed.padding_right = .{ .px = value };
            sizes.padding_inline_end = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.padding_right = .{ .percentage = value };
            sizes.padding_inline_end = solve.positivePercentage(value, containing_block_width);
        },
        .calc => |value| {
            computed.padding_right = .{ .calc = value };
            sizes.padding_inline_end = solve.positiveCalc(env, value, containing_block_width).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
}

fn solveHeight(
    env: *const zss.Environment,
    specified: SpecifiedValues(.content_height),
    containing_block_height: ?Unit,
    computed: *ComputedValues(.content_height),
    sizes: *BlockUsedSizes,
) void {
    if (containing_block_height) |h| assert(h >= 0);

    switch (specified.min_height) {
        .auto => {
            computed.min_height = .auto;
            sizes.min_block_size = 0;
        },
        .px => |value| {
            computed.min_height = .{ .px = value };
            sizes.min_block_size = solve.positiveLength(.px, value);
        },

        .percentage => |value| {
            computed.min_height = .{ .percentage = value };
            sizes.min_block_size = if (containing_block_height) |s|
                solve.positivePercentage(value, s)
            else
                0;
        },
        .calc => |value| {
            computed.min_height = .{ .calc = value };
            sizes.min_block_size = solve.positiveCalc(env, value, containing_block_height) orelse 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.max_height) {
        .px => |value| {
            computed.max_height = .{ .px = value };
            sizes.max_block_size = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.max_height = .{ .percentage = value };
            sizes.max_block_size = if (containing_block_height) |s|
                solve.positivePercentage(value, s)
            else
                std.math.maxInt(Unit);
        },
        .calc => |value| {
            computed.max_height = .{ .calc = value };
            sizes.max_block_size = solve.positiveCalc(env, value, containing_block_height) orelse std.math.maxInt(Unit);
        },
        .none => {
            computed.max_height = .none;
            sizes.max_block_size = std.math.maxInt(Unit);
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.height) {
        .px => |value| {
            computed.height = .{ .px = value };
            sizes.setValue(.block_size, solve.positiveLength(.px, value));
        },
        .percentage => |value| {
            computed.height = .{ .percentage = value };
            if (containing_block_height) |h|
                sizes.setValue(.block_size, solve.positivePercentage(value, h))
            else
                sizes.setAuto(.block_size);
        },
        .calc => |value| {
            computed.height = .{ .calc = value };
            if (solve.positiveCalc(env, value, containing_block_height)) |h|
                sizes.setValue(.block_size, h)
            else
                sizes.setAuto(.block_size);
        },
        .auto => {
            computed.height = .auto;
            sizes.setAuto(.block_size);
        },
        .em => unreachable,
        .rem => unreachable,
    }
}

/// This is an implementation of CSS2§10.5 and CSS2§10.6.3.
fn solveVerticalEdges(
    env: *const zss.Environment,
    specified: SpecifiedValues(.vertical_edges),
    containing_block_width: Unit,
    border_styles: SpecifiedValues(.border_styles),
    computed: *ComputedValues(.vertical_edges),
    sizes: *BlockUsedSizes,
) void {
    // TODO: Also use the logical properties ('block-size', 'border-block-start', etc.) to determine lengths.

    assert(containing_block_width >= 0);

    {
        const multiplier = solve.borderWidthMultiplier(border_styles.top);
        switch (specified.border_top) {
            .px => |value| {
                const width = value * multiplier;
                computed.border_top = .{ .px = width };
                sizes.border_block_start = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.border_top = .{ .px = width };
                sizes.border_block_start = solve.positiveLength(.px, width);
            },
        }
    }
    {
        const multiplier = solve.borderWidthMultiplier(border_styles.bottom);
        switch (specified.border_bottom) {
            .px => |value| {
                const width = value * multiplier;
                computed.border_bottom = .{ .px = width };
                sizes.border_block_end = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.border_bottom = .{ .px = width };
                sizes.border_block_end = solve.positiveLength(.px, width);
            },
        }
    }
    switch (specified.padding_top) {
        .px => |value| {
            computed.padding_top = .{ .px = value };
            sizes.padding_block_start = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.padding_top = .{ .percentage = value };
            sizes.padding_block_start = solve.positivePercentage(value, containing_block_width);
        },
        .calc => |value| {
            computed.padding_top = .{ .calc = value };
            sizes.padding_block_start = solve.positiveCalc(env, value, containing_block_width).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.padding_bottom) {
        .px => |value| {
            computed.padding_bottom = .{ .px = value };
            sizes.padding_block_end = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.padding_bottom = .{ .percentage = value };
            sizes.padding_block_end = solve.positivePercentage(value, containing_block_width);
        },
        .calc => |value| {
            computed.padding_bottom = .{ .calc = value };
            sizes.padding_block_end = solve.positiveCalc(env, value, containing_block_width).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.margin_top) {
        .px => |value| {
            computed.margin_top = .{ .px = value };
            sizes.margin_block_start = solve.length(.px, value);
        },
        .percentage => |value| {
            computed.margin_top = .{ .percentage = value };
            sizes.margin_block_start = solve.percentage(value, containing_block_width);
        },
        .calc => |value| {
            computed.margin_top = .{ .calc = value };
            sizes.margin_block_start = solve.calc(env, value, containing_block_width).?;
        },
        .auto => {
            computed.margin_top = .auto;
            sizes.margin_block_start = 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.margin_bottom) {
        .px => |value| {
            computed.margin_bottom = .{ .px = value };
            sizes.margin_block_end = solve.length(.px, value);
        },
        .percentage => |value| {
            computed.margin_bottom = .{ .percentage = value };
            sizes.margin_block_end = solve.percentage(value, containing_block_width);
        },
        .calc => |value| {
            computed.margin_bottom = .{ .calc = value };
            sizes.margin_block_end = solve.calc(env, value, containing_block_width).?;
        },
        .auto => {
            computed.margin_bottom = .auto;
            sizes.margin_block_end = 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
}

pub fn solveInsets(
    computed: ComputedValues(.insets),
    position: BoxTree.BoxStyle.Position,
    sizes: *BlockUsedSizes,
) void {
    switch (position) {
        .static => {
            inline for (.{
                .inset_inline_start,
                .inset_inline_end,
                .inset_block_start,
                .inset_block_end,
            }) |field| {
                sizes.setValue(field, 0);
            }
        },
        .relative => {
            inline for (.{
                .{ "left", .inset_inline_start },
                .{ "right", .inset_inline_end },
                .{ "top", .inset_block_start },
                .{ "bottom", .inset_block_end },
            }) |pair| {
                switch (@field(computed, pair[0])) {
                    .px => |value| sizes.setValue(pair[1], solve.length(.px, value)),
                    .percentage => |percentage| sizes.setPercentage(pair[1], percentage),
                    // Insets are positioned from the specified values
                    // (BoxGen.solveInsets*); a math function is recorded like
                    // a percentage.
                    .calc => sizes.setPercentage(pair[1], .{ .number = 0 }),
                    .auto => sizes.setAuto(pair[1]),
                    .em => unreachable,
                    .rem => unreachable,
                }
            }
        },
        .absolute, .fixed => {
            // Absolute positioning: solve insets from computed styles
            inline for (.{
                .{ "left", .inset_inline_start },
                .{ "right", .inset_inline_end },
                .{ "top", .inset_block_start },
                .{ "bottom", .inset_block_end },
            }) |pair| {
                switch (@field(computed, pair[0])) {
                    .px => |value| sizes.setValue(pair[1], solve.length(.px, value)),
                    .percentage => |percentage| sizes.setPercentage(pair[1], percentage),
                    // Insets are positioned from the specified values
                    // (BoxGen.solveInsets*); a math function is recorded like
                    // a percentage.
                    .calc => sizes.setPercentage(pair[1], .{ .number = 0 }),
                    .auto => sizes.setAuto(pair[1]),
                    .em => unreachable,
                    .rem => unreachable,
                }
            }
        },
    }
}

/// Changes the sizes of a block that is in normal flow.
/// This implements the constraints described in CSS2.2§10.3.3.
pub fn adjustWidthAndMargins(sizes: *BlockUsedSizes, containing_block_width: Unit) void {
    // TODO: This algorithm doesn't completely follow the rules regarding `min-width` and `max-width`
    //       described in CSS 2.2 Section 10.4.
    const width_margin_space = containing_block_width -|
        (sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end);
    const auto = .{
        .inline_size = sizes.isAuto(.inline_size),
        .margin_inline_start = sizes.isAuto(.margin_inline_start),
        .margin_inline_end = sizes.isAuto(.margin_inline_end),
    };

    if (!auto.inline_size and !auto.margin_inline_start and !auto.margin_inline_end) {
        // None of the values were auto, so one of the margins must be set according to the other values.
        // TODO the margin that gets set is determined by the 'direction' property
        sizes.setValue(.margin_inline_end, width_margin_space -| sizes.inline_size_untagged -| sizes.margin_inline_start_untagged);
    } else if (!auto.inline_size) {
        // 'inline-size' is not auto, but at least one of 'margin-inline-start' and 'margin-inline-end' is.
        // If there is only one "auto", then that value gets the remaining margin space.
        // Else, there are 2 "auto"s, and both values get half the remaining margin space.
        const shr_amount = @intFromBool(auto.margin_inline_start and auto.margin_inline_end);
        const leftover_margin = @max(0, width_margin_space -|
            (sizes.inline_size_untagged +| sizes.margin_inline_start_untagged +| sizes.margin_inline_end_untagged));
        // TODO the margin that gets the extra 1 unit shall be determined by the 'direction' property
        if (auto.margin_inline_start) sizes.setValue(.margin_inline_start, leftover_margin >> shr_amount);
        if (auto.margin_inline_end) sizes.setValue(.margin_inline_end, (leftover_margin >> shr_amount) +| @mod(leftover_margin, 2));
    } else {
        // 'inline-size' is auto, so it is set according to the other values.
        // The margin values don't need to change.
        sizes.setValue(.inline_size, width_margin_space -| sizes.margin_inline_start_untagged -| sizes.margin_inline_end_untagged);
        sizes.setValueFlagOnly(.margin_inline_start);
        sizes.setValueFlagOnly(.margin_inline_end);
    }
}

pub fn solveStackingContext(computer: *StyleComputer, position: BoxTree.BoxStyle.Position) SctBuilder.Type {
    const z_index = computer.getSpecifiedValue(.box_gen, .z_index);
    computer.setComputedValue(.box_gen, .z_index, z_index);

    switch (position) {
        .static => return .none,
        // TODO: Position the block using the values of the 'inset' family of properties.
        .relative => switch (z_index.z_index) {
            .integer => |integer| return .{ .parentable = integer },
            .auto => return .{ .non_parentable = 0 },
        },
        .absolute, .fixed => switch (z_index.z_index) {
            // Absolute positioning creates stacking context when z-index is specified
            .integer => |integer| return .{ .parentable = integer },
            .auto => return .{ .non_parentable = 0 },
        },
    }
}

/// `box-sizing: border-box` (CSS Sizing 3 §3.3): `min-width` / `max-width` /
/// `min-height` / `max-height` size the border box too. The used values are
/// kept for the content box: take the padding and borders off (floored at
/// zero). Call once, after the edges are solved.
pub fn borderBoxMinMax(sizes: *BlockUsedSizes) void {
    const none = std.math.maxInt(Unit);
    const h = sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end;
    const v = sizes.border_block_start +| sizes.border_block_end +| sizes.padding_block_start +| sizes.padding_block_end;
    sizes.min_inline_size = @max(0, sizes.min_inline_size -| h);
    if (sizes.max_inline_size != none) sizes.max_inline_size = @max(0, sizes.max_inline_size -| h);
    sizes.min_block_size = @max(0, sizes.min_block_size -| v);
    if (sizes.max_block_size != none) sizes.max_block_size = @max(0, sizes.max_block_size -| v);
}

pub fn solveUsedWidth(width: Unit, min_width: Unit, max_width: Unit) Unit {
    return solve.clampSize(width, min_width, max_width);
}

/// `width`: the used content width (a ratio-dependent height follows it, CSS
/// Sizing 4 §4.2).
/// The size containment `container-type` gives the box of the current node (CSS
/// Conditional 5 §5.1), by its computed `display` (`ContainerType.containment`).
pub fn containment(computer: *const StyleComputer) zss.values.types.ContainerType {
    const specified = computer.getSpecifiedValue(.box_gen, .box_style);
    if (specified.container_type == .normal) return .normal;
    const display = if (computer.getComputedValue(.box_gen, .box_style)) |computed| computed.display else specified.display;
    return specified.container_type.containment(display);
}

pub fn solveUsedHeight(sizes: BlockUsedSizes, width: Unit, content_height: Unit) Unit {
    // Size containment on the block axis (CSS Contain 2 §3.1): the height of a box
    // without content.
    const auto_height = if (sizes.intrinsic.contain == .size) 0 else content_height;
    if (sizes.intrinsic.ratio.value != 0) return sizes.intrinsic.ratio.usedBlockSize(
        width,
        sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end,
        sizes.border_block_start +| sizes.border_block_end +| sizes.padding_block_start +| sizes.padding_block_end,
        auto_height,
        sizes.min_block_size,
        sizes.max_block_size,
    );
    return sizes.get(.block_size) orelse solve.clampSize(auto_height, sizes.min_block_size, sizes.max_block_size);
}

/// Adjoining margins collapse to the largest positive one plus the most
/// negative one (CSS 2.1 §8.3.1).
pub const MarginStrut = struct {
    positive: Unit = 0,
    negative: Unit = 0,

    pub fn append(strut: *MarginStrut, margin: Unit) void {
        if (margin > 0) strut.positive = @max(strut.positive, margin) else strut.negative = @min(strut.negative, margin);
    }

    pub fn sum(strut: MarginStrut) Unit {
        return strut.positive +| strut.negative;
    }

    /// `strut` with `margin` added.
    pub fn with(strut: MarginStrut, margin: Unit) MarginStrut {
        var result = strut;
        result.append(margin);
        return result;
    }
};

/// Result of offsetChildBlocks (CSS 2.1 §8.3.1, §10.6.3).
pub const OffsetResult = struct {
    /// The auto height when the last child's bottom margin stays inside.
    auto_height: Unit,
    /// The margins that collapse through the parent's top edge when it has
    /// no top border or padding: the first in-flow child's top margin and
    /// those of the self-collapsing boxes before it. The caller collapses
    /// them with the parent's own top margin.
    escaped_top: MarginStrut,
    /// The bottom of the last in-flow border box: the auto height when the
    /// last child's bottom margin collapses with the parent's
    /// (`collapsesBottomMargin`).
    content_end: Unit,
    /// The last in-flow child's bottom margin, collapsed with the
    /// self-collapsing boxes after it; empty without in-flow content.
    trailing: MarginStrut,
};

/// Whether a block's last in-flow child's bottom margin collapses with the
/// block's own bottom margin (CSS 2.1 §8.3.1): the block does not establish
/// a formatting context, its height is auto with no bottom border or
/// padding, it has in-flow content, and min/max-height leave that content's
/// height as the used height.
pub fn collapsesBottomMargin(is_bfc: bool, height_auto: bool, block_end_edges: Unit, result: OffsetResult, min_height: Unit, max_height: Unit) bool {
    if (is_bfc or !height_auto or block_end_edges != 0 or result.content_end <= 0) return false;
    return solve.clampSize(result.content_end, min_height, max_height) == result.content_end;
}

/// The floats beside one inline formatting context, for line-box
/// shortening (CSS 2.1 §9.5): float margin boxes in the IFC's coordinates
/// (x from its content-box left edge, y from its top). Built per IFC by the
/// BFC pass (`Layout/bfc.zig`).
pub const FloatContext = struct {
    floats: []const PlacedFloat,

    pub const Side = enum { left, right };

    pub const PlacedFloat = struct {
        side: Side,
        x: Unit,
        y: Unit,
        w: Unit,
        h: Unit,
    };

    /// Compute line-box exclusion for a line at line_y of height line_h.
    /// Returns the left edge offset and right edge limit.
    pub fn getLineExclusion(
        self: *const FloatContext,
        line_y: Unit,
        line_h: Unit,
        container_width: Unit,
    ) struct { left_offset: Unit, right_limit: Unit } {
        var left_offset: Unit = 0;
        var right_limit: Unit = container_width;
        for (self.floats) |f| {
            // Float rect [f.y, f.y + f.h) intersects line range [line_y, line_y + line_h)?
            if (f.y +| f.h <= line_y) continue;
            if (f.y >= line_y +| line_h) continue;
            switch (f.side) {
                .left => left_offset = @max(left_offset, f.x +| f.w),
                .right => right_limit = @min(right_limit, f.x),
            }
        }
        return .{ .left_offset = left_offset, .right_limit = right_limit };
    }
};

/// Position the in-flow children of a block container in normal flow, with
/// margin collapsing (CSS 2.1 §8.3.1). Floats and the formatting contexts
/// they appear in are laid out by `Layout/bfc.zig`; here a float child is
/// left where it is.
pub fn offsetChildBlocks(
    subtree: Subtree.View,
    index: Subtree.Size,
    skip: Subtree.Size,
    container_width: Unit,
    /// border_block_start + padding_block_start of the parent. 0 means the
    /// first child's top margin can escape (parent-child collapsing).
    parent_block_start_edge: Unit,
    /// Unused (kept for the callers' signature).
    box_tree: ?*const BoxTree,
) OffsetResult {
    _ = container_width;
    _ = box_tree;
    const skips = subtree.items(.skip);
    const out_of_flow_flags = subtree.items(.out_of_flow);
    const float_sides = subtree.items(.float_side);
    var child = index + 1;
    const end = index + skip;

    // CSS 2.1 Section 8.3.1: Collapsing margins.
    // `cursor` tracks the bottom of the last border box; `strut` holds the
    // margins adjoining the next child's top margin (the previous sibling's
    // bottom margin and the self-collapsing boxes since).
    var cursor: Unit = 0;
    var strut: MarginStrut = .{};
    // Still at the parent's top edge: margins here can escape through it.
    const can_escape = parent_block_start_edge == 0;
    var at_top_edge = true;
    var escaped_top: MarginStrut = .{};

    while (child < end) {
        if (out_of_flow_flags[child]) {
            // The static position (CSS 2.1 §10.3.7): where the box's margin
            // box would start in flow; `positioned.run` reads it.
            subtree.items(.offset)[child] = .{ .x = 0, .y = cursor + strut.sum() };
        } else if (float_sides[child] == .none) {
            const box_offsets = subtree.items(.box_offsets)[child];
            const margins = subtree.items(.margins)[child];
            const margin_top = box_offsets.border_pos.y; // = margin_block_start
            const border_box_h = box_offsets.border_size.h;
            const margin_bottom = margins.bottom;
            // A box with no border-box height (no content, padding or
            // border) is self-collapsing: its top and bottom margins
            // collapse through it, and with the margins on either side.
            const is_empty_box = (border_box_h == 0);

            strut.append(margin_top);
            if (at_top_edge and can_escape) {
                // Parent-child collapsing: the margins so far escape
                // through the parent's top edge; the child's border box
                // sits at the content top.
                subtree.items(.offset)[child] = .{ .x = 0, .y = -margin_top };
                if (is_empty_box) {
                    strut.append(margin_bottom);
                } else {
                    escaped_top = strut;
                    cursor = border_box_h;
                    strut = .{};
                    strut.append(margin_bottom);
                    at_top_edge = false;
                }
            } else if (is_empty_box) {
                // Its top border edge is where it would be with a bottom
                // border (§8.3.1); it takes no space.
                subtree.items(.offset)[child] = .{ .x = 0, .y = cursor + strut.sum() - margin_top };
                strut.append(margin_bottom);
                at_top_edge = false;
            } else {
                const border_box_y = cursor +| strut.sum();
                subtree.items(.offset)[child] = .{ .x = 0, .y = border_box_y - margin_top };
                cursor = border_box_y +| border_box_h;
                strut = .{};
                strut.append(margin_bottom);
                at_top_edge = false;
            }
        }
        child += skips[child];
    }
    // Only self-collapsing children at the top edge: all their margins
    // escape (the parent itself may still collapse through).
    if (at_top_edge and can_escape) escaped_top = strut;

    // Include the last normal-flow child's bottom margin in auto height,
    // but only if at least one child contributed non-zero height. When all
    // children are self-collapsing (cursor == 0), their collapsed margins
    // do not contribute to the parent's content height (CSS 2.1 §10.6.3).
    const has_content = cursor > 0;
    return .{
        .auto_height = if (has_content) cursor +| strut.sum() else cursor,
        .escaped_top = escaped_top,
        .content_end = cursor,
        .trailing = if (has_content) strut else .{},
    };
}

/// Offset children of a table row: all children at offset {0,0} (horizontal
/// positioning is handled by border_pos.x set during cell sizing).
/// Equalizes all cell heights to the tallest cell (CSS table row behavior).
/// Returns the maximum child height (the row's auto height).
pub fn offsetChildBlocksHorizontal(subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size) Unit {
    const skips = subtree.items(.skip);
    const out_of_flow_flags = subtree.items(.out_of_flow);
    const end = index + skip;

    // Pass 1: find max height and zero all offsets
    var child = index + 1;
    var max_height: Unit = 0;
    while (child < end) {
        subtree.items(.offset)[child] = .{ .x = 0, .y = 0 };
        if (!out_of_flow_flags[child]) {
            const box_offsets = subtree.items(.box_offsets)[child];
            const margins = subtree.items(.margins)[child];
            const child_height = box_offsets.border_pos.y +| box_offsets.border_size.h +| margins.bottom;
            max_height = @max(max_height, child_height);
        }
        child += skips[child];
    }

    // Pass 2: equalize cell content heights to the row height
    child = index + 1;
    while (child < end) {
        if (!out_of_flow_flags[child]) {
            const box_offsets = &subtree.items(.box_offsets)[child];
            const margins = subtree.items(.margins)[child];
            const non_content = box_offsets.border_pos.y +| margins.bottom;
            box_offsets.border_size.h = max_height -| non_content;
            // Recompute content_size.h from border_size.h
            box_offsets.content_size.h = box_offsets.border_size.h -| box_offsets.content_pos.y;
        }
        child += skips[child];
    }

    return max_height;
}

/// CSS Flexbox §9 Layout Algorithm.
/// Items are initially laid out at container width. This function:
///   §9.2: Determines flex base size from flex-basis or content measurement
///   §9.3: Collects items into lines, resolves flexible lengths (§9.7)
///   §9.4: Determines cross sizes per line
///   §9.5-9.6: Positions items with justify-content and align-items
/// Returns auto height: total cross extent of all lines.
pub fn offsetChildBlocksFlex(
    layout: *zss.Layout,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    index: Subtree.Size,
    skip: Subtree.Size,
    container_width: Unit,
    container_height: ?Unit,
    container_min_height: Unit,
    container_max_height: Unit,
    justify: BlockInfo.FlexJustify,
    align_items: BlockInfo.FlexAlign,
    flex_gap: Unit,
    flex_is_column: bool,
    flex_wrap: zss.values.types.FlexWrap,
) Unit {
    const box_tree = layout.box_tree.ptr;
    const skips = subtree.items(.skip);
    const out_of_flow_flags = subtree.items(.out_of_flow);
    const end = index + skip;

    const container_main = if (flex_is_column) (container_height orelse 0) else container_width;
    const container_cross = if (flex_is_column) container_width else (container_height orelse 0);
    const wrapping = flex_wrap != .nowrap;

    // --- Phase 1: Collect in-flow children ---
    // Per CSS Flexbox §4, whitespace-only anonymous flex items are not rendered.
    // In our box tree, inter-element whitespace generates IFC containers as direct
    // children of the flex container. These inflate cross sizes with their line-
    // height even though they contain only collapsible whitespace. Skip them,
    // matching grid.zig:114 which does the same for grid items.
    var children: [MAX_CHILDREN]Subtree.Size = undefined;
    var child_count: usize = 0;
    const block_types = subtree.items(.type);
    {
        var child = index + 1;
        while (child < end) {
            if (out_of_flow_flags[child]) {
                subtree.items(.offset)[child] = .{ .x = 0, .y = 0 };
            } else if (block_types[child] == .ifc_container) {
                // CSS Flexbox §4: anonymous text content directly inside a
                // flex container becomes an anonymous flex item. So
                // `<div style="display:flex">Hello</div>` makes "Hello" a
                // flex item that participates in justify/align. We must NOT
                // skip IFCs with real visible content — they need the flex
                // algorithm (centering, etc.) just like real block children.
                //
                // Whitespace-only IFCs (inter-element whitespace from
                // `<div>\n  <p>...</p>\n</div>`) still skip — rendering
                // them as flex items inflates cross-axis with their
                // line-height for zero visible benefit. has_visible_content
                // is set in inline.inlineElement when any non-whitespace
                // text run, inline-box, or inline-block is added.
                const ifc_id = switch (block_types[child]) {
                    .ifc_container => |id| id,
                    else => unreachable,
                };
                const ifc = box_tree.getIfc(ifc_id);
                if (!ifc.has_visible_content) {
                    subtree.items(.offset)[child] = .{ .x = 0, .y = 0 };
                } else if (child_count < MAX_CHILDREN) {
                    children[child_count] = child;
                    child_count += 1;
                }
            } else {
                if (child_count < MAX_CHILDREN) {
                    children[child_count] = child;
                    child_count += 1;
                }
            }
            child += skips[child];
        }
    }

    // An auto margin is zero until alignment gives it free space (§9.5 step 12,
    // §9.6 step 13); a layout before this one may have left its share in it.
    for (children[0..child_count]) |child_idx| {
        const flags = subtree.items(.intrinsic)[child_idx];
        if (flags.margin_start_auto or flags.margin_end_auto) {
            const m = subtree.items(.margins)[child_idx];
            setHorizontalMargins(subtree, child_idx, if (flags.margin_start_auto) 0 else m.left, if (flags.margin_end_auto) 0 else m.right);
        }
        if (flags.margin_top_auto or flags.margin_bottom_auto) {
            const m = subtree.items(.margins)[child_idx];
            setVerticalMargins(subtree, child_idx, if (flags.margin_top_auto) 0 else m.top, if (flags.margin_bottom_auto) 0 else m.bottom);
        }
    }

    // --- Phase 1b (§9.2 step 2, §9.4 step 11): cross sizes of column items ---
    // A column item's height (its main size) depends on its width, so the
    // width is settled first. An item that stretches (`align-self: stretch`
    // with an auto width) fills the container's inner width minus its
    // margins; any other auto-width item is sized fit-content (§9.2 step 3:
    // min(max-content, available)); a definite width is kept. The content is
    // laid out at that width before its main size is measured.
    if (flex_is_column) {
        for (0..child_count) |ci| {
            const child_idx = children[ci];
            if (block_types[child_idx] != .block) continue;
            const stretch = itemFlexAlign(subtree.items(.align_self)[child_idx], align_items, false) == .stretch;
            // Flex item margins are used as specified (auto margins are
            // resolved by alignment, §8.1), never over-constrained.
            const flags = subtree.items(.intrinsic)[child_idx];
            const margins = subtree.items(.specified_margins)[child_idx];
            const bo = subtree.items(.box_offsets)[child_idx];
            const available = @max(0, container_width -| margins[0] -| margins[1]);
            const border_w = switch (flags.width) {
                .auto => blk: {
                    const w = if (stretch and !flags.margin_start_auto and !flags.margin_end_auto)
                        available
                    else
                        @min(available, intrinsic.blockBorderBoxSizes(layout, subtree, subtree_id, child_idx).max);
                    // §9.4 step 11: the cross size is clamped by min / max-width.
                    const edges_w = bo.border_size.w -| bo.content_size.w;
                    break :blk solve.clampSize(@max(0, w -| edges_w), subtree.items(.min_inline_size)[child_idx], subtree.items(.max_inline_size)[child_idx]) +| edges_w;
                },
                .fixed => bo.border_size.w,
                .percentage => relayout.usedInlineSize(layout.inputs.env, subtree, child_idx, container_width).content_w + (bo.border_size.w - bo.content_size.w),
            };
            subtree.items(.margins)[child_idx].left = margins[0];
            subtree.items(.margins)[child_idx].right = margins[1];
            subtree.items(.box_offsets)[child_idx].border_pos.x = margins[0];
            // An earlier flex layout may have changed the height; the item's
            // own height is the natural one again before it is measured.
            if (flags.flexed_block) {
                relayout.unresolvePercentHeights(layout, subtree, subtree_id, child_idx);
                relayout.relayoutContent(layout, subtree, subtree_id, child_idx, bo.content_size.w);
                subtree.items(.intrinsic)[child_idx].flexed_block = false;
            } else if (!flags.height_auto and flags.specified_block_size >= 0) {
                relayout.setContentHeight(subtree, child_idx, flags.specified_block_size);
                relayout.resolvePercentHeights(layout, subtree, subtree_id, child_idx);
            }
            relayout.resizeItem(layout, subtree, subtree_id, child_idx, border_w);
        }
    }

    // --- Phase 2 (§9.2): Determine flex base size and hypothetical main size ---
    const flex_basis_values = subtree.items(.flex_basis_px);
    const flex_grows = subtree.items(.flex_grow);
    const flex_shrinks = subtree.items(.flex_shrink);
    var flex_base_sizes: [MAX_CHILDREN]Unit = undefined;
    var hypothetical_main_sizes: [MAX_CHILDREN]Unit = undefined;
    var min_main_sizes: [MAX_CHILDREN]Unit = undefined;
    var max_main_sizes: [MAX_CHILDREN]Unit = undefined;

    for (0..child_count) |ci| {
        const child_idx = children[ci];
        const basis_px = flex_basis_values[child_idx];

        if (basis_px >= 0) {
            // Definite flex-basis: use it directly
            flex_base_sizes[ci] = basis_px;
        } else if (ratioFlexBase(subtree, child_idx, flex_is_column, wrapping, container_height, align_items)) |base| {
            flex_base_sizes[ci] = base;
        } else {
            // flex-basis: auto — use the item's content/intrinsic size
            flex_base_sizes[ci] = measureContentMainSize(layout, subtree, subtree_id, child_idx, flex_is_column);
        }

        // §9.2 step 3E: the hypothetical main size is the flex base size
        // clamped by the item's min and max main size (a min wins over a max).
        const limits = flexMainLimits(layout, subtree, subtree_id, child_idx, flex_is_column, container_width);
        min_main_sizes[ci] = limits.min;
        max_main_sizes[ci] = limits.max;
        hypothetical_main_sizes[ci] = solve.clampSize(@max(0, flex_base_sizes[ci]), limits.min, limits.max);
    }

    // §9: Flex item margins participate in sizing, line-breaking, and positioning.
    var main_margin_sums: [MAX_CHILDREN]Unit = undefined;
    for (0..child_count) |ci| {
        const mm = childMainMargins(subtree, children[ci], flex_is_column);
        main_margin_sums[ci] = mm[0] +| mm[1];
    }

    // --- Phase 3 (§9.3): Collect into flex lines ---
    var line_starts: [MAX_LINES + 1]usize = undefined;
    var num_lines: usize = 0;
    {
        line_starts[0] = 0;
        if (!wrapping) {
            num_lines = 1;
            line_starts[1] = child_count;
        } else {
            var line_main: Unit = 0;
            var line_items: usize = 0;
            for (0..child_count) |ci| {
                const item_main = hypothetical_main_sizes[ci] +| main_margin_sums[ci];
                const with_gap: Unit = if (line_items > 0) flex_gap else 0;
                if (line_items > 0 and line_main + with_gap + item_main > container_main and num_lines < MAX_LINES) {
                    num_lines += 1;
                    line_starts[num_lines] = ci;
                    line_main = item_main;
                    line_items = 1;
                } else {
                    line_main +|= with_gap +| item_main;
                    line_items +|= 1;
                }
            }
            num_lines += 1;
            line_starts[num_lines] = child_count;
        }
    }

    // --- Phase 3b (§9.7): Resolve flexible lengths per line ---
    var used_main_sizes: [MAX_CHILDREN]Unit = undefined;
    for (0..num_lines) |line_idx| {
        const ls = line_starts[line_idx];
        const le = line_starts[line_idx +| 1];

        // §9.2 step 3: the main size of a column container of auto height is
        // its items' hypothetical sizes, within the container's own min and
        // max height; only a size that limit changes leaves free space.
        var line_main = container_main;
        if (flex_is_column and container_height == null) {
            var sum: Unit = if (le - ls > 1) flex_gap *| @as(Unit, @intCast(le - ls - 1)) else 0;
            for (ls..le) |ci| sum +|= hypothetical_main_sizes[ci] +| main_margin_sums[ci];
            line_main = solve.clampSize(sum, container_min_height, container_max_height);
            if (line_main == sum) {
                @memcpy(used_main_sizes[ls..le], hypothetical_main_sizes[ls..le]);
                continue;
            }
        }
        resolveFlexibleLengths(
            children[ls..le],
            flex_base_sizes[ls..le],
            hypothetical_main_sizes[ls..le],
            min_main_sizes[ls..le],
            max_main_sizes[ls..le],
            used_main_sizes[ls..le],
            main_margin_sums[ls..le],
            flex_grows,
            flex_shrinks,
            line_main,
            flex_gap,
        );
    }

    // --- Phase 4: Apply resolved sizes to box tree ---
    // Each item takes its resolved main size and its content is laid out
    // again at that size (§9.4 step 7: the hypothetical cross size comes
    // from laying the item out with its used main size).
    for (0..child_count) |ci| {
        const child_idx = children[ci];
        if (!flex_is_column) {
            relayout.resizeItem(layout, subtree, subtree_id, child_idx, used_main_sizes[ci]);
        } else if (block_types[child_idx] == .block) {
            // The item's content keeps the width it has; only its height
            // changes (the main size of a column item).
            const bo = subtree.items(.box_offsets)[child_idx];
            if (bo.border_size.h != used_main_sizes[ci]) {
                relayout.setContentHeight(subtree, child_idx, @max(0, used_main_sizes[ci] -| (bo.border_size.h -| bo.content_size.h)));
                if (subtree.items(.intrinsic)[child_idx].height_auto) subtree.items(.intrinsic)[child_idx].flexed_block = true;
            }
            // A flexed main size is definite when the container's is (§9.8).
            if (container_height != null) relayout.resolvePercentHeights(layout, subtree, subtree_id, child_idx);
        }
    }

    // --- Phase 5 (§9.4): Determine cross sizes per line ---
    var line_cross_sizes: [MAX_LINES]Unit = undefined;
    var total_cross: Unit = 0;
    for (0..num_lines) |line_idx| {
        const ls = line_starts[line_idx];
        const le = line_starts[line_idx +| 1];
        var max_cross: Unit = 0;
        for (ls..le) |ci| {
            const cm = childCrossMargins(subtree, children[ci], flex_is_column);
            max_cross = @max(max_cross, childCrossSize(subtree, children[ci], flex_is_column) +| cm[0] +| cm[1]);
        }
        line_cross_sizes[line_idx] = max_cross;
        total_cross +|= max_cross;
    }
    // §9.4: For a single-line flex-column container with a definite cross
    // (horizontal) size, the line cross size equals the container width so
    // centering computes offsets against the full container, not the widest
    // shrunken item. Without this, centering aligns items to each other's
    // bounding box — not to the container as the author expects.
    if (num_lines == 1 and flex_is_column and container_cross > 0) {
        // Pin to container cross-size whenever any item in the line wants
        // a non-stretch alignment (from align-items or per-item align-self).
        var any_non_stretch = align_items != .stretch;
        if (!any_non_stretch) {
            for (0..child_count) |ci| {
                const s = subtree.items(.align_self)[children[ci]];
                const cross_auto = autoMargins(subtree, children[ci], !flex_is_column);
                if (itemFlexAlign(s, align_items, false) != .stretch or cross_auto[0] or cross_auto[1]) {
                    any_non_stretch = true;
                    break;
                }
            }
        }
        if (any_non_stretch) {
            line_cross_sizes[0] = @max(line_cross_sizes[0], container_cross);
            total_cross = line_cross_sizes[0];
        }
    }

    // §9.4: Single-line container with definite cross size → line cross = container cross
    if (num_lines == 1 and container_cross > 0 and !flex_is_column) {
        line_cross_sizes[0] = @max(line_cross_sizes[0], container_cross);
        total_cross = line_cross_sizes[0];
    }
    if (num_lines > 1) total_cross += flex_gap * @as(Unit, @intCast(num_lines - 1));

    // --- Phase 6 (§9.5-9.6): Position items ---
    const reverse_cross = flex_wrap == .wrap_reverse;
    var cross_cursor: Unit = if (reverse_cross) total_cross else 0;
    // For a column flex container the block-size (height) is the MAIN-axis
    // extent — the tallest line's stacked items plus inter-item gaps — not the
    // cross extent. Track it per line and return it when flex_is_column; the
    // cross extent (cross_cursor) remains the height for a row flex.
    var max_main_extent: Unit = 0;

    for (0..num_lines) |line_idx| {
        const ls = line_starts[line_idx];
        const le = line_starts[line_idx +| 1];
        const line_child_count = le - ls;
        const line_cross = line_cross_sizes[line_idx];

        if (reverse_cross) {
            cross_cursor -|= line_cross;
        }

        // Compute line main extent for justify-content (outer sizes per §9.5)
        var line_total_main: Unit = 0;
        for (ls..le) |ci| {
            line_total_main +|= childMainSize(subtree, children[ci], flex_is_column) +| main_margin_sums[ci];
        }
        if (line_child_count > 1) line_total_main +|= flex_gap *| @as(Unit, @intCast(line_child_count - 1));
        max_main_extent = @max(max_main_extent, line_total_main);

        // §9.5 step 12 (§8.1): positive free space goes to the line's auto main-axis
        // margins in equal shares, before `justify-content` (which then has none
        // left); the auto margins stay zero when there is no free space.
        var auto_main_margins: Unit = 0;
        for (ls..le) |ci| {
            const auto = autoMargins(subtree, children[ci], flex_is_column);
            auto_main_margins += @intFromBool(auto[0]);
            auto_main_margins += @intFromBool(auto[1]);
        }
        if (auto_main_margins > 0 and container_main > line_total_main) {
            const share = @divFloor(container_main -| line_total_main, auto_main_margins);
            for (ls..le) |ci| {
                const auto = autoMargins(subtree, children[ci], flex_is_column);
                if (!auto[0] and !auto[1]) continue;
                const mm = childMainMargins(subtree, children[ci], flex_is_column);
                const start = if (auto[0]) share else mm[0];
                const end_margin = if (auto[1]) share else mm[1];
                if (flex_is_column) setVerticalMargins(subtree, children[ci], start, end_margin) else setHorizontalMargins(subtree, children[ci], start, end_margin);
                line_total_main +|= (start -| mm[0]) +| (end_margin -| mm[1]);
            }
        }

        // Main-axis alignment (§9.5)
        const free_space = @max(0, container_main -| line_total_main);
        // Negative free space (the items overflow a definite main size): `center`
        // and `flex-end` keep their alignment and overflow the start edge;
        // `space-between` falls back to `flex-start` (CSS Flexbox §8.2).
        const main_definite = !flex_is_column or container_height != null;
        const signed_free: Unit = if (main_definite) container_main -| line_total_main else 0;
        var main_cursor: Unit = switch (justify) {
            .flex_start => 0,
            .flex_end => signed_free,
            .center => @divFloor(signed_free, 2),
            .space_between => 0,
        };
        const sb_gap: Unit = if (justify == .space_between and line_child_count > 1)
            @divFloor(free_space, @as(Unit, @intCast(line_child_count - 1)))
        else
            0;
        const total_item_gap = flex_gap +| sb_gap;

        // Cross-axis alignment (§9.6). `align-self` on an item overrides the
        // container's `align-items` for that specific item — `.auto` defers
        // to the container. React.dev's hero <h1 class="self-center">
        // (Tailwind: `align-self: center`) is the canonical case: the parent
        // is flex-column with no explicit align-items, so the h1 wants to be
        // horizontally centered while siblings stretch.
        for (ls..le) |ci| {
            const child_idx = children[ci];
            const box_offsets = subtree.items(.box_offsets)[child_idx];
            const child_cross_sz = childCrossSize(subtree, child_idx, flex_is_column);
            var cm = childCrossMargins(subtree, child_idx, flex_is_column);
            // §9.6 step 13 (§8.1): an item with an auto cross-axis margin is aligned
            // by it — positive free cross space goes to its auto margins.
            const cross_auto = autoMargins(subtree, child_idx, !flex_is_column);
            const cross_auto_count: Unit = @as(Unit, @intFromBool(cross_auto[0])) + @intFromBool(cross_auto[1]);
            if (cross_auto_count > 0) {
                const free_cross = @max(0, line_cross -| child_cross_sz -| cm[0] -| cm[1]);
                const share = @divFloor(free_cross, cross_auto_count);
                if (cross_auto[0]) cm[0] = share;
                if (cross_auto[1]) cm[1] = share;
                if (flex_is_column) setHorizontalMargins(subtree, child_idx, cm[0], cm[1]) else setVerticalMargins(subtree, child_idx, cm[0], cm[1]);
            }
            const outer_cross_sz = child_cross_sz +| cm[0] +| cm[1];
            const mm = childMainMargins(subtree, child_idx, flex_is_column);
            const effective_align = itemFlexAlign(subtree.items(.align_self)[child_idx], align_items, reverse_cross);
            // §9.4 step 11: a stretched item with an auto cross size and
            // no auto cross margins takes the line's cross size minus its
            // margins. (Column items were stretched in Phase 1b.)
            if (!flex_is_column and effective_align == .stretch and cross_auto_count == 0 and block_types[child_idx] == .block and
                subtree.items(.intrinsic)[child_idx].height_auto)
            {
                const edges = box_offsets.border_size.h -| box_offsets.content_size.h;
                // §9.4 step 11 gives the stretched size, which `min-` / `max-height` still limit (§9.7 / CSS 2.1 §10.7).
                relayout.setContentHeight(subtree, child_idx, solve.clampSize(@max(0, line_cross - cm[0] - cm[1] - edges), subtree.items(.min_block_size)[child_idx], subtree.items(.max_block_size)[child_idx]));
                // §9.4 step 11: the stretched size is the item's definite cross size.
                relayout.resolvePercentHeights(layout, subtree, subtree_id, child_idx);
            }
            const cross_offset: Unit = cross_cursor +| if (cross_auto_count > 0) 0 else switch (effective_align) {
                .flex_start => 0,
                .flex_end => @max(0, line_cross -| outer_cross_sz),
                .center => @max(0, @divFloor(line_cross -| outer_cross_sz, 2)),
                .stretch => 0,
            };

            if (flex_is_column) {
                subtree.items(.offset)[child_idx] = .{
                    .x = cross_offset,
                    .y = main_cursor,
                };
                main_cursor +|= mm[0] +| box_offsets.border_size.h +| mm[1];
            } else {
                subtree.items(.offset)[child_idx] = .{
                    .x = main_cursor,
                    .y = cross_offset,
                };
                main_cursor +|= mm[0] +| box_offsets.border_size.w +| mm[1];
            }
            if (ci +| 1 < le) main_cursor +|= total_item_gap;
        }

        if (!reverse_cross) {
            cross_cursor +|= line_cross;
            if (line_idx + 1 < num_lines) cross_cursor += flex_gap;
        } else {
            if (line_idx + 1 < num_lines) cross_cursor -= flex_gap;
        }
    }

    // Row flex: container height = cross extent. Column flex: container height
    // = main extent (CSS Flexbox §9.9 — the content block-size of a column
    // container is the sum of its items' outer main sizes plus inter-item gaps).
    if (flex_is_column) return max_main_extent;
    return if (reverse_cross) total_cross else cross_cursor;
}

/// A flex container's cross-axis alignment for an `align-items` / `align-self` value
/// (Flexbox §8.3, Box Alignment 3 §6.2): `normal` behaves as `stretch`; `start` /
/// `end` are the cross-start / cross-end edge unless `wrap-reverse` swapped them;
/// baseline alignment is not built and aligns as `flex-start`.
pub fn flexAlign(value: zss.values.types.AlignItems, reverse_cross: bool) BlockInfo.FlexAlign {
    return switch (value) {
        .normal, .stretch => .stretch,
        .flex_start, .baseline => .flex_start,
        .flex_end => .flex_end,
        .start => if (reverse_cross) .flex_end else .flex_start,
        .end => if (reverse_cross) .flex_start else .flex_end,
        .center => .center,
    };
}

/// The alignment of a flex item: its `align-self`, `auto` being the container's
/// `align-items`.
fn itemFlexAlign(self: zss.values.types.AlignSelf, align_items: BlockInfo.FlexAlign, reverse_cross: bool) BlockInfo.FlexAlign {
    if (self == .auto) return align_items;
    return flexAlign(self.resolve(.normal), reverse_cross);
}

/// CSS Flexbox §9.2 step 3B: a row item with a preferred aspect ratio, a flex basis
/// of content and a definite cross size has the flex base size its cross size gives
/// through the ratio. The cross size is definite for a stretched item of a
/// single-line container with a definite cross size (§9.8 rule 1); an item with a
/// definite height had its width set from it by the size solver already
/// (`applyAspectRatio`). Column containers: not done (the item's width is its
/// stretched width, its height follows by the ratio).
fn ratioFlexBase(subtree: Subtree.View, child_idx: Subtree.Size, flex_is_column: bool, wrapping: bool, container_height: ?Unit, align_items: BlockInfo.FlexAlign) ?Unit {
    if (flex_is_column or wrapping) return null;
    const cross = container_height orelse return null;
    if (subtree.items(.type)[child_idx] != .block) return null;
    const flags = subtree.items(.intrinsic)[child_idx];
    if (flags.ratio.value == 0 or flags.width != .auto or !flags.height_auto) return null;
    const stretched = itemFlexAlign(subtree.items(.align_self)[child_idx], align_items, false) == .stretch;
    const cross_auto = autoMargins(subtree, child_idx, true);
    if (!stretched or cross_auto[0] or cross_auto[1]) return null;
    const bo = subtree.items(.box_offsets)[child_idx];
    const edges_w = bo.border_size.w -| bo.content_size.w;
    const edges_h = bo.border_size.h -| bo.content_size.h;
    const cm = childCrossMargins(subtree, child_idx, false);
    const content_h = @max(0, cross -| cm[0] -| cm[1] -| edges_h);
    const min_h = subtree.items(.min_block_size)[child_idx];
    const max_h = subtree.items(.max_block_size)[child_idx];
    return flags.ratio.inlineSize(solve.clampSize(content_h, min_h, max_h), edges_w, edges_h) +| edges_w;
}

/// CSS Flexbox §9.2 step 3: the main size of a flex item whose flex basis is
/// `auto` (its `width` when definite, else its max-content size). Column
/// items were already laid out at their cross size (Phase 1b), so their
/// main size is their laid-out height.
fn measureContentMainSize(layout: *zss.Layout, subtree: Subtree.View, subtree_id: Subtree.Id, child_idx: Subtree.Size, flex_is_column: bool) Unit {
    if (flex_is_column) return subtree.items(.box_offsets)[child_idx].border_size.h;
    const box_tree = layout.box_tree.ptr;
    return switch (subtree.items(.type)[child_idx]) {
        .block => intrinsic.blockBorderBoxSizes(layout, subtree, subtree_id, child_idx).max,
        .ifc_container => |ifc_id| intrinsic.ifcSizes(layout, box_tree.getIfc(ifc_id), subtree, subtree_id).max,
        .subtree_proxy => |id| intrinsic.blockBorderBoxSizes(layout, box_tree.getSubtree(id).view(), id, 0).max,
    };
}

/// The border-box min and max main size of a flex item (Flexbox §9.2 step 3E
/// and §4.5): its `min-` / `max-` property, and for a `min` that is `auto` on
/// a box that is no scroll container its content-based minimum size, the
/// smaller of the specified size suggestion and the content size suggestion,
/// itself limited by the max.
fn flexMainLimits(layout: *zss.Layout, subtree: Subtree.View, subtree_id: Subtree.Id, child_idx: Subtree.Size, flex_is_column: bool, container_width: Unit) struct { min: Unit, max: Unit } {
    const none = std.math.maxInt(Unit);
    const box_tree = layout.box_tree.ptr;
    const bo = subtree.items(.box_offsets)[child_idx];
    switch (subtree.items(.type)[child_idx]) {
        .block => {
            const flags = subtree.items(.intrinsic)[child_idx];
            const scroll = subtree.items(.overflow)[child_idx].scrollContainer();
            if (flex_is_column) {
                const edges = bo.border_size.h -| bo.content_size.h;
                const max_h = subtree.items(.max_block_size)[child_idx];
                const max = if (max_h == none) none else max_h +| edges;
                if (!flags.min_height_auto) return .{ .min = subtree.items(.min_block_size)[child_idx] +| edges, .max = max };
                if (scroll) return .{ .min = 0, .max = max };
                // The content size suggestion of an auto-height item is its
                // laid-out height; the content height of one with a definite
                // height is not known, so its minimum is the content's, zero.
                const replaced_box = if (subtree.items(.node)[child_idx]) |node| layout.inputs.env.getNodeProperty(.replaced, node) == .object else false;
                const content: Unit = if (flags.height_auto or replaced_box) bo.border_size.h else 0;
                return .{ .min = @min(content, max), .max = max };
            }
            const edges = bo.border_size.w -| bo.content_size.w;
            const max_w = subtree.items(.max_inline_size)[child_idx];
            const max = if (max_w == none) none else max_w +| edges;
            if (!flags.min_width_auto) return .{ .min = subtree.items(.min_inline_size)[child_idx] +| edges, .max = max };
            if (scroll) return .{ .min = 0, .max = max };
            var min = intrinsic.contentBorderBoxSizes(layout, subtree, subtree_id, child_idx).min;
            switch (flags.width) {
                .auto => {},
                .fixed => if (flags.specified_inline_size >= 0) {
                    min = @min(min, flags.specified_inline_size +| edges);
                },
                .percentage => min = @min(min, relayout.usedInlineSize(layout.inputs.env, subtree, child_idx, container_width).content_w +| edges),
            }
            return .{ .min = @min(min, max), .max = max };
        },
        .ifc_container => |ifc_id| {
            // An anonymous flex item cannot be shrunk below its longest word.
            if (flex_is_column) return .{ .min = bo.border_size.h, .max = none };
            return .{ .min = intrinsic.ifcSizes(layout, box_tree.getIfc(ifc_id), subtree, subtree_id).min, .max = none };
        },
        .subtree_proxy => return .{ .min = 0, .max = none },
    }
}

/// CSS Flexbox §9.7: Resolve Flexible Lengths.
/// Distributes free space via flex-grow or absorbs overflow via flex-shrink;
/// an item whose target violates its min or max main size is frozen at the
/// limit and the free space is distributed again among the others.
fn resolveFlexibleLengths(
    line_children: []const Subtree.Size,
    flex_base: []const Unit,
    hypothetical: []const Unit,
    min_main: []const Unit,
    max_main: []const Unit,
    used: []Unit,
    margin_sums: []const Unit,
    flex_grows: anytype,
    flex_shrinks: anytype,
    container_main: Unit,
    flex_gap: Unit,
) void {
    const n = line_children.len;
    if (n == 0) return;

    // Step 1: Determine grow vs shrink (using outer sizes per §9.7).
    var sum_hypothetical_outer: Unit = 0;
    for (0..n) |i| {
        sum_hypothetical_outer +|= hypothetical[i] +| margin_sums[i];
    }
    if (n > 1) sum_hypothetical_outer +|= flex_gap *| @as(Unit, @intCast(n - 1));
    const growing = sum_hypothetical_outer <= container_main;

    // Step 2: Initialize targets and frozen state.
    var targets: [MAX_CHILDREN]Unit = undefined;
    var frozen: [MAX_CHILDREN]bool = undefined;

    for (0..n) |i| {
        targets[i] = flex_base[i];
        const ci = line_children[i];

        if (growing) {
            frozen[i] = (flex_grows[ci] == 0.0) or (flex_base[i] > hypothetical[i]);
        } else {
            frozen[i] = (flex_shrinks[ci] == 0.0) or (flex_base[i] < hypothetical[i]);
        }

        if (frozen[i]) {
            targets[i] = hypothetical[i];
        }
    }

    // Step 3: Calculate initial free space (outer sizes include margins).
    var initial_free_space: Unit = container_main;
    if (n > 1) initial_free_space -|= flex_gap *| @as(Unit, @intCast(n - 1));
    for (0..n) |i| {
        if (frozen[i]) {
            initial_free_space -|= targets[i] +| margin_sums[i];
        } else {
            initial_free_space -|= flex_base[i] +| margin_sums[i];
        }
    }

    // Step 4: Loop; every round freezes at least one item, so n rounds end it.
    var rounds: usize = 0;
    while (rounds <= n) : (rounds += 1) {
        var all_frozen = true;
        for (0..n) |i| {
            if (!frozen[i]) { all_frozen = false; break; }
        }
        if (all_frozen) break;

        // Remaining free space (outer sizes include margins)
        var remaining: Unit = container_main;
        if (n > 1) remaining -|= flex_gap *| @as(Unit, @intCast(n - 1));
        var sum_factors: f32 = 0.0;
        for (0..n) |i| {
            if (frozen[i]) {
                remaining -|= targets[i] +| margin_sums[i];
            } else {
                remaining -|= flex_base[i] +| margin_sums[i];
                const ci = line_children[i];
                if (growing) {
                    sum_factors += flex_grows[ci];
                } else {
                    sum_factors += flex_shrinks[ci] * @as(f32, @floatFromInt(@max(1, flex_base[i])));
                }
            }
        }

        // §9.7 step 4b: sum of factors < 1 caps free space
        if (sum_factors > 0.0 and sum_factors < 1.0) {
            const scaled = @as(Unit, zss.math.unitsFromFloat(@round(@as(f32, @floatFromInt(initial_free_space)) * sum_factors)));
            if ((growing and scaled < remaining) or (!growing and scaled > remaining)) {
                remaining = scaled;
            }
        }

        // Distribute proportionally (a zero factor sum leaves the bases).
        for (0..n) |i| {
            if (frozen[i]) continue;
            const ci = line_children[i];
            if (sum_factors <= 0.0) {
                targets[i] = flex_base[i];
            } else if (growing) {
                const ratio = flex_grows[ci] / sum_factors;
                targets[i] = flex_base[i] +| @as(Unit, zss.math.unitsFromFloat(@round(@as(f32, @floatFromInt(remaining)) * ratio)));
            } else {
                const scaled_shrink = flex_shrinks[ci] * @as(f32, @floatFromInt(@max(1, flex_base[i])));
                const ratio = scaled_shrink / sum_factors;
                const abs_remaining = @as(f32, @floatFromInt(@max(0, 0 -| remaining)));
                targets[i] = flex_base[i] -| @as(Unit, zss.math.unitsFromFloat(@round(abs_remaining * ratio)));
            }
        }

        // §9.7 step 4e-4h: clamp each target by its limits and freeze the
        // items that violate them, in the direction of the total violation.
        var total_violation: Unit = 0;
        var clamped: [MAX_CHILDREN]Unit = undefined;
        for (0..n) |i| {
            if (frozen[i]) continue;
            clamped[i] = solve.clampSize(@max(0, targets[i]), min_main[i], max_main[i]);
            total_violation +|= clamped[i] -| targets[i];
        }
        for (0..n) |i| {
            if (frozen[i]) continue;
            const violation = clamped[i] -| targets[i];
            if (total_violation == 0 or (total_violation > 0 and violation > 0) or (total_violation < 0 and violation < 0)) {
                targets[i] = clamped[i];
                frozen[i] = true;
            }
        }
    }

    // Write results
    for (0..n) |i| {
        used[i] = @max(0, targets[i]);
    }
}

fn childMainSize(subtree: Subtree.View, child: Subtree.Size, flex_is_column: bool) Unit {
    const bo = subtree.items(.box_offsets)[child];
    return if (flex_is_column) bo.border_size.h else bo.border_size.w;
}

fn childCrossSize(subtree: Subtree.View, child: Subtree.Size, flex_is_column: bool) Unit {
    const bo = subtree.items(.box_offsets)[child];
    return if (flex_is_column) bo.border_size.w else bo.border_size.h;
}

fn childMainMargins(subtree: Subtree.View, child: Subtree.Size, flex_is_column: bool) [2]Unit {
    const m = subtree.items(.margins)[child];
    return if (flex_is_column) .{ m.top, m.bottom } else .{ m.left, m.right };
}

/// Which of an item's two margins on an axis are `auto` (start, end): the
/// vertical ones when `vertical`.
fn autoMargins(subtree: Subtree.View, child: Subtree.Size, vertical: bool) [2]bool {
    if (subtree.items(.type)[child] != .block) return .{ false, false };
    const flags = subtree.items(.intrinsic)[child];
    return if (vertical) .{ flags.margin_top_auto, flags.margin_bottom_auto } else .{ flags.margin_start_auto, flags.margin_end_auto };
}

/// Set a flex item's used horizontal margins (its border box starts after the
/// left one).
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

fn childCrossMargins(subtree: Subtree.View, child: Subtree.Size, flex_is_column: bool) [2]Unit {
    const m = subtree.items(.margins)[child];
    return if (flex_is_column) .{ m.left, m.right } else .{ m.top, m.bottom };
}

const MAX_CHILDREN = 128;
const MAX_LINES = 32;