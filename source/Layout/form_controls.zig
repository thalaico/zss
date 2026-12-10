//! Intrinsic sizes of form controls (HTML Rendering §15.5.14 "The input
//! element as a text entry widget", §15.5.15 "The textarea element",
//! §15.5.16 "The select element"). The spec leaves the exact algorithm to
//! the user agent; this is Chromium's (Blink `LayoutTextControlSingleLine`,
//! `LayoutTextControlMultiLine`, `LayoutMenuList`), checked against headless
//! Chromium's `getBoundingClientRect` on the host's font stack:
//!
//! - text entry `<input>`: content width = ceil(avg × size + max − avg), where
//!   avg is the font's average character width (OS/2 `xAvgCharWidth`, rounded
//!   only up: `max(w, roundf(w))`) and max the rounded width of its bounding box;
//!   for an invalid average (`Fonts.CharWidthMetrics`) avg is the width of "0" and
//!   the max term is dropped; `size` defaults to 20. Content
//!   height = the font's normal line height.
//! - `<textarea>`: content width = ceil(avg × cols) + the scrollbar
//!   reservation, height = rows × line height (cols 20, rows 2 by default).
//! - `<select>` (menulist): content width = ceil(widest option text) + the
//!   arrow area, height = line height + 2.
//!
//! Under size containment (CSS Contain 2 §3.1, CSS Sizing 4 §5.2) an explicit
//! intrinsic size (`contain-intrinsic-*`) is the content box size on its axis, for
//! every kind; without one, a menulist under `contain: size` is sized as an empty
//! one (the arrow area wide), while text controls keep their sizes (they come from
//! `size` / `cols` / `rows`, not from content) — Chromium measured, also that
//! `contain: inline-size` alone keeps a menulist's option width.
//!
//! The sizes replace `auto` `width`/`height` only — an author size wins —
//! and are content-box sizes, so the UA stylesheet's padding and border add
//! to them (Chromium's controls are `box-sizing: border-box` for *specified*
//! sizes, which does not change the intrinsic case). Without this, an empty
//! `<input>` laid out as an inline-block with no children was 0×0: nothing
//! to paint, nothing to hit-test, nothing for Playwright to fill.
const std = @import("std");
const zss = @import("../zss.zig");
const hb = @import("harfbuzz").c;
const Environment = zss.Environment;
const NodeId = Environment.NodeId;
const Fonts = zss.Fonts;
const Layout = zss.Layout;
const BoxGen = Layout.BoxGen;
const BlockUsedSizes = BoxGen.BlockUsedSizes;
const solve = @import("./solve.zig");
const flow = @import("./flow.zig");

/// Chromium reserves its non-overlay vertical scrollbar in a textarea's
/// intrinsic width (measured: 15px at 100% zoom on Linux; ceil(avg × cols) + 15 for
/// every face and size tried, s128 — 16 compensated for the average rounded down).
const textarea_scrollbar_reserve_px: f32 = 15;
/// Chromium's menulist arrow + inner padding beyond the widest option.
const select_arrow_area_px: f32 = 20;
/// Chromium's menulist inner block padding (1px above and below the text).
const select_block_padding_px: f32 = 2;
const default_input_size: u32 = 20;
const default_textarea_cols: u32 = 20;
const default_textarea_rows: u32 = 2;

const Kind = enum { text_input, textarea, select, list_box, toggle };

/// The size of a checkbox or radio button with its native appearance: Blink's
/// `LayoutTheme` sets an `auto` width or height to 13px (each on its own; the UA sheet
/// makes it the border box), measured: a computed `width` / `height` of 13px. Under
/// `appearance: none` it has no size of its own (CSS UI 4 §7.2: its primitive
/// appearance, an element with no content: 0 × 0, measured).
const toggle_size_px: f32 = 13;

