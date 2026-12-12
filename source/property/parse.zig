//! Parsers for every supported CSS property in zss.
//! Each one is named exactly the same as the actual CSS property.
//!
//! Be aware that these parsers WILL NOT parse the CSS-wide keywords.
//! There is also no parser for the 'all' property.
//! These cases are instead handled by `zss.values.parse.cssWideKeyword`.

const std = @import("std");
const Fba = std.heap.FixedBufferAllocator;

const zss = @import("../zss.zig");
const max_list_len = zss.Declarations.max_list_len;
const Ast = zss.syntax.Ast;
const ReturnType = zss.property.Property.ParseFnReturnType;

const values = zss.values;
const Environment = zss.Environment;
const types = values.types;
const groups = values.groups;
const Context = values.parse.Context;

fn ParseFnValueType(comptime function: anytype) type {
    const return_type = @typeInfo(@TypeOf(function)).@"fn".return_type.?;
    const no_error = switch (@typeInfo(return_type)) {
        .error_union => |eu| eu.payload,
        else => return_type,
    };
    const no_optional = switch (@typeInfo(no_error)) {
        .optional => |o| o.child,
        else => no_error,
    };
    return no_optional;
}

fn parseList(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, parse_fn: anytype) !?[]const ParseFnValueType(parse_fn) {
    ctx.initDeclList(declaration_index) orelse return null;

    const Value = ParseFnValueType(parse_fn);
    const list = try fba.allocator().alloc(Value, max_list_len);
    var list_len: usize = 0;

    while (ctx.nextListItem()) |_| {
        const value_or_error = parse_fn(ctx);
        const value_or_null = switch (@typeInfo(@TypeOf(value_or_error))) {
            .error_union => try value_or_error,
            .optional => value_or_error,
            else => comptime unreachable,
        };
        const value = value_or_null orelse break;

        ctx.endListItem() orelse break;
        if (list_len == max_list_len) break;
        list[list_len] = value;
        list_len += 1;
    } else {
        // `<x>#` is one or more items (CSS Values 4 §2.4): an empty value is invalid.
        if (list_len == 0) return null;
        return list[0..list_len];
    }

    return null;
}

pub fn all(ctx: *Context, declaration_index: Ast.Index) ?values.types.CssWideKeyword {
    ctx.initDecl(declaration_index);
    const cwk = values.parse.cssWideKeyword(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return cwk;
}

pub fn display(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.display) {
    ctx.initDecl(declaration_index);
    const value = values.parse.display(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .display = .{ .declared = value } } };
}

pub fn position(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.position) {
    ctx.initDecl(declaration_index);
    const value = values.parse.position(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .position = .{ .declared = value } } };
}

pub fn float(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.float) {
    ctx.initDecl(declaration_index);
    const value = values.parse.float(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .float = .{ .declared = value } } };
}

pub fn clear(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.clear) {
    ctx.initDecl(declaration_index);
    const value = values.parse.clear(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .clear = .{ .declared = value } } };
}

pub fn @"z-index"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"z-index") {
    ctx.initDecl(declaration_index);
    const value = values.parse.zIndex(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .z_index = .{ .z_index = .{ .declared = value } } };
}

/// CSS Overflow 3 §3.1: `overflow: <'overflow-x'>{1,2}` — `overflow-x`, then
/// `overflow-y` (the first again when there is one value).
pub fn overflow(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.overflow) {
    ctx.initDecl(declaration_index);
    const x = values.parse.overflow(ctx) orelse return null;
    const y = if (ctx.empty()) x else values.parse.overflow(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .overflow_x = .{ .declared = x }, .overflow_y = .{ .declared = y } } };
}
pub fn @"overflow-x"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"overflow-x") {
    ctx.initDecl(declaration_index);
    const value = values.parse.overflow(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .overflow_x = .{ .declared = value } } };
}
pub fn @"overflow-y"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"overflow-y") {
    ctx.initDecl(declaration_index);
    const value = values.parse.overflow(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .overflow_y = .{ .declared = value } } };
}

pub fn @"flex-direction"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"flex-direction") {
    ctx.initDecl(declaration_index);
    const value = values.parse.flexDirection(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .flex_direction = .{ .declared = value } } };
}

pub fn @"justify-content"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"justify-content") {
    ctx.initDecl(declaration_index);
    const value = values.parse.justifyContent(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .justify_content = .{ .declared = value } } };
}

pub fn @"align-items"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"align-items") {
    ctx.initDecl(declaration_index);
    const value = values.parse.alignItems(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .align_items = .{ .declared = value } } };
}

pub fn @"align-self"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"align-self") {
    ctx.initDecl(declaration_index);
    const value = values.parse.alignSelf(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .align_self = .{ .declared = value } } };
}

// CSS Box Alignment 3 §6.1: justify-items takes the values align-items does here,
// justify-self those of align-self and `left` / `right` (`legacy`, `self-start`,
// `self-end` and the overflow-position keywords are not parsed: such a declaration is
// invalid).
pub fn @"justify-items"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"justify-items") {
    ctx.initDecl(declaration_index);
    const value = values.parse.alignItems(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .justify_items = .{ .declared = value } } };
}

pub fn @"justify-self"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"justify-self") {
    ctx.initDecl(declaration_index);
    const value = values.parse.justifySelf(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .justify_self = .{ .declared = value } } };
}

// §6.3: place-items: <'align-items'> <'justify-items'>? (one value is both).
pub fn @"place-items"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"place-items") {
    ctx.initDecl(declaration_index);
    const a = values.parse.alignItems(ctx) orelse return null;
    const j = if (ctx.empty()) a else values.parse.alignItems(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .align_items = .{ .declared = a }, .justify_items = .{ .declared = j } } };
}

// §6.3: place-self: <'align-self'> <'justify-self'>?
pub fn @"place-self"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"place-self") {
    ctx.initDecl(declaration_index);
    const a = values.parse.alignSelf(ctx) orelse return null;
    const j = if (ctx.empty()) a else values.parse.justifySelf(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .align_self = .{ .declared = a }, .justify_self = .{ .declared = j } } };
}

pub fn @"align-content"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"align-content") {
    ctx.initDecl(declaration_index);
    const value = values.parse.alignContent(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .align_content = .{ .declared = value.value }, .align_content_overflow = .{ .declared = value.overflow } } };
}

// CSS Box Alignment 3 §5.4: place-content: <'align-content'> <'justify-content'>?
// (a single value is both; one that `justify-content` does not take is `start`).
// An overflow position is not built for `justify-content`: a single value with
// one is rejected (not done).
pub fn @"place-content"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"place-content") {
    ctx.initDecl(declaration_index);
    const a = values.parse.alignContent(ctx) orelse return null;
    const j: types.JustifyContent = if (ctx.empty()) blk: {
        if (a.overflow != .none) return null;
        break :blk if (a.value == .baseline) .start else a.value;
    } else values.parse.justifyContent(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .align_content = .{ .declared = a.value }, .align_content_overflow = .{ .declared = a.overflow }, .justify_content = .{ .declared = j } } };
}

// Compat §3.4.4: -webkit-box-orient
pub fn @"-webkit-box-orient"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-box-orient") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxOrient(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .box_orient = .{ .declared = value } } };
}

// Compat §3.4: the legacy box's other properties.
pub fn @"-webkit-box-direction"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-box-direction") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxDirection(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .box_direction = .{ .declared = value } } };
}

pub fn @"-webkit-box-pack"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-box-pack") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxPack(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .box_pack = .{ .declared = value } } };
}

pub fn @"-webkit-box-align"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-box-align") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxAlign(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .box_align = .{ .declared = value } } };
}

pub fn @"-webkit-box-flex"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-box-flex") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxFlex(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .box_flex = .{ .declared = value } } };
}

pub fn @"-webkit-box-ordinal-group"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-box-ordinal-group") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxOrdinalGroup(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .box_ordinal_group = .{ .declared = value } } };
}

// CSS Overflow 4 §5.1.1: -webkit-line-clamp: none | <integer [1,∞]>
pub fn @"-webkit-line-clamp"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-line-clamp") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lineClamp(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .line_clamp = .{ .declared = value } } };
}

// CSS Display 3 §3: order: <integer>
pub fn order(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.order) {
    ctx.initDecl(declaration_index);
    const value = values.parse.integer(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .order = .{ .declared = value } } };
}

pub fn gap(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.gap) {
    ctx.initDecl(declaration_index);
    const row_value = values.parse.gap(ctx) orelse return null;
    // CSS gap shorthand: <row-gap> <column-gap>?
    // If only one value, it applies to both.
    const col_value = values.parse.gap(ctx) orelse row_value;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .column_gap = .{ .declared = col_value }, .row_gap = .{ .declared = row_value } } };
}

pub fn @"flex-grow"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"flex-grow") {
    ctx.initDecl(declaration_index);
    const value = values.parse.flexFactor(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .flex_grow = .{ .declared = value } } };
}

pub fn @"flex-shrink"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"flex-shrink") {
    ctx.initDecl(declaration_index);
    const value = values.parse.flexFactor(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .flex_shrink = .{ .declared = value } } };
}

pub fn @"flex-basis"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"flex-basis") {
    ctx.initDecl(declaration_index);
    const value = values.parse.flexBasis(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .flex_basis = .{ .declared = value } } };
}

/// flex shorthand: flex: <grow> [<shrink>] [<basis>]
/// Common forms:
///   flex: 1      => flex-grow:1, flex-shrink:1, flex-basis:0%
///   flex: auto   => flex-grow:1, flex-shrink:1, flex-basis:auto
///   flex: none   => flex-grow:0, flex-shrink:0, flex-basis:auto
///   flex: 0 1 auto => explicit longhand values
pub fn flex(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.flex) {
    ctx.initDecl(declaration_index);
    // Try 'none' keyword: flex-grow:0, flex-shrink:0, flex-basis:auto
    if (values.parse.keyword(ctx, enum { none }, &.{.{ "none", .none }})) |_| {
        if (!ctx.empty()) return null;
        return .{ .box_style = .{
            .flex_grow = .{ .declared = 0.0 },
            .flex_shrink = .{ .declared = 0.0 },
            .flex_basis = .{ .declared = .auto },
        } };
    }
    // Try 'auto' keyword: flex-grow:1, flex-shrink:1, flex-basis:auto
    if (values.parse.keyword(ctx, enum { auto }, &.{.{ "auto", .auto }})) |_| {
        if (!ctx.empty()) return null;
        return .{ .box_style = .{
            .flex_grow = .{ .declared = 1.0 },
            .flex_shrink = .{ .declared = 1.0 },
            .flex_basis = .{ .declared = .auto },
        } };
    }
    // Try <number> [<number>] [<basis>]
    // When flex specifies a number, flex-basis defaults to 0% (not auto)
    const grow = values.parse.flexFactor(ctx) orelse return null;
    var shrink: f32 = 1.0;
    var basis: values.types.FlexBasis = .{ .percentage = .{ .number = 0 } };
    // Optional second number (flex-shrink)
    if (values.parse.flexFactor(ctx)) |s| {
        shrink = s;
    }
    // Optional flex-basis
    if (values.parse.flexBasis(ctx)) |b| {
        basis = b;
    }
    if (!ctx.empty()) return null;
    return .{ .box_style = .{
        .flex_grow = .{ .declared = grow },
        .flex_shrink = .{ .declared = shrink },
        .flex_basis = .{ .declared = basis },
    } };
}

pub fn @"flex-wrap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"flex-wrap") {
    ctx.initDecl(declaration_index);
    const value = values.parse.flexWrap(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .flex_wrap = .{ .declared = value } } };
}

/// flex-flow shorthand: <flex-direction> || <flex-wrap>
/// Values can appear in either order. Missing values get their initial values
/// (direction=row, wrap=nowrap).
pub fn @"flex-flow"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"flex-flow") {
    ctx.initDecl(declaration_index);
    var flex_dir: ?types.FlexDirection = null;
    var wrap: ?types.FlexWrap = null;

    // Parse up to 2 tokens in any order
    var i: u8 = 0;
    while (i < 2) : (i += 1) {
        if (flex_dir == null) {
            if (values.parse.flexDirection(ctx)) |d| {
                flex_dir = d;
                continue;
            }
        }
        if (wrap == null) {
            if (values.parse.flexWrap(ctx)) |w| {
                wrap = w;
                continue;
            }
        }
        break;
    }

    // At least one value must have been parsed
    if (flex_dir == null and wrap == null) return null;
    if (!ctx.empty()) return null;

    return .{ .box_style = .{
        .flex_direction = .{ .declared = flex_dir orelse .row },
        .flex_wrap = .{ .declared = wrap orelse .nowrap },
    } };
}

pub fn @"white-space"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"white-space") {
    ctx.initDecl(declaration_index);
    const value = values.parse.whiteSpace(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .white_space_collapse = .{ .declared = value.collapse }, .text_wrap_mode = .{ .declared = value.mode } } };
}

pub fn @"white-space-collapse"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"white-space-collapse") {
    ctx.initDecl(declaration_index);
    const value = values.parse.whiteSpaceCollapse(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .white_space_collapse = .{ .declared = value } } };
}

pub fn @"text-wrap-mode"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-wrap-mode") {
    ctx.initDecl(declaration_index);
    const value = values.parse.textWrapMode(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .text_wrap_mode = .{ .declared = value } } };
}

pub fn @"text-wrap-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-wrap-style") {
    ctx.initDecl(declaration_index);
    const value = values.parse.textWrapStyle(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .text_wrap_style = .{ .declared = value } } };
}

/// CSS Text 4 §6.3 `text-wrap: <'text-wrap-mode'> || <'text-wrap-style'>`.
pub fn @"text-wrap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-wrap") {
    ctx.initDecl(declaration_index);
    var mode: ?types.TextWrapMode = null;
    var style: ?types.TextWrapStyle = null;
    while (true) {
        if (mode == null) if (values.parse.textWrapMode(ctx)) |m| {
            mode = m;
            continue;
        };
        if (style == null) if (values.parse.textWrapStyle(ctx)) |st| {
            style = st;
            continue;
        };
        break;
    }
    if (mode == null and style == null) return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .text_wrap_mode = .{ .declared = mode orelse .wrap }, .text_wrap_style = .{ .declared = style orelse .auto } } };
}

pub fn @"overflow-wrap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"overflow-wrap") {
    ctx.initDecl(declaration_index);
    const value = values.parse.overflowWrap(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .overflow_wrap = .{ .declared = value } } };
}

pub fn @"list-style-type"(ctx: *Context, declaration_index: Ast.Index, env: *zss.Environment) !?ReturnType(.@"list-style-type") {
    ctx.initDecl(declaration_index);
    const value = (try listStyleType(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .list_style_type = .{ .declared = value } } };
}

/// CSS Lists 3 §3.4: `<counter-style> | <string> | none`. A <counter-style> is a
/// <counter-style-name> (a <custom-ident>; predefined names ASCII case-insensitive,
/// Counter Styles 3 §1); `symbols()` is not supported (rejected).
fn listStyleType(ctx: *Context, env: *zss.Environment) !?types.ListStyleType {
    if (values.parse.keyword(ctx, enum { none }, &.{.{ "none", .none }})) |_| return .none;
    if (values.parse.string(ctx)) |loc| {
        return .{ .string = try env.addTextFromStringToken(loc, ctx.source_code) };
    }
    if (try counterStyleName(ctx, env)) |name| return .{ .counter_style = name };
    return null;
}

/// <counter-style-name> (Counter Styles 3 §1): a <custom-ident> that is not `none`.
fn counterStyleName(ctx: *Context, env: *zss.Environment) !?types.CounterStyleName {
    const save = ctx.savePoint();
    const loc = values.parse.identifier(ctx) orelse return null;
    const name = try ctx.source_code.copyIdentifier(loc, .{ .allocator = env.allocator });
    defer env.allocator.free(name);
    if (std.ascii.eqlIgnoreCase(name, "none") or isCssWideKeyword(name)) {
        ctx.resetPoint(save);
        return null;
    }
    if (types.counter_styles.lookup(name)) |index| return index;
    return @as(u32, types.counter_styles.table.len) + try env.internIdent(name);
}

fn isCssWideKeyword(name: []const u8) bool {
    for ([_][]const u8{ "initial", "inherit", "unset", "revert", "revert-layer", "default" }) |k| {
        if (std.ascii.eqlIgnoreCase(name, k)) return true;
    }
    return false;
}

/// <counter-name> (CSS Lists 3 §4): a <custom-ident> other than `none`, case-sensitive.
fn counterName(ctx: *Context, env: *zss.Environment) !?types.CounterName {
    const save = ctx.savePoint();
    const loc = values.parse.identifier(ctx) orelse return null;
    const name = try ctx.source_code.copyIdentifier(loc, .{ .allocator = env.allocator });
    defer env.allocator.free(name);
    if (std.ascii.eqlIgnoreCase(name, "none") or isCssWideKeyword(name)) {
        ctx.resetPoint(save);
        return null;
    }
    return try env.internIdent(name);
}

/// CSS Lists 3 §4.1 / §4.2: `none | [ <counter-name> <integer>? ]+`, and for
/// `counter-reset` also `reversed( <counter-name> ) <integer>?`.
fn counterList(ctx: *Context, declaration_index: Ast.Index, env: *zss.Environment, allow_reversed: bool) !?types.Counters {
    ctx.initDecl(declaration_index);
    if (values.parse.keyword(ctx, enum { none }, &.{.{ "none", .none }})) |_| {
        if (!ctx.empty()) return null;
        return .none;
    }
    var entries: [64]types.CounterEntry = undefined;
    var len: usize = 0;
    while (!ctx.empty()) {
        if (len == entries.len) return null;
        var entry: types.CounterEntry = undefined;
        if (try counterName(ctx, env)) |name| {
            entry = .{ .name = name, .value = null };
        } else reversed: {
            if (!allow_reversed) return null;
            const item = ctx.next() orelse return null;
            if (item.tag != .function or !ctx.source_code.identifierEqlIgnoreCase(item.index.location(ctx.ast), "reversed")) {
                ctx.resetPoint(item.index);
                return null;
            }
            const state = ctx.enterSequence(item.index);
            const name = try counterName(ctx, env);
            const empty = ctx.empty();
            ctx.resetState(state);
            if (name == null or !empty) return null;
            entry = .{ .name = name.?, .value = null, .reversed = true };
            break :reversed;
        }
        entry.value = values.parse.integer(ctx);
        entries[len] = entry;
        len += 1;
    }
    if (len == 0) return null;
    return .{ .list = try env.internCounterList(.{ .entries = entries[0..len] }) };
}

// SVG 2 §13: the painting properties.

/// `<paint>` (SVG 2 §13.2).
fn svgPaint(ctx: *Context, declaration_index: Ast.Index, urls: zss.values.parse.Urls.Managed) !?types.SvgPaint {
    ctx.initDecl(declaration_index);
    const url_save_point = urls.save();
    const value: types.SvgPaint = blk: {
        if (values.parse.keyword(ctx, types.SvgPaint, &.{
            .{ "none", .none },
            .{ "context-fill", .context_fill },
            .{ "context-stroke", .context_stroke },
        })) |v| break :blk v;
        if (try values.parse.urlManaged(ctx, urls, .svg_paint)) |id| {
            const fallback: types.SvgPaint.Fallback = if (values.parse.keyword(ctx, bool, &.{.{ "none", true }}) != null)
                .none
            else if (values.parse.color(ctx)) |c| .{ .color = c } else .absent;
            break :blk .{ .url = .{ .url = id, .fallback = fallback } };
        }
        if (values.parse.color(ctx)) |c| break :blk .{ .color = c };
        return null;
    };
    if (!ctx.empty()) {
        urls.reset(url_save_point);
        return null;
    }
    return value;
}

/// `<length-percentage> | <number>` (a number is in user units: px).
fn strokeLength(ctx: *Context) ?types.StrokeLength {
    if (values.parse.lengthPercentage(ctx, types.StrokeLength)) |v| return v;
    if (values.parse.numberValue(ctx)) |n| return .{ .px = n };
    return null;
}

fn strokeLengthNegative(v: types.StrokeLength) bool {
    return switch (v) {
        .percentage => |p| p.number < 0,
        inline else => |n| n < 0,
    };
}

