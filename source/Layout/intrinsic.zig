//! Intrinsic inline sizes of laid-out boxes (CSS Box Sizing 3 §5 "Intrinsic
//! Size Determination", CSS Sizing 3 §5.1 "Intrinsic Contributions").
//!
//! Computed from the box tree after box generation, the way the table, flex
//! and grid algorithms need them: every box's min-content and max-content
//! inline size, and its outer contribution to its parent.
//!
//! - Inline formatting context (CSS Text 3 §5): max-content is the widest
//!   line when only forced breaks (`<br>`, preserved newlines) are taken;
//!   min-content is the widest unbreakable segment when every soft wrap
//!   opportunity is taken. Soft wrap opportunities are the ones line
//!   breaking uses (`Ifc.break_opportunities`: collapsed spaces) plus both
//!   sides of every atomic inline (Chromium breaks around inline-blocks and
//!   replaced elements). A collapsible space at the end of a line hangs, so
//!   it does not count toward the segment it ends. Inline box padding,
//!   border and margin (BoxStart/BoxEnd advances) belong to the adjacent
//!   segment.
//! - Block container: the max of its in-flow children's contributions plus
//!   its own padding and border. Floats are in-flow for this purpose (their
//!   contributions add to the line in max-content; CSS 2.1 leaves the exact
//!   rule to the UA and Chromium takes the max, which is done here).
//! - Row flex container (CSS Flexbox 1 §9.9.1): max-content is the sum of
//!   its items' max-content contributions plus gaps; min-content is their
//!   sum for `nowrap` and the largest one when lines may wrap. A column flex
//!   container behaves as a block container.
//! - Grid container (CSS Grid 2 §5.2): its columns sized under a min-content /
//!   max-content constraint (`grid.intrinsicInlineSizes`).
//! - A box whose `width` is a fixed length, or `min-content` / `max-content`
//!   (CSS Sizing 3 §3.2), contributes that border-box width
//!   (already clamped by min/max-width at layout); `auto`, `fit-content`,
//!   `stretch` and percentage
//!   widths contribute their content size (CSS Sizing 3 §5.2.1: a cyclic
//!   percentage behaves as `auto` for intrinsic contributions). `auto` inline
//!   margins contribute zero.
//! - A replaced element is compressible (§5.2.1, §5.2.2,
//!   `replacedBorderBoxSizes`): a percentage `width` / `max-width` is `auto` /
//!   `none` for its max-content contribution and zero for its min-content one.
//! - A box with inline-size containment (a size query container, CSS Contain 2
//!   §3.1) has the content sizes of an empty box.
const std = @import("std");
const zss = @import("../zss.zig");
const math = zss.math;
const Unit = math.Unit;
const BoxTree = zss.BoxTree;
const Subtree = BoxTree.Subtree;
const Ifc = BoxTree.InlineFormattingContext;
const BoxTreeManaged = zss.Layout.BoxTreeManaged;
const Layout = zss.Layout;
const table = @import("./table.zig");
const sizing = @import("./sizing.zig");
const solve = @import("./solve.zig");
const relayout = @import("./relayout.zig");
const replaced = @import("./replaced.zig");

/// The min- / max-content inline sizes of the content box of a box with size
/// containment on the inline axis, whose subtree ends before `end`: its explicit
/// intrinsic width when it has one (CSS Sizing 4 §5.2), else those of the box without
/// content (CSS Contain 2 §3.1) — zero, for a grid container its empty grid's (its
/// explicit tracks; measured: `grid-template-columns: 100px 60px` is 160px wide).
pub fn containedSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, end: Subtree.Size, flags: zss.BoxTree.Subtree.IntrinsicFlags) Sizes {
    if (flags.explicit_width >= 0) return .{ .min = flags.explicit_width, .max = flags.explicit_width };
    if (layout.box_tree.ptr.grid_containers.getPtr(.{ .subtree_id = subtree_id, .block_idx = index })) |info| {
        return @import("grid.zig").intrinsicInlineSizes(layout, subtree, subtree_id, index, end - index, info);
    }
    return .{};
}

