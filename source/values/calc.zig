//! Math functions (CSS Values 4 §10): calc(), min(), max(), clamp() whose
//! value is a <length-percentage>.
//!
//! Parsing type-checks the expression (§10.7: sums of same-typed values,
//! products with at least one <number>, division by a <number>) and
//! simplifies it (§10.10): sums and products of lengths fold into a
//! `Linear` (px + em × font size + percentage × base), and min()/max()/
//! clamp() fold when their arguments can be compared without context (all
//! numbers, or lengths in the same single unit). What does not fold —
//! a min() of a percentage and a length, a sum containing such a min() — is
//! kept as a tree of `Node`s in the Environment's `Table`, and evaluated at
//! used-value time against the percentage base.
//!
//! Absolute and viewport units fold to px at parse time, like other zss
//! lengths; `em` and `rem` stay terms of their own until computed-value time
//! (CSS Values 4 §6.1: the element's and the root element's font size), and so
//! do the other font-relative units (§6.1.1: `ex`, `cap`, `ch`, `ic`, `lh` and
//! their root variants): a value with one of them computes with a `Metrics`
//! record of the element's (and the root's) font, kept in the `Table`.

const std = @import("std");
const Allocator = std.mem.Allocator;

const zss = @import("../zss.zig");
const Ast = zss.syntax.Ast;
const SourceCode = zss.syntax.SourceCode;

pub const Id = enum(u32) { _ };

/// The px value of a length in an absolute or viewport unit (CSS Values 4
/// §6.2: 1in = 96px = 2.54cm, 1pt = 1/72in, 1pc = 12pt, 1Q = 1/4mm; §6.1.2
/// viewport-percentage units), or null for a font-relative unit (em, rem).
/// The small (`sv*`), large (`lv*`) and dynamic (`dv*`) viewports are the one
/// viewport here: no UA interface shows or hides (Chromium headless, measured:
/// every variant equals `vw` / `vh`). `vi` / `vb` are the inline and block axes of
/// the root's writing mode — horizontal, so `vw` / `vh`.
pub fn absoluteLengthPx(unit: zss.syntax.Token.Unit, number: f32, viewport_width_px: f32, viewport_height_px: f32) ?f32 {
    return switch (unit) {
        .px => number,
        .in => number * 96.0,
        .cm => number * 96.0 / 2.54,
        .mm => number * 96.0 / 25.4,
        .q => number * 96.0 / 101.6,
        .pt => number * 96.0 / 72.0,
        .pc => number * 16.0,
        .vw, .vi, .svw, .svi, .lvw, .lvi, .dvw, .dvi => number * viewport_width_px / 100.0,
        .vh, .vb, .svh, .svb, .lvh, .lvb, .dvh, .dvb => number * viewport_height_px / 100.0,
        .vmin, .svmin, .lvmin, .dvmin => number * @min(viewport_width_px, viewport_height_px) / 100.0,
        .vmax, .svmax, .lvmax, .dvmax => number * @max(viewport_width_px, viewport_height_px) / 100.0,
        .em, .rem, .ex, .rex, .cap, .rcap, .ch, .rch, .ic, .ric, .lh, .rlh => null,
    };
}

/// The font-relative units other than `em` / `rem` (CSS Values 4 §6.1.1): each
/// a metric of the first available font (`ex`, `cap`), of the font that renders
/// a character (`ch`: "0", `ic`: U+6C34), or the line height (`lh`); the `r`
/// variants are the root element's.
pub const Metric = enum(u4) {
    ex,
    rex,
    cap,
    rcap,
    ch,
    rch,
    ic,
    ric,
    lh,
    rlh,

    pub const count = @typeInfo(Metric).@"enum".fields.len;

    pub fn ofUnit(unit: zss.syntax.Token.Unit) ?Metric {
        return switch (unit) {
            inline .ex, .rex, .cap, .rcap, .ch, .rch, .ic, .ric, .lh, .rlh => |u| @field(Metric, @tagName(u)),
            else => null,
        };
    }
};

/// The px values of the `Metric` units for an element.
pub const Metrics = struct {
    px: [Metric.count]f32,
};

/// A computed value's `Metrics`: none (it has no such unit), pending (parsed,
/// not computed yet), or a record of the `Table`.
pub const MetricsRef = enum(u32) {
    none = std.math.maxInt(u32),
    pending = std.math.maxInt(u32) - 1,
    _,
};

/// What a value's font-relative terms resolve against.
pub const Basis = struct {
    font_size: f32,
    root_font_size: f32,
    metrics: ?Metrics = null,
};