fn alphaValue(ctx: *Context, declaration_index: Ast.Index) ?f32 {
    ctx.initDecl(declaration_index);
    const value = values.parse.opacity(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return value;
}

/// `stop-color: <color>` (SVG 2 Pservers §6.4).
pub fn @"stop-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"stop-color") {
    ctx.initDecl(declaration_index);
    const value = values.parse.color(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .svg_stop = .{ .stop_color = .{ .declared = value } } };
}

/// `stop-opacity: <alpha-value>` (SVG 2 Pservers §6.4).
pub fn @"stop-opacity"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"stop-opacity") {
    const value = alphaValue(ctx, declaration_index) orelse return null;
    return .{ .svg_stop = .{ .stop_opacity = .{ .declared = value } } };
}

pub fn fill(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.fill) {
    _ = fba;
    const value = (try svgPaint(ctx, declaration_index, urls)) orelse return null;
    return .{ .svg_paint = .{ .fill = .{ .declared = value } } };
}

pub fn stroke(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.stroke) {
    _ = fba;
    const value = (try svgPaint(ctx, declaration_index, urls)) orelse return null;
    return .{ .svg_paint = .{ .stroke = .{ .declared = value } } };
}

pub fn @"fill-rule"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"fill-rule") {
    ctx.initDecl(declaration_index);
    const value = values.parse.keyword(ctx, types.FillRule, &.{ .{ "nonzero", .nonzero }, .{ "evenodd", .evenodd } }) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .svg_paint = .{ .fill_rule = .{ .declared = value } } };
}

pub fn @"fill-opacity"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"fill-opacity") {
    const value = alphaValue(ctx, declaration_index) orelse return null;
    return .{ .svg_paint = .{ .fill_opacity = .{ .declared = value } } };
}

pub fn @"stroke-opacity"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"stroke-opacity") {
    const value = alphaValue(ctx, declaration_index) orelse return null;
    return .{ .svg_paint = .{ .stroke_opacity = .{ .declared = value } } };
}

pub fn @"stroke-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"stroke-width") {
    ctx.initDecl(declaration_index);
    const value = strokeLength(ctx) orelse return null;
    if (!ctx.empty() or strokeLengthNegative(value)) return null;
    return .{ .svg_paint = .{ .stroke_width = .{ .declared = value } } };
}

pub fn @"stroke-dashoffset"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"stroke-dashoffset") {
    ctx.initDecl(declaration_index);
    const value = strokeLength(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .svg_paint = .{ .stroke_dashoffset = .{ .declared = value } } };
}

pub fn @"stroke-linecap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"stroke-linecap") {
    ctx.initDecl(declaration_index);
    const value = values.parse.keyword(ctx, types.StrokeLinecap, &.{ .{ "butt", .butt }, .{ "round", .round }, .{ "square", .square } }) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .svg_paint = .{ .stroke_linecap = .{ .declared = value } } };
}

/// (`miter-clip` and `arcs` are SVG 2 values Chromium does not parse.)
pub fn @"stroke-linejoin"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"stroke-linejoin") {
    ctx.initDecl(declaration_index);
    const value = values.parse.keyword(ctx, types.StrokeLinejoin, &.{ .{ "miter", .miter }, .{ "round", .round }, .{ "bevel", .bevel } }) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .svg_paint = .{ .stroke_linejoin = .{ .declared = value } } };
}

pub fn @"stroke-miterlimit"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"stroke-miterlimit") {
    ctx.initDecl(declaration_index);
    const value = values.parse.numberValue(ctx) orelse return null;
    if (!ctx.empty() or value < 0) return null;
    return .{ .svg_paint = .{ .stroke_miterlimit = .{ .declared = value } } };
}

/// `none | [[<length-percentage> | <number>]+]#` (SVG 2 §13.5.6): commas and
/// spaces both separate entries; a negative entry makes it invalid.
pub fn @"stroke-dasharray"(ctx: *Context, declaration_index: Ast.Index, env: *zss.Environment) !?ReturnType(.@"stroke-dasharray") {
    ctx.initDecl(declaration_index);
    if (values.parse.keyword(ctx, bool, &.{.{ "none", true }}) != null) {
        if (!ctx.empty()) return null;
        return .{ .svg_paint = .{ .stroke_dasharray = .{ .declared = .none } } };
    }
    ctx.initDeclList(declaration_index) orelse return null;
    var list: std.ArrayListUnmanaged(types.StrokeLength) = .empty;
    defer list.deinit(env.allocator);
    while (ctx.nextListItem()) |_| {
        var count: usize = 0;
        while (strokeLength(ctx)) |v| : (count += 1) {
            if (strokeLengthNegative(v)) return null;
            try list.append(env.allocator, v);
        }
        if (count == 0) return null;
        ctx.endListItem() orelse return null;
    }
    if (list.items.len == 0) return null;
    const interned = try env.internDashList(list.items);
    return .{ .svg_paint = .{ .stroke_dasharray = .{ .declared = .{ .list = .{ .list = interned } } } } };
}

pub fn @"counter-reset"(ctx: *Context, declaration_index: Ast.Index, env: *zss.Environment) !?ReturnType(.@"counter-reset") {
    const value = (try counterList(ctx, declaration_index, env, true)) orelse return null;
    return .{ .counters = .{ .counter_reset = .{ .declared = value } } };
}

pub fn @"counter-increment"(ctx: *Context, declaration_index: Ast.Index, env: *zss.Environment) !?ReturnType(.@"counter-increment") {
    const value = (try counterList(ctx, declaration_index, env, false)) orelse return null;
    return .{ .counters = .{ .counter_increment = .{ .declared = value } } };
}

pub fn @"counter-set"(ctx: *Context, declaration_index: Ast.Index, env: *zss.Environment) !?ReturnType(.@"counter-set") {
    const value = (try counterList(ctx, declaration_index, env, false)) orelse return null;
    return .{ .counters = .{ .counter_set = .{ .declared = value } } };
}

/// CSS Lists 3 §3.5.
pub fn @"list-style-position"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"list-style-position") {
    ctx.initDecl(declaration_index);
    const value = listStylePosition(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .list_style_position = .{ .declared = value } } };
}

fn listStylePosition(ctx: *Context) ?types.ListStylePosition {
    return values.parse.keyword(ctx, types.ListStylePosition, &.{
        .{ "inside", .inside },
        .{ "outside", .outside },
    });
}

/// CSS Lists 3 §3.3: `<image> | none`.
pub fn @"list-style-image"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.@"list-style-image") {
    _ = fba;
    ctx.initDecl(declaration_index);
    const save = urls.save();
    const value = (try values.parse.background.image(ctx, urls)) orelse return null;
    if (!ctx.empty()) {
        urls.reset(save);
        return null;
    }
    return .{ .font = .{ .list_style_image = .{ .declared = value } } };
}

pub fn @"word-wrap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"word-wrap") {
    ctx.initDecl(declaration_index);
    const value = values.parse.overflowWrap(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .overflow_wrap = .{ .declared = value } } };
}

/// CSS Lists 3 §3.6: `<'list-style-position'> || <'list-style-image'> ||
/// <'list-style-type'>`. `none` goes to whichever of image and type the value
/// does not otherwise set; a value with more `none`s than that is invalid.
pub fn @"list-style"(ctx: *Context, declaration_index: Ast.Index, env: *zss.Environment, urls: zss.values.parse.Urls.Managed) !?ReturnType(.@"list-style") {
    ctx.initDecl(declaration_index);
    const save = urls.save();
    errdefer urls.reset(save);
    var list_position: ?types.ListStylePosition = null;
    var image: ?types.BackgroundImage = null;
    var style_type: ?types.ListStyleType = null;
    var nones: u8 = 0;
    while (!ctx.empty()) {
        if (values.parse.keyword(ctx, enum { none }, &.{.{ "none", .none }})) |_| {
            nones += 1;
            continue;
        }
        if (list_position == null) if (listStylePosition(ctx)) |v| {
            list_position = v;
            continue;
        };
        if (image == null) if (try values.parse.background.image(ctx, urls)) |v| {
            image = v;
            continue;
        };
        if (style_type == null) if (try listStyleType(ctx, env)) |v| {
            style_type = v;
            continue;
        };
        urls.reset(save);
        return null;
    }
    const open = @as(u8, @intFromBool(image == null)) + @intFromBool(style_type == null);
    if (nones > open) {
        urls.reset(save);
        return null;
    }
    if (nones > 0) {
        if (image == null) image = .none;
        if (style_type == null) style_type = .none;
    }
    return .{ .font = .{
        .list_style_type = .{ .declared = style_type orelse .disc },
        .list_style_position = .{ .declared = list_position orelse .outside },
        .list_style_image = .{ .declared = image orelse .none },
    } };
}

pub fn opacity(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.opacity) {
    ctx.initDecl(declaration_index);
    const value = values.parse.opacity(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .opacity = .{ .opacity = .{ .declared = value } } };
}

pub fn @"box-sizing"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"box-sizing") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxSizing(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .content_width = .{ .box_sizing = .{ .declared = value } } };
}

pub fn width(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.width) {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .content_width = .{ .width = .{ .declared = value } } };
}

pub fn @"aspect-ratio"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"aspect-ratio") {
    ctx.initDecl(declaration_index);
    const value = values.parse.aspectRatio(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .content_width = .{ .aspect_ratio = .{ .declared = value } } };
}

pub fn @"scrollbar-gutter"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"scrollbar-gutter") {
    ctx.initDecl(declaration_index);
    const value = values.parse.scrollbarGutter(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .scrollbar_gutter = .{ .declared = value } } };
}
pub fn @"scrollbar-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"scrollbar-width") {
    ctx.initDecl(declaration_index);
    const value = values.parse.scrollbarWidth(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .scrollbar_width = .{ .declared = value } } };
}

/// `will-change` (CSS Will Change 1 §2): `auto | <animateable-feature>#`, with
/// <animateable-feature> = scroll-position | contents | <custom-ident>; the custom-ident
/// excludes will-change, none, all, auto, scroll-position and contents (and the CSS-wide
/// keywords and `default`), so those make a list invalid (`auto` is valid only alone).
/// A name is matched ASCII case-insensitively against the properties whose values make
/// a stacking context or a containing block (`willChangeEffects`); a shorthand stands
/// for its longhands; any other name is kept and does nothing.
pub fn @"will-change"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"will-change") {
    ctx.initDeclList(declaration_index) orelse return null;
    var text: std.ArrayListUnmanaged(u8) = .empty;
    defer text.deinit(env.allocator);
    var effects: values.types.WillChangeEffects = .{};
    var count: usize = 0;
    var auto = false;
    while (ctx.nextListItem()) |_| {
        const item = ctx.next() orelse return null;
        if (item.tag != .token_ident) return null;
        const location = item.index.location(ctx.ast);
        const name = try ctx.source_code.copyIdentifier(location, .{ .allocator = env.allocator });
        defer env.allocator.free(name);
        ctx.endListItem() orelse return null;
        if (std.ascii.eqlIgnoreCase(name, "auto")) {
            auto = true;
        } else {
            for ([_][]const u8{ "will-change", "none", "all", "initial", "inherit", "unset", "revert", "revert-layer", "default" }) |reserved| {
                if (std.ascii.eqlIgnoreCase(name, reserved)) return null;
            }
            effects = mergeWillChange(effects, willChangeEffects(name));
        }
        if (count > 0) try text.appendSlice(env.allocator, ", ");
        try text.appendSlice(env.allocator, name);
        count += 1;
    }
    if (count == 0) return null;
    if (auto) {
        if (count > 1) return null;
        return .{ .box_style = .{ .will_change = .{ .declared = .{} } } };
    }
    const list = try env.internWillChange(text.items);
    return .{ .box_style = .{ .will_change = .{ .declared = .{ .list = list, .effects = effects } } } };
}

fn mergeWillChange(a: values.types.WillChangeEffects, b: values.types.WillChangeEffects) values.types.WillChangeEffects {
    return @bitCast(@as(u8, @bitCast(a)) | @as(u8, @bitCast(b)));
}

/// What naming `name` in `will-change` makes the element (§2), measured name by name in
/// Chromium (stacking context, containing blocks) except where it departs from the
/// spec's "would": `z-index` stacks only where z-index applies; `mask`, `clip-path`,
/// `isolation`, `mix-blend-mode`, `view-transition-name` stack on a non-atomic inline
/// as their values do; `position` does not stack there (Chromium; a value of it
/// would blockify the box or leave it no stacking context); `offset` (the shorthand of
/// offset-path) acts as offset-path (Chromium 145 ignores it). `-webkit-backdrop-filter`
/// is no property (Chromium does not parse it): an unknown name.
fn willChangeEffects(name: []const u8) values.types.WillChangeEffects {
    const E = values.types.WillChangeEffects;
    const table = [_]struct { []const u8, E }{
        .{ "transform", .{ .stacks = true, .fixed_cb = true, .composited = true, .transform = true } },
        .{ "-webkit-transform", .{ .stacks = true, .fixed_cb = true, .composited = true, .transform = true } },
        .{ "translate", .{ .stacks = true, .fixed_cb = true, .composited = true, .transform = true } },
        .{ "rotate", .{ .stacks = true, .fixed_cb = true, .composited = true, .transform = true } },
        .{ "scale", .{ .stacks = true, .fixed_cb = true, .composited = true, .transform = true } },
        .{ "perspective", .{ .stacks = true, .fixed_cb = true } },
        .{ "transform-style", .{ .stacks = true, .fixed_cb = true } },
        .{ "offset-path", .{ .stacks = true, .fixed_cb = true } },
        .{ "offset", .{ .stacks = true, .fixed_cb = true } },
        .{ "contain", .{ .stacks = true, .fixed_cb = true } },
        .{ "opacity", .{ .stacks_inline = true, .composited = true } },
        .{ "filter", .{ .stacks_inline = true, .fixed_cb_not_root = true, .composited = true } },
        .{ "backdrop-filter", .{ .stacks_inline = true, .fixed_cb_not_root = true, .composited = true } },
        .{ "position", .{ .stacks = true, .absolute_cb = true } },
        .{ "z-index", .{ .stacks_z = true } },
        .{ "mask", .{ .stacks_inline = true } },
        .{ "mask-image", .{ .stacks_inline = true } },
        .{ "-webkit-mask", .{ .stacks_inline = true } },
        .{ "-webkit-mask-image", .{ .stacks_inline = true } },
        .{ "clip-path", .{ .stacks_inline = true } },
        .{ "-webkit-clip-path", .{ .stacks_inline = true } },
        .{ "isolation", .{ .stacks_inline = true } },
        .{ "mix-blend-mode", .{ .stacks_inline = true } },
        .{ "view-transition-name", .{ .stacks_inline = true } },
    };
    for (table) |entry| if (std.ascii.eqlIgnoreCase(name, entry[0])) return entry[1];
    return .{};
}

/// `mix-blend-mode: <blend-mode> | plus-lighter` (CSS Compositing 1 §3.4.1, 2 §3.4.1).
pub fn @"mix-blend-mode"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"mix-blend-mode") {
    ctx.initDecl(declaration_index);
    const value = values.parse.blendMode(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .mix_blend_mode = .{ .declared = value } } };
}

/// `text-overflow: clip | ellipsis` (CSS Overflow 3 §6.1).
pub fn @"text-overflow"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-overflow") {
    ctx.initDecl(declaration_index);
    const value = values.parse.textOverflow(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .text_overflow = .{ .declared = value } } };
}

pub fn isolation(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.isolation) {
    ctx.initDecl(declaration_index);
    const value = values.parse.isolation(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .isolation = .{ .declared = value } } };
}

pub fn @"content-visibility"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"content-visibility") {
    ctx.initDecl(declaration_index);
    const value = values.parse.contentVisibility(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .content_visibility = .{ .declared = value } } };
}

pub fn appearance(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.appearance) {
    ctx.initDecl(declaration_index);
    const value = values.parse.appearance(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .appearance = .{ .declared = value } } };
}

/// CSS UI 4 §7.2: a legacy name alias of `appearance`.
pub fn @"-webkit-appearance"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-appearance") {
    ctx.initDecl(declaration_index);
    const value = values.parse.appearance(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .appearance = .{ .declared = value } } };
}

pub fn contain(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.contain) {
    ctx.initDecl(declaration_index);
    const value = values.parse.contain(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .contain = .{ .declared = value } } };
}

pub fn @"contain-intrinsic-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"contain-intrinsic-width") {
    ctx.initDecl(declaration_index);
    const value = values.parse.containIntrinsicSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .contain_intrinsic_width = .{ .declared = value } } };
}

pub fn @"contain-intrinsic-height"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"contain-intrinsic-height") {
    ctx.initDecl(declaration_index);
    const value = values.parse.containIntrinsicSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .contain_intrinsic_height = .{ .declared = value } } };
}

/// The logical longhands, mapped to the physical ones for a horizontal writing mode
/// (the only one): inline size = width, block size = height.
pub fn @"contain-intrinsic-inline-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"contain-intrinsic-inline-size") {
    ctx.initDecl(declaration_index);
    const value = values.parse.containIntrinsicSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .contain_intrinsic_width = .{ .declared = value } } };
}

pub fn @"contain-intrinsic-block-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"contain-intrinsic-block-size") {
    ctx.initDecl(declaration_index);
    const value = values.parse.containIntrinsicSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .contain_intrinsic_height = .{ .declared = value } } };
}

/// `contain-intrinsic-size` (CSS Sizing 4 §5.2): `[ auto? [ none | <length [0,∞]> ] ]{1,2}`
/// — the width, then the height (the width again if omitted).
pub fn @"contain-intrinsic-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"contain-intrinsic-size") {
    ctx.initDecl(declaration_index);
    const w = values.parse.containIntrinsicSize(ctx) orelse return null;
    const h = if (ctx.empty()) w else values.parse.containIntrinsicSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{
        .contain_intrinsic_width = .{ .declared = w },
        .contain_intrinsic_height = .{ .declared = h },
    } };
}

pub fn @"container-type"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"container-type") {
    ctx.initDecl(declaration_index);
    const value = values.parse.containerType(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .container_type = .{ .declared = value } } };
}

/// <'container-name'> = none | <custom-ident>+ (CSS Conditional 5 §5.2), up to the end
/// of the value or, for the shorthand, a `/` (left unread). The custom identifiers
/// exclude the CSS-wide keywords, `default`, `none`, `and`, `or` and `not`.
fn containerNameList(ctx: *Context, env: *Environment) !?values.types.ContainerNames {
    var joined: std.ArrayListUnmanaged(u8) = .empty;
    defer joined.deinit(env.allocator);
    var count: usize = 0;
    var none = false;
    while (ctx.next()) |item| {
        if (item.tag != .token_ident) {
            ctx.resetPoint(item.index);
            break;
        }
        const location = item.index.location(ctx.ast);
        const Reserved = enum { none, reserved };
        if (ctx.source_code.mapIdentifierValue(location, Reserved, &.{
            .{ "none", .none },
            .{ "initial", .reserved },
            .{ "inherit", .reserved },
            .{ "unset", .reserved },
            .{ "revert", .reserved },
            .{ "revert-layer", .reserved },
            .{ "default", .reserved },
            .{ "and", .reserved },
            .{ "or", .reserved },
            .{ "not", .reserved },
        })) |reserved| switch (reserved) {
            .none => {
                if (count != 0 or none) return null;
                none = true;
                continue;
            },
            .reserved => return null,
        };
        if (none) return null;
        const name = try ctx.source_code.copyIdentifier(location, .{ .allocator = env.allocator });
        defer env.allocator.free(name);
        if (count != 0) try joined.append(env.allocator, 0);
        try joined.appendSlice(env.allocator, name);
        count += 1;
    }
    if (none) return .none;
    if (count == 0) return null;
    return try env.internContainerNames(joined.items);
}

pub fn @"container-name"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"container-name") {
    ctx.initDecl(declaration_index);
    const value = (try containerNameList(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .container_name = .{ .declared = value } } };
}

