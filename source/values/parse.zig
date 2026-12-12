const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const zss = @import("../zss.zig");
const types = zss.values.types;
const Ast = zss.syntax.Ast;
const Component = zss.syntax.Component;
const Environment = zss.Environment;
const Location = SourceCode.Location;
const SourceCode = zss.syntax.SourceCode;

/// CSS Color 4 §6.1 named colors (148: the 147 of CSS Color 3 and rebeccapurple)
/// https://www.w3.org/TR/css-color-3/#svg-color
/// Format: RRGGBBAA (big-endian u32)
const namedColorKVs = [_]SourceCode.KV(u32){
    // Basic 16 colors
    .{ "black", 0x000000FF }, .{ "silver", 0xC0C0C0FF }, .{ "gray", 0x808080FF }, .{ "grey", 0x808080FF },
    .{ "white", 0xFFFFFFFF }, .{ "maroon", 0x800000FF }, .{ "red", 0xFF0000FF }, .{ "purple", 0x800080FF },
    .{ "fuchsia", 0xFF00FFFF }, .{ "green", 0x008000FF }, .{ "lime", 0x00FF00FF }, .{ "olive", 0x808000FF },
    .{ "yellow", 0xFFFF00FF }, .{ "navy", 0x000080FF }, .{ "blue", 0x0000FFFF }, .{ "teal", 0x008080FF },
    .{ "aqua", 0x00FFFFFF }, .{ "cyan", 0x00FFFFFF }, .{ "magenta", 0xFF00FFFF },
    // CSS Color 4 §6.1 (added in Level 4)
    .{ "rebeccapurple", 0x663399FF },
    // Extended colors (alphabetically)
    .{ "aliceblue", 0xF0F8FFFF }, .{ "antiquewhite", 0xFAEBD7FF }, .{ "aquamarine", 0x7FFFD4FF },
    .{ "azure", 0xF0FFFFFF }, .{ "beige", 0xF5F5DCFF }, .{ "bisque", 0xFFE4C4FF },
    .{ "blanchedalmond", 0xFFEBCDFF }, .{ "blueviolet", 0x8A2BE2FF }, .{ "brown", 0xA52A2AFF },
    .{ "burlywood", 0xDEB887FF }, .{ "cadetblue", 0x5F9EA0FF }, .{ "chartreuse", 0x7FFF00FF },
    .{ "chocolate", 0xD2691EFF }, .{ "coral", 0xFF7F50FF }, .{ "cornflowerblue", 0x6495EDFF },
    .{ "cornsilk", 0xFFF8DCFF }, .{ "crimson", 0xDC143CFF }, .{ "darkblue", 0x00008BFF },
    .{ "darkcyan", 0x008B8BFF }, .{ "darkgoldenrod", 0xB8860BFF }, .{ "darkgray", 0xA9A9A9FF },
    .{ "darkgrey", 0xA9A9A9FF }, .{ "darkgreen", 0x006400FF }, .{ "darkkhaki", 0xBDB76BFF },
    .{ "darkmagenta", 0x8B008BFF }, .{ "darkolivegreen", 0x556B2FFF }, .{ "darkorange", 0xFF8C00FF },
    .{ "darkorchid", 0x9932CCFF }, .{ "darkred", 0x8B0000FF }, .{ "darksalmon", 0xE9967AFF },
    .{ "darkseagreen", 0x8FBC8FFF }, .{ "darkslateblue", 0x483D8BFF }, .{ "darkslategray", 0x2F4F4FFF },
    .{ "darkslategrey", 0x2F4F4FFF }, .{ "darkturquoise", 0x00CED1FF }, .{ "darkviolet", 0x9400D3FF },
    .{ "deeppink", 0xFF1493FF }, .{ "deepskyblue", 0x00BFFFFF }, .{ "dimgray", 0x696969FF },
    .{ "dimgrey", 0x696969FF }, .{ "dodgerblue", 0x1E90FFFF }, .{ "firebrick", 0xB22222FF },
    .{ "floralwhite", 0xFFFAF0FF }, .{ "forestgreen", 0x228B22FF }, .{ "gainsboro", 0xDCDCDCFF },
    .{ "ghostwhite", 0xF8F8FFFF }, .{ "gold", 0xFFD700FF }, .{ "goldenrod", 0xDAA520FF },
    .{ "greenyellow", 0xADFF2FFF }, .{ "honeydew", 0xF0FFF0FF }, .{ "hotpink", 0xFF69B4FF },
    .{ "indianred", 0xCD5C5CFF }, .{ "indigo", 0x4B0082FF }, .{ "ivory", 0xFFFFF0FF },
    .{ "khaki", 0xF0E68CFF }, .{ "lavender", 0xE6E6FAFF }, .{ "lavenderblush", 0xFFF0F5FF },
    .{ "lawngreen", 0x7CFC00FF }, .{ "lemonchiffon", 0xFFFACDFF }, .{ "lightblue", 0xADD8E6FF },
    .{ "lightcoral", 0xF08080FF }, .{ "lightcyan", 0xE0FFFFFF }, .{ "lightgoldenrodyellow", 0xFAFAD2FF },
    .{ "lightgray", 0xD3D3D3FF }, .{ "lightgrey", 0xD3D3D3FF }, .{ "lightgreen", 0x90EE90FF },
    .{ "lightpink", 0xFFB6C1FF }, .{ "lightsalmon", 0xFFA07AFF }, .{ "lightseagreen", 0x20B2AAFF },
    .{ "lightskyblue", 0x87CEFAFF }, .{ "lightslategray", 0x778899FF }, .{ "lightslategrey", 0x778899FF },
    .{ "lightsteelblue", 0xB0C4DEFF }, .{ "lightyellow", 0xFFFFE0FF }, .{ "limegreen", 0x32CD32FF },
    .{ "linen", 0xFAF0E6FF }, .{ "mediumaquamarine", 0x66CDAAFF }, .{ "mediumblue", 0x0000CDFF },
    .{ "mediumorchid", 0xBA55D3FF }, .{ "mediumpurple", 0x9370DBFF }, .{ "mediumseagreen", 0x3CB371FF },
    .{ "mediumslateblue", 0x7B68EEFF }, .{ "mediumspringgreen", 0x00FA9AFF }, .{ "mediumturquoise", 0x48D1CCFF },
    .{ "mediumvioletred", 0xC71585FF }, .{ "midnightblue", 0x191970FF }, .{ "mintcream", 0xF5FFFAFF },
    .{ "mistyrose", 0xFFE4E1FF }, .{ "moccasin", 0xFFE4B5FF }, .{ "navajowhite", 0xFFDEADFF },
    .{ "oldlace", 0xFDF5E6FF }, .{ "olivedrab", 0x6B8E23FF }, .{ "orange", 0xFFA500FF },
    .{ "orangered", 0xFF4500FF }, .{ "orchid", 0xDA70D6FF }, .{ "palegoldenrod", 0xEEE8AAFF },
    .{ "palegreen", 0x98FB98FF }, .{ "paleturquoise", 0xAFEEEEFF }, .{ "palevioletred", 0xDB7093FF },
    .{ "papayawhip", 0xFFEFD5FF }, .{ "peachpuff", 0xFFDAB9FF }, .{ "peru", 0xCD853FFF },
    .{ "pink", 0xFFC0CBFF }, .{ "plum", 0xDDA0DDFF }, .{ "powderblue", 0xB0E0E6FF },
    .{ "rosybrown", 0xBC8F8FFF }, .{ "royalblue", 0x4169E1FF }, .{ "saddlebrown", 0x8B4513FF },
    .{ "salmon", 0xFA8072FF }, .{ "sandybrown", 0xF4A460FF }, .{ "seagreen", 0x2E8B57FF },
    .{ "seashell", 0xFFF5EEFF }, .{ "sienna", 0xA0522DFF }, .{ "skyblue", 0x87CEEBFF },
    .{ "slateblue", 0x6A5ACDFF }, .{ "slategray", 0x708090FF }, .{ "slategrey", 0x708090FF },
    .{ "snow", 0xFFFAFAFF }, .{ "springgreen", 0x00FF7FFF }, .{ "steelblue", 0x4682B4FF },
    .{ "tan", 0xD2B48CFF }, .{ "thistle", 0xD8BFD8FF }, .{ "tomato", 0xFF6347FF },
    .{ "turquoise", 0x40E0D0FF }, .{ "violet", 0xEE82EEFF }, .{ "wheat", 0xF5DEB3FF },
    .{ "whitesmoke", 0xF5F5F5FF }, .{ "yellowgreen", 0x9ACD32FF },
};

pub const Context = struct {
    ast: Ast,
    source_code: SourceCode,
    state: State,
    /// Viewport width in CSS px (for vw units). 0 = unknown.
    viewport_width_px: f32 = 800.0,
    /// Viewport height in CSS px (for vh units). 0 = unknown.
    viewport_height_px: f32 = 600.0,
    /// Computed font-size in px for em resolution. Defaults to initial (16px).
    font_size_px: f32 = 16.0,
    /// Where math functions that do not fold are stored; without it they are
    /// not accepted.
    env: ?*Environment = null,
    /// While the components of a relative color are parsed: its channel keywords
    /// and their values (CSS Color 5 §4.2).
    channels: []const SourceCode.KV(f32) = &.{},

    pub const State = struct {
        mode: Mode,
        sequence: Ast.Sequence,

        pub const Mode = enum {
            /// For parsing a general sequence of Ast nodes.
            normal,
            /// For parsing CSS declarations.
            decl,
            /// For parsing comma-separated lists within a CSS declaration.
            decl_list,
        };
    };

    pub fn init(ast: Ast, source_code: SourceCode) Context {
        return .{
            .ast = ast,
            .source_code = source_code,
            .state = undefined,
        };
    }


    /// Sets `sequence` as the current node sequence to iterate over.
    pub fn initSequence(ctx: *Context, sequence: Ast.Sequence) void {
        ctx.state = .{
            .mode = .normal,
            .sequence = sequence,
        };
    }

    /// Sets the children of `declaration_index` as the current node sequence to iterate over.
    pub fn initDecl(ctx: *Context, declaration_index: Ast.Index) void {
        switch (declaration_index.tag(ctx.ast)) {
            .declaration_normal, .declaration_important => {},
            else => unreachable,
        }
        ctx.state = .{
            .mode = .decl,
            .sequence = declaration_index.children(ctx.ast),
        };
    }

    /// Sets the children of `declaration_index` as the current node sequence to iterate over.
    /// In addition, it treats the sequence as a comma-separated list.
    /// A return value of `null` represents a parse error.
    pub fn initDeclList(ctx: *Context, declaration_index: Ast.Index) ?void {
        switch (declaration_index.tag(ctx.ast)) {
            .declaration_normal, .declaration_important => {},
            else => unreachable,
        }
        ctx.state = .{
            .mode = .decl_list,
            .sequence = declaration_index.children(ctx.ast),
        };
        return ctx.beginList();
    }

    pub const Item = struct {
        index: Ast.Index,
        tag: Component.Tag,
    };

    fn rawNext(ctx: *Context) ?Item {
        const index = ctx.state.sequence.nextSkipSpaces(ctx.ast) orelse return null;
        const tag = index.tag(ctx.ast);
        return .{ .index = index, .tag = tag };
    }

    /// Returns the next item in the current sequence or list item.
    pub fn next(ctx: *Context) ?Item {
        switch (ctx.state.mode) {
            .normal => return ctx.rawNext(),
            .decl => return ctx.rawNext(),
            .decl_list => {
                const item = ctx.rawNext() orelse return null;
                if (item.tag == .token_comma) {
                    ctx.state.sequence.reset(item.index);
                    return null;
                } else {
                    return item;
                }
            },
        }
    }

    /// Checks if the current sequence or list item is empty.
    pub fn empty(ctx: *Context) bool {
        switch (ctx.state.mode) {
            .normal => return ctx.state.sequence.emptySkipSpaces(ctx.ast),
            .decl => return ctx.state.sequence.emptySkipSpaces(ctx.ast),
            .decl_list => {
                const item = ctx.rawNext() orelse return true;
                ctx.state.sequence.reset(item.index);
                return item.tag == .token_comma;
            },
        }
    }

    /// Save the current point in the current sequence or list item.
    pub fn savePoint(ctx: *Context) Ast.Index {
        return ctx.state.sequence.start;
    }

    pub fn resetPoint(ctx: *Context, save_point: Ast.Index) void {
        ctx.state.sequence.reset(save_point);
    }

    /// Sets the children of the Ast node `index` as the current node sequence to iterate over.
    pub fn enterSequence(ctx: *Context, index: Ast.Index) State {
        const new_state: State = .{
            .sequence = index.children(ctx.ast),
            .mode = switch (ctx.state.mode) {
                .normal => .normal,
                .decl, .decl_list => .decl,
            },
        };
        defer ctx.state = new_state;
        return ctx.state;
    }

    pub fn resetState(ctx: *Context, previous_state: State) void {
        ctx.state = previous_state;
    }

    /// Checks for the beginning of a valid comma-separated list.
    /// A return value of `null` represents a parse error.
    fn beginList(ctx: *Context) ?void {
        ctx.assertIsList();
        const item = ctx.rawNext() orelse return;
        ctx.state.sequence.reset(item.index);
        if (item.tag == .token_comma) {
            return null; // Leading comma
        }
    }

    /// Checks that a list item in a comma-separated list has been fully consumed, and
    /// advances to the next list item.
    /// A return value of `null` represents a parse error.
    pub fn endListItem(ctx: *Context) ?void {
        ctx.assertIsList();
        const comma = ctx.rawNext() orelse return;
        if (comma.tag != .token_comma) return null; // List item not fully consumed
        const item = ctx.rawNext() orelse return null; // Trailing comma
        ctx.state.sequence.reset(item.index);
        if (item.tag == .token_comma) return null; // Two commas in a row
    }

    /// Checks for the presence of a next list item in a comma-separated list.
    /// A return value of `null` represents the end of the list.
    pub fn nextListItem(ctx: *Context) ?void {
        ctx.assertIsList();
        const item = ctx.rawNext() orelse return null;
        ctx.state.sequence.reset(item.index);
    }

    fn assertIsList(ctx: *const Context) void {
        switch (ctx.state.mode) {
            .normal, .decl => unreachable,
            .decl_list => {},
        }
    }
};

/// Stores the source locations of URLs found within the most recently parsed `Ast`.
// TODO: Deduplicate identical URLs.
pub const Urls = struct {
    start_id: ?UrlId.Int,
    descriptions: std.MultiArrayList(Description),

    const UrlId = Environment.UrlId;

    pub const Description = struct {
        type: Type,
        src_loc: SourceLocation,
    };

    pub const Type = enum {
        background_image,
        /// `fill` / `stroke` (SVG 2 §13.2): a paint server reference.
        svg_paint,
    };

    pub const SourceLocation = union(enum) {
        /// The location of a `token_url` Ast node.
        url_token: SourceCode.Location,
        /// The location of a `token_string` Ast node.
        string_token: SourceCode.Location,
    };

    pub fn init(env: *const Environment) Urls {
        return .{
            .start_id = env.next_url_id,
            .descriptions = .empty,
        };
    }

    pub fn deinit(urls: *Urls, allocator: Allocator) void {
        urls.descriptions.deinit(allocator);
    }

    fn nextId(urls: *const Urls) ?UrlId.Int {
        const start_id = urls.start_id orelse return null;
        const len = std.math.cast(UrlId.Int, urls.descriptions.len) orelse return null;
        const int = std.math.add(UrlId.Int, start_id, len) catch return null;
        return int;
    }

    pub fn commit(urls: *const Urls, env: *Environment) void {
        assert(urls.start_id == env.next_url_id);
        env.next_url_id = urls.nextId();
    }

    pub fn clear(urls: *Urls, env: *const Environment) void {
        urls.start_id = env.next_url_id;
        urls.descriptions.clearRetainingCapacity();
    }

    pub const Iterator = struct {
        index: usize,
        urls: *const Urls,

        pub const Item = struct {
            id: UrlId,
            desc: Description,
        };

        pub fn next(it: *Iterator) ?Item {
            if (it.index == it.urls.descriptions.len) return null;
            defer it.index += 1;

            const id: UrlId = @enumFromInt(it.urls.start_id.? + it.index);
            const desc = it.urls.descriptions.get(it.index);
            return .{ .id = id, .desc = desc };
        }
    };

    /// Keep the text of every URL in `urls`, found in `source_code`, in the environment
    /// (`Environment.urlText`): a computed value holding one is serialized from it. Call
    /// before `commit`.
    pub fn recordTexts(urls: *const Urls, env: *Environment, source_code: SourceCode) void {
        var it = urls.iterator();
        while (it.next()) |item| {
            const text: []const u8 = switch (item.desc.src_loc) {
                .url_token => |loc| source_code.copyUrl(loc, .{ .allocator = env.allocator }) catch continue,
                .string_token => |loc| source_code.copyString(loc, .{ .allocator = env.allocator }) catch continue,
            };
            defer env.allocator.free(text);
            env.setUrlText(item.id, text) catch {};
        }
    }

    /// Returns an iterator over all URLs currently stored within `urls`.
    pub fn iterator(urls: *const Urls) Iterator {
        return .{ .index = 0, .urls = urls };
    }

    pub const Managed = struct {
        unmanaged: *Urls,
        allocator: Allocator,
        /// Where a value that outlives the declaration text is kept (gradients).
        env: *Environment,

        pub fn addUrl(urls: Managed, desc: Description) !UrlId {
            const int = urls.unmanaged.nextId() orelse return error.OutOfUrls;
            try urls.unmanaged.descriptions.append(urls.allocator, desc);
            return @enumFromInt(int);
        }

        pub fn save(urls: Managed) usize {
            return urls.unmanaged.descriptions.len;
        }

        pub fn reset(urls: Managed, previous_state: usize) void {
            urls.unmanaged.descriptions.shrinkRetainingCapacity(previous_state);
        }
    };

    pub fn toManaged(urls: *Urls, allocator: Allocator, env: *Environment) Managed {
        return .{ .unmanaged = urls, .allocator = allocator, .env = env };
    }
};

pub const background = @import("parse/background.zig");
pub const font_variant = @import("parse/font_variant.zig");

pub fn cssWideKeyword(ctx: *Context) ?types.CssWideKeyword {
    return keyword(ctx, types.CssWideKeyword, &.{
        .{ "initial", .initial },
        .{ "inherit", .inherit },
        .{ "unset", .unset },
    });
}

fn genericLength(ctx: *const Context, comptime Type: type, index: Ast.Index) ?Type {
    var children = index.children(ctx.ast);
    const unit_index = children.nextSkipSpaces(ctx.ast).?;

    const number = index.extra(ctx.ast).number orelse return null;
    const unit = unit_index.extra(ctx.ast).unit orelse return null;
    return switch (unit) {
        .px => .{ .px = number },
        // em resolves against the element's computed font-size at layout time
        // (for types that support deferred em; others convert eagerly).
        .em => if (@hasField(Type, "em")) .{ .em = number } else .{ .px = number * ctx.font_size_px },
        .rem => if (@hasField(Type, "rem")) .{ .rem = number } else .{ .px = number * 16.0 },
        else => if (zss.values.calc.Metric.ofUnit(unit)) |m| return metricLength(ctx, Type, m, number) else .{ .px = absLength(ctx, unit, number) orelse return null },
    };
}

/// A length in `ex`, `cap`, `ch`, `ic`, `lh` or a root variant (CSS Values 4 §6.1.1): a
/// math-function value of one term, computed against the element's font metrics. A type
/// that takes no math function takes none of these units.
fn metricLength(ctx: *const Context, comptime Type: type, metric: zss.values.calc.Metric, number: f32) ?Type {
    if (!@hasField(Type, "calc")) return null;
    const env = ctx.env orelse return null;
    var linear: zss.values.calc.Linear = .{};
    linear.metric[@intFromEnum(metric)] = number;
    env.calc.ensureMetricsStore(env.allocator) catch return null;
    const id = env.calc.addLinear(env.allocator, linear) catch return null;
    return .{ .calc = .{ .id = id, .font_size = 0, .root_font_size = 0, .metrics = .pending } };
}

fn genericPercentage(ctx: *const Context, comptime Type: type, index: Ast.Index) ?Type {
    const value = index.extra(ctx.ast).number orelse return null;
    return .{ .percentage = percentageOf(@FieldType(Type, "percentage"), value) };
}

/// A percentage token's number (as written) as the payload type `P`: a
/// `types.Percentage` keeps the number, an `f32` is the fraction.
fn percentageOf(comptime P: type, number: f32) P {
    return if (P == types.Percentage) .{ .number = number } else number / 100.0;
}

pub fn identifier(ctx: *Context) ?Location {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_ident) return item.index.location(ctx.ast);

    ctx.resetPoint(item.index);
    return null;
}

pub fn keyword(ctx: *Context, comptime Type: type, kvs: []const SourceCode.KV(Type)) ?Type {
    const save_point = ctx.savePoint();
    const ident = identifier(ctx) orelse return null;
    if (ctx.source_code.mapIdentifierValue(ident, Type, kvs)) |result| {
        return result;
    } else {
        ctx.resetPoint(save_point);
        return null;
    }
}

pub fn boxOrient(ctx: *Context) ?types.BoxOrient {
    return keyword(ctx, types.BoxOrient, &.{
        .{ "horizontal", .horizontal },
        .{ "vertical", .vertical },
        .{ "inline-axis", .horizontal },
        .{ "block-axis", .vertical },
    });
}

pub fn boxDirection(ctx: *Context) ?types.BoxDirection {
    return keyword(ctx, types.BoxDirection, &.{ .{ "normal", .normal }, .{ "reverse", .reverse } });
}

pub fn boxPack(ctx: *Context) ?types.BoxPack {
    return keyword(ctx, types.BoxPack, &.{ .{ "start", .start }, .{ "end", .end }, .{ "center", .center }, .{ "justify", .justify } });
}

pub fn boxAlign(ctx: *Context) ?types.BoxAlign {
    return keyword(ctx, types.BoxAlign, &.{ .{ "stretch", .stretch }, .{ "start", .start }, .{ "end", .end }, .{ "center", .center }, .{ "baseline", .baseline } });
}

/// `-webkit-box-flex: <number>`: any number, negative ones too (Chromium accepts and
/// computes `-1`).
pub fn boxFlex(ctx: *Context) ?f32 {
    const item = ctx.next() orelse return null;
    const value: ?f32 = switch (item.tag) {
        .token_integer => if (item.index.extra(ctx.ast).integer) |i| @as(f32, @floatFromInt(i)) else null,
        .token_number => item.index.extra(ctx.ast).number,
        else => null,
    };
    return value orelse {
        ctx.resetPoint(item.index);
        return null;
    };
}

/// `-webkit-box-ordinal-group: <integer [1,∞]>` (Chromium: 0 is invalid).
pub fn boxOrdinalGroup(ctx: *Context) ?u32 {
    const save = ctx.savePoint();
    const n = integer(ctx) orelse return null;
    if (n < 1) {
        ctx.resetPoint(save);
        return null;
    }
    return @intCast(n);
}

/// `none | <integer [1,∞]>`: zero and negative integers are invalid (CSS Overflow 4
/// §5.2).
pub fn lineClamp(ctx: *Context) ?types.LineClamp {
    if (keyword(ctx, enum { none }, &.{.{ "none", .none }})) |_| return .none;
    const save = ctx.savePoint();
    const n = integerValue(ctx) orelse return null;
    if (n < 1) {
        ctx.resetPoint(save);
        return null;
    }
    return @enumFromInt(@as(u32, @intCast(n)));
}

pub fn integer(ctx: *Context) ?i32 {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_integer) {
        if (item.index.extra(ctx.ast).integer) |value| return value;
    }

    ctx.resetPoint(item.index);
    return null;
}

/// An <integer>: an integer token, or a math function that resolves to a number,
/// rounded to the nearest integer, a half toward +∞ (CSS Values 4 §10.9).
pub fn integerValue(ctx: *Context) ?i32 {
    if (integer(ctx)) |i| return i;
    const item = ctx.next() orelse return null;
    ctx.resetPoint(item.index);
    if (item.tag != .function) return null;
    const n: f64 = numberValue(ctx) orelse return null;
    if (std.math.isNan(n)) return null;
    const rounded: f64 = @floor(n + 0.5);
    if (rounded <= -2147483648.0) return std.math.minInt(i32);
    if (rounded >= 2147483647.0) return std.math.maxInt(i32);
    return @as(i32, @intFromFloat(rounded));
}

// Spec: CSS 2.2
// <length>
/// A length in an absolute or viewport unit, in px.
/// The px of an absolute or viewport length; null for a font-relative unit.
fn absLength(ctx: *const Context, unit: zss.syntax.Token.Unit, number: f32) ?f32 {
    return zss.values.calc.absoluteLengthPx(unit, number, ctx.viewport_width_px, ctx.viewport_height_px);
}

pub fn length(ctx: *Context, comptime Type: type) ?Type {
    const item = ctx.next() orelse return null;
    if (item.tag == .function) {
        if (mathFunction(ctx, Type, item.index, false)) |result| return result;
    }
    if (item.tag == .token_dimension) {
        if (genericLength(ctx, Type, item.index)) |result| return result;
    }
    // CSS spec: unitless 0 is valid for lengths.
    if (item.tag == .token_integer) {
        if (item.index.extra(ctx.ast).integer) |i| {
            if (i == 0) return .{ .px = 0 };
        }
    }

    ctx.resetPoint(item.index);
    return null;
}

// Spec: CSS 2.2
// <percentage>
pub fn percentage(ctx: *Context, comptime Type: type) ?Type {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_percentage) {
        if (genericPercentage(ctx, Type, item.index)) |value| return value;
    }

    ctx.resetPoint(item.index);
    return null;
}

// Spec: CSS 2.2
// <length> | <percentage>
pub fn lengthPercentage(ctx: *Context, comptime Type: type) ?Type {
    return mathLengthPercentage(ctx, Type) orelse length(ctx, Type) orelse percentage(ctx, Type);
}

/// A math function (CSS Values 4 §10) as a <length-percentage> of `Type`.
fn mathLengthPercentage(ctx: *Context, comptime Type: type) ?Type {
    const item = ctx.next() orelse return null;
    if (item.tag == .function) {
        if (mathFunction(ctx, Type, item.index, true)) |result| return result;
    }
    ctx.resetPoint(item.index);
    return null;
}

/// calc()/min()/max()/clamp() at `index` as a value of `Type`: a plain
/// px/em/percentage when it folds to one, else `.calc` (if `Type` has it).
fn mathFunction(ctx: *Context, comptime Type: type, index: Ast.Index, percentages: bool) ?Type {
    if (!zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, index)) return null;
    const env = ctx.env orelse return null;
    const value = (zss.values.calc.parseLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, index, .{
        .percentages = percentages and @hasField(Type, "percentage"),
        .viewport_width_px = ctx.viewport_width_px,
        .viewport_height_px = ctx.viewport_height_px,
    }) catch return null) orelse return null;
    switch (value) {
        .linear => |l| if (!l.hasMetrics()) {
            if (l.em == 0 and l.rem == 0 and l.percentage == 0) return .{ .px = zss.values.calc.clampPx(l.px) };
            if (l.px == 0 and l.rem == 0 and l.percentage == 0) {
                if (@hasField(Type, "em")) return .{ .em = l.em };
                return .{ .px = l.em * ctx.font_size_px };
            }
            if (l.px == 0 and l.em == 0 and l.percentage == 0) {
                if (@hasField(Type, "rem")) return .{ .rem = l.rem };
                return .{ .px = l.rem * 16.0 };
            }
            if (@hasField(Type, "percentage") and l.px == 0 and l.em == 0 and l.rem == 0) return .{ .percentage = percentageOf(@FieldType(Type, "percentage"), l.percentage) };
        },
        .node => {},
    }
    if (!@hasField(Type, "calc")) return null;
    const id = switch (value) {
        .node => |id| id,
        .linear => |l| env.calc.addLinear(env.allocator, l) catch return null,
    };
    const metrics: zss.values.calc.MetricsRef = if (env.calc.hasMetrics(id)) .pending else .none;
    if (metrics == .pending) env.calc.ensureMetricsStore(env.allocator) catch return null;
    return .{ .calc = .{ .id = id, .font_size = 0, .root_font_size = 0, .metrics = metrics } };
}

// Spec: CSS 2.2
// <length> | <percentage> | auto
pub fn lengthPercentageAuto(ctx: *Context, comptime Type: type) ?Type {
    return mathLengthPercentage(ctx, Type) orelse length(ctx, Type) orelse percentage(ctx, Type) orelse keyword(ctx, Type, &.{.{ "auto", .auto }});
}