/// The interned `Metrics` records of an environment's computed values. The
/// table points to it, so a layout (which holds the environment read-only)
/// adds the records of the elements it computes; made by the parser when it
/// first reads a `Metric` unit (`Table.ensureMetricsStore`).
pub const MetricsStore = struct {
    allocator: Allocator,
    records: std.ArrayListUnmanaged(Metrics) = .empty,
    index: std.AutoHashMapUnmanaged([Metric.count]u32, MetricsRef) = .empty,
    /// The style computer's cache of one layout (emptied when a layout starts):
    /// the `ex`, `cap`, `ch`, `ic`, `lh` px of a font (`FontKey`), and of the root.
    font_units: std.AutoHashMapUnmanaged(FontKey, FontUnits) = .empty,
    root_units: ?FontUnits = null,

    pub const FontKey = [6]u32;
    pub const FontUnits = [5]f32;

    pub fn startLayout(store: *MetricsStore) void {
        store.font_units.clearRetainingCapacity();
        store.root_units = null;
    }

    pub fn cachedUnits(store: *MetricsStore, key: FontKey) ?FontUnits {
        return store.font_units.get(key);
    }

    pub fn cacheUnits(store: *MetricsStore, key: FontKey, units: FontUnits) void {
        store.font_units.put(store.allocator, key, units) catch {};
    }

    /// The record of an element's units and its root's.
    pub fn record(store: *MetricsStore, own: FontUnits, root: FontUnits) MetricsRef {
        return store.intern(.{ .px = .{ own[0], root[0], own[1], root[1], own[2], root[2], own[3], root[3], own[4], root[4] } }) catch .none;
    }

    fn intern(store: *MetricsStore, m: Metrics) !MetricsRef {
        var key: [Metric.count]u32 = undefined;
        for (&key, m.px) |*k, v| k.* = @bitCast(v);
        const gop = try store.index.getOrPut(store.allocator, key);
        if (!gop.found_existing) {
            errdefer _ = store.index.remove(key);
            try store.records.append(store.allocator, m);
            gop.value_ptr.* = @enumFromInt(store.records.items.len - 1);
        }
        return gop.value_ptr.*;
    }
};

/// CSS Values 4 §10.9: a NaN result becomes 0, and infinities clamp to the
/// largest supported length — Chrome's (LayoutUnit), which zss shares so
/// that sums of such sizes stay in range.
pub fn clampPx(px: f32) f32 {
    const max_px: f32 = 33554428;
    if (std.math.isNan(px)) return 0;
    return std.math.clamp(px, -max_px, max_px);
}

/// px + em × (font size) + rem × (root font size) + percentage / 100 × (percentage
/// base); `percentage` is the number as written (6 for `6%`).
pub const Linear = struct {
    px: f32 = 0,
    em: f32 = 0,
    rem: f32 = 0,
    percentage: f32 = 0,
    /// Multiples of the `Metric` units.
    metric: [Metric.count]f32 = @splat(0),

    fn add(a: Linear, b: Linear) Linear {
        var m: [Metric.count]f32 = undefined;
        for (&m, a.metric, b.metric) |*r, x, y| r.* = x + y;
        return .{ .px = a.px + b.px, .em = a.em + b.em, .rem = a.rem + b.rem, .percentage = a.percentage + b.percentage, .metric = m };
    }

    /// Whether a `Metric` term is present.
    pub fn hasMetrics(a: Linear) bool {
        for (a.metric) |v| if (v != 0) return true;
        return false;
    }

    fn scale(a: Linear, factor: f32) Linear {
        // Absent terms stay absent (0 × ∞ would be NaN).
        const f = struct {
            fn mul(v: f32, k: f32) f32 {
                return if (v == 0) 0 else v * k;
            }
        }.mul;
        var m: [Metric.count]f32 = undefined;
        for (&m, a.metric) |*r, x| r.* = f(x, factor);
        return .{ .px = f(a.px, factor), .em = f(a.em, factor), .rem = f(a.rem, factor), .percentage = f(a.percentage, factor), .metric = m };
    }

    /// The single unit this value is expressed in, if it has exactly one
    /// (zero counts as px): px, em, rem, percentage, or a `Metric` (its index
    /// after those four).
    const SoleUnit = u8;
    const sole_px: SoleUnit = 0;
    const sole_em: SoleUnit = 1;
    const sole_rem: SoleUnit = 2;
    const sole_percentage: SoleUnit = 3;

    fn terms(a: Linear) [4 + Metric.count]f32 {
        return .{ a.px, a.em, a.rem, a.percentage } ++ a.metric;
    }

    fn soleUnit(a: Linear) ?SoleUnit {
        var found: ?SoleUnit = null;
        for (a.terms(), 0..) |v, i| {
            if (v == 0) continue;
            if (found != null) return null;
            found = @intCast(i);
        }
        return found orelse sole_px;
    }

    fn component(a: Linear, unit: SoleUnit) f32 {
        return a.terms()[unit];
    }

    fn ofComponent(unit: SoleUnit, v: f32) Linear {
        var l: Linear = .{};
        switch (unit) {
            sole_px => l.px = v,
            sole_em => l.em = v,
            sole_rem => l.rem = v,
            sole_percentage => l.percentage = v,
            else => l.metric[unit - 4] = v,
        }
        return l;
    }

    pub fn isZero(a: Linear) bool {
        for (a.terms()) |v| if (v != 0) return false;
        return true;
    }

    /// The px part with the font-relative terms resolved. A `Metric` term with
    /// no `Metrics` counts as zero (a value computed without its record).
    pub fn lengthPx(a: Linear, basis: Basis) f32 {
        var px = a.px + a.em * basis.font_size + a.rem * basis.root_font_size;
        if (basis.metrics) |m| {
            for (a.metric, m.px) |k, v| {
                if (k != 0) px += k * v;
            }
        }
        return px;
    }

    pub fn eval(a: Linear, basis: Basis, base: ?f32) ?f32 {
        if (a.percentage != 0 and base == null) return null;
        // Blink (`CalculationValue::Evaluate`, pixels and percent): percent / 100 × base.
        return a.lengthPx(basis) + a.percentage / 100 * (base orelse 0);
    }
};

pub const Node = union(enum) {
    linear: Linear,
    sum: Range,
    scale: struct { child: Id, factor: f32 },
    min: Range,
    max: Range,
    clamp: [3]Id,
};

/// A run of `Table.children`.
pub const Range = struct { start: u32, len: u32 };

