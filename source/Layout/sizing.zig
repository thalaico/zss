//! The `<box-size>` keywords of the sizing properties (CSS Box Sizing 3).
//!
//! §3.2 gives `width`, `height`, `min-width`, `min-height`, `max-width`,
//! `max-height` (and `flex-basis`, by reference to `<'width'>`) four keywords
//! beside a `<length-percentage>`:
//!
//! - `min-content` / `max-content`: the box's intrinsic sizes (§5.1), "the size it
//!   would have if it was a float given an auto preferred size in that axis and if
//!   its containing block was zero-sized / infinitely-sized";
//! - `fit-content`: `min(max-content, max(min-content, stretch))`;
//! - `stretch`: stretch-fit sizing (§4.2), the size at which the margin box fills
//!   the containing block, auto margins taken as zero, the inner size never
//!   negative. Where the containing block's size is not definite it behaves as
//!   `auto` (preferred size), 0 (minimum) or `none` (maximum).
//!
//! On the block axis a content keyword is the box's automatic size (§3.2).
//!
//! A content keyword needs the content, so it becomes a length when the box is
//! finished, not when its style is solved: box generation makes the box with the
//! width `auto` gives it and limits that limit nothing (`flow.solveAllSizes`), and
//! `settleInline` gives it its keyword sizes at the end of `BoxGen.popFlowBlock`.
//! The kinds stay with the box (`BoxTree.Subtree.IntrinsicFlags`: `width`,
//! `min_width_keyword`, ...), and every later sizing of the box against another
//! available size takes them anew: `relayout.usedInlineSize` for a box of a block
//! or float formatting context, `borderBoxInlineSize` for a flex or grid item and
//! an absolutely positioned box. Between two sizings the stored
//! `min_inline_size` / `max_inline_size` / `min_block_size` / `max_block_size` hold
//! what the keywords last came to, so a reader that only clamps needs to know
//! nothing of them.
//!
//! Not done (CSS Sizing 4): `fit-content(<length-percentage>)`, `contain`,
//! `calc-size()` — they do not parse.
const std = @import("std");
const zss = @import("../zss.zig");
const math = zss.math;
const Unit = math.Unit;
const BoxTree = zss.BoxTree;
const Subtree = BoxTree.Subtree;
const Layout = zss.Layout;
const SizeKeyword = zss.values.types.SizeKeyword;

const intrinsic = @import("./intrinsic.zig");
const relayout = @import("./relayout.zig");
const replaced = @import("./replaced.zig");
const solve = @import("./solve.zig");

const none = std.math.maxInt(Unit);

/// §3.2: the content-box size keyword `keyword` comes to, for a box whose content
/// sizes are `content` and whose stretch-fit size is `stretch`.
pub fn keywordSize(keyword: SizeKeyword, content: intrinsic.Sizes, stretch: Unit) Unit {
    return switch (keyword) {
        .none => unreachable,
        .min_content => content.min,
        .max_content => content.max,
        // "min(max-content, max(min-content, stretch))"
        .fit_content => @min(content.max, @max(content.min, stretch)),
        .stretch => stretch,
    };
}

/// §4.2: the stretch fit into `available` of a box whose inline padding and
/// borders sum to `edges` and whose inline margins (auto as zero) to `margins`.
pub fn stretchFit(available: Unit, edges: Unit, margins: Unit) Unit {
    return @max(0, available -| edges -| margins);
}

/// §5.1: the min-content and max-content sizes of the content box of finished
/// block `index`. A replaced element's are one size (`replaced.contentInlineSize`:
/// from its height, when that is not the one its width gives it).
pub fn contentSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) intrinsic.Sizes {
    const bo = subtree.items(.box_offsets)[index];
    const edges = bo.border_size.w -| bo.content_size.w;
    if (subtree.items(.node)[index]) |node| {
        if (layout.inputs.env.getNodeProperty(.replaced, node) == .object) {
            const flags = subtree.items(.intrinsic)[index];
            const w = replaced.contentInlineSize(
                layout.inputs.env,
                node,
                flags,
                if (flags.replaced_auto_height) null else bo.content_size.h,
                flags.ratio,
                .ofBox(bo),
            );
            return .{ .min = w, .max = w };
        }
    }
    const border_box = intrinsic.contentBorderBoxSizes(layout, subtree, subtree_id, index);
    return .{ .min = @max(0, border_box.min -| edges), .max = @max(0, border_box.max -| edges) };
}

