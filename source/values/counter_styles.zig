//! Counter styles (CSS Counter Styles 3): the predefined styles of §6 / §7 that a
//! stylesheet rule defines (`counter_style_table.zig`, generated from the spec's
//! normative rules) and the algorithms that turn a counter value into its
//! representation (§2.2, §3.1).
//!
//! Not done: `@counter-style` rules of the document and the `symbols()` function
//! (a name that is not predefined behaves as `decimal`, CSS Lists 3 §3.4); the
//! styles defined by an algorithm and not by a rule (§7.1.1.3 the Chinese styles,
//! §7.2 `ethiopic-numeric`): they are unknown names here, so `decimal`.

const std = @import("std");

pub const System = enum { cyclic, fixed, symbolic, alphabetic, numeric, additive };

pub const Tuple = struct { weight: u32, symbol: []const u8 };

/// A range bound; null is `infinite`.
pub const Range = struct { lo: ?i64, hi: ?i64 };

pub const Style = struct {
    name: []const u8,
    system: System,
    /// `fixed`: the value of the first symbol.
    first: i64 = 1,
    symbols: []const []const u8 = &.{},
    additive: []const Tuple = &.{},
    negative: [2][]const u8 = .{ "-", "" },
    prefix: []const u8 = "",
    suffix: []const u8 = ". ",
    /// Null: `auto` (§3.5: the system's natural range).
    range: ?[]const Range = null,
    pad: struct { length: u32 = 0, symbol: []const u8 = "" } = .{},
    fallback: []const u8 = "decimal",

    /// §3.5 `range: auto`.
    fn inRange(style: *const Style, value: i64) bool {
        if (style.range) |ranges| {
            for (ranges) |r| {
                if ((r.lo == null or value >= r.lo.?) and (r.hi == null or value <= r.hi.?)) return true;
            }
            return false;
        }
        return switch (style.system) {
            .cyclic, .numeric, .fixed => true,
            .alphabetic, .symbolic => value >= 1,
            .additive => value >= 0,
        };
    }

    /// §3.2: whether the system uses a negative sign.
    fn usesNegative(style: *const Style) bool {
        return switch (style.system) {
            .symbolic, .alphabetic, .numeric, .additive => true,
            .cyclic, .fixed => false,
        };
    }

    /// Lists 3 / Blink: disc, circle, square and the disclosure styles are drawn
    /// as shapes by a list marker (`ListMarker::RendersAsSymbolMarker`).
    pub fn isSymbolMarker(style: *const Style) bool {
        return std.mem.eql(u8, style.name, "disc") or std.mem.eql(u8, style.name, "circle") or
            std.mem.eql(u8, style.name, "square") or style.isDisclosure();
    }

    pub fn isDisclosure(style: *const Style) bool {
        return std.mem.eql(u8, style.name, "disclosure-open") or std.mem.eql(u8, style.name, "disclosure-closed");
    }
};

pub const table = @import("counter_style_table.zig").styles;

/// Names the predefined styles also go by (Counter Styles 3 §7.1 legacy names).
const aliases = std.StaticStringMap([]const u8).initComptime(.{
    .{ "japanese-informal", "japanese" },
    .{ "korean-hangul-formal", "korean-hangul" },
    .{ "korean-hanja-informal", "korean-hanja" },
});

const by_name = blk: {
    var entries: [table.len]struct { []const u8, u16 } = undefined;
    for (table, 0..) |s, i| entries[i] = .{ s.name, i };
    break :blk std.StaticStringMap(u16).initComptime(entries);
};

pub const decimal_index: u16 = by_name.get("decimal").?;

/// The predefined style a name refers to. Predefined names match ASCII
/// case-insensitively (§1: they are not author-definable, and serialize in
/// lowercase); null for a name that is not one.
pub fn lookup(name: []const u8) ?u16 {
    var buf: [32]u8 = undefined;
    if (name.len > buf.len) return null;
    const lower = std.ascii.lowerString(&buf, name);
    if (by_name.get(lower)) |i| return i;
    if (aliases.get(lower)) |target| return by_name.get(target);
    return null;
}

/// The style a name refers to; an unknown name behaves as `decimal` (§2.2 step 1,
/// Lists 3 §3.4).
pub fn styleFor(name: []const u8) *const Style {
    return &table[lookup(name) orelse decimal_index];
}

