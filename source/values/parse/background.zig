const std = @import("std");

const zss = @import("../../zss.zig");
const SourceCode = zss.syntax.SourceCode;

const values = zss.values;
const types = values.types;
const Context = values.parse.Context;
const Urls = values.parse.Urls;

// Spec: CSS Backgrounds and Borders Level 3
// Syntax: <image> | none
//         <image> = <url> | <gradient>
//         <gradient> = <linear-gradient()> | <repeating-linear-gradient()> | <radial-gradient()> | <repeating-radial-gradient()>
pub fn image(ctx: *Context, urls: Urls.Managed) !?types.BackgroundImage {
    if (values.parse.keyword(ctx, types.BackgroundImage, &.{.{ "none", .none }})) |value| {
        return value;
    } else if (try values.parse.urlManaged(ctx, urls, .background_image)) |value| {
        return .{ .url = value };
    } else if (try values.parse.gradient(ctx, urls.env)) |value| {
        return .{ .gradient = value };
    } else {
        return null;
    }
}

// Spec: CSS Backgrounds and Borders Level 3
// Syntax: <repeat-style> = repeat-x | repeat-y | [repeat | space | round | no-repeat]{1,2}
pub fn repeat(ctx: *Context) ?types.BackgroundRepeat {
    if (values.parse.keyword(ctx, types.BackgroundRepeat, &.{
        .{ "repeat-x", .{ .x = .repeat, .y = .no_repeat } },
        .{ "repeat-y", .{ .x = .no_repeat, .y = .repeat } },
    })) |value| {
        return value;
    }

    const Style = types.BackgroundRepeat.Style;
    const map = comptime &[_]SourceCode.KV(Style){
        .{ "repeat", .repeat },
        .{ "space", .space },
        .{ "round", .round },
        .{ "no-repeat", .no_repeat },
    };
    if (values.parse.keyword(ctx, Style, map)) |x| {
        const y = values.parse.keyword(ctx, Style, map) orelse x;
        return .{ .x = x, .y = y };
    }

    return null;
}

// Spec: CSS Backgrounds and Borders Level 3
// Syntax: <attachment> = scroll | fixed | local
pub fn attachment(ctx: *Context) ?types.BackgroundAttachment {
    return values.parse.keyword(ctx, types.BackgroundAttachment, &.{
        .{ "scroll", .scroll },
        .{ "fixed", .fixed },
        .{ "local", .local },
    });
}

const bg_position = struct {
    const Side = types.BackgroundPosition.Side;
    const Offset = types.BackgroundPosition.Offset;
    const Axis = enum { x, y, either };

    const KeywordMapValue = struct { axis: Axis, side: Side };
    // zig fmt: off
    const keyword_map = &[_]SourceCode.KV(KeywordMapValue){
        .{ "center", .{ .axis = .either, .side = .center } },
        .{ "left",   .{ .axis = .x,      .side = .start  } },
        .{ "right",  .{ .axis = .x,      .side = .end    } },
        .{ "top",    .{ .axis = .y,      .side = .start  } },
        .{ "bottom", .{ .axis = .y,      .side = .end    } },
    };
    // zig fmt: on

    const Info = struct {
        axis: Axis,
        side: Side,
        offset: Offset,
    };

    const ResultTuple = struct {
        bg_position: types.BackgroundPosition,
        num_items_used: u3,
    };
};

/// Spec: CSS Backgrounds and Borders Level 3
/// Syntax: <bg-position> = [ left | center | right | top | bottom | <length-percentage> ]
///                       |
///                         [ left | center | right | <length-percentage> ]
///                         [ top | center | bottom | <length-percentage> ]
///                       |
///                         [ center | [ left | right ] <length-percentage>? ] &&
///                         [ center | [ top | bottom ] <length-percentage>? ]
pub fn position(ctx: *Context) ?types.BackgroundPosition {
    const save_point = ctx.savePoint();
    return backgroundPosition3Or4Values(ctx) orelse blk: {
        ctx.resetPoint(save_point);
        break :blk backgroundPosition1Or2Values(ctx);
    };
}