// Spec: CSS 2.2
// <length> | <percentage> | none
pub fn lengthPercentageNone(ctx: *Context, comptime Type: type) ?Type {
    return mathLengthPercentage(ctx, Type) orelse length(ctx, Type) orelse percentage(ctx, Type) orelse keyword(ctx, Type, &.{.{ "none", .none }});
}

/// <length-percentage [0,∞]> and its `auto` / `none` forms (CSS 2.1 §8.4
/// padding, §10.2/§10.4/§10.5/§10.7 sizes; CSS Values 4 §2.4 ranges): a
/// negative <length> or <percentage> is invalid, so the declaration is
/// dropped. A math function is valid whatever it evaluates to — its result
/// is clamped to the range (CSS Values 4 §10.12).
pub fn nonNegativeLengthPercentage(ctx: *Context, comptime Type: type) ?Type {
    if (mathLengthPercentage(ctx, Type)) |value| return clampFolded(Type, value);
    return nonNegativeLiteral(ctx, Type);
}

pub fn nonNegativeLengthPercentageAuto(ctx: *Context, comptime Type: type) ?Type {
    if (mathLengthPercentage(ctx, Type)) |value| return clampFolded(Type, value);
    return nonNegativeLiteral(ctx, Type) orelse keyword(ctx, Type, &.{.{ "auto", .auto }});
}

pub fn nonNegativeLengthPercentageNone(ctx: *Context, comptime Type: type) ?Type {
    if (mathLengthPercentage(ctx, Type)) |value| return clampFolded(Type, value);
    return nonNegativeLiteral(ctx, Type) orelse keyword(ctx, Type, &.{.{ "none", .none }});
}

/// The keywords of `<box-size>` (CSS Sizing 3 §3.2): `stretch | min-content |
/// max-content | fit-content`. `fit-content()`, `contain` and `calc-size()` (CSS
/// Sizing 4 §3.2) are not implemented: they do not parse.
///
/// The `-webkit-` names are no part of a specification: they are Blink's legacy
/// names of the same keywords (`-webkit-fill-available` of `stretch`), parsed to
/// them, and what style sheets written before the unprefixed ones still carry.
fn boxSizeKeyword(ctx: *Context, comptime Type: type) ?Type {
    return keyword(ctx, Type, &.{
        .{ "min-content", .min_content },
        .{ "max-content", .max_content },
        .{ "fit-content", .fit_content },
        .{ "stretch", .stretch },
        .{ "-webkit-min-content", .min_content },
        .{ "-webkit-max-content", .max_content },
        .{ "-webkit-fit-content", .fit_content },
        .{ "-webkit-fill-available", .stretch },
    });
}

/// `auto | <box-size>`: `width`, `height`, `min-width`, `min-height` (CSS Sizing 3
/// §3.1.1, §3.1.2).
pub fn boxSize(ctx: *Context) ?types.Size {
    return nonNegativeLengthPercentageAuto(ctx, types.Size) orelse boxSizeKeyword(ctx, types.Size);
}

/// `none | <box-size>`: `max-width`, `max-height` (CSS Sizing 3 §3.1.3).
pub fn maxBoxSize(ctx: *Context) ?types.MaxSize {
    return nonNegativeLengthPercentageNone(ctx, types.MaxSize) orelse boxSizeKeyword(ctx, types.MaxSize);
}

/// A math function folded to a plain length or percentage is its computed
/// value: clamped to [0,∞] (CSS Values 4 §10.12). One left as `.calc` is
/// clamped where layout resolves it.
fn clampFolded(comptime Type: type, value: Type) Type {
    return switch (value) {
        inline else => |payload, tag| if (@TypeOf(payload) == f32)
            @unionInit(Type, @tagName(tag), @max(payload, 0))
        else if (@TypeOf(payload) == types.Percentage)
            @unionInit(Type, @tagName(tag), types.Percentage{ .number = @max(payload.number, 0) })
        else
            value,
    };
}

/// A <length> or <percentage>, or null — leaving it unconsumed, so the
/// declaration fails — if it is negative (any px / em / percentage payload).
fn nonNegativeLiteral(ctx: *Context, comptime Type: type) ?Type {
    const save = ctx.savePoint();
    const value = length(ctx, Type) orelse percentage(ctx, Type) orelse return null;
    const negative = switch (value) {
        inline else => |payload| if (@TypeOf(payload) == f32)
            payload < 0
        else if (@TypeOf(payload) == types.Percentage)
            payload.number < 0
        else
            false,
    };
    if (!negative) return value;
    ctx.resetPoint(save);
    return null;
}

pub fn string(ctx: *Context) ?Location {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_string) {
        return item.index.location(ctx.ast);
    }

    ctx.resetPoint(item.index);
    return null;
}

pub fn hash(ctx: *Context) ?Location {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_hash_id, .token_hash_unrestricted => return item.index.location(ctx.ast),
        else => {},
    }
    ctx.resetPoint(item.index);
    return null;
}

/// The RRGGBBAA value of a CSS named color (ASCII case-insensitive), for
/// hosts implementing HTML's "rules for parsing a legacy colour value".
pub fn namedColorRgba(name: []const u8) ?u32 {
    for (namedColorKVs) |kv| {
        if (std.ascii.eqlIgnoreCase(kv[0], name)) return kv[1];
    }
    return null;
}

/// Spec: CSS Color Level 4
/// Syntax: <color> = <color-base> | currentColor | <system-color>
///         <color-base> = <hex-color> | <color-function> | <named-color> | transparent
pub fn color(ctx: *Context) ?types.Color {
    // Check for CSS keywords first (currentColor, transparent)
    if (keyword(ctx, types.Color, &.{
        .{ "currentColor", .current_color },
        .{ "transparent", .transparent },
    })) |value| {
        return value;
    }
    
    // Check for CSS named colors (red, blue, green, etc.)
    const before_ident = ctx.savePoint();
    if (identifier(ctx)) |ident| {
        if (ctx.source_code.mapIdentifierValue(ident, u32, &namedColorKVs)) |rgba| {
            return .{ .rgba = rgba };
        }
        ctx.resetPoint(before_ident);
    }
    
    // Check for hex colors (#rgb, #rrggbb, etc.)
    if (hash(ctx)) |location| blk: {
        var digits: @Vector(8, u8) = undefined;
        const len = len: {
            var iterator = ctx.source_code.hashIdTokenIterator(location);
            var index: u4 = 0;
            while (iterator.next()) |codepoint| : (index += 1) {
                if (index == 8) break :blk;
                digits[index] = zss.unicode.hexDigitToNumber(codepoint) catch break :blk;
            }
            break :len index;
        };

        const rgba_vec: @Vector(4, u8) = sw: switch (len) {
            3 => {
                digits[3] = 0xF;
                continue :sw 4;
            },
            4 => {
                const vec = @shuffle(u8, digits, undefined, @Vector(4, i32){ 0, 1, 2, 3 });
                break :sw (vec << @splat(4)) | vec;
            },
            6 => {
                digits[6] = 0xF;
                digits[7] = 0xF;
                continue :sw 8;
            },
            8 => {
                const high = @shuffle(u8, digits, undefined, @Vector(4, i32){ 0, 2, 4, 6 });
                const low = @shuffle(u8, digits, undefined, @Vector(4, i32){ 1, 3, 5, 7 });
                break :sw (high << @splat(4)) | low;
            },
            else => break :blk,
        };

        var rgba = std.mem.bytesToValue(u32, &@as([4]u8, rgba_vec));
        rgba = std.mem.bigToNative(u32, rgba);
        return .{ .rgba = rgba };
    }

    // Check for rgb()/rgba()/light-dark() function notation
    {
        const item = ctx.next() orelse return null;
        if (item.tag == .function) {
            const fn_loc = item.index.location(ctx.ast);

            // CSS Color 5: light-dark( <color>, <color> ) resolves against the
            // element's used color scheme. zss renders light mode (media.zig
            // hardcodes prefers-color-scheme: light), so the first argument is
            // the used value; the second is still parsed for validation so a
            // malformed call drops the declaration like Chrome does.
            if (ctx.source_code.mapIdentifierValue(fn_loc, void, &.{.{ "light-dark", {} }}) != null) {
                const state = ctx.enterSequence(item.index);
                defer ctx.resetState(state);

                const light = color(ctx) orelse return null;
                const comma = ctx.next() orelse return null;
                if (comma.tag != .token_comma) return null;
                _ = color(ctx) orelse return null;
                return light;
            }

            const modern = ctx.source_code.mapIdentifierValue(fn_loc, ModernColorFunction, &.{
                .{ "lab", .lab },
                .{ "lch", .lch },
                .{ "oklab", .oklab },
                .{ "oklch", .oklch },
                .{ "hwb", .hwb },
                .{ "color", .color },
                .{ "color-mix", .color_mix },
            });
            if (modern) |k| {
                const state = ctx.enterSequence(item.index);
                defer ctx.resetState(state);
                if (k != .color_mix) if (keyword(ctx, void, &.{.{ "from", {} }}) != null) {
                    const value = relativeColor(ctx, switch (k) {
                        .lab => .lab,
                        .lch => .lch,
                        .oklab => .oklab,
                        .oklch => .oklch,
                        .hwb => .hwb,
                        .color => .color,
                        .color_mix => unreachable,
                    }) orelse return null;
                    if (!ctx.empty()) return null;
                    return value;
                };
                const value = (if (k == .color_mix) colorMix(ctx) else modernColor(ctx, k)) orelse return null;
                if (!ctx.empty()) return null;
                return value;
            }

            const kind = ctx.source_code.mapIdentifierValue(fn_loc, enum { rgb, hsl }, &.{
                .{ "rgb", .rgb },
                .{ "rgba", .rgb },
                .{ "hsl", .hsl },
                .{ "hsla", .hsl },
            });
            if (kind) |k| {
                const state = ctx.enterSequence(item.index);
                defer ctx.resetState(state);
                if (keyword(ctx, void, &.{.{ "from", {} }}) != null) {
                    const value = relativeColor(ctx, if (k == .hsl) .hsl else .rgb) orelse return null;
                    if (!ctx.empty()) return null;
                    return value;
                }
                if (colorFunction(ctx, k == .hsl)) |rgba| return .{ .rgba = rgba };
                return null;
            }
        }
        ctx.resetPoint(item.index);
    }

    return null;
}

const ModernColorFunction = enum { lab, lch, oklab, oklch, hwb, color, color_mix };

/// A component of a CSS Color 4 function: a number, a percentage (as written: 50
/// for `50%`), an angle in degrees, or `none`. A math function is taken when it
/// comes to a number or an angle.
const Channel = union(enum) { number: f64, percentage: f64, degrees: f64, none };

fn channel(ctx: *Context) ?Channel {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_integer => return .{ .number = @floatFromInt(item.index.extra(ctx.ast).integer orelse return null) },
        .token_number => return .{ .number = item.index.extra(ctx.ast).number orelse return null },
        .token_percentage => return .{ .percentage = item.index.extra(ctx.ast).number orelse return null },
        .token_dimension => {
            ctx.resetPoint(item.index);
            return .{ .degrees = angle(ctx) orelse return null };
        },
        .token_ident => {
            const location = item.index.location(ctx.ast);
            if (ctx.source_code.mapIdentifierValue(location, void, &.{.{ "none", {} }}) != null) return .none;
            // A channel keyword of a relative color: its <number>, or `none`.
            if (ctx.source_code.mapIdentifierValue(location, f32, ctx.channels)) |v| return if (std.math.isNan(v)) .none else .{ .number = v };
        },
        .function => if (zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, item.index)) if (ctx.env) |env| {
            const options: zss.values.calc.Options = .{ .percentages = false, .viewport_width_px = ctx.viewport_width_px, .viewport_height_px = ctx.viewport_height_px, .channels = ctx.channels };
            if (zss.values.calc.parseNumberOrLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index, options) catch null) |v| switch (v) {
                .number => |n| return .{ .number = n },
                .length => {},
            };
            // A <percentage> math function (`calc(50%)`): a linear value of percentages only.
            var pct_options = options;
            pct_options.percentages = true;
            if (zss.values.calc.parseNumberOrLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index, pct_options) catch null) |v| switch (v) {
                .length => |len| if (len == .linear) {
                    var only = len.linear;
                    const pct = only.percentage;
                    only.percentage = 0;
                    if (only.isZero()) return .{ .percentage = pct };
                },
                .number => {},
            };
            if (zss.values.calc.parseAngleWith(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index, ctx.channels) catch null) |d| return .{ .degrees = d };
        },
        else => {},
    }
    ctx.resetPoint(item.index);
    return null;
}

/// A component: a number, or a percentage of `full` (CSS Color 4 §8–§10 give each
/// component's 100%), or `none` (NaN). No angle.
fn component(ch: Channel, full: f64) ?f64 {
    return switch (ch) {
        .number => |n| n,
        .percentage => |p| p / 100 * full,
        .none => std.math.nan(f64),
        .degrees => null,
    };
}

/// A <hue>: a number of degrees or an angle, or `none`.
fn hueComponent(ch: Channel) ?f64 {
    return switch (ch) {
        .number, .degrees => |d| d,
        .none => std.math.nan(f64),
        .percentage => null,
    };
}

fn clampMissing(v: f64, min: f64, max: f64) f64 {
    return if (std.math.isNan(v)) v else std.math.clamp(v, min, max);
}

/// `/ <alpha-value>`, if there is one: a number or a percentage, clamped to [0, 1],
/// or `none`. Null for anything else after the components.
fn colorAlpha(ctx: *Context) ?f64 {
    const sep = ctx.next() orelse return 1.0;
    const is_slash = sep.tag == .token_delim and ctx.source_code.text[@intFromEnum(sep.index.location(ctx.ast))] == '/';
    if (!is_slash) return null;
    const ch = channel(ctx) orelse return null;
    const a = component(ch, 1) orelse return null;
    return clampMissing(a, 0, 1);
}

/// The value of a color that keeps its space: interned when the parse has an
/// environment, else (a validity check) its sRGB value.
fn floatColor(ctx: *Context, f: zss.values.color.Float) ?types.Color {
    const env = ctx.env orelse return .{ .rgba = f.toRgba8() };
    return .{ .float = env.internFloatColor(f) catch return null };
}

/// CSS Color 4 §8 `lab()` / `lch()`, §9 `oklab()` / `oklch()`, §7.2 `hwb()`, §10
/// `color()`: the arguments of the function (space syntax only).
fn modernColor(ctx: *Context, kind: ModernColorFunction) ?types.Color {
    const Space = zss.values.color.Space;
    var space: Space = switch (kind) {
        .lab => .lab,
        .lch => .lch,
        .oklab => .oklab,
        .oklch => .oklch,
        .hwb => .hwb,
        .color => .srgb,
        .color_mix => unreachable,
    };
    if (kind == .color) {
        const ident = identifier(ctx) orelse return null;
        space = ctx.source_code.mapIdentifierValue(ident, Space, &Space.names) orelse return null;
    }
    var ch: [3]Channel = undefined;
    for (&ch) |*c| c.* = channel(ctx) orelse return null;
    const alpha = colorAlpha(ctx) orelse return null;
    var v: [3]f64 = undefined;
    switch (kind) {
        .lab, .oklab => {
            const l_full: f64 = if (kind == .lab) 100 else 1;
            const ab_full: f64 = if (kind == .lab) 125 else 0.4;
            v[0] = clampMissing(component(ch[0], l_full) orelse return null, 0, l_full);
            v[1] = component(ch[1], ab_full) orelse return null;
            v[2] = component(ch[2], ab_full) orelse return null;
        },
        .lch, .oklch => {
            const l_full: f64 = if (kind == .lch) 100 else 1;
            const c_full: f64 = if (kind == .lch) 150 else 0.4;
            v[0] = clampMissing(component(ch[0], l_full) orelse return null, 0, l_full);
            v[1] = clampMissing(component(ch[1], c_full) orelse return null, 0, std.math.inf(f64));
            v[2] = hueComponent(ch[2]) orelse return null;
        },
        .hwb => {
            v[0] = hueComponent(ch[0]) orelse return null;
            v[1] = component(ch[1], 100) orelse return null;
            v[2] = component(ch[2], 100) orelse return null;
        },
        .color => for (0..3) |i| {
            v[i] = component(ch[i], 1) orelse return null;
        },
        .color_mix => unreachable,
    }
    var f: zss.values.color.Float = .{ .space = space, .c = undefined, .alpha = @floatCast(alpha) };
    for (0..3) |i| f.c[i] = @floatCast(v[i]);
    // hwb() is a legacy sRGB color: its computed value is rgb() (CSS Color 4 §7.2;
    // a missing component is zero).
    if (kind == .hwb) {
        for (&f.c) |*c| if (std.math.isNan(c.*)) {
            c.* = 0;
        };
        if (std.math.isNan(f.alpha)) f.alpha = 0;
        return .{ .rgba = f.toRgba8() };
    }
    return floatColor(ctx, f);
}

/// The origin of a relative color. An `rgb()` / `hsl()` keeps its exact value
/// (Chromium measured: `rgb(from hsl(120 100% 25%) r g b)` has g = 0.5, not 128/255).
/// Null for an origin known only at used-value time (`currentcolor`, a `color-mix()`
/// with it): not done.
fn originColor(ctx: *Context) ?zss.values.color.Float {
    const save = ctx.savePoint();
    if (ctx.next()) |item| if (item.tag == .function) {
        const kind = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), bool, &.{
            .{ "rgb", false }, .{ "rgba", false }, .{ "hsl", true }, .{ "hsla", true },
        });
        if (kind) |is_hsl| {
            const state = ctx.enterSequence(item.index);
            const relative = keyword(ctx, void, &.{.{ "from", {} }}) != null;
            ctx.resetState(state);
            if (!relative) {
                const inner = ctx.enterSequence(item.index);
                defer ctx.resetState(inner);
                return legacyColor(ctx, is_hsl);
            }
        }
    };
    ctx.resetPoint(save);
    return switch (color(ctx) orelse return null) {
        .current_color, .mix => null,
        else => |c| c.toFloat(undefined),
    };
}

const RelativeFunction = enum { rgb, hsl, hwb, lab, lch, oklab, oklch, color };

/// A hue as the relative color syntax gives it: in [0, 360) (CSS Color 5 §4.2), or
/// missing.
fn normalizedHue(h: f64) f64 {
    if (std.math.isNan(h) or std.math.isInf(h)) return h;
    return @mod(h, 360.0);
}

/// CSS Color 5 §4 relative colors: the arguments of `kind` after `from`:
///   <color> <component>{3} [ / <alpha> ]?    (`color()`: <color> <space> <component>{3} ...)
/// The origin is converted to the function's space (§4.1: the relative color
/// processing space); its components and alpha are bound to the channel keywords
/// (§4.3–§4.9, §5.1) as <number>s — a percentage resolved, a hue in degrees —, usable
/// alone or in math functions. Components are not clamped to their reference ranges
/// (§4.1), lightness and chroma are clamped as in the absolute syntax and a hue taken
/// mod 360 (Chromium measured); the alpha, the origin's when omitted, is clamped to
/// [0, 1]. `rgb()`, `hsl()` and `hwb()` give an sRGB color that keeps its space
/// (`color(srgb …)`: out-of-range values are kept). Not done: an origin known only at
/// used-value time (`currentcolor`, a `color-mix()` with it): the value is invalid.
fn relativeColor(ctx: *Context, kind: RelativeFunction) ?types.Color {
    const Space = zss.values.color.Space;
    // The origin's own channel keywords are its own (a relative origin binds them anew).
    const outer = ctx.channels;
    ctx.channels = &.{};
    const origin_value = originColor(ctx);
    ctx.channels = outer;
    const origin = origin_value orelse return null;
    const space: Space = switch (kind) {
        .rgb, .hsl, .hwb => if (kind == .rgb) .srgb else if (kind == .hsl) .hsl else .hwb,
        .lab => .lab,
        .lch => .lch,
        .oklab => .oklab,
        .oklch => .oklch,
        .color => blk: {
            const ident = identifier(ctx) orelse return null;
            break :blk ctx.source_code.mapIdentifierValue(ident, Space, &Space.names) orelse return null;
        },
    };
    const conv = zss.values.color.convert(origin, space);
    // The channel keywords (§4.3–§4.9, §5.1), in the order of the components.
    const names: [3][]const u8 = switch (kind) {
        .rgb => .{ "r", "g", "b" },
        .hsl => .{ "h", "s", "l" },
        .hwb => .{ "h", "w", "b" },
        .lab, .oklab => .{ "l", "a", "b" },
        .lch, .oklch => .{ "l", "c", "h" },
        .color => if (space == .xyz_d50 or space == .xyz_d65) .{ "x", "y", "z" } else .{ "r", "g", "b" },
    };
    var bindings: [4]SourceCode.KV(f32) = undefined;
    for (0..3) |i| {
        var v: f32 = conv.c[i];
        if (kind == .rgb) v *= 255;
        if (space.hueIndex()) |hi| if (hi == i) {
            v = @floatCast(normalizedHue(v));
        };
        bindings[i] = .{ names[i], v };
    }
    bindings[3] = .{ "alpha", conv.alpha };

    ctx.channels = &bindings;
    defer ctx.channels = outer;
    var ch: [3]Channel = undefined;
    for (&ch) |*c| c.* = channel(ctx) orelse return null;
    // `/ <alpha-value>`, else the origin's alpha (§4.1).
    var alpha: f64 = conv.alpha;
    if (ctx.next()) |sep| {
        const is_slash = sep.tag == .token_delim and ctx.source_code.text[@intFromEnum(sep.index.location(ctx.ast))] == '/';
        if (!is_slash) return null;
        alpha = component(channel(ctx) orelse return null, 1) orelse return null;
    }
    alpha = clampMissing(alpha, 0, 1);

    var v: [3]f64 = undefined;
    switch (kind) {
        .rgb => for (0..3) |i| {
            v[i] = (component(ch[i], 255) orelse return null) / 255;
        },
        .hsl, .hwb => {
            v[0] = hueComponent(ch[0]) orelse return null;
            v[1] = component(ch[1], 100) orelse return null;
            v[2] = component(ch[2], 100) orelse return null;
        },
        .lab, .oklab => {
            const l_full: f64 = if (kind == .lab) 100 else 1;
            const ab_full: f64 = if (kind == .lab) 125 else 0.4;
            v[0] = clampMissing(component(ch[0], l_full) orelse return null, 0, l_full);
            v[1] = component(ch[1], ab_full) orelse return null;
            v[2] = component(ch[2], ab_full) orelse return null;
        },
        .lch, .oklch => {
            const l_full: f64 = if (kind == .lch) 100 else 1;
            const c_full: f64 = if (kind == .lch) 150 else 0.4;
            v[0] = clampMissing(component(ch[0], l_full) orelse return null, 0, l_full);
            v[1] = clampMissing(component(ch[1], c_full) orelse return null, 0, std.math.inf(f64));
            v[2] = normalizedHue(hueComponent(ch[2]) orelse return null);
        },
        .color => for (0..3) |i| {
            v[i] = component(ch[i], 1) orelse return null;
        },
    }
    var f: zss.values.color.Float = .{ .space = space, .c = undefined, .alpha = @floatCast(alpha) };
    for (0..3) |i| f.c[i] = @floatCast(v[i]);
    // hsl() and hwb() are sRGB colors (CSS Color 4 §7): the result is one.
    if (kind == .hsl or kind == .hwb) f = zss.values.color.convert(f, .srgb);
    return floatColor(ctx, f);
}

/// `<color> && <percentage [0,100]>?`
fn mixColor(ctx: *Context) ?struct { types.Color, ?f32 } {
    var weight: ?f32 = null;
    const p_item = ctx.next() orelse return null;
    if (p_item.tag == .token_percentage) {
        weight = p_item.index.extra(ctx.ast).number orelse return null;
    } else ctx.resetPoint(p_item.index);
    const c = color(ctx) orelse return null;
    if (weight == null) {
        const q = ctx.next();
        if (q != null and q.?.tag == .token_percentage) {
            weight = q.?.index.extra(ctx.ast).number orelse return null;
        } else if (q) |item| ctx.resetPoint(item.index);
    }
    if (weight) |p| if (p < 0 or p > 100) return null;
    return .{ c, weight };
}

/// A `<color-interpolation-method>` (CSS Color 4 §13.3):
///   in [ <rectangular-color-space> | <polar-color-space> <hue-interpolation-method>? ]
/// `absent` (nothing consumed) when it does not start with `in`.
pub const InterpolationMethod = union(enum) { absent, invalid, method: types.Gradient.Interpolation };

pub fn colorInterpolationMethod(ctx: *Context) InterpolationMethod {
    const Space = zss.values.color.Space;
    if (keyword(ctx, void, &.{.{ "in", {} }}) == null) return .absent;
    const ident = identifier(ctx) orelse return .invalid;
    const space = ctx.source_code.mapIdentifierValue(ident, Space, &(Space.names ++ [_]struct { []const u8, Space }{
        .{ "lab", .lab }, .{ "lch", .lch }, .{ "oklab", .oklab }, .{ "oklch", .oklch }, .{ "hsl", .hsl }, .{ "hwb", .hwb },
    })) orelse return .invalid;
    var hue: zss.values.color.HueMethod = .shorter;
    if (keyword(ctx, zss.values.color.HueMethod, &.{
        .{ "shorter", .shorter }, .{ "longer", .longer }, .{ "increasing", .increasing }, .{ "decreasing", .decreasing },
    })) |h| {
        // Only a polar space takes a hue method.
        if (space.hueIndex() == null) return .invalid;
        if (keyword(ctx, void, &.{.{ "hue", {} }}) == null) return .invalid;
        hue = h;
    }
    return .{ .method = .{ .space = space, .hue = hue } };
}

/// CSS Color 5 §3 `color-mix( [<color-interpolation-method> ,]? [<color> && <percentage [0,100]>?]#{2} )`:
/// mixed now when neither color is `currentcolor` (the computed value is the mixed
/// color, in the interpolation space — sRGB for hsl / hwb), else kept as a mix.
fn colorMix(ctx: *Context) ?types.Color {
    var space: zss.values.color.Space = .oklab;
    var hue: zss.values.color.HueMethod = .shorter;
    switch (colorInterpolationMethod(ctx)) {
        .absent => {},
        .invalid => return null,
        .method => |m| {
            space = m.space;
            hue = m.hue;
            const comma = ctx.next() orelse return null;
            if (comma.tag != .token_comma) return null;
        },
    }
    const a, const pa_given = mixColor(ctx) orelse return null;
    const comma = ctx.next() orelse return null;
    if (comma.tag != .token_comma) return null;
    const b, const pb_given = mixColor(ctx) orelse return null;
    // §3.1 percentage normalization.
    var pa: f32 = pa_given orelse if (pb_given) |pb| 100 - pb else 50;
    var pb: f32 = pb_given orelse 100 - pa;
    const sum = pa + pb;
    if (sum == 0) return null;
    const alpha_mult: f32 = if (sum < 100) sum / 100 else 1;
    pa /= sum;
    pb /= sum;
    const m: types.ColorMix = .{ .space = space, .hue = hue, .a = a, .pa = pa, .b = b, .pb = pb, .alpha_mult = alpha_mult };
    const deferred = (a == .current_color or a == .mix or b == .current_color or b == .mix);
    if (deferred) {
        const env = ctx.env orelse return .{ .rgba = m.resolve(.fromRgba8(0xff)).toRgba8() };
        return .{ .mix = env.internColorMix(m) catch return null };
    }
    return floatColor(ctx, m.resolve(.fromRgba8(0xff)));
}

/// An <angle> (CSS Values 4 §7.1), in degrees. Consumes nothing on failure.
pub fn angle(ctx: *Context) ?f32 {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_dimension) {
        var children = item.index.children(ctx.ast);
        if (children.nextSkipSpaces(ctx.ast)) |unit_index| {
            if (item.index.extra(ctx.ast).number) |number| {
                const factor: ?f32 = ctx.source_code.mapIdentifierValue(unit_index.location(ctx.ast), f32, &.{
                    .{ "deg", 1.0 },
                    .{ "grad", 0.9 },
                    .{ "rad", 180.0 / std.math.pi },
                    .{ "turn", 360.0 },
                });
                if (factor) |f| return number * f;
            }
        }
    }
    ctx.resetPoint(item.index);
    return null;
}