/// `container` (CSS Conditional 5 §5.3): <'container-name'> [ / <'container-type'> ]?;
/// an omitted type is the initial one.
pub fn container(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.container) {
    ctx.initDecl(declaration_index);
    const names = (try containerNameList(ctx, env)) orelse return null;
    var container_type: values.types.ContainerType = .normal;
    if (ctx.next()) |sep| {
        const is_slash = sep.tag == .token_delim and ctx.source_code.text[@intFromEnum(sep.index.location(ctx.ast))] == '/';
        if (!is_slash) return null;
        container_type = values.parse.containerType(ctx) orelse return null;
    }
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .container_name = .{ .declared = names }, .container_type = .{ .declared = container_type } } };
}

pub fn @"min-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"min-width") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .content_width = .{ .min_width = .{ .declared = value } } };
}

pub fn @"max-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"max-width") {
    ctx.initDecl(declaration_index);
    const value = values.parse.maxBoxSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .content_width = .{ .max_width = .{ .declared = value } } };
}

// The flow-relative sizing properties (CSS Logical Properties 1 §3): the physical
// ones of a horizontal writing mode, the only one there is here.
pub fn @"inline-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"inline-size") {
    return width(ctx, declaration_index);
}

pub fn @"min-inline-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"min-inline-size") {
    return @"min-width"(ctx, declaration_index);
}

pub fn @"max-inline-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"max-inline-size") {
    return @"max-width"(ctx, declaration_index);
}

pub fn @"block-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"block-size") {
    return height(ctx, declaration_index);
}

pub fn @"min-block-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"min-block-size") {
    return @"min-height"(ctx, declaration_index);
}

pub fn @"max-block-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"max-block-size") {
    return @"max-height"(ctx, declaration_index);
}

pub fn height(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.height) {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .content_height = .{ .height = .{ .declared = value } } };
}

pub fn @"min-height"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"min-height") {
    ctx.initDecl(declaration_index);
    const value = values.parse.boxSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .content_height = .{ .min_height = .{ .declared = value } } };
}

pub fn @"max-height"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"max-height") {
    ctx.initDecl(declaration_index);
    const value = values.parse.maxBoxSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .content_height = .{ .max_height = .{ .declared = value } } };
}

pub fn @"padding-left"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-left") {
    ctx.initDecl(declaration_index);
    const value = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .padding_left = .{ .declared = value } } };
}

pub fn @"padding-right"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-right") {
    ctx.initDecl(declaration_index);
    const value = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .padding_right = .{ .declared = value } } };
}

pub fn @"padding-top"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-top") {
    ctx.initDecl(declaration_index);
    const value = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .padding_top = .{ .declared = value } } };
}

pub fn @"padding-bottom"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-bottom") {
    ctx.initDecl(declaration_index);
    const value = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .padding_bottom = .{ .declared = value } } };
}

// Logical-edge aliases. LTR-only: inline-start = left, inline-end = right,
// block-start = top, block-end = bottom. Without these, Tailwind ps-X / pe-X
// classes (used by react.dev's search input, modern utility-CSS sites) lose
// their padding entirely because zss skips unknown property names.
pub fn @"padding-inline-start"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-inline-start") {
    ctx.initDecl(declaration_index);
    const value = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .padding_left = .{ .declared = value } } };
}

pub fn @"padding-inline-end"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-inline-end") {
    ctx.initDecl(declaration_index);
    const value = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .padding_right = .{ .declared = value } } };
}

pub fn @"padding-block-start"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-block-start") {
    ctx.initDecl(declaration_index);
    const value = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .padding_top = .{ .declared = value } } };
}

pub fn @"padding-block-end"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-block-end") {
    ctx.initDecl(declaration_index);
    const value = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .padding_bottom = .{ .declared = value } } };
}

pub fn padding(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.padding) {
    ctx.initDecl(declaration_index);
    var sizes: [4]values.groups.SingleValue(types.LengthPercentage) = undefined;
    var num: u3 = 0;
    for (0..4) |i| {
        const size = values.parse.nonNegativeLengthPercentage(ctx, types.LengthPercentage) orelse break;
        sizes[i] = .{ .declared = size };
        num += 1;
    }
    if (!ctx.empty()) return null;
    switch (num) {
        0 => return null,
        1 => return .{
            .horizontal_edges = .{ .padding_left = sizes[0], .padding_right = sizes[0] },
            .vertical_edges = .{ .padding_top = sizes[0], .padding_bottom = sizes[0] },
        },
        2 => return .{
            .horizontal_edges = .{ .padding_left = sizes[1], .padding_right = sizes[1] },
            .vertical_edges = .{ .padding_top = sizes[0], .padding_bottom = sizes[0] },
        },
        3 => return .{
            .horizontal_edges = .{ .padding_left = sizes[1], .padding_right = sizes[1] },
            .vertical_edges = .{ .padding_top = sizes[0], .padding_bottom = sizes[2] },
        },
        4 => return .{
            .horizontal_edges = .{ .padding_left = sizes[3], .padding_right = sizes[1] },
            .vertical_edges = .{ .padding_top = sizes[0], .padding_bottom = sizes[2] },
        },
        else => unreachable,
    }
}

pub fn @"border-left-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-left-width") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderWidth(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .border_left = .{ .declared = value } } };
}

pub fn @"border-right-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-right-width") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderWidth(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .border_right = .{ .declared = value } } };
}

pub fn @"border-top-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-top-width") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderWidth(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .border_top = .{ .declared = value } } };
}

pub fn @"border-bottom-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-bottom-width") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderWidth(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .border_bottom = .{ .declared = value } } };
}

pub fn @"border-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-width") {
    ctx.initDecl(declaration_index);
    var widths: [4]types.BorderWidth = undefined;
    var num: u3 = 0;
    for (0..4) |i| {
        widths[i] = values.parse.borderWidth(ctx) orelse break;
        num += 1;
    }
    if (!ctx.empty()) return null;
    switch (num) {
        0 => return null,
        1 => return .{
            .horizontal_edges = .{ .border_left = .{ .declared = widths[0] }, .border_right = .{ .declared = widths[0] } },
            .vertical_edges = .{ .border_top = .{ .declared = widths[0] }, .border_bottom = .{ .declared = widths[0] } },
        },
        2 => return .{
            .horizontal_edges = .{ .border_left = .{ .declared = widths[1] }, .border_right = .{ .declared = widths[1] } },
            .vertical_edges = .{ .border_top = .{ .declared = widths[0] }, .border_bottom = .{ .declared = widths[0] } },
        },
        3 => return .{
            .horizontal_edges = .{ .border_left = .{ .declared = widths[1] }, .border_right = .{ .declared = widths[1] } },
            .vertical_edges = .{ .border_top = .{ .declared = widths[0] }, .border_bottom = .{ .declared = widths[2] } },
        },
        4 => return .{
            .horizontal_edges = .{ .border_left = .{ .declared = widths[3] }, .border_right = .{ .declared = widths[1] } },
            .vertical_edges = .{ .border_top = .{ .declared = widths[0] }, .border_bottom = .{ .declared = widths[2] } },
        },
        else => unreachable,
    }
}

pub fn @"margin-left"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-left") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .margin_left = .{ .declared = value } } };
}

pub fn @"margin-right"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-right") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .margin_right = .{ .declared = value } } };
}

pub fn @"margin-top"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-top") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .margin_top = .{ .declared = value } } };
}

pub fn @"margin-bottom"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-bottom") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .margin_bottom = .{ .declared = value } } };
}

// Logical-edge margin aliases — see padding-inline-start above for rationale.
pub fn @"margin-inline-start"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-inline-start") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .margin_left = .{ .declared = value } } };
}

pub fn @"margin-inline-end"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-inline-end") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .horizontal_edges = .{ .margin_right = .{ .declared = value } } };
}

pub fn @"margin-block-start"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-block-start") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .margin_top = .{ .declared = value } } };
}

pub fn @"margin-block-end"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-block-end") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .vertical_edges = .{ .margin_bottom = .{ .declared = value } } };
}

/// The one or two values of a logical axis shorthand (CSS Logical 1 §4.4:
/// start, then end; one value sets both).
fn axisPair(ctx: *Context, declaration_index: Ast.Index, comptime Value: type, comptime parseValue: anytype) ?[2]values.groups.SingleValue(Value) {
    ctx.initDecl(declaration_index);
    const start = parseValue(ctx, Value) orelse return null;
    const end = parseValue(ctx, Value) orelse start;
    if (!ctx.empty()) return null;
    return .{ .{ .declared = start }, .{ .declared = end } };
}

pub fn @"padding-inline"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-inline") {
    const pair = axisPair(ctx, declaration_index, types.LengthPercentage, values.parse.nonNegativeLengthPercentage) orelse return null;
    return .{ .horizontal_edges = .{ .padding_left = pair[0], .padding_right = pair[1] } };
}

pub fn @"padding-block"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"padding-block") {
    const pair = axisPair(ctx, declaration_index, types.LengthPercentage, values.parse.nonNegativeLengthPercentage) orelse return null;
    return .{ .vertical_edges = .{ .padding_top = pair[0], .padding_bottom = pair[1] } };
}

pub fn @"margin-inline"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-inline") {
    const pair = axisPair(ctx, declaration_index, types.LengthPercentageAuto, values.parse.lengthPercentageAuto) orelse return null;
    return .{ .horizontal_edges = .{ .margin_left = pair[0], .margin_right = pair[1] } };
}

pub fn @"margin-block"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"margin-block") {
    const pair = axisPair(ctx, declaration_index, types.LengthPercentageAuto, values.parse.lengthPercentageAuto) orelse return null;
    return .{ .vertical_edges = .{ .margin_top = pair[0], .margin_bottom = pair[1] } };
}

pub fn @"inset-inline"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"inset-inline") {
    const pair = axisPair(ctx, declaration_index, types.LengthPercentageAuto, values.parse.lengthPercentageAuto) orelse return null;
    return .{ .insets = .{ .left = pair[0], .right = pair[1] } };
}

pub fn @"inset-block"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"inset-block") {
    const pair = axisPair(ctx, declaration_index, types.LengthPercentageAuto, values.parse.lengthPercentageAuto) orelse return null;
    return .{ .insets = .{ .top = pair[0], .bottom = pair[1] } };
}

pub fn @"inset-inline-start"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"inset-inline-start") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .insets = .{ .left = .{ .declared = value } } };
}

pub fn @"inset-inline-end"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"inset-inline-end") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .insets = .{ .right = .{ .declared = value } } };
}

pub fn @"inset-block-start"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"inset-block-start") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .insets = .{ .top = .{ .declared = value } } };
}

pub fn @"inset-block-end"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"inset-block-end") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .insets = .{ .bottom = .{ .declared = value } } };
}

pub fn margin(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.margin) {
    ctx.initDecl(declaration_index);
    var sizes: [4]values.groups.SingleValue(types.LengthPercentageAuto) = undefined;
    var num: u3 = 0;
    for (0..4) |i| {
        const size = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse break;
        sizes[i] = .{ .declared = size };
        num += 1;
    }
    if (!ctx.empty()) return null;
    switch (num) {
        0 => return null,
        1 => return .{
            .horizontal_edges = .{ .margin_left = sizes[0], .margin_right = sizes[0] },
            .vertical_edges = .{ .margin_top = sizes[0], .margin_bottom = sizes[0] },
        },
        2 => return .{
            .horizontal_edges = .{ .margin_left = sizes[1], .margin_right = sizes[1] },
            .vertical_edges = .{ .margin_top = sizes[0], .margin_bottom = sizes[0] },
        },
        3 => return .{
            .horizontal_edges = .{ .margin_left = sizes[1], .margin_right = sizes[1] },
            .vertical_edges = .{ .margin_top = sizes[0], .margin_bottom = sizes[2] },
        },
        4 => return .{
            .horizontal_edges = .{ .margin_left = sizes[3], .margin_right = sizes[1] },
            .vertical_edges = .{ .margin_top = sizes[0], .margin_bottom = sizes[2] },
        },
        else => unreachable,
    }
}

pub fn left(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.left) {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .insets = .{ .left = .{ .declared = value } } };
}

pub fn right(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.right) {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .insets = .{ .right = .{ .declared = value } } };
}

pub fn top(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.top) {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .insets = .{ .top = .{ .declared = value } } };
}

/// CSS Logical 1 §4.3 `inset`: one to four values — top, right, bottom, left, the
/// missing ones taken as for `margin`.
pub fn inset(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.inset) {
    ctx.initDecl(declaration_index);
    var sizes: [4]values.groups.SingleValue(types.LengthPercentageAuto) = undefined;
    var num: u3 = 0;
    for (0..4) |i| {
        const size = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse break;
        sizes[i] = .{ .declared = size };
        num += 1;
    }
    if (!ctx.empty()) return null;
    const top_value = if (num >= 1) sizes[0] else return null;
    const right_value = if (num >= 2) sizes[1] else top_value;
    const bottom_value = if (num >= 3) sizes[2] else top_value;
    const left_value = if (num >= 4) sizes[3] else right_value;
    return .{ .insets = .{ .top = top_value, .right = right_value, .bottom = bottom_value, .left = left_value } };
}

pub fn bottom(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.bottom) {
    ctx.initDecl(declaration_index);
    const value = values.parse.lengthPercentageAuto(ctx, types.LengthPercentageAuto) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .insets = .{ .bottom = .{ .declared = value } } };
}

pub fn @"border-left-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-left-color") {
    ctx.initDecl(declaration_index);
    const value = values.parse.color(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .border_colors = .{ .left = .{ .declared = value } } };
}

pub fn @"border-right-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-right-color") {
    ctx.initDecl(declaration_index);
    const value = values.parse.color(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .border_colors = .{ .right = .{ .declared = value } } };
}

pub fn @"border-top-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-top-color") {
    ctx.initDecl(declaration_index);
    const value = values.parse.color(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .border_colors = .{ .top = .{ .declared = value } } };
}

pub fn @"border-bottom-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-bottom-color") {
    ctx.initDecl(declaration_index);
    const value = values.parse.color(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .border_colors = .{ .bottom = .{ .declared = value } } };
}

pub fn @"border-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-color") {
    ctx.initDecl(declaration_index);
    var colors: [4]values.groups.SingleValue(types.Color) = undefined;
    var num: u3 = 0;
    for (0..4) |i| {
        const col = values.parse.color(ctx) orelse break;
        colors[i] = .{ .declared = col };
        num += 1;
    }
    if (!ctx.empty()) return null;
    switch (num) {
        0 => return null,
        1 => return .{ .border_colors = .{ .left = colors[0], .right = colors[0], .top = colors[0], .bottom = colors[0] } },
        2 => return .{ .border_colors = .{ .left = colors[1], .right = colors[1], .top = colors[0], .bottom = colors[0] } },
        3 => return .{ .border_colors = .{ .left = colors[1], .right = colors[1], .top = colors[0], .bottom = colors[2] } },
        4 => return .{ .border_colors = .{ .left = colors[3], .right = colors[1], .top = colors[0], .bottom = colors[2] } },
        else => unreachable,
    }
}

pub fn @"border-left-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-left-style") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderStyle(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .border_styles = .{ .left = .{ .declared = value } } };
}

pub fn @"border-right-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-right-style") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderStyle(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .border_styles = .{ .right = .{ .declared = value } } };
}

pub fn @"border-top-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-top-style") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderStyle(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .border_styles = .{ .top = .{ .declared = value } } };
}

pub fn @"border-bottom-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-bottom-style") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderStyle(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .border_styles = .{ .bottom = .{ .declared = value } } };
}

pub fn @"border-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-style") {
    ctx.initDecl(declaration_index);
    var styles: [4]types.BorderStyle = undefined;
    var num: u3 = 0;
    for (0..4) |i| {
        styles[i] = values.parse.borderStyle(ctx) orelse break;
        num += 1;
    }
    if (!ctx.empty()) return null;
    switch (num) {
        0 => return null,
        1 => return .{
            .border_styles = .{ .left = .{ .declared = styles[0] }, .right = .{ .declared = styles[0] }, .top = .{ .declared = styles[0] }, .bottom = .{ .declared = styles[0] } },
        },
        2 => return .{
            .border_styles = .{ .left = .{ .declared = styles[1] }, .right = .{ .declared = styles[1] }, .top = .{ .declared = styles[0] }, .bottom = .{ .declared = styles[0] } },
        },
        3 => return .{
            .border_styles = .{ .left = .{ .declared = styles[1] }, .right = .{ .declared = styles[1] }, .top = .{ .declared = styles[0] }, .bottom = .{ .declared = styles[2] } },
        },
        4 => return .{
            .border_styles = .{ .left = .{ .declared = styles[3] }, .right = .{ .declared = styles[1] }, .top = .{ .declared = styles[0] }, .bottom = .{ .declared = styles[2] } },
        },
        else => unreachable,
    }
}


/// CSS Backgrounds 3 §5.1: `<length-percentage [0,∞]>{1,4} [ / <length-percentage [0,∞]>{1,4} ]?`
/// — the horizontal radii, then the vertical ones (the horizontal ones when there is no
/// `/`), each list completed as `margin` is (top-left, top-right, bottom-right,
/// bottom-left).
pub fn @"border-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-radius") {
    ctx.initDecl(declaration_index);
    const ns = struct {
        fn list(c: *Context) ?[4]types.LengthPercentage {
            var r: [4]types.LengthPercentage = undefined;
            var num: usize = 0;
            while (num < 4) : (num += 1) r[num] = values.parse.borderRadius(c) orelse break;
            switch (num) {
                0 => return null,
                1 => return .{ r[0], r[0], r[0], r[0] },
                2 => return .{ r[0], r[1], r[0], r[1] },
                3 => return .{ r[0], r[1], r[2], r[1] },
                else => return r,
            }
        }
    };
    const xs = ns.list(ctx) orelse return null;
    const ys = if (values.parse.slash(ctx)) ns.list(ctx) orelse return null else xs;
    if (!ctx.empty()) return null;
    return .{ .border_radii = .{
        .top_left = .{ .declared = .{ .x = xs[0], .y = ys[0] } },
        .top_right = .{ .declared = .{ .x = xs[1], .y = ys[1] } },
        .bottom_right = .{ .declared = .{ .x = xs[2], .y = ys[2] } },
        .bottom_left = .{ .declared = .{ .x = xs[3], .y = ys[3] } },
    } };
}
/// A corner's radius longhand (CSS Backgrounds 3 §5.1: `<length-percentage [0,∞]>{1,2}`):
/// the horizontal radius, then the vertical one (the horizontal one if absent).
fn cornerRadius(ctx: *Context, declaration_index: Ast.Index) ?types.BorderRadius {
    ctx.initDecl(declaration_index);
    const x = values.parse.borderRadius(ctx) orelse return null;
    if (ctx.empty()) return .{ .x = x, .y = x };
    const y = values.parse.borderRadius(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .x = x, .y = y };
}
pub fn @"border-top-left-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-top-left-radius") {
    return .{ .border_radii = .{ .top_left = .{ .declared = cornerRadius(ctx, declaration_index) orelse return null } } };
}
pub fn @"border-top-right-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-top-right-radius") {
    return .{ .border_radii = .{ .top_right = .{ .declared = cornerRadius(ctx, declaration_index) orelse return null } } };
}
pub fn @"border-bottom-right-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-bottom-right-radius") {
    return .{ .border_radii = .{ .bottom_right = .{ .declared = cornerRadius(ctx, declaration_index) orelse return null } } };
}
pub fn @"border-bottom-left-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-bottom-left-radius") {
    return .{ .border_radii = .{ .bottom_left = .{ .declared = cornerRadius(ctx, declaration_index) orelse return null } } };
}

pub fn color(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.color) {
    ctx.initDecl(declaration_index);
    const value = values.parse.color(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return switch (value) {
        // CSS Color 4 §4.5: `currentcolor` as the value of `color` is `inherit`.
        .current_color => .{ .color = .{ .color = .inherit } },
        else => .{ .color = .{ .color = .{ .declared = value } } },
    };
}

pub fn @"background-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"background-color") {
    ctx.initDecl(declaration_index);
    const value = values.parse.color(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .background_color = .{ .color = .{ .declared = value } } };
}

