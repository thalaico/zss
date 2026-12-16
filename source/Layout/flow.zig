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
const SizeMode = BoxGen.SizeMode;
const BlockInfo = BoxGen.BlockInfo;

const solve = @import("./solve.zig");
const replaced = @import("./replaced.zig");
const @"inline" = @import("./inline.zig");
const form_controls = @import("./form_controls.zig");
const relayout = @import("./relayout.zig");
const intrinsic = @import("./intrinsic.zig");
const fieldset = @import("./fieldset.zig");
const multicol = @import("./multicol.zig");

const groups = zss.values.groups;
const types = zss.values.types;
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
    _ = try blockElementIn(box_gen, node, inner_block, position, .flow);
}

/// A float met in inline content (CSS 2.1 §9.5.1): generated as `blockElement`
/// generates one in block flow, as a child of the IFC's container; the caller
/// marks its place in the line (`Special.Kind.Float`) and lays its content out
/// in a flow mode of its own. Returns the index of its block.
pub fn floatInInline(box_gen: *BoxGen, node: NodeId, inner_block: BoxStyle.InnerBlock, position: BoxStyle.Position) !Subtree.Size {
    return blockElementIn(box_gen, node, inner_block, position, .@"inline");
}

fn blockElementIn(box_gen: *BoxGen, node: NodeId, inner_block: BoxStyle.InnerBlock, position: BoxStyle.Position, comptime mode: enum { flow, @"inline" }) !Subtree.Size {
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
                parent_info.is_flex_container and !parent_info.flex.isColumn()
            else
                false;
            const parent_is_flex_or_grid = if (box_gen.stacks.block_info.top) |parent_info|
                parent_info.is_flex_container or parent_info.is_grid_container
            else
                false;
            const parent_is_webkit_box = if (box_gen.stacks.block_info.top) |parent_info|
                parent_info.is_flex_container and parent_info.flex.webkit_box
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
            const stretch_margins: StretchMargins = if (position == .absolute or position == .fixed or parent_is_flex_or_grid or box_style_specified.float != .none)
                .{}
            else
                inFlowStretchMargins(box_gen);
            // CSS 2.1 §10.3.3: the containing block's direction (an in-flow block's is its
            // parent's).
            const cb_rtl = if (box_gen.stacks.block_info.top) |parent| parent.direction == .rtl else false;
            var sizes = solveAllSizesIn(computer, position, layout_width, containing_height, parent_is_flex_or_grid, stretch_margins, cb_rtl);
            form_controls.applyIntrinsicSizes(box_gen.getLayout(), node, &sizes);
            // A fieldset's rendered legend (HTML §15.3.12, `fieldset.zig`): out of the
            // fieldset's flow, fit-content wide when its width is `auto`.
            const rendered_legend = if (box_gen.stacks.block_info.top) |parent| parent.fieldset == .awaiting_legend and
                fieldset.isRenderedLegend(box_gen.getLayout().inputs.env, parent.node, node, .{ .outer = .{ .block = inner_block }, .position = position }, box_style_specified.float)
            else
                false;
            if (rendered_legend) {
                box_gen.stacks.block_info.top.?.fieldset = .has_legend;
                sizes.intrinsic.legend = true;
                if (sizes.intrinsic.width == .auto) sizes.intrinsic.width = .fit_content;
            }
            // An outside list marker (`zss.counters`, `markers.zig`): out of the
            // item's flow, placed by it.
            const outside_marker = box_gen.getLayout().inputs.env.marker(node) != null;
            if (outside_marker) sizes.intrinsic.marker = true;
            sizes.intrinsic.line_clamp = solve.lineClampOf(box_style_specified);
            {
                // (Kept on the box: the `multicol` group is committed after box generation.)
                const breaks = computer.getSpecifiedValue(.box_gen, .multicol);
                sizes.intrinsic.break_before_column = breaks.break_before == .column;
                sizes.intrinsic.break_after_column = breaks.break_after == .column;
            }
            if (!parent_is_flex_or_grid and position != .absolute) {
                if (box_gen.stacks.block_info.top) |parent| alignToParentTextAlign(&sizes, containing_block_size.width, parent.text_align);
            }
            commitZIndex(computer);
            const font_specified = computer.computedFont(.box_gen);
            computer.setComputedValue(.box_gen, .font, font_specified);
            sizes.intrinsic.scroll_origin_right = font_specified.direction == .rtl;
            sizes.intrinsic.direction_differs = (font_specified.direction == .rtl) != sizes.intrinsic.cb_rtl;

            computer.setComputedValue(.box_gen, .color, computer.getSpecifiedValue(.box_gen, .color));
            computer.setComputedValue(.box_gen, .border_colors, computer.getSpecifiedValue(.box_gen, .border_colors));
            computer.setComputedValue(.box_gen, .border_radii, computer.computedBorderRadii(.box_gen));
            computer.setComputedValue(.box_gen, .background_color, computer.getSpecifiedValue(.box_gen, .background_color));
            computer.setComputedValue(.box_gen, .background_clip, computer.getSpecifiedValue(.box_gen, .background_clip));
            computer.setComputedValue(.box_gen, .background, computer.getSpecifiedValue(.box_gen, .background));
            computer.setComputedValue(.box_gen, .opacity, computer.getSpecifiedValue(.box_gen, .opacity));
            computer.commitNode(.box_gen);

            const index: Subtree.Size = switch (mode) {
                .flow => blk: {
                    try pushBlock(box_gen, node, sizes, position);
                    break :blk 0;
                },
                .@"inline" => try pushInlineFloat(box_gen, node, sizes, position),
            };
            if (outside_marker or rendered_legend) box_gen.stacks.block_info.top.?.out_of_flow = true;
            if (rendered_legend) box_gen.stacks.block_info.top.?.is_bfc = true;
            box_gen.stacks.block_info.top.?.text_align = font_specified.text_align;
            box_gen.stacks.block_info.top.?.direction = font_specified.direction;
            setupContainer(box_gen, inner_block, box_style_specified);
            // Store per-block flex item properties and float/clear/BFC state
            {
                const info = &box_gen.stacks.block_info.top.?;
                if (parent_is_webkit_box) {
                    // An item of a legacy box (`webkitBox`).
                    const factor = @max(0, box_style_specified.box_flex);
                    info.flex_grow = factor;
                    info.flex_shrink = factor;
                    info.align_self = .auto;
                } else {
                    info.flex_grow = box_style_specified.flex_grow;
                    info.flex_shrink = box_style_specified.flex_shrink;
                    info.align_self = box_style_specified.align_self;
                }
                info.justify_self = box_style_specified.justify_self;
                // Chromium over HTML §15.3.12 (measured, s129): a rendered legend whose
                // `justify-self` is `auto` takes its own physical `text-align` (left /
                // center / right; not start / end or the -webkit- ones) as one (Blink
                // StyleAdjuster). WPT legend-align.html expects `text-align` to be
                // ignored; Chromium fails that subtest, and so does zss.
                if (rendered_legend and info.justify_self == .auto) info.justify_self = switch (font_specified.text_align) {
                    .left => .left,
                    .center => .center,
                    .right => .right,
                    else => .auto,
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
                if (establishesIndependentContext(computer, sizes.intrinsic)) info.is_bfc = true;
            }
            return index;
        },
    }
}

