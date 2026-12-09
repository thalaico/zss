//! Sizing of replaced elements: CSS 2.1 §10.3.2 (width), §10.6.2 (height)
//! and the §10.4 table of min/max constraint violations for a replaced
//! element with a natural ratio whose width and height are both `auto`.
//! The host gives the natural dimensions and ratio (CSS Images 3 §4.1) in
//! CSS px as the node properties `natural_width` / `natural_height` /
//! `natural_ratio`; any of them may be absent (an `<svg>` with only a
//! `viewBox` has a ratio and no dimensions). An image whose natural size is
//! not known (`Replaced.unsized_image`: not loaded, broken) is sized like an
//! empty element.
//!
//! Runs inside the size solvers, before auto margins are resolved, so a
//! block-level replaced element's margins (§10.3.4) follow from its width.

const std = @import("std");

const zss = @import("../zss.zig");
const Unit = zss.math.Unit;
const units_per_pixel = zss.math.units_per_pixel;
const NodeId = zss.Environment.NodeId;

const BlockUsedSizes = zss.Layout.BoxGen.BlockUsedSizes;

/// CSS 2.1 §10.3.2 / §10.6.2: the size of a replaced element with no natural
/// width, height or ratio to go by.
const default_width_px: f32 = 300;
const default_height_px: f32 = 150;

/// Give a replaced element's `auto` width and/or height their used values.
/// `width_auto` says whether the specified width was `auto` (a block's
/// auto width may already hold the containing block's width).
/// `stretch_width` is the width the constraint equation of a block-level
/// non-replaced element in normal flow gives (the containing block's width
/// less the element's margins, borders and padding), when it is known: §10.3.2
/// suggests it for an element with a natural ratio and no natural dimensions,
/// and Chromium uses it.
/// `aspect`: the computed `aspect-ratio`; the preferred ratio is the natural one
/// unless a `<ratio>` without `auto` replaces it (CSS Sizing 4 §4.1). That one is of
/// the box `box-sizing` names (§5.1: `box_sizing`); the natural ratio is always of
/// the content box. Sizes go through it with `Ratio.blockSize` / `inlineSize`'s
/// rule (`heightThrough` / `widthThrough` here, in floats).
/// The natural dimensions of a replaced element, in layout units (as floats).
pub const Natural = struct {
    w: ?f32 = null,
    h: ?f32 = null,
    ratio: ?zss.math.LayoutRatio = null,
};

/// The natural dimensions of replaced element `node` whose box has `flags`. Under
/// size containment (CSS Contain 2 §3.1 "sizing as if empty") the element has a
/// natural width and height of zero and no natural aspect ratio on the contained
/// axes, or its explicit intrinsic size there (CSS Sizing 4 §5.2). Measured in
/// Chromium: `<img style="contain: size; width: 100px">` is 100×0, with
/// `aspect-ratio: 1/1` 100×100, with `contain-intrinsic-size: 30px 15px` 30×15.
pub fn natural(env: *const zss.Environment, node: NodeId, flags: zss.BoxTree.Subtree.IntrinsicFlags) Natural {
    const upp: f32 = @floatFromInt(units_per_pixel);
    var result: Natural = .{
        .w = if (env.getNodeProperty(.natural_width, node)) |w| w * upp else null,
        .h = if (env.getNodeProperty(.natural_height, node)) |h| h * upp else null,
    };
    switch (flags.contain) {
        .normal => {
            // Blink's natural ratio: the given one, else the natural size's (a
            // `LayoutRatio` of the width and height as floats).
            const given = env.getNodeProperty(.natural_ratio, node) orelse blk: {
                const w = result.w orelse break :blk null;
                const h = result.h orelse break :blk null;
                break :blk if (w > 0 and h > 0) [2]f32{ w / upp, h / upp } else null;
            };
            if (given) |g| {
                const l = zss.math.LayoutRatio.fromSizeF(g[0], g[1]);
                if (!l.isEmpty()) result.ratio = l;
            }
        },
        .inline_size, .size => {
            result.w = @floatFromInt(@max(0, flags.explicit_width));
            if (flags.contain == .size) result.h = @floatFromInt(@max(0, flags.explicit_height));
        },
    }
    return result;
}