/// CSS Color 4 §5.1 `rgb()` / `rgba()` and §7.1 `hsl()` / `hsla()` (not the relative
/// form): the legacy comma syntax — `rgb()` all numbers or all percentages, `hsl()`
/// percentages for saturation and lightness, no `none` — or the modern space syntax
/// with an optional `/ alpha` (`none` is 0: these compute to a legacy sRGB color);
/// math functions in any argument. Out-of-range channels clamp. The sRGB color, not
/// quantized (a relative color's origin keeps it, Chromium measured).
fn legacyColor(ctx: *Context, is_hsl: bool) ?zss.values.color.Float {
    var args: [3]Channel = undefined;
    args[0] = channel(ctx) orelse return null;
    const save = ctx.savePoint();
    const legacy = if (ctx.next()) |sep| sep.tag == .token_comma else false;
    if (!legacy) ctx.resetPoint(save);
    args[1] = channel(ctx) orelse return null;
    if (legacy) {
        const sep = ctx.next() orelse return null;
        if (sep.tag != .token_comma) return null;
    }
    args[2] = channel(ctx) orelse return null;
    var alpha_arg: ?Channel = null;
    if (ctx.next()) |sep| {
        const is_slash = sep.tag == .token_delim and ctx.source_code.text[@intFromEnum(sep.index.location(ctx.ast))] == '/';
        if (if (legacy) sep.tag != .token_comma else !is_slash) return null;
        alpha_arg = channel(ctx) orelse return null;
    }
    if (!ctx.empty()) return null;
    if (legacy) {
        for (args) |arg| if (arg == .none) return null;
        if (alpha_arg) |arg| if (arg == .none) return null;
        if (is_hsl) {
            if (args[1] != .percentage or args[2] != .percentage) return null;
        } else {
            const tag = std.meta.activeTag(args[0]);
            for (args[1..]) |arg| if (std.meta.activeTag(arg) != tag) return null;
        }
    }
    // A missing component is 0 (§4.4).
    const value = struct {
        fn f(ch: Channel, percent_of: f32) ?f32 {
            return switch (ch) {
                .number => |n| @floatCast(n),
                .percentage => |pct| @as(f32, @floatCast(pct)) / 100.0 * percent_of,
                .none => 0,
                .degrees => null,
            };
        }
    }.f;
    const alpha: f32 = if (alpha_arg) |arg| value(arg, 1) orelse return null else 1.0;

    var rgb: [3]f32 = undefined;
    if (is_hsl) {
        const hue: f32 = switch (args[0]) {
            .number, .degrees => |d| @floatCast(d),
            .none => 0,
            .percentage => return null,
        };
        const sat = (value(args[1], 100) orelse return null) / 100.0;
        const light = (value(args[2], 100) orelse return null) / 100.0;
        rgb = hslToRgb(hue, std.math.clamp(sat, 0, 1), std.math.clamp(light, 0, 1));
    } else {
        for (0..3) |i| rgb[i] = switch (args[i]) {
            .number => |n| @as(f32, @floatCast(n)) / 255.0,
            .percentage => |pct| @as(f32, @floatCast(pct)) / 100.0,
            .none => 0,
            .degrees => return null,
        };
    }
    for (&rgb) |*c| c.* = std.math.clamp(c.*, 0, 1);
    return .{ .space = .srgb, .c = rgb, .alpha = std.math.clamp(alpha, 0, 1) };
}

/// `legacyColor` as the 8-bit color it computes to, `0xRRGGBBAA`.
fn colorFunction(ctx: *Context, is_hsl: bool) ?u32 {
    const f = legacyColor(ctx, is_hsl) orelse return null;
    var out: u32 = 0;
    for (f.c) |value| out = (out << 8) | @as(u32, @intFromFloat(@round(value * 255.0)));
    return (out << 8) | @as(u32, @intFromFloat(@round(f.alpha * 255.0)));
}

/// CSS Color 4 §7.1 hsl → sRGB.
fn hslToRgb(hue_degrees: f32, sat: f32, light: f32) [3]f32 {
    var h = @mod(hue_degrees, 360.0);
    if (h < 0) h += 360.0;
    const f = struct {
        fn f(n: f32, hh: f32, s: f32, l: f32) f32 {
            const k = @mod(n + hh / 30.0, 12.0);
            const a = s * @min(l, 1 - l);
            return l - a * @max(-1, @min(@min(k - 3, 9 - k), 1));
        }
    }.f;
    return .{ f(0, h, sat, light), f(8, h, sat, light), f(4, h, sat, light) };
}

// Syntax:
// <url> = <url()> | <src()>
// <url()> = url( <string> <url-modifier>* ) | <url-token>
// <src()> = src( <string> <url-modifier>* )
pub fn url(ctx: *Context) ?Urls.SourceLocation {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_url => return .{ .url_token = item.index.location(ctx.ast) },
        .function => blk: {
            const location = item.index.location(ctx.ast);
            _ = ctx.source_code.mapIdentifierValue(location, void, &.{
                .{ "url", {} },
                .{ "src", {} },
            }) orelse break :blk;

            const state = ctx.enterSequence(item.index);
            defer ctx.resetState(state);

            const str = string(ctx) orelse break :blk;
            if (!ctx.empty()) {
                // The URL may have contained URL modifiers, but these are not supported by zss.
                break :blk;
            }

            return .{ .string_token = str };
        },
        else => {},
    }

    ctx.resetPoint(item.index);
    return null;
}

pub fn urlManaged(ctx: *Context, urls: Urls.Managed, @"type": Urls.Type) !?Environment.UrlId {
    const src_loc = url(ctx) orelse return null;
    const id = try urls.addUrl(.{ .type = @"type", .src_loc = src_loc });
    return id;
}

// Spec: CSS 2.2
// inline | block | list-item | inline-block | table | inline-table | table-row-group | table-header-group
// | table-footer-group | table-row | table-column-group | table-column | table-cell | table-caption | none
pub fn display(ctx: *Context) ?types.Display {
    return keyword(ctx, types.Display, &.{
        .{ "inline", .@"inline" },
        .{ "block", .block },
        .{ "list-item", .list_item },
        .{ "inline-block", .inline_block },
        .{ "table", .table },
        .{ "inline-table", .inline_table },
        .{ "table-row-group", .table_row_group },
        .{ "table-header-group", .table_header_group },
        .{ "table-footer-group", .table_footer_group },
        .{ "table-row", .table_row },
        .{ "table-column-group", .table_column_group },
        .{ "table-column", .table_column },
        .{ "table-cell", .table_cell },
        .{ "table-caption", .table_caption },
        .{ "none", .none },
        .{ "contents", .contents },
        .{ "flex", .flex },
        .{ "inline-flex", .inline_flex },
        .{ "grid", .grid },
        .{ "inline-grid", .inline_grid },
        .{ "flow-root", .flow_root },
        .{ "-webkit-box", .webkit_box },
        .{ "-webkit-inline-box", .webkit_inline_box },
    });
}

// Spec: CSS 2.2
// static | relative | absolute | fixed
pub fn position(ctx: *Context) ?types.Position {
    return keyword(ctx, types.Position, &.{
        .{ "static", .static },
        .{ "relative", .relative },
        .{ "absolute", .absolute },
        .{ "fixed", .fixed },
        .{ "sticky", .sticky },
    });
}

// Spec: CSS 2.2
// left | right | none
pub fn float(ctx: *Context) ?types.Float {
    return keyword(ctx, types.Float, &.{
        .{ "left", .left },
        .{ "right", .right },
        .{ "none", .none },
    });
}

pub fn clear(ctx: *Context) ?types.Clear {
    return keyword(ctx, types.Clear, &.{
        .{ "none", .none },
        .{ "left", .left },
        .{ "right", .right },
        .{ "both", .both },
    });
}

pub fn overflow(ctx: *Context) ?types.Overflow {
    return keyword(ctx, types.Overflow, &.{
        .{ "visible", .visible },
        .{ "hidden", .hidden },
        .{ "scroll", .scroll },
        .{ "auto", .auto },
        .{ "clip", .clip },
    });
}

pub fn flexDirection(ctx: *Context) ?types.FlexDirection {
    return keyword(ctx, types.FlexDirection, &.{
        .{ "row", .row },
        .{ "row-reverse", .row_reverse },
        .{ "column", .column },
        .{ "column-reverse", .column_reverse },
    });
}

pub fn justifyContent(ctx: *Context) ?types.JustifyContent {
    return keyword(ctx, types.JustifyContent, &.{
        .{ "normal", .normal },
        .{ "flex-start", .flex_start },
        .{ "flex-end", .flex_end },
        .{ "center", .center },
        .{ "space-between", .space_between },
        .{ "space-around", .space_around },
        .{ "space-evenly", .space_evenly },
        .{ "start", .start },
        .{ "end", .end },
        .{ "stretch", .stretch },
        .{ "left", .left },
        .{ "right", .right },
    });
}

/// `align-content` (CSS Box Alignment 3 §5.1): normal | <baseline-position> |
/// <content-distribution> | <overflow-position>? <content-position>.
/// `last baseline` is rejected (not done; Chromium 145 rejects it too).
pub fn alignContent(ctx: *Context) ?types.AlignContent {
    const save_point = ctx.savePoint();
    if (keyword(ctx, enum { first }, &.{.{ "first", .first }}) != null) {
        if (keyword(ctx, enum { baseline }, &.{.{ "baseline", .baseline }}) != null) return .{ .value = .baseline };
        ctx.resetPoint(save_point);
        return null;
    }
    const position_overflow = keyword(ctx, types.OverflowPosition, &.{ .{ "safe", .safe }, .{ "unsafe", .unsafe } }) orelse .none;
    if (position_overflow != .none) {
        const content_position = keyword(ctx, types.JustifyContent, &.{
            .{ "center", .center },
            .{ "start", .start },
            .{ "end", .end },
            .{ "flex-start", .flex_start },
            .{ "flex-end", .flex_end },
        }) orelse {
            ctx.resetPoint(save_point);
            return null;
        };
        return .{ .value = content_position, .overflow = position_overflow };
    }
    const value = keyword(ctx, types.JustifyContent, &.{
        .{ "normal", .normal },
        .{ "baseline", .baseline },
        .{ "flex-start", .flex_start },
        .{ "flex-end", .flex_end },
        .{ "center", .center },
        .{ "space-between", .space_between },
        .{ "space-around", .space_around },
        .{ "space-evenly", .space_evenly },
        .{ "start", .start },
        .{ "end", .end },
        .{ "stretch", .stretch },
    }) orelse return null;
    return .{ .value = value };
}

pub fn alignItems(ctx: *Context) ?types.AlignItems {
    return keyword(ctx, types.AlignItems, &.{
        .{ "normal", .normal },
        .{ "stretch", .stretch },
        .{ "flex-start", .flex_start },
        .{ "flex-end", .flex_end },
        .{ "start", .start },
        .{ "end", .end },
        .{ "center", .center },
        .{ "baseline", .baseline },
    });
}

/// CSS align-self: auto | stretch | flex-start | flex-end | center | baseline.
/// `auto` (the initial value) tells the flex container's alignment logic to
/// fall back to `align-items`. Any other value behaves like the same-named
/// `align-items` value applied to this specific item.
pub fn alignSelf(ctx: *Context) ?types.AlignSelf {
    return keyword(ctx, types.AlignSelf, &.{
        .{ "self-start", .self_start },
        .{ "self-end", .self_end },
        .{ "auto", .auto },
        .{ "normal", .normal },
        .{ "stretch", .stretch },
        .{ "flex-start", .flex_start },
        .{ "flex-end", .flex_end },
        .{ "start", .start },
        .{ "end", .end },
        .{ "center", .center },
        .{ "baseline", .baseline },
    });
}

/// CSS-ALIGN-3 §6.1 `justify-self`: the `align-self` values and `left | right`
/// (`legacy` and the overflow-position keywords are not parsed: such a declaration
/// is invalid).
pub fn justifySelf(ctx: *Context) ?types.AlignSelf {
    return alignSelf(ctx) orelse keyword(ctx, types.AlignSelf, &.{
        .{ "left", .left },
        .{ "right", .right },
    });
}

/// Parse a non-negative number (flex-grow or flex-shrink).
pub fn flexFactor(ctx: *Context) ?types.FlexFactor {
    const item = ctx.next() orelse return null;
    const value: f32 = switch (item.tag) {
        .token_integer => if (item.index.extra(ctx.ast).integer) |i|
            if (i >= 0) @as(f32, @floatFromInt(i)) else null
        else
            null,
        .token_number => if (item.index.extra(ctx.ast).number) |n|
            if (n >= 0.0) n else null
        else
            null,
        else => null,
    } orelse {
        ctx.resetPoint(item.index);
        return null;
    };
    return value;
}

/// Parse flex-basis: auto | <length> | <percentage>
pub fn flexBasis(ctx: *Context) ?types.FlexBasis {
    // Check 'auto' keyword first
    if (keyword(ctx, enum { auto }, &.{.{ "auto", .auto }})) |_| {
        return .auto;
    }
    if (keyword(ctx, enum { content }, &.{.{ "content", .content }})) |_| {
        return .content;
    }
    // `<'width'>`: the `<box-size>` keywords (CSS Sizing 3 §3.2).
    if (boxSizeKeyword(ctx, types.FlexBasis)) |value| return value;
    // A math function, or a length in any unit (`ex`, `ch`, … become math functions).
    if (mathLengthPercentage(ctx, types.LengthPercentage) orelse length(ctx, types.LengthPercentage)) |value| switch (value) {
        .px => |v| return .{ .px = v },
        .em => |v| return .{ .em = v },
        .rem => |v| return .{ .rem = v },
        .percentage => |p| return .{ .percentage = p },
        .calc => |c| return .{ .calc = c },
    };
    // Try <length>
    if (parseLength(ctx)) |l| {
        return switch (l) {
            .px => |v| .{ .px = v },
            .em => |v| .{ .em = v },
            .rem => |v| .{ .rem = v },
        };
    }
    // Try <percentage>
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_percentage => {
            const value = item.index.extra(ctx.ast).number orelse {
                ctx.resetPoint(item.index);
                return null;
            };
            return .{ .percentage = percentageOf(@FieldType(types.FlexBasis, "percentage"), value) };
        },
        else => {
            ctx.resetPoint(item.index);
            return null;
        },
    }
}

pub fn flexWrap(ctx: *Context) ?types.FlexWrap {
    return keyword(ctx, types.FlexWrap, &.{
        .{ "nowrap", .nowrap },
        .{ "wrap", .wrap },
        .{ "wrap-reverse", .wrap_reverse },
    });
}

pub fn whiteSpaceCollapse(ctx: *Context) ?types.WhiteSpaceCollapse {
    return keyword(ctx, types.WhiteSpaceCollapse, &.{
        .{ "collapse", .collapse },
        .{ "preserve", .preserve },
        .{ "preserve-breaks", .preserve_breaks },
    });
}

pub fn textWrapMode(ctx: *Context) ?types.TextWrapMode {
    return keyword(ctx, types.TextWrapMode, &.{ .{ "wrap", .wrap }, .{ "nowrap", .nowrap } });
}

pub fn textWrapStyle(ctx: *Context) ?types.TextWrapStyle {
    return keyword(ctx, types.TextWrapStyle, &.{ .{ "auto", .auto }, .{ "balance", .balance }, .{ "stable", .stable }, .{ "pretty", .pretty } });
}

/// CSS Text 4 §3 `white-space`: `normal | pre | pre-wrap | pre-line | nowrap` or
/// `<'white-space-collapse'> || <'text-wrap-mode'>` (white-space-trim is not
/// implemented, as in Chromium).
pub fn whiteSpace(ctx: *Context) ?types.WhiteSpace {
    const start = ctx.savePoint();
    if (keyword(ctx, types.WhiteSpace, &.{
        .{ "normal", .{} },
        .{ "nowrap", .{ .mode = .nowrap } },
        .{ "pre", .{ .collapse = .preserve, .mode = .nowrap } },
        .{ "pre-wrap", .{ .collapse = .preserve } },
        .{ "pre-line", .{ .collapse = .preserve_breaks } },
    })) |legacy| {
        // `nowrap` is also a <'text-wrap-mode'>: `nowrap preserve-breaks` is the pair.
        if (ctx.empty()) return legacy;
        ctx.resetPoint(start);
    }
    var collapse: ?types.WhiteSpaceCollapse = null;
    var mode: ?types.TextWrapMode = null;
    while (true) {
        if (collapse == null) if (whiteSpaceCollapse(ctx)) |c| {
            collapse = c;
            continue;
        };
        if (mode == null) if (textWrapMode(ctx)) |m| {
            mode = m;
            continue;
        };
        break;
    }
    if (collapse == null and mode == null) return null;
    return .{ .collapse = collapse orelse .collapse, .mode = mode orelse .wrap };
}

pub fn overflowWrap(ctx: *Context) ?types.OverflowWrap {
    return keyword(ctx, types.OverflowWrap, &.{
        .{ "normal", .normal },
        .{ "break-word", .break_word },
    });
}

pub fn listStyleType(ctx: *Context) ?types.ListStyleType {
    return keyword(ctx, types.ListStyleType, &.{
        .{ "disc", .disc },
        .{ "circle", .circle },
        .{ "square", .square },
        .{ "decimal", .decimal },
        .{ "none", .none },
    });
}

/// CSS Sizing 4 §4.1: `auto || <ratio>`; `<ratio> = <number [0,∞]> [ / <number [0,∞]> ]?`
/// (CSS Values 4 §5.7). A math function for a number is not parsed: the declaration
/// is rejected.
pub fn aspectRatio(ctx: *Context) ?types.AspectRatio {
    var auto = false;
    var ratio: ?[2]f32 = null;
    while (!ctx.empty()) {
        if (!auto) if (keyword(ctx, enum { auto }, &.{.{ "auto", .auto }})) |_| {
            auto = true;
            continue;
        };
        if (ratio != null) return null;
        const w = parseNumberFactor(ctx) orelse return null;
        var h: f32 = 1;
        if (ctx.next()) |sep| {
            const is_slash = sep.tag == .token_delim and ctx.source_code.text[@intFromEnum(sep.index.location(ctx.ast))] == '/';
            if (is_slash) {
                h = parseNumberFactor(ctx) orelse return null;
            } else ctx.resetPoint(sep.index);
        }
        ratio = .{ w, h };
    }
    if (!auto and ratio == null) return null;
    return .{ .auto = auto, .ratio = ratio };
}

/// `container-type` (CSS Conditional 5 §5.1): normal | size | inline-size.
/// `appearance` (CSS UI 4 §7.2).
pub fn appearance(ctx: *Context) ?types.Appearance {
    const T = types.Appearance;
    const kv = comptime blk: {
        const fields = @typeInfo(T).@"enum".fields;
        var list: [fields.len]SourceCode.KV(T) = undefined;
        for (fields, 0..) |f, i| list[i] = .{ f.name, @enumFromInt(f.value) };
        break :blk list;
    };
    return keyword(ctx, T, &kv);
}

/// `scrollbar-gutter` (CSS Overflow 3 §5.2): `auto | stable && both-edges?`.
pub fn scrollbarGutter(ctx: *Context) ?types.ScrollbarGutter {
    const Word = enum { auto, stable, both_edges };
    const words: []const struct { []const u8, Word } = &.{ .{ "auto", .auto }, .{ "stable", .stable }, .{ "both-edges", .both_edges } };
    const first = keyword(ctx, Word, words) orelse return null;
    if (first == .auto) return .{};
    const second = keyword(ctx, Word, words);
    return switch (first) {
        .auto => unreachable,
        .stable => if (second) |s| (if (s == .both_edges) .{ .stable = true, .both_edges = true } else null) else .{ .stable = true },
        .both_edges => if (second) |s| (if (s == .stable) .{ .stable = true, .both_edges = true } else null) else null,
    };
}

/// `scrollbar-width` (CSS Scrollbars 1 §3).
pub fn scrollbarWidth(ctx: *Context) ?types.ScrollbarWidth {
    return keyword(ctx, types.ScrollbarWidth, &.{
        .{ "auto", .auto },
        .{ "thin", .thin },
        .{ "none", .none },
    });
}

pub fn blendMode(ctx: *Context) ?types.BlendMode {
    return keyword(ctx, types.BlendMode, &.{
        .{ "normal", .normal },
        .{ "multiply", .multiply },
        .{ "screen", .screen },
        .{ "overlay", .overlay },
        .{ "darken", .darken },
        .{ "lighten", .lighten },
        .{ "color-dodge", .color_dodge },
        .{ "color-burn", .color_burn },
        .{ "hard-light", .hard_light },
        .{ "soft-light", .soft_light },
        .{ "difference", .difference },
        .{ "exclusion", .exclusion },
        .{ "hue", .hue },
        .{ "saturation", .saturation },
        .{ "color", .color },
        .{ "luminosity", .luminosity },
        .{ "plus-lighter", .plus_lighter },
    });
}

pub fn textOverflow(ctx: *Context) ?types.TextOverflow {
    return keyword(ctx, types.TextOverflow, &.{
        .{ "clip", .clip },
        .{ "ellipsis", .ellipsis },
    });
}

pub fn isolation(ctx: *Context) ?types.Isolation {
    return keyword(ctx, types.Isolation, &.{
        .{ "auto", .auto },
        .{ "isolate", .isolate },
    });
}

pub fn contentVisibility(ctx: *Context) ?types.ContentVisibility {
    return keyword(ctx, types.ContentVisibility, &.{
        .{ "visible", .visible },
        .{ "hidden", .hidden },
    });
}

/// `contain` (CSS Contain 2 §2, `inline-size` CSS Contain 3): `none | strict | content |
/// [ [ size | inline-size ] || layout || style || paint ]`.
pub fn contain(ctx: *Context) ?types.Contain {
    const Single = enum { none, strict, content };
    if (keyword(ctx, Single, &.{ .{ "none", .none }, .{ "strict", .strict }, .{ "content", .content } })) |single| return switch (single) {
        .none => .none,
        .strict => .strict,
        .content => .content,
    };
    const Part = enum { size, inline_size, layout, style, paint };
    var result: types.Contain = .{};
    var any = false;
    while (keyword(ctx, Part, &.{
        .{ "size", .size },
        .{ "inline-size", .inline_size },
        .{ "layout", .layout },
        .{ "style", .style },
        .{ "paint", .paint },
    })) |part| {
        any = true;
        switch (part) {
            .size, .inline_size => {
                if (result.size != .none) return null;
                result.size = if (part == .size) .size else .inline_size;
            },
            .layout => {
                if (result.layout) return null;
                result.layout = true;
            },
            .style => {
                if (result.style) return null;
                result.style = true;
            },
            .paint => {
                if (result.paint) return null;
                result.paint = true;
            },
        }
    }
    return if (any) result else null;
}

/// One axis of `contain-intrinsic-size` (CSS Sizing 4 §5.2): `auto? [ none | <length
/// [0,∞]> ]`. A math function is clamped to the range (CSS Values 4 §10.12).
pub fn containIntrinsicSize(ctx: *Context) ?types.ContainIntrinsicSize {
    const Value = types.ContainIntrinsicSize.Value;
    const start = ctx.savePoint();
    const auto = keyword(ctx, enum { auto }, &.{.{ "auto", .auto }}) != null;
    if (auto) if (ctx.env) |env| {
        env.uses_contain_intrinsic_auto = true;
    };
    if (keyword(ctx, enum { none }, &.{.{ "none", .none }})) |_| return .{ .auto = auto, .length = .none };
    const length_value: Value = if (mathLengthPercentage(ctx, Value)) |value| clampFolded(Value, value) else blk: {
        const save = ctx.savePoint();
        const value = length(ctx, Value) orelse {
            ctx.resetPoint(start);
            return null;
        };
        const negative = switch (value) {
            .px, .em, .rem => |v| v < 0,
            else => false,
        };
        if (negative) {
            ctx.resetPoint(save);
            ctx.resetPoint(start);
            return null;
        }
        break :blk value;
    };
    return .{ .auto = auto, .length = length_value };
}

pub fn containerType(ctx: *Context) ?types.ContainerType {
    return keyword(ctx, types.ContainerType, &.{
        .{ "normal", .normal },
        .{ "size", .size },
        .{ "inline-size", .inline_size },
    });
}

pub fn boxSizing(ctx: *Context) ?types.BoxSizing {
    return keyword(ctx, types.BoxSizing, &.{
        .{ "content-box", .content_box },
        .{ "border-box", .border_box },
    });
}

/// CSS Fonts 4 §2.5: <absolute-size> | <relative-size> | <length-percentage>.
pub fn fontSize(ctx: *Context) ?types.FontSize {
    if (keyword(ctx, types.FontSize, &.{
        .{ "xx-small", .{ .keyword = 0 } },
        .{ "x-small", .{ .keyword = 1 } },
        .{ "small", .{ .keyword = 2 } },
        .{ "medium", .{ .keyword = 3 } },
        .{ "large", .{ .keyword = 4 } },
        .{ "x-large", .{ .keyword = 5 } },
        .{ "xx-large", .{ .keyword = 6 } },
        .{ "xxx-large", .{ .keyword = 7 } },
        .{ "larger", .larger },
        .{ "smaller", .smaller },
    })) |value| return value;
    const item = ctx.next() orelse return null;
    return switch (item.tag) {
        .token_percentage => blk: {
            const pct = item.index.extra(ctx.ast).number orelse break :blk null;
            if (pct < 0) break :blk null;
            // Percentage tokens hold the number as written (50% = 50).
            break :blk .{ .em = pct / 100.0 };
        },
        .token_dimension => blk: {
            const index = item.index;
            var children = index.children(ctx.ast);
            const unit_index = children.nextSkipSpaces(ctx.ast).?;
            const number = index.extra(ctx.ast).number orelse break :blk null;
            const unit = unit_index.extra(ctx.ast).unit orelse break :blk null;
            // <length-percentage [0,∞]>: a negative length is invalid at parse time.
            if (number < 0) break :blk null;
            break :blk switch (unit) {
                .px => .{ .px = number },
                .em => .{ .em = number },
                .rem => .{ .rem = number },
                else => if (zss.values.calc.Metric.ofUnit(unit)) |m| fontSizeMetric(ctx, m, number) else .{ .px = absLength(ctx, unit, number) orelse break :blk null },
            };
        },
        .function => fontSizeMath(ctx, item.index),
        .token_integer => blk: {
            // The extra payload for `.token_integer` is `.integer`, not
            // `.number` — accessing the wrong variant trips a Zig union
            // safety panic and crashes the renderer (seen on TodoMVC's
            // React build, where some font-size declaration tokenises as
            // an integer with no unit).
            const int_val = item.index.extra(ctx.ast).integer orelse break :blk null;
            if (int_val == 0) break :blk .{ .px = @as(f32, 0) };
            break :blk null;
        },
        else => null,
    };
}

/// A `font-size` in a `Metric` unit: one term of a math-function value, computed
/// against the parent's font.
fn fontSizeMetric(ctx: *const Context, metric: zss.values.calc.Metric, number: f32) ?types.FontSize {
    const env = ctx.env orelse return null;
    var linear: zss.values.calc.Linear = .{};
    linear.metric[@intFromEnum(metric)] = number;
    env.calc.ensureMetricsStore(env.allocator) catch return null;
    const id = env.calc.addLinear(env.allocator, linear) catch return null;
    return .{ .calc = .{ .id = id, .relative = true } };
}

/// A math function as a `font-size` (CSS Values 4 §10: <length-percentage>; a negative
/// result is clamped when computed, §10.12). One of a px, or of a rem, folds to it (both
/// absolute); one of percentages only to `em` (derived from the parent's size as `%`).
/// `calc(0.8em)` does not fold to `em`: Chromium takes it as an absolute size.
fn fontSizeMath(ctx: *Context, index: Ast.Index) ?types.FontSize {
    if (!zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, index)) return null;
    const env = ctx.env orelse return null;
    const value = (zss.values.calc.parseLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, index, .{
        .percentages = true,
        .viewport_width_px = ctx.viewport_width_px,
        .viewport_height_px = ctx.viewport_height_px,
    }) catch return null) orelse return null;
    switch (value) {
        .linear => |l| if (!l.hasMetrics()) {
            if (l.em == 0 and l.rem == 0 and l.percentage == 0) return .{ .px = @max(zss.values.calc.clampPx(l.px), 0) };
            if (l.px == 0 and l.em == 0 and l.percentage == 0) return .{ .rem = @max(l.rem, 0) };
            if (l.px == 0 and l.em == 0 and l.rem == 0) return .{ .em = @max(l.percentage / 100, 0) };
        },
        .node => {},
    }
    const id = switch (value) {
        .node => |id| id,
        .linear => |l| env.calc.addLinear(env.allocator, l) catch return null,
    };
    if (env.calc.hasMetrics(id)) env.calc.ensureMetricsStore(env.allocator) catch return null;
    return .{ .calc = .{ .id = id, .relative = env.calc.percentageOnly(id) } };
}

