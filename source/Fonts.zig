const Fonts = @This();

const std = @import("std");
const icu_import = @import("icu");
const hb = @import("harfbuzz").c;
const types = @import("values/types.zig");
const font_face = @import("font_face.zig");

pub const Handle = enum(u8) {
    invalid,
    sans_serif,
    serif,
    monospace,
    system_ui,
    _,
};

pub const FontEntry = struct {
    hb_font: *hb.hb_font_t,
    ft_face: hb.FT_Face,
    /// The family's other faces (CSS Fonts 4 §5.2 font matching reduced to
    /// the bold / italic axes). Null falls back to the regular face: a run
    /// is then shaped with regular advances, which is what the painter can
    /// draw without a matching face anyway.
    bold: ?Variant = null,
    italic: ?Variant = null,
    bold_italic: ?Variant = null,

    pub const Variant = struct {
        hb_font: *hb.hb_font_t,
        ft_face: hb.FT_Face,
    };

    /// The face for a run's font-weight / font-style (§5.2 step 4, with the
    /// bold threshold at 600 and oblique treated as italic).
    pub fn variantFor(entry: FontEntry, weight: types.FontWeight, style: types.FontStyle) Variant {
        const wants_bold = weight.isBold();
        const wants_italic = style != .normal;
        if (wants_bold and wants_italic) {
            if (entry.bold_italic) |v| return v;
            if (entry.bold) |v| return v;
            if (entry.italic) |v| return v;
        } else if (wants_bold) {
            if (entry.bold) |v| return v;
        } else if (wants_italic) {
            if (entry.italic) |v| return v;
        }
        return .{ .hb_font = entry.hb_font, .ft_face = entry.ft_face };
    }
};

/// Opaque handle to the vendored FreeType library instance.
/// All font loading and HarfBuzz shaping must go through the same
/// FreeType instance — mixing system and vendored FreeType causes
/// FT_Set_Char_Size to silently fail (different library state).
pub const FT_Library = hb.FT_Library;
pub const FT_Face = hb.FT_Face;
pub const HbFont = hb.hb_font_t;

/// Initialize the vendored FreeType library. Returns null on failure.
/// The caller must call doneFreeType() when finished.
pub fn initFreeType() ?FT_Library {
    var lib: hb.FT_Library = undefined;
    if (hb.FT_Init_FreeType(&lib) != 0) return null;
    return lib;
}

/// Release the vendored FreeType library.
pub fn doneFreeType(lib: FT_Library) void {
    _ = hb.FT_Done_FreeType(lib);
}

/// Load a font face from a file path using the vendored FreeType.
/// Returns null if the file cannot be opened or parsed.
pub fn loadFace(lib: FT_Library, path: [*:0]const u8) ?FT_Face {
    return loadFaceAt(lib, path, 0);
}

/// The face at `index` of a font file (a collection holds several).
pub fn loadFaceAt(lib: FT_Library, path: [*:0]const u8, index: c_long) ?FT_Face {
    var face: hb.FT_Face = undefined;
    if (hb.FT_New_Face(lib, path, index, &face) != 0) return null;
    return face;
}

/// Release a font face loaded with loadFace().
pub fn doneFace(face: FT_Face) void {
    _ = hb.FT_Done_Face(face);
}

/// HarfBuzz positions per CSS px: 16.16 fixed point, as Blink scales its fonts
/// (`HarfBuzzFace::GetScaledFont`: `SkiaScalarToHarfBuzzPosition(size)`). FreeType's
/// 26.6 (the scale hb-ft takes from the face) rounds every advance to 1/64 px: up to
/// half a layout unit per glyph (DejaVu Sans "iiiiiiiiii" came out 5/64 px wide of
/// Chromium).
pub const hb_units_per_px = 65536;

/// A HarfBuzz font of a face with HarfBuzz's own OpenType functions, in font units.
fn createOtFont(face: FT_Face) ?*hb.hb_font_t {
    const hb_face = hb.hb_ft_face_create_referenced(face) orelse return null;
    defer hb.hb_face_destroy(hb_face);
    const font = hb.hb_font_create(hb_face) orelse return null;
    if (hb.hb_font_is_immutable(font) != 0) return null; // the empty font: out of memory
    return font;
}

var linear_funcs: ?*hb.hb_font_funcs_t = null;
var linear_funcs_once = std.once(initLinearFuncs);

fn initLinearFuncs() void {
    const funcs = hb.hb_font_funcs_create() orelse return;
    hb.hb_font_funcs_set_glyph_h_advance_func(funcs, linearAdvance, null, null);
    hb.hb_font_funcs_make_immutable(funcs);
    linear_funcs = funcs;
}

/// `a / b` rounded to the nearest integer, halves away from zero (FreeType's
/// `FT_MulDiv` / `FT_DivFix`); `b` > 0.
fn roundDiv(a: i64, b: i64) i64 {
    return if (a >= 0) @divTrunc(a + @divTrunc(b, 2), b) else -@divTrunc(-a + @divTrunc(b, 2), b);
}

/// The advance of a glyph as Blink has it, in HarfBuzz positions (16.16): Skia's
/// FreeType scaler sets the char size to the text size truncated to 26.6
/// (`SkFixedToFDot6`), and the advance is FreeType's linear one for that size
/// (`linearHoriAdvance`: the design advance × `x_scale` / 64, where `x_scale` is the
/// 26.6 size ÷ units per em in 16.16). So a glyph of a 13.3333px font advances as in
/// a 13.328125px (853/64) one — while what HarfBuzz itself positions (GPOS kerning)
/// is scaled by the font's scale, the text size as it is. Measured: a space of
/// 13.3333px Arial is 237/64 px in Chromium (238/64 at the size itself), and 45 of
/// 50 texts at five such sizes in five families were up to 12/64 px wider here
/// (`text-width-probe.cjs`).
fn linearAdvance(font: ?*hb.hb_font_t, _: ?*anyopaque, glyph: hb.hb_codepoint_t, _: ?*anyopaque) callconv(.c) hb.hb_position_t {
    const hb_font = font orelse return 0;
    // The parent is in font units (and has the font's variation: `setWeightVariation`).
    const parent = hb.hb_font_get_parent(hb_font) orelse return 0;
    const upem: i64 = hb.hb_face_get_upem(hb.hb_font_get_face(hb_font));
    if (upem <= 0) return 0;
    var x_scale: c_int = 0;
    hb.hb_font_get_scale(hb_font, &x_scale, null);
    const size_26_6: i64 = @divTrunc(@as(i64, x_scale), hb_units_per_px / 64);
    const ft_scale = roundDiv(size_26_6 << 16, upem);
    const units: i64 = hb.hb_font_get_glyph_h_advance(parent, glyph);
    return @intCast(std.math.clamp(roundDiv(units * ft_scale, 64), std.math.minInt(i32), std.math.maxInt(i32)));
}

/// Create a HarfBuzz font from a FreeType face: GSUB / GPOS and extents from
/// HarfBuzz's OpenType functions on the font's tables, advances as Blink's
/// (`linearAdvance`). Size it with `setFaceSize`.
pub fn createHbFont(face: FT_Face) ?*hb.hb_font_t {
    linear_funcs_once.call();
    const funcs = linear_funcs orelse return null;
    const parent = createOtFont(face) orelse return null;
    defer hb.hb_font_destroy(parent);
    const font = hb.hb_font_create_sub_font(parent) orelse return null;
    if (hb.hb_font_is_immutable(font) != 0) {
        hb.hb_font_destroy(font);
        return null;
    }
    hb.hb_font_set_funcs(font, funcs, null, null);
    return font;
}

/// What an `@font-face` rule changes about its face (CSS Fonts 5 §4.4, §4.5), kept
/// on the FreeType face (`FT_Face.generic.data`; a rule opens a face of its own, so
/// two rules with one file differ). `size`: the `size-adjust` multiplier — it scales
/// the glyphs, their advances and every metric of the face, so the face is made at
/// the computed size times it (`adjustedSize`), while the computed font size and
/// `em` stay as they are. `ascent` / `descent` / `line_gap`: the override
/// percentages as fractions (null: `normal`, the font's own), times the effective
/// (adjusted) font size.
pub const FaceAdjust = struct {
    size: f32 = 1,
    ascent: ?f32 = null,
    descent: ?f32 = null,
    line_gap: ?f32 = null,

    pub fn isNone(a: FaceAdjust) bool {
        return a.size == 1 and a.ascent == null and a.descent == null and a.line_gap == null;
    }
};

/// The face's `FaceAdjust` (none for a face no rule adjusts).
pub fn faceAdjust(face: FT_Face) FaceAdjust {
    const data = face.*.generic.data orelse return .{};
    return @as(*const FaceAdjust, @ptrCast(@alignCast(data))).*;
}

/// Give `face` its rule's adjustments; `adjust` must outlive the face's use.
pub fn setFaceAdjust(face: FT_Face, adjust: *const FaceAdjust) void {
    face.*.generic.data = @constCast(@ptrCast(adjust));
}

/// The size `face` is made at for a computed font size: the size times the face's
/// `size-adjust`, at the platform size (`platformSize`).
pub fn adjustedSize(face: FT_Face, computed_size_px: f32) f32 {
    return platformSize(computed_size_px * faceAdjust(face).size);
}

/// Size a face for `size_px`: the FreeType size (ascent / descent metrics, glyph
/// loading) and the HarfBuzz scale in 16.16 (Blink: the size × 65536 as an int,
/// truncated; `ptem` the size). The advances of a `createHbFont` font follow the
/// 26.6 size (`linearAdvance`).
pub fn setFaceSize(ft_face: FT_Face, hb_font: *hb.hb_font_t, computed_size_px: f32) void {
    // The font is made at the platform size (`platformSize`: Chromium measured, 10
    // digits of Arial at 12.515625px are 11831/64 px wide — the advances of 12.51px).
    const size_px = adjustedSize(ft_face, computed_size_px);
    const size_26_6: i32 = @intFromFloat(size_px * 64.0);
    _ = hb.FT_Set_Char_Size(ft_face, 0, size_26_6, 72, 72);
    const max_scale: f32 = @floatFromInt(std.math.maxInt(c_int) - 128);
    const scale: c_int = @intFromFloat(std.math.clamp(size_px * @as(f32, hb_units_per_px), 0, max_scale));
    hb.hb_font_set_scale(hb_font, scale, scale);
    hb.hb_font_set_ptem(hb_font, size_px);
}

/// OpenType variation axis tag `wght` (HB_OT_TAG_VAR_AXIS_WEIGHT).
const wght_tag: hb.hb_tag_t = (@as(u32, 'w') << 24) | (@as(u32, 'g') << 16) | (@as(u32, 'h') << 8) | 't';

