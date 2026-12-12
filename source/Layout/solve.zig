const std = @import("std");

const zss = @import("../zss.zig");
const types = zss.values.types;
const BoxTree = zss.BoxTree;

const groups = zss.values.groups;
const ComputedValues = groups.Tag.ComputedValues;
const SpecifiedValues = groups.Tag.SpecifiedValues;

const math = zss.math;
const Unit = math.Unit;
const units_per_pixel = math.units_per_pixel;

pub const LengthUnit = enum { px };

/// A length in layout units as Blink makes one (`MinimumValueForLength` →
/// `LayoutUnit(float)`): px × 64 in float, truncated toward zero (10.01px is
/// 640/64, not 641), clamped to the range, NaN 0.
pub fn length(comptime unit: LengthUnit, value: f32) Unit {
    return switch (unit) {
        .px => zss.math.unitsFromFloat(zss.values.calc.clampPx(value) * units_per_pixel),
    };
}

pub fn positiveLength(comptime unit: LengthUnit, value: f32) Unit {
    if (value < 0.0 or !std.math.isNormal(value)) return 0;
    return length(unit, value);
}

/// `value` of the length `unit` as Blink resolves it (`MinimumValueForLength`,
/// kPercent: `LayoutUnit(float(base * percent / 100))`): in float, the base in
/// px times the number as written over 100, then truncated to 1/64 px.
pub fn percentage(value: types.Percentage, unit: Unit) Unit {
    const base_px: f32 = @as(f32, @floatFromInt(unit)) / units_per_pixel;
    const px: f32 = base_px * value.number / 100.0;
    return zss.math.unitsFromFloat(px * units_per_pixel);
}

pub fn positivePercentage(value: types.Percentage, unit: Unit) Unit {
    if (value.number < 0.0 or !std.math.isNormal(value.number)) return 0;
    return percentage(value, unit);
}

/// A math-function length (CSS Values 4 §10) in layout units, with its
/// percentages taken of `base`; null if it has a percentage and `base` is
/// null (indefinite).
pub fn calc(env: *const zss.Environment, value: types.Calc, base: ?Unit) ?Unit {
    const base_px: ?f32 = if (base) |b| @as(f32, @floatFromInt(b)) / units_per_pixel else null;
    const px = env.calc.evalCalc(value, base_px) orelse return null;
    // Blink: `LayoutUnit(float)` of the calculated value — truncated.
    return zss.math.unitsFromFloat(zss.values.calc.clampPx(px) * units_per_pixel);
}

/// `calc` for properties that take no negative values: the result is
/// clamped to zero (CSS Values 4 §10.12).
/// The length of one axis of `contain-intrinsic-size` in px (CSS Sizing 4 §5.2), null for
/// `none`; font-relative units against the element's (root's) font size.
pub fn containIntrinsicPx(env: *const zss.Environment, value: types.ContainIntrinsicSize.Value, font: types.FontBasis) ?f32 {
    return switch (value) {
        .none => null,
        .px => |v| @max(0, v),
        .em => |v| @max(0, v * font.font_size),
        .rem => |v| @max(0, v * font.root_font_size),
        .calc => |c| @max(0, env.calc.evalCalc(font.calc(c), null) orelse 0),
    };
}

pub fn positiveCalc(env: *const zss.Environment, value: types.Calc, base: ?Unit) ?Unit {
    return @max(0, calc(env, value, base) orelse return null);
}

/// Whether a math-function length depends on its percentage base.
pub fn calcHasPercentage(env: *const zss.Environment, value: types.Calc) bool {
    return env.calc.hasPercentage(value.id);
}

/// The used `row-gap` / `column-gap` (CSS Box Alignment 3 §8.1): a percentage is of
/// the container's content box in that axis, and zero while that is indefinite.
pub fn gap(env: *const zss.Environment, value: types.Gap, font: types.FontBasis, base: ?Unit) Unit {
    return switch (value) {
        .normal => 0,
        .px => |v| positiveLength(.px, v),
        .em => |v| positiveLength(.px, v * font.font_size),
        .rem => |v| positiveLength(.px, v * font.root_font_size),
        .percentage => |p| if (base) |b| positivePercentage(p, b) else 0,
        .calc => |c| blk: {
            if (base == null and calcHasPercentage(env, c)) break :blk 0;
            break :blk positiveCalc(env, font.calc(c), base) orelse 0;
        },
    };
}

