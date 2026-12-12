//! In zss, CSS properties are organized into groups.
//! Each group contains properties that are likely to be used together.
//! Within a group, each property *must* have the same inheritance type
//! (i.e. they must be all inherited properties or all non-inherited properties.
//! See https://www.w3.org/TR/css-cascade/#inherited-property).
//!
//! Each group has comments which map each field to a CSS property, in this format:
//! /// <field-name> -> <CSS-property-name>

const zss = @import("../zss.zig");
const types = zss.values.types;

const std = @import("std");

pub const Tag = enum {
    box_style,
    content_width,
    horizontal_edges,
    content_height,
    vertical_edges,
    z_index,
    opacity,
    insets,
    border_colors,
    border_styles,
    border_radii,
    background_color,
    background_clip,
    background,
    mask,

    color,
    font,
    grid_template,
    generated_content,
    animation,
    transform,
    box_shadow,
    counters,
    svg_paint,
    text_decoration,
    outline,
    multicol,
    text_shadow,
    object,
    clip_path,
    filter,
    transition,
    svg_stop,

    pub fn Value(comptime tag: Tag) type {
        return switch (tag) {
            .box_style => BoxStyle,
            .content_width => ContentWidth,
            .horizontal_edges => HorizontalEdges,
            .content_height => ContentHeight,
            .vertical_edges => VerticalEdges,
            .z_index => ZIndex,
            .opacity => Opacity,
            .insets => Insets,
            .border_colors => BorderColors,
            .border_styles => BorderStyles,
            .border_radii => BorderRadii,
            .background_color => BackgroundColor,
            .background_clip => BackgroundClip,
            .background => Background,
            .mask => Mask,
            .color => Color,
            .font => Font,
            .grid_template => GridTemplate,
            .generated_content => GeneratedContent,
            .animation => Animation,
            .transform => Transform,
            .box_shadow => BoxShadow,
            .counters => Counters,
            .svg_paint => SvgPaint,
            .text_decoration => TextDecoration,
            .outline => Outline,
            .multicol => Multicol,
            .text_shadow => TextShadow,
            .object => Object,
            .clip_path => ClipPath,
            .filter => Filter,
            .transition => Transition,
            .svg_stop => SvgStop,
        };
    }

    pub const InheritanceType = enum { inherited, not_inherited };

    pub fn inheritanceType(comptime tag: Tag) InheritanceType {
        return switch (tag) {
            .box_style,
            .content_width,
            .horizontal_edges,
            .content_height,
            .vertical_edges,
            .z_index,
            .opacity,
            .insets,
            .border_colors,
            .border_styles,
            .border_radii,
            .background_color,
            .background_clip,
            .background,
            .mask,
            .grid_template,
            .generated_content,
            .animation,
            .transform,
            .box_shadow,
            .counters,
            .text_decoration,
            .outline,
            .multicol,
            .object,
            .clip_path,
            .filter,
            .transition,
            .svg_stop,
            => .not_inherited,

            .color,
            .font,
            .svg_paint,
            .text_shadow,
            => .inherited,
        };
    }

    pub const Size = enum { single, multi };

    pub fn size(comptime tag: Tag) Size {
        return switch (tag) {
            .box_style,
            .content_width,
            .horizontal_edges,
            .content_height,
            .vertical_edges,
            .z_index,
            .opacity,
            .insets,
            .border_colors,
            .border_styles,
            .border_radii,
            .background_color,
            .color,
            .font, // TODO: should probably be multi
            .grid_template,
            .generated_content,
            .animation,
            .transform,
            .box_shadow,
            .counters,
            .text_decoration,
            .outline,
            .multicol,
            .svg_paint,
            .text_shadow,
            .object,
            .clip_path,
            .filter,
            .transition,
            .svg_stop,
            => .single,

            .background_clip,
            .background,
            .mask,
            => .multi,
        };
    }

    /// A struct that can represent the declared values of all fields within
    /// the group represented by `tag`.
    pub fn DeclaredValues(comptime tag: Tag) type {
        const ns = struct {
            fn fieldMap(comptime field: tag.FieldEnum()) struct { type, ?*const anyopaque } {
                const Field = tag.FieldType(field);
                const Type = switch (tag.size()) {
                    .single => SingleValue(Field),
                    .multi => MultiValue(Field),
                };
                const default: *const Type = &.undeclared;
                return .{ Type, default };
            }
        };
        return zss.meta.EnumFieldMapStruct(tag.FieldEnum(), ns.fieldMap);
    }

    /// A struct that can represent the cascaded values of all fields within
    /// the group represented by `tag`.
    pub const CascadedValues = DeclaredValues;

    /// A struct that can represent the specified values of all fields within
    /// the group represented by `tag`.
    pub fn SpecifiedValues(comptime tag: Tag) type {
        const ns = struct {
            fn fieldMap(comptime field: tag.FieldEnum()) struct { type, ?*const anyopaque } {
                const Field = tag.FieldType(field);
                const Type = switch (tag.size()) {
                    .single => Field,
                    .multi => []const Field,
                };
                return .{ Type, null };
            }
        };
        return zss.meta.EnumFieldMapStruct(tag.FieldEnum(), ns.fieldMap);
    }

    /// A struct that can represent the computed values of all fields within
    /// the group represented by `tag`.
    pub const ComputedValues = SpecifiedValues;

    pub fn initialValues(comptime tag: Tag) tag.SpecifiedValues() {
        return comptime blk: {
            const Group = tag.Value();
            var result: tag.SpecifiedValues() = undefined;
            switch (tag.size()) {
                .single => {
                    for (std.meta.fields(Group)) |field| {
                        @field(result, field.name) = @field(Group.initial_values, field.name);
                    }
                },
                .multi => {
                    for (std.meta.fields(Group)) |field| {
                        @field(result, field.name) = &.{@field(Group.initial_values, field.name)};
                    }
                },
            }
            break :blk result;
        };
    }

    const GroupField = struct {
        name: []const u8,
        type: type,
    };

    pub fn fields(comptime tag: Tag) []const GroupField {
        return comptime blk: {
            const Group = tag.Value();
            const group_fields = std.meta.fields(Group);
            var result: [group_fields.len]GroupField = undefined;
            for (group_fields, &result) |src, *dest| {
                dest.* = .{ .name = src.name, .type = src.type };
            }
            break :blk &result;
        };
    }

    pub fn FieldEnum(comptime tag: Tag) type {
        const Group = tag.Value();
        // std.meta.FieldEnum is quadratic in the field count.
        @setEvalBranchQuota(@typeInfo(Group).@"struct".fields.len * @typeInfo(Group).@"struct".fields.len * 200 + 10000);
        return std.meta.FieldEnum(Group);
    }

    pub fn FieldType(comptime tag: Tag, comptime field: tag.FieldEnum()) type {
        return @FieldType(tag.Value(), @tagName(field));
    }
};