pub fn applyNaturalSize(env: *const zss.Environment, node: NodeId, sizes: *BlockUsedSizes, width_auto: bool, stretch_width: ?Unit, aspect: zss.values.types.AspectRatio, box_sizing: zss.values.types.BoxSizing) void {
    switch (env.getNodeProperty(.replaced, node)) {
        .no, .unsized_image => return,
        .object => {},
    }
    const upp: f32 = @floatFromInt(units_per_pixel);
    const nat = natural(env, node, sizes.intrinsic);
    const natural_w = nat.w;
    const natural_h = nat.h;
    const natural_ratio = nat.ratio;
    const ratio = preferredRatio(aspect, box_sizing, natural_ratio);
    // A ratio that is not the natural one, or of the border box: kept for a later
    // width (`heightForWidth`) and for every other reader of `intrinsic.ratio`.
    const replaced_ratio: ?Ratio = if (ratio) |r| (if (r.border_box or natural_ratio == null or !std.meta.eql(r.layout, natural_ratio.?)) r else null) else null;
    const edges: Edges = .{
        .w = units(sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end),
        .h = units(sizes.border_block_start +| sizes.border_block_end +| sizes.padding_block_start +| sizes.padding_block_end),
    };

    // CSS Sizing 3 §3.2, §5.1: a content keyword of `min-width` / `max-width` /
    // `min-height` / `max-height` is the size `auto` gives the element in that
    // axis — from a definite size in the other axis through the ratio, else the
    // natural size, else the default object size. (Its min-content, max-content
    // and fit-content sizes are one size: it has no content to wrap.) A size
    // already set is limited anew. The axis with a definite size goes second: its
    // limits come from the other one's used size.
    const kw = sizes.intrinsic;
    const inline_keywords = kw.min_width_keyword.intrinsic() or kw.max_width_keyword.intrinsic();
    const block_keywords = kw.min_height_keyword.intrinsic() or kw.max_height_keyword.intrinsic();
    const width_set = sizes.get(.inline_size) != null;
    for ([2]bool{ !width_set, width_set }) |block_axis| {
        if (block_axis and block_keywords) {
            const content: f32 = if (width_set and ratio != null)
                heightThrough(ratio.?, units(sizes.get(.inline_size).?), edges)
            else
                natural_h orelse if (natural_w != null and ratio != null) heightThrough(ratio.?, natural_w.?, edges) else default_height_px * upp;
            const size = zss.math.unitsFromFloat(@round(content));
            if (kw.min_height_keyword.intrinsic()) sizes.min_block_size = size;
            if (kw.max_height_keyword.intrinsic()) sizes.max_block_size = size;
            if (sizes.get(.block_size)) |h| sizes.setValue(.block_size, h);
        }
        if (!block_axis and inline_keywords) {
            const content: f32 = if (sizes.get(.block_size) != null and ratio != null)
                widthThrough(ratio.?, units(sizes.get(.block_size).?), edges)
            else
                natural_w orelse if (natural_h != null and ratio != null) widthThrough(ratio.?, natural_h.?, edges) else default_width_px * upp;
            const size = zss.math.unitsFromFloat(@round(content));
            if (kw.min_width_keyword.intrinsic()) sizes.min_inline_size = size;
            if (kw.max_width_keyword.intrinsic()) sizes.max_inline_size = size;
            if (sizes.get(.inline_size)) |w| sizes.setValue(.inline_size, w);
        }
    }
    const height_auto = sizes.get(.block_size) == null;
    if (!width_auto and !height_auto) return;

    const min_w: f32 = @floatFromInt(sizes.min_inline_size);
    const max_w: f32 = @max(min_w, units(sizes.max_inline_size));
    const min_h: f32 = @floatFromInt(sizes.min_block_size);
    const max_h: f32 = @max(min_h, units(sizes.max_block_size));

    var w: f32 = undefined;
    var h: f32 = undefined;
    if (width_auto and height_auto) {
        // §10.3.2 and §10.6.2 for both `auto`, in their order.
        // Given another width later (a stretched flex item), the height follows it.
        if (replaced_ratio) |r| sizes.intrinsic.ratio = r;
        sizes.intrinsic.replaced_auto_height = true;
        if (natural_w) |nw| {
            w = nw;
            // A `<ratio>` without `auto` replaces the natural ratio: the height is the
            // natural width through it, the natural height left aside (Chromium
            // measured: a 100×100 image with `aspect-ratio: 2/1` is 100×50).
            h = if (replaced_ratio) |r| heightThrough(r, nw, edges) else natural_h orelse if (ratio) |r| heightThrough(r, nw, edges) else default_height_px * upp;
        } else if (natural_h) |nh| {
            h = nh;
            w = if (ratio) |r| widthThrough(r, nh, edges) else default_width_px * upp;
        } else if (ratio) |r| {
            w = if (stretch_width) |sw| @floatFromInt(@max(0, sw)) else default_width_px * upp;
            sizes.intrinsic.width_fills_cb = stretch_width != null;
            // The height floored to the layout unit, the width taken back from it
            // (Blink, measured: 293px wide through 3:1 is 292.96875 × 97.65625).
            h = @floor(heightThrough(r, w, edges));
            if (stretch_width != null) w = @floor(widthThrough(r, h, edges));
        } else {
            w = default_width_px * upp;
            h = default_height_px * upp;
        }
        if (ratio != null and w > 0 and h > 0) {
            // The size scaled with its proportions kept: those of the box the ratio
            // is of (the border box for a `<ratio>` under `box-sizing: border-box`).
            const e: Edges = if (ratio.?.border_box) edges else .{};
            const bw = w + e.w;
            const bh = h + e.h;
            // §10.4: the size adjusted to the min/max constraints with the
            // ratio kept where they allow.
            if (w > max_w and h > max_h) {
                if ((max_w + e.w) / bw <= (max_h + e.h) / bh) {
                    h = @max(min_h, ((max_w + e.w) * bh / bw - e.h));
                    w = max_w;
                } else {
                    w = @max(min_w, ((max_h + e.h) * bw / bh - e.w));
                    h = max_h;
                }
            } else if (w < min_w and h < min_h) {
                if ((min_w + e.w) / bw <= (min_h + e.h) / bh) {
                    w = @min(max_w, ((min_h + e.h) * bw / bh - e.w));
                    h = min_h;
                } else {
                    h = @min(max_h, ((min_w + e.w) * bh / bw - e.h));
                    w = min_w;
                }
            } else if (w < min_w and h > max_h) {
                w = min_w;
                h = max_h;
            } else if (w > max_w and h < min_h) {
                w = max_w;
                h = min_h;
            } else if (w > max_w) {
                h = @max(((max_w + e.w) * bh / bw - e.h), min_h);
                w = max_w;
            } else if (w < min_w) {
                h = @min(((min_w + e.w) * bh / bw - e.h), max_h);
                w = min_w;
            } else if (h > max_h) {
                w = @max(((max_h + e.h) * bw / bh - e.w), min_w);
                h = max_h;
            } else if (h < min_h) {
                w = @min(((min_h + e.h) * bw / bh - e.w), max_w);
                h = min_h;
            }
        } else {
            w = std.math.clamp(w, min_w, max_w);
            h = std.math.clamp(h, min_h, max_h);
        }
    } else if (width_auto) {
        // §10.3.2: the used height times the ratio; else the natural width;
        // else 300px.
        h = @floatFromInt(sizes.get(.block_size).?);
        // Floored to the layout unit (Blink, measured: 100px through 16:9 is
        // 177.765625).
        w = std.math.clamp(if (ratio) |r| @floor(widthThrough(r, h, edges)) else natural_w orelse default_width_px * upp, min_w, max_w);
    } else {
        w = @floatFromInt(sizes.get(.inline_size).?);
        h = @floatFromInt(heightForWidth(env, node, sizes.intrinsic, sizes.get(.inline_size).?, sizes.min_block_size, sizes.max_block_size, replaced_ratio orelse .{}, edges));
        if (replaced_ratio) |r| sizes.intrinsic.ratio = r;
        // Laid out again at another width (a grid area, a flex item's size), the
        // height follows (`relayout.relayoutContent`).
        sizes.intrinsic.replaced_auto_height = true;
    }

    if (width_auto) {
        sizes.setValue(.inline_size, zss.math.unitsFromFloat(@round(w)));
        sizes.was_auto_inline_size = false;
        // (A content keyword is sized as `auto` here, and is not `auto`.)
        sizes.intrinsic.own_width_auto = sizes.intrinsic.width == .auto;
        // The width is the element's own, not the containing block's: its
        // intrinsic contributions are that width.
        sizes.intrinsic.width = .fixed;
    }
    if (height_auto) {
        sizes.setValue(.block_size, zss.math.unitsFromFloat(@round(h)));
        sizes.intrinsic.height_auto = false;
        sizes.intrinsic.own_height_auto = true;
        sizes.intrinsic.height_percentage = null;
        sizes.intrinsic.height_calc_percentage = false;
        sizes.intrinsic.percent_height_auto = false;
    }
}

