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

/// CSS Level 3 Named Colors (147 colors) as key-value pairs
/// https://www.w3.org/TR/css-color-3/#svg-color
/// Format: RRGGBBAA (big-endian u32)
const namedColorKVs = [_]SourceCode.KV(u32){
    // Basic 16 colors
    .{ "black", 0x000000FF }, .{ "silver", 0xC0C0C0FF }, .{ "gray", 0x808080FF }, .{ "grey", 0x808080FF },
    .{ "white", 0xFFFFFFFF }, .{ "maroon", 0x800000FF }, .{ "red", 0xFF0000FF }, .{ "purple", 0x800080FF },
    .{ "fuchsia", 0xFF00FFFF }, .{ "green", 0x008000FF }, .{ "lime", 0x00FF00FF }, .{ "olive", 0x808000FF },
    .{ "yellow", 0xFFFF00FF }, .{ "navy", 0x000080FF }, .{ "blue", 0x0000FFFF }, .{ "teal", 0x008080FF },
    .{ "aqua", 0x00FFFFFF }, .{ "cyan", 0x00FFFFFF }, .{ "magenta", 0xFF00FFFF },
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
        else => .{ .px = absLength(ctx, unit, number) },
    };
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

pub fn integer(ctx: *Context) ?i32 {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_integer) {
        if (item.index.extra(ctx.ast).integer) |value| return value;
    }

    ctx.resetPoint(item.index);
    return null;
}

// Spec: CSS 2.2
// <length>
/// A length in an absolute or viewport unit, in px.
fn absLength(ctx: *const Context, unit: zss.syntax.Token.Unit, number: f32) f32 {
    return zss.values.calc.absoluteLengthPx(unit, number, ctx.viewport_width_px, ctx.viewport_height_px).?;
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
        .linear => |l| {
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
    return .{ .calc = .{ .id = id, .font_size = 0, .root_font_size = 0 } };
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
    if (identifier(ctx)) |ident| {
        if (ctx.source_code.mapIdentifierValue(ident, u32, &namedColorKVs)) |rgba| {
            return .{ .rgba = rgba };
        }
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

            const kind = ctx.source_code.mapIdentifierValue(fn_loc, enum { rgb, hsl }, &.{
                .{ "rgb", .rgb },
                .{ "rgba", .rgb },
                .{ "hsl", .hsl },
                .{ "hsla", .hsl },
            });
            if (kind) |k| {
                const state = ctx.enterSequence(item.index);
                defer ctx.resetState(state);
                if (colorFunction(ctx, k == .hsl)) |rgba| return .{ .rgba = rgba };
                return null;
            }
        }
        ctx.resetPoint(item.index);
    }

    return null;
}

/// One argument of rgb() / hsl(): a number, a percentage, or an angle.
const ColorArg = union(enum) { number: f32, percentage: f32, degrees: f32 };

