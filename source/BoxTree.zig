//! The result of layout.
const BoxTree = @This();

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ArrayListUnmanaged = std.ArrayListUnmanaged;
const MultiArrayList = std.MultiArrayList;

const zss = @import("zss.zig");
const math = zss.math;
const values = zss.values;
const NodeId = zss.Environment.NodeId;

subtrees: ArrayListUnmanaged(*Subtree) = .{},
initial_containing_block: BlockRef = undefined, // TODO: make this `?BlockRef`
ifcs: ArrayListUnmanaged(*InlineFormattingContext) = .{},
node_to_generated_box: NodeBoxes = .{},
background_images: BackgroundImages = .{},
/// Per-element computed values from the layout that produced this tree.
/// See `Layout.StyleComputer.ComputedStyles` for lifetime and coverage.
computed_styles: zss.Layout.StyleComputer.ComputedStyles = .empty,
/// The used tracks of every grid container that has a node, as its layout left
/// them: the resolved value of `grid-template-columns` / `-rows` (CSS Grid 2
/// §7.2.6).
grid_tracks: std.AutoHashMapUnmanaged(NodeId, GridTracks) = .empty,
/// What box generation found of the flex containers, grid containers and grid
/// items, by block: the flex, grid, intrinsic-size and relayout algorithms read
/// them. A range a relayout takes over brings its blocks' entries along
/// (`reuse.takeBlocks`), as it does their IFCs and subtrees.
flex_containers: std.AutoHashMapUnmanaged(BoxGen.FlexContainerKey, BoxGen.FlexContainerInfo) = .empty,
grid_containers: std.AutoHashMapUnmanaged(BoxGen.GridContainerKey, BoxGen.GridContainerInfo) = .empty,
grid_items: std.AutoHashMapUnmanaged(BoxGen.GridContainerKey, BoxGen.GridItemPlacement) = .empty,
/// The transformation matrix of every transformed box (CSS Transforms 2 §6), by
/// node: in the coordinates of its border box (the origin at its top-left
/// corner). `Layout.run` makes them once the boxes have their sizes.
transforms: std.AutoHashMapUnmanaged(NodeId, ElementTransform) = .empty,
/// Some block has `position: sticky` (`IntrinsicFlags.sticky`): where its boxes
/// are drawn depends on the scroll positions.
has_sticky: bool = false,
/// The viewport the tree was laid out for.
viewport: math.Size = .{ .w = 0, .h = 0 },
/// Empty block storage with capacity, handed down from the tree before
/// this one: the next incremental layout's root subtree takes it instead
/// of growing new storage (`Layout/reuse.zig`).
spare_blocks: Subtree.List = .{},
/// Some block's border colors were resolved by the collapsing border model.
has_collapsed_borders: bool = false,
allocator: Allocator,
debug: Debug = .{},

const BoxGen = @import("Layout/BoxGen.zig");

pub const ElementTransform = struct {
    /// Column-major 4x4 (`zss.values.transform.Mat4`).
    matrix: [16]f64,
    /// The reference box (Transforms 1 §5) in border-box coordinates: x, y, w, h px.
    ref: [4]f64,
};

/// The used tracks of a grid container, in grid order (the implicit tracks before
/// the explicit grid first). The slices are the box tree's.
pub const GridTracks = struct {
    columns: []math.Unit = &.{},
    rows: []math.Unit = &.{},
    /// The implicit tracks before the explicit grid.
    columns_before: u32 = 0,
    rows_before: u32 = 0,
    /// The tracks of the explicit grid (track lists and named areas).
    explicit_columns: u32 = 0,
    explicit_rows: u32 = 0,
    /// The repetitions of each track list's auto-repeat.
    column_repetitions: u32 = 1,
    row_repetitions: u32 = 1,

    pub fn deinit(tracks: *GridTracks, allocator: Allocator) void {
        allocator.free(tracks.columns);
        allocator.free(tracks.rows);
        tracks.* = .{};
    }
};

pub fn deinit(box_tree: *BoxTree) void {
    box_tree.deinitExcept(&.{}, &.{});
}

/// `deinit`, but the subtrees and inline formatting contexts flagged in
/// `kept_subtrees` / `kept_ifcs` (by id) are left alone: a later layout
/// took them over (`Layout/reuse.zig`).
pub fn deinitExcept(box_tree: *BoxTree, kept_subtrees: []const bool, kept_ifcs: []const bool) void {
    box_tree.computed_styles.deinit(box_tree.allocator);
    box_tree.spare_blocks.deinit(box_tree.allocator);
    box_tree.transforms.deinit(box_tree.allocator);
    {
        var it = box_tree.grid_tracks.valueIterator();
        while (it.next()) |tracks| tracks.deinit(box_tree.allocator);
        box_tree.grid_tracks.deinit(box_tree.allocator);
    }
    for (box_tree.subtrees.items, 0..) |subtree, i| {
        if (i < kept_subtrees.len and kept_subtrees[i]) continue;
        subtree.deinit(box_tree.allocator);
        box_tree.allocator.destroy(subtree);
    }
    box_tree.subtrees.deinit(box_tree.allocator);
    for (box_tree.ifcs.items, 0..) |ctx, i| {
        if (i < kept_ifcs.len and kept_ifcs[i]) continue;
        ctx.deinit(box_tree.allocator);
        box_tree.allocator.destroy(ctx);
    }
    box_tree.ifcs.deinit(box_tree.allocator);
    box_tree.node_to_generated_box.deinit(box_tree.allocator);
    box_tree.background_images.deinit(box_tree.allocator);
    box_tree.flex_containers.deinit(box_tree.allocator);
    box_tree.grid_containers.deinit(box_tree.allocator);
    box_tree.grid_items.deinit(box_tree.allocator);
}

pub fn getIfc(box_tree: *const BoxTree, id: InlineFormattingContext.Id) *InlineFormattingContext {
    return box_tree.ifcs.items[@intFromEnum(id)];
}

pub fn getSubtree(box_tree: *const BoxTree, id: Subtree.Id) *Subtree {
    return box_tree.subtrees.items[@intFromEnum(id)];
}

pub const BoxOffsets = struct {
    /// The offset of the top-left corner of the border box, relative to
    /// the current offset vector.
    border_pos: math.Vector = .{ .x = 0, .y = 0 },
    /// The width and height of the border box.
    border_size: math.Size = .{ .w = 0, .h = 0 },
    /// The offset of the top-left corner of the content box, relative to
    /// the top-left corner of this block's border box.
    content_pos: math.Vector = .{ .x = 0, .y = 0 },
    /// The width and height of the content box.
    content_size: math.Size = .{ .w = 0, .h = 0 },
};

pub const Borders = struct {
    left: math.Unit = 0,
    right: math.Unit = 0,
    top: math.Unit = 0,
    bottom: math.Unit = 0,
};

pub const BorderColors = struct {
    left: math.Color = .transparent,
    right: math.Color = .transparent,
    top: math.Color = .transparent,
    bottom: math.Color = .transparent,
};
/// One radius of a corner (CSS Backgrounds 3 §5.1): `units` plus `percentage` (the number
/// as written) of the border box's width or height. Negative sums count as zero.
pub const Radius = struct {
    units: math.Unit = 0,
    percentage: f32 = 0,

    pub fn isZero(r: Radius) bool {
        return r.units <= 0 and r.percentage <= 0;
    }

    /// The radius in px for a border box side of `size_px` (Blink: float arithmetic).
    pub fn px(r: Radius, size_px: f64) f64 {
        const v = @as(f64, @floatFromInt(r.units)) / math.units_per_pixel + size_px * r.percentage / 100.0;
        return @max(0, v);
    }
};

/// A corner's horizontal and vertical radii.
pub const CornerRadius = struct {
    x: Radius = .{},
    y: Radius = .{},
};

pub const BorderRadii = struct {
    top_left: CornerRadius = .{},
    top_right: CornerRadius = .{},
    bottom_right: CornerRadius = .{},
    bottom_left: CornerRadius = .{},

    /// Whether every corner is square whatever the box's size.
    pub fn isZero(r: BorderRadii) bool {
        inline for (.{ r.top_left, r.top_right, r.bottom_right, r.bottom_left }) |k| {
            if (!k.x.isZero() and !k.y.isZero()) return false;
        }
        return true;
    }

    /// The used radii in px of a border box `w` × `h` px (top-left, top-right,
    /// bottom-right, bottom-left; horizontal, vertical): percentages resolved (§5.1), a
    /// corner with a zero radius square (§5.1), then all scaled by one factor where the
    /// radii on a side add up to more than its length (§5.5).
    pub fn used(r: BorderRadii, w: f64, h: f64) [4][2]f64 {
        var k: [4][2]f64 = undefined;
        inline for (.{ r.top_left, r.top_right, r.bottom_right, r.bottom_left }, 0..) |corner, i| {
            const x = corner.x.px(w);
            const y = corner.y.px(h);
            k[i] = if (x > 0 and y > 0) .{ x, y } else .{ 0, 0 };
        }
        // §5.5: f = min(L / S) over the sides, S the sum of the two radii along side L.
        var f: f64 = 1;
        const sums = [4][2]f64{ .{ w, k[0][0] + k[1][0] }, .{ w, k[3][0] + k[2][0] }, .{ h, k[0][1] + k[3][1] }, .{ h, k[1][1] + k[2][1] } };
        for (sums) |side| {
            if (side[1] > 0) f = @min(f, @max(0, side[0]) / side[1]);
        }
        if (f < 1) for (&k) |*corner| {
            corner[0] *= f;
            corner[1] *= f;
        };
        return k;
    }
};