pub const Table = struct {
    nodes: std.ArrayListUnmanaged(Node) = .empty,
    children: std.ArrayListUnmanaged(Id) = .empty,
    /// The `Metrics` records of computed values (null until a value has a
    /// `Metric` term).
    metrics_store: ?*MetricsStore = null,

    pub fn deinit(table: *Table, allocator: Allocator) void {
        table.nodes.deinit(allocator);
        table.children.deinit(allocator);
        if (table.metrics_store) |store| {
            store.records.deinit(store.allocator);
            store.index.deinit(store.allocator);
            store.font_units.deinit(store.allocator);
            store.allocator.destroy(store);
            table.metrics_store = null;
        }
    }

    pub fn ensureMetricsStore(table: *Table, allocator: Allocator) !void {
        if (table.metrics_store != null) return;
        const store = try allocator.create(MetricsStore);
        store.* = .{ .allocator = allocator };
        table.metrics_store = store;
    }

    /// The record of `m`, made once; `.none` when the table has no store (no
    /// value of it has a `Metric` term) or memory ran out.
    pub fn internMetrics(table: *const Table, m: Metrics) MetricsRef {
        const store = table.metrics_store orelse return .none;
        return store.intern(m) catch .none;
    }

    pub fn metricsOf(table: *const Table, ref: MetricsRef) ?Metrics {
        const store = table.metrics_store orelse return null;
        return switch (ref) {
            .none, .pending => null,
            _ => store.records.items[@intFromEnum(ref)],
        };
    }

    /// The basis of a computed `types.Calc`.
    pub fn basisOf(table: *const Table, c: anytype) Basis {
        return .{ .font_size = c.font_size, .root_font_size = c.root_font_size, .metrics = table.metricsOf(c.metrics) };
    }

    /// Whether the value has a `Metric` term.
    pub fn hasMetrics(table: *const Table, id: Id) bool {
        switch (table.nodes.items[@intFromEnum(id)]) {
            .linear => |l| return l.hasMetrics(),
            .scale => |s| return table.hasMetrics(s.child),
            .sum, .min, .max => |r| {
                for (table.range(r)) |child| if (table.hasMetrics(child)) return true;
                return false;
            },
            .clamp => |c| return table.hasMetrics(c[0]) or table.hasMetrics(c[1]) or table.hasMetrics(c[2]),
        }
    }

    /// Whether the value's only terms are percentages (its type is <percentage>).
    pub fn percentageOnly(table: *const Table, id: Id) bool {
        switch (table.nodes.items[@intFromEnum(id)]) {
            .linear => |l| return l.px == 0 and l.em == 0 and l.rem == 0 and !l.hasMetrics(),
            .scale => |s| return table.percentageOnly(s.child),
            .sum, .min, .max => |r| {
                for (table.range(r)) |child| if (!table.percentageOnly(child)) return false;
                return true;
            },
            .clamp => |c| return table.percentageOnly(c[0]) and table.percentageOnly(c[1]) and table.percentageOnly(c[2]),
        }
    }

    /// `100% − Σ terms`, where the terms are `pct`% (already taken from 100) and `px`
    /// folded in, plus `others` (font-relative lengths, math functions): one linear node
    /// when every term is linear (CSS Values 4 §10.10), else a sum with the non-linear
    /// terms negated. For the `inset()` that `rect()` / `xywh()` compute to (CSS Shapes 1
    /// §3.2).
    pub fn complementOf(table: *Table, allocator: Allocator, pct: f32, px: f32, others: []const zss.values.types.LengthPercentage) !Id {
        var lin: Linear = .{ .percentage = pct, .px = px };
        var rest: [4]Id = undefined;
        var rest_count: usize = 0;
        for (others) |o| switch (o) {
            .px => |v| lin.px -= v,
            .em => |v| lin.em -= v,
            .rem => |v| lin.rem -= v,
            .percentage => |p| lin.percentage -= p.number,
            .calc => |c| if (table.linearOf(c.id)) |l| {
                lin = lin.add(l.scale(-1));
            } else {
                rest[rest_count] = try table.add(allocator, .{ .scale = .{ .child = c.id, .factor = -1 } });
                rest_count += 1;
            },
        };
        const head = try table.add(allocator, .{ .linear = lin });
        if (rest_count == 0) return head;
        const start: u32 = @intCast(table.children.items.len);
        try table.children.append(allocator, head);
        try table.children.appendSlice(allocator, rest[0..rest_count]);
        return table.add(allocator, .{ .sum = .{ .start = start, .len = @intCast(1 + rest_count) } });
    }

    fn add(table: *Table, allocator: Allocator, node: Node) !Id {
        try table.nodes.append(allocator, node);
        return @enumFromInt(table.nodes.items.len - 1);
    }

    pub fn addLinear(table: *Table, allocator: Allocator, linear: Linear) !Id {
        return table.add(allocator, .{ .linear = linear });
    }

    fn addRange(table: *Table, allocator: Allocator, ids: []const Id) !Range {
        const start: u32 = @intCast(table.children.items.len);
        try table.children.appendSlice(allocator, ids);
        return .{ .start = start, .len = @intCast(ids.len) };
    }

    /// The value in px for an element whose font-relative units resolve against
    /// `basis`, with percentages of `base` (px). Null if the value has a percentage
    /// and `base` is null (an indefinite percentage base).
    pub fn eval(table: *const Table, id: Id, basis: Basis, base: ?f32) ?f32 {
        switch (table.nodes.items[@intFromEnum(id)]) {
            .linear => |l| return l.eval(basis, base),
            .sum => |r| {
                var total: f32 = 0;
                for (table.range(r)) |child| total += table.eval(child, basis, base) orelse return null;
                return total;
            },
            .scale => |s| return (table.eval(s.child, basis, base) orelse return null) * s.factor,
            inline .min, .max => |r, tag| {
                var result: ?f32 = null;
                for (table.range(r)) |child| {
                    const v = table.eval(child, basis, base) orelse return null;
                    result = if (result) |acc| (if (tag == .min) @min(acc, v) else @max(acc, v)) else v;
                }
                return result.?;
            },
            .clamp => |c| {
                const lo = table.eval(c[0], basis, base) orelse return null;
                const val = table.eval(c[1], basis, base) orelse return null;
                const hi = table.eval(c[2], basis, base) orelse return null;
                // §10.4: max(MIN, min(VAL, MAX)) — MIN wins over MAX.
                return @max(lo, @min(val, hi));
            },
        }
    }

    /// A computed `types.Calc` in px, percentages of `base`.
    pub fn evalCalc(table: *const Table, c: anytype, base: ?f32) ?f32 {
        return table.eval(c.id, table.basisOf(c), base);
    }

    /// The value as a sum of a length and a percentage, if it is one.
    pub fn linearOf(table: *const Table, id: Id) ?Linear {
        return switch (table.nodes.items[@intFromEnum(id)]) {
            .linear => |l| l,
            else => null,
        };
    }

    /// Whether the value depends on the percentage base.
    pub fn hasPercentage(table: *const Table, id: Id) bool {
        switch (table.nodes.items[@intFromEnum(id)]) {
            .linear => |l| return l.percentage != 0,
            .scale => |s| return table.hasPercentage(s.child),
            .sum, .min, .max => |r| {
                for (table.range(r)) |child| if (table.hasPercentage(child)) return true;
                return false;
            },
            .clamp => |c| return table.hasPercentage(c[0]) or table.hasPercentage(c[1]) or table.hasPercentage(c[2]),
        }
    }

    fn range(table: *const Table, r: Range) []const Id {
        return table.children.items[r.start..][0..r.len];
    }
};