/// The declared derivation facts of a font-size value; relative sizes get
/// theirs when the size is computed (StyleComputer.computeFont).
pub fn fontSizeInfo(size: types.FontSize) types.FontSizeInfo {
    return switch (size) {
        .px => .{ .keyword = 0, .absolute = true },
        .keyword => |k| .{ .keyword = @as(u4, k) + 1, .absolute = false },
        else => .{ .keyword = 0, .absolute = false },
    };
}

/// Whether the font-family list at the cursor is exactly the generic
/// family `monospace` (Blink's FontFamily::IsMonospace). Does not consume.
pub fn familyIsGenericMonospace(ctx: *Context) bool {
    const save = ctx.savePoint();
    defer ctx.resetPoint(save);
    const ident = identifier(ctx) orelse return false;
    if (!ctx.source_code.identifierEqlIgnoreCase(ident, "monospace")) return false;
    return ctx.next() == null;
}

pub const FontFamilyValue = struct {
    family: types.FontFamily,
    list: types.FontFamilyList,
    /// The families characters are matched against (`types.FontChain`).
    chain: types.FontChain,
};

/// <'font-family'> = [ <family-name> | <generic-family> ]# (CSS Fonts 4
/// §2.1), consuming the rest of the sequence. <family-name> is a <string>
/// or a sequence of identifiers (joined by single spaces). The computed
/// value is the list as specified, interned in `env` in its CSSOM
/// serialization: generic families lowercased, family names unquoted if
/// they are an identifier (and not a generic keyword), else quoted.
/// `family` is the first available family of the list — a generic family
/// zss renders, a registered custom font (`custom_font_names`), or an
/// installed font (`Environment.system_fonts`) — or the UA standard font
/// (`serif`, Chrome's Times New Roman) when none is. Generic families zss
/// does not render (cursive, fantasy, emoji, math, fangsong, ui-*) are
/// skipped like unavailable names. An @font-face family none of whose faces is
/// loaded yet (`Environment.custom_fonts_pending`) is skipped for `family`; the
/// `chain` keeps it (its characters wait for their faces, CSS Fonts 4 §4.4).
pub fn fontFamily(ctx: *Context, env: *Environment) !?FontFamilyValue {
    const allocator = env.allocator;
    var serialized: std.ArrayList(u8) = .empty;
    defer serialized.deinit(allocator);
    var name: std.ArrayList(u8) = .empty;
    defer name.deinit(allocator);
    var resolved: ?types.FontFamily = null;
    // Every available family of the list in order (CSS Fonts 4 §5.3: a character
    // takes the first that has it), then the UA's standard font, then system
    // fallback (`Fonts.faceFor`).
    var chain: [16]types.FontFamily = undefined;
    var chain_len: usize = 0;

    while (true) {
        name.clearRetainingCapacity();
        const first = ctx.next() orelse return null;
        var quoted = false;
        var idents: usize = 0;
        switch (first.tag) {
            .token_string => {
                quoted = true;
                var it = ctx.source_code.stringTokenIterator(first.index.location(ctx.ast));
                while (it.next()) |cp| try appendCodepoint(allocator, &name, cp);
            },
            .token_ident => {
                var item = first;
                while (true) {
                    if (idents > 0) try name.append(allocator, ' ');
                    var it = ctx.source_code.identTokenIterator(item.index.location(ctx.ast));
                    while (it.next()) |cp| try appendCodepoint(allocator, &name, cp);
                    idents += 1;
                    const following = ctx.next() orelse break;
                    if (following.tag != .token_ident) {
                        ctx.resetPoint(following.index);
                        break;
                    }
                    item = following;
                }
            },
            else => return null,
        }

        var lower_buf: [64]u8 = undefined;
        const lower: ?[]const u8 = if (name.items.len <= lower_buf.len) std.ascii.lowerString(&lower_buf, name.items) else null;
        const generic: ?[]const u8 = if (!quoted and idents == 1) blk: {
            const l = lower orelse break :blk null;
            for (generic_family_names) |g| if (std.mem.eql(u8, l, g)) break :blk g;
            break :blk null;
        } else null;
        if (!quoted and idents == 1) {
            // CSS-wide keywords and `default` are not <custom-ident>s.
            if (lower) |l| for ([_][]const u8{ "inherit", "initial", "unset", "revert", "revert-layer", "default" }) |k| {
                if (std.mem.eql(u8, l, k)) return null;
            };
        }

        if (serialized.items.len > 0) try serialized.appendSlice(allocator, ", ");
        if (generic) |g| {
            try serialized.appendSlice(allocator, g);
        } else if (isIdentifier(name.items) and !isGenericFamilyName(lower)) {
            try serialized.appendSlice(allocator, name.items);
        } else {
            try serialized.append(allocator, '"');
            for (name.items) |c| {
                if (c == '"' or c == '\\') try serialized.append(allocator, '\\');
                try serialized.append(allocator, c);
            }
            try serialized.append(allocator, '"');
        }

        if (chain_len < chain.len) {
            const in_chain: ?types.FontFamily = if (generic) |g|
                renderedGenericFamily(g)
            else if (fontFaceFamily(env, name.items)) |idx|
                .{ .custom = idx }
            else
                availableNamedFamily(env, name.items);
            if (in_chain) |family| if (!chainHas(chain[0..chain_len], family)) {
                chain[chain_len] = family;
                chain_len += 1;
                const is_font_face = switch (family) {
                    .custom => |idx| idx < env.font_face_families,
                    else => false,
                };
                if (is_font_face) {
                    env.custom_fonts_referenced |= if (referencedBit(family)) |bit| bit else 0;
                    if (resolved == null and !familyPending(env, family)) resolved = family;
                } else if (resolved == null) resolved = family;
            };
        }

        const separator = ctx.next() orelse break;
        if (separator.tag != .token_comma) return null;
    }

    if (resolved) |family| env.custom_fonts_referenced |= if (referencedBit(family)) |bit| bit else 0;
    // Blink `FontFallbackList`: after the list, the user's standard font (Times New
    // Roman: the `serif` slot) — measured: `font-family: 'Noto Sans Armenian'` draws a
    // ☺ it lacks with Liberation Serif, not with the system fallback font. With no
    // available family it is the only one.
    if (chain_len < chain.len and !chainHas(chain[0..chain_len], .serif)) {
        chain[chain_len] = .serif;
        chain_len += 1;
    }
    return .{
        .family = resolved orelse .serif,
        .list = try env.internFontFamilyList(serialized.items),
        .chain = try env.internFontChain(chain[0..chain_len]),
    };
}

const generic_family_names = [_][]const u8{
    "serif",   "sans-serif", "monospace", "cursive",  "fantasy",       "system-ui",
    "emoji",   "math",       "fangsong",  "ui-serif", "ui-sans-serif", "ui-monospace",
    "ui-rounded",
};

fn isGenericFamilyName(lower: ?[]const u8) bool {
    const l = lower orelse return false;
    for (generic_family_names) |g| if (std.mem.eql(u8, l, g)) return true;
    return false;
}

fn chainHas(chain: []const types.FontFamily, family: types.FontFamily) bool {
    for (chain) |f| if (std.meta.eql(f, family)) return true;
    return false;
}

fn renderedGenericFamily(generic: []const u8) ?types.FontFamily {
    const kvs = [_]struct { []const u8, types.FontFamily }{
        .{ "serif", .serif },
        .{ "sans-serif", .sans_serif },
        .{ "monospace", .monospace },
        .{ "system-ui", .system_ui },
    };
    for (kvs) |kv| if (std.mem.eql(u8, generic, kv[0])) return kv[1];
    return null;
}

/// A <family-name> that is available (CSS Fonts 4 §5.1): a registered
/// custom font (an @font-face family, or a system family registered before),
/// else an installed font the host finds (`Environment.system_fonts`).
fn availableNamedFamily(env: *Environment, name: []const u8) ?types.FontFamily {
    for (env.custom_font_names, 0..) |custom, idx| {
        if (std.ascii.eqlIgnoreCase(custom, name)) {
            if (idx < 32 and env.custom_fonts_pending & (@as(u32, 1) << @intCast(idx)) != 0) return null;
            return .{ .custom = @intCast(idx) };
        }
    }
    const system = env.system_fonts orelse return null;
    const idx = system.find(system.ctx, env, name) orelse return null;
    return .{ .custom = idx };
}

/// The custom family named `name` whose font is still loading (`custom_fonts_pending`).
/// The @font-face family named `name` (ASCII case-insensitive), available or not.
fn fontFaceFamily(env: *const Environment, name: []const u8) ?u8 {
    for (env.custom_font_names[0..@min(env.font_face_families, env.custom_font_names.len)], 0..) |custom, idx| {
        if (std.ascii.eqlIgnoreCase(custom, name)) return @intCast(idx);
    }
    return null;
}

/// Whether `family` is an @font-face family with no face loaded yet.
fn familyPending(env: *const Environment, family: types.FontFamily) bool {
    return switch (family) {
        .custom => |idx| idx < 32 and env.custom_fonts_pending & (@as(u32, 1) << @intCast(idx)) != 0,
        else => false,
    };
}

/// The `custom_fonts_referenced` bit of a custom family.
fn referencedBit(family: types.FontFamily) ?u32 {
    return switch (family) {
        .custom => |idx| if (idx < 32) @as(u32, 1) << @intCast(idx) else null,
        else => null,
    };
}

/// Whether `text` is a CSS identifier as written (CSS Syntax 3 §4.3.10),
/// i.e. serializes without quotes or escapes.
fn isIdentifier(text: []const u8) bool {
    if (text.len == 0) return false;
    var i: usize = 0;
    if (text[0] == '-') {
        i = 1;
        if (text.len == 1) return false;
    }
    const start = text[i];
    if (!(std.ascii.isAlphabetic(start) or start == '_' or start >= 0x80 or (i == 1 and start == '-'))) return false;
    for (text[i + 1 ..]) |c| {
        if (!(std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c >= 0x80)) return false;
    }
    return true;
}

fn appendCodepoint(allocator: Allocator, list: *std.ArrayList(u8), cp: u21) !void {
    var buf: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(cp, &buf) catch return;
    try list.appendSlice(allocator, buf[0..len]);
}

pub fn fontWeight(ctx: *Context) ?types.FontWeight {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_ident => {
            ctx.state.sequence.reset(item.index);
            return keyword(ctx, types.FontWeight, &.{
                .{ "normal", .normal },
                .{ "bold", .bold },
                // Relative to the inherited weight (StyleComputer.computeFont).
                .{ "lighter", .lighter },
                .{ "bolder", .bolder },
            });
        },
        .token_integer => {
            const n = item.index.extra(ctx.ast).integer orelse return null;
            if (n < 1 or n > 1000) return null;
            return @enumFromInt(@as(u16, @intCast(n)));
        },
        .token_number => {
            const f = item.index.extra(ctx.ast).number orelse return null;
            if (f < 1 or f > 1000) return null;
            return @enumFromInt(@as(u16, @intFromFloat(@round(f))));
        },
        else => return null,
    }
}

pub fn fontStyle(ctx: *Context) ?types.FontStyle {
    return keyword(ctx, types.FontStyle, &.{
        .{ "normal", .normal },
        .{ "italic", .italic },
        .{ "oblique", .oblique },
    });
}

/// CSS Text Decoration 3 §2.1: `none | [ underline || overline || line-through || blink ]`.
pub fn textDecorationLine(ctx: *Context) ?types.TextDecorationLine {
    const Kw = enum { none, underline, overline, line_through, blink };
    const kvs: []const SourceCode.KV(Kw) = &.{ .{ "none", .none }, .{ "underline", .underline }, .{ "overline", .overline }, .{ "line-through", .line_through }, .{ "blink", .blink } };
    const start = ctx.savePoint();
    const first = keyword(ctx, Kw, kvs) orelse return null;
    if (first == .none) return .none;
    var line: types.TextDecorationLine = .none;
    var kw = first;
    while (true) {
        switch (kw) {
            .none => unreachable,
            inline else => |k| {
                if (@field(line, @tagName(k))) {
                    ctx.resetPoint(start);
                    return null;
                }
                @field(line, @tagName(k)) = true;
            },
        }
        const save = ctx.savePoint();
        kw = keyword(ctx, Kw, kvs) orelse break;
        if (kw == .none) {
            ctx.resetPoint(save);
            break;
        }
    }
    return line;
}

/// CSS UI 4 §5.3: `auto | <outline-line-style>` (`hidden` is not one: Chromium measured).
pub fn outlineStyle(ctx: *Context) ?types.OutlineStyle {
    return keyword(ctx, types.OutlineStyle, &.{
        .{ "none", .none },     .{ "auto", .auto },     .{ "dotted", .dotted }, .{ "dashed", .dashed }, .{ "solid", .solid },
        .{ "double", .double }, .{ "groove", .groove }, .{ "ridge", .ridge },   .{ "inset", .inset },   .{ "outset", .outset },
    });
}

/// CSS UI 4 §5.2: `<line-width>` (non-negative).
pub fn outlineWidth(ctx: *Context) ?types.BorderWidth {
    const start = ctx.savePoint();
    // A math function out of `<length [0,∞]>` is clamped, not invalid (CSS Values 4
    // §10.12; Chromium: `calc(-1px)` computes to 0px). One that does not fold to a
    // single unit (`calc(1em + 2px)`) is kept (`BorderWidth.calc`) and clamped where it
    // is resolved (`solve.resolveBorderWidth`).
    const math = if (ctx.next()) |item| item.tag == .function and zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, item.index) else false;
    ctx.resetPoint(start);
    var value = borderWidth(ctx) orelse return null;
    switch (value) {
        .px, .em, .rem => |*v| if (v.* < 0) {
            if (!math) {
                ctx.resetPoint(start);
                return null;
            }
            v.* = 0;
        },
        else => {},
    }
    return value;
}

/// CSS UI 4 §5.4: `<length>`.
pub fn outlineOffset(ctx: *Context) ?types.OutlineOffset {
    const save = ctx.savePoint();
    const item = ctx.next() orelse return null;
    if (item.tag == .function and zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, item.index)) {
        const env = ctx.env orelse return null;
        const value = (zss.values.calc.parseLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index, .{
            .percentages = false,
            .viewport_width_px = ctx.viewport_width_px,
            .viewport_height_px = ctx.viewport_height_px,
        }) catch return null) orelse return null;
        return switch (value) {
            .linear => |l| if (l.hasMetrics()) null else .{ .linear = .{ .px = l.px, .em = l.em, .rem = l.rem } },
            .node => null,
        };
    }
    ctx.resetPoint(save);
    return length(ctx, types.OutlineOffset);
}

/// CSS Text Decoration 3 §2.2.
pub fn textDecorationStyle(ctx: *Context) ?types.TextDecorationStyle {
    return keyword(ctx, types.TextDecorationStyle, &.{
        .{ "solid", .solid }, .{ "double", .double }, .{ "dotted", .dotted }, .{ "dashed", .dashed }, .{ "wavy", .wavy },
    });
}

/// CSS Text Decoration 4 §2.5: `auto | from-font | <length-percentage>` (a negative
/// value is accepted, as in Chromium, and drawn at least 1px thick).
pub fn textDecorationThickness(ctx: *Context) ?types.TextDecorationThickness {
    return keyword(ctx, types.TextDecorationThickness, &.{ .{ "auto", .auto }, .{ "from-font", .from_font } }) orelse
        lengthPercentage(ctx, types.TextDecorationThickness);
}

/// CSS Text Decoration 4 §2.6: `auto | <length-percentage>`.
pub fn textUnderlineOffset(ctx: *Context) ?types.TextUnderlineOffset {
    return keyword(ctx, types.TextUnderlineOffset, &.{.{ "auto", .auto }}) orelse
        lengthPercentage(ctx, types.TextUnderlineOffset);
}

/// CSS Text Decoration 4 §2.7: `auto | [ from-font | under ] || [ left | right ]`.
pub fn textUnderlinePosition(ctx: *Context) ?types.TextUnderlinePosition {
    const Kw = enum { auto, from_font, under, left, right };
    const kvs: []const SourceCode.KV(Kw) = &.{ .{ "auto", .auto }, .{ "from-font", .from_font }, .{ "under", .under }, .{ "left", .left }, .{ "right", .right } };
    var v: types.TextUnderlinePosition = .{};
    var given = false;
    var count: u2 = 0;
    while (count < 2) : (count += 1) {
        const save = ctx.savePoint();
        const kw = keyword(ctx, Kw, kvs) orelse break;
        switch (kw) {
            .auto => {
                if (count > 0) {
                    ctx.resetPoint(save);
                    break;
                }
                return .{};
            },
            .from_font, .under => {
                if (given) return null;
                given = true;
                v.position = if (kw == .under) .under else .from_font;
            },
            .left, .right => {
                if (v.side != .none) return null;
                v.side = if (kw == .left) .left else .right;
            },
        }
    }
    if (count == 0) return null;
    return v;
}

/// CSS Text Decoration 4 §2.9 (`all` is not supported, as in Chromium 145).
pub fn textDecorationSkipInk(ctx: *Context) ?types.TextDecorationSkipInk {
    return keyword(ctx, types.TextDecorationSkipInk, &.{ .{ "auto", .auto }, .{ "none", .none } });
}

pub fn textTransform(ctx: *Context) ?types.TextTransform {
    return keyword(ctx, types.TextTransform, &.{
        .{ "none", .none },
        .{ "uppercase", .uppercase },
        .{ "lowercase", .lowercase },
        .{ "capitalize", .capitalize },
    });
}


pub fn textAlign(ctx: *Context) ?types.TextAlign {
    return keyword(ctx, types.TextAlign, &.{
        .{ "start", .start },
        .{ "end", .end },
        .{ "left", .left },
        .{ "right", .right },
        .{ "center", .center },
        .{ "justify", .justify },
        .{ "-webkit-left", .@"-webkit-left" },
        .{ "-webkit-right", .@"-webkit-right" },
        .{ "-webkit-center", .@"-webkit-center" },
    });
}

pub fn tableLayout(ctx: *Context) ?types.TableLayout {
    return keyword(ctx, types.TableLayout, &.{
        .{ "auto", .auto },
        .{ "fixed", .fixed },
    });
}

/// CSS Multi-column 1 §3.1 `column-width: auto | <length [0,∞]>`: a negative literal
/// length is invalid; a math function is valid whatever it gives (clamped where read,
/// CSS Values 4 §10.12); percentages are not lengths here.
pub fn columnWidth(ctx: *Context) ?types.ColumnWidth {
    if (keyword(ctx, types.ColumnWidth, &.{.{ "auto", .auto }})) |v| return v;
    const start = ctx.savePoint();
    const first = ctx.next() orelse return null;
    ctx.resetPoint(first.index);
    const value = length(ctx, types.ColumnWidth) orelse return null;
    if (first.tag != .function) switch (value) {
        .px, .em, .rem => |v| if (v < 0) {
            ctx.resetPoint(start);
            return null;
        },
        else => {},
    };
    return value;
}

/// CSS Multi-column 1 §3.2 `column-count: auto | <integer [1,∞]>`: a literal below 1 is
/// invalid; a math function is rounded, then clamped to at least 1 (CSS Values 4 §10.12).
pub fn columnCount(ctx: *Context) ?types.ColumnCount {
    if (keyword(ctx, types.ColumnCount, &.{.{ "auto", .auto }})) |v| return v;
    const start = ctx.savePoint();
    if (integer(ctx)) |i| {
        if (i < 1) {
            ctx.resetPoint(start);
            return null;
        }
        return .{ .integer = @intCast(i) };
    }
    const i = integerValue(ctx) orelse return null;
    return .{ .integer = @intCast(@max(i, 1)) };
}

/// CSS Multi-column 1 §7 `column-fill: auto | balance`.
pub fn columnFill(ctx: *Context) ?types.ColumnFill {
    return keyword(ctx, types.ColumnFill, &.{ .{ "auto", .auto }, .{ "balance", .balance } });
}

/// CSS Multi-column 1 §6 `column-span: none | all`.
pub fn columnSpan(ctx: *Context) ?types.ColumnSpan {
    return keyword(ctx, types.ColumnSpan, &.{ .{ "none", .none }, .{ "all", .all } });
}

/// CSS Multi-column 1 §4.3 `column-rule-width: <line-width>` (non-negative).
pub fn columnRuleWidth(ctx: *Context) ?types.BorderWidth {
    return outlineWidth(ctx);
}

/// CSS Fragmentation 3 §3.1 `break-before` / `break-after`.
pub fn breakBetween(ctx: *Context) ?types.BreakBetween {
    return keyword(ctx, types.BreakBetween, &.{
        .{ "auto", .auto },           .{ "avoid", .avoid }, .{ "avoid-page", .avoid_page }, .{ "page", .page },
        .{ "left", .left },           .{ "right", .right }, .{ "recto", .recto },           .{ "verso", .verso },
        .{ "avoid-column", .avoid_column }, .{ "column", .column },
    });
}

/// CSS Fragmentation 3 §3.2 `break-inside`.
pub fn breakInside(ctx: *Context) ?types.BreakInside {
    return keyword(ctx, types.BreakInside, &.{
        .{ "auto", .auto }, .{ "avoid", .avoid }, .{ "avoid-page", .avoid_page }, .{ "avoid-column", .avoid_column },
    });
}

/// CSS 2.1 §13.3.1 / CSS Fragmentation 3 §3.1, legacy `page-break-before` /
/// `page-break-after`: `auto | always | avoid | left | right`, `always` being `page`.
pub fn pageBreakBetween(ctx: *Context) ?types.BreakBetween {
    return keyword(ctx, types.BreakBetween, &.{
        .{ "auto", .auto }, .{ "always", .page }, .{ "avoid", .avoid }, .{ "left", .left }, .{ "right", .right },
    });
}

/// Legacy `page-break-inside: auto | avoid` (CSS Fragmentation 3 §3.1).
pub fn pageBreakInside(ctx: *Context) ?types.BreakInside {
    return keyword(ctx, types.BreakInside, &.{ .{ "auto", .auto }, .{ "avoid", .avoid } });
}

/// Legacy `-webkit-column-break-before` / `-after`: `auto | always | avoid`, `always`
/// being `column` and `avoid` being `avoid` (Chromium 145 measured: not `avoid-column`).
pub fn webkitColumnBreakBetween(ctx: *Context) ?types.BreakBetween {
    return keyword(ctx, types.BreakBetween, &.{ .{ "auto", .auto }, .{ "always", .column }, .{ "avoid", .avoid } });
}

/// Legacy `-webkit-column-break-inside: auto | avoid` (`avoid` is `avoid`, as Chromium:
/// measured `break-inside=avoid`).
pub fn webkitColumnBreakInside(ctx: *Context) ?types.BreakInside {
    return keyword(ctx, types.BreakInside, &.{ .{ "auto", .auto }, .{ "avoid", .avoid } });
}

/// CSS Fragmentation 3 §3.3 `orphans` / `widows`: `<integer [1,∞]>`.
pub fn lineCount(ctx: *Context) ?types.LineCount {
    const start = ctx.savePoint();
    if (integer(ctx)) |i| {
        if (i < 1) {
            ctx.resetPoint(start);
            return null;
        }
        return @intCast(i);
    }
    const i = integerValue(ctx) orelse return null;
    return @intCast(@max(i, 1));
}

pub fn captionSide(ctx: *Context) ?types.CaptionSide {
    return keyword(ctx, types.CaptionSide, &.{
        .{ "top", .top },
        .{ "bottom", .bottom },
    });
}

pub fn inlineDirection(ctx: *Context) ?types.InlineDirection {
    return keyword(ctx, types.InlineDirection, &.{
        .{ "ltr", .ltr },
        .{ "rtl", .rtl },
    });
}

pub fn borderCollapse(ctx: *Context) ?types.BorderCollapse {
    return keyword(ctx, types.BorderCollapse, &.{
        .{ "separate", .separate },
        .{ "collapse", .collapse },
    });
}

pub fn verticalAlign(ctx: *Context) ?types.VerticalAlign {
    return keyword(ctx, types.VerticalAlign, &.{
        .{ "baseline", .baseline },
        .{ "sub", .sub },
        .{ "super", .super },
        .{ "text-top", .text_top },
        .{ "text-bottom", .text_bottom },
        .{ "top", .top },
        .{ "middle", .middle },
        .{ "bottom", .bottom },
        .{ "-webkit-baseline-middle", .baseline_middle },
    }) orelse lengthPercentage(ctx, types.VerticalAlign);
}

pub fn visibility(ctx: *Context) ?types.Visibility {
    return keyword(ctx, types.Visibility, &.{
        .{ "visible", .visible },
        .{ "hidden", .hidden },
        .{ "collapse", .collapse },
    });
}

pub fn pointerEvents(ctx: *Context) ?types.PointerEvents {
    return keyword(ctx, types.PointerEvents, &.{
        .{ "auto", .auto },
        .{ "none", .none },
        .{ "visiblepainted", .visible_painted },
        .{ "visiblefill", .visible_fill },
        .{ "visiblestroke", .visible_stroke },
        .{ "visible", .visible },
        .{ "painted", .painted },
        .{ "fill", .fill },
        .{ "stroke", .stroke },
        .{ "bounding-box", .bounding_box },
        .{ "all", .all },
    });
}

pub fn userSelect(ctx: *Context) ?types.UserSelect {
    return keyword(ctx, types.UserSelect, &.{
        .{ "auto", .auto },
        .{ "text", .text },
        .{ "none", .none },
        .{ "all", .all },
        .{ "contain", .contain },
    });
}

/// CSS-UI-3 §8.1 `cursor` keywords. Keyword table built from the enum so the
/// two cannot drift: `context_menu` <-> `context-menu`.
pub fn cursor(ctx: *Context) ?types.Cursor {
    const fields = @typeInfo(types.Cursor).@"enum".fields;
    comptime var table: [fields.len]struct { []const u8, types.Cursor } = undefined;
    inline for (fields, 0..) |f, i| {
        comptime var name: [f.name.len]u8 = undefined;
        inline for (f.name, 0..) |ch, j| name[j] = if (ch == '_') '-' else ch;
        const final = name;
        table[i] = .{ &final, @enumFromInt(f.value) };
    }
    const final_table = table;
    return keyword(ctx, types.Cursor, &final_table);
}

/// Parse border-spacing: <length>. Returns layout units (4 units = 1px).
pub fn borderSpacing(ctx: *Context) ?types.BorderSpacing {
    const h = parseLength(ctx) orelse return null;
    if (h.number() < 0) return null;
    if (ctx.empty()) return .{ .h = h, .v = h };
    const v = parseLength(ctx) orelse return null;
    if (v.number() < 0) return null;
    return .{ .h = h, .v = v };
}

/// `row-gap` / `column-gap`: normal | <length-percentage [0,∞]> (CSS Box Alignment 3
/// §8.1); `normal` is 0 in a flex or grid container.
pub fn gap(ctx: *Context) ?types.Gap {
    if (keyword(ctx, enum { normal }, &.{.{ "normal", .normal }})) |_| return .normal;
    const save = ctx.savePoint();
    const value = lengthPercentage(ctx, types.LengthPercentage) orelse return null;
    const negative = switch (value) {
        .px, .em, .rem => |v| v < 0,
        .percentage => |p| p.number < 0,
        .calc => false,
    };
    if (negative) {
        ctx.resetPoint(save);
        return null;
    }
    return switch (value) {
        .px => |v| .{ .px = v },
        .em => |v| .{ .em = v },
        .rem => |v| .{ .rem = v },
        .percentage => |p| .{ .percentage = p },
        .calc => |c| .{ .calc = c },
    };
}