/// CSS 2.1 §10.3.3, a block-level box of known width in normal flow: `remaining` is
/// its containing block's width less its border box; `left` / `right` its margins
/// (an `auto` one is ignored). The auto margins take `remaining` (the left the floor of
/// half when both are auto); with neither auto the box is over-constrained and the
/// margin at the containing block's end (`right` in `ltr`, `left` in `rtl`, CSS Writing
/// Modes 4 §2.1) is solved. Returns the used left and right margins.
pub fn inlineMargins(remaining: Unit, left_auto: bool, right_auto: bool, left: Unit, right: Unit, cb_rtl: bool) [2]Unit {
    if (left_auto and right_auto) {
        const l = @max(0, @divFloor(remaining, 2));
        return .{ l, remaining -| l };
    }
    if (left_auto) return .{ remaining -| right, right };
    if (right_auto) return .{ left, remaining -| left };
    return if (cb_rtl) .{ remaining -| right, right } else .{ left, remaining -| left };
}

pub fn clampSize(size: Unit, min_size: Unit, max_size: Unit) Unit {
    return @max(min_size, @min(size, max_size));
}

/// A `<line-width>` with its font-relative lengths and math functions resolved to px
/// (computed value: an absolute length, CSS Backgrounds 3 §3.3); a math function is
/// clamped at zero (`<length [0,∞]>`, CSS Values 4 §10.12). Keywords are kept.
pub fn resolveBorderWidth(env: *const zss.Environment, value: types.BorderWidth, basis: types.FontBasis) types.BorderWidth {
    return switch (value.resolveEm(basis)) {
        .calc => |c| .{ .px = @max(0, zss.values.calc.clampPx(env.calc.evalCalc(c, null) orelse 0)) },
        else => |v| v,
    };
}

/// A border width whose font-relative lengths were resolved (`resolveEm`) with a math
/// function evaluated to px, clamped at zero (`<length [0,∞]>`, CSS Values 4 §10.12).
pub fn borderWidthCalcPx(env: *const zss.Environment, value: types.BorderWidth) types.BorderWidth {
    return switch (value) {
        .calc => |c| .{ .px = @max(0, zss.values.calc.clampPx(env.calc.evalCalc(c, null) orelse 0)) },
        else => value,
    };
}

pub fn borderWidth(comptime thickness: std.meta.Tag(types.BorderWidth)) f32 {
    return switch (thickness) {
        // TODO: Let these values be user-customizable.
        .thin => 1,
        .medium => 3,
        .thick => 5,
        else => @compileError("invalid value"),
    };
}

/// A border width "snapped as a border width" (CSS Values 4 §7.5, the computed
/// value of `border-*-width`, CSS Backgrounds 3 §3.3): a width between 0 and one
/// device pixel becomes one, a larger one is floored to whole device pixels. The
/// device pixel is 1px here (devicePixelRatio 1). Chromium measured: 0.5px,
/// 0.02px and 1.5px are 1px, 2.7px is 2px.
pub fn snapBorderWidth(px: f32) f32 {
    if (!(px > 0)) return px;
    if (px < 1) return 1;
    return @floor(px);
}

pub fn borderWidthMultiplier(border_style: types.BorderStyle) f32 {
    return switch (border_style) {
        .none, .hidden => 0,
        .solid,
        .dotted,
        .dashed,
        .double,
        .groove,
        .ridge,
        .inset,
        .outset,
        => 1,
    };
}

pub fn color(col: types.Color, current_color: math.Color) math.Color {
    return switch (col) {
        .rgba => |rgba| math.Color.fromRgbaInt(rgba),
        .transparent => .transparent,
        .current_color => current_color,
        .float => |f| math.Color.fromRgbaInt(f.rgba),
        .mix => math.Color.fromRgbaInt(col.toRgba8(current_color.toRgbaInt())),
    };
}