// hb-ot-var.h, declared here: neither HarfBuzz import (vendored, system) pulls in hb-ot.h.
const OtVarAxisInfo = extern struct {
    axis_index: c_uint,
    tag: hb.hb_tag_t,
    name_id: c_uint,
    flags: c_uint,
    min_value: f32,
    default_value: f32,
    max_value: f32,
    reserved: c_uint,
};
extern fn hb_ot_var_find_axis_info(face: ?*hb.hb_face_t, axis_tag: hb.hb_tag_t, axis_info: *OtVarAxisInfo) hb.hb_bool_t;
// hb-ot-metrics.h: the `MVAR` delta of a metric at the font's variations, in font units.
extern fn hb_ot_metrics_get_variation(font: ?*hb.hb_font_t, metrics_tag: hb.hb_tag_t) f32;
const xhgt_tag: hb.hb_tag_t = (@as(u32, 'x') << 24) | (@as(u32, 'h') << 16) | (@as(u32, 'g') << 8) | 't';
const cpht_tag: hb.hb_tag_t = (@as(u32, 'c') << 24) | (@as(u32, 'p') << 16) | (@as(u32, 'h') << 8) | 't';
const os2_tag: hb.hb_tag_t = (@as(u32, 'O') << 24) | (@as(u32, 'S') << 16) | (@as(u32, '/') << 8) | '2';

/// `sxHeight` of the font file's OS/2 table (version 2 and later), or 0.
fn fileXHeight(font: *hb.hb_font_t) i32 {
    const blob = hb.hb_face_reference_table(hb.hb_font_get_face(font), os2_tag);
    defer hb.hb_blob_destroy(blob);
    var len: c_uint = 0;
    const data: [*]const u8 = @ptrCast(hb.hb_blob_get_data(blob, &len) orelse return 0);
    if (len < 88 or std.mem.readInt(u16, data[0..2], .big) < 2) return 0;
    return std.mem.readInt(i16, data[86..88], .big);
}

/// `sCapHeight` of the font file's OS/2 table (version 2 and later), or 0.
fn fileCapHeight(font: *hb.hb_font_t) i32 {
    const blob = hb.hb_face_reference_table(hb.hb_font_get_face(font), os2_tag);
    defer hb.hb_blob_destroy(blob);
    var len: c_uint = 0;
    const data: [*]const u8 = @ptrCast(hb.hb_blob_get_data(blob, &len) orelse return 0);
    if (len < 90 or std.mem.readInt(u16, data[0..2], .big) < 2) return 0;
    return std.mem.readInt(i16, data[88..90], .big);
}

// ftmm.h, declared here (the HarfBuzz imports include only FT_FREETYPE_H).
extern fn FT_Set_Var_Blend_Coordinates(face: hb.FT_Face, num_coords: hb.FT_UInt, coords: ?[*]const hb.FT_Fixed) hb.FT_Error;

// ftsizes.h, declared here for the same reason.
extern fn FT_New_Size(face: hb.FT_Face, size: *hb.FT_Size) hb.FT_Error;
extern fn FT_Activate_Size(size: hb.FT_Size) hb.FT_Error;
extern fn FT_Done_Size(size: hb.FT_Size) hb.FT_Error;
extern fn FT_Select_Size(face: hb.FT_Face, strike_index: hb.FT_Int) hb.FT_Error;

/// A face with bitmap strikes and no outlines (a color bitmap font): the strike
/// Skia draws `size_26_6` with (`chooseBitmapStrike`: the smallest strike at least
/// as large, else the largest), as its index and ppem (26.6); null: an outline face.
fn bitmapStrike(ft: hb.FT_Face, size_26_6: i32) ?struct { index: c_int, ppem: i64 } {
    if (ft.*.face_flags & hb.FT_FACE_FLAG_SCALABLE != 0 or ft.*.num_fixed_sizes <= 0) return null;
    const sizes = ft.*.available_sizes[0..@intCast(ft.*.num_fixed_sizes)];
    var best: ?usize = null;
    for (sizes, 0..) |s, i| {
        const ppem: i64 = s.y_ppem;
        if (best) |b| {
            const best_ppem: i64 = sizes[b].y_ppem;
            const fits = ppem >= size_26_6;
            const best_fits = best_ppem >= size_26_6;
            if ((fits and (!best_fits or ppem < best_ppem)) or (!fits and !best_fits and ppem > best_ppem)) best = i;
        } else best = i;
    }
    const b = best orelse return null;
    return .{ .index = @intCast(b), .ppem = sizes[b].y_ppem };
}

/// How a web font's glyphs are hinted (the host's font configuration: fontconfig
/// `hintstyle` for the face's family, as Chromium asks it).
pub const Hinting = enum {
    none,
    /// FT_LOAD_TARGET_LIGHT (fontconfig `hintslight`).
    light,
    /// FT_LOAD_TARGET_NORMAL (`hintmedium` / `hintfull`).
    normal,

    fn loadFlags(hinting: Hinting) i32 {
        return switch (hinting) {
            .none => hb.FT_LOAD_NO_HINTING,
            .light => 1 << 16,
            .normal => hb.FT_LOAD_DEFAULT,
        };
    }
};

/// What a hinted web font keeps: a FreeType size object of its own (the face's
/// active size stays the exact font size, for the metrics and the painter).
const Hinted = struct {
    face: hb.FT_Face,
    size: hb.FT_Size,
    /// The 26.6 size `size` is set to (0: not set yet).
    px: i32 = 0,
    hinting: Hinting,
    /// `head.flags` bit 3 of a TrueType font: its ppem is forced to an integer.
    integer_ppem: bool,
    /// The advances FreeType was already asked for (`hintedAdvance`).
    table: *AdvanceTable,
    /// `table` is this font's alone (its file has no identity, or the process
    /// has its fill of shared tables).
    owns_table: bool,

    fn destroy(data: ?*anyopaque) callconv(.c) void {
        const hinted: *Hinted = @ptrCast(@alignCast(data orelse return));
        _ = FT_Done_Size(hinted.size);
        if (hinted.owns_table) hinted.table.destroy();
        std.heap.c_allocator.destroy(hinted);
    }
};

/// The hinted advances of one font file at one hint style, by glyph, size and
/// variation. To tell an advance FreeType loads and hints the glyph's outline, for a
/// variable font after blending its masters: without a table every glyph of every
/// shaped text paid that (nextjs.org: 14 % of the CPU of a load, half of its layout
/// time). A table belongs to the font's content, not to a face: every layout of a
/// document opens its web fonts anew, and the documents of a site share them
/// (`sharedAdvanceTable`).
const AdvanceTable = struct {
    mutex: std.Thread.Mutex = .{},
    advances: std.AutoHashMapUnmanaged(Key, hb.hb_position_t) = .empty,
    /// The variation coordinates asked with; a `Key` names one by index.
    variations: std.ArrayListUnmanaged(Coords) = .empty,

    const Key = struct { glyph: hb.hb_codepoint_t, size_26_6: i32, variation: u32 };
    /// Normalized coordinates (HarfBuzz's 2.14), as many as FreeType is given.
    const Coords = struct {
        len: u8 = 0,
        coords: [16]c_int = @splat(0),

        fn eql(a: *const Coords, b: *const Coords) bool {
            return a.len == b.len and std.mem.eql(c_int, a.coords[0..a.len], b.coords[0..b.len]);
        }
    };
    /// Past this many advances a table starts again (a page that shapes a font at
    /// ever new sizes or weights: an animation of either).
    const max_advances = 1 << 14;

    fn create() ?*AdvanceTable {
        const table = std.heap.c_allocator.create(AdvanceTable) catch return null;
        table.* = .{};
        return table;
    }

    fn destroy(table: *AdvanceTable) void {
        table.advances.deinit(std.heap.c_allocator);
        table.variations.deinit(std.heap.c_allocator);
        std.heap.c_allocator.destroy(table);
    }

    /// The key of `glyph` at a size and variation, the variation entered if new
    /// (null: out of memory). Locked.
    fn key(table: *AdvanceTable, glyph: hb.hb_codepoint_t, size_26_6: i32, variation: *const Coords) ?Key {
        // The last ones first: a run is shaped with one.
        var i = table.variations.items.len;
        while (i > 0) {
            i -= 1;
            if (table.variations.items[i].eql(variation)) return .{ .glyph = glyph, .size_26_6 = size_26_6, .variation = @intCast(i) };
        }
        // (An index names its variation for good: the list only grows; 2^14
        // advances cannot name more.)
        table.variations.append(std.heap.c_allocator, variation.*) catch return null;
        return .{ .glyph = glyph, .size_26_6 = size_26_6, .variation = @intCast(table.variations.items.len - 1) };
    }
};

/// What a font file is to the shared advance tables: its bytes by two hashes and
/// their length, the face in it, and the hint style the advances were asked with.
const FontIdentity = struct { hash: [2]u64, len: usize, face_index: c_long, hinting: Hinting };

var shared_tables_mutex: std.Thread.Mutex = .{};
var shared_tables: std.AutoHashMapUnmanaged(FontIdentity, *AdvanceTable) = .empty;
/// Tables the process keeps (never freed: a font of a site is opened again by its
/// next document). 128 × `max_advances` advances at most; a font past that gets a
/// table of its own.
const max_shared_tables = 128;

/// The process's advance table for the font `face` was opened from, if the face
/// reads its file from memory (every web font does, and FreeType maps a font file
/// into memory) and there is room for one.
///
/// A font in memory is named by its bytes; a font file by its path (and length): its
/// bytes are a mapping of the file, and hashing them read the whole file into the
/// process — NotoSansCJK-Regular.ttc, the fallback for a few Chinese characters on
/// example.com, cost 18.6 MB PSS for the hash alone where shaping and drawing them
/// touch 3.3 MB (s127, measured).
fn sharedAdvanceTable(face: hb.FT_Face, hinting: Hinting) ?*AdvanceTable {
    const stream = face.*.stream orelse return null;
    const base = stream.*.base orelse return null;
    const len: usize = @intCast(stream.*.size);
    if (len == 0) return null;
    // FT_Stream_Open sets the path and a close function; FT_Stream_OpenMemory neither.
    const path: ?[*:0]const u8 = if (stream.*.close != null) @ptrCast(stream.*.pathname.pointer) else null;
    const bytes = if (path) |p| std.mem.span(p) else base[0..len];
    const seed: u64 = if (path != null) 0x66696c65 else 0; // a path never names the bytes of a font in memory
    const identity: FontIdentity = .{
        .hash = .{ std.hash.Wyhash.hash(seed, bytes), std.hash.Wyhash.hash(seed ^ 0x9e3779b97f4a7c15, bytes) },
        .len = len,
        .face_index = face.*.face_index,
        .hinting = hinting,
    };
    shared_tables_mutex.lock();
    defer shared_tables_mutex.unlock();
    if (shared_tables.get(identity)) |table| return table;
    if (shared_tables.count() >= max_shared_tables) return null;
    const table = AdvanceTable.create() orelse return null;
    shared_tables.put(std.heap.c_allocator, identity, table) catch {
        table.destroy();
        return null;
    };
    return table;
}

