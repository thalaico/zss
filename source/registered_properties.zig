//! Registered custom properties (CSS Properties and Values API 1).
//!
//! A registration (`@property` §3, `CSS.registerProperty()` §4) gives a custom
//! property a syntax (§5), whether it inherits and an initial value. This file
//! holds what does not depend on the document: the syntax string grammar (§5.4
//! "consume a syntax definition"), the validity of a registration, and the
//! computed value of a specified value against a syntax (§2.4: lengths in px,
//! angles in deg, times in s, resolutions in dppx, colors as rgb() / rgba(),
//! math functions evaluated; text as Chromium serializes it, measured).
//!
//! `custom_properties` applies registrations: an unregistered or `*` property
//! keeps its token text, a typed one gets its computed value here, and a value
//! that does not match is invalid at computed-value time.
//!
//! Not done: the `<image>`, `<url>`, `<transform-function>` and `<transform-list>`
//! components (a syntax naming one is rejected, so the rule or call registers
//! nothing), a math function that does not fold to `a% + b px` in a
//! `<length-percentage>` (invalid), math functions for `<time>` and
//! `<resolution>`, the units zss does not parse anywhere (`ex`, `ch`, `lh`, ...).
//!
//! Interpolation (§2.6) is web_animations.js `combineCustom`: it reads the syntax
//! through page.zig `nativeAnimations` op 13 and hands the mixed value back as a
//! specified value, which is computed here like any other.
const std = @import("std");
const Allocator = std.mem.Allocator;
const zss = @import("zss.zig");
const Ast = zss.syntax.Ast;
const SourceCode = zss.syntax.SourceCode;
const calc = zss.values.calc;

pub const Kind = enum {
    length,
    number,
    percentage,
    length_percentage,
    string,
    color,
    integer,
    angle,
    time,
    resolution,
    custom_ident,
    /// A literal identifier of the syntax (case-sensitive).
    ident,
};

pub const Multiplier = enum {
    none,
    /// `+`: a space-separated list of one or more.
    space,
    /// `#`: a comma-separated list of one or more.
    comma,
};

pub const Component = struct {
    kind: Kind,
    /// For `.ident`.
    ident: []const u8 = "",
    multiplier: Multiplier = .none,
};

pub const Syntax = struct {
    /// `*`: any value; its computed value is the specified one with var() substituted.
    universal: bool = false,
    /// The alternatives, in order (the first one that matches gives the value).
    components: []const Component = &.{},
};

pub const Registration = struct {
    syntax: Syntax,
    inherits: bool,
    /// The initial value as a computed value. Null only for the universal syntax
    /// without one: the guaranteed-invalid value.
    initial: ?[]const u8,
};

const whitespace = " \t\r\n\x0c";

/// §5.4 "consume a syntax definition": null if `text` is not a valid syntax string,
/// or names a component this implementation does not compute (see the file comment).
pub fn parseSyntax(arena: Allocator, text: []const u8) Allocator.Error!?Syntax {
    const s = std.mem.trim(u8, text, whitespace);
    if (s.len == 0) return null;
    if (std.mem.eql(u8, s, "*")) return .{ .universal = true };
    var components: std.ArrayListUnmanaged(Component) = .empty;
    var i: usize = 0;
    while (true) {
        var component: Component = undefined;
        if (s[i] == '<') {
            const end = std.mem.indexOfScalarPos(u8, s, i, '>') orelse return null;
            component = .{ .kind = dataTypeName(s[i + 1 .. end]) orelse return null };
            i = end + 1;
        } else if (identStartsAt(s, i)) {
            const start = i;
            while (i < s.len and isNameChar(s[i])) i += 1;
            const ident = s[start..i];
            if (isReservedIdent(ident)) return null;
            component = .{ .kind = .ident, .ident = try arena.dupe(u8, ident) };
        } else return null;
        // A multiplier follows its component at once (whitespace before it is an error).
        if (i < s.len and (s[i] == '+' or s[i] == '#')) {
            component.multiplier = if (s[i] == '+') .space else .comma;
            i += 1;
        }
        try components.append(arena, component);
        while (i < s.len and std.mem.indexOfScalar(u8, whitespace, s[i]) != null) i += 1;
        if (i == s.len) break;
        if (s[i] != '|') return null;
        i += 1;
        while (i < s.len and std.mem.indexOfScalar(u8, whitespace, s[i]) != null) i += 1;
        if (i == s.len) return null;
    }
    return .{ .components = components.items };
}

