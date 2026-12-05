//! The transformation matrix of an element (CSS Transforms 1 §2, §12; Transforms 2
//! §6, §16), from its computed `transform`, `translate`, `rotate`, `scale` and
//! `transform-origin` and its reference box (§5 `transform-box`).
//!
//! Matrices are 4x4, column-major, as the specification names them: `m[0]` = m11,
//! `m[1]` = m12, `m[2]` = m13, `m[3]` = m14, `m[4]` = m21, …, `m[12]` = m41 (the x
//! translation), `m[13]` = m42. A point (x, y, z, w) maps to (m11 x + m21 y + m31 z +
//! m41 w, …). Every parsed function keeps the fourth row (m14, m24, m34, m44) at
//! (0, 0, 0, 1) — perspective is not parsed (types.TransformFunction) — so a matrix is
//! affine in 3D, and flattening it into the parent's plane (`transform-style: flat`,
//! Transforms 2 §4.1.3) is the 2D affine map of its x / y rows: `flatten`.
//!
//! Computed in f64, as Blink computes its TransformationMatrix: `rotate(90deg)`
//! serializes with m11 = 6.12323e-17 there, not 0.

const std = @import("std");
const zss = @import("../zss.zig");
const types = zss.values.types;
const calc = zss.values.calc;
const groups = zss.values.groups;

pub const Mat4 = [16]f64;

pub const identity: Mat4 = .{ 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1 };

/// A 2D affine map, as Cairo's: x' = xx x + xy y + x0, y' = yx x + yy y + y0.
pub const Affine = struct {
    xx: f64 = 1,
    yx: f64 = 0,
    xy: f64 = 0,
    yy: f64 = 1,
    x0: f64 = 0,
    y0: f64 = 0,

    pub const identity_map: Affine = .{};

    pub fn apply(a: Affine, x: f64, y: f64) [2]f64 {
        return .{ a.xx * x + a.xy * y + a.x0, a.yx * x + a.yy * y + a.y0 };
    }

    /// `a` after `b`: the map of a point first through `b`, then through `a`.
    pub fn compose(a: Affine, b: Affine) Affine {
        return .{
            .xx = a.xx * b.xx + a.xy * b.yx,
            .yx = a.yx * b.xx + a.yy * b.yx,
            .xy = a.xx * b.xy + a.xy * b.yy,
            .yy = a.yx * b.xy + a.yy * b.yy,
            .x0 = a.xx * b.x0 + a.xy * b.y0 + a.x0,
            .y0 = a.yx * b.x0 + a.yy * b.y0 + a.y0,
        };
    }

    pub fn determinant(a: Affine) f64 {
        return a.xx * a.yy - a.xy * a.yx;
    }

    /// Transforms 1 §8: a non-invertible matrix — the object is not displayed.
    pub fn invertible(a: Affine) bool {
        const d = a.determinant();
        return d != 0 and std.math.isFinite(d);
    }

    pub fn inverse(a: Affine) ?Affine {
        if (!a.invertible()) return null;
        const d = a.determinant();
        const xx = a.yy / d;
        const yx = -a.yx / d;
        const xy = -a.xy / d;
        const yy = a.xx / d;
        return .{ .xx = xx, .yx = yx, .xy = xy, .yy = yy, .x0 = -(xx * a.x0 + xy * a.y0), .y0 = -(yx * a.x0 + yy * a.y0) };
    }

    pub fn isIdentity(a: Affine) bool {
        return a.xx == 1 and a.yx == 0 and a.xy == 0 and a.yy == 1 and a.x0 == 0 and a.y0 == 0;
    }

    /// A pure translation (or the identity): axis-aligned rectangles stay so, with the
    /// same size.
    pub fn isTranslation(a: Affine) bool {
        return a.xx == 1 and a.yx == 0 and a.xy == 0 and a.yy == 1;
    }

    /// The bounding box [x, y, w, h] of the rectangle [x, y, w, h] mapped by `a`
    /// (CSSOM View §6: the box of a transformed border box).
    pub fn boundsOf(a: Affine, r: [4]f64) [4]f64 {
        const corners = [4][2]f64{ a.apply(r[0], r[1]), a.apply(r[0] + r[2], r[1]), a.apply(r[0], r[1] + r[3]), a.apply(r[0] + r[2], r[1] + r[3]) };
        var x0 = corners[0][0];
        var y0 = corners[0][1];
        var x1 = x0;
        var y1 = y0;
        for (corners[1..]) |p| {
            x0 = @min(x0, p[0]);
            y0 = @min(y0, p[1]);
            x1 = @max(x1, p[0]);
            y1 = @max(y1, p[1]);
        }
        return .{ x0, y0, x1 - x0, y1 - y0 };
    }
};

/// `a × b` (post-multiplication: `b` acts first on a point).
pub fn multiply(a: Mat4, b: Mat4) Mat4 {
    var r: Mat4 = undefined;
    for (0..4) |col| {
        for (0..4) |row| {
            var sum: f64 = 0;
            for (0..4) |k| sum += a[k * 4 + row] * b[col * 4 + k];
            r[col * 4 + row] = sum;
        }
    }
    return r;
}

