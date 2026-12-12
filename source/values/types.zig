const std = @import("std");
const zss = @import("../zss.zig");

/// A <percentage> of a length, as written: 6 for `6%` (Blink's `Length::Percent`).
/// Its length of a base is `Layout/solve.zig percentage` (Blink: `LayoutUnit(float(
/// base * percent / 100))`); keeping the number keeps that exact — a fraction cannot
/// (0.29 is not a float: 29% of 100px would come out 1/64 px short).
pub const Percentage = struct {
    number: f32,

    /// The fraction (`number / 100`), for uses that are not a LayoutUnit.
    pub fn fraction(p: Percentage) f32 {
        return p.number / 100.0;
    }
};

pub const CssWideKeyword = enum(u2) {
    initial = 1,
    inherit = 2,
    unset = 3,
};

pub const Display = enum {
    block,
    @"inline",
    inline_block,
    table,
    /// CSS 2.1 §17.2 / CSS Display 3 §2.2: an inline-level table (its box is the table
    /// wrapper box, an atomic inline; `Layout/table.zig`).
    inline_table,
    table_row,
    table_cell,
    table_row_group,
    table_header_group,
    table_footer_group,
    table_column_group,
    table_column,
    table_caption,
    flex,
    inline_flex,
    inline_grid,
    grid,
    list_item,
    /// CSS Display 3 §2.1: a block container that always establishes a new block
    /// formatting context for its contents.
    flow_root,
    /// Compat §3.4.5 `-webkit-box` / `-webkit-inline-box`: Blink's legacy flexible box.
    /// With `-webkit-box-orient: vertical` and an integer `-webkit-line-clamp` the box
    /// is a line-clamp container and computes to `flow-root` / `inline-block` (CSS
    /// Overflow 4 §5.1.1; Chromium measured: `solve.boxStyle`).
    webkit_box,
    webkit_inline_box,
    /// CSS Display 3 §2.5: the element generates no box; its children
    /// take its place (`Layout.skipContents`).
    contents,
    none,
};

//pub const Display = enum {
//    // display-outside, display-inside
//    block,
//    inline_,
//    run_in,
//    flow,
//    flow_root,
//    table,
//    flex,
//    grid,
//    ruby,
//    block_flow,
//    block_flow_root,
//    block_table,
//    block_flex,
//    block_grid,
//    block_ruby,
//    inline_flow,
//    inline_flow_root,
//    inline_table,
//    inline_flex,
//    inline_grid,
//    inline_ruby,
//    run_in_flow,
//    run_in_flow_root,
//    run_in_table,
//    run_in_flex,
//    run_in_grid,
//    run_in_ruby,
//    // display-listitem
//    list_item,
//    block_list_item,
//    inline_list_item,
//    run_in_list_item,
//    flow_list_item,
//    flow_root_list_item,
//    block_flow_list_item,
//    block_flow_root_list_item,
//    inline_flow_list_item,
//    inline_flow_root_list_item,
//    run_in_flow_list_item,
//    run_in_flow_root_list_item,
//    // display-internal
//    table_row_group,
//    table_header_group,
//    table_footer_group,
//    table_row,
//    table_cell,
//    table_column_group,
//    table_column,
//    table_caption,
//    ruby_base,
//    ruby_text,
//    ruby_base_container,
//    ruby_text_container,
//    // display-box
//    contents,
//    none,
//    // display-legacy
//    legacy_inline_block,
//    legacy_inline_table,
//    legacy_inline_flex,
//    legacy_inline_grid,
//    // css-wide
//};

pub const Position = enum {
    static,
    relative,
    absolute,
    sticky,
    fixed,
};

pub const ZIndex = union(enum) {
    integer: i32,
    auto,
};

/// `aspect-ratio` (CSS Sizing 4 §4.1): `auto || <ratio>`. The computed value is the
/// specified keyword or pair of numbers.
pub const AspectRatio = struct {
    /// `auto` was given (alone, or with a ratio).
    auto: bool = true,
    /// The <ratio>: width and height as specified (`16 / 9`; one number is `n / 1`).
    ratio: ?[2]f32 = null,

    /// The <ratio> as layout keeps it (`zss.math.LayoutRatio`), unless it is
    /// degenerate (a zero or infinite side: the property then behaves as `auto`).
    fn given(self: AspectRatio) ?zss.math.LayoutRatio {
        const r = self.ratio orelse return null;
        if (!(r[0] > 0) or !(r[1] > 0) or std.math.isInf(r[0]) or std.math.isInf(r[1])) return null;
        const l = zss.math.LayoutRatio.fromSizeF(r[0], r[1]);
        return if (l.isEmpty()) null else l;
    }

    /// The box's preferred aspect ratio. `natural`: the natural aspect ratio of a
    /// replaced element that has one, null for any other box.
    pub fn preferred(self: AspectRatio, natural: ?zss.math.LayoutRatio) ?zss.math.LayoutRatio {
        const given_ratio = self.given();
        if (self.auto or given_ratio == null) return natural orelse given_ratio;
        return given_ratio;
    }

    /// Whether size calculations with the ratio work on the box `box-sizing` names:
    /// only for a <ratio> without `auto`; the content box in every other case.
    pub fn usesBoxSizing(self: AspectRatio) bool {
        return !self.auto and self.given() != null;
    }
};

pub const BoxSizing = enum {
    content_box,
    border_box,
};

/// `isolation` (CSS Compositing 1 §3.2): `isolate` makes the element an isolated group,
/// and so a stacking context.
pub const Isolation = enum { auto, isolate };

/// `text-overflow` (CSS Overflow 3 §6.1, = CSS UI 3 §5.2): `clip | ellipsis`, one value,
/// as Chromium (Overflow 4's `<string>`, `fade` and the two-value form are rejected).
pub const TextOverflow = enum { clip, ellipsis };

/// `mix-blend-mode` (CSS Compositing 1 §3.4.1, `<blend-mode>`; Compositing 2 adds
/// `plus-lighter`): a value other than `normal` makes a stacking context whose group is
/// blended with the content of the stacking context it belongs to.
pub const BlendMode = enum {
    normal,
    multiply,
    screen,
    overlay,
    darken,
    lighten,
    color_dodge,
    color_burn,
    hard_light,
    soft_light,
    difference,
    exclusion,
    hue,
    saturation,
    color,
    luminosity,
    plus_lighter,
};

/// `will-change` (CSS Will Change 1 §2): `auto | <animateable-feature>#`. The computed
/// value is the specified one: the items as written (`Environment.willChangeText`).
/// What the names make the element, per §2 ("if any non-initial value of a property
/// would create a stacking context ... specifying that property in will-change must
/// create a stacking context", and the same for containing blocks), is worked out when
/// it is parsed (`effects`); unknown names and custom properties have none.
pub const WillChange = struct {
    list: WillChangeList = .auto,
    effects: WillChangeEffects = .{},
};

pub const WillChangeList = enum(u32) { auto = 0, _ };

pub const WillChangeEffects = packed struct(u8) {
    /// A stacking context where the property applies: not on a non-replaced inline
    /// box, which is not transformable and not contained (transform, translate, rotate,
    /// scale, perspective, transform-style, offset-path, contain, position).
    stacks: bool = false,
    /// A stacking context on any box, inline ones too (opacity, filter,
    /// backdrop-filter, mask, clip-path, isolation, mix-blend-mode,
    /// view-transition-name).
    stacks_inline: bool = false,
    /// A stacking context where `z-index` applies (a positioned box, a flex or grid
    /// item: WPT will-change-stacking-context-z-index-4).
    stacks_z: bool = false,
    /// The containing block of absolutely positioned and fixed-position descendants
    /// (the transform family, perspective, transform-style, offset-path, contain).
    fixed_cb: bool = false,
    /// The same but not on the root element (filter, backdrop-filter: Filter Effects 1
    /// §5, measured in Chromium).
    fixed_cb_not_root: bool = false,
    /// The containing block of absolutely positioned descendants only (position).
    absolute_cb: bool = false,
    /// Chromium gives the element a composited layer of its own (transform,
    /// translate, rotate, scale, opacity, filter, backdrop-filter): its text is drawn
    /// with grayscale anti-aliasing (the spec's "should use that alternate rendering").
    composited: bool = false,
    /// One of those is a transform (transform, translate, rotate, scale): Chromium
    /// draws no LCD text in such a layer, over an opaque background either (measured).
    transform: bool = false,
};

/// `content-visibility` (CSS Contain 2 §4). `auto` is not parsed: whether an
/// element is relevant to the user is not computed yet.
/// `appearance` (CSS UI 4 §7.2): `none | auto | <compat-auto> | <compat-special>`;
/// the computed value is the keyword. Every keyword but `none` asks a widget for its
/// native appearance (the compat keywords "have the same effect as auto").
/// `base` / `base-select` are rejected: no widget here has a base appearance.
/// `-webkit-box-orient` (Compat §3.4.4): `horizontal | vertical | inline-axis | block-axis`.
/// `inline-axis` and `block-axis` are parsed as `horizontal` and `vertical` (Chromium
/// computes them so).
pub const BoxOrient = enum {
    horizontal,
    vertical,

    /// Whether the box lays its children out along the block axis.
    pub fn isVertical(o: BoxOrient) bool {
        return o == .vertical;
    }
};

/// `-webkit-box-direction` (Compat §3.4.3; not inherited in Chromium, measured).
pub const BoxDirection = enum { normal, reverse };

/// `-webkit-box-pack` (Compat §3.4.6): the main-axis packing of a `-webkit-box`.
pub const BoxPack = enum { start, end, center, justify };

/// `-webkit-box-align` (Compat §3.4.1): the cross-axis alignment of a `-webkit-box`.
pub const BoxAlign = enum { stretch, start, end, center, baseline };

/// `-webkit-line-clamp: none | <integer [1,∞]>` (CSS Overflow 4 §5.1.1): the number of
/// lines, 0 for `none`.
pub const LineClamp = enum(u32) {
    none = 0,
    _,

    pub fn lines(c: LineClamp) u32 {
        return @intFromEnum(c);
    }
};

pub const Appearance = enum {
    none,
    auto,
    searchfield,
    textarea,
    checkbox,
    radio,
    menulist,
    listbox,
    meter,
    @"progress-bar",
    button,
    textfield,
    @"menulist-button",

    /// A widget with this value has its native appearance.
    pub fn native(a: Appearance) bool {
        return a != .none;
    }
};

pub const ContentVisibility = enum {
    visible,
    /// The element skips its contents (§4: size, layout, style and paint
    /// containment; its contents are not painted and not hit).
    hidden,
};

/// `contain` (CSS Contain 2 §2; `inline-size`: CSS Contain 3 §3.2): the containment the
/// element's own value asks for. What `content-visibility` and `container-type` add is
/// not part of it (§2: they do not change the computed value); the box takes the union
/// (`Layout/flow.zig containmentOf`).
pub const Contain = packed struct(u8) {
    size: SizeAxes = .none,
    layout: bool = false,
    style: bool = false,
    paint: bool = false,
    _: u3 = 0,

    /// Size containment and the axes it is on.
    pub const SizeAxes = enum(u2) { none, inline_size, size };

    pub const none: Contain = .{};
    /// §2 `strict`: size, layout, paint and style containment.
    pub const strict: Contain = .{ .size = .size, .layout = true, .style = true, .paint = true };
    /// §2 `content`: all containment but size.
    pub const content: Contain = .{ .layout = true, .style = true, .paint = true };

    pub fn eql(a: Contain, b: Contain) bool {
        return @as(u8, @bitCast(a)) == @as(u8, @bitCast(b));
    }
};