/// Represents either a CSS value, or a CSS-wide keyword, or `undeclared` (the absence of a declared value)
pub const DeclaredValueTag = enum {
    undeclared,
    initial,
    inherit,
    unset,
    declared,
};

/// Represents either a CSS value, or a CSS-wide keyword, or `undeclared` (the absence of a declared value)
pub fn SingleValue(comptime T: type) type {
    return union(DeclaredValueTag) {
        undeclared,
        initial,
        inherit,
        unset,
        declared: T,

        pub fn expectEqual(actual: @This(), expected: @This()) !void {
            try std.testing.expectEqual(@as(DeclaredValueTag, expected), @as(DeclaredValueTag, actual));
            switch (expected) {
                .declared => |expected_value| try std.testing.expectEqual(expected_value, actual.declared),
                else => {},
            }
        }
    };
}

/// Represents either a CSS value, or a CSS-wide keyword, or `undeclared` (the absence of a declared value)
pub fn MultiValue(comptime T: type) type {
    return union(DeclaredValueTag) {
        undeclared,
        initial,
        inherit,
        unset,
        declared: []const T,

        pub fn expectEqual(actual: @This(), expected: @This()) !void {
            try std.testing.expectEqual(@as(DeclaredValueTag, expected), @as(DeclaredValueTag, actual));
            switch (expected) {
                .declared => |expected_value| try std.testing.expectEqualSlices(T, expected_value, actual.declared),
                else => {},
            }
        }
    };
}

