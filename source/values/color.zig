//! Colors in their color spaces (CSS Color 4 §4–§10, §18) and their mixing
//! (CSS Color 5 §2–§3). A color written in a function that keeps its space —
//! `lab()`, `lch()`, `oklab()`, `oklch()`, `color()`, the result of `color-mix()` —
//! is a `Float`; what is painted is its sRGB value with each channel clipped
//! (measured: Chromium clips, it does not gamut-map) as RGBA8.
//!
//! The conversions are the sample code of CSS Color 4 §18 (matrices as written
//! there), computed in f64.

const std = @import("std");

pub const Space = enum {
    srgb,
    srgb_linear,
    display_p3,
    display_p3_linear,
    a98_rgb,
    prophoto_rgb,
    rec2020,
    xyz_d50,
    xyz_d65,
    lab,
    lch,
    oklab,
    oklch,
    hsl,
    hwb,

    /// The `<predefined-rgb>` / `<xyz-space>` name as `color()` takes it (CSS Color 4 §10).
    pub const names = [_]struct { []const u8, Space }{
        .{ "srgb", .srgb },
        .{ "srgb-linear", .srgb_linear },
        .{ "display-p3", .display_p3 },
        .{ "display-p3-linear", .display_p3_linear },
        .{ "a98-rgb", .a98_rgb },
        .{ "prophoto-rgb", .prophoto_rgb },
        .{ "rec2020", .rec2020 },
        .{ "xyz", .xyz_d65 },
        .{ "xyz-d50", .xyz_d50 },
        .{ "xyz-d65", .xyz_d65 },
    };

    pub fn name(s: Space) []const u8 {
        return switch (s) {
            .srgb => "srgb",
            .srgb_linear => "srgb-linear",
            .display_p3 => "display-p3",
            .display_p3_linear => "display-p3-linear",
            .a98_rgb => "a98-rgb",
            .prophoto_rgb => "prophoto-rgb",
            .rec2020 => "rec2020",
            .xyz_d50 => "xyz-d50",
            .xyz_d65 => "xyz-d65",
            .lab => "lab",
            .lch => "lch",
            .oklab => "oklab",
            .oklch => "oklch",
            .hsl => "hsl",
            .hwb => "hwb",
        };
    }

    /// The index of the hue component, for the cylindrical spaces.
    pub fn hueIndex(s: Space) ?usize {
        return switch (s) {
            .lch, .oklch => 2,
            .hsl, .hwb => 0,
            else => null,
        };
    }

    /// Whether `color()` writes the space (CSS Color 4 §10).
    pub fn isPredefined(s: Space) bool {
        return switch (s) {
            .lab, .lch, .oklab, .oklch, .hsl, .hwb => false,
            else => true,
        };
    }
};

/// A color: its space, its three components in the space's order and its alpha.
/// NaN is a missing component (`none`, CSS Color 4 §4.4).
pub const Float = struct {
    space: Space,
    c: [3]f32,
    alpha: f32 = 1,

    /// The legacy sRGB color `0xRRGGBBAA`.
    pub fn fromRgba8(rgba: u32) Float {
        return .{
            .space = .srgb,
            .c = .{
                @as(f32, @floatFromInt((rgba >> 24) & 0xff)) / 255.0,
                @as(f32, @floatFromInt((rgba >> 16) & 0xff)) / 255.0,
                @as(f32, @floatFromInt((rgba >> 8) & 0xff)) / 255.0,
            },
            .alpha = @as(f32, @floatFromInt(rgba & 0xff)) / 255.0,
        };
    }

    /// What is painted: sRGB, each channel clipped to [0, 1], as `0xRRGGBBAA`.
    /// A missing component is zero (CSS Color 4 §4.4).
    pub fn toRgba8(f: Float) u32 {
        const rgb = convert(f, .srgb);
        var out: u32 = 0;
        for (rgb.c) |channel| out = (out << 8) | byte(channel);
        return (out << 8) | byte(f.alpha);
    }

    pub fn eql(a: Float, b: Float) bool {
        if (a.space != b.space) return false;
        for (a.c ++ [1]f32{a.alpha}, b.c ++ [1]f32{b.alpha}) |x, y| {
            if (std.math.isNan(x) != std.math.isNan(y)) return false;
            if (!std.math.isNan(x) and x != y) return false;
        }
        return true;
    }
};