/// Give a form control's `auto` width and height their intrinsic values.
/// No-op for other elements, for controls without a usable font, and for
/// input types that have no text entry widget (hidden, checkbox, radio,
/// buttons, file, range, color: their boxes come from the UA stylesheet or
/// their content).
/// A control's font and its normal line metrics.
const ControlFont = struct {
    props: zss.values.groups.Tag.SpecifiedValues(.font),
    handle: Fonts.Handle,
    size_px: f32,
    /// CSS `line-height: normal` the way Blink computes it: ascent, descent
    /// and line gap each rounded to whole pixels, then summed.
    line_height_px: f32,
    /// The font's height: rounded ascent + rounded descent (Blink
    /// `FontMetrics::Height`).
    font_height_px: f32,
    /// The rounded ascent: the baseline's distance below the line's top.
    ascent_px: f32,
};

fn controlFont(layout: *Layout, node: NodeId) ?ControlFont {
    const computer = &layout.computer;
    const font_props = computer.getSpecifiedValueForNode(.box_gen, .font, node);
    if (font_props.font == .none) return null;
    const font_size_px = computer.resolvedFontSizePxForNode(.box_gen, node);
    const fonts = layout.inputs.fonts;
    const handle = fonts.queryFamily(font_props.font_family);
    if (handle == .invalid) return null;
    const design = fonts.getDesignMetrics(handle);
    if (design.units_per_em == 0) return null;
    const scale = font_size_px / @as(f32, @floatFromInt(design.units_per_em));
    const ascent_px = @round(@as(f32, @floatFromInt(design.ascender)) * scale);
    const font_height_px = ascent_px + @round(@as(f32, @floatFromInt(design.descender)) * scale);
    return .{
        .props = font_props,
        .handle = handle,
        .size_px = font_size_px,
        .line_height_px = font_height_px + @round(@as(f32, @floatFromInt(design.line_gap)) * scale),
        .font_height_px = font_height_px,
        .ascent_px = ascent_px,
    };
}

/// The baseline of a form control as an inline-level box, from its
/// border-box top; null for other elements. Blink aligns a
/// control by its inner text's baseline, which is a line of the control's
/// font centred in the content box — empty or not (CSS 2.1 §10.8.1 would
/// give an empty control no baseline; HTML Rendering leaves controls to
/// the UA).
pub fn baseline(layout: *Layout, node: NodeId, box_offsets: zss.BoxTree.BoxOffsets) ?zss.math.Unit {
    const env = layout.inputs.env;
    // A checkbox or radio button with its native appearance aligns by its
    // border-box bottom, its bottom margin below the baseline (Blink
    // `LayoutTheme::BaselinePosition`); under `appearance: none` it is an
    // empty inline-block (no baseline of its own here).
    if (env.nodeTagEql(node, "input") and nativeAppearance(layout, node)) {
        var buf: [32]u8 = undefined;
        if (attributeString(env, node, "type", &buf)) |t| {
            if (std.ascii.eqlIgnoreCase(t, "checkbox") or std.ascii.eqlIgnoreCase(t, "radio")) return box_offsets.border_size.h;
        }
    }
    // An input button with an empty label has the line `lineIfEmpty` gives
    // it, and aligns by that line's baseline as by its label's.
    if (isInputButton(env, node) and !hasLabel(env, node)) {
        const font = controlFont(layout, node) orelse return null;
        const upp: f32 = @floatFromInt(zss.math.units_per_pixel);
        const line_h: zss.math.Unit = zss.math.unitsFromFloat(@round(usedLineHeightPx(layout, node, font) * upp));
        const content: zss.math.Unit = zss.math.unitsFromFloat(font.line_height_px * upp);
        const ascent: zss.math.Unit = zss.math.unitsFromFloat(font.ascent_px * upp);
        return box_offsets.content_pos.y +| @divFloor(line_h -| content, 2) +| ascent;
    }
    const kind = kindOf(env, node) orelse return null;
    if (kind == .textarea or kind == .toggle) return null;
    const font = controlFont(layout, node) orelse return null;
    const upp: f32 = @floatFromInt(zss.math.units_per_pixel);
    if (kind == .select) {
        // The line centred in the content box, the font's height centred in the
        // line, each offset floored (measured: a 16px Arial select with
        // `appearance: none` and line heights 10, 16, 17, 24 and 40px aligns
        // its text on one baseline).
        const line_h: zss.math.Unit = zss.math.unitsFromFloat(selectLineHeightPx(layout, node, font) * upp);
        const font_h: zss.math.Unit = zss.math.unitsFromFloat(font.font_height_px * upp);
        const ascent: zss.math.Unit = zss.math.unitsFromFloat(font.ascent_px * upp);
        const px = zss.math.units_per_pixel;
        const half_space = @divFloor(@divFloor(box_offsets.content_size.h -| line_h, 2), px) * px;
        const half_leading = @divFloor(@divFloor(line_h -| font_h, 2), px) * px;
        return box_offsets.content_pos.y +| half_space +| half_leading +| ascent;
    }
    const line_h: zss.math.Unit = zss.math.unitsFromFloat(font.line_height_px * upp);
    const ascent: zss.math.Unit = zss.math.unitsFromFloat(font.ascent_px * upp);
    return box_offsets.content_pos.y +| @divFloor(box_offsets.content_size.h -| line_h, 2) +| ascent;
}