/// The supported data type names of §5.1 (without the angle brackets).
fn dataTypeName(name: []const u8) ?Kind {
    const map = [_]struct { []const u8, Kind }{
        .{ "length", .length },           .{ "number", .number },
        .{ "percentage", .percentage },   .{ "length-percentage", .length_percentage },
        .{ "string", .string },           .{ "color", .color },
        .{ "integer", .integer },         .{ "angle", .angle },
        .{ "time", .time },               .{ "resolution", .resolution },
        .{ "custom-ident", .custom_ident },
    };
    for (map) |entry| if (std.mem.eql(u8, entry[0], name)) return entry[1];
    return null;
}

fn isNameChar(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch >= 0x80;
}

fn isNameStart(ch: u8) bool {
    return std.ascii.isAlphabetic(ch) or ch == '_' or ch >= 0x80;
}

/// Whether an <ident-token> starts at `s[i]` (CSS Syntax 3 §4.3.9, without escapes).
fn identStartsAt(s: []const u8, i: usize) bool {
    if (isNameStart(s[i])) return true;
    if (s[i] != '-' or i + 1 >= s.len) return false;
    return isNameStart(s[i + 1]) or s[i + 1] == '-';
}

/// CSS-wide keywords and `default` (CSS Values 4 §3.2: not a <custom-ident>).
pub fn isReservedIdent(ident: []const u8) bool {
    inline for (.{ "initial", "inherit", "unset", "revert", "revert-layer", "default" }) |k| {
        if (std.ascii.eqlIgnoreCase(ident, k)) return true;
    }
    return false;
}

pub const RegisterError = error{
    /// The syntax string is not valid (or not supported).
    InvalidSyntax,
    /// A typed syntax without an initial value.
    MissingInitial,
    /// The initial value does not parse against the syntax, or is not
    /// computationally independent (§3.3, §4.2 step 6).
    InvalidInitial,
} || Allocator.Error;

/// A registration from a syntax string, `inherits` and an initial value as written
/// (§3.1 / §4.2): its strings are allocated with `arena`.
pub fn register(arena: Allocator, syntax_text: []const u8, inherits: bool, initial_text: ?[]const u8) RegisterError!Registration {
    const syntax = (try parseSyntax(arena, syntax_text)) orelse return error.InvalidSyntax;
    if (syntax.universal) {
        const initial = initial_text orelse return .{ .syntax = syntax, .inherits = inherits, .initial = null };
        // A var() is not computationally independent.
        if (std.ascii.indexOfIgnoreCase(initial, "var(") != null) return error.InvalidInitial;
        return .{ .syntax = syntax, .inherits = inherits, .initial = try arena.dupe(u8, std.mem.trim(u8, initial, whitespace)) };
    }
    const text = initial_text orelse return error.MissingInitial;
    var ctx: Context = .{ .arena = arena, .gpa = arena, .independent = true };
    const initial = (try compute(&ctx, syntax, text)) orelse return error.InvalidInitial;
    return .{ .syntax = syntax, .inherits = inherits, .initial = initial };
}

/// What computing a value needs of its element.
pub const Context = struct {
    /// For the computed text.
    arena: Allocator,
    /// For parsing.
    gpa: Allocator,
    /// Keeps a color in its own space (`lab()`, `oklch()`, `color()`, …: CSS Color 4
    /// §15, Chromium measured: a registered <color> of `oklab(70% -0.12 0.04 / 0.1)`
    /// computes to `oklab(0.7 -0.12 0.04 / 0.1)`); without one such a color computes
    /// to its sRGB value.
    env: ?*zss.Environment = null,
    viewport_width_px: f32 = 0,
    viewport_height_px: f32 = 0,
    /// The element's computed font size and the root element's, asked for only
    /// when a font-relative length needs them; null when the element's font size
    /// depends on the value being computed (a cycle: the value is invalid).
    fonts: ?FontSource = null,
    /// Computing an initial value: any length that needs an element (font- or
    /// viewport-relative) makes the value invalid.
    independent: bool = false,

    pub const FontSource = struct {
        ptr: *anyopaque,
        get: *const fn (ptr: *anyopaque) Allocator.Error!?[2]f32,
    };

    fn fontSizes(ctx: *Context) Allocator.Error!?[2]f32 {
        if (ctx.independent) return null;
        const source = ctx.fonts orelse return .{ 16, 16 };
        return source.get(source.ptr);
    }
};