pub const Sizes = struct {
    min: Unit = 0,
    max: Unit = 0,

    fn include(a: *Sizes, b: Sizes) void {
        a.min = @max(a.min, b.min);
        a.max = @max(a.max, b.max);
    }
};

/// Outer min/max-content contribution of block `index` in `subtree` to its
/// containing block: border box (or content-based size) plus non-auto
/// inline margins.
pub fn blockContribution(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) Sizes {
    var sizes = withoutPercentPadding(layout, subtree, index, blockBorderBoxSizes(layout, subtree, subtree_id, index));
    const margins = subtree.items(.specified_margins)[index];
    const margin_sum: Unit = margins[0] +| margins[1];
    sizes.min +|= margin_sum;
    sizes.max +|= margin_sum;
    return sizes;
}

/// The border-box `sizes` of block `index` as it contributes them to its container:
/// a percentage padding counts as zero (CSS Sizing 3 §5.2.1c; it resolves against the
/// container's width once that is known, `relayout.resolvePercentEdges`). A fixed
/// `box-sizing: border-box` width is the contribution, unless the borders and the
/// padding without its percentages are wider.
pub fn withoutPercentPadding(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, sizes: Sizes) Sizes {
    if (subtree.items(.type)[index] != .block) return sizes;
    const edges = relayout.contributionInlineEdges(layout, subtree, index) orelse return sizes;
    const flags = subtree.items(.intrinsic)[index];
    if (flags.border_box and flags.width == .fixed and !flags.own_width_auto) {
        const w = relayout.borderBoxFixedWidth(layout, subtree, index, edges) orelse return sizes;
        return .{ .min = w, .max = w };
    }
    const bo = subtree.items(.box_offsets)[index];
    const extra = @max(0, (bo.border_size.w -| bo.content_size.w) -| edges);
    return .{ .min = @max(0, sizes.min -| extra), .max = @max(0, sizes.max -| extra) };
}

/// Min/max-content border-box inline size of block `index`.
pub fn blockBorderBoxSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) Sizes {
    const bo = subtree.items(.box_offsets)[index];
    const intrinsic = subtree.items(.intrinsic)[index];
    // A table's widths come from its columns (CSS 2.1 §17.5.2), not from
    // its rows as flow children.
    if (table.intrinsicSizes(layout, subtree, subtree_id, index)) |sizes| return sizes;
    if (subtree.items(.node)[index]) |node| if (replacedBorderBoxSizes(layout, subtree, subtree_id, index, node)) |sizes| return sizes;
    // A length, or the `min-content` / `max-content` keyword (CSS Sizing 3 §3.2):
    // the box has that width whatever its containing block's (it was given the
    // keyword's when it was finished, `sizing.settleInline`), and contributes it.
    // `fit-content` and `stretch` depend on the available space like `auto`, and
    // contribute the content's sizes (§5.2: stretch-fit sizing is definite only
    // "when able to resolve extrinsically").
    const edges = bo.border_size.w -| bo.content_size.w;
    if (intrinsic.inlineLimitsVary() or intrinsic.width.keyword() != .none) {
        // §5.2: the limits are those of the constraint the contribution is for
        // (`sizing.contributionLimits`), not the ones the box was last laid out in.
        const content = contentSizes(layout, subtree, subtree_id, index);
        const limits = sizing.contributionLimits(subtree, index, content);
        const preferred: Sizes = switch (intrinsic.width) {
            .fixed => blk: {
                const w = if (intrinsic.specified_inline_size >= 0) intrinsic.specified_inline_size else bo.content_size.w;
                break :blk .{ .min = w, .max = w };
            },
            .min_content => .{ .min = content.min, .max = content.min },
            .max_content => .{ .min = content.max, .max = content.max },
            .auto, .percentage, .fit_content, .stretch => content,
        };
        return .{
            .min = solve.clampSize(preferred.min, limits.min.min, limits.max.min) +| edges,
            .max = solve.clampSize(preferred.max, limits.min.max, limits.max.max) +| edges,
        };
    }
    if (intrinsic.width == .fixed) return .{ .min = bo.border_size.w, .max = bo.border_size.w };

    // CSS 2.1 §10.4 / CSS Sizing 3 §5.2: `min-width` and `max-width` limit the
    // contributions of a box of automatic width too.
    const content = contentSizes(layout, subtree, subtree_id, index);
    const min_w = subtree.items(.min_inline_size)[index];
    const max_w = subtree.items(.max_inline_size)[index];
    return .{ .min = solve.clampSize(content.min, min_w, max_w) +| edges, .max = solve.clampSize(content.max, min_w, max_w) +| edges };
}