/// The used `line-height` of `node` in px (CSS 2.1 §10.8.1; `normal` is the
/// font's normal line height).
fn usedLineHeightPx(layout: *Layout, node: NodeId, font: ControlFont) f32 {
    return switch (layout.computer.computedFontForNode(.box_gen, node).line_height) {
        .normal => font.line_height_px,
        .number => |n| n * font.size_px,
        .length => |px| px,
        // Computed to lengths (StyleComputer.computeFont).
        .em, .rem, .mixed => unreachable,
    };
}

/// The line height of a select's text: the used `line-height`, where `normal`
/// is the primary font's height — rounded ascent + descent, no line gap
/// (Chromium measured over Arial, Liberation Serif / Mono at 8–40px; with
/// its native appearance `line-height` computes to `normal`, StyleComputer).
fn selectLineHeightPx(layout: *Layout, node: NodeId, font: ControlFont) f32 {
    return switch (layout.computer.computedFontForNode(.box_gen, node).line_height) {
        .normal => font.font_height_px,
        else => usedLineHeightPx(layout, node, font),
    };
}

/// The height of the line of a single-line text control: Blink lays the inner
/// editor out at the control's `line-height`, never below the font's normal
/// line height
/// (measured: `line-height: 1.5` at 16px makes a 24px line, `40px` a 40px one,
/// `5px` leaves Arial 13.33px at its 15px).
fn textLineHeightPx(layout: *Layout, node: NodeId, font: ControlFont) f32 {
    return @max(usedLineHeightPx(layout, node, font), font.line_height_px);
}

/// The content height of a block whose content is `auto_height` tall. HTML
/// Rendering ("The input element as a button") leaves the rendering of an
/// `<input>` button (submit, reset, button) to the UA; Chromium gives it a
/// line even when its label is empty (an `<input type=button>` without a
/// value is as tall as one with a label; a `<button>` with no content has no
/// line).
pub fn lineIfEmpty(layout: *Layout, node: NodeId, auto_height: zss.math.Unit) zss.math.Unit {
    if (auto_height != 0) return auto_height;
    if (!isInputButton(layout.inputs.env, node)) return auto_height;
    const font = controlFont(layout, node) orelse return auto_height;
    const upp: f32 = @floatFromInt(zss.math.units_per_pixel);
    return zss.math.unitsFromFloat(@round(usedLineHeightPx(layout, node, font) * upp));
}

/// Whether an input button has a label to show: its value attribute when it
/// has one, else the default label of submit and reset (`button` has none).
fn hasLabel(env: *const Environment, node: NodeId) bool {
    if (env.nodeAttributeValueByName(node, "value")) |value| {
        const interner = switch (env.case_options.attribute_values) {
            .insensitive => &env.attribute_values_insensitive,
            .sensitive => &env.attribute_values_sensitive,
        };
        var it = interner.iterator(@intFromEnum(value));
        while (it.next()) |segment| if (segment.len > 0) return true;
        return false;
    }
    var type_buf: [32]u8 = undefined;
    const t = attributeString(env, node, "type", &type_buf) orelse return false;
    return !std.ascii.eqlIgnoreCase(t, "button");
}

/// An `<input>` whose type is submit, reset or button: a push button whose
/// label is its value (or the type's default label).
pub fn isInputButton(env: *const Environment, node: NodeId) bool {
    if (!env.nodeTagEql(node, "input")) return false;
    var buf: [32]u8 = undefined;
    const t = attributeString(env, node, "type", &buf) orelse return false;
    for ([_][]const u8{ "submit", "reset", "button" }) |b| if (std.ascii.eqlIgnoreCase(t, b)) return true;
    return false;
}