var whole_px_key: hb.hb_user_data_key_t = undefined;
var hinted_funcs: ?*hb.hb_font_funcs_t = null;
var hinted_funcs_once = std.once(initHintedFuncs);

fn initHintedFuncs() void {
    const funcs = hb.hb_font_funcs_create() orelse return;
    hb.hb_font_funcs_set_glyph_h_advance_func(funcs, hintedAdvance, null, null);
    hb.hb_font_funcs_make_immutable(funcs);
    hinted_funcs = funcs;
}

/// The size a web font's glyphs are scaled, hinted and drawn at for the font size
/// `size_px`: a TrueType font whose `head.flags` bit 3 is set ("force ppem to
/// integer values for all internal scaler math", OpenType `head`) is scaled at the
/// size rounded to whole pixels, any other at the size itself. Measured against
/// Chromium (its FreeType): Liberation Serif, DejaVu Sans Mono and DejaVu Math TeX
/// Gyre (bit set) give 13px's advances at 12.5px; Noto Sans and Ubuntu's variable
/// font (bit clear) their own.
pub fn hintedSize(font: *hb.hb_font_t, size_px: f32) f32 {
    const hinted: *const Hinted = @ptrCast(@alignCast(hb.hb_font_get_user_data(font, &whole_px_key) orelse return size_px));
    if (!hinted.integer_ppem) return size_px;
    return @max(1, @floor(size_px + 0.5));
}

// The start of FreeType's TT_Header (tttables.h).
const TtHeaderStart = extern struct {
    table_version: hb.FT_Fixed,
    font_revision: hb.FT_Fixed,
    checksum_adjust: hb.FT_Long,
    magic_number: hb.FT_Long,
    flags: hb.FT_UShort,
};
extern fn FT_Get_Font_Format(face: hb.FT_Face) ?[*:0]const u8;

/// How a web font is hinted to have Chromium's advances (headless, Linux). Blink gives a
/// web font the renderer's default render style (`FontPlatformData`: no family for
/// `QuerySystemRenderStyle`); headless Chromium's default is `--font-render-hinting=full`,
/// which `WebFontRenderStyle::ApplyToSkFont` passes to Skia as `kNormal`, without
/// subpixel positioning, and Skia rasterizes web fonts with Fontations on Linux. Measured
/// (62 glyphs × 7 sizes each, whole-pixel advances): a TrueType font with no instructions
/// at all — FreeType's own test for auto-hinting: `maxSizeOfInstructions` 0, no `fpgm`,
/// no `prep` (tailwindcss.com's InterVariable) — has the advances of FreeType's
/// auto-hinter at FT_LOAD_TARGET_NORMAL (strong: stems snapped horizontally too); every
/// other font those of FT_LOAD_TARGET_LIGHT (an instructed TrueType font: the v40
/// interpreter, which leaves advances alone; DejaVu Math, Liberation, Noto, Ubuntu, Inter
/// 4). Not measured: CFF fonts (light).
pub fn webFontHinting(face: hb.FT_Face) Hinting {
    return if (uninstructedTrueType(face)) .normal else .light;
}

/// A TrueType font with hinting instructions: a font program, a control value program or
/// glyph programs. Headless Chromium rasterizes such a web font with the TrueType
/// interpreter, also when it has no glyph programs (Geist Sans: a 7-byte `prep` only, drawn
/// unhinted), where FreeType would auto-hint it (measured, s125; ZenSurf passes
/// `FT_LOAD_NO_AUTOHINT` for it).
pub fn instructedTrueType(face: hb.FT_Face) bool {
    return isTrueType(face) and !uninstructedTrueType(face);
}

fn isTrueType(face: hb.FT_Face) bool {
    const format = FT_Get_Font_Format(face) orelse return false;
    return std.mem.eql(u8, std.mem.span(format), "TrueType");
}

/// FreeType `FT_Load_Glyph`'s test for a TrueType font without hinting: glyph
/// outlines, `maxp.maxSizeOfInstructions` 0, no font program, no control value program.
fn uninstructedTrueType(face: hb.FT_Face) bool {
    if (!isTrueType(face)) return false;
    // FT_SFNT_MAXP is 1.
    const maxp: *const TtMaxProfileStart = @ptrCast(@alignCast(FT_Get_Sfnt_Table(face, 1) orelse return false));
    if (maxp.maxSizeOfInstructions != 0) return false;
    for ([_]*const [4]u8{ "fpgm", "prep" }) |tag| {
        var len: c_ulong = 0;
        const t: c_ulong = (@as(c_ulong, tag[0]) << 24) | (@as(c_ulong, tag[1]) << 16) | (@as(c_ulong, tag[2]) << 8) | tag[3];
        if (FT_Load_Sfnt_Table(face, t, 0, null, &len) == 0 and len != 0) return false;
    }
    return true;
}

/// FreeType's `TT_MaxProfile` up to `maxSizeOfInstructions`.
const TtMaxProfileStart = extern struct {
    version: c_long,
    numGlyphs: u16,
    maxPoints: u16,
    maxContours: u16,
    maxCompositePoints: u16,
    maxCompositeContours: u16,
    maxZones: u16,
    maxTwilightPoints: u16,
    maxStorage: u16,
    maxFunctionDefs: u16,
    maxInstructionDefs: u16,
    maxStackElements: u16,
    maxSizeOfInstructions: u16,
};
extern fn FT_Load_Sfnt_Table(face: hb.FT_Face, tag: c_ulong, offset: c_long, buffer: ?[*]u8, length: *c_ulong) c_int;

fn integerPpem(face: hb.FT_Face) bool {
    const format = FT_Get_Font_Format(face) orelse return false;
    if (!std.mem.eql(u8, std.mem.span(format), "TrueType")) return false;
    // FT_SFNT_HEAD is 0.
    const head: *const TtHeaderStart = @ptrCast(@alignCast(FT_Get_Sfnt_Table(face, 0) orelse return false));
    return head.flags & 8 != 0;
}

/// FreeType's hinted advance of a glyph (whole pixels), in HarfBuzz positions: the
/// glyph is loaded at `hintedSize` of the font's size, with the font's variation
/// coordinates. Asked once per glyph, size and variation (`AdvanceTable`).
fn hintedAdvance(font: ?*hb.hb_font_t, font_data: ?*anyopaque, glyph: hb.hb_codepoint_t, _: ?*anyopaque) callconv(.c) hb.hb_position_t {
    const hinted: *Hinted = @ptrCast(@alignCast(font_data orelse return 0));
    const hb_font = font orelse return 0;
    const ft = hinted.face;
    var x_scale: c_int = 0;
    hb.hb_font_get_scale(hb_font, &x_scale, null);
    const size_px = hintedSize(hb_font, @as(f32, @floatFromInt(x_scale)) / @as(f32, hb_units_per_px));
    const size_26_6: i32 = @intFromFloat(std.math.clamp(size_px * 64.0, 0, 1 << 24));

    const variable = ft.*.face_flags & hb.FT_FACE_FLAG_MULTIPLE_MASTERS != 0;
    var variation: AdvanceTable.Coords = .{};
    if (variable) {
        var len: c_uint = 0;
        const coords = hb.hb_font_get_var_coords_normalized(hb_font, &len);
        variation.len = @intCast(@min(len, variation.coords.len));
        for (0..variation.len) |i| variation.coords[i] = coords[i];
    }
    const table = hinted.table;
    const key: ?AdvanceTable.Key = blk: {
        table.mutex.lock();
        defer table.mutex.unlock();
        const k = table.key(glyph, size_26_6, &variation) orelse break :blk null;
        if (table.advances.get(k)) |advance| return advance;
        break :blk k;
    };

    const exact_size = ft.*.size;
    if (FT_Activate_Size(hinted.size) != 0) return 0;
    defer _ = FT_Activate_Size(exact_size);
    if (bitmapStrike(ft, size_26_6)) |strike| {
        // The strike's advance scaled to the size, whole pixels (Skia scales a
        // bitmap strike's metrics; without subpixel positioning the advance is
        // rounded). Measured: Noto Color Emoji at 16px advances 20px in Chromium.
        if (hinted.px != -1 - strike.index) {
            if (FT_Select_Size(ft, strike.index) != 0) return 0;
            hinted.px = -1 - strike.index;
        }
        if (hb.FT_Load_Glyph(ft, glyph, hb.FT_LOAD_DEFAULT) != 0) return 0;
        if (strike.ppem <= 0) return 0;
        const scaled = @divFloor(@as(i64, ft.*.glyph.*.advance.x) * size_26_6 + @divFloor(strike.ppem, 2), strike.ppem);
        const strike_px: i64 = (scaled + 32) >> 6;
        const strike_advance: hb.hb_position_t = @intCast(std.math.clamp(strike_px * hb_units_per_px, std.math.minInt(i32), std.math.maxInt(i32)));
        if (key) |k| {
            table.mutex.lock();
            defer table.mutex.unlock();
            if (table.advances.count() >= AdvanceTable.max_advances) table.advances.clearRetainingCapacity();
            table.advances.put(std.heap.c_allocator, k, strike_advance) catch {};
        }
        return strike_advance;
    }
    if (hinted.px != size_26_6) {
        if (hb.FT_Set_Char_Size(ft, 0, size_26_6, 72, 72) != 0) return 0;
        hinted.px = size_26_6;
    }
    if (variable) {
        var fixed: [16]hb.FT_Fixed = undefined;
        const n: usize = variation.len;
        // HarfBuzz normalized coordinates are 2.14, FreeType's blend coordinates 16.16.
        for (0..n) |i| fixed[i] = @as(hb.FT_Fixed, variation.coords[i]) << 2;
        _ = FT_Set_Var_Blend_Coordinates(ft, @intCast(n), if (n == 0) null else &fixed);
    }
    if (hb.FT_Load_Glyph(ft, glyph, hinted.hinting.loadFlags()) != 0) return 0;
    // 26.6, rounded to whole pixels (FreeType rounds a hinted advance itself).
    const px: i64 = (@as(i64, ft.*.glyph.*.advance.x) + 32) >> 6;
    const advance: hb.hb_position_t = @intCast(std.math.clamp(px * hb_units_per_px, std.math.minInt(i32), std.math.maxInt(i32)));
    if (key) |k| {
        table.mutex.lock();
        defer table.mutex.unlock();
        if (table.advances.count() >= AdvanceTable.max_advances) table.advances.clearRetainingCapacity();
        table.advances.put(std.heap.c_allocator, k, advance) catch {};
    }
    return advance;
}