/// The containment a box of computed `display` has (CSS Contain 2 §3): what `contain`
/// asks for, what `content-visibility: hidden` adds (§4: all four, where size
/// containment can apply) and what `container-type` adds (CSS Conditional 5 §5.1: size
/// containment on its axes, style containment, an independent formatting context),
/// each type left out where it has no effect:
/// - none of them without a principal box (`contents`, `none`; §3);
/// - size containment not on a table, an internal table box or a non-atomic inline
///   box (§3.1; a caption takes it);
/// - layout and paint containment not on an internal table box other than a cell, nor
///   on a non-atomic inline box (§3.2, §3.4; a table and a cell take them).
/// The single place these rules live: layout (`Layout/flow.zig`), counters and the
/// host's painting order read it.
pub const Containment = struct {
    /// Size containment and its axes.
    size: ContainerType = .normal,
    layout: bool = false,
    style: bool = false,
    paint: bool = false,
    /// `content-visibility: hidden` applies: the contents are skipped (§4).
    skips: bool = false,

    /// `replaced`: the element is a replaced element — with `display: inline` an atomic
    /// inline-level box (CSS Display 3 §2.4), which every type applies to.
    pub fn of(display_in: Display, replaced: bool, contain: Contain, container_type: ContainerType, content_visibility: ContentVisibility) Containment {
        const display: Display = if (replaced and display_in == .@"inline") .inline_block else display_in;
        const principal = switch (display) {
            .contents, .none => false,
            else => true,
        };
        if (!principal) return .{};
        const size_ok = ContainerType.size.containment(display) == .size;
        const layout_ok = switch (display) {
            .@"inline", .table_row, .table_row_group, .table_header_group, .table_footer_group, .table_column_group, .table_column => false,
            else => true,
        };
        const skips = content_visibility == .hidden and size_ok;
        const own_size: ContainerType = if (!size_ok) .normal else switch (contain.size) {
            .none => .normal,
            .inline_size => .inline_size,
            .size => .size,
        };
        const query = container_type.containment(display);
        const size: ContainerType = if (skips or own_size == .size or query == .size)
            .size
        else if (own_size == .inline_size or query == .inline_size)
            .inline_size
        else
            .normal;
        return .{
            .size = size,
            .layout = skips or (contain.layout and layout_ok),
            .style = skips or contain.style or query != .normal,
            .paint = skips or (contain.paint and layout_ok),
            .skips = skips,
        };
    }

    /// The box establishes an independent formatting context: layout or paint
    /// containment (§3.2 item 1, §3.4 item 4), or a size query container (CSS
    /// Conditional 5 §5.1). Size containment alone does not (measured: a child's
    /// margin collapses through a `contain: size` box in Chromium).
    /// The box is the containing block of its absolutely positioned and fixed-position
    /// descendants (§3.2 item 4, §3.4 item 2).
    pub fn positionedContainingBlock(c: Containment) bool {
        return c.layout or c.paint;
    }

    /// The box is a stacking context (§3.2 item 5, §3.4 item 3).
    pub fn stackingContext(c: Containment) bool {
        return c.layout or c.paint;
    }
};

/// One axis of `contain-intrinsic-size` (CSS Sizing 4 §5.2): `auto? [ none | <length
/// [0,∞]> ]`. The length keeps its font-relative units (resolved at layout against the
/// element's font size, CSS Values 4 §6.1).
pub const ContainIntrinsicSize = struct {
    /// `auto`: the last remembered size, if the element has one and skips its
    /// contents (§5.2.1), else the length.
    auto: bool = false,
    length: Value = .none,

    pub const Value = union(enum) {
        none,
        px: f32,
        em: f32,
        rem: f32,
        calc: Calc,
    };
};

/// `container-type` (CSS Conditional 5 §5.1): `normal`, or the axes the element is a
/// query container for container size queries on. `inline_size` and `size` apply size
/// containment on those axes and make the box an independent formatting context.
pub const ContainerType = enum {
    normal,
    inline_size,
    size,

    /// Whether the element answers size queries on the inline (horizontal) axis.
    pub fn inlineAxis(self: ContainerType) bool {
        return self != .normal;
    }

    /// ... and on the block (vertical) axis.
    pub fn blockAxis(self: ContainerType) bool {
        return self == .size;
    }

    /// The size containment this container type gives a box of computed `display`
    /// (CSS Conditional 5 §5.1). CSS Contain 2 §3.1: size containment has no effect
    /// on an element without a principal box, on a table (its inner display type),
    /// on an internal table box or on a non-atomic inline-level box — `normal` then,
    /// and the element's size features are unknown to a query.
    pub fn containment(self: ContainerType, display: Display) ContainerType {
        return switch (display) {
            .table, .inline_table, .table_row, .table_cell, .table_row_group, .table_header_group, .table_footer_group, .table_column_group, .table_column, .@"inline", .contents, .none => .normal,
            .block, .inline_block, .table_caption, .flex, .inline_flex, .webkit_box, .webkit_inline_box, .inline_grid, .grid, .list_item, .flow_root => self,
        };
    }
};

/// The computed value of `container-name` (CSS Conditional 5 §5.2): `none`, or a list
/// of names held as the id of the list interned in the Environment
/// (`Environment.internContainerNames`).
pub const ContainerNames = enum(u32) { none = 0, _ };

pub const Float = enum {
    left,
    right,
    none,
};

/// `scrollbar-gutter` (CSS Overflow 3 §5.2): `auto | stable && both-edges?`.
pub const ScrollbarGutter = packed struct {
    stable: bool = false,
    both_edges: bool = false,
};

/// `scrollbar-width` (CSS Scrollbars 1 §3): `auto | thin | none`.
pub const ScrollbarWidth = enum {
    auto,
    thin,
    none,

    /// The width of a classic scrollbar, in px: Chromium's on Linux (15, `thin` 10),
    /// measured. Playwright's Chromium hides its scrollbars (`--hide-scrollbars`): a
    /// scrollbar takes no space of its own, only a gutter `stable` reserves does.
    pub fn thickness(w: ScrollbarWidth) f32 {
        return switch (w) {
            .auto => 15,
            .thin => 10,
            .none => 0,
        };
    }
};

/// The scrollbar gutters (CSS Overflow 3 §5.2) of a box, in px: inline-start and
/// inline-end. Present for `stable` on a box whose block-axis `overflow` (computed,
/// §3.1) is a scrollable value — `hidden`, `scroll` or `auto` —, on the inline-end
/// edge, and on the inline-start edge too with `both-edges`; as wide as the scrollbar
/// (`ScrollbarWidth.thickness`). Under `auto` no gutter: the hidden scrollbars of the
/// measured Chromium take none.
pub fn scrollbarGutters(overflow_block: Overflow, gutter: ScrollbarGutter, width: ScrollbarWidth) [2]f32 {
    if (!gutter.stable or !overflow_block.scrollContainer()) return .{ 0, 0 };
    const t = width.thickness();
    return .{ if (gutter.both_edges) t else 0, t };
}

pub const Overflow = enum {
    visible,
    hidden,
    scroll,
    auto,
    /// CSS Overflow 3 §3.1: clipped like `hidden`, but the box is not a
    /// scroll container and does not establish a formatting context.
    clip,

    /// hidden, scroll and auto make the box a scroll container.
    pub fn scrollContainer(o: Overflow) bool {
        return switch (o) {
            .hidden, .scroll, .auto => true,
            .visible, .clip => false,
        };
    }

    /// The user may scroll the axis (CSS Overflow 3 §3.1: `hidden` is scrolled by
    /// script only).
    pub fn userScrollable(o: Overflow) bool {
        return o == .scroll or o == .auto;
    }
};

/// The overflow of a box in both axes (CSS Overflow 3 §3: `overflow-x`, `overflow-y`).
pub const OverflowAxes = struct {
    x: Overflow = .visible,
    y: Overflow = .visible,

    /// The computed values (§3.1): as specified, except that `visible` / `clip` compute
    /// to `auto` / `hidden` when the other axis is neither `visible` nor `clip`.
    pub fn compute(x: Overflow, y: Overflow) OverflowAxes {
        const promote = struct {
            fn f(o: Overflow) Overflow {
                return switch (o) {
                    .visible => .auto,
                    .clip => .hidden,
                    else => o,
                };
            }
        }.f;
        return .{
            .x = if (y.scrollContainer()) promote(x) else x,
            .y = if (x.scrollContainer()) promote(y) else y,
        };
    }

    /// The overflow of a box style (specified or computed values: `overflow_x`,
    /// `overflow_y`), computed.
    pub fn of(box_style: anytype) OverflowAxes {
        return compute(box_style.overflow_x, box_style.overflow_y);
    }

    /// A scroll container (§3.1): `hidden`, `scroll` or `auto` in either axis (after
    /// `compute`, in both).
    pub fn scrollContainer(o: OverflowAxes) bool {
        return o.x.scrollContainer() or o.y.scrollContainer();
    }

    /// Its content is clipped in some axis.
    pub fn clips(o: OverflowAxes) bool {
        return o.x != .visible or o.y != .visible;
    }

    pub fn isVisible(o: OverflowAxes) bool {
        return !o.clips();
    }

    pub fn eql(a: OverflowAxes, b: OverflowAxes) bool {
        return a.x == b.x and a.y == b.y;
    }
};

pub const FlexDirection = enum {
    row,
    row_reverse,
    column,
    column_reverse,
};

pub const JustifyContent = enum {
    /// The initial value (CSS-ALIGN-3 §5.1); behaves as `flex-start` in a
    /// flex container (`stretch` → `flex-start` fallback, Flexbox §8).
    normal,
    flex_start,
    flex_end,
    center,
    space_between,
    space_around,
    space_evenly,
    start,
    end,
    stretch,
    /// The physical edges of a `justify-content` (CSS-ALIGN-3 §4.3); no value of
    /// `align-content`, which has this type too.
    left,
    right,
    /// `baseline` / `first baseline` of `align-content` (CSS-ALIGN-3 §5.1, §9.3); no
    /// value of `justify-content`. Aligned as its fallback, `start` (§4.2: no
    /// baseline content alignment is done).
    baseline,
};

/// `<overflow-position>` (CSS-ALIGN-3 §4.4): `safe` / `unsafe` before a
/// `<content-position>`; `none` when not given (the default overflow alignment).
pub const OverflowPosition = enum { none, safe, unsafe };

/// The computed `align-content`: a value and its overflow position.
pub const AlignContent = struct {
    value: JustifyContent,
    overflow: OverflowPosition = .none,
};

pub const AlignItems = enum {
    /// The initial value (CSS-ALIGN-3 §6.1); behaves as `stretch` in a flex
    /// container.
    normal,
    stretch,
    flex_start,
    flex_end,
    /// `start` / `end` (CSS-ALIGN-3 §4.1): the start / end edge of the alignment
    /// container (`flex-start` / `flex-end` unless the flex cross axis is reversed).
    start,
    end,
    center,
    baseline,
};