fn byte(v: f32) u32 {
    const x: f64 = if (std.math.isNan(v)) 0 else v;
    return @intFromFloat(@round(std.math.clamp(x, 0, 1) * 255.0));
}

fn orZero(v: f32) f64 {
    return if (std.math.isNan(v)) 0 else v;
}

// ---- conversions (CSS Color 4 §18) ----------------------------------------------

const V3 = [3]f64;
const M3 = [3][3]f64;

fn mul(m: M3, v: V3) V3 {
    var out: V3 = undefined;
    for (0..3) |i| out[i] = m[i][0] * v[0] + m[i][1] * v[1] + m[i][2] * v[2];
    return out;
}

const lin_srgb_to_xyz: M3 = .{
    .{ 506752.0 / 1228815.0, 87881.0 / 245763.0, 12673.0 / 70218.0 },
    .{ 87098.0 / 409605.0, 175762.0 / 245763.0, 12673.0 / 175545.0 },
    .{ 7918.0 / 409605.0, 87881.0 / 737289.0, 1001167.0 / 1053270.0 },
};
const xyz_to_lin_srgb: M3 = .{
    .{ 12831.0 / 3959.0, -329.0 / 214.0, -1974.0 / 3959.0 },
    .{ -851781.0 / 878810.0, 1648619.0 / 878810.0, 36519.0 / 878810.0 },
    .{ 705.0 / 12673.0, -2585.0 / 12673.0, 705.0 / 667.0 },
};
const lin_p3_to_xyz: M3 = .{
    .{ 608311.0 / 1250200.0, 189793.0 / 714400.0, 198249.0 / 1000160.0 },
    .{ 35783.0 / 156275.0, 247089.0 / 357200.0, 198249.0 / 2500400.0 },
    .{ 0.0, 32229.0 / 714400.0, 5220557.0 / 5000800.0 },
};
const xyz_to_lin_p3: M3 = .{
    .{ 446124.0 / 178915.0, -333277.0 / 357830.0, -72051.0 / 178915.0 },
    .{ -14852.0 / 17905.0, 63121.0 / 35810.0, 423.0 / 17905.0 },
    .{ 11844.0 / 330415.0, -50337.0 / 660830.0, 316169.0 / 330415.0 },
};
const lin_prophoto_to_xyz_d50: M3 = .{
    .{ 0.79776664490064230, 0.13518129740053308, 0.03134773412839220 },
    .{ 0.28807482881940130, 0.71183523424187300, 0.00008993693872564 },
    .{ 0.0, 0.0, 0.82510460251046020 },
};
const xyz_d50_to_lin_prophoto: M3 = .{
    .{ 1.34578688164715830, -0.25557208737979464, -0.05110186497554526 },
    .{ -0.54463070512490190, 1.50824774284514680, 0.02052744743642139 },
    .{ 0.0, 0.0, 1.21196754563894520 },
};
const lin_a98_to_xyz: M3 = .{
    .{ 573536.0 / 994567.0, 263643.0 / 1420810.0, 187206.0 / 994567.0 },
    .{ 591459.0 / 1989134.0, 6239551.0 / 9945670.0, 374412.0 / 4972835.0 },
    .{ 53769.0 / 1989134.0, 351524.0 / 4972835.0, 4929758.0 / 4972835.0 },
};
const xyz_to_lin_a98: M3 = .{
    .{ 1829569.0 / 896150.0, -506331.0 / 896150.0, -308931.0 / 896150.0 },
    .{ -851781.0 / 878810.0, 1648619.0 / 878810.0, 36519.0 / 878810.0 },
    .{ 16779.0 / 1248040.0, -147721.0 / 1248040.0, 1266979.0 / 1248040.0 },
};
const lin_2020_to_xyz: M3 = .{
    .{ 63426534.0 / 99577255.0, 20160776.0 / 139408157.0, 47086771.0 / 278816314.0 },
    .{ 26158966.0 / 99577255.0, 472592308.0 / 697040785.0, 8267143.0 / 139408157.0 },
    .{ 0.0, 19567812.0 / 697040785.0, 295819943.0 / 278816314.0 },
};
const xyz_to_lin_2020: M3 = .{
    .{ 30757411.0 / 17917100.0, -6372589.0 / 17917100.0, -4539589.0 / 17917100.0 },
    .{ -19765991.0 / 29648200.0, 47925759.0 / 29648200.0, 467509.0 / 29648200.0 },
    .{ 792561.0 / 44930125.0, -1921689.0 / 44930125.0, 42328811.0 / 44930125.0 },
};
/// Bradford chromatic adaptation.
const d50_to_d65: M3 = .{
    .{ 0.955473421488075, -0.02309845494876471, 0.06325924320057072 },
    .{ -0.0283697093338637, 1.0099953980813041, 0.021041441191917323 },
    .{ 0.012314014864481998, -0.020507649298898964, 1.330365926242124 },
};
const d65_to_d50: M3 = .{
    .{ 1.0479297925449969, 0.022946870601609652, -0.05019226628920524 },
    .{ 0.02962780877005599, 0.9904344267538799, -0.017073799063418826 },
    .{ -0.009243040646204504, 0.015055191490298152, 0.7518742814281371 },
};
const xyz_to_lms: M3 = .{
    .{ 0.8190224379967030, 0.3619062600528904, -0.1288737815209879 },
    .{ 0.0329836539323885, 0.9292868615863434, 0.0361446663506424 },
    .{ 0.0481771893596242, 0.2642395317527308, 0.6335478284694309 },
};
const lms_to_oklab: M3 = .{
    .{ 0.2104542683093140, 0.7936177747023054, -0.0040720430116193 },
    .{ 1.9779985324311684, -2.4285922420485799, 0.4505937096174110 },
    .{ 0.0259040424655478, 0.7827717124575296, -0.8086757549230774 },
};
const oklab_to_lms: M3 = .{
    .{ 1.0, 0.3963377773761749, 0.2158037573099136 },
    .{ 1.0, -0.1055613458156586, -0.0638541728258133 },
    .{ 1.0, -0.0894841775298119, -1.2914855480194092 },
};
const lms_to_xyz: M3 = .{
    .{ 1.2268798758459243, -0.5578149944602171, 0.2813910456659647 },
    .{ -0.0405757452148008, 1.1122868032803170, -0.0717110580655164 },
    .{ -0.0763729366746601, -0.4214933324022432, 1.5869240198367816 },
};
const d50_white: V3 = .{ 0.3457 / 0.3585, 1.0, (1.0 - 0.3457 - 0.3585) / 0.3585 };