pub fn translation(x: f64, y: f64, z: f64) Mat4 {
    var m = identity;
    m[12] = x;
    m[13] = y;
    m[14] = z;
    return m;
}

pub fn scaling(x: f64, y: f64, z: f64) Mat4 {
    var m = identity;
    m[0] = x;
    m[5] = y;
    m[10] = z;
    return m;
}

/// sin and cos of an angle in degrees, exact (0, 1, -1) at multiples of 90 degrees as
/// Blink's `gfx::SinCosDegrees`: `rotate(90deg)` is `matrix(0, 1, -1, 0, 0, 0)` there.
fn sinCosDegrees(degrees: f64) [2]f64 {
    const quarters = degrees / 90.0;
    if (quarters == @floor(quarters) and @abs(quarters) < 1e15) {
        const n: i64 = @mod(@as(i64, @intFromFloat(quarters)), 4);
        return switch (n) {
            0 => .{ 0, 1 },
            1 => .{ 1, 0 },
            2 => .{ 0, -1 },
            else => .{ -1, 0 },
        };
    }
    const radians = degrees * std.math.pi / 180.0;
    return .{ @sin(radians), @cos(radians) };
}

/// Transforms 2 §16: rotation by `degrees` about [x, y, z] (normalized; a zero vector
/// is no rotation, as in Blink). The §16 terms written with the full angle:
/// 2·sc = sin α, 2·sq = 1 − cos α.
pub fn rotation(axis: [3]f32, degrees: f64) Mat4 {
    var x: f64 = axis[0];
    var y: f64 = axis[1];
    var z: f64 = axis[2];
    const length = @sqrt(x * x + y * y + z * z);
    if (length == 0 or !std.math.isFinite(length)) return identity;
    x /= length;
    y /= length;
    z /= length;
    const sc = sinCosDegrees(degrees);
    const sin = sc[0];
    const t = 1 - sc[1];
    var m = identity;
    m[0] = 1 - (y * y + z * z) * t;
    m[1] = x * y * t + z * sin;
    m[2] = x * z * t - y * sin;
    m[4] = x * y * t - z * sin;
    m[5] = 1 - (x * x + z * z) * t;
    m[6] = y * z * t + x * sin;
    m[8] = x * z * t + y * sin;
    m[9] = y * z * t - x * sin;
    m[10] = 1 - (x * x + y * y) * t;
    return m;
}

/// Transforms 1 §12: skew(α, β): m21 = tan α, m12 = tan β.
pub fn skewing(ax_degrees: f64, ay_degrees: f64) Mat4 {
    var m = identity;
    m[4] = @tan(ax_degrees * std.math.pi / 180.0);
    m[1] = @tan(ay_degrees * std.math.pi / 180.0);
    return m;
}

/// What a length or percentage in a transform resolves against.
pub const Context = struct {
    table: *const calc.Table,
    font_size: f32,
    root_font_size: f32,
    /// For a math function of a shared list, whose own record is still pending.
    metrics: calc.MetricsRef = .none,
};

/// A <length-percentage> in px against `base` (the reference box's width or height).
pub fn lengthPercentage(ctx: Context, v: types.LengthPercentage, base: f64) f64 {
    return switch (v) {
        .px => |px| clampLength(px),
        .em => |em| clampLength(@as(f64, em) * ctx.font_size),
        .rem => |rem| clampLength(@as(f64, rem) * ctx.root_font_size),
        .percentage => |p| @as(f64, p.number) / 100.0 * base,
        .calc => |c| ctx.table.eval(c.id, .{ .font_size = if (c.font_size != 0) c.font_size else ctx.font_size, .root_font_size = if (c.root_font_size != 0) c.root_font_size else ctx.root_font_size, .metrics = ctx.table.metricsOf(if (c.metrics == .pending) ctx.metrics else c.metrics) }, @floatCast(base)) orelse 0,
    };
}

/// A computed length within the range layout units hold, as Blink clamps a `Length`
/// (±(INT_MAX / 64 − 2) px, `ClampToCSSLengthRange`; measured: `translateX(1e10px)` is
/// `matrix(1, 0, 0, 1, 3.35544e+07, 0)`).
fn clampLength(px: f64) f64 {
    return std.math.clamp(px, -33554429, 33554429);
}

/// The matrix of one transform function in a reference box of `w` × `h`.
pub fn functionMatrix(ctx: Context, f: types.TransformFunction, w: f64, h: f64) Mat4 {
    return switch (f) {
        .matrix => |mat| blk: {
            var m: Mat4 = undefined;
            for (&m, mat.m) |*d, s| d.* = s;
            break :blk m;
        },
        .translate => |t| translation(lengthPercentage(ctx, t.x, w), lengthPercentage(ctx, t.y, h), lengthPercentage(ctx, t.z, 0)),
        .scale => |s| scaling(s[0], s[1], s[2]),
        .rotate => |r| rotation(r.axis, r.angle),
        .skew => |s| skewing(s[0], s[1]),
    };
}