/// CSS Backgrounds 3 §3.10, the `background` shorthand:
///   background = [ <bg-layer> , ]* <final-bg-layer>
///   <bg-layer> = <bg-image> || <bg-position> [ / <bg-size> ]? || <repeat-style> || <attachment> || <box> || <box>
///   <final-bg-layer> = <'background-color'> || <bg-layer>
/// Every sub-property a layer leaves out takes its initial value. One <box> sets
/// background-origin and background-clip, two set origin then clip.
pub fn background(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.background) {
    ctx.initDeclList(declaration_index) orelse return null;
    const url_save_point = urls.save();
    fba.reset();
    const a = fba.allocator();
    const initial = groups.Background.initial_values;

    const images = try a.alloc(types.BackgroundImage, max_list_len);
    const repeats = try a.alloc(types.BackgroundRepeat, max_list_len);
    const attachments = try a.alloc(types.BackgroundAttachment, max_list_len);
    const positions = try a.alloc(types.BackgroundPosition, max_list_len);
    const origins = try a.alloc(types.BackgroundOrigin, max_list_len);
    const sizes = try a.alloc(types.BackgroundSize, max_list_len);
    const clips = try a.alloc(types.BackgroundClip, max_list_len);
    var n: usize = 0;
    var color_value: ?types.Color = null;

    const valid = layers: {
        while (ctx.nextListItem()) |_| {
            // A color belongs to the final layer only.
            if (n == max_list_len or color_value != null) break :layers false;
            var layer_image: ?types.BackgroundImage = null;
            var layer_position: ?types.BackgroundPosition = null;
            var layer_size: ?types.BackgroundSize = null;
            var layer_repeat: ?types.BackgroundRepeat = null;
            var layer_attachment: ?types.BackgroundAttachment = null;
            var layer_origin: ?types.BackgroundOrigin = null;
            var layer_clip: ?types.BackgroundClip = null;
            var boxes: u2 = 0;
            var components: usize = 0;
            while (true) : (components += 1) {
                if (layer_image == null) if (try values.parse.background.image(ctx, urls)) |v| {
                    layer_image = v;
                    continue;
                };
                if (layer_position == null) if (values.parse.background.position(ctx)) |v| {
                    layer_position = v;
                    if (ctx.next()) |item| {
                        if (item.tag == .token_delim and item.index.extra(ctx.ast).codepoint == '/') {
                            layer_size = values.parse.background.size(ctx) orelse break :layers false;
                        } else {
                            ctx.resetPoint(item.index);
                        }
                    }
                    continue;
                };
                if (layer_repeat == null) if (values.parse.background.repeat(ctx)) |v| {
                    layer_repeat = v;
                    continue;
                };
                if (layer_attachment == null) if (values.parse.background.attachment(ctx)) |v| {
                    layer_attachment = v;
                    continue;
                };
                if (boxes < 2) if (values.parse.background.clip(ctx)) |v| {
                    if (boxes == 0) layer_origin = switch (v) {
                        .border_box => .border_box,
                        .padding_box => .padding_box,
                        .content_box => .content_box,
                    };
                    layer_clip = v;
                    boxes += 1;
                    continue;
                };
                if (color_value == null) if (values.parse.color(ctx)) |v| {
                    color_value = v;
                    continue;
                };
                break;
            }
            if (components == 0) break :layers false;
            ctx.endListItem() orelse break :layers false;
            images[n] = layer_image orelse .none;
            repeats[n] = layer_repeat orelse initial.repeat;
            attachments[n] = layer_attachment orelse initial.attachment;
            positions[n] = layer_position orelse initial.position;
            origins[n] = layer_origin orelse initial.origin;
            sizes[n] = layer_size orelse initial.size;
            clips[n] = layer_clip orelse groups.BackgroundClip.initial_values.clip;
            n += 1;
        }
        break :layers n > 0;
    };
    if (!valid) {
        urls.reset(url_save_point);
        return null;
    }

    return .{
        .background_color = .{
            .color = if (color_value) |c| .{ .declared = c } else .initial,
        },
        .background = .{
            .image = .{ .declared = images[0..n] },
            .repeat = .{ .declared = repeats[0..n] },
            .attachment = .{ .declared = attachments[0..n] },
            .position = .{ .declared = positions[0..n] },
            .origin = .{ .declared = origins[0..n] },
            .size = .{ .declared = sizes[0..n] },
        },
        .background_clip = .{ .clip = .{ .declared = clips[0..n] } },
    };
}

/// `background-image: <bg-image>#`.
pub fn @"background-image"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.@"background-image") {
    ctx.initDeclList(declaration_index) orelse return null;
    const url_save_point = urls.save();

    const list = try fba.allocator().create([max_list_len]types.BackgroundImage);
    var list_len: usize = 0;

    while (ctx.nextListItem()) |_| {
        const value = (try values.parse.background.image(ctx, urls)) orelse break;
        ctx.endListItem() orelse break;
        if (list_len == max_list_len) break;
        list[list_len] = value;
        list_len += 1;
    } else {
        if (list_len > 0) return .{ .background = .{ .image = .{ .declared = list[0..list_len] } } };
    }

    urls.reset(url_save_point);
    return null;
}

pub fn @"background-repeat"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"background-repeat") {
    const list = (try parseList(ctx, declaration_index, fba, values.parse.background.repeat)) orelse return null;
    return .{ .background = .{ .repeat = .{ .declared = list } } };
}

pub fn @"background-attachment"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"background-attachment") {
    const list = (try parseList(ctx, declaration_index, fba, values.parse.background.attachment)) orelse return null;
    return .{ .background = .{ .attachment = .{ .declared = list } } };
}

pub fn @"background-position"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"background-position") {
    const list = (try parseList(ctx, declaration_index, fba, values.parse.background.position)) orelse return null;
    return .{ .background = .{ .position = .{ .declared = list } } };
}

pub fn @"background-clip"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"background-clip") {
    const list = (try parseList(ctx, declaration_index, fba, values.parse.background.clip)) orelse return null;
    return .{ .background_clip = .{ .clip = .{ .declared = list } } };
}

pub fn @"background-origin"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"background-origin") {
    const list = (try parseList(ctx, declaration_index, fba, values.parse.background.origin)) orelse return null;
    return .{ .background = .{ .origin = .{ .declared = list } } };
}

pub fn @"background-size"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"background-size") {
    const list = (try parseList(ctx, declaration_index, fba, values.parse.background.size)) orelse return null;
    return .{ .background = .{ .size = .{ .declared = list } } };
}


// --- CSS Masking 1 §7: the mask layer properties and their `-webkit-` names ---

const mask_parse = struct {
    const bg = values.parse.background;
    fn clip(ctx: *Context) ?types.MaskClip {
        return bg.maskClip(ctx, false);
    }
    fn clipLegacy(ctx: *Context) ?types.MaskClip {
        return bg.maskClip(ctx, true);
    }
    fn origin(ctx: *Context) ?types.MaskOrigin {
        return bg.maskOrigin(ctx, false);
    }
    fn originLegacy(ctx: *Context) ?types.MaskOrigin {
        return bg.maskOrigin(ctx, true);
    }
    fn composite(ctx: *Context) ?types.MaskComposite {
        return bg.maskComposite(ctx, false);
    }
    fn compositeLegacy(ctx: *Context) ?types.MaskComposite {
        return bg.maskComposite(ctx, true);
    }
    fn positionX(ctx: *Context) ?types.BackgroundPosition.SideOffset {
        return bg.positionAxis(ctx, .x);
    }
    fn positionY(ctx: *Context) ?types.BackgroundPosition.SideOffset {
        return bg.positionAxis(ctx, .y);
    }

    /// A list property of the mask group: `field` takes the list `parse_fn` reads.
    fn list(comptime property: zss.property.Property, comptime field: []const u8, ctx: *Context, declaration_index: Ast.Index, fba: *Fba, parse_fn: anytype) !?ReturnType(property) {
        const items = (try parseList(ctx, declaration_index, fba, parse_fn)) orelse return null;
        var result: ReturnType(property) = .{ .mask = .{} };
        @field(result.mask, field) = .{ .declared = items };
        return result;
    }

    /// `mask-position` / `-webkit-mask-position`: `<position>#`, split by axis.
    fn position(comptime property: zss.property.Property, ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(property) {
        const items = (try parseList(ctx, declaration_index, fba, bg.maskPosition)) orelse return null;
        const a = fba.allocator();
        const xs = try a.alloc(types.BackgroundPosition.SideOffset, items.len);
        const ys = try a.alloc(types.BackgroundPosition.SideOffset, items.len);
        for (items, xs, ys) |item, *x, *y| {
            x.* = item.x;
            y.* = item.y;
        }
        return .{ .mask = .{ .position_x = .{ .declared = xs }, .position_y = .{ .declared = ys } } };
    }

    /// `mask-image` / `-webkit-mask-image`: `<mask-reference>#`.
    fn image(comptime property: zss.property.Property, ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(property) {
        ctx.initDeclList(declaration_index) orelse return null;
        const url_save_point = urls.save();
        const items = try fba.allocator().create([max_list_len]types.BackgroundImage);
        var n: usize = 0;
        while (ctx.nextListItem()) |_| {
            const value = (try values.parse.background.image(ctx, urls)) orelse break;
            ctx.endListItem() orelse break;
            if (n == max_list_len) break;
            items[n] = value;
            n += 1;
        } else {
            if (n > 0) return .{ .mask = .{ .image = .{ .declared = items[0..n] } } };
        }
        urls.reset(url_save_point);
        return null;
    }

    /// The `mask` shorthand (CSS Masking 1 §7.10):
    ///   <mask-layer> = <mask-reference> || <position> [ / <bg-size> ]? || <repeat-style> ||
    ///                  <geometry-box> || [ <geometry-box> | no-clip ] ||
    ///                  <compositing-operator> || <masking-mode>
    /// One box sets `mask-origin` and `mask-clip`, two set them in that order; `no-clip`
    /// is a clip only. Every longhand is reset. `legacy` is `-webkit-mask` (Chromium:
    /// `border` / `padding` / `content` and `text` as boxes).
    fn shorthand(comptime property: zss.property.Property, comptime legacy: bool, ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(property) {
        ctx.initDeclList(declaration_index) orelse return null;
        const url_save_point = urls.save();
        fba.reset();
        const a = fba.allocator();
        const initial = groups.Mask.initial_values;
        const images = try a.alloc(types.BackgroundImage, max_list_len);
        const modes = try a.alloc(types.MaskMode, max_list_len);
        const repeats = try a.alloc(types.BackgroundRepeat, max_list_len);
        const xs = try a.alloc(types.BackgroundPosition.SideOffset, max_list_len);
        const ys = try a.alloc(types.BackgroundPosition.SideOffset, max_list_len);
        const clips = try a.alloc(types.MaskClip, max_list_len);
        const origins = try a.alloc(types.MaskOrigin, max_list_len);
        const sizes = try a.alloc(types.BackgroundSize, max_list_len);
        const composites = try a.alloc(types.MaskComposite, max_list_len);
        var n: usize = 0;
        const valid = layers: {
            while (ctx.nextListItem()) |_| {
                if (n == max_list_len) break :layers false;
                var layer_image: ?types.BackgroundImage = null;
                var layer_position: ?types.BackgroundPosition = null;
                var layer_size: ?types.BackgroundSize = null;
                var layer_repeat: ?types.BackgroundRepeat = null;
                var layer_composite: ?types.MaskComposite = null;
                var layer_mode: ?types.MaskMode = null;
                var boxes: [2]types.MaskClip = undefined;
                var box_count: usize = 0;
                var components: usize = 0;
                while (true) : (components += 1) {
                    if (layer_image == null) if (try values.parse.background.image(ctx, urls)) |v| {
                        layer_image = v;
                        continue;
                    };
                    if (layer_position == null) if (bg.maskPosition(ctx)) |v| {
                        layer_position = v;
                        if (ctx.next()) |item| {
                            if (item.tag == .token_delim and item.index.extra(ctx.ast).codepoint == '/') {
                                layer_size = bg.maskSize(ctx) orelse break :layers false;
                            } else {
                                ctx.resetPoint(item.index);
                            }
                        }
                        continue;
                    };
                    if (layer_repeat == null) if (values.parse.background.repeat(ctx)) |v| {
                        layer_repeat = v;
                        continue;
                    };
                    if (box_count < 2) if (if (legacy) bg.maskClip(ctx, true) orelse bg.maskClip(ctx, false) else bg.maskClip(ctx, false)) |v| {
                        boxes[box_count] = v;
                        box_count += 1;
                        continue;
                    };
                    if (layer_composite == null) if (bg.maskComposite(ctx, false)) |v| {
                        layer_composite = v;
                        continue;
                    };
                    if (layer_mode == null) if (bg.maskMode(ctx)) |v| {
                        layer_mode = v;
                        continue;
                    };
                    break;
                }
                if (components == 0) break :layers false;
                ctx.endListItem() orelse break :layers false;
                // `no-clip` / `text` are clips only; at most one of the boxes is one.
                const OriginClip = struct { origin: types.MaskOrigin, clip: types.MaskClip };
                const asOrigin = struct {
                    fn of(b: types.MaskClip) ?types.MaskOrigin {
                        return switch (b) {
                            .no_clip, .text => null,
                            inline else => |t| @field(types.MaskOrigin, @tagName(t)),
                        };
                    }
                };
                const oc: OriginClip = switch (box_count) {
                    0 => .{ .origin = initial.origin, .clip = initial.clip },
                    1 => if (asOrigin.of(boxes[0])) |o| .{ .origin = o, .clip = boxes[0] } else .{ .origin = initial.origin, .clip = boxes[0] },
                    else => blk: {
                        if (asOrigin.of(boxes[0])) |o| break :blk .{ .origin = o, .clip = boxes[1] };
                        const o = asOrigin.of(boxes[1]) orelse break :layers false;
                        break :blk .{ .origin = o, .clip = boxes[0] };
                    },
                };
                const pos = layer_position orelse types.BackgroundPosition{ .x = initial.position_x, .y = initial.position_y };
                images[n] = layer_image orelse .none;
                modes[n] = layer_mode orelse initial.mode;
                repeats[n] = layer_repeat orelse initial.repeat;
                xs[n] = pos.x;
                ys[n] = pos.y;
                clips[n] = oc.clip;
                origins[n] = oc.origin;
                sizes[n] = layer_size orelse initial.size;
                composites[n] = layer_composite orelse initial.composite;
                n += 1;
            }
            break :layers n > 0;
        };
        if (!valid) {
            urls.reset(url_save_point);
            return null;
        }
        return .{ .mask = .{
            .image = .{ .declared = images[0..n] },
            .mode = .{ .declared = modes[0..n] },
            .repeat = .{ .declared = repeats[0..n] },
            .position_x = .{ .declared = xs[0..n] },
            .position_y = .{ .declared = ys[0..n] },
            .clip = .{ .declared = clips[0..n] },
            .origin = .{ .declared = origins[0..n] },
            .size = .{ .declared = sizes[0..n] },
            .composite = .{ .declared = composites[0..n] },
        } };
    }
};

pub fn @"mask-image"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.@"mask-image") {
    return mask_parse.image(.@"mask-image", ctx, declaration_index, fba, urls);
}
pub fn @"-webkit-mask-image"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.@"-webkit-mask-image") {
    return mask_parse.image(.@"-webkit-mask-image", ctx, declaration_index, fba, urls);
}
pub fn @"mask-mode"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"mask-mode") {
    return mask_parse.list(.@"mask-mode", "mode", ctx, declaration_index, fba, values.parse.background.maskMode);
}
pub fn @"mask-repeat"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"mask-repeat") {
    return mask_parse.list(.@"mask-repeat", "repeat", ctx, declaration_index, fba, values.parse.background.repeat);
}
pub fn @"-webkit-mask-repeat"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"-webkit-mask-repeat") {
    return mask_parse.list(.@"-webkit-mask-repeat", "repeat", ctx, declaration_index, fba, values.parse.background.repeat);
}
pub fn @"mask-position"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"mask-position") {
    return mask_parse.position(.@"mask-position", ctx, declaration_index, fba);
}
pub fn @"-webkit-mask-position"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"-webkit-mask-position") {
    return mask_parse.position(.@"-webkit-mask-position", ctx, declaration_index, fba);
}
pub fn @"-webkit-mask-position-x"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"-webkit-mask-position-x") {
    return mask_parse.list(.@"-webkit-mask-position-x", "position_x", ctx, declaration_index, fba, mask_parse.positionX);
}
pub fn @"-webkit-mask-position-y"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"-webkit-mask-position-y") {
    return mask_parse.list(.@"-webkit-mask-position-y", "position_y", ctx, declaration_index, fba, mask_parse.positionY);
}
pub fn @"mask-clip"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"mask-clip") {
    return mask_parse.list(.@"mask-clip", "clip", ctx, declaration_index, fba, mask_parse.clip);
}
pub fn @"-webkit-mask-clip"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"-webkit-mask-clip") {
    return mask_parse.list(.@"-webkit-mask-clip", "clip", ctx, declaration_index, fba, mask_parse.clipLegacy);
}
pub fn @"mask-origin"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"mask-origin") {
    return mask_parse.list(.@"mask-origin", "origin", ctx, declaration_index, fba, mask_parse.origin);
}
pub fn @"-webkit-mask-origin"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"-webkit-mask-origin") {
    return mask_parse.list(.@"-webkit-mask-origin", "origin", ctx, declaration_index, fba, mask_parse.originLegacy);
}
pub fn @"mask-size"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"mask-size") {
    return mask_parse.list(.@"mask-size", "size", ctx, declaration_index, fba, values.parse.background.maskSize);
}
pub fn @"-webkit-mask-size"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"-webkit-mask-size") {
    return mask_parse.list(.@"-webkit-mask-size", "size", ctx, declaration_index, fba, values.parse.background.maskSize);
}
pub fn @"mask-composite"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"mask-composite") {
    return mask_parse.list(.@"mask-composite", "composite", ctx, declaration_index, fba, mask_parse.composite);
}
pub fn @"-webkit-mask-composite"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba) !?ReturnType(.@"-webkit-mask-composite") {
    return mask_parse.list(.@"-webkit-mask-composite", "composite", ctx, declaration_index, fba, mask_parse.compositeLegacy);
}
pub fn mask(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.mask) {
    return mask_parse.shorthand(.mask, false, ctx, declaration_index, fba, urls);
}
pub fn @"-webkit-mask"(ctx: *Context, declaration_index: Ast.Index, fba: *Fba, urls: zss.values.parse.Urls.Managed) !?ReturnType(.@"-webkit-mask") {
    return mask_parse.shorthand(.@"-webkit-mask", true, ctx, declaration_index, fba, urls);
}