/// Spec: CSS Backgrounds and Borders Level 3
/// Syntax: [ center | [ left | right ] <length-percentage>? ] &&
///         [ center | [ top | bottom ] <length-percentage>? ]
fn backgroundPosition3Or4Values(ctx: *Context) ?types.BackgroundPosition {
    const first, const num_values1 = backgroundPosition3Or4ValuesInfo(ctx) orelse return null;
    const second, const num_values2 = backgroundPosition3Or4ValuesInfo(ctx) orelse return null;
    if (num_values1 + num_values2 < 3) return null;

    var x_axis: *const bg_position.Info = undefined;
    var y_axis: *const bg_position.Info = undefined;

    switch (first.axis) {
        .x => {
            x_axis = &first;
            y_axis = switch (second.axis) {
                .x => return null,
                .y => &second,
                .either => &second,
            };
        },
        .y => {
            x_axis = switch (second.axis) {
                .x => &second,
                .y => return null,
                .either => &second,
            };
            y_axis = &first;
        },
        .either => switch (second.axis) {
            .x => {
                x_axis = &second;
                y_axis = &first;
            },
            .y, .either => {
                x_axis = &first;
                y_axis = &second;
            },
        },
    }

    return .{
        .x = .{
            .side = x_axis.side,
            .offset = x_axis.offset,
        },
        .y = .{
            .side = y_axis.side,
            .offset = y_axis.offset,
        },
    };
}

fn backgroundPosition3Or4ValuesInfo(ctx: *Context) ?struct { bg_position.Info, u3 } {
    const map_value = values.parse.keyword(ctx, bg_position.KeywordMapValue, bg_position.keyword_map) orelse return null;

    const offset: bg_position.Offset, const num_values: u3 = blk: {
        if (map_value.side != .center) {
            if (values.parse.lengthPercentage(ctx, bg_position.Offset)) |value| {
                break :blk .{ value, 2 };
            }
        }
        break :blk .{ .{ .percentage = .{ .number = 0 } }, 1 };
    };

    return .{ .{ .axis = map_value.axis, .side = map_value.side, .offset = offset }, num_values };
}

/// Spec: CSS Backgrounds and Borders Level 3
/// Syntax: [ left | center | right | top | bottom | <length-percentage> ]
///       |
///         [ left | center | right | <length-percentage> ]
///         [ top | center | bottom | <length-percentage> ]
fn backgroundPosition1Or2Values(ctx: *Context) ?types.BackgroundPosition {
    const first = backgroundPosition1Or2ValuesInfo(ctx) orelse return null;
    twoValues: {
        if (first.axis == .y) break :twoValues;
        const save_point = ctx.savePoint();
        const second = backgroundPosition1Or2ValuesInfo(ctx) orelse break :twoValues;
        if (second.axis == .x) {
            ctx.resetPoint(save_point);
            break :twoValues;
        }

        return .{
            .x = .{
                .side = first.side,
                .offset = first.offset,
            },
            .y = .{
                .side = second.side,
                .offset = second.offset,
            },
        };
    }

    var result = types.BackgroundPosition{
        .x = .{
            .side = first.side,
            .offset = first.offset,
        },
        .y = .{
            .side = .center,
            .offset = .{ .percentage = .{ .number = 0 } },
        },
    };
    if (first.axis == .y) {
        std.mem.swap(types.BackgroundPosition.SideOffset, &result.x, &result.y);
    }
    return result;
}

fn backgroundPosition1Or2ValuesInfo(ctx: *Context) ?bg_position.Info {
    if (values.parse.keyword(ctx, bg_position.KeywordMapValue, bg_position.keyword_map)) |map_value| {
        return .{ .axis = map_value.axis, .side = map_value.side, .offset = .{ .percentage = .{ .number = 0 } } };
    } else if (values.parse.lengthPercentage(ctx, bg_position.Offset)) |offset| {
        return .{ .axis = .either, .side = .start, .offset = offset };
    } else {
        return null;
    }
}