/// align-self: per-item override of the container's align-items.
/// `auto` (the initial value) defers to the container's align-items.
/// Any other value acts the same as the align-items value of the same name.
pub const AlignSelf = enum {
    auto,
    normal,
    stretch,
    flex_start,
    flex_end,
    start,
    end,
    center,
    baseline,
    /// `justify-self` only (CSS-ALIGN-3 §6.1: `left | right`): the line-left /
    /// line-right edge (kept physical by grid layout, `grid.columnAlignment`).
    left,
    right,
    /// CSS-ALIGN-3 §4.1 `self-start | self-end`: the edge of the item's own start /
    /// end side in the axis (`resolveIn`).
    self_start,
    self_end,

    /// The value used for the item: `auto` is the container's `align-items` /
    /// `justify-items` (CSS-ALIGN-3 §6.1, §6.2).
    pub fn resolve(self: AlignSelf, items: AlignItems) AlignItems {
        return self.resolveIn(items, false);
    }

    /// `resolve` in an axis where the item's own start side is the container's end
    /// side (`swapped`: its `direction` differs from the container's, in the inline
    /// axis — `IntrinsicFlags.direction_differs`): `self-start` is then `end`.
    pub fn resolveIn(self: AlignSelf, items: AlignItems, swapped: bool) AlignItems {
        return switch (self) {
            .self_start => if (swapped) .end else .start,
            .self_end => if (swapped) .start else .end,
            .left => .start,
            .right => .end,
            .auto => items,
            .normal => .normal,
            .stretch => .stretch,
            .flex_start => .flex_start,
            .flex_end => .flex_end,
            .start => .start,
            .end => .end,
            .center => .center,
            .baseline => .baseline,
        };
    }
};

/// flex-grow / flex-shrink: non-negative number (default grow=0, shrink=1)
pub const FlexFactor = f32;

/// flex-basis: auto | <length> | <percentage>
/// `row-gap` / `column-gap` (CSS Box Alignment 3 §8.1): normal | <length-percentage>.
/// `normal` is a used gap of zero in a flex or grid container.
pub const Gap = union(enum) {
    normal,
    px: f32,
    em: f32,
    rem: f32,
    percentage: Percentage,
    calc: Calc,
};

pub const FlexBasis = union(enum) {
    auto,
    /// Sized by the item's content (Flexbox §7.2.3).
    content,
    /// A math function that did not fold (CSS Values 4 §10).
    calc: Calc,
    px: f32,
    /// Font-relative lengths (CSS Values 4 §6.1): resolved against the element's font
    /// sizes where layout reads them.
    em: f32,
    rem: f32,
    percentage: Percentage,
    /// The `<box-size>` keywords of `<'width'>` (CSS Sizing 3 §3.2, note: "the
    /// flex-basis property hereby also gains these new keywords").
    min_content,
    max_content,
    fit_content,
    stretch,

    pub fn keyword(self: FlexBasis) SizeKeyword {
        return switch (self) {
            .min_content => .min_content,
            .max_content => .max_content,
            .fit_content => .fit_content,
            .stretch => .stretch,
            else => .none,
        };
    }
};

/// A <length> as specified: absolute units folded to px, font-relative ones kept until
/// the element's font sizes are known (CSS Values 4 §6.1).
pub const Length = union(enum) {
    px: f32,
    em: f32,
    rem: f32,

    pub fn resolvePx(self: Length, font_size_px: f32, root_font_size_px: f32) f32 {
        return switch (self) {
            .px => |v| v,
            .em => |v| v * font_size_px,
            .rem => |v| v * root_font_size_px,
        };
    }

    /// The length as written, for sign checks.
    pub fn number(self: Length) f32 {
        return switch (self) {
            inline else => |v| v,
        };
    }
};

pub const FlexWrap = enum {
    nowrap,
    wrap,
    wrap_reverse,
};

/// CSS Text 4 §3.1 `white-space-collapse`. NOT DONE: `break-spaces` (rejected).
pub const WhiteSpaceCollapse = enum { collapse, preserve, preserve_breaks };

/// CSS Text 4 §6.1 `text-wrap-mode`.
pub const TextWrapMode = enum { wrap, nowrap };

/// CSS Text 4 §6.2 `text-wrap-style`. `stable` wraps as `auto` (greedy, each line
/// on its own — what the spec asks of it); `balance` and `pretty` choose their breaks
/// as Blink does (`Layout/inline.zig planBreaks`: its score line breaker and, for
/// `balance`, its bisection of the available width).
pub const TextWrapStyle = enum { auto, balance, stable, pretty };

/// The two white-space longhands of an element (CSS Text 4 §3: `white-space` is
/// their shorthand), with what layout asks of them.
pub const WhiteSpace = struct {
    collapse: WhiteSpaceCollapse = .collapse,
    mode: TextWrapMode = .wrap,

    pub fn of(font: anytype) WhiteSpace {
        return .{ .collapse = font.white_space_collapse, .mode = font.text_wrap_mode };
    }
    /// Spaces and tabs collapse (§4.1.1).
    pub fn collapsesSpaces(ws: WhiteSpace) bool {
        return ws.collapse != .preserve;
    }
    /// Segment breaks are forced breaks.
    pub fn preservesBreaks(ws: WhiteSpace) bool {
        return ws.collapse != .collapse;
    }
    pub fn wraps(ws: WhiteSpace) bool {
        return ws.mode == .wrap;
    }
    /// `pre-wrap`: preserved spaces at the end of a line hang (§4.1.3).
    pub fn preWrap(ws: WhiteSpace) bool {
        return ws.collapse == .preserve and ws.mode == .wrap;
    }
    /// `pre-line` behaviour: spaces collapse, breaks are kept.
    pub fn preLine(ws: WhiteSpace) bool {
        return ws.collapse == .preserve_breaks;
    }
    /// The legacy `white-space` keyword this pair is, if any (§3).
    pub fn keyword(ws: WhiteSpace) ?[]const u8 {
        return switch (ws.collapse) {
            .collapse => if (ws.mode == .wrap) "normal" else "nowrap",
            .preserve => if (ws.mode == .wrap) "pre-wrap" else "pre",
            .preserve_breaks => if (ws.mode == .wrap) "pre-line" else null,
        };
    }
};

pub const OverflowWrap = enum {
    normal,
    break_word,
};

/// CSS Lists 3 §3.4 `list-style-type: <counter-style> | <string> | none`.
pub const ListStyleType = union(enum) {
    none,
    /// A <counter-style> by name (`CounterStyleName`).
    counter_style: CounterStyleName,
    /// The marker string itself.
    string: @import("../zss.zig").Environment.TextId,

    pub const disc: ListStyleType = .{ .counter_style = counter_styles.lookup("disc").? };
    pub const decimal: ListStyleType = .{ .counter_style = counter_styles.decimal_index };
};

pub const counter_styles = @import("counter_styles.zig");

/// A <counter-style-name> (Counter Styles 3 §1): below `counter_styles.table.len` a
/// predefined style; above, `table.len` + the id of a name in `Environment.idents`
/// that names no predefined style (it behaves as `decimal`, Lists 3 §3.4, and keeps
/// its text for serialization).
pub const CounterStyleName = u32;

/// CSS Lists 3 §3.5.
pub const ListStylePosition = enum { outside, inside };
/// How a list marker shows its contents (CSS Lists 3 §2.1): its text, or — for
/// `disc`, `circle`, `square` and the disclosure styles — a shape, as Blink draws
/// them (`ListMarker::RendersAsSymbolMarker`; the spec leaves their rendering to
/// the UA, Counter Styles 3 §6.3).
pub const MarkerShape = enum(u3) { text, disc, circle, square, disclosure_open, disclosure_closed };

/// A <counter-name> (CSS Lists 3 §4): the id of the name in `Environment.idents`
/// (`list_item_counter` is `list-item`).
pub const CounterName = u32;
pub const list_item_counter: CounterName = 0;

/// One counter of `counter-reset`, `counter-set` or `counter-increment` (CSS Lists 3
/// §4.1–§4.2). `value` null: none given (0 for reset and set, 1 for increment; a
/// reversed counter's start is computed at layout, §4.4.2).
pub const CounterEntry = struct {
    name: CounterName,
    value: ?i32,
    reversed: bool = false,
};

pub const CounterList = struct { entries: []const CounterEntry };

/// The value of a counter property: `none` or a list (interned by
/// `Environment.internCounterList`).
pub const Counters = union(enum) {
    none,
    list: *const CounterList,
};

// --- CSS Grid (CSS Grid Layout 2) ---

/// An interned grid identifier: a line name or an area name
/// (`Environment.internGridIdent`). 0 is "none".
pub const GridIdent = u15;

/// The largest line number and span that are kept (the specification lets an
/// implementation clamp them; Blink keeps ±10,000,000).
pub const grid_max_line = 10000;
/// The largest number of tracks an expanded `<track-list>` holds: the count of an
/// integer `repeat()` is clamped to fit, as is the count of an auto-repeat.
pub const grid_max_tracks = 10000;

/// One <track-breadth> (§7.2): a min or max track sizing function.
pub const GridBreadth = union(enum) {
    auto,
    min_content,
    max_content,
    /// <flex>: the flex factor (only as a max track sizing function).
    fr: f32,
    /// <length-percentage>, not negative.
    size: LengthPercentage,

    pub fn isIntrinsic(self: GridBreadth) bool {
        return self == .auto or self == .min_content or self == .max_content;
    }

    pub fn eql(a: GridBreadth, b: GridBreadth) bool {
        return std.meta.eql(a, b);
    }
};

/// A <track-size> as its min and max track sizing functions (§7.2.1 … §12.3):
///   <track-breadth> L            minmax(L, L) — a <flex> is minmax(auto, <flex>)
///   minmax(min, max)             as written
///   fit-content(limit)           minmax(auto, max-content), the growth limit clamped
///                                by `limit` (§12.5)
pub const GridTrackSize = struct {
    min: GridBreadth = .auto,
    max: GridBreadth = .auto,
    /// The argument of `fit-content()`.
    fit_content: ?LengthPercentage = null,

    pub const auto: GridTrackSize = .{};

    pub fn fromBreadth(breadth: GridBreadth) GridTrackSize {
        return switch (breadth) {
            .fr => .{ .min = .auto, .max = breadth },
            else => .{ .min = breadth, .max = breadth },
        };
    }
};

/// A <track-list> or <auto-track-list> (§7.2), with every integer `repeat()`
/// expanded: the tracks before the auto-repeat (all of them when there is none),
/// the tracks of one repetition of `repeat(auto-fill | auto-fit, …)`, the tracks
/// after it, and the line names. Kept by the environment
/// (`Environment.internGridTrackList`); a null pointer is `none`.
pub const GridTrackList = struct {
    leading: []const GridTrackSize = &.{},
    auto_repeat: AutoRepeat = .none,
    repeated: []const GridTrackSize = &.{},
    trailing: []const GridTrackSize = &.{},
    names: []const LineName = &.{},
    /// The integer `repeat()`s of the leading and trailing sections, expanded in
    /// them: track sizing takes the tracks of one as sets (CSS Grid 2 §12 as Blink
    /// runs it: a track written out is a repeater of its own).
    repeats: []const Repeat = &.{},

    pub const AutoRepeat = enum(u8) { none, auto_fill, auto_fit };
    pub const Section = enum(u8) { leading, repeated, trailing };

    /// `repeat(count, …)` of `size` tracks, from track `start` of `section`.
    pub const Repeat = struct {
        section: Section,
        start: u16,
        size: u16,
        count: u16,
    };

    /// A line name: the line `line` of `section` (0 is the line before the section's
    /// first track, the section's track count the line after its last). The last
    /// line of one section is the first line of the next, and the last line of a
    /// repetition the first of the following one.
    pub const LineName = struct {
        name: GridIdent,
        section: Section,
        line: u16,
    };

    /// The number of explicit tracks with `repetitions` repetitions of the auto-repeat.
    pub fn trackCount(self: *const GridTrackList, repetitions: usize) usize {
        return self.leading.len + self.repeated.len * repetitions + self.trailing.len;
    }

    /// The explicit track `index` with `repetitions` repetitions.
    pub fn track(self: *const GridTrackList, index: usize, repetitions: usize) GridTrackSize {
        if (index < self.leading.len) return self.leading[index];
        const in_repeat = index - self.leading.len;
        const repeated_total = self.repeated.len * repetitions;
        if (in_repeat < repeated_total) return self.repeated[in_repeat % self.repeated.len];
        return self.trailing[in_repeat - repeated_total];
    }

    /// Whether explicit track `index` belongs to the auto-repeat.
    pub fn isAutoRepeated(self: *const GridTrackList, index: usize, repetitions: usize) bool {
        return index >= self.leading.len and index - self.leading.len < self.repeated.len * repetitions;
    }
};