/// Use to resolve the value of the 'color' property.
/// To resolve the value of just a normal color value, use `color` instead.
pub fn colorProperty(specified: SpecifiedValues(.color)) struct { ComputedValues(.color), math.Color } {
    const computed = specified;
    const used: math.Color = switch (computed.color) {
        .rgba => |rgba| .fromRgbaInt(rgba),
        .transparent => .transparent,
        // `color: currentcolor` is `inherit` (CSS Color 4 §4.5, the property parser),
        // and a color-mix() with currentcolor is rejected there.
        .current_color, .mix => .{ .r = 0, .g = 0, .b = 0, .a = 255 },
        .float => |f| .fromRgbaInt(f.rgba),
    };
    return .{ computed, used };
}

pub fn opacity(specified: SpecifiedValues(.opacity)) f32 {
    return specified.opacity;
}

/// Implements the rules specified in section 9.7 of CSS2.2.
/// `parent_blockifies` is true when the parent is a flex or grid container,
/// per CSS Display §2.7 + Flexbox §4: children of flex/grid containers have
/// their computed display blockified (e.g. inline-flex → flex, inline → block).
pub fn boxStyle(specified_in: SpecifiedValues(.box_style), comptime is_root: zss.Layout.IsRoot, parent_blockifies: bool) struct { ComputedValues(.box_style), BoxTree.BoxStyle } {
    const specified = lineClampContainer(specified_in);
    var computed: ComputedValues(.box_style) = .{
        .display = undefined,
        .position = specified.position,
        .float = specified.float,
        .clear = specified.clear,
        .overflow_x = types.OverflowAxes.compute(specified.overflow_x, specified.overflow_y).x,
        .overflow_y = types.OverflowAxes.compute(specified.overflow_x, specified.overflow_y).y,
        .flex_direction = specified.flex_direction,
        .justify_content = specified.justify_content,
        .align_items = specified.align_items,
        .align_self = specified.align_self,
        .justify_items = specified.justify_items,
        .justify_self = specified.justify_self,
        .align_content = specified.align_content,
        .align_content_overflow = specified.align_content_overflow,
        .order = specified.order,
        .column_gap = specified.column_gap,
        .row_gap = specified.row_gap,
        .flex_grow = specified.flex_grow,
        .flex_shrink = specified.flex_shrink,
        .flex_basis = specified.flex_basis,
        .flex_wrap = specified.flex_wrap,
        .grid_row_start = specified.grid_row_start,
        .grid_column_start = specified.grid_column_start,
        .grid_row_end = specified.grid_row_end,
        .grid_column_end = specified.grid_column_end,
        .vertical_align = specified.vertical_align,
        // CSS 2.1 §17.5.2: as specified.
        .table_layout = specified.table_layout,
        .container_type = specified.container_type,
        .container_name = specified.container_name,
        .content_visibility = specified.content_visibility,
        .isolation = specified.isolation,
        .text_overflow = specified.text_overflow,
        .will_change = specified.will_change,
        .mix_blend_mode = specified.mix_blend_mode,
        .scrollbar_gutter = specified.scrollbar_gutter,
        .scrollbar_width = specified.scrollbar_width,
        .appearance = specified.appearance,
        .box_orient = specified.box_orient,
        .box_direction = specified.box_direction,
        .box_pack = specified.box_pack,
        .box_align = specified.box_align,
        .box_flex = specified.box_flex,
        .box_ordinal_group = specified.box_ordinal_group,
        .line_clamp = specified.line_clamp,
        .contain = specified.contain,
        .contain_intrinsic_width = specified.contain_intrinsic_width,
        .contain_intrinsic_height = specified.contain_intrinsic_height,
    };

    if (specified.display == .none) {
        computed.display = .none;
        return .{ computed, .{ .outer = .none, .position = .static } };
    }
    // CSS Display 3 §2.5: no box (box generation steps over the element,
    // `Layout.skipContents`), and no blockification — `position` and
    // `float` do not apply. On the root it computes to `block` (below).
    if (specified.display == .contents and is_root == .not_root) {
        computed.display = .contents;
        return .{ computed, .{ .outer = .none, .position = .static } };
    }

    var position: BoxTree.BoxStyle.Position = undefined;
    switch (is_root) {
        .not_root => {
            switch (specified.position) {
                .absolute => {
                    computed.display = blockify(specified.display);
                    computed.float = .none;
                    const used: BoxTree.BoxStyle = .{
                        .outer = .{ .absolute = innerBlockType(computed.display) },
                        .position = .absolute,
                    };
                    return .{ computed, used };
                },
                .fixed => {
                    computed.display = blockify(specified.display);
                    computed.float = .none;
                    const used: BoxTree.BoxStyle = .{
                        .outer = .{ .absolute = innerBlockType(computed.display) },
                        .position = .fixed,
                    };
                    return .{ computed, used };
                },
                .static, .relative, .sticky => {},
            }

            computed.float = specified.float;
            if (specified.float != .none) {
                // CSS 2.1 §9.7: floated elements are blockified
                computed.display = blockify(specified.display);
            } else if (parent_blockifies) {
                // CSS Display §2.7 + Flexbox §4: only *inline-level* children
                // of flex/grid containers are blockified — internal table
                // display values (table-cell, table-row, …) are preserved.
                // The general blockify() is used for floats and absolutes,
                // where CSS 2.1 §9.7 additionally maps table-cell → block;
                // that broader mapping breaks plain <td> cells which are
                // never flex/grid children but share the function.
                computed.display = switch (specified.display) {
                    .@"inline", .inline_block => .block,
                    .inline_table => .table,
                    .inline_flex => .flex,
                    .webkit_inline_box => .webkit_box,
                    .inline_grid => .grid,
                    else => specified.display,
                };
            } else {
                computed.display = specified.display;
            }
            position = switch (computed.position) {
                .static => .static,
                .relative => .relative,
                .sticky => .sticky,
                .absolute, .fixed => unreachable,
            };
        },
        .root => {
            computed.display = blockify(specified.display);
            computed.position = .static;
            computed.float = .none;
            position = .static;
        },
    }

    const used: BoxTree.BoxStyle = .{
        .outer = switch (computed.display) {
            .block, .list_item, .flow_root => .{ .block = .flow },
            .@"inline" => .{ .@"inline" = .@"inline" },
            .inline_block => .{ .@"inline" = .{ .block = .flow } },
            .table => .{ .block = .flow },
            // An atomic inline whose inner display is a table (`inline.zig`, `table.zig`).
            .inline_table => .{ .@"inline" = .{ .block = .flow } },
            .table_row => .{ .block = .flow },
            .table_row_group, .table_header_group, .table_footer_group => .{ .block = .flow },
            .table_cell, .table_caption => .{ .block = .flow },
            // Columns generate no box (CSS 2.1 §17.2); their widths and
            // backgrounds are column properties (not supported yet).
            .table_column, .table_column_group => .none,
            .flex, .webkit_box => .{ .block = .flex },
            .inline_flex, .webkit_inline_box => .{ .@"inline" = .{ .block = .flex } },
            .grid => .{ .block = .grid },
            .inline_grid => .{ .@"inline" = .{ .block = .grid } },
            .contents, .none => unreachable,
        },
        .position = position,
    };

    return .{ computed, used };
}