/// The border-box contributions of block `index` if it is a replaced element (null:
/// it is not one), CSS Sizing 3 §5.2.1's rules for a cyclic percentage in the box of
/// a replaced element, which is compressible (§5.2.2):
///  - max-content: a percentage `width` counts as `auto`, a percentage `max-width` as
///    `none` (their initial values);
///  - min-content: a percentage `width` or `max-width` is resolved against zero;
///  - a percentage `min-width` is zero for both.
/// Lengths size and limit as they are, a content keyword of `width` is the size
/// `auto` gives the element (§3.2: it has no content to wrap), and the min-content
/// contribution is floored by the minimum size (CSS 2.1 §10.4). Not done: the
/// minimum size of the other axis transferred through the ratio (§5.2.1's floor), a
/// percentage `min-width` inside a math function, and the form controls §5.2.2 also
/// counts as compressible (an `input`, `select`, `textarea`, …: not replaced here).
/// An image whose natural size is not known yet (`unsized_image`: not loaded, lazy,
/// broken) is a replaced element too (tailwindcss.com, s127: lazy images with `width`
/// / `height` attributes and `max-width: 100%` kept their columns at the attributes'
/// widths, Chromium shrinks them): it is sized like an empty box, so its `auto` width
/// is a fixed height through its preferred ratio, else its content's.
fn replacedBorderBoxSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, node: zss.Environment.NodeId) ?Sizes {
    const env = layout.inputs.env;
    const flags = subtree.items(.intrinsic)[index];
    const natural_known = switch (env.getNodeProperty(.replaced, node)) {
        .no => return null,
        .object => true,
        .unsized_image => false,
    };
    const bo = subtree.items(.box_offsets)[index];
    const edges = bo.border_size.w -| bo.content_size.w;
    // The width `auto` gives it (CSS 2.1 §10.3.2): a definite height through the
    // ratio, else the natural width, else the natural height through the ratio, else
    // 300px — before `min-width` / `max-width`.
    const height_definite = !flags.height_auto and !flags.own_height_auto and flags.height_keyword == .none;
    // The preferred ratio from the computed value (`intrinsic.ratio` holds one only
    // where the height follows the width), as `flex.replacedMinimum`.
    const computed = layout.computer.committedValue(.box_gen, .content_width, node);
    const preferred_ratio: Subtree.Ratio = if (computed) |cw|
        replaced.preferredRatio(cw.aspect_ratio, cw.box_sizing, replaced.natural(env, node, flags).ratio) orelse .{}
    else
        flags.ratio;
    // An element with a ratio and no natural size that `auto` made fill its
    // containing block (`width_fills_cb`, `replaced.applyNaturalSize`) contributes
    // that width (Chromium, measured: `replaced-items-probe`'s viewBox-only svg in a
    // 400px flex row is 400 wide, not 300).
    const auto_w = if (flags.width_fills_cb)
        bo.content_size.w
    else if (natural_known)
        transferredHeightLimits(env, subtree, index, node, flags, preferred_ratio, height_definite, replaced.contentInlineSize(env, node, flags, if (height_definite) bo.content_size.h else null, preferred_ratio, .ofBox(bo)))
    // (A percentage height does not give it a width: Chromium, measured on react.dev,
    // a lazy `width: 100%; height: 100%; aspect-ratio: 4/3` image not loaded yet is
    // 0×0 in its shrink-to-fit card.)
    else if (height_definite and flags.height_percentage == null and !preferred_ratio.none())
        math.unitsFromFloat(@round(replaced.widthThrough(preferred_ratio, @floatFromInt(bo.content_size.h), .ofBox(bo))))
    else
        transferredHeightLimits(env, subtree, index, node, flags, preferred_ratio, height_definite, contentSizes(layout, subtree, subtree_id, index).max);
    const preferred: Sizes = switch (flags.width) {
        // A length (a content keyword too: box generation gave it the size `auto`
        // gives, `replaced.applyNaturalSize`); or `auto`, turned into that size there.
        .fixed => if (flags.own_width_auto) .{ .min = auto_w, .max = auto_w } else blk: {
            const w = if (flags.specified_inline_size >= 0) flags.specified_inline_size else bo.content_size.w;
            break :blk .{ .min = w, .max = w };
        },
        // Chromium over the spec: zero for any width with a percentage in it, also
        // one inside a math function (measured: `width: calc(50% + 50px)` on an img
        // contributes 0 to a `min-content` box, where §5.2.1's example has 50px).
        .percentage => .{ .min = 0, .max = auto_w },
        .auto, .min_content, .max_content, .fit_content, .stretch => .{ .min = auto_w, .max = auto_w },
    };
    var limits = sizing.contributionLimits(subtree, index, .{ .min = auto_w, .max = auto_w });
    // A `max-width` with a percentage, plain or in a math function (box generation
    // resolved the latter to a length, `flow.zig`): `none` under a max-content
    // constraint, zero under a min-content one (Chromium, measured: `max-width:
    // calc(100% - 1px)` as `100%`).
    const max_percent = flags.max_width_percentage != null or if (computed) |cw| switch (cw.max_width) {
        .calc => |c| solve.calcHasPercentage(env, c),
        else => false,
    } else false;
    if (max_percent) {
        limits.max.min = 0;
        if (flags.max_width_keyword == .none) limits.max.max = std.math.maxInt(Unit);
    }
    return .{
        .min = solve.clampSize(preferred.min, limits.min.min, limits.max.min) +| edges,
        .max = solve.clampSize(preferred.max, limits.min.max, limits.max.max) +| edges,
    };
}