fn signPow(x: f64, e: f64) f64 {
    const s: f64 = if (x < 0) -1 else 1;
    return s * std.math.pow(f64, @abs(x), e);
}

fn srgbFromLinear(c: f64) f64 {
    const a = @abs(c);
    if (a <= 0.0031308) return 12.92 * c;
    const v = 1.055 * std.math.pow(f64, a, 1.0 / 2.4) - 0.055;
    return if (c < 0) -v else v;
}

fn linear(space: Space, c: f64) f64 {
    return switch (space) {
        .srgb, .display_p3 => blk: {
            const a = @abs(c);
            const v = if (a <= 0.04045) a / 12.92 else std.math.pow(f64, (a + 0.055) / 1.055, 2.4);
            break :blk if (c < 0) -v else v;
        },
        .a98_rgb => signPow(c, 563.0 / 256.0),
        .prophoto_rgb => if (@abs(c) <= 16.0 / 512.0) c / 16.0 else signPow(c, 1.8),
        .rec2020 => blk: {
            const alpha = 1.09929682680944;
            const beta = 0.018053968510807;
            const a = @abs(c);
            const v = if (a < beta * 4.5) a / 4.5 else std.math.pow(f64, (a + alpha - 1) / alpha, 1.0 / 0.45);
            break :blk if (c < 0) -v else v;
        },
        else => c,
    };
}

fn gamma(space: Space, c: f64) f64 {
    return switch (space) {
        .srgb, .display_p3 => srgbFromLinear(c),
        .a98_rgb => signPow(c, 256.0 / 563.0),
        .prophoto_rgb => if (@abs(c) >= 1.0 / 512.0) signPow(c, 1.0 / 1.8) else 16 * c,
        .rec2020 => blk: {
            const alpha = 1.09929682680944;
            const beta = 0.018053968510807;
            const a = @abs(c);
            const v = if (a > beta) alpha * std.math.pow(f64, a, 0.45) - (alpha - 1) else 4.5 * a;
            break :blk if (c < 0) -v else v;
        },
        else => c,
    };
}