/// §2.2 "generate a counter representation" of `value` in `style`, without its
/// prefix and suffix, appended to `out`.
pub fn represent(out: *std.ArrayList(u8), allocator: std.mem.Allocator, style_in: *const Style, value: i64) !void {
    var style = style_in;
    // Step 2: outside the range, the fallback style (decimal ends the chain:
    // its range is everything).
    var hops: u8 = 0;
    while (!style.inRange(value) or !canRepresent(style, value)) : (hops += 1) {
        if (hops > 4) {
            style = &table[decimal_index];
            break;
        }
        style = styleFor(style.fallback);
    }
    const negative = value < 0 and style.usesNegative();
    const magnitude: u64 = if (negative) @abs(value) else @intCast(@max(value, 0));
    var body: std.ArrayList(u8) = .empty;
    defer body.deinit(allocator);
    switch (style.system) {
        .cyclic => {
            const n: i64 = @intCast(style.symbols.len);
            try body.appendSlice(allocator, style.symbols[@intCast(@mod(value - 1, n))]);
        },
        .fixed => {
            try body.appendSlice(allocator, style.symbols[@intCast(value - style.first)]);
        },
        .symbolic => {
            const n: u64 = style.symbols.len;
            const symbol = style.symbols[@intCast((magnitude - 1) % n)];
            const count = (magnitude + n - 1) / n;
            for (0..@intCast(count)) |_| try body.appendSlice(allocator, symbol);
        },
        .alphabetic => {
            const n: u64 = style.symbols.len;
            var digits: [64]u16 = undefined;
            var len: usize = 0;
            var v = magnitude;
            while (v != 0) {
                v -= 1;
                digits[len] = @intCast(v % n);
                len += 1;
                v /= n;
            }
            while (len > 0) {
                len -= 1;
                try body.appendSlice(allocator, style.symbols[digits[len]]);
            }
        },
        .numeric => {
            const n: u64 = style.symbols.len;
            if (magnitude == 0) {
                try body.appendSlice(allocator, style.symbols[0]);
            } else {
                var digits: [64]u16 = undefined;
                var len: usize = 0;
                var v = magnitude;
                while (v != 0) {
                    digits[len] = @intCast(v % n);
                    len += 1;
                    v /= n;
                }
                while (len > 0) {
                    len -= 1;
                    try body.appendSlice(allocator, style.symbols[digits[len]]);
                }
            }
        },
        .additive => {
            if (magnitude == 0) {
                for (style.additive) |t| if (t.weight == 0) {
                    try body.appendSlice(allocator, t.symbol);
                    break;
                };
            } else {
                var v = magnitude;
                for (style.additive) |t| {
                    if (t.weight == 0 or t.weight > v) continue;
                    const reps = v / t.weight;
                    for (0..@intCast(reps)) |_| try body.appendSlice(allocator, t.symbol);
                    v -= reps * t.weight;
                    if (v == 0) break;
                }
            }
        },
    }
    // Step 4: pad (§3.6), counting grapheme clusters — code points here: every
    // predefined symbol is one cluster.
    var width = std.unicode.utf8CountCodepoints(body.items) catch body.items.len;
    if (negative) width += (std.unicode.utf8CountCodepoints(style.negative[0]) catch 0) + (std.unicode.utf8CountCodepoints(style.negative[1]) catch 0);
    // Step 5: the negative sign around the padded representation.
    if (negative) try out.appendSlice(allocator, style.negative[0]);
    while (width < style.pad.length) : (width += 1) try out.appendSlice(allocator, style.pad.symbol);
    try out.appendSlice(allocator, body.items);
    if (negative) try out.appendSlice(allocator, style.negative[1]);
}

/// Whether the system has a representation for `value` (§3.1.6: an additive
/// system without a 0 weight has none for 0; one whose weights do not sum to the
/// value has none either; `fixed` covers its symbols only).
fn canRepresent(style: *const Style, value: i64) bool {
    switch (style.system) {
        .fixed => return value >= style.first and value - style.first < style.symbols.len,
        .additive => {
            const magnitude: u64 = @abs(value);
            if (magnitude == 0) {
                for (style.additive) |t| if (t.weight == 0) return true;
                return false;
            }
            var v = magnitude;
            for (style.additive) |t| {
                if (t.weight == 0 or t.weight > v) continue;
                v -= (v / t.weight) * t.weight;
            }
            return v == 0;
        },
        else => return true,
    }
}

/// The representation with the style's prefix and suffix (Lists 3 §3.4: the
/// marker string of a <counter-style>).
pub fn markerString(out: *std.ArrayList(u8), allocator: std.mem.Allocator, style: *const Style, value: i64) !void {
    try out.appendSlice(allocator, style.prefix);
    try represent(out, allocator, style, value);
    try out.appendSlice(allocator, style.suffix);
}

test "counter representations" {
    const a = std.testing.allocator;
    const cases = [_]struct { []const u8, i64, []const u8 }{
        .{ "decimal", 7, "7" },
        .{ "decimal", -12, "-12" },
        .{ "decimal", 0, "0" },
        .{ "decimal-leading-zero", 5, "05" },
        .{ "decimal-leading-zero", -5, "-5" },
        .{ "decimal-leading-zero", 123, "123" },
        .{ "lower-roman", 1994, "mcmxciv" },
        .{ "upper-roman", 4000, "4000" }, // out of range: decimal
        .{ "lower-alpha", 1, "a" },
        .{ "lower-alpha", 27, "aa" },
        .{ "lower-alpha", 0, "0" }, // alphabetic starts at 1
        .{ "lower-alpha", -1, "-1" },
        .{ "disc", 3, "\u{2022}" },
        .{ "cjk-earthly-branch", 13, "\u{4e00}\u{4e09}" }, // fixed past its symbols: cjk-decimal
        .{ "hebrew", 15, "\u{5d8}\u{5d5}" },
        .{ "japanese", -3, "\u{30de}\u{30a4}\u{30ca}\u{30b9}\u{4e09}" },
        .{ "no-such-style", 4, "4" },
        .{ "UPPER-ROMAN", 4, "IV" },
    };
    for (cases) |case| {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(a);
        try represent(&out, a, styleFor(case[0]), case[1]);
        try std.testing.expectEqualStrings(case[2], out.items);
    }
}