/// CSSOM serialization of a computed math-function value (font-relative terms
/// resolved against `basis`), as Chrome writes it: `calc(50% - 10px)`,
/// `min(50%, 300px)`; percentages before lengths.
pub const Formatter = struct {
    table: *const Table,
    id: Id,
    basis: Basis,

    pub fn format(f: Formatter, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try f.root(writer, f.id);
    }

    fn root(f: Formatter, w: *std.Io.Writer, id: Id) std.Io.Writer.Error!void {
        switch (f.table.nodes.items[@intFromEnum(id)]) {
            .linear => |l| {
                if (f.termCount(l) > 1) {
                    try w.writeAll("calc(");
                    try f.linear(w, l);
                    try w.writeAll(")");
                } else try f.linear(w, l);
            },
            .min, .max, .clamp => try f.inner(w, id),
            .sum, .scale => {
                try w.writeAll("calc(");
                try f.inner(w, id);
                try w.writeAll(")");
            },
        }
    }

    fn inner(f: Formatter, w: *std.Io.Writer, id: Id) std.Io.Writer.Error!void {
        return f.node(w, id, false);
    }

    /// CSS Values 4 §10.12 "serialize a calculation tree", as Chromium writes it: a sum
    /// or a product below the top level (or below a function argument) in parentheses;
    /// a product as `k * x`; in a sum, a negated term as ` - x` and nested sums flat.
    fn node(f: Formatter, w: *std.Io.Writer, id: Id, nested: bool) std.Io.Writer.Error!void {
        switch (f.table.nodes.items[@intFromEnum(id)]) {
            .linear => |l| if (nested and f.termCount(l) > 1) {
                try w.writeAll("(");
                try f.linear(w, l);
                try w.writeAll(")");
            } else try f.linear(w, l),
            .sum => |r| {
                if (nested) try w.writeAll("(");
                // §10.10.1 sorted: the numeric terms (combined) before the others.
                var numeric: Linear = .{};
                var any_numeric = false;
                f.sumLinear(r, &numeric, &any_numeric);
                var first = true;
                if (any_numeric and (f.termCount(numeric) > 0)) {
                    try f.signedLinear(w, numeric, true);
                    first = false;
                }
                try f.sumTerms(w, r, &first);
                if (nested) try w.writeAll(")");
            },
            .scale => |s| {
                if (nested) try w.writeAll("(");
                try w.print("{f} * ", .{rounded(s.factor)});
                try f.node(w, s.child, true);
                if (nested) try w.writeAll(")");
            },
            inline .min, .max => |r, tag| {
                try w.writeAll(@tagName(tag) ++ "(");
                for (f.table.range(r), 0..) |child, i| {
                    if (i > 0) try w.writeAll(", ");
                    try f.node(w, child, false);
                }
                try w.writeAll(")");
            },
            .clamp => |c| {
                try w.writeAll("clamp(");
                for (c, 0..) |child, i| {
                    if (i > 0) try w.writeAll(", ");
                    try f.node(w, child, false);
                }
                try w.writeAll(")");
            },
        }
    }

    /// The terms of a sum, after `first` (cleared by the first term written).
    fn sumTerms(f: Formatter, w: *std.Io.Writer, r: Range, first: *bool) std.Io.Writer.Error!void {
        for (f.table.range(r)) |child| {
            switch (f.table.nodes.items[@intFromEnum(child)]) {
                .sum => |inner_range| try f.sumTerms(w, inner_range, first),
                // Written first, combined (`sumLinear`).
                .linear => {},
                .scale => |s| if (!first.* and s.factor < 0) {
                    try w.writeAll(" - ");
                    if (s.factor == -1) try f.node(w, s.child, true) else {
                        try w.print("({f} * ", .{rounded(-s.factor)});
                        try f.node(w, s.child, true);
                        try w.writeAll(")");
                    }
                } else {
                    if (!first.*) try w.writeAll(" + ");
                    try f.node(w, child, true);
                    first.* = false;
                },
                else => {
                    if (!first.*) try w.writeAll(" + ");
                    try f.node(w, child, true);
                    first.* = false;
                },
            }
        }
    }

    /// The linear terms of a sum and its nested sums, added.
    fn sumLinear(f: Formatter, r: Range, out: *Linear, any: *bool) void {
        for (f.table.range(r)) |child| switch (f.table.nodes.items[@intFromEnum(child)]) {
            .sum => |inner_range| f.sumLinear(inner_range, out, any),
            .linear => |l| {
                out.* = out.add(l);
                any.* = true;
            },
            else => {},
        };
    }

    /// A linear term of a sum: its percentage and length, each after ` + ` or ` - `
    /// unless it opens the sum.
    fn signedLinear(f: Formatter, w: *std.Io.Writer, l: Linear, first: bool) std.Io.Writer.Error!void {
        const px = l.lengthPx(f.basis);
        var opens = first;
        if (l.percentage != 0) {
            if (opens) try w.print("{f}%", .{rounded(l.percentage)}) else try w.print(" {s} {f}%", .{ if (l.percentage < 0) "-" else "+", rounded(@abs(l.percentage)) });
            opens = false;
        }
        if (px != 0 or l.percentage == 0) {
            if (opens) try w.print("{f}px", .{rounded(px)}) else try w.print(" {s} {f}px", .{ if (px < 0) "-" else "+", rounded(@abs(px)) });
        }
    }

    fn termCount(f: Formatter, l: Linear) usize {
        const px = l.lengthPx(f.basis);
        return @as(usize, @intFromBool(l.percentage != 0)) + @intFromBool(px != 0);
    }

    fn linear(f: Formatter, w: *std.Io.Writer, l: Linear) std.Io.Writer.Error!void {
        const px = l.lengthPx(f.basis);
        if (l.percentage != 0) {
            try w.print("{f}%", .{rounded(l.percentage)});
            if (px != 0) try w.print(" {s} {f}px", .{ if (px < 0) "-" else "+", rounded(@abs(px)) });
        } else try w.print("{f}px", .{rounded(px)});
    }

    fn rounded(v: f32) G6 {
        return .{ .v = v };
    }
};