/// CSS 2.1 §10.6.2: the `auto` height of replaced element `node` at the used width
/// `width`: the width divided by the natural ratio; else the natural height; else
/// 150px — within the min/max heights.
/// `preferred`: a preferred aspect ratio that replaces the natural one (`intrinsic.ratio`,
/// `value` 0: none); `edges`: the box's borders and padding per axis.
pub fn heightForWidth(env: *const zss.Environment, node: NodeId, flags: zss.BoxTree.Subtree.IntrinsicFlags, width: Unit, min_block_size: Unit, max_block_size: Unit, preferred: Ratio, edges: Edges) Unit {
    const upp: f32 = @floatFromInt(units_per_pixel);
    const nat = natural(env, node, flags);
    const natural_h = nat.h;
    const ratio = ratioOf(preferred, nat.ratio);
    const min_h: f32 = @floatFromInt(min_block_size);
    const max_h: f32 = @max(min_h, units(max_block_size));
    const w: f32 = @floatFromInt(width);
    const h = std.math.clamp(if (ratio) |r| heightThrough(r, w, edges) else natural_h orelse default_height_px * upp, min_h, max_h);
    return zss.math.unitsFromFloat(@round(h));
}

/// CSS Sizing 3 §5.1: the content size of replaced element `node` on the inline
/// axis (its min-content and max-content sizes are one): from its definite content
/// height `block_size` through its ratio (`preferred`, else the natural one); else
/// the natural width; else the natural height through the ratio; else 300px.
pub fn contentInlineSize(env: *const zss.Environment, node: NodeId, flags: zss.BoxTree.Subtree.IntrinsicFlags, block_size: ?Unit, preferred: Ratio, edges: Edges) Unit {
    const upp: f32 = @floatFromInt(units_per_pixel);
    const nat = natural(env, node, flags);
    const natural_w = nat.w;
    const natural_h = nat.h;
    const ratio = ratioOf(preferred, nat.ratio);
    const size: f32 = if (block_size != null and ratio != null)
        widthThrough(ratio.?, units(block_size.?), edges)
    else
        natural_w orelse if (natural_h != null and ratio != null) widthThrough(ratio.?, natural_h.?, edges) else default_width_px * upp;
    return zss.math.unitsFromFloat(@round(size));
}