/// Parse line-height: <length> | <number> | normal.
/// Encoding: 0 = normal, >0 = absolute layout units, <0 = number factor × -1000
/// (deferred resolution against element's font-size at layout time).
/// normal | <number [0,∞]> | <length-percentage [0,∞]>
pub fn lineHeight(ctx: *Context) ?types.LineHeight {
    const save = ctx.savePoint();
    if (keyword(ctx, enum { normal }, &.{.{ "normal", .normal }})) |_| {
        return .normal;
    }
    ctx.resetPoint(save);
    if (parseNumberFactor(ctx)) |factor| return .{ .number = factor };
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        // A math function (CSS Values 4 §10): a <number> or a
        // <length-percentage> by the type of its calculation, clamped to the
        // property's range [0,∞] where it folds to one quantity (§10.12). One
        // that does not fold to a sum (min() / max() over different units) is
        // not supported.
        .function => {
            if (!zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, item.index)) return null;
            const env = ctx.env orelse return null;
            const value = (zss.values.calc.parseNumberOrLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index, .{
                .percentages = true,
                .viewport_width_px = ctx.viewport_width_px,
                .viewport_height_px = ctx.viewport_height_px,
            }) catch return null) orelse return null;
            switch (value) {
                .number => |n| return .{ .number = @max(n, 0) },
                .length => |v| switch (v) {
                    .node => return null,
                    .linear => |l| {
                        const em = l.em + l.percentage / 100.0;
                        if (em == 0 and l.rem == 0) return .{ .length = @max(l.px, 0) };
                        if (l.px == 0 and l.rem == 0) return .{ .em = @max(em, 0) };
                        if (l.px == 0 and em == 0) return .{ .rem = @max(l.rem, 0) };
                        return .{ .mixed = .{ .px = l.px, .em = em, .rem = l.rem } };
                    },
                },
            }
        },
        // Percentage tokens hold the number as written (150% = 150).
        .token_percentage => {
            const number = item.index.extra(ctx.ast).number orelse return null;
            if (number < 0) return null;
            return .{ .em = number / 100.0 };
        },
        .token_dimension => {
            var children = item.index.children(ctx.ast);
            if (children.nextSkipSpaces(ctx.ast)) |unit_index| {
                // A dimension's extra is its number (null when it has none).
                const number: f32 = item.index.extra(ctx.ast).number orelse return null;
                if (number < 0) return null;
                switch (unit_index.extra(ctx.ast).unit orelse return null) {
                    .em => return .{ .em = number },
                    .rem => return .{ .rem = number },
                    else => {},
                }
            }
        },
        else => {},
    }
    ctx.resetPoint(item.index);
    const px = parseLengthPx(ctx) orelse return null;
    if (px < 0) return null;
    return .{ .length = px };
}

/// `letter-spacing` / `word-spacing`: `normal | <length-percentage>` (CSS Text 3
/// §7, percentages from CSS Text 4 §9, as Chromium parses them), negative values
/// allowed. A math function that does not fold to a sum (min() / max() over
/// different units) is rejected.
pub fn spacing(ctx: *Context) ?types.Spacing {
    if (keyword(ctx, enum { normal }, &.{.{ "normal", .normal }})) |_| return .normal;
    const save = ctx.savePoint();
    const item = ctx.next() orelse return null;
    if (item.tag == .function) {
        if (!zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, item.index)) return null;
        const env = ctx.env orelse return null;
        const value = (zss.values.calc.parseLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index, .{
            .percentages = true,
            .viewport_width_px = ctx.viewport_width_px,
            .viewport_height_px = ctx.viewport_height_px,
        }) catch return null) orelse return null;
        return switch (value) {
            .linear => |l| .{ .linear = .{ .px = l.px, .em = l.em, .rem = l.rem, .percentage = l.percentage } },
            .node => null,
        };
    }
    ctx.resetPoint(save);
    const value = length(ctx, types.LengthPercentage) orelse percentage(ctx, types.LengthPercentage) orelse return null;
    return switch (value) {
        .px => |v| .{ .linear = .{ .px = v } },
        .em => |v| .{ .linear = .{ .em = v } },
        .rem => |v| .{ .linear = .{ .rem = v } },
        .percentage => |p| .{ .linear = .{ .percentage = p.number } },
        .calc => null,
    };
}

/// `text-indent`: `<length-percentage>` (CSS Text 3 §8.1), negative values allowed;
/// the `hanging` and `each-line` keywords are not parsed (Chromium rejects them).
pub fn textIndent(ctx: *Context) ?types.TextIndent {
    if (keyword(ctx, enum { normal }, &.{.{ "normal", .normal }})) |_| return null;
    const s = spacing(ctx) orelse return null;
    return switch (s) {
        .normal => null,
        .length => |l| .{ .length = .{ .px = l.px, .percentage = l.percentage } },
        .linear => |l| .{ .linear = .{ .px = l.px, .em = l.em, .rem = l.rem, .percentage = l.percentage } },
    };
}

/// Parse a unitless number factor (CSS <number> for line-height).
fn parseNumberFactor(ctx: *Context) ?f32 {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_number => {
            const num = item.index.extra(ctx.ast).number orelse return null;
            if (num >= 0) return num;
            ctx.resetPoint(item.index);
            return null;
        },
        .token_integer => {
            const int_val = item.index.extra(ctx.ast).integer orelse return null;
            if (int_val >= 0) return @floatFromInt(int_val);
            ctx.resetPoint(item.index);
            return null;
        },
        else => {
            ctx.resetPoint(item.index);
            return null;
        },
    }
}

/// Shared helper: parse a <length> token and convert to layout units.
fn parseLengthToUnits(ctx: *Context) ?@import("../zss.zig").math.Unit {
    const px = parseLengthPx(ctx) orelse return null;
    return pxToUnits(px);
}

/// A length in px as layout units, as `Layout/solve.zig length` (Blink's
/// `LayoutUnit(float)`: truncated, clamped to the range).
fn pxToUnits(px: f32) @import("../zss.zig").math.Unit {
    const units_per_pixel: f32 = @floatFromInt(@import("../zss.zig").math.units_per_pixel);
    return zss.math.unitsFromFloat(zss.values.calc.clampPx(px) * units_per_pixel);
}

/// A <length> in absolute units, in CSS px, or a unitless 0 (a font-relative length is
/// not one: `parseLength`).
fn parseLengthPx(ctx: *Context) ?f32 {
    const save = ctx.savePoint();
    const length_value = parseLength(ctx) orelse return null;
    return switch (length_value) {
        .px => |px| px,
        .em, .rem => {
            ctx.resetPoint(save);
            return null;
        },
    };
}

/// A <length>, font-relative units kept (CSS Values 4 §6.1), or a unitless 0.
fn parseLength(ctx: *Context) ?types.Length {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_dimension => {
            const index = item.index;
            var children = index.children(ctx.ast);
            const unit_index = children.nextSkipSpaces(ctx.ast).?;
            // Dimension tokens can have integer or float numeric value
            const number: f32 = index.extra(ctx.ast).number orelse blk: {
                const int_val = index.extra(ctx.ast).integer orelse return null;
                break :blk @floatFromInt(int_val);
            };
            const unit = unit_index.extra(ctx.ast).unit orelse return null;
            return switch (unit) {
                .em => .{ .em = number },
                .rem => .{ .rem = number },
                else => .{ .px = absLength(ctx, unit, number) orelse return null },
            };
        },
        .token_integer => {
            const int_val = item.index.extra(ctx.ast).integer orelse return null;
            if (int_val == 0) return .{ .px = 0 };
            return null;
        },
        else => {
            ctx.resetPoint(item.index);
            return null;
        },
    }
}

/// `linear-gradient()` / `repeating-linear-gradient()` (CSS Images 3 §3.1, §3.5):
///   [ <angle> | to <side-or-corner> ]? , <color-stop-list>
/// `radial-gradient()` / `repeating-radial-gradient()` (§3.2):
///   [ <radial-shape> || <radial-size> ]? [ at <position> ]? , <color-stop-list>
/// with the color stop list of CSS Images 4 §3.5.1 (one stop is a list, a stop has up
/// to two positions, a color hint may stand between two stops). A unitless 0 is an
/// angle here (as in browsers). The `<color-interpolation-method>` of CSS Images 4
/// §3.1 before or after the head. Not parsed, so not a gradient: a `calc()` as a stop position or a radial size (Chromium rejects
/// the latter too), conic gradients, the prefixed forms. Consumes nothing on failure.
pub fn gradient(ctx: *Context, env: *Environment) !?*const types.Gradient {
    const item = ctx.next() orelse return null;
    if (item.tag != .function) {
        ctx.resetPoint(item.index);
        return null;
    }
    const Form = struct { radial: bool, repeating: bool };
    const form = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), Form, &.{
        .{ "linear-gradient", .{ .radial = false, .repeating = false } },
        .{ "repeating-linear-gradient", .{ .radial = false, .repeating = true } },
        .{ "radial-gradient", .{ .radial = true, .repeating = false } },
        .{ "repeating-radial-gradient", .{ .radial = true, .repeating = true } },
    }) orelse {
        ctx.resetPoint(item.index);
        return null;
    };
    var stops: std.ArrayListUnmanaged(types.Gradient.Stop) = .empty;
    defer stops.deinit(env.allocator);
    const state = ctx.enterSequence(item.index);
    var interpolation: ?types.Gradient.Interpolation = null;
    const kind: ?types.Gradient.Kind = blk: {
        // CSS Images 4 §3.1, §3.2.1: [ <head> || <color-interpolation-method> ]? ,
        var given = false;
        switch (colorInterpolationMethod(ctx)) {
            .absent => {},
            .invalid => break :blk null,
            .method => |m| {
                interpolation = m;
                given = true;
            },
        }
        const head: types.Gradient.Kind = if (form.radial) r: {
            const r = radialGradientHead(ctx) orelse break :blk null;
            given = given or r.given;
            break :r .{ .radial = r.value };
        } else l: {
            const l = linearGradientHead(ctx) orelse break :blk null;
            given = given or l.given;
            break :l .{ .linear = l.value };
        };
        if (interpolation == null) switch (colorInterpolationMethod(ctx)) {
            .absent => {},
            .invalid => break :blk null,
            .method => |m| {
                interpolation = m;
                given = true;
            },
        };
        if (given) {
            const comma = ctx.next() orelse break :blk null;
            if (comma.tag != .token_comma) break :blk null;
        }
        if (!(gradientStops(ctx, env.allocator, &stops) catch |err| {
            ctx.resetState(state);
            return err;
        })) break :blk null;
        break :blk head;
    };
    ctx.resetState(state);
    const k = kind orelse {
        ctx.resetPoint(item.index);
        return null;
    };
    return try env.internGradient(.{ .repeating = form.repeating, .kind = k, .stops = stops.items, .interpolation = interpolation });
}

/// What comes before the color stops of a radial gradient, without the comma
/// (CSS Images 3 §3.2.1); `given` when anything was. A circle's size is one <length>; an
/// ellipse's two <length-percentage>; neither is negative. The shape left out is a
/// circle for one length and an ellipse otherwise.
fn radialGradientHead(ctx: *Context) ?Head(types.Gradient.Radial) {
    const Radial = types.Gradient.Radial;
    var shape: ?Radial.Shape = null;
    var size: ?Radial.RadialSize = null;
    // Lengths given for the size: 0, 1 (a circle's radius) or 2 (an ellipse's).
    var lengths: u2 = 0;
    var any = false;
    for (0..2) |_| {
        if (shape == null) if (keyword(ctx, Radial.Shape, &.{ .{ "circle", .circle }, .{ "ellipse", .ellipse } })) |s| {
            shape = s;
            any = true;
            continue;
        };
        if (size == null) {
            if (keyword(ctx, Radial.Extent, &.{
                .{ "closest-side", .closest_side },
                .{ "closest-corner", .closest_corner },
                .{ "farthest-side", .farthest_side },
                .{ "farthest-corner", .farthest_corner },
            })) |e| {
                size = .{ .extent = e };
                any = true;
                continue;
            }
            if (radialLength(ctx)) |first_or_invalid| {
                const first = first_or_invalid orelse return null;
                if (radialLength(ctx)) |second_or_invalid| {
                    const second = second_or_invalid orelse return null;
                    size = .{ .explicit = .{ first, second } };
                    lengths = 2;
                } else {
                    // One value: a circle's radius, a length only.
                    if (first == .percentage) return null;
                    if (first == .calc) if (ctx.env) |env| if (env.calc.hasPercentage(first.calc.id)) return null;
                    size = .{ .explicit = .{ first, first } };
                    lengths = 1;
                }
                any = true;
                continue;
            }
        }
        break;
    }
    const sz: Radial.RadialSize = size orelse .{ .extent = .farthest_corner };
    // The shape left out: a circle for one length, else an ellipse. A circle takes one
    // length, an ellipse two values.
    const shp: Radial.Shape = shape orelse if (lengths == 1) .circle else .ellipse;
    switch (shp) {
        .circle => if (lengths == 2) return null,
        .ellipse => if (lengths == 1) return null,
    }
    var center: types.BackgroundPosition = Radial.center;
    if (keyword(ctx, bool, &.{.{ "at", true }})) |_| {
        center = background.maskPosition(ctx) orelse return null;
        any = true;
    }
    return .{ .value = .{ .shape = shp, .size = sz, .position = center }, .given = any };
}

fn Head(comptime T: type) type {
    return struct { value: T, given: bool };
}

/// A radial gradient's explicit size (`<length-percentage [0,∞]>`): null when there is
/// none; null inside when it is a negative literal (invalid). A math function is clamped
/// to 0 (CSS Values 4 §10.12): one that folded here at once, the rest where it is
/// resolved.
fn radialLength(ctx: *Context) ??types.Gradient.Offset {
    const start = ctx.next() orelse return null;
    const math = start.tag == .function;
    ctx.resetPoint(start.index);
    const v = gradientOffset(ctx) orelse return null;
    switch (v) {
        .calc => return v,
        inline else => |n, tag| if (n < 0) {
            if (!math) return @as(?types.Gradient.Offset, null);
            return @unionInit(types.Gradient.Offset, @tagName(tag), 0);
        },
    }
    return v;
}

/// A <length-percentage> of a gradient: a stop or hint position, or a radial size.
/// A math function with font-metric terms (`ex`, `ch`, `cap`, `ic`, `lh`) is rejected:
/// the interned definition has no element's font metrics to resolve them (not done).
fn gradientOffset(ctx: *Context) ?types.Gradient.Offset {
    const start = ctx.savePoint();
    const v = lengthPercentage(ctx, types.Gradient.Offset) orelse return null;
    if (v == .calc and v.calc.metrics != .none) {
        ctx.resetPoint(start);
        return null;
    }
    return v;
}

/// What comes before the color stops of a linear gradient, without the comma; `given`
/// when anything was.
fn linearGradientHead(ctx: *Context) ?Head(types.Gradient.Direction) {
    const Gradient = types.Gradient;
    var direction: ?Gradient.Direction = null;
    if (angle(ctx)) |degrees| {
        direction = .{ .angle = degrees };
    } else if (keyword(ctx, bool, &.{.{ "to", true }})) |_| {
        var x: Gradient.Horizontal = .none;
        var y: Gradient.Vertical = .none;
        for (0..2) |_| {
            if (x == .none) if (keyword(ctx, Gradient.Horizontal, &.{ .{ "left", .left }, .{ "right", .right } })) |v| {
                x = v;
                continue;
            };
            if (y == .none) if (keyword(ctx, Gradient.Vertical, &.{ .{ "top", .top }, .{ "bottom", .bottom } })) |v| {
                y = v;
                continue;
            };
            break;
        }
        if (x == .none and y == .none) return null;
        direction = .{ .to = .{ .x = x, .y = y } };
    } else if (ctx.next()) |item| {
        const zero = item.tag == .token_integer and (item.index.extra(ctx.ast).integer orelse 1) == 0;
        if (zero) direction = .{ .angle = 0 } else ctx.resetPoint(item.index);
    }
    return .{ .value = direction orelse Gradient.to_bottom, .given = direction != null };
}

/// A <color-stop-list> to the end of the arguments; false when it is not one.
fn gradientStops(ctx: *Context, allocator: Allocator, stops: *std.ArrayListUnmanaged(types.Gradient.Stop)) !bool {
    var last_is_hint = false;
    while (true) {
        if (color(ctx)) |stop_color| {
            const first = gradientOffset(ctx);
            const second = if (first != null) gradientOffset(ctx) else null;
            try stops.append(allocator, .{ .color = stop_color, .position = first });
            if (second) |pos| try stops.append(allocator, .{ .color = stop_color, .position = pos });
            last_is_hint = false;
        } else if (gradientOffset(ctx)) |hint| {
            // A hint stands between two color stops.
            if (stops.items.len == 0 or last_is_hint) return false;
            try stops.append(allocator, .{ .color = null, .position = hint });
            last_is_hint = true;
        } else return false;
        const comma = ctx.next() orelse break;
        if (comma.tag != .token_comma) return false;
    }
    return !last_is_hint;
}

/// Parse a color and return its RGBA u32 value.
fn parseColorRgba(ctx: *Context) ?u32 {
    // Try named color
    if (identifier(ctx)) |ident| {
        if (ctx.source_code.mapIdentifierValue(ident, u32, &namedColorKVs)) |rgba| {
            return rgba;
        }
    }
    // Try hex color
    if (hash(ctx)) |loc| blk: {
        var digits: @Vector(8, u8) = undefined;
        const len = len: {
            var iterator = ctx.source_code.hashIdTokenIterator(loc);
            var index: u4 = 0;
            while (iterator.next()) |codepoint| : (index += 1) {
                if (index == 8) break :blk;
                digits[index] = zss.unicode.hexDigitToNumber(codepoint) catch break :blk;
            }
            break :len index;
        };
        const rgba_vec: @Vector(4, u8) = sw: switch (len) {
            3 => { digits[3] = 0xF; continue :sw 4; },
            4 => {
                const vec = @shuffle(u8, digits, undefined, @Vector(4, i32){ 0, 1, 2, 3 });
                break :sw (vec << @splat(4)) | vec;
            },
            6 => { digits[6] = 0xF; digits[7] = 0xF; continue :sw 8; },
            8 => {
                const vec1 = @shuffle(u8, digits, undefined, @Vector(4, i32){ 0, 2, 4, 6 });
                const vec2 = @shuffle(u8, digits, undefined, @Vector(4, i32){ 1, 3, 5, 7 });
                break :sw (vec1 << @splat(4)) | vec2;
            },
            else => break :blk,
        };
        var rgba = std.mem.bytesToValue(u32, &@as([4]u8, rgba_vec));
        rgba = std.mem.bigToNative(u32, rgba);
        return rgba;
    }
    return null;
}

pub fn opacity(ctx: *Context) ?types.Opacity {
    const item = ctx.next() orelse return null;
    const value: f32 = switch (item.tag) {
        .token_integer => if (item.index.extra(ctx.ast).integer) |i| @as(f32, @floatFromInt(i)) else null,
        .token_number => item.index.extra(ctx.ast).number,
        .token_percentage => if (item.index.extra(ctx.ast).number) |n| n / 100.0 else null,
        else => null,
    } orelse {
        ctx.resetPoint(item.index);
        return null;
    };
    // Clamp opacity to 0.0-1.0 range
    return @max(0.0, @min(1.0, value));
}

// Spec: CSS 2.2
// auto | <integer>
pub fn zIndex(ctx: *Context) ?types.ZIndex {
    if (integer(ctx)) |int| {
        return .{ .integer = int };
    } else {
        return keyword(ctx, types.ZIndex, &.{.{ "auto", .auto }});
    }
}

// Spec: CSS 2.2
// Syntax: <length> | thin | medium | thick
pub fn borderWidth(ctx: *Context) ?types.BorderWidth {
    return length(ctx, types.BorderWidth) orelse
        keyword(ctx, types.BorderWidth, &.{
            .{ "thin", .thin },
            .{ "medium", .medium },
            .{ "thick", .thick },
        });
}

/// One radius of a corner (CSS Backgrounds 3 §5.1): `<length-percentage [0,∞]>`. A
/// negative length or percentage is invalid; a math function is clamped where it is
/// used. A math function that does not fold to a sum of a length and a percentage
/// (`min()` / `max()` / `clamp()` with a percentage in it) is rejected: the box tree
/// keeps a radius as a length plus a percentage of the border box.
pub fn borderRadius(ctx: *Context) ?types.LengthPercentage {
    const start = ctx.next() orelse return null;
    ctx.resetPoint(start.index);
    const value = lengthPercentage(ctx, types.LengthPercentage) orelse return null;
    const ok = switch (value) {
        .px, .em, .rem => |v| v >= 0,
        .percentage => |p| p.number >= 0,
        .calc => |c| blk: {
            const env = ctx.env orelse break :blk false;
            break :blk env.calc.linearOf(c.id) != null or !env.calc.hasPercentage(c.id);
        },
    };
    if (!ok) {
        ctx.resetPoint(start.index);
        return null;
    }
    return value;
}

// Spec: CSS Backgrounds and Borders Level 3
// Syntax: <line-style> = none | hidden | dotted | dashed | solid | double | groove | ridge | inset | outset
pub fn borderStyle(ctx: *Context) ?types.BorderStyle {
    return keyword(ctx, types.BorderStyle, &.{
        .{ "none", .none },
        .{ "hidden", .hidden },
        .{ "dotted", .dotted },
        .{ "dashed", .dashed },
        .{ "solid", .solid },
        .{ "double", .double },
        .{ "groove", .groove },
        .{ "ridge", .ridge },
        .{ "inset", .inset },
        .{ "outset", .outset },
    });
}