/// Spec: CSS Values 4 §8.3 (`mask-position`, CSS Masking 1 §7.5)
/// Syntax: <position> = [ left | center | right | top | bottom | <length-percentage> ]
///                    | [ left | center | right | <length-percentage> ]
///                      [ top | center | bottom | <length-percentage> ]
///                    | [ [ left | right ] <length-percentage> ] &&
///                      [ [ top | bottom ] <length-percentage> ]
/// The three-value form of <bg-position> is not one.
pub fn maskPosition(ctx: *Context) ?types.BackgroundPosition {
    const save_point = ctx.savePoint();
    four: {
        const first, const n1 = backgroundPosition3Or4ValuesInfo(ctx) orelse break :four;
        const second, const n2 = backgroundPosition3Or4ValuesInfo(ctx) orelse break :four;
        if (n1 + n2 != 4) break :four;
        if (first.axis == second.axis) break :four;
        const x = if (first.axis == .x) first else second;
        const y = if (first.axis == .x) second else first;
        return .{ .x = .{ .side = x.side, .offset = x.offset }, .y = .{ .side = y.side, .offset = y.offset } };
    }
    ctx.resetPoint(save_point);
    return backgroundPosition1Or2Values(ctx);
}

pub const PositionAxis = enum { x, y };

/// One axis of a position (`-webkit-mask-position-x` / `-y`, Chromium's grammar):
/// `center | [ left | right ] <length-percentage>? | <length-percentage>` for x, with
/// `top | bottom` for y.
pub fn positionAxis(ctx: *Context, comptime axis: PositionAxis) ?types.BackgroundPosition.SideOffset {
    const zero: bg_position.Offset = .{ .percentage = .{ .number = 0 } };
    if (values.parse.keyword(ctx, bg_position.KeywordMapValue, bg_position.keyword_map)) |kw| {
        if (kw.side == .center) return .{ .side = .center, .offset = zero };
        if (kw.axis != @field(bg_position.Axis, @tagName(axis))) return null;
        const offset = values.parse.lengthPercentage(ctx, bg_position.Offset) orelse zero;
        return .{ .side = kw.side, .offset = offset };
    }
    const offset = values.parse.lengthPercentage(ctx, bg_position.Offset) orelse return null;
    return .{ .side = .start, .offset = offset };
}

/// `mask-mode` (CSS Masking 1 §7.3).
pub fn maskMode(ctx: *Context) ?types.MaskMode {
    return values.parse.keyword(ctx, types.MaskMode, &.{
        .{ "alpha", .alpha },
        .{ "luminance", .luminance },
        .{ "match-source", .match_source },
    });
}

/// `<coord-box>` (CSS Box 4 §3.1) as a mask origin; `legacy` adds the
/// `-webkit-mask-origin` / `-webkit-mask-clip` names `border`, `padding`, `content`
/// and leaves out the SVG boxes (Chromium).
pub fn maskOrigin(ctx: *Context, comptime legacy: bool) ?types.MaskOrigin {
    if (legacy) return values.parse.keyword(ctx, types.MaskOrigin, &.{
        .{ "border-box", .border_box },
        .{ "padding-box", .padding_box },
        .{ "content-box", .content_box },
        .{ "border", .border_box },
        .{ "padding", .padding_box },
        .{ "content", .content_box },
    });
    return values.parse.keyword(ctx, types.MaskOrigin, &.{
        .{ "border-box", .border_box },
        .{ "padding-box", .padding_box },
        .{ "content-box", .content_box },
        .{ "fill-box", .fill_box },
        .{ "stroke-box", .stroke_box },
        .{ "view-box", .view_box },
    });
}