pub const Margins = struct {
    left: math.Unit = 0,
    right: math.Unit = 0,
    top: math.Unit = 0,
    bottom: math.Unit = 0,
};

pub const Insets = math.Vector;

pub const BoxStyle = struct {
    pub const InnerBlock = enum {
        /// display: block (normal flow)
        flow,
        /// display: flex
        flex,
        /// display: grid
        grid,
    };
    pub const InnerInline = union(enum) {
        /// display: inline
        @"inline",
        /// Text nodes
        text,
        /// display: inline-block, inline-grid, etc.
        block: InnerBlock,
    };
    /// `sticky` (CSS Position 3 §3.4) is laid out as `relative` without
    /// offsets; the host shifts it by the scroll position (it reads the insets
    /// from the computed values).
    pub const Position = enum { static, relative, absolute, fixed, sticky };

    /// Each field represents an "outer" display type, while each value represents an "inner" display type.
    outer: union(enum) {
        block: InnerBlock,
        @"inline": InnerInline,
        /// position: absolute
        absolute: InnerBlock,
        /// display: none
        none,
    },
    position: Position,

    pub const text = BoxStyle{
        .outer = .{ .@"inline" = .text },
        .position = .static,
    };
};

pub const BackgroundClip = enum { border, padding, content };

pub const InlineBoxBackground = struct {
    color: math.Color = .transparent,
    clip: BackgroundClip = .border,
};

pub const BlockBoxBackground = struct {
    color: math.Color = .transparent,
    color_clip: BackgroundClip = .border,
    images: BackgroundImages.Handle = .invalid,
};

pub const BackgroundImage = struct {
    pub const Origin = enum { padding, border, content };
    pub const Position = math.Vector;
    pub const Size = math.Size;
    pub const Repeat = struct {
        pub const Style = enum { none, repeat, space, round };
        x: Style = .none,
        y: Style = .none,
    };

    /// A gradient as the layer's image, with what its used value depends on: the
    /// element's `color` (a `currentcolor` stop) and font sizes (`em` / `rem` positions).
    /// The definition belongs to the environment.
    pub const Gradient = struct {
        def: *const zss.values.types.Gradient,
        current_color: math.Color,
        font_size_px: f32,
        root_font_size_px: f32,
    };

    /// The layer's image: a decoded image (`handle`) or a gradient; neither when the
    /// image is not available (nothing is painted for the layer).
    handle: ?zss.Images.Handle = null,
    gradient: ?Gradient = null,
    position: Position = .{ .x = 0, .y = 0 },
    size: Size = .{ .w = 0, .h = 0 },
    repeat: Repeat = .{},
    origin: Origin = .padding,
    clip: BackgroundClip = .border,
};

pub const BlockType = union(enum) {
    /// An ordinary block box.
    /// Additional active fields: node, insets, border_colors, background
    block,
    /// A block box associated with an inline formatting context.
    /// A block of this type is created for every IFC, and it completely
    /// surrounds every line box contained within the IFC.
    ifc_container: InlineFormattingContext.Id,
    /// A reference to a child subtree. The child subtree should be treated
    /// as if its root block is the only child of this proxy block.
    /// This is always a leaf node.
    subtree_proxy: Subtree.Id,
};

pub const BlockRef = struct {
    subtree: Subtree.Id,
    index: Subtree.Size,
};