pub const Font = struct {
    font: types.Font,
    font_family: types.FontFamily,
    font_family_list: types.FontFamilyList,
    font_chain: types.FontChain,
    font_size: types.FontSize,
    font_size_info: types.FontSizeInfo,
    /// The family list is exactly the one generic family `monospace`
    /// (`monospace, monospace` is not, as in Chrome).
    generic_monospace: bool,
    font_weight: types.FontWeight,
    font_style: types.FontStyle,
    text_align: types.TextAlign,
    /// CSS Text 3 §8.1 (inherited).
    text_indent: types.TextIndent,
    visibility: types.Visibility,
    border_spacing: types.BorderSpacing,
    border_collapse: types.BorderCollapse,
    caption_side: types.CaptionSide,
    /// CSS Writing Modes 4 §2.1 (inherited).
    direction: types.InlineDirection,
    /// CSS Fragmentation 3 §3.3 (inherited).
    orphans: types.LineCount,
    widows: types.LineCount,
    line_height: types.LineHeight,
    letter_spacing: types.Spacing,
    word_spacing: types.Spacing,
    text_transform: types.TextTransform,
    white_space_collapse: types.WhiteSpaceCollapse,
    text_wrap_mode: types.TextWrapMode,
    text_wrap_style: types.TextWrapStyle,
    overflow_wrap: types.OverflowWrap,
    list_style_type: types.ListStyleType,
    list_style_position: types.ListStylePosition,
    /// CSS Lists 3 §3.3: `none` or an <image>.
    list_style_image: types.BackgroundImage,
    cursor: types.Cursor,
    user_select: types.UserSelect,
    pointer_events: types.PointerEvents,
    /// CSS Fonts 4 §6.12.
    font_feature_settings: types.FontFeatureSettings,
    /// CSS Fonts 4 §6.11.
    font_optical_sizing: types.FontOpticalSizing,
    font_kerning: types.FontKerning,
    /// CSS Fonts 4 §6.4–§6.10 (the `font-variant` longhands, inherited).
    font_variant_ligatures: types.FontVariantLigatures,
    font_variant_position: types.FontVariantPosition,
    font_variant_caps: types.FontVariantCaps,
    font_variant_numeric: types.FontVariantNumeric,
    font_variant_alternates: types.FontVariantAlternates,
    font_variant_east_asian: types.FontVariantEastAsian,
    /// CSS Fonts 4 §3.5.
    font_synthesis_small_caps: types.FontSynthesisSmallCaps,
    /// CSS Fonts 4 §6.13.
    font_variation_settings: types.FontVariationSettings,
    /// CSS Text Decoration 4 §2.6, §2.7, §2.9 (inherited; the lines are the
    /// `text_decoration` group).
    text_underline_offset: types.TextUnderlineOffset,
    text_underline_position: types.TextUnderlinePosition,
    text_decoration_skip_ink: types.TextDecorationSkipInk,
    /// CSS Content 3 §2.1.
    quotes: types.Quotes,
    pub const initial_values = Font{
        .font = .default,
        .font_family = .serif, // the UA "standard font" (Chrome: Times New Roman)
        .font_family_list = .initial,
        .font_chain = .initial,
        .font_size = .{ .keyword = 3 }, // medium
        .font_size_info = .{},
        .generic_monospace = false,
        .font_weight = .normal,
        .font_style = .normal,
        .text_transform = .none,
        .text_align = .start,
        .text_indent = .{ .length = .{ .px = 0 } },
        .visibility = .visible,
        .border_spacing = .{ .h = .{ .px = 0 }, .v = .{ .px = 0 } }, // CSS initial value; the UA sheet sets 2px on tables
        .border_collapse = .separate,
        .caption_side = .top,
        .direction = .ltr,
        .orphans = 2,
        .widows = 2,
        .line_height = .normal,
        .letter_spacing = .normal,
        .word_spacing = .normal,
        .white_space_collapse = .collapse,
        .text_wrap_mode = .wrap,
        .text_wrap_style = .auto,
        .overflow_wrap = .normal,
        .list_style_type = .disc,
        .list_style_position = .outside,
        .list_style_image = .none,
        .quotes = .auto,
        .cursor = .auto,
        .user_select = .auto,
        .pointer_events = .auto,
        .font_feature_settings = .normal,
        .font_optical_sizing = .auto,
        .font_kerning = .auto,
        .font_variant_ligatures = .normal,
        .font_variant_position = .normal,
        .font_variant_caps = .normal,
        .font_variant_numeric = .normal,
        .font_variant_alternates = .normal,
        .font_variant_east_asian = .normal,
        .font_synthesis_small_caps = .auto,
        .font_variation_settings = .normal,
        .text_underline_offset = .auto,
        .text_underline_position = .{},
        .text_decoration_skip_ink = .auto,
    };
};

