//! Block formatting context layout with floats (CSS 2.1 §9.4.1, §9.5,
//! §8.3.1, §10.6.7).
//!
//! Box generation lays block content out bottom-up, which cannot place
//! floats: a float's position depends on where the content before it ended,
//! in the coordinates of its whole formatting context, and the line boxes
//! after it depend on the float. When a BFC root whose formatting context
//! contains floats is finished (`BoxGen.popFlowBlock`, or a relayout), this
//! pass lays the formatting context out again top-down, in the root's
//! content-box coordinates:
//!
//! - In-flow blocks get their width and inline margins (§10.3.3) and are
//!   stacked with margin collapsing done by a margin strut: a block's top
//!   margin collapses with its first child's while it has no top border or
//!   padding, a block with no content collapses through, and an auto-height
//!   block with no bottom border or padding passes its last child's bottom
//!   margin on (§8.3.1).
//! - Floats are sized shrink-to-fit when their width is auto (§10.3.5,
//!   `intrinsic.zig`) and placed by the §9.5.1 rules: no higher than an
//!   earlier float or the current position, as high as possible, then as far
//!   left (right) as possible, beside the floats still present at that
//!   height.
//! - `clear` adds clearance: the border box moves below the relevant floats
//!   and its top margin no longer collapses with the margins before it
//!   (§9.5.2).
//! - Every inline formatting context is re-split with the floats beside it
//!   (line boxes shortened, §9.5), translated to its own position. A float in
//!   inline content (a `Float` special glyph; its block is a child of the IFC
//!   container) is placed while its line is split (`inlineContent`'s placer):
//!   at the line's top when it fits beside the line's content, else below
//!   the line (`inline.zig Lines`).
//! - Block-level BFC roots (overflow other than visible, flex, grid, tables)
//!   must not overlap floats: they move down until they fit beside them,
//!   an auto width narrowing to the space left (§9.5).
//! - The root's auto height includes its floats' bottom margin edges
//!   (§10.6.7); an ordinary block's does not (§10.6.3).
//!
//! Not handled yet (documented, not approximated): `direction: rtl` and
//! writing modes; shape-outside.
const std = @import("std");
const zss = @import("../zss.zig");
const Unit = zss.math.Unit;
const Layout = zss.Layout;
const BoxTree = zss.BoxTree;
const Subtree = BoxTree.Subtree;

const flow = @import("./flow.zig");
const solve = @import("./solve.zig");
const relayout = @import("./relayout.zig");
const intrinsic = @import("./intrinsic.zig");
const inline_layout = @import("./inline.zig");
const table = @import("./table.zig");

/// A placed float's margin box, in the root's content-box coordinates.
const Exclusion = struct {
    side: flow.FloatContext.Side,
    left: Unit,
    right: Unit,
    top: Unit,
    bottom: Unit,
    /// The float's box.
    index: Subtree.Size,
};

const MarginStrut = flow.MarginStrut;

const unresolved = std.math.minInt(Unit);

/// The blocks of an IFC's floats (`Special.Kind.Float`), in content order.
const FloatGlyphs = struct {
    ifc: *const BoxTree.InlineFormattingContext,
    i: usize = 0,

    fn next(it: *FloatGlyphs) ?Subtree.Size {
        const indices = it.ifc.glyphs.items(.index);
        while (it.i + 1 < indices.len) {
            const at = it.i;
            if (indices[at] != 0) {
                it.i += 1;
                continue;
            }
            it.i += 2;
            const special = BoxTree.InlineFormattingContext.Special.decode(indices[at + 1]);
            if (special.kind == .Float) return @intCast(special.data);
        }
        return null;
    }
};

/// Lay out the formatting context of BFC root `root` (whose subtree size is
/// `skip`) at content width `content_w`. Returns the root's auto content
/// height.
pub fn layoutBfc(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, root: Subtree.Size, skip: Subtree.Size, content_w: Unit) Unit {
    const h = layoutBfcParts(layout, subtree, subtree_id, root, skip, content_w);
    return @max(h.content, h.floats);
}