/// The block box tree is divided into subtrees.
/// Subtrees themselves have parent-child relationships with each other, and
/// they are linked together with special blocks called "subtree proxy" blocks.
/// When all subtrees are put together, it forms the entire block box tree.
/// (Thus, it might be more accurate to think of the block box tree as a forest.)
///
/// A subtree proxy block transparently connects a child subtree to its parent.
/// The child subtree should be treated as if it was attached to its parent via the
/// proxy block (as if there was an edge connecting the proxy block to the child
/// subtree's root block), conceptually turning the pair into a single large tree.
/// Note the wording: the proxy block is not *replaced* by the child subtree, but is
/// *attached* to it.
///
/// Invariants:
/// * The subtree that contains the initial containing block is called the root subtree.
///   Since the initial containing block always exists, so does the root subtree.
/// * A subtree can only have at most one parent. The root subtree has no parent.
/// * A subtree always has at least one block, called its root block, with index 0.
///   The root block cannot have siblings.
pub const Subtree = struct {
    /// A unique identifier for this subtree.
    id: Subtree.Id,
    /// A reference to a block in this subtree's parent subtree, if it has one.
    /// Said block will always have a type of `subtree_proxy`.
    parent: ?BlockRef,
    blocks: List = .{},

    pub const Size = u16;
    pub const Id = enum(u16) { _ };

    /// Contains information about a block box, such as its size and position,
    /// as well as "cosmetic" information such as background/border images and colors.
    ///
    /// Not every field of this struct has a well-defined value at runtime.
    /// Only fields which are "active" have well-defined values.
    /// All other fields are considered "inactive", such that their values are
    /// undefined, and should not be used.
    /// The set of active and inactive fields is determined by that block's type.
    ///
    /// The following fields are always active for all blocks, regardless of their type:
    ///     skip, type, offset, box_offsets, borders, margins
    ///
    /// Note that all blocks, even "weird" ones like subtree proxies, have size and
    /// position information that must be taken into account during calculations.
    /// What the block's specified sizes were — what a relayout at a new
    /// containing-block width (`Layout/relayout.zig`) and intrinsic sizing
    /// (`Layout/intrinsic.zig`) need, since used sizes lose it.
    /// A block's specified width when it depends on the containing block width.
pub const PercentWidth = union(enum) {
    percentage: values.types.Percentage,
    calc: values.types.Calc,

    /// The plain percentage (0..1), or 0 for a math function.
    pub fn fraction(w: PercentWidth) f32 {
        return switch (w) {
            .percentage => |p| p.fraction(),
            .calc => 0,
        };
    }
};

/// A box's preferred aspect ratio where its block size depends on it (CSS Sizing 4
/// §4.2: the block axis is the ratio-dependent axis). `value` 0: none.
pub const Ratio = struct {
    /// Empty: none.
    layout: math.LayoutRatio = .{},
    /// The ratio is of the border box (`<ratio>` without `auto`, `box-sizing:
    /// border-box`), else of the content box.
    border_box: bool = false,
    /// `min-height: auto` on a box that is no scroll container: the content's
    /// height is the automatic minimum (§4.3).
    content_min: bool = false,

    /// The content height for the content width `w`; `edges_w` / `edges_h`:
    /// the box's borders and padding in each axis.
    /// (Blink's `BlockSizeFromAspectRatio`: `MulDiv` on the box the ratio is of.)
    pub fn blockSize(ratio: Ratio, w: math.Unit, edges_w: math.Unit, edges_h: math.Unit) math.Unit {
        const h = ratio.layout.heightFor(if (ratio.border_box) w +| edges_w else w);
        return if (ratio.border_box) @max(0, h -| edges_h) else h;
    }

    /// The content width for the content height `h` (`InlineSizeFromAspectRatio`).
    pub fn inlineSize(ratio: Ratio, h: math.Unit, edges_w: math.Unit, edges_h: math.Unit) math.Unit {
        const w = ratio.layout.widthFor(if (ratio.border_box) h +| edges_h else h);
        return if (ratio.border_box) @max(0, w -| edges_w) else w;
    }

    pub fn none(ratio: Ratio) bool {
        return ratio.layout.isEmpty();
    }

    /// The used content height of a box whose block size is ratio-dependent:
    /// the width through the ratio, within min/max, and no less than the
    /// content (`auto_height`) when that is the automatic minimum.
    pub fn usedBlockSize(ratio: Ratio, w: math.Unit, edges_w: math.Unit, edges_h: math.Unit, auto_height: math.Unit, min_h: math.Unit, max_h: math.Unit) math.Unit {
        const upper = @max(min_h, max_h);
        var h = std.math.clamp(ratio.blockSize(w, edges_w, edges_h), min_h, upper);
        if (ratio.content_min) h = @max(h, @min(auto_height, upper));
        return h;
    }
};

pub const IntrinsicFlags = struct {
        /// The box is the containing block of its fixed-position descendants (and so of
        /// absolutely positioned ones): a transform (CSS Transforms 1 §2), layout or
        /// paint containment (CSS Contain 2 §3.2, §3.4), a filter (Filter Effects 1 §5),
        /// or `will-change` naming one of them (CSS Will Change 1 §2).
        pub fn fixedCb(flags: @This()) bool {
            return flags.transformed or flags.layout_contained or flags.paint_contained or flags.filtered or flags.will_change_cb == .all;
        }

        /// What `width` is. With a `<box-size>` keyword (CSS Sizing 3 §3.2) the box
        /// has the width the keyword gave it against the available space it was
        /// last sized in (`Layout/sizing.zig`): a box that is sized again takes it
        /// anew, any other reader finds a width that is not `auto`.
        width: Width = .auto,
        /// The keyword of `min-width` / `max-width`, when there is one: the stored
        /// `min_inline_size` / `max_inline_size` are what it came to the last time
        /// the box was sized (`sizing.updateInlineLimits`).
        min_width_keyword: values.types.SizeKeyword = .none,
        max_width_keyword: values.types.SizeKeyword = .none,
        /// `min-width` / `max-width` when they are percentages: resolved against
        /// the containing block the box is sized in, each time
        /// (`sizing.updateInlineLimits`), and nothing as limits of the box's
        /// intrinsic contributions (CSS Sizing 3 §5.2.1).
        min_width_percentage: ?values.types.Percentage = null,
        max_width_percentage: ?values.types.Percentage = null,
        /// The keyword of `height`. A content keyword sizes the block axis as
        /// `auto` does (§3.2: "equivalent to its automatic size") — `height_auto`
        /// is set — but the height is not `auto`: nothing stretches it
        /// (`stretchesBlock`). `stretch` is a definite height where the containing
        /// block's is (§4.2) and `auto` elsewhere.
        height_keyword: values.types.SizeKeyword = .none,
        /// The keyword of `min-height` / `max-height`: the stored `min_block_size`
        /// / `max_block_size` are the content's height, set wherever the content is
        /// laid out (`sizing.updateBlockLimits`).
        min_height_keyword: values.types.SizeKeyword = .none,
        max_height_keyword: values.types.SizeKeyword = .none,
        margin_start_auto: bool = false,
        margin_end_auto: bool = false,
        /// The containing block's `direction` is `rtl`: CSS 2.1 §10.3.3 solves the left
        /// margin of an over-constrained block (`solve.inlineMargins`), not the right one.
        cb_rtl: bool = false,
        /// The block-start / block-end margins that counted as zero in the stretch fit
        /// of the box's block size when it was generated (CSS Sizing 3 §4.2,
        /// `flow.inFlowStretchMargins`: its parent had no border or padding at that
        /// edge). Read only with a `stretch` block size keyword: `reuse.tryReuse`
        /// compares them with the ones the parent gives now.
        stretch_margins: [2]bool = .{ false, false },
        /// A range of boxes taken over from the layout before (`Layout/reuse.zig`)
        /// is in this box with the width it was laid out in then, not the one this
        /// box was generated in: `relayout.resizeItem` and `relayout.relayoutBlock`
        /// lay its content out again even when its own width did not change (set
        /// from the range's flex item or out-of-flow ancestor down to its parent).
        content_width_stale: bool = false,
        /// The box's scroll origin (CSS Overflow 3 §2.2) is on its right / bottom
        /// edge, not its left / top: the right in `direction: rtl` (Writing Modes 4
        /// §2.1); in a flex container the main-start / cross-start corner (Flexbox 1
        /// §5.1 `-reverse`, §5.2 `wrap-reverse`).
        scroll_origin_right: bool = false,
        /// The box's `direction` is not its containing block's: its own inline start
        /// is the container's end (`AlignSelf.resolveIn`, CSS-ALIGN-3 §4.1 `self-*`).
        direction_differs: bool = false,
        scroll_origin_bottom: bool = false,
        height_auto: bool = true,
        border_box: bool = false,
        /// A replaced element whose `auto` height is its used width through its
        /// natural ratio (CSS 2.1 §10.6.2): a new width gives a new height.
        replaced_auto_height: bool = false,
        /// The computed `width` / `height` is `auto` and box generation filled it in
        /// with the element's own size (a replaced element, CSS 2.1 §10.3.2 / §10.6.2;
        /// a form control): `width` / `height_auto` say a fixed size, but as a flex
        /// item the box is stretched (CSS Flexbox §9.4 step 11, Chromium measured).
        own_width_auto: bool = false,
        own_height_auto: bool = false,
        /// That width is the containing block's less margins, borders and padding: a
        /// replaced element with a ratio and no natural size (CSS 2.1 §10.3.2's
        /// suggestion, Chromium's). A new containing block width gives a new one.
        width_fills_cb: bool = false,
        /// The box of a replaced element: never self-collapsing (CSS 2.1 §8.3.1 is
        /// about block containers; Chromium measured).
        replaced: bool = false,
        /// `margin-top` / `margin-bottom: auto` (a flex item's absorb free space,
        /// CSS Flexbox §8.1; zero elsewhere).
        /// A padding or margin, in either axis, is a percentage or a math function: of
        /// the containing block's width, resolved anew when the box is laid out in
        /// another one (`Layout/relayout.zig` `resolvePercentEdges`), and zero in its
        /// intrinsic contributions (CSS Sizing 3 §5.2.1c).
        percent_edges: bool = false,
        /// A line-clamp container's `-webkit-line-clamp` (CSS Overflow 4 §5.1.1,
        /// `Layout/line_clamp.zig`); 0: not one.
        line_clamp: u32 = 0,
        margin_top_auto: bool = false,
        margin_bottom_auto: bool = false,
        /// Set when the block size is ratio-dependent (CSS Sizing 4 §4.2).
        ratio: Ratio = .{},
        /// `justify-self` (CSS Box Alignment 3 §6.1): read by grid layout.
        justify_self: values.types.AlignSelf = .auto,
        /// `min-width` / `min-height` are `auto`: a flex item's automatic
        /// minimum size (CSS Flexbox §4.5) applies.
        min_width_auto: bool = false,
        min_height_auto: bool = false,
        /// The specified content-box width / height when definite (-1 when
        /// not): the "specified size suggestion" of §4.5. A flex layout
        /// resizes the box, so its current size is not it.
        specified_inline_size: math.Unit = -1,
        specified_block_size: math.Unit = -1,
        /// A `select` rendered as a list box (HTML §15.5.16): its display size, the
        /// rows its `auto` height shows (`flow.listBoxHeight`); 0 for other boxes.
        list_box_rows: u16 = 0,
        /// The list box's row without options: the font's height (rounded ascent +
        /// descent) and an option's 1px bottom padding (Blink, measured).
        list_box_empty_row: math.Unit = 0,
        /// The specified `height` when it is a percentage. Its content height is the
        /// content's while the containing block's height is indefinite (CSS 2.1 §10.5)
        /// — `height_auto` stays false: `align-self: stretch` needs a specified `auto`
        /// — and `relayout.resolvePercentHeights` sets the resolved one when the parent's
        /// content height becomes definite.
        height_percentage: ?values.types.Percentage = null,
        /// `min-height` or `max-height` is a percentage, or a math function with one
        /// (CSS 2.1 §10.7): of the containing block's height when that is definite at
        /// box generation, else 0 / `none` until a height that became definite gives
        /// them one (`relayout.resolveHeightLimits`: a stretched or flexed flex item,
        /// Flexbox §9.8; a grid area; an absolutely positioned box's containing block).
        relative_height_limits: bool = false,
        /// The element has a transform (CSS Transforms 1 §2, 2 §5: `transform`,
        /// `translate`, `rotate` or `scale` other than `none`): it establishes a
        /// containing block for all descendants, fixed-position ones included.
        transformed: bool = false,
        /// `position: sticky` (CSS Position 3 §3.4): shifted by the host at its
        /// scroll positions, a positioned box otherwise.
        sticky: bool = false,
        /// A column flex layout changed this auto-height item's height: its
        /// content is laid out again for the natural height before the next.
        flexed_block: bool = false,
        /// A flex layout resolved this item's percentage height against its
        /// container's definite height: when the container's height is indefinite
        /// the next time, the height is the content's again (CSS 2.1 §10.5).
        percent_height_resolved: bool = false,
        /// The percentage `height` (or a math function with one) of this box computes
        /// to `auto`: its containing block's height was indefinite when it was last
        /// resolved (CSS 2.1 §10.5). Its height is its content's at every relayout,
        /// as `height_auto`'s, until a definite base resolves it
        /// (`relayout.resolvePercentHeights`, a flex or grid container). Without it a
        /// relayout at a new width kept the content height of the first width
        /// (tailwindcss.com, s127: a `height: 100%` row in a grid item, +59px).
        percent_height_auto: bool = false,
        /// `height` is a math function with a percentage in it: it resolves against
        /// the containing block's height as a percentage does (CSS 2.1 §10.5, CSS
        /// Values 4 §10.9), `relayout.percentHeightAgainst`.
        height_calc_percentage: bool = false,
        /// The box is the ::marker of a list item outside its principal box (CSS
        /// Lists 3 §3.5 `outside`): out of flow, placed by its list item
        /// (`Layout/markers.zig`), not by `positioned.zig`.
        marker: bool = false,
        /// The box is the rendered legend of its parent fieldset (HTML §15.3.12): out
        /// of the fieldset's flow, placed by it (`Layout/fieldset.zig`), not by
        /// `positioned.zig`; its contributions are the fieldset's content's.
        legend: bool = false,
        /// The box is a fieldset with a rendered legend (`Layout/fieldset.zig`): its
        /// content box starts below the block-start space the legend takes.
        fieldset_legend: bool = false,
        /// A multicol container (CSS Multi-column 1 §2, `Layout/multicol.zig`): its
        /// children are laid out at the column width and cut into columns.
        multicol: bool = false,
        /// A forced column break before / after the box (CSS Fragmentation 3 §3.1:
        /// `break-before` / `break-after: column`), read by its multicol container.
        break_before_column: bool = false,
        break_after_column: bool = false,
        /// Size containment (CSS Contain 2 §3.1, CSS Contain 3 `inline-size`; from
        /// `contain`, `container-type` or `content-visibility`:
        /// `types.Containment.of`): the box's intrinsic size on the contained axes is
        /// that of a box without content, or its explicit intrinsic size
        /// (`explicit_width` / `explicit_height`) — `inline_size`: its min- /
        /// max-content inline sizes; `size`: its `auto` block size too.
        contain: values.types.ContainerType = .normal,
        /// Layout containment (CSS Contain 2 §3.2): no baseline, the containing block
        /// of absolutely positioned and fixed-position descendants, a stacking
        /// context, its contents' overflow is ink overflow.
        layout_contained: bool = false,
        /// Paint containment (CSS Contain 2 §3.4): its contents are clipped to its
        /// overflow clip edge (the host), the containing block of absolutely
        /// positioned and fixed-position descendants, a stacking context.
        paint_contained: bool = false,
        /// A `filter` other than `none` on an element other than the root (CSS Filter
        /// Effects 1 §5): the containing block of absolutely positioned and
        /// fixed-position descendants, and a stacking context — nothing else of
        /// containment (it keeps its baseline).
        filtered: bool = false,
        /// `will-change` names a property whose value would make the box a containing
        /// block (CSS Will Change 1 §2): `all` of absolutely positioned and fixed
        /// descendants (the transform family, contain, filter), `absolute` of absolutely
        /// positioned ones only (position). It sets no matrix and no containment.
        will_change_cb: enum(u2) { none, absolute, all } = .none,
        /// The explicit intrinsic inner size of a size-contained box (CSS Sizing 4
        /// §5.2 `contain-intrinsic-*`), in layout units; -1: none. Width applies with
        /// size containment on the inline axis, height with it on both.
        explicit_width: math.Unit = -1,
        explicit_height: math.Unit = -1,
        /// A grid container with size containment: its contained sizes are those of
        /// its empty grid (its explicit tracks), which its layout gives.
        sized_as_empty_grid: bool = false,
        /// The element skips its contents (CSS Contain 2 §4, `content-visibility:
        /// hidden`): size containment (`contain` = `size`) and layout, style and
        /// paint containment — an independent formatting context, the containing
        /// block of its absolutely positioned and fixed-position descendants, a
        /// stacking context, its contents' overflow is ink overflow. The contents
        /// are laid out (script may ask where they are, as in Chromium) but not
        /// painted and not hit (the host).
        skips_contents: bool = false,
        /// `align-content` of a block container (CSS Box Alignment 3 §5.1.1): its
        /// contents as a unit in its content box (`flow.alignBlockContent`). `normal`
        /// for any other box (flex, grid and table cells align their own way).
        align_content: values.types.JustifyContent = .normal,
        align_content_overflow: values.types.OverflowPosition = .none,
        /// The block-axis extent of the contents as they were laid out (from the
        /// content box top, the last margin included: the box is an independent
        /// formatting context when it aligns), and how far `alignBlockContent` has
        /// moved its children since their offsets were last set.
        content_extent: math.Unit = 0,
        content_shift: math.Unit = 0,

        pub const Width = enum(u3) {
            auto,
            fixed,
            percentage,
            min_content,
            max_content,
            fit_content,
            stretch,

            pub fn keyword(self: Width) values.types.SizeKeyword {
                return switch (self) {
                    .auto, .fixed, .percentage => .none,
                    .min_content => .min_content,
                    .max_content => .max_content,
                    .fit_content => .fit_content,
                    .stretch => .stretch,
                };
            }

            /// A length known without the content or the available space.
            pub fn definite(self: Width) bool {
                return self == .fixed;
            }
        };

        /// The specified `height` is `auto`: a flex or grid container may stretch
        /// the box (CSS Flexbox §9.4 step 11, Box Alignment 3 §6.1), and an
        /// absolutely positioned box takes the height its insets leave (CSS 2.1
        /// §10.6.4). A content keyword is sized like `auto` and never stretched.
        pub fn stretchesBlock(self: IntrinsicFlags) bool {
            return self.height_auto and !self.height_keyword.intrinsic();
        }

        /// `align-self: stretch` applies to the block axis of a flex item: an `auto`
        /// height, also one box generation gave the element's own size
        /// (`own_height_auto`). (Not for an absolutely positioned replaced box: CSS
        /// 2.1 §10.6.5 sizes it by §10.6.2, `stretchesBlock`.)
        pub fn stretchesBlockAsItem(self: IntrinsicFlags) bool {
            return (self.height_auto or self.own_height_auto) and !self.height_keyword.intrinsic();
        }

        /// An out-of-flow box placed by its parent (a list marker, a fieldset's rendered
        /// legend), not absolutely positioned.
        pub fn placedByParent(self: IntrinsicFlags) bool {
            return self.marker or self.legend;
        }

        /// Any sizing property of the inline axis holds a `<box-size>` keyword.
        pub fn hasInlineKeyword(self: IntrinsicFlags) bool {
            return self.width.keyword() != .none or self.min_width_keyword != .none or self.max_width_keyword != .none;
        }

        /// `min-width` or `max-width` depends on the containing block or on the
        /// content: the stored limits are brought up to date where the box is
        /// sized, and a specified width is limited by them anew.
        pub fn inlineLimitsVary(self: IntrinsicFlags) bool {
            return self.min_width_keyword != .none or self.max_width_keyword != .none or
                self.min_width_percentage != null or self.max_width_percentage != null;
        }
    };

    pub const Block = struct {
        /// The amount to add to this block's index in order to get the index of
        /// it's next sibling block.
        skip: Size,
        type: BlockType,
        /// The offset of the top-left corner of the border box, relative to
        /// the top-left corner of the parent block's content box (or the top-left
        /// corner of the screen, if this is the initial containing block).
        offset: math.Vector,
        box_offsets: BoxOffsets,
        borders: Borders,
        margins: Margins,
        /// If non-null, the node in the document tree that generated this block.
        node: ?NodeId,
        /// The offset given to this block by relative positioning.
        // TODO: rename to `relative_insets`, so it's not confused with absolute insets.
        insets: Insets,
        border_colors: BorderColors,
        border_radii: BorderRadii,
        background: BlockBoxBackground,
        overflow: values.types.OverflowAxes,
        opacity: values.types.Opacity,
        /// True for position:absolute/fixed elements that should not participate in normal flow.
        out_of_flow: bool,
        /// True if this block establishes a containing block for absolutely positioned
        /// descendants. Per CSS 2.1 §10.1, this is any block with `position: relative | absolute | fixed`
        /// (and in CSS3 also transform, will-change, etc., but we don't implement those yet).
        /// Used by the renderer to resolve `position:absolute` insets against the correct
        /// ancestor — `insets == 0` alone can't distinguish position:relative-with-no-offsets
        /// from position:static, and the latter must fall through to its positioned ancestor.
        creates_absolute_cb: bool = false,
        /// `position: fixed` (CSS Position 3 §2.1): the containing block is
        /// the viewport, so the box and its subtree stay in place when the
        /// viewport scrolls (the renderer cancels the scroll offset for it).
        fixed_position: bool = false,
        /// Float side for this block (none = not floated)
        float_side: values.types.Float,
        /// Clear value for this block
        clear_side: values.types.Clear,
        /// CSS visibility (visible/hidden/collapse)
        visibility: values.types.Visibility,
        /// flex-grow factor for this block when inside a flex container
        flex_grow: f32,
        /// flex-shrink factor for this block when inside a flex container
        flex_shrink: f32,
        /// align-self override for this item. `.auto` defers to the flex
        /// container's align-items (the common case); any other value wins.
        /// Only read during flex layout — ignored by block/inline.
        align_self: values.types.AlignSelf = .auto,
        /// Inner display type for `.block` type entries: flow (normal block layout),
        /// flex (display:flex container), or grid (display:grid container).
        /// Defaults to .flow. Written by BoxGen when the block is committed and
        /// read by layout passes (e.g. flex relayout in flow.zig) to decide
        /// whether it's safe to recurse into a block's children as if they were
        /// flow-laid-out.
        inner_block: BoxStyle.InnerBlock = .flow,
        /// True when this block establishes a new block formatting context
        /// (CSS 2.1 §9.4.1 / Flexbox §3): floats from outside the BFC do
        /// not intrude on its descendants. Set on floats themselves, on
        /// flex/grid items, on overflow != visible, and on any block
        /// marked `is_bfc` during BoxGen. Read by `flow.resplitWalk` to
        /// stop recursive descent of outer-float exclusion.
        is_bfc: bool = false,
        /// What the block's specified `width` and inline margins were, for
        /// intrinsic size contributions (`Layout/intrinsic.zig`, CSS Sizing
        /// 3 §5): used sizes alone cannot tell an auto width that filled its
        /// containing block from a fixed one.
        intrinsic: IntrinsicFlags = .{},
        /// The specified width of a `width: <percentage>` block (0..1), or a
        /// math function with a percentage: what relayout resolves against a
        /// new containing block width.
        percent_width: PercentWidth = .{ .percentage = .{ .number = 0 } },
        /// The specified inline-start/end margins in layout units (0 for
        /// `auto`; `margin_percent` for percentages). The used end margin of
        /// an over-constrained block (CSS 2.1 §10.3.3) is not its specified
        /// value, and intrinsic contributions and relayout need the latter.
        specified_margins: [2]math.Unit = .{ 0, 0 },
        /// The specified block-start/end margins (box generation folds
        /// collapsed child margins into the used top margin; the BFC pass
        /// `Layout/bfc.zig` collapses margins from these).
        block_margins: [2]math.Unit = .{ 0, 0 },
        /// Used min/max-height of the content box.
        min_block_size: math.Unit = 0,
        max_block_size: math.Unit = std.math.maxInt(math.Unit),
        /// The used min-width and max-width (content box): relayout
        /// clamps a width it resolves again (CSS 2.1 §10.4).
        min_inline_size: math.Unit = 0,
        max_inline_size: math.Unit = std.math.maxInt(math.Unit),
        /// This block is a BFC root with floats in its formatting context:
        /// its content is laid out by `Layout/bfc.zig`.
        bfc_floats: bool = false,
        /// The containing block (width, height; -1 = auto height) a block
        /// in normal flow was generated against, or -1s for other blocks.
        /// A later layout may take over the block's boxes when it is
        /// unchanged and generated against the same containing block
        /// (`Layout/reuse.zig`).
        containing_block: [2]math.Unit = .{ -1, -1 },
        /// The border colors were resolved by a table's collapsing border
        /// model (CSS 2.1 §17.6.2), not taken from this block's own style.
        collapsed_borders: bool = false,
        /// A table: the height of its captions above and below its grid (CSS Tables 3
        /// §2.1, the table wrapper box). They are part of the box's vertical edges, as
        /// its border box is the wrapper's; its background, border and box-shadow are
        /// the grid box's, that much smaller (`Layout/table.zig`).
        caption_extents: [2]math.Unit = .{ 0, 0 },
    };
    pub const List = MultiArrayList(Block);
    pub const View = List.Slice;

    fn deinit(subtree: *Subtree, allocator: Allocator) void {
        subtree.blocks.deinit(allocator);
    }

    pub const Iterator = struct {
        current: Size,
        end: Size,

        pub fn next(it: *Iterator, v: View) ?Size {
            if (it.current == it.end) return null;
            defer it.current += v.items(.skip)[it.current];
            return it.current;
        }
    };

    fn root(v: View) Iterator {
        return .{ .current = 0, .end = v.items(.skip)[0] };
    }

    fn children(v: View, index: Size) Iterator {
        return .{ .current = index + 1, .end = index + v.items(.skip)[index] };
    }

    pub fn view(subtree: *const Subtree) View {
        return subtree.blocks.slice();
    }

    pub fn size(subtree: *const Subtree) Size {
        return @intCast(subtree.blocks.len);
    }
};