/// display  -> display
/// position -> position
/// float    -> float
pub const BoxStyle = struct {
    display: types.Display,
    position: types.Position,
    float: types.Float,
    clear: types.Clear,
    /// `overflow-x` / `overflow-y` (CSS Overflow 3 §3); computed per §3.1.
    overflow_x: types.Overflow,
    overflow_y: types.Overflow,
    flex_direction: types.FlexDirection,
    justify_content: types.JustifyContent,
    align_items: types.AlignItems,
    align_self: types.AlignSelf,
    justify_items: types.AlignItems,
    justify_self: types.AlignSelf,
    /// `align-content` (the values of `justify-content` without `left` / `right`).
    align_content: types.JustifyContent,
    /// The `<overflow-position>` of `align-content` (CSS-ALIGN-3 §4.4).
    align_content_overflow: types.OverflowPosition,
    /// `order` (CSS Display 3 §3): flex and grid items are laid out by it.
    order: i32,
    column_gap: types.Gap,
    row_gap: types.Gap,
    flex_grow: types.FlexFactor,
    flex_shrink: types.FlexFactor,
    flex_basis: types.FlexBasis,
    flex_wrap: types.FlexWrap,
    grid_row_start: types.GridLine,
    grid_column_start: types.GridLine,
    grid_row_end: types.GridLine,
    grid_column_end: types.GridLine,
    /// Not inherited (CSS 2.1 §10.8.1) — it lived in the inherited font
    /// group until s106, so a cell's `middle` leaked into its content.
    vertical_align: types.VerticalAlign,
    /// CSS 2.1 §17.5.2 / CSS Tables 3 §3.5.1 (not inherited).
    table_layout: types.TableLayout,
    container_type: types.ContainerType,
    container_name: types.ContainerNames,
    content_visibility: types.ContentVisibility,
    /// CSS Compositing 1 §3.2 (not inherited): `isolate` makes a stacking context.
    isolation: types.Isolation,
    /// CSS Overflow 3 §6.1 (not inherited): applied by the painter to the lines of a
    /// block container whose `overflow-x` is not `visible` (`InlineFormattingContext.
    /// text_overflow_ellipsis`).
    text_overflow: types.TextOverflow,
    /// CSS Will Change 1 (not inherited): the names as written and what they make the
    /// element (`types.WillChange`).
    will_change: types.WillChange,
    /// CSS Compositing 1 §3.4.1 (not inherited).
    mix_blend_mode: types.BlendMode,
    /// CSS Overflow 3 §5.2 / CSS Scrollbars 1 §3; the root's apply to the viewport
    /// (its own used value is `auto`, `Layout.viewport_gutter`).
    scrollbar_gutter: types.ScrollbarGutter,
    scrollbar_width: types.ScrollbarWidth,
    appearance: types.Appearance,
    /// Compat §3.4.4 / CSS Overflow 4 §5.1.1 (not inherited).
    box_orient: types.BoxOrient,
    box_direction: types.BoxDirection,
    box_pack: types.BoxPack,
    box_align: types.BoxAlign,
    box_flex: f32,
    box_ordinal_group: u32,
    line_clamp: types.LineClamp,
    contain: types.Contain,
    contain_intrinsic_width: types.ContainIntrinsicSize,
    contain_intrinsic_height: types.ContainIntrinsicSize,

    pub const initial_values = BoxStyle{
        .display = .@"inline",
        .position = .static,
        .float = .none,
        .clear = .none,
        .overflow_x = .visible,
        .overflow_y = .visible,
        .flex_direction = .row,
        .justify_content = .normal,
        .align_items = .normal,
        .align_self = .auto,
        .justify_items = .normal,
        .justify_self = .auto,
        .align_content = .normal,
        .align_content_overflow = .none,
        .order = 0,
        .column_gap = .normal,
        .row_gap = .normal,
        .flex_grow = 0.0,
        .flex_shrink = 1.0,
        .flex_basis = .auto,
        .flex_wrap = .nowrap,
        .grid_row_start = .auto,
        .grid_column_start = .auto,
        .grid_row_end = .auto,
        .grid_column_end = .auto,
        .vertical_align = .baseline,
        .table_layout = .auto,
        .container_type = .normal,
        .container_name = .none,
        .content_visibility = .visible,
        .isolation = .auto,
        .text_overflow = .clip,
        .will_change = .{},
        .mix_blend_mode = .normal,
        .scrollbar_gutter = .{},
        .scrollbar_width = .auto,
        .appearance = .none,
        .box_orient = .horizontal,
        .box_direction = .normal,
        .box_pack = .start,
        .box_align = .stretch,
        .box_flex = 0,
        .box_ordinal_group = 1,
        .line_clamp = .none,
        .contain = .none,
        .contain_intrinsic_width = .{},
        .contain_intrinsic_height = .{},
    };
};