/// `grid-template-areas` (§7.3): the named areas of a `rows` × `columns` grid of
/// cells. Kept by the environment (`Environment.internGridAreas`); a null pointer is
/// `none`.
pub const GridAreas = struct {
    rows: u16 = 0,
    columns: u16 = 0,
    areas: []const Area = &.{},

    /// Lines are zero-based: the area covers the tracks `start .. end`.
    pub const Area = struct {
        name: GridIdent,
        row_start: u16,
        row_end: u16,
        column_start: u16,
        column_end: u16,
    };

    pub fn find(self: *const GridAreas, name: GridIdent) ?Area {
        for (self.areas) |area| {
            if (area.name == name) return area;
        }
        return null;
    }
};

/// A <grid-line> (§8.3): `auto`, a line by number and / or name, or a span.
///   auto                  .kind = .auto
///   <custom-ident>        .kind = .line, .number = 0, .name
///   <integer> <ident>?    .kind = .line, .number (not 0), .name (0: none)
///   span <integer>? <ident>?   .kind = .span, .number (≥ 1), .name (0: none)
pub const GridLine = packed struct(u32) {
    kind: Kind = .auto,
    number: i15 = 0,
    name: GridIdent = 0,

    pub const Kind = enum(u2) { auto, line, span };
    pub const auto: GridLine = .{};
};

/// `grid-auto-flow` (§7.7).
pub const GridAutoFlow = packed struct(u8) {
    column: bool = false,
    dense: bool = false,
    _: u6 = 0,
};

pub const Clear = enum {
    left,
    right,
    both,
    none,
};

/// A math-function value: a node of the Environment's calc table, and the
/// element's and the root element's font sizes for its `em` and `rem` terms (0
/// until computed: `resolveEm`).
pub const Calc = struct {
    id: @import("calc.zig").Id,
    font_size: f32,
    root_font_size: f32,
    /// The font metrics its `ex` / `ch` / `cap` / `ic` / `lh` terms (and the root
    /// variants) resolve against: `pending` from the parser when it has such a
    /// term, a record of the calc table once computed (`FontBasis.calc`).
    metrics: @import("calc.zig").MetricsRef = .none,
};

/// What the font-relative lengths of an element resolve against at computed-value time
/// (CSS Values 4 §6.1): its font size, the root element's, and the record of its font
/// metrics for `ex` / `ch` / `cap` / `ic` / `lh` and the root variants (`.none` when no
/// value of the document has such a unit: `StyleComputer.fontBasis`).
pub const FontBasis = struct {
    font_size: f32,
    root_font_size: f32,
    metrics: @import("calc.zig").MetricsRef = .none,

    pub fn of(font_size: f32, root_font_size: f32) FontBasis {
        return .{ .font_size = font_size, .root_font_size = root_font_size };
    }

    pub fn calc(b: FontBasis, c: Calc) Calc {
        return .{ .id = c.id, .font_size = b.font_size, .root_font_size = b.root_font_size, .metrics = if (c.metrics == .pending) b.metrics else c.metrics };
    }
};

pub const LengthPercentageAuto = union(enum) {
    px: f32,
    em: f32,
    /// A multiple of the root element's font size (CSS Values 4 §6.1.1).
    rem: f32,
    percentage: Percentage,
    /// A math function that did not fold (CSS Values 4 §10).
    calc: Calc,
    auto,

    /// Resolve em and rem to px using the element's and the root's computed
    /// font size. After resolution, .em and .rem are unreachable.
    pub fn resolveEm(self: LengthPercentageAuto, basis: FontBasis) LengthPercentageAuto {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            .calc => |c| .{ .calc = basis.calc(c) },
            else => self,
        };
    }
};

/// The keywords of `<box-size>` (CSS Sizing 3 §3.2) that size a box by its content
/// or by its containing block.
pub const SizeKeyword = enum(u3) {
    /// A `<length-percentage>`, `auto` or `none`.
    none,
    min_content,
    max_content,
    fit_content,
    stretch,

    /// The value sizes the box by its content (§5.1): an indefinite size.
    pub fn intrinsic(self: SizeKeyword) bool {
        return switch (self) {
            .min_content, .max_content, .fit_content => true,
            .none, .stretch => false,
        };
    }
};

/// `width` / `height` and `min-width` / `min-height`: `auto | <box-size>` (CSS
/// Sizing 3 §3.1.1, §3.1.2), `<box-size> = <length-percentage [0,∞]> | stretch |
/// min-content | max-content | fit-content` (§3.2).
pub const Size = union(enum) {
    px: f32,
    em: f32,
    /// A multiple of the root element's font size (CSS Values 4 §6.1.1).
    rem: f32,
    percentage: Percentage,
    /// A math function that did not fold (CSS Values 4 §10).
    calc: Calc,
    auto,
    min_content,
    max_content,
    fit_content,
    stretch,

    pub fn resolveEm(self: Size, basis: FontBasis) Size {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            .calc => |c| .{ .calc = basis.calc(c) },
            else => self,
        };
    }

    pub fn keyword(self: Size) SizeKeyword {
        return switch (self) {
            .min_content => .min_content,
            .max_content => .max_content,
            .fit_content => .fit_content,
            .stretch => .stretch,
            else => .none,
        };
    }
};
pub const Margin = LengthPercentageAuto;
pub const Inset = LengthPercentageAuto;

pub const LengthPercentage = union(enum) {
    px: f32,
    em: f32,
    /// A multiple of the root element's font size (CSS Values 4 §6.1.1).
    rem: f32,
    percentage: Percentage,
    /// A math function that did not fold (CSS Values 4 §10).
    calc: Calc,

    pub fn resolveEm(self: LengthPercentage, basis: FontBasis) LengthPercentage {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            .calc => |c| .{ .calc = basis.calc(c) },
            else => self,
        };
    }
};

/// `min-width` / `min-height`: `auto` is the automatic minimum size (CSS Sizing 3
/// §3.2.1): zero, except where a layout mode gives it a meaning (a box with a preferred
/// aspect ratio, CSS Sizing 4 §4.3).
pub const MinSize = Size;
pub const Padding = LengthPercentage;

pub const MaxSize = union(enum) {
    px: f32,
    em: f32,
    /// A multiple of the root element's font size (CSS Values 4 §6.1.1).
    rem: f32,
    percentage: Percentage,
    /// A math function that did not fold (CSS Values 4 §10).
    calc: Calc,
    none,
    min_content,
    max_content,
    fit_content,
    stretch,

    pub fn resolveEm(self: MaxSize, basis: FontBasis) MaxSize {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            .calc => |c| .{ .calc = basis.calc(c) },
            else => self,
        };
    }

    pub fn keyword(self: MaxSize) SizeKeyword {
        return switch (self) {
            .min_content => .min_content,
            .max_content => .max_content,
            .fit_content => .fit_content,
            .stretch => .stretch,
            else => .none,
        };
    }
};

pub const BorderWidth = union(enum) {
    px: f32,
    /// Font-relative lengths (CSS Values 4 §6.1), resolved to px for the computed value.
    em: f32,
    rem: f32,
    /// A math function that did not fold to one unit (`calc(1em + 2px)`, CSS Values 4
    /// §10); resolved to px with the font-relative units (`solve.resolveBorderWidth`).
    calc: Calc,
    thin,
    medium,
    thick,

    pub fn resolveEm(self: BorderWidth, basis: FontBasis) BorderWidth {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            .calc => |c| .{ .calc = basis.calc(c) },
            else => self,
        };
    }
};

/// A corner's radii (CSS Backgrounds 3 §5.1, `<length-percentage [0,∞]>{1,2}`): the
/// horizontal one, then the vertical one (the horizontal one again when one is given).
/// Percentages are of the border box's width / height; a math function is clamped to
/// zero where it is used (CSS Values 4 §10.12).
pub const BorderRadius = struct {
    x: LengthPercentage,
    y: LengthPercentage,

    pub const zero: BorderRadius = .{ .x = .{ .px = 0 }, .y = .{ .px = 0 } };

    pub fn resolveEm(self: BorderRadius, basis: FontBasis) BorderRadius {
        return .{ .x = self.x.resolveEm(basis), .y = self.y.resolveEm(basis) };
    }
};
/// CSS UI 4 §5.3 `outline-style`: `auto | <outline-line-style>` (a border style but
/// `hidden`).
pub const OutlineStyle = enum {
    none,
    auto,
    dotted,
    dashed,
    solid,
    double,
    groove,
    ridge,
    inset,
    outset,
};

/// CSS UI 4 §5.4 `outline-offset`: `<length>` (a math function of px, em and rem;
/// other units in one are rejected). Computes to px; used truncated (Chromium).
pub const OutlineOffset = union(enum) {
    px: f32,
    em: f32,
    rem: f32,
    /// A math function of px, em and rem (`calc(1px + 1em)`; Chromium takes it).
    linear: struct { px: f32 = 0, em: f32 = 0, rem: f32 = 0 },

    pub fn resolveEm(self: OutlineOffset, basis: FontBasis) OutlineOffset {
        return switch (self) {
            .px => self,
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            .linear => |l| .{ .px = l.px + l.em * basis.font_size + l.rem * basis.root_font_size },
        };
    }
};

pub const BorderStyle = enum {
    none,
    hidden,
    dotted,
    dashed,
    solid,
    double,
    groove,
    ridge,
    inset,
    outset,
};

pub const Color = union(enum) {
    rgba: u32,
    current_color,
    transparent,
    /// A color that keeps its color space in the computed value (CSS Color 4 §8–§10:
    /// `lab()`, `lch()`, `oklab()`, `oklch()`, `color()`; a `color-mix()` result),
    /// kept by the environment (`Environment.internFloatColor`).
    float: *const FloatColor,
    /// A `color-mix()` with `currentcolor` among its colors (CSS Color 5 §3): mixed
    /// where it is used, against the element's `color`.
    mix: *const ColorMix,

    pub const black = Color{ .rgba = 0xff };

    /// The color as a `color.Float`, `currentcolor` being `current`.
    pub fn toFloat(c: Color, current: zss.values.color.Float) zss.values.color.Float {
        return switch (c) {
            .rgba => |v| .fromRgba8(v),
            .transparent => .{ .space = .srgb, .c = .{ 0, 0, 0 }, .alpha = 0 },
            .current_color => current,
            .float => |f| f.color,
            .mix => |m| m.resolve(current),
        };
    }

    /// What is painted, as `0xRRGGBBAA`; `currentcolor` is `current`.
    pub fn toRgba8(c: Color, current: u32) u32 {
        return switch (c) {
            .rgba => |v| v,
            .transparent => 0,
            .current_color => current,
            .float => |f| f.rgba,
            .mix => |m| m.resolve(.fromRgba8(current)).toRgba8(),
        };
    }
};

pub const FloatColor = struct {
    color: zss.values.color.Float,
    /// `color.toRgba8()`.
    rgba: u32,
};