/// The inline margins of block `index` that count against the available space:
/// the specified ones, `auto` as zero (§4.2). A percentage start margin is kept as
/// it was last resolved. Not done: a percentage end margin counts as zero (the used
/// end margin of a block holds what CSS 2.1 §10.3.3 left over, and the percentage
/// is not kept with the box).
fn inlineMargins(subtree: Subtree.View, index: Subtree.Size) Unit {
    const flags = subtree.items(.intrinsic)[index];
    const specified = subtree.items(.specified_margins)[index];
    const used = subtree.items(.margins)[index];
    // (In an `rtl` containing block the left margin is the one §10.3.3 solves, and the
    // right one keeps its resolved percentage.)
    const left: Unit = if (flags.margin_start_auto) 0 else if (specified[0] != 0 or flags.cb_rtl) specified[0] else used.left;
    const right: Unit = if (flags.margin_end_auto) 0 else if (specified[1] != 0 or !flags.cb_rtl) specified[1] else used.right;
    return left +| right;
}

/// CSS 2.1 §10.4: a percentage `min-width` / `max-width` of block `index` against
/// its containing block's width `cb_width` — for a box whose containing block was
/// not known, or was another, when its style was solved (the content of a
/// shrink-to-fit box, of a resized flex or grid item).
pub fn resolvePercentLimits(subtree: Subtree.View, index: Subtree.Size, cb_width: Unit) void {
    const flags = subtree.items(.intrinsic)[index];
    if (flags.min_width_percentage == null and flags.max_width_percentage == null) return;
    const bo = subtree.items(.box_offsets)[index];
    const edges: Unit = if (flags.border_box) bo.border_size.w -| bo.content_size.w else 0;
    if (flags.min_width_percentage) |p| subtree.items(.min_inline_size)[index] = @max(0, solve.positivePercentage(p, cb_width) -| edges);
    if (flags.max_width_percentage) |p| subtree.items(.max_inline_size)[index] = @max(0, solve.positivePercentage(p, cb_width) -| edges);
}

/// §5.2: what `min-width` and `max-width` are for the intrinsic contributions of a
/// box. `min` is the minimum and `max` the maximum, each under a min-content
/// (`.min`) and under a max-content constraint (`.max`).
pub const ContributionLimits = struct { min: intrinsic.Sizes, max: intrinsic.Sizes };

/// The limits of the content-box contributions of block `index`, whose content
/// sizes are `content`: a length as it is; a percentage as `auto` / `none`
/// (§5.2.1, it depends on the size the contribution goes into); `min-content` and
/// `max-content` as those sizes; `fit-content` as the size of the constraint (its
/// stretch fit is zero under a min-content and infinite under a max-content
/// constraint); `stretch` as 0 / `none` (§4.2: no definite size to fill).
pub fn contributionLimits(subtree: Subtree.View, index: Subtree.Size, content: intrinsic.Sizes) ContributionLimits {
    const flags = subtree.items(.intrinsic)[index];
    const stored_min = subtree.items(.min_inline_size)[index];
    const stored_max = subtree.items(.max_inline_size)[index];
    var limits: ContributionLimits = .{ .min = .{ .min = stored_min, .max = stored_min }, .max = .{ .min = stored_max, .max = stored_max } };
    if (flags.min_width_percentage != null) limits.min = .{ .min = 0, .max = 0 };
    if (flags.max_width_percentage != null) limits.max = .{ .min = none, .max = none };
    switch (flags.min_width_keyword) {
        .none => {},
        .min_content => limits.min = .{ .min = content.min, .max = content.min },
        .max_content => limits.min = .{ .min = content.max, .max = content.max },
        .fit_content => limits.min = content,
        .stretch => limits.min = .{ .min = 0, .max = 0 },
    }
    switch (flags.max_width_keyword) {
        .none => {},
        .min_content => limits.max = .{ .min = content.min, .max = content.min },
        .max_content => limits.max = .{ .min = content.max, .max = content.max },
        .fit_content => limits.max = content,
        .stretch => limits.max = .{ .min = none, .max = none },
    }
    return limits;
}