/// A number as C's `%.6g` writes it below 1e6 — what Chromium prints in CSSOM values:
/// six significant digits, trailing zeros trimmed, an exact tie rounded to even
/// (8.453125 is `8.45312`). No exponent form (a value from 1e6 on, or below 1e-4, is
/// written with up to twelve decimals; callers that need the exponent form handle it).
pub const G6 = struct {
    v: f64,

    pub fn format(self: G6, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const v = if (self.v == 0) 0.0 else self.v; // fold -0
        if (!std.math.isFinite(v)) return w.writeAll("0");
        if (@round(v) == v and @abs(v) < 1e15) return w.print("{d}", .{@as(i64, @intFromFloat(v))});
        const exponent: i32 = @intFromFloat(@floor(@log10(@abs(v))));
        const decimals: u5 = @intCast(std.math.clamp(5 - exponent, 0, 12));
        // Exact when v is a multiple of 2^-60 below 2^20 (every f32 length is): v = n / 2^60,
        // and the digits are n·10^d / 2^60 rounded with ties to even.
        const scaled = @abs(v) * 0x1p60;
        if (@abs(v) < 0x1p20 and @floor(scaled) == scaled) {
            const n: u128 = @intFromFloat(scaled);
            const pow10 = std.math.pow(u128, 10, decimals);
            const product = n * pow10;
            var q = product >> 60;
            const r = product & ((@as(u128, 1) << 60) - 1);
            const half = @as(u128, 1) << 59;
            if (r > half or (r == half and q & 1 == 1)) q += 1;
            if (v < 0) try w.writeByte('-');
            const int_part = q / pow10;
            var frac = q % pow10;
            try w.print("{d}", .{int_part});
            if (frac == 0) return;
            var digits = decimals;
            while (frac % 10 == 0) {
                frac /= 10;
                digits -= 1;
            }
            var buf: [16]u8 = undefined;
            const text = std.fmt.bufPrint(&buf, "{d}", .{frac}) catch unreachable;
            try w.writeByte('.');
            for (0..digits - text.len) |_| try w.writeByte('0');
            return w.writeAll(text);
        }
        var tmp: [400]u8 = undefined;
        const s = std.fmt.float.render(&tmp, v, .{ .mode = .decimal, .precision = decimals }) catch return error.WriteFailed;
        if (decimals == 0) return w.writeAll(s);
        var end = s.len;
        while (end > 0 and s[end - 1] == '0') end -= 1;
        if (end > 0 and s[end - 1] == '.') end -= 1;
        try w.writeAll(s[0..end]);
    }
};

test G6 {
    var buf: [64]u8 = undefined;
    const cases = [_]struct { f64, []const u8 }{
        .{ 8.453125, "8.45312" }, .{ 8.890625, "8.89062" }, .{ 106.78125, "106.781" }, .{ 26.6953125, "26.6953" },
        .{ 166.65625, "166.656" }, .{ 0.333333333, "0.333333" }, .{ -2.5, "-2.5" }, .{ 3, "3" }, .{ 16.90625, "16.9062" },
        .{ 0.0625, "0.0625" }, .{ 13.3333, "13.3333" }, .{ 99.99999, "100" },
    };
    for (cases) |c| {
        var w = std.Io.Writer.fixed(&buf);
        try w.print("{f}", .{G6{ .v = c[0] }});
        try std.testing.expectEqualStrings(c[1], w.buffered());
    }
}