/// The width replaced element `node` has when its width is `auto` and nothing else
/// sizes it (CSS 2.1 §10.3.2): the natural width; else the natural height through
/// the natural ratio; else 300px. Null when `node` is no sized replaced element.
pub fn naturalWidth(env: *const zss.Environment, node: NodeId, flags: zss.BoxTree.Subtree.IntrinsicFlags) ?Unit {
    if (env.getNodeProperty(.replaced, node) != .object) return null;
    const upp: f32 = @floatFromInt(units_per_pixel);
    const nat = natural(env, node, flags);
    if (nat.w) |w| return zss.math.unitsFromFloat(@round(w));
    if (nat.h) |h| {
        if (nat.ratio) |ratio| return ratio.widthFor(zss.math.unitsFromFloat(h));
    }
    return zss.math.unitsFromFloat(default_width_px * upp);
}

fn units(v: Unit) f32 {
    return @floatFromInt(v);
}

const Ratio = zss.BoxTree.Subtree.Ratio;

/// A box's borders and padding, per axis, in layout units.
pub const Edges = struct {
    w: f32 = 0,
    h: f32 = 0,

    pub fn ofBox(bo: zss.BoxTree.BoxOffsets) Edges {
        return .{ .w = units(bo.border_size.w -| bo.content_size.w), .h = units(bo.border_size.h -| bo.content_size.h) };
    }
};

/// A replaced element's preferred aspect ratio (CSS Sizing 4 §4.1): the computed
/// `aspect-ratio`'s `<ratio>` unless it is `auto` with a natural ratio, then that;
/// of the border box for a `<ratio>` without `auto` under `box-sizing: border-box`
/// (§5.1). Null when there is none.
pub fn preferredRatio(aspect: zss.values.types.AspectRatio, box_sizing: zss.values.types.BoxSizing, natural_ratio: ?zss.math.LayoutRatio) ?Ratio {
    const v = aspect.preferred(natural_ratio) orelse return null;
    return .{ .layout = v, .border_box = aspect.usesBoxSizing() and box_sizing == .border_box };
}

/// The ratio a replaced element's sizes go through: `preferred` (its `intrinsic.ratio`)
/// when it has one, else its natural ratio (of the content box).
pub fn ratioOf(preferred: Ratio, natural_ratio: ?zss.math.LayoutRatio) ?Ratio {
    if (!preferred.none()) return preferred;
    return if (natural_ratio) |v| .{ .layout = v } else null;
}

/// The content height for the content width `w` through `r` (CSS Sizing 4 §5.1: the
/// ratio is of the border box when `r.border_box`).
/// (`Ratio.blockSize`'s rule on these floats: whole layout units.)
pub fn heightThrough(r: Ratio, w: f32, edges: Edges) f32 {
    return units(r.blockSize(zss.math.unitsFromFloat(w), zss.math.unitsFromFloat(edges.w), zss.math.unitsFromFloat(edges.h)));
}

/// The content width for the content height `h` through `r`.
pub fn widthThrough(r: Ratio, h: f32, edges: Edges) f32 {
    return units(r.inlineSize(zss.math.unitsFromFloat(h), zss.math.unitsFromFloat(edges.w), zss.math.unitsFromFloat(edges.h)));
}