/// A HarfBuzz font for a web font face as Blink draws one on Linux: its web font
/// render style has no subpixel positioning, so Skia gives FreeType's hinted
/// advances at the size the font is scaled at (`hintedSize`), and the shaped
/// positions are whole pixels (`wholePixelAdvances`). Measured against Chromium:
/// wiki/rendering-gaps.md "Web font advances". The rest (GPOS kerning, extents)
/// comes from HarfBuzz's OpenType functions at the exact size. Size it with
/// `setFaceSize`.
pub fn createHintedHbFont(face: FT_Face, hinting: Hinting) ?*hb.hb_font_t {
    hinted_funcs_once.call();
    const funcs = hinted_funcs orelse return null;
    const parent = createOtFont(face) orelse return null;
    defer hb.hb_font_destroy(parent);
    const font = hb.hb_font_create_sub_font(parent) orelse return null;
    if (hb.hb_font_is_immutable(font) != 0) {
        hb.hb_font_destroy(font);
        return null;
    }
    const hinted = std.heap.c_allocator.create(Hinted) catch {
        hb.hb_font_destroy(font);
        return null;
    };
    // FT_New_Size leaves the face's active size as it is.
    var size: hb.FT_Size = undefined;
    if (FT_New_Size(face, &size) != 0) {
        std.heap.c_allocator.destroy(hinted);
        hb.hb_font_destroy(font);
        return null;
    }
    const shared = sharedAdvanceTable(face, hinting);
    const table = shared orelse AdvanceTable.create() orelse {
        _ = FT_Done_Size(size);
        std.heap.c_allocator.destroy(hinted);
        hb.hb_font_destroy(font);
        return null;
    };
    hinted.* = .{ .face = face, .size = size, .hinting = hinting, .integer_ppem = integerPpem(face), .table = table, .owns_table = shared == null };
    // The functions' data owns the state; the user data marks the font.
    hb.hb_font_set_funcs(font, funcs, hinted, Hinted.destroy);
    _ = hb.hb_font_set_user_data(font, &whole_px_key, hinted, null, 1);
    return font;
}

/// Whether shaping with `font` rounds each glyph advance to whole pixels
/// (`createHintedHbFont`).
pub fn wholePixelAdvances(font: *hb.hb_font_t) bool {
    return hb.hb_font_get_user_data(font, &whole_px_key) != null;
}

/// Whether a font has a `wght` variation axis.
pub fn hasWeightAxis(font: *hb.hb_font_t) bool {
    var info: OtVarAxisInfo = undefined;
    return hb_ot_var_find_axis_info(hb.hb_font_get_face(font), wght_tag, &info) != 0;
}

/// A HarfBuzz axis value (`Variation.list`).
pub const HbVariation = hb.hb_variation_t;

/// OpenType variation axis tag `opsz` (HB_OT_TAG_VAR_AXIS_OPTICAL_SIZE).
pub const opsz_tag: hb.hb_tag_t = (@as(u32, 'o') << 24) | (@as(u32, 'p') << 16) | (@as(u32, 's') << 8) | 'z';

/// Whether a font has the variation axis `tag`.
pub fn hasAxis(font: *hb.hb_font_t, tag: hb.hb_tag_t) bool {
    var info: OtVarAxisInfo = undefined;
    return hb_ot_var_find_axis_info(hb.hb_font_get_face(font), tag, &info) != 0;
}

/// The variation axis values a text is shaped and drawn with (CSS Fonts 4 §7.2, "font
/// feature and variation resolution"): the face's `wght` from `font-weight` (step 1,
/// `Choice.wght`), `opsz` from `font-optical-sizing: auto` (step 4: the font size in
/// px — Chromium measured), then `font-variation-settings` (step 8), each later value of
/// an axis replacing an earlier one. 0: the axis is not set.
pub const Variation = struct {
    wght: f32 = 0,
    opsz: f32 = 0,
    settings: ?*const types.VariationList = null,

    pub fn eql(a: Variation, b: Variation) bool {
        return a.wght == b.wght and a.opsz == b.opsz and a.settings == b.settings;
    }

    pub fn isNone(v: Variation) bool {
        return v.wght == 0 and v.opsz == 0 and v.settings == null;
    }

    /// The axis values in order (later ones win); at most `max_axes`.
    pub fn list(v: Variation, out: *[max_axes]hb.hb_variation_t) []const hb.hb_variation_t {
        var n: usize = 0;
        if (v.wght != 0) {
            out[n] = .{ .tag = wght_tag, .value = v.wght };
            n += 1;
        }
        if (v.opsz != 0) {
            out[n] = .{ .tag = opsz_tag, .value = v.opsz };
            n += 1;
        }
        if (v.settings) |s| for (s.variations) |a| {
            if (n == out.len) break;
            out[n] = .{ .tag = hb.hb_tag_from_string(&a.tag, 4), .value = a.value };
            n += 1;
        };
        return out[0..n];
    }

    pub const max_axes = 34;

    /// The variation of a text of computed size `size_px` px in `choice`'s face under
    /// `axes`.
    pub fn of(choice: Choice, size_px: f32, axes: Axes) Variation {
        return .{
            .wght = choice.wght,
            // CSS Fonts 4 §6.11: `auto` sets `opsz` to the font size (Chromium: in CSS px),
            // the face's effective size under `size-adjust` (Chromium measured: Inter at
            // 20px with 110% has the advances of 22px).
            .opsz = if (axes.optical_sizing and hasAxis(choice.hb_font, opsz_tag)) size_px * faceAdjust(choice.ft_face).size else 0,
            .settings = axes.settings,
        };
    }
};

/// What an element's font gives the variation axes besides its weight:
/// `font-optical-sizing` and `font-variation-settings` (`Variation.of`).
pub const Axes = struct {
    optical_sizing: bool = true,
    settings: ?*const types.VariationList = null,

    pub fn of(font: anytype) Axes {
        return .{
            .optical_sizing = font.font_optical_sizing == .auto,
            .settings = switch (font.font_variation_settings) {
                .normal => null,
                .list => |l| l,
            },
        };
    }
};

/// Set the `wght` axis of a font to `wght` (0: the font's default instance).
pub fn setWeightVariation(font: *hb.hb_font_t, wght: f32) void {
    setVariations(font, .{ .wght = wght });
}

/// Set the variation axes of a font (none: the font's default instance). A face's
/// HarfBuzz font is shared by every weight and size it serves: set it before each use.
pub fn setVariations(font: *hb.hb_font_t, variation: Variation) void {
    // A font takes everything but its advances from its parent font (`createHbFont`,
    // `createHintedHbFont`), and its design advances too.
    if (hb.hb_font_get_parent(font)) |parent| {
        if (hb.hb_font_is_immutable(parent) == 0) setVariation(parent, variation);
    }
    setVariation(font, variation);
}

fn setVariation(font: *hb.hb_font_t, variation: Variation) void {
    if (variation.isNone()) {
        hb.hb_font_set_variations(font, null, 0);
        return;
    }
    var buf: [Variation.max_axes]hb.hb_variation_t = undefined;
    const axes = variation.list(&buf);
    hb.hb_font_set_variations(font, axes.ptr, @intCast(axes.len));
}

/// Destroy a HarfBuzz font created with createHbFont().
pub fn destroyHbFont(font: *hb.hb_font_t) void {
    hb.hb_font_destroy(font);
}

/// Per-family font slots. Externally managed (caller owns the hb_font_t).
fonts: [4]?FontEntry = .{ null, null, null, null },
/// Custom font slots for @font-face registered fonts.
/// Handles 5..5+MAX_CUSTOM-1 map to custom_entries[0..MAX_CUSTOM-1].
custom_entries: [MAX_CUSTOM]?FontEntry = .{null} ** MAX_CUSTOM,
custom_count: u8 = 0,
/// The faces of the @font-face families, by custom index: one group per set of
/// descriptors (CSS Fonts 4 §5.2), each a composite face (§4.5: the faces whose
/// descriptors differ only in `unicode-range`). Empty: an installed family. The host
/// owns the slices.
composites: [MAX_CUSTOM][]const FaceGroup = .{&.{}} ** MAX_CUSTOM,
/// CSS Fonts 4 §5.3 step 7, system font fallback: the host's face for a character
/// no family of a chain covers (null: no installed font has it). Set by the host;
/// null: no system fallback.
system_fallback: ?SystemFallback = null,

pub const MAX_CUSTOM = 24;

pub const SystemFallback = struct {
    ctx: *anyopaque,
    /// A face with a glyph for `cp` for text of `weight` and `style`, and its
    /// HarfBuzz font (owned by the host for the layout's lifetime).
    /// `emoji`: the character has emoji presentation (`emojiPresentation`).
    find: *const fn (ctx: *anyopaque, cp: u21, weight: types.FontWeight, style: types.FontStyle, emoji: bool) ?FontEntry.Variant,
};

/// Whether `cp` followed by `next` has emoji presentation (Blink's SymbolsIterator,
/// UTS #51 §4): an Emoji_Presentation character unless VS15 follows, an Emoji
/// character when VS16 follows. Its system fallback asks for a color emoji font.
pub fn emojiPresentation(cp: u21, next: u21) bool {
    const has = icu_import.func("u_hasBinaryProperty");
    if (next == 0xFE0E) return false;
    if (next == 0xFE0F) return has(cp, icu_import.c.UCHAR_EMOJI) != 0;
    return has(cp, icu_import.c.UCHAR_EMOJI_PRESENTATION) != 0;
}

/// Whether a character takes a face of its own in cluster matching (§5.3): not a
/// control or format character (they are collapsed, broken or ignored before any
/// glyph is drawn: a font need not cover them).
pub fn needsFace(cp: u21) bool {
    const category = hb.hb_unicode_general_category(hb.hb_unicode_funcs_get_default(), cp);
    return category != hb.HB_UNICODE_GENERAL_CATEGORY_CONTROL and category != hb.HB_UNICODE_GENERAL_CATEGORY_FORMAT;
}

