//! `@font-feature-values` (CSS Fonts 4 §6.9): the rules' prelude and feature value
//! blocks parsed into one table for the document — (family name, feature block type,
//! declaration name) to the declaration's integers, the last definition in document
//! order winning (§6.9.1) — and `font-variant-alternates` resolved against it for a
//! family (§6.8, §6.9.2), as OpenType features.
//!
//! Matching: family names ASCII case-insensitively (as font family names; Chromium,
//! measured, quoted or not), declaration names case-sensitively (§6.9.1). A generic
//! family in the prelude makes the rule invalid; the rule applies at the top level and
//! inside `@media`, `@supports` and `@layer`, not nested in a style rule (Chromium).
//! The `font-display` descriptor of the block is accepted and has no effect (it is for
//! fonts loaded by the rule's families, which zss loads by their `@font-face` rules
//! alone; Chromium drops the whole rule when it is present: spec over Chromium).
const std = @import("std");
const zss = @import("zss.zig");
const types = zss.values.types;
const Ast = zss.syntax.Ast;
const SourceCode = zss.syntax.SourceCode;
const Allocator = std.mem.Allocator;

pub const Table = struct {
    arena: std.heap.ArenaAllocator.State = .{},
    /// Key: the ASCII-lowercased family name, a 0 byte, the block type, the name.
    entries: std.StringHashMapUnmanaged([]const u32) = .empty,

    pub fn deinit(t: *Table, allocator: Allocator) void {
        t.entries.deinit(allocator);
        t.arena.promote(allocator).deinit();
        t.* = .{};
    }

    fn key(buf: *std.ArrayListUnmanaged(u8), allocator: Allocator, family: []const u8, kind: types.FeatureValueType, name: []const u8) ![]const u8 {
        buf.clearRetainingCapacity();
        for (family) |c| try buf.append(allocator, std.ascii.toLower(c));
        try buf.append(allocator, 0);
        try buf.append(allocator, @intFromEnum(kind));
        try buf.appendSlice(allocator, name);
        return buf.items;
    }

    /// Define `name` in the `kind` block of `family` (a later definition replaces it).
    pub fn put(t: *Table, allocator: Allocator, family: []const u8, kind: types.FeatureValueType, name: []const u8, values: []const u32) !void {
        var arena = t.arena.promote(allocator);
        defer t.arena = arena.state;
        var buf: std.ArrayListUnmanaged(u8) = .empty;
        defer buf.deinit(allocator);
        const k = try key(&buf, allocator, family, kind, name);
        const gop = try t.entries.getOrPut(allocator, k);
        if (!gop.found_existing) gop.key_ptr.* = try arena.allocator().dupe(u8, k);
        gop.value_ptr.* = try arena.allocator().dupe(u32, values);
    }

    pub fn get(t: *const Table, family: []const u8, kind: types.FeatureValueType, name: []const u8) ?[]const u32 {
        var buf: [256]u8 = undefined;
        if (family.len + name.len + 2 > buf.len) return null;
        for (family, 0..) |c, i| buf[i] = std.ascii.toLower(c);
        buf[family.len] = 0;
        buf[family.len + 1] = @intFromEnum(kind);
        @memcpy(buf[family.len + 2 ..][0..name.len], name);
        return t.entries.get(buf[0 .. family.len + 2 + name.len]);
    }

    /// Whether the table has anything for `family`.
    pub fn isEmpty(t: *const Table) bool {
        return t.entries.count() == 0;
    }
};