/// The computed value (as text) of `text` — already var()-substituted, not a
/// CSS-wide keyword — against a typed `syntax`, or null when it does not match
/// (invalid at computed-value time, §2.4).
pub fn compute(ctx: *Context, syntax: Syntax, text: []const u8) Allocator.Error!?[]const u8 {
    std.debug.assert(!syntax.universal);
    const source = SourceCode.init(text) catch return null;
    var parser = zss.syntax.Parser.init(source, ctx.gpa);
    defer parser.deinit();
    var ast, const root = parser.parseListOfComponentValues(ctx.gpa) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer ast.deinit(ctx.gpa);
    var items: std.ArrayListUnmanaged(Ast.Index) = .empty;
    defer items.deinit(ctx.gpa);
    var commas: usize = 0;
    var seq = root.children(ast);
    while (seq.nextSkipSpaces(ast)) |item| {
        if (item.tag(ast) == .token_comma) commas += 1;
        try items.append(ctx.gpa, item);
    }
    if (items.items.len == 0) return null;
    const v: Values = .{ .ctx = ctx, .ast = ast, .source = source };
    for (syntax.components) |component| {
        switch (component.multiplier) {
            .none => {
                if (items.items.len != 1) continue;
                if (try v.single(component, items.items[0])) |out| return out;
            },
            .space => {
                if (commas != 0) continue;
                if (try v.list(component, items.items, " ")) |out| return out;
            },
            .comma => {
                // Exactly one value between commas.
                if (items.items.len != 2 * commas + 1) continue;
                var ok = true;
                for (items.items, 0..) |item, i| {
                    if ((item.tag(ast) == .token_comma) != (i % 2 == 1)) ok = false;
                }
                if (!ok) continue;
                var values: std.ArrayListUnmanaged(Ast.Index) = .empty;
                defer values.deinit(ctx.gpa);
                for (items.items, 0..) |item, i| if (i % 2 == 0) try values.append(ctx.gpa, item);
                if (try v.list(component, values.items, ", ")) |out| return out;
            },
        }
    }
    return null;
}