/// The system fallback face for `cp` (§5.3 step 7), null when there is none or `cp`
/// needs no face. Bold or italic text first tries the regular face of the chain's
/// first family (Blink `FallbackOnStandardFontStyle`: a bold face may lack a
/// character its regular face has).
pub fn systemFallbackFor(fonts: *const Fonts, chain: []const types.FontFamily, weight: types.FontWeight, style: types.FontStyle, cp: u21, emoji: bool) ?FontEntry.Variant {
    const fallback = fonts.system_fallback orelse return null;
    if (!needsFace(cp)) return null;
    if (!emoji and (weight.isBold() or style != .normal) and chain.len > 0) standard: {
        if (chain[0] == .custom and fonts.compositeFor(chain[0].custom, weight, style) != null) break :standard;
        const entry = fonts.entryFor(familyToHandle(chain[0])) orelse break :standard;
        if (hasGlyph(entry.hb_font, cp)) return .{ .hb_font = entry.hb_font, .ft_face = entry.ft_face };
    }
    return fallback.find(fallback.ctx, cp, weight, style, emoji);
}


/// One face of a composite face: an @font-face rule's font.
pub const SubFace = struct {
    /// Null while the face is not loaded.
    hb_font: ?*hb.hb_font_t = null,
    ft_face: ?FT_Face = null,
    /// The rule's `unicode-range`; empty: every code point.
    ranges: []const font_face.CodepointRange = &.{},
    /// The host's id of the face, to request it (`Choice.pending`).
    id: u16,
    /// The face will not load (its sources failed): never used or waited for.
    failed: bool = false,
    /// The rule's `font-weight` descriptor range; with a `wght` axis in the font, a
    /// run's weight clamped to it is the axis value (`Choice.wght`).
    weight_min: f32 = 400,
    weight_max: f32 = 400,
    wght_axis: bool = false,
    /// The rule's `font-feature-settings` descriptor (CSS Fonts 4 §4.7), applied before
    /// the properties' features (§7.2).
    features: []const types.Feature = &.{},

    pub fn inRange(sub: SubFace, cp: u21) bool {
        if (sub.ranges.len == 0) return true;
        for (sub.ranges) |r| if (cp >= r.first and cp <= r.last) return true;
        return false;
    }
};

/// The faces a character's glyph comes from (`faceFor`).
pub const Choice = struct {
    hb_font: *hb.hb_font_t,
    ft_face: FT_Face,
    /// A face before the chosen one would serve the character but is not loaded
    /// (CSS Fonts 4 §4.4): its family and id. The text is drawn with the chosen face
    /// meanwhile, and not at all during the face's block period.
    pending: ?Pending = null,
    /// Every custom family of the chain that had a face skipped for this character,
    /// as a bit per family slot (`pending` keeps only the first): the text must be
    /// laid out again when any of those faces arrives, not only the first one's.
    pending_mask: u32 = 0,
    /// The `wght` axis value to shape and draw with (a variable face); 0: none set.
    wght: f32 = 0,
    /// The family of the font chain the face is of, a custom index (an @font-face or an
    /// installed family by name: `Environment.custom_font_names`); null: a generic
    /// family, the system fallback face. `@font-feature-values` names resolve per family.
    family: ?u8 = null,
    /// The `font-feature-settings` descriptor of the face's @font-face rule.
    features: []const types.Feature = &.{},

    pub const Pending = struct { family: u8, face: u16 };
};

/// The faces of one @font-face family that share their descriptors (CSS Fonts 4 §5.2
/// "the set of faces"): a composite face (§4.5), its faces in the order they are tried
/// (the rule defined last first).
pub const FaceGroup = struct {
    italic: bool = false,
    /// The `font-weight` descriptor's range (a single weight: both ends equal).
    weight_min: f32 = 400,
    weight_max: f32 = 400,
    faces: []const SubFace = &.{},
    /// The group's first available font (§5.2: the first face in hand covering
    /// U+0020): the line metrics of its text. Null: none in hand yet.
    first: ?FontEntry.Variant = null,
};

/// Set the faces of custom family `custom_index`.
pub fn setComposites(fonts: *Fonts, custom_index: u8, groups: []const FaceGroup) void {
    if (custom_index >= MAX_CUSTOM) return;
    fonts.composites[custom_index] = groups;
}

/// CSS Fonts 4 §5.2 step 4, the face of `groups` for text of `weight` and `style`
/// (`font-stretch` is not a descriptor here: every face is `normal`):
/// - b. `font-style`: italic or oblique text takes the italic faces, then the normal
///   ones (an oblique face is an italic one here); normal text the normal faces, then
///   the italic ones;
/// - c. `font-weight`, among those: a face whose range holds the weight; else, for a
///   weight from 400 to 500, the heavier faces up to 500 in ascending order, then the
///   lighter ones in descending order, then those above 500 in ascending order; below
///   400, the lighter faces in descending order, then the heavier ones ascending;
///   above 500, the heavier faces in ascending order, then the lighter descending.
/// Null: no groups.
pub fn matchGroup(groups: []const FaceGroup, weight: types.FontWeight, style: types.FontStyle) ?*const FaceGroup {
    const want_italic = style != .normal;
    const any_style = for (groups) |g| {
        if (g.italic == want_italic) break true;
    } else false;
    const italic = if (any_style) want_italic else !want_italic;
    const w: f32 = @floatFromInt(@intFromEnum(weight));
    var best: ?*const FaceGroup = null;
    var best_key: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    for (groups) |*g| {
        if (g.italic != italic) continue;
        const key = weightKey(w, g.weight_min, g.weight_max);
        if (key[0] < best_key[0] or (key[0] == best_key[0] and key[1] < best_key[1])) {
            best = g;
            best_key = key;
        }
    }
    return best;
}

/// The order of step 4c as (tier, distance): the lower, the earlier the face is checked.
fn weightKey(w: f32, min: f32, max: f32) [2]f32 {
    if (w >= min and w <= max) return .{ 0, 0 };
    if (w >= 400 and w <= 500) {
        if (min > w and min <= 500) return .{ 1, min - w };
        if (max < w) return .{ 2, w - max };
        return .{ 3, min - w };
    }
    if (w < 400) {
        if (max < w) return .{ 1, w - max };
        return .{ 2, min - w };
    }
    if (min > w) return .{ 1, min - w };
    return .{ 2, w - max };
}

/// The composite face of a custom family for a weight and style (`matchGroup`); null:
/// the family has none.
fn compositeFor(fonts: *const Fonts, custom_index: u8, weight: types.FontWeight, style: types.FontStyle) ?[]const SubFace {
    if (custom_index >= MAX_CUSTOM) return null;
    const group = matchGroup(fonts.composites[custom_index], weight, style) orelse return null;
    return if (group.faces.len > 0) group.faces else null;
}

/// The face of family `handle` for a weight and style: an @font-face family's matched
/// group's first available font (`matchGroup`), else `FontEntry.variantFor`.
fn variantOf(fonts: *const Fonts, entry: FontEntry, handle: Handle, weight: types.FontWeight, style: types.FontStyle) FontEntry.Variant {
    const raw = @intFromEnum(handle);
    if (raw >= 5 and raw - 5 < MAX_CUSTOM) {
        if (matchGroup(fonts.composites[raw - 5], weight, style)) |group| if (group.first) |v| return v;
    }
    return entry.variantFor(weight, style);
}

/// Whether a font serves `cp` followed by `next`: an emoji presentation selector
/// (VS16) asks for the font's glyph of the variation sequence (its cmap format 14).
/// Measured: Chromium draws ☺ U+FE0F with the color emoji font although Arial has ☺,
/// and ☺ U+FE0E with Arial.
fn servesSequence(font: *hb.hb_font_t, cp: u21, next: u21) bool {
    if (next != 0xFE0F) return true;
    var glyph: hb.hb_codepoint_t = 0;
    return hb.hb_font_get_variation_glyph(font, cp, next, &glyph) != 0;
}

/// Whether a font has a glyph for `cp` in its character map.
pub fn hasGlyph(font: *hb.hb_font_t, cp: u21) bool {
    var glyph: hb.hb_codepoint_t = 0;
    return hb.hb_font_get_nominal_glyph(font, cp, &glyph) != 0;
}

/// The face for code point `cp` of text in `chain` (CSS Fonts 4 §5.3 cluster
/// matching, a character at a time): the first family of the chain with a face whose
/// `unicode-range` and character map cover it — for a composite face, its faces in
/// order. A face whose range covers `cp` but which is not loaded is skipped and
/// recorded as `pending`. When no family covers `cp`, the system fallback face for it
/// (step 7: `system_fallback`), else the `primary` family's face (its .notdef glyph).
/// Null only if `primary` has no font either.
pub fn faceFor(fonts: *const Fonts, chain: []const types.FontFamily, primary: Handle, weight: types.FontWeight, style: types.FontStyle, cp: u21, next: u21) ?Choice {
    var pending: ?Choice.Pending = null;
    var pending_mask: u32 = 0;
    for (chain) |family| {
        if (family == .custom) {
            if (fonts.compositeFor(family.custom, weight, style)) |faces| {
                for (faces) |sub| {
                    if (sub.failed or !sub.inRange(cp)) continue;
                    const hb_font = sub.hb_font orelse {
                        if (pending == null) pending = .{ .family = family.custom, .face = sub.id };
                        if (family.custom < 32) pending_mask |= @as(u32, 1) << @intCast(family.custom);
                        continue;
                    };
                    if (!hasGlyph(hb_font, cp) or !servesSequence(hb_font, cp, next)) continue;
                    // CSS Fonts 4 §5.2 / §4.4: a variable face takes the weight, clamped to its
                    // descriptor's range, on its `wght` axis (Blink: the selection request's
                    // weight clamped to the face's capabilities).
                    const wght: f32 = if (sub.wght_axis) std.math.clamp(@as(f32, @floatFromInt(@intFromEnum(weight))), sub.weight_min, sub.weight_max) else 0;
                    return .{ .hb_font = hb_font, .ft_face = sub.ft_face.?, .pending = pending, .pending_mask = pending_mask, .wght = wght, .family = family.custom, .features = sub.features };
                }
                continue;
            }
        }
        const entry = fonts.entryFor(familyToHandle(family)) orelse continue;
        const v = fonts.variantOf(entry, familyToHandle(family), weight, style);
        if (!hasGlyph(v.hb_font, cp) or !servesSequence(v.hb_font, cp, next)) continue;
        return .{ .hb_font = v.hb_font, .ft_face = v.ft_face, .pending = pending, .pending_mask = pending_mask, .family = if (family == .custom) family.custom else null };
    }
    if (fonts.systemFallbackFor(chain, weight, style, cp, emojiPresentation(cp, next))) |v| return .{ .hb_font = v.hb_font, .ft_face = v.ft_face, .pending = pending, .pending_mask = pending_mask };
    const entry = fonts.entryFor(primary) orelse return null;
    const v = fonts.variantOf(entry, primary, weight, style);
    return .{ .hb_font = v.hb_font, .ft_face = v.ft_face, .pending = pending, .pending_mask = pending_mask };
}