/// `font-variant-alternates` resolved for `family` (null: a generic family or the
/// system fallback face, which take no named values, §6.8) as OpenType features, in
/// §6.8's order: swash (swsh and cswh), ornaments (ornm), annotation (nalt), stylistic
/// (salt), the style sets (ssNN), the character variants (cvNN), historical forms
/// (hist). A name not defined for the family or block, and an index of 0 or above 99
/// for a numbered feature, enable nothing (§6.9.2).
pub fn resolve(table: ?*const Table, alternates: *const types.Alternates, family: ?[]const u8, out: *std.ArrayListUnmanaged(types.Feature), allocator: Allocator) !void {
    const lookup = struct {
        fn f(t: ?*const Table, fam: ?[]const u8, kind: types.FeatureValueType, name: []const u8) ?[]const u32 {
            const tt = t orelse return null;
            return tt.get(fam orelse return null, kind, name);
        }
    }.f;
    inline for (.{
        .{ "swash", types.FeatureValueType.swash, [_][4]u8{ "swsh".*, "cswh".* } },
        .{ "ornaments", types.FeatureValueType.ornaments, [_][4]u8{"ornm".*} },
        .{ "annotation", types.FeatureValueType.annotation, [_][4]u8{"nalt".*} },
        .{ "stylistic", types.FeatureValueType.stylistic, [_][4]u8{"salt".*} },
    }) |entry| {
        if (@field(alternates, entry[0])) |name| if (lookup(table, family, entry[1], name)) |v| if (v.len == 1) {
            for (entry[2]) |tag| try out.append(allocator, .{ .tag = tag, .value = v[0] });
        };
    }
    for (alternates.styleset) |name| if (lookup(table, family, .styleset, name)) |v| {
        for (v) |n| if (n >= 1 and n <= 99) try out.append(allocator, .{ .tag = numbered('s', 's', n), .value = 1 });
    };
    for (alternates.character_variant) |name| if (lookup(table, family, .character_variant, name)) |v| {
        if (v.len >= 1 and v.len <= 2 and v[0] >= 1 and v[0] <= 99)
            try out.append(allocator, .{ .tag = numbered('c', 'v', v[0]), .value = if (v.len == 2) v[1] else 1 });
    };
    if (alternates.historical_forms) try out.append(allocator, .{ .tag = "hist".*, .value = 1 });
}

fn numbered(a: u8, b: u8, n: u32) [4]u8 {
    return .{ a, b, '0' + @as(u8, @intCast(n / 10)), '0' + @as(u8, @intCast(n % 10)) };
}

const generic_families = [_][]const u8{
    "serif", "sans-serif", "cursive", "fantasy", "monospace", "system-ui", "emoji", "math", "fangsong",
    "ui-serif", "ui-sans-serif", "ui-monospace", "ui-rounded",
    // CSS-wide keywords are not <custom-ident>s either.
    "initial", "inherit", "unset", "default", "revert", "revert-layer",
};

/// Add the definitions of the `@font-feature-values` rule `at_rule_index` to `table`.
/// An invalid prelude leaves the table as it was (§6.9.1).
pub fn addRule(table: *Table, allocator: Allocator, ast: Ast, source_code: SourceCode, env: *zss.Environment, at_rule_index: Ast.Index) !void {
    var children = at_rule_index.children(ast);
    var families: std.ArrayListUnmanaged([]const u8) = .empty;
    defer {
        for (families.items) |f| allocator.free(f);
        families.deinit(allocator);
    }
    // The prelude: <family-name>#, a <family-name> a string or identifiers.
    var name: std.ArrayListUnmanaged(u8) = .empty;
    defer name.deinit(allocator);
    var idents: usize = 0;
    var have_string = false;
    var block: ?Ast.Index = null;
    while (children.nextSkipSpaces(ast)) |child| {
        switch (child.tag(ast)) {
            .simple_block_curly => {
                block = child;
                break;
            },
            .token_ident => {
                if (have_string) return;
                if (idents != 0) try name.append(allocator, ' ');
                const text = try source_code.copyIdentifier(child.location(ast), .{ .allocator = allocator });
                defer allocator.free(text);
                try name.appendSlice(allocator, text);
                idents += 1;
            },
            .token_string => {
                if (have_string or idents != 0) return;
                const text = try source_code.copyString(child.location(ast), .{ .allocator = allocator });
                defer allocator.free(text);
                try name.appendSlice(allocator, text);
                have_string = true;
            },
            .token_comma => {
                if (!try endFamily(&families, &name, allocator, idents, have_string)) return;
                idents = 0;
                have_string = false;
            },
            else => return,
        }
    }
    const body = block orelse return;
    if (!try endFamily(&families, &name, allocator, idents, have_string)) return;

    // The block: feature value blocks (`@styleset { ... }`), and descriptors.
    var contents = body.children(ast);
    while (contents.nextSkipSpaces(ast)) |item| {
        if (item.tag(ast) == .token_at_keyword) {
            const kind = blockType(source_code, item.location(ast));
            // The at-rule runs up to its block or a `;`.
            var inner: ?Ast.Index = null;
            while (contents.nextSkipSpaces(ast)) |next| {
                if (next.tag(ast) == .simple_block_curly) {
                    inner = next;
                    break;
                }
                if (next.tag(ast) == .token_semicolon) break;
            }
            const k = kind orelse continue;
            const decls = inner orelse continue;
            try addDeclarations(table, allocator, ast, source_code, env, families.items, k, decls);
            continue;
        }
        // A descriptor (`font-display`) or junk: skip to the next `;`, past any block.
        if (item.tag(ast) == .token_semicolon) continue;
        while (contents.nextSkipSpaces(ast)) |next| if (next.tag(ast) == .token_semicolon) break;
    }
}