fn colorArg(ctx: *Context) ?ColorArg {
    const arg = ctx.next() orelse return null;
    switch (arg.tag) {
        .token_integer => return .{ .number = @floatFromInt(arg.index.extra(ctx.ast).integer orelse return null) },
        .token_number => return .{ .number = arg.index.extra(ctx.ast).number orelse return null },
        // Percentage tokens hold the number as written (50% = 50); a color argument is the fraction.
        .token_percentage => return .{ .percentage = (arg.index.extra(ctx.ast).number orelse return null) / 100.0 },
        .token_dimension => {
            ctx.resetPoint(arg.index);
            return .{ .degrees = angle(ctx) orelse return null };
        },
        else => {
            ctx.resetPoint(arg.index);
            return null;
        },
    }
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

/// CSS Color 4 §4.1 / §7: the arguments of rgb()/rgba() or hsl()/hsla() in
/// the legacy comma syntax or the modern space syntax with an optional
/// `/ alpha`. Out-of-range channels clamp. Returns RGBA8 packed as 0xRRGGBBAA.
fn colorFunction(ctx: *Context, is_hsl: bool) ?u32 {
    var args: [4]ColorArg = undefined;
    var count: usize = 3;
    args[0] = colorArg(ctx) orelse return null;
    // The legacy syntax separates every argument with a comma; the modern
    // one uses spaces and takes the alpha after a slash.
    const save = ctx.savePoint();
    const legacy = if (ctx.next()) |sep| sep.tag == .token_comma else false;
    if (!legacy) ctx.resetPoint(save);
    args[1] = colorArg(ctx) orelse return null;
    if (legacy) {
        const sep = ctx.next() orelse return null;
        if (sep.tag != .token_comma) return null;
    }
    args[2] = colorArg(ctx) orelse return null;
    if (ctx.next()) |sep| {
        const is_slash = sep.tag == .token_delim and ctx.source_code.text[@intFromEnum(sep.index.location(ctx.ast))] == '/';
        if (if (legacy) sep.tag != .token_comma else !is_slash) return null;
        args[3] = colorArg(ctx) orelse return null;
        count = 4;
    }
    if (!ctx.empty()) return null;

    const alpha: f32 = if (count == 4) switch (args[3]) {
        .number => |n| n,
        .percentage => |p| p,
        .degrees => return null,
    } else 1.0;

    var rgb: [3]f32 = undefined;
    if (is_hsl) {
        const hue: f32 = switch (args[0]) {
            .number => |n| n,
            .degrees => |d| d,
            .percentage => return null,
        };
        const sat: f32 = switch (args[1]) {
            .percentage => |p| p,
            .number => |n| n / 100.0,
            .degrees => return null,
        };
        const light: f32 = switch (args[2]) {
            .percentage => |p| p,
            .number => |n| n / 100.0,
            .degrees => return null,
        };
        rgb = hslToRgb(hue, std.math.clamp(sat, 0, 1), std.math.clamp(light, 0, 1));
    } else {
        for (0..3) |i| rgb[i] = switch (args[i]) {
            .number => |n| n / 255.0,
            .percentage => |p| p,
            .degrees => return null,
        };
    }
    var out: u32 = 0;
    for (rgb) |channel| out = (out << 8) | @as(u32, @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255.0)));
    return (out << 8) | @as(u32, @intFromFloat(@round(std.math.clamp(alpha, 0, 1) * 255.0)));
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
        // .{ "inline-table", .inline_table },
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
    });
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