/// Whether `font`'s GSUB table has the feature `tag` for `script`'s OpenType script (or
/// the one HarfBuzz falls back to), default language system: Blink's
/// `OpenTypeCapsSupport::SupportsOpenTypeFeature`, which decides whether small capitals
/// are synthesized (CSS Fonts 4 §6.6). AAT fonts (morx without GSUB) are not looked into.
pub fn supportsFeature(font: *hb.hb_font_t, script: hb.hb_script_t, tag: [4]u8) bool {
    const face = hb.hb_font_get_face(font);
    if (hb_ot_layout_has_substitution(face) == 0) return false;
    var script_tags: [2]hb.hb_tag_t = .{ 0, 0 };
    var count: c_uint = script_tags.len;
    hb_ot_tags_from_script_and_language(script, null, &count, &script_tags, null, null);
    const gsub = hb.hb_tag_from_string("GSUB", 4);
    var script_index: c_uint = 0;
    _ = hb_ot_layout_table_select_script(face, gsub, count, &script_tags, &script_index, null);
    // HB_OT_LAYOUT_DEFAULT_LANGUAGE_INDEX
    return hb_ot_layout_language_find_feature(face, gsub, script_index, 0xFFFF, hb.hb_tag_from_string(&tag, 4), null) != 0;
}
extern fn hb_ot_layout_has_substitution(face: ?*hb.hb_face_t) hb.hb_bool_t;
extern fn hb_ot_tags_from_script_and_language(script: hb.hb_script_t, language: hb.hb_language_t, script_count: *c_uint, script_tags: [*]hb.hb_tag_t, language_count: ?*c_uint, language_tags: ?[*]hb.hb_tag_t) void;
extern fn hb_ot_layout_table_select_script(face: ?*hb.hb_face_t, table_tag: hb.hb_tag_t, script_count: c_uint, script_tags: [*]const hb.hb_tag_t, script_index: ?*c_uint, chosen_script: ?*hb.hb_tag_t) hb.hb_bool_t;
extern fn hb_ot_layout_language_find_feature(face: ?*hb.hb_face_t, table_tag: hb.hb_tag_t, script_index: c_uint, language_index: c_uint, feature_tag: hb.hb_tag_t, feature_index: ?*c_uint) hb.hb_bool_t;

pub fn init() Fonts {
    return .{};
}

pub fn deinit(fonts: *Fonts) void {
    _ = fonts;
}

/// Register a font for the given generic family. Returns a handle for that family.
/// For custom fonts, use addCustomFont instead.
pub fn setFont(fonts: *Fonts, font: *hb.hb_font_t, ft_face: hb.FT_Face, family: types.FontFamily) Handle {
    const slot: usize = switch (family) {
        .sans_serif => 0,
        .serif => 1,
        .monospace => 2,
        .system_ui => 3,
        .custom => return .invalid,
    };
    fonts.fonts[slot] = .{ .hb_font = font, .ft_face = ft_face };
    return familyToHandle(family);
}

/// Register a @font-face custom font. Returns its Handle (5 + index), or .invalid if at capacity.
pub fn addCustomFont(fonts: *Fonts, ft_face: FT_Face, hb_font: *hb.hb_font_t) Handle {
    if (fonts.custom_count >= MAX_CUSTOM) return .invalid;
    const idx = fonts.custom_count;
    fonts.custom_entries[idx] = .{ .hb_font = hb_font, .ft_face = ft_face };
    fonts.custom_count += 1;
    return @enumFromInt(5 + idx);
}

/// Attach the bold / italic / bold-italic faces of a registered family
/// (generic or custom handle). The caller owns the hb_font_t objects.
pub fn setVariants(fonts: *Fonts, handle: Handle, bold: ?FontEntry.Variant, italic: ?FontEntry.Variant, bold_italic: ?FontEntry.Variant) void {
    const entry = fonts.entryPtr(handle) orelse return;
    entry.bold = bold;
    entry.italic = italic;
    entry.bold_italic = bold_italic;
}

fn entryPtr(fonts: *Fonts, handle: Handle) ?*FontEntry {
    const raw = @intFromEnum(handle);
    if (raw >= 5) {
        const idx = raw - 5;
        if (idx >= fonts.custom_count) return null;
        return if (fonts.custom_entries[idx]) |*e| e else null;
    }
    const slot: usize = switch (handle) {
        .sans_serif => 0,
        .serif => 1,
        .monospace => 2,
        .system_ui => 3,
        else => return null,
    };
    return if (fonts.fonts[slot]) |*e| e else null;
}

fn entryFor(fonts: *const Fonts, handle: Handle) ?FontEntry {
    const raw = @intFromEnum(handle);
    if (raw >= 5) {
        const idx = raw - 5;
        if (idx >= fonts.custom_count) return null;
        return fonts.custom_entries[idx];
    }
    return switch (handle) {
        .sans_serif => fonts.fonts[0],
        .serif => fonts.fonts[1],
        .monospace => fonts.fonts[2],
        .system_ui => fonts.fonts[3],
        else => null,
    };
}

/// The family's face for a weight and style (`FontEntry.variantFor`).
pub fn entryVariant(fonts: *const Fonts, handle: Handle, weight: types.FontWeight, style: types.FontStyle) ?FontEntry.Variant {
    const entry = fonts.entryFor(handle) orelse return null;
    return fonts.variantOf(entry, handle, weight, style);
}

/// The HarfBuzz font to shape a run with: the family's face matching the
/// run's weight and style, or its regular face.
pub fn getVariant(fonts: *const Fonts, handle: Handle, weight: types.FontWeight, style: types.FontStyle) ?*hb.hb_font_t {
    const entry = fonts.entryFor(handle) orelse return null;
    return fonts.variantOf(entry, handle, weight, style).hb_font;
}

/// `setFontSize` for the face `getVariant` would return.
pub fn setFontSizeVariant(fonts: *const Fonts, handle: Handle, weight: types.FontWeight, style: types.FontStyle, size_px: f32) void {
    const entry = fonts.entryFor(handle) orelse return;
    const v = fonts.variantOf(entry, handle, weight, style);
    setFaceSize(v.ft_face, v.hb_font, size_px);
}

/// Reserve a custom slot without populating it (e.g. when @font-face download failed).
/// queryFamily for this slot falls through to sans-serif. Keeps indices aligned with
/// other registered names.
pub fn reserveCustomSlot(fonts: *Fonts) void {
    if (fonts.custom_count < MAX_CUSTOM) fonts.custom_count += 1;
    // custom_entries[idx] stays null — queryFamily returns sans-serif as fallback
}

/// Legacy: set the default (sans-serif) font. Used by demo/test call sites
/// that don't have a separate FT_Face.
pub fn setDefaultFont(fonts: *Fonts, font: *hb.hb_font_t, ft_face: hb.FT_Face) Handle {
    return fonts.setFont(font, ft_face, .sans_serif);
}

/// Query for the best font matching a family. Falls back to sans-serif.
pub fn queryFamily(fonts: Fonts, family: types.FontFamily) Handle {
    switch (family) {
        .custom => |idx| {
            if (idx < fonts.custom_count and fonts.custom_entries[idx] != null)
                return @enumFromInt(5 + idx);
            if (fonts.fonts[0] != null) return .sans_serif;
            return .invalid;
        },
        else => {
            const slot: usize = switch (family) {
                .sans_serif => 0,
                .serif => 1,
                .monospace => 2,
                .system_ui => 3,
                .custom => unreachable,
            };
            if (fonts.fonts[slot] != null) return familyToHandle(family);
            if (fonts.fonts[0] != null) return .sans_serif;
            return .invalid;
        },
    }
}

/// Legacy: query for the default font handle.
pub fn query(fonts: Fonts) Handle {
    return fonts.queryFamily(.sans_serif);
}

pub fn get(fonts: Fonts, handle: Handle) ?*hb.hb_font_t {
    const raw = @intFromEnum(handle);
    if (raw >= 5) {
        const idx = raw - 5;
        if (idx < fonts.custom_count) {
            return if (fonts.custom_entries[idx]) |e| e.hb_font else null;
        }
        return null;
    }
    return switch (handle) {
        .invalid => null,
        .sans_serif => if (fonts.fonts[0]) |e| e.hb_font else null,
        .serif => if (fonts.fonts[1]) |e| e.hb_font else null,
        .monospace => if (fonts.fonts[2]) |e| e.hb_font else null,
        .system_ui => if (fonts.fonts[3]) |e| e.hb_font else null,
        _ => null,
    };
}

/// Resize the underlying FreeType face so HarfBuzz shapes at the given px size.
/// Mutates the FT face (external C state), not the Fonts struct itself.
pub fn setFontSize(fonts: *const Fonts, handle: Handle, size_px: f32) void {
    const raw = @intFromEnum(handle);
    if (raw >= 5) {
        const idx = raw - 5;
        if (idx < fonts.custom_count) {
            if (fonts.custom_entries[idx]) |entry| setFaceSize(entry.ft_face, entry.hb_font, size_px);
        }
        return;
    }
    const slot: usize = switch (handle) {
        .sans_serif => 0,
        .serif => 1,
        .monospace => 2,
        .system_ui => 3,
        .invalid => return,
        _ => return,
    };
    if (fonts.fonts[slot]) |entry| setFaceSize(entry.ft_face, entry.hb_font, size_px);
}

/// The handle of a family of a chain.
pub fn handleOf(family: types.FontFamily) Handle {
    return familyToHandle(family);
}

fn familyToHandle(family: types.FontFamily) Handle {
    return switch (family) {
        .sans_serif => .sans_serif,
        .serif => .serif,
        .monospace => .monospace,
        .system_ui => .system_ui,
        .custom => |idx| @enumFromInt(5 + idx),
    };
}

// Raw font design metrics from the hhea table (size-independent).
// Use these to compute line-height at any font size without FreeType's
// ceil/floor pixel-boundary rounding (which overshoots Chrome by ~0.8px/line).
//
// `line_gap` is the font-intrinsic leading: per CSS line-height:normal,
// Chrome/Firefox distribute it half-above / half-below to widen the
// line-box without moving the baseline. Omitting it makes every text
// line ~(line_gap/upem * font-size) px shorter than Chrome, so baselines
// drift upward progressively in multi-line blocks.
pub const DesignMetrics = struct {
    ascender: i16, // hhea ascent (font units, positive above baseline)
    descender: i16, // |hhea descent| (font units, positive magnitude)
    line_gap: i16, // hhea line-gap (font units, >= 0)
    units_per_em: u16,
};

