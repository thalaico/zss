//! Multi-column layout, one column set (CSS Multi-column Layout 1 §2, §3.4, §7, §8; CSS
//! Fragmentation 3 §4.4, §5.2), as Blink lays it out (`ColumnLayoutAlgorithm`,
//! `ColumnBalancer`; measured, `tests/playwright/multicol-layout-probe.cjs`).
//!
//! A multicol container (§2: `column-count` or `column-width` not `auto`) is a block
//! container that establishes an independent formatting context. Its children are
//! generated against the column width W (`BoxGen` narrows the containing block it pushes,
//! `flow.setupContainer`) and laid out once as one strip, in normal flow
//! (`flow.offsetChildBlocks`); `place` then cuts the strip into columns of height H at
//! break points between the container's in-flow children (class A, Fragmentation 3 §4.4):
//! column k is moved by (k·(W + gap), −its start in the strip).
//!
//! - §3.4: N and W from `column-count`, `column-width`, the gap and the content width U;
//!   W is `(U + gap) / N − gap` in layout units (truncated), column k starts at
//!   `k·(U + gap) / N` rounded to the nearest unit (Blink, measured at 6 widths).
//! - §4.1: `column-gap: normal` is 1em.
//! - Fragmentation 3 §5.2: a margin adjoining an unforced break is truncated; one after a
//!   forced break (`break-before` / `break-after: column`) is kept.
//! - §7 `column-fill: balance` (and any fill when the height is not constrained):
//!   Blink's balancer — an initial guess from the strip's runs between forced breaks
//!   (N − runs implicit breaks given one at a time to the run with the largest
//!   `size / (breaks + 1)`, rounded up), at least the tallest unbreakable piece; then,
//!   while the content needs more than N columns, the height grows by the minimal space
//!   shortage (the least any piece missed its column end by). Clamped by a definite
//!   height (or `max-height`). `column-fill: auto` with a definite height fills the
//!   columns in turn at that height.
//! - §8: content past the N-th column goes into further columns in the inline direction.
//!
//! Not done: breaks inside the container's children (class B, between a box and its
//! children; class C, between line boxes; a fixed-height empty block that Blink splits;
//! `orphans` / `widows`): each in-flow child is placed whole, as if it had
//! `break-inside: avoid`. `break-before` / `break-after: avoid*` between children;
//! `column-span: all` (spanners), nested fragmentation, column rules (painting),
//! one rect per fragment for `getClientRects`, intrinsic sizes of the container (its
//! content's, as one column), floats in the container (laid out in the strip), the
//! static position of an absolutely positioned child (in the strip).

const std = @import("std");

const zss = @import("../zss.zig");
const Unit = zss.math.Unit;
const NodeId = zss.Environment.NodeId;
const Layout = zss.Layout;
const Subtree = zss.BoxTree.Subtree;
const types = zss.values.types;
const solve = @import("./solve.zig");

/// The used columns of a multicol container (§3.4).
pub const Columns = struct {
    /// N.
    count: u31,
    /// W, the column width.
    width: Unit,
    gap: Unit,
    /// U, the content width the columns were made from.
    content_w: Unit,
    fill: types.ColumnFill,

    /// The inline offset of column `k` from the content box (Blink: rounded to the
    /// nearest layout unit; `k` past N: overflow columns, §8).
    pub fn x(c: Columns, k: u32) Unit {
        const span: i64 = @as(i64, c.content_w) + c.gap;
        const n: i64 = c.count;
        return @intCast(@divFloor(2 * @as(i64, k) * span + n, 2 * n));
    }
};

/// The multicol style of element `node`, null when it is no multicol container.
pub const Style = struct { multicol: zss.values.groups.Tag.ComputedValues(.multicol), gap: types.Gap, basis: types.FontBasis };

pub fn styleOf(layout: *const Layout, node: NodeId) ?Style {
    const m = layout.computer.committedValue(.box_gen, .multicol, node) orelse return null;
    if (!isContainer(m)) return null;
    const box_style = layout.computer.committedValue(.box_gen, .box_style, node) orelse return null;
    return .{ .multicol = m, .gap = box_style.column_gap, .basis = layout.computer.fontBasisForNode(.box_gen, node) };
}