/// width     -> width
/// min_width -> min-width
/// max_width -> max-width
pub const ContentWidth = struct {
    width: types.Size,
    min_width: types.MinSize,
    max_width: types.MaxSize,
    box_sizing: types.BoxSizing,
    aspect_ratio: types.AspectRatio,

    pub const initial_values = ContentWidth{
        .width = .auto,
        .min_width = .auto,
        .max_width = .none,
        .box_sizing = .content_box,
        .aspect_ratio = .{},
    };
};

/// height     -> height
/// min_height -> min-height
/// max_height -> max-height
pub const ContentHeight = struct {
    height: types.Size,
    min_height: types.MinSize,
    max_height: types.MaxSize,

    pub const initial_values = ContentHeight{
        .height = .auto,
        .min_height = .auto,
        .max_height = .none,
    };
};

/// padding_left  -> padding-left
/// padding_right -> padding-right
/// border_left   -> border-width-left
/// border_right  -> border-width-right
/// margin_left   -> margin-left
/// margin_right  -> margin-right
pub const HorizontalEdges = struct {
    padding_left: types.Padding,
    padding_right: types.Padding,
    border_left: types.BorderWidth,
    border_right: types.BorderWidth,
    margin_left: types.Margin,
    margin_right: types.Margin,

    pub const initial_values = HorizontalEdges{
        .padding_left = .{ .px = 0 },
        .padding_right = .{ .px = 0 },
        .border_left = .medium,
        .border_right = .medium,
        .margin_left = .{ .px = 0 },
        .margin_right = .{ .px = 0 },
    };
};

/// padding_top    -> padding-top
/// padding_bottom -> padding-bottom
/// border_top     -> border-width-top
/// border_bottom  -> border-width-bottom
/// margin_top     -> margin-top
/// margin_bottom  -> margin-bottom
pub const VerticalEdges = struct {
    padding_top: types.Padding,
    padding_bottom: types.Padding,
    border_top: types.BorderWidth,
    border_bottom: types.BorderWidth,
    margin_top: types.Margin,
    margin_bottom: types.Margin,

    pub const initial_values = VerticalEdges{
        .padding_top = .{ .px = 0 },
        .padding_bottom = .{ .px = 0 },
        .border_top = .medium,
        .border_bottom = .medium,
        .margin_top = .{ .px = 0 },
        .margin_bottom = .{ .px = 0 },
    };
};

/// name            -> animation-name
/// duration        -> animation-duration
/// timing_function -> animation-timing-function
/// delay           -> animation-delay
/// iteration_count -> animation-iteration-count
/// direction       -> animation-direction
/// fill_mode       -> animation-fill-mode
/// play_state      -> animation-play-state
pub const Animation = struct {
    name: types.AnimationValue,
    duration: types.AnimationValue,
    timing_function: types.AnimationValue,
    delay: types.AnimationValue,
    iteration_count: types.AnimationValue,
    direction: types.AnimationValue,
    fill_mode: types.AnimationValue,
    play_state: types.AnimationValue,

    pub const initial_values = Animation{
        .name = .initial,
        .duration = .initial,
        .timing_function = .initial,
        .delay = .initial,
        .iteration_count = .initial,
        .direction = .initial,
        .fill_mode = .initial,
        .play_state = .initial,
    };

    /// The serialization of each field's initial value.
    pub const initial_texts = .{
        .name = "none",
        .duration = "0s",
        .timing_function = "ease",
        .delay = "0s",
        .iteration_count = "1",
        .direction = "normal",
        .fill_mode = "none",
        .play_state = "running",
    };
};