/// The `font` shorthand (CSS Fonts 4 §2.9):
///   [ [ <'font-style'> || <font-variant-css2> || <font-weight-absolute> ||
///       <font-width-css3> ]? <'font-size'> [ / <'line-height'> ]? <'font-family'># ]
///   | <system-family-name>
/// Every longhand is reset: those not given take their initial values
/// (line-height `normal`). `normal` before the size stands for any of the
/// four optional parts not otherwise given, and each part appears at most
/// once. `bolder`/`lighter` are accepted as in Chrome and Firefox. `small-caps` sets
/// `font-variant-caps` (the other `font-variant` longhands reset); the font-width
/// keywords are parse-only: zss has no font-width (font-stretch) property. The angle of
/// `oblique <angle>` is parse-only too (zss slants by a fixed amount). The
/// system family names (caption, icon, ...) are not supported: the
/// declaration is invalid here.
pub fn font(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.font) {
    ctx.initDecl(declaration_index);

    var font_style: ?types.FontStyle = null;
    var font_weight: ?types.FontWeight = null;
    var variant_given = false;
    var width_given = false;
    var parts: u3 = 0;
    while (parts < 4) {
        const save = ctx.savePoint();
        if (values.parse.keyword(ctx, void, &.{.{ "normal", {} }})) |_| {
            parts += 1;
            continue;
        }
        if (font_style == null) {
            if (values.parse.fontStyle(ctx)) |style| {
                font_style = style;
                if (style == .oblique) _ = values.parse.angle(ctx);
                parts += 1;
                continue;
            }
        }
        if (!variant_given) {
            if (values.parse.keyword(ctx, void, &.{.{ "small-caps", {} }})) |_| {
                variant_given = true;
                parts += 1;
                continue;
            }
        }
        if (font_weight == null) {
            // The grammar has <font-weight-absolute>, but engines (Chrome,
            // Firefox) accept bolder/lighter here too; so does zss.
            if (values.parse.fontWeight(ctx)) |weight| {
                font_weight = weight;
                parts += 1;
                continue;
            }
        }
        if (!width_given) {
            if (values.parse.keyword(ctx, void, &.{
                .{ "ultra-condensed", {} }, .{ "extra-condensed", {} }, .{ "condensed", {} },
                .{ "semi-condensed", {} },  .{ "semi-expanded", {} },   .{ "expanded", {} },
                .{ "extra-expanded", {} },  .{ "ultra-expanded", {} },
            })) |_| {
                width_given = true;
                parts += 1;
                continue;
            }
        }
        ctx.resetPoint(save);
        break;
    }

    const size = values.parse.fontSize(ctx) orelse return null;

    var line_height: types.LineHeight = .normal;
    {
        const save = ctx.savePoint();
        if (ctx.next()) |item| {
            if (item.tag == .token_delim and item.index.extra(ctx.ast).codepoint == '/') {
                line_height = values.parse.lineHeight(ctx) orelse return null;
            } else {
                ctx.resetPoint(save);
            }
        }
    }

    const generic_monospace = values.parse.familyIsGenericMonospace(ctx);
    const family = (try values.parse.fontFamily(ctx, env)) orelse return null;

    return .{ .font = .{
        .font_family = .{ .declared = family.family },
        .font_family_list = .{ .declared = family.list },
        .font_chain = .{ .declared = family.chain },
        .generic_monospace = .{ .declared = generic_monospace },
        .font_size = .{ .declared = size },
        .font_size_info = .{ .declared = values.parse.fontSizeInfo(size) },
        .font_weight = .{ .declared = font_weight orelse .normal },
        .font_style = .{ .declared = font_style orelse .normal },
        .line_height = .{ .declared = line_height },
        // CSS Fonts 4 §2.8: the shorthand resets the other font properties.
        .font_feature_settings = .{ .declared = .normal },
        .font_optical_sizing = .{ .declared = .auto },
        .font_variation_settings = .{ .declared = .normal },
        .font_kerning = .{ .declared = .auto },
        .font_variant_ligatures = .{ .declared = .normal },
        .font_variant_position = .{ .declared = .normal },
        // <font-variant-css2> = normal | small-caps (§2.9): `font-variant-caps`.
        .font_variant_caps = .{ .declared = if (variant_given) .small_caps else .normal },
        .font_variant_numeric = .{ .declared = .normal },
        .font_variant_alternates = .{ .declared = .normal },
        .font_variant_east_asian = .{ .declared = .normal },
    } };
}

pub fn @"font-family"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-family") {
    ctx.initDecl(declaration_index);
    const generic_monospace = values.parse.familyIsGenericMonospace(ctx);
    const value = (try values.parse.fontFamily(ctx, env)) orelse return null;
    return .{ .font = .{
        .font_family = .{ .declared = value.family },
        .font_family_list = .{ .declared = value.list },
        .font_chain = .{ .declared = value.chain },
        .generic_monospace = .{ .declared = generic_monospace },
    } };
}

pub fn @"font-size"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"font-size") {
    ctx.initDecl(declaration_index);
    const value = values.parse.fontSize(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .font_size = .{ .declared = value }, .font_size_info = .{ .declared = values.parse.fontSizeInfo(value) } } };
}

pub fn @"font-weight"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"font-weight") {
    ctx.initDecl(declaration_index);
    const value = values.parse.fontWeight(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .font_weight = .{ .declared = value } } };
}

pub fn @"font-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"font-style") {
    ctx.initDecl(declaration_index);
    const value = values.parse.fontStyle(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .font_style = .{ .declared = value } } };
}

/// CSS Text Decoration 4 §2.4: `<'text-decoration-line'> || <'text-decoration-style'>
/// || <'text-decoration-color'> || <'text-decoration-thickness'>`; every longhand is
/// reset.
pub fn @"text-decoration"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-decoration") {
    ctx.initDecl(declaration_index);
    var line: ?types.TextDecorationLine = null;
    var style: ?types.TextDecorationStyle = null;
    var color_value: ?types.Color = null;
    var thickness: ?types.TextDecorationThickness = null;
    while (!ctx.empty()) {
        if (line == null) if (values.parse.textDecorationLine(ctx)) |v| {
            line = v;
            continue;
        };
        if (style == null) if (values.parse.textDecorationStyle(ctx)) |v| {
            style = v;
            continue;
        };
        if (thickness == null) if (values.parse.textDecorationThickness(ctx)) |v| {
            thickness = v;
            continue;
        };
        if (color_value == null) if (values.parse.color(ctx)) |v| {
            color_value = v;
            continue;
        };
        return null;
    }
    if (line == null and style == null and color_value == null and thickness == null) return null;
    return .{ .text_decoration = .{
        .line = .{ .declared = line orelse .none },
        .style = .{ .declared = style orelse .solid },
        .color = .{ .declared = color_value orelse .current_color },
        .thickness = .{ .declared = thickness orelse .auto },
    } };
}

/// CSS UI 4 §5.1: `<'outline-color'> || <'outline-style'> || <'outline-width'>`; every
/// longhand but `outline-offset` is reset.
pub fn outline(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.outline) {
    ctx.initDecl(declaration_index);
    var style: ?types.OutlineStyle = null;
    var line_width: ?types.BorderWidth = null;
    var color_value: ?types.Color = null;
    while (!ctx.empty()) {
        if (style == null) if (values.parse.outlineStyle(ctx)) |v| {
            style = v;
            continue;
        };
        if (line_width == null) if (values.parse.outlineWidth(ctx)) |v| {
            line_width = v;
            continue;
        };
        if (color_value == null) if (values.parse.color(ctx)) |v| {
            color_value = v;
            continue;
        };
        return null;
    }
    if (style == null and line_width == null and color_value == null) return null;
    return .{ .outline = .{
        .color = .{ .declared = color_value orelse .current_color },
        .style = .{ .declared = style orelse .none },
        .width = .{ .declared = line_width orelse .medium },
    } };
}

pub fn @"text-transform"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-transform") {
    ctx.initDecl(declaration_index);
    const value = values.parse.textTransform(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .text_transform = .{ .declared = value } } };
}

pub fn @"text-align"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-align") {
    ctx.initDecl(declaration_index);
    const value = values.parse.textAlign(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .text_align = .{ .declared = value } } };
}

pub fn @"text-indent"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-indent") {
    ctx.initDecl(declaration_index);
    const value = values.parse.textIndent(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .text_indent = .{ .declared = value } } };
}

pub fn @"table-layout"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"table-layout") {
    ctx.initDecl(declaration_index);
    const value = values.parse.tableLayout(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .table_layout = .{ .declared = value } } };
}

pub fn @"vertical-align"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"vertical-align") {
    ctx.initDecl(declaration_index);
    const value = values.parse.verticalAlign(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .vertical_align = .{ .declared = value } } };
}

pub fn visibility(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.visibility) {
    ctx.initDecl(declaration_index);
    const value = values.parse.visibility(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .visibility = .{ .declared = value } } };
}

pub fn @"user-select"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"user-select") {
    ctx.initDecl(declaration_index);
    const value = values.parse.userSelect(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .user_select = .{ .declared = value } } };
}

pub fn @"pointer-events"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"pointer-events") {
    ctx.initDecl(declaration_index);
    const value = values.parse.pointerEvents(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .pointer_events = .{ .declared = value } } };
}

pub fn @"-webkit-user-select"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-user-select") {
    ctx.initDecl(declaration_index);
    const value = values.parse.userSelect(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .user_select = .{ .declared = value } } };
}

pub fn cursor(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.cursor) {
    ctx.initDecl(declaration_index);
    const value = values.parse.cursor(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .cursor = .{ .declared = value } } };
}

/// Parse `border: <width> <style> <color>` shorthand.
/// Any of the three values may be omitted; order doesn't matter.
pub fn border(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.border) {
    ctx.initDecl(declaration_index);
    var bw: ?types.BorderWidth = null;
    var style: ?types.BorderStyle = null;
    var border_color: ?types.Color = null;
    // Parse up to 3 values in any order
    var i: u8 = 0;
    while (i < 3) : (i += 1) {
        if (ctx.empty()) break;
        if (bw == null) {
            if (values.parse.borderWidth(ctx)) |w| {
                bw = w;
                continue;
            }
        }
        if (style == null) {
            if (values.parse.borderStyle(ctx)) |s| {
                style = s;
                continue;
            }
        }
        if (border_color == null) {
            if (values.parse.color(ctx)) |col| {
                border_color = col;
                continue;
            }
        }
        break; // Unknown token
    }
    if (!ctx.empty() or (bw == null and style == null and border_color == null)) return null;
    // Apply defaults for omitted values
    const w = bw orelse .medium;
    const s = style orelse .none;
    const col = border_color orelse .current_color;
    return .{
        .horizontal_edges = .{
            .border_left = .{ .declared = w },
            .border_right = .{ .declared = w },
        },
        .vertical_edges = .{
            .border_top = .{ .declared = w },
            .border_bottom = .{ .declared = w },
        },
        .border_colors = .{
            .top = .{ .declared = col },
            .right = .{ .declared = col },
            .bottom = .{ .declared = col },
            .left = .{ .declared = col },
        },
        .border_styles = .{
            .top = .{ .declared = s },
            .right = .{ .declared = s },
            .bottom = .{ .declared = s },
            .left = .{ .declared = s },
        },
    };
}

/// Parse `border-top: <width> <style> <color>` (single-side border shorthand).
fn parseSingleBorder(ctx: *Context) struct {
    bw: ?types.BorderWidth,
    style: ?types.BorderStyle,
    border_color: ?types.Color,
} {
    var bw: ?types.BorderWidth = null;
    var style: ?types.BorderStyle = null;
    var border_color: ?types.Color = null;
    var i: u8 = 0;
    while (i < 3) : (i += 1) {
        if (ctx.empty()) break;
        if (bw == null) {
            if (values.parse.borderWidth(ctx)) |w| {
                bw = w;
                continue;
            }
        }
        if (style == null) {
            if (values.parse.borderStyle(ctx)) |s| {
                style = s;
                continue;
            }
        }
        if (border_color == null) {
            if (values.parse.color(ctx)) |col| {
                border_color = col;
                continue;
            }
        }
        break;
    }
    return .{ .bw = bw, .style = style, .border_color = border_color };
}

pub fn @"border-top"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-top") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    return .{
        .vertical_edges = .{ .border_top = .{ .declared = parsed.bw orelse .medium } },
        .border_colors = .{ .top = .{ .declared = parsed.border_color orelse .current_color } },
        .border_styles = .{ .top = .{ .declared = parsed.style orelse .none } },
    };
}

pub fn @"border-right"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-right") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    return .{
        .horizontal_edges = .{ .border_right = .{ .declared = parsed.bw orelse .medium } },
        .border_colors = .{ .right = .{ .declared = parsed.border_color orelse .current_color } },
        .border_styles = .{ .right = .{ .declared = parsed.style orelse .none } },
    };
}

pub fn @"border-bottom"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-bottom") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    return .{
        .vertical_edges = .{ .border_bottom = .{ .declared = parsed.bw orelse .medium } },
        .border_colors = .{ .bottom = .{ .declared = parsed.border_color orelse .current_color } },
        .border_styles = .{ .bottom = .{ .declared = parsed.style orelse .none } },
    };
}

pub fn @"border-left"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-left") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    return .{
        .horizontal_edges = .{ .border_left = .{ .declared = parsed.bw orelse .medium } },
        .border_colors = .{ .left = .{ .declared = parsed.border_color orelse .current_color } },
        .border_styles = .{ .left = .{ .declared = parsed.style orelse .none } },
    };
}

/// A longhand of one value (a logical alias of a physical longhand).
fn single(ctx: *Context, declaration_index: Ast.Index, comptime Value: type, comptime parseValue: fn (*Context) ?Value) ?values.groups.SingleValue(Value) {
    ctx.initDecl(declaration_index);
    const value = parseValue(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .declared = value };
}

/// A logical axis shorthand of one or two values: start, then end (the start's when absent).
fn pairOf(ctx: *Context, declaration_index: Ast.Index, comptime Value: type, comptime parseValue: fn (*Context) ?Value) ?[2]values.groups.SingleValue(Value) {
    ctx.initDecl(declaration_index);
    const start = parseValue(ctx) orelse return null;
    const end = parseValue(ctx) orelse start;
    if (!ctx.empty()) return null;
    return .{ .{ .declared = start }, .{ .declared = end } };
}

pub fn @"border-block-start-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-start-width") {
    const v = single(ctx, declaration_index, types.BorderWidth, values.parse.borderWidth) orelse return null;
    return .{ .vertical_edges = .{ .border_top = v } };
}
pub fn @"border-block-start-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-start-style") {
    const v = single(ctx, declaration_index, types.BorderStyle, values.parse.borderStyle) orelse return null;
    return .{ .border_styles = .{ .top = v } };
}
pub fn @"border-block-start-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-start-color") {
    const v = single(ctx, declaration_index, types.Color, values.parse.color) orelse return null;
    return .{ .border_colors = .{ .top = v } };
}
pub fn @"border-block-start"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-start") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    return .{
        .vertical_edges = .{ .border_top = .{ .declared = parsed.bw orelse .medium } },
        .border_colors = .{ .top = .{ .declared = parsed.border_color orelse .current_color } },
        .border_styles = .{ .top = .{ .declared = parsed.style orelse .none } },
    };
}
pub fn @"border-block-end-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-end-width") {
    const v = single(ctx, declaration_index, types.BorderWidth, values.parse.borderWidth) orelse return null;
    return .{ .vertical_edges = .{ .border_bottom = v } };
}
pub fn @"border-block-end-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-end-style") {
    const v = single(ctx, declaration_index, types.BorderStyle, values.parse.borderStyle) orelse return null;
    return .{ .border_styles = .{ .bottom = v } };
}
pub fn @"border-block-end-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-end-color") {
    const v = single(ctx, declaration_index, types.Color, values.parse.color) orelse return null;
    return .{ .border_colors = .{ .bottom = v } };
}
pub fn @"border-block-end"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-end") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    return .{
        .vertical_edges = .{ .border_bottom = .{ .declared = parsed.bw orelse .medium } },
        .border_colors = .{ .bottom = .{ .declared = parsed.border_color orelse .current_color } },
        .border_styles = .{ .bottom = .{ .declared = parsed.style orelse .none } },
    };
}
pub fn @"border-inline-start-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-start-width") {
    const v = single(ctx, declaration_index, types.BorderWidth, values.parse.borderWidth) orelse return null;
    return .{ .horizontal_edges = .{ .border_left = v } };
}
pub fn @"border-inline-start-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-start-style") {
    const v = single(ctx, declaration_index, types.BorderStyle, values.parse.borderStyle) orelse return null;
    return .{ .border_styles = .{ .left = v } };
}
pub fn @"border-inline-start-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-start-color") {
    const v = single(ctx, declaration_index, types.Color, values.parse.color) orelse return null;
    return .{ .border_colors = .{ .left = v } };
}
pub fn @"border-inline-start"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-start") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    return .{
        .horizontal_edges = .{ .border_left = .{ .declared = parsed.bw orelse .medium } },
        .border_colors = .{ .left = .{ .declared = parsed.border_color orelse .current_color } },
        .border_styles = .{ .left = .{ .declared = parsed.style orelse .none } },
    };
}
pub fn @"border-inline-end-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-end-width") {
    const v = single(ctx, declaration_index, types.BorderWidth, values.parse.borderWidth) orelse return null;
    return .{ .horizontal_edges = .{ .border_right = v } };
}
pub fn @"border-inline-end-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-end-style") {
    const v = single(ctx, declaration_index, types.BorderStyle, values.parse.borderStyle) orelse return null;
    return .{ .border_styles = .{ .right = v } };
}
pub fn @"border-inline-end-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-end-color") {
    const v = single(ctx, declaration_index, types.Color, values.parse.color) orelse return null;
    return .{ .border_colors = .{ .right = v } };
}
pub fn @"border-inline-end"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-end") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    return .{
        .horizontal_edges = .{ .border_right = .{ .declared = parsed.bw orelse .medium } },
        .border_colors = .{ .right = .{ .declared = parsed.border_color orelse .current_color } },
        .border_styles = .{ .right = .{ .declared = parsed.style orelse .none } },
    };
}
pub fn @"border-block-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-width") {
    const pair = pairOf(ctx, declaration_index, types.BorderWidth, values.parse.borderWidth) orelse return null;
    return .{ .vertical_edges = .{ .border_top = pair[0], .border_bottom = pair[1] } };
}
pub fn @"border-block-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-style") {
    const pair = pairOf(ctx, declaration_index, types.BorderStyle, values.parse.borderStyle) orelse return null;
    return .{ .border_styles = .{ .top = pair[0], .bottom = pair[1] } };
}
pub fn @"border-block-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block-color") {
    const pair = pairOf(ctx, declaration_index, types.Color, values.parse.color) orelse return null;
    return .{ .border_colors = .{ .top = pair[0], .bottom = pair[1] } };
}
/// CSS Logical 1 §4.4: `<'border-top-width'> || <'border-top-style'> || <color>`, set on both sides.
pub fn @"border-block"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-block") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    const bw: values.groups.SingleValue(types.BorderWidth) = .{ .declared = parsed.bw orelse .medium };
    const c: values.groups.SingleValue(types.Color) = .{ .declared = parsed.border_color orelse .current_color };
    const style: values.groups.SingleValue(types.BorderStyle) = .{ .declared = parsed.style orelse .none };
    return .{
        .vertical_edges = .{ .border_top = bw, .border_bottom = bw },
        .border_colors = .{ .top = c, .bottom = c },
        .border_styles = .{ .top = style, .bottom = style },
    };
}
pub fn @"border-inline-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-width") {
    const pair = pairOf(ctx, declaration_index, types.BorderWidth, values.parse.borderWidth) orelse return null;
    return .{ .horizontal_edges = .{ .border_left = pair[0], .border_right = pair[1] } };
}
pub fn @"border-inline-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-style") {
    const pair = pairOf(ctx, declaration_index, types.BorderStyle, values.parse.borderStyle) orelse return null;
    return .{ .border_styles = .{ .left = pair[0], .right = pair[1] } };
}
pub fn @"border-inline-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline-color") {
    const pair = pairOf(ctx, declaration_index, types.Color, values.parse.color) orelse return null;
    return .{ .border_colors = .{ .left = pair[0], .right = pair[1] } };
}
/// CSS Logical 1 §4.4: `<'border-top-width'> || <'border-top-style'> || <color>`, set on both sides.
pub fn @"border-inline"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-inline") {
    ctx.initDecl(declaration_index);
    const parsed = parseSingleBorder(ctx);
    // `||` takes each part once: anything left over makes the declaration invalid.
    if (!ctx.empty() or (parsed.bw == null and parsed.style == null and parsed.border_color == null)) return null;
    const bw: values.groups.SingleValue(types.BorderWidth) = .{ .declared = parsed.bw orelse .medium };
    const c: values.groups.SingleValue(types.Color) = .{ .declared = parsed.border_color orelse .current_color };
    const style: values.groups.SingleValue(types.BorderStyle) = .{ .declared = parsed.style orelse .none };
    return .{
        .horizontal_edges = .{ .border_left = bw, .border_right = bw },
        .border_colors = .{ .left = c, .right = c },
        .border_styles = .{ .left = style, .right = style },
    };
}
pub fn @"border-start-start-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-start-start-radius") {
    return .{ .border_radii = .{ .top_left = .{ .declared = cornerRadius(ctx, declaration_index) orelse return null } } };
}
pub fn @"border-start-end-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-start-end-radius") {
    return .{ .border_radii = .{ .top_right = .{ .declared = cornerRadius(ctx, declaration_index) orelse return null } } };
}
pub fn @"border-end-start-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-end-start-radius") {
    return .{ .border_radii = .{ .bottom_left = .{ .declared = cornerRadius(ctx, declaration_index) orelse return null } } };
}
pub fn @"border-end-end-radius"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-end-end-radius") {
    return .{ .border_radii = .{ .bottom_right = .{ .declared = cornerRadius(ctx, declaration_index) orelse return null } } };
}
/// CSS Text Decoration 3 §2.1–§2.3, 4 §2.5–§2.9: the longhands.
pub fn @"text-decoration-line"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-decoration-line") {
    return .{ .text_decoration = .{ .line = single(ctx, declaration_index, types.TextDecorationLine, values.parse.textDecorationLine) orelse return null } };
}
pub fn @"text-decoration-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-decoration-style") {
    return .{ .text_decoration = .{ .style = single(ctx, declaration_index, types.TextDecorationStyle, values.parse.textDecorationStyle) orelse return null } };
}
pub fn @"text-decoration-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-decoration-color") {
    return .{ .text_decoration = .{ .color = single(ctx, declaration_index, types.Color, values.parse.color) orelse return null } };
}
pub fn @"text-decoration-thickness"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-decoration-thickness") {
    return .{ .text_decoration = .{ .thickness = single(ctx, declaration_index, types.TextDecorationThickness, values.parse.textDecorationThickness) orelse return null } };
}
/// CSS UI 4 §5.2–§5.4: the outline longhands.
pub fn @"outline-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"outline-color") {
    return .{ .outline = .{ .color = single(ctx, declaration_index, types.Color, values.parse.color) orelse return null } };
}
pub fn @"outline-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"outline-style") {
    return .{ .outline = .{ .style = single(ctx, declaration_index, types.OutlineStyle, values.parse.outlineStyle) orelse return null } };
}
pub fn @"outline-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"outline-width") {
    return .{ .outline = .{ .width = single(ctx, declaration_index, types.BorderWidth, values.parse.outlineWidth) orelse return null } };
}
pub fn @"outline-offset"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"outline-offset") {
    return .{ .outline = .{ .offset = single(ctx, declaration_index, types.OutlineOffset, values.parse.outlineOffset) orelse return null } };
}
pub fn @"text-underline-offset"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-underline-offset") {
    return .{ .font = .{ .text_underline_offset = single(ctx, declaration_index, types.TextUnderlineOffset, values.parse.textUnderlineOffset) orelse return null } };
}
pub fn @"text-underline-position"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-underline-position") {
    return .{ .font = .{ .text_underline_position = single(ctx, declaration_index, types.TextUnderlinePosition, values.parse.textUnderlinePosition) orelse return null } };
}
pub fn @"text-decoration-skip-ink"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"text-decoration-skip-ink") {
    return .{ .font = .{ .text_decoration_skip_ink = single(ctx, declaration_index, types.TextDecorationSkipInk, values.parse.textDecorationSkipInk) orelse return null } };
}