const Values = struct {
    ctx: *Context,
    ast: Ast,
    source: SourceCode,

    fn list(v: Values, component: Component, items: []const Ast.Index, separator: []const u8) Allocator.Error!?[]const u8 {
        var out: std.ArrayListUnmanaged(u8) = .empty;
        for (items, 0..) |item, i| {
            const one = (try v.single(component, item)) orelse return null;
            if (i != 0) try out.appendSlice(v.ctx.arena, separator);
            try out.appendSlice(v.ctx.arena, one);
        }
        return out.items;
    }

    /// The computed text of the one component value `item` as `component`.
    fn single(v: Values, component: Component, item: Ast.Index) Allocator.Error!?[]const u8 {
        const ast = v.ast;
        const tag = item.tag(ast);
        const arena = v.ctx.arena;
        switch (component.kind) {
            .length => {
                const px = (try v.length(item)) orelse return null;
                return try std.fmt.allocPrint(arena, "{f}px", .{num(px)});
            },
            .length_percentage => {
                if (tag == .token_percentage) {
                    const p = item.extra(ast).number orelse return null;
                    return try std.fmt.allocPrint(arena, "{f}%", .{num(p)});
                }
                if (calc.isMathFunction(v.source, ast, item)) return v.mathLengthPercentage(item);
                const px = (try v.length(item)) orelse return null;
                return try std.fmt.allocPrint(arena, "{f}px", .{num(px)});
            },
            .number => {
                const n = (try v.number(item)) orelse return null;
                return try std.fmt.allocPrint(arena, "{f}", .{num(n)});
            },
            .integer => {
                if (tag == .token_integer) {
                    const n = item.extra(ast).integer orelse return null;
                    return try std.fmt.allocPrint(arena, "{d}", .{n});
                }
                // A math function resolving to a number is rounded to the nearest
                // integer (CSS Values 4 §10.9), halves towards +∞.
                if (!calc.isMathFunction(v.source, ast, item)) return null;
                const n = (try v.number(item)) orelse return null;
                return try std.fmt.allocPrint(arena, "{f}", .{num(@floor(n + 0.5))});
            },
            .percentage => {
                if (tag == .token_percentage) {
                    const p = item.extra(ast).number orelse return null;
                    return try std.fmt.allocPrint(arena, "{f}%", .{num(p)});
                }
                if (!calc.isMathFunction(v.source, ast, item)) return null;
                var table: calc.Table = .{};
                defer table.deinit(v.ctx.gpa);
                const value = (try calc.parseLength(ast, v.source, &table, v.ctx.gpa, item, .{ .percentages = true, .viewport_width_px = 0, .viewport_height_px = 0 })) orelse return null;
                const lin = switch (value) {
                    .linear => |l| l,
                    .node => return null,
                };
                if (lin.px != 0 or lin.em != 0 or lin.rem != 0) return null;
                return try std.fmt.allocPrint(arena, "{f}%", .{num(lin.percentage)});
            },
            .color => {
                var pctx = zss.values.parse.Context.init(ast, v.source);
                pctx.env = v.ctx.env;
                pctx.initSequence(.{ .start = item, .end = item.nextSibling(ast) });
                const color = zss.values.parse.color(&pctx) orelse return null;
                if (!pctx.empty()) return null;
                return try serializeColor(arena, color);
            },
            .angle => {
                const deg: f32 = switch (tag) {
                    .token_dimension => blk: {
                        const n = item.extra(ast).number orelse return null;
                        var children = item.children(ast);
                        const unit = children.nextSkipSpaces(ast) orelse return null;
                        break :blk n * (calc.angleFactor(v.source, ast, unit) orelse return null);
                    },
                    .function => blk: {
                        var table: calc.Table = .{};
                        defer table.deinit(v.ctx.gpa);
                        break :blk (try calc.parseAngle(ast, v.source, &table, v.ctx.gpa, item)) orelse return null;
                    },
                    else => return null,
                };
                return try std.fmt.allocPrint(arena, "{f}deg", .{num(deg)});
            },
            .time => {
                if (tag != .token_dimension) return null;
                const n = item.extra(ast).number orelse return null;
                var children = item.children(ast);
                const unit = children.nextSkipSpaces(ast) orelse return null;
                const factor = v.source.mapIdentifierValue(unit.location(ast), f32, &.{ .{ "s", 1 }, .{ "ms", 0.001 } }) orelse return null;
                return try std.fmt.allocPrint(arena, "{f}s", .{num(n * factor)});
            },
            .resolution => {
                if (tag != .token_dimension) return null;
                const n = item.extra(ast).number orelse return null;
                var children = item.children(ast);
                const unit = children.nextSkipSpaces(ast) orelse return null;
                // CSS Values 4 §7.4: 1dppx = 1x = 96dpi, 1in = 2.54cm.
                const factor = v.source.mapIdentifierValue(unit.location(ast), f32, &.{
                    .{ "dppx", 1 }, .{ "x", 1 }, .{ "dpi", 1.0 / 96.0 }, .{ "dpcm", 2.54 / 96.0 },
                }) orelse return null;
                if (n < 0) return null;
                return try std.fmt.allocPrint(arena, "{f}dppx", .{num(n * factor)});
            },
            .string => {
                if (tag != .token_string) return null;
                const text = try v.source.copyString(item.location(ast), .{ .allocator = v.ctx.gpa });
                defer v.ctx.gpa.free(text);
                return try serializeString(arena, text);
            },
            .custom_ident, .ident => {
                if (tag != .token_ident) return null;
                const text = try v.source.copyIdentifier(item.location(ast), .{ .allocator = arena });
                if (component.kind == .ident) {
                    return if (std.mem.eql(u8, text, component.ident)) text else null;
                }
                return if (isReservedIdent(text)) null else text;
            },
        }
    }

    /// A <length> in px: a dimension, a unitless zero or a math function.
    fn length(v: Values, item: Ast.Index) Allocator.Error!?f32 {
        const ast = v.ast;
        const ctx = v.ctx;
        switch (item.tag(ast)) {
            .token_dimension => {
                const n = item.extra(ast).number orelse return null;
                var children = item.children(ast);
                const unit_index = children.nextSkipSpaces(ast) orelse return null;
                const unit = unit_index.extra(ast).unit orelse return null;
                switch (unit) {
                    .em, .rem => {
                        const fonts = (try ctx.fontSizes()) orelse return null;
                        return calc.clampPx(n * if (unit == .em) fonts[0] else fonts[1]);
                    },
                    // Container units (`cqw` …), when zss parses them, are not
                    // computationally independent either (WPT
                    // container-units-computational-independence passes now only
                    // because the units are unknown).
                    .vw, .vh, .vi, .vb, .vmin, .vmax, .svw, .svh, .svi, .svb, .svmin, .svmax, .lvw, .lvh, .lvi, .lvb, .lvmin, .lvmax, .dvw, .dvh, .dvi, .dvb, .dvmin, .dvmax => if (ctx.independent) return null,
                    // `ex`, `ch`, `cap`, `ic`, `lh` and the root variants need the
                    // element's font metrics: not computationally independent, and
                    // not computed in a registered value yet (KNOWN).
                    else => if (calc.Metric.ofUnit(unit) != null) return null,
                }
                return calc.clampPx(calc.absoluteLengthPx(unit, n, ctx.viewport_width_px, ctx.viewport_height_px) orelse return null);
            },
            .token_integer => return if ((item.extra(ast).integer orelse return null) == 0) 0 else null,
            .token_number => return if ((item.extra(ast).number orelse return null) == 0) 0 else null,
            .function => {
                if (!calc.isMathFunction(v.source, ast, item)) return null;
                var table: calc.Table = .{};
                defer table.deinit(ctx.gpa);
                // An initial value may not be viewport-relative: NaN marks it.
                const vw: f32 = if (ctx.independent) std.math.nan(f32) else ctx.viewport_width_px;
                const vh: f32 = if (ctx.independent) std.math.nan(f32) else ctx.viewport_height_px;
                const value = (try calc.parseLength(ast, v.source, &table, ctx.gpa, item, .{ .percentages = false, .viewport_width_px = vw, .viewport_height_px = vh })) orelse return null;
                const px = switch (value) {
                    .linear => |lin| blk: {
                        if (lin.hasMetrics()) return null;
                        if (lin.em == 0 and lin.rem == 0) break :blk lin.px;
                        const fonts = (try ctx.fontSizes()) orelse return null;
                        break :blk lin.lengthPx(.{ .font_size = fonts[0], .root_font_size = fonts[1] });
                    },
                    .node => |id| blk: {
                        if (table.hasMetrics(id)) return null;
                        const fonts = (try ctx.fontSizes()) orelse return null;
                        break :blk table.eval(id, .{ .font_size = fonts[0], .root_font_size = fonts[1] }, null) orelse return null;
                    },
                };
                if (std.math.isNan(px)) return null;
                return calc.clampPx(px);
            },
            else => return null,
        }
    }

    /// A math function as a <length-percentage>: `P%`, `Lpx` or `calc(P% ± Lpx)`.
    fn mathLengthPercentage(v: Values, item: Ast.Index) Allocator.Error!?[]const u8 {
        const ctx = v.ctx;
        var table: calc.Table = .{};
        defer table.deinit(ctx.gpa);
        const vw: f32 = if (ctx.independent) std.math.nan(f32) else ctx.viewport_width_px;
        const vh: f32 = if (ctx.independent) std.math.nan(f32) else ctx.viewport_height_px;
        const value = (try calc.parseLength(v.ast, v.source, &table, ctx.gpa, item, .{ .percentages = true, .viewport_width_px = vw, .viewport_height_px = vh })) orelse return null;
        var lin: calc.Linear = switch (value) {
            .linear => |l| if (l.hasMetrics()) return null else l,
            .node => |id| blk: {
                if (table.hasPercentage(id)) return null; // not done: min() / max() / clamp() with a percentage
                if (table.hasMetrics(id)) return null;
                const fonts = (try ctx.fontSizes()) orelse return null;
                break :blk .{ .px = table.eval(id, .{ .font_size = fonts[0], .root_font_size = fonts[1] }, null) orelse return null };
            },
        };
        if (lin.em != 0 or lin.rem != 0) {
            const fonts = (try ctx.fontSizes()) orelse return null;
            lin = .{ .px = lin.lengthPx(.{ .font_size = fonts[0], .root_font_size = fonts[1] }), .percentage = lin.percentage };
        }
        if (std.math.isNan(lin.px)) return null;
        const px = calc.clampPx(lin.px);
        if (lin.percentage == 0) return try std.fmt.allocPrint(ctx.arena, "{f}px", .{num(px)});
        if (px == 0) return try std.fmt.allocPrint(ctx.arena, "{f}%", .{num(lin.percentage)});
        // Chromium: the percentage first, then the length with its sign as the operator.
        return try std.fmt.allocPrint(ctx.arena, "calc({f}% {s} {f}px)", .{ num(lin.percentage), if (px < 0) "-" else "+", num(@abs(px)) });
    }

    fn number(v: Values, item: Ast.Index) Allocator.Error!?f32 {
        const ast = v.ast;
        switch (item.tag(ast)) {
            .token_integer => return @floatFromInt(item.extra(ast).integer orelse return null),
            .token_number => return item.extra(ast).number,
            .function => {
                if (!calc.isMathFunction(v.source, ast, item)) return null;
                var table: calc.Table = .{};
                defer table.deinit(v.ctx.gpa);
                const value = (try calc.parseNumberOrLength(ast, v.source, &table, v.ctx.gpa, item, .{ .percentages = false, .viewport_width_px = 0, .viewport_height_px = 0 })) orelse return null;
                return switch (value) {
                    .number => |n| n,
                    .length => null,
                };
            },
            else => return null,
        }
    }
};