/// `layoutBfc`, the bottom of the in-flow content and that of the floats apart.
pub fn layoutBfcParts(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, root: Subtree.Size, skip: Subtree.Size, content_w: Unit) struct { content: Unit, floats: Unit } {
    @import("./reuse.zig").noteLaidOutAgain(&layout.reuse_state, subtree_id, root, skip);
    const tops = layout.allocator.alloc(Unit, skip) catch return .{ .content = 0, .floats = 0 };
    defer layout.allocator.free(tops);
    @memset(tops, unresolved);
    var pass: Pass = .{ .layout = layout, .subtree = subtree, .subtree_id = subtree_id, .root = root, .tops = tops };
    defer pass.deinit();
    pass.walk(root, root + skip, 0, content_w) catch {};
    // The last child's bottom margin stays inside a BFC root.
    pass.resolve() catch {};
    var floats: Unit = 0;
    for (pass.exclusions.items) |e| floats = @max(floats, e.bottom);
    pass.writeOffsets(root, root + skip, 0);
    flow.contentOffsetsSet(subtree, root, @max(pass.y, floats));
    return .{ .content = pass.y, .floats = floats };
}

const Queued = struct { index: Subtree.Size, x0: Unit, width: Unit };

/// An IFC without visible content (§9.2.2.1): its one line is a phantom (CSS Inline 3
/// §2.3), placed beside the floats once its block offset resolves.
/// `end`: the end of the block the IFC is in (the floats in it count).
const Phantom = struct { index: Subtree.Size, ifc_id: BoxTree.InlineFormattingContext.Id, x0: Unit, width: Unit, end: Subtree.Size };