pub fn @"border-spacing"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-spacing") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderSpacing(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .border_spacing = .{ .declared = value } } };
}

pub fn @"caption-side"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"caption-side") {
    ctx.initDecl(declaration_index);
    const value = values.parse.captionSide(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .caption_side = .{ .declared = value } } };
}

pub fn direction(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.direction) {
    ctx.initDecl(declaration_index);
    const value = values.parse.inlineDirection(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .direction = .{ .declared = value } } };
}

pub fn @"border-collapse"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"border-collapse") {
    ctx.initDecl(declaration_index);
    const value = values.parse.borderCollapse(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .border_collapse = .{ .declared = value } } };
}

pub fn @"line-height"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"line-height") {
    ctx.initDecl(declaration_index);
    const value = values.parse.lineHeight(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .line_height = .{ .declared = value } } };
}

/// `normal | <feature-tag-value>#` (CSS Fonts 4 §6.12): `<feature-tag-value> =
/// <opentype-tag> [ <integer [0,∞]> | on | off ]?`, the tag a string of four characters
/// U+20–U+7E. The computed list keeps the last value of each tag, sorted by tag
/// (Chromium's; it also takes a negative integer, which the grammar does not).
pub fn @"font-feature-settings"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-feature-settings") {
    ctx.initDecl(declaration_index);
    if (values.parse.keyword(ctx, bool, &.{.{ "normal", true }}) != null) {
        if (!ctx.empty()) return null;
        return .{ .font = .{ .font_feature_settings = .{ .declared = .normal } } };
    }
    ctx.initDeclList(declaration_index) orelse return null;
    var list: std.ArrayListUnmanaged(types.Feature) = .empty;
    defer list.deinit(env.allocator);
    while (ctx.nextListItem()) |_| {
        const location = values.parse.string(ctx) orelse return null;
        var buf: [5]u8 = undefined;
        const text = ctx.source_code.copyString(location, .{ .buffer = &buf }) catch return null;
        if (text.len != 4) return null;
        for (text) |ch| if (ch < 0x20 or ch > 0x7e) return null;
        var value: u32 = 1;
        if (values.parse.keyword(ctx, u32, &.{ .{ "on", 1 }, .{ "off", 0 } })) |v| {
            value = v;
        } else if (values.parse.integerValue(ctx)) |n| {
            if (n < 0) return null;
            value = @intCast(n);
        }
        ctx.endListItem() orelse return null;
        const feature: types.Feature = .{ .tag = text[0..4].*, .value = value };
        for (list.items) |*f| {
            if (std.mem.eql(u8, &f.tag, &feature.tag)) {
                f.value = value;
                break;
            }
        } else try list.append(env.allocator, feature);
    }
    if (list.items.len == 0) return null;
    std.mem.sort(types.Feature, list.items, {}, struct {
        fn lt(_: void, a: types.Feature, b: types.Feature) bool {
            return std.mem.order(u8, &a.tag, &b.tag) == .lt;
        }
    }.lt);
    const interned = try env.internFeatureList(list.items);
    return .{ .font = .{ .font_feature_settings = .{ .declared = .{ .list = interned } } } };
}

/// `auto | none` (CSS Fonts 4 §6.11).
pub fn @"font-optical-sizing"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"font-optical-sizing") {
    ctx.initDecl(declaration_index);
    const value = values.parse.keyword(ctx, types.FontOpticalSizing, &.{ .{ "auto", .auto }, .{ "none", .none } }) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .font_optical_sizing = .{ .declared = value } } };
}

/// `auto | normal | none` (CSS Fonts 4 §6.4).
pub fn @"font-kerning"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"font-kerning") {
    ctx.initDecl(declaration_index);
    const value = values.parse.keyword(ctx, types.FontKerning, &.{ .{ "auto", .auto }, .{ "normal", .normal }, .{ "none", .none } }) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .font_kerning = .{ .declared = value } } };
}

const font_variant = values.parse.font_variant;

/// The parts of one `font-variant` longhand (CSS Fonts 4 §6.4–§6.10) after `normal`
/// (and, for the ligatures, `none`) were ruled out; null: invalid.
fn fontVariantParts(ctx: *Context, declaration_index: Ast.Index, group: font_variant.Group, env: *Environment) !?font_variant.State {
    ctx.initDecl(declaration_index);
    var state: font_variant.State = .{};
    errdefer state.deinit(env.allocator);
    if (values.parse.keyword(ctx, void, &.{.{ "normal", {} }}) != null) {
        if (!ctx.empty()) {
            state.deinit(env.allocator);
            return null;
        }
        return state;
    }
    if (!try font_variant.parts(ctx, &state, .initOne(group), env.allocator)) {
        state.deinit(env.allocator);
        return null;
    }
    return state;
}

/// `normal | none | [ <common-lig-values> || <discretionary-lig-values> ||
/// <historical-lig-values> || <contextual-alt-values> ]` (CSS Fonts 4 §6.4).
pub fn @"font-variant-ligatures"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-variant-ligatures") {
    ctx.initDecl(declaration_index);
    if (values.parse.keyword(ctx, void, &.{.{ "none", {} }}) != null) {
        if (!ctx.empty()) return null;
        return .{ .font = .{ .font_variant_ligatures = .{ .declared = .{ .none = true } } } };
    }
    var state = (try fontVariantParts(ctx, declaration_index, .ligatures, env)) orelse return null;
    defer state.deinit(env.allocator);
    return .{ .font = .{ .font_variant_ligatures = .{ .declared = state.ligatures } } };
}

/// `normal | sub | super` (CSS Fonts 4 §6.5).
pub fn @"font-variant-position"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-variant-position") {
    var state = (try fontVariantParts(ctx, declaration_index, .position, env)) orelse return null;
    defer state.deinit(env.allocator);
    return .{ .font = .{ .font_variant_position = .{ .declared = state.position orelse .normal } } };
}

/// `normal | small-caps | all-small-caps | petite-caps | all-petite-caps | unicase |
/// titling-caps` (CSS Fonts 4 §6.6).
pub fn @"font-variant-caps"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-variant-caps") {
    var state = (try fontVariantParts(ctx, declaration_index, .caps, env)) orelse return null;
    defer state.deinit(env.allocator);
    return .{ .font = .{ .font_variant_caps = .{ .declared = state.caps orelse .normal } } };
}

/// `normal | [ <numeric-figure-values> || <numeric-spacing-values> ||
/// <numeric-fraction-values> || ordinal || slashed-zero ]` (CSS Fonts 4 §6.7).
pub fn @"font-variant-numeric"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-variant-numeric") {
    var state = (try fontVariantParts(ctx, declaration_index, .numeric, env)) orelse return null;
    defer state.deinit(env.allocator);
    return .{ .font = .{ .font_variant_numeric = .{ .declared = state.numeric } } };
}

/// `normal | [ stylistic() || historical-forms || styleset() || character-variant() ||
/// swash() || ornaments() || annotation() ]` (CSS Fonts 4 §6.8).
pub fn @"font-variant-alternates"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-variant-alternates") {
    var state = (try fontVariantParts(ctx, declaration_index, .alternates, env)) orelse return null;
    defer state.deinit(env.allocator);
    return .{ .font = .{ .font_variant_alternates = .{ .declared = try state.alternatesValue(env) } } };
}

/// `normal | [ <east-asian-variant-values> || <east-asian-width-values> || ruby ]` (CSS
/// Fonts 4 §6.10).
pub fn @"font-variant-east-asian"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-variant-east-asian") {
    var state = (try fontVariantParts(ctx, declaration_index, .east_asian, env)) orelse return null;
    defer state.deinit(env.allocator);
    return .{ .font = .{ .font_variant_east_asian = .{ .declared = state.east_asian } } };
}

/// The `font-variant` shorthand (CSS Fonts 4 §6.11): `normal` resets every longhand,
/// `none` sets the ligatures to `none` and resets the others; otherwise the parts of
/// every longhand, in any order, the longhands not given reset.
pub fn @"font-variant"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-variant") {
    ctx.initDecl(declaration_index);
    var state: font_variant.State = .{};
    defer state.deinit(env.allocator);
    if (values.parse.keyword(ctx, bool, &.{ .{ "normal", false }, .{ "none", true } })) |none| {
        if (!ctx.empty()) return null;
        state.ligatures.none = none;
    } else if (!try font_variant.parts(ctx, &state, .initFull(), env.allocator)) return null;
    return .{ .font = .{
        .font_variant_ligatures = .{ .declared = state.ligatures },
        .font_variant_position = .{ .declared = state.position orelse .normal },
        .font_variant_caps = .{ .declared = state.caps orelse .normal },
        .font_variant_numeric = .{ .declared = state.numeric },
        .font_variant_alternates = .{ .declared = try state.alternatesValue(env) },
        .font_variant_east_asian = .{ .declared = state.east_asian },
    } };
}

/// `auto | none` (CSS Fonts 4 §3.5).
pub fn @"font-synthesis-small-caps"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"font-synthesis-small-caps") {
    ctx.initDecl(declaration_index);
    const value = values.parse.keyword(ctx, types.FontSynthesisSmallCaps, &.{ .{ "auto", .auto }, .{ "none", .none } }) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .font_synthesis_small_caps = .{ .declared = value } } };
}

/// `normal | [ <opentype-tag> <number> ]#` (CSS Fonts 4 §6.13). The computed list keeps
/// the last value of each tag, sorted by tag (Chromium's).
pub fn @"font-variation-settings"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"font-variation-settings") {
    ctx.initDecl(declaration_index);
    if (values.parse.keyword(ctx, bool, &.{.{ "normal", true }}) != null) {
        if (!ctx.empty()) return null;
        return .{ .font = .{ .font_variation_settings = .{ .declared = .normal } } };
    }
    ctx.initDeclList(declaration_index) orelse return null;
    var list: std.ArrayListUnmanaged(types.AxisValue) = .empty;
    defer list.deinit(env.allocator);
    while (ctx.nextListItem()) |_| {
        const location = values.parse.string(ctx) orelse return null;
        var buf: [5]u8 = undefined;
        const text = ctx.source_code.copyString(location, .{ .buffer = &buf }) catch return null;
        if (text.len != 4) return null;
        for (text) |ch| if (ch < 0x20 or ch > 0x7e) return null;
        const value = values.parse.numberValue(ctx) orelse return null;
        if (!std.math.isFinite(value)) return null;
        ctx.endListItem() orelse return null;
        const axis: types.AxisValue = .{ .tag = text[0..4].*, .value = value };
        for (list.items) |*a| {
            if (std.mem.eql(u8, &a.tag, &axis.tag)) {
                a.value = value;
                break;
            }
        } else try list.append(env.allocator, axis);
    }
    if (list.items.len == 0) return null;
    std.mem.sort(types.AxisValue, list.items, {}, struct {
        fn lt(_: void, a: types.AxisValue, b: types.AxisValue) bool {
            return std.mem.order(u8, &a.tag, &b.tag) == .lt;
        }
    }.lt);
    const interned = try env.internVariationList(list.items);
    return .{ .font = .{ .font_variation_settings = .{ .declared = .{ .list = interned } } } };
}

pub fn @"letter-spacing"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"letter-spacing") {
    ctx.initDecl(declaration_index);
    const value = values.parse.spacing(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .letter_spacing = .{ .declared = value } } };
}

pub fn @"word-spacing"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"word-spacing") {
    ctx.initDecl(declaration_index);
    const value = values.parse.spacing(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .font = .{ .word_spacing = .{ .declared = value } } };
}

// --- CSS Grid property parsers ---

fn isNone(ctx: *Context) bool {
    const save = ctx.savePoint();
    if (values.parse.keyword(ctx, bool, &.{.{ "none", true }}) != null) {
        if (ctx.empty()) return true;
        ctx.resetPoint(save);
    }
    return false;
}

/// `none | <track-list> | <auto-track-list>` (CSS Grid 2 §7.2).
fn gridTemplateTracks(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !??*const values.types.GridTrackList {
    ctx.initDecl(declaration_index);
    const none: ?*const values.types.GridTrackList = null;
    if (isNone(ctx)) return none;
    const list = (try values.parse.gridTrackList(ctx, env, .{})) orelse return null;
    if (!ctx.empty()) return null;
    return list;
}

pub fn @"grid-template-columns"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-template-columns") {
    const value = (try gridTemplateTracks(ctx, declaration_index, env)) orelse return null;
    return .{ .grid_template = .{ .columns = .{ .declared = value } } };
}

pub fn @"grid-template-rows"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-template-rows") {
    const value = (try gridTemplateTracks(ctx, declaration_index, env)) orelse return null;
    return .{ .grid_template = .{ .rows = .{ .declared = value } } };
}

pub fn @"grid-template-areas"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-template-areas") {
    ctx.initDecl(declaration_index);
    if (isNone(ctx)) return .{ .grid_template = .{ .areas = .{ .declared = null } } };
    const value = (try values.parse.gridAreas(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .grid_template = .{ .areas = .{ .declared = value } } };
}

/// The `grid-template` shorthand (CSS Grid 2 §7.4): it sets all three longhands (a
/// form without area strings resets `grid-template-areas`).
pub fn @"grid-template"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-template") {
    ctx.initDecl(declaration_index);
    const result: values.parse.GridTemplate = if (isNone(ctx)) .{} else (try values.parse.gridTemplate(ctx, env)) orelse return null;
    return .{ .grid_template = .{
        .rows = .{ .declared = result.rows },
        .columns = .{ .declared = result.columns },
        .areas = .{ .declared = result.areas },
    } };
}

/// The `grid` shorthand (CSS Grid 2 §7.8): the explicit grid as `grid-template`, or
/// one axis of it and the auto-flow of the other; every longhand it does not give
/// is reset.
pub fn @"grid"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid") {
    ctx.initDecl(declaration_index);
    const result: values.parse.GridShorthand = if (isNone(ctx)) .{} else (try values.parse.gridShorthand(ctx, env)) orelse return null;
    return .{ .grid_template = .{
        .rows = .{ .declared = result.rows },
        .columns = .{ .declared = result.columns },
        .areas = .{ .declared = result.areas },
        .auto_flow = .{ .declared = result.auto_flow },
        .auto_rows = .{ .declared = result.auto_rows },
        .auto_columns = .{ .declared = result.auto_columns },
    } };
}

pub fn @"grid-auto-flow"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"grid-auto-flow") {
    ctx.initDecl(declaration_index);
    const value = values.parse.gridAutoFlow(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .grid_template = .{ .auto_flow = .{ .declared = value } } };
}

pub fn @"grid-auto-rows"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-auto-rows") {
    ctx.initDecl(declaration_index);
    const value = (try values.parse.gridAutoTracks(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .grid_template = .{ .auto_rows = .{ .declared = value } } };
}

pub fn @"grid-auto-columns"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-auto-columns") {
    ctx.initDecl(declaration_index);
    const value = (try values.parse.gridAutoTracks(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .grid_template = .{ .auto_columns = .{ .declared = value } } };
}

fn gridLineLonghand(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?values.types.GridLine {
    ctx.initDecl(declaration_index);
    const line = (try values.parse.gridLine(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return line;
}

pub fn @"grid-row-start"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-row-start") {
    const line = (try gridLineLonghand(ctx, declaration_index, env)) orelse return null;
    return .{ .box_style = .{ .grid_row_start = .{ .declared = line } } };
}

pub fn @"grid-column-start"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-column-start") {
    const line = (try gridLineLonghand(ctx, declaration_index, env)) orelse return null;
    return .{ .box_style = .{ .grid_column_start = .{ .declared = line } } };
}

pub fn @"grid-row-end"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-row-end") {
    const line = (try gridLineLonghand(ctx, declaration_index, env)) orelse return null;
    return .{ .box_style = .{ .grid_row_end = .{ .declared = line } } };
}

pub fn @"grid-column-end"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-column-end") {
    const line = (try gridLineLonghand(ctx, declaration_index, env)) orelse return null;
    return .{ .box_style = .{ .grid_column_end = .{ .declared = line } } };
}

/// <grid-line> [ / <grid-line> ]{0,count-1} (CSS Grid 2 §8.4); an omitted line is
/// left null.
fn gridLines(ctx: *Context, declaration_index: Ast.Index, env: *Environment, comptime count: usize) !?[count]?values.types.GridLine {
    ctx.initDecl(declaration_index);
    var lines: [count]?values.types.GridLine = @splat(null);
    lines[0] = (try values.parse.gridLine(ctx, env)) orelse return null;
    for (lines[1..]) |*line| {
        if (!values.parse.slash(ctx)) break;
        line.* = (try values.parse.gridLine(ctx, env)) orelse return null;
    }
    if (!ctx.empty()) return null;
    return lines;
}

pub fn @"grid-row"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-row") {
    const lines = (try gridLines(ctx, declaration_index, env, 2)) orelse return null;
    const start = lines[0].?;
    return .{ .box_style = .{
        .grid_row_start = .{ .declared = start },
        .grid_row_end = .{ .declared = lines[1] orelse values.parse.gridLineOmitted(start) },
    } };
}

pub fn @"grid-column"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-column") {
    const lines = (try gridLines(ctx, declaration_index, env, 2)) orelse return null;
    const start = lines[0].?;
    return .{ .box_style = .{
        .grid_column_start = .{ .declared = start },
        .grid_column_end = .{ .declared = lines[1] orelse values.parse.gridLineOmitted(start) },
    } };
}

/// `grid-area`: row-start / column-start / row-end / column-end (CSS Grid 2 §8.4).
pub fn @"grid-area"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"grid-area") {
    const lines = (try gridLines(ctx, declaration_index, env, 4)) orelse return null;
    const row_start = lines[0].?;
    const column_start = lines[1] orelse values.parse.gridLineOmitted(row_start);
    return .{ .box_style = .{
        .grid_row_start = .{ .declared = row_start },
        .grid_column_start = .{ .declared = column_start },
        .grid_row_end = .{ .declared = lines[2] orelse values.parse.gridLineOmitted(row_start) },
        .grid_column_end = .{ .declared = lines[3] orelse values.parse.gridLineOmitted(column_start) },
    } };
}