/// The `auto` content width `w` of replaced block `index` whose height is not
/// definite, within its `min-height` / `max-height` through its ratio (CSS 2.1 §10.4's
/// table for `auto` sizes, CSS Sizing 4 §5.1 transferred limits; measured by
/// `image-as-flexitem-size-*.html`: a 16px image with `min-height: 34px` is 34 wide).
/// A definite height already went through its limits.
fn transferredHeightLimits(env: *const zss.Environment, subtree: Subtree.View, index: Subtree.Size, node: zss.Environment.NodeId, flags: Subtree.IntrinsicFlags, preferred: Subtree.Ratio, height_definite: bool, w: Unit) Unit {
    if (height_definite) return w;
    const ratio = replaced.ratioOf(preferred, replaced.natural(env, node, flags).ratio) orelse return w;
    const edges: replaced.Edges = .ofBox(subtree.items(.box_offsets)[index]);
    const min_h = subtree.items(.min_block_size)[index];
    const max_h = subtree.items(.max_block_size)[index];
    const through = struct {
        fn width(r: Subtree.Ratio, h: Unit, e: replaced.Edges) Unit {
            return math.unitsFromFloat(@round(replaced.widthThrough(r, @floatFromInt(h), e)));
        }
    };
    var result = w;
    if (max_h < std.math.maxInt(Unit) / 2) result = @min(result, through.width(ratio, max_h, edges));
    if (min_h > 0) result = @max(result, through.width(ratio, min_h, edges));
    return result;
}