/// CSS Overflow 4 §5.1.1: `-webkit-line-clamp` takes effect only on a box whose
/// `display` is `-webkit-box` or `-webkit-inline-box` and whose `-webkit-box-orient` is
/// vertical; such a box is a line-clamp container, which establishes an independent
/// formatting context (§5.3 `collapse`). Chromium computes its display to `flow-root` /
/// `inline-block` (measured; `block-axis` is `vertical`).
/// The lines a box of specified box style `specified` clamps its content to, 0: it is no
/// line-clamp container (`lineClampContainer`).
pub fn lineClampOf(specified: SpecifiedValues(.box_style)) u32 {
    if (specified.line_clamp == .none or !specified.box_orient.isVertical()) return 0;
    return switch (specified.display) {
        .webkit_box, .webkit_inline_box => specified.line_clamp.lines(),
        else => 0,
    };
}

fn lineClampContainer(specified: SpecifiedValues(.box_style)) SpecifiedValues(.box_style) {
    var result = specified;
    if (specified.line_clamp == .none or !specified.box_orient.isVertical()) return result;
    result.display = switch (specified.display) {
        .webkit_box => .flow_root,
        .webkit_inline_box => .inline_block,
        else => specified.display,
    };
    return result;
}

/// Given a specified value for 'display', returns the computed value according to the table found in section 9.7 of CSS2.2.
fn blockify(display: types.Display) types.Display {
    // TODO: This is incomplete, fill in the rest when more values of the 'display' property are supported.
    // TODO: There should be a slightly different version of this switch table for the root element. (See rule 4 of secion 9.7)
    return switch (display) {
        .block, .list_item => .block,
        .flow_root => .flow_root,
        .@"inline", .inline_block => .block,
        .table, .inline_table => .table,
        .table_row, .table_cell, .table_caption, .table_column, .table_column_group => .block,
            .table_row_group, .table_header_group, .table_footer_group => .block,
        .flex, .inline_flex => .flex,
        .webkit_box, .webkit_inline_box => .webkit_box,
        .grid, .inline_grid => .grid,
        // The root element (CSS Display 3 §2.5).
        .contents => .block,
        .none => unreachable,
    };
}