const ka: f64 = 24389.0 / 27.0;
const eps: f64 = 216.0 / 24389.0;

fn labToXyzD50(lab: V3) V3 {
    const f1 = (lab[0] + 16) / 116;
    const f0 = lab[1] / 500 + f1;
    const f2 = f1 - lab[2] / 200;
    const x = if (f0 * f0 * f0 > eps) f0 * f0 * f0 else (116 * f0 - 16) / ka;
    const y = if (lab[0] > ka * eps) f1 * f1 * f1 else lab[0] / ka;
    const z = if (f2 * f2 * f2 > eps) f2 * f2 * f2 else (116 * f2 - 16) / ka;
    return .{ x * d50_white[0], y * d50_white[1], z * d50_white[2] };
}

fn xyzD50ToLab(xyz: V3) V3 {
    var f: V3 = undefined;
    for (0..3) |i| {
        const v = xyz[i] / d50_white[i];
        f[i] = if (v > eps) std.math.cbrt(v) else (ka * v + 16) / 116;
    }
    return .{ 116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2]) };
}

fn oklabToXyz(lab: V3) V3 {
    const lms = mul(oklab_to_lms, lab);
    return mul(lms_to_xyz, .{ lms[0] * lms[0] * lms[0], lms[1] * lms[1] * lms[1], lms[2] * lms[2] * lms[2] });
}

fn xyzToOklab(xyz: V3) V3 {
    const lms = mul(xyz_to_lms, xyz);
    return mul(lms_to_oklab, .{ std.math.cbrt(lms[0]), std.math.cbrt(lms[1]), std.math.cbrt(lms[2]) });
}

fn polarToRect(lch: V3) V3 {
    const h = std.math.degreesToRadians(lch[2]);
    return .{ lch[0], lch[1] * @cos(h), lch[1] * @sin(h) };
}

/// Lab-like to LCH-like; the hue is missing when the chroma is (about) zero:
/// it is powerless (CSS Color 4 §4.4.1).
fn rectToPolar(lab: V3, achromatic: f64) V3 {
    const c = @sqrt(lab[1] * lab[1] + lab[2] * lab[2]);
    var h = std.math.radiansToDegrees(std.math.atan2(lab[2], lab[1]));
    if (h < 0) h += 360;
    return .{ lab[0], c, if (c <= achromatic) std.math.nan(f64) else h };
}

fn hslToSrgb(hsl: V3) V3 {
    var h = @mod(hsl[0], 360.0);
    if (h < 0) h += 360;
    const s = hsl[1] / 100;
    const l = hsl[2] / 100;
    var out: V3 = undefined;
    for ([_]f64{ 0, 8, 4 }, 0..) |n, i| {
        const k = @mod(n + h / 30, 12);
        const a = s * @min(l, 1 - l);
        out[i] = l - a * @max(-1, @min(@min(k - 3, 9 - k), 1));
    }
    return out;
}

fn srgbToHsl(rgb: V3) V3 {
    const max = @max(rgb[0], @max(rgb[1], rgb[2]));
    const min = @min(rgb[0], @min(rgb[1], rgb[2]));
    var h: f64 = std.math.nan(f64);
    var s: f64 = 0;
    const l = (min + max) / 2;
    const d = max - min;
    if (d != 0) {
        s = if (l == 0 or l == 1) 0 else (max - l) / @min(l, 1 - l);
        if (max == rgb[0]) {
            h = (rgb[1] - rgb[2]) / d + @as(f64, if (rgb[1] < rgb[2]) 6 else 0);
        } else if (max == rgb[1]) {
            h = (rgb[2] - rgb[0]) / d + 2;
        } else {
            h = (rgb[0] - rgb[1]) / d + 4;
        }
        h *= 60;
    }
    // A negative saturation (an out-of-gamut color) turns the hue around.
    if (s < 0) {
        h += 180;
        s = @abs(s);
    }
    if (!std.math.isNan(h) and h >= 360) h -= 360;
    if (s <= 1e-5) h = std.math.nan(f64);
    return .{ h, s * 100, l * 100 };
}