/// A number as Chromium serializes a computed value: at most six significant
/// digits, no trailing zeros, no exponent for ordinary sizes.
pub fn num(v: f32) NumberFormatter {
    return .{ .v = v };
}

pub const NumberFormatter = struct {
    v: f32,

    pub fn format(f: NumberFormatter, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        var x: f64 = f.v;
        if (x == 0 or std.math.isNan(x)) return writer.writeAll("0");
        const magnitude = @floor(std.math.log10(@abs(x)));
        const scale = std.math.pow(f64, 10, 5 - magnitude);
        x = @round(x * scale) / scale;
        if (x == @trunc(x) and @abs(x) < 1e15) return writer.print("{d}", .{@as(i64, @intFromFloat(x))});
        // Print with enough decimals, then drop trailing zeros.
        const decimals: usize = @intFromFloat(@max(0, @min(20, 5 - magnitude)));
        var buf: [64]u8 = undefined;
        const text = std.fmt.bufPrint(&buf, "{d:.[1]}", .{ x, decimals }) catch return writer.print("{d}", .{x});
        var end = text.len;
        if (std.mem.indexOfScalar(u8, text, '.') != null) {
            while (end > 0 and text[end - 1] == '0') end -= 1;
            if (end > 0 and text[end - 1] == '.') end -= 1;
        }
        return writer.writeAll(text[0..end]);
    }
};