/// §2: `column-count` or `column-width` is not `auto`.
pub fn isContainer(m: zss.values.groups.Tag.ComputedValues(.multicol)) bool {
    return m.column_count != .auto or m.column_width != .auto;
}

/// §3.4: the used column count and width for content width `u`.
pub fn columns(env: *const zss.Environment, m: zss.values.groups.Tag.ComputedValues(.multicol), gap_value: types.Gap, basis: types.FontBasis, u: Unit) Columns {
    // §4.1: `normal` is 1em in a multicol container; a percentage is of U.
    const gap: Unit = switch (gap_value) {
        .normal => solve.positiveLength(.px, basis.font_size),
        else => solve.gap(env, gap_value, basis, u),
    };
    const width: ?Unit = switch (m.column_width) {
        .auto => null,
        .px => |p| solve.positiveLength(.px, p),
        .calc => |c| solve.positiveCalc(env, basis.calc(c), null) orelse 0,
        else => null,
    };
    const count: ?u31 = switch (m.column_count) {
        .auto => null,
        .integer => |n| @max(1, n),
    };
    const n: u31 = if (width) |w| blk: {
        // max(1, floor((U + gap) / (width + gap))), at most `column-count`.
        const per = @max(1, w +| gap);
        const fit: u31 = @intCast(@max(1, @min(std.math.maxInt(u31), @divFloor(@max(0, u +| gap), per))));
        break :blk if (count) |c| @min(c, fit) else fit;
    } else count orelse 1;
    const span: i64 = @as(i64, u) + gap;
    const w: Unit = @intCast(@max(0, @divTrunc(span, n) - gap));
    return .{ .count = n, .width = w, .gap = gap, .content_w = u, .fill = m.column_fill };
}

/// A piece of the strip: an in-flow child of the container, placed whole.
const Piece = struct {
    index: Subtree.Size,
    /// Its border box's block offset in the strip, and height.
    top: Unit,
    height: Unit,
    margin_top: Unit,
    margin_bottom: Unit,
    /// A forced break before it (its `break-before`, or the previous piece's
    /// `break-after`, is `column`).
    forced: bool,
};

const Placement = struct {
    /// Columns used.
    used: u32,
    /// The least amount a piece missed its column's end by; null when all fit.
    shortage: ?Unit,
    /// A piece at the start of its column does not fit in it.
    violation: bool,
};

const Spot = struct { col: u32, y: Unit };

/// Place the pieces in columns `h` high: each piece's column and block offset in
/// it (`out`, when not null).
fn place(pieces: []const Piece, h: Unit, out: ?[]Spot) Placement {
    var col: u32 = 0;
    var start: Unit = 0;
    var first = true;
    var shortage: ?Unit = null;
    var violation = false;
    for (pieces, 0..) |p, i| {
        if (p.forced and i > 0) {
            // A margin after a forced break is kept (Fragmentation 3 §5.2).
            col += 1;
            start = p.top - @max(0, p.margin_top);
            first = true;
        }
        var y = p.top - start;
        if (!first and y +| p.height > h) {
            const miss = y +| p.height - h;
            shortage = if (shortage) |s| @min(s, miss) else miss;
            // An unforced break: the margin adjoining it is truncated (§5.2).
            col += 1;
            start = p.top;
            y = 0;
        } else if (first and y +| p.height > h) {
            const miss = y +| p.height - h;
            shortage = if (shortage) |s| @min(s, miss) else miss;
            violation = true;
        }
        if (out) |o| o[i] = .{ .col = col, .y = y };
        first = false;
    }
    return .{ .used = col + 1, .shortage = shortage, .violation = violation };
}