fn innerBlockType(computed_display: types.Display) BoxTree.BoxStyle.InnerBlock {
    return switch (computed_display) {
        .block, .list_item, .flow_root => .flow,
        .table => .flow,
        .table_row => .flow,
        .table_cell, .table_caption, .table_column, .table_column_group => .flow,
        .flex, .inline_flex, .webkit_box, .webkit_inline_box => .flex,
        .grid, .inline_grid => .grid,
        .@"inline", .inline_block, .inline_table, .contents, .none => unreachable,
            .table_row_group, .table_header_group, .table_footer_group => .flow,
    };
}

pub fn insets(specified: SpecifiedValues(.insets)) ComputedValues(.insets) {
    var computed: ComputedValues(.insets) = undefined;
    inline for (std.meta.fields(ComputedValues(.insets))) |field_info| {
        @field(computed, field_info.name) = switch (@field(specified, field_info.name)) {
            .px => |value| .{ .px = value },
            .percentage => |value| .{ .percentage = value },
            .calc => |value| .{ .calc = value },
            .auto => .auto,
            .em => unreachable,
            .rem => unreachable,
        };
    }
    return computed;
}

pub fn borderColors(border_colors: SpecifiedValues(.border_colors), current_color: math.Color) BoxTree.BorderColors {
    return .{
        .left = color(border_colors.left, current_color),
        .right = color(border_colors.right, current_color),
        .top = color(border_colors.top, current_color),
        .bottom = color(border_colors.bottom, current_color),
    };
}

/// The radii of the box tree (CSS Backgrounds 3 §5.1): each a length and a percentage of
/// the border box's width (horizontal) / height (vertical), resolved and limited when the
/// box is painted or hit (§5.5), since its height may come later.
pub fn borderRadii(env: *const zss.Environment, border_radii: SpecifiedValues(.border_radii)) BoxTree.BorderRadii {
    return .{
        .top_left = cornerRadius(env, border_radii.top_left),
        .top_right = cornerRadius(env, border_radii.top_right),
        .bottom_right = cornerRadius(env, border_radii.bottom_right),
        .bottom_left = cornerRadius(env, border_radii.bottom_left),
    };
}

fn cornerRadius(env: *const zss.Environment, corner: types.BorderRadius) BoxTree.CornerRadius {
    return .{ .x = radiusValue(env, corner.x), .y = radiusValue(env, corner.y) };
}