fn hwbToSrgb(hwb: V3) V3 {
    const w = hwb[1] / 100;
    const b = hwb[2] / 100;
    if (w + b >= 1) {
        const gray = w / (w + b);
        return .{ gray, gray, gray };
    }
    const rgb = hslToSrgb(.{ hwb[0], 100, 50 });
    var out: V3 = undefined;
    for (0..3) |i| out[i] = rgb[i] * (1 - w - b) + w;
    return out;
}

fn srgbToHwb(rgb: V3) V3 {
    const hsl = srgbToHsl(rgb);
    const w = @min(rgb[0], @min(rgb[1], rgb[2]));
    const b = 1 - @max(rgb[0], @max(rgb[1], rgb[2]));
    var h = hsl[0];
    if (w + b >= 1 - 1e-5) h = std.math.nan(f64);
    return .{ h, w * 100, b * 100 };
}

/// The color as XYZ D65 (missing components as zero).
fn toXyzD65(f: Float) V3 {
    const v: V3 = .{ orZero(f.c[0]), orZero(f.c[1]), orZero(f.c[2]) };
    return switch (f.space) {
        .srgb, .srgb_linear => mul(lin_srgb_to_xyz, lin3(f.space, v)),
        .display_p3 => mul(lin_p3_to_xyz, lin3(.display_p3, v)),
        .display_p3_linear => mul(lin_p3_to_xyz, v),
        .a98_rgb => mul(lin_a98_to_xyz, lin3(.a98_rgb, v)),
        .rec2020 => mul(lin_2020_to_xyz, lin3(.rec2020, v)),
        .prophoto_rgb => mul(d50_to_d65, mul(lin_prophoto_to_xyz_d50, lin3(.prophoto_rgb, v))),
        .xyz_d65 => v,
        .xyz_d50 => mul(d50_to_d65, v),
        .lab => mul(d50_to_d65, labToXyzD50(v)),
        .lch => mul(d50_to_d65, labToXyzD50(polarToRect(v))),
        .oklab => oklabToXyz(v),
        .oklch => oklabToXyz(polarToRect(v)),
        .hsl => mul(lin_srgb_to_xyz, lin3(.srgb, hslToSrgb(v))),
        .hwb => mul(lin_srgb_to_xyz, lin3(.srgb, hwbToSrgb(v))),
    };
}

fn lin3(space: Space, v: V3) V3 {
    if (space == .srgb_linear) return v;
    return .{ linear(space, v[0]), linear(space, v[1]), linear(space, v[2]) };
}

fn gamma3(space: Space, v: V3) V3 {
    if (space == .srgb_linear) return v;
    return .{ gamma(space, v[0]), gamma(space, v[1]), gamma(space, v[2]) };
}

fn fromXyzD65(xyz: V3, space: Space) V3 {
    return switch (space) {
        .srgb, .srgb_linear => gamma3(space, mul(xyz_to_lin_srgb, xyz)),
        .display_p3 => gamma3(.display_p3, mul(xyz_to_lin_p3, xyz)),
        .display_p3_linear => mul(xyz_to_lin_p3, xyz),
        .a98_rgb => gamma3(.a98_rgb, mul(xyz_to_lin_a98, xyz)),
        .rec2020 => gamma3(.rec2020, mul(xyz_to_lin_2020, xyz)),
        .prophoto_rgb => gamma3(.prophoto_rgb, mul(xyz_d50_to_lin_prophoto, mul(d65_to_d50, xyz))),
        .xyz_d65 => xyz,
        .xyz_d50 => mul(d65_to_d50, xyz),
        .lab => xyzD50ToLab(mul(d65_to_d50, xyz)),
        .lch => rectToPolar(xyzD50ToLab(mul(d65_to_d50, xyz)), 0.0015),
        .oklab => xyzToOklab(xyz),
        .oklch => rectToPolar(xyzToOklab(xyz), 0.000004),
        .hsl => srgbToHsl(gamma3(.srgb, mul(xyz_to_lin_srgb, xyz))),
        .hwb => srgbToHwb(gamma3(.srgb, mul(xyz_to_lin_srgb, xyz))),
    };
}

/// Component categories for carrying missing components forward (CSS Color 4 §12.4).
const Category = enum { red, green, blue, lightness, colorfulness, hue, opponent_a, opponent_b, none };