/// Blink's initial column height guess: the strip's runs between forced breaks, N − runs
/// implicit breaks given out one at a time to the run whose `size / (breaks + 1)` is
/// largest, the tallest run's column size (rounded up), at least the tallest piece.
fn initialGuess(pieces: []const Piece, strip_end: Unit, n: u31) Unit {
    var tallest_piece: Unit = 0;
    for (pieces) |p| tallest_piece = @max(tallest_piece, p.height);
    var sizes: [64]Unit = undefined;
    var breaks: [64]u32 = @splat(0);
    var runs: usize = 0;
    var run_start: Unit = 0;
    for (pieces, 0..) |p, i| {
        if (i > 0 and p.forced and runs + 1 < sizes.len) {
            const prev = pieces[i - 1];
            sizes[runs] = prev.top +| prev.height +| @max(0, prev.margin_bottom) - run_start;
            runs += 1;
            run_start = p.top - @max(0, p.margin_top);
        }
    }
    sizes[runs] = strip_end - run_start;
    runs += 1;
    var tallest_run: Unit = 0;
    for (sizes[0..runs]) |s| tallest_run = @max(tallest_run, s);
    if (tallest_piece >= tallest_run) return tallest_piece;
    var left: i64 = @as(i64, n) - @as(i64, @intCast(runs));
    while (left > 0) : (left -= 1) {
        var best: usize = 0;
        var best_size: i64 = -1;
        for (sizes[0..runs], breaks[0..runs], 0..) |s, b, r| {
            const each = ceilDiv(s, b + 1);
            if (each > best_size) {
                best_size = each;
                best = r;
            }
        }
        breaks[best] += 1;
    }
    var guess: Unit = 0;
    for (sizes[0..runs], breaks[0..runs]) |s, b| guess = @max(guess, @as(Unit, @intCast(ceilDiv(s, b + 1))));
    return @max(guess, tallest_piece);
}

fn ceilDiv(a: Unit, b: u32) i64 {
    return std.math.divCeil(i64, @max(0, a), b) catch 0;
}

/// Lay out the strip of multicol block `index` (`skip` with its descendants), its
/// children positioned in one column by `flow.offsetChildBlocks`, ending at
/// `strip_end`, into `cols`. `definite` is the content height when it is definite,
/// `max_h` the content-box `max-height`. Returns the column height H, the content
/// height the container takes when its own is `auto`.
pub fn layOut(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size, cols: Columns, strip_end: Unit, definite: ?Unit, max_h: Unit) Unit {
    const allocator = layout.allocator;
    var pieces: std.ArrayListUnmanaged(Piece) = .empty;
    defer pieces.deinit(allocator);
    var child = index + 1;
    var after_forced = false;
    while (child < index + skip) : (child += subtree.items(.skip)[child]) {
        if (subtree.items(.out_of_flow)[child] or subtree.items(.float_side)[child] != .none) continue;
        const bo = subtree.items(.box_offsets)[child];
        const flags = subtree.items(.intrinsic)[child];
        pieces.append(allocator, .{
            .index = child,
            .top = subtree.items(.offset)[child].y +| bo.border_pos.y,
            .height = bo.border_size.h,
            .margin_top = bo.border_pos.y,
            .margin_bottom = subtree.items(.margins)[child].bottom,
            .forced = after_forced or (subtree.items(.type)[child] == .block and flags.break_before_column),
        }) catch return strip_end;
        after_forced = subtree.items(.type)[child] == .block and flags.break_after_column;
    }
    if (pieces.items.len == 0) return if (definite) |d| d else 0;

    const limit: Unit = if (definite) |d| d else max_h;
    const h: Unit = if (definite != null and cols.fill == .auto) limit else blk: {
        var h = @min(initialGuess(pieces.items, strip_end, cols.count), limit);
        // Stretch by the minimal space shortage until the content fits in N columns
        // (bounded: each round places at least one more piece's end in a column).
        var rounds: usize = 0;
        while (rounds <= pieces.items.len) : (rounds += 1) {
            const r = place(pieces.items, h, null);
            if (r.used <= cols.count and !r.violation) break;
            const s = r.shortage orelse break;
            if (h >= limit) break;
            h = @min(h +| @max(1, s), limit);
        }
        break :blk h;
    };

    const spots = allocator.alloc(Spot, pieces.items.len) catch return h;
    defer allocator.free(spots);
    _ = place(pieces.items, h, spots);
    for (pieces.items, spots) |p, s| {
        subtree.items(.offset)[p.index] = .{ .x = cols.x(s.col), .y = s.y - p.margin_top };
    }
    return h;
}
