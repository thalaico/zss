//! The `font-variant` longhands and shorthand (CSS Fonts 4 §6.4–§6.11): one parser
//! of the value parts, which the longhands run for their own group and the shorthand
//! for all of them. Each `||` part is taken at most once; `normal` and `none` stand
//! alone. Not done: `font-variant-emoji` (§6.11's `text | emoji | unicode` are not
//! taken: the shorthand with one of them is invalid here, as the longhand is unknown).
const std = @import("std");

const zss = @import("../../zss.zig");
const values = zss.values;
const types = values.types;
const Context = values.parse.Context;
const Environment = zss.Environment;

pub const Group = enum { ligatures, position, caps, numeric, alternates, east_asian };
pub const Groups = std.EnumSet(Group);

/// The parts read so far.
pub const State = struct {
    ligatures: types.FontVariantLigatures = .normal,
    position: ?types.FontVariantPosition = null,
    caps: ?types.FontVariantCaps = null,
    numeric: types.FontVariantNumeric = .normal,
    east_asian: types.FontVariantEastAsian = .normal,
    alternates: Alternates = .{},
    /// Some part was read.
    any: bool = false,

    /// The names of the alternates' functions, in `allocator` (the caller frees them
    /// with `deinit`; the interned value has its own copies).
    pub const Alternates = struct {
        stylistic: ?[]const u8 = null,
        historical_forms: bool = false,
        styleset: std.ArrayListUnmanaged([]const u8) = .empty,
        character_variant: std.ArrayListUnmanaged([]const u8) = .empty,
        swash: ?[]const u8 = null,
        ornaments: ?[]const u8 = null,
        annotation: ?[]const u8 = null,

        fn isNormal(a: Alternates) bool {
            return a.stylistic == null and !a.historical_forms and a.styleset.items.len == 0 and a.character_variant.items.len == 0 and
                a.swash == null and a.ornaments == null and a.annotation == null;
        }
    };

    pub fn deinit(state: *State, allocator: std.mem.Allocator) void {
        const a = &state.alternates;
        inline for (.{ "stylistic", "swash", "ornaments", "annotation" }) |f| if (@field(a, f)) |n| allocator.free(n);
        for (a.styleset.items) |n| allocator.free(n);
        for (a.character_variant.items) |n| allocator.free(n);
        a.styleset.deinit(allocator);
        a.character_variant.deinit(allocator);
    }

    /// The computed `font-variant-alternates` (interned).
    pub fn alternatesValue(state: *const State, env: *Environment) !types.FontVariantAlternates {
        const a = state.alternates;
        if (a.isNormal()) return .normal;
        return .{ .list = try env.internAlternates(.{
            .stylistic = a.stylistic,
            .historical_forms = a.historical_forms,
            .styleset = a.styleset.items,
            .character_variant = a.character_variant.items,
            .swash = a.swash,
            .ornaments = a.ornaments,
            .annotation = a.annotation,
        }) };
    }
};

/// Read every part of `groups` up to the end of the declaration. False: a part is
/// not of `groups`, is repeated, or is malformed.
pub fn parts(ctx: *Context, state: *State, groups: Groups, allocator: std.mem.Allocator) !bool {
    while (!ctx.empty()) {
        if (!try part(ctx, state, groups, allocator)) return false;
        state.any = true;
    }
    return state.any;
}

const Keyword = enum {
    common_ligatures,
    no_common_ligatures,
    discretionary_ligatures,
    no_discretionary_ligatures,
    historical_ligatures,
    no_historical_ligatures,
    contextual,
    no_contextual,
    sub,
    super,
    small_caps,
    all_small_caps,
    petite_caps,
    all_petite_caps,
    unicase,
    titling_caps,
    lining_nums,
    oldstyle_nums,
    proportional_nums,
    tabular_nums,
    diagonal_fractions,
    stacked_fractions,
    ordinal,
    slashed_zero,
    jis78,
    jis83,
    jis90,
    jis04,
    simplified,
    traditional,
    full_width,
    proportional_width,
    ruby,
    historical_forms,
};

const keywords = blk: {
    const fields = @typeInfo(Keyword).@"enum".fields;
    var kvs: [fields.len]zss.syntax.SourceCode.KV(Keyword) = undefined;
    for (fields, 0..) |f, i| {
        var name: [f.name.len]u8 = undefined;
        for (f.name, 0..) |c, j| name[j] = if (c == '_') '-' else c;
        const final = name;
        kvs[i] = .{ &final, @enumFromInt(f.value) };
    }
    break :blk kvs;
};

fn groupOf(k: Keyword) Group {
    return switch (k) {
        .common_ligatures, .no_common_ligatures, .discretionary_ligatures, .no_discretionary_ligatures, .historical_ligatures, .no_historical_ligatures, .contextual, .no_contextual => .ligatures,
        .sub, .super => .position,
        .small_caps, .all_small_caps, .petite_caps, .all_petite_caps, .unicase, .titling_caps => .caps,
        .lining_nums, .oldstyle_nums, .proportional_nums, .tabular_nums, .diagonal_fractions, .stacked_fractions, .ordinal, .slashed_zero => .numeric,
        .jis78, .jis83, .jis90, .jis04, .simplified, .traditional, .full_width, .proportional_width, .ruby => .east_asian,
        .historical_forms => .alternates,
    };
}