fn category(space: Space, i: usize) Category {
    return switch (space) {
        .srgb, .srgb_linear, .display_p3, .display_p3_linear, .a98_rgb, .prophoto_rgb, .rec2020 => @as([3]Category, .{ .red, .green, .blue })[i],
        .xyz_d50, .xyz_d65 => .none,
        .lab, .oklab => @as([3]Category, .{ .lightness, .opponent_a, .opponent_b })[i],
        .lch, .oklch => @as([3]Category, .{ .lightness, .colorfulness, .hue })[i],
        .hsl => @as([3]Category, .{ .hue, .colorfulness, .lightness })[i],
        .hwb => @as([3]Category, .{ .hue, .none, .none })[i],
    };
}

/// `f` in `space`. Converting within the same space keeps it as is; otherwise a
/// missing component of `f` stays missing where `space` has an analogous one
/// (CSS Color 4 §12.4), and a powerless hue comes out missing.
pub fn convert(f: Float, space: Space) Float {
    if (f.space == space) return f;
    const v = if ((f.space == .srgb and space == .srgb_linear) or (f.space == .srgb_linear and space == .srgb)) blk: {
        const src: V3 = .{ orZero(f.c[0]), orZero(f.c[1]), orZero(f.c[2]) };
        break :blk if (space == .srgb_linear) lin3(.srgb, src) else gamma3(.srgb, src);
    } else fromXyzD65(toXyzD65(f), space);
    var out: Float = .{ .space = space, .c = undefined, .alpha = f.alpha };
    for (0..3) |i| out.c[i] = @floatCast(v[i]);
    for (0..3) |i| {
        if (!std.math.isNan(f.c[i])) continue;
        const cat = category(f.space, i);
        if (cat == .none) continue;
        for (0..3) |j| if (category(space, j) == cat) {
            out.c[j] = std.math.nan(f32);
        };
    }
    return out;
}

// ---- serialization (CSS Color 4 §15) ---------------------------------------------

/// A component as Chromium prints it: six significant digits, trailing zeros
/// trimmed (`%.6g` without the exponent form); `none` for a missing one.
pub const Number = struct {
    v: f32,

    pub fn format(self: Number, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (std.math.isNan(self.v)) return writer.writeAll("none");
        const v: f64 = if (self.v == 0) 0.0 else self.v;
        if (!std.math.isFinite(v)) return writer.writeAll("0");
        if (@round(v) == v and @abs(v) < 1e15) return writer.print("{d}", .{@as(i64, @intFromFloat(v))});
        const exponent: i32 = @intFromFloat(@floor(@log10(@abs(v))));
        const decimals: usize = @intCast(std.math.clamp(5 - exponent, 0, 12));
        var tmp: [400]u8 = undefined;
        const text = std.fmt.float.render(&tmp, v, .{ .mode = .decimal, .precision = decimals }) catch return error.WriteFailed;
        if (decimals == 0) return writer.writeAll(text);
        var end = text.len;
        while (end > 0 and text[end - 1] == '0') end -= 1;
        if (end > 0 and text[end - 1] == '.') end -= 1;
        if (end == 2 and text[0] == '-' and text[1] == '0') return writer.writeAll("0");
        try writer.writeAll(text[0..end]);
    }
};

/// The serialized form of a color that keeps its space (CSS Color 4 §15.3–§15.5):
/// `lab(L a b)`, `oklch(L C H)`, `color(<space> r g b)`, with ` / A` unless the
/// alpha is 1.
pub fn writeCss(f: Float, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    if (f.space.isPredefined()) {
        try writer.print("color({s} ", .{f.space.name()});
    } else {
        try writer.print("{s}(", .{f.space.name()});
    }
    try writer.print("{f} {f} {f}", .{ Number{ .v = f.c[0] }, Number{ .v = f.c[1] }, Number{ .v = f.c[2] } });
    if (std.math.isNan(f.alpha) or f.alpha != 1) try writer.print(" / {f}", .{Number{ .v = f.alpha }});
    try writer.writeByte(')');
}

// ---- color-mix() (CSS Color 5 §3) -----------------------------------------------

pub const HueMethod = enum { shorter, longer, increasing, decreasing };