pub fn applyIntrinsicSizes(layout: *Layout, node: NodeId, sizes: *BlockUsedSizes) void {
    const env = layout.inputs.env;
    const kind = kindOf(env, node) orelse return;
    if (sizes.get(.inline_size) != null and !sizes.was_auto_inline_size and sizes.get(.block_size) != null) return;
    const native = nativeAppearance(layout, node);
    if (kind == .toggle) {
        if (!native) return;
        // 13px as a specified size: of the border box under `box-sizing:
        // border-box` (the UA sheet's), else of the content box.
        const border_box = layout.computer.getSpecifiedValueForNode(.box_gen, .content_width, node).box_sizing == .border_box;
        const toggle = solve.positiveLength(.px, toggle_size_px);
        if (sizes.get(.inline_size) == null or sizes.was_auto_inline_size) {
            const edges = if (border_box) sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end else 0;
            sizes.setValue(.inline_size, @max(0, toggle -| edges));
            sizes.was_auto_inline_size = false;
            sizes.intrinsic.own_width_auto = sizes.intrinsic.width == .auto;
            sizes.intrinsic.width = .fixed;
        }
        if (sizes.get(.block_size) == null) {
            const edges = if (border_box) sizes.border_block_start +| sizes.border_block_end +| sizes.padding_block_start +| sizes.padding_block_end else 0;
            sizes.setValue(.block_size, @max(0, toggle -| edges));
            sizes.intrinsic.height_auto = false;
            sizes.intrinsic.own_height_auto = true;
            sizes.intrinsic.height_percentage = null;
            sizes.intrinsic.height_calc_percentage = false;
            sizes.intrinsic.percent_height_auto = false;
        }
        return;
    }

    const font = controlFont(layout, node) orelse return;
    if (kind == .list_box) {
        // A list box (HTML §15.5.16) is as wide as its rows (fit-content: the UA
        // sheet's options are blocks) and as high as its display size in rows,
        // once they are laid out (`flow.listBoxHeight`).
        const upp: f32 = @floatFromInt(zss.math.units_per_pixel);
        sizes.intrinsic.list_box_rows = zss.select.displaySize(env, node);
        sizes.intrinsic.list_box_empty_row = zss.math.unitsFromFloat((font.font_height_px + 1) * upp);
        return;
    }
    // Size containment: the computer is on `node` at every caller.
    const containment = flow.containmentOf(&layout.computer);
    const explicit = flow.explicitSizes(&layout.computer, containment);
    const font_props = font.props;
    const font_size_px = font.size_px;
    const fonts = layout.inputs.fonts;
    const handle = font.handle;
    const chars = fonts.getCharWidthMetrics(handle, font_props.font_weight, font_props.font_style, font_size_px);
    // An invalid average: the shaped width of "0" (Blink `ComputeTextWidth`; Noto Serif
    // CJK JP's "0" is 557 units in `hmtx`, 550 shaped — Chromium's 8.8 px at 16 px).
    const avg: f32 = chars.avg orelse blk: {
        if (kind != .text_input and kind != .textarea) break :blk 0;
        fonts.setFontSizeVariant(handle, font_props.font_weight, font_props.font_style, font_size_px);
        const hb_font = fonts.getVariant(handle, font_props.font_weight, font_props.font_style) orelse break :blk 0;
        break :blk textAdvancePx(hb_font, "0");
    };

    var width_px: f32 = 0;
    var height_px: f32 = 0;
    switch (kind) {
        .text_input => {
            const size = attributeInteger(env, node, "size", default_input_size);
            // Blink: avg × size, plus (max − avg) when the average is valid, the sum
            // rounded up to a whole pixel (measured: Liberation Sans 16px, size=8 is 95,
            // 8 × 9.2734 + 30 − 9.2734 = 94.91; ceiling the product first gives 96).
            const n: f32 = @floatFromInt(size);
            width_px = @ceil(avg * n + if (chars.max) |m| m - avg else 0);
            height_px = textLineHeightPx(layout, node, font);
        },
        .textarea => {
            const cols = attributeInteger(env, node, "cols", default_textarea_cols);
            const rows = attributeInteger(env, node, "rows", default_textarea_rows);
            width_px = @ceil(avg * @as(f32, @floatFromInt(cols))) + textarea_scrollbar_reserve_px;
            // Each row is a line of the used line-height, with no minimum
            // (measured: `line-height: 5px` makes two rows 10px).
            height_px = usedLineHeightPx(layout, node, font) * @as(f32, @floatFromInt(rows));
        },
.toggle, .list_box => unreachable,
        .select => {
            fonts.setFontSizeVariant(handle, font_props.font_weight, font_props.font_style, font_size_px);
            const hb_font = fonts.getVariant(handle, font_props.font_weight, font_props.font_style);
            const options: f32 = if (containment.size == .size) 0 else @ceil(widestOptionWidth(env, node, hb_font));
            // The drop-down arrow's area and the block padding are the native
            // appearance's (measured: `appearance: none` takes 20px and 2px off).
            width_px = options + if (native) select_arrow_area_px else 0;
            height_px = selectLineHeightPx(layout, node, font) + if (native) select_block_padding_px else 0;
        },
    }
    const upp: f32 = @floatFromInt(zss.math.units_per_pixel);
    if (explicit[0] >= 0) width_px = @as(f32, @floatFromInt(explicit[0])) / upp;
    if (explicit[1] >= 0) height_px = @as(f32, @floatFromInt(explicit[1])) / upp;

    // A block-level control's `width: auto` has already been filled in with
    // the containing block's width by `adjustWidthAndMargins`; the flag says
    // it was auto. Controls do not stretch (Chromium: a `display: block`
    // input keeps its intrinsic width, left-aligned).
    // The sizes are the control's own, not its content's: its intrinsic
    // contributions (shrink-to-fit floats and absolutely positioned boxes,
    // flex and table sizing) are that width, and relayout keeps the height.
    if (sizes.get(.inline_size) == null or sizes.was_auto_inline_size) {
        sizes.setValue(.inline_size, solve.positiveLength(.px, width_px));
        sizes.was_auto_inline_size = false;
        // (A content keyword is sized as `auto` here, and is not `auto`.)
        sizes.intrinsic.own_width_auto = sizes.intrinsic.width == .auto;
        sizes.intrinsic.width = .fixed;
        // As a replaced element's natural width (set before `flow.solveSizes` records
        // it): the width the box was given, read by flex sizing (§4.5).
        sizes.intrinsic.specified_inline_size = solve.clampSize(solve.positiveLength(.px, width_px), sizes.min_inline_size, sizes.max_inline_size);
    }
    if (sizes.get(.block_size) == null) {
        sizes.setValue(.block_size, solve.positiveLength(.px, height_px));
        sizes.intrinsic.height_auto = false;
        sizes.intrinsic.own_height_auto = true;
        sizes.intrinsic.height_percentage = null;
        sizes.intrinsic.height_calc_percentage = false;
        sizes.intrinsic.percent_height_auto = false;
    }
}