/// The product of a <transform-list> (Transforms 1 §3.2: the resolved value of
/// `transform` serializes it).
pub fn listMatrix(ctx: Context, list: *const types.TransformList, w: f64, h: f64) Mat4 {
    var m = identity;
    for (list.functions) |f| m = multiply(m, functionMatrix(ctx, f, w, h));
    return m;
}

/// The reference box (Transforms 1 §5) of an element with a CSS layout box: the
/// content box for `content-box` and `fill-box`, the border box otherwise.
pub fn usesContentBox(box: types.TransformBox) bool {
    return switch (box) {
        .content_box, .fill_box => true,
        .border_box, .stroke_box, .view_box => false,
    };
}

/// The element's transformation matrix (Transforms 2 §6) for the reference box
/// `ref` = [x, y, w, h] in the coordinates the result maps: identity matrix,
/// translate by the origin, by `translate`, rotate by `rotate`, scale by `scale`,
/// multiply by the `transform` list, translate back by the origin.
pub fn elementMatrix(table: *const calc.Table, t: anytype, ref: [4]f64, font_size: f32, root_font_size: f32) Mat4 {
    const ctx: Context = .{ .table = table, .font_size = font_size, .root_font_size = root_font_size };
    const ox = ref[0] + lengthPercentage(ctx, t.origin.x, ref[2]);
    const oy = ref[1] + lengthPercentage(ctx, t.origin.y, ref[3]);
    const oz = lengthPercentage(ctx, t.origin.z, 0);
    var m = translation(ox, oy, oz);
    switch (t.translate) {
        .none => {},
        .xyz => |v| m = multiply(m, translation(lengthPercentage(ctx, v.x, ref[2]), lengthPercentage(ctx, v.y, ref[3]), lengthPercentage(ctx, v.z, 0))),
    }
    switch (t.rotate) {
        .none => {},
        .axis_angle => |r| m = multiply(m, rotation(r.axis, r.angle)),
    }
    switch (t.scale) {
        .none => {},
        .xyz => |s| m = multiply(m, scaling(s[0], s[1], s[2])),
    }
    switch (t.transform) {
        .none => {},
        .list => |l| {
            const list_ctx: Context = .{ .table = table, .font_size = if (l.font_size != 0) l.font_size else font_size, .root_font_size = if (l.root_font_size != 0) l.root_font_size else root_font_size, .metrics = l.metrics };
            m = multiply(m, listMatrix(list_ctx, l.list, ref[2], ref[3]));
        },
    }
    return multiply(m, translation(-ox, -oy, -oz));
}

/// Whether the element has a transform at all (`t`: the `transform` group's
/// specified or computed values): any of the four properties other than `none`
/// (Transforms 2 §5: an identity such as `translate: 0px` counts) — it establishes a
/// stacking context and a containing block for all descendants.
pub fn transformed(t: anytype) bool {
    return t.transform != .none or t.translate != .none or t.rotate != .none or t.scale != .none;
}

/// The group has its initial values.
pub fn isInitial(t: anytype) bool {
    const initial = groups.Transform.initial_values;
    return !transformed(t) and std.meta.eql(t.origin, initial.origin) and t.box == initial.box;
}

/// The 2D map of a matrix flattened into its parent's plane (Transforms 2 §4.1.3,
/// `transform-style: flat`): the plane z = 0 mapped, z dropped.
pub fn flatten(m: Mat4) Affine {
    return .{ .xx = m[0], .yx = m[1], .xy = m[4], .yy = m[5], .x0 = m[12], .y0 = m[13] };
}

/// Transforms 2 §2: a 2D matrix (m31, m32, m13, m23, m43, m14, m24, m34 are 0, m33
/// and m44 are 1).
pub fn is2D(m: Mat4) bool {
    return m[8] == 0 and m[9] == 0 and m[2] == 0 and m[6] == 0 and m[14] == 0 and m[3] == 0 and m[7] == 0 and m[11] == 0 and m[10] == 1 and m[15] == 1;
}

test "rotation and composition" {
    const r = rotation(.{ 0, 0, 1 }, 90);
    const p = flatten(r).apply(1, 0);
    try std.testing.expectApproxEqAbs(@as(f64, 0), p[0], 1e-12);
    try std.testing.expectApproxEqAbs(@as(f64, 1), p[1], 1e-12);
    const m = multiply(translation(10, 0, 0), scaling(2, 2, 1));
    const q = flatten(m).apply(1, 1);
    try std.testing.expectEqual(@as(f64, 12), q[0]);
    try std.testing.expectEqual(@as(f64, 2), q[1]);
    const inv = flatten(m).inverse().?;
    const back = inv.apply(q[0], q[1]);
    try std.testing.expectApproxEqAbs(@as(f64, 1), back[0], 1e-12);
}