/// The result of parsing a math function: a folded linear value, or a tree.
pub const Value = union(enum) {
    linear: Linear,
    node: Id,
};

/// What a sub-expression evaluates to (§10.7). An <angle> is in degrees: every angle
/// unit is absolute (§7.1), so angles always fold.
const Typed = union(enum) {
    number: f32,
    length: Value,
    angle: f32,
};

pub const Options = struct {
    /// Whether percentages are allowed (<length-percentage>) or not (<length>).
    percentages: bool,
    viewport_width_px: f32,
    viewport_height_px: f32,
    /// The channel keywords of a relative color (CSS Color 5 §4.2) and their
    /// <number>s; a missing component (NaN) is 0 in a calculation (§4.1).
    channels: []const SourceCode.KV(f32) = &.{},
};

const Parser = struct {
    ast: Ast,
    source_code: SourceCode,
    table: *Table,
    allocator: Allocator,
    options: Options,

    const Error = error{ Invalid, OutOfMemory };

    /// A <length-percentage> math function at `function_index`, or null if it is
    /// not one (or not valid).
    fn function(p: *Parser, function_index: Ast.Index) Error!Typed {
        const name = p.source_code.mapIdentifierValue(function_index.location(p.ast), enum { calc, min, max, clamp }, &.{
            .{ "calc", .calc },
            .{ "min", .min },
            .{ "max", .max },
            .{ "clamp", .clamp },
        }) orelse return error.Invalid;
        var seq = function_index.children(p.ast);
        switch (name) {
            .calc => {
                const v = try p.sum(&seq);
                if (!seq.emptySkipSpaces(p.ast)) return error.Invalid;
                return v;
            },
            .min, .max => {
                var args: std.ArrayListUnmanaged(Typed) = .empty;
                defer args.deinit(p.allocator);
                while (true) {
                    try args.append(p.allocator, try p.sum(&seq));
                    const sep = seq.nextSkipSpaces(p.ast) orelse break;
                    if (sep.tag(p.ast) != .token_comma) return error.Invalid;
                }
                return if (name == .min) p.minMax(.min, args.items) else p.minMax(.max, args.items);
            },
            .clamp => {
                var args: [3]Typed = undefined;
                for (&args, 0..) |*arg, i| {
                    arg.* = try p.sum(&seq);
                    const sep = seq.nextSkipSpaces(p.ast);
                    if (i < 2) {
                        if (sep == null or sep.?.tag(p.ast) != .token_comma) return error.Invalid;
                    } else if (sep != null) return error.Invalid;
                }
                return p.clamp(args);
            },
        }
    }

    /// <calc-sum> = <calc-product> [ [ '+' | '-' ] <calc-product> ]*
    /// The operators must be surrounded by whitespace (§10.1).
    fn sum(p: *Parser, seq: *Ast.Sequence) Error!Typed {
        var acc = try p.product(seq);
        while (true) {
            const save = seq.start;
            if (!seq.skipSpaces(p.ast)) break;
            const op_index = seq.nextKeepSpaces(p.ast) orelse break;
            const sign: f32 = if (op_index.tag(p.ast) == .token_delim) switch (op_index.extra(p.ast).codepoint) {
                '+' => 1,
                '-' => -1,
                else => {
                    seq.reset(save);
                    break;
                },
            } else {
                seq.reset(save);
                break;
            };
            if (!seq.skipSpaces(p.ast)) return error.Invalid;
            const rhs = try p.product(seq);
            acc = try p.add(acc, try p.mul(rhs, .{ .number = sign }));
        }
        return acc;
    }

    /// <calc-product> = <calc-value> [ [ '*' | '/' ] <calc-value> ]*
    fn product(p: *Parser, seq: *Ast.Sequence) Error!Typed {
        var acc = try p.value(seq);
        while (true) {
            const save = seq.start;
            const op_index = seq.nextSkipSpaces(p.ast) orelse break;
            const op: u21 = if (op_index.tag(p.ast) == .token_delim) op_index.extra(p.ast).codepoint else 0;
            switch (op) {
                '*' => acc = try p.mul(acc, try p.value(seq)),
                '/' => {
                    const divisor = try p.value(seq);
                    switch (divisor) {
                        // Division by zero yields an infinity (§10.9),
                        // clamped when the value is used.
                        .number => |n| acc = try p.mul(acc, .{ .number = 1 / n }),
                        .length, .angle => return error.Invalid,
                    }
                },
                else => {
                    seq.reset(save);
                    break;
                },
            }
        }
        return acc;
    }

    /// <calc-value> = <number> | <dimension> | <percentage> | ( <calc-sum> ) | a math function
    fn value(p: *Parser, seq: *Ast.Sequence) Error!Typed {
        const index = seq.nextSkipSpaces(p.ast) orelse return error.Invalid;
        switch (index.tag(p.ast)) {
            .token_integer => return .{ .number = @floatFromInt(index.extra(p.ast).integer orelse return error.Invalid) },
            .token_number => return .{ .number = index.extra(p.ast).number orelse return error.Invalid },
            .token_percentage => {
                if (!p.options.percentages) return error.Invalid;
                return .{ .length = .{ .linear = .{ .percentage = index.extra(p.ast).number orelse return error.Invalid } } };
            },
            .token_dimension => {
                var children = index.children(p.ast);
                const unit_index = children.nextSkipSpaces(p.ast) orelse return error.Invalid;
                // A dimension's extra is its number (null when it has none).
                const number: f32 = index.extra(p.ast).number orelse return error.Invalid;
                if (angleFactor(p.source_code, p.ast, unit_index)) |factor| return .{ .angle = number * factor };
                const unit = unit_index.extra(p.ast).unit orelse return error.Invalid;
                const linear: Linear = switch (unit) {
                    .em => .{ .em = number },
                    .rem => .{ .rem = number },
                    else => if (Metric.ofUnit(unit)) |m| blk: {
                        var l: Linear = .{};
                        l.metric[@intFromEnum(m)] = number;
                        break :blk l;
                    } else .{ .px = absoluteLengthPx(unit, number, p.options.viewport_width_px, p.options.viewport_height_px).? },
                };
                return .{ .length = .{ .linear = linear } };
            },
            .simple_block_paren => {
                var inner = index.children(p.ast);
                const v = try p.sum(&inner);
                if (!inner.emptySkipSpaces(p.ast)) return error.Invalid;
                return v;
            },
            .function => return p.function(index),
            // CSS Color 5 §4.2 channel keywords, then §10.7.1 numeric constants.
            .token_ident => {
                if (p.source_code.mapIdentifierValue(index.location(p.ast), f32, p.options.channels)) |v| return .{ .number = if (std.math.isNan(v)) 0 else v };
                return p.constant(index);
            },
            else => return error.Invalid,
        }
    }

    fn constant(p: *Parser, index: Ast.Index) Error!Typed {
        switch (index.tag(p.ast)) {
            .token_ident => return .{ .number = p.source_code.mapIdentifierValue(index.location(p.ast), f32, &.{
                .{ "e", std.math.e },
                .{ "pi", std.math.pi },
                .{ "infinity", std.math.inf(f32) },
                .{ "-infinity", -std.math.inf(f32) },
                .{ "nan", std.math.nan(f32) },
            }) orelse return error.Invalid },
            else => return error.Invalid,
        }
    }

    fn add(p: *Parser, a: Typed, b: Typed) Error!Typed {
        switch (a) {
            .number => |x| switch (b) {
                .number => |y| return .{ .number = x + y },
                .length, .angle => return error.Invalid,
            },
            .angle => |x| switch (b) {
                .angle => |y| return .{ .angle = x + y },
                .number, .length => return error.Invalid,
            },
            .length => |x| switch (b) {
                .number, .angle => return error.Invalid,
                .length => |y| {
                    if (x == .linear and y == .linear) return .{ .length = .{ .linear = x.linear.add(y.linear) } };
                    const ids = [2]Id{ try p.node(x), try p.node(y) };
                    return .{ .length = .{ .node = try p.table.add(p.allocator, .{ .sum = try p.table.addRange(p.allocator, &ids) }) } };
                },
            },
        }
    }

    fn mul(p: *Parser, a: Typed, b: Typed) Error!Typed {
        switch (a) {
            .number => |x| switch (b) {
                .number => |y| return .{ .number = x * y },
                .length => |y| return p.scaleLength(y, x),
                .angle => |y| return .{ .angle = x * y },
            },
            .angle => |x| switch (b) {
                .number => |y| return .{ .angle = x * y },
                .length, .angle => return error.Invalid,
            },
            .length => |x| switch (b) {
                .number => |y| return p.scaleLength(x, y),
                .length, .angle => return error.Invalid,
            },
        }
    }

    fn scaleLength(p: *Parser, v: Value, factor: f32) Error!Typed {
        // A term added with `+` is scaled by 1: it stays the node it is (a scale node
        // would print as `(min(…)) * 1`).
        if (factor == 1) return .{ .length = v };
        return switch (v) {
            .linear => |l| .{ .length = .{ .linear = l.scale(factor) } },
            .node => |id| .{ .length = .{ .node = try p.table.add(p.allocator, .{ .scale = .{ .child = id, .factor = factor } }) } },
        };
    }

    fn minMax(p: *Parser, comptime op: enum { min, max }, args: []const Typed) Error!Typed {
        switch (args[0]) {
            .number => {
                var result: f32 = args[0].number;
                for (args[1..]) |arg| switch (arg) {
                    .number => |n| result = if (op == .min) @min(result, n) else @max(result, n),
                    .length, .angle => return error.Invalid,
                };
                return .{ .number = result };
            },
            .angle => {
                var result: f32 = args[0].angle;
                for (args[1..]) |arg| switch (arg) {
                    .angle => |n| result = if (op == .min) @min(result, n) else @max(result, n),
                    .length, .number => return error.Invalid,
                };
                return .{ .angle = result };
            },
            .length => {},
        }
        for (args) |arg| if (arg != .length) return error.Invalid;
        // Comparable without context: all linear, in the same single unit.
        fold: {
            var unit: ?Linear.SoleUnit = null;
            for (args) |arg| {
                if (arg.length != .linear) break :fold;
                const u = arg.length.linear.soleUnit() orelse break :fold;
                const zero = arg.length.linear.isZero();
                if (zero) continue;
                if (unit == null) unit = u else if (unit.? != u) break :fold;
            }
            const u = unit orelse Linear.sole_px;
            var result = args[0].length.linear.component(u);
            for (args[1..]) |arg| {
                const v = arg.length.linear.component(u);
                result = if (op == .min) @min(result, v) else @max(result, v);
            }
            return .{ .length = .{ .linear = Linear.ofComponent(u, result) } };
        }
        var ids: std.ArrayListUnmanaged(Id) = .empty;
        defer ids.deinit(p.allocator);
        for (args) |arg| try ids.append(p.allocator, try p.node(arg.length));
        const r = try p.table.addRange(p.allocator, ids.items);
        return .{ .length = .{ .node = try p.table.add(p.allocator, if (op == .min) .{ .min = r } else .{ .max = r }) } };
    }

    fn clamp(p: *Parser, args: [3]Typed) Error!Typed {
        if (args[0] == .number and args[1] == .number and args[2] == .number) {
            return .{ .number = @max(args[0].number, @min(args[1].number, args[2].number)) };
        }
        if (args[0] == .angle and args[1] == .angle and args[2] == .angle) {
            return .{ .angle = @max(args[0].angle, @min(args[1].angle, args[2].angle)) };
        }
        for (args) |arg| if (arg != .length) return error.Invalid;
        // Comparable without context (all linear in one unit): clamp(MIN, VAL, MAX) =
        // max(MIN, min(VAL, MAX)) folds. Otherwise it stays a clamp() node, which
        // serializes as one (CSS Values 4 §10.13, Chromium measured).
        const comparable = blk: {
            var unit: ?Linear.SoleUnit = null;
            for (args) |arg| {
                if (arg.length != .linear) break :blk false;
                const u = arg.length.linear.soleUnit() orelse break :blk false;
                if (arg.length.linear.isZero()) continue;
                if (unit == null) unit = u else if (unit.? != u) break :blk false;
            }
            break :blk true;
        };
        if (comparable) {
            const inner = try p.minMax(.min, &.{ args[1], args[2] });
            return p.minMax(.max, &.{ args[0], inner });
        }
        const ids: [3]Id = .{ try p.node(args[0].length), try p.node(args[1].length), try p.node(args[2].length) };
        return .{ .length = .{ .node = try p.table.add(p.allocator, .{ .clamp = ids }) } };
    }

    fn node(p: *Parser, v: Value) Error!Id {
        return switch (v) {
            .node => |id| id,
            .linear => |l| try p.table.add(p.allocator, .{ .linear = l }),
        };
    }
};