/// Whether `node` asks for its native appearance (CSS UI 4 §7.2).
fn nativeAppearance(layout: *Layout, node: NodeId) bool {
    return layout.computer.getSpecifiedValueForNode(.box_gen, .box_style, node).appearance.native();
}

/// Whether `node` is an `input` in the Checkbox or Radio Button state.
pub fn isToggle(env: *const Environment, node: NodeId) bool {
    if (!env.nodeTagEql(node, "input")) return false;
    return kindOf(env, node) == .toggle;
}

/// An `<input>` with a single-line text entry widget (HTML §15.5.14).
pub fn isTextInput(env: *const Environment, node: NodeId) bool {
    return kindOf(env, node) == .text_input;
}

fn kindOf(env: *const Environment, node: NodeId) ?Kind {
    if (env.nodeTagEql(node, "textarea")) return .textarea;
    if (env.nodeTagEql(node, "select")) return if (zss.select.isDropDown(env, node)) .select else .list_box;
    if (!env.nodeTagEql(node, "input")) return null;
    var buf: [32]u8 = undefined;
    const type_value = attributeString(env, node, "type", &buf) orelse return .text_input;
    // HTML §4.10.5 — the types with no text entry widget. An unknown type
    // is "text" (the invalid value default).
    if (std.ascii.eqlIgnoreCase(type_value, "checkbox") or std.ascii.eqlIgnoreCase(type_value, "radio")) return .toggle;
    const widgetless = [_][]const u8{ "hidden", "submit", "button", "reset", "image", "file", "range", "color" };
    for (widgetless) |t| if (std.ascii.eqlIgnoreCase(type_value, t)) return null;
    return .text_input;
}