/// An inline formatting context is a sequence of line boxes.
/// Within each line box is a sequence of glyphs and other objects.
/// Every glyph is represented by a glyph index.
///
/// To represent objects other than glyphs, the glyph index 0 is reserved.
/// When a glyph index of 0 is found in a sequence of glyphs, it will always be succeeded by an encoded glyph,
/// which must be reinterpreted (use `@bitCast`) as a `Special`.
/// The `metrics` data for an encoded glyph is found together with the 0 glyph index.
pub const InlineFormattingContext = struct {
    id: Id,
    parent_block: BlockRef,

    glyphs: MultiArrayList(struct {
        index: GlyphIndex,
        metrics: Metrics,
        /// UTF-8 byte offset, in the glyph's text node's (case-transformed)
        /// data, of the character cluster the glyph renders (its HarfBuzz
        /// cluster); `TextNode` says which node. Boxes without a source
        /// (inline boxes, inline-blocks) and the escape slot of a special
        /// glyph carry the default. Non-decreasing within a text node
        /// (left-to-right text); Range client rects map offsets to glyphs
        /// through it.
        src: u32 = 0,
    }) = .{},

    /// One entry per text node laid out in this IFC, in layout order: the
    /// glyphs from `glyph_start` up to the next entry's belong to `node`.
    /// A node whose text collapsed away entirely has an entry with no glyphs.
    text_nodes: ArrayListUnmanaged(TextNode) = .{},

    /// Soft wrap opportunities in the text (CSS Text 3 §5, UAX #14): sorted
    /// glyph indices a line may end after (`Layout/line_breaks.zig`).
    break_opportunities: ArrayListUnmanaged(u32) = .{},
    /// Box generation only: the IFC's collapsed text and its typographic
    /// character units, the input of `line_breaks.finish` (emptied by it).
    break_text: ArrayListUnmanaged(u8) = .{},
    break_units: ArrayListUnmanaged(BreakUnit) = .{},
    /// Box generation only: the ends of inline boxes whose text wraps (`end`: the
    /// break text's length there; `glyph`: the box end's).
    break_box_ends: ArrayListUnmanaged(BreakUnit) = .{},
    /// Soft wrap opportunities after the glyph, beside atomic inlines
    /// (sorted glyph indices).
    atomic_breaks: ArrayListUnmanaged(u32) = .{},
    /// Collapsible and pre-wrap preserved space glyphs (sorted).
    spaces: ArrayListUnmanaged(Space) = .{},
    /// Box generation: the content so far ends in a collapsible space, so
    /// another one collapses into it (CSS Text 3 §4.1.1).
    ends_in_collapsible_space: bool = false,
    /// Box generation: the end of the text shaped last, which the text after it is
    /// shaped with (CSS Text 3 §7.3: shaping is not broken across inline box
    /// boundaries that change nothing about the glyphs); null once something between
    /// them breaks shaping — any special glyph but the start or end of an inline box
    /// with no margin, border or padding on that side and `vertical-align: baseline`
    /// (`inline.zig` `ifcAddBoxStart` / `ifcAddBoxEnd`).
    shape_tail: ?ShapeTail = null,
    /// Box generation: the script of the last script run shaped (`inline.zig`
    /// `scriptRuns`): Common characters at the start of the next text belong to it,
    /// as when the paragraph's text is itemized whole (Blink `ScriptRunIterator`).
    script_context: hb.hb_script_t = hb.HB_SCRIPT_COMMON,
    /// HarfBuzz glyph offsets (GPOS mark and cursive attachment: `x_offset`,
    /// `y_offset`, `Fonts.hb_units_per_px`, y up) of the text glyphs that have one,
    /// sorted by glyph: the glyph is drawn that far from its pen position. Most
    /// glyphs have none, so only these are kept.
    glyph_offsets: ArrayListUnmanaged(GlyphOffset) = .{},
    /// The bidi state of a context whose text needs the bidi algorithm (UAX #9, CSS
    /// Writing Modes 4 §2.4; `Layout/bidi.zig`): its container is rtl or its text holds
    /// a right-to-left or Arabic-number character. Null for every other context: all of
    /// its text is at level 0, in logical order.
    bidi: ?*Bidi = null,

    line_boxes: ArrayListUnmanaged(LineBox) = .{},

    /// CSS 2.1 §9.2.2.1: true if this IFC has any visible inline content
    /// (non-whitespace text, an inline box, or an inline-block). When false,
    /// the IFC is purely whitespace between block-level siblings and must
    /// not contribute height to its parent. Set by inline.endMode and
    /// consulted by flow.relayoutIfcAtWidth so flex re-layout doesn't
    /// resurrect zeroed whitespace IFCs.
    has_visible_content: bool = false,
    /// The last line box before a line-clamp container's clamp point, when this IFC
    /// has it and content follows it (CSS Overflow 4 §5.1.1, `Layout/line_clamp.zig`):
    /// the host paints Blink's ellipsis at its end. Null: none.
    clamp_line: ?u32 = null,
    /// Its block container (the element: an anonymous block takes its container's
    /// value, CSS Overflow 4 §4.1) has `text-overflow: ellipsis` and an `overflow-x`
    /// other than `visible` (CSS Overflow 3 §6.1): the host paints an ellipsis at the end
    /// of each line whose content overflows the line box. Rendering only.
    text_overflow_ellipsis: bool = false,
    /// The ellipsis of `text_overflow_ellipsis`: U+2026 in the block container's font
    /// (CSS UI 3 §5.2 "ellipsing details"; Blink: the line's style), from the first face
    /// of its font chain that has it. Null: no face has it (nothing is drawn).
    ellipsis: ?Ellipsis = null,
    /// The glyphs include inline-block glyphs (`Special.Kind.InlineBlock`).
    has_inline_blocks: bool = false,
    /// Some special glyph is the static position of an out-of-flow box
    /// (`OutOfFlowInline` / `OutOfFlowBlock`): with `has_inline_blocks`, what tells a
    /// reuse that glyphs of this context name blocks by index (`reuse.takeBlocks`).
    has_out_of_flow: bool = false,
    /// Some special glyph is a float of this context (`Float`): its lines are laid
    /// out by the formatting context that places floats (`bfc.zig`); the glyph
    /// names its block by index too.
    has_floats: bool = false,
    /// The list marker shapes of `Symbol` glyphs.
    symbols: std.ArrayListUnmanaged(Symbol) = .empty,
    /// The `br` elements of `LineBreak` glyphs: a glyph's data indexes this
    /// list, `no_line_break_node` for a preserved newline (or past the list's
    /// limit).
    line_break_nodes: std.ArrayListUnmanaged(NodeId) = .empty,

    /// Longest line-box length produced by splitIntoLineBoxes — i.e. the
    /// max-content width of this IFC. Stored so that consumers needing the
    /// IFC's natural (shrink-to-fit) extent can read it without re-running
    /// line splitting. In particular, `flow.floatContentWidth` uses this for
    /// shrink-to-fit-sized auto-width floats: the ifc_container in the block
    /// subtree stores its border_size.w as the *containing block* width
    /// (because that's where lines get to wrap), not the actual content
    /// extent — using border_size.w there would prevent floats from ever
    /// shrinking below their parent's width.
    longest_line_box_length: math.Unit = 0,

    /// Snapshot of the parent block stack's float context as of beginMode,
    /// stored persistently so that re-layout passes (flex Phase 4 via
    /// `flow.relayoutIfcAtWidth`, grid relayout) can re-apply the same
    /// per-line float exclusions when re-splitting lines. Without this, a
    /// re-split call would pass `null` and overwrite correctly-wrapped
    /// lines with full-width lines that ignore floats.


    font: zss.Fonts.Handle = .invalid,
    font_color: math.Color = .{ .r = 0, .g = 0, .b = 0, .a = 255 }, // CSS initial: black
    /// The container's `visibility` (CSS 2.1 §11.2): the root inline box's, its text
    /// outside any inline box is invisible unless `visible`.
    visibility: values.types.Visibility = .visible,
    font_family: values.types.FontFamily = .serif, // CSS initial: depends on UA; Chrome uses serif
    font_size: f32 = 16.0, // Computed font-size in px
    font_weight: values.types.FontWeight = .normal,
    font_style: values.types.FontStyle = .normal,
    text_transform: values.types.TextTransform = .none,
    overflow_wrap: values.types.OverflowWrap = .normal,
    /// Per-run font properties for mixed-weight/style inline content.
    /// When empty, the IFC-level font_weight applies to all glyphs.
    font_runs: ArrayListUnmanaged(FontRun) = .{},
    /// The element whose block container this IFC is (its text decorations, CSS Text
    /// Decoration 3 §2, are read by the painter from its computed values).
    container_node: ?NodeId = null,
    text_align: values.types.TextAlign = .start,
    /// CSS Writing Modes 4 §2.1: the inline base direction of the block container's lines
    /// (start is right in `rtl`: `text-align` start / end, the `text-indent` edge).
    direction: values.types.InlineDirection = .ltr,
    /// The block container's `text-indent` (CSS Text 3 §8.1), applied to the IFC's
    /// first line when `first_formatted_line`: no in-flow block-level box comes before
    /// the IFC in its block container (the first line of an anonymous block box is
    /// indented only if the box is its element's first child).
    text_indent: values.types.TextIndent = .{ .length = .{ .px = 0 } },
    first_formatted_line: bool = true,
    /// The block container's `text-wrap-style` (CSS Text 4 §6.2: it applies to block
    /// containers, and line breaking reads it from there, as Blink does).
    text_wrap_style: values.types.TextWrapStyle = .auto,
    line_height: values.types.LineHeight = .normal,
    ascender: math.Unit = undefined,
    /// This is a positive value.
    descender: math.Unit = undefined,

    inline_boxes: InlineBoxList = .{},

    pub const TextNode = struct {
        node: NodeId,
        glyph_start: u32,
        /// Length in bytes of the text the glyphs were made from (the
        /// case-transformed text; differs from the node's data length only
        /// when `text-transform` changed it, e.g. "ß" to "SS").
        text_len: u32,
    };

    pub const FontRun = struct {
        /// Glyph index range [start, end) in the IFC glyph list.
        glyph_start: u32,
        glyph_end: u32,
        /// The family the run's glyphs were shaped with: each run is drawn with its own
        /// (an inline formatting context mixes families: `<code>` in a paragraph).
        font_family: values.types.FontFamily,
        font_weight: values.types.FontWeight,
        font_style: values.types.FontStyle,
        text_transform: values.types.TextTransform,
        /// Cascaded font-size in px for this run (for per-run metrics and rendering).
        font_size: f32,
        /// The face the run's glyphs were shaped with (glyph indices are its own),
        /// owned by the layout's `Fonts`: drawn and measured with it.
        hb_font: ?*zss.Fonts.HbFont = null,
        ft_face: ?zss.Fonts.FT_Face = null,
        /// The variation axes of a variable face (`Fonts.Variation`: `wght`, `opsz`,
        /// `font-variation-settings`): shaped with them, drawn with them.
        variation: zss.Fonts.Variation = .{},
        /// The family whose face the text waits for (its font loading, CSS Fonts 4
        /// §4.4), and that face (`Fonts.SubFace.id`): painted only after the face's
        /// block period, by the host's choice.
        pending_family: values.types.FontFamilyPending = .none,
        pending_face: u16 = 0,
        /// Every custom family whose face was skipped for this run's text
        /// (`Fonts.Choice.pending_mask`): a face of any of them arriving changes
        /// the matching, so the run is laid out again.
        pending_mask: u32 = 0,
    };

    pub const Size = u16;
    pub const Id = enum(u16) { _ };

    pub const InlineBoxList = MultiArrayList(struct {
        skip: Size,
        node: ?NodeId,
        inline_start: BoxProperties,
        inline_end: BoxProperties,
        block_start: BoxProperties,
        block_end: BoxProperties,
        background: InlineBoxBackground,
        margins: MarginsInline,
        insets: Insets,
        /// Text color for content within this inline box (set during cosmetic pass).
        font_color: math.Color = .transparent,
        /// The box's `visibility` (inherited, CSS 2.1 §11.2): a box that is not
        /// `visible` paints nor its text nor its background and borders (its
        /// fragments are still laid out and measured).
        visibility: values.types.Visibility = .visible,
        /// The box's own font: its content area (CSS 2.1 §10.6.1) extends
        /// `ascent` above and `descent` below its baseline.
        ascent: math.Unit = 0,
        descent: math.Unit = 0,
        /// Its layout box (line-height with half-leading, §10.8.1) above and
        /// below its baseline.
        above: math.Unit = 0,
        below: math.Unit = 0,
        /// How far its baseline is below the root inline box's
        /// (`vertical-align`, accumulated through its ancestors).
        shift: math.Unit = 0,
        /// Its font's size and half its x-height (rounded from the float, as Blink's
        /// `LayoutUnit::FromFloatRound(XHeight() / 2)`), for its children's alignment.
        em: math.Unit = 0,
        half_x_height: math.Unit = 0,
        vertical_align: values.types.VerticalAlign = .baseline,
    });
    pub const Slice = InlineBoxList.Slice;

    const hb = @import("harfbuzz").c;

    pub const GlyphIndex = hb.hb_codepoint_t;

    pub const GlyphOffset = struct { glyph: u32, x: i32, y: i32 };

    pub const Bidi = struct {
        /// The paragraph embedding level (WM4 §2.4.1: 1 when the container is rtl).
        para: u8,
        /// The first glyph slot and `break_text` byte the bidi data covers: the
        /// context turned bidi there; everything before is at level 0 (an ltr paragraph
        /// whose text so far held no R, AL or AN character).
        first_glyph: u32,
        first_text: u32,
        /// Per glyph slot from `first_glyph`: its resolved level (`none`: a special
        /// glyph with no character, given a level per line) and the `break_text` byte of
        /// its character (`no_text`). Box generation only: the levels are provisional
        /// (`inline.zig` shaped text with them) until `inline.finishBidi` resolves the
        /// whole paragraph.
        levels: ArrayListUnmanaged(u8) = .{},
        text_at: ArrayListUnmanaged(u32) = .{},
        /// Box generation only, per slot like `levels`: a text glyph's advance as shaped
        /// (HarfBuzz units, spacing included) and whether a text item starts at it for a
        /// reason other than its level. Its layout-unit advance is rounded again once the
        /// final levels are known: Blink splits text items at bidi level changes, and a
        /// text's last neutral characters get their level from the text after it.
        shaped: ArrayListUnmanaged(Shaped) = .{},
        /// The state of the text item in progress at `first_glyph` (HarfBuzz units given
        /// and layout units placed).
        item_total: i64 = 0,
        item_placed: math.Unit = 0,
        /// Box generation: the `break_text` byte of the last strong character (L, R,
        /// AL): the text from it on is the context the next text's levels need.
        last_strong: u32,
        /// Box generation: the level of the last text glyph given out by the current text
        /// item (`inline.zig` `ItemAdvance`): Blink splits text items at bidi level changes,
        /// so a new level starts a new item (its width rounded up on its own).
        item_level: u8 = none,
        /// The visual order of each line's entries (UAX #9 L1-L2), as glyph slot
        /// indices; `LineBox.visual` is a line's range of it.
        visual: ArrayListUnmanaged(u32) = .{},

        pub const none: u8 = 0xFF;
        pub const no_text: u32 = std.math.maxInt(u32);

        pub const Shaped = struct { advance: i32 = 0, item_start: bool = false };

        pub fn deinit(b: *Bidi, allocator: Allocator) void {
            b.levels.deinit(allocator);
            b.text_at.deinit(allocator);
            b.shaped.deinit(allocator);
            b.visual.deinit(allocator);
        }
    };

    pub const ShapeTail = struct {
        pub const max_glyphs = 8;
        /// What shaped it (`inline.zig` `joinKey`): text is shaped together only with
        /// text of an equal key.
        key: [6]i64,
        /// Its last typographic character units (at most two), as shaped.
        text: [32]u8,
        text_len: u8,
        /// Their glyphs, the last entries of `glyphs` when recorded: glyph ids and
        /// HarfBuzz advances (`Fonts.hb_units_per_px`), spacing not included.
        ids: [max_glyphs]GlyphIndex,
        advances: [max_glyphs]i32,
        count: u8,
        /// Index in `glyphs` of the first of them.
        first: u32,
        /// The text item's advance state after them (`inline.zig` `ItemAdvance`).
        item_total: i64,
        item_placed: math.Unit,
    };

    pub const BoxProperties = struct {
        border: math.Unit = 0,
        padding: math.Unit = 0,
        border_color: math.Color = .transparent,
    };

    pub const Metrics = struct {
        offset: math.Unit,
        advance: math.Unit,
        width: math.Unit,
    };

    pub const MarginsInline = struct {
        start: math.Unit = 0,
        end: math.Unit = 0,
    };

    pub const Ellipsis = struct {
        ft_face: zss.Fonts.FT_Face,
        glyph: u32,
        font_size: f32,
    };

    pub const LineBox = struct {
        /// The vertical distance from the top of the containing block to this line box's baseline.
        baseline: math.Unit,
        /// The interval of glyph indeces to take from the glyph_indeces array.
        /// It is a half-open interval of the form [a, b).
        // TODO: Stop using usize
        elements: [2]usize,
        /// The inline box that starts this line box.
        // TODO: Make this non-optional
        inline_box: ?Size,
        /// Horizontal shift (in layout units) applied to this line's contents.
        /// Used to push the line past a left float exclusion (CSS 2.1 §9.5).
        /// Default 0 — line starts at the IFC's content origin x.
        x_offset: math.Unit = 0,
        /// CSS Text 3 §7.1: the shift `text-align` gives this line's
        /// contents (after `x_offset`): none, half or all of the space left
        /// between the end of its content and the line box's end edge; none
        /// when the content does not fit (it is start-aligned). Set by line
        /// splitting; inline-block offsets already include it.
        align_shift: math.Unit = 0,
        /// CSS Text 3 §4.1.2: text glyphs before `lead_end` (collapsible
        /// spaces at the line's start) are removed and those from
        /// `trail_start` on (spaces at its end) hang: both take no width.
        lead_end: usize = 0,
        trail_start: usize = std.math.maxInt(usize),
        /// CSS Inline 3 §2.3: a line box with no content (after a trailing
        /// forced break, or the only line of an IFC holding nothing but
        /// inter-element white space and out-of-flow boxes). It is zero
        /// height for positioning what is in it — its inline boxes are
        /// zero-size at its start, its out-of-flow boxes at its top — and
        /// does not exist otherwise: no height, no baseline, no painting.
        phantom: bool = false,
        /// The line's entries in visual order (UAX #9 L2): `[visual[0], visual[1])` of
        /// `Bidi.visual`; null when the order is the logical one.
        visual: ?[2]u32 = null,
        /// CSS 2.1 §10.8.1: the line box's height above and below `baseline`
        /// (both zero for a phantom line box).
        above: math.Unit = 0,
        below: math.Unit = 0,

        /// The advance a glyph on this line takes.
        pub fn advance(line: LineBox, glyph: usize, is_text: bool, stored: math.Unit) math.Unit {
            if (is_text and (glyph < line.lead_end or glyph >= line.trail_start)) return 0;
            return stored;
        }
    };

    /// A typographic character unit of `break_text`: the byte it ends at, the glyph
    /// it ends with, whether its text wraps (`white-space`) and the text node it is
    /// of (an index of `text_nodes`, when box generation is done).
    pub const BreakUnit = struct { end: u32, glyph: u32, wrap: bool, node: u32 };

    /// A space glyph that line breaking treats specially (CSS Text 3 §4.1.2).
    pub const Space = struct {
        glyph: u32,
        /// Collapsible (removed at a line's start, hangs at its end), or a
        /// preserved `pre-wrap` space (hangs at a line's end).
        collapsible: bool,
    };

    /// A marker shape (`Special.Kind.Symbol`): Blink's `ListMarker::WidthOfSymbol` /
    /// `DisclosureSymbolSize` and the font's ascent rounded to whole pixels, from
    /// which the painter takes the shape's rectangle (`RelativeSymbolMarkerRect`).
    pub const Symbol = struct {
        shape: values.types.MarkerShape,
        /// The glyph's advance.
        width: math.Unit,
        /// The marker font's ascent in whole pixels.
        ascent_px: i32,
        /// The disclosure triangle's side (`DisclosureSymbolSize`).
        size: math.Unit,
    };

    pub const Special = extern struct {
        kind: Kind,
        data: u16,

        // This must start at 1 to make the Special struct never have a bit representation of 0.
        pub const Kind = enum(u16) {
            /// Represents a glyph index of 0.
            /// data has no meaning.
            ZeroGlyphIndex = 1,
            /// Represents an inline box's start fragment.
            /// data is the index of the box.
            BoxStart,
            /// Represents an inline box's end fragment.
            /// data is the index of the box.
            BoxEnd,
            /// Represents an inline block.
            /// data is the index of the block box.
            InlineBlock,
            /// Represents a preserved tab (CSS Text 3 §4.2): it advances to
            /// the next tab stop; its advance is set by line breaking.
            /// data is the advance of a space in its font.
            Tab,
            /// A forced line break. It is between two line boxes, and so not
            /// in either's elements — but when inline boxes end right after it
            /// (`<span>a<br></span>`), it and their ends are the last elements
            /// of the line it ends (CSS 2.1 §9.4.2: such a box is not split).
            /// data is the index of its `br` element in `line_break_nodes`,
            /// or `no_line_break_node`.
            LineBreak = 6,
            /// The static position of an absolutely positioned box that was
            /// inline-level (in the line) or block-level (at the start of
            /// the next line); takes no space. data is the index of the
            /// block box.
            OutOfFlowInline = 7,
            OutOfFlowBlock = 8,
            /// A list marker's counter style drawn as a shape (CSS Lists 3 §2.1,
            /// `values.types.MarkerShape`), with the advance Blink gives it.
            /// data is the index of the symbol in `symbols`.
            Symbol = 9,
            /// Where a float is in the content (CSS 2.1 §9.5.1): line breaking
            /// places it there — on the line it is met on when it fits beside
            /// what that line holds, else below that line. Takes no space.
            /// data is the index of the block box.
            Float = 10,
            /// Any other value of this enum should never appear in an end user's code.
            _,
        };

        comptime {
            for (std.meta.fields(Kind)) |field| {
                assert(field.value != 0);
            }
        }

        /// Recovers the data contained within a glyph index.
        pub fn decode(encoded: GlyphIndex) Special {
            return @bitCast(encoded);
        }
    };

    /// `LineBreak` data of a forced break that is no `br` element's.
    pub const no_line_break_node: u16 = std.math.maxInt(u16);

    /// The `br` element a `LineBreak` glyph's data names, if any.
    pub fn lineBreakNode(ifc: *const InlineFormattingContext, data: u16) ?NodeId {
        return if (data < ifc.line_break_nodes.items.len) ifc.line_break_nodes.items[data] else null;
    }

    fn deinit(ifc: *InlineFormattingContext, allocator: Allocator) void {
        ifc.symbols.deinit(allocator);
        ifc.line_break_nodes.deinit(allocator);
        ifc.glyphs.deinit(allocator);
        ifc.text_nodes.deinit(allocator);
        ifc.break_opportunities.deinit(allocator);
        ifc.break_text.deinit(allocator);
        ifc.break_units.deinit(allocator);
        ifc.break_box_ends.deinit(allocator);
        ifc.atomic_breaks.deinit(allocator);
        ifc.spaces.deinit(allocator);
        ifc.glyph_offsets.deinit(allocator);
        if (ifc.bidi) |b| {
            b.deinit(allocator);
            allocator.destroy(b);
        }
        ifc.line_boxes.deinit(allocator);
        ifc.font_runs.deinit(allocator);
        ifc.inline_boxes.deinit(allocator);
    }

    pub fn numInlineBoxes(ifc: *const InlineFormattingContext) Size {
        return @intCast(ifc.inline_boxes.len);
    }

    pub fn slice(ifc: *const InlineFormattingContext) Slice {
        return ifc.inline_boxes.slice();
    }
};