/// Per-font character widths at a given size, as Blink reads them for text
/// control sizing (`layout_text_control.cc GetAvgCharWidth`, `HasValidAvgCharWidth`):
/// - `avg`: the OS/2 table's `xAvgCharWidth` at the size, rounded only when its
///   fractional part is at least .5 (`std::max(width, roundf(width))`);
/// - `max`: the face bounding box's width rounded to whole pixels, the `+ max − avg`
///   term of a single-line control.
/// Both are null when the average is not valid — Blink's heuristic: it exceeds 1.7 ×
/// the advance of "0" (a font whose average is a CJK full width), or the face has no
/// OS/2 average (not measured: no such face on the host) —: the caller then takes the
/// shaped width of "0" as the average and no max term.
pub const CharWidthMetrics = struct {
    avg: ?f32,
    max: ?f32,
};

// FreeType's SFNT table access (freetype/tttables.h), declared here because
// the HarfBuzz import only pulls in FT_FREETYPE_H. Only the leading fields
// of TT_OS2 are read.
const FT_SFNT_OS2: c_int = 2;
extern fn FT_Get_Sfnt_Table(face: hb.FT_Face, tag: c_int) ?*anyopaque;
const TT_OS2_Head = extern struct {
    version: u16,
    xAvgCharWidth: i16,
};
/// TT_OS2 up to `sxHeight` (FreeType's layout; FT_ULong is c_ulong).
const TT_OS2_XHeight = extern struct {
    version: u16,
    xAvgCharWidth: i16,
    usWeightClass: u16,
    usWidthClass: u16,
    fsType: u16,
    ySubscriptXSize: i16,
    ySubscriptYSize: i16,
    ySubscriptXOffset: i16,
    ySubscriptYOffset: i16,
    ySuperscriptXSize: i16,
    ySuperscriptYSize: i16,
    ySuperscriptXOffset: i16,
    ySuperscriptYOffset: i16,
    yStrikeoutSize: i16,
    yStrikeoutPosition: i16,
    sFamilyClass: i16,
    panose: [10]u8,
    ulUnicodeRange1: c_ulong,
    ulUnicodeRange2: c_ulong,
    ulUnicodeRange3: c_ulong,
    ulUnicodeRange4: c_ulong,
    achVendID: [4]i8,
    fsSelection: u16,
    usFirstCharIndex: u16,
    usLastCharIndex: u16,
    sTypoAscender: i16,
    sTypoDescender: i16,
    sTypoLineGap: i16,
    usWinAscent: u16,
    usWinDescent: u16,
    ulCodePageRange1: c_ulong,
    ulCodePageRange2: c_ulong,
    sxHeight: i16,
};

/// A font's line metrics in CSS px, as Blink computes them
/// (SimpleFontData::PlatformInit): ascent, descent and line gap each
/// rounded to whole pixels; the x-height from the OS/2 table's sxHeight, or
/// the height of the "x" glyph when the table has none (as Skia does).
pub const LineMetrics = struct {
    ascent: f32 = 0,
    descent: f32 = 0,
    line_gap: f32 = 0,
    x_height: f32 = 0,
    /// The cap height (OS/2 `sCapHeight` with the `MVAR` delta, else the top of
    /// "H"; 0 when neither is known). Not rounded.
    cap_height: f32 = 0,
};

///
/// A variable face's metrics are those of an instance (the `MVAR` table moves the
/// x-height, the ascender and the descender with the axes, and FreeType applies it
/// to the face when its coordinates are set): the instance of the element's weight,
/// optical size and variation settings (`axes`, `Variation.of`) on the face its text takes for U+0020 (`faceFor`), the default instance when
/// that is another face. The face is set to it here — it keeps whatever instance a
/// hinted advance (`hintedAdvance`) or an earlier call left, and the metrics of a
/// box then depended on the text shaped before it.
/// The x-height is not read from the FreeType face: FreeType writes a metric of the
/// OS/2 table only when its delta is not zero (`tt_apply_mvar`), so a face set back
/// to an instance without a delta keeps the x-height of the instance before
/// (measured: five values for one face and weight in a load of nextjs.org). It is
/// the file's `sxHeight` plus the `xhgt` delta at the instance, rounded to a font
/// unit as FreeType rounds it.
pub fn lineMetrics(fonts: *const Fonts, handle: Handle, computed_size_px: f32, chain: []const types.FontFamily, weight: types.FontWeight, style: types.FontStyle, axes: Axes) LineMetrics {
    const entry = fonts.entryFor(handle) orelse return .{};
    const face = entry.ft_face;
    // The face's effective size (`size-adjust`, CSS Fonts 5 §4.4).
    const font_size_px = adjustedSize(face, computed_size_px);
    if (face.*.units_per_EM == 0) return .{};
    var x_height_units: i32 = fileXHeight(entry.hb_font);
    var cap_height_units: i32 = fileCapHeight(entry.hb_font);
    if (face.*.face_flags & hb.FT_FACE_FLAG_MULTIPLE_MASTERS != 0) {
        var fixed: [16]hb.FT_Fixed = undefined;
        var n: usize = 0;
        if (fonts.faceFor(chain, handle, weight, style, ' ', 0)) |choice| if (choice.ft_face == face) {
            // The instance its text is drawn with: weight, optical size and settings
            // (Chromium measured: Inter's x-height at 16px is that of `opsz` 16).
            setVariations(choice.hb_font, Variation.of(choice, platformSize(computed_size_px), axes));
            var len: c_uint = 0;
            const coords = hb.hb_font_get_var_coords_normalized(choice.hb_font, &len);
            n = @min(len, fixed.len);
            // HarfBuzz's normalized coordinates are 2.14, FreeType's 16.16.
            for (0..n) |i| fixed[i] = @as(hb.FT_Fixed, coords[i]) << 2;
            if (x_height_units > 0) x_height_units += @intFromFloat(@floor(hb_ot_metrics_get_variation(choice.hb_font, xhgt_tag) + 0.5));
            if (cap_height_units > 0) cap_height_units += @intFromFloat(@floor(hb_ot_metrics_get_variation(choice.hb_font, cpht_tag) + 0.5));
        };
        _ = FT_Set_Var_Blend_Coordinates(face, @intCast(n), if (n == 0) null else &fixed);
    }
    const scale = font_size_px / @as(f32, @floatFromInt(face.*.units_per_EM));
    const line_gap: i32 = @as(i32, face.*.height) - @as(i32, face.*.ascender) + @as(i32, face.*.descender);
    if (x_height_units <= 0) {
        const x_index = hb.FT_Get_Char_Index(face, 'x');
        if (x_index != 0 and hb.FT_Load_Glyph(face, x_index, hb.FT_LOAD_NO_SCALE) == 0) {
            x_height_units = @intCast(face.*.glyph.*.metrics.horiBearingY);
        }
    }
    if (cap_height_units <= 0) {
        const h_index = hb.FT_Get_Char_Index(face, 'H');
        if (h_index != 0 and hb.FT_Load_Glyph(face, h_index, hb.FT_LOAD_NO_SCALE) == 0) {
            cap_height_units = @intCast(face.*.glyph.*.metrics.horiBearingY);
        }
    }
    const metrics = overriddenMetrics(face, font_size_px, .{
        .ascent = @round(@as(f32, @floatFromInt(face.*.ascender)) * scale),
        .descent = @round(@as(f32, @floatFromInt(-face.*.descender)) * scale),
        .line_gap = @round(@as(f32, @floatFromInt(@max(0, line_gap))) * scale),
    });
    return .{
        .ascent = metrics.ascent,
        .descent = metrics.descent,
        .line_gap = metrics.line_gap,
        .x_height = @as(f32, @floatFromInt(x_height_units)) * scale,
        .cap_height = @as(f32, @floatFromInt(@max(0, cap_height_units))) * scale,
    };
}

/// The font metrics of CSS Values 4 §6.1.1 for text in `chain` at `font_size_px`, in
/// px: `ex` and `cap` of the first available font (`handle`, as `lineMetrics`), `ch`
/// the advance measure of "0" in the face that renders it, `ic` that of U+6C34 in the
/// first available font. The
/// spec's fallbacks where a measure is not known: 0.5em (`ex`, `ch`), the ascent
/// (`cap`), 1em (`ic`). Advances are unhinted, at the size truncated to 26.6 (Chromium
/// measured: 16px Liberation Sans gives 1ch = 1139 / 2048 × 16 px).
/// The size a font is made at for a computed font size: Blink's font cache truncates
/// it to 1/100 px (`FontCache::GetFontPlatformData`, `FontCacheKey::
/// PrecisionMultiplier()` = 100), and the font's metrics are those of that size —
/// Chromium measured: at 13.3333px the x-height and cap height of Liberation Serif,
/// DejaVu Math TeX Gyre, Inter and Arial are those of 13.33px.
pub fn platformSize(size_px: f32) f32 {
    if (!(size_px > 0) or size_px > 1e6) return size_px;
    return @floor(size_px * 100.0) / 100.0;
}

pub const UnitMetrics = struct {
    ex: f32,
    cap: f32,
    ch: f32,
    ic: f32,
    /// `line-height: normal`: ascent + descent + line gap, each rounded (`lineMetrics`).
    normal_line_height: f32,
};

pub fn unitMetrics(fonts: *const Fonts, handle: Handle, computed_size_px: f32, chain: []const types.FontFamily, weight: types.FontWeight, style: types.FontStyle, axes: Axes) UnitMetrics {
    const m = fonts.lineMetrics(handle, computed_size_px, chain, weight, style, axes);
    var x_height = m.x_height;
    var cap_height = m.cap_height;
    // A font without OS/2 `sxHeight` / `sCapHeight` (version < 2: DejaVu Sans Mono):
    // Skia measures the hinted outline of "x" / "H" (`getCBoxForLetter`, the system
    // font's light hinting), whole pixels — Chromium measured: 16px DejaVu Sans Mono
    // has 1ex = 9px, 1cap = 12px where the outlines say 8.75 and 11.66.
    if (fonts.entryFor(handle)) |entry| {
        const font_size_px = adjustedSize(entry.ft_face, computed_size_px);
        if (fileXHeight(entry.hb_font) <= 0) if (hintedLetterTop(entry.ft_face, font_size_px, 'x')) |top| {
            x_height = top;
        };
        if (fileCapHeight(entry.hb_font) <= 0) if (hintedLetterTop(entry.ft_face, font_size_px, 'H')) |top| {
            cap_height = top;
        };
    }
    return .{
        // The fallbacks are ems (CSS Values 4 §6.1.1): of the computed size.
        .ex = if (x_height > 0) x_height else computed_size_px / 2,
        .cap = if (cap_height > 0) cap_height else m.ascent,
        .ch = fonts.advanceOf(handle, computed_size_px, chain, weight, style, axes, '0') orelse computed_size_px / 2,
        // Blink takes U+6C34 from the primary font only (Chromium measured: Arial has
        // none and 1ic is 1em though a CJK face here has it).
        .ic = if (fonts.entryFor(handle)) |entry| (if (hb.FT_Get_Char_Index(entry.ft_face, 0x6C34) != 0) fonts.advanceOf(handle, computed_size_px, chain, weight, style, axes, 0x6C34) else null) orelse computed_size_px else computed_size_px,
        .normal_line_height = m.ascent + m.descent + m.line_gap,
    };
}