/// Parses the math function at `function_index` as a <length> or
/// <length-percentage> (per `options`). Null if it is not a math function
/// or not valid. Nodes of a value that does not fold are added to `table`.
pub fn parseLength(
    ast: Ast,
    source_code: SourceCode,
    table: *Table,
    allocator: Allocator,
    function_index: Ast.Index,
    options: Options,
) Allocator.Error!?Value {
    var p: Parser = .{ .ast = ast, .source_code = source_code, .table = table, .allocator = allocator, .options = options };
    const typed = p.function(function_index) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return null,
    };
    return switch (typed) {
        .number => |n| if (n == 0) .{ .linear = .{} } else null,
        .length => |v| v,
        .angle => null,
    };
}

/// Parses the math function at `function_index` as an <angle> (CSS Values 4 §7.1),
/// in degrees. Null if it is not a math function or not an angle.
pub fn parseAngle(ast: Ast, source_code: SourceCode, table: *Table, allocator: Allocator, function_index: Ast.Index) Allocator.Error!?f32 {
    return parseAngleWith(ast, source_code, table, allocator, function_index, &.{});
}

/// `parseAngle` with the channel keywords of a relative color bound.
pub fn parseAngleWith(ast: Ast, source_code: SourceCode, table: *Table, allocator: Allocator, function_index: Ast.Index, channels: []const SourceCode.KV(f32)) Allocator.Error!?f32 {
    var p: Parser = .{ .ast = ast, .source_code = source_code, .table = table, .allocator = allocator, .options = .{ .percentages = false, .viewport_width_px = 0, .viewport_height_px = 0, .channels = channels } };
    const typed = p.function(function_index) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return null,
    };
    return switch (typed) {
        .angle => |a| a,
        .number, .length => null,
    };
}