/// The box(es) each node generated, by node value (node values are dense
/// and shared by all node groups).
pub const NodeBoxes = struct {
    entries: []?GeneratedBox = &.{},
    len: u32 = 0,

    pub fn deinit(nb: *NodeBoxes, allocator: Allocator) void {
        allocator.free(nb.entries);
        nb.* = .{};
    }

    /// Room for nodes with values below `count`.
    pub fn ensureNodes(nb: *NodeBoxes, allocator: Allocator, node_count: usize) !void {
        if (nb.entries.len >= node_count) return;
        const old_len = nb.entries.len;
        nb.entries = try allocator.realloc(nb.entries, @max(node_count, old_len + old_len / 4));
        @memset(nb.entries[old_len..], null);
    }

    pub fn get(nb: *const NodeBoxes, node: NodeId) ?GeneratedBox {
        if (node.value >= nb.entries.len) return null;
        return nb.entries[node.value];
    }

    pub fn putNoClobber(nb: *NodeBoxes, allocator: Allocator, node: NodeId, generated_box: GeneratedBox) !void {
        try nb.ensureNodes(allocator, node.value + 1);
        assert(nb.entries[node.value] == null);
        nb.entries[node.value] = generated_box;
        nb.len += 1;
    }

    /// The number of nodes with an entry.
    pub fn count(nb: *const NodeBoxes) u32 {
        return nb.len;
    }
};