pub fn @"column-gap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-gap") {
    ctx.initDecl(declaration_index);
    const value = values.parse.gap(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .column_gap = .{ .declared = value } } };
}

pub fn @"row-gap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"row-gap") {
    ctx.initDecl(declaration_index);
    const value = values.parse.gap(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .row_gap = .{ .declared = value } } };
}

// CSS Box Alignment 3 §8.4: `grid-gap`, `grid-row-gap` and `grid-column-gap` are legacy
// name aliases of `gap`, `row-gap` and `column-gap`.
pub fn @"grid-gap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"grid-gap") {
    ctx.initDecl(declaration_index);
    const row_value = values.parse.gap(ctx) orelse return null;
    const col_value = values.parse.gap(ctx) orelse row_value;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .column_gap = .{ .declared = col_value }, .row_gap = .{ .declared = row_value } } };
}

pub fn @"grid-row-gap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"grid-row-gap") {
    ctx.initDecl(declaration_index);
    const value = values.parse.gap(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .row_gap = .{ .declared = value } } };
}

pub fn @"grid-column-gap"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"grid-column-gap") {
    ctx.initDecl(declaration_index);
    const value = values.parse.gap(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .box_style = .{ .column_gap = .{ .declared = value } } };
}

pub fn content(ctx: *Context, declaration_index: Ast.Index, env: *@import("../zss.zig").Environment) !?ReturnType(.content) {
    ctx.initDecl(declaration_index);
    // Try keywords: normal, none
    if (values.parse.keyword(ctx, enum { normal, none }, &.{
        .{ "normal", .normal },
        .{ "none", .none },
    })) |kw| {
        if (!ctx.empty()) return null;
        return .{ .generated_content = .{ .content = .{ .declared = switch (kw) {
            .normal => .normal,
            .none => .none,
        } } } };
    }
    // Try string (content: '' or content: 'text')
    {
        const save = ctx.savePoint();
        if (values.parse.string(ctx)) |loc| {
            if (ctx.empty()) {
                const text_id = try env.addTextFromStringToken(loc, ctx.source_code);
                // addTextFromStringToken returns TextId.empty_string (sentinel 0) for ''
                if (text_id == @import("../zss.zig").Environment.TextId.empty_string) {
                    return .{ .generated_content = .{ .content = .{ .declared = .empty_string } } };
                }
                return .{ .generated_content = .{ .content = .{ .declared = .{ .string = text_id } } } };
            }
            ctx.resetPoint(save);
        }
    }
    // CSS Content 3 §1.1: `<content-list> [ / [ <string> | <counter> | <attr()> ]+ ]?`.
    // Not done (rejected): <image> items (`url()`, gradients), `leader()`,
    // `content()`, `string()`, typed `attr()`.
    var items: [64]types.ContentItem = undefined;
    var len: usize = 0;
    var alt_start: ?usize = null;
    while (!ctx.empty()) {
        if (len == items.len) return null;
        if (alt_start == null) {
            const save = ctx.savePoint();
            if (ctx.next()) |item| {
                if (item.tag == .token_delim and ctx.source_code.text[@intFromEnum(item.index.location(ctx.ast))] == '/') {
                    if (len == 0) return null;
                    alt_start = len;
                    continue;
                }
            }
            ctx.resetPoint(save);
        }
        const in_alt = alt_start != null;
        items[len] = (try contentItem(ctx, env, in_alt)) orelse return null;
        len += 1;
    }
    if (len == 0) return null;
    if (alt_start) |a| if (a == len) return null;
    const split = alt_start orelse len;
    const list = try env.internContentList(.{ .items = items[0..split], .alt = items[split..len] });
    return .{ .generated_content = .{ .content = .{ .declared = .{ .list = list } } } };
}

/// One <content-list> item; in the alternative text (`alt`) only a string,
/// `counter()`, `counters()` or `attr()`.
fn contentItem(ctx: *Context, env: *zss.Environment, alt: bool) !?types.ContentItem {
    if (values.parse.string(ctx)) |loc| return .{ .string = try env.addTextFromStringToken(loc, ctx.source_code) };
    if (!alt) if (values.parse.keyword(ctx, types.ContentItem, &.{
        .{ "open-quote", .open_quote },
        .{ "close-quote", .close_quote },
        .{ "no-open-quote", .no_open_quote },
        .{ "no-close-quote", .no_close_quote },
    })) |kw| return kw;
    const item = ctx.next() orelse return null;
    if (item.tag != .function) {
        ctx.resetPoint(item.index);
        return null;
    }
    const loc = item.index.location(ctx.ast);
    const Fn = enum { counter, counters, attr };
    const which: Fn = if (ctx.source_code.identifierEqlIgnoreCase(loc, "counter"))
        .counter
    else if (ctx.source_code.identifierEqlIgnoreCase(loc, "counters"))
        .counters
    else if (ctx.source_code.identifierEqlIgnoreCase(loc, "attr"))
        .attr
    else {
        ctx.resetPoint(item.index);
        return null;
    };
    const state = ctx.enterSequence(item.index);
    defer ctx.resetState(state);
    switch (which) {
        // CSS Lists 3 §4.6: counter( <counter-name>, <counter-style>? ),
        // counters( <counter-name>, <string>, <counter-style>? ).
        .counter, .counters => {
            const name = (try counterName(ctx, env)) orelse return null;
            var separator: @import("../zss.zig").Environment.TextId = .empty_string;
            if (which == .counters) {
                if (!commaNext(ctx)) return null;
                const s = values.parse.string(ctx) orelse return null;
                separator = try env.addTextFromStringToken(s, ctx.source_code);
            }
            var style: ?types.CounterStyleName = types.counter_styles.decimal_index;
            if (!ctx.empty()) {
                if (!commaNext(ctx)) return null;
                if (values.parse.keyword(ctx, enum { none }, &.{.{ "none", .none }})) |_| {
                    style = null;
                } else style = (try counterStyleName(ctx, env)) orelse return null;
            }
            if (!ctx.empty()) return null;
            return if (which == .counter)
                .{ .counter = .{ .name = name, .style = style } }
            else
                .{ .counters = .{ .name = name, .separator = separator, .style = style } };
        },
        // CSS Values 5 §7.7: attr( <attr-name> , <string>? ) (the string form only).
        .attr => {
            const ident = values.parse.identifier(ctx) orelse return null;
            const raw = try ctx.source_code.copyIdentifier(ident, .{ .allocator = env.allocator });
            defer env.allocator.free(raw);
            // An HTML document's attribute names are lowercase.
            for (raw) |*ch| ch.* = std.ascii.toLower(ch.*);
            const name = try env.addTextFromString(raw);
            var fallback: ?@import("../zss.zig").Environment.TextId = null;
            if (!ctx.empty()) {
                if (!commaNext(ctx)) return null;
                if (!ctx.empty()) {
                    const s = values.parse.string(ctx) orelse return null;
                    fallback = try env.addTextFromStringToken(s, ctx.source_code);
                } else fallback = .empty_string;
            }
            if (!ctx.empty()) return null;
            return .{ .attr = .{ .name = name, .fallback = fallback } };
        },
    }
}

/// A comma next (consumed); false with nothing consumed otherwise.
fn commaNext(ctx: *Context) bool {
    const save = ctx.savePoint();
    const item = ctx.next() orelse return false;
    if (item.tag == .token_comma) return true;
    ctx.resetPoint(save);
    return false;
}

/// CSS Content 3 §2.1: `auto | none | [ <string> <string> ]+` (`match-parent` is
/// not taken: Chromium 145 rejects it).
pub fn quotes(ctx: *Context, declaration_index: Ast.Index, env: *zss.Environment) !?ReturnType(.quotes) {
    ctx.initDecl(declaration_index);
    if (values.parse.keyword(ctx, types.Quotes, &.{ .{ "auto", .auto }, .{ "none", .none } })) |kw| {
        if (!ctx.empty()) return null;
        return .{ .font = .{ .quotes = .{ .declared = kw } } };
    }
    var pairs: [32][2]@import("../zss.zig").Environment.TextId = undefined;
    var len: usize = 0;
    while (!ctx.empty()) {
        if (len == pairs.len) return null;
        const open = values.parse.string(ctx) orelse return null;
        const close = values.parse.string(ctx) orelse return null;
        pairs[len] = .{ try env.addTextFromStringToken(open, ctx.source_code), try env.addTextFromStringToken(close, ctx.source_code) };
        len += 1;
    }
    if (len == 0) return null;
    return .{ .font = .{ .quotes = .{ .declared = .{ .pairs = try env.internQuotes(.{ .pairs = pairs[0..len] }) } } } };
}
// ---------------------------------------------------------------------------
// CSS Animations 1 §4: the animation-* properties. Each longhand is a
// comma-separated list; its computed value is kept as the canonical
// serialization of that list (`types.AnimationValue`), which is also what
// getComputedStyle returns. Not supported, so such declarations are invalid:
// math functions in times and counts, the `linear()` easing function
// (CSS Easing 2), animation-timeline / animation-composition / animation-range.

const AnimationText = std.ArrayListUnmanaged(u8);
const AnimationPart = enum { name, duration, timing_function, delay, iteration_count, direction, fill_mode, play_state };

fn animationNumber(ctx: *Context) ?f32 {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_integer => if (item.index.extra(ctx.ast).integer) |i| return @floatFromInt(i),
        .token_number => if (item.index.extra(ctx.ast).number) |n| return n,
        else => {},
    }
    ctx.resetPoint(item.index);
    return null;
}

/// <time>, in seconds.
fn animationTime(ctx: *Context) ?f32 {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_dimension) {
        var children = item.index.children(ctx.ast);
        if (children.nextSkipSpaces(ctx.ast)) |unit_index| {
            if (item.index.extra(ctx.ast).number) |number| {
                const factor: ?f32 = ctx.source_code.mapIdentifierValue(unit_index.location(ctx.ast), f32, &.{
                    .{ "s", 1.0 },
                    .{ "ms", 1000.0 },
                });
                if (factor) |f| return number / f;
            }
        }
    }
    ctx.resetPoint(item.index);
    return null;
}

fn animationPutNumber(env: *Environment, out: *AnimationText, value: f32) !void {
    var buffer: [64]u8 = undefined;
    // Shortest text that reads back as the same f32; f64 formatting would show
    // the f32's rounding (0.3 -> 0.30000001192092896).
    const text = std.fmt.bufPrint(&buffer, "{d}", .{value}) catch unreachable;
    try out.appendSlice(env.allocator, text);
}

/// <easing-function> (CSS Easing 1): the keywords, cubic-bezier(), steps().
fn animationEasing(ctx: *Context, env: *Environment, out: *AnimationText) !?void {
    const Keyword = enum { linear, ease, @"ease-in", @"ease-out", @"ease-in-out", @"step-start", @"step-end" };
    if (values.parse.keyword(ctx, Keyword, &.{
        .{ "linear", .linear },
        .{ "ease", .ease },
        .{ "ease-in", .@"ease-in" },
        .{ "ease-out", .@"ease-out" },
        .{ "ease-in-out", .@"ease-in-out" },
        .{ "step-start", .@"step-start" },
        .{ "step-end", .@"step-end" },
    })) |kw| {
        try out.appendSlice(env.allocator, switch (kw) {
            .@"step-start" => "steps(1, start)",
            .@"step-end" => "steps(1)",
            else => @tagName(kw),
        });
        return;
    }
    const item = ctx.next() orelse return null;
    if (item.tag != .function) {
        ctx.resetPoint(item.index);
        return null;
    }
    const Function = enum { @"cubic-bezier", steps };
    const function = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), Function, &.{
        .{ "cubic-bezier", .@"cubic-bezier" },
        .{ "steps", .steps },
    }) orelse {
        ctx.resetPoint(item.index);
        return null;
    };
    const state = ctx.enterSequence(item.index);
    var ok = false;
    defer {
        ctx.resetState(state);
        if (!ok) ctx.resetPoint(item.index);
    }
    switch (function) {
        .@"cubic-bezier" => {
            var numbers: [4]f32 = undefined;
            for (&numbers, 0..) |*number, i| {
                if (i > 0) {
                    const comma = ctx.next() orelse return null;
                    if (comma.tag != .token_comma) return null;
                }
                number.* = animationNumber(ctx) orelse return null;
            }
            if (!ctx.empty()) return null;
            // The x coordinates are in [0, 1].
            if (numbers[0] < 0 or numbers[0] > 1 or numbers[2] < 0 or numbers[2] > 1) return null;
            try out.appendSlice(env.allocator, "cubic-bezier(");
            for (numbers, 0..) |number, i| {
                if (i > 0) try out.appendSlice(env.allocator, ", ");
                try animationPutNumber(env, out, number);
            }
            try out.append(env.allocator, ')');
        },
        .steps => {
            const count = values.parse.integer(ctx) orelse return null;
            const Position = enum { @"jump-start", @"jump-end", @"jump-none", @"jump-both", start, end };
            var step_position: Position = .end;
            if (ctx.next()) |comma| {
                if (comma.tag != .token_comma) return null;
                step_position = values.parse.keyword(ctx, Position, &.{
                    .{ "jump-start", .@"jump-start" },
                    .{ "jump-end", .@"jump-end" },
                    .{ "jump-none", .@"jump-none" },
                    .{ "jump-both", .@"jump-both" },
                    .{ "start", .start },
                    .{ "end", .end },
                }) orelse return null;
            }
            if (!ctx.empty()) return null;
            if (count < 1 or (step_position == .@"jump-none" and count < 2)) return null;
            var buffer: [32]u8 = undefined;
            try out.appendSlice(env.allocator, std.fmt.bufPrint(&buffer, "steps({d}", .{count}) catch unreachable);
            switch (step_position) {
                .end, .@"jump-end" => {},
                .@"jump-start" => try out.appendSlice(env.allocator, ", jump-start"),
                else => {
                    try out.appendSlice(env.allocator, ", ");
                    try out.appendSlice(env.allocator, @tagName(step_position));
                },
            }
            try out.append(env.allocator, ')');
        },
    }
    ok = true;
}

/// [ none | <keyframes-name> ]: `none`, a <custom-ident> (not a CSS-wide
/// keyword, not `default`) or a <string>.
fn animationNameValue(ctx: *Context, env: *Environment, out: *AnimationText) !?void {
    const item = ctx.next() orelse return null;
    switch (item.tag) {
        .token_ident => {
            const location = item.index.location(ctx.ast);
            const Reserved = enum { none, reserved };
            if (ctx.source_code.mapIdentifierValue(location, Reserved, &.{
                .{ "none", .none },
                .{ "initial", .reserved },
                .{ "inherit", .reserved },
                .{ "unset", .reserved },
                .{ "revert", .reserved },
                .{ "revert-layer", .reserved },
                .{ "default", .reserved },
            })) |reserved| switch (reserved) {
                .none => {
                    try out.appendSlice(env.allocator, "none");
                    return;
                },
                .reserved => {
                    ctx.resetPoint(item.index);
                    return null;
                },
            };
            const name = try ctx.source_code.copyIdentifier(location, .{ .allocator = env.allocator });
            defer env.allocator.free(name);
            try out.appendSlice(env.allocator, name);
        },
        .token_string => {
            const name = try ctx.source_code.copyString(item.index.location(ctx.ast), .{ .allocator = env.allocator });
            defer env.allocator.free(name);
            // A string names the keyframes as an identifier would; only names an
            // identifier cannot spell stay quoted.
            const plain = name.len > 0 and !std.ascii.eqlIgnoreCase(name, "none") and for (name) |ch| {
                if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_' or ch >= 0x80)) break false;
            } else !std.ascii.isDigit(name[0]);
            if (plain) {
                try out.appendSlice(env.allocator, name);
            } else {
                try out.append(env.allocator, '"');
                for (name) |ch| {
                    if (ch == '"' or ch == '\\') try out.append(env.allocator, '\\');
                    try out.append(env.allocator, ch);
                }
                try out.append(env.allocator, '"');
            }
        },
        else => {
            ctx.resetPoint(item.index);
            return null;
        },
    }
}

fn animationKeyword(ctx: *Context, env: *Environment, out: *AnimationText, comptime names: []const []const u8) !?void {
    const item = ctx.next() orelse return null;
    if (item.tag == .token_ident) {
        inline for (names) |name| {
            if (ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), void, &.{.{ name, {} }}) != null) {
                try out.appendSlice(env.allocator, name);
                return;
            }
        }
    }
    ctx.resetPoint(item.index);
    return null;
}

const animation_directions: []const []const u8 = &.{ "normal", "reverse", "alternate-reverse", "alternate" };
const animation_fill_modes: []const []const u8 = &.{ "none", "forwards", "backwards", "both" };
const animation_play_states: []const []const u8 = &.{ "running", "paused" };

/// One item of the list of the longhand `part`, serialized onto `out`.
fn animationComponent(ctx: *Context, env: *Environment, out: *AnimationText, comptime part: AnimationPart) !?void {
    switch (part) {
        .name => return animationNameValue(ctx, env, out),
        .duration => {
            // A negative <time> is no duration; it stays for the delay (shorthands).
            const save = ctx.savePoint();
            const time = animationTime(ctx) orelse return null;
            if (time < 0) {
                ctx.resetPoint(save);
                return null;
            }
            try animationPutNumber(env, out, time);
            try out.append(env.allocator, 's');
        },
        .delay => {
            const time = animationTime(ctx) orelse return null;
            try animationPutNumber(env, out, time);
            try out.append(env.allocator, 's');
        },
        .timing_function => return animationEasing(ctx, env, out),
        .iteration_count => {
            if ((try animationKeyword(ctx, env, out, &.{"infinite"})) != null) return;
            const save = ctx.savePoint();
            const count = animationNumber(ctx) orelse return null;
            if (count < 0) {
                ctx.resetPoint(save);
                return null;
            }
            try animationPutNumber(env, out, count);
        },
        .direction => return animationKeyword(ctx, env, out, animation_directions),
        .fill_mode => return animationKeyword(ctx, env, out, animation_fill_modes),
        .play_state => return animationKeyword(ctx, env, out, animation_play_states),
    }
}

fn animationLonghand(ctx: *Context, declaration_index: Ast.Index, env: *Environment, comptime part: AnimationPart) !?values.types.AnimationValue {
    ctx.initDeclList(declaration_index) orelse return null;
    var out: AnimationText = .empty;
    defer out.deinit(env.allocator);
    var count: usize = 0;
    while (ctx.nextListItem()) |_| {
        if (count > 0) try out.appendSlice(env.allocator, ", ");
        (try animationComponent(ctx, env, &out, part)) orelse return null;
        ctx.endListItem() orelse return null;
        count += 1;
    }
    if (count == 0) return null;
    return try env.internAnimationValue(out.items);
}

pub fn @"animation-name"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"animation-name") {
    const value = (try animationLonghand(ctx, declaration_index, env, .name)) orelse return null;
    return .{ .animation = .{ .name = .{ .declared = value } } };
}

pub fn @"animation-duration"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"animation-duration") {
    const value = (try animationLonghand(ctx, declaration_index, env, .duration)) orelse return null;
    return .{ .animation = .{ .duration = .{ .declared = value } } };
}

pub fn @"animation-timing-function"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"animation-timing-function") {
    const value = (try animationLonghand(ctx, declaration_index, env, .timing_function)) orelse return null;
    return .{ .animation = .{ .timing_function = .{ .declared = value } } };
}

pub fn @"animation-delay"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"animation-delay") {
    const value = (try animationLonghand(ctx, declaration_index, env, .delay)) orelse return null;
    return .{ .animation = .{ .delay = .{ .declared = value } } };
}

pub fn @"animation-iteration-count"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"animation-iteration-count") {
    const value = (try animationLonghand(ctx, declaration_index, env, .iteration_count)) orelse return null;
    return .{ .animation = .{ .iteration_count = .{ .declared = value } } };
}

pub fn @"animation-direction"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"animation-direction") {
    const value = (try animationLonghand(ctx, declaration_index, env, .direction)) orelse return null;
    return .{ .animation = .{ .direction = .{ .declared = value } } };
}