/// CSS Color 5 §3: the colors with their percentages normalized to sum to 1 and
/// the alpha multiplier (below 1 when the given percentages summed to less than 100%).
pub const ColorMix = struct {
    space: zss.values.color.Space,
    hue: zss.values.color.HueMethod,
    a: Color,
    pa: f32,
    b: Color,
    pb: f32,
    alpha_mult: f32,

    pub fn resolve(m: ColorMix, current: zss.values.color.Float) zss.values.color.Float {
        const out = zss.values.color.mix(m.a.toFloat(current), m.pa, m.b.toFloat(current), m.pb, m.alpha_mult, m.space, m.hue);
        // A mix in hsl / hwb is an sRGB color (CSS Color 5 §3.3: legacy spaces serialize as color(srgb …)).
        return switch (m.space) {
            .hsl, .hwb => zss.values.color.convert(out, .srgb),
            else => out,
        };
    }
};

/// A `linear-gradient()` or `repeating-linear-gradient()` (CSS Images 3 §3.1, §3.5;
/// two positions on a stop and color hints from CSS Images 4 §3.5.1). Kept by the
/// environment (`Environment.internGradient`); a value refers to it by pointer.
pub const Gradient = struct {
    pub const Horizontal = enum { none, left, right };
    pub const Vertical = enum { none, top, bottom };
    pub const Direction = union(enum) {
        /// Degrees: 0 points up, 90 to the right.
        angle: f32,
        /// `to <side-or-corner>`; never both `none`.
        to: struct { x: Horizontal, y: Vertical },
    };
    /// Along the gradient line; a percentage is a fraction of its length. A math
    /// function that did not fold keeps its node (`em` / `rem` resolved where the layer
    /// is painted or serialized; font-metric terms are rejected by the parser: the
    /// definition is interned and shared, it has no element's metrics).
    pub const Offset = union(enum) { px: f32, em: f32, rem: f32, percentage: f32, calc: Calc };
    /// A color stop, or a color hint (`color == null`, the position is set).
    pub const Stop = struct { color: ?Color, position: ?Offset };

    /// A radial gradient's ending shape and center (CSS Images 3 §3.2.1).
    pub const Radial = struct {
        pub const Shape = enum { circle, ellipse };
        pub const Extent = enum { closest_side, closest_corner, farthest_side, farthest_corner };
        pub const RadialSize = union(enum) {
            extent: Extent,
            /// The radii: a circle's are one length twice (no percentage); an ellipse's
            /// horizontal and vertical, percentages of the gradient box's width / height.
            explicit: [2]Offset,
        };
        shape: Shape,
        size: RadialSize,
        position: BackgroundPosition,

        pub const center: BackgroundPosition = .{
            .x = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
            .y = .{ .side = .center, .offset = .{ .percentage = .{ .number = 0 } } },
        };
    };

    pub const Kind = union(enum) {
        linear: Direction,
        radial: Radial,
    };

    /// A `<color-interpolation-method>` (CSS Images 4 §3.1, CSS Color 4 §13.3).
    pub const Interpolation = struct {
        space: zss.values.color.Space,
        hue: zss.values.color.HueMethod = .shorter,
    };

    repeating: bool,
    kind: Kind,
    stops: []const Stop,
    /// The one given, or null.
    interpolation: ?Interpolation = null,

    pub const to_bottom = Direction{ .to = .{ .x = .none, .y = .bottom } };

    /// Whether a stop color is an sRGB-interpolating color (CSS Color 4 §13.3): its
    /// computed value is a legacy `rgb()` / `rgba()`, or it is `currentcolor` or
    /// `transparent`.
    pub fn legacyColor(c: Color) bool {
        return switch (c) {
            .rgba, .transparent, .current_color => true,
            .float, .mix => false,
        };
    }

    /// The space the gradient interpolates in and its hue method: the given one, else
    /// sRGB when every stop color is sRGB-interpolating, else Oklab (CSS Images 4
    /// §3.5.2, CSS Color 4 §13.3; Chromium decides for the whole gradient, measured: one
    /// `oklch()` stop turns its red-to-blue span into Oklab).
    pub fn interpolationOf(g: Gradient) Interpolation {
        if (g.interpolation) |i| return i;
        return .{ .space = g.defaultSpace() };
    }

    pub fn defaultSpace(g: Gradient) zss.values.color.Space {
        for (g.stops) |stop| if (stop.color) |c| if (!legacyColor(c)) return .oklab;
        return .srgb;
    }
};

pub const BackgroundImage = union(enum) {
    image: zss.Images.Handle,
    url: zss.Environment.UrlId,
    gradient: *const Gradient,
    none,
};

pub const BackgroundRepeat = struct {
    pub const Style = enum { repeat, no_repeat, space, round };

    x: Style = .repeat,
    y: Style = .repeat,
};

pub const BackgroundAttachment = enum {
    scroll,
    fixed,
    local,
};

pub const BackgroundPosition = struct {
    pub const Side = enum { start, end, center };
    /// A <length-percentage>: font-relative lengths and math functions are kept
    /// and resolved for the element where the layer is laid out (CSS Values 4 §6.1).
    pub const Offset = union(enum) {
        px: f32,
        em: f32,
        rem: f32,
        percentage: Percentage,
        calc: Calc,
    };

    // TODO: Make this a tagged union instead
    pub const SideOffset = struct {
        /// `.start` corresponds to left (x-axis) and top (y-axis)
        /// `.end` corresponds to right (x-axis) and bottom (y-axis)
        /// `.center` corresponds to center (either axis), and will cause `offset` to be ignored during layout
        side: Side,
        offset: Offset,
    };

    x: SideOffset,
    y: SideOffset,
};

pub const BackgroundClip = enum {
    border_box,
    padding_box,
    content_box,
};

pub const BackgroundOrigin = enum {
    border_box,
    padding_box,
    content_box,
};

/// `mask-mode` (CSS Masking 1 §7.3): `<masking-mode>`.
pub const MaskMode = enum { alpha, luminance, match_source };

/// `mask-origin` (CSS Masking 1 §7.7): `<coord-box>`.
pub const MaskOrigin = enum { border_box, padding_box, content_box, fill_box, stroke_box, view_box };

/// `mask-clip` (CSS Masking 1 §7.6): `[ <coord-box> | no-clip ]`, and the legacy `text` of
/// `-webkit-mask-clip` (Chromium: the element's text as the clip; not painted here).
pub const MaskClip = enum { border_box, padding_box, content_box, fill_box, stroke_box, view_box, no_clip, text };

/// `mask-composite` (CSS Masking 1 §7.9): `<compositing-operator>`, and the Porter-Duff
/// keywords of the legacy `-webkit-mask-composite` (a value of its own in Chromium: it
/// prints as given).
pub const MaskComposite = enum {
    add,
    subtract,
    intersect,
    exclude,
    clear,
    copy,
    source_over,
    source_in,
    source_out,
    source_atop,
    destination_over,
    destination_in,
    destination_out,
    destination_atop,
    xor,
    plus_lighter,
};

pub const BackgroundSize = union(enum) {
    pub const SizeType = union(enum) {
        px: f32,
        em: f32,
        rem: f32,
        percentage: Percentage,
        calc: Calc,
        auto,
    };

    size: struct {
        width: SizeType,
        height: SizeType,
    },
    contain,
    cover,
};

pub const Font = enum {
    default,
    none,
};

pub const Opacity = f32;


/// Font-size value: px (absolute) or em (relative to parent's font-size).
/// CSS Fonts 4 §2.5 font-size. The computed value is always `.px`.
pub const FontSize = union(enum) {
    /// An absolute length (px, pt, vw, ...), already in px.
    px: f32,
    /// A multiple of the parent's font size (`em`, and `%` / 100).
    em: f32,
    /// A multiple of the root element's font size.
    rem: f32,
    /// <absolute-size>: 0 = xx-small ... 3 = medium ... 7 = xxx-large.
    keyword: u3,
    larger,
    smaller,
    /// A math function, or a length in a `calc.Metric` unit (`ex`, `ch`, `cap`, `ic`,
    /// `lh` and their root variants): resolved against the parent's font when
    /// computed (CSS Values 4 §6.1.1), percentages of the parent's font size.
    calc: FontSizeCalc,

    /// Extract the px value of a computed font size.
    pub fn px_val(self: FontSize) f32 {
        return switch (self) {
            .px => |v| v,
            else => unreachable,
        };
    }
};

pub const FontSizeCalc = struct {
    id: @import("calc.zig").Id,
    /// Derived from the parent's size as `em` is: a lone `Metric` unit, or a math
    /// function of percentages only. Any other math function gives an absolute size
    /// (Chromium measured: `calc(0.8em)` keeps its size under `font-family:
    /// monospace`, `0.8em`, `2ex` and `calc(80%)` take 13/16 of it).
    relative: bool,
};

/// What a computed font size was derived from, needed to recompute it when
/// the generic family switches to or from `monospace` (Blink's
/// FontBuilder::CheckForGenericFamilyChange; Chrome's default fixed-pitch
/// font size is 13px against 16px).
pub const FontSizeInfo = struct {
    /// 1 + the <absolute-size> keyword it came from, 0 for none.
    keyword: u4 = 4,
    /// Derived from an absolute length (directly or through `em`/`%` of
    /// an absolute size), from `rem` or from a math function that is not
    /// percentages only; such sizes never change with the family.
    absolute: bool = false,
};

/// CSS font-weight. Authors use numeric weights (300 for light, 500 for
/// medium, etc.) almost as often as the keywords. Representing it as an enum
/// of every value would bloat the type — store the numeric weight and convert
/// keywords at parse time (100=thin, 400=normal, 700=bold, 900=black, etc.).
/// The renderer still maps this to its two-font-face slab (regular/bold) using
/// a CSS-spec threshold: weight < 600 → regular, >= 600 → bold.
pub const FontWeight = enum(u16) {
    // Kept for backwards-compat with existing match arms in the codebase.
    normal = 400,
    bold = 700,
    /// Relative weights (CSS Fonts 4 §2.2), resolved against the inherited
    /// weight when the font is computed; never a computed value.
    bolder = 1001,
    lighter = 1002,
    _,

    pub fn isBold(self: FontWeight) bool {
        return @intFromEnum(self) >= 600;
    }
};

pub const FontStyle = enum {
    normal,
    italic,
    oblique,
};
/// The computed font-family: the list as specified (CSS Fonts 4 §2.1), an
/// id of its serialization interned in the Environment
/// (`Environment.internFontFamilyList`). `.initial` is the UA's standard font.
pub const FontFamilyList = enum(u32) { initial = 0, _ };

/// The families the element's text takes its glyphs from, in `font-family` order
/// (CSS Fonts 4 §5.3 cluster matching): every available family of the list (@font-face,
/// installed or generic), then the UA's standard font (`serif`) as Blink's font fallback
/// list ends; system fallback comes after (`Fonts.faceFor`) — an id of the list
/// interned in the Environment (`Environment.internFontChain`). `.initial` is the UA's
/// standard font alone.
pub const FontChain = enum(u32) { initial = 0, _ };

/// The computed value of one `animation-*` longhand (CSS Animations 1 §4): a
/// comma-separated list, held as the id of its serialization interned in the
/// Environment (`Environment.internAnimationValue`); `.initial` is the
/// property's initial value. The lists of the eight longhands are coordinated
/// by whoever runs the animations (the host), per §4.2.
pub const AnimationValue = enum(u32) { initial = 0, _ };

/// The family used for the element's text: the first available family of
/// its font-family list.
pub const FontFamily = union(enum) {
    sans_serif,
    serif,
    monospace,
    system_ui,
    /// Index into the custom font registry (populated by @font-face rules).
    custom: u8,
};

/// The custom family (an index into the custom font registry) the element's
/// font-family list names before the family it resolved to, whose font is not loaded
/// yet (`Environment.custom_fonts_pending`): the text uses the fallback until it is in,
/// and is invisible during the face's block period (CSS Fonts 4 §4.4). `none`: the
/// resolved family is the first available one.
pub const FontFamilyPending = enum(u8) { none = 255, _ };

/// CSS Text Decoration 3 §2.1 `text-decoration-line`: `none` (no bit set) or a set of
/// lines. `blink` is parsed and painted as nothing (the spec allows it).
pub const TextDecorationLine = packed struct(u8) {
    underline: bool = false,
    overline: bool = false,
    line_through: bool = false,
    blink: bool = false,
    _: u4 = 0,

    pub const none: TextDecorationLine = .{};

    pub fn isNone(self: TextDecorationLine) bool {
        return @as(u8, @bitCast(self)) == 0;
    }
    /// Whether a line is drawn (`blink` draws none).
    pub fn paints(self: TextDecorationLine) bool {
        return self.underline or self.overline or self.line_through;
    }
};

/// CSS Text Decoration 3 §2.2.
pub const TextDecorationStyle = enum { solid, double, dotted, dashed, wavy };

/// CSS Text Decoration 4 §2.5 `text-decoration-thickness`. A length computes to px
/// (`em` / `rem` resolved at computed-value time); a percentage stays, of the font
/// size of the box the line is drawn for.
pub const TextDecorationThickness = union(enum) {
    auto,
    from_font,
    px: f32,
    em: f32,
    rem: f32,
    percentage: Percentage,

    pub fn resolveEm(self: TextDecorationThickness, basis: FontBasis) TextDecorationThickness {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            else => self,
        };
    }
};

/// CSS Text Decoration 4 §2.6 `text-underline-offset` (inherited): as a thickness,
/// without `from-font`.
pub const TextUnderlineOffset = union(enum) {
    auto,
    px: f32,
    em: f32,
    rem: f32,
    percentage: Percentage,

    pub fn resolveEm(self: TextUnderlineOffset, basis: FontBasis) TextUnderlineOffset {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            else => self,
        };
    }
};

/// CSS Text Decoration 4 §2.7 `text-underline-position`:
/// `auto | [ from-font | under ] || [ left | right ]` (left / right: vertical
/// typographic modes only — kept for the computed value).
pub const TextUnderlinePosition = struct {
    position: enum(u2) { auto, from_font, under } = .auto,
    side: enum(u2) { none, left, right } = .none,
};

/// CSS Text Decoration 4 §2.9 `text-decoration-skip-ink` (`all`: not supported, as in
/// Chromium 145).
pub const TextDecorationSkipInk = enum { auto, none };

pub const TextTransform = enum {
    none,
    uppercase,
    lowercase,
    capitalize,
};

/// CSS-UI-3 §8.1 `cursor` keywords (the `url()` form is not supported;
/// a declaration using it fails to parse and is dropped).
pub const Cursor = enum {
    auto,
    default,
    none,
    context_menu,
    help,
    pointer,
    progress,
    wait,
    cell,
    crosshair,
    text,
    vertical_text,
    alias,
    copy,
    move,
    no_drop,
    not_allowed,
    grab,
    grabbing,
    e_resize,
    n_resize,
    ne_resize,
    nw_resize,
    s_resize,
    se_resize,
    sw_resize,
    w_resize,
    ew_resize,
    ns_resize,
    nesw_resize,
    nwse_resize,
    col_resize,
    row_resize,
    all_scroll,
    zoom_in,
    zoom_out,
};

pub const TextAlign = enum {
    /// The initial value (CSS-TEXT-3 §7.1): the line-start side (right in an `rtl`
    /// block container, CSS Writing Modes 4 §2.1).
    start,
    end,
    left,
    right,
    center,
    justify,
    /// Legacy values (HTML `align`, `<center>`): align inline content like
    /// left/right/center and also align block-level children whose inline
    /// margins are not auto (Blink LayoutBox::ComputeInlineDirectionMargins).
    @"-webkit-left",
    @"-webkit-right",
    @"-webkit-center",
};

/// CSS 2.1 §10.8.1 `vertical-align`.
pub const VerticalAlign = union(enum) {
    baseline,
    sub,
    super,
    text_top,
    text_bottom,
    middle,
    top,
    bottom,
    /// `-webkit-baseline-middle` (Blink, WebKit; HTML §15.4.3 maps `align=middle` /
    /// `center` of replaced elements to it): the box's vertical midpoint at the
    /// parent's baseline — `middle` without the parent's half x-height.
    baseline_middle,
    /// <length>: raise by this many px (negative lowers).
    px: f32,
    em: f32,
    /// A multiple of the root element's font size (CSS Values 4 §6.1.1).
    rem: f32,
    /// <percentage> of the element's line-height (50 = 50%).
    percentage: Percentage,
};

/// CSS UI 4 §6.2 `user-select`. Treated as inherited (see groups.zig): the used value of `auto`
/// is taken from the parent, which the consumers resolve by walking to the nearest
/// ancestor-or-self whose computed value is not `auto`.
pub const UserSelect = enum { auto, text, none, all, contain };

/// CSS UI 4 §7.2 / SVG 2 `pointer-events` (inherited). `none`: the element is never the
/// target of pointer events — hit testing passes through it. The SVG-only keywords
/// (`visiblePainted`, `all`, ...) behave as `auto` on a CSS box.
pub const PointerEvents = enum { auto, none, visible_painted, visible_fill, visible_stroke, visible, painted, fill, stroke, bounding_box, all };

pub const Visibility = enum {
    visible,
    hidden,
    collapse,
};

/// CSS border-spacing: stored as layout units (4 units = 1px).
/// CSS 2.1 §17.6 `border-collapse` (inherited).
pub const BorderCollapse = enum { separate, collapse };

/// CSS 2.1 §17.4.1 `caption-side` (inherited). CSS Tables 3 lists no other value; the
/// logical ones of CSS Logical 1 are not parsed (as Chromium).
pub const CaptionSide = enum { top, bottom };

/// CSS Writing Modes 4 §2.1 `direction: ltr | rtl` (inherited): the inline base direction.
pub const InlineDirection = enum { ltr, rtl };

/// CSS 2.1 §17.5.2 / CSS Tables 3 §3.5.1 `table-layout` (not inherited).
pub const TableLayout = enum { auto, fixed };

/// CSS Multi-column 1 §3.1 `column-width: auto | <length [0,∞]>`. Computes to an
/// absolute length, clamped at zero (`StyleComputer.computeMulticol`; a math function
/// too: computed values have no `em`, `rem` or `calc` arm).
pub const ColumnWidth = union(enum) {
    auto,
    px: f32,
    em: f32,
    rem: f32,
    calc: Calc,

    pub fn resolveEm(self: ColumnWidth, basis: FontBasis) ColumnWidth {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            .calc => |c| .{ .calc = basis.calc(c) },
            else => self,
        };
    }
};

/// CSS Multi-column 1 §3.2 `column-count: auto | <integer [1,∞]>` (a math function is
/// rounded, then clamped to the range: CSS Values 4 §10.12).
pub const ColumnCount = union(enum) {
    auto,
    integer: u31,
};

/// CSS Multi-column 1 §7 `column-fill: auto | balance` (`balance-all` is not parsed:
/// Chromium 145 rejects it; it only differs in paged media).
pub const ColumnFill = enum { balance, auto };

/// CSS Multi-column 1 §6 `column-span: none | all` (`<integer>` of level 2 not parsed,
/// as Chromium).
pub const ColumnSpan = enum { none, all };

/// CSS Fragmentation 3 §3.1 `break-before` / `break-after` (Chromium 145's values: no
/// `always`, `all`, `region`, `avoid-region`).
pub const BreakBetween = enum { auto, avoid, avoid_page, page, left, right, recto, verso, avoid_column, column };

/// CSS Fragmentation 3 §3.2 `break-inside` (no `avoid-region`, as Chromium 145).
pub const BreakInside = enum { auto, avoid, avoid_page, avoid_column };

/// CSS Fragmentation 3 §3.3 `orphans` / `widows`: `<integer [1,∞]>` (inherited).
pub const LineCount = u31;

/// CSS 2.1 §17.6.1 `border-spacing: <length> <length>?` — horizontal, then
/// vertical (one value sets both). Layout units.
/// Specified: lengths as written; computed (StyleComputer.computeFont): px.
pub const BorderSpacing = struct {
    h: Length,
    v: Length,

    /// The computed spacing in layout units (Blink LayoutUnit: truncated).
    pub fn units(self: BorderSpacing) [2]@import("../zss.zig").math.Unit {
        const upp: f32 = @floatFromInt(@import("../zss.zig").math.units_per_pixel);
        return .{
            @import("../zss.zig").math.unitsFromFloat(self.h.px * upp),
            @import("../zss.zig").math.unitsFromFloat(self.v.px * upp),
        };
    }
};

/// line-height (CSS 2.1 §10.8.1, CSS Inline 3).
pub const LineHeight = union(enum) {
    normal,
    /// A multiple of the element's font size; inherits as the number.
    number: f32,
    /// An absolute length, in CSS px (kept unrounded, as Chrome does; layout
    /// rounds it to layout units).
    length: f32,
    /// An `em` length or a percentage, as a multiple of the element's own
    /// font size. Specified only: computed to a `length`
    /// (StyleComputer.computeFont), so descendants inherit the length.
    em: f32,
    /// A `rem` length, as a multiple of the root element's font size.
    /// Specified only, like `em`.
    rem: f32,
    /// A math function over px, the element's font size (`em`, percentages)
    /// and the root's (`rem`). Specified only, like `em`.
    mixed: struct { px: f32, em: f32, rem: f32 },
};

/// `letter-spacing` / `word-spacing` (CSS Text 3 §7.1, §7.2; percentages: CSS
/// Text 4 §9, relative to the font size of the text they space).
pub const Spacing = union(enum) {
    /// No additional spacing; computes to zero (`length` 0).
    normal,
    /// The computed value: px plus a percentage of the spaced text's font size
    /// (the number as written: 10 for `10%`). A percentage stays one, so a
    /// descendant with another font size resolves it against its own
    /// (Chromium, measured: `10%` and `calc(10% + 1px)` are inherited as such).
    length: struct { px: f32, percentage: f32 = 0 },
    /// Specified only: font-relative terms, computed to `length` at the element
    /// (StyleComputer.computeFont; an em length is inherited as px).
    linear: struct { px: f32 = 0, em: f32 = 0, rem: f32 = 0, percentage: f32 = 0 },

    /// The spacing in CSS px for text of `font_size_px` (a computed value).
    pub fn px(spacing: Spacing, font_size_px: f32) f32 {
        return switch (spacing) {
            .normal => 0,
            .length => |l| l.px + l.percentage / 100.0 * font_size_px,
            .linear => unreachable,
        };
    }
};

/// `text-indent` (CSS Text 3 §8.1): `<length-percentage>`. Not done: the `hanging` and
/// `each-line` keywords — a declaration with either is invalid (as in Chromium, which
/// does not parse them).
pub const TextIndent = union(enum) {
    /// The computed value: px plus a percentage of the block container's own inline
    /// size (the number as written: 10 for `10%`).
    length: struct { px: f32, percentage: f32 = 0 },
    /// Specified only: font-relative terms, computed to `length` at the element
    /// (StyleComputer.computeFont; an em length is inherited as px).
    linear: struct { px: f32 = 0, em: f32 = 0, rem: f32 = 0, percentage: f32 = 0 },

    /// The indent in layout units for a block container `inline_size` wide; a
    /// percentage is 0 for intrinsic sizes (pass null). Truncated to a layout unit,
    /// as Blink's `LayoutUnit(float)` (measured: 50% of 139.640625 px is 69.8125).
    pub fn units(indent: TextIndent, inline_size: ?zss.math.Unit) zss.math.Unit {
        const l = switch (indent) {
            .length => |l| l,
            .linear => unreachable,
        };
        const base: f32 = if (inline_size) |w| @floatFromInt(w) else 0;
        const px_units: f32 = l.px * zss.math.units_per_pixel;
        return @intFromFloat(@trunc(std.math.clamp(px_units + l.percentage / 100.0 * base, -1e9, 1e9)));
    }
};

/// CSS content property for generated content (::before/::after).
/// Drives box generation in insertPseudoElement: .normal/.none suppress generation,
/// .empty_string creates a leaf block (clearfix), .string creates an IFC with shaped text.
pub const Content = union(enum) {
    /// Default: no generated content (for real elements)
    normal,
    /// Explicitly suppresses generation
    none,
    /// content: '' — the clearfix pattern (empty block, typically with clear:both)
    empty_string,
    /// content: 'text' — generates an inline formatting context with shaped text.
    /// TextId indexes into Environment.texts; resolved at layout time via env.getText().
    string: @import("../zss.zig").Environment.TextId,
    /// CSS Content 3 §1.1: a list of strings, counters, `attr()` and quotes (any
    /// content but a single string), with its alternative text after `/`
    /// (interned by `Environment.internContentList`). Its text depends on the
    /// counters, the quote depth and the attributes where the box is: `zss.counters`
    /// resolves it.
    list: *const ContentList,
};

/// One item of a `content` list (CSS Content 3 §1.1; CSS Lists 3 §4.6 `counter()` /
/// `counters()`; CSS Values 5 `attr()`, its string form).
pub const ContentItem = union(enum) {
    string: @import("../zss.zig").Environment.TextId,
    /// `style` null: `none` (no text).
    counter: struct { name: CounterName, style: ?CounterStyleName },
    counters: struct { name: CounterName, separator: @import("../zss.zig").Environment.TextId, style: ?CounterStyleName },
    /// The attribute's name (ASCII-lowercased) and the fallback string (an absent
    /// attribute's text; `""` when none is given).
    attr: struct { name: @import("../zss.zig").Environment.TextId, fallback: ?@import("../zss.zig").Environment.TextId },
    open_quote,
    close_quote,
    no_open_quote,
    no_close_quote,
};

pub const ContentList = struct {
    items: []const ContentItem,
    /// The alternative text (`/ <string | counter() | attr()>+`): kept for the
    /// computed value; it is not rendered.
    alt: []const ContentItem,

    /// The text runs the list generates, as Chromium 145 makes them: one per item,
    /// adjacent strings and `attr()` together (its computed value resolves `attr()`
    /// and merges adjacent strings). Each is a text node of its own
    /// (`Environment.PseudoLink.next`), shaped and rounded on its own.
    pub fn segmentCount(list: *const ContentList) usize {
        var n: usize = 0;
        for (list.items, 0..) |item, i| {
            if (isStringLike(item) and i > 0 and isStringLike(list.items[i - 1])) continue;
            n += 1;
        }
        return n;
    }

    pub fn isStringLike(item: ContentItem) bool {
        return item == .string or item == .attr;
    }
};

/// CSS Content 3 §2.1 `quotes`: `auto` (the content language's, `zss.quotes`),
/// `none`, or pairs of strings (interned by `Environment.internQuotes`).
pub const Quotes = union(enum) {
    auto,
    none,
    pairs: *const QuotePairs,
};

pub const QuotePairs = struct { pairs: []const [2]@import("../zss.zig").Environment.TextId };
// ── CSS Transforms 1 / 2 ──────────────────────────────────────────────────────
// Every transform function but perspective() parses (Transforms 2 §12). Painting is
// flat (`transform-style: flat`, the initial value; the 3D rendering properties
// perspective, perspective-origin, transform-style and backface-visibility do not
// parse): an element's plane is flattened into its parent's, so a matrix acts on
// points (x, y, 0, 1) and only its affine part is seen. A matrix3d() whose fourth
// row (m14, m24, m34, m44) is not (0, 0, 0, 1) projects and does not parse.

/// A <transform-function> (CSS Transforms 1 §7, 2 §12), kept as its primitive (§7.2:
/// translateX(x) = translate(x, 0, 0), scaleY(y) = scale(1, y, 1), rotate(a) =
/// rotate3d(0, 0, 1, a)); skewX(a) is skew(a, 0), skewY(a) skew(0, a).
pub const TransformFunction = union(enum) {
    /// matrix() (2D, `is_2d`) or matrix3d(), column-major: m11 m12 m13 m14 m21 …
    matrix: struct { m: [16]f32, is_2d: bool },
    /// Percentages refer to the reference box (x: its width, y: its height); `z` is a
    /// <length>.
    translate: struct { x: LengthPercentage, y: LengthPercentage, z: LengthPercentage },
    scale: [3]f32,
    /// About the axis [x, y, z], degrees, clockwise when looking from the axis' end.
    rotate: struct { axis: [3]f32, angle: f32 },
    /// Degrees: [ax, ay].
    skew: [2]f32,
};

/// One `<shadow>` of `box-shadow` (CSS Backgrounds 3 §6.1): `<color>? &&
/// [<length>{2} <length [0,∞]>? <length>?] && inset?`. An omitted color is
/// `currentcolor`, omitted lengths are 0.
pub const Shadow = struct {
    color: Color,
    x: ShadowLength,
    y: ShadowLength,
    blur: ShadowLength,
    spread: ShadowLength,
    inset: bool,
};

/// A shadow's length: px + em + rem (a dimension, or a math function of them,
/// `calc(1px + 1em)`; CSS Values 4 §10), or a math function of the calc table that
/// does not fold to that sum (`min()`, `max()`, `clamp()`, a term in `ex`, `ch`,
/// `cap`, `ic`, `lh` or a root variant), evaluated against the element's font basis.
pub const ShadowLength = struct {
    px: f32 = 0,
    em: f32 = 0,
    rem: f32 = 0,
    calc: ?@import("calc.zig").Id = null,

    pub fn of(l: Length) ShadowLength {
        return switch (l) {
            .px => |v| .{ .px = v },
            .em => |v| .{ .em = v },
            .rem => |v| .{ .rem = v },
        };
    }

    /// The length in px of a value without a calc term (`calc` null).
    pub fn resolvePx(self: ShadowLength, font_size_px: f32, root_font_size_px: f32) f32 {
        return self.px + self.em * font_size_px + self.rem * root_font_size_px;
    }

    /// The length in px against the element's font basis (its computed shadow list's
    /// `basis()`).
    pub fn resolve(self: ShadowLength, table: *const @import("calc.zig").Table, basis: FontBasis) f32 {
        if (self.calc) |id| return table.eval(id, table.basisOf(basis), null) orelse 0;
        return self.resolvePx(basis.font_size, basis.root_font_size);
    }
};

/// The `<shadow>#` of a `box-shadow` value, front to back, interned by the
/// environment (`internShadowList`).
pub const ShadowList = struct {
    shadows: []const Shadow,
};

/// The `box-shadow` property. As `Transform`, the computed value keeps the font
/// sizes the list's `em` / `rem` lengths resolve against (computed value: "any
/// <length> made absolute").
pub const BoxShadow = union(enum) {
    none,
    list: struct {
        list: *const ShadowList,
        font_size: f32 = 0,
        root_font_size: f32 = 0,
        /// `pending` from the parser when a length has a font-metric unit; the
        /// element's metrics record once computed.
        metrics: @import("calc.zig").MetricsRef = .none,

        pub fn basis(l: @This()) FontBasis {
            return .{ .font_size = l.font_size, .root_font_size = l.root_font_size, .metrics = l.metrics };
        }
    },
};

/// One <filter-function> (CSS Filter Effects 1 §6.1) as computed (§6.2, Chromium
/// measured): every argument present (an omitted one is its default), an amount as a
/// number (a percentage / 100; grayscale, invert, opacity and sepia clamped to 1), the
/// hue rotation in degrees (not normalized), lengths as shadow lengths (absolute against
/// the list's font basis).
pub const FilterFunction = union(enum) {
    blur: ShadowLength,
    brightness: f32,
    contrast: f32,
    drop_shadow: DropShadow,
    grayscale: f32,
    hue_rotate: f32,
    invert: f32,
    opacity: f32,
    saturate: f32,
    sepia: f32,

    /// `drop-shadow(<color>? && <length>{2,3})`: the offsets and a standard deviation
    /// (not a blur radius); the color `currentcolor` when omitted.
    pub const DropShadow = struct { color: Color, x: ShadowLength, y: ShadowLength, std_dev: ShadowLength };
};

/// The functions of a `filter` value, in order, interned by the environment
/// (`internFilterList`).
pub const FilterList = struct {
    functions: []const FilterFunction,
};

/// `filter` (CSS Filter Effects 1 §5): `none` or a list of filter functions. As
/// `BoxShadow`, the computed value keeps the font sizes its lengths resolve against.
/// `<url>` references are not done (rejected at parse: SVG filter elements are not
/// implemented).
pub const Filter = union(enum) {
    none,
    list: struct {
        list: *const FilterList,
        font_size: f32 = 0,
        root_font_size: f32 = 0,
        metrics: @import("calc.zig").MetricsRef = .none,

        pub fn basis(l: @This()) FontBasis {
            return .{ .font_size = l.font_size, .root_font_size = l.root_font_size, .metrics = l.metrics };
        }
    },
};

/// `<paint>` (SVG 2 §13.2: `fill`, `stroke`): `none | <color> | <url> [none |
/// <color>]? | context-fill | context-stroke`. A color stays as given
/// (`currentcolor` is resolved where it is used, against the element's `color`).
pub const SvgPaint = union(enum) {
    none,
    color: Color,
    url: struct {
        url: zss.Environment.UrlId,
        fallback: Fallback = .absent,
    },
    context_fill,
    context_stroke,

    pub const Fallback = union(enum) {
        absent,
        none,
        color: Color,
    };
};

pub const FillRule = enum { nonzero, evenodd };
pub const StrokeLinecap = enum { butt, round, square };
pub const StrokeLinejoin = enum { miter, round, bevel };

/// A stroke length (SVG 2 §13.5: `stroke-width`, `stroke-dashoffset`, the entries
/// of `stroke-dasharray`): a `<length-percentage>` or a `<number>` (user units, px).
/// Lengths are px, `em` / `rem` until computed; a percentage is of the normalized
/// diagonal of the viewport (resolved by the SVG renderer).
pub const StrokeLength = union(enum) {
    px: f32,
    em: f32,
    rem: f32,
    percentage: Percentage,

    pub fn resolveEm(self: StrokeLength, basis: FontBasis) StrokeLength {
        return switch (self) {
            .em => |v| .{ .px = v * basis.font_size },
            .rem => |v| .{ .px = v * basis.root_font_size },
            else => self,
        };
    }
};

/// `stroke-dasharray` (SVG 2 §13.5.6): `none` or a list interned by the environment
/// with the font sizes its `em` / `rem` entries resolve against (as `BoxShadow`).
pub const DashArray = union(enum) {
    none,
    list: struct {
        list: *const DashList,
        font_size: f32 = 0,
        root_font_size: f32 = 0,
    },
};

pub const DashList = struct {
    values: []const StrokeLength,
};

/// `font-optical-sizing` (CSS Fonts 4 §6.11).
pub const FontOpticalSizing = enum { auto, none };