/// Min/max-content border-box size of block `index` from its content alone,
/// ignoring a fixed `width` (a table cell's specified width is combined with
/// this by the table algorithm).
pub fn contentBorderBoxSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) Sizes {
    const bo = subtree.items(.box_offsets)[index];
    const edges = bo.border_size.w -| bo.content_size.w;
    var content = contentSizes(layout, subtree, subtree_id, index);
    content.min +|= edges;
    content.max +|= edges;
    return content;
}

/// Min/max-content size of the content box of block `index`, whose subtree
/// size is `skip` (passed in: box generation writes it to the subtree only
/// when the block is finished).
pub fn contentBoxSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, skip: Subtree.Size) Sizes {
    return contentSizesTo(layout, subtree, subtree_id, index, index + skip, null);
}

/// `contentBoxSizes` of a box being finished, whose flags are not in the subtree
/// yet: `content_h` is its definite content height (null: none).
pub fn contentBoxSizesOfHeight(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, skip: Subtree.Size, content_h: ?Unit) Sizes {
    return contentSizesTo(layout, subtree, subtree_id, index, index + skip, @as(?Unit, content_h));
}

/// Min/max-content size of the content box of block `index`: the widest
/// in-flow child contribution, or for a row flex container the sum of its
/// items' contributions (CSS Flexbox 1 §9.9.1).
fn contentSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) Sizes {
    return contentSizesTo(layout, subtree, subtree_id, index, index + subtree.items(.skip)[index], null);
}

/// `own_h`: the box's definite content height when its flags are not in the subtree
/// yet (null: read them).
fn contentSizesTo(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, end: Subtree.Size, own_h: ??Unit) Sizes {
    const box_tree = layout.box_tree.ptr;
    var result: Sizes = .{};
    // Inline-size containment (CSS Contain 2 §3.1): the intrinsic sizes of a box
    // without content, or its explicit intrinsic width.
    if (subtree.items(.intrinsic)[index].contain != .normal) return containedSizes(layout, subtree, subtree_id, index, end, subtree.items(.intrinsic)[index]);
    const skips = subtree.items(.skip);
    const types = subtree.items(.type);
    // CSS Grid 2 §5.2: the intrinsic sizes of a grid container are the sums of its
    // columns sized under a min-content / max-content constraint.
    if (layout.box_tree.ptr.grid_containers.getPtr(.{ .subtree_id = subtree_id, .block_idx = index })) |info| {
        return @import("grid.zig").intrinsicInlineSizes(layout, subtree, subtree_id, index, end - index, info);
    }
    const flex_row = if (layout.box_tree.ptr.flex_containers.get(.{ .subtree_id = subtree_id, .block_idx = index })) |info| (if (info.isColumn()) null else info) else null;
    // A fixed height of the container (its content box), for its stretched items.
    const flex_definite_h: ?Unit = if (flex_row == null) null else if (own_h) |h| h else blk: {
        const flags = subtree.items(.intrinsic)[index];
        if (flags.height_auto or flags.specified_block_size < 0 or flags.height_percentage != null) break :blk null;
        break :blk solve.clampSize(flags.specified_block_size, subtree.items(.min_block_size)[index], subtree.items(.max_block_size)[index]);
    };
    var items: Unit = 0;
    var child = index + 1;
    while (child < end) : (child += skips[child]) {
        // (A fieldset's rendered legend contributes as its content does, HTML §15.3.12.)
        if (subtree.items(.out_of_flow)[child] and !subtree.items(.intrinsic)[child].legend) continue;
        var sizes = switch (types[child]) {
            .ifc_container => |ifc_id| blk: {
                const ifc = box_tree.getIfc(ifc_id);
                // Inter-element white space is not a flex item (§4).
                if (flex_row != null and !ifc.has_visible_content) continue;
                break :blk ifcSizes(layout, ifc, subtree, subtree_id);
            },
            .subtree_proxy => |child_id| subtreeSizes(layout, child_id),
            else => blockContribution(layout, subtree, subtree_id, child),
        };
        if (flex_row) |info| {
            // An item stretched to the container's definite height contributes
            // that height through its ratio (§9.8).
            if (flex_definite_h) |h| if (@import("flex.zig").stretchedItemContribution(layout, subtree, child, &info, h)) |w| {
                sizes.max = w;
            };
            // §9.9.1: max-content is the sum of the items' max-content
            // contributions; min-content is their sum on a single line and
            // the largest one when lines may wrap. Gaps add between items.
            const gap: Unit = if (items > 0) info.mainGap(null) else 0;
            result.max +|= sizes.max +| gap;
            result.min = if (info.wrap == .nowrap) result.min +| sizes.min +| gap else @max(result.min, sizes.min);
            items +|= 1;
        } else result.include(sizes);
    }
    return result;
}