/// CSS Color 4 §15.2 as Chromium: `rgb(r, g, b)` when opaque, else `rgba(r, g, b, a)`
/// with the alpha byte's shortest two-decimal value that maps back to it, else three
/// decimals; `currentcolor` stays a keyword.
pub fn serializeColor(arena: Allocator, color: zss.values.types.Color) Allocator.Error![]const u8 {
    const rgba: u32 = switch (color) {
        .rgba => |c| c,
        .transparent => 0,
        .current_color => return "currentcolor",
        .float => |f| {
            var out: std.Io.Writer.Allocating = .init(arena);
            zss.values.color.writeCss(f.color, &out.writer) catch return error.OutOfMemory;
            return out.toOwnedSlice();
        },
        // NOT DONE: a registered <color> value keeps a color-mix() with currentcolor
        // as its sRGB mix against black.
        .mix => color.toRgba8(0xff),
    };
    const r: u8 = @truncate(rgba >> 24);
    const g: u8 = @truncate(rgba >> 16);
    const b: u8 = @truncate(rgba >> 8);
    const a: u8 = @truncate(rgba);
    if (a == 255) return std.fmt.allocPrint(arena, "rgb({d}, {d}, {d})", .{ r, g, b });
    const exact = @as(f64, @floatFromInt(a)) / 255.0;
    const two = @round(exact * 100.0) / 100.0;
    const alpha = if (@abs(two * 255.0 - @as(f64, @floatFromInt(a))) <= 0.5) two else @round(exact * 1000.0) / 1000.0;
    return std.fmt.allocPrint(arena, "rgba({d}, {d}, {d}, {f})", .{ r, g, b, num(@floatCast(alpha)) });
}