/// Record the flex or grid container facts of the block just pushed
/// (block_info.top) from its specified box style: block-level containers
/// here, inline-level ones from `inline.inlineElement`.
pub fn setupContainer(box_gen: *BoxGen, inner_block: BoxStyle.InnerBlock, box_style_specified: anytype) void {
    const computer = &box_gen.getLayout().computer;
    // A fieldset establishes a new block formatting context and may have a rendered
    // legend (HTML §15.3.12; not done for a flex or grid fieldset, `fieldset.zig`).
    if (inner_block == .flow) {
        const info = &box_gen.stacks.block_info.top.?;
        if (fieldset.isFieldset(computer.env, info.node)) {
            info.fieldset = .awaiting_legend;
            info.is_bfc = true;
        }
        // A multicol container establishes an independent formatting context (CSS
        // Multi-column 1 §2); its content is generated at the column width (§3.4).
        // (The element's `multicol` values are committed after its box is generated.)
        const basis = computer.fontBasis(.box_gen);
        const m = zss.Layout.StyleComputer.computeMulticol(computer.env, computer.getSpecifiedValue(.box_gen, .multicol), basis);
        if (multicol.isContainer(m)) {
            const cb = &box_gen.stacks.containing_block_size.top.?;
            const cols = multicol.columns(computer.env, m, box_style_specified.column_gap, basis, cb.width);
            cb.width = cols.width;
            info.multicol = cols;
            info.is_bfc = true;
            info.sizes.intrinsic.multicol = true;
        }
    }
    if (inner_block == .flex) {
        const info = &box_gen.stacks.block_info.top.?;
        info.is_flex_container = true;
        const basis = computer.fontBasis(.box_gen);
        info.flex = .{
            .direction = box_style_specified.flex_direction,
            .wrap = box_style_specified.flex_wrap,
            .rtl = info.direction == .rtl,
            .justify_content = box_style_specified.justify_content,
            .align_items = box_style_specified.align_items,
            .align_content = box_style_specified.align_content,
            .align_content_overflow = box_style_specified.align_content_overflow,
            .row_gap = box_style_specified.row_gap,
            .column_gap = box_style_specified.column_gap,
            .font_size_px = basis.font_size,
            .root_font_size_px = basis.root_font_size,
            .metrics = basis.metrics,
            .env = computer.env,
        };
        // The scroll origin of a flex container is its main-start / cross-start corner
        // (`-reverse` flips the main axis, `wrap-reverse` the cross axis).
        switch (box_style_specified.display) {
            .webkit_box, .webkit_inline_box => {},
            else => {
                const flags = &info.sizes.intrinsic;
                const row = box_style_specified.flex_direction == .row or box_style_specified.flex_direction == .row_reverse;
                const reverse = box_style_specified.flex_direction == .row_reverse or box_style_specified.flex_direction == .column_reverse;
                const wrap_reverse = box_style_specified.flex_wrap == .wrap_reverse;
                if (reverse) {
                    if (row) flags.scroll_origin_right = !flags.scroll_origin_right else flags.scroll_origin_bottom = !flags.scroll_origin_bottom;
                }
                if (wrap_reverse) {
                    if (row) flags.scroll_origin_bottom = !flags.scroll_origin_bottom else flags.scroll_origin_right = !flags.scroll_origin_right;
                }
            },
        }
        switch (box_style_specified.display) {
            .webkit_box, .webkit_inline_box => webkitBox(&info.flex, box_style_specified),
            else => {},
        }
    }
    if (inner_block == .grid) {
        const info = &box_gen.stacks.block_info.top.?;
        info.is_grid_container = true;
        const template = computer.getSpecifiedValue(.box_gen, .grid_template);
        const basis = computer.fontBasis(.box_gen);
        info.grid = .{
            .rtl = info.direction == .rtl,
            .column_gap = box_style_specified.column_gap,
            .row_gap = box_style_specified.row_gap,
            .columns = template.columns,
            .rows = template.rows,
            .areas = template.areas,
            .auto_flow = template.auto_flow,
            .auto_columns = template.auto_columns,
            .auto_rows = template.auto_rows,
            .justify_content = box_style_specified.justify_content,
            .align_content = box_style_specified.align_content,
            .align_content_overflow = box_style_specified.align_content_overflow,
            .font_size_px = basis.font_size,
            .root_font_size_px = basis.root_font_size,
            .metrics = basis.metrics,
            .align_items = box_style_specified.align_items,
            .justify_items = box_style_specified.justify_items,
        };
        const c = containmentOf(computer);
        info.grid.contain = c.size;
        info.grid.explicit_height = explicitSizes(computer, c)[1];
    }
}