/// The min- / max-content contribution of in-flow child `index`, whatever it is: a
/// block (with its margins), an anonymous inline formatting context or a subtree
/// proxy.
pub fn childSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) Sizes {
    return switch (subtree.items(.type)[index]) {
        .ifc_container => |ifc_id| ifcSizes(layout, layout.box_tree.ptr.getIfc(ifc_id), subtree, subtree_id),
        .subtree_proxy => |child_id| subtreeSizes(layout, child_id),
        .block => blockContribution(layout, subtree, subtree_id, index),
    };
}

/// The content a subtree proxy stands for: the widest contribution among
/// the subtree's top-level entries (inline formatting contexts, blocks and
/// further proxies).
fn subtreeSizes(layout: *Layout, subtree_id: Subtree.Id) Sizes {
    const box_tree = layout.box_tree.ptr;
    const view = box_tree.getSubtree(subtree_id).view();
    const skips = view.items(.skip);
    var result: Sizes = .{};
    var entry: Subtree.Size = 0;
    while (entry < view.len) : (entry += skips[entry]) {
        if (view.items(.out_of_flow)[entry]) continue;
        result.include(switch (view.items(.type)[entry]) {
            .ifc_container => |ifc_id| ifcSizes(layout, box_tree.getIfc(ifc_id), view, subtree_id),
            .subtree_proxy => |child_id| subtreeSizes(layout, child_id),
            else => blockContribution(layout, view, subtree_id, entry),
        });
    }
    return result;
}