/// CSSOM §2.1 "serialize a string".
fn serializeString(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    try out.append(arena, '"');
    for (text) |ch| {
        switch (ch) {
            '"', '\\' => {
                try out.append(arena, '\\');
                try out.append(arena, ch);
            },
            0x01...0x1f, 0x7f => try out.print(arena, "\\{x} ", .{ch}),
            else => try out.append(arena, ch),
        }
    }
    try out.append(arena, '"');
    return out.items;
}

test "syntax strings" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expect((try parseSyntax(arena, "*")).?.universal);
    try std.testing.expect((try parseSyntax(arena, "  <length>  ")).?.components[0].kind == .length);
    try std.testing.expect((try parseSyntax(arena, "<length> +")) == null);
    try std.testing.expect((try parseSyntax(arena, "* | <length>")) == null);
    try std.testing.expect((try parseSyntax(arena, "<lenth>")) == null);
    try std.testing.expect((try parseSyntax(arena, "big | inherit")) == null);
    const list = (try parseSyntax(arena, "<length># | auto")).?;
    try std.testing.expect(list.components.len == 2 and list.components[0].multiplier == .comma and std.mem.eql(u8, list.components[1].ident, "auto"));
    try std.testing.expect((try parseSyntax(arena, "<length> |")) == null);
}

test "computed values" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const Case = struct { []const u8, []const u8, ?[]const u8 };
    const cases = [_]Case{
        .{ "<length>", "1in", "96px" },
        .{ "<length>", "0", "0px" },
        .{ "<length>", "2em", "32px" },
        .{ "<length>", "50%", null },
        .{ "<length-percentage>", "calc(1em - 10%)", "calc(-10% + 16px)" },
        .{ "<number>", "calc(1 + 2 * 3)", "7" },
        .{ "<integer>", "2.5", null },
        .{ "<integer>", "calc(2.6)", "3" },
        .{ "<angle>", "1rad", "57.2958deg" },
        .{ "<time>", "100ms", "0.1s" },
        .{ "<resolution>", "96dpi", "1dppx" },
        .{ "<color>#", "red, #00f8", "rgb(255, 0, 0), rgba(0, 0, 255, 0.533)" },
        .{ "<length>+", "1px 2pt", "1px 2.66667px" },
        .{ "<length> | auto", "auto", "auto" },
        .{ "<string>", "'a\"b'", "\"a\\\"b\"" },
    };
    for (cases) |c| {
        const syntax = (try parseSyntax(arena, c[0])).?;
        var ctx: Context = .{ .arena = arena, .gpa = std.testing.allocator };
        const got = try compute(&ctx, syntax, c[1]);
        if (c[2]) |want| {
            try std.testing.expectEqualStrings(want, got orelse "(null)");
        } else try std.testing.expect(got == null);
    }
    try std.testing.expectError(error.InvalidInitial, register(arena, "<length>", false, "3em"));
    try std.testing.expectError(error.MissingInitial, register(arena, "<length>", false, null));
    try std.testing.expect((try register(arena, "*", false, null)).initial == null);
}