test "value parsers" {
    const ns = struct {
        fn expectValue(comptime parser: anytype, input: []const u8, expected: ExpectedType(parser)) !void {
            const actual = try runParser(parser, input);
            if (expected) |expected_payload| {
                if (actual) |actual_payload| {
                    errdefer std.debug.print("Expected: {}\nActual: {}\n", .{ expected_payload, actual_payload });
                    return std.testing.expectEqual(expected_payload, actual_payload);
                } else {
                    errdefer std.debug.print("Expected: {}, found: null\n", .{expected_payload});
                    return error.TestExpectedEqual;
                }
            } else {
                errdefer std.debug.print("Expected: null, found: {}\n", .{actual.?});
                return std.testing.expect(actual == null);
            }
        }

        fn runParser(comptime parser: anytype, input: []const u8) !ExpectedType(parser) {
            const allocator = std.testing.allocator;

            const source_code = try SourceCode.init(input);
            var ast, const component_list_index = blk: {
                var syntax_parser = zss.syntax.Parser.init(source_code, allocator);
                defer syntax_parser.deinit();
                break :blk try syntax_parser.parseListOfComponentValues(allocator);
            };
            defer ast.deinit(allocator);

            var ctx = Context.init(ast, source_code);
            _ = ctx.enterSequence(component_list_index);

            switch (std.meta.ArgsTuple(@TypeOf(parser))) {
                struct { *Context } => return parser(&ctx),
                struct { *Context, Urls.Managed } => {
                    var env = Environment.init(allocator, &.empty_document, .all_insensitive, .no_quirks);
                    defer env.deinit();
                    var urls = Urls.init(&env);
                    defer urls.deinit(allocator);
                    const value = try parser(&ctx, urls.toManaged(allocator, &env));
                    urls.commit(&env);
                    return value;
                },
                else => |T| @compileError(@typeName(T) ++ " is not a supported argument list for a value parser"),
            }
        }

        fn ExpectedType(comptime parser: anytype) type {
            const return_type = @typeInfo(@TypeOf(parser)).@"fn".return_type.?;
            return switch (@typeInfo(return_type)) {
                .error_union => |eu| eu.payload,
                .optional => return_type,
                else => comptime unreachable,
            };
        }

        const LengthPercentage = union(enum) { px: f32, percentage: f32 };

        fn lengthPercentage(ctx: *Context) ?LengthPercentage {
            return zss.values.parse.lengthPercentage(ctx, LengthPercentage);
        }

        const LengthPercentageAuto = union(enum) { px: f32, percentage: f32, auto };

        fn lengthPercentageAuto(ctx: *Context) ?LengthPercentageAuto {
            return zss.values.parse.lengthPercentageAuto(ctx, LengthPercentageAuto);
        }

        const LengthPercentageNone = union(enum) { px: f32, percentage: f32, none };

        fn lengthPercentageNone(ctx: *Context) ?LengthPercentageNone {
            return zss.values.parse.lengthPercentageNone(ctx, LengthPercentageNone);
        }
    };

    try ns.expectValue(display, "block", .block);
    try ns.expectValue(display, "inline", .@"inline");

    try ns.expectValue(position, "static", .static);

    try ns.expectValue(float, "left", .left);
    try ns.expectValue(float, "right", .right);
    try ns.expectValue(float, "none", .none);

    try ns.expectValue(zIndex, "42", .{ .integer = 42 });
    try ns.expectValue(zIndex, "-42", .{ .integer = -42 });
    try ns.expectValue(zIndex, "auto", .auto);
    // An <integer> past i32 is clamped (CSS Syntax 3 §4.3.12, Chromium).
    try ns.expectValue(zIndex, "9999999999999999", .{ .integer = std.math.maxInt(i32) });
    try ns.expectValue(zIndex, "-9999999999999999", .{ .integer = std.math.minInt(i32) });

    try ns.expectValue(ns.lengthPercentage, "5px", .{ .px = 5 });
    try ns.expectValue(ns.lengthPercentage, "5%", .{ .percentage = 0.05 });
    try ns.expectValue(ns.lengthPercentage, "5", null);
    try ns.expectValue(ns.lengthPercentage, "auto", null);

    try ns.expectValue(ns.lengthPercentageAuto, "5px", .{ .px = 5 });
    try ns.expectValue(ns.lengthPercentageAuto, "5%", .{ .percentage = 0.05 });
    try ns.expectValue(ns.lengthPercentageAuto, "5", null);
    try ns.expectValue(ns.lengthPercentageAuto, "auto", .auto);

    try ns.expectValue(ns.lengthPercentageNone, "5px", .{ .px = 5 });
    try ns.expectValue(ns.lengthPercentageNone, "5%", .{ .percentage = 0.05 });
    try ns.expectValue(ns.lengthPercentageNone, "5", null);
    try ns.expectValue(ns.lengthPercentageNone, "auto", null);
    try ns.expectValue(ns.lengthPercentageNone, "none", .none);

    try ns.expectValue(borderWidth, "5px", .{ .px = 5 });
    try ns.expectValue(borderWidth, "thin", .thin);
    try ns.expectValue(borderWidth, "medium", .medium);
    try ns.expectValue(borderWidth, "thick", .thick);

    try ns.expectValue(background.image, "none", .none);
    _ = try ns.runParser(background.image, "url(abcd)");
    _ = try ns.runParser(background.image, "url( \"abcd\" )");
    _ = try ns.runParser(background.image, "src(\"wxyz\")");
    try ns.expectValue(background.image, "invalid", null);

    try ns.expectValue(background.repeat, "repeat-x", .{ .x = .repeat, .y = .no_repeat });
    try ns.expectValue(background.repeat, "repeat-y", .{ .x = .no_repeat, .y = .repeat });
    try ns.expectValue(background.repeat, "repeat", .{ .x = .repeat, .y = .repeat });
    try ns.expectValue(background.repeat, "space", .{ .x = .space, .y = .space });
    try ns.expectValue(background.repeat, "round", .{ .x = .round, .y = .round });
    try ns.expectValue(background.repeat, "no-repeat", .{ .x = .no_repeat, .y = .no_repeat });
    try ns.expectValue(background.repeat, "invalid", null);
    try ns.expectValue(background.repeat, "repeat space", .{ .x = .repeat, .y = .space });
    try ns.expectValue(background.repeat, "round no-repeat", .{ .x = .round, .y = .no_repeat });
    try ns.expectValue(background.repeat, "invalid space", null);
    try ns.expectValue(background.repeat, "space invalid", .{ .x = .space, .y = .space });
    try ns.expectValue(background.repeat, "repeat-x invalid", .{ .x = .repeat, .y = .no_repeat });

    try ns.expectValue(background.attachment, "scroll", .scroll);
    try ns.expectValue(background.attachment, "fixed", .fixed);
    try ns.expectValue(background.attachment, "local", .local);

    try ns.expectValue(background.position, "center", .{
        .x = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "left", .{
        .x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "top", .{
        .x = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "50%", .{
        .x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 50 } } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "50px", .{
        .x = .{ .side = .start, .offset = .{ .px = 50 } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "left top", .{
        .x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "left center", .{
        .x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "center right", .{
        .x = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "50px right", .{
        .x = .{ .side = .start, .offset = .{ .px = 50 } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "right center", .{
        .x = .{ .side = .end, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "center center 50%", .{
        .x = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "left center 20px", .{
        .x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
    });
    try ns.expectValue(background.position, "left 20px bottom 50%", .{
        .x = .{ .side = .start, .offset = .{ .px = 20 } },
        .y = .{ .side = .end, .offset = .{ .percentage = .{ .number = 50 } } },
    });
    try ns.expectValue(background.position, "center bottom 50%", .{
        .x = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .end, .offset = .{ .percentage = .{ .number = 50 } } },
    });
    try ns.expectValue(background.position, "bottom 50% center", .{
        .x = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
        .y = .{ .side = .end, .offset = .{ .percentage = .{ .number = 50 } } },
    });
    try ns.expectValue(background.position, "bottom 50% left 20px", .{
        .x = .{ .side = .start, .offset = .{ .px = 20 } },
        .y = .{ .side = .end, .offset = .{ .percentage = .{ .number = 50 } } },
    });

    try ns.expectValue(background.clip, "border-box", .border_box);
    try ns.expectValue(background.clip, "padding-box", .padding_box);
    try ns.expectValue(background.clip, "content-box", .content_box);

    try ns.expectValue(background.origin, "border-box", .border_box);
    try ns.expectValue(background.origin, "padding-box", .padding_box);
    try ns.expectValue(background.origin, "content-box", .content_box);

    try ns.expectValue(background.size, "contain", .contain);
    try ns.expectValue(background.size, "cover", .cover);
    try ns.expectValue(background.size, "auto", .{ .size = .{ .width = .auto, .height = .auto } });
    try ns.expectValue(background.size, "auto auto", .{ .size = .{ .width = .auto, .height = .auto } });
    // CSS Backgrounds 3 §3.9: one value is the width; the height is `auto`.
    try ns.expectValue(background.size, "5px", .{ .size = .{ .width = .{ .px = 5 }, .height = .auto } });
    try ns.expectValue(background.size, "5px 5%", .{ .size = .{ .width = .{ .px = 5 }, .height = .{ .percentage = .{ .number = 5 } } } });

    try ns.expectValue(color, "currentColor", .current_color);
    try ns.expectValue(color, "transparent", .transparent);
    try ns.expectValue(color, "#abc", .{ .rgba = 0xaabbccff });
    try ns.expectValue(color, "#abcd", .{ .rgba = 0xaabbccdd });
    try ns.expectValue(color, "#123456", .{ .rgba = 0x123456ff });
    try ns.expectValue(color, "#12345678", .{ .rgba = 0x12345678 });

    // CSS Color 5 light-dark(): light mode renders the first argument.
    try ns.expectValue(color, "light-dark(#eee, #222)", .{ .rgba = 0xeeeeeeff });
    try ns.expectValue(color, "light-dark(red, blue)", .{ .rgba = 0xff0000ff });
    try ns.expectValue(color, "light-dark(rgb(1, 2, 3), #fff)", .{ .rgba = 0x010203ff });
    try ns.expectValue(color, "light-dark(#fff, transparent)", .{ .rgba = 0xffffffff });
    // Nested light-dark() in the dark argument is still validated.
    try ns.expectValue(color, "light-dark(#012, light-dark(#a00, #0a0))", .{ .rgba = 0x001122ff });
    // Malformed calls drop the declaration.
    try ns.expectValue(color, "light-dark(#eee)", null);
    try ns.expectValue(color, "light-dark(#eee,)", null);
    try ns.expectValue(color, "light-dark(#eee #222)", null);

    try ns.expectValue(borderStyle, "none", .none);
    try ns.expectValue(borderStyle, "ridge", .ridge);
}


// --- CSS Grid value parsers (CSS Grid Layout 2) ---

fn isSlash(ctx: *const Context, item: Context.Item) bool {
    return item.tag == .token_delim and ctx.source_code.text[@intFromEnum(item.index.location(ctx.ast))] == '/';
}

/// A `/` between the parts of a grid shorthand.
pub fn slash(ctx: *Context) bool {
    const item = ctx.next() orelse return false;
    if (isSlash(ctx, item)) return true;
    ctx.resetPoint(item.index);
    return false;
}

const GridIdentKind = enum { auto, span, reserved };

/// What an identifier is in a grid value: `auto`, `span`, a keyword that is no
/// <custom-ident> there (the CSS-wide keywords and `default`), or null for a name.
fn gridKeyword(ctx: *const Context, location: Location) ?GridIdentKind {
    return ctx.source_code.mapIdentifierValue(location, GridIdentKind, &.{
        .{ "auto", .auto },
        .{ "span", .span },
        .{ "initial", .reserved },
        .{ "inherit", .reserved },
        .{ "unset", .reserved },
        .{ "revert", .reserved },
        .{ "revert-layer", .reserved },
        .{ "default", .reserved },
    });
}

/// The id of the identifier at `location` as a line or area name (case-sensitive).
fn internGridIdentAt(ctx: *const Context, env: *Environment, location: Location) !?types.GridIdent {
    const name = try ctx.source_code.copyIdentifier(location, .{ .allocator = env.allocator });
    defer env.allocator.free(name);
    return env.internGridIdent(name);
}

/// <flex [0,∞]>: a dimension in `fr`.
fn gridFlex(ctx: *Context) ?f32 {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_dimension) flex: {
        var children = item.index.children(ctx.ast);
        const unit_index = children.nextSkipSpaces(ctx.ast) orelse break :flex;
        if (unit_index.extra(ctx.ast).unit != null) break :flex;
        if (!ctx.source_code.identifierEqlIgnoreCase(unit_index.location(ctx.ast), "fr")) break :flex;
        const extra = item.index.extra(ctx.ast);
        const number: f32 = extra.number orelse @floatFromInt(extra.integer orelse break :flex);
        if (number < 0) break :flex;
        return number;
    }
    ctx.resetPoint(item.index);
    return null;
}

/// <track-breadth> = <length-percentage [0,∞]> | <flex [0,∞]> | min-content |
/// max-content | auto; without the <flex> it is an <inflexible-breadth> (§7.2).
fn gridBreadth(ctx: *Context, flexible: bool) ?types.GridBreadth {
    if (keyword(ctx, types.GridBreadth, &.{
        .{ "auto", .auto },
        .{ "min-content", .min_content },
        .{ "max-content", .max_content },
    })) |breadth| return breadth;
    if (flexible) {
        if (gridFlex(ctx)) |factor| return .{ .fr = factor };
    }
    if (nonNegativeLengthPercentage(ctx, types.LengthPercentage)) |size| return .{ .size = size };
    return null;
}

/// <track-size> = <track-breadth> | minmax( <inflexible-breadth> , <track-breadth> ) |
/// fit-content( <length-percentage [0,∞]> ). Consumes nothing on failure.
pub fn gridTrackSize(ctx: *Context) ?types.GridTrackSize {
    const save = ctx.savePoint();
    if (gridBreadth(ctx, true)) |breadth| return types.GridTrackSize.fromBreadth(breadth);
    const item = ctx.next() orelse return null;
    if (item.tag == .function) function: {
        const Function = enum { minmax, fit_content };
        const function = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), Function, &.{
            .{ "minmax", .minmax },
            .{ "fit-content", .fit_content },
        }) orelse break :function;
        const state = ctx.enterSequence(item.index);
        defer ctx.resetState(state);
        switch (function) {
            .minmax => {
                const min = gridBreadth(ctx, false) orelse break :function;
                const comma = ctx.next() orelse break :function;
                if (comma.tag != .token_comma) break :function;
                const max = gridBreadth(ctx, true) orelse break :function;
                if (!ctx.empty()) break :function;
                return .{ .min = min, .max = max };
            },
            .fit_content => {
                const limit = nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse break :function;
                if (!ctx.empty()) break :function;
                return .{ .min = .auto, .max = .max_content, .fit_content = limit };
            },
        }
    }
    ctx.resetPoint(save);
    return null;
}

/// <fixed-size> (§7.2): a track size whose min or max sizing function is a
/// <length-percentage> — the only sizes allowed beside or in an auto-repeat.
fn gridIsFixedSize(track: types.GridTrackSize) bool {
    if (track.fit_content != null) return false;
    return track.min == .size or track.max == .size;
}

const GridTrackListBuilder = struct {
    allocator: Allocator,
    sections: [3]std.ArrayListUnmanaged(types.GridTrackSize) = .{ .empty, .empty, .empty },
    names: std.ArrayListUnmanaged(types.GridTrackList.LineName) = .empty,
    repeats: std.ArrayListUnmanaged(types.GridTrackList.Repeat) = .empty,
    auto_repeat: types.GridTrackList.AutoRepeat = .none,
    section: types.GridTrackList.Section = .leading,

    fn deinit(b: *GridTrackListBuilder) void {
        for (&b.sections) |*section| section.deinit(b.allocator);
        b.names.deinit(b.allocator);
        b.repeats.deinit(b.allocator);
    }

    fn current(b: *GridTrackListBuilder) *std.ArrayListUnmanaged(types.GridTrackSize) {
        return &b.sections[@intFromEnum(b.section)];
    }

    fn total(b: *const GridTrackListBuilder) usize {
        return b.sections[0].items.len + b.sections[1].items.len + b.sections[2].items.len;
    }

    fn addName(b: *GridTrackListBuilder, name: types.GridIdent) !void {
        try b.names.append(b.allocator, .{ .name = name, .section = b.section, .line = @intCast(b.current().items.len) });
    }

    fn finish(b: *GridTrackListBuilder, env: *Environment) !?*const types.GridTrackList {
        if (b.total() == 0) return null;
        // §7.2.3.2: beside an auto-repeat every track has a fixed size.
        if (b.auto_repeat != .none) {
            for (b.sections) |section| {
                for (section.items) |track| if (!gridIsFixedSize(track)) return null;
            }
        }
        return try env.internGridTrackList(.{
            .leading = b.sections[0].items,
            .auto_repeat = b.auto_repeat,
            .repeated = b.sections[1].items,
            .trailing = b.sections[2].items,
            .names = b.names.items,
            .repeats = b.repeats.items,
        });
    }
};

/// <line-names> = '[' <custom-ident>* ']' at `block`, added at the builder's current line.
fn gridLineNames(ctx: *Context, env: *Environment, block: Ast.Index, builder: *GridTrackListBuilder) !bool {
    const state = ctx.enterSequence(block);
    defer ctx.resetState(state);
    while (ctx.next()) |item| {
        if (item.tag != .token_ident) return false;
        const location = item.index.location(ctx.ast);
        if (gridKeyword(ctx, location) != null) return false;
        const name = (try internGridIdentAt(ctx, env, location)) orelse return false;
        try builder.addName(name);
    }
    return true;
}

/// The arguments of `repeat()` (§7.2.3): `<integer [1,∞]> | auto-fill | auto-fit`, a
/// comma, then `[ <line-names>? <track-size> ]+ <line-names>?`.
fn gridRepeat(ctx: *Context, env: *Environment, function: Ast.Index, builder: *GridTrackListBuilder) !bool {
    const state = ctx.enterSequence(function);
    defer ctx.resetState(state);
    const Count = union(enum) { integer: usize, auto: types.GridTrackList.AutoRepeat };
    const count: Count = if (integer(ctx)) |n| blk: {
        if (n < 1) return false;
        break :blk .{ .integer = @intCast(n) };
    } else if (keyword(ctx, types.GridTrackList.AutoRepeat, &.{
        .{ "auto-fill", .auto_fill },
        .{ "auto-fit", .auto_fit },
    })) |auto| .{ .auto = auto } else return false;
    const comma = ctx.next() orelse return false;
    if (comma.tag != .token_comma) return false;

    // One repetition, with its line names relative to its first line.
    var one: GridTrackListBuilder = .{ .allocator = builder.allocator };
    defer one.deinit();
    // At most one <line-names> between two tracks (`[a] [b]` is invalid).
    var after_names = false;
    while (ctx.next()) |item| {
        if (item.tag == .simple_block_square) {
            if (after_names) return false;
            if (!try gridLineNames(ctx, env, item.index, &one)) return false;
            after_names = true;
            continue;
        }
        ctx.resetPoint(item.index);
        const track = gridTrackSize(ctx) orelse return false;
        try one.current().append(one.allocator, track);
        after_names = false;
    }
    const tracks = one.sections[0].items;
    if (tracks.len == 0) return false;

    switch (count) {
        .integer => |n| {
            const room = types.grid_max_tracks -| builder.total();
            const repetitions = @min(n, room / tracks.len);
            if (repetitions > 0) try builder.repeats.append(builder.allocator, .{
                .section = builder.section,
                .start = @intCast(builder.current().items.len),
                .size = @intCast(tracks.len),
                .count = @intCast(repetitions),
            });
            for (0..repetitions) |_| {
                const base = builder.current().items.len;
                for (one.names.items) |name| try builder.names.append(builder.allocator, .{ .name = name.name, .section = builder.section, .line = @intCast(base + name.line) });
                try builder.current().appendSlice(builder.allocator, tracks);
            }
        },
        .auto => |auto| {
            // §7.2.3.2: at most one auto-repeat in a track list.
            if (builder.auto_repeat != .none) return false;
            builder.auto_repeat = auto;
            builder.section = .repeated;
            for (one.names.items) |name| try builder.names.append(builder.allocator, .{ .name = name.name, .section = .repeated, .line = name.line });
            try builder.current().appendSlice(builder.allocator, tracks);
            builder.section = .trailing;
        },
    }
    return true;
}

pub const GridTrackListOptions = struct {
    /// <explicit-track-list> (in the `grid-template` shorthand): no `repeat()`.
    repeat: bool = true,
};

/// <track-list> | <auto-track-list> (§7.2), up to the end of the value or a `/` (left
/// unread). Null when there is no valid track list; `subgrid` is not supported.
pub fn gridTrackList(ctx: *Context, env: *Environment, options: GridTrackListOptions) !?*const types.GridTrackList {
    var builder: GridTrackListBuilder = .{ .allocator = env.allocator };
    defer builder.deinit();
    // §7.2: `[ <line-names>? [ <track-size> | <track-repeat> ] ]+ <line-names>?` — at
    // most one <line-names> between two tracks (`[a] [b] auto` is invalid).
    var after_names = false;
    while (ctx.next()) |item| {
        switch (item.tag) {
            .simple_block_square => {
                if (after_names) return null;
                if (!try gridLineNames(ctx, env, item.index, &builder)) return null;
                after_names = true;
                continue;
            },
            .function => if (ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), bool, &.{.{ "repeat", true }}) != null) {
                if (!options.repeat) return null;
                if (!try gridRepeat(ctx, env, item.index, &builder)) return null;
                after_names = false;
                continue;
            },
            else => {},
        }
        ctx.resetPoint(item.index);
        if (isSlash(ctx, item)) break;
        const track = gridTrackSize(ctx) orelse break;
        after_names = false;
        if (builder.total() >= types.grid_max_tracks) continue;
        try builder.current().append(builder.allocator, track);
    }
    return builder.finish(env);
}

/// `grid-auto-rows` / `grid-auto-columns`: <track-size>+ (§7.6). Null when there is
/// none; a null pointer is a single `auto`.
pub fn gridAutoTracks(ctx: *Context, env: *Environment) !??*const types.GridTrackList {
    var tracks: std.ArrayListUnmanaged(types.GridTrackSize) = .empty;
    defer tracks.deinit(env.allocator);
    while (gridTrackSize(ctx)) |track| {
        if (tracks.items.len < types.grid_max_tracks) try tracks.append(env.allocator, track);
    }
    if (tracks.items.len == 0) return null;
    const none: ?*const types.GridTrackList = null;
    if (tracks.items.len == 1 and tracks.items[0].min == .auto and tracks.items[0].max == .auto and tracks.items[0].fit_content == null) return none;
    return try env.internGridTrackList(.{ .leading = tracks.items });
}

const GridAreasBuilder = struct {
    allocator: Allocator,
    /// The cells row by row; 0 is a null cell.
    cells: std.ArrayListUnmanaged(types.GridIdent) = .empty,
    rows: usize = 0,
    columns: usize = 0,

    fn deinit(b: *GridAreasBuilder) void {
        b.cells.deinit(b.allocator);
    }

    /// One <string> of `grid-template-areas` (§7.3): a row of cells — a name, or a
    /// run of `.` for a null cell, separated by white space. False when the string
    /// holds anything else, no cell at all, or another number of cells than the rows
    /// before it.
    fn addRow(b: *GridAreasBuilder, ctx: *const Context, env: *Environment, location: Location) !bool {
        const text = try ctx.source_code.copyString(location, .{ .allocator = b.allocator });
        defer b.allocator.free(text);
        var columns: usize = 0;
        var i: usize = 0;
        while (i < text.len) {
            const c = text[i];
            if (c == ' ' or c == '\t' or c == '\n' or c == '\r' or c == 0x0c) {
                i += 1;
                continue;
            }
            const start = i;
            if (c == '.') {
                while (i < text.len and text[i] == '.') i += 1;
                try b.cells.append(b.allocator, 0);
            } else {
                while (i < text.len and isNameByte(text[i])) i += 1;
                if (i == start) return false;
                const name = (try env.internGridIdent(text[start..i])) orelse return false;
                try b.cells.append(b.allocator, name);
            }
            columns += 1;
        }
        if (columns == 0) return false;
        if (b.rows != 0 and columns != b.columns) return false;
        b.columns = columns;
        b.rows += 1;
        return true;
    }

    fn isNameByte(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '-' or c == '_' or c >= 0x80;
    }

    /// The named areas: every name must fill one rectangle (§7.3).
    fn finish(b: *GridAreasBuilder, env: *Environment) !?*const types.GridAreas {
        if (b.rows == 0 or b.rows > std.math.maxInt(u16) or b.columns > std.math.maxInt(u16)) return null;
        var areas: std.ArrayListUnmanaged(types.GridAreas.Area) = .empty;
        defer areas.deinit(b.allocator);
        for (0..b.rows) |row| {
            for (0..b.columns) |column| {
                const name = b.cells.items[row * b.columns + column];
                if (name == 0) continue;
                const found = for (areas.items) |*area| {
                    if (area.name == name) break area;
                } else null;
                if (found) |area| {
                    area.row_start = @min(area.row_start, @as(u16, @intCast(row)));
                    area.row_end = @max(area.row_end, @as(u16, @intCast(row + 1)));
                    area.column_start = @min(area.column_start, @as(u16, @intCast(column)));
                    area.column_end = @max(area.column_end, @as(u16, @intCast(column + 1)));
                } else try areas.append(b.allocator, .{
                    .name = name,
                    .row_start = @intCast(row),
                    .row_end = @intCast(row + 1),
                    .column_start = @intCast(column),
                    .column_end = @intCast(column + 1),
                });
            }
        }
        for (areas.items) |area| {
            var cells: usize = 0;
            for (b.cells.items) |name| {
                if (name == area.name) cells += 1;
            }
            if (cells != @as(usize, area.row_end - area.row_start) * (area.column_end - area.column_start)) return null;
        }
        return try env.internGridAreas(.{ .rows = @intCast(b.rows), .columns = @intCast(b.columns), .areas = areas.items });
    }
};

/// `grid-template-areas`: <string>+ (§7.3). Null when the value is not valid.
pub fn gridAreas(ctx: *Context, env: *Environment) !?*const types.GridAreas {
    var builder: GridAreasBuilder = .{ .allocator = env.allocator };
    defer builder.deinit();
    while (string(ctx)) |location| {
        if (!try builder.addRow(ctx, env, location)) return null;
    }
    return builder.finish(env);
}

pub const GridTemplate = struct {
    rows: ?*const types.GridTrackList = null,
    columns: ?*const types.GridTrackList = null,
    areas: ?*const types.GridAreas = null,
};

/// The `grid-template` shorthand (§7.4), except `none`:
///   <'grid-template-rows'> / <'grid-template-columns'>
///   [ <line-names>? <string> <track-size>? <line-names>? ]+ [ / <explicit-track-list> ]?
pub fn gridTemplate(ctx: *Context, env: *Environment) !?GridTemplate {
    const save = ctx.savePoint();
    plain: {
        const rows = (try gridTrackList(ctx, env, .{})) orelse break :plain;
        if (!slash(ctx)) break :plain;
        const columns = (try gridTrackList(ctx, env, .{})) orelse break :plain;
        if (!ctx.empty()) break :plain;
        return .{ .rows = rows, .columns = columns };
    }
    ctx.resetPoint(save);

    var rows: GridTrackListBuilder = .{ .allocator = env.allocator };
    defer rows.deinit();
    var areas: GridAreasBuilder = .{ .allocator = env.allocator };
    defer areas.deinit();
    while (ctx.next()) |item| {
        switch (item.tag) {
            .simple_block_square => if (!try gridLineNames(ctx, env, item.index, &rows)) return null,
            .token_string => {
                if (!try areas.addRow(ctx, env, item.index.location(ctx.ast))) return null;
                try rows.current().append(rows.allocator, gridTrackSize(ctx) orelse types.GridTrackSize.auto);
            },
            else => {
                ctx.resetPoint(item.index);
                break;
            },
        }
    }
    if (areas.rows == 0) return null;
    var result: GridTemplate = .{};
    result.areas = (try areas.finish(env)) orelse return null;
    result.rows = (try rows.finish(env)) orelse return null;
    if (slash(ctx)) result.columns = (try gridTrackList(ctx, env, .{ .repeat = false })) orelse return null;
    if (!ctx.empty()) return null;
    return result;
}

/// <grid-line> (§8.3) = auto | <custom-ident> | [ <integer> && <custom-ident>? ] |
/// [ span && [ <integer [1,∞]> || <custom-ident> ] ]. Consumes nothing on failure.
pub fn gridLine(ctx: *Context, env: *Environment) !?types.GridLine {
    const save = ctx.savePoint();
    var span = false;
    var number: ?i32 = null;
    var name: types.GridIdent = 0;
    var parts: usize = 0;
    while (ctx.next()) |item| {
        switch (item.tag) {
            .token_integer => {
                if (number != null) {
                    ctx.resetPoint(item.index);
                    break;
                }
                number = item.index.extra(ctx.ast).integer orelse {
                    ctx.resetPoint(save);
                    return null;
                };
            },
            .token_ident => {
                const location = item.index.location(ctx.ast);
                if (gridKeyword(ctx, location)) |kind| switch (kind) {
                    .auto => {
                        if (parts != 0) {
                            ctx.resetPoint(save);
                            return null;
                        }
                        return .auto;
                    },
                    .span => {
                        if (span) {
                            ctx.resetPoint(save);
                            return null;
                        }
                        span = true;
                    },
                    .reserved => {
                        ctx.resetPoint(save);
                        return null;
                    },
                } else {
                    if (name != 0) {
                        ctx.resetPoint(item.index);
                        break;
                    }
                    name = (try internGridIdentAt(ctx, env, location)) orelse {
                        ctx.resetPoint(save);
                        return null;
                    };
                }
            },
            else => {
                ctx.resetPoint(item.index);
                break;
            },
        }
        parts += 1;
    }
    const max = types.grid_max_line;
    if (span) {
        if (number == null and name == 0) {
            ctx.resetPoint(save);
            return null;
        }
        const n = number orelse 1;
        if (n < 1) {
            ctx.resetPoint(save);
            return null;
        }
        return .{ .kind = .span, .number = @intCast(@min(n, max)), .name = name };
    }
    if (number) |n| {
        if (n == 0) {
            ctx.resetPoint(save);
            return null;
        }
        return .{ .kind = .line, .number = @intCast(std.math.clamp(n, -max, max)), .name = name };
    }
    if (name != 0) return .{ .kind = .line, .number = 0, .name = name };
    ctx.resetPoint(save);
    return null;
}

/// The value an omitted later <grid-line> of `grid-row` / `grid-column` / `grid-area`
/// takes from `line` (§8.4): the same <custom-ident>, else `auto`.
pub fn gridLineOmitted(line: types.GridLine) types.GridLine {
    if (line.kind == .line and line.number == 0 and line.name != 0) return line;
    return .auto;
}

/// `grid-auto-flow`: [ row | column ] || dense (§7.7).
pub const GridShorthand = struct {
    rows: ?*const types.GridTrackList = null,
    columns: ?*const types.GridTrackList = null,
    areas: ?*const types.GridAreas = null,
    auto_flow: types.GridAutoFlow = .{},
    auto_rows: ?*const types.GridTrackList = null,
    auto_columns: ?*const types.GridTrackList = null,
};

/// `[ auto-flow && dense? ]` of the `grid` shorthand: whether `dense` was given, or
/// null (nothing consumed) when `auto-flow` is not next.
fn gridShorthandAutoFlow(ctx: *Context) ?bool {
    const save = ctx.savePoint();
    const Word = enum { auto_flow, dense };
    const words: []const struct { []const u8, Word } = &.{ .{ "auto-flow", .auto_flow }, .{ "dense", .dense } };
    const first = keyword(ctx, Word, words) orelse return null;
    const second = keyword(ctx, Word, words);
    if (second) |s| {
        if (s != first) return true;
    } else if (first == .auto_flow) return false;
    ctx.resetPoint(save);
    return null;
}

/// `none | <track-list> | <auto-track-list>`, the value of `grid-template-rows` /
/// `-columns`, inside a shorthand. The outer null is no such value.
fn gridShorthandTemplate(ctx: *Context, env: *Environment) !??*const types.GridTrackList {
    if (keyword(ctx, bool, &.{.{ "none", true }}) != null) return @as(?*const types.GridTrackList, null);
    return (try gridTrackList(ctx, env, .{})) orelse return null;
}

/// The `grid` shorthand (§7.8), except `none`:
///   <'grid-template'>
///   <'grid-template-rows'> / [ auto-flow && dense? ] <'grid-auto-columns'>?
///   [ auto-flow && dense? ] <'grid-auto-rows'>? / <'grid-template-columns'>
pub fn gridShorthand(ctx: *Context, env: *Environment) !?GridShorthand {
    const save = ctx.savePoint();
    // Rows that flow automatically, and the explicit columns.
    if (gridShorthandAutoFlow(ctx)) |dense| {
        var result: GridShorthand = .{ .auto_flow = .{ .column = false, .dense = dense } };
        if (!slash(ctx)) {
            result.auto_rows = (try gridAutoTracks(ctx, env)) orelse return null;
            if (!slash(ctx)) return null;
        }
        result.columns = (try gridShorthandTemplate(ctx, env)) orelse return null;
        if (!ctx.empty()) return null;
        return result;
    }
    // The explicit rows, and columns that flow automatically.
    flow_columns: {
        var result: GridShorthand = .{};
        result.rows = (try gridShorthandTemplate(ctx, env)) orelse break :flow_columns;
        if (!slash(ctx)) break :flow_columns;
        const dense = gridShorthandAutoFlow(ctx) orelse break :flow_columns;
        result.auto_flow = .{ .column = true, .dense = dense };
        if (!ctx.empty()) {
            result.auto_columns = (try gridAutoTracks(ctx, env)) orelse return null;
            if (!ctx.empty()) return null;
        }
        return result;
    }
    ctx.resetPoint(save);
    const template = (try gridTemplate(ctx, env)) orelse return null;
    return .{ .rows = template.rows, .columns = template.columns, .areas = template.areas };
}

pub fn gridAutoFlow(ctx: *Context) ?types.GridAutoFlow {
    const save = ctx.savePoint();
    var flow: types.GridAutoFlow = .{};
    var direction = false;
    var dense = false;
    var parts: usize = 0;
    while (parts < 2) : (parts += 1) {
        const Word = enum { row, column, dense };
        const word = keyword(ctx, Word, &.{ .{ "row", .row }, .{ "column", .column }, .{ "dense", .dense } }) orelse break;
        switch (word) {
            .row, .column => {
                if (direction) {
                    ctx.resetPoint(save);
                    return null;
                }
                direction = true;
                flow.column = word == .column;
            },
            .dense => {
                if (dense) {
                    ctx.resetPoint(save);
                    return null;
                }
                dense = true;
                flow.dense = true;
            },
        }
    }
    if (parts == 0) return null;
    return flow;
}

/// `text` as one CSS <color> and nothing else (the canvas `fillStyle` /
/// `strokeStyle` / `addColorStop` grammar): null when it is not.
pub fn colorFromText(allocator: std.mem.Allocator, text: []const u8) ?types.Color {
    const source_code = SourceCode.init(text) catch return null;
    var parser = zss.syntax.Parser.init(source_code, allocator);
    defer parser.deinit();
    var ast, const list = parser.parseListOfComponentValues(allocator) catch return null;
    defer ast.deinit(allocator);
    var ctx = Context.init(ast, source_code);
    ctx.initSequence(list.children(ast));
    const value = color(&ctx) orelse return null;
    if (!ctx.empty()) return null;
    return value;
}

test "grid value parsers" {
    const allocator = std.testing.allocator;
    var env = Environment.init(allocator, &.empty_document, .all_insensitive, .no_quirks);
    defer env.deinit();

    const ns = struct {
        /// Runs `parser(ctx, env)` over `input`; null also when input is left over.
        fn run(e: *Environment, comptime Result: type, comptime parser: anytype, input: []const u8) !?Result {
            const source_code = try SourceCode.init(input);
            var ast, const component_list_index = blk: {
                var syntax_parser = zss.syntax.Parser.init(source_code, e.allocator);
                defer syntax_parser.deinit();
                break :blk try syntax_parser.parseListOfComponentValues(e.allocator);
            };
            defer ast.deinit(e.allocator);
            var ctx = Context.init(ast, source_code);
            _ = ctx.enterSequence(component_list_index);
            const value = (try parser(&ctx, e)) orelse return null;
            if (!ctx.empty()) return null;
            return value;
        }

        fn trackList(ctx: *Context, e: *Environment) !?*const types.GridTrackList {
            return gridTrackList(ctx, e, .{});
        }

        fn autoFlow(ctx: *Context, _: *Environment) !?types.GridAutoFlow {
            return gridAutoFlow(ctx);
        }

        fn nameAt(e: *const Environment, list: *const types.GridTrackList, text: []const u8, section: types.GridTrackList.Section, line: u16) bool {
            const id = e.findGridIdent(text) orelse return false;
            for (list.names) |name| {
                if (name.name == id and name.section == section and name.line == line) return true;
            }
            return false;
        }
    };
    const List = *const types.GridTrackList;

    // §7.2.3: an integer repeat() is its tracks, written out.
    {
        const list = (try ns.run(&env, List, ns.trackList, "repeat(12, minmax(0, 1fr))")).?;
        try std.testing.expectEqual(@as(usize, 12), list.trackCount(1));
        try std.testing.expectEqual(types.GridTrackList.AutoRepeat.none, list.auto_repeat);
        const track = list.track(7, 1);
        try std.testing.expectEqual(@as(f32, 0), track.min.size.px);
        try std.testing.expectEqual(@as(f32, 1), track.max.fr);
        // Equal lists are one object.
        try std.testing.expectEqual(list, (try ns.run(&env, List, ns.trackList, "repeat( 12 , minmax(0px,1fr) )")).?);
    }
    // §7.2.1: a <flex> is minmax(auto, <flex>), a breadth is minmax(b, b), and
    // fit-content() keeps its argument.
    {
        const list = (try ns.run(&env, List, ns.trackList, "100px 2fr auto min-content fit-content(40%)")).?;
        try std.testing.expectEqual(@as(usize, 5), list.trackCount(1));
        try std.testing.expectEqual(@as(f32, 100), list.track(0, 1).min.size.px);
        try std.testing.expectEqual(@as(f32, 100), list.track(0, 1).max.size.px);
        try std.testing.expect(list.track(1, 1).min == .auto);
        try std.testing.expectEqual(@as(f32, 2), list.track(1, 1).max.fr);
        try std.testing.expect(list.track(2, 1).min == .auto and list.track(2, 1).max == .auto);
        try std.testing.expect(list.track(3, 1).min == .min_content and list.track(3, 1).max == .min_content);
        try std.testing.expect(list.track(4, 1).fit_content.? == .percentage);
    }
    // §7.2.2: line names, also inside repeat(): the last line of a repetition is
    // the first of the next.
    {
        const list = (try ns.run(&env, List, ns.trackList, "[a] 100px [b c] repeat(2, [d] 1fr 2fr [e]) [f]")).?;
        try std.testing.expectEqual(@as(usize, 5), list.trackCount(1));
        try std.testing.expect(ns.nameAt(&env, list, "a", .leading, 0));
        try std.testing.expect(ns.nameAt(&env, list, "b", .leading, 1));
        try std.testing.expect(ns.nameAt(&env, list, "c", .leading, 1));
        try std.testing.expect(ns.nameAt(&env, list, "d", .leading, 1));
        try std.testing.expect(ns.nameAt(&env, list, "e", .leading, 3));
        try std.testing.expect(ns.nameAt(&env, list, "d", .leading, 3));
        try std.testing.expect(ns.nameAt(&env, list, "e", .leading, 5));
        try std.testing.expect(ns.nameAt(&env, list, "f", .leading, 5));
    }
    // §7.2.3.2: one auto-repeat, of fixed-size tracks, beside fixed-size tracks.
    {
        const list = (try ns.run(&env, List, ns.trackList, "50px repeat(auto-fill, [c] minmax(150px, 1fr)) 10%")).?;
        try std.testing.expectEqual(types.GridTrackList.AutoRepeat.auto_fill, list.auto_repeat);
        try std.testing.expectEqual(@as(usize, 1), list.leading.len);
        try std.testing.expectEqual(@as(usize, 1), list.repeated.len);
        try std.testing.expectEqual(@as(usize, 1), list.trailing.len);
        try std.testing.expectEqual(@as(usize, 5), list.trackCount(3));
        try std.testing.expect(list.isAutoRepeated(1, 3) and list.isAutoRepeated(3, 3) and !list.isAutoRepeated(4, 3));
        try std.testing.expect(ns.nameAt(&env, list, "c", .repeated, 0));
    }
    inline for (.{
        "repeat(auto-fill, 1fr)",
        "repeat(auto-fit, auto)",
        "1fr repeat(auto-fill, 10px)",
        "repeat(auto-fill, 10px) auto",
        "repeat(auto-fill, 10px) repeat(auto-fit, 10px)",
        "repeat(0, 10px)",
        "repeat(2)",
        "repeat(2, )",
        "minmax(1fr, 10px)",
        "fit-content(1fr)",
        "fit-content(auto)",
        "-10px",
        "minmax(10px, -1px)",
        "[span] 10px",
        "[auto] 10px",
        "[a]",
        "10px 20px foo",
        "repeat(2, repeat(2, 10px))",
        "subgrid",
    }) |input| {
        errdefer std.debug.print("accepted: {s}\n", .{input});
        try std.testing.expect((try ns.run(&env, List, ns.trackList, input)) == null);
    }

    // §8.3 <grid-line>.
    {
        const span = (try ns.run(&env, types.GridLine, gridLine, "span 4")).?;
        try std.testing.expect(span.kind == .span and span.number == 4 and span.name == 0);
        const negative = (try ns.run(&env, types.GridLine, gridLine, "-1")).?;
        try std.testing.expect(negative.kind == .line and negative.number == -1);
        const named = (try ns.run(&env, types.GridLine, gridLine, "foo 2")).?;
        try std.testing.expect(named.kind == .line and named.number == 2 and named.name == env.findGridIdent("foo").?);
        const reordered = (try ns.run(&env, types.GridLine, gridLine, "2 foo")).?;
        try std.testing.expectEqual(@as(u32, @bitCast(named)), @as(u32, @bitCast(reordered)));
        const ident = (try ns.run(&env, types.GridLine, gridLine, "foo")).?;
        try std.testing.expect(ident.kind == .line and ident.number == 0 and ident.name != 0);
        const span_name = (try ns.run(&env, types.GridLine, gridLine, "foo span")).?;
        try std.testing.expect(span_name.kind == .span and span_name.name != 0);
        try std.testing.expect((try ns.run(&env, types.GridLine, gridLine, "auto")).?.kind == .auto);
        // The range is clamped (§8.3: a UA limit).
        try std.testing.expectEqual(@as(i15, types.grid_max_line), (try ns.run(&env, types.GridLine, gridLine, "99999")).?.number);
    }
    inline for (.{ "0", "span 0", "span -1", "2 3", "span", "1.5", "span span", "foo bar", "10px" }) |input| {
        errdefer std.debug.print("accepted: {s}\n", .{input});
        try std.testing.expect((try ns.run(&env, types.GridLine, gridLine, input)) == null);
    }

    // §7.3 grid-template-areas: rectangles of named cells.
    {
        const areas = (try ns.run(&env, *const types.GridAreas, gridAreas, "\"a a .\" \"b c c\"")).?;
        try std.testing.expectEqual(@as(u16, 2), areas.rows);
        try std.testing.expectEqual(@as(u16, 3), areas.columns);
        try std.testing.expectEqual(@as(usize, 3), areas.areas.len);
        const c = areas.find(env.findGridIdent("c").?).?;
        try std.testing.expect(c.row_start == 1 and c.row_end == 2 and c.column_start == 1 and c.column_end == 3);
    }
    inline for (.{ "\"a b\" \"a\"", "\"a b\" \"b a\"", "\"a a\" \"a b\"", "\"\"", "\"a . a\"" }) |input| {
        errdefer std.debug.print("accepted: {s}\n", .{input});
        try std.testing.expect((try ns.run(&env, *const types.GridAreas, gridAreas, input)) == null);
    }

    // §7.7 grid-auto-flow.
    {
        const flow = (try ns.run(&env, types.GridAutoFlow, ns.autoFlow, "dense column")).?;
        try std.testing.expect(flow.column and flow.dense);
        const row = (try ns.run(&env, types.GridAutoFlow, ns.autoFlow, "row")).?;
        try std.testing.expect(!row.column and !row.dense);
        try std.testing.expect((try ns.run(&env, types.GridAutoFlow, ns.autoFlow, "row column")) == null);
        try std.testing.expect((try ns.run(&env, types.GridAutoFlow, ns.autoFlow, "dense dense")) == null);
    }

    // §7.8 grid.
    {
        const template = (try ns.run(&env, GridShorthand, gridShorthand, "50px 30px / 1fr 2fr")).?;
        try std.testing.expectEqual(@as(usize, 2), template.rows.?.trackCount(1));
        try std.testing.expectEqual(@as(usize, 2), template.columns.?.trackCount(1));
        try std.testing.expect(!template.auto_flow.column and !template.auto_flow.dense and template.auto_rows == null);
        const rows_flow = (try ns.run(&env, GridShorthand, gridShorthand, "auto-flow dense 40px / 1fr 1fr")).?;
        try std.testing.expect(!rows_flow.auto_flow.column and rows_flow.auto_flow.dense);
        try std.testing.expectEqual(@as(usize, 1), rows_flow.auto_rows.?.trackCount(1));
        try std.testing.expectEqual(@as(usize, 2), rows_flow.columns.?.trackCount(1));
        try std.testing.expect(rows_flow.rows == null and rows_flow.auto_columns == null);
        const columns_flow = (try ns.run(&env, GridShorthand, gridShorthand, "10px 10px / dense auto-flow 30px 60px")).?;
        try std.testing.expect(columns_flow.auto_flow.column and columns_flow.auto_flow.dense);
        try std.testing.expectEqual(@as(usize, 2), columns_flow.rows.?.trackCount(1));
        try std.testing.expectEqual(@as(usize, 2), columns_flow.auto_columns.?.trackCount(1));
        try std.testing.expect(columns_flow.columns == null);
        const bare = (try ns.run(&env, GridShorthand, gridShorthand, "none / auto-flow")).?;
        try std.testing.expect(bare.auto_flow.column and bare.rows == null and bare.auto_columns == null);
        const auto_rows_only = (try ns.run(&env, GridShorthand, gridShorthand, "auto-flow / none")).?;
        try std.testing.expect(!auto_rows_only.auto_flow.column and auto_rows_only.columns == null and auto_rows_only.auto_rows == null);
    }
    inline for (.{ "auto-flow", "auto-flow 10px", "dense / 10px", "auto-flow / auto-flow", "10px / 10px auto-flow", "auto-flow dense dense / 10px", "10px", "auto" }) |input| {
        errdefer std.debug.print("accepted: {s}\n", .{input});
        try std.testing.expect((try ns.run(&env, GridShorthand, gridShorthand, input)) == null);
    }

    // §7.4 grid-template: `<rows> / <columns>`, and rows with area strings.
    {
        const plain = (try ns.run(&env, GridTemplate, gridTemplate, "50px 30px / 1fr 2fr")).?;
        try std.testing.expectEqual(@as(usize, 2), plain.rows.?.trackCount(1));
        try std.testing.expectEqual(@as(usize, 2), plain.columns.?.trackCount(1));
        try std.testing.expect(plain.areas == null);
        const with_areas = (try ns.run(&env, GridTemplate, gridTemplate, "\"a b\" 50px \"c d\" / 100px 200px")).?;
        try std.testing.expectEqual(@as(u16, 2), with_areas.areas.?.rows);
        try std.testing.expectEqual(@as(usize, 2), with_areas.rows.?.trackCount(1));
        try std.testing.expect(with_areas.rows.?.track(1, 1).min == .auto);
        try std.testing.expectEqual(@as(usize, 2), with_areas.columns.?.trackCount(1));
    }
}

test "flex and content-alignment value parsers" {
    const allocator = std.testing.allocator;
    var env = Environment.init(allocator, &.empty_document, .all_insensitive, .no_quirks);
    defer env.deinit();

    const ns = struct {
        /// Runs `parser(ctx)` over `input`; null also when input is left over.
        fn run(e: *Environment, comptime Result: type, comptime parser: anytype, input: []const u8) !?Result {
            const source_code = try SourceCode.init(input);
            var ast, const component_list_index = blk: {
                var syntax_parser = zss.syntax.Parser.init(source_code, e.allocator);
                defer syntax_parser.deinit();
                break :blk try syntax_parser.parseListOfComponentValues(e.allocator);
            };
            defer ast.deinit(e.allocator);
            var ctx = Context.init(ast, source_code);
            // A math function that does not fold is kept in the environment.
            ctx.env = e;
            _ = ctx.enterSequence(component_list_index);
            const value = parser(&ctx) orelse return null;
            if (!ctx.empty()) return null;
            return value;
        }
    };
    const expect = std.testing.expect;

    // Flexbox §7.2.3: flex-basis: content | <'width'>.
    try expect((try ns.run(&env, types.FlexBasis, flexBasis, "content")).? == .content);
    try expect((try ns.run(&env, types.FlexBasis, flexBasis, "auto")).? == .auto);
    try std.testing.expectEqual(@as(f32, 12), (try ns.run(&env, types.FlexBasis, flexBasis, "12px")).?.px);
    try std.testing.expectEqual(@as(f32, 2), (try ns.run(&env, types.FlexBasis, flexBasis, "2em")).?.em);
    try expect((try ns.run(&env, types.FlexBasis, flexBasis, "calc(10px + 5%)")).? == .calc);
    // A math function without a percentage or a font-relative unit folds.
    try std.testing.expectEqual(@as(f32, 15), (try ns.run(&env, types.FlexBasis, flexBasis, "calc(10px + 5px)")).?.px);

    // Box Alignment 3 §8.1: row-gap / column-gap: normal | <length-percentage [0,∞]>.
    try expect((try ns.run(&env, types.Gap, gap, "normal")).? == .normal);
    try std.testing.expectEqual(@as(f32, 8), (try ns.run(&env, types.Gap, gap, "8px")).?.px);
    try std.testing.expectEqual(@as(f32, 10), (try ns.run(&env, types.Gap, gap, "10%")).?.percentage.number);
    try expect((try ns.run(&env, types.Gap, gap, "calc(1px + 2%)")).? == .calc);
    try expect((try ns.run(&env, types.Gap, gap, "-1px")) == null);
    try expect((try ns.run(&env, types.Gap, gap, "-5%")) == null);
    try expect((try ns.run(&env, types.Gap, gap, "auto")) == null);

    // Box Alignment 3 §4.3: `left` / `right` are values of justify-content alone.
    try expect((try ns.run(&env, types.JustifyContent, justifyContent, "left")).? == .left);
    try expect((try ns.run(&env, types.JustifyContent, justifyContent, "right")).? == .right);
    try expect((try ns.run(&env, types.AlignContent, alignContent, "space-evenly")).?.value == .space_evenly);
    try expect((try ns.run(&env, types.AlignContent, alignContent, "stretch")).?.value == .stretch);
    try expect((try ns.run(&env, types.AlignContent, alignContent, "left")) == null);
    // Box Alignment 3 §5.1: <overflow-position> with a <content-position>; baselines.
    const safe_center = (try ns.run(&env, types.AlignContent, alignContent, "safe center")).?;
    try expect(safe_center.value == .center and safe_center.overflow == .safe);
    try expect((try ns.run(&env, types.AlignContent, alignContent, "safe space-between")) == null);
    try expect((try ns.run(&env, types.AlignContent, alignContent, "first baseline")).?.value == .baseline);
    // Overflow positions are not built for justify-content: rejected, not approximated.
    try expect((try ns.run(&env, types.JustifyContent, justifyContent, "unsafe end")) == null);

    // CSS Display 3 §3: order: <integer>.
    try std.testing.expectEqual(@as(i32, -3), (try ns.run(&env, i32, integer, "-3")).?);
    try expect((try ns.run(&env, i32, integer, "1.5")) == null);
}

// ── CSS Transforms 1 / 2 ──────────────────────────────────────────────────────

/// A <number> (also a math function of type <number>). Consumes nothing on failure.
pub fn numberValue(ctx: *Context) ?f32 {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_integer => if (item.index.extra(ctx.ast).integer) |i| return @floatFromInt(i),
        .token_number => if (item.index.extra(ctx.ast).number) |n| return n,
        .function => if (ctx.env) |env| {
            if (zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, item.index)) {
                const value = zss.values.calc.parseNumberOrLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index, .{
                    .percentages = false,
                    .viewport_width_px = ctx.viewport_width_px,
                    .viewport_height_px = ctx.viewport_height_px,
                }) catch null;
                if (value) |v| if (v == .number) return v.number;
            }
        },
        else => {},
    }
    ctx.resetPoint(item.index);
    return null;
}

/// A <number> or a <percentage> as a number (100% = 1): the arguments of scale()
/// (Transforms 2 §12.2) and the `scale` property.
fn numberPercentage(ctx: *Context) ?f32 {
    if (numberValue(ctx)) |n| return n;
    const item = ctx.next() orelse return null;
    if (item.tag == .token_percentage) if (item.index.extra(ctx.ast).number) |n| return n / 100.0;
    ctx.resetPoint(item.index);
    return null;
}

/// An <angle> in degrees, also a math function of type <angle>; with `zero`, a
/// unitless 0 too (Transforms 1 §7: "a <zero> behaves the same as 0deg").
fn transformAngle(ctx: *Context, zero: bool) ?f32 {
    if (angle(ctx)) |a| return a;
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_integer => if (zero and (item.index.extra(ctx.ast).integer orelse 1) == 0) return 0,
        .token_number => if (zero and (item.index.extra(ctx.ast).number orelse 1) == 0) return 0,
        .function => if (ctx.env) |env| {
            if (zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, item.index)) {
                if (zss.values.calc.parseAngle(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index) catch null) |a| return a;
            }
        },
        else => {},
    }
    ctx.resetPoint(item.index);
    return null;
}

fn skipComma(ctx: *Context) bool {
    const item = ctx.next() orelse return false;
    if (item.tag == .token_comma) return true;
    ctx.resetPoint(item.index);
    return false;
}

const TransformName = types.TransformName;

/// The arguments of the transform function `name` (the current sequence: the
/// function's children), or null when they do not match its grammar.
fn transformArguments(ctx: *Context, name: TransformName) ?types.TransformFunction {
    const LP = types.LengthPercentage;
    const zero: LP = .{ .px = 0 };
    const f: types.TransformFunction = switch (name) {
        .matrix, .matrix3d => blk: {
            const count: usize = if (name == .matrix) 6 else 16;
            var args: [16]f32 = undefined;
            for (0..count) |i| {
                if (i > 0 and !skipComma(ctx)) return null;
                args[i] = numberValue(ctx) orelse return null;
            }
            if (name == .matrix) {
                // matrix(a, b, c, d, e, f) = the 4x4 matrix with m11 = a, m12 = b,
                // m21 = c, m22 = d, m41 = e, m42 = f (Transforms 1 §12).
                var m = identity16;
                m[0] = args[0];
                m[1] = args[1];
                m[4] = args[2];
                m[5] = args[3];
                m[12] = args[4];
                m[13] = args[5];
                break :blk .{ .matrix = .{ .m = m, .is_2d = true } };
            }
            // A fourth row other than (0, 0, 0, 1) holds perspective terms: the plane
            // maps projectively (also after a later rotation feeds z into it), which
            // is not painted here, so it does not parse.
            if (args[3] != 0 or args[7] != 0 or args[11] != 0 or args[15] != 1) return null;
            break :blk .{ .matrix = .{ .m = args, .is_2d = false } };
        },
        .translate => blk: {
            const x = lengthPercentage(ctx, LP) orelse return null;
            const y = if (skipComma(ctx)) lengthPercentage(ctx, LP) orelse return null else zero;
            break :blk .{ .translate = .{ .x = x, .y = y, .z = zero } };
        },
        .translate3d => blk: {
            const x = lengthPercentage(ctx, LP) orelse return null;
            if (!skipComma(ctx)) return null;
            const y = lengthPercentage(ctx, LP) orelse return null;
            if (!skipComma(ctx)) return null;
            const z = length(ctx, LP) orelse return null;
            break :blk .{ .translate = .{ .x = x, .y = y, .z = z } };
        },
        .translateX => .{ .translate = .{ .x = lengthPercentage(ctx, LP) orelse return null, .y = zero, .z = zero } },
        .translateY => .{ .translate = .{ .x = zero, .y = lengthPercentage(ctx, LP) orelse return null, .z = zero } },
        .translateZ => .{ .translate = .{ .x = zero, .y = zero, .z = length(ctx, LP) orelse return null } },
        .scale => blk: {
            const sx = numberPercentage(ctx) orelse return null;
            const sy = if (skipComma(ctx)) numberPercentage(ctx) orelse return null else sx;
            break :blk .{ .scale = .{ sx, sy, 1 } };
        },
        .scale3d => blk: {
            var s: [3]f32 = undefined;
            for (0..3) |i| {
                if (i > 0 and !skipComma(ctx)) return null;
                s[i] = numberPercentage(ctx) orelse return null;
            }
            break :blk .{ .scale = s };
        },
        .scaleX => .{ .scale = .{ numberPercentage(ctx) orelse return null, 1, 1 } },
        .scaleY => .{ .scale = .{ 1, numberPercentage(ctx) orelse return null, 1 } },
        .scaleZ => .{ .scale = .{ 1, 1, numberPercentage(ctx) orelse return null } },
        .rotate, .rotateZ => .{ .rotate = .{ .axis = .{ 0, 0, 1 }, .angle = transformAngle(ctx, true) orelse return null } },
        .rotateX => .{ .rotate = .{ .axis = .{ 1, 0, 0 }, .angle = transformAngle(ctx, true) orelse return null } },
        .rotateY => .{ .rotate = .{ .axis = .{ 0, 1, 0 }, .angle = transformAngle(ctx, true) orelse return null } },
        .rotate3d => blk: {
            var axis: [3]f32 = undefined;
            for (0..3) |i| {
                if (i > 0 and !skipComma(ctx)) return null;
                axis[i] = numberValue(ctx) orelse return null;
            }
            if (!skipComma(ctx)) return null;
            break :blk .{ .rotate = .{ .axis = axis, .angle = transformAngle(ctx, true) orelse return null } };
        },
        .skew => blk: {
            const ax = transformAngle(ctx, true) orelse return null;
            const ay = if (skipComma(ctx)) transformAngle(ctx, true) orelse return null else 0;
            break :blk .{ .skew = .{ ax, ay } };
        },
        .skewX => .{ .skew = .{ transformAngle(ctx, true) orelse return null, 0 } },
        .skewY => .{ .skew = .{ 0, transformAngle(ctx, true) orelse return null } },
    };
    if (!ctx.empty()) return null;
    return f;
}

/// `none | <shadow>#` (CSS Backgrounds 3 §6.1), the whole declaration: `.none`, an
/// interned list, or null when it is not valid. `<shadow> = <color>? && [<length>{2}
/// <length [0,∞]>? <length>?] && inset?`.
pub fn boxShadow(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?types.BoxShadow {
    return shadowList(ctx, declaration_index, env, .box);
}

pub const ShadowKind = enum { box, text };

/// A shadow's `<length>`: a dimension or a math function of px, em and rem (`math`).
fn shadowLength(ctx: *Context) ?struct { value: types.ShadowLength, math: bool } {
    const save = ctx.savePoint();
    const item = ctx.next() orelse return null;
    if (item.tag == .function and zss.values.calc.isMathFunction(ctx.source_code, ctx.ast, item.index)) {
        const env = ctx.env orelse return null;
        const value = (zss.values.calc.parseLength(ctx.ast, ctx.source_code, &env.calc, env.allocator, item.index, .{
            .percentages = false,
            .viewport_width_px = ctx.viewport_width_px,
            .viewport_height_px = ctx.viewport_height_px,
        }) catch {
            ctx.resetPoint(save);
            return null;
        }) orelse {
            ctx.resetPoint(save);
            return null;
        };
        return switch (value) {
            .linear => |l| if (l.hasMetrics())
                .{ .value = .{ .calc = metricCalc(env, l) orelse return null }, .math = true }
            else
                .{ .value = .{ .px = l.px, .em = l.em, .rem = l.rem }, .math = true },
            .node => |id| blk: {
                if (env.calc.hasMetrics(id)) env.calc.ensureMetricsStore(env.allocator) catch return null;
                break :blk .{ .value = .{ .calc = id }, .math = true };
            },
        };
    }
    ctx.resetPoint(save);
    // A dimension in a font-metric unit is a math function of one term (as
    // `metricLength`): it computes against the element's metrics.
    if (item.tag == .token_dimension) dim: {
        const number = item.index.extra(ctx.ast).number orelse break :dim;
        var children = item.index.children(ctx.ast);
        const unit_index = children.nextSkipSpaces(ctx.ast) orelse break :dim;
        const unit = unit_index.extra(ctx.ast).unit orelse break :dim;
        const metric = zss.values.calc.Metric.ofUnit(unit) orelse break :dim;
        const env = ctx.env orelse return null;
        var linear: zss.values.calc.Linear = .{};
        linear.metric[@intFromEnum(metric)] = number;
        _ = ctx.next();
        return .{ .value = .{ .calc = metricCalc(env, linear) orelse return null }, .math = false };
    }
    const l = length(ctx, types.Length) orelse return null;
    return .{ .value = .of(l), .math = false };
}

/// A sum with a font-metric term as a calc-table value (the metrics store made).
fn metricCalc(env: *Environment, linear: zss.values.calc.Linear) ?zss.values.calc.Id {
    env.calc.ensureMetricsStore(env.allocator) catch return null;
    return env.calc.addLinear(env.allocator, linear) catch null;
}

/// `box-shadow` (`.box`), or `text-shadow` (`.text`, CSS Text Decoration 3 §4:
/// `none | [<color>? && <length>{2,3}]#`: no `inset`, no spread).
pub fn shadowList(ctx: *Context, declaration_index: Ast.Index, env: *Environment, kind: ShadowKind) !?types.BoxShadow {
    const max_lengths: usize = if (kind == .box) 4 else 3;
    ctx.initDecl(declaration_index);
    if (keyword(ctx, bool, &.{.{ "none", true }}) != null) {
        return if (ctx.empty()) .none else null;
    }
    ctx.initDeclList(declaration_index) orelse return null;
    var shadows: std.ArrayListUnmanaged(types.Shadow) = .empty;
    defer shadows.deinit(env.allocator);
    while (ctx.nextListItem()) |_| {
        var color_value: ?types.Color = null;
        var inset = false;
        var lengths: [4]types.ShadowLength = .{ .{}, .{}, .{}, .{} };
        // A dimension: a negative blur is invalid; a math function's is clamped where
        // it is used (CSS Values 4 §10.12).
        var blur_negative = false;
        var length_count: usize = 0;
        while (true) {
            if (kind == .box and !inset and keyword(ctx, bool, &.{.{ "inset", true }}) != null) {
                inset = true;
                continue;
            }
            // The lengths are one group: two to four in a row.
            if (length_count == 0) if (shadowLength(ctx)) |first| {
                lengths[0] = first.value;
                length_count = 1;
                while (length_count < max_lengths) : (length_count += 1) {
                    const next = shadowLength(ctx) orelse break;
                    lengths[length_count] = next.value;
                    if (length_count == 2 and !next.math and next.value.calc == null and next.value.resolvePx(1, 1) < 0) blur_negative = true;
                    if (length_count == 2 and !next.math and next.value.calc != null) if (env.calc.linearOf(next.value.calc.?)) |l| {
                        if (std.mem.min(f32, &l.metric) < 0) blur_negative = true;
                    };
                }
                if (length_count < 2) return null;
                continue;
            };
            if (color_value == null) if (color(ctx)) |v| {
                color_value = v;
                continue;
            };
            break;
        }
        if (length_count == 0) return null;
        ctx.endListItem() orelse return null;
        // The blur radius is non-negative.
        if (blur_negative) return null;
        try shadows.append(env.allocator, .{
            .color = color_value orelse .current_color,
            .x = lengths[0],
            .y = lengths[1],
            .blur = lengths[2],
            .spread = lengths[3],
            .inset = inset,
        });
    }
    if (shadows.items.len == 0) return null;
    var metrics: zss.values.calc.MetricsRef = .none;
    for (shadows.items) |s| for ([_]types.ShadowLength{ s.x, s.y, s.blur, s.spread }) |l| {
        if (l.calc) |id| if (env.calc.hasMetrics(id)) {
            metrics = .pending;
        };
    };
    return .{ .list = .{ .list = try env.internShadowList(.{ .shadows = shadows.items }), .metrics = metrics } };
}

/// `none | <filter-value-list>` (CSS Filter Effects 1 §5) up to the end of the value:
/// `.none`, an interned list, or null when it is not valid. `<url>` is not done: a list
/// with one is rejected (SVG filter elements are not implemented).
pub fn filter(ctx: *Context, env: *Environment) !?types.Filter {
    if (keyword(ctx, bool, &.{.{ "none", true }}) != null) return if (ctx.empty()) .none else null;
    const Name = std.meta.Tag(types.FilterFunction);
    var functions: std.ArrayListUnmanaged(types.FilterFunction) = .empty;
    defer functions.deinit(env.allocator);
    while (ctx.next()) |item| {
        if (item.tag != .function) return null;
        const name = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), Name, &.{
            .{ "blur", .blur },           .{ "brightness", .brightness }, .{ "contrast", .contrast },
            .{ "drop-shadow", .drop_shadow }, .{ "grayscale", .grayscale }, .{ "hue-rotate", .hue_rotate },
            .{ "invert", .invert },       .{ "opacity", .opacity },       .{ "saturate", .saturate },
            .{ "sepia", .sepia },
        }) orelse return null;
        const state = ctx.enterSequence(item.index);
        const f = filterArguments(ctx, name);
        ctx.resetState(state);
        try functions.append(env.allocator, f orelse return null);
    }
    if (functions.items.len == 0) return null;
    var metrics: zss.values.calc.MetricsRef = .none;
    for (functions.items) |f| {
        var buf: [3]types.ShadowLength = undefined;
        const lengths: []const types.ShadowLength = switch (f) {
            .blur => |l| blk: {
                buf[0] = l;
                break :blk buf[0..1];
            },
            .drop_shadow => |d| blk: {
                buf = .{ d.x, d.y, d.std_dev };
                break :blk &buf;
            },
            else => &.{},
        };
        for (lengths) |l| if (l.calc) |id| if (env.calc.hasMetrics(id)) {
            metrics = .pending;
        };
    }
    return .{ .list = .{ .list = try env.internFilterList(.{ .functions = functions.items }), .metrics = metrics } };
}