/// The legacy box (`display: -webkit-box`, Compat §3.4; no line clamp), as Chromium 145
/// lays it out (measured, `tests/playwright/webkit-box-probe.cjs`): the flex layout of a
/// single line whose direction is `-webkit-box-orient` (horizontal: `row`, vertical:
/// `column`) reversed by `-webkit-box-direction`, packed by `-webkit-box-pack`
/// (`start` / `end` / `center` / `justify`: `flex-start` / `flex-end` / `center` /
/// `space-between` of that direction) and aligned by `-webkit-box-align`; `flex-direction`,
/// `flex-wrap`, `justify-content` and `align-items` are ignored, the gaps are kept. Its
/// items (`flex.zig`): `-webkit-box-flex` is both their grow and shrink factor (a negative
/// one neither), `-webkit-box-ordinal-group` their order; `flex-grow`, `flex-shrink`,
/// `order` and `align-self` are ignored, `flex-basis` is kept; an automatic minimum size
/// is zero, and a row item's `content` flex base size is its fit-content width in the
/// container.
fn webkitBox(info: *BoxGen.FlexContainerInfo, style: anytype) void {
    const reverse = style.box_direction == .reverse;
    info.webkit_box = true;
    info.direction = if (style.box_orient.isVertical())
        (if (reverse) .column_reverse else .column)
    else if (reverse) .row_reverse else .row;
    info.wrap = .nowrap;
    info.justify_content = switch (style.box_pack) {
        .start => .flex_start,
        .end => .flex_end,
        .center => .center,
        .justify => .space_between,
    };
    info.align_items = switch (style.box_align) {
        .stretch => .stretch,
        .start => .flex_start,
        .end => .flex_end,
        .center => .center,
        .baseline => .baseline,
    };
    info.align_content = .normal;
    info.align_content_overflow = .none;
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

fn pushBlock(
    box_gen: *BoxGen,
    node: NodeId,
    sizes: BlockUsedSizes,
    position: BoxStyle.Position,
) !void {
    // The operations here must have corresponding reverse operations in `popBlock`.
    box_gen.bfc_stack.top.? += 1;
    const box_style = BoxStyle{ .outer = .{ .block = .flow }, .position = position };
    const cb = box_gen.containingBlockSize();
    const ref = try box_gen.pushFlowBlock(box_style, sizes, .normal, node);
    box_gen.getLayout().box_tree.ptr.getSubtree(ref.subtree).blocks.items(.containing_block)[ref.index] = .{ cb.width, cb.height orelse -1 };
    try box_gen.getLayout().box_tree.setGeneratedBox(node, .{ .block_ref = ref });
    try box_gen.getLayout().pushNode();
}

/// `pushBlock` for a float in inline content: the flow it is in is not this
/// block's (its content gets a flow mode of its own, `inline.floatElement`).
fn pushInlineFloat(box_gen: *BoxGen, node: NodeId, sizes: BlockUsedSizes, position: BoxStyle.Position) !Subtree.Size {
    const box_style = BoxStyle{ .outer = .{ .block = .flow }, .position = position };
    const cb = box_gen.containingBlockSize();
    const ref = try box_gen.pushFlowBlock(box_style, sizes, .normal, node);
    box_gen.getLayout().box_tree.ptr.getSubtree(ref.subtree).blocks.items(.containing_block)[ref.index] = .{ cb.width, cb.height orelse -1 };
    try box_gen.getLayout().box_tree.setGeneratedBox(node, .{ .block_ref = ref });
    try box_gen.getLayout().pushNode();
    box_gen.stacks.block_info.top.?.inline_float = true;
    return ref.index;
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
pub fn resolveBlockEm(sizes: BlockComputedSizes, basis: zss.values.types.FontBasis) BlockComputedSizes {
    return .{
        .content_width = .{
            .width = sizes.content_width.width.resolveEm(basis),
            .min_width = sizes.content_width.min_width.resolveEm(basis),
            .max_width = sizes.content_width.max_width.resolveEm(basis),
            .box_sizing = sizes.content_width.box_sizing,
            .aspect_ratio = sizes.content_width.aspect_ratio,
        },
        .horizontal_edges = .{
            .margin_left = sizes.horizontal_edges.margin_left.resolveEm(basis),
            .margin_right = sizes.horizontal_edges.margin_right.resolveEm(basis),
            .padding_left = sizes.horizontal_edges.padding_left.resolveEm(basis),
            .padding_right = sizes.horizontal_edges.padding_right.resolveEm(basis),
            .border_left = sizes.horizontal_edges.border_left.resolveEm(basis),
            .border_right = sizes.horizontal_edges.border_right.resolveEm(basis),
        },
        .content_height = .{
            .height = sizes.content_height.height.resolveEm(basis),
            .min_height = sizes.content_height.min_height.resolveEm(basis),
            .max_height = sizes.content_height.max_height.resolveEm(basis),
        },
        .vertical_edges = .{
            .margin_top = sizes.vertical_edges.margin_top.resolveEm(basis),
            .margin_bottom = sizes.vertical_edges.margin_bottom.resolveEm(basis),
            .padding_top = sizes.vertical_edges.padding_top.resolveEm(basis),
            .padding_bottom = sizes.vertical_edges.padding_bottom.resolveEm(basis),
            .border_top = sizes.vertical_edges.border_top.resolveEm(basis),
            .border_bottom = sizes.vertical_edges.border_bottom.resolveEm(basis),
        },
        .insets = .{
            .top = sizes.insets.top.resolveEm(basis),
            .right = sizes.insets.right.resolveEm(basis),
            .bottom = sizes.insets.bottom.resolveEm(basis),
            .left = sizes.insets.left.resolveEm(basis),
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
            .px, .em, .rem => .fixed,
            .min_content => .min_content,
            .max_content => .max_content,
            .fit_content => .fit_content,
            .stretch => .stretch,
        },
        .min_width_keyword = specified.content_width.min_width.keyword(),
        .max_width_keyword = specified.content_width.max_width.keyword(),
        .min_width_percentage = switch (specified.content_width.min_width) {
            .percentage => |p| p,
            else => null,
        },
        .max_width_percentage = switch (specified.content_width.max_width) {
            .percentage => |p| p,
            else => null,
        },
        .height_keyword = specified.content_height.height.keyword(),
        .min_height_keyword = specified.content_height.min_height.keyword(),
        .max_height_keyword = specified.content_height.max_height.keyword(),
        .margin_start_auto = specified.horizontal_edges.margin_left == .auto,
        .margin_end_auto = specified.horizontal_edges.margin_right == .auto,
        .margin_top_auto = specified.vertical_edges.margin_top == .auto,
        .margin_bottom_auto = specified.vertical_edges.margin_bottom == .auto,
        // A content keyword is the automatic size on the block axis (CSS Sizing 3
        // §3.2); `stretch` is `auto` until a definite containing block height
        // gives it a length (`solveStretchBlockSize`).
        .height_auto = specified.content_height.height == .auto or specified.content_height.height.keyword() != .none,
        .height_percentage = switch (specified.content_height.height) {
            .percentage => |v| v,
            else => null,
        },
        .height_calc_percentage = switch (specified.content_height.height) {
            .calc => |c| solve.calcHasPercentage(env, c),
            else => false,
        },
        .relative_height_limits = switch (specified.content_height.min_height) {
            .percentage => true,
            .calc => |c| solve.calcHasPercentage(env, c),
            else => false,
        } or switch (specified.content_height.max_height) {
            .percentage => true,
            .calc => |c| solve.calcHasPercentage(env, c),
            else => false,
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
        .layout = ratio_value,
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
    ratio.content_min = min_h_auto and !zss.values.types.OverflowAxes.of(computer.getSpecifiedValue(.box_gen, .box_style)).scrollContainer();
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
    if (sizes.intrinsic.ratio.none() or sizes.get(.block_size) != null) return;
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

/// Whether a padding or margin of the box depends on its containing block's width
/// (a percentage, or a math function, which may hold one).
fn hasPercentEdges(specified: BlockComputedSizes) bool {
    const h = specified.horizontal_edges;
    const v = specified.vertical_edges;
    inline for (.{ h.padding_left, h.padding_right, v.padding_top, v.padding_bottom }) |p| {
        if (p == .percentage or p == .calc) return true;
    }
    inline for (.{ h.margin_left, h.margin_right, v.margin_top, v.margin_bottom }) |m| {
        if (m == .percentage or m == .calc) return true;
    }
    return false;
}

/// The block margins that count as zero in a stretch fit (CSS Sizing 3 §4.2).
pub const StretchMargins = struct { start: bool = false, end: bool = false };

/// CSS Sizing 3 §4.2, an in-flow block-level box (not a float, not absolutely
/// positioned, not a flex or grid item) about to be generated in the block on top of
/// box generation's stack: where that containing block has no border or padding at a
/// block edge and is no independent formatting context, the box's margin at that edge
/// counts as zero in the stretch fit of its block size (it would collapse with the
/// parent's). Kept on the box (`IntrinsicFlags.stretch_margins`): a box taken over
/// from the layout before (`reuse.tryReuse`) was sized with the margins of then.
pub fn inFlowStretchMargins(box_gen: *const BoxGen) StretchMargins {
    const stack = &box_gen.stacks.block_info;
    const parent = stack.top orelse return .{};
    const grandparent: ?*const BoxGen.BlockInfo = if (stack.rest.items.len > 0) &stack.rest.items[stack.rest.items.len - 1] else null;
    // (The root element and a flex or grid item are formatting context roots.)
    const independent = parent.is_bfc or parent.out_of_flow or parent.float_side != .none or
        parent.is_flex_container or parent.is_grid_container or parent.table_role != .none or parent.inline_level or
        stack.rest.items.len <= 1 or (if (grandparent) |g| g.is_flex_container or g.is_grid_container else true);
    if (independent) return .{};
    return .{
        .start = parent.sizes.border_block_start == 0 and parent.sizes.padding_block_start == 0,
        .end = parent.sizes.border_block_end == 0 and parent.sizes.padding_block_end == 0,
    };
}

pub fn solveAllSizes(
    computer: *StyleComputer,
    position: BoxTree.BoxStyle.Position,
    containing_block_width: ContainingBlockWidth,
    containing_block_height: ?Unit,
    parent_is_flex_or_grid: bool,
) BlockUsedSizes {
    return solveAllSizesIn(computer, position, containing_block_width, containing_block_height, parent_is_flex_or_grid, .{}, false);
}

pub fn solveAllSizesIn(
    computer: *StyleComputer,
    position: BoxTree.BoxStyle.Position,
    containing_block_width: ContainingBlockWidth,
    containing_block_height: ?Unit,
    parent_is_flex_or_grid: bool,
    stretch_margins: StretchMargins,
    /// The containing block's `direction` is `rtl` (`IntrinsicFlags.cb_rtl`).
    cb_rtl: bool,
) BlockUsedSizes {
    const border_styles = computer.getSpecifiedValue(.box_gen, .border_styles);
    // Font-relative lengths against the element's font (CSS Values 4 §6.1).
    var specified_sizes = resolveBlockEm(BlockComputedSizes{
        .content_width = computer.getSpecifiedValue(.box_gen, .content_width),
        .horizontal_edges = computer.getSpecifiedValue(.box_gen, .horizontal_edges),
        .content_height = computer.getSpecifiedValue(.box_gen, .content_height),
        .vertical_edges = computer.getSpecifiedValue(.box_gen, .vertical_edges),
        .insets = computer.getSpecifiedValue(.box_gen, .insets),
    }, computer.fontBasis(.box_gen));
    // HTML §15.5.2 (button layout) and the other form controls' rendering: an `auto`
    // inline size is the fit-content inline size, whatever the `display` (Blink
    // `AutoWidthShouldFitContent`: input, select, textarea, button). A flex or grid
    // item is sized by its container, an absolutely positioned box by its insets
    // (stretched, measured).
    if (specified_sizes.content_width.width == .auto and !parent_is_flex_or_grid and position != .absolute and position != .fixed and
        autoWidthFitsContent(computer.env, computer.current.node))
        specified_sizes.content_width.width = .fit_content;
    const percentage_base_unit = switch (containing_block_width) {
        .normal => |value| value,
        .stf => 0,
    };

    var computed_sizes: BlockComputedSizes = undefined;
    var sizes: BlockUsedSizes = undefined;
    sizes.was_auto_inline_size = false;
    sizes.scrollbar_gutters = .{ 0, 0 };
    sizes.intrinsic = intrinsicFlags(computer.env, specified_sizes);
    sizes.intrinsic.percent_edges = hasPercentEdges(specified_sizes);
    sizes.intrinsic.cb_rtl = cb_rtl;
    sizes.intrinsic.stretch_margins = .{ stretch_margins.start, stretch_margins.end };
    setContainment(computer, &sizes.intrinsic);
    setContentAlignment(computer, &sizes.intrinsic);
    sizes.percent_width = percentWidth(computer.env, specified_sizes);
    sizes.specified_margins = specifiedMargins(computer.env, specified_sizes);
    const env = computer.env;
    solveWidthAndHorizontalMargins(env, specified_sizes, containing_block_width, &computed_sizes, &sizes);
    solveHorizontalBorderPadding(env, specified_sizes.horizontal_edges, percentage_base_unit, border_styles, &computed_sizes.horizontal_edges, &sizes);
    addScrollbarGutters(computer, specified_sizes.content_width.box_sizing, &sizes);
    solveHeight(env, specified_sizes.content_height, containing_block_height, &computed_sizes.content_height, &sizes);
    solveVerticalEdges(env, specified_sizes.vertical_edges, percentage_base_unit, border_styles, &computed_sizes.vertical_edges, &sizes);
    // box-sizing: border-box — specified width/height includes padding and border.
    // Subtract them to get content-box dimensions that the layout engine uses internally.
    if (specified_sizes.content_width.box_sizing == .border_box) {
        // The sizes were clamped as border-box sizes when set; from here on the
        // limits are the content box's.
        borderBoxMinMax(&sizes);
        if (sizes.get(.inline_size)) |w| {
            sizes.border_box_sizes.inline_size = w;
            const h_adjustment = sizes.border_inline_start +| sizes.border_inline_end +|
                sizes.padding_inline_start +| sizes.padding_inline_end;
            sizes.setValue(.inline_size, @max(0, w -| h_adjustment));
        }
        if (sizes.get(.block_size)) |h| {
            sizes.border_box_sizes.block_size = h;
            const v_adjustment = sizes.border_block_start +| sizes.border_block_end +|
                sizes.padding_block_start +| sizes.padding_block_end;
            sizes.setValue(.block_size, @max(0, h -| v_adjustment));
        }
    }
    // CSS Sizing 3 §4.2: `stretch` in an axis where percentages resolve is the
    // length that makes the margin box fill the containing block.
    // The specified width before its limits (they can depend on the containing
    // block or on the content, and then limit it anew at every sizing).
    const specified_width: ?Unit = blk: {
        const w: Unit = switch (computed_sizes.content_width.width) {
            .px => |value| solve.positiveLength(.px, value),
            .percentage => |value| switch (containing_block_width) {
                .normal => |cbw| solve.positivePercentage(value, cbw),
                .stf => break :blk null,
            },
            .calc => |value| solve.positiveCalc(env, value, cbwBase(containing_block_width)) orelse break :blk null,
            else => break :blk null,
        };
        break :blk if (specified_sizes.content_width.box_sizing == .border_box)
            @max(0, w -| (sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end))
        else
            w;
    };
    solveStretchSizes(&sizes, switch (containing_block_width) {
        .normal => |cbw| cbw,
        .stf => null,
    }, containing_block_height, stretch_margins);
    // A replaced element's auto sizes come from its natural size (CSS 2.1
    // §10.3.2, §10.6.2), before auto margins are resolved (§10.3.4).
    sizes.intrinsic.replaced = computer.env.getNodeProperty(.replaced, computer.current.node) != .no;
    replaced.applyNaturalSize(computer.env, computer.current.node, &sizes, sizes.isAuto(.inline_size), switch (containing_block_width) {
        .normal => |cbw| stretchWidth(sizes, cbw),
        .stf => null,
    }, specified_sizes.content_width.aspect_ratio, specified_sizes.content_width.box_sizing);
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
        // (Set already when `stretch` limits apply: `solveStretchSizes`.)
        if (sizes.intrinsic.specified_block_size < 0) sizes.intrinsic.specified_block_size = sizes.block_size_untagged;
    } else settleRatioBlockSize(&sizes);
    // The specified size suggestion (Flexbox §4.5): a definite width only — a
    // content keyword is not one (CSS Sizing 3 §2), and its box has the width
    // `auto` gave it here.
    const definite_width = switch (sizes.intrinsic.width) {
        .fixed, .percentage, .stretch => true,
        .auto, .min_content, .max_content, .fit_content => false,
    };
    if (definite_width and sizes.get(.inline_size) != null) sizes.intrinsic.specified_inline_size = specified_width orelse sizes.inline_size_untagged;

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
        // A keyword (CSS Sizing 3 §3.2) is a length once the content is there:
        // `sizing.updateInlineLimits`, when the box is finished. `stretch` gets
        // its length from the containing block in `solveAllSizes`.
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_width.min_width = tag;
            sizes.min_inline_size = 0;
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
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_width.max_width = tag;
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
        // The box is generated with the width `auto` gives it and takes the
        // keyword's when its content is there (`sizing.settleInline`).
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_width.width = tag;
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

/// CSS Overflow 3 §5.1–§5.2: a scroll container's scrollbar gutters lie between its
/// border and its padding area — taken from the content area (and added to its
/// contents' size when it is sized intrinsically), painted as padding: they are used
/// padding here (the computed padding stays as specified). The root element's used
/// value is `auto`: its gutters are the viewport's (`initial.blockElement`).
///
/// A specified `width` (and `min-width`, `max-width`) holds the gutters as it holds a
/// scrollbar (Chromium: a content-box size plus border and padding is the border box,
/// the content box is that less the scrollbar too): with `box-sizing: content-box` they
/// come out of it here, with `border-box` with the rest of the padding (`solveAllSizesIn`).
/// An `auto` width that fills its containing block leaves them out of the content box as
/// padding; one sized by its content (intrinsic sizes) adds them, as padding.
/// The scrollbar gutters of a laid-out block box, inline-start and inline-end
/// (`addScrollbarGutters`; their used widths, `BlockUsedSizes.scrollbar_gutters`, are
/// not kept in the box tree), by its used `overflow`. Clamped to its border box less
/// its borders, as a narrow box clamps them.
pub fn boxScrollbarGutters(layout: *zss.Layout, view: Subtree.View, index: Subtree.Size) [2]Unit {
    if (view.items(.type)[index] != .block) return .{ 0, 0 };
    const node = view.items(.node)[index] orelse return .{ 0, 0 };
    const bs = layout.computer.committedValue(.box_gen, .box_style, node) orelse return .{ 0, 0 };
    if (!bs.scrollbar_gutter.stable) return .{ 0, 0 };
    const g = types.scrollbarGutters(view.items(.overflow)[index].y, bs.scrollbar_gutter, bs.scrollbar_width);
    const bo = view.items(.box_offsets)[index];
    const borders = view.items(.borders)[index];
    const inner = bo.border_size.w -| borders.left -| borders.right;
    const end = @min(solve.positiveLength(.px, g[1]), inner);
    return .{ @min(solve.positiveLength(.px, g[0]), inner -| end), end };
}

pub fn addScrollbarGutters(computer: *StyleComputer, box_sizing: anytype, sizes: *BlockUsedSizes) void {
    sizes.scrollbar_gutters = .{ 0, 0 };
    const bs = computer.getSpecifiedValue(.box_gen, .box_style);
    if (!bs.scrollbar_gutter.stable) return;
    // The element whose `overflow` the viewport takes (the root, or the body) has a
    // used `overflow` of visible: no scroll container, no gutters.
    const layout: *zss.Layout = @fieldParentPtr("computer", computer);
    if (BoxGen.propagatesOverflowToViewport(layout, computer.current.node)) return;
    const overflow = types.OverflowAxes.compute(bs.overflow_x, bs.overflow_y);
    const g = types.scrollbarGutters(overflow.y, bs.scrollbar_gutter, bs.scrollbar_width);
    var start = solve.positiveLength(.px, g[0]);
    var end = solve.positiveLength(.px, g[1]);
    // Narrower than its gutters, a box keeps no content box and gutters only as
    // wide as its specified width (Chromium, measured: as a scrollbar).
    if (box_sizing == .content_box) if (sizes.get(.inline_size)) |w| {
        end = @min(end, w);
        start = @min(start, w -| end);
    };
    sizes.padding_inline_start +|= start;
    sizes.padding_inline_end +|= end;
    sizes.scrollbar_gutters = .{ start, end };
    if (box_sizing == .content_box) {
        const both = start +| end;
        sizes.min_inline_size = @max(0, sizes.min_inline_size -| both);
        if (sizes.max_inline_size != std.math.maxInt(Unit)) sizes.max_inline_size = @max(0, sizes.max_inline_size -| both);
        if (sizes.get(.inline_size)) |w| sizes.setValue(.inline_size, @max(0, w -| both));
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
        switch (solve.borderWidthCalcPx(env, specified.border_left)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.border_left = .{ .px = width };
                sizes.border_inline_start = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.border_left = .{ .px = width };
                sizes.border_inline_start = solve.positiveLength(.px, width);
            },
        }
    }
    {
        const multiplier = solve.borderWidthMultiplier(border_styles.right);
        switch (solve.borderWidthCalcPx(env, specified.border_right)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.border_right = .{ .px = width };
                sizes.border_inline_end = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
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
        // A content keyword is the content's height, set where the content is
        // laid out (`sizing.updateBlockLimits`); `stretch`: `solveAllSizes`.
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.min_height = tag;
            sizes.min_block_size = 0;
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
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.max_height = tag;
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
            else {
                sizes.setAuto(.block_size);
                sizes.intrinsic.percent_height_auto = true;
            }
        },
        .calc => |value| {
            computed.height = .{ .calc = value };
            if (solve.positiveCalc(env, value, containing_block_height)) |h|
                sizes.setValue(.block_size, h)
            else {
                sizes.setAuto(.block_size);
                sizes.intrinsic.percent_height_auto = true;
            }
        },
        .auto => {
            computed.height = .auto;
            sizes.setAuto(.block_size);
        },
        // CSS Sizing 3 §3.2: on the block axis a content keyword is the
        // automatic size.
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.height = tag;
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
        switch (solve.borderWidthCalcPx(env, specified.border_top)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.border_top = .{ .px = width };
                sizes.border_block_start = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.border_top = .{ .px = width };
                sizes.border_block_start = solve.positiveLength(.px, width);
            },
        }
    }
    {
        const multiplier = solve.borderWidthMultiplier(border_styles.bottom);
        switch (solve.borderWidthCalcPx(env, specified.border_bottom)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.border_bottom = .{ .px = width };
                sizes.border_block_end = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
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
        .static, .sticky => {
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
        // None of the values were auto: over-constrained, the margin at the containing
        // block's end is solved (`solve.inlineMargins`: the left one in `rtl`).
        const m = solve.inlineMargins(width_margin_space -| sizes.inline_size_untagged, false, false, sizes.margin_inline_start_untagged, sizes.margin_inline_end_untagged, sizes.intrinsic.cb_rtl);
        sizes.setValue(.margin_inline_start, m[0]);
        sizes.setValue(.margin_inline_end, m[1]);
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

/// The computed value of `z-index` (CSS 2.1 §9.9.1) is the specified one. The
/// painting order is made from computed styles by the host; zss keeps no
/// stacking context tree.
pub fn commitZIndex(computer: *StyleComputer) void {
    computer.setComputedValue(.box_gen, .z_index, computer.getSpecifiedValue(.box_gen, .z_index));
}

/// Stretch-fit sizing (CSS Sizing 3 §4.2) for the sizing properties of `sizes` that
/// hold `stretch`: the content-box size at which the margin box fills the containing
/// block, auto margins taken as zero, never negative. Where the containing block's
/// size is not definite (`null`) the preferred size stays `auto`, the minimum 0 and
/// the maximum none. `sizes` has its edges and margins; its limits are content-box
/// sizes already. `margins`: the block margins that count as zero.
pub fn solveStretchSizes(sizes: *BlockUsedSizes, cb_width: ?Unit, cb_height: ?Unit, margins: StretchMargins) void {
    if (cb_width) |cbw| {
        const fit = stretchWidth(sizes.*, cbw);
        if (sizes.intrinsic.min_width_keyword == .stretch) sizes.min_inline_size = fit;
        if (sizes.intrinsic.max_width_keyword == .stretch) sizes.max_inline_size = fit;
        // (`setValue` limits the size: a specified one is limited by the new limits.)
        if (sizes.intrinsic.width == .stretch) sizes.setValue(.inline_size, fit) else if (sizes.get(.inline_size)) |w| sizes.setValue(.inline_size, w);
    }
    if (cb_height) |cbh| {
        const margin_start: Unit = if (margins.start) 0 else sizes.margin_block_start;
        const margin_end: Unit = if (margins.end) 0 else sizes.margin_block_end;
        const fit = @max(0, cbh -| (sizes.border_block_start +| sizes.border_block_end +|
            sizes.padding_block_start +| sizes.padding_block_end +| margin_start +| margin_end));
        // A specified height is kept as it is without the `stretch` limits: they
        // change with the space (a flex line's cross size, the inset-modified
        // containing block of an absolutely positioned box).
        const limits_stretch = sizes.intrinsic.min_height_keyword == .stretch or sizes.intrinsic.max_height_keyword == .stretch;
        const specified = sizes.get(.block_size);
        if (sizes.intrinsic.min_height_keyword == .stretch) sizes.min_block_size = fit;
        if (sizes.intrinsic.max_height_keyword == .stretch) sizes.max_block_size = fit;
        if (sizes.intrinsic.height_keyword == .stretch) {
            sizes.setValue(.block_size, fit);
            sizes.intrinsic.height_auto = false;
        } else if (specified) |h| {
            if (limits_stretch) sizes.intrinsic.specified_block_size = h;
            sizes.setValue(.block_size, h);
        }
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
    sizes.border_box_sizes.min_inline_size = sizes.min_inline_size;
    sizes.border_box_sizes.max_inline_size = sizes.max_inline_size;
    sizes.border_box_sizes.min_block_size = sizes.min_block_size;
    sizes.border_box_sizes.max_block_size = sizes.max_block_size;
    sizes.min_inline_size = @max(0, sizes.min_inline_size -| h);
    if (sizes.max_inline_size != none) sizes.max_inline_size = @max(0, sizes.max_inline_size -| h);
    sizes.min_block_size = @max(0, sizes.min_block_size -| v);
    if (sizes.max_block_size != none) sizes.max_block_size = @max(0, sizes.max_block_size -| v);
}

pub fn solveUsedWidth(width: Unit, min_width: Unit, max_width: Unit) Unit {
    return solve.clampSize(width, min_width, max_width);
}

/// Whether the current node's block container establishes an independent formatting
/// context by its own style (a float, the root, a flex or grid item and an absolutely
/// positioned box do by their place: the callers'). Every block path asks this one.
pub fn establishesIndependentContext(computer: *const StyleComputer, flags: BoxTree.Subtree.IntrinsicFlags) bool {
    const box_style_specified = computer.getSpecifiedValue(.box_gen, .box_style);
    // CSS Overflow 3 §3.1: a scroll container establishes a block formatting
    // context (`clip` does not).
    if (zss.values.types.OverflowAxes.of(box_style_specified).scrollContainer()) return true;
    // CSS Display 3 §2.1: `flow-root` always does.
    const display = if (computer.getComputedValue(.box_gen, .box_style)) |computed| computed.display else box_style_specified.display;
    if (display == .flow_root) return true;
    // CSS Contain 2 §3.2 / §3.4: layout and paint containment establish an independent
    // formatting context; CSS Conditional 5 §5.1: so does a size query container. Size
    // containment alone does not.
    if (flags.layout_contained or flags.paint_contained or queryContainer(computer)) return true;
    // CSS Box Alignment 3 §5.1.1: an `align-content` other than `normal` makes a block
    // container an independent formatting context.
    if (flags.align_content != .normal) return true;
    // HTML §15.5.3: a button establishes a new formatting context for its contents,
    // whatever its `display`.
    return isButton(computer);
}

/// The containment of the current node's box (`types.Containment.of`).
pub fn containmentOf(computer: *const StyleComputer) zss.values.types.Containment {
    const specified = computer.getSpecifiedValue(.box_gen, .box_style);
    if (specified.container_type == .normal and specified.content_visibility == .visible and specified.contain.eql(.none)) return .{};
    const display = if (computer.getComputedValue(.box_gen, .box_style)) |computed| computed.display else specified.display;
    const is_replaced = computer.env.getNodeProperty(.replaced, computer.current.node) != .no;
    return .of(display, is_replaced, specified.contain, specified.container_type, specified.content_visibility);
}

/// Whether the current node is a size query container (CSS Conditional 5 §5.1): an
/// independent formatting context.
fn queryContainer(computer: *const StyleComputer) bool {
    const specified = computer.getSpecifiedValue(.box_gen, .box_style);
    if (specified.container_type == .normal) return false;
    const display = if (computer.getComputedValue(.box_gen, .box_style)) |computed| computed.display else specified.display;
    const is_replaced = computer.env.getNodeProperty(.replaced, computer.current.node) != .no;
    return specified.container_type.containment(if (is_replaced and display == .@"inline") .inline_block else display) != .normal;
}

/// Set the containment flags of the current node's box and, under size containment,
/// its explicit intrinsic inner sizes (CSS Sizing 4 §5.2: the `contain-intrinsic-*`
/// length; `auto` without a last remembered size is the length too).
/// The elements whose `auto` inline size is their fit-content size (HTML §15.5).
fn autoWidthFitsContent(env: *const zss.Environment, node: zss.Environment.NodeId) bool {
    if (env.getNodeProperty(.category, node) != .element) return false;
    for ([_][]const u8{ "button", "input", "select", "textarea" }) |tag| {
        if (env.nodeTagEql(node, tag)) return true;
    }
    return false;
}

/// `align-content` of a block container (CSS Box Alignment 3 §5.1.1): flex and grid
/// containers align their lines and tracks (`flex.zig`, `grid.zig`), a table cell
/// its content in place of `vertical-align` (`table.zig`), a table and its other
/// parts not at all.
pub fn setContentAlignment(computer: *const StyleComputer, flags: *BoxTree.Subtree.IntrinsicFlags) void {
    const box_style = computer.getSpecifiedValue(.box_gen, .box_style);
    switch (box_style.display) {
        .block, .@"inline", .inline_block, .list_item, .flow_root, .table_caption => {},
        // A table cell: `align-content: normal` is its `vertical-align` (§5.1.1:
        // `top` start, `middle` center, `bottom` end; `baseline` and the others
        // start here — cells are not aligned by their baselines).
        .table_cell => if (box_style.align_content == .normal) {
            flags.align_content = switch (box_style.vertical_align) {
                .middle => .center,
                .bottom => .end,
                else => .normal,
            };
            return;
        },
        .flex, .inline_flex, .grid, .inline_grid, .none, .contents => return,
        // HTML §15.5.3: a button with any other `display` behaves as `flow-root`.
        else => if (!isButton(computer)) return,
    }
    // A drop-down box centres its label line in its content box (HTML §15.5.16;
    // Chromium measured: a 40px select puts the label 10.5px down; `zss.select`).
    const env = computer.env;
    if (env.selects.count() != 0 and env.selects.contains(computer.current.node.value) and env.pseudoLink(computer.current.node) == null) {
        flags.align_content = .center;
        flags.align_content_overflow = .none;
        return;
    }
    // A single-line text control centres its line in its content box, overflowing
    // it on both sides when the box is shorter (HTML §15.5.14 leaves the rendering to
    // the UA; Chromium measured: Blink centres the inner editor — a 40px input puts a
    // 16px line 11px down, a 14px one with a 19px line 3.5px above its content box).
    if (form_controls.isTextInput(env, computer.current.node) and env.pseudoLink(computer.current.node) == null) {
        flags.align_content = .center;
        flags.align_content_overflow = .unsafe;
        return;
    }
    flags.align_content = box_style.align_content;
    flags.align_content_overflow = box_style.align_content_overflow;
}

fn isButton(computer: *const StyleComputer) bool {
    const node = computer.current.node;
    return computer.env.getNodeProperty(.category, node) == .element and computer.env.nodeTagEql(node, "button");
}

/// Where `align-content` puts content that leaves `free` of its alignment
/// container (CSS Box Alignment 3 §5.1.1, §4.4): a `<content-distribution>` takes
/// its fallback (`space-between` and `stretch` start, `space-around` and
/// `space-evenly` center, §5.3), `baseline` its fallback `start`; overflowing
/// content is aligned at the start (safe) unless `unsafe` is given — for a block
/// container also when it scrolls in the block axis (Chromium measured: the
/// "smart" default of §4.4 keeps the content reachable). Blink's rounding
/// (measured): the half of the free space truncated.
pub fn contentAlignmentOffset(value: zss.values.types.JustifyContent, overflow: zss.values.types.OverflowPosition, free: Unit) Unit {
    if (free < 0 and overflow != .unsafe) return 0;
    return switch (value) {
        .normal, .start, .flex_start, .baseline, .space_between, .stretch, .left, .right => 0,
        .end, .flex_end => free,
        .center, .space_around, .space_evenly => @divTrunc(free, 2),
    };
}

/// Align the contents of block container `index` in its content box as its
/// `align-content` says (CSS Box Alignment 3 §5.1.1): the alignment subject is its
/// contents as a unit (`content_extent` high), so every child moves by one offset.
/// Called wherever the box's content height or its children's offsets were set.
pub fn alignBlockContent(subtree: Subtree.View, index: Subtree.Size) void {
    const flags = &subtree.items(.intrinsic)[index];
    if (flags.align_content == .normal and flags.content_shift == 0) return;
    const free = subtree.items(.box_offsets)[index].content_size.h -| flags.content_extent;
    shiftBlockContent(subtree, index, contentAlignmentOffset(flags.align_content, flags.align_content_overflow, free));
}

/// Move the children of block `index` so that its contents sit `target` below where
/// its layout put them (`content_shift` is what is applied now): content alignment,
/// or a table cell's alignment to its row's baseline (`table.zig`).
pub fn shiftBlockContent(subtree: Subtree.View, index: Subtree.Size, target: Unit) void {
    const flags = &subtree.items(.intrinsic)[index];
    const delta = target -| flags.content_shift;
    if (delta == 0) return;
    const skips = subtree.items(.skip);
    const offsets = subtree.items(.offset);
    var child = index + 1;
    while (child < index + skips[index]) : (child += skips[child]) offsets[child].y +|= delta;
    flags.content_shift = target;
}

/// The children of block `index` were given new offsets for contents `extent`
/// high (nothing aligned yet).
pub fn contentOffsetsSet(subtree: Subtree.View, index: Subtree.Size, extent: Unit) void {
    const flags = &subtree.items(.intrinsic)[index];
    flags.content_extent = extent;
    flags.content_shift = 0;
}

/// Block `index`'s contents are `extent` high (its children keep their offsets).
pub fn setContentExtent(subtree: Subtree.View, index: Subtree.Size, extent: Unit) void {
    subtree.items(.intrinsic)[index].content_extent = extent;
    alignBlockContent(subtree, index);
}

pub fn setContainment(computer: *const StyleComputer, flags: *BoxTree.Subtree.IntrinsicFlags) void {
    const c = containmentOf(computer);
    flags.contain = c.size;
    flags.layout_contained = c.layout;
    flags.paint_contained = c.paint;
    flags.skips_contents = c.skips;
    const explicit = explicitSizes(computer, c);
    flags.explicit_width = explicit[0];
    flags.explicit_height = explicit[1];
    const box_style = computer.getSpecifiedValue(.box_gen, .box_style);
    flags.sized_as_empty_grid = c.size != .normal and switch (box_style.display) {
        .grid, .inline_grid => true,
        else => false,
    };
}

/// The explicit intrinsic inner width and height of the current node's box under
/// containment `c` (CSS Sizing 4 §5.2), in layout units; -1 where there is none or
/// the axis is not size-contained.
pub fn explicitSizes(computer: *const StyleComputer, c: zss.values.types.Containment) [2]Unit {
    var result: [2]Unit = .{ -1, -1 };
    if (c.size == .normal) return result;
    const box_style = computer.getSpecifiedValue(.box_gen, .box_style);
    const basis = computer.fontBasis(.box_gen);
    const upp: f32 = @floatFromInt(zss.math.units_per_pixel);
    if (solve.containIntrinsicPx(computer.env, box_style.contain_intrinsic_width.length, basis)) |px|
        result[0] = zss.math.unitsFromFloat(px * upp);
    if (c.size == .size) if (solve.containIntrinsicPx(computer.env, box_style.contain_intrinsic_height.length, basis)) |px| {
        result[1] = zss.math.unitsFromFloat(px * upp);
    };
    // CSS Sizing 4 §5.2 `auto`: an element that has a last remembered size and is
    // skipping its contents takes it in that axis.
    if (c.skips) if (computer.env.last_remembered.get(computer.current.node)) |remembered| {
        if (box_style.contain_intrinsic_width.auto) result[0] = remembered[0];
        if (box_style.contain_intrinsic_height.auto) result[1] = remembered[1];
    };
    return result;
}

/// The `auto` content height of a box with size containment on both axes (CSS
/// Contain 2 §3.1): its explicit intrinsic height (CSS Sizing 4 §5.2); else that of
/// the box without content — 0, or for a grid container the height of its empty grid,
/// which its layout gave as `content_height`.
pub fn containedHeight(flags: BoxTree.Subtree.IntrinsicFlags, content_height: Unit) Unit {
    if (flags.explicit_height >= 0) return flags.explicit_height;
    return if (flags.sized_as_empty_grid) content_height else 0;
}

/// The content height of list box `index` (`IntrinsicFlags.list_box_rows` > 0;
/// HTML §15.5.16 leaves it to the UA — Blink's, measured): its display size times
/// the height of its tallest row, a row being an option's (or other child's) border
/// box, margins left out; without one, or under size containment, the empty row.
/// `skip` is the block's (popFlowBlock calls this before it is stored).
pub fn listBoxHeight(subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size, flags: BoxTree.Subtree.IntrinsicFlags) Unit {
    if (flags.contain == .size and flags.explicit_height >= 0) return flags.explicit_height;
    var row: Unit = 0;
    if (flags.contain != .size) {
        const skips = subtree.items(.skip);
        const offsets = subtree.items(.box_offsets);
        var child = index + 1;
        const end = index + skip;
        while (child < end) : (child += skips[child]) row = @max(row, offsets[child].border_size.h);
    }
    if (row == 0) row = flags.list_box_empty_row;
    return zss.math.mulDivFloor(row, flags.list_box_rows, 1);
}

pub fn solveUsedHeight(sizes: BlockUsedSizes, width: Unit, content_height: Unit) Unit {
    // Size containment on the block axis (CSS Contain 2 §3.1): the height of a box
    // without content, or its explicit intrinsic height (CSS Sizing 4 §5.2). A list
    // box's height has been made from its rows (`listBoxHeight`).
    const auto_height = if (sizes.intrinsic.contain == .size and sizes.intrinsic.list_box_rows == 0) containedHeight(sizes.intrinsic, content_height) else content_height;
    if (!sizes.intrinsic.ratio.none()) return sizes.intrinsic.ratio.usedBlockSize(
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
    if (is_bfc or !height_auto or block_end_edges != 0) return false;
    // No in-flow content and no margins kept inside: nothing to collapse.
    if (result.content_end <= 0 and result.trailing.positive == 0 and result.trailing.negative == 0) return false;
    return solve.clampSize(result.content_end, min_height, max_height) == result.content_end;
}

/// The auto height when `collapsesBottomMargin` is false. Margins of self-collapsing
/// children kept inside a block (`OffsetResult.trailing` with no content) count only
/// where they cannot adjoin its bottom margin — a formatting context root, a bottom
/// border or padding, a set height. A block whose bottom margin they adjoin but
/// whose `min-height` keeps them from collapsing with it has them nowhere: its
/// content height is 0 (§8.3.1 adjoins by the `auto` height; Chromium measured).
pub fn autoHeight(is_bfc: bool, height_auto: bool, block_end_edges: Unit, result: OffsetResult) Unit {
    if (result.content_end <= 0 and !is_bfc and height_auto and block_end_edges == 0) return result.content_end;
    return result.auto_height;
}

/// The floats beside one inline formatting context, for line-box
/// shortening (CSS 2.1 §9.5): float margin boxes in the IFC's coordinates
/// (x from its content-box left edge, y from its top). Built per IFC by the
/// BFC pass (`Layout/bfc.zig`).
/// The floats an inline formatting context's lines are laid out beside (CSS 2.1
/// §9.5), in the IFC's coordinates: x from its containing block's content edge,
/// y from the IFC's top. `bfc.zig` gives it; it grows while the lines are split, as
/// the IFC's own floats (`Special.Kind.Float`) are placed through `placer`.
pub const FloatContext = struct {
    floats: *const std.ArrayListUnmanaged(PlacedFloat),
    /// Places the IFC's own floats; null where nothing places them (their glyphs
    /// then take no space and place nothing).
    placer: ?Placer = null,

    pub const Placer = struct {
        ctx: *anyopaque,
        /// Sizes float block `index` in the formatting context and returns the
        /// inline size of its margin box.
        size: *const fn (ctx: *anyopaque, index: Subtree.Size) Unit,
        /// Places float block `index` by the §9.5.1 rules, its top no higher than
        /// `y`, and appends its margin box to `floats`.
        place: *const fn (ctx: *anyopaque, index: Subtree.Size, y: Unit) error{OutOfMemory}!void,
        /// What `reset` takes back to: the floats placed until now.
        mark: *const fn (ctx: *anyopaque) Mark,
        /// Takes back the floats placed after `mark` (a line laid out again).
        reset: *const fn (ctx: *anyopaque, mark: Mark) void,
    };

    pub const Mark = struct { floats: usize, exclusions: usize, float_top: Unit };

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
        for (self.floats.items) |f| {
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
            // box would start in flow; `positioned.run` reads it. (A fieldset's
            // rendered legend is placed by the fieldset, `fieldset.place`.)
            if (!subtree.items(.intrinsic)[child].legend) subtree.items(.offset)[child] = .{ .x = 0, .y = cursor + strut.sum() };
        } else if (float_sides[child] == .none) {
            const box_offsets = subtree.items(.box_offsets)[child];
            const margins = subtree.items(.margins)[child];
            const margin_top = box_offsets.border_pos.y; // = margin_block_start
            const border_box_h = box_offsets.border_size.h;
            const margin_bottom = margins.bottom;
            // A box with no border-box height (no padding or border), no
            // in-flow content (its content height before `height` applied is 0:
            // `height: 0` over a line is no such box) and no independent
            // formatting context of its own (a flow-root, a table, a flex or grid
            // container: the clearfix ::before keeps margins apart) is
            // self-collapsing (§8.3.1): its top and bottom margins collapse
            // through it, and with the margins on either side.
            // (An anonymous block of inline content is self-collapsing when it
            // has no line box; it sets none of the fields of an element's box.)
            const is_empty_box = border_box_h == 0 and switch (subtree.items(.type)[child]) {
                .block => !subtree.items(.is_bfc)[child] and subtree.items(.inner_block)[child] == .flow and
                    subtree.items(.intrinsic)[child].content_extent == 0 and !subtree.items(.intrinsic)[child].replaced,
                .ifc_container, .subtree_proxy => true,
            };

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

    // The auto height (CSS 2.1 §10.6.3 / §10.6.7) when the last child's bottom
    // margin does not collapse with the parent's: the bottom edge of that
    // (collapsed) margin. When every child is self-collapsing their margins either
    // escaped through the parent's top edge (they are outside it) or stayed in
    // (a border or padding on top, a formatting context root): then they are the
    // content — a flow-root over an empty `margin: 24px 0` div is 24 px tall — or,
    // where the parent's bottom margin can take them, they collapse with it
    // (`collapsesBottomMargin`, `trailing`).
    const has_content = cursor > 0;
    const margins_inside = has_content or !(at_top_edge and can_escape);
    const auto_height = if (has_content) cursor +| strut.sum() else if (margins_inside) @max(0, strut.sum()) else cursor;
    contentOffsetsSet(subtree, index, auto_height);
    return .{
        .auto_height = auto_height,
        .escaped_top = escaped_top,
        .content_end = cursor,
        .trailing = if (margins_inside) strut else .{},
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