/// The value of attribute `name` on `node`, copied into `buf`; null when
/// absent or longer than the buffer.
fn attributeString(env: *const Environment, node: NodeId, name: []const u8, buf: []u8) ?[]const u8 {
    const value = env.nodeAttributeValueByName(node, name) orelse return null;
    const interner = switch (env.case_options.attribute_values) {
        .insensitive => &env.attribute_values_insensitive,
        .sensitive => &env.attribute_values_sensitive,
    };
    var it = interner.iterator(@intFromEnum(value));
    var len: usize = 0;
    while (it.next()) |segment| {
        if (len + segment.len > buf.len) return null;
        @memcpy(buf[len .. len + segment.len], segment);
        len += segment.len;
    }
    return buf[0..len];
}

/// HTML "rules for parsing non-negative integers" for a size/cols/rows
/// attribute; absent, invalid or zero values take the default (the
/// attributes' "limited to only positive numbers with fallback" reflection).
fn attributeInteger(env: *const Environment, node: NodeId, name: []const u8, default: u32) u32 {
    var buf: [32]u8 = undefined;
    const text = attributeString(env, node, name, &buf) orelse return default;
    var i: usize = 0;
    while (i < text.len and std.ascii.isWhitespace(text[i])) : (i += 1) {}
    if (i < text.len and text[i] == '+') i += 1;
    var value: u32 = 0;
    var digits: usize = 0;
    while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) {
        digits +|= 1;
        if (value < 1_000_000) value = value * 10 + (text[i] - '0');
    }
    if (digits == 0 or value == 0) return default;
    return value;
}

/// The advance width in px of the widest option label of select `node` (its list
/// of options, `zss.select`: the `label` attribute or the collapsed text, an
/// option in an optgroup after Blink's four spaces of indent — measured), shaped
/// with `hb_font`; 0 without options or font.
fn widestOptionWidth(env: *const Environment, node: NodeId, hb_font: ?*hb.hb_font_t) f32 {
    const font = hb_font orelse return 0;
    var widest: f32 = 0;
    var buf: [4096]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    var it = zss.select.Options.init(env, node);
    while (it.next()) |item| {
        fba.reset();
        var label: std.ArrayListUnmanaged(u8) = .empty;
        zss.select.appendLabel(env, item.option, item.in_group, fba.allocator(), &label) catch continue;
        widest = @max(widest, textAdvancePx(font, label.items));
    }
    return widest;
}

/// Total shaped advance of `text` in px (HarfBuzz positions, `Fonts.hb_units_per_px`).
fn textAdvancePx(font: *hb.hb_font_t, text: []const u8) f32 {
    if (text.len == 0) return 0;
    const buffer = hb.hb_buffer_create() orelse return 0;
    defer hb.hb_buffer_destroy(buffer);
    hb.hb_buffer_set_direction(buffer, hb.HB_DIRECTION_LTR);
    hb.hb_buffer_set_script(buffer, hb.HB_SCRIPT_LATIN);
    hb.hb_buffer_set_language(buffer, hb.hb_language_from_string("en", -1));
    hb.hb_buffer_add_utf8(buffer, text.ptr, @intCast(text.len), 0, @intCast(text.len));
    if (hb.hb_buffer_allocation_successful(buffer) == 0) return 0;
    hb.hb_shape(font, buffer, null, 0);
    var count: c_uint = 0;
    const positions = hb.hb_buffer_get_glyph_positions(buffer, &count);
    var total: i64 = 0;
    var i: c_uint = 0;
    while (i < count) : (i += 1) total += positions[i].x_advance;
    return @as(f32, @floatFromInt(total)) / zss.Fonts.hb_units_per_px;
}