/// property        -> transition-property
/// duration        -> transition-duration
/// timing_function -> transition-timing-function
/// delay           -> transition-delay
/// behavior        -> transition-behavior
/// Each field is the canonical serialization of its comma list (CSS Transitions 1
/// §2, Transitions 2 §2.5), interned as the `animation-*` lists are.
pub const Transition = struct {
    property: types.AnimationValue,
    duration: types.AnimationValue,
    timing_function: types.AnimationValue,
    delay: types.AnimationValue,
    behavior: types.AnimationValue,

    pub const initial_values = Transition{
        .property = .initial,
        .duration = .initial,
        .timing_function = .initial,
        .delay = .initial,
        .behavior = .initial,
    };

    /// The serialization of each field's initial value.
    pub const initial_texts = .{
        .property = "all",
        .duration = "0s",
        .timing_function = "ease",
        .delay = "0s",
        .behavior = "normal",
    };
};

/// z_index -> z-index
pub const ZIndex = struct {
    z_index: types.ZIndex,

    pub const initial_values = ZIndex{
        .z_index = .auto,
    };
};

/// opacity -> opacity
pub const Opacity = struct {
    opacity: types.Opacity,

    pub const initial_values = Opacity{
        .opacity = 1.0,
    };
};

/// left   -> left
/// right  -> right
/// top    -> top
/// bottom -> bottom
pub const Insets = struct {
    left: types.Inset,
    right: types.Inset,
    top: types.Inset,
    bottom: types.Inset,

    pub const initial_values = Insets{
        .left = .auto,
        .right = .auto,
        .top = .auto,
        .bottom = .auto,
    };
};

/// color -> color
pub const Color = struct {
    color: types.Color,

    pub const initial_values = Color{
        // TODO: According to CSS Color Level 4, the initial value is 'CanvasText'.
        .color = types.Color.black,
    };
};

/// left   -> border-left-color
/// right  -> border-right-color
/// top    -> border-top-color
/// bottom -> border-bottom-color
pub const BorderColors = struct {
    left: types.Color,
    right: types.Color,
    top: types.Color,
    bottom: types.Color,

    pub const initial_values = BorderColors{
        .left = .current_color,
        .right = .current_color,
        .top = .current_color,
        .bottom = .current_color,
    };
};

/// left   -> border-left-style
/// right  -> border-right-style
/// top    -> border-top-style
/// bottom -> border-bottom-style
pub const BorderStyles = struct {
    left: types.BorderStyle,
    right: types.BorderStyle,
    top: types.BorderStyle,
    bottom: types.BorderStyle,

    pub const initial_values = BorderStyles{
        .left = .none,
        .right = .none,
        .top = .none,
        .bottom = .none,
    };
};

/// top_left      -> border-top-left-radius
/// top_right     -> border-top-right-radius
/// bottom_right  -> border-bottom-right-radius
/// bottom_left   -> border-bottom-left-radius
pub const BorderRadii = struct {
    top_left: types.BorderRadius,
    top_right: types.BorderRadius,
    bottom_right: types.BorderRadius,
    bottom_left: types.BorderRadius,

    pub const initial_values = BorderRadii{
        .top_left = .zero,
        .top_right = .zero,
        .bottom_right = .zero,
        .bottom_left = .zero,
    };
};

/// color -> background-color
pub const BackgroundColor = struct {
    color: types.Color,

    pub const initial_values = BackgroundColor{
        .color = types.Color.transparent,
    };
};

/// clip  -> background-clip
pub const BackgroundClip = struct {
    clip: types.BackgroundClip,

    pub const initial_values = BackgroundClip{
        .clip = .border_box,
    };
};

/// image    -> background-image
/// repeat   -> background-repeat
/// position -> background-position
/// origin   -> background-origin
/// size     -> background-size
pub const Background = struct {
    image: types.BackgroundImage,
    repeat: types.BackgroundRepeat,
    attachment: types.BackgroundAttachment,
    position: types.BackgroundPosition,
    origin: types.BackgroundOrigin,
    size: types.BackgroundSize,

    pub const initial_values = Background{
        .image = .none,
        .repeat = .{ .x = .repeat, .y = .repeat },
        .attachment = .scroll,
        .position = .{
            .x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
            .y = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
        },
        .origin = .padding_box,
        .size = .{ .size = .{ .width = .auto, .height = .auto } },
    };
};