/// Whether a literal shadow length (not a math function) is negative: invalid where the
/// grammar asks for a non-negative one; a math function's is clamped where it is used
/// (CSS Values 4 §10.12).
fn negativeLiteralLength(ctx: *Context, l: anytype) bool {
    if (l.math) return false;
    if (l.value.calc) |id| {
        const env = ctx.env orelse return false;
        const linear = env.calc.linearOf(id) orelse return false;
        return std.mem.min(f32, &linear.metric) < 0;
    }
    return l.value.resolvePx(1, 1) < 0;
}

/// The arguments of one filter function (§6.1), the whole sequence. Amounts: a
/// <number-percentage>, negative invalid (a math function's clamped to 0); hue-rotate an
/// <angle> or a literal 0; blur a non-negative <length> (no percentage).
fn filterArguments(ctx: *Context, name: std.meta.Tag(types.FilterFunction)) ?types.FilterFunction {
    switch (name) {
        .blur => {
            if (ctx.empty()) return .{ .blur = .{} };
            const l = shadowLength(ctx) orelse return null;
            if (!ctx.empty() or negativeLiteralLength(ctx, l)) return null;
            return .{ .blur = l.value };
        },
        .drop_shadow => {
            var color_value: ?types.Color = null;
            var lengths: [3]types.ShadowLength = .{ .{}, .{}, .{} };
            var count: usize = 0;
            while (!ctx.empty()) {
                if (count == 0) if (shadowLength(ctx)) |first| {
                    lengths[0] = first.value;
                    count = 1;
                    while (count < 3) : (count += 1) {
                        const next = shadowLength(ctx) orelse break;
                        if (count == 2 and negativeLiteralLength(ctx, next)) return null;
                        lengths[count] = next.value;
                    }
                    if (count < 2) return null;
                    continue;
                };
                if (color_value == null) if (color(ctx)) |v| {
                    color_value = v;
                    continue;
                };
                return null;
            }
            if (count == 0) return null;
            return .{ .drop_shadow = .{ .color = color_value orelse .current_color, .x = lengths[0], .y = lengths[1], .std_dev = lengths[2] } };
        },
        .hue_rotate => {
            if (ctx.empty()) return .{ .hue_rotate = 0 };
            const first = ctx.next() orelse return null;
            const literal = first.tag != .function;
            ctx.resetPoint(first.index);
            const ch = channel(ctx) orelse return null;
            if (!ctx.empty()) return null;
            return switch (ch) {
                .degrees => |d| .{ .hue_rotate = @floatCast(d) },
                // `<zero>`: the unit may be omitted from a literal zero.
                .number => |n| if (literal and n == 0) .{ .hue_rotate = 0 } else null,
                .percentage, .none => null,
            };
        },
        inline .brightness, .contrast, .grayscale, .invert, .opacity, .saturate, .sepia => |tag| {
            const clamped = tag == .grayscale or tag == .invert or tag == .opacity or tag == .sepia;
            if (ctx.empty()) return @unionInit(types.FilterFunction, @tagName(tag), 1);
            const first = ctx.next() orelse return null;
            const math = first.tag == .function;
            ctx.resetPoint(first.index);
            const ch = channel(ctx) orelse return null;
            if (!ctx.empty()) return null;
            var v: f64 = switch (ch) {
                .number => |n| n,
                .percentage => |p| p / 100,
                .degrees, .none => return null,
            };
            if (v < 0) {
                if (!math) return null;
                v = 0;
            }
            if (clamped) v = @min(v, 1);
            return @unionInit(types.FilterFunction, @tagName(tag), @floatCast(v));
        },
    }
}