fn radiusValue(env: *const zss.Environment, radius: types.LengthPercentage) BoxTree.Radius {
    return switch (radius) {
        .px => |px| .{ .units = positiveLength(.px, px) },
        .percentage => |p| .{ .percentage = @max(0, p.number) },
        .calc => |c| blk: {
            if (env.calc.linearOf(c.id)) |l| break :blk .{
                // Blink `LayoutUnit(float)` of the length part; clamped at use.
                .units = zss.math.unitsFromFloat(zss.values.calc.clampPx(l.lengthPx(env.calc.basisOf(c))) * units_per_pixel),
                .percentage = l.percentage,
            };
            const px = env.calc.evalCalc(c, null) orelse break :blk .{};
            break :blk .{ .units = positiveLength(.px, px) };
        },
        // Computed values: StyleComputer.computedBorderRadii.
        .em, .rem => unreachable,
    };
}

pub fn borderStyles(border_styles: SpecifiedValues(.border_styles)) void {
    const ns = struct {
        fn solveOne(border_style: types.BorderStyle) void {
            switch (border_style) {
                .none, .hidden, .solid => {},
                // TODO: implement proper rendering for these border styles - treat as solid for now
                .dotted,
                .dashed,
                .double,
                .groove,
                .ridge,
                .inset,
                .outset,
                => {},
            }
        }
    };

    inline for (std.meta.fields(groups.BorderStyles)) |field_info| {
        ns.solveOne(@field(border_styles, field_info.name));
    }
}

/// A <length-percentage> of a background or mask layer (a size, a position offset) in
/// units: `em` / `rem` against `basis`, a percentage or a math function against `base`.
fn layerLength(env: ?*const zss.Environment, basis: types.FontBasis, v: types.BackgroundPosition.Offset, base: Unit) Unit {
    return switch (v) {
        .px => |val| length(.px, val),
        .em => |val| length(.px, val * basis.font_size),
        .rem => |val| length(.px, val * basis.root_font_size),
        .percentage => |p| percentage(p, base),
        .calc => |c| if (env) |e| calc(e, basis.calc(c), base) orelse 0 else 0,
    };
}

/// A <bg-size> length as an `Offset` (`auto` is not one).
fn sizeLength(v: types.BackgroundSize.SizeType) types.BackgroundPosition.Offset {
    return switch (v) {
        .auto => unreachable,
        inline else => |val, tag| @unionInit(types.BackgroundPosition.Offset, @tagName(tag), val),
    };
}

pub fn backgroundClip(clip: types.BackgroundClip) BoxTree.BackgroundClip {
    return switch (clip) {
        .border_box => .border,
        .padding_box => .padding,
        .content_box => .content,
    };
}

pub fn inlineBoxBackground(col: types.Color, clip: types.BackgroundClip, current_color: math.Color) BoxTree.InlineBoxBackground {
    return .{
        .color = color(col, current_color),
        .clip = backgroundClip(clip),
    };
}

/// One axis of a `<position>` that places a box of `available` less space than its
/// area (`object-position`, CSS Images 3 §5.6; a background layer's, CSS Backgrounds 3
/// §3.6): the offset from the area's start edge.
pub fn positionOffset(env: ?*const zss.Environment, basis: types.FontBasis, v: types.BackgroundPosition.SideOffset, available: Unit) Unit {
    return switch (v.side) {
        .start, .end => switch (v.offset) {
            .percentage => |p| percentage(if (v.side == .start) p else .{ .number = 100 - p.number }, available),
            else => blk: {
                const offset = layerLength(env, basis, v.offset, available);
                break :blk if (v.side == .start) offset else available -| offset;
            },
        },
        .center => percentage(.{ .number = 50 }, available),
    };
}