/// CSS Masking 1 §7: the mask layers. One layer per `mask-image` item; the other
/// lists are repeated or cut to that count (CSS Backgrounds 3 §3.10). The position is
/// two fields, as `-webkit-mask-position-x` / `-y` set one axis each.
/// image      -> mask-image
/// mode       -> mask-mode
/// repeat     -> mask-repeat
/// position_x -> -webkit-mask-position-x
/// position_y -> -webkit-mask-position-y
/// clip       -> mask-clip
/// origin     -> mask-origin
/// size       -> mask-size
/// composite  -> mask-composite
pub const Mask = struct {
    image: types.BackgroundImage,
    mode: types.MaskMode,
    repeat: types.BackgroundRepeat,
    position_x: types.BackgroundPosition.SideOffset,
    position_y: types.BackgroundPosition.SideOffset,
    clip: types.MaskClip,
    origin: types.MaskOrigin,
    size: types.BackgroundSize,
    composite: types.MaskComposite,

    pub const initial_values = Mask{
        .image = .none,
        .mode = .match_source,
        .repeat = .{ .x = .repeat, .y = .repeat },
        .position_x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
        .position_y = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
        .clip = .border_box,
        .origin = .border_box,
        .size = .{ .size = .{ .width = .auto, .height = .auto } },
        .composite = .add,
    };
};

/// CSS Masking 1 §5.1 (not inherited). A group of its own: a change of it is a layout
/// change for `cascade.classifyChange` (the clip limits hit testing, which the geometry
/// pass records).
/// clip_path -> clip-path
pub const ClipPath = struct {
    clip_path: types.ClipPath,

    pub const initial_values = ClipPath{
        .clip_path = .none,
    };
};

/// CSS Filter Effects 1 §5 (not inherited). A group of its own: a change of it is a
/// layout change for `cascade.classifyChange` (a filtered box is a containing block of
/// absolutely positioned and fixed descendants).
/// filter -> filter
pub const Filter = struct {
    filter: types.Filter,

    pub const initial_values = Filter{
        .filter = .none,
    };
};

/// Grid container template properties.
/// columns -> grid-template-columns
/// rows    -> grid-template-rows
/// areas   -> grid-template-areas
/// auto_flow    -> grid-auto-flow
/// auto_columns -> grid-auto-columns
/// auto_rows    -> grid-auto-rows
/// A null pointer is `none` (the templates) or `auto` (the implicit track sizes).
pub const GridTemplate = struct {
    columns: ?*const types.GridTrackList,
    rows: ?*const types.GridTrackList,
    areas: ?*const types.GridAreas,
    auto_flow: types.GridAutoFlow,
    auto_columns: ?*const types.GridTrackList,
    auto_rows: ?*const types.GridTrackList,

    pub const initial_values = GridTemplate{
        .columns = null,
        .rows = null,
        .areas = null,
        .auto_flow = .{},
        .auto_columns = null,
        .auto_rows = null,
    };
};

/// content -> content
pub const GeneratedContent = struct {
    content: types.Content,

    pub const initial_values = GeneratedContent{
        .content = .normal,
    };
};
/// CSS Transforms 1 / 2 (the 2D subset).
/// transform -> transform
/// translate -> translate
/// rotate -> rotate
/// scale -> scale
/// origin -> transform-origin
/// box -> transform-box
/// box_shadow -> box-shadow
pub const BoxShadow = struct {
    box_shadow: types.BoxShadow,

    pub const initial_values = BoxShadow{
        .box_shadow = .none,
    };
};

/// CSS Text Decoration 3 §4 (inherited): `none | [<color>? && <length>{2,3}]#`, a
/// shadow list without `inset` or spread.
/// text_shadow -> text-shadow
pub const TextShadow = struct {
    text_shadow: types.BoxShadow,

    pub const initial_values = TextShadow{
        .text_shadow = .none,
    };
};

/// How a replaced element's content is fitted into its content box (CSS Images 3 §5.5,
/// §5.6). The position keeps `em` / `rem` and math functions: the painter resolves it.
/// fit -> object-fit
/// position_x -> object-position
/// position_y -> object-position
pub const Object = struct {
    fit: types.ObjectFit,
    position_x: types.BackgroundPosition.SideOffset,
    position_y: types.BackgroundPosition.SideOffset,

    pub const initial_values = Object{
        .fit = .fill,
        .position_x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 50 } } },
        .position_y = .{ .side = .start, .offset = .{ .percentage = .{ .number = 50 } } },
    };
};