const identity16 = [16]f32{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };

/// `none | <transform-list>` (Transforms 1 §3) up to the end of the value: `.none`,
/// a list, or null when it is not valid (also for perspective(), see TransformFunction).
pub fn transform(ctx: *Context, env: *Environment) !?types.Transform {
    if (keyword(ctx, bool, &.{.{ "none", true }}) != null) return .none;
    var functions: std.ArrayListUnmanaged(types.TransformFunction) = .empty;
    defer functions.deinit(env.allocator);
    var names: std.ArrayListUnmanaged(types.TransformName) = .empty;
    defer names.deinit(env.allocator);
    while (ctx.next()) |item| {
        if (item.tag != .function) return null;
        const name = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), TransformName, &.{
            .{ "matrix", .matrix },           .{ "matrix3d", .matrix3d },
            .{ "translate", .translate },     .{ "translate3d", .translate3d },
            .{ "translatex", .translateX },   .{ "translatey", .translateY },
            .{ "translatez", .translateZ },   .{ "scale", .scale },
            .{ "scale3d", .scale3d },         .{ "scalex", .scaleX },
            .{ "scaley", .scaleY },           .{ "scalez", .scaleZ },
            .{ "rotate", .rotate },           .{ "rotate3d", .rotate3d },
            .{ "rotatex", .rotateX },         .{ "rotatey", .rotateY },
            .{ "rotatez", .rotateZ },         .{ "skew", .skew },
            .{ "skewx", .skewX },             .{ "skewy", .skewY },
        }) orelse return null;
        const state = ctx.enterSequence(item.index);
        const f = transformArguments(ctx, name);
        ctx.resetState(state);
        try functions.append(env.allocator, f orelse return null);
        try names.append(env.allocator, name);
    }
    if (functions.items.len == 0) return null;
    return .{ .list = .{ .list = try env.internTransformList(.{ .functions = functions.items, .names = names.items }) } };
}

/// `none | <length-percentage> [ <length-percentage> <length>? ]?` (Transforms 2 §5).
pub fn translate(ctx: *Context) ?types.Translate {
    if (keyword(ctx, bool, &.{.{ "none", true }}) != null) return .none;
    const LP = types.LengthPercentage;
    const x = lengthPercentage(ctx, LP) orelse return null;
    const y = lengthPercentage(ctx, LP) orelse LP{ .px = 0 };
    const z = if (ctx.empty()) LP{ .px = 0 } else length(ctx, LP) orelse return null;
    return .{ .xyz = .{ .x = x, .y = y, .z = z } };
}

/// `none | <angle> | [ x | y | z | <number>{3} ] && <angle>` (Transforms 2 §5).
pub fn rotate(ctx: *Context) ?types.Rotate {
    if (keyword(ctx, bool, &.{.{ "none", true }}) != null) return .none;
    const Axis = enum { x, y, z };
    var axis: ?[3]f32 = null;
    var degrees: ?f32 = transformAngle(ctx, false);
    for (0..2) |_| {
        if (axis == null) {
            if (keyword(ctx, Axis, &.{ .{ "x", .x }, .{ "y", .y }, .{ "z", .z } })) |a| {
                axis = switch (a) {
                    .x => .{ 1, 0, 0 },
                    .y => .{ 0, 1, 0 },
                    .z => .{ 0, 0, 1 },
                };
                continue;
            }
            if (numberValue(ctx)) |n0| {
                const n1 = numberValue(ctx) orelse return null;
                const n2 = numberValue(ctx) orelse return null;
                axis = .{ n0, n1, n2 };
                continue;
            }
        }
        if (degrees == null) if (transformAngle(ctx, false)) |a| {
            degrees = a;
            continue;
        };
        break;
    }
    return .{ .axis_angle = .{ .axis = axis orelse .{ 0, 0, 1 }, .angle = degrees orelse return null } };
}

/// `none | [ <number> | <percentage> ]{1,3}` (Transforms 2 §5).
pub fn scale(ctx: *Context) ?types.Scale {
    if (keyword(ctx, bool, &.{.{ "none", true }}) != null) return .none;
    const sx = numberPercentage(ctx) orelse return null;
    const sy = numberPercentage(ctx) orelse sx;
    const sz = numberPercentage(ctx) orelse 1;
    return .{ .xyz = .{ sx, sy, sz } };
}

/// `transform-origin` (Transforms 1 §4).
pub fn transformOrigin(ctx: *Context) ?types.TransformOrigin {
    const LP = types.LengthPercentage;
    const Kw = enum { left, center, right, top, bottom };
    const Part = union(enum) { kw: Kw, lp: LP };
    var parts: [2]Part = undefined;
    var n: usize = 0;
    while (n < 2) {
        if (keyword(ctx, Kw, &.{ .{ "left", .left }, .{ "center", .center }, .{ "right", .right }, .{ "top", .top }, .{ "bottom", .bottom } })) |k| {
            parts[n] = .{ .kw = k };
        } else if (lengthPercentage(ctx, LP)) |v| {
            parts[n] = .{ .lp = v };
        } else break;
        n += 1;
    }
    if (n == 0) return null;
    const pct = struct {
        fn of(number_: f32) LP {
            return .{ .percentage = .{ .number = number_ } };
        }
        fn x(k: Kw) ?LP {
            return switch (k) {
                .left => of(0),
                .center => of(50),
                .right => of(100),
                .top, .bottom => null,
            };
        }
        fn y(k: Kw) ?LP {
            return switch (k) {
                .top => of(0),
                .center => of(50),
                .bottom => of(100),
                .left, .right => null,
            };
        }
    };
    var origin: types.TransformOrigin = .{ .x = pct.of(50), .y = pct.of(50) };
    if (n == 1) {
        switch (parts[0]) {
            .lp => |v| origin.x = v,
            .kw => |k| if (pct.x(k)) |v| {
                origin.x = v;
            } else {
                origin.y = pct.y(k).?;
            },
        }
        return origin;
    }
    // Two values: horizontal then vertical, unless two keywords say otherwise
    // (`top left`): a keyword pair may come in either order.
    const a = parts[0];
    const b = parts[1];
    if (a == .kw and b == .kw and (pct.x(a.kw) == null or pct.y(b.kw) == null)) {
        // Swapped: the first must be vertical, the second horizontal.
        origin.y = pct.y(a.kw) orelse return null;
        origin.x = pct.x(b.kw) orelse return null;
    } else {
        origin.x = switch (a) {
            .lp => |v| v,
            .kw => |k| pct.x(k) orelse return null,
        };
        origin.y = switch (b) {
            .lp => |v| v,
            .kw => |k| pct.y(k) orelse return null,
        };
    }
    if (!ctx.empty()) origin.z = length(ctx, LP) orelse return null;
    return origin;
}

/// CSS Masking 1 §5.1 `<geometry-box>`.
pub fn geometryBox(ctx: *Context) ?types.GeometryBox {
    return keyword(ctx, types.GeometryBox, &.{
        .{ "border-box", .border_box },   .{ "padding-box", .padding_box },
        .{ "content-box", .content_box }, .{ "margin-box", .margin_box },
        .{ "fill-box", .fill_box },       .{ "stroke-box", .stroke_box },
        .{ "view-box", .view_box },
    });
}

/// CSS Masking 1 §5.1 `clip-path`: `none | [ <basic-shape> || <geometry-box> ]`. Not
/// parsed (not done): `<clip-source>` (`url()`, an SVG `clipPath`) and `shape()`.
pub fn clipPath(ctx: *Context, env: *Environment) !?types.ClipPath {
    if (keyword(ctx, bool, &.{.{ "none", true }}) != null) return .none;
    var box: ?types.GeometryBox = null;
    var shape: ?types.BasicShape = null;
    var points: std.ArrayListUnmanaged([2]types.LengthPercentage) = .empty;
    defer points.deinit(env.allocator);
    var segments: std.ArrayListUnmanaged(types.PathSegment) = .empty;
    defer segments.deinit(env.allocator);
    for (0..2) |_| {
        if (box == null) if (geometryBox(ctx)) |b| {
            box = b;
            continue;
        };
        if (shape == null) if (try basicShape(ctx, env, &points, &segments)) |sh| {
            shape = sh;
            continue;
        };
        break;
    }
    const sh = shape orelse return if (box) |b| .{ .box = b } else null;
    return .{ .shape = .{ .shape = try env.internBasicShape(sh), .box = box } };
}

/// CSS Shapes 1 §3.1 `<basic-shape>` (`shape()` not done); the lists of `polygon()` and
/// `path()` are built in `points` / `segments` (the environment copies them).
fn basicShape(ctx: *Context, env: *Environment, points: *std.ArrayListUnmanaged([2]types.LengthPercentage), segments: *std.ArrayListUnmanaged(types.PathSegment)) !?types.BasicShape {
    const item = ctx.next() orelse return null;
    if (item.tag != .function) {
        ctx.resetPoint(item.index);
        return null;
    }
    const Name = enum { inset, rect, xywh, circle, ellipse, polygon, path };
    const name = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), Name, &.{
        .{ "inset", .inset },     .{ "rect", .rect },       .{ "xywh", .xywh },
        .{ "circle", .circle },   .{ "ellipse", .ellipse }, .{ "polygon", .polygon },
        .{ "path", .path },
    }) orelse {
        ctx.resetPoint(item.index);
        return null;
    };
    const state = ctx.enterSequence(item.index);
    defer ctx.resetState(state);
    const shape: ?types.BasicShape = switch (name) {
        .inset => shapeRect(ctx, false, false),
        .rect => shapeRect(ctx, true, false),
        .xywh => shapeRect(ctx, false, true),
        .circle => blk: {
            const radius = shapeRadius(ctx);
            const at = shapeAt(ctx) orelse break :blk null;
            break :blk .{ .circle = .{ .radius = radius orelse .closest_side, .at = at.position } };
        },
        .ellipse => blk: {
            var rx: types.ShapeRadius = .closest_side;
            var ry: types.ShapeRadius = .closest_side;
            if (shapeRadius(ctx)) |first| {
                rx = first;
                ry = shapeRadius(ctx) orelse break :blk null;
            }
            const at = shapeAt(ctx) orelse break :blk null;
            break :blk .{ .ellipse = .{ .rx = rx, .ry = ry, .at = at.position } };
        },
        .polygon => blk: {
            const rule = fillRule(ctx);
            if (rule != null and !skipComma(ctx)) break :blk null;
            points.clearRetainingCapacity();
            while (true) {
                const x = lengthPercentage(ctx, types.LengthPercentage) orelse break :blk null;
                const y = lengthPercentage(ctx, types.LengthPercentage) orelse break :blk null;
                try points.append(env.allocator, .{ x, y });
                if (!skipComma(ctx)) break;
            }
            break :blk .{ .polygon = .{ .even_odd = rule == .evenodd, .points = points.items } };
        },
        .path => blk: {
            const rule = fillRule(ctx);
            if (rule != null and !skipComma(ctx)) break :blk null;
            const location = string(ctx) orelse break :blk null;
            const text = try ctx.source_code.copyString(location, .{ .allocator = env.allocator });
            defer env.allocator.free(text);
            segments.clearRetainingCapacity();
            if (!try pathData(text, env.allocator, segments)) break :blk null;
            break :blk .{ .path = .{ .even_odd = rule == .evenodd, .segments = segments.items } };
        },
    };
    if (shape == null or !ctx.empty()) return error_or_null: {
        ctx.resetState(state);
        ctx.resetPoint(item.index);
        // The caller sees no shape; the declaration is then invalid (nothing else
        // parses a function here).
        break :error_or_null null;
    };
    return shape;
}

const FillRule = enum { nonzero, evenodd };
fn fillRule(ctx: *Context) ?FillRule {
    return keyword(ctx, FillRule, &.{ .{ "nonzero", .nonzero }, .{ "evenodd", .evenodd } });
}

/// `closest-side | farthest-side | <length-percentage [0,∞]>`.
fn shapeRadius(ctx: *Context) ?types.ShapeRadius {
    if (keyword(ctx, types.ShapeRadius, &.{ .{ "closest-side", .closest_side }, .{ "farthest-side", .farthest_side } })) |k| return k;
    const value = nonNegativeOrMath(ctx) orelse return null;
    return .{ .length = value };
}

/// `<length-percentage [0,∞]>`: a negative literal is invalid; a math function is
/// clamped (CSS Values 4 §10.12: `calc(-10px)` computes to `0px`, Chromium measured).
fn nonNegativeOrMath(ctx: *Context) ?types.LengthPercentage {
    const first = ctx.next() orelse return null;
    ctx.resetPoint(first.index);
    const is_math = first.tag == .function;
    const value = lengthPercentage(ctx, types.LengthPercentage) orelse return null;
    switch (value) {
        .px, .em, .rem => |v| if (v < 0) {
            if (!is_math) {
                ctx.resetPoint(first.index);
                return null;
            }
            return .{ .px = 0 };
        },
        .percentage => |p| if (p.number < 0) {
            if (!is_math) {
                ctx.resetPoint(first.index);
                return null;
            }
            return .{ .percentage = .{ .number = 0 } };
        },
        .calc => {},
    }
    return value;
}

/// `[ at <position> ]?`: null when something else follows; `.position` null when absent.
fn shapeAt(ctx: *Context) ?struct { position: ?types.BackgroundPosition } {
    if (ctx.empty()) return .{ .position = null };
    if (keyword(ctx, bool, &.{.{ "at", true }}) == null) return null;
    const pos = background.maskPosition(ctx) orelse return null;
    return .{ .position = pos };
}

/// `inset( <length-percentage>{1,4} [ round <'border-radius'> ]? )`, `rect( [ <lp> | auto
/// ]{4} [ round … ]? )`, `xywh( <lp>{2} <lp [0,∞]>{2} [ round … ]? )` — all as the
/// `inset()` they compute to (CSS Shapes 1 §3.2): `rect(t r b l)` is `inset(t calc(100% -
/// r) calc(100% - b) l)`, `auto` 0%; `xywh(x y w h)` is `inset(y calc(100% - x - w)
/// calc(100% - y - h) x)`.
fn shapeRect(ctx: *Context, comptime is_rect: bool, comptime is_xywh: bool) ?types.BasicShape {
    const LP = types.LengthPercentage;
    var edges: [4]LP = undefined;
    if (is_rect) {
        var given: [4]?LP = undefined;
        for (&given) |*g| {
            if (keyword(ctx, bool, &.{.{ "auto", true }}) != null) {
                g.* = null;
            } else g.* = lengthPercentage(ctx, LP) orelse return null;
        }
        const zero: LP = .{ .percentage = .{ .number = 0 } };
        edges = .{
            given[0] orelse zero,
            if (given[1]) |r| complement(ctx, &.{r}) orelse return null else zero,
            if (given[2]) |b| complement(ctx, &.{b}) orelse return null else zero,
            given[3] orelse zero,
        };
    } else if (is_xywh) {
        var v: [4]LP = undefined;
        for (&v, 0..) |*d, i| d.* = (if (i < 2) lengthPercentage(ctx, LP) else nonNegativeOrMath(ctx)) orelse return null;
        edges = .{ v[1], complement(ctx, &.{ v[0], v[2] }) orelse return null, complement(ctx, &.{ v[1], v[3] }) orelse return null, v[0] };
    } else {
        var given: [4]LP = undefined;
        var n: usize = 0;
        while (n < 4) : (n += 1) given[n] = lengthPercentage(ctx, LP) orelse break;
        edges = switch (n) {
            0 => return null,
            1 => .{ given[0], given[0], given[0], given[0] },
            2 => .{ given[0], given[1], given[0], given[1] },
            3 => .{ given[0], given[1], given[2], given[1] },
            else => given,
        };
    }
    var radii: [4]types.BorderRadius = @splat(types.BorderRadius.zero);
    if (keyword(ctx, bool, &.{.{ "round", true }}) != null) {
        const ns = struct {
            fn list(c: *Context) ?[4]LP {
                var r: [4]LP = undefined;
                var num: usize = 0;
                while (num < 4) : (num += 1) r[num] = borderRadius(c) orelse break;
                return switch (num) {
                    0 => null,
                    1 => .{ r[0], r[0], r[0], r[0] },
                    2 => .{ r[0], r[1], r[0], r[1] },
                    3 => .{ r[0], r[1], r[2], r[1] },
                    else => r,
                };
            }
        };
        const xs = ns.list(ctx) orelse return null;
        const ys = if (slash(ctx)) ns.list(ctx) orelse return null else xs;
        for (&radii, 0..) |*r, i| r.* = .{ .x = xs[i], .y = ys[i] };
    }
    return .{ .inset = .{ .edges = edges, .radii = radii } };
}

/// `100% - a - b - …` as a <length-percentage>: a percentage when every term is one or a
/// zero length, a length-only result folded (`calc(100% - 20px)` stays a math function).
fn complement(ctx: *Context, terms: []const types.LengthPercentage) ?types.LengthPercentage {
    var pct: f32 = 100;
    var px: f32 = 0;
    var others: [4]types.LengthPercentage = undefined;
    var other_count: usize = 0;
    for (terms) |t| switch (t) {
        .percentage => |p| pct -= p.number,
        .px => |v| px -= v,
        else => {
            others[other_count] = t;
            other_count += 1;
        },
    };
    if (other_count == 0 and px == 0) return .{ .percentage = .{ .number = pct } };
    const env = ctx.env orelse return null;
    return .{ .calc = .{ .id = env.calc.complementOf(env.allocator, pct, px, others[0..other_count]) catch return null, .font_size = 0, .root_font_size = 0 } };
}

/// SVG 2 §9.3.9 path data (the grammar, strictly: an error anywhere makes the whole
/// `path()` invalid, CSS Shapes 1 §3.1), into absolute segments. An empty string is
/// invalid (Chromium measured), as is data that does not start with a moveto.
pub fn pathData(text: []const u8, allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(types.PathSegment)) !bool {
    var i: usize = 0;
    const ns = struct {
        fn ws(t: []const u8, at: *usize) void {
            while (at.* < t.len and (t[at.*] == ' ' or t[at.*] == '\t' or t[at.*] == '\n' or t[at.*] == '\r' or t[at.*] == 0x0c)) at.* += 1;
        }
        fn commaWs(t: []const u8, at: *usize) void {
            ws(t, at);
            if (at.* < t.len and t[at.*] == ',') {
                at.* += 1;
                ws(t, at);
            }
        }
        fn number(t: []const u8, at: *usize) ?f32 {
            const start = at.*;
            var j = start;
            if (j < t.len and (t[j] == '+' or t[j] == '-')) j += 1;
            var digits = false;
            while (j < t.len and std.ascii.isDigit(t[j])) : (j += 1) digits = true;
            if (j < t.len and t[j] == '.') {
                j += 1;
                while (j < t.len and std.ascii.isDigit(t[j])) : (j += 1) digits = true;
            }
            if (!digits) return null;
            if (j < t.len and (t[j] == 'e' or t[j] == 'E')) {
                var k = j + 1;
                if (k < t.len and (t[k] == '+' or t[k] == '-')) k += 1;
                if (k < t.len and std.ascii.isDigit(t[k])) {
                    while (k < t.len and std.ascii.isDigit(t[k])) k += 1;
                    j = k;
                }
            }
            const v = std.fmt.parseFloat(f32, t[start..j]) catch return null;
            if (!std.math.isFinite(v)) return null;
            at.* = j;
            return v;
        }
        fn flag(t: []const u8, at: *usize) ?f32 {
            if (at.* >= t.len) return null;
            const ch = t[at.*];
            if (ch != '0' and ch != '1') return null;
            at.* += 1;
            return if (ch == '1') 1 else 0;
        }
    };
    var cur = [2]f32{ 0, 0 };
    var start = [2]f32{ 0, 0 };
    var cmd: u8 = 0;
    ns.ws(text, &i);
    if (i >= text.len) return false;
    while (true) {
        ns.ws(text, &i);
        if (i >= text.len) break;
        const ch = text[i];
        if (std.ascii.isAlphabetic(ch)) {
            if (std.mem.indexOfScalar(u8, "MmLlHhVvCcSsQqTtAaZz", ch) == null) return false;
            cmd = ch;
            i += 1;
        } else {
            // A repeated command: after a moveto, a lineto; after a closepath, none.
            switch (cmd) {
                0, 'Z', 'z' => return false,
                'M' => cmd = 'L',
                'm' => cmd = 'l',
                else => {},
            }
        }
        if (out.items.len == 0 and std.ascii.toUpper(cmd) != 'M') return false;
        const upper = std.ascii.toUpper(cmd);
        const rel = std.ascii.isLower(cmd);
        var seg: types.PathSegment = .{ .cmd = upper };
        if (upper == 'Z') {
            cur = start;
            try out.append(allocator, seg);
            continue;
        }
        const count = types.PathSegment.argCount(upper);
        ns.ws(text, &i);
        for (0..count) |k| {
            if (k > 0) ns.commaWs(text, &i);
            seg.args[k] = (if (upper == 'A' and (k == 3 or k == 4)) ns.flag(text, &i) else ns.number(text, &i)) orelse return false;
        }
        if (rel) switch (upper) {
            'H' => seg.args[0] += cur[0],
            'V' => seg.args[0] += cur[1],
            'A' => {
                seg.args[5] += cur[0];
                seg.args[6] += cur[1];
            },
            else => {
                var k: usize = 0;
                while (k < count) : (k += 2) {
                    seg.args[k] += cur[0];
                    seg.args[k + 1] += cur[1];
                }
            },
        };
        switch (upper) {
            'H' => cur[0] = seg.args[0],
            'V' => cur[1] = seg.args[0],
            else => {
                cur = .{ seg.args[count - 2], seg.args[count - 1] };
            },
        }
        if (upper == 'M') start = cur;
        try out.append(allocator, seg);
        ns.commaWs(text, &i);
    }
    return out.items.len != 0;
}

/// `transform-box` (Transforms 1 §5).
pub fn transformBox(ctx: *Context) ?types.TransformBox {
    return keyword(ctx, types.TransformBox, &.{
        .{ "content-box", .content_box },
        .{ "border-box", .border_box },
        .{ "fill-box", .fill_box },
        .{ "stroke-box", .stroke_box },
        .{ "view-box", .view_box },
    });
}