pub fn whiteSpace(ctx: *Context) ?types.WhiteSpace {
    return keyword(ctx, types.WhiteSpace, &.{
        .{ "normal", .normal },
        .{ "nowrap", .nowrap },
        .{ "pre", .pre },
        .{ "pre-wrap", .pre_wrap },
        .{ "pre-line", .pre_line },
    });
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
            break :blk switch (unit) {
                .px => .{ .px = number },
                .em => .{ .em = number },
                .rem => .{ .rem = number },
                else => .{ .px = absLength(ctx, unit, number) },
            };
        },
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
    var chain: [16]types.FontFamily = undefined;
    var chain_len: usize = 0;
    // The chain ends at the first available family that is not an @font-face one.
    var chain_done = false;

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

        if (!chain_done and chain_len < chain.len) {
            const in_chain: ?types.FontFamily = if (generic) |g|
                renderedGenericFamily(g)
            else if (fontFaceFamily(env, name.items)) |idx|
                .{ .custom = idx }
            else
                availableNamedFamily(env, name.items);
            if (in_chain) |family| {
                chain[chain_len] = family;
                chain_len += 1;
                const is_font_face = switch (family) {
                    .custom => |idx| idx < env.font_face_families,
                    else => false,
                };
                if (is_font_face) {
                    env.custom_fonts_referenced |= if (referencedBit(family)) |bit| bit else 0;
                    if (resolved == null and !familyPending(env, family)) resolved = family;
                } else {
                    chain_done = true;
                    if (resolved == null) resolved = family;
                }
            }
        }

        const separator = ctx.next() orelse break;
        if (separator.tag != .token_comma) return null;
    }

    if (resolved) |family| env.custom_fonts_referenced |= if (referencedBit(family)) |bit| bit else 0;
    // No available family: the UA's standard font.
    if (!chain_done and chain_len < chain.len) {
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

pub fn textDecoration(ctx: *Context) ?types.TextDecoration {
    return keyword(ctx, types.TextDecoration, &.{
        .{ "none", .none },
        .{ "underline", .underline },
        .{ "overline", .overline },
        .{ "line-through", .line_through },
    });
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

/// Parse gap: <length>. Returns layout units (4 units = 1px).
pub fn gap(ctx: *Context) ?types.Length {
    return parseLength(ctx);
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
                const number: f32 = item.index.extra(ctx.ast).number orelse
                    @floatFromInt(item.index.extra(ctx.ast).integer orelse return null);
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
                else => .{ .px = absLength(ctx, unit, number) },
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
/// with the color stop list of CSS Images 4 §3.5.1 (one stop is a list, a stop has up
/// to two positions, a color hint may stand between two stops). A unitless 0 is an
/// angle here (as in browsers). Not parsed, so not a gradient: a color interpolation
/// method (`in oklch`), a `calc()` that mixes lengths and percentages as a position,
/// radial and conic gradients, the prefixed forms. Consumes nothing on failure.
pub fn gradient(ctx: *Context, env: *Environment) !?*const types.Gradient {
    const item = ctx.next() orelse return null;
    if (item.tag != .function) {
        ctx.resetPoint(item.index);
        return null;
    }
    const repeating = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), bool, &.{
        .{ "linear-gradient", false },
        .{ "repeating-linear-gradient", true },
    }) orelse {
        ctx.resetPoint(item.index);
        return null;
    };
    var stops: std.ArrayListUnmanaged(types.Gradient.Stop) = .empty;
    defer stops.deinit(env.allocator);
    const state = ctx.enterSequence(item.index);
    const direction = gradientArguments(ctx, env.allocator, &stops) catch |err| {
        ctx.resetState(state);
        return err;
    };
    ctx.resetState(state);
    const dir = direction orelse {
        ctx.resetPoint(item.index);
        return null;
    };
    return try env.internGradient(.{ .repeating = repeating, .direction = dir, .stops = stops.items });
}

fn gradientArguments(ctx: *Context, allocator: Allocator, stops: *std.ArrayListUnmanaged(types.Gradient.Stop)) !?types.Gradient.Direction {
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
    if (direction != null) {
        const comma = ctx.next() orelse return null;
        if (comma.tag != .token_comma) return null;
    }

    var last_is_hint = false;
    while (true) {
        if (color(ctx)) |stop_color| {
            const first = lengthPercentage(ctx, Gradient.Offset);
            const second = if (first != null) lengthPercentage(ctx, Gradient.Offset) else null;
            try stops.append(allocator, .{ .color = stop_color, .position = first });
            if (second) |pos| try stops.append(allocator, .{ .color = stop_color, .position = pos });
            last_is_hint = false;
        } else if (lengthPercentage(ctx, Gradient.Offset)) |hint| {
            // A hint stands between two color stops.
            if (stops.items.len == 0 or last_is_hint) return null;
            try stops.append(allocator, .{ .color = null, .position = hint });
            last_is_hint = true;
        } else return null;
        const comma = ctx.next() orelse break;
        if (comma.tag != .token_comma) return null;
    }
    if (last_is_hint) return null;
    return direction orelse Gradient.to_bottom;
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

pub fn borderRadius(ctx: *Context) ?types.BorderRadius {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_dimension) {
        if (genericLength(ctx, types.BorderRadius, item.index)) |result| {
            if (result.number() < 0) return null;
            return result;
        }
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
    try ns.expectValue(zIndex, "9999999999999999", null);
    try ns.expectValue(zIndex, "-9999999999999999", null);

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


// --- CSS Grid value parsers ---

/// Hash an identifier at a Location using FNV-1a (case-insensitive).
fn hashIdentAtLocation(ctx: *Context, loc: Location) u32 {
    var it = ctx.source_code.identTokenIterator(loc);
    var h: u32 = 2166136261;
    while (it.next()) |codepoint| {
        // Case-insensitive: lowercase ASCII
        const byte: u8 = if (codepoint >= 'A' and codepoint <= 'Z')
            @intCast(codepoint + 32)
        else if (codepoint <= 0x7F)
            @intCast(codepoint)
        else
            @intCast(codepoint & 0xFF);
        h ^= byte;
        h *%= 16777619;
    }
    return h;
}

/// Hash a string token's contents using FNV-1a (case-insensitive).
fn hashStringAtLocation(ctx: *Context, loc: Location) u32 {
    var it = ctx.source_code.stringTokenIterator(loc);
    var h: u32 = 2166136261;
    while (it.next()) |codepoint| {
        const byte: u8 = if (codepoint >= 'A' and codepoint <= 'Z')
            @intCast(codepoint + 32)
        else if (codepoint <= 0x7F)
            @intCast(codepoint)
        else
            @intCast(codepoint & 0xFF);
        h ^= byte;
        h *%= 16777619;
    }
    return h;
}

/// Parse a single grid track size: auto | min-content | max-content | <length> | <percentage> | <number>fr | minmax(...)
fn gridTrackSize(ctx: *Context) ?types.GridTrackSize {
    const save = ctx.savePoint();
    // Try keywords
    if (keyword(ctx, enum { auto, min_content, max_content }, &.{
        .{ "auto", .auto },
        .{ "min-content", .min_content },
        .{ "max-content", .max_content },
    })) |kw| {
        return switch (kw) {
            .auto => .{ .kind = .auto },
            .min_content => .{ .kind = .min_content },
            .max_content => .{ .kind = .max_content },
        };
    }
    // Try minmax() function
    const item = ctx.next() orelse return null;
    if (item.tag == .function) {
        const fn_loc = item.index.location(ctx.ast);
        if (ctx.source_code.mapIdentifierValue(fn_loc, enum { minmax }, &.{
            .{ "minmax", .minmax },
        })) |_| {
            // Enter function argument sequence
            const state = ctx.enterSequence(item.index);
            defer ctx.resetState(state);

            // Parse minmax(min, max)
            const min_val = gridTrackSize(ctx) orelse {
                ctx.resetPoint(save);
                return null;
            };
            // Expect comma
            const comma = ctx.next() orelse {
                ctx.resetPoint(save);
                return null;
            };
            if (comma.tag != .token_comma) {
                ctx.resetPoint(save);
                return null;
            }
            const max_val = gridTrackSize(ctx) orelse {
                ctx.resetPoint(save);
                return null;
            };
            return types.GridTrackSize{
                .kind = .minmax,
                .value = min_val.value,
                .value_unit = min_val.value_unit,
                .max_kind = max_val.kind,
                .max_value = max_val.value,
                .max_value_unit = max_val.value_unit,
            };
        }
        ctx.resetPoint(save);
        return null;
    }
    ctx.resetPoint(save);
    // Try <dimension> (length with units) for fr or fixed
    if (parseFrOrLength(ctx)) |result| return result;
    // Try bare 0 (integer)
    if (integer(ctx)) |val| {
        if (val == 0) return types.GridTrackSize.initFixed(0);
    }
    ctx.resetPoint(save);
    return null;
}

/// Parse a dimension token as either fr or a length in layout units.
fn parseFrOrLength(ctx: *Context) ?types.GridTrackSize {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_dimension) {
        const index = item.index;
        var children = index.children(ctx.ast);
        const unit_index = children.nextSkipSpaces(ctx.ast).?;
        const number: f32 = index.extra(ctx.ast).number orelse blk: {
            const int_val = index.extra(ctx.ast).integer orelse {
                ctx.resetPoint(item.index);
                return null;
            };
            break :blk @floatFromInt(int_val);
        };
        const unit = unit_index.extra(ctx.ast).unit orelse {
            // Check for 'fr' unit which isn't a standard CSS unit
            const loc = unit_index.location(ctx.ast);
            if (ctx.source_code.identifierEqlIgnoreCase(loc, "fr")) {
                return types.GridTrackSize.initFr(number);
            }
            ctx.resetPoint(item.index);
            return null;
        };
        const px: f32 = switch (unit) {
            .em => return types.GridTrackSize.initFontRelative(.em, number),
            .rem => return types.GridTrackSize.initFontRelative(.rem, number),
            else => absLength(ctx, unit, number),
        };
        return types.GridTrackSize.initFixed(pxToUnits(px));
    }
    ctx.resetPoint(item.index);
    return null;
}

/// Parse grid-template-columns or grid-template-rows: <track-size>+
pub fn gridTrackList(ctx: *Context) ?types.GridTrackList {
    var result = types.GridTrackList{};
    // Parse track sizes until we hit '/' or end
    while (result.count < types.MAX_GRID_TRACKS) {
        const save = ctx.savePoint();
        // Stop at '/' (used in grid-template shorthand)
        const item = ctx.next() orelse break;
        if (item.tag == .token_delim) {
            // Check for '/'
            ctx.resetPoint(save);
            break;
        }
        ctx.resetPoint(save);
        // Try to parse a track size
        const track = gridTrackSize(ctx) orelse break;
        result.tracks[result.count] = track;
        result.count += 1;
    }
    if (result.count == 0) return null;
    return result;
}

/// Parse grid-template-areas: <string>+
/// Each string is one row. Area names within a string are space-separated.
pub fn gridAreas(ctx: *Context) ?types.GridAreas {
    var result = types.GridAreas{};
    var row: u8 = 0;
    var max_cols: u8 = 0;
    while (row < types.MAX_GRID_TRACKS) {
        const loc = string(ctx) orelse break;
        // Parse the area names from this row string
        var col: u8 = 0;
        var it = ctx.source_code.stringTokenIterator(loc);
        var name_start: bool = false;
        var name_hash: u32 = 2166136261;
        while (it.next()) |codepoint| {
            if (codepoint == ' ' or codepoint == '\t') {
                if (name_start) {
                    // End of name
                    if (name_hash != 2166136261 and col < types.MAX_GRID_TRACKS) {
                        addAreaCell(&result, row, col, name_hash);
                        col += 1;
                    }
                    name_start = false;
                    name_hash = 2166136261;
                }
            } else {
                name_start = true;
                if (codepoint == '.') {
                    // Dot = unnamed cell
                    if (col < types.MAX_GRID_TRACKS) col += 1;
                    name_start = false;
                    name_hash = 2166136261;
                } else {
                    // Hash the character (case-insensitive)
                    const byte: u8 = if (codepoint >= 'A' and codepoint <= 'Z')
                        @intCast(codepoint + 32)
                    else if (codepoint <= 0x7F)
                        @intCast(codepoint)
                    else
                        @intCast(codepoint & 0xFF);
                    name_hash ^= byte;
                    name_hash *%= 16777619;
                }
            }
        }
        // Final name in row
        if (name_start and name_hash != 2166136261 and col < types.MAX_GRID_TRACKS) {
            addAreaCell(&result, row, col, name_hash);
            col += 1;
        }
        if (col > max_cols) max_cols = col;
        row += 1;
    }
    if (row == 0) return null;
    return result;
}

/// Add a cell to the grid area map. If the name_hash already has an entry, extend it.
/// Otherwise create a new entry.
fn addAreaCell(areas: *types.GridAreas, row: u8, col: u8, name_hash: u32) void {
    // Look for existing entry with same hash
    for (areas.entries[0..areas.count]) |*entry| {
        if (entry.name_hash == name_hash) {
            // Extend the area to include this cell
            if (row < entry.row_start) entry.row_start = row;
            if (row + 1 > entry.row_end) entry.row_end = row + 1;
            if (col < entry.col_start) entry.col_start = col;
            if (col + 1 > entry.col_end) entry.col_end = col + 1;
            return;
        }
    }
    // New area
    if (areas.count < types.MAX_GRID_AREAS) {
        areas.entries[areas.count] = .{
            .name_hash = name_hash,
            .row_start = row,
            .row_end = row + 1,
            .col_start = col,
            .col_end = col + 1,
        };
        areas.count += 1;
    }
}

/// Parse grid-template shorthand: [<area-strings>? <row-tracks>] / <column-tracks>
/// Wikipedia uses: grid-template: min-content 1fr min-content / 12.25rem minmax(0, 1fr)
pub fn gridTemplate(ctx: *Context) ?struct { rows: types.GridTrackList, columns: types.GridTrackList, areas: types.GridAreas } {
    // Try parsing areas first (strings interleaved with row sizes)
    var rows = types.GridTrackList{};
    var areas = types.GridAreas{};
    // Parse row tracks (and possible area strings) before '/'
    while (rows.count < types.MAX_GRID_TRACKS) {
        const save = ctx.savePoint();
        // Check for area string (e.g., 'siteNotice siteNotice')
        if (string(ctx)) |loc| {
            // Parse area names from this row string
            var col: u8 = 0;
            var sit = ctx.source_code.stringTokenIterator(loc);
            var name_started: bool = false;
            var name_h: u32 = 2166136261;
            while (sit.next()) |codepoint| {
                if (codepoint == ' ' or codepoint == '\t') {
                    if (name_started) {
                        if (name_h != 2166136261 and col < types.MAX_GRID_TRACKS) {
                            addAreaCell(&areas, rows.count, col, name_h);
                            col += 1;
                        }
                        name_started = false;
                        name_h = 2166136261;
                    }
                } else {
                    name_started = true;
                    if (codepoint == '.') {
                        if (col < types.MAX_GRID_TRACKS) col += 1;
                        name_started = false;
                        name_h = 2166136261;
                    } else {
                        const byte: u8 = if (codepoint >= 'A' and codepoint <= 'Z')
                            @intCast(codepoint + 32)
                        else if (codepoint <= 0x7F)
                            @intCast(codepoint)
                        else
                            @intCast(codepoint & 0xFF);
                        name_h ^= byte;
                        name_h *%= 16777619;
                    }
                }
            }
            // Final name in row
            if (name_started and name_h != 2166136261 and col < types.MAX_GRID_TRACKS) {
                addAreaCell(&areas, rows.count, col, name_h);
            }
            // After area string, optionally parse a row track size
            rows.tracks[rows.count] = gridTrackSize(ctx) orelse .{ .kind = .auto };
            rows.count += 1;
            continue;
        }
        // Check for '/' delimiter
        const item = ctx.next() orelse break;
        if (item.tag == .token_delim) {
            // Assume it's '/' — move to column parsing
            break;
        }
        ctx.resetPoint(save);
        // Try to parse a row track size
        const track = gridTrackSize(ctx) orelse break;
        rows.tracks[rows.count] = track;
        rows.count += 1;
    }
    // Parse column tracks after '/'. If there is no '/', columns is empty (auto-sized).
    const columns = gridTrackList(ctx) orelse types.GridTrackList{};
    return .{ .rows = rows, .columns = columns, .areas = areas };
}

/// Parse grid-area: <ident> (the area name)
pub fn gridAreaPlacement(ctx: *Context) ?types.GridAreaPlacement {
    const loc = identifier(ctx) orelse return null;
    return hashIdentAtLocation(ctx, loc);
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