/// A gradient stop's color and opacity (SVG 2 Pservers §6.4 "stop-color", "stop-opacity"),
/// neither inherited. The color is kept as given (`currentcolor` is resolved where it is
/// used, against the stop's `color`); the opacity is clamped to [0, 1] when parsed.
pub const SvgStop = struct {
    stop_color: types.Color,
    stop_opacity: f32,

    pub const initial_values = SvgStop{
        .stop_color = .black,
        .stop_opacity = 1,
    };
};

/// The painting properties of SVG content (SVG 2 §13), all inherited.
pub const SvgPaint = struct {
    fill: types.SvgPaint,
    fill_rule: types.FillRule,
    fill_opacity: f32,
    stroke: types.SvgPaint,
    stroke_width: types.StrokeLength,
    stroke_opacity: f32,
    stroke_linecap: types.StrokeLinecap,
    stroke_linejoin: types.StrokeLinejoin,
    stroke_miterlimit: f32,
    stroke_dasharray: types.DashArray,
    stroke_dashoffset: types.StrokeLength,

    pub const initial_values = SvgPaint{
        .fill = .{ .color = types.Color.black },
        .fill_rule = .nonzero,
        .fill_opacity = 1,
        .stroke = .none,
        .stroke_width = .{ .px = 1 },
        .stroke_opacity = 1,
        .stroke_linecap = .butt,
        .stroke_linejoin = .miter,
        .stroke_miterlimit = 4,
        .stroke_dasharray = .none,
        .stroke_dashoffset = .{ .px = 0 },
    };
};

/// CSS Text Decoration 3 §2.1–§2.3, 4 §2.5 (not inherited: decorations propagate
/// to the in-flow content of the decorating box, they are not inherited).
pub const TextDecoration = struct {
    line: types.TextDecorationLine,
    style: types.TextDecorationStyle,
    color: types.Color,
    thickness: types.TextDecorationThickness,

    pub const initial_values = TextDecoration{
        .line = .none,
        .style = .solid,
        .color = .current_color,
        .thickness = .auto,
    };
};

/// CSS UI 4 §5: `outline-color`, `-style`, `-width`, `-offset`.
pub const Outline = struct {
    color: types.Color,
    style: types.OutlineStyle,
    width: types.BorderWidth,
    offset: types.OutlineOffset,

    pub const initial_values = Outline{
        .color = .current_color,
        .style = .none,
        .width = .medium,
        .offset = .{ .px = 0 },
    };
};

/// CSS Multi-column 1 §3, §4.2–§4.4, §6, §7 and CSS Fragmentation 3 §3.1–§3.2: the
/// column properties and the breaks between and inside boxes (none inherited).
pub const Multicol = struct {
    column_width: types.ColumnWidth,
    column_count: types.ColumnCount,
    column_fill: types.ColumnFill,
    column_span: types.ColumnSpan,
    rule_color: types.Color,
    rule_style: types.BorderStyle,
    rule_width: types.BorderWidth,
    break_before: types.BreakBetween,
    break_after: types.BreakBetween,
    break_inside: types.BreakInside,

    pub const initial_values = Multicol{
        .column_width = .auto,
        .column_count = .auto,
        .column_fill = .balance,
        .column_span = .none,
        .rule_color = .current_color,
        .rule_style = .none,
        .rule_width = .medium,
        .break_before = .auto,
        .break_after = .auto,
        .break_inside = .auto,
    };

    /// Whether the element is a multi-column container (§2: `column-count` or
    /// `column-width` is not `auto`).
    pub fn isContainer(m: Multicol) bool {
        return m.column_count != .auto or m.column_width != .auto;
    }
};

/// CSS Lists 3 §4.1–§4.2.
pub const Counters = struct {
    counter_reset: types.Counters,
    counter_increment: types.Counters,
    counter_set: types.Counters,

    pub const initial_values = Counters{
        .counter_reset = .none,
        .counter_increment = .none,
        .counter_set = .none,
    };
};

pub const Transform = struct {
    transform: types.Transform,
    translate: types.Translate,
    rotate: types.Rotate,
    scale: types.Scale,
    origin: types.TransformOrigin,
    box: types.TransformBox,

    pub const initial_values = Transform{
        .transform = .none,
        .translate = .none,
        .rotate = .none,
        .scale = .none,
        .origin = .{ .x = .{ .percentage = .{ .number = 50 } }, .y = .{ .percentage = .{ .number = 50 } } },
        .box = .view_box,
    };
};