/// Give the stored `min_inline_size` / `max_inline_size` of block `index` the
/// lengths its `min-width` / `max-width` keywords come to in a containing block
/// (or other available space) `available` wide.
pub fn updateInlineLimits(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, available: Unit) void {
    const flags = subtree.items(.intrinsic)[index];
    if (flags.min_width_keyword == .none and flags.max_width_keyword == .none) return;
    const bo = subtree.items(.box_offsets)[index];
    const content = contentSizes(layout, subtree, subtree_id, index);
    const stretch = stretchFit(available, bo.border_size.w -| bo.content_size.w, inlineMargins(subtree, index));
    if (flags.min_width_keyword != .none) subtree.items(.min_inline_size)[index] = keywordSize(flags.min_width_keyword, content, stretch);
    if (flags.max_width_keyword != .none) subtree.items(.max_inline_size)[index] = keywordSize(flags.max_width_keyword, content, stretch);
}

/// The content-box width a keyword `width` gives block `index` in a containing
/// block (or other available space) `available` wide, within its limits (CSS 2.1
/// §10.4), which are brought up to date first. `null` when `width` is no keyword.
pub fn keywordInlineSize(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, available: Unit) ?Unit {
    updateInlineLimits(layout, subtree, subtree_id, index, available);
    const keyword = subtree.items(.intrinsic)[index].width.keyword();
    if (keyword == .none) return null;
    const bo = subtree.items(.box_offsets)[index];
    const stretch = stretchFit(available, bo.border_size.w -| bo.content_size.w, inlineMargins(subtree, index));
    const content: intrinsic.Sizes = if (keyword == .stretch) .{} else contentSizes(layout, subtree, subtree_id, index);
    return solve.clampSize(keywordSize(keyword, content, stretch), subtree.items(.min_inline_size)[index], subtree.items(.max_inline_size)[index]);
}

/// The border-box width of block `index`, whose `width` holds a keyword, in the
/// available space `available`: for the layout modes that size a box themselves (a
/// flex or grid item, a float, an absolutely positioned box).
pub fn borderBoxInlineSize(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, available: Unit) Unit {
    const bo = subtree.items(.box_offsets)[index];
    const content = keywordInlineSize(layout, subtree, subtree_id, index, available) orelse return bo.border_size.w;
    return content +| (bo.border_size.w -| bo.content_size.w);
}

/// CSS 2.1 §10.3.9: the border-box width of atomic inline-level block `index` (an
/// inline-block, an inline flex or grid container) in a containing block `cb_width`
/// wide: a length as it is, a percentage of that width, `auto` the shrink-to-fit
/// width, a keyword its size (§3.2) — within the limits, taken anew too.
pub fn atomicInlineSize(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, cb_width: Unit) Unit {
    resolvePercentLimits(subtree, index, cb_width);
    const bo = subtree.items(.box_offsets)[index];
    const flags = subtree.items(.intrinsic)[index];
    const edges = bo.border_size.w -| bo.content_size.w;
    if (keywordInlineSize(layout, subtree, subtree_id, index, cb_width)) |w| return w +| edges;
    const content_w: Unit = switch (flags.width) {
        .fixed => if (flags.inlineLimitsVary() and flags.specified_inline_size >= 0) flags.specified_inline_size else bo.content_size.w,
        .percentage => blk: {
            const resolved: Unit = switch (subtree.items(.percent_width)[index]) {
                .percentage => |p| solve.percentage(p, cb_width),
                .calc => |c| solve.positiveCalc(layout.inputs.env, c, cb_width).?,
            };
            break :blk @max(0, if (flags.border_box) resolved -| edges else resolved);
        },
        .auto => blk: {
            // An inline-level table's sizes are its columns' (CSS 2.1 §17.5.2;
            // `table.intrinsicSizes`, border box), not its rows' as flow content.
            const content: intrinsic.Sizes = if (@import("./table.zig").intrinsicSizes(layout, subtree, subtree_id, index)) |t|
                .{ .min = @max(0, t.min -| edges), .max = @max(0, t.max -| edges) }
            else if (flags.contain != .normal) intrinsic.containedSizes(layout, subtree, subtree_id, index, index + subtree.items(.skip)[index], flags) else contentSizes(layout, subtree, subtree_id, index);
            break :blk keywordSize(.fit_content, content, stretchFit(cb_width, edges, inlineMargins(subtree, index)));
        },
        .min_content, .max_content, .fit_content, .stretch => unreachable,
    };
    return solve.clampSize(content_w, subtree.items(.min_inline_size)[index], subtree.items(.max_inline_size)[index]) +| edges;
}