/// The top of the outline of `cp` at `size_px` hinted for the light target, in px (a
/// size object of its own: the face's active size is left as it was); null for a face
/// without outlines or the glyph.
fn hintedLetterTop(face: FT_Face, size_px: f32, cp: u21) ?f32 {
    if (face.*.face_flags & hb.FT_FACE_FLAG_SCALABLE == 0) return null;
    const index = hb.FT_Get_Char_Index(face, cp);
    if (index == 0) return null;
    const previous = face.*.size;
    var size: hb.FT_Size = undefined;
    if (FT_New_Size(face, &size) != 0) return null;
    defer {
        _ = FT_Activate_Size(previous);
        _ = FT_Done_Size(size);
    }
    if (FT_Activate_Size(size) != 0) return null;
    const size_26_6: hb.FT_F26Dot6 = @intFromFloat(std.math.clamp(size_px * 64.0, 1, 1 << 24));
    if (hb.FT_Set_Char_Size(face, 0, size_26_6, 0, 0) != 0) return null;
    if (hb.FT_Load_Glyph(face, index, Hinting.light.loadFlags()) != 0) return null;
    return @as(f32, @floatFromInt(face.*.glyph.*.metrics.horiBearingY)) / 64.0;
}

/// The advance of `cp` in px in the face of `chain` that renders it, at its weight's
/// instance — the advance its text gets: a web face's hinted whole-pixel advance
/// (`createHintedHbFont`, Chromium measured: 10ch of Liberation Serif at 13.3333px is
/// 70px), any other face's unhinted one; null when no face has it.
fn advanceOf(fonts: *const Fonts, handle: Handle, computed_size_px: f32, chain: []const types.FontFamily, weight: types.FontWeight, style: types.FontStyle, axes: Axes, cp: u21) ?f32 {
    const choice = fonts.faceFor(chain, handle, weight, style, cp, 0) orelse return null;
    const face = choice.ft_face;
    const font_size_px = adjustedSize(face, computed_size_px);
    if (face.*.units_per_EM == 0) return null;
    const index = hb.FT_Get_Char_Index(face, cp);
    if (index == 0) return null;
    if (hb.hb_font_get_user_data(choice.hb_font, &whole_px_key) != null) {
        if (face.*.face_flags & hb.FT_FACE_FLAG_MULTIPLE_MASTERS != 0) setVariations(choice.hb_font, Variation.of(choice, platformSize(computed_size_px), axes));
        setFaceSize(face, choice.hb_font, computed_size_px);
        return @as(f32, @floatFromInt(hb.hb_font_get_glyph_h_advance(choice.hb_font, index))) / @as(f32, hb_units_per_px);
    }
    if (face.*.face_flags & hb.FT_FACE_FLAG_MULTIPLE_MASTERS != 0) {
        setVariations(choice.hb_font, Variation.of(choice, platformSize(computed_size_px), axes));
        var fixed: [16]hb.FT_Fixed = undefined;
        var len: c_uint = 0;
        const coords = hb.hb_font_get_var_coords_normalized(choice.hb_font, &len);
        const n = @min(len, fixed.len);
        for (0..n) |i| fixed[i] = @as(hb.FT_Fixed, coords[i]) << 2;
        _ = FT_Set_Var_Blend_Coordinates(face, @intCast(n), if (n == 0) null else &fixed);
    }
    if (hb.FT_Load_Glyph(face, index, hb.FT_LOAD_NO_SCALE) != 0) return null;
    // At the size truncated to 26.6, as text advances (`linearAdvance`; Chromium
    // measured: 13.3333px Liberation Sans has 10ch = 74.1094px, the advance at 853/64 px).
    const size_26_6 = @floor(font_size_px * 64.0) / 64.0;
    const scale = size_26_6 / @as(f32, @floatFromInt(face.*.units_per_EM));
    return @as(f32, @floatFromInt(face.*.glyph.*.advance.x)) * scale;
}

/// The ascent, descent and line gap of `face` at `font_size_px`, each rounded to whole
/// pixels as `lineMetrics` rounds them (an outline face's default instance).
pub fn faceLineMetrics(face: FT_Face, computed_size_px: f32) LineMetrics {
    const font_size_px = computed_size_px * faceAdjust(face).size;
    const size_26_6: i32 = @intFromFloat(std.math.clamp(font_size_px * 64.0, 0, 1 << 24));
    if (bitmapStrike(face, size_26_6)) |strike| {
        // A bitmap face: the strike's metrics scaled to the size (Skia scales a
        // strike's metrics as its advances).
        if (FT_Select_Size(face, strike.index) != 0 or strike.ppem <= 0) return .{};
        const m = face.*.size.*.metrics;
        const scale = @as(f32, @floatFromInt(size_26_6)) / @as(f32, @floatFromInt(strike.ppem)) / 64.0;
        const gap: i64 = @as(i64, m.height) - @as(i64, m.ascender) + @as(i64, m.descender);
        return .{
            .ascent = @round(@as(f32, @floatFromInt(m.ascender)) * scale),
            .descent = @round(@as(f32, @floatFromInt(-m.descender)) * scale),
            .line_gap = @round(@as(f32, @floatFromInt(@max(0, gap))) * scale),
        };
    }
    if (face.*.units_per_EM == 0) return .{};
    const scale = font_size_px / @as(f32, @floatFromInt(face.*.units_per_EM));
    const line_gap: i32 = @as(i32, face.*.height) - @as(i32, face.*.ascender) + @as(i32, face.*.descender);
    return overriddenMetrics(face, font_size_px, .{
        .ascent = @round(@as(f32, @floatFromInt(face.*.ascender)) * scale),
        .descent = @round(@as(f32, @floatFromInt(-face.*.descender)) * scale),
        .line_gap = @round(@as(f32, @floatFromInt(@max(0, line_gap))) * scale),
    });
}

/// `metrics` with the face's `ascent-override` / `descent-override` /
/// `line-gap-override` (CSS Fonts 5 §4.5): the percentage times the effective font
/// size `font_size_px`, rounded to whole pixels as the font's own metrics are.
fn overriddenMetrics(face: FT_Face, font_size_px: f32, metrics: LineMetrics) LineMetrics {
    const adjust = faceAdjust(face);
    var m = metrics;
    if (adjust.ascent) |a| m.ascent = @round(a * font_size_px);
    if (adjust.descent) |d| m.descent = @round(d * font_size_px);
    if (adjust.line_gap) |g| m.line_gap = @round(g * font_size_px);
    return m;
}

/// Of the primary font's face for `weight` / `style` (Blink's `PrimaryFont`: a bold
/// control reads the bold face's table — measured, Liberation Sans Bold 16px 219 vs 207).
pub fn getCharWidthMetrics(fonts: *const Fonts, handle: Handle, weight: types.FontWeight, style: types.FontStyle, font_size_px: f32) CharWidthMetrics {
    const invalid: CharWidthMetrics = .{ .avg = null, .max = null };
    const entry = fonts.entryFor(handle) orelse return invalid;
    const variant = fonts.variantOf(entry, handle, weight, style);
    const face = variant.ft_face;
    if (face.*.units_per_EM == 0) return invalid;
    const scale = font_size_px / @as(f32, @floatFromInt(face.*.units_per_EM));

    var avg_units: i32 = 0;
    if (FT_Get_Sfnt_Table(face, FT_SFNT_OS2)) |os2_ptr| {
        const os2: *const TT_OS2_Head = @ptrCast(@alignCast(os2_ptr));
        avg_units = os2.xAvgCharWidth;
    }
    if (avg_units <= 0) return invalid;
    // Blink's `FontMetrics::ZeroWidth`: the glyph advance of "0" (`hmtx`, from the
    // parent font in font units), not shaped.
    const zero_index = hb.FT_Get_Char_Index(face, '0');
    if (zero_index != 0) if (hb.hb_font_get_parent(variant.hb_font)) |parent| {
        const zero_units = hb.hb_font_get_glyph_h_advance(parent, zero_index);
        if (@as(f32, @floatFromInt(avg_units)) > @as(f32, @floatFromInt(zero_units)) * 1.7) return invalid;
    };
    const avg = @as(f32, @floatFromInt(avg_units)) * scale;
    const max_units: i32 = @intCast(@max(0, face.*.bbox.xMax - face.*.bbox.xMin));
    return .{
        .avg = @max(avg, @round(avg)),
        .max = @round(@as(f32, @floatFromInt(max_units)) * scale),
    };
}

pub fn getDesignMetrics(fonts: *const Fonts, handle: Handle) DesignMetrics {
    const raw = @intFromEnum(handle);
    const entry: ?FontEntry = if (raw >= 5) blk: {
        const idx = raw - 5;
        break :blk if (idx < fonts.custom_count) fonts.custom_entries[idx] else null;
    } else switch (handle) {
        .sans_serif => fonts.fonts[0],
        .serif => fonts.fonts[1],
        .monospace => fonts.fonts[2],
        .system_ui => fonts.fonts[3],
        else => null,
    };
    if (entry) |e| {
        const face = e.ft_face[0];
        // FreeType exposes face.height = ascender - descender + lineGap (font units).
        // Back out lineGap: descender is negative in FT, so abs(descender) = -descender.
        const line_gap_i32: i32 = @as(i32, face.height) - @as(i32, face.ascender) - @as(i32, -face.descender);
        return .{
            .ascender = face.ascender,
            .descender = -face.descender,
            .line_gap = @intCast(@max(0, line_gap_i32)),
            .units_per_em = face.units_per_EM,
        };
    }
    return .{ .ascender = 0, .descender = 0, .line_gap = 0, .units_per_em = 0 };
}