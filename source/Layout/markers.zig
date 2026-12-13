//! The place of an outside list marker (CSS Lists 3 §3.5 `outside`: "outside the
//! principal block box"; where exactly is left to the UA). As Blink places it
//! (`LayoutOutsideListMarker`, `UnpositionedListMarker::AddToBox`), measured: the
//! marker is a box of its own, as wide as its content (`width: max-content`, from
//! the UA rule of `zss.counters`), out of the list item's flow; its inline start is
//! the item's border box start plus Blink's start margin — a text marker ends at
//! the border box, a symbol starts (a·2/3 + 8) px before it (a: the font's ascent
//! in whole pixels; a disclosure triangle: its size + 8 px) —, and its baseline is
//! the item's first line's, found through in-flow block children. An item without
//! a line box has its marker at its content box top, and is at least as high
//! (`place` returns that height).
//!
//! A marker whose baseline lies lower in it than the first line's baseline in the
//! item's child that holds the line (its border box top; an anonymous block of
//! lines: the line's top) pushes that child and all in-flow content after it down
//! by the difference, and the item grows with it (Blink `UnpositionedListMarker::
//! AddToBox`, measured: `pseudo-restyle-probe.cjs`, `pseudo-hit-probe.cjs`); the
//! marker's descent takes no part.
//!
//! Not done (Blink, measured): in an item with floats (laid out top-down,
//! `bfc.zig`) the marker moves up instead of pushing the content; an item with no
//! in-flow content, or only inline content without a line, has a line box of its
//! strut in Blink (an empty `li` of a 40px marker is 31px tall, here the marker's
//! 24px); floats beside the item do not push the marker.

const std = @import("std");

const zss = @import("../zss.zig");
const math = zss.math;
const Unit = math.Unit;
const units_per_pixel = math.units_per_pixel;

const Layout = zss.Layout;
const BoxTree = zss.BoxTree;
const Subtree = BoxTree.Subtree;

const flex = @import("./flex.zig");
const flow = @import("./flow.zig");

/// Places the outside marker of block `index` (`skip` blocks with its
/// descendants: box generation has not written it yet; `start_edges` its inline
/// start border and padding) if it has one (its first child block, flagged
/// `marker`). Returns the content height the item needs for
/// it: the marker's height when the item has no line box, else 0.
/// `border_w`: the item's border box width. An outside marker is beside the item's
/// inline start, the right edge when the item's `direction` is `rtl` (CSS Lists 3 §3.1;
/// the marker's containing block is the item: its `cb_rtl`), mirrored.
/// `content`: the item's in-flow children as `flow.offsetChildBlocks` placed them,
/// to push down under a marker that is taller above its baseline than the first
/// line (null: the item was laid out top-down, its content stays).
pub fn place(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size, start_edges: Unit, border_w: Unit, content: ?*flow.OffsetResult) Unit {
    if (skip < 2) return 0;
    const marker = index + 1;
    if (subtree.items(.type)[marker] != .block or !subtree.items(.intrinsic)[marker].marker) return 0;
    const mbo = subtree.items(.box_offsets)[marker];
    const start = startMargin(layout, subtree, marker, mbo.border_size.w);
    const offset = &subtree.items(.offset)[marker];
    // From the border box start (Blink, measured: padding and border of the item
    // move the marker away from its text).
    offset.x = if (subtree.items(.intrinsic)[marker].cb_rtl)
        border_w -| start_edges -| start -| mbo.border_size.w
    else
        start -| start_edges;
    const marker_baseline = flex.firstBaseline(layout, subtree, marker) orelse mbo.border_size.h;
    if (firstLine(layout, subtree, index, skip)) |line| {
        var baseline = line.baseline;
        if (content) |result| {
            const push = marker_baseline -| line.in_holder;
            if (push > 0) {
                const end = index + skip;
                var child = line.holder;
                while (child < end) : (child += subtree.items(.skip)[child]) {
                    if (!subtree.items(.out_of_flow)[child]) subtree.items(.offset)[child].y +|= push;
                }
                result.auto_height +|= push;
                result.content_end +|= push;
                baseline +|= push;
            }
        }
        offset.y = baseline -| mbo.border_pos.y -| marker_baseline;
        return 0;
    }
    offset.y = 0;
    return mbo.border_size.h;
}

/// Blink's `ListMarker::InlineMarginsForOutside` start margin.
fn startMargin(layout: *Layout, subtree: Subtree.View, marker: Subtree.Size, width: Unit) Unit {
    const symbol = firstSymbol(layout, subtree, marker) orelse return 0 -| width;
    const offset: Unit = switch (symbol.shape) {
        .disclosure_open, .disclosure_closed => symbol.size,
        else => @divTrunc(symbol.ascent_px * 2, 3) * units_per_pixel,
    };
    return 0 -| offset -| 8 * units_per_pixel;
}

fn firstSymbol(layout: *Layout, subtree: Subtree.View, marker: Subtree.Size) ?BoxTree.InlineFormattingContext.Symbol {
    const end = marker + subtree.items(.skip)[marker];
    var child = marker + 1;
    while (child < end) : (child += 1) {
        switch (subtree.items(.type)[child]) {
            .ifc_container => |id| {
                const ifc = layout.box_tree.ptr.getIfc(id);
                if (ifc.symbols.items.len > 0) return ifc.symbols.items[0];
                return null;
            },
            else => {},
        }
    }
    return null;
}

const FirstLine = struct {
    /// The in-flow child of the item that holds the line.
    holder: Subtree.Size,
    /// The line's baseline from the holder's border box top.
    in_holder: Unit,
    /// The line's baseline from the item's content box top.
    baseline: Unit,
};

/// The first line of block `index`: in its first in-flow child that has one
/// (floats and out-of-flow boxes are not lines of the item).
fn firstLine(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, skip: Subtree.Size) ?FirstLine {
    const end = index + skip;
    var child = index + 1;
    while (child < end) : (child += subtree.items(.skip)[child]) {
        if (subtree.items(.out_of_flow)[child]) continue;
        if (subtree.items(.type)[child] == .block and subtree.items(.float_side)[child] != .none) continue;
        const baseline = flex.firstBaseline(layout, subtree, child) orelse continue;
        return .{
            .holder = child,
            .in_holder = baseline,
            .baseline = subtree.items(.offset)[child].y +| subtree.items(.box_offsets)[child].border_pos.y +| baseline,
        };
    }
    return null;
}