/// `mask-clip` (CSS Masking 1 §7.6): `<coord-box> | no-clip`; the legacy
/// `-webkit-mask-clip` takes `<box>`, `border` / `padding` / `content` and `text`.
pub fn maskClip(ctx: *Context, comptime legacy: bool) ?types.MaskClip {
    if (legacy) return values.parse.keyword(ctx, types.MaskClip, &.{
        .{ "border-box", .border_box },
        .{ "padding-box", .padding_box },
        .{ "content-box", .content_box },
        .{ "border", .border_box },
        .{ "padding", .padding_box },
        .{ "content", .content_box },
        .{ "text", .text },
    });
    return values.parse.keyword(ctx, types.MaskClip, &.{
        .{ "border-box", .border_box },
        .{ "padding-box", .padding_box },
        .{ "content-box", .content_box },
        .{ "fill-box", .fill_box },
        .{ "stroke-box", .stroke_box },
        .{ "view-box", .view_box },
        .{ "no-clip", .no_clip },
    });
}

/// `<compositing-operator>` (CSS Masking 1 §7.9); `legacy` is the Porter-Duff list of
/// `-webkit-mask-composite` instead (Chromium takes only those there).
pub fn maskComposite(ctx: *Context, comptime legacy: bool) ?types.MaskComposite {
    if (legacy) return values.parse.keyword(ctx, types.MaskComposite, &.{
        .{ "clear", .clear },
        .{ "copy", .copy },
        .{ "source-over", .source_over },
        .{ "source-in", .source_in },
        .{ "source-out", .source_out },
        .{ "source-atop", .source_atop },
        .{ "destination-over", .destination_over },
        .{ "destination-in", .destination_in },
        .{ "destination-out", .destination_out },
        .{ "destination-atop", .destination_atop },
        .{ "xor", .xor },
        .{ "plus-lighter", .plus_lighter },
    });
    return values.parse.keyword(ctx, types.MaskComposite, &.{
        .{ "add", .add },
        .{ "subtract", .subtract },
        .{ "intersect", .intersect },
        .{ "exclude", .exclude },
    });
}

/// `mask-size`: <bg-size> with no negative length or percentage (CSS Values 4 §2.4).
pub fn maskSize(ctx: *Context) ?types.BackgroundSize {
    const value = size(ctx) orelse return null;
    switch (value) {
        .size => |s| for ([_]types.BackgroundSize.SizeType{ s.width, s.height }) |v| switch (v) {
            .px, .em, .rem => |n| if (n < 0) return null,
            .percentage => |p| if (p.number < 0) return null,
            else => {},
        },
        else => {},
    }
    return value;
}

/// Spec: CSS Backgrounds and Borders Level 3
/// Syntax: <box> = border-box | padding-box | content-box
pub fn clip(ctx: *Context) ?types.BackgroundClip {
    return values.parse.keyword(ctx, types.BackgroundClip, &.{
        .{ "border-box", .border_box },
        .{ "padding-box", .padding_box },
        .{ "content-box", .content_box },
    });
}

/// Spec: CSS Backgrounds and Borders Level 3
/// Syntax: <box> = border-box | padding-box | content-box
pub fn origin(ctx: *Context) ?types.BackgroundOrigin {
    return values.parse.keyword(ctx, types.BackgroundOrigin, &.{
        .{ "border-box", .border_box },
        .{ "padding-box", .padding_box },
        .{ "content-box", .content_box },
    });
}

/// Spec: CSS Backgrounds and Borders Level 3
/// Syntax: <bg-size> = [ <length-percentage [0,infinity]> | auto ]{1,2} | cover | contain
pub fn size(ctx: *Context) ?types.BackgroundSize {
    if (values.parse.keyword(ctx, types.BackgroundSize, &.{
        .{ "cover", .cover },
        .{ "contain", .contain },
    })) |value| return value;

    const save_point = ctx.savePoint();
    // TODO: Range checking?
    if (values.parse.lengthPercentageAuto(ctx, types.BackgroundSize.SizeType)) |width| {
        // CSS Backgrounds 3 §3.9: one value is the width, the height is then `auto`.
        const height = values.parse.lengthPercentageAuto(ctx, types.BackgroundSize.SizeType) orelse .auto;
        return types.BackgroundSize{ .size = .{ .width = width, .height = height } };
    }

    ctx.resetPoint(save_point);
    return null;
}