const Pass = struct {
    layout: *Layout,
    subtree: Subtree.View,
    subtree_id: Subtree.Id,
    root: Subtree.Size,
    /// Border-box top of each entry (an IFC's top), relative to the root.
    tops: []Unit,
    exclusions: std.ArrayListUnmanaged(Exclusion) = .empty,
    /// Blocks whose top margin still collapses with what follows: their
    /// border-box top is where the strut resolves.
    pending: std.ArrayListUnmanaged(Subtree.Size) = .empty,
    line_floats: std.ArrayListUnmanaged(flow.FloatContext.PlacedFloat) = .empty,
    /// Floats met while the block offset was unresolved (pending margins):
    /// they are placed where it resolves, as in Chromium.
    queued: std.ArrayListUnmanaged(Queued) = .empty,
    /// IFCs without visible content whose line is not placed yet.
    phantoms: std.ArrayListUnmanaged(Phantom) = .empty,
    /// The bottom of the last in-flow content.
    y: Unit = 0,
    strut: MarginStrut = .{},
    /// §9.5.1 rule 5: a float's top is not above an earlier float's.
    float_top: Unit = 0,
    /// The IFC whose lines are being split (`inlineContent`): its top, and its
    /// containing block's content edge and width — what its floats are placed in.
    ifc_top: Unit = 0,
    ifc_x0: Unit = 0,
    ifc_width: Unit = 0,

    fn deinit(pass: *Pass) void {
        const allocator = pass.layout.allocator;
        pass.exclusions.deinit(allocator);
        pass.pending.deinit(allocator);
        pass.line_floats.deinit(allocator);
        pass.queued.deinit(allocator);
        pass.phantoms.deinit(allocator);
    }

    fn top(pass: *Pass, index: Subtree.Size) *Unit {
        return &pass.tops[index - pass.root];
    }

    /// Content after adjoining margins: they collapse into one, and every
    /// pending block's border-box top is there.
    fn resolve(pass: *Pass) !void {
        const position = pass.y +| pass.strut.sum();
        for (pass.pending.items) |index| pass.top(index).* = position;
        pass.pending.clearRetainingCapacity();
        pass.y = position;
        pass.strut = .{};
        for (pass.queued.items) |q| try pass.placeFloat(q.index, q.x0, q.width);
        pass.queued.clearRetainingCapacity();
        pass.placePhantoms();
    }

    /// The phantom lines whose IFC's top is resolved, in the space the floats leave
    /// there: the floats met while it was unresolved are placed by then, those after
    /// it in tree order in the block it is in too, not those after that block
    /// (Chromium measured on fresh layouts: an empty line before a sibling float that
    /// fills the width is past the float; a float after the block does not move it). Not followed: the static
    /// position of an out-of-flow box on the line before a float in the same IFC moves
    /// with the line (Chromium keeps it where the float was not yet placed).
    fn placePhantoms(pass: *Pass) void {
        var kept: usize = 0;
        for (pass.phantoms.items) |ph| {
            const y = pass.top(ph.index).*;
            if (y == unresolved) {
                pass.phantoms.items[kept] = ph;
                kept += 1;
                continue;
            }
            var left = ph.x0;
            var right = ph.x0 +| ph.width;
            for (pass.exclusions.items) |e| {
                if (e.index >= ph.end or e.bottom <= y or e.top > y) continue;
                switch (e.side) {
                    .left => left = @max(left, e.right),
                    .right => right = @min(right, e.left),
                }
            }
            inline_layout.placePhantomLine(pass.layout.box_tree.ptr.getIfc(ph.ifc_id), pass.subtree, left -| ph.x0, right -| ph.x0, ph.width);
        }
        pass.phantoms.shrinkRetainingCapacity(kept);
    }

    /// The lowest bottom of the floats `clear` applies to.
    fn clearBottom(pass: *const Pass, clear: zss.values.types.Clear) ?Unit {
        var bottom: ?Unit = null;
        for (pass.exclusions.items) |e| {
            const applies = switch (clear) {
                .none => false,
                .left => e.side == .left,
                .right => e.side == .right,
                .both => true,
            };
            if (applies) bottom = @max(bottom orelse e.bottom, e.bottom);
        }
        return bottom;
    }

    const Opportunity = struct { left: Unit, right: Unit, constrained: bool };

    /// The inline space between the floats present over [y, y + height)
    /// within [x0, x0 + width).
    fn opportunity(pass: *const Pass, y: Unit, height: Unit, x0: Unit, width: Unit) Opportunity {
        var result: Opportunity = .{ .left = x0, .right = x0 +| width, .constrained = false };
        for (pass.exclusions.items) |e| {
            if (e.bottom <= y or e.top >= y +| @max(height, 1)) continue;
            switch (e.side) {
                .left => if (e.right > result.left) {
                    result.left = e.right;
                    result.constrained = true;
                },
                .right => if (e.left < result.right) {
                    result.right = e.left;
                    result.constrained = true;
                },
            }
        }
        return result;
    }

    /// The next float bottom below `y` among the floats present at `y`.
    fn nextBottom(pass: *const Pass, y: Unit) ?Unit {
        var next: ?Unit = null;
        for (pass.exclusions.items) |e| {
            if (e.bottom > y and e.top <= y) next = @min(next orelse e.bottom, e.bottom);
        }
        return next;
    }

    fn walk(pass: *Pass, container: Subtree.Size, end: Subtree.Size, x0: Unit, width: Unit) error{OutOfMemory}!void {
        const subtree = pass.subtree;
        const skips = subtree.items(.skip);
        var child = container +| 1;
        while (child < end) : (child += skips[child]) {
            if (subtree.items(.out_of_flow)[child]) continue;
            switch (subtree.items(.type)[child]) {
                .ifc_container => |ifc_id| try pass.inlineContent(child, ifc_id, x0, width, end),
                .subtree_proxy => {
                    try pass.resolve();
                    pass.top(child).* = pass.y;
                    pass.y += subtree.items(.box_offsets)[child].border_size.h;
                },
                .block => {
                    if (subtree.items(.float_side)[child] != .none) {
                        try pass.float(child, x0, width);
                    } else if (isBfcRoot(pass, child)) {
                        try pass.bfcRoot(child, x0, width);
                    } else {
                        try pass.block(child, x0, width);
                    }
                },
            }
        }
    }

    fn isBfcRoot(pass: *const Pass, index: Subtree.Size) bool {
        const subtree = pass.subtree;
        return subtree.items(.is_bfc)[index] or subtree.items(.inner_block)[index] != .flow or
            subtree.items(.overflow)[index].scrollContainer() or table.isTable(pass.layout, pass.subtree_id, index);
    }

    fn inlineContent(pass: *Pass, index: Subtree.Size, ifc_id: BoxTree.InlineFormattingContext.Id, x0: Unit, width: Unit, end: Subtree.Size) !void {
        const ifc = pass.layout.box_tree.ptr.getIfc(ifc_id);
        const bo = &pass.subtree.items(.box_offsets)[index];
        if (!ifc.has_visible_content) {
            // Inter-element white space: no line boxes (§9.2.2.1). The
            // margins around it collapse through it: its top — the static
            // position of what is in it (an empty inline box, an
            // out-of-flow box) — is where they resolve, not the position
            // before them.
            try pass.pending.append(pass.layout.allocator, index);
            try pass.phantoms.append(pass.layout.allocator, .{ .index = index, .ifc_id = ifc_id, .x0 = x0, .width = width, .end = end });
            // Its floats are placed as floats between blocks are.
            if (ifc.has_floats) {
                var it = FloatGlyphs{ .ifc = ifc };
                while (it.next()) |float_index| try pass.float(float_index, x0, width);
            }
            return;
        }
        try pass.resolve();
        const ifc_top = pass.y;
        pass.line_floats.clearRetainingCapacity();
        for (pass.exclusions.items) |e| {
            if (e.bottom <= ifc_top) continue;
            try pass.line_floats.append(pass.layout.allocator, .{
                .side = e.side,
                .x = e.left -| x0,
                .y = e.top -| ifc_top,
                .w = e.right -| e.left,
                .h = e.bottom -| e.top,
            });
        }
        pass.ifc_top = ifc_top;
        pass.ifc_x0 = x0;
        pass.ifc_width = width;
        const floats: ?flow.FloatContext = if (pass.line_floats.items.len > 0 or ifc.has_floats) .{
            .floats = &pass.line_floats,
            .placer = if (ifc.has_floats) .{
                .ctx = pass,
                .size = sizeLineFloat,
                .place = placeLineFloat,
                .mark = markLineFloats,
                .reset = resetLineFloats,
            } else null,
        } else null;
        ifc.line_boxes.clearRetainingCapacity();
        const result = inline_layout.splitIntoLineBoxes(pass.layout, pass.subtree, ifc, width, floats) catch return;
        bo.border_size = .{ .w = width, .h = result.height };
        bo.content_size = .{ .w = width, .h = result.height };
        pass.top(index).* = ifc_top;
        pass.y = ifc_top +| result.height;
    }

    /// Clearance (§9.5.2): if the border box would start above the floats
    /// `clear` applies to, it starts at their bottom, and the margins
    /// before it resolve without its top margin. Returns whether it applied.
    fn clearance(pass: *Pass, index: Subtree.Size, strut_before: MarginStrut, margin_top: Unit) !bool {
        const clear = pass.subtree.items(.clear_side)[index];
        if (clear == .none) return false;
        if (pass.queued.items.len > 0) {
            // Floats waiting for the block offset are placed first, where
            // the margins before this box resolve.
            pass.strut = strut_before;
            try pass.resolve();
            pass.strut.append(margin_top);
        }
        const bottom = pass.clearBottom(clear) orelse return false;
        if (bottom <= pass.y +| pass.strut.sum()) return false;
        pass.strut = strut_before;
        try pass.resolve();
        pass.y = @max(bottom, pass.y +| margin_top);
        pass.top(index).* = pass.y;
        return true;
    }

    fn setMargins(pass: *Pass, index: Subtree.Size, margins: [2]Unit) void {
        const m = &pass.subtree.items(.margins)[index];
        m.top = margins[0];
        m.bottom = margins[1];
        pass.subtree.items(.box_offsets)[index].border_pos.y = margins[0];
    }

    fn block(pass: *Pass, index: Subtree.Size, x0: Unit, width: Unit) !void {
        const subtree = pass.subtree;
        const bo = &subtree.items(.box_offsets)[index];
        const used = relayout.usedInlineSize(pass.layout, subtree, pass.subtree_id, index, width);
        const edges_w = bo.border_size.w -| bo.content_size.w;
        const margins = &subtree.items(.margins)[index];
        margins.left = used.margin_left;
        margins.right = used.margin_right;
        bo.border_pos.x = used.margin_left;
        bo.border_size.w = used.content_w +| edges_w;
        bo.content_size.w = used.content_w;
        subtree.items(.offset)[index].x = 0;

        const m = subtree.items(.block_margins)[index];
        pass.setMargins(index, m);
        const strut_before = pass.strut;
        pass.strut.append(m[0]);
        const edges_top = bo.content_pos.y;
        if (!try pass.clearance(index, strut_before, m[0])) {
            if (edges_top > 0) {
                try pass.resolve();
                pass.top(index).* = pass.y;
            } else {
                try pass.pending.append(pass.layout.allocator, index);
            }
        }
        if (pass.top(index).* != unresolved) pass.y = pass.top(index).* + edges_top;

        try pass.walk(index, index + subtree.items(.skip)[index], x0 + used.margin_left + bo.content_pos.x, used.content_w);

        const edges_bottom = bo.border_size.h -| bo.content_pos.y -| bo.content_size.h;
        // (A percentage height that computes to `auto` too, CSS 2.1 §10.5.)
        const height_auto = relayout.takesContentHeight(subtree.items(.intrinsic)[index]);
        const min_h = subtree.items(.min_block_size)[index];
        const max_h = subtree.items(.max_block_size)[index];
        if (pass.top(index).* == unresolved) {
            if (height_auto and edges_bottom == 0 and min_h <= 0) {
                // No content: its margins collapse through it (§8.3.1). Its
                // top is where it would be with a bottom border.
                const position = pass.y +| pass.strut.sum();
                while (pass.pending.items.len > 0 and pass.pending.items[pass.pending.items.len - 1] >= index) {
                    pass.top(pass.pending.pop().?).* = position;
                }
                setHeight(bo, 0);
                pass.strut.append(m[1]);
                return;
            }
            try pass.resolve();
        }
        const content_top = pass.top(index).* + edges_top;
        if (height_auto and edges_bottom == 0) {
            const h = pass.y -| content_top;
            if (std.math.clamp(h, min_h, @max(min_h, max_h)) == h) {
                // The last child's bottom margin collapses with this one's.
                setHeight(bo, h);
                pass.strut.append(m[1]);
                return;
            }
        }
        // Margins of self-collapsing children that adjoin this box's bottom margin but
        // stay apart from it (a `min-height`) are nowhere: no content height (as
        // `flow.autoHeight`).
        const no_content = height_auto and edges_bottom == 0 and pass.y <= content_top;
        const inner_end = if (no_content) content_top else pass.y +| pass.strut.sum();
        pass.strut = .{};
        const h = if (height_auto) std.math.clamp(inner_end -| content_top, min_h, @max(min_h, max_h)) else bo.content_size.h;
        setHeight(bo, h);
        pass.y = content_top +| h +| edges_bottom;
        pass.strut.append(m[1]);
    }

    fn setHeight(bo: *BoxTree.BoxOffsets, content_h: Unit) void {
        const bottom = bo.border_size.h -| bo.content_pos.y -| bo.content_size.h;
        bo.content_size.h = content_h;
        bo.border_size.h = bo.content_pos.y +| content_h +| bottom;
    }

    /// A block-level BFC root: its border box may not overlap floats in
    /// this formatting context (§9.5).
    fn bfcRoot(pass: *Pass, index: Subtree.Size, x0: Unit, width: Unit) !void {
        const subtree = pass.subtree;
        const m = subtree.items(.block_margins)[index];
        pass.setMargins(index, m);
        const strut_before = pass.strut;
        pass.strut.append(m[0]);
        if (!try pass.clearance(index, strut_before, m[0])) try pass.resolve();
        var y = pass.y;
        const is_table = table.isTable(pass.layout, pass.subtree_id, index);
        // An `auto` table is placed as an `auto` block: in the space beside the floats
        // if its min-content width fits there, laid out in it (its columns then size
        // in that space, and its auto margins take what they leave). Any other table
        // keeps its width, its percentage resolved against the containing block, not
        // the space beside the floats (Chromium measured).
        const auto_width = subtree.items(.intrinsic)[index].width == .auto;
        if (is_table and !auto_width) relayout.relayoutBlock(pass.layout, subtree, pass.subtree_id, index, width);
        const specified = subtree.items(.specified_margins)[index];
        const flags = subtree.items(.intrinsic)[index];
        // The inline margins that are lengths; an `auto` one is what is left.
        const margin_left: Unit = if (flags.margin_start_auto) 0 else specified[0];
        const margin_right: Unit = if (flags.margin_end_auto) 0 else specified[1];
        var left = x0;
        var beside_floats = false;
        var attempts: usize = 0;
        while (true) : (attempts +|= 1) {
            const bo = subtree.items(.box_offsets)[index];
            const opp = pass.opportunity(y, bo.border_size.h, x0, width);
            if (!opp.constrained or attempts > pass.exclusions.items.len) {
                // A table too (`relayoutBlock` reruns its algorithm): its width may
                // follow the containing block's, which the pass may have changed.
                relayout.relayoutBlock(pass.layout, subtree, pass.subtree_id, index, width);
                left = x0;
                break;
            }
            // §9.5 says only that the border box does not overlap the floats' margin
            // boxes, and leaves the placement open. As Blink (measured; WPT
            // CSS2/normal-flow/auto-margins-used-values-with-floats): the margins are
            // measured from the containing block's edges and may lie under the
            // floats, so the border box has the space between the floats that the
            // margins do not take, and §10.3.3 is solved in that space.
            const band_left = @max(opp.left, x0 +| @max(0, margin_left));
            const band_right = @min(opp.right, x0 +| width -| @max(0, margin_right));
            const available = @max(0, band_right -| band_left);
            const fits = if (auto_width)
                available >= intrinsic.blockBorderBoxSizes(pass.layout, subtree, pass.subtree_id, index).min
            else
                bo.border_size.w <= available;
            if (fits) {
                if (!is_table) {
                    relayout.relayoutBlock(pass.layout, subtree, pass.subtree_id, index, available +| margin_left +| margin_right);
                } else if (auto_width) {
                    // (Its `min-width` / `max-width` percentages: of the containing block.)
                    relayout.relayoutBlockIn(pass.layout, subtree, pass.subtree_id, index, available +| margin_left +| margin_right, width);
                } else {
                    // A table of a specified width: §10.3.3 in that space, for its
                    // auto margins (its width stays).
                    const margins = &subtree.items(.margins)[index];
                    // (`remaining` is of the space beside the floats, between the margins.)
                    const solved = solve.inlineMargins(available -| bo.border_size.w, flags.margin_start_auto, flags.margin_end_auto, 0, 0, flags.cb_rtl);
                    margins.left = margin_left +| solved[0];
                    margins.right = (available +| margin_left +| margin_right) -| margins.left -| bo.border_size.w;
                    subtree.items(.box_offsets)[index].border_pos.x = margins.left;
                }
                // The relaid box may be taller: it must still fit there.
                const again = pass.opportunity(y, subtree.items(.box_offsets)[index].border_size.h, x0, width);
                if (again.right -| again.left >= opp.right -| opp.left or again.left == opp.left and again.right == opp.right) {
                    left = band_left -| margin_left;
                    beside_floats = true;
                    break;
                }
            }
            y = pass.nextBottom(y) orelse {
                left = x0;
                break;
            };
        }
        if (beside_floats) {
            // The used value of an `auto` margin is the distance to the containing
            // block's edge, the part under the floats included.
            const bo = &subtree.items(.box_offsets)[index];
            const margins = &subtree.items(.margins)[index];
            if (flags.margin_start_auto) {
                margins.left +|= left - x0;
                bo.border_pos.x = margins.left;
                left = x0;
            }
            if (flags.margin_end_auto) margins.right = (x0 +| width) -| (left +| bo.border_pos.x +| bo.border_size.w);
        }
        subtree.items(.offset)[index].x = left - x0;
        pass.top(index).* = y;
        pass.y = y + subtree.items(.box_offsets)[index].border_size.h;
        pass.strut.append(m[1]);
    }

    fn float(pass: *Pass, index: Subtree.Size, x0: Unit, width: Unit) !void {
        if (pass.pending.items.len > 0) {
            try pass.queued.append(pass.layout.allocator, .{ .index = index, .x0 = x0, .width = width });
            return;
        }
        try pass.placeFloat(index, x0, width);
    }

    // The placer of the floats of the IFC being split (`flow.FloatContext.Placer`),
    // in its coordinates.

    fn sizeLineFloat(ctx: *anyopaque, index: Subtree.Size) Unit {
        const pass: *Pass = @ptrCast(@alignCast(ctx));
        return pass.sizeFloat(index, pass.ifc_width)[0];
    }

    fn placeLineFloat(ctx: *anyopaque, index: Subtree.Size, y: Unit) error{OutOfMemory}!void {
        const pass: *Pass = @ptrCast(@alignCast(ctx));
        try pass.positionFloat(index, pass.ifc_x0, pass.ifc_width, pass.ifc_top +| y);
        const e = pass.exclusions.items[pass.exclusions.items.len - 1];
        try pass.line_floats.append(pass.layout.allocator, .{
            .side = e.side,
            .x = e.left -| pass.ifc_x0,
            .y = e.top -| pass.ifc_top,
            .w = e.right -| e.left,
            .h = e.bottom -| e.top,
        });
    }

    fn markLineFloats(ctx: *anyopaque) flow.FloatContext.Mark {
        const pass: *Pass = @ptrCast(@alignCast(ctx));
        return .{ .floats = pass.line_floats.items.len, .exclusions = pass.exclusions.items.len, .float_top = pass.float_top };
    }

    fn resetLineFloats(ctx: *anyopaque, mark: flow.FloatContext.Mark) void {
        const pass: *Pass = @ptrCast(@alignCast(ctx));
        pass.line_floats.shrinkRetainingCapacity(mark.floats);
        pass.exclusions.shrinkRetainingCapacity(mark.exclusions);
        pass.float_top = mark.float_top;
    }

    fn placeFloat(pass: *Pass, index: Subtree.Size, x0: Unit, width: Unit) !void {
        _ = pass.sizeFloat(index, width);
        try pass.positionFloat(index, x0, width, pass.y +| pass.strut.sum());
    }

    /// §10.3.5 / §10.6.7: float `index`'s used size in a containing block of
    /// `width`. Returns its margin box's width and height.
    fn sizeFloat(pass: *Pass, index: Subtree.Size, width: Unit) [2]Unit {
        const subtree = pass.subtree;
        const specified = subtree.items(.specified_margins)[index];
        const m = subtree.items(.block_margins)[index];
        const flags = subtree.items(.intrinsic)[index];
        const margin_left: Unit = if (flags.margin_start_auto) 0 else specified[0];
        const margin_right: Unit = if (flags.margin_end_auto) 0 else specified[1];
        const available = @max(0, width -| margin_left -| margin_right);
        {
            const bo = subtree.items(.box_offsets)[index];
            const edges = bo.border_size.w -| bo.content_size.w;
            // Keywords of `min-width` / `max-width` in this space.
            @import("./sizing.zig").updateInlineLimits(pass.layout, subtree, pass.subtree_id, index, width);
            // §10.3.5: an auto width is shrink-to-fit.
            const border_w = switch (flags.width) {
                .auto => blk: {
                    const sizes = intrinsic.blockBorderBoxSizes(pass.layout, subtree, pass.subtree_id, index);
                    break :blk relayout.clampBorderInlineSize(subtree, index, @min(@max(sizes.min, available), sizes.max));
                },
                .fixed => bo.border_size.w,
                .percentage => relayout.usedInlineSize(pass.layout, subtree, pass.subtree_id, index, width).content_w + edges,
                // CSS Sizing 3 §3.2: a keyword in the space the float has;
                // `fit-content` is the shrink-to-fit width, `stretch` fills.
                .min_content, .max_content, .fit_content, .stretch => @import("./sizing.zig").borderBoxInlineSize(pass.layout, subtree, pass.subtree_id, index, width),
            };
            relayout.resizeItem(pass.layout, subtree, pass.subtree_id, index, border_w);
        }
        const bo = &subtree.items(.box_offsets)[index];
        const margins = &subtree.items(.margins)[index];
        margins.left = margin_left;
        margins.right = margin_right;
        bo.border_pos.x = margin_left;
        pass.setMargins(index, m);
        return .{ margin_left +| bo.border_size.w +| margin_right, m[0] +| bo.border_size.h +| m[1] };
    }

    /// §9.5.1 rules 4-9: float `index` (sized, `sizeFloat`) placed in the
    /// containing block [x0, x0 + width), its top no higher than `min_y`.
    fn positionFloat(pass: *Pass, index: Subtree.Size, x0: Unit, width: Unit, min_y: Unit) !void {
        const subtree = pass.subtree;
        const bo = subtree.items(.box_offsets)[index];
        const margins = subtree.items(.margins)[index];
        const m = [2]Unit{ margins.top, margins.bottom };
        const outer_w = margins.left +| bo.border_size.w +| margins.right;
        const outer_h = m[0] +| bo.border_size.h +| m[1];
        const side: flow.FloatContext.Side = if (subtree.items(.float_side)[index] == .left) .left else .right;

        var y = @max(min_y, pass.float_top);
        if (subtree.items(.clear_side)[index] != .none) {
            if (pass.clearBottom(subtree.items(.clear_side)[index])) |bottom| y = @max(y, bottom);
        }
        var opp = pass.opportunity(y, outer_h, x0, width);
        while (opp.constrained and opp.right -| opp.left < outer_w) {
            y = pass.nextBottom(y) orelse break;
            opp = pass.opportunity(y, outer_h, x0, width);
        }
        const x = switch (side) {
            .left => opp.left,
            .right => opp.right -| outer_w,
        };
        try pass.exclusions.append(pass.layout.allocator, .{ .side = side, .left = x, .right = x +| outer_w, .top = y, .bottom = y +| outer_h, .index = index });
        pass.float_top = y;
        subtree.items(.offset)[index].x = x - x0;
        pass.top(index).* = y + m[0];
    }

    /// Turn the tops into offsets relative to each parent's content box.
    fn writeOffsets(pass: *Pass, container: Subtree.Size, end: Subtree.Size, content_top: Unit) void {
        const subtree = pass.subtree;
        const skips = subtree.items(.skip);
        var child = container +| 1;
        while (child < end) : (child += skips[child]) {
            if (subtree.items(.out_of_flow)[child]) continue;
            const child_top = pass.top(child).*;
            if (child_top == unresolved) continue;
            const offset = &subtree.items(.offset)[child];
            switch (subtree.items(.type)[child]) {
                .ifc_container => |ifc_id| {
                    offset.* = .{ .x = 0, .y = child_top -| content_top };
                    // Its floats: their place is relative to the IFC's top.
                    const ifc = pass.layout.box_tree.ptr.getIfc(ifc_id);
                    if (ifc.has_floats) {
                        var it = FloatGlyphs{ .ifc = ifc };
                        while (it.next()) |float_index| {
                            const float_top = pass.top(float_index).*;
                            if (float_top == unresolved) continue;
                            subtree.items(.offset)[float_index].y = float_top -| subtree.items(.box_offsets)[float_index].border_pos.y -| child_top;
                        }
                    }
                },
                .subtree_proxy => offset.y = child_top - content_top,
                .block => {
                    const bo = subtree.items(.box_offsets)[child];
                    offset.y = child_top -| bo.border_pos.y -| content_top;
                    if (subtree.items(.float_side)[child] == .none and !pass.isBfcRoot(child)) {
                        pass.writeOffsets(child, child + skips[child], child_top + bo.content_pos.y);
                    }
                },
            }
        }
    }
};