/// How `settleInline` sizes a box.
pub const Role = enum {
    /// A block-level box of a block formatting context: CSS 2.1 §10.3.3, with the
    /// keyword's length as the width (the auto margins take what is left).
    block,
    /// Any other box (an inline-block, a float, an absolutely positioned box, a
    /// flex or grid item): the width only. Its formatting context places it, and
    /// sizes it again if the space it has there is not `available`.
    atomic,
};

/// Block `index` is finished and holds `<box-size>` keywords in its inline-axis
/// sizing properties: give it the sizes they come to in a containing block
/// `available` wide, and lay its content out at the new width.
pub fn settleInline(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, available: Unit, role: Role) void {
    switch (role) {
        .block => relayout.relayoutBlock(layout, subtree, subtree_id, index, available),
        .atomic => {
            const bo = subtree.items(.box_offsets)[index];
            const edges = bo.border_size.w -| bo.content_size.w;
            // Without a keyword width the box keeps the width it has (shrunk to
            // fit, or its own), within the limits the keywords gave.
            const content = keywordInlineSize(layout, subtree, subtree_id, index, available) orelse
                solve.clampSize(bo.content_size.w, subtree.items(.min_inline_size)[index], subtree.items(.max_inline_size)[index]);
            relayout.resizeItem(layout, subtree, subtree_id, index, content +| edges);
        },
    }
}

/// §3.2 on the block axis: a content keyword of `min-height` / `max-height` is the
/// content's height. `content_height` is the height the content of block `index`
/// was just laid out to (its automatic size).
pub fn updateBlockLimits(subtree: Subtree.View, index: Subtree.Size, content_height: Unit) void {
    const flags = subtree.items(.intrinsic)[index];
    if (flags.min_height_keyword.intrinsic()) subtree.items(.min_block_size)[index] = content_height;
    if (flags.max_height_keyword.intrinsic()) subtree.items(.max_block_size)[index] = content_height;
}

test "the box-size keywords" {
    const content: intrinsic.Sizes = .{ .min = 40, .max = 200 };
    try std.testing.expectEqual(@as(Unit, 40), keywordSize(.min_content, content, 100));
    try std.testing.expectEqual(@as(Unit, 200), keywordSize(.max_content, content, 100));
    // fit-content: the stretch fit, between the content sizes.
    try std.testing.expectEqual(@as(Unit, 100), keywordSize(.fit_content, content, 100));
    try std.testing.expectEqual(@as(Unit, 40), keywordSize(.fit_content, content, 10));
    try std.testing.expectEqual(@as(Unit, 200), keywordSize(.fit_content, content, 900));
    try std.testing.expectEqual(@as(Unit, 900), keywordSize(.stretch, content, 900));
    // §4.2: the margin box fills the space; the inner size is never negative.
    try std.testing.expectEqual(@as(Unit, 70), stretchFit(100, 20, 10));
    try std.testing.expectEqual(@as(Unit, 0), stretchFit(100, 80, 40));
}