/// Mixes `a` (weight `pa`) and `b` (weight `pb`) in `space`: the percentages are
/// already normalized to sum to 1, `alpha_mult` is what the sum was when below
/// 100% (§3.1 step 3 / 6).
pub fn mix(a: Float, pa: f32, b: Float, pb: f32, alpha_mult: f32, space: Space, hue: HueMethod) Float {
    var x = convert(a, space);
    var y = convert(b, space);
    // §12.4: a component missing in one color takes the other's value.
    for (0..3) |i| {
        if (std.math.isNan(x.c[i]) and !std.math.isNan(y.c[i])) x.c[i] = y.c[i];
        if (std.math.isNan(y.c[i]) and !std.math.isNan(x.c[i])) y.c[i] = x.c[i];
    }
    if (std.math.isNan(x.alpha) and !std.math.isNan(y.alpha)) x.alpha = y.alpha;
    if (std.math.isNan(y.alpha) and !std.math.isNan(x.alpha)) y.alpha = x.alpha;
    const hue_i = space.hueIndex();
    if (hue_i) |h| if (!std.math.isNan(x.c[h]) and !std.math.isNan(y.c[h])) {
        // §12.4.2 hue interpolation.
        var h1: f64 = @mod(@as(f64, x.c[h]), 360);
        var h2: f64 = @mod(@as(f64, y.c[h]), 360);
        const d = h2 - h1;
        switch (hue) {
            .shorter => if (d > 180) {
                h1 += 360;
            } else if (d < -180) {
                h2 += 360;
            },
            .longer => if (0 < d and d < 180) {
                h1 += 360;
            } else if (-180 < d and d <= 0) {
                h2 += 360;
            },
            .increasing => if (d < 0) {
                h2 += 360;
            },
            .decreasing => if (0 < d) {
                h1 += 360;
            },
        }
        x.c[h] = @floatCast(h1);
        y.c[h] = @floatCast(h2);
    };
    // §12.3 premultiplied interpolation (not the hue).
    const ax: f64 = if (std.math.isNan(x.alpha)) 1 else x.alpha;
    const ay: f64 = if (std.math.isNan(y.alpha)) 1 else y.alpha;
    const alpha = ax * pa + ay * pb;
    var out: Float = .{ .space = space, .c = undefined, .alpha = undefined };
    for (0..3) |i| {
        if (std.math.isNan(x.c[i])) {
            out.c[i] = std.math.nan(f32);
            continue;
        }
        if (hue_i != null and hue_i.? == i) {
            var v = @as(f64, x.c[i]) * pa + @as(f64, y.c[i]) * pb;
            v = @mod(v, 360);
            out.c[i] = @floatCast(v);
            continue;
        }
        const v = @as(f64, x.c[i]) * ax * pa + @as(f64, y.c[i]) * ay * pb;
        out.c[i] = @floatCast(if (alpha == 0) v else v / alpha);
    }
    out.alpha = @floatCast(alpha * alpha_mult);
    if (std.math.isNan(x.alpha) and std.math.isNan(y.alpha)) out.alpha = std.math.nan(f32);
    return out;
}

test "color conversions round-trip and known values" {
    const red = Float.fromRgba8(0xff0000ff);
    const ok = convert(red, .oklab);
    try std.testing.expectApproxEqAbs(@as(f32, 0.627955), ok.c[0], 2e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.224863), ok.c[1], 2e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.125846), ok.c[2], 2e-5);
    for ([_]Space{ .srgb_linear, .display_p3, .a98_rgb, .prophoto_rgb, .rec2020, .xyz_d50, .xyz_d65, .lab, .lch, .oklab, .oklch, .hsl, .hwb }) |space| {
        const back = convert(convert(red, space), .srgb);
        for (0..3) |i| try std.testing.expectApproxEqAbs(red.c[i], back.c[i], 1e-4);
    }
    // oklch(0.5 0.1 200), measured in Chromium: 0, 116, 122.
    try std.testing.expectEqual(@as(u32, 0x00747aff), (Float{ .space = .oklch, .c = .{ 0.5, 0.1, 200 } }).toRgba8());
    // lab(50 20 30): 161, 105, 69.
    try std.testing.expectEqual(@as(u32, 0xa16945ff), (Float{ .space = .lab, .c = .{ 50, 20, 30 } }).toRgba8());
    // color-mix(in oklch, red, blue): hue 326.643 (shorter arc).
    const m = mix(red, 0.5, Float.fromRgba8(0x0000ffff), 0.5, 1, .oklch, .shorter);
    try std.testing.expectApproxEqAbs(@as(f32, 326.64), m.c[2], 0.05);
}