fn endFamily(families: *std.ArrayListUnmanaged([]const u8), name: *std.ArrayListUnmanaged(u8), allocator: Allocator, idents: usize, have_string: bool) !bool {
    if (idents == 0 and !have_string) return false;
    if (idents == 1) for (generic_families) |g| if (std.ascii.eqlIgnoreCase(name.items, g)) return false;
    try families.append(allocator, try allocator.dupe(u8, name.items));
    name.clearRetainingCapacity();
    return true;
}

fn blockType(source_code: SourceCode, location: SourceCode.Location) ?types.FeatureValueType {
    // The location is the `@`; the name follows it.
    const at: SourceCode.Location = @enumFromInt(@intFromEnum(location) + 1);
    return source_code.mapIdentifierValue(at, types.FeatureValueType, &.{
        .{ "stylistic", .stylistic },         .{ "styleset", .styleset }, .{ "character-variant", .character_variant },
        .{ "swash", .swash },                 .{ "ornaments", .ornaments }, .{ "annotation", .annotation },
    });
}

/// The declarations `<ident> : <integer [0,∞]>+` of one feature value block; a
/// declaration with the wrong number of values for `kind`, a negative or non-integer
/// value or anything else in it is ignored (§6.9.1).
fn addDeclarations(table: *Table, allocator: Allocator, ast: Ast, source_code: SourceCode, env: *zss.Environment, families: []const []const u8, kind: types.FeatureValueType, block: Ast.Index) !void {
    var seq = block.children(ast);
    const end = seq.end;
    var ints: std.ArrayListUnmanaged(u32) = .empty;
    defer ints.deinit(allocator);
    while (true) {
        const first = seq.nextSkipSpaces(ast) orelse break;
        if (first.tag(ast) == .token_semicolon) continue;
        // The declaration runs to the next `;` or the end of the block.
        var colon: ?Ast.Index = null;
        var value_start: ?Ast.Index = null;
        var value_end: Ast.Index = end;
        var n: usize = 0;
        while (seq.nextKeepSpaces(ast)) |c| {
            const tag = c.tag(ast);
            if (tag == .token_semicolon) {
                value_end = c;
                break;
            }
            if (colon == null) {
                if (tag == .token_colon and n == 0) {
                    colon = c;
                    value_start = c.nextSibling(ast);
                    continue;
                }
                if (tag != .token_whitespace and tag != .token_comments) n += 1;
            }
        }
        if (first.tag(ast) != .token_ident or colon == null) continue;
        var ctx = zss.values.parse.Context.init(ast, source_code);
        ctx.env = env;
        ctx.initSequence(.{ .start = value_start.?, .end = value_end });
        ints.clearRetainingCapacity();
        var ok = true;
        while (!ctx.empty()) {
            const v = zss.values.parse.integerValue(&ctx) orelse {
                ok = false;
                break;
            };
            if (v < 0) {
                ok = false;
                break;
            }
            try ints.append(allocator, @intCast(v));
        }
        if (!ok or ints.items.len == 0) continue;
        const count_ok = switch (kind) {
            .stylistic, .swash, .ornaments, .annotation => ints.items.len == 1,
            .character_variant => ints.items.len <= 2,
            .styleset => true,
        };
        if (!count_ok) continue;
        const decl_name = try source_code.copyIdentifier(first.location(ast), .{ .allocator = allocator });
        defer allocator.free(decl_name);
        for (families) |family| try table.put(allocator, family, kind, decl_name, ints.items);
    }
}