/// Degrees per unit of the angle unit at `unit_index` (CSS Values 4 §7.1), or null.
pub fn angleFactor(source_code: SourceCode, ast: Ast, unit_index: Ast.Index) ?f32 {
    return source_code.mapIdentifierValue(unit_index.location(ast), f32, &.{
        .{ "deg", 1.0 },
        .{ "grad", 0.9 },
        .{ "rad", 180.0 / std.math.pi },
        .{ "turn", 360.0 },
    });
}

pub const NumberOrLength = union(enum) {
    number: f32,
    length: Value,
};

/// Parses the math function at `function_index` as a <number> or a
/// <length-percentage> (CSS Values 4 §10.7: the type of the calculation
/// decides), for a property that takes either. Null if it is not valid.
pub fn parseNumberOrLength(
    ast: Ast,
    source_code: SourceCode,
    table: *Table,
    allocator: Allocator,
    function_index: Ast.Index,
    options: Options,
) Allocator.Error!?NumberOrLength {
    var p: Parser = .{ .ast = ast, .source_code = source_code, .table = table, .allocator = allocator, .options = options };
    const typed = p.function(function_index) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Invalid => return null,
    };
    return switch (typed) {
        .number => |n| .{ .number = n },
        .length => |v| .{ .length = v },
        .angle => null,
    };
}

/// Whether the function at `index` is one of the math functions.
pub fn isMathFunction(source_code: SourceCode, ast: Ast, index: Ast.Index) bool {
    if (index.tag(ast) != .function) return false;
    return source_code.mapIdentifierValue(index.location(ast), void, &.{
        .{ "calc", {} },
        .{ "min", {} },
        .{ "max", {} },
        .{ "clamp", {} },
    }) != null;
}