pub fn @"animation-fill-mode"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"animation-fill-mode") {
    const value = (try animationLonghand(ctx, declaration_index, env, .fill_mode)) orelse return null;
    return .{ .animation = .{ .fill_mode = .{ .declared = value } } };
}

pub fn @"animation-play-state"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"animation-play-state") {
    const value = (try animationLonghand(ctx, declaration_index, env, .play_state)) orelse return null;
    return .{ .animation = .{ .play_state = .{ .declared = value } } };
}

// ---------------------------------------------------------------------------
// CSS Transitions 1 §2 and Transitions 2 §2.5: the transition-* properties, comma lists
// kept as their canonical serializations (as Chromium's computed values: times in
// seconds, the names of known properties in lower case). Not supported, so invalid as in
// `animation-*`: math functions in times, `linear()` easing.

const TransitionPart = enum { property, duration, timing_function, delay, behavior };

/// <single-transition-property> = all | <custom-ident>; `none` (alone) is written as
/// "none" and reported in `none_seen`. A CSS-wide keyword or `default` is not a
/// <custom-ident>. A name zss knows as a property is its canonical (lower-case) name;
/// any other is kept as written (it still holds its place in the list, §2.1).
fn transitionPropertyItem(ctx: *Context, env: *Environment, out: *AnimationText, none_seen: *bool) !?void {
    const item = ctx.next() orelse return null;
    if (item.tag != .token_ident) {
        ctx.resetPoint(item.index);
        return null;
    }
    const location = item.index.location(ctx.ast);
    const Reserved = enum { none, all, reserved };
    if (ctx.source_code.mapIdentifierValue(location, Reserved, &.{
        .{ "none", .none },
        .{ "all", .all },
        .{ "initial", .reserved },
        .{ "inherit", .reserved },
        .{ "unset", .reserved },
        .{ "revert", .reserved },
        .{ "revert-layer", .reserved },
        .{ "default", .reserved },
    })) |reserved| switch (reserved) {
        .none => {
            none_seen.* = true;
            try out.appendSlice(env.allocator, "none");
            return;
        },
        .all => {
            try out.appendSlice(env.allocator, "all");
            return;
        },
        .reserved => {
            ctx.resetPoint(item.index);
            return null;
        },
    };
    if (ctx.source_code.mapIdentifierEnum(location, zss.property.Property)) |property| {
        try out.appendSlice(env.allocator, @tagName(property));
        return;
    }
    const name = try ctx.source_code.copyIdentifier(location, .{ .allocator = env.allocator });
    defer env.allocator.free(name);
    try out.appendSlice(env.allocator, name);
}

const transition_behaviors: []const []const u8 = &.{ "normal", "allow-discrete" };

/// One item of the list of the longhand `part` (not `property`), serialized onto `out`.
fn transitionComponent(ctx: *Context, env: *Environment, out: *AnimationText, comptime part: TransitionPart) !?void {
    switch (part) {
        .property => unreachable,
        .duration => return animationComponent(ctx, env, out, .duration),
        .delay => return animationComponent(ctx, env, out, .delay),
        .timing_function => return animationComponent(ctx, env, out, .timing_function),
        .behavior => return animationKeyword(ctx, env, out, transition_behaviors),
    }
}

fn transitionLonghand(ctx: *Context, declaration_index: Ast.Index, env: *Environment, comptime part: TransitionPart) !?values.types.AnimationValue {
    ctx.initDeclList(declaration_index) orelse return null;
    env.transitions_declared = true;
    var out: AnimationText = .empty;
    defer out.deinit(env.allocator);
    var count: usize = 0;
    var none_seen = false;
    while (ctx.nextListItem()) |_| {
        if (count > 0) try out.appendSlice(env.allocator, ", ");
        if (part == .property) {
            (try transitionPropertyItem(ctx, env, &out, &none_seen)) orelse return null;
        } else {
            (try transitionComponent(ctx, env, &out, part)) orelse return null;
        }
        ctx.endListItem() orelse return null;
        count += 1;
    }
    if (count == 0) return null;
    // `none` is valid only as the whole list (§2.1).
    if (none_seen and count > 1) return null;
    return try env.internAnimationValue(out.items);
}

pub fn @"transition-property"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"transition-property") {
    const value = (try transitionLonghand(ctx, declaration_index, env, .property)) orelse return null;
    return .{ .transition = .{ .property = .{ .declared = value } } };
}

pub fn @"transition-duration"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"transition-duration") {
    const value = (try transitionLonghand(ctx, declaration_index, env, .duration)) orelse return null;
    return .{ .transition = .{ .duration = .{ .declared = value } } };
}

pub fn @"transition-timing-function"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"transition-timing-function") {
    const value = (try transitionLonghand(ctx, declaration_index, env, .timing_function)) orelse return null;
    return .{ .transition = .{ .timing_function = .{ .declared = value } } };
}

pub fn @"transition-delay"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"transition-delay") {
    const value = (try transitionLonghand(ctx, declaration_index, env, .delay)) orelse return null;
    return .{ .transition = .{ .delay = .{ .declared = value } } };
}

pub fn @"transition-behavior"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"transition-behavior") {
    const value = (try transitionLonghand(ctx, declaration_index, env, .behavior)) orelse return null;
    return .{ .transition = .{ .behavior = .{ .declared = value } } };
}

/// The `transition` shorthand (CSS Transitions 1 §2.5, Transitions 2 §2.6):
/// <single-transition># with <single-transition> = [ none | <single-transition-property> ]
/// || <time> || <easing-function> || <time> || <transition-behavior-value>. The first
/// <time> is the duration, the second the delay; `none` in a list of more than one item
/// makes the declaration invalid. Every longhand is set: those not given take their
/// initial values.
pub fn transition(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.transition) {
    ctx.initDeclList(declaration_index) orelse return null;
    env.transitions_declared = true;
    const parts = comptime std.enums.values(TransitionPart);
    var lists: [parts.len]AnimationText = @splat(.empty);
    defer for (&lists) |*list| list.deinit(env.allocator);
    const initial_texts = values.groups.Transition.initial_texts;

    var count: usize = 0;
    var none_seen = false;
    while (ctx.nextListItem()) |_| {
        var item: [parts.len]AnimationText = @splat(.empty);
        defer for (&item) |*text| text.deinit(env.allocator);
        var seen: [parts.len]bool = @splat(false);
        var any = false;
        // Each round takes one component; times fill the duration, then the delay.
        const part_order = [_]TransitionPart{ .duration, .delay, .timing_function, .behavior, .property };
        round: while (!ctx.empty()) {
            inline for (part_order) |part| {
                const i = @intFromEnum(part);
                if (!seen[i]) {
                    const got = if (part == .property)
                        try transitionPropertyItem(ctx, env, &item[i], &none_seen)
                    else
                        try transitionComponent(ctx, env, &item[i], part);
                    if (got != null) {
                        seen[i] = true;
                        any = true;
                        continue :round;
                    }
                    item[i].clearRetainingCapacity();
                }
            }
            return null;
        }
        if (!any) return null;
        ctx.endListItem() orelse return null;
        inline for (parts) |part| {
            const i = @intFromEnum(part);
            if (count > 0) try lists[i].appendSlice(env.allocator, ", ");
            try lists[i].appendSlice(env.allocator, if (seen[i]) item[i].items else @field(initial_texts, @tagName(part)));
        }
        count += 1;
    }
    if (count == 0) return null;
    if (none_seen and count > 1) return null;
    var ids: [parts.len]values.types.AnimationValue = undefined;
    for (&ids, lists) |*id, list| id.* = try env.internAnimationValue(list.items);
    return .{ .transition = .{
        .property = .{ .declared = ids[@intFromEnum(TransitionPart.property)] },
        .duration = .{ .declared = ids[@intFromEnum(TransitionPart.duration)] },
        .timing_function = .{ .declared = ids[@intFromEnum(TransitionPart.timing_function)] },
        .delay = .{ .declared = ids[@intFromEnum(TransitionPart.delay)] },
        .behavior = .{ .declared = ids[@intFromEnum(TransitionPart.behavior)] },
    } };
}

/// The `animation` shorthand (CSS Animations 1 §4.9): <single-animation>#, with
/// <single-animation> = <time> || <easing-function> || <time> ||
///   <single-animation-iteration-count> || <single-animation-direction> ||
///   <single-animation-fill-mode> || <single-animation-play-state> ||
///   [ none | <keyframes-name> ]
/// The first <time> is the duration, the second the delay; a keyword that is
/// valid for another longhand goes to that longhand, not to the name. Every
/// longhand is set: those not given take their initial values.
pub fn animation(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.animation) {
    ctx.initDeclList(declaration_index) orelse return null;
    const parts = comptime std.enums.values(AnimationPart);
    var lists: [parts.len]AnimationText = @splat(.empty);
    defer for (&lists) |*list| list.deinit(env.allocator);
    const initial_texts = values.groups.Animation.initial_texts;

    var count: usize = 0;
    while (ctx.nextListItem()) |_| {
        var item: [parts.len]AnimationText = @splat(.empty);
        defer for (&item) |*text| text.deinit(env.allocator);
        var seen: [parts.len]bool = @splat(false);
        var any = false;
        // Each round takes one component: the longhands in the order that
        // settles the ambiguities (times: duration then delay; the name last).
        const part_order = [_]AnimationPart{ .duration, .delay, .timing_function, .iteration_count, .direction, .fill_mode, .play_state, .name };
        round: while (!ctx.empty()) {
            inline for (part_order) |part| {
                const i = @intFromEnum(part);
                if (!seen[i]) {
                    if ((try animationComponent(ctx, env, &item[i], part)) != null) {
                        seen[i] = true;
                        any = true;
                        continue :round;
                    }
                    item[i].clearRetainingCapacity();
                }
            }
            return null;
        }
        if (!any) return null;
        ctx.endListItem() orelse return null;
        inline for (parts) |part| {
            const i = @intFromEnum(part);
            if (count > 0) try lists[i].appendSlice(env.allocator, ", ");
            try lists[i].appendSlice(env.allocator, if (seen[i]) item[i].items else @field(initial_texts, @tagName(part)));
        }
        count += 1;
    }
    if (count == 0) return null;
    var ids: [parts.len]values.types.AnimationValue = undefined;
    for (&ids, lists) |*id, list| id.* = try env.internAnimationValue(list.items);
    return .{ .animation = .{
        .name = .{ .declared = ids[@intFromEnum(AnimationPart.name)] },
        .duration = .{ .declared = ids[@intFromEnum(AnimationPart.duration)] },
        .timing_function = .{ .declared = ids[@intFromEnum(AnimationPart.timing_function)] },
        .delay = .{ .declared = ids[@intFromEnum(AnimationPart.delay)] },
        .iteration_count = .{ .declared = ids[@intFromEnum(AnimationPart.iteration_count)] },
        .direction = .{ .declared = ids[@intFromEnum(AnimationPart.direction)] },
        .fill_mode = .{ .declared = ids[@intFromEnum(AnimationPart.fill_mode)] },
        .play_state = .{ .declared = ids[@intFromEnum(AnimationPart.play_state)] },
    } };
}

// --- CSS Backgrounds 3 §6.1 ---

// --- CSS Text Decoration 3 §4 ---

pub fn @"text-shadow"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"text-shadow") {
    const value = (try values.parse.shadowList(ctx, declaration_index, env, .text)) orelse return null;
    return .{ .text_shadow = .{ .text_shadow = .{ .declared = value } } };
}

pub fn @"box-shadow"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"box-shadow") {
    const value = (try values.parse.boxShadow(ctx, declaration_index, env)) orelse return null;
    return .{ .box_shadow = .{ .box_shadow = .{ .declared = value } } };
}

// --- CSS Transforms 1 / 2 ---

pub fn transform(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.transform) {
    ctx.initDecl(declaration_index);
    const value = (try values.parse.transform(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .transform = .{ .transform = .{ .declared = value } } };
}

pub fn translate(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.translate) {
    ctx.initDecl(declaration_index);
    const value = values.parse.translate(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .transform = .{ .translate = .{ .declared = value } } };
}

pub fn rotate(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.rotate) {
    ctx.initDecl(declaration_index);
    const value = values.parse.rotate(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .transform = .{ .rotate = .{ .declared = value } } };
}

pub fn scale(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.scale) {
    ctx.initDecl(declaration_index);
    const value = values.parse.scale(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .transform = .{ .scale = .{ .declared = value } } };
}

pub fn @"transform-origin"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"transform-origin") {
    ctx.initDecl(declaration_index);
    const value = values.parse.transformOrigin(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .transform = .{ .origin = .{ .declared = value } } };
}

/// CSS Images 3 §5.5: `fill | contain | cover | none | scale-down`.
pub fn @"object-fit"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"object-fit") {
    ctx.initDecl(declaration_index);
    const value = values.parse.keyword(ctx, types.ObjectFit, &.{
        .{ "fill", .fill },
        .{ "contain", .contain },
        .{ "cover", .cover },
        .{ "none", .none },
        .{ "scale-down", .scale_down },
    }) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .object = .{ .fit = .{ .declared = value } } };
}

/// CSS Images 3 §5.6: `<position>` (CSS Values 4 §8.3, no three-value form).
pub fn @"object-position"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"object-position") {
    ctx.initDecl(declaration_index);
    const value = values.parse.background.maskPosition(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .object = .{ .position_x = .{ .declared = value.x }, .position_y = .{ .declared = value.y } } };
}

/// CSS Filter Effects 1 §5 `filter` (`values.parse.filter`).
pub fn filter(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.filter) {
    ctx.initDecl(declaration_index);
    const value = (try values.parse.filter(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .filter = .{ .filter = .{ .declared = value } } };
}

/// CSS Masking 1 §5.1 `clip-path` (`values.parse.clipPath`).
pub fn @"clip-path"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"clip-path") {
    ctx.initDecl(declaration_index);
    const value = (try values.parse.clipPath(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .clip_path = .{ .clip_path = .{ .declared = value } } };
}
/// Chromium's alias of `clip-path`.
pub fn @"-webkit-clip-path"(ctx: *Context, declaration_index: Ast.Index, env: *Environment) !?ReturnType(.@"-webkit-clip-path") {
    ctx.initDecl(declaration_index);
    const value = (try values.parse.clipPath(ctx, env)) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .clip_path = .{ .clip_path = .{ .declared = value } } };
}

pub fn @"transform-box"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"transform-box") {
    ctx.initDecl(declaration_index);
    const value = values.parse.transformBox(ctx) orelse return null;
    if (!ctx.empty()) return null;
    return .{ .transform = .{ .box = .{ .declared = value } } };
}

// CSS Multi-column 1 §3–§7 and CSS Fragmentation 3 §3.

pub fn @"column-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-width") {
    return .{ .multicol = .{ .column_width = single(ctx, declaration_index, types.ColumnWidth, values.parse.columnWidth) orelse return null } };
}
pub fn @"column-count"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-count") {
    return .{ .multicol = .{ .column_count = single(ctx, declaration_index, types.ColumnCount, values.parse.columnCount) orelse return null } };
}
/// §3.3 `columns: <'column-width'> || <'column-count'>`: an `auto` fills either slot
/// (`auto auto`, `auto 3`); an omitted longhand is `auto`.
pub fn columns(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.columns) {
    ctx.initDecl(declaration_index);
    var column_width: ?types.ColumnWidth = null;
    var column_count: ?types.ColumnCount = null;
    var n: u8 = 0;
    while (!ctx.empty()) : (n += 1) {
        if (n == 2) return null;
        if (values.parse.keyword(ctx, enum { auto }, &.{.{ "auto", .auto }}) != null) continue;
        if (column_width == null) if (values.parse.columnWidth(ctx)) |v| {
            column_width = v;
            continue;
        };
        if (column_count == null) if (values.parse.columnCount(ctx)) |v| {
            column_count = v;
            continue;
        };
        return null;
    }
    if (n == 0) return null;
    return .{ .multicol = .{
        .column_width = .{ .declared = column_width orelse .auto },
        .column_count = .{ .declared = column_count orelse .auto },
    } };
}
pub fn @"column-fill"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-fill") {
    return .{ .multicol = .{ .column_fill = single(ctx, declaration_index, types.ColumnFill, values.parse.columnFill) orelse return null } };
}
pub fn @"column-span"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-span") {
    return .{ .multicol = .{ .column_span = single(ctx, declaration_index, types.ColumnSpan, values.parse.columnSpan) orelse return null } };
}
pub fn @"column-rule-color"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-rule-color") {
    return .{ .multicol = .{ .rule_color = single(ctx, declaration_index, types.Color, values.parse.color) orelse return null } };
}
pub fn @"column-rule-style"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-rule-style") {
    return .{ .multicol = .{ .rule_style = single(ctx, declaration_index, types.BorderStyle, values.parse.borderStyle) orelse return null } };
}
pub fn @"column-rule-width"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-rule-width") {
    return .{ .multicol = .{ .rule_width = single(ctx, declaration_index, types.BorderWidth, values.parse.columnRuleWidth) orelse return null } };
}
/// §4.4 `column-rule: <'column-rule-width'> || <'column-rule-style'> || <'column-rule-color'>`;
/// an omitted longhand is reset to its initial value.
pub fn @"column-rule"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"column-rule") {
    ctx.initDecl(declaration_index);
    var style: ?types.BorderStyle = null;
    var line_width: ?types.BorderWidth = null;
    var color_value: ?types.Color = null;
    while (!ctx.empty()) {
        if (line_width == null) if (values.parse.columnRuleWidth(ctx)) |v| {
            line_width = v;
            continue;
        };
        if (style == null) if (values.parse.borderStyle(ctx)) |v| {
            style = v;
            continue;
        };
        if (color_value == null) if (values.parse.color(ctx)) |v| {
            color_value = v;
            continue;
        };
        return null;
    }
    if (style == null and line_width == null and color_value == null) return null;
    return .{ .multicol = .{
        .rule_width = .{ .declared = line_width orelse .medium },
        .rule_style = .{ .declared = style orelse .none },
        .rule_color = .{ .declared = color_value orelse .current_color },
    } };
}
pub fn @"break-before"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"break-before") {
    return .{ .multicol = .{ .break_before = single(ctx, declaration_index, types.BreakBetween, values.parse.breakBetween) orelse return null } };
}
pub fn @"break-after"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"break-after") {
    return .{ .multicol = .{ .break_after = single(ctx, declaration_index, types.BreakBetween, values.parse.breakBetween) orelse return null } };
}
pub fn @"break-inside"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"break-inside") {
    return .{ .multicol = .{ .break_inside = single(ctx, declaration_index, types.BreakInside, values.parse.breakInside) orelse return null } };
}
pub fn @"page-break-before"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"page-break-before") {
    return .{ .multicol = .{ .break_before = single(ctx, declaration_index, types.BreakBetween, values.parse.pageBreakBetween) orelse return null } };
}
pub fn @"page-break-after"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"page-break-after") {
    return .{ .multicol = .{ .break_after = single(ctx, declaration_index, types.BreakBetween, values.parse.pageBreakBetween) orelse return null } };
}
pub fn @"page-break-inside"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"page-break-inside") {
    return .{ .multicol = .{ .break_inside = single(ctx, declaration_index, types.BreakInside, values.parse.pageBreakInside) orelse return null } };
}
pub fn @"-webkit-column-break-before"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-column-break-before") {
    return .{ .multicol = .{ .break_before = single(ctx, declaration_index, types.BreakBetween, values.parse.webkitColumnBreakBetween) orelse return null } };
}
pub fn @"-webkit-column-break-after"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-column-break-after") {
    return .{ .multicol = .{ .break_after = single(ctx, declaration_index, types.BreakBetween, values.parse.webkitColumnBreakBetween) orelse return null } };
}
pub fn @"-webkit-column-break-inside"(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.@"-webkit-column-break-inside") {
    return .{ .multicol = .{ .break_inside = single(ctx, declaration_index, types.BreakInside, values.parse.webkitColumnBreakInside) orelse return null } };
}
pub fn orphans(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.orphans) {
    return .{ .font = .{ .orphans = single(ctx, declaration_index, types.LineCount, values.parse.lineCount) orelse return null } };
}
pub fn widows(ctx: *Context, declaration_index: Ast.Index) ?ReturnType(.widows) {
    return .{ .font = .{ .widows = single(ctx, declaration_index, types.LineCount, values.parse.lineCount) orelse return null } };
}