/// The type of box(es) that a node generates.
pub const GeneratedBox = union(enum) {
    /// The node generated a single block box.
    block_ref: BlockRef,
    /// The node generated a single inline box.
    inline_box: struct { ifc_id: InlineFormattingContext.Id, index: InlineFormattingContext.Size },
    /// The node generated text.
    text: InlineFormattingContext.Id,
};

pub const BackgroundImages = struct {
    pub const Size = u32;
    pub const Handle = enum(Size) {
        invalid = 0,
        _,
    };

    const Slice = struct {
        begin: Size,
        end: Size,
    };

    slices: ArrayListUnmanaged(Slice) = .{},
    images: ArrayListUnmanaged(BackgroundImage) = .{},

    fn deinit(self: *BackgroundImages, allocator: Allocator) void {
        self.slices.deinit(allocator);
        self.images.deinit(allocator);
    }

    pub fn get(self: *const BackgroundImages, handle: Handle) ?[]const BackgroundImage {
        if (handle == .invalid) return null;
        const slice = self.slices.items[@intFromEnum(handle) - 1];
        return self.images.items[slice.begin..slice.end];
    }
};

pub const Debug = struct {
    pub fn print(debug: *const Debug, writer: *std.Io.Writer, allocator: Allocator) !void {
        const box_tree: *const BoxTree = @alignCast(@fieldParentPtr("debug", debug));
        try box_tree.debug.printBlocks(writer, allocator);
    }

    pub fn printBlocks(debug: *const Debug, writer: *std.Io.Writer, allocator: Allocator) !void {
        const box_tree: *const BoxTree = @alignCast(@fieldParentPtr("debug", debug));
        var stack = zss.Stack(struct {
            iterator: Subtree.Iterator,
            view: Subtree.View,
        }){};
        defer stack.deinit(allocator);

        {
            const icb = box_tree.initial_containing_block;
            const view = box_tree.getSubtree(icb.subtree).view();
            try printBlock(view, icb.index, writer);
            stack.top = .{ .iterator = Subtree.children(view, icb.index), .view = view };
        }

        while (stack.top) |*top| {
            const index = top.iterator.next(top.view) orelse {
                _ = stack.pop();
                continue;
            };
            try writer.splatByteAll(' ', (stack.lenExcludingTop() + 1) * 4);
            try printBlock(top.view, index, writer);

            switch (top.view.items(.type)[index]) {
                .subtree_proxy => |subtree_id| {
                    const view = box_tree.getSubtree(subtree_id).view();
                    try writer.splatByteAll(' ', (stack.lenExcludingTop() + 1) * 4);
                    try writer.print("Subtree({}) size({})\n", .{ @intFromEnum(subtree_id), view.len });
                    try stack.push(allocator, .{ .iterator = Subtree.root(view), .view = view });
                },
                else => try stack.push(allocator, .{ .iterator = Subtree.children(top.view, index), .view = top.view }),
            }
        }
    }

    fn printBlock(subtree: Subtree.View, index: Subtree.Size, writer: *std.Io.Writer) !void {
        try writer.print("[{}, {}) ", .{ index, index + subtree.items(.skip)[index] });

        switch (subtree.items(.type)[index]) {
            .block => try writer.writeAll("block "),
            .ifc_container => |ifc_index| try writer.print("ifc_container({}) ", .{ifc_index}),
            .subtree_proxy => |subtree_id| try writer.print("subtree_proxy({}) ", .{@intFromEnum(subtree_id)}),
        }

        const offset = subtree.items(.offset)[index];
        const bo = subtree.items(.box_offsets)[index];
        try writer.print("offset({}, {}) ", .{ offset.x, offset.y });
        try writer.print("border_rect({}, {}, {}, {}) ", .{ bo.border_pos.x, bo.border_pos.y, bo.border_size.w, bo.border_size.h });
        try writer.print("content_rect({}, {}, {}, {})\n", .{ bo.content_pos.x, bo.content_pos.y, bo.content_size.w, bo.content_size.h });
    }
};