/// Set `field` (unset or a default) to `value`; false if it was already set.
fn once(field: anytype, unset: @TypeOf(field.*), value: @TypeOf(field.*)) bool {
    if (field.* != unset) return false;
    field.* = value;
    return true;
}

fn part(ctx: *Context, state: *State, groups: Groups, allocator: std.mem.Allocator) !bool {
    if (values.parse.keyword(ctx, Keyword, &keywords)) |k| {
        if (!groups.contains(groupOf(k))) return false;
        const l = &state.ligatures;
        const n = &state.numeric;
        const e = &state.east_asian;
        return switch (k) {
            .common_ligatures => once(&l.common, .unset, .on),
            .no_common_ligatures => once(&l.common, .unset, .off),
            .discretionary_ligatures => once(&l.discretionary, .unset, .on),
            .no_discretionary_ligatures => once(&l.discretionary, .unset, .off),
            .historical_ligatures => once(&l.historical, .unset, .on),
            .no_historical_ligatures => once(&l.historical, .unset, .off),
            .contextual => once(&l.contextual, .unset, .on),
            .no_contextual => once(&l.contextual, .unset, .off),
            .sub => once(&state.position, null, .sub),
            .super => once(&state.position, null, .super),
            .small_caps => once(&state.caps, null, .small_caps),
            .all_small_caps => once(&state.caps, null, .all_small_caps),
            .petite_caps => once(&state.caps, null, .petite_caps),
            .all_petite_caps => once(&state.caps, null, .all_petite_caps),
            .unicase => once(&state.caps, null, .unicase),
            .titling_caps => once(&state.caps, null, .titling_caps),
            .lining_nums => once(&n.figure, .normal, .lining),
            .oldstyle_nums => once(&n.figure, .normal, .oldstyle),
            .proportional_nums => once(&n.spacing, .normal, .proportional),
            .tabular_nums => once(&n.spacing, .normal, .tabular),
            .diagonal_fractions => once(&n.fraction, .normal, .diagonal),
            .stacked_fractions => once(&n.fraction, .normal, .stacked),
            .ordinal => once(&n.ordinal, false, true),
            .slashed_zero => once(&n.slashed_zero, false, true),
            .jis78 => once(&e.variant, .normal, .jis78),
            .jis83 => once(&e.variant, .normal, .jis83),
            .jis90 => once(&e.variant, .normal, .jis90),
            .jis04 => once(&e.variant, .normal, .jis04),
            .simplified => once(&e.variant, .normal, .simplified),
            .traditional => once(&e.variant, .normal, .traditional),
            .full_width => once(&e.width, .normal, .full_width),
            .proportional_width => once(&e.width, .normal, .proportional_width),
            .ruby => once(&e.ruby, false, true),
            .historical_forms => once(&state.alternates.historical_forms, false, true),
        };
    }
    if (!groups.contains(.alternates)) return false;
    return alternatesFunction(ctx, &state.alternates, allocator);
}

/// stylistic( <ident> ) | styleset( <ident># ) | character-variant( <ident># ) |
/// swash( <ident> ) | ornaments( <ident> ) | annotation( <ident> ) (§6.8).
fn alternatesFunction(ctx: *Context, a: *State.Alternates, allocator: std.mem.Allocator) !bool {
    const item = ctx.next() orelse return false;
    if (item.tag != .function) return false;
    const Function = enum { stylistic, styleset, character_variant, swash, ornaments, annotation };
    const function = ctx.source_code.mapIdentifierValue(item.index.location(ctx.ast), Function, &.{
        .{ "stylistic", .stylistic },     .{ "styleset", .styleset }, .{ "character-variant", .character_variant },
        .{ "swash", .swash },             .{ "ornaments", .ornaments }, .{ "annotation", .annotation },
    }) orelse return false;
    const state = ctx.enterSequence(item.index);
    defer ctx.resetState(state);
    switch (function) {
        inline .stylistic, .swash, .ornaments, .annotation => |f| {
            const slot = &@field(a, @tagName(f));
            if (slot.* != null) return false;
            const name = values.parse.identifier(ctx) orelse return false;
            if (!ctx.empty()) return false;
            slot.* = try ctx.source_code.copyIdentifier(name, .{ .allocator = allocator });
            return true;
        },
        inline .styleset, .character_variant => |f| {
            const list = &@field(a, @tagName(f));
            if (list.items.len != 0) return false;
            while (true) {
                const name = values.parse.identifier(ctx) orelse return false;
                try list.append(allocator, try ctx.source_code.copyIdentifier(name, .{ .allocator = allocator }));
                const sep = ctx.next() orelse return true;
                if (sep.tag != .token_comma) return false;
            }
        },
    }
}