/// `font-kerning` (CSS Fonts 4 §6.4).
pub const FontKerning = enum { auto, normal, none };

/// `font-variant-ligatures` (CSS Fonts 4 §6.4): `normal` (every group `unset`), `none`,
/// or a state per group. Computed value: as specified.
pub const FontVariantLigatures = struct {
    none: bool = false,
    common: Toggle = .unset,
    discretionary: Toggle = .unset,
    historical: Toggle = .unset,
    contextual: Toggle = .unset,

    pub const Toggle = enum(u2) { unset, on, off };
    pub const normal: FontVariantLigatures = .{};

    pub fn isNormal(v: FontVariantLigatures) bool {
        return !v.none and v.common == .unset and v.discretionary == .unset and v.historical == .unset and v.contextual == .unset;
    }
};

/// `font-variant-position` (CSS Fonts 4 §6.5).
pub const FontVariantPosition = enum { normal, sub, super };

/// `font-variant-caps` (CSS Fonts 4 §6.6).
pub const FontVariantCaps = enum { normal, small_caps, all_small_caps, petite_caps, all_petite_caps, unicase, titling_caps };

/// `font-variant-numeric` (CSS Fonts 4 §6.7): `normal` is every field at its default.
pub const FontVariantNumeric = struct {
    figure: enum(u2) { normal, lining, oldstyle } = .normal,
    spacing: enum(u2) { normal, proportional, tabular } = .normal,
    fraction: enum(u2) { normal, diagonal, stacked } = .normal,
    ordinal: bool = false,
    slashed_zero: bool = false,

    pub const normal: FontVariantNumeric = .{};

    pub fn isNormal(v: FontVariantNumeric) bool {
        return v.figure == .normal and v.spacing == .normal and v.fraction == .normal and !v.ordinal and !v.slashed_zero;
    }
};

/// `font-variant-east-asian` (CSS Fonts 4 §6.10): `normal` is every field at its default.
pub const FontVariantEastAsian = struct {
    variant: enum(u3) { normal, jis78, jis83, jis90, jis04, simplified, traditional } = .normal,
    width: enum(u2) { normal, full_width, proportional_width } = .normal,
    ruby: bool = false,

    pub const normal: FontVariantEastAsian = .{};

    pub fn isNormal(v: FontVariantEastAsian) bool {
        return v.variant == .normal and v.width == .normal and !v.ruby;
    }
};

/// `font-variant-alternates` (CSS Fonts 4 §6.8): `normal`, or the functions and
/// keyword given, interned by the environment (`Environment.internAlternates`). The
/// <font-feature-value-name>s are resolved against `@font-feature-values` (§6.9) per
/// font family when text is shaped (`FontFeatureValues`).
pub const FontVariantAlternates = union(enum) {
    normal,
    list: *const Alternates,
};

pub const Alternates = struct {
    stylistic: ?[]const u8 = null,
    historical_forms: bool = false,
    styleset: []const []const u8 = &.{},
    character_variant: []const []const u8 = &.{},
    swash: ?[]const u8 = null,
    ornaments: ?[]const u8 = null,
    annotation: ?[]const u8 = null,

    /// The serialization in the grammar's order (§6.8 "Canonical order: per grammar";
    /// Chromium writes swash, ornaments and annotation before styleset). The names are
    /// identifiers as written: escaping is the CSSOM serializer's (`writeIdent`).
    pub fn write(a: Alternates, writer: anytype) !void {
        var first = true;
        const Sep = struct {
            fn sep(w: anytype, f: *bool) !void {
                if (!f.*) try w.writeByte(' ');
                f.* = false;
            }
        };
        if (a.stylistic) |n| {
            try Sep.sep(writer, &first);
            try writer.print("stylistic({s})", .{n});
        }
        if (a.historical_forms) {
            try Sep.sep(writer, &first);
            try writer.writeAll("historical-forms");
        }
        inline for (.{ .{ "styleset", a.styleset }, .{ "character-variant", a.character_variant } }) |entry| {
            if (entry[1].len != 0) {
                try Sep.sep(writer, &first);
                try writer.print("{s}(", .{entry[0]});
                for (entry[1], 0..) |n, i| {
                    if (i != 0) try writer.writeAll(", ");
                    try writer.writeAll(n);
                }
                try writer.writeByte(')');
            }
        }
        inline for (.{ .{ "swash", a.swash }, .{ "ornaments", a.ornaments }, .{ "annotation", a.annotation } }) |entry| {
            if (entry[1]) |n| {
                try Sep.sep(writer, &first);
                try writer.print("{s}({s})", .{ entry[0], n });
            }
        }
    }
};

/// `font-synthesis-small-caps` (CSS Fonts 4 §3.5).
pub const FontSynthesisSmallCaps = enum { auto, none };

/// The feature value blocks of `@font-feature-values` (CSS Fonts 4 §6.9).
pub const FeatureValueType = enum(u3) { stylistic, styleset, character_variant, swash, ornaments, annotation };

/// `font-variation-settings` (CSS Fonts 4 §6.13): `normal` or axis values, interned by
/// the environment; one entry per tag (the last given wins), sorted by tag (Chromium's
/// computed value).
pub const FontVariationSettings = union(enum) {
    normal,
    list: *const VariationList,
};

pub const VariationList = struct {
    variations: []const AxisValue,
};

pub const AxisValue = struct {
    /// The OpenType axis tag: four characters U+20–U+7E.
    tag: [4]u8,
    value: f32,
};

/// `font-feature-settings` (CSS Fonts 4 §6.12): `normal` or the features, interned by
/// the environment. The computed list has one entry per tag (the last given wins),
/// sorted by tag (Chromium's computed value).
pub const FontFeatureSettings = union(enum) {
    normal,
    list: *const FeatureList,
};

pub const FeatureList = struct {
    features: []const Feature,
};

pub const Feature = struct {
    /// The OpenType tag: four characters U+20–U+7E.
    tag: [4]u8,
    value: u32,
};

/// A <transform-list> (Transforms 1 §3), interned by the environment.
pub const TransformList = struct {
    functions: []const TransformFunction,
    /// The function each of `functions` was written as (its primitive form loses it):
    /// the computed value keeps names (Chromium: `translateY(150%)`, `skewX(10deg)`),
    /// and interpolation pairs functions by name (Transforms 1 §9).
    names: []const TransformName = &.{},
};

/// The name of a <transform-function> as written.
pub const TransformName = enum {
    matrix,
    matrix3d,
    translate,
    translate3d,
    translateX,
    translateY,
    translateZ,
    scale,
    scale3d,
    scaleX,
    scaleY,
    scaleZ,
    rotate,
    rotate3d,
    rotateX,
    rotateY,
    rotateZ,
    skew,
    skewX,
    skewY,
};

/// The `transform` property. The computed value keeps the font sizes `em` / `rem`
/// lengths in the list resolve against (Transforms 1 §3: "lengths made absolute"):
/// the element's own, recorded when the value is computed.
pub const Transform = union(enum) {
    none,
    list: struct {
        list: *const TransformList,
        font_size: f32 = 0,
        root_font_size: f32 = 0,
        /// The font metrics record of `ex`, `ch`, … in the list (`FontBasis`).
        metrics: @import("calc.zig").MetricsRef = .none,
    },
};

/// The `translate` property (Transforms 2 §5).
pub const Translate = union(enum) {
    none,
    /// `z` is a <length> (0 when not given).
    xyz: struct { x: LengthPercentage, y: LengthPercentage, z: LengthPercentage },
};

/// The `rotate` property (Transforms 2 §5).
pub const Rotate = union(enum) {
    none,
    /// About the axis [x, y, z]; [0, 0, 1] for an <angle> alone. Degrees.
    axis_angle: struct { axis: [3]f32, angle: f32 },
};

/// The `scale` property (Transforms 2 §5).
pub const Scale = union(enum) {
    none,
    xyz: [3]f32,
};

/// The `transform-origin` property (Transforms 1 §4): offsets from the top left corner
/// of the reference box, and a z offset (a <length>).
pub const TransformOrigin = struct {
    x: LengthPercentage,
    y: LengthPercentage,
    z: LengthPercentage = .{ .px = 0 },
};

/// The `object-fit` property (CSS Images 3 §5.5).
pub const ObjectFit = enum { fill, contain, cover, none, scale_down };

/// CSS Masking 1 §5.1 `<geometry-box>` (`<shape-box> | fill-box | stroke-box | view-box`).
pub const GeometryBox = enum {
    border_box,
    padding_box,
    content_box,
    margin_box,
    fill_box,
    stroke_box,
    view_box,

    pub fn name(b: GeometryBox) []const u8 {
        return switch (b) {
            .border_box => "border-box",
            .padding_box => "padding-box",
            .content_box => "content-box",
            .margin_box => "margin-box",
            .fill_box => "fill-box",
            .stroke_box => "stroke-box",
            .view_box => "view-box",
        };
    }
};

/// A `circle()` / `ellipse()` radius (CSS Shapes 1 §3.1 `<radial-size>` as Chromium takes
/// it: `closest-side | farthest-side | <length-percentage [0,∞]>`; the `-corner` keywords
/// are rejected, as Chromium rejects them).
pub const ShapeRadius = union(enum) {
    closest_side,
    farthest_side,
    length: LengthPercentage,
};

/// One segment of `path()` data (SVG 2 §9.3), made absolute: `cmd` is the upper-case
/// command letter (`M L H V C S Q T A Z`), `args` its numbers (an arc's flags as 0 / 1).
pub const PathSegment = struct {
    cmd: u8,
    args: [7]f32 = @splat(0),

    pub fn argCount(cmd: u8) usize {
        return switch (cmd) {
            'M', 'L', 'T' => 2,
            'H', 'V' => 1,
            'C' => 6,
            'S', 'Q' => 4,
            'A' => 7,
            else => 0,
        };
    }
};

/// CSS Shapes 1 §3.1 `<basic-shape>`, as computed (§3.2): `rect()` and `xywh()` are
/// `inset()`; positions keep their side keywords (Chromium serializes `at right 10px
/// bottom 20px` so). Lengths keep `em` / `rem` / math functions: they are resolved with
/// the font sizes the `ClipPath` value records.
pub const BasicShape = union(enum) {
    /// Top, right, bottom, left; the corner radii top-left, top-right, bottom-right,
    /// bottom-left (percentages of the reference box, as Blink).
    inset: struct { edges: [4]LengthPercentage, radii: [4]BorderRadius },
    /// `at` null: not given (the center, and `circle()` serializes without it).
    circle: struct { radius: ShapeRadius, at: ?BackgroundPosition },
    ellipse: struct { rx: ShapeRadius, ry: ShapeRadius, at: ?BackgroundPosition },
    polygon: struct { even_odd: bool, points: []const [2]LengthPercentage },
    path: struct { even_odd: bool, segments: []const PathSegment },
};

/// The `clip-path` property (CSS Masking 1 §5.1): `none`, a `<geometry-box>` alone, or a
/// `<basic-shape>` with its reference box (null: not given, the border box). The font
/// sizes the shape's `em` / `rem` lengths resolve against are recorded when the value is
/// computed (as `Transform`). `url()` and `shape()` are not parsed (not done).
pub const ClipPath = union(enum) {
    none,
    box: GeometryBox,
    shape: struct {
        shape: *const BasicShape,
        box: ?GeometryBox = null,
        font_size: f32 = 0,
        root_font_size: f32 = 0,
        metrics: @import("calc.zig").MetricsRef = .none,
    },
};

/// The `transform-box` property (Transforms 1 §5).
pub const TransformBox = enum { content_box, border_box, fill_box, stroke_box, view_box };