/// Min/max-content inline size of an inline formatting context. `subtree`
/// is the subtree holding the IFC's inline-block boxes. The soft wrap
/// opportunities are those line breaking takes (`Ifc.break_opportunities`,
/// `Ifc.atomic_breaks`): an unbreakable segment ends after the glyph of one. A
/// collapsible or `pre-wrap` space (`Ifc.spaces`) is removed at the start of a line
/// and hangs at the end of a line or of a segment (CSS Text 3 §4.1.2-§4.1.3).
pub fn ifcSizes(layout: *Layout, ifc: *const Ifc, subtree: Subtree.View, subtree_id: Subtree.Id) Sizes {
    if (ifc.glyphs.len == 0) return .{};
    const glyphs = ifc.glyphs.slice();
    const indices = glyphs.items(.index);
    const metrics = glyphs.items(.metrics);
    const breaks = ifc.break_opportunities.items;
    const atomic_breaks = ifc.atomic_breaks.items;
    const spaces = ifc.spaces.items;

    var result: Sizes = .{};
    // CSS Text 3 §8.1: the first line starts past `text-indent`, its percentage 0 for
    // intrinsic sizes (a negative indent shortens it).
    const indent: Unit = if (ifc.first_formatted_line) ifc.text_indent.units(null) else 0;
    var line: Unit = indent; // current line for max-content
    var line_has_content = false;
    var hanging: Unit = 0; // advance of collapsible spaces ending the line
    var segment: Unit = indent; // current unbreakable segment for min-content
    var segment_hanging: Unit = 0; // spaces ending the segment
    var next_break: usize = 0;
    var next_atomic_break: usize = 0;
    var next_space: usize = 0;

    var i: usize = 0;
    while (i < glyphs.len) : (i += 1) {
        if (indices[i] == 0) {
            // Special glyph pair [0, encoded]; its advance is on the first entry.
            const advance = metrics[i].advance;
            i +|= 1;
            const special = Ifc.Special.decode(indices[i]);
            switch (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(special.kind)))) {
                .LineBreak => {
                    result.max = @max(result.max, line -| hanging);
                    line = 0;
                    hanging = 0;
                    line_has_content = false;
                    result.min = @max(result.min, segment -| segment_hanging);
                    segment = 0;
                    segment_hanging = 0;
                },
                .InlineBlock => {
                    // Atomic inline: its min-content size joins the segment it
                    // is in (opportunities beside it end that, below).
                    const block_index: Subtree.Size = special.data;
                    const atomic = inlineBlockContribution(layout, subtree, subtree_id, block_index);
                    line +|= atomic.max;
                    hanging = 0;
                    line_has_content = true;
                    segment +|= atomic.min;
                    segment_hanging = 0;
                },
                // Out of flow: no contribution.
                .OutOfFlowInline, .OutOfFlowBlock => {},
                // A float (CSS Sizing 3 §5.2, as Blink): its max-content
                // contribution is beside the line's content, its min-content
                // contribution stands alone.
                .Float => {
                    const float = blockContribution(layout, subtree, subtree_id, @intCast(special.data));
                    line +|= float.max;
                    result.min = @max(result.min, float.min);
                },
                // A preserved tab, at its advance in the last line layout.
                .ZeroGlyphIndex, .Tab, .Symbol => {
                    line +|= advance;
                    hanging = 0;
                    line_has_content = true;
                    segment +|= advance;
                    segment_hanging = 0;
                },
                .BoxStart, .BoxEnd => {
                    line +|= advance;
                    segment +|= advance;
                },
            }
        } else {
            const advance = metrics[i].advance;
            while (next_space < spaces.len and spaces[next_space].glyph < i) next_space += 1;
            const space = next_space < spaces.len and spaces[next_space].glyph == i;
            if (space) {
                // Removed at the start of a line, hangs at its end.
                if (line_has_content) {
                    line +|= advance;
                    hanging +|= advance;
                    segment +|= advance;
                    segment_hanging +|= advance;
                }
            } else {
                line +|= advance;
                hanging = 0;
                line_has_content = true;
                segment +|= advance;
                segment_hanging = 0;
            }
        }
        // A soft wrap opportunity after this glyph ends the segment.
        while (next_break < breaks.len and breaks[next_break] < i) next_break += 1;
        while (next_atomic_break < atomic_breaks.len and atomic_breaks[next_atomic_break] < i) next_atomic_break += 1;
        if ((next_break < breaks.len and breaks[next_break] == i) or
            (next_atomic_break < atomic_breaks.len and atomic_breaks[next_atomic_break] == i))
        {
            result.min = @max(result.min, segment -| segment_hanging);
            segment = 0;
            segment_hanging = 0;
        }
    }
    result.max = @max(result.max, line -| hanging);
    result.min = @max(result.min, segment -| segment_hanging);
    return result;
}

fn inlineBlockContribution(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) Sizes {
    switch (subtree.items(.type)[index]) {
        .subtree_proxy => |child_id| {
            const child_subtree = layout.box_tree.ptr.getSubtree(child_id).view();
            var sizes = blockBorderBoxSizes(layout, child_subtree, child_id, 0);
            const margins = subtree.items(.margins)[index];
            // An inline-block's margins are never over-constrained.
            sizes.min +|= margins.left +| margins.right;
            sizes.max +|= margins.left +| margins.right;
            return sizes;
        },
        else => return blockContribution(layout, subtree, subtree_id, index),
    }
}