pub fn backgroundImage(
    handle: ?zss.Images.Handle,
    /// The image's natural dimensions; null for an image without any (a gradient).
    dimensions: ?zss.Images.Dimensions,
    specified: struct {
        origin: types.BackgroundOrigin,
        position: types.BackgroundPosition,
        size: types.BackgroundSize,
        repeat: types.BackgroundRepeat,
        attachment: types.BackgroundAttachment,
        clip: types.BackgroundClip,
    },
    box_offsets: *const BoxTree.BoxOffsets,
    borders: *const BoxTree.Borders,
    /// What font-relative lengths and math functions in the size and position resolve
    /// against (`env` evaluates a math function; without it one counts as 0).
    env: ?*const zss.Environment,
    basis: types.FontBasis,
) BoxTree.BackgroundImage {
    // TODO: Handle background-attachment

    const NaturalSize = struct {
        width: Unit,
        height: Unit,
        has_aspect_ratio: bool,
        /// `width` and `height` are a natural size, not only a ratio.
        has_size: bool,
    };

    const natural_size: NaturalSize = blk: {
        const dims = dimensions orelse break :blk .{ .width = 0, .height = 0, .has_aspect_ratio = false, .has_size = false };
        if (dims.natural == .none) break :blk .{ .width = 0, .height = 0, .has_aspect_ratio = false, .has_size = false };
        const width = positiveLength(.px, @floatFromInt(dims.width_px));
        const height = positiveLength(.px, @floatFromInt(dims.height_px));
        break :blk .{
            .width = width,
            .height = height,
            .has_aspect_ratio = width != 0 and height != 0,
            .has_size = dims.natural == .size,
        };
    };

    const border_width = box_offsets.border_size.w;
    const border_height = box_offsets.border_size.h;
    const padding_width = border_width -| borders.left -| borders.right;
    const padding_height = border_height -| borders.top -| borders.bottom;
    const content_width = box_offsets.content_size.w;
    const content_height = box_offsets.content_size.h;
    const positioning_area: struct { origin: BoxTree.BackgroundImage.Origin, width: Unit, height: Unit } = switch (specified.origin) {
        .border_box => .{ .origin = .border, .width = border_width, .height = border_height },
        .padding_box => .{ .origin = .padding, .width = padding_width, .height = padding_height },
        .content_box => .{ .origin = .content, .width = content_width, .height = content_height },
    };

    var width_was_auto = false;
    var height_was_auto = false;
    var size: BoxTree.BackgroundImage.Size = switch (specified.size) {
        .size => |size| .{
            .w = switch (size.width) {
                .percentage => |p| positivePercentage(p, positioning_area.width),
                .auto => blk: {
                    width_was_auto = true;
                    break :blk 0;
                },
                else => @max(0, layerLength(env, basis, sizeLength(size.width), positioning_area.width)),
            },
            .h = switch (size.height) {
                .percentage => |p| positivePercentage(p, positioning_area.height),
                .auto => blk: {
                    height_was_auto = true;
                    break :blk 0;
                },
                else => @max(0, layerLength(env, basis, sizeLength(size.height), positioning_area.height)),
            },
        },
        .contain, .cover => blk: {
            // CSS Backgrounds 3 §3.9: an image without a natural proportion is rendered
            // at the size of the background positioning area.
            if (!natural_size.has_aspect_ratio) break :blk BoxTree.BackgroundImage.Size{ .w = positioning_area.width, .h = positioning_area.height };

            const positioning_area_is_wider_than_image = @as(i64, positioning_area.width) * natural_size.height > @as(i64, positioning_area.height) * natural_size.width;
            const is_contain = (specified.size == .contain);

            if (positioning_area_is_wider_than_image == is_contain) {
                break :blk BoxTree.BackgroundImage.Size{
                    .w = math.mulDivFloor(positioning_area.height, natural_size.width, natural_size.height),
                    .h = positioning_area.height,
                };
            } else {
                break :blk BoxTree.BackgroundImage.Size{
                    .w = positioning_area.width,
                    .h = math.mulDivFloor(positioning_area.width, natural_size.height, natural_size.width),
                };
            }
        },
    };

    const repeat: BoxTree.BackgroundImage.Repeat = .{
        .x = switch (specified.repeat.x) {
            .no_repeat => .none,
            .repeat => .repeat,
            .space => .space,
            .round => .round,
        },
        .y = switch (specified.repeat.y) {
            .no_repeat => .none,
            .repeat => .repeat,
            .space => .space,
            .round => .round,
        },
    };

    // TODO: Needs review
    if (width_was_auto or height_was_auto or repeat.x == .round or repeat.y == .round) {
        const divRound = math.divRound;

        if (width_was_auto and height_was_auto) {
            // CSS Images 3 §5.3 default sizing: the natural size; with only a natural
            // ratio, the largest size of that ratio contained in the positioning area;
            // with neither, the positioning area (§3.9).
            if (natural_size.has_size) {
                size.w = natural_size.width;
                size.h = natural_size.height;
            } else if (natural_size.has_aspect_ratio) {
                const area_is_wider = @as(i64, positioning_area.width) * natural_size.height > @as(i64, positioning_area.height) * natural_size.width;
                if (area_is_wider) {
                    size.w = math.mulDivFloor(positioning_area.height, natural_size.width, natural_size.height);
                    size.h = positioning_area.height;
                } else {
                    size.w = positioning_area.width;
                    size.h = math.mulDivFloor(positioning_area.width, natural_size.height, natural_size.width);
                }
            } else {
                size.w = positioning_area.width;
                size.h = positioning_area.height;
            }
        } else if (width_was_auto) {
            size.w = if (natural_size.has_aspect_ratio)
                math.mulDivRound(size.h, natural_size.width, natural_size.height)
            else
                positioning_area.width;
        } else if (height_was_auto) {
            size.h = if (natural_size.has_aspect_ratio)
                math.mulDivRound(size.w, natural_size.height, natural_size.width)
            else
                positioning_area.height;
        }

        if (repeat.x == .round and repeat.y == .round) {
            size.w = @divFloor(positioning_area.width, @max(1, divRound(positioning_area.width, size.w)));
            size.h = @divFloor(positioning_area.height, @max(1, divRound(positioning_area.height, size.h)));
        } else if (repeat.x == .round) {
            if (size.w > 0) size.w = @divFloor(positioning_area.width, @max(1, divRound(positioning_area.width, size.w)));
            if (height_was_auto and natural_size.has_aspect_ratio) size.h = math.mulDivFloor(size.w, natural_size.height, natural_size.width);
        } else if (repeat.y == .round) {
            if (size.h > 0) size.h = @divFloor(positioning_area.height, @max(1, divRound(positioning_area.height, size.h)));
            if (width_was_auto and natural_size.has_aspect_ratio) size.w = math.mulDivFloor(size.h, natural_size.width, natural_size.height);
        }
    }

    const position: BoxTree.BackgroundImage.Position = .{
        .x = blk: {
            const available_space = positioning_area.width -| size.w;
            switch (specified.position.x.side) {
                .start, .end => {
                    switch (specified.position.x.offset) {
                        .percentage => |p| {
                            const percentage_adjusted: types.Percentage = if (specified.position.x.side == .start) p else .{ .number = 100 - p.number };
                            break :blk percentage(percentage_adjusted, available_space);
                        },
                        else => {
                            const offset = layerLength(env, basis, specified.position.x.offset, available_space);
                            break :blk if (specified.position.x.side == .start) offset else available_space -| offset;
                        },
                    }
                },
                .center => break :blk percentage(.{ .number = 50 }, available_space),
            }
        },
        .y = blk: {
            const available_space = positioning_area.height -| size.h;
            switch (specified.position.y.side) {
                .start, .end => {
                    switch (specified.position.y.offset) {
                        .percentage => |p| {
                            const percentage_adjusted: types.Percentage = if (specified.position.y.side == .start) p else .{ .number = 100 - p.number };
                            break :blk percentage(percentage_adjusted, available_space);
                        },
                        else => {
                            const offset = layerLength(env, basis, specified.position.y.offset, available_space);
                            break :blk if (specified.position.y.side == .start) offset else available_space -| offset;
                        },
                    }
                },
                .center => break :blk percentage(.{ .number = 50 }, available_space),
            }
        },
    };

    const clip = backgroundClip(specified.clip);

    return BoxTree.BackgroundImage{
        .handle = handle,
        .origin = positioning_area.origin,
        .position = position,
        .size = size,
        .repeat = repeat,
        .clip = clip,
    };
}