test "used border radii (CSS Backgrounds 3 §5.1, §5.5)" {
    const expect = std.testing.expectApproxEqAbs;
    const u = math.units_per_pixel;
    // 50% of a 200 × 100 box: an ellipse, no scaling.
    const half: Radius = .{ .percentage = 50 };
    const ellipse: BorderRadii = .{ .top_left = .{ .x = half, .y = half }, .top_right = .{ .x = half, .y = half }, .bottom_right = .{ .x = half, .y = half }, .bottom_left = .{ .x = half, .y = half } };
    const e = ellipse.used(200, 100);
    try expect(100, e[0][0], 1e-9);
    try expect(50, e[0][1], 1e-9);
    // 100px / 60px on a 160 × 80 box: the top side has 200px of radii for 160 (0.8), the
    // left side 120px for 80 (2/3): every radius × 2/3.
    const big: CornerRadius = .{ .x = .{ .units = 100 * u }, .y = .{ .units = 60 * u } };
    const scaled = (BorderRadii{ .top_left = big, .top_right = big, .bottom_right = big, .bottom_left = big }).used(160, 80);
    try expect(100.0 * 2.0 / 3.0, scaled[2][0], 1e-9);
    try expect(40, scaled[2][1], 1e-9);
    // A corner with one zero radius is square; it takes no part in the scaling.
    const flat: BorderRadii = .{ .top_left = .{ .x = .{ .units = 30 * u } }, .bottom_right = .{ .x = .{ .units = 10 * u }, .y = .{ .units = 10 * u } } };
    const f = flat.used(50, 50);
    try expect(0, f[0][0], 1e-9);
    try expect(10, f[2][1], 1e-9);
    try std.testing.expect(flat.isZero() == false);
    try std.testing.expect((BorderRadii{ .top_left = .{ .x = .{ .units = 30 * u } } }).isZero());
    // calc(50% - 10px): the length part is negative, the sum is clamped at use.
    const lin: Radius = .{ .units = -10 * u, .percentage = 50 };
    try expect(40, lin.px(100), 1e-9);
    try expect(0, lin.px(10), 1e-9);
}
