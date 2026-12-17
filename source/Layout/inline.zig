const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

const zss = @import("../zss.zig");
const Fonts = zss.Fonts;
const NodeId = zss.Environment.NodeId;
const Unit = zss.math.Unit;
const units_per_pixel = zss.math.units_per_pixel;
const selectors = zss.selectors;

const Layout = zss.Layout;
const BoxTreeManaged = Layout.BoxTreeManaged;
const StyleComputer = Layout.StyleComputer;

const BoxGen = Layout.BoxGen;
const BlockComputedSizes = BoxGen.BlockComputedSizes;
const BlockUsedSizes = BoxGen.BlockUsedSizes;
const ContainingBlockSize = BoxGen.ContainingBlockSize;
const SizeMode = BoxGen.SizeMode;

const flow = @import("./flow.zig");
const table = @import("./table.zig");
const form_controls = @import("./form_controls.zig");
const solve = @import("./solve.zig");
const replaced = @import("./replaced.zig");
const relayout = @import("./relayout.zig");
const line_breaks = @import("./line_breaks.zig");
const ubidi = @import("./bidi.zig");
const sizing = @import("./sizing.zig");

const groups = zss.values.groups;
const ComputedValues = groups.Tag.ComputedValues;

const BoxTree = zss.BoxTree;
const BlockRef = BoxTree.BlockRef;
const BoxStyle = BoxTree.BoxStyle;
const Ifc = BoxTree.InlineFormattingContext;
const GlyphIndex = Ifc.GlyphIndex;
const GeneratedBox = BoxTree.GeneratedBox;
const Subtree = BoxTree.Subtree;

const hb = @import("harfbuzz").c;

pub const Result = struct {
    min_width: Unit,
};

pub const FontProps = struct {
    font: zss.values.types.Font,
    font_family: zss.values.types.FontFamily,
    font_size: zss.values.types.FontSize,
    font_weight: zss.values.types.FontWeight,
    font_style: zss.values.types.FontStyle,
    text_transform: zss.values.types.TextTransform,
};

pub fn beginMode(box_gen: *BoxGen, size_mode: SizeMode, containing_block_size: ContainingBlockSize) !void {
    Layout.profile.inline_modes +|= 1;
    assert(containing_block_size.width >= 0);
    if (containing_block_size.height) |h| assert(h >= 0);

    const ifc = try box_gen.pushIfc();
    // Floats shorten line boxes only once their positions are known: the
    // BFC pass (bfc.zig) re-splits this IFC when its formatting context has
    // floats.
    const parent_float_ctx: ?flow.FloatContext = null;
    try box_gen.inline_context.pushIfc(box_gen.getLayout().allocator, ifc, size_mode, containing_block_size, parent_float_ctx);

    // Set IFC font properties from the containing block's pre-read values.
    // CSS inheritance means the containing block already has correct inherited
    // font/color. Setting at creation time (not bottom-up in popFlowBlock)
    // avoids parent overwriting child IFC fonts.
    // The block container of the IFC: the block on top of the stack.
    const container_node: ?NodeId = if (box_gen.stacks.block_info.top) |block_info| block_info.node else null;
    ifc.container_node = container_node;
    ifc.first_formatted_line = if (box_gen.stacks.block_info.top) |block_info| !block_info.has_flow_child else true;
    try pushRootInlineBox(box_gen);
    if (container_node) |node| {
        const layout = box_gen.getLayout();
        const parent_index: u32 = @intCast(node.value);
        if (parent_index < layout.computer.box_gen_stage.nodes.len) {
            const bgc = layout.computer.box_gen_stage.nodes[parent_index];
            if (bgc.font) |font_specified| {
                ifc.font_family = font_specified.font_family;
                ifc.font_size = font_specified.font_size.px_val();
                ifc.visibility = font_specified.visibility;
                ifc.font_weight = font_specified.font_weight;
                ifc.font_style = font_specified.font_style;
                ifc.text_transform = font_specified.text_transform;
                ifc.overflow_wrap = font_specified.overflow_wrap;
                ifc.text_align = font_specified.text_align;
                ifc.direction = font_specified.direction;
                ifc.text_indent = font_specified.text_indent;
                ifc.text_wrap_style = font_specified.text_wrap_style;
                ifc.line_height = font_specified.line_height;
            }
            if (bgc.color) |color_specified| {
                _, const used_color = solve.colorProperty(color_specified);
                ifc.font_color = used_color;
            }
            if (bgc.box_style) |box_style| ifc.text_overflow_ellipsis = box_style.text_overflow == .ellipsis and box_style.overflow_x != .visible;
            if (ifc.text_overflow_ellipsis) if (bgc.font) |font| {
                ifc.ellipsis = ellipsisOf(layout, font);
            };
        }
    }
    // WM4 §2.4.1: an rtl container's paragraphs are at level 1.
    if (ifc.direction == .rtl) _ = try ensureBidi(box_gen.getLayout().box_tree.ptr.allocator, ifc, null);
}

/// The context's bidi state, made when it turns bidi (`Ifc.bidi`): from here on its
/// glyphs carry levels.
fn ensureBidi(allocator: Allocator, ifc: *Ifc, item: ?*const ItemAdvance) !*Ifc.Bidi {
    if (ifc.bidi) |b| return b;
    const b = try allocator.create(Ifc.Bidi);
    const text_len: u32 = @intCast(ifc.break_text.items.len);
    const para: u8 = if (ifc.direction == .rtl) 1 else 0;
    b.* = .{ .para = para, .first_glyph = @intCast(ifc.glyphs.len), .first_text = text_len, .last_strong = text_len };
    // The text before had no right-to-left character: it is at the paragraph level (an
    // ltr paragraph; an rtl one makes its state at the start), and the text item in
    // progress is of that level.
    if (ifc.glyphs.len > 0) b.item_level = para;
    if (item) |it| {
        b.item_total = it.total;
        b.item_placed = it.placed;
    }
    ifc.bidi = b;
    return b;
}

/// Give glyph slot `slot` (at or after `Bidi.first_glyph`) its level and character;
/// the slots between the last one given and it (special glyphs) get none. A slot
/// given before and dropped since (`dropTrailingCollapsibleSpace`) is overwritten.
fn bidiSetSlot(allocator: Allocator, b: *Ifc.Bidi, slot: usize, level: u8, text_at: u32) !void {
    const k = slot - b.first_glyph;
    if (b.levels.items.len > k) {
        b.levels.shrinkRetainingCapacity(k);
        b.text_at.shrinkRetainingCapacity(k);
        b.shaped.shrinkRetainingCapacity(k);
    }
    try b.levels.appendNTimes(allocator, Ifc.Bidi.none, k - b.levels.items.len);
    try b.text_at.appendNTimes(allocator, Ifc.Bidi.no_text, k - b.text_at.items.len);
    try b.shaped.appendNTimes(allocator, .{}, k - b.shaped.items.len);
    try b.levels.append(allocator, level);
    try b.text_at.append(allocator, text_at);
    try b.shaped.append(allocator, .{});
}

/// A special glyph just appended stands for the character of `break_text` at
/// `text_at` (U+FFFC of an atomic inline or a marker, the `\n` of a forced break, a
/// tab): its level comes from it.
fn bidiNoteSpecial(allocator: Allocator, ifc: *Ifc, text_at: usize) !void {
    const b = ifc.bidi orelse return;
    try bidiSetSlot(allocator, b, ifc.glyphs.len - 2, Ifc.Bidi.none, @intCast(text_at));
}

/// The levels `text` (about to be appended to the context's `break_text`) is shaped
/// with: UAX #9 on the text from the last strong character before it, then it. In
/// implicit bidi that is what the whole paragraph would give it, but for weak and
/// neutral characters at its end that text after it resolves (`finishBidi`).
fn provisionalLevels(ifc: *const Ifc, b: *const Ifc.Bidi, text: []const u8) ![]const u8 {
    const arena = shape_arena.allocator();
    const from = @max(b.last_strong, b.first_text);
    const before = ifc.break_text.items[@min(from, ifc.break_text.items.len)..];
    const both = try arena.alloc(u8, before.len + text.len);
    @memcpy(both[0..before.len], before);
    @memcpy(both[before.len..], text);
    const out = try arena.alloc(u8, both.len);
    try ubidi.levels(both, b.para, out);
    return out[before.len..];
}

/// The byte offset in `text` of its last strong character, if any.
fn lastStrong(text: []const u8) ?usize {
    var pos: usize = 0;
    var last: ?usize = null;
    while (pos < text.len) {
        const at = pos;
        const cp = decodeAt(text, &pos);
        if (ubidi.isStrong(cp)) last = at;
    }
    return last;
}

/// The context's box generation is done: resolve the levels of its whole text (UAX #9,
/// one paragraph per forced break) and give the glyphs their final levels. A character
/// shaped at a level of the other direction can only be a weak or neutral one, whose
/// glyph is the same either way — but a Bidi_Mirrored one: L4 draws the mirrored
/// glyph at an odd level, so its glyph becomes the face's glyph for the character it
/// is to show (its advance kept).
fn finishBidi(allocator: Allocator, ifc: *Ifc) !void {
    const b = ifc.bidi orelse return;
    const count = ifc.glyphs.len - b.first_glyph;
    if (b.levels.items.len > count) {
        b.levels.shrinkRetainingCapacity(count);
        b.text_at.shrinkRetainingCapacity(count);
    }
    if (b.shaped.items.len > count) b.shaped.shrinkRetainingCapacity(count);
    try b.levels.appendNTimes(allocator, Ifc.Bidi.none, count - b.levels.items.len);
    try b.text_at.appendNTimes(allocator, Ifc.Bidi.no_text, count - b.text_at.items.len);
    try b.shaped.appendNTimes(allocator, .{}, count - b.shaped.items.len);
    const text = ifc.break_text.items[@min(b.first_text, ifc.break_text.items.len)..];
    const final = try shape_arena.allocator().alloc(u8, text.len);
    try ubidi.levels(text, b.para, final);
    const indices = ifc.glyphs.items(.index);
    for (b.levels.items, b.text_at.items, 0..) |*level, at, k| {
        if (at == Ifc.Bidi.no_text or at < b.first_text or at - b.first_text >= final.len) continue;
        const resolved = final[at - b.first_text];
        const slot = b.first_glyph + k;
        if (level.* != Ifc.Bidi.none and (level.* ^ resolved) & 1 != 0 and indices[slot] != 0) {
            var pos: usize = at;
            const cp = decodeAt(ifc.break_text.items, &pos);
            if (ubidi.mirror(cp)) |m| if (fontOfGlyph(ifc, slot)) |font| {
                var glyph: hb.hb_codepoint_t = 0;
                const want: u21 = if (resolved & 1 != 0) m else cp;
                if (hb.hb_font_get_nominal_glyph(font, want, &glyph) != 0 and glyph != 0) indices[slot] = glyph;
            };
        }
        level.* = resolved;
    }
    // The text items' widths again, split at the final levels (`Bidi.shaped`).
    const metrics = ifc.glyphs.items(.metrics);
    var item: ItemAdvance = .{ .total = b.item_total, .placed = b.item_placed };
    // Text before `first_glyph` had no right-to-left character: the paragraph level.
    var item_level: u8 = if (b.first_glyph > 0) b.para else Ifc.Bidi.none;
    for (b.levels.items, b.text_at.items, b.shaped.items, 0..) |level, at, sh, k| {
        if (at == Ifc.Bidi.no_text or level == Ifc.Bidi.none) continue;
        const slot = b.first_glyph + k;
        if (indices[slot] == 0) continue;
        if (sh.item_start or (item_level != Ifc.Bidi.none and item_level != level)) item = .{};
        item_level = level;
        metrics[slot].advance = item.next(sh.advance);
    }
}

/// The face text glyph `slot` was shaped with.
fn fontOfGlyph(ifc: *const Ifc, slot: usize) ?*hb.hb_font_t {
    for (ifc.font_runs.items) |run| {
        if (slot >= run.glyph_start and slot < run.glyph_end) return run.hb_font;
    }
    return null;
}

/// UAX #9 L1-L2 for every line of a bidi context: the visual order of its entries
/// (glyph slots; a special glyph is one entry), `LineBox.visual`. An entry with no
/// character of its own (an inline box start or end, an out-of-flow or float position)
/// takes the level of the content it is next to — a box start the content after it,
/// the others the content before. L1: white space at the end of a line and before a
/// tab or forced break, and those, are at the paragraph level. A line all at level 0
/// keeps the logical order.
fn bidiVisualOrders(allocator: Allocator, ifc: *Ifc, subtree: Subtree.View) !void {
    const b = ifc.bidi orelse return;
    b.visual.clearRetainingCapacity();
    const arena = shape_arena.allocator();
    const indices = ifc.glyphs.items(.index);
    for (ifc.line_boxes.items) |*line| {
        line.visual = null;
        if (line.phantom or line.elements[1] <= b.first_glyph) continue;
        var entries: std.ArrayListUnmanaged(u32) = .{};
        var lv: std.ArrayListUnmanaged(u8) = .{};
        var i = line.elements[0];
        while (i < line.elements[1]) : (i += 1) {
            try entries.append(arena, @intCast(i));
            try lv.append(arena, if (i < b.first_glyph) 0 else b.levels.items[i - b.first_glyph]);
            if (indices[i] == 0) i += 1;
        }
        const levels = lv.items;
        // Entries without a level of their own.
        for (entries.items, 0..) |slot, k| {
            if (levels[k] != Ifc.Bidi.none) continue;
            const kind = Ifc.Special.decode(indices[slot + 1]).kind;
            levels[k] = if (kind == .BoxStart)
                nextLevel(levels, k) orelse prevLevel(levels, k) orelse b.para
            else
                prevLevel(levels, k) orelse nextLevel(levels, k) orelse b.para;
        }
        // L1.
        var k = entries.items.len;
        var trailing = true;
        while (k > 0) {
            k -= 1;
            const slot = entries.items[k];
            const is_space = indices[slot] != 0 and spaceAt(ifc, slot) != null;
            const zero_width = indices[slot] == 0 and switch (Ifc.Special.decode(indices[slot + 1]).kind) {
                .BoxStart, .BoxEnd, .OutOfFlowInline, .OutOfFlowBlock, .Float => true,
                else => false,
            };
            const separator = indices[slot] == 0 and switch (Ifc.Special.decode(indices[slot + 1]).kind) {
                .Tab, .LineBreak => true,
                else => false,
            };
            if (separator) {
                levels[k] = b.para;
                trailing = true;
                continue;
            }
            if (trailing and (is_space or zero_width)) {
                levels[k] = b.para;
                continue;
            }
            trailing = false;
        }
        var any = false;
        for (levels) |l| any = any or l != 0;
        if (!any) continue;
        const order = try arena.alloc(u32, entries.items.len);
        ubidi.visualOrder(levels, order);
        const start: u32 = @intCast(b.visual.items.len);
        for (order) |o| try b.visual.append(allocator, entries.items[o]);
        line.visual = .{ start, @intCast(b.visual.items.len) };
        try placeAtomicsVisually(ifc, line.*, subtree);
    }
}

/// Line splitting placed the line's inline-blocks and the static positions of its
/// inline-level out-of-flow boxes at their logical x; move them to their visual one
/// (`bidi.layoutLine`).
fn placeAtomicsVisually(ifc: *const Ifc, line: Ifc.LineBox, subtree: Subtree.View) !void {
    const indices = ifc.glyphs.items(.index);
    const metrics = ifc.glyphs.items(.metrics);
    var any = false;
    var i = line.elements[0];
    while (i + 1 < line.elements[1]) : (i += 1) {
        if (indices[i] != 0) continue;
        switch (Ifc.Special.decode(indices[i + 1]).kind) {
            .InlineBlock, .OutOfFlowInline => any = true,
            else => {},
        }
        i += 1;
    }
    if (!any) return;
    const arena = shape_arena.allocator();
    var l = try ubidi.layoutLine(arena, ifc, line);
    defer l.deinit(arena);
    var logical: Unit = 0;
    i = line.elements[0];
    while (i < line.elements[1]) : (i += 1) {
        if (indices[i] != 0) {
            logical +|= line.advance(i, true, metrics[i].advance);
            continue;
        }
        if (i + 1 >= line.elements[1]) break;
        const special = Ifc.Special.decode(indices[i + 1]);
        const delta = l.x[i - line.elements[0]] -| logical;
        switch (special.kind) {
            .InlineBlock, .OutOfFlowInline => subtree.items(.offset)[@as(Subtree.Size, special.data)].x +|= delta,
            else => {},
        }
        logical +|= metrics[i].advance;
        i += 1;
    }
}

fn nextLevel(levels: []const u8, k: usize) ?u8 {
    for (levels[k + 1 ..]) |l| if (l != Ifc.Bidi.none) return l;
    return null;
}

fn prevLevel(levels: []const u8, k: usize) ?u8 {
    var j = k;
    while (j > 0) {
        j -= 1;
        if (levels[j] != Ifc.Bidi.none) return levels[j];
    }
    return null;
}

/// U+2026 in `font` (the block container's): the first face of its font chain that has
/// it (CSS Fonts 4 §5.3, the system fallback last).
fn ellipsisOf(layout: *Layout, font: zss.values.groups.Tag.ComputedValues(.font)) ?Ifc.Ellipsis {
    const fonts = layout.inputs.fonts;
    const handle: Fonts.Handle = switch (font.font) {
        .default => fonts.queryFamily(font.font_family),
        .none => return null,
    };
    const chain = layout.computer.env.fontChain(font.font_chain);
    const choice = fonts.faceFor(chain, handle, font.font_weight, font.font_style, 0x2026, 0) orelse return null;
    var glyph: hb.hb_codepoint_t = 0;
    if (hb.hb_font_get_nominal_glyph(choice.hb_font, 0x2026, &glyph) == 0) return null;
    return .{ .ft_face = choice.ft_face, .glyph = glyph, .font_size = font.font_size.px_val() };
}

fn endMode(box_gen: *BoxGen) !Result {
    _ = try popInlineBox(box_gen);

    const ifc = box_gen.inline_context.ifc.top.?;
    const containing_block_width = ifc.containing_block_size.width;

    const layout = box_gen.getLayout();
    const subtree = layout.box_tree.ptr.getSubtree(box_gen.currentSubtree()).view();
    try finishBidi(layout.box_tree.ptr.allocator, ifc.ptr);
    try line_breaks.finish(layout.box_tree.ptr.allocator, ifc.ptr);
    // Ensure font is at the cascaded size before solving metrics.
    layout.inputs.fonts.setFontSize(ifc.ptr.font, ifc.ptr.font_size);
    ifcSolveMetrics(ifc.ptr, subtree, layout.inputs.fonts);
    const t_split = Layout.now();
    const line_split_result = try splitIntoLineBoxes(layout, subtree, ifc.ptr, containing_block_width, ifc.parent_float_ctx);
    Layout.profile.line_split_ns +|= Layout.now() -| t_split;
    Layout.profile.line_split_calls +|= 1;

    // CSS 2.1 §9.2.2.1: In a block container with only block-level children,
    // whitespace-only text content does not generate boxes. Detect whitespace-
    // only IFCs by checking if total glyph advance is negligible (a single
    // collapsed space). Without this, every whitespace text node between block
    // elements adds ~line-height of empty space.
    var effective_height = line_split_result.height;
    // CSS 2.1 §9.2.2.1: In a block container with only block-level children,
    // whitespace-only text content does not generate boxes. We track per-IFC
    // whether ANY visible content (non-whitespace text, an inline box, an
    // inline-block) was added; if not, the IFC contributes zero height to
    // its containing block. This replaces the older width-heuristic that
    // missed cases where the collapsed space rendered slightly wider than
    // the threshold (different fonts produce 16-100 internal-unit spaces).
    if (!ifc.has_visible_content) {
        effective_height = 0;
    }
    // Persist the flag on the IFC so flex re-layout (relayoutIfcAtWidth)
    // re-applies the same zeroing instead of resurrecting line-box height.
    ifc.ptr.has_visible_content = ifc.has_visible_content;
    // Persist the IFC's natural max-content width so consumers (e.g.
    // flow.floatContentWidth for shrink-to-fit floats) can read it without
    // re-running line splitting.
    ifc.ptr.longest_line_box_length = line_split_result.longest_line_box_length;

    box_gen.inline_context.popIfc();
    box_gen.popIfc(ifc.ptr.id, containing_block_width, effective_height);

    return .{
        .min_width = line_split_result.longest_line_box_length,
    };
}

pub const Context = struct {
    ifc: zss.Stack(struct {
        ptr: *Ifc,
        depth: Ifc.Size,
        containing_block_size: ContainingBlockSize,
        percentage_base_unit: Unit,
        font_handle: ?Fonts.Handle,
        /// CSS 2.1 §9.2.2.1: tracks whether this IFC has any non-whitespace
        /// inline content. False means the IFC is purely whitespace text and
        /// can be discarded between block-level siblings (no line boxes).
        /// Set to true the moment we see ANY non-whitespace text run, ANY
        /// inline box (which itself may contain content), or ANY inline-block.
        has_visible_content: bool,
        /// The last character of the IFC's text so far (a space at its start): the
        /// context `text-transform: capitalize` reads (text_transform.zig).
        previous_char: u21 = ' ',
        /// Snapshot of the parent block's float context, used by splitIntoLineBoxes
        /// to query per-line exclusions for floats placed before this IFC.
        /// Null when the IFC has no parent block container with float tracking.
        ///
        /// Stored by value (not pointer) because the parent's block_info stack
        /// can realloc during IFC content processing, which would dangle a
        /// pointer captured at beginMode.
        parent_float_ctx: ?flow.FloatContext,
        /// Soft wrap opportunities beside atomic inlines (CSS Text 3 §5.5: the
        /// `white-space` of the nearest common ancestor of the atomic inline and
        /// the content next to it decides): the depth in `inline_box` of the
        /// shallowest inline box since the last content, and the glyph of an
        /// atomic inline whose opportunity after it waits for the next content.
        min_depth: usize = 0,
        pending_atomic: ?u32 = null,
    }) = .init(undefined),
    inline_box: zss.Stack(InlineBox) = .init(undefined),
    /// The inline boxes a block-level box split (CSS 2.1 §9.2.1.1), whose
    /// elements are still open in the document walk: outermost first,
    /// continued in the next IFC at their level (`reopenSplitInlines`) or
    /// closed when their level ends (`closeSplitInline`).
    split: std.ArrayListUnmanaged(SplitInline) = .empty,

    const InlineBox = struct {
        index: Ifc.Size,
        skip: Ifc.Size,
        /// The element (null for the root inline box) and the `node_stack`
        /// level its children are walked at.
        node: ?NodeId = null,
        level: usize = 0,
        /// Whether its `white-space` wraps.
        wrap: bool = true,
    };

    const SplitInline = struct {
        node: NodeId,
        level: usize,
    };

    pub fn deinit(ctx: *Context, allocator: Allocator) void {
        ctx.ifc.deinit(allocator);
        ctx.inline_box.deinit(allocator);
        ctx.split.deinit(allocator);
    }

    fn pushIfc(
        ctx: *Context,
        allocator: Allocator,
        ptr: *Ifc,
        size_mode: SizeMode,
        containing_block_size: ContainingBlockSize,
        parent_float_ctx: ?flow.FloatContext,
    ) !void {
        const percentage_base_unit: Unit = switch (size_mode) {
            .normal => containing_block_size.width,
            .stf => 0,
        };
        try ctx.ifc.push(allocator, .{
            .ptr = ptr,
            .depth = 0,
            .containing_block_size = containing_block_size,
            .percentage_base_unit = percentage_base_unit,
            .font_handle = null,
            .has_visible_content = false,
            .parent_float_ctx = parent_float_ctx,
        });
    }

    fn popIfc(ctx: *Context) void {
        const ifc = ctx.ifc.pop();
        assert(ifc.depth == 0);
    }

    fn pushInlineBox(ctx: *Context, allocator: Allocator, index: Ifc.Size, wrap: bool) !void {
        try ctx.inline_box.push(allocator, .{ .index = index, .skip = 1, .wrap = wrap });
        ctx.ifc.top.?.depth += 1;
    }

    fn popInlineBox(ctx: *Context) InlineBox {
        const inline_box = ctx.inline_box.pop();
        const ifc = &ctx.ifc.top.?;
        ifc.depth -= 1;
        ifc.min_depth = @min(ifc.min_depth, ctx.boxDepth());
        return inline_box;
    }

    /// The number of inline boxes on the stack (of every IFC being built; the
    /// stack's bottom item is a placeholder, `.init(undefined)`).
    fn boxDepth(ctx: *const Context) usize {
        return ctx.inline_box.rest.items.len;
    }

    fn boxAt(ctx: *const Context, depth: usize) InlineBox {
        return if (depth == ctx.boxDepth()) ctx.inline_box.top.? else ctx.inline_box.rest.items[depth];
    }

    /// Whether the boundary between the last content and what comes now may
    /// wrap: the `white-space` of the shallowest inline box between them.
    fn boundaryWraps(ctx: *const Context) bool {
        const ifc = ctx.ifc.top.?;
        return ctx.boxAt(@max(1, ifc.min_depth)).wrap;
    }

    /// Content (text, a forced break) comes next: decide the opportunity after
    /// an atomic inline before it.
    fn noteContent(ctx: *Context, allocator: Allocator) !void {
        const ifc = &ctx.ifc.top.?;
        if (ifc.pending_atomic != null) {
            if (ctx.boundaryWraps()) try ifc.ptr.atomic_breaks.append(allocator, breakGlyph(ifc.ptr));
            ifc.pending_atomic = null;
        }
        ifc.min_depth = ctx.boxDepth();
    }

    fn accumulateSkip(ctx: *Context, skip: Ifc.Size) void {
        ctx.inline_box.top.?.skip += skip;
    }

    fn setFont(ctx: *Context, handle: Fonts.Handle) void {
        const ifc = &ctx.ifc.top.?;
        ifc.font_handle = handle;
        ifc.ptr.font = handle;
    }
};

pub fn inlineElement(box_gen: *BoxGen, node: NodeId, inner_inline: BoxStyle.InnerInline, position: BoxStyle.Position) !void {
    const ctx = &box_gen.inline_context;
    const ifc = ctx.ifc.top.?;
    const layout = box_gen.getLayout();

    switch (inner_inline) {
        .text => {
            const generated_box = GeneratedBox{ .text = ifc.ptr.id };
            try layout.box_tree.setGeneratedBox(node, generated_box);

            const font = layout.computer.getTextFont(.box_gen);
            const handle: Fonts.Handle = switch (font.font) {
                .default => layout.inputs.fonts.queryFamily(font.font_family),
                .none => .invalid,
            };
            box_gen.inline_context.setFont(handle);
            // Propagate cascaded font properties to the IFC.
            ifc.ptr.font_family = font.font_family;
            // Set IFC font_size from first text node only (block element's cascaded size).
            // Later text nodes (e.g. comhead at 8pt) must not overwrite this —
            // ifc.font_size is used for line-height and as the default rendering size.
            if (ifc.ptr.font_runs.items.len == 0) {
                ifc.ptr.font_size = font.font_size.px_val();
                ifc.ptr.line_height = font.line_height;
            }
            // Resize the FreeType face so HarfBuzz shapes at the actual font-size,
            // using the family's face for this run's weight/style (a bold run is
            // measured with the bold face — its advances differ from regular).
            layout.inputs.fonts.setFontSizeVariant(handle, font.font_weight, font.font_style, font.font_size.px_val());
            // A list marker drawn as a shape (CSS Lists 3 §2.1) has a Symbol glyph
            // in place of its text.
            if (layout.inputs.env.markerOfText(node)) |m| if (m.shape != .text) {
                try ctx.noteContent(layout.allocator);
                ctx.ifc.top.?.has_visible_content = true;
                try addSymbol(box_gen, ifc.ptr, m.shape, font, handle);
                layout.advanceNode();
                return;
            };
            if (layout.inputs.fonts.getVariant(handle, font.font_weight, font.font_style)) |hb_font| {
                // Record glyph range for this text node's font run.
                const glyph_start: u32 = @intCast(ifc.ptr.glyphs.len);
                const raw_text = layout.computer.getText();
                const text = switch (font.text_transform) {
                    .none => raw_text,
                    else => try zss.text_transform.apply(layout.allocator, raw_text, font.text_transform, ctx.ifc.top.?.previous_char),
                };
                // Blink's PreviousCharacter: `capitalize` does not start a word again
                // where the text continues one.
                if (zss.text_transform.lastCodePoint(raw_text)) |cp| ctx.ifc.top.?.previous_char = cp;
                // Track for whitespace-only IFC discard (CSS 2.1 §9.2.2.1).
                // If any character in this text run is not HTML whitespace, the
                // IFC has visible content and must not be zeroed in endMode.
                if (!ctx.ifc.top.?.has_visible_content) {
                    // Preserved white space is content (CSS Text 3 §4.1.1).
                    for (text) |ch| {
                        const visible = switch (ch) {
                            ' ', '\t' => zss.values.types.WhiteSpace.of(font).collapse == .preserve,
                            '\n' => zss.values.types.WhiteSpace.of(font).preservesBreaks(),
                            '\r', 0x0c => false,
                            else => true,
                        };
                        if (visible) {
                            ctx.ifc.top.?.has_visible_content = true;
                            break;
                        }
                    }
                }
                if (text.len > 0) try ctx.noteContent(layout.allocator);
                try ifc.ptr.text_nodes.append(layout.allocator, .{ .node = node, .glyph_start = glyph_start, .text_len = @intCast(text.len) });
                try addTextByFace(layout, ifc.ptr, ctx.inline_box.top.?.index, text, font, handle, hb_font);
            }

            layout.advanceNode();
        },
        .@"inline" => {
            // <br> is a forced line break (HTML5 §4.5.27). It computes to
            // display:inline like other phrasing content, but its layout
            // role is "end this line, start a new one" — not "open an
            // inline box, run text inside, close box". CSS doesn't have
            // a property for this; browsers wire it directly in inline
            // layout. Emit a LineBreak special glyph and skip the normal
            // inline-box machinery (br is a void element — no children,
            // no content). Without this, every `<br>` was silently
            // dropped: "a<br>b" rendered as "a b" on one line, breaking
            // herokuapp/checkbox, contact-form layouts, address blocks,
            // etc.
            if (layout.computer.env.nodeTagEql(node, "br")) {
                try box_gen.inline_context.noteContent(layout.allocator);
                try ifcAddLineBreak(layout.box_tree, ifc.ptr, node);
                ctx.ifc.top.?.has_visible_content = true;
                layout.advanceNode();
                return;
            }
            // HTML §4.5.29 / §15.3.10: `wbr` is a line break opportunity. As in Blink
            // (a U+200B ZERO WIDTH SPACE control item): a soft wrap opportunity after
            // the content before it (UAX #14 LB8), no glyph, and shaping broken there.
            if (layout.computer.env.nodeTagEql(node, "wbr")) {
                const wraps = zss.values.types.WhiteSpace.of(layout.computer.computedFont(.box_gen)).wraps();
                try ifcAddBreakOpportunity(layout.allocator, ifc.ptr, wraps);
                layout.advanceNode();
                return;
            }

            {
                const data = .{
                    // (Not applied to an inline box, CSS 2.1 §10.3.1 / §10.6.1, but
                    // computed as every element's: lengths absolute.)
                    .content_width = layout.computer.computedSizes(.box_gen, .content_width),
                    .content_height = layout.computer.computedSizes(.box_gen, .content_height),
                    .z_index = layout.computer.getSpecifiedValue(.box_gen, .z_index),
                };
                layout.computer.setComputedValue(.box_gen, .content_width, data.content_width);
                layout.computer.setComputedValue(.box_gen, .content_height, data.content_height);
                layout.computer.setComputedValue(.box_gen, .z_index, data.z_index);

                const font_specified = layout.computer.computedFont(.box_gen);
                layout.computer.setComputedValue(.box_gen, .font, font_specified);

                layout.computer.setComputedValue(.box_gen, .color, layout.computer.getSpecifiedValue(.box_gen, .color));
                layout.computer.setComputedValue(.box_gen, .border_colors, layout.computer.getSpecifiedValue(.box_gen, .border_colors));
                layout.computer.setComputedValue(.box_gen, .border_radii, layout.computer.computedBorderRadii(.box_gen));
                layout.computer.setComputedValue(.box_gen, .background_color, layout.computer.getSpecifiedValue(.box_gen, .background_color));
                layout.computer.setComputedValue(.box_gen, .background_clip, layout.computer.getSpecifiedValue(.box_gen, .background_clip));
                layout.computer.setComputedValue(.box_gen, .background, layout.computer.getSpecifiedValue(.box_gen, .background));
                layout.computer.setComputedValue(.box_gen, .insets, layout.computer.computedInsets(.box_gen));
                layout.computer.setComputedValue(.box_gen, .opacity, layout.computer.getSpecifiedValue(.box_gen, .opacity));
                layout.computer.commitNode(.box_gen);
            }

            const inline_box_index = try pushInlineBox(box_gen, node);
            const generated_box = GeneratedBox{ .inline_box = .{ .ifc_id = ifc.ptr.id, .index = inline_box_index } };
            try layout.box_tree.setGeneratedBox(node, generated_box);

            writeInlineBoxCosmetic(layout, ifc.ptr, inline_box_index, node);

            noteInlineBoxEdges(ctx, ifc.ptr.slice(), inline_box_index);
            try layout.pushNode();
            ctx.inline_box.top.?.node = node;
            ctx.inline_box.top.?.level = layout.node_stack.rest.items.len;
        },
        .block => |block_inner| switch (block_inner) {
            .flow, .flex, .grid => {
                if (block_inner == .flow) if (layout.computer.getComputedValue(.box_gen, .box_style)) |v| if (v.display == .inline_table)
                    return inlineTableElement(box_gen, node, position);
                var sizes = inlineBlockSolveSizes(&layout.computer, position, ifc.containing_block_size);
                form_controls.applyIntrinsicSizes(layout, node, &sizes);
                flow.commitZIndex(&layout.computer);

                const box_style_specified = layout.computer.getSpecifiedValue(.box_gen, .box_style);
                sizes.intrinsic.line_clamp = solve.lineClampOf(box_style_specified);
                const ib_font = layout.computer.computedFont(.box_gen);
                layout.computer.setComputedValue(.box_gen, .font, ib_font);
                layout.computer.setComputedValue(.box_gen, .color, layout.computer.getSpecifiedValue(.box_gen, .color));
                layout.computer.setComputedValue(.box_gen, .border_colors, layout.computer.getSpecifiedValue(.box_gen, .border_colors));
                layout.computer.setComputedValue(.box_gen, .border_radii, layout.computer.computedBorderRadii(.box_gen));
                layout.computer.setComputedValue(.box_gen, .background_color, layout.computer.getSpecifiedValue(.box_gen, .background_color));
                layout.computer.setComputedValue(.box_gen, .background_clip, layout.computer.getSpecifiedValue(.box_gen, .background_clip));
                layout.computer.setComputedValue(.box_gen, .background, layout.computer.getSpecifiedValue(.box_gen, .background));
                layout.computer.setComputedValue(.box_gen, .opacity, layout.computer.getSpecifiedValue(.box_gen, .opacity));
                layout.computer.commitNode(.box_gen);

                if (block_inner != .flow) {
                    // An inline-level flex or grid container (CSS Display 3
                    // §2.1): generated like a block in flow so its children
                    // are flex or grid items. An auto width is provisional
                    // (the available width) until popFlowBlock shrinks it to
                    // fit, before the container's algorithm runs.
                    const auto_width = sizes.get(.inline_size) == null;
                    const available = solve.clampSize(ifc.containing_block_size.width -|
                        (sizes.margin_inline_start_untagged +| sizes.margin_inline_end_untagged +|
                            sizes.border_inline_start +| sizes.border_inline_end +|
                            sizes.padding_inline_start +| sizes.padding_inline_end), sizes.min_inline_size, sizes.max_inline_size);
                    if (auto_width) sizes.setValue(.inline_size, available);
                    const box_style = BoxTree.BoxStyle{ .outer = .{ .block = .flow }, .position = position };
                    const ref = try box_gen.pushFlowBlock(box_style, sizes, .normal, node);
                    // An inline-block is a BFC root (CSS 2.1 §9.4.1).
                    box_gen.stacks.block_info.top.?.is_bfc = true;
                    box_gen.stacks.block_info.top.?.inline_level = true;
                    if (auto_width) box_gen.stacks.block_info.top.?.fit_content_available = available;
                    flow.setupContainer(box_gen, block_inner, box_style_specified);
                    try layout.box_tree.setGeneratedBox(node, .{ .block_ref = ref });
                    ctx.ifc.top.?.has_visible_content = true;
                    try addAtomicInline(box_gen, ref.index);
                    try layout.pushNode();
                    return box_gen.beginFlowMode(.not_root);
                }

                if (sizes.get(.inline_size)) |_| {
                    const box_style = BoxTree.BoxStyle{ .outer = .{ .block = .flow }, .position = position };
                    const ref = try box_gen.pushFlowBlock(box_style, sizes, .normal, node);
                    // An inline-block is a BFC root (CSS 2.1 §9.4.1).
                    box_gen.stacks.block_info.top.?.is_bfc = true;
                    box_gen.stacks.block_info.top.?.inline_level = true;
                    try layout.box_tree.setGeneratedBox(node, .{ .block_ref = ref });
                    // Inline-block is visible content for whitespace-only IFC discard.
                    ctx.ifc.top.?.has_visible_content = true;
                    try addAtomicInline(box_gen, ref.index);
                    try layout.pushNode();
                    return box_gen.beginFlowMode(.not_root);
                } else {
                    const available_width_unclamped = ifc.containing_block_size.width -|
                        (sizes.margin_inline_start_untagged +| sizes.margin_inline_end_untagged +|
                            sizes.border_inline_start +| sizes.border_inline_end +|
                            sizes.padding_inline_start +| sizes.padding_inline_end);
                    const available_width = solve.clampSize(available_width_unclamped, sizes.min_inline_size, sizes.max_inline_size);

                    const box_style = BoxTree.BoxStyle{ .outer = .{ .block = .flow }, .position = position };
                    const ref = try box_gen.pushFlowBlock(box_style, sizes, .{ .stf = available_width }, node);
                    // An inline-block is a BFC root (CSS 2.1 §9.4.1).
                    box_gen.stacks.block_info.top.?.is_bfc = true;
                    box_gen.stacks.block_info.top.?.stf_available = @max(0, available_width_unclamped);
                    box_gen.stacks.block_info.top.?.inline_level = true;
                    try layout.box_tree.setGeneratedBox(node, .{ .block_ref = ref });
                    // Inline-block is visible content for whitespace-only IFC discard.
                    ctx.ifc.top.?.has_visible_content = true;
                    try addAtomicInline(box_gen, ref.index);
                    try layout.pushNode();
                    // Its contents are generated as any block's, at the available
                    // width; `afterFlowMode` shrinks it to fit (CSS 2.1 §10.3.9) and
                    // lays them out again at that width.
                    return box_gen.beginFlowMode(.not_root);
                }
            },
        },
    }
}

/// An inline-level table (`display: inline-table`; CSS 2.1 §17.4, CSS Tables 3 §2.1): an
/// atomic inline whose box is the table wrapper box. It is generated as a block-level
/// table is (`table.beginTable`): sized against its containing block as a block in
/// normal flow would be, its `auto` width the space it has there, which the table
/// algorithm shrinks to the table's width (`table.layoutTable`: min(max-content,
/// available), at least the min-content width — CSS 2.1 §17.5.2.2, the shrink-to-fit
/// width of §10.3.9); `auto` margins are 0 (§10.3.9). Its baseline is its first row's
/// (`table.baseline`); the line places it as an inline-block (`inlineBlockPlacement`).
fn inlineTableElement(box_gen: *BoxGen, node: NodeId, position: BoxTree.BoxStyle.Position) !void {
    const layout = box_gen.getLayout();
    const computer = &layout.computer;
    const ctx = &box_gen.inline_context;
    const cb = ctx.ifc.top.?.containing_block_size;
    // (Solved as an item's: no over-constrained rule, `auto` margins 0, an `auto`
    // width the space the margins, borders and padding leave.)
    const sizes = flow.solveAllSizes(computer, position, .{ .normal = cb.width }, cb.height, true);
    flow.commitZIndex(computer);
    const style = table.styleOf(layout);
    computer.setComputedValue(.box_gen, .font, style.font);
    computer.setComputedValue(.box_gen, .color, computer.getSpecifiedValue(.box_gen, .color));
    computer.setComputedValue(.box_gen, .border_colors, computer.getSpecifiedValue(.box_gen, .border_colors));
    computer.setComputedValue(.box_gen, .border_radii, computer.computedBorderRadii(.box_gen));
    computer.setComputedValue(.box_gen, .background_color, computer.getSpecifiedValue(.box_gen, .background_color));
    computer.setComputedValue(.box_gen, .background_clip, computer.getSpecifiedValue(.box_gen, .background_clip));
    computer.setComputedValue(.box_gen, .background, computer.getSpecifiedValue(.box_gen, .background));
    computer.setComputedValue(.box_gen, .opacity, computer.getSpecifiedValue(.box_gen, .opacity));
    computer.commitNode(.box_gen);

    const box_style = BoxTree.BoxStyle{ .outer = .{ .block = .flow }, .position = position };
    const ref = try box_gen.pushFlowBlock(box_style, sizes, .normal, node);
    box_gen.stacks.block_info.top.?.inline_level = true;
    try table.beginTable(box_gen, node, style);
    try layout.box_tree.setGeneratedBox(node, .{ .block_ref = ref });
    ctx.ifc.top.?.has_visible_content = true;
    try addAtomicInline(box_gen, ref.index);
    try layout.pushNode();
    return box_gen.beginFlowMode(.not_root);
}

/// A block-level box inside an inline box (CSS 2.1 §9.2.1.1): the inline
/// boxes around it are broken, the IFC ends and the block becomes a
/// sibling of the IFC's container; the inline boxes are continued in the
/// IFC after the block (`reopenSplitInlines`) when their elements have
/// more inline-level content, and closed where their elements end
/// (`closeSplitInline`). A broken box has no end edge at the break and the
/// continuation no start edge (`box-decoration-break: slice`, CSS Break 3
/// §5 — as across line breaks).
pub fn blockElement(box_gen: *BoxGen) !Result {
    const ctx = &box_gen.inline_context;
    const layout = box_gen.getLayout();
    const first = ctx.split.items.len;
    while (ctx.ifc.top.?.depth > 1) {
        const open = ctx.inline_box.top.?;
        const ifc_slice = ctx.ifc.top.?.ptr.slice();
        ifc_slice.items(.inline_end)[open.index].border = 0;
        ifc_slice.items(.inline_end)[open.index].padding = 0;
        ifc_slice.items(.margins)[open.index].end = 0;
        const skip = try popInlineBox(box_gen);
        ctx.accumulateSkip(skip);
        // Innermost first here; outermost first in the list.
        try ctx.split.insert(layout.allocator, first, .{ .node = open.node.?, .level = open.level });
    }
    return try endMode(box_gen);
}

/// The level of `node_stack` whose nodes are walked now (the top).
fn currentLevel(layout: *const Layout) usize {
    return layout.node_stack.rest.items.len;
}

fn isContentsLevel(layout: *const Layout, level: usize) bool {
    for (layout.contents_levels.items) |l| if (l == level) return true;
    return false;
}

/// At a null node in block (flow or shrink-to-fit) mode: whether the level
/// that ended is a split inline box's — its element has no more children
/// after the block. Its last fragment (an empty one with the end edges, as
/// Chromium's) then goes in an IFC after the block: the caller begins
/// inline mode, `reopenSplitInlines` continues the box and the null node
/// closes it there.
pub fn splitInlineEnds(box_gen: *BoxGen) bool {
    const ctx = &box_gen.inline_context;
    const last = ctx.split.getLastOrNull() orelse return false;
    return last.level == currentLevel(box_gen.getLayout());
}

/// At the start of an IFC in block mode: the split inline boxes whose
/// elements the content about to be laid out is inside of — the innermost
/// of them has the current level (through `display: contents` levels), each
/// next one the level just outside — are continued in this IFC, outermost
/// first, without their start edges. A split inline box whose element
/// holds the block container this IFC is in stays split around it.
pub fn reopenSplitInlines(box_gen: *BoxGen) !void {
    const ctx = &box_gen.inline_context;
    const layout = box_gen.getLayout();
    const entries = ctx.split.items;
    var count: usize = 0;
    var level = currentLevel(layout);
    while (count < entries.len) {
        const entry = entries[entries.len - 1 - count];
        while (level > entry.level and isContentsLevel(layout, level)) level -|= 1;
        if (entry.level != level) break;
        count += 1;
        if (level == 0) break;
        level -|= 1;
    }
    if (count == 0) return;

    const sc = &layout.computer;
    const saved_current = sc.current;
    const saved_stage = sc.box_gen_stage.saveCurrent();
    defer {
        sc.current = saved_current;
        sc.box_gen_stage.restoreCurrent(saved_stage);
    }
    const ifc = ctx.ifc.top.?;
    for (entries[entries.len - count ..]) |entry| {
        try sc.setCurrentNode(.box_gen, entry.node);
        const index = try pushInlineBox(box_gen, entry.node);
        const ifc_slice = ifc.ptr.slice();
        ifc_slice.items(.inline_start)[index].border = 0;
        ifc_slice.items(.inline_start)[index].padding = 0;
        ifc_slice.items(.margins)[index].start = 0;
        // The element's generated box stays its first fragment's.
        writeInlineBoxCosmetic(layout, ifc.ptr, index, entry.node);
        noteInlineBoxEdges(ctx, ifc_slice, index);
        ctx.inline_box.top.?.node = entry.node;
        ctx.inline_box.top.?.level = entry.level;
    }
    ctx.split.shrinkRetainingCapacity(entries.len - count);
}

/// CSS Inline 3 §2.3: inline boxes are content only when they have
/// non-zero inline-axis margins, padding, or borders. An empty <a> wrapping
/// only an abs-positioned child must NOT set this flag — doing so gives the
/// IFC a non-zero strut that shifts subsequent floats down.
fn noteInlineBoxEdges(ctx: *Context, ifc_slice: Ifc.Slice, inline_box_index: Ifc.Size) void {
    if (ctx.ifc.top.?.has_visible_content) return;
    const s = ifc_slice.items(.inline_start)[inline_box_index];
    const e = ifc_slice.items(.inline_end)[inline_box_index];
    const m = ifc_slice.items(.margins)[inline_box_index];
    if (s.border != 0 or s.padding != 0 or
        e.border != 0 or e.padding != 0 or
        m.start != 0 or m.end != 0)
    {
        ctx.ifc.top.?.has_visible_content = true;
    }
}

pub fn nullNode(box_gen: *BoxGen) !?Result {
    const ctx = &box_gen.inline_context;
    const ifc = ctx.ifc.top.?;
    if (ifc.depth == 1) return try endMode(box_gen);
    const skip = try popInlineBox(box_gen);
    box_gen.getLayout().popNode();
    ctx.accumulateSkip(skip);
    return null;
}

pub fn afterFlowMode(box_gen: *BoxGen) void {
    // An inline-block with an `auto` width was generated at the available width
    // (`stf_available`, the width its containing block size holds).
    if (box_gen.stacks.block_info.top.?.stf_available != null) {
        box_gen.popFlowBlock(.{ .stf = box_gen.stacks.containing_block_size.top.?.width });
    } else box_gen.popFlowBlock(.normal);
    box_gen.getLayout().popNode();
}

/// An absolutely positioned element met in an inline formatting context
/// (CSS 2.1 §9.6): out of flow, so the line and the inline boxes around it
/// go on unbroken. Its block is generated as the IFC container's child, as
/// an inline-block's is, sized against its containing block like one in
/// normal flow (`flow.blockElement`); a zero-width `OutOfFlow` glyph marks
/// where it would have been, which line breaking turns into its static
/// position (§10.3.7) for `positioned.run`.
pub fn outOfFlowElement(box_gen: *BoxGen, node: NodeId, inner_block: BoxTree.BoxStyle.InnerBlock, position: BoxTree.BoxStyle.Position) !void {
    const layout = box_gen.getLayout();
    const computer = &layout.computer;
    const ifc = box_gen.inline_context.ifc.top.?;
    const containing_block_size = box_gen.absoluteContainingBlockSize(position);
    const box_style_specified = computer.getSpecifiedValue(.box_gen, .box_style);
    // A table (CSS 2.1 §17.2, §9.7: `display: table` stays `table` out of flow) is
    // laid out as one, as `table.dispatch` does in block flow; its values are read
    // while it is the current node.
    const table_style: ?table.TableStyle = blk: {
        const v = computer.getComputedValue(.box_gen, .box_style) orelse break :blk null;
        if (v.display != .table or zss.table_fixup.tableDisplayIgnored(layout.inputs.env, node)) break :blk null;
        break :blk .{ .font = computer.computedFont(.box_gen), .content_width = computer.getSpecifiedValue(.box_gen, .content_width), .table_layout = v.table_layout };
    };
    var sizes = flow.solveAllSizes(computer, position, .{ .normal = containing_block_size.width }, containing_block_size.height, false);
    form_controls.applyIntrinsicSizes(layout, node, &sizes);
    flow.commitZIndex(computer);
    computer.setComputedValue(.box_gen, .font, computer.computedFont(.box_gen));
    computer.setComputedValue(.box_gen, .color, computer.getSpecifiedValue(.box_gen, .color));
    computer.setComputedValue(.box_gen, .border_colors, computer.getSpecifiedValue(.box_gen, .border_colors));
    computer.setComputedValue(.box_gen, .border_radii, computer.computedBorderRadii(.box_gen));
    computer.setComputedValue(.box_gen, .background_color, computer.getSpecifiedValue(.box_gen, .background_color));
    computer.setComputedValue(.box_gen, .background_clip, computer.getSpecifiedValue(.box_gen, .background_clip));
    computer.setComputedValue(.box_gen, .background, computer.getSpecifiedValue(.box_gen, .background));
    computer.setComputedValue(.box_gen, .opacity, computer.getSpecifiedValue(.box_gen, .opacity));
    computer.commitNode(.box_gen);

    const box_style = BoxTree.BoxStyle{ .outer = .{ .block = inner_block }, .position = position };
    const ref = try box_gen.pushFlowBlock(box_style, sizes, .normal, node);
    flow.setupContainer(box_gen, inner_block, box_style_specified);
    try layout.box_tree.setGeneratedBox(node, .{ .block_ref = ref });
    if (table_style) |style| {
        box_gen.stacks.block_info.top.?.table_role = .table;
        try table.beginTable(box_gen, node, style);
    }
    // The hypothetical box is inline-level or block-level by the element's
    // display before it was blockified (CSS 2.1 §9.7, §10.3.7).
    const inline_level = switch (box_style_specified.display) {
        .@"inline", .inline_block, .inline_flex, .inline_grid, .inline_table => true,
        else => false,
    };
    ifc.ptr.has_out_of_flow = true;
    if (inline_level) {
        try layout.box_tree.appendSpecialGlyph(ifc.ptr, .OutOfFlowInline, ref.index);
    } else {
        try layout.box_tree.appendSpecialGlyph(ifc.ptr, .OutOfFlowBlock, ref.index);
    }
    try layout.pushNode();
    return box_gen.beginFlowMode(.not_root);
}

/// A float met in an inline formatting context (CSS 2.1 §9.5.1): it does not end
/// the line — the line goes on after it, beside it when it is placed on that line.
/// Its block is generated as the IFC container's child, as an out-of-flow box's is
/// (`flow.floatInInline`); a `Float` glyph marks where it is in the content, and
/// line breaking places it there through the formatting context (`bfc.zig`).
pub fn floatElement(box_gen: *BoxGen, node: NodeId, inner_block: BoxTree.BoxStyle.InnerBlock, position: BoxTree.BoxStyle.Position) !void {
    const layout = box_gen.getLayout();
    const ifc = box_gen.inline_context.ifc.top.?;
    const index = try flow.floatInInline(box_gen, node, inner_block, position);
    ifc.ptr.has_floats = true;
    try layout.box_tree.appendSpecialGlyph(ifc.ptr, .Float, index);
    return box_gen.beginFlowMode(.not_root);
}

pub fn afterInlineMode() noreturn {
    unreachable;
}

fn pushRootInlineBox(box_gen: *BoxGen) !void {
    const ctx = &box_gen.inline_context;
    const ifc = &ctx.ifc.top.?;
    const layout = box_gen.getLayout();

    const index = try layout.box_tree.appendInlineBox(ifc.ptr);
    setDataRootInlineBox(ifc.ptr, index);
    // The root inline box takes the containing block's font (its strut): the IFC's
    // container (in a shrink-to-fit pass the block being measured, which pushes no
    // block_info; its strut was the inline-block's font before s125).
    const block_font = (if (ifc.ptr.container_node) |node| layout.computer.committedValue(.box_gen, .font, node) else null) orelse
        if (box_gen.stacks.block_info.top) |info| layout.computer.committedValue(.box_gen, .font, info.node) else null;
    const root_font = block_font orelse layout.computer.computedFont(.box_gen);
    setInlineBoxMetrics(layout, ifc.ptr, index, root_font, .baseline, null);
    try ifcAddBoxStart(layout.box_tree, ifc.ptr, index);
    try ctx.pushInlineBox(layout.allocator, index, zss.values.types.WhiteSpace.of(root_font).wraps());
    ctx.ifc.top.?.min_depth = ctx.boxDepth();
}

/// CSS 2.1 §10.8.1: inline box `index`'s content area and layout box from its
/// own font and line-height, and where its baseline sits relative to the root
/// inline box's, from `vertical-align` against its parent inline box
/// (`parent`; null for the root). `top` / `bottom` (aligned to the line box)
/// are not supported for inline boxes and align as `baseline`.
fn setInlineBoxMetrics(layout: *Layout, ifc: *Ifc, index: Ifc.Size, font: anytype, vertical_align: zss.values.types.VerticalAlign, parent: ?Ifc.Size) void {
    const upp: f32 = @floatFromInt(units_per_pixel);
    const handle: Fonts.Handle = switch (font.font) {
        .default => layout.inputs.fonts.queryFamily(font.font_family),
        .none => .invalid,
    };
    const size = font.font_size.px_val();
    const m = layout.inputs.fonts.lineMetrics(handle, size, layout.computer.env.fontChain(font.font_chain), font.font_weight, font.font_style, .of(font));
    const ascent: Unit = zss.math.unitsFromFloat(m.ascent * upp);
    const descent: Unit = zss.math.unitsFromFloat(m.descent * upp);
    const content: Unit = ascent +| descent;
    const line_height: Unit = switch (font.line_height) {
        .normal => content +| @as(Unit, zss.math.unitsFromFloat(m.line_gap * upp)),
        // Blink: LayoutUnit(ComputedLineHeight()), a truncation.
        .number => |n| zss.math.unitsFromFloat(n * size * upp),
        .length => |px| zss.math.unitsFromFloat(px * upp),
        // Font-relative lengths are computed to lengths
        // (StyleComputer.computeFont); these are computed values.
        .em, .rem, .mixed => unreachable,
    };
    // Blink floors the half-leading above the ascent to whole pixels; the
    // descent side gets the rest.
    const half_leading = @divFloor(@divFloor(line_height -| content, 2), units_per_pixel) * units_per_pixel;
    const above = ascent +| half_leading;
    const below = line_height -| above;

    const slice = ifc.inline_boxes.slice();
    var shift: Unit = 0;
    if (parent) |p| {
        const p_shift = slice.items(.shift)[p];
        const p_em: f32 = @floatFromInt(slice.items(.em)[p]);
        const relative: Unit = switch (vertical_align) {
            .baseline, .top, .bottom => 0,
            // Blink: sub lowers by the parent's font size / 5 + 1px, super
            // raises by its font size / 3 + 1px.
            .sub => zss.math.unitsFromFloat(p_em / 5.0 + upp),
            .super => (0 -| zss.math.unitsFromFloat(p_em / 3.0 + upp)),
            // The content area's top / bottom at the parent's.
            .text_top => ascent -| slice.items(.ascent)[p],
            .text_bottom => slice.items(.descent)[p] -| descent,
            // The layout box's midpoint at the parent's baseline plus half
            // its x-height.
            .middle => -slice.items(.half_x_height)[p] -| @divFloor(below -| above, 2),
            .baseline_middle => 0 -| @divFloor(below -| above, 2),
            .px => |v| (0 -| zss.math.unitsFromFloat(v * upp)),
            .em => |v| (0 -| zss.math.unitsFromFloat(v * size * upp)),
            .rem => |v| (0 -| zss.math.unitsFromFloat(v * layout.computer.resolvedRootFontSizePx(.box_gen) * upp)),
            .percentage => |v| (0 -| solve.percentage(v, line_height)),
        };
        shift = p_shift +| relative;
    }
    slice.items(.ascent)[index] = ascent;
    slice.items(.descent)[index] = descent;
    slice.items(.above)[index] = above;
    slice.items(.below)[index] = below;
    slice.items(.shift)[index] = shift;
    slice.items(.em)[index] = zss.math.unitsFromFloat(size * upp);
    slice.items(.half_x_height)[index] = zss.math.unitsFromFloat(@round(m.x_height * upp / 2));
    slice.items(.vertical_align)[index] = vertical_align;
}

fn pushInlineBox(box_gen: *BoxGen, node: NodeId) !Ifc.Size {
    const ctx = &box_gen.inline_context;
    const ifc = &ctx.ifc.top.?;
    const layout = box_gen.getLayout();

    const index = try layout.box_tree.appendInlineBox(ifc.ptr);
    setDataInlineBox(&layout.computer, ifc.ptr.slice(), index, node, ifc.percentage_base_unit);
    var wrap = true;
    if (layout.computer.committedValue(.box_gen, .font, node)) |font| {
        const box_style = layout.computer.committedValue(.box_gen, .box_style, node);
        setInlineBoxMetrics(layout, ifc.ptr, index, font, if (box_style) |b| b.vertical_align else .baseline, ctx.inline_box.top.?.index);
        wrap = zss.values.types.WhiteSpace.of(font).wraps();
    }
    try ifcAddBoxStart(layout.box_tree, ifc.ptr, index);
    try ctx.pushInlineBox(layout.allocator, index, wrap);
    return index;
}

fn popInlineBox(box_gen: *BoxGen) !Ifc.Size {
    const ctx = &box_gen.inline_context;
    const ifc = ctx.ifc.top.?;
    const inline_box = ctx.popInlineBox();
    ifc.ptr.slice().items(.skip)[inline_box.index] = inline_box.skip;
    const layout = box_gen.getLayout();
    try ifcAddBoxEnd(layout.box_tree, ifc.ptr, inline_box.index);
    // An inline box whose text wraps may end the line where it ends, when a
    // space follows (`line_breaks.zig`).
    if (inline_box.node) |node| {
        if (layout.computer.committedValue(.box_gen, .font, node)) |font| {
            if (zss.values.types.WhiteSpace.of(font).wraps()) {
                try ifc.ptr.break_box_ends.append(layout.allocator, .{
                    .end = @intCast(ifc.ptr.break_text.items.len),
                    .glyph = @intCast(ifc.ptr.glyphs.len - 1),
                    .wrap = true,
                    .node = 0,
                });
            }
        }
    }
    return inline_box.skip;
}

fn ifcAddBoxStart(box_tree: BoxTreeManaged, ifc: *Ifc, inline_box_index: Ifc.Size) !void {
    try box_tree.appendSpecialGlyph(ifc, .BoxStart, inline_box_index);
    const s = ifc.slice();
    if (breaksShaping(s.items(.margins)[inline_box_index].start, s.items(.inline_start)[inline_box_index], s.items(.vertical_align)[inline_box_index]))
        ifc.shape_tail = null;
}

fn ifcAddBoxEnd(box_tree: BoxTreeManaged, ifc: *Ifc, inline_box_index: Ifc.Size) !void {
    try box_tree.appendSpecialGlyph(ifc, .BoxEnd, inline_box_index);
    const s = ifc.slice();
    if (breaksShaping(s.items(.margins)[inline_box_index].end, s.items(.inline_end)[inline_box_index], s.items(.vertical_align)[inline_box_index]))
        ifc.shape_tail = null;
}

/// CSS Text 3 §7.3: shaping is broken at an inline box boundary where a margin,
/// border or padding separating the characters in the inline axis is non-zero, or
/// the box's `vertical-align` is not its initial value. (A bidi isolation boundary
/// also breaks it: no text here is reordered, #35.)
fn breaksShaping(margin: Unit, edge: Ifc.BoxProperties, vertical_align: zss.values.types.VerticalAlign) bool {
    return margin != 0 or edge.border != 0 or edge.padding != 0 or vertical_align != .baseline;
}

/// The glyph a soft wrap opportunity at the end of the glyphs so far comes after:
/// before the inline boxes that start there, after those that end there (CSS
/// Text 3 §5.5: "the break occurs immediately before/after the box (at its
/// margin edge)").
fn breakGlyph(ifc: *const Ifc) u32 {
    const indices = ifc.glyphs.items(.index);
    var end = ifc.glyphs.len;
    while (end >= 4 and indices[end - 2] == 0 and
        Ifc.Special.decode(indices[end - 1]).kind == .BoxStart) end -= 2;
    return @intCast(end - 1);
}


/// An atomic inline: a soft wrap opportunity before and after it (CSS Text 3
/// §5.5, "for Web-compatibility") where the `white-space` of the nearest common
/// ancestor of it and the content beside it wraps (as Blink, measured; the
/// atomic inline's own `white-space` does not count — a text input is `pre`).
/// The opportunity after it is decided when content follows (`noteContent`).
fn addAtomicInline(box_gen: *BoxGen, block_box_index: Subtree.Size) !void {
    const ctx = &box_gen.inline_context;
    const ifc = &ctx.ifc.top.?;
    const box_tree = box_gen.getLayout().box_tree;
    const allocator = box_tree.ptr.allocator;
    if (ctx.boundaryWraps()) try ifc.ptr.atomic_breaks.append(allocator, breakGlyph(ifc.ptr));
    ifc.pending_atomic = null;
    try ifc.ptr.break_text.appendSlice(allocator, line_breaks.object_replacement);
    try box_tree.appendSpecialGlyph(ifc.ptr, .InlineBlock, block_box_index);
    try bidiNoteSpecial(allocator, ifc.ptr, ifc.ptr.break_text.items.len - line_breaks.object_replacement.len);
    ifc.ptr.has_inline_blocks = true;
    ifc.ptr.ends_in_collapsible_space = false;
    ifc.pending_atomic = @intCast(ifc.ptr.glyphs.len - 1);
    ifc.min_depth = ctx.boxDepth();
}

/// A marker shape (Blink `ListMarker`): `WidthOfSymbol` = (a·2/3 + 1) / 2 + 2 px for
/// disc, circle and square, `DisclosureSymbolSize` = 0.66 × the font size for the
/// disclosure triangles, with a the font's ascent rounded to whole pixels.
fn addSymbol(box_gen: *BoxGen, ifc: *Ifc, shape: zss.values.types.MarkerShape, font: zss.values.groups.Tag.ComputedValues(.font), handle: Fonts.Handle) !void {
    const layout = box_gen.getLayout();
    const allocator = layout.box_tree.ptr.allocator;
    const size_px = font.font_size.px_val();
    const m = layout.inputs.fonts.lineMetrics(handle, size_px, layout.computer.env.fontChain(font.font_chain), font.font_weight, font.font_style, .of(font));
    const ascent_px: i32 = @intFromFloat(@round(m.ascent));
    const third: i32 = @divTrunc(ascent_px * 2, 3);
    const disclosure_size: Unit = zss.math.unitsFromFloat(size_px * 0.66 * @as(f32, @floatFromInt(units_per_pixel)));
    const width: Unit = switch (shape) {
        .disclosure_open, .disclosure_closed => disclosure_size,
        else => (@divTrunc(third + 1, 2) + 2) * units_per_pixel,
    };
    const index = ifc.symbols.items.len;
    try ifc.symbols.append(allocator, .{ .shape = shape, .width = width, .ascent_px = ascent_px, .size = disclosure_size });
    try ifc.break_text.appendSlice(allocator, line_breaks.object_replacement);
    try layout.box_tree.appendSpecialGlyph(ifc, .Symbol, @intCast(index));
    try bidiNoteSpecial(allocator, ifc, ifc.break_text.items.len - line_breaks.object_replacement.len);
    ifc.ends_in_collapsible_space = false;
}

/// A soft wrap opportunity of its own (`wbr`): U+200B in the break text, a unit that
/// ends at the glyph before it (`line_breaks.zig`).
fn ifcAddBreakOpportunity(allocator: Allocator, ifc: *Ifc, wraps: bool) !void {
    ifc.shape_tail = null;
    // Nothing before it to end a line after.
    if (ifc.break_units.items.len == 0) return;
    try ifc.break_text.appendSlice(allocator, "\u{200B}");
    try ifc.break_units.append(allocator, .{ .end = @intCast(ifc.break_text.items.len), .glyph = breakGlyph(ifc), .wrap = wraps, .node = @intCast(ifc.text_nodes.items.len) });
}

/// A forced line break; `br` is the element it is, if any (its geometry, CSSOM
/// View: `Ifc.line_break_nodes`).
fn ifcAddLineBreak(box_tree: BoxTreeManaged, ifc: *Ifc, br: ?NodeId) !void {
    try ifc.break_text.append(box_tree.ptr.allocator, '\n');
    var data = Ifc.no_line_break_node;
    if (br) |node| if (ifc.line_break_nodes.items.len < Ifc.no_line_break_node) {
        data = @intCast(ifc.line_break_nodes.items.len);
        try ifc.line_break_nodes.append(box_tree.ptr.allocator, node);
    };
    try box_tree.appendSpecialGlyph(ifc, .LineBreak, data);
    try bidiNoteSpecial(box_tree.ptr.allocator, ifc, ifc.break_text.items.len - 1);
}

/// CSS Text 3 §4.1.1 white space processing of one text run, then shaping.
/// Collapsible spaces and tabs (`normal`, `nowrap`, `pre-line`) become one
/// space, which collapses into a collapsible space before it in the same
/// inline formatting context (even across inline box boundaries); segment
/// breaks are forced line breaks with `pre`, `pre-wrap` and `pre-line` (which
/// also removes the collapsible spaces around them) and collapsible spaces
/// otherwise. Preserved tabs advance to tab stops (`Tab` glyphs). Spaces
/// are soft wrap opportunities unless `nowrap` or `pre`.
/// Add a text node's text to the IFC a face at a time (CSS Fonts 4 §5.3 cluster
/// matching, a character at a time): each character takes the first family of the
/// font chain with a face covering it (`Fonts.faceFor`); a combining mark or a format
/// character (ZWJ, variation selectors) stays with the face before it, as in Blink. A
/// chain of one family that is not an @font-face family is that family's face
/// (`primary_font`) wherever it has a glyph, the system fallback face (§5.3 step 7)
/// elsewhere.
fn addTextByFace(layout: *Layout, ifc: *Ifc, box: Ifc.Size, text: []const u8, font: zss.values.groups.Tag.ComputedValues(.font), primary: Fonts.Handle, primary_font: *hb.hb_font_t) !void {
    const fonts = layout.inputs.fonts;
    const chain = layout.computer.env.fontChain(font.font_chain);
    const primary_variant = fonts.entryVariant(primary, font.font_weight, font.font_style) orelse return;
    const primary_face: ?Fonts.FT_Face = primary_variant.ft_face;
    // The first family is the primary one and not a composite face: a character it
    // has is its own (cluster matching takes the first family that has it).
    const first_simple = chain.len > 0 and Fonts.handleOf(chain[0]) == primary and switch (chain[0]) {
        .custom => |idx| fonts.composites[idx].len == 0,
        else => true,
    };
    const primary_choice: Fonts.Choice = .{ .hb_font = primary_font, .ft_face = primary_variant.ft_face };
    const primary_ascii = first_simple and layout.coversAscii(primary_font);
    // Text the primary face covers whole (the common case: ASCII with a face that has it).
    var item: ItemAdvance = .{};
    if (primary_ascii and isPrintableAscii(text))
        return addFaceText(layout, ifc, box, primary_face, text, 0, text.len, font, primary_choice, &item);
    var begin: usize = 0;
    var current: ?Fonts.Choice = null;
    var i: usize = 0;
    while (i < text.len) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch 1;
        const end = @min(text.len, i + len);
        // White space is matched as a space (CSS Text 3 §4.1.1, Phase I: a collapsible tab
        // or segment break becomes a space, CR is treated as a space; a preserved tab is a
        // shift by the space advance of its face, `ifcAddText`; Blink's
        // `Character::TreatAsSpace`). Matching U+0009 / U+000A / U+000D as themselves found
        // no face with them in its character map before a face whose range declares them —
        // Google Fonts' "symbols" subset (U+0001-000C): fetched and drawn for a line feed.
        // The text keeps its characters: `ifcAddText` does the white space processing.
        const raw: u21 = std.unicode.utf8Decode(text[i..end]) catch std.unicode.replacement_character;
        const cp: u21 = switch (raw) {
            '\t', '\n', '\r' => ' ',
            else => raw,
        };
        const next = if (cp >= 0x80) nextCodePoint(text, end) else 0;
        const choice: Fonts.Choice = if (current != null and followsPrevious(cp))
            current.?
        else if (first_simple and next != 0xFE0F and ((cp < 0x80 and primary_ascii) or !Fonts.needsFace(cp) or Fonts.hasGlyph(primary_font, cp)))
            primary_choice
        else
            // `primary` has a font (the caller's `getVariant`), so there is a choice.
            fonts.faceFor(chain, primary, font.font_weight, font.font_style, cp, next) orelse unreachable;
        if (current) |prev| if (!sameFace(prev, choice)) {
            try addFaceText(layout, ifc, box, primary_face, text, begin, i, font, prev, &item);
            begin = i;
        };
        current = choice;
        i = end;
    }
    if (current) |prev| try addFaceText(layout, ifc, box, primary_face, text, begin, text.len, font, prev, &item);
}

fn sameFace(a: Fonts.Choice, b: Fonts.Choice) bool {
    return a.hb_font == b.hb_font and a.wght == b.wght and a.pending_mask == b.pending_mask and std.meta.eql(a.pending, b.pending);
}

/// A character that belongs with the character before it (a mark, a format control).
fn followsPrevious(cp: u21) bool {
    const category = hb.hb_unicode_general_category(hb.hb_unicode_funcs_get_default(), cp);
    return switch (category) {
        hb.HB_UNICODE_GENERAL_CATEGORY_NON_SPACING_MARK,
        hb.HB_UNICODE_GENERAL_CATEGORY_SPACING_MARK,
        hb.HB_UNICODE_GENERAL_CATEGORY_ENCLOSING_MARK,
        hb.HB_UNICODE_GENERAL_CATEGORY_FORMAT,
        => true,
        else => false,
    };
}

/// The code point at `at` in `text` (0 at its end).
fn nextCodePoint(text: []const u8, at: usize) u21 {
    if (at >= text.len) return 0;
    const len = std.unicode.utf8ByteSequenceLength(text[at]) catch return 0;
    if (at + len > text.len) return 0;
    return std.unicode.utf8Decode(text[at .. at + len]) catch 0;
}

/// Printable ASCII, tabs and line feeds only.
fn isPrintableAscii(text: []const u8) bool {
    for (text) |b| if (b >= 0x7F or (b < 0x20 and b != '\t' and b != '\n' and b != '\r')) return false;
    return true;
}

/// Blink `InlineBoxState::AccumulateUsedFonts`: with `line-height: normal`, a font a
/// text item is drawn with besides the box's own (a later family of the list, the
/// system fallback face) unites its ascent and descent, with its own half-leading,
/// with the layout bounds of the inline box the text is in. Measured: Armenian text
/// in a 16px Arial line is 22px high in Chromium (Noto Sans Armenian 17 + 5), 18px
/// without it.
fn uniteUsedFont(ifc: *Ifc, box: Ifc.Size, face: Fonts.FT_Face, size: f32) void {
    const upp: f32 = @floatFromInt(units_per_pixel);
    const m = Fonts.faceLineMetrics(face, size);
    const ascent: Unit = zss.math.unitsFromFloat(m.ascent * upp);
    const descent: Unit = zss.math.unitsFromFloat(m.descent * upp);
    const content: Unit = ascent +| descent;
    const line_height: Unit = content +| zss.math.unitsFromFloat(m.line_gap * upp);
    const half_leading = @divFloor(@divFloor(line_height -| content, 2), units_per_pixel) * units_per_pixel;
    const above = ascent +| half_leading;
    const below = line_height -| above;
    const slice = ifc.inline_boxes.slice();
    slice.items(.above)[box] = @max(slice.items(.above)[box], above);
    slice.items(.below)[box] = @max(slice.items(.below)[box], below);
}

/// Shape `text[begin..stop]` with one face. `font-variant-caps` the face does not
/// have is synthesized as Blink does (CSS Fonts 4 §6.6: "user agents must simulate a
/// small-caps font"; `OpenTypeCapsSupport`, `SmallCapsIterator`): the text is split
/// into runs of characters that change when uppercased and the rest, and a run that
/// needs it is case-mapped and drawn at 70% of the size (Blink's
/// `kSmallCapsFontSizeMultiplier`, rounded to a whole size).
fn addFaceText(layout: *Layout, ifc: *Ifc, box: Ifc.Size, primary_face: ?Fonts.FT_Face, text: []const u8, begin: usize, stop: usize, font: zss.values.groups.Tag.ComputedValues(.font), choice: Fonts.Choice, item: *ItemAdvance) !void {
    const size = font.font_size.px_val();
    if (font.font_variant_caps == .normal or begin >= stop)
        return addFaceRun(layout, ifc, box, primary_face, text, begin, stop, null, font, choice, size, .normal, item);
    Fonts.setFaceSize(choice.ft_face, choice.hb_font, size);
    const caps: CapsSupport = .determine(choice.hb_font, runScript(text[begin..stop]), font.font_variant_caps, font.font_synthesis_small_caps == .auto);
    if (!caps.needsRunCaseSplitting())
        return addFaceRun(layout, ifc, box, primary_face, text, begin, stop, null, font, choice, size, caps.featureToUse(.same_case), item);
    const allocator = layout.allocator;
    var mapped: std.ArrayListUnmanaged(u8) = .empty;
    defer mapped.deinit(allocator);
    var sources: std.ArrayListUnmanaged(u32) = .empty;
    defer sources.deinit(allocator);
    var run_begin = begin;
    var current: ?RunCase = null;
    var i = begin;
    while (true) {
        const at_end = i >= stop;
        var len: usize = 0;
        var behaviour: ?RunCase = current;
        if (!at_end) {
            len = @min(stop - i, std.unicode.utf8ByteSequenceLength(text[i]) catch 1);
            const cp: u21 = std.unicode.utf8Decode(text[i..][0..len]) catch std.unicode.replacement_character;
            if (zss.text_transform.smallCapsUppercaseNeeded(cp)) |upper| behaviour = if (upper) .uppercase_needed else .same_case;
        }
        if (at_end or (current != null and behaviour != current and i > run_begin)) {
            const run_case = current orelse .same_case;
            // Blink shapes each case run apart (`HarfBuzzShaper::ShapeSegment`): no
            // kerning or context across the boundary.
            if (run_begin != begin) ifc.shape_tail = null;
            const run_size: f32 = if (caps.needsSyntheticFont(run_case)) @round(size * 0.7) else size;
            const feature = caps.featureToUse(run_case);
            if (caps.caseChange(run_case)) |change| {
                mapped.clearRetainingCapacity();
                sources.clearRetainingCapacity();
                try zss.text_transform.mapByCodePoint(allocator, text[run_begin..i], change, @intCast(run_begin), &mapped, &sources);
                try addFaceRun(layout, ifc, box, primary_face, mapped.items, 0, mapped.items.len, sources.items, font, choice, run_size, feature, item);
            } else {
                try addFaceRun(layout, ifc, box, primary_face, text, run_begin, i, null, font, choice, run_size, feature, item);
            }
            if (at_end) break;
            run_begin = i;
        }
        current = behaviour;
        i += len;
    }
}

/// Blink `SmallCapsIterator::SmallCapsBehavior`.
const RunCase = enum { same_case, uppercase_needed };

/// Blink `OpenTypeCapsSupport`: what of `font-variant-caps` the face has (its GSUB
/// features for the run's script) and what is synthesized. AAT faces are read as
/// having nothing (not done: Blink reads their morx feature selectors).
const CapsSupport = struct {
    requested: zss.values.types.FontVariantCaps,
    support: enum { full, fallback, none } = .full,
    synthesis: enum { none, lower_to_small_caps, upper_to_small_caps, both_to_small_caps } = .none,
    /// `font-synthesis-small-caps: auto`.
    allowed: bool,

    fn determine(font: *hb.hb_font_t, script: hb.hb_script_t, requested: zss.values.types.FontVariantCaps, allowed: bool) CapsSupport {
        var s: CapsSupport = .{ .requested = requested, .allowed = allowed };
        const has = struct {
            fn f(fo: *hb.hb_font_t, sc: hb.hb_script_t, comptime tag: *const [4]u8) bool {
                return Fonts.supportsFeature(fo, sc, tag.*);
            }
        }.f;
        switch (requested) {
            .normal => {},
            .small_caps => if (!has(font, script, "smcp")) {
                s.support = .none;
                s.synthesis = .lower_to_small_caps;
            },
            .all_small_caps => if (!(has(font, script, "smcp") and has(font, script, "c2sc"))) {
                s.support = .none;
                s.synthesis = .both_to_small_caps;
            },
            .petite_caps => if (!has(font, script, "pcap")) {
                if (has(font, script, "smcp")) s.support = .fallback else {
                    s.support = .none;
                    s.synthesis = .lower_to_small_caps;
                }
            },
            .all_petite_caps => if (!(has(font, script, "pcap") and has(font, script, "c2pc"))) {
                if (has(font, script, "smcp") and has(font, script, "c2sc")) s.support = .fallback else {
                    s.support = .none;
                    s.synthesis = .both_to_small_caps;
                }
            },
            .unicase => if (!has(font, script, "unic")) {
                s.synthesis = .upper_to_small_caps;
                s.support = if (has(font, script, "smcp")) .fallback else .none;
            },
            .titling_caps => if (!has(font, script, "titl")) {
                s.support = .none;
            },
        }
        return s;
    }

    fn featureToUse(s: CapsSupport, run: RunCase) zss.values.types.FontVariantCaps {
        if (s.support == .full) return s.requested;
        if (s.support == .fallback) {
            if (s.requested == .all_petite_caps) return .all_small_caps;
            if (s.requested == .petite_caps or (s.requested == .unicase and run == .same_case)) return .small_caps;
        }
        return .normal;
    }

    fn needsRunCaseSplitting(s: CapsSupport) bool {
        return s.support != .full and s.requested != .titling_caps and s.allowed;
    }

    fn needsSyntheticFont(s: CapsSupport, run: RunCase) bool {
        if (s.support != .none or s.requested == .titling_caps or !s.allowed) return false;
        return switch (run) {
            .uppercase_needed => s.synthesis == .lower_to_small_caps or s.synthesis == .both_to_small_caps,
            .same_case => s.synthesis == .upper_to_small_caps or s.synthesis == .both_to_small_caps,
        };
    }

    fn caseChange(s: CapsSupport, run: RunCase) ?zss.text_transform.CaseChange {
        if (s.support == .full or !s.allowed) return null;
        return switch (run) {
            .same_case => if (s.support == .fallback and (s.synthesis == .both_to_small_caps or s.synthesis == .upper_to_small_caps)) .lower else null,
            .uppercase_needed => if (s.support != .fallback and (s.synthesis == .lower_to_small_caps or s.synthesis == .both_to_small_caps)) .upper else null,
        };
    }
};

/// The script of a run of text for feature lookups: its first character of a script
/// other than Common and Inherited (Common when there is none).
fn runScript(text: []const u8) hb.hb_script_t {
    const funcs = hb.hb_unicode_funcs_get_default();
    var pos: usize = 0;
    while (pos < text.len) {
        const cp = decodeAt(text, &pos);
        const script = hb.hb_unicode_script(funcs, cp);
        if (script != hb.HB_SCRIPT_COMMON and script != hb.HB_SCRIPT_INHERITED and script != hb.HB_SCRIPT_UNKNOWN) return script;
    }
    return hb.HB_SCRIPT_COMMON;
}

/// The OpenType features `text` is shaped with (CSS Fonts 4 §7.2, "Feature and
/// variation precedence"): the face's @font-face `font-feature-settings` descriptor;
/// the features `font-variant` and `font-kerning` ask for (Blink's order:
/// `font-variant-alternates` resolved for the face's family, `caps` — what the face
/// supports of `font-variant-caps` —, kerning, the ligatures, east asian, numeric,
/// position); the optional ligatures off for a non-zero `letter-spacing` (CSS Text 3
/// §7.2); `font-feature-settings` last. A later feature of a tag overrides an earlier
/// one (HarfBuzz). Lists are interned per layout (`internFeatures`); with nothing but
/// `font-feature-settings` the property's own list is used.
/// Spec over Chromium: Blink appends `font-variant-position` after
/// `font-feature-settings`, so `"subs" 0` does not turn `sub` off there.
fn shapingFeatures(env: *const zss.Environment, font: zss.values.groups.Tag.ComputedValues(.font), choice: Fonts.Choice, caps: zss.values.types.FontVariantCaps) !zss.values.types.FontFeatureSettings {
    const types = zss.values.types;
    const letter_spacing = TextSpacing.of(font).letter != 0;
    if (choice.features.len == 0 and caps == .normal and font.font_kerning != .none and !letter_spacing and
        font.font_variant_ligatures.isNormal() and font.font_variant_position == .normal and font.font_variant_numeric.isNormal() and
        font.font_variant_east_asian.isNormal() and font.font_variant_alternates == .normal)
        return font.font_feature_settings;
    const arena = shape_arena.allocator();
    var list: std.ArrayListUnmanaged(types.Feature) = .empty;
    const add = struct {
        fn f(l: *std.ArrayListUnmanaged(types.Feature), a: Allocator, comptime tag: *const [4]u8, value: u32) !void {
            try l.append(a, .{ .tag = tag.*, .value = value });
        }
    }.f;
    try list.appendSlice(arena, choice.features);
    switch (font.font_variant_alternates) {
        .normal => {},
        .list => |alternates| {
            const family: ?[]const u8 = if (choice.family) |idx| (if (idx < env.custom_font_names.len) env.custom_font_names[idx] else null) else null;
            try zss.font_feature_values.resolve(env.font_feature_values, alternates, family, &list, arena);
        },
    }
    switch (caps) {
        .normal => {},
        .small_caps => try add(&list, arena, "smcp", 1),
        .all_small_caps => {
            try add(&list, arena, "c2sc", 1);
            try add(&list, arena, "smcp", 1);
        },
        .petite_caps => try add(&list, arena, "pcap", 1),
        .all_petite_caps => {
            try add(&list, arena, "c2pc", 1);
            try add(&list, arena, "pcap", 1);
        },
        .unicase => try add(&list, arena, "unic", 1),
        .titling_caps => try add(&list, arena, "titl", 1),
    }
    if (font.font_kerning == .none) try add(&list, arena, "kern", 0);
    const lig = font.font_variant_ligatures;
    if (lig.none) {
        inline for (.{ "liga", "clig", "dlig", "hlig", "calt" }) |tag| try add(&list, arena, tag, 0);
    } else {
        if (lig.common == .off) {
            try add(&list, arena, "liga", 0);
            try add(&list, arena, "clig", 0);
        }
        if (lig.discretionary == .on) try add(&list, arena, "dlig", 1);
        if (lig.historical == .on) try add(&list, arena, "hlig", 1);
        if (lig.contextual == .off) try add(&list, arena, "calt", 0);
    }
    const ea = font.font_variant_east_asian;
    switch (ea.variant) {
        .normal => {},
        .jis78 => try add(&list, arena, "jp78", 1),
        .jis83 => try add(&list, arena, "jp83", 1),
        .jis90 => try add(&list, arena, "jp90", 1),
        .jis04 => try add(&list, arena, "jp04", 1),
        .simplified => try add(&list, arena, "smpl", 1),
        .traditional => try add(&list, arena, "trad", 1),
    }
    switch (ea.width) {
        .normal => {},
        .full_width => try add(&list, arena, "fwid", 1),
        .proportional_width => try add(&list, arena, "pwid", 1),
    }
    if (ea.ruby) try add(&list, arena, "ruby", 1);
    const num = font.font_variant_numeric;
    switch (num.figure) {
        .normal => {},
        .lining => try add(&list, arena, "lnum", 1),
        .oldstyle => try add(&list, arena, "onum", 1),
    }
    switch (num.spacing) {
        .normal => {},
        .proportional => try add(&list, arena, "pnum", 1),
        .tabular => try add(&list, arena, "tnum", 1),
    }
    switch (num.fraction) {
        .normal => {},
        .stacked => try add(&list, arena, "afrc", 1),
        .diagonal => try add(&list, arena, "frac", 1),
    }
    if (num.ordinal) try add(&list, arena, "ordn", 1);
    if (num.slashed_zero) try add(&list, arena, "zero", 1);
    switch (font.font_variant_position) {
        .normal => {},
        .sub => try add(&list, arena, "subs", 1),
        .super => try add(&list, arena, "sups", 1),
    }
    // CSS Text 3 §7.2: optional ligatures off with letter-spacing (Blink: liga, clig
    // and calt off; dlig and hlig not turned on).
    if (letter_spacing) {
        inline for (.{ "liga", "clig", "calt", "dlig", "hlig" }) |tag| try add(&list, arena, tag, 0);
    }
    const ffs: []const types.Feature = switch (font.font_feature_settings) {
        .normal => &.{},
        .list => |l| l.features,
    };
    if (list.items.len == 0) return font.font_feature_settings;
    try list.appendSlice(arena, ffs);
    return .{ .list = try internFeatures(list.items) };
}

/// The per-layout copy of the feature list `features`: one pointer per list, which
/// shaping caches and joins compare (`ShapeKey`, `joinKey`). Freed with the shape cache.
fn internFeatures(features: []const zss.values.types.Feature) !*const zss.values.types.FeatureList {
    const arena = shape_arena.allocator();
    const key = std.mem.sliceAsBytes(features);
    const entry = try feature_lists.getOrPut(arena, key);
    if (entry.found_existing) return entry.value_ptr.*;
    const copy = try arena.create(zss.values.types.FeatureList);
    copy.* = .{ .features = try arena.dupe(zss.values.types.Feature, features) };
    entry.key_ptr.* = std.mem.sliceAsBytes(copy.features);
    entry.value_ptr.* = copy;
    return copy;
}
threadlocal var feature_lists: std.StringHashMapUnmanaged(*const zss.values.types.FeatureList) = .{};

/// Shape `text[begin..stop]` with one face at `size` and record its font run
/// (extending the last run when nothing about the font changes). `sources`: `text` is
/// a case-mapped copy, and `sources[i]` is the offset in the text node of its byte `i`.
fn addFaceRun(layout: *Layout, ifc: *Ifc, box: Ifc.Size, primary_face: ?Fonts.FT_Face, text: []const u8, begin: usize, stop: usize, sources: ?[]const u32, font: zss.values.groups.Tag.ComputedValues(.font), choice: Fonts.Choice, size: f32, caps: zss.values.types.FontVariantCaps, item: *ItemAdvance) !void {
    if (font.line_height == .normal and primary_face != null and choice.ft_face != primary_face.? and begin < stop)
        uniteUsedFont(ifc, box, choice.ft_face, size);
    Fonts.setFaceSize(choice.ft_face, choice.hb_font, size);
    // The variation is the font size's also in a synthesized small-caps run (Blink
    // `CreateScaledFontData` copies the platform data, its variation coordinates
    // included — measured: Inter small-caps "ello" at 32px is 53px, 22px "ELLO" 52px).
    const variation: Fonts.Variation = .of(choice, font.font_size.px_val(), .of(font));
    Fonts.setVariations(choice.hb_font, variation);
    const features = try shapingFeatures(layout.computer.env, font, choice, caps);
    const glyph_start: u32 = @intCast(ifc.glyphs.len);
    try ifcAddText(layout.box_tree, ifc, text, begin, stop, choice.hb_font, .of(font), .of(font), features, item);
    const glyph_end: u32 = @intCast(ifc.glyphs.len);
    if (sources) |map| {
        for (ifc.glyphs.items(.src)[glyph_start..glyph_end]) |*src| {
            src.* = if (src.* < map.len) map[src.*] else if (map.len > 0) map[map.len - 1] + 1 else 0;
        }
    }
    if (glyph_end == glyph_start) return;
    const pending_family: zss.values.types.FontFamilyPending = if (choice.pending) |p| @enumFromInt(p.family) else .none;
    const pending_face: u16 = if (choice.pending) |p| p.face else 0;
    const pending_mask = choice.pending_mask;
    const runs = &ifc.font_runs;
    if (runs.items.len > 0) {
        const last = &runs.items[runs.items.len - 1];
        if (std.meta.eql(last.font_family, font.font_family) and
            last.hb_font == choice.hb_font and
            last.variation.eql(variation) and
            last.font_weight == font.font_weight and
            last.font_style == font.font_style and
            last.text_transform == font.text_transform and
            last.font_size == size and
            last.pending_family == pending_family and
            last.pending_face == pending_face and
            last.pending_mask == pending_mask and
            last.glyph_end == glyph_start)
        {
            last.glyph_end = glyph_end;
            return;
        }
    }
    try runs.append(layout.allocator, .{
        .glyph_start = glyph_start,
        .glyph_end = glyph_end,
        .font_family = font.font_family,
        .font_weight = font.font_weight,
        .font_style = font.font_style,
        .text_transform = font.text_transform,
        .font_size = size,
        .hb_font = choice.hb_font,
        .ft_face = choice.ft_face,
        .variation = variation,
        .pending_family = pending_family,
        .pending_face = pending_face,
        .pending_mask = pending_mask,
    });
}

/// Shape `text[begin..stop]` (a text node's text, or the part of it one face draws)
/// with `font` and append its glyphs; source offsets are into `text`.
fn ifcAddText(box_tree: BoxTreeManaged, ifc: *Ifc, text: []const u8, begin: usize, stop: usize, font: *hb.hb_font_t, white_space: zss.values.types.WhiteSpace, spacing: TextSpacing, features: zss.values.types.FontFeatureSettings, item: *ItemAdvance) !void {
    const buffer = hb.hb_buffer_create() orelse unreachable;
    defer hb.hb_buffer_destroy(buffer);
    // TODO: Need to put a limit on the length of text
    _ = hb.hb_buffer_pre_allocate(buffer, @intCast(stop - begin));
    const allocator = box_tree.ptr.allocator;
    const collapse = white_space.collapsesSpaces();
    const preserve_breaks = white_space.preservesBreaks();
    const wrap = white_space.wraps();

    // CSS Text 3 §4.1.1 makes the collapsed text; it is shaped a segment at a
    // time (Blink shapes a text item whole: kerning and ligatures see the spaces —
    // Liberation Sans kerns " T" by 18/64 px). A segment ends at a tab or a forced
    // break, which are not shaped.
    var seg: Segment = .{ .pre_wrap = white_space.preWrap(), .spacing = spacing, .features = features };
    defer seg.deinit(allocator);
    // The text item the runs belong to (Blink: one item per text node, split at
    // forced breaks); its width is rounded up as a whole (`ItemAdvance`).
    var run_begin: usize = begin;
    var i: usize = begin;
    while (i < stop) : (i += 1) {
        const ch = text[i];
        if (preserve_breaks and ch == '\n') {
            _ = try seg.addText(allocator, text, run_begin, i);
            // pre-line: a collapsible space right before a segment break is removed.
            if (white_space.preLine()) seg.dropTrailingCollapsedSpace();
            try seg.flush(box_tree, ifc, buffer, font, item, wrap);
            if (white_space.preLine()) dropTrailingCollapsibleSpace(ifc);
            try ifcAddLineBreak(box_tree, ifc, null);
            item.* = .{};
            setSrc(ifc, 2, i);
            // pre-line: spaces after the break collapse away too.
            ifc.ends_in_collapsible_space = collapse;
            run_begin = i + 1;
            continue;
        }
        const is_space = ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r';
        if (!is_space) continue;
        if (collapse) {
            if (try seg.addText(allocator, text, run_begin, i)) ifc.ends_in_collapsible_space = false;
            if (!ifc.ends_in_collapsible_space) {
                try seg.add(allocator, .collapsed_space, " ", i);
                ifc.ends_in_collapsible_space = true;
            } else if (wrap and seg.pieces.items.len == 0) {
                // Collapsed into the space of text before (another node): the
                // opportunity after the run is there if either wraps (Blink,
                // measured: `<span style="white-space: nowrap"> </span> b`).
                const units = ifc.break_units.items;
                if (units.len > 0 and ifc.break_text.items[units[units.len - 1].end - 1] == ' ')
                    units[units.len - 1].wrap = true;
            }
            run_begin = i + 1;
        } else if (ch == '\t') {
            if (try seg.addText(allocator, text, run_begin, i)) ifc.ends_in_collapsible_space = false;
            try seg.flush(box_tree, ifc, buffer, font, item, wrap);
            const space = try shapeRun(buffer, font, " ", seg.features, ifc.script_context, null);
            const space_advance: u16 = if (space.len > 0) @intCast(std.math.clamp(unitsCeil(space[0].advance), 0, std.math.maxInt(u16))) else 0;
            try box_tree.appendSpecialGlyph(ifc, .Tab, space_advance);
            setSrc(ifc, 2, i);
            try ifc.break_text.append(allocator, '\t');
            try bidiNoteSpecial(allocator, ifc, ifc.break_text.items.len - 1);
            try ifc.break_units.append(allocator, .{ .end = @intCast(ifc.break_text.items.len), .glyph = @intCast(ifc.glyphs.len - 1), .wrap = wrap, .node = @intCast(ifc.text_nodes.items.len) });
            run_begin = i + 1;
        } else if (ch == ' ') {
            // A run of preserved spaces: a soft wrap opportunity after it
            // (pre-wrap), hanging at a line's end.
            _ = try seg.addText(allocator, text, run_begin, i);
            var end = i;
            while (end < stop and text[end] == ' ') end += 1;
            try seg.add(allocator, .preserved_spaces, text[i..end], i);
            ifc.ends_in_collapsible_space = false;
            run_begin = end;
            i = end - 1;
        }
    }
    if (try seg.addText(allocator, text, run_begin, stop)) ifc.ends_in_collapsible_space = false;
    try seg.flush(box_tree, ifc, buffer, font, item, wrap);
}

/// The collapsed text of one shaping segment and where each piece of it came from.
const Segment = struct {
    text: std.ArrayListUnmanaged(u8) = .{},
    pieces: std.ArrayListUnmanaged(Piece) = .{},
    /// `white_space` of the text the pieces came from (spaces entries).
    pre_wrap: bool = false,
    /// `letter-spacing` / `word-spacing` of the text (CSS Text 3 §7).
    spacing: TextSpacing = .{},
    /// The OpenType features the text is shaped with (`shapingFeatures`).
    features: zss.values.types.FontFeatureSettings = .normal,

    const Piece = struct {
        kind: enum { text, collapsed_space, preserved_spaces },
        /// Byte offset of the piece in `Segment.text`.
        offset: u32,
        /// Byte offset of the piece in the text node.
        src: u32,
    };

    fn deinit(seg: *Segment, allocator: Allocator) void {
        seg.text.deinit(allocator);
        seg.pieces.deinit(allocator);
    }

    fn add(seg: *Segment, allocator: Allocator, kind: @FieldType(Piece, "kind"), bytes: []const u8, src: usize) !void {
        try seg.pieces.append(allocator, .{ .kind = kind, .offset = @intCast(seg.text.items.len), .src = @intCast(src) });
        try seg.text.appendSlice(allocator, bytes);
    }

    /// Add `text[begin..end]` as a text piece; whether it was not empty.
    fn addText(seg: *Segment, allocator: Allocator, text: []const u8, begin: usize, end: usize) !bool {
        if (end <= begin) return false;
        try seg.add(allocator, .text, text[begin..end], begin);
        return true;
    }

    fn dropTrailingCollapsedSpace(seg: *Segment) void {
        const last = seg.pieces.getLastOrNull() orelse return;
        if (last.kind != .collapsed_space) return;
        _ = seg.pieces.pop();
        seg.text.shrinkRetainingCapacity(last.offset);
    }

    /// Shape the segment and append its glyphs to the IFC: each glyph's source
    /// byte from its cluster; a collapsed space and a run of preserved spaces end
    /// with a soft wrap opportunity (`wrap`), and their glyphs are spaces (hanging,
    /// collapsible at a line's ends).
    fn flush(seg: *Segment, box_tree: BoxTreeManaged, ifc: *Ifc, buffer: *hb.hb_buffer_t, font: *hb.hb_font_t, item: *ItemAdvance, wrap: bool) !void {
        defer {
            seg.text.clearRetainingCapacity();
            seg.pieces.clearRetainingCapacity();
        }
        if (seg.pieces.items.len == 0) return;
        const allocator = box_tree.ptr.allocator;
        const key = joinKey(font, seg.features, seg.spacing);
        // Bidi (UAX #9): the levels the text is shaped at; text with an odd level is
        // shaped on its own (not with the text before it).
        var bidi_state: ?*Ifc.Bidi = ifc.bidi;
        if (bidi_state == null and ubidi.hasBidiChar(seg.text.items)) bidi_state = try ensureBidi(allocator, ifc, item);
        const seg_levels: ?[]const u8 = if (bidi_state) |b| try provisionalLevels(ifc, b, seg.text.items) else null;
        const any_odd = if (seg_levels) |lv| for (lv) |l| {
            if (l & 1 != 0) break true;
        } else false else false;
        if (any_odd) ifc.shape_tail = null;
        // CSS Text 3 §7.3: shaped with the text before it, across the inline box
        // boundaries between them that do not break shaping (Blink shapes the items of
        // a run of one font as one text): its glyphs, and the last advance of the text
        // before as shaped with it.
        const joined: ?Joined = if (ifc.shape_tail) |*tail|
            (if (std.meta.eql(tail.key, key)) try shapeJoined(buffer, font, tail, seg.text.items, seg.features, ifc.script_context) else null)
        else
            null;
        const shaped = if (joined) |j| j.glyphs else try shapeRun(buffer, font, seg.text.items, seg.features, ifc.script_context, if (any_odd) seg_levels else null);
        ifc.script_context = lastScript(seg.text.items, ifc.script_context);
        if (joined) |j| patchTail(ifc, &ifc.shape_tail.?, j.tail_advance);
        ifc.shape_tail = null;
        const t_glyphs = Layout.now();
        defer Layout.profile.glyph_ns +|= Layout.now() -| t_glyphs;

        // The text and its typographic character units, for line breaking
        // (`line_breaks.zig`): a unit ends where the next cluster starts.
        const text_base: u32 = @intCast(ifc.break_text.items.len);
        try ifc.break_text.appendSlice(allocator, seg.text.items);
        try ifc.break_units.ensureUnusedCapacity(allocator, shaped.len);

        const pieces = seg.pieces.items;
        var p: usize = 0;
        // The glyphs of piece `p` begin at IFC glyph `piece_first` (null: none yet).
        var piece_first: ?u32 = null;
        for (shaped, 0..) |sg, k| {
            while (p + 1 < pieces.len and sg.cluster >= pieces[p + 1].offset) {
                try finishPiece(ifc, allocator, pieces[p], piece_first, seg.pre_wrap);
                p += 1;
                piece_first = null;
            }
            const first: u32 = @intCast(ifc.glyphs.len);
            const src: u32 = pieces[p].src + (sg.cluster -| pieces[p].offset);
            // The spacing of a typographic character unit (a HarfBuzz cluster) is
            // added after it: to its last glyph.
            const spaced = if (seg.spacing.isNone() or (k + 1 < shaped.len and shaped[k + 1].cluster == sg.cluster))
                sg.advance
            else
                sg.advance +| seg.spacing.after(seg.text.items, sg.cluster);
            const item_start = item.total == 0 and item.placed == 0;
            if (bidi_state) |b| {
                const level = seg_levels.?[sg.cluster];
                if (b.item_level != Ifc.Bidi.none and b.item_level != level) item.* = .{};
                b.item_level = level;
            }
            try appendShapedGlyph(box_tree, ifc, sg, item.next(spaced), src);
            if (bidi_state) |b| {
                try bidiSetSlot(allocator, b, first, seg_levels.?[sg.cluster], text_base + sg.cluster);
                b.shaped.items[first - b.first_glyph] = .{ .advance = spaced, .item_start = item_start };
            }
            if (piece_first == null) piece_first = first;
            if (k + 1 == shaped.len or shaped[k + 1].cluster != sg.cluster) {
                const unit_end: u32 = if (k + 1 == shaped.len) @intCast(seg.text.items.len) else shaped[k + 1].cluster;
                ifc.break_units.appendAssumeCapacity(.{ .end = text_base + unit_end, .glyph = @intCast(ifc.glyphs.len - 1), .wrap = wrap, .node = @intCast(ifc.text_nodes.items.len) });
            }
        }
        try finishPiece(ifc, allocator, pieces[p], piece_first, seg.pre_wrap);
        if (bidi_state) |b| if (lastStrong(seg.text.items)) |at| {
            b.last_strong = text_base + @as(u32, @intCast(at));
        };
        ifc.shape_tail = if (any_odd) null else tailOf(ifc, key, seg.text.items, shaped, item.*);
    }

    fn finishPiece(ifc: *Ifc, allocator: Allocator, piece: Piece, first: ?u32, pre_wrap: bool) !void {
        const begin = first orelse return;
        const end: u32 = @intCast(ifc.glyphs.len);
        switch (piece.kind) {
            .text => {},
            .collapsed_space => {
                try ifc.spaces.append(allocator, .{ .glyph = end - 1, .collapsible = true });
            },
            .preserved_spaces => {
                if (pre_wrap) {
                    var g = begin;
                    while (g < end) : (g += 1) try ifc.spaces.append(allocator, .{ .glyph = g, .collapsible = false });
                }
            },
        }
    }
};

/// What a text is shaped with: two texts are shaped as one only when it is equal
/// (Blink breaks shaping where the font differs: its description holds the spacing
/// and the features too).
fn joinKey(font: *hb.hb_font_t, features: zss.values.types.FontFeatureSettings, spacing: TextSpacing) [6]i64 {
    const k = fontKey(font);
    const features_ptr: usize = switch (features) {
        .normal => 0,
        .list => |l| @intFromPtr(l),
    };
    return .{
        @bitCast(@as(u64, k.ptr)),        k.x_scale,                                                                         k.y_scale, @bitCast(k.coords),
        @bitCast(@as(u64, features_ptr)), (@as(i64, spacing.letter) << 32) | @as(i64, @as(u32, @bitCast(spacing.word))),
    };
}

const Joined = struct { glyphs: []const ShapedGlyph, tail_advance: i32 };

/// Shape `text` after the tail of the text before it, as one text: the glyphs of
/// `text` (clusters into it) and the new advance of the tail's last glyph. Null when
/// shaping them together changes more than that advance — a glyph of the tail, one
/// formed across the boundary (a ligature), or an advance shaped with less context
/// than the tail had —: the texts are then shaped apart, as before.
fn shapeJoined(buffer: *hb.hb_buffer_t, font: *hb.hb_font_t, tail: *const Ifc.ShapeTail, text: []const u8, features: zss.values.types.FontFeatureSettings, context: hb.hb_script_t) !?Joined {
    const arena = shape_arena.allocator();
    const tail_text = tail.text[0..tail.text_len];
    const both = try arena.alloc(u8, tail_text.len + text.len);
    @memcpy(both[0..tail_text.len], tail_text);
    @memcpy(both[tail_text.len..], text);
    const joint = try shapeRun(buffer, font, both, features, context, null);
    const n = tail.count;
    if (joint.len <= n) return null;
    for (joint[0..n], tail.ids[0..n], tail.advances[0..n], 0..) |g, id, advance, j| {
        if (g.index != id or g.cluster >= tail_text.len) return null;
        if (j + 1 < n and g.advance != advance) return null;
    }
    if (joint[n].cluster != tail_text.len) return null;
    const rest = try arena.alloc(ShapedGlyph, joint.len - n);
    for (rest, joint[n..]) |*r, g| r.* = .{ .index = g.index, .advance = g.advance, .cluster = g.cluster - @as(u32, @intCast(tail_text.len)), .x_offset = g.x_offset, .y_offset = g.y_offset };
    return .{ .glyphs = rest, .tail_advance = joint[n - 1].advance };
}

/// Give the tail's last glyph its advance as shaped with the text after it: its text
/// item's width rounded up anew (`ItemAdvance`).
fn patchTail(ifc: *Ifc, tail: *const Ifc.ShapeTail, advance: i32) void {
    const last = tail.count - 1;
    const delta = @as(i64, advance) - tail.advances[last];
    if (delta == 0) return;
    const metrics = &ifc.glyphs.items(.metrics)[tail.first + last];
    const placed_before = tail.item_placed -| metrics.advance;
    metrics.advance = unitsCeil(tail.item_total + delta) -| placed_before;
    if (ifc.bidi) |b| {
        const slot = tail.first + last;
        if (slot >= b.first_glyph and slot - b.first_glyph < b.shaped.items.len)
            b.shaped.items[slot - b.first_glyph].advance +|= @intCast(delta);
    }
}

/// The tail of the segment just shaped (its last two typographic character units),
/// for the text after it; null when it is too long or has a glyph the font lacks.
fn tailOf(ifc: *const Ifc, key: [6]i64, text: []const u8, shaped: []const ShapedGlyph, item: ItemAdvance) ?Ifc.ShapeTail {
    if (shaped.len == 0) return null;
    // The first glyph of the next-to-last cluster.
    var start = shaped.len - 1;
    var clusters: usize = 1;
    while (start > 0) {
        if (shaped[start - 1].cluster != shaped[start].cluster) {
            if (clusters == 2) break;
            clusters += 1;
        }
        start -= 1;
    }
    const glyphs = shaped[start..];
    const begin = glyphs[0].cluster;
    if (glyphs.len > Ifc.ShapeTail.max_glyphs or text.len - begin > 32) return null;
    var tail: Ifc.ShapeTail = .{
        .key = key,
        .text = undefined,
        .text_len = @intCast(text.len - begin),
        .ids = undefined,
        .advances = undefined,
        .count = @intCast(glyphs.len),
        .first = @intCast(ifc.glyphs.len - glyphs.len),
        .item_total = item.total,
        .item_placed = item.placed,
    };
    @memcpy(tail.text[0..tail.text_len], text[begin..]);
    for (glyphs, 0..) |g, j| {
        // A glyph the font lacks is two entries (`appendShapedGlyph`).
        if (g.index == 0) return null;
        tail.ids[j] = g.index;
        tail.advances[j] = g.advance;
    }
    return tail;
}

/// The last `count` glyph entries (a special glyph is two) came from byte
/// `src` of the text node being added.
fn setSrc(ifc: *Ifc, count: usize, src: usize) void {
    const srcs = ifc.glyphs.items(.src);
    for (srcs[ifc.glyphs.len - count ..]) |*s| s.* = @intCast(src);
}

/// pre-line: a collapsible space right before a segment break is removed.
fn dropTrailingCollapsibleSpace(ifc: *Ifc) void {
    if (!ifc.ends_in_collapsible_space) return;
    const spaces = ifc.spaces.items;
    if (spaces.len == 0 or !spaces[spaces.len - 1].collapsible or spaces[spaces.len - 1].glyph != ifc.glyphs.len - 1) return;
    _ = ifc.spaces.pop();
    ifc.glyphs.len -= 1;
    ifc.shape_tail = null;
    // And its unit and byte of the break text.
    if (ifc.break_units.items.len > 0 and ifc.break_units.items[ifc.break_units.items.len - 1].glyph == ifc.glyphs.len) {
        _ = ifc.break_units.pop();
        ifc.break_text.shrinkRetainingCapacity(if (ifc.break_units.items.len > 0) ifc.break_units.items[ifc.break_units.items.len - 1].end else 0);
    }
}


/// `letter-spacing` and `word-spacing` of a text (CSS Text 3 §7), in HarfBuzz
/// positions (`Fonts.hb_units_per_px`).
///
/// As Chromium (measured in 1/64 px): the letter spacing goes after every
/// typographic character unit — a HarfBuzz cluster: a base and its marks, an
/// emoji — the last one of a line included (§7.2 puts half on each side and
/// none at a line's ends; Blink does not), a space included; the word spacing
/// after U+0020 and U+00A0 only (§7.1 also names U+1361, U+10100, U+10101,
/// U+1039F and U+1091F; Blink spaces none of them). A format character (Unicode
/// Cf, e.g. U+200B) gets neither (§7.2). The amount is added to the glyph's
/// advance before the text item's width is rounded (`ItemAdvance`), as Blink
/// adds it to the glyph's float advance.
const TextSpacing = struct {
    letter: i32 = 0,
    word: i32 = 0,

    fn of(font: zss.values.groups.Tag.ComputedValues(.font)) TextSpacing {
        const size = font.font_size.px_val();
        return .{ .letter = positions(font.letter_spacing.px(size)), .word = positions(font.word_spacing.px(size)) };
    }

    fn positions(px: f32) i32 {
        // Saturated: a spacing past ±32768 px is past what an i32 advance holds.
        const v = @round(@as(f64, px) * Fonts.hb_units_per_px);
        return @intFromFloat(std.math.clamp(v, @as(f64, std.math.minInt(i32)), @as(f64, std.math.maxInt(i32))));
    }

    fn isNone(s: TextSpacing) bool {
        return s.letter == 0 and s.word == 0;
    }

    /// The spacing after the cluster that starts at byte `cluster` of `text`.
    fn after(s: TextSpacing, text: []const u8, cluster: u32) i32 {
        const len = std.unicode.utf8ByteSequenceLength(text[cluster]) catch 1;
        const cp: u21 = std.unicode.utf8Decode(text[cluster..@min(text.len, cluster + len)]) catch std.unicode.replacement_character;
        if (hb.hb_unicode_general_category(hb.hb_unicode_funcs_get_default(), cp) == hb.HB_UNICODE_GENERAL_CATEGORY_FORMAT) return 0;
        return if (cp == ' ' or cp == 0xA0) s.letter +| s.word else s.letter;
    }
};

/// One shaped glyph as the shaping cache stores it: `advance` in HarfBuzz
/// positions (`Fonts.hb_units_per_px`, 16.16).
const ShapedGlyph = struct { index: GlyphIndex, advance: i32, cluster: u32, x_offset: i32 = 0, y_offset: i32 = 0 };

/// Where a text item's glyphs end so far: the exact sum of their advances (16.16)
/// and the layout units given out. Blink sums an item's advances in float and makes
/// its width a LayoutUnit rounded up (`ShapeResult::SnappedWidth`: `FromFloatCeil`);
/// each glyph here ends at the running sum rounded up, so an item — and any part of
/// it ending at a glyph — is as wide as that.
const ItemAdvance = struct {
    total: i64 = 0,
    placed: Unit = 0,

    /// The layout-unit advance of the next glyph, whose advance is `advance`.
    fn next(item: *ItemAdvance, advance: i32) Unit {
        item.total += advance;
        const end = unitsCeil(item.total);
        defer item.placed = end;
        return end -| item.placed;
    }
};

/// HarfBuzz positions to layout units, rounded up (saturated).
fn unitsCeil(positions: i64) Unit {
    const per_unit: i64 = @divExact(Fonts.hb_units_per_px, units_per_pixel);
    return zss.math.saturate(std.math.divCeil(i64, positions, per_unit) catch unreachable);
}

/// Per-layout word shaping cache (Blink's CachingWordShaper idea): text is
/// shaped one collapsed-whitespace-delimited run at a time, and on real
/// pages the same words and the single space recur thousands of times — a
/// 3000-row table shapes 18k runs of which ~1k are distinct. Keyed by the
/// HarfBuzz font, its current scale and the run's bytes; the result is the
/// same glyphs and advances `hb_shape` returns for that run (runs are shaped
/// without surrounding context, as before: the buffer is LTR/Latin). The
/// scale is part of the key because `Fonts.setFontSizeVariant` resizes one
/// `hb_font_t` in place for every size of a face — keyed on the pointer
/// alone, text shaped at 32px was reused at 16px ("R e a c t"). Reset at the
/// start of every layout, so a freed and reused font pointer can never hit.
/// The variation coordinates are part of the key too: a variable face's font is set to
/// each weight it serves in turn (`Fonts.setWeightVariation`).
const FontKey = struct { ptr: usize, x_scale: i32, y_scale: i32, coords: u64 };
fn fontKey(font: *hb.hb_font_t) FontKey {
    var x: c_int = 0;
    var y: c_int = 0;
    hb.hb_font_get_scale(font, &x, &y);
    var len: c_uint = 0;
    const coords = hb.hb_font_get_var_coords_normalized(font, &len);
    const coords_hash: u64 = if (len == 0 or coords == null) 0 else std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(coords[0..len]));
    return .{ .ptr = @intFromPtr(font), .x_scale = x, .y_scale = y, .coords = coords_hash };
}
/// `features` is the interned feature list's address (0 for `normal`): equal lists are
/// one pointer (`Environment.internFeatureList`).
const ShapeKey = struct { font: FontKey, features: usize, context: hb.hb_script_t, text: []const u8, levels: []const u8 = &.{} };
const ShapeKeyContext = struct {
    pub fn hash(_: ShapeKeyContext, key: ShapeKey) u64 {
        const seed = std.hash.Wyhash.hash(key.features ^ @as(u64, @intCast(key.context)), std.mem.asBytes(&key.font));
        return std.hash.Wyhash.hash(std.hash.Wyhash.hash(seed, key.text), key.levels);
    }
    pub fn eql(_: ShapeKeyContext, a: ShapeKey, b: ShapeKey) bool {
        return std.meta.eql(a.font, b.font) and a.features == b.features and a.context == b.context and std.mem.eql(u8, a.text, b.text) and std.mem.eql(u8, a.levels, b.levels);
    }
};
threadlocal var shape_arena: std.heap.ArenaAllocator = std.heap.ArenaAllocator.init(std.heap.page_allocator);
threadlocal var shape_cache: std.HashMapUnmanaged(ShapeKey, []const ShapedGlyph, ShapeKeyContext, 80) = .{};

const ExtentsKey = struct { font: FontKey, glyph: GlyphIndex };
threadlocal var extents_cache: std.AutoHashMapUnmanaged(ExtentsKey, struct { Unit, Unit }) = .{};

/// Forget every cached shaping result and glyph extent (called by
/// `Layout.run`).
pub fn resetShapeCache() void {
    shape_cache = .{};
    extents_cache = .{};
    feature_lists = .{};
    _ = shape_arena.reset(.retain_capacity);
}

/// Shape `text` with `font` and the OpenType features `features` (all of them:
/// `shapingFeatures`): a script run at a time (`scriptRuns`; `context` is the script
/// of the text before it), each with its script, the text around it as context.
/// Language: none is known to layout yet (the `lang` attribute is not followed); the
/// buffer's is "en", as before. `levels` (one per byte; null: all 0) are the bidi
/// levels: a run is split where they change and shaped right to left at an odd one,
/// its glyphs stored in logical order (HarfBuzz gives them in visual order).
fn shapeRun(buffer: *hb.hb_buffer_t, font: *hb.hb_font_t, text: []const u8, features: zss.values.types.FontFeatureSettings, context: hb.hb_script_t, levels: ?[]const u8) ![]const ShapedGlyph {
    const feature_list: []const zss.values.types.Feature = switch (features) {
        .normal => &.{},
        .list => |l| l.features,
    };
    // The context matters only to Common characters before the text's first script.
    const ctx: hb.hb_script_t = if (startsWithScript(text)) script_common else context;
    const key: ShapeKey = .{ .font = fontKey(font), .features = switch (features) {
        .normal => 0,
        .list => |l| @intFromPtr(l),
    }, .context = ctx, .text = text, .levels = levels orelse &.{} };
    if (shape_cache.get(key)) |hit| return hit;

    const arena = shape_arena.allocator();
    const all: c_uint = std.math.maxInt(c_uint);
    const hb_features: []hb.hb_feature_t = try arena.alloc(hb.hb_feature_t, feature_list.len);
    for (feature_list, hb_features) |f, *h| h.* = .{ .tag = hb.hb_tag_from_string(&f.tag, 4), .value = f.value, .start = 0, .end = all };
    // A web font's advances are whole pixels, as Blink positions glyphs without
    // subpixel positioning (`Fonts.createHintedHbFont`); so are its offsets.
    const whole_px = Fonts.wholePixelAdvances(font);

    var out: std.ArrayListUnmanaged(ShapedGlyph) = .{};
    var runs_buf: [16]ScriptRun = undefined;
    var runs: std.ArrayListUnmanaged(ScriptRun) = .initBuffer(&runs_buf);
    var runs_heap: std.ArrayListUnmanaged(ScriptRun) = .{};
    const run_list = try scriptRuns(text, ctx, &runs, &runs_heap, arena);
    var run_begin: u32 = 0;
    for (run_list) |run| {
        defer run_begin = run.end;
        // The run's pieces of one level.
        var piece_begin: u32 = run_begin;
        while (piece_begin < run.end) {
            var piece_end: u32 = run.end;
            if (levels) |lv| {
                piece_end = piece_begin + 1;
                while (piece_end < run.end and lv[piece_end] == lv[piece_begin]) piece_end += 1;
            }
            const rtl = if (levels) |lv| lv[piece_begin] & 1 != 0 else false;
            try shapePiece(buffer, font, text, piece_begin, piece_end, run.script, rtl, hb_features, whole_px, arena, &out);
            piece_begin = piece_end;
        }
    }
    const glyphs = out.items;
    try shape_cache.put(arena, .{ .font = key.font, .features = key.features, .context = ctx, .text = try arena.dupe(u8, text), .levels = try arena.dupe(u8, levels orelse &.{}) }, glyphs);
    return glyphs;
}

/// Shape `text[begin..end]` (the rest of `text` as context) in `script`, right to left
/// if `rtl`, and append its glyphs to `out` in logical order.
fn shapePiece(buffer: *hb.hb_buffer_t, font: *hb.hb_font_t, text: []const u8, begin: u32, end: u32, script: hb.hb_script_t, rtl: bool, hb_features: []const hb.hb_feature_t, whole_px: bool, arena: Allocator, out: *std.ArrayListUnmanaged(ShapedGlyph)) !void {
    const t_shape = Layout.now();
    assert(hb.hb_buffer_set_length(buffer, 0) != 0);
    hb.hb_buffer_set_direction(buffer, if (rtl) hb.HB_DIRECTION_RTL else hb.HB_DIRECTION_LTR);
    hb.hb_buffer_set_script(buffer, script);
    hb.hb_buffer_set_language(buffer, hb.hb_language_from_string("en", -1));
    hb.hb_buffer_add_utf8(buffer, text.ptr, @intCast(text.len), begin, @intCast(end - begin));
    if (hb.hb_buffer_allocation_successful(buffer) == 0) return error.OutOfMemory;
    hb.hb_shape(font, buffer, if (hb_features.len == 0) null else hb_features.ptr, @intCast(hb_features.len));
    Layout.profile.shape_ns +|= Layout.now() -| t_shape;
    Layout.profile.shape_calls +|= 1;

    var glyph_count: c_uint = 0;
    const glyph_infos = hb.hb_buffer_get_glyph_infos(buffer, &glyph_count);
    var pos_count: c_uint = 0;
    const glyph_positions = hb.hb_buffer_get_glyph_positions(buffer, &pos_count);
    assert(glyph_count == pos_count);
    try out.ensureUnusedCapacity(arena, glyph_count);
    // The advances as HarfBuzz gives them (16.16, kerning / GPOS included);
    // layout units are given out per text item (`ItemAdvance`).
    for (0..glyph_count) |n| {
        const i = if (rtl) glyph_count - 1 - n else n;
        const p = glyph_positions[i];
        out.appendAssumeCapacity(.{
            .index = glyph_infos[i].codepoint,
            .advance = if (whole_px) wholePx(p.x_advance) else p.x_advance,
            .cluster = glyph_infos[i].cluster,
            .x_offset = if (whole_px) wholePx(p.x_offset) else p.x_offset,
            .y_offset = if (whole_px) wholePx(p.y_offset) else p.y_offset,
        });
    }
}

fn wholePx(v: i32) i32 {
    const px: i32 = Fonts.hb_units_per_px;
    return @intCast(std.math.clamp(@divFloor(@as(i64, v) + px / 2, px) * px, std.math.minInt(i32), std.math.maxInt(i32)));
}

const script_common: hb.hb_script_t = hb.HB_SCRIPT_COMMON;

/// A script run: the text up to byte `end` (from the previous run's end) is in
/// `script`.
const ScriptRun = struct { end: u32, script: hb.hb_script_t };

/// The code point at `pos.*`, which moves past it; an ill-formed sequence (text from
/// script can hold lone surrogates as WTF-8) reads as one U+FFFD per byte, as
/// HarfBuzz reads it.
fn decodeAt(text: []const u8, pos: *usize) u21 {
    const at = pos.*;
    const len = std.unicode.utf8ByteSequenceLength(text[at]) catch {
        pos.* = at + 1;
        return 0xFFFD;
    };
    if (at + len <= text.len) if (std.unicode.utf8Decode(text[at .. at + len])) |cp| {
        pos.* = at + len;
        return cp;
    } else |_| {};
    pos.* = at + 1;
    return 0xFFFD;
}

/// Whether the first character of `text` is of a script (no Common character before it).
fn startsWithScript(text: []const u8) bool {
    if (text.len == 0) return false;
    if (text[0] < 0x80) return std.ascii.isAlphabetic(text[0]);
    var pos: usize = 0;
    const cp = decodeAt(text, &pos);
    return isRealScript(hb.hb_unicode_script(hb.hb_unicode_funcs_get_default(), cp));
}

/// `text` is ASCII; whether it has a letter (Latin).
fn asciiInfo(text: []const u8) struct { ascii: bool, letter: bool } {
    var letter = false;
    for (text) |b| {
        if (b >= 0x80) return .{ .ascii = false, .letter = false };
        letter = letter or std.ascii.isAlphabetic(b);
    }
    return .{ .ascii = true, .letter = letter };
}

fn isRealScript(script: hb.hb_script_t) bool {
    return script != hb.HB_SCRIPT_COMMON and script != hb.HB_SCRIPT_INHERITED and script != hb.HB_SCRIPT_UNKNOWN;
}

/// The script runs of `text` (UAX #24 Script property; the run rules of Blink's
/// `ScriptRunIterator`): a character of a script (other than Common, Inherited and
/// Unknown) different from the run's starts a new run; Inherited characters (combining
/// marks) and Common ones (spaces, punctuation, digits) stay in the run they follow;
/// Common characters before the first character of a script take `context` when it is
/// a script (the text before them was of it), else that first script; a closing
/// bracket takes the script of the opening bracket it pairs with (UAX #9 BD16
/// pairs, by `Bidi_Paired_Bracket`: HarfBuzz's mirroring). Text of no script at all
/// is one Common run.
fn scriptRuns(text: []const u8, context: hb.hb_script_t, small: *std.ArrayListUnmanaged(ScriptRun), heap: *std.ArrayListUnmanaged(ScriptRun), arena: Allocator) ![]const ScriptRun {
    // ASCII (most text): Latin and Common only, one run unless Common characters
    // before the first letter belong to another script's run (`context`).
    const info = asciiInfo(text);
    if (info.ascii) {
        if (!info.letter) {
            small.appendAssumeCapacity(.{ .end = @intCast(text.len), .script = if (isRealScript(context)) context else script_common });
            return small.items;
        }
        if (!isRealScript(context) or context == hb.HB_SCRIPT_LATIN or startsWithScript(text)) {
            small.appendAssumeCapacity(.{ .end = @intCast(text.len), .script = hb.HB_SCRIPT_LATIN });
            return small.items;
        }
    }
    const funcs = hb.hb_unicode_funcs_get_default();
    var use_heap = false;
    const Ctx = struct {
        fn append(sm: *std.ArrayListUnmanaged(ScriptRun), hp: *std.ArrayListUnmanaged(ScriptRun), uh: *bool, a: Allocator, run: ScriptRun) !void {
            if (!uh.* and sm.unusedCapacitySlice().len > 0) return sm.appendAssumeCapacity(run);
            if (!uh.*) {
                try hp.appendSlice(a, sm.items);
                uh.* = true;
            }
            try hp.append(a, run);
        }
    };
    // Open brackets awaiting their pair: the closing bracket and the run script
    // when the opening one was met (Common: not yet resolved).
    const Open = struct { close: u21, script: hb.hb_script_t };
    var opens: [32]Open = undefined;
    var open_len: usize = 0;

    var current: hb.hb_script_t = if (isRealScript(context)) context else script_common;
    var pos: usize = 0;
    while (pos < text.len) {
        const at: u32 = @intCast(pos);
        const cp = decodeAt(text, &pos);
        var script = hb.hb_unicode_script(funcs, cp);
        if (!isRealScript(script)) {
            const gc = hb.hb_unicode_general_category(funcs, cp);
            if (gc == hb.HB_UNICODE_GENERAL_CATEGORY_OPEN_PUNCTUATION) {
                const mirror = hb.hb_unicode_mirroring(funcs, cp);
                if (mirror != cp and open_len < opens.len) {
                    opens[open_len] = .{ .close = @intCast(mirror), .script = current };
                    open_len += 1;
                }
                continue;
            }
            if (gc != hb.HB_UNICODE_GENERAL_CATEGORY_CLOSE_PUNCTUATION) continue;
            // Its opening bracket: the innermost open one it pairs with (BD16 drops
            // the ones above it).
            var k = open_len;
            while (k > 0 and opens[k - 1].close != cp) k -= 1;
            if (k == 0) continue;
            open_len = k - 1;
            script = opens[k - 1].script;
            if (!isRealScript(script)) continue;
        }
        if (!isRealScript(current)) {
            // The run so far had no script: it is this one's, and so are the
            // brackets opened in it.
            current = script;
            for (opens[0..open_len]) |*o| if (!isRealScript(o.script)) {
                o.script = script;
            };
            continue;
        }
        if (script == current) continue;
        if (at > 0) try Ctx.append(small, heap, &use_heap, arena, .{ .end = at, .script = current });
        current = script;
    }
    try Ctx.append(small, heap, &use_heap, arena, .{ .end = @intCast(text.len), .script = current });
    return if (use_heap) heap.items else small.items;
}

/// The script runs of `text` end in, for the text after it (`scriptRuns`).
fn lastScript(text: []const u8, context: hb.hb_script_t) hb.hb_script_t {
    const info = asciiInfo(text);
    if (info.ascii) return if (info.letter) hb.HB_SCRIPT_LATIN else context;
    const funcs = hb.hb_unicode_funcs_get_default();
    var pos: usize = 0;
    var last = context;
    while (pos < text.len) {
        const cp = decodeAt(text, &pos);
        const script = hb.hb_unicode_script(funcs, cp);
        if (isRealScript(script)) last = script;
    }
    return last;
}

/// Append one shaped glyph (a glyph index 0 — no glyph in the font — carries a
/// ZeroGlyphIndex special after it).
fn appendShapedGlyph(box_tree: BoxTreeManaged, ifc: *Ifc, sg: ShapedGlyph, advance: Unit, src: u32) !void {
    const allocator = box_tree.ptr.allocator;
    const glyph_index = sg.index;
    if (sg.x_offset != 0 or sg.y_offset != 0)
        try ifc.glyph_offsets.append(allocator, .{ .glyph = @intCast(ifc.glyphs.len), .x = sg.x_offset, .y = sg.y_offset });
    try ifc.glyphs.append(allocator, .{
        .index = glyph_index,
        .metrics = .{ .offset = 0, .advance = advance, .width = 0 },
        .src = src,
    });
    if (glyph_index == 0) {
        const special: Ifc.Special = .{ .kind = .ZeroGlyphIndex, .data = undefined };
        try ifc.glyphs.append(allocator, .{ .index = @bitCast(special), .metrics = undefined, .src = src });
    }
}

fn setDataRootInlineBox(ifc: *const Ifc, inline_box_index: Ifc.Size) void {
    const ifc_slice = ifc.slice();
    ifc_slice.items(.node)[inline_box_index] = null;
    ifc_slice.items(.inline_start)[inline_box_index] = .{};
    ifc_slice.items(.inline_end)[inline_box_index] = .{};
    ifc_slice.items(.block_start)[inline_box_index] = .{};
    ifc_slice.items(.block_end)[inline_box_index] = .{};
    ifc_slice.items(.margins)[inline_box_index] = .{};
    ifc_slice.items(.background)[inline_box_index] = .{};
    ifc_slice.items(.insets)[inline_box_index] = .{ .x = 0, .y = 0 };
    ifc_slice.items(.font_color)[inline_box_index] = .transparent;
}

fn setDataInlineBox(computer: *StyleComputer, ifc: Ifc.Slice, inline_box_index: Ifc.Size, node: NodeId, percentage_base_unit: Unit) void {
    // TODO: Also use the logical properties ('padding-inline-start', 'border-block-end', etc.).
    const env = computer.env;
    // Font-relative lengths against the element's font (CSS Values 4 §6.1).
    const basis = computer.fontBasis(.box_gen);
    const specified = .{
        .horizontal_edges = resolveHorizontalEdgesEm(computer.getSpecifiedValue(.box_gen, .horizontal_edges), basis),
        .vertical_edges = resolveVerticalEdgesEm(computer.getSpecifiedValue(.box_gen, .vertical_edges), basis),
        .border_styles = computer.getSpecifiedValue(.box_gen, .border_styles),
    };

    var computed: struct {
        horizontal_edges: ComputedValues(.horizontal_edges),
        vertical_edges: ComputedValues(.vertical_edges),
    } = undefined;

    var used: struct {
        margin_inline_start: Unit,
        border_inline_start: Unit,
        padding_inline_start: Unit,
        margin_inline_end: Unit,
        border_inline_end: Unit,
        padding_inline_end: Unit,
        border_block_start: Unit,
        padding_block_start: Unit,
        border_block_end: Unit,
        padding_block_end: Unit,
    } = undefined;

    switch (specified.horizontal_edges.margin_left) {
        .px => |value| {
            computed.horizontal_edges.margin_left = .{ .px = value };
            used.margin_inline_start = solve.length(.px, value);
        },
        .percentage => |value| {
            computed.horizontal_edges.margin_left = .{ .percentage = value };
            used.margin_inline_start = solve.percentage(value, percentage_base_unit);
        },
        .calc => |value| {
            computed.horizontal_edges.margin_left = .{ .calc = value };
            used.margin_inline_start = solve.calc(env, value, percentage_base_unit).?;
        },
        .auto => {
            computed.horizontal_edges.margin_left = .auto;
            used.margin_inline_start = 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    {
        const multiplier = solve.borderWidthMultiplier(specified.border_styles.left);
        switch (solve.borderWidthCalcPx(computer.env, specified.horizontal_edges.border_left)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.horizontal_edges.border_left = .{ .px = width };
                used.border_inline_start = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.horizontal_edges.border_left = .{ .px = width };
                used.border_inline_start = solve.positiveLength(.px, width);
            },
        }
    }
    switch (specified.horizontal_edges.padding_left) {
        .px => |value| {
            computed.horizontal_edges.padding_left = .{ .px = value };
            used.padding_inline_start = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.horizontal_edges.padding_left = .{ .percentage = value };
            used.padding_inline_start = solve.positivePercentage(value, percentage_base_unit);
        },
        .calc => |value| {
            computed.horizontal_edges.padding_left = .{ .calc = value };
            used.padding_inline_start = solve.positiveCalc(env, value, percentage_base_unit).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.horizontal_edges.margin_right) {
        .px => |value| {
            computed.horizontal_edges.margin_right = .{ .px = value };
            used.margin_inline_end = solve.length(.px, value);
        },
        .percentage => |value| {
            computed.horizontal_edges.margin_right = .{ .percentage = value };
            used.margin_inline_end = solve.percentage(value, percentage_base_unit);
        },
        .calc => |value| {
            computed.horizontal_edges.margin_right = .{ .calc = value };
            used.margin_inline_end = solve.calc(env, value, percentage_base_unit).?;
        },
        .auto => {
            computed.horizontal_edges.margin_right = .auto;
            used.margin_inline_end = 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    {
        const multiplier = solve.borderWidthMultiplier(specified.border_styles.right);
        switch (solve.borderWidthCalcPx(computer.env, specified.horizontal_edges.border_right)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.horizontal_edges.border_right = .{ .px = width };
                used.border_inline_end = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.horizontal_edges.border_right = .{ .px = width };
                used.border_inline_end = solve.positiveLength(.px, width);
            },
        }
    }
    switch (specified.horizontal_edges.padding_right) {
        .px => |value| {
            computed.horizontal_edges.padding_right = .{ .px = value };
            used.padding_inline_end = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.horizontal_edges.padding_right = .{ .percentage = value };
            used.padding_inline_end = solve.positivePercentage(value, percentage_base_unit);
        },
        .calc => |value| {
            computed.horizontal_edges.padding_right = .{ .calc = value };
            used.padding_inline_end = solve.positiveCalc(env, value, percentage_base_unit).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }

    {
        const multiplier = solve.borderWidthMultiplier(specified.border_styles.top);
        switch (solve.borderWidthCalcPx(computer.env, specified.vertical_edges.border_top)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.vertical_edges.border_top = .{ .px = width };
                used.border_block_start = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.vertical_edges.border_top = .{ .px = width };
                used.border_block_start = solve.positiveLength(.px, width);
            },
        }
    }
    switch (specified.vertical_edges.padding_top) {
        .px => |value| {
            computed.vertical_edges.padding_top = .{ .px = value };
            used.padding_block_start = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.vertical_edges.padding_top = .{ .percentage = value };
            used.padding_block_start = solve.positivePercentage(value, percentage_base_unit);
        },
        .calc => |value| {
            computed.vertical_edges.padding_top = .{ .calc = value };
            used.padding_block_start = solve.positiveCalc(env, value, percentage_base_unit).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    {
        const multiplier = solve.borderWidthMultiplier(specified.border_styles.bottom);
        switch (solve.borderWidthCalcPx(computer.env, specified.vertical_edges.border_bottom)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.vertical_edges.border_bottom = .{ .px = width };
                used.border_block_end = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.vertical_edges.border_bottom = .{ .px = width };
                used.border_block_end = solve.positiveLength(.px, width);
            },
        }
    }
    switch (specified.vertical_edges.padding_bottom) {
        .px => |value| {
            computed.vertical_edges.padding_bottom = .{ .px = value };
            used.padding_block_end = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.vertical_edges.padding_bottom = .{ .percentage = value };
            used.padding_block_end = solve.positivePercentage(value, percentage_base_unit);
        },
        .calc => |value| {
            computed.vertical_edges.padding_bottom = .{ .calc = value };
            used.padding_block_end = solve.positiveCalc(env, value, percentage_base_unit).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }

    computed.vertical_edges.margin_top = specified.vertical_edges.margin_top;
    computed.vertical_edges.margin_bottom = specified.vertical_edges.margin_bottom;

    computer.setComputedValue(.box_gen, .horizontal_edges, computed.horizontal_edges);
    computer.setComputedValue(.box_gen, .vertical_edges, computed.vertical_edges);
    computer.setComputedValue(.box_gen, .border_styles, specified.border_styles);

    ifc.items(.node)[inline_box_index] = node;
    ifc.items(.inline_start)[inline_box_index] = .{ .border = used.border_inline_start, .padding = used.padding_inline_start };
    ifc.items(.inline_end)[inline_box_index] = .{ .border = used.border_inline_end, .padding = used.padding_inline_end };
    ifc.items(.block_start)[inline_box_index] = .{ .border = used.border_block_start, .padding = used.padding_block_start };
    ifc.items(.block_end)[inline_box_index] = .{ .border = used.border_block_end, .padding = used.padding_block_end };
    ifc.items(.margins)[inline_box_index] = .{ .start = used.margin_inline_start, .end = used.margin_inline_end };
}

pub fn writeInlineBoxCosmetic(layout: *Layout, ifc: *Ifc, inline_box_index: Ifc.Size, node: NodeId) void {
    const bgc = layout.computer.box_gen_stage.nodes[@intCast(node.value)];
    if (bgc.font) |font| ifc.slice().items(.visibility)[inline_box_index] = font.visibility;
    const color_specified = bgc.color orelse return;
    _, const used_color = solve.colorProperty(color_specified);

    const ifc_slice = ifc.slice();

    if (bgc.border_colors) |bc| {
        const border_colors = solve.borderColors(bc, used_color);
        ifc_slice.items(.inline_start)[inline_box_index].border_color = border_colors.left;
        ifc_slice.items(.inline_end)[inline_box_index].border_color = border_colors.right;
        ifc_slice.items(.block_start)[inline_box_index].border_color = border_colors.top;
        ifc_slice.items(.block_end)[inline_box_index].border_color = border_colors.bottom;
    }

    ifc_slice.items(.font_color)[inline_box_index] = used_color;

    if (bgc.background_color) |bg_color| {
        if (bgc.background_clip) |bg_clip| {
            if (bgc.background) |bg| {
                const clips = bg_clip.clip;
                const background_clip = clips[(bg.image.len - 1) % clips.len];
                ifc_slice.items(.background)[inline_box_index] = solve.inlineBoxBackground(bg_color.color, background_clip, used_color);
            }
        }
    }
}

fn inlineBlockSolveSizes(
    computer: *StyleComputer,
    position: BoxTree.BoxStyle.Position,
    containing_block_size: ContainingBlockSize,
) BlockUsedSizes {
    // Font-relative lengths against the element's font (CSS Values 4 §6.1).
    const specified = flow.resolveBlockEm(BlockComputedSizes{
        .content_width = computer.getSpecifiedValue(.box_gen, .content_width),
        .horizontal_edges = computer.getSpecifiedValue(.box_gen, .horizontal_edges),
        .content_height = computer.getSpecifiedValue(.box_gen, .content_height),
        .vertical_edges = computer.getSpecifiedValue(.box_gen, .vertical_edges),
        .insets = computer.getSpecifiedValue(.box_gen, .insets),
    }, computer.fontBasis(.box_gen));
    const border_styles = computer.getSpecifiedValue(.box_gen, .border_styles);
    const env = computer.env;
    var computed: BlockComputedSizes = undefined;
    var used: BlockUsedSizes = undefined;
    used.was_auto_inline_size = false;
    used.scrollbar_gutters = .{ 0, 0 };
    used.intrinsic = flow.intrinsicFlags(env, specified);
    flow.setContainment(computer, &used.intrinsic);
    flow.setContentAlignment(computer, &used.intrinsic);
    used.percent_width = flow.percentWidth(env, specified);
    used.specified_margins = flow.specifiedMargins(env, specified);

    // TODO: Also use the logical properties ('padding-inline-start', 'border-block-end', etc.).

    {
        const multiplier = solve.borderWidthMultiplier(border_styles.left);
        switch (solve.borderWidthCalcPx(computer.env, specified.horizontal_edges.border_left)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.horizontal_edges.border_left = .{ .px = width };
                used.border_inline_start = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.horizontal_edges.border_left = .{ .px = width };
                used.border_inline_start = solve.positiveLength(.px, width);
            },
        }
    }
    {
        const multiplier = solve.borderWidthMultiplier(border_styles.right);
        switch (solve.borderWidthCalcPx(computer.env, specified.horizontal_edges.border_right)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.horizontal_edges.border_right = .{ .px = width };
                used.border_inline_end = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.horizontal_edges.border_right = .{ .px = width };
                used.border_inline_end = solve.positiveLength(.px, width);
            },
        }
    }
    switch (specified.horizontal_edges.padding_left) {
        .px => |value| {
            computed.horizontal_edges.padding_left = .{ .px = value };
            used.padding_inline_start = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.horizontal_edges.padding_left = .{ .percentage = value };
            used.padding_inline_start = solve.positivePercentage(value, containing_block_size.width);
        },
        .calc => |value| {
            computed.horizontal_edges.padding_left = .{ .calc = value };
            used.padding_inline_start = solve.positiveCalc(env, value, containing_block_size.width).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.horizontal_edges.padding_right) {
        .px => |value| {
            computed.horizontal_edges.padding_right = .{ .px = value };
            used.padding_inline_end = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.horizontal_edges.padding_right = .{ .percentage = value };
            used.padding_inline_end = solve.positivePercentage(value, containing_block_size.width);
        },
        .calc => |value| {
            computed.horizontal_edges.padding_right = .{ .calc = value };
            used.padding_inline_end = solve.positiveCalc(env, value, containing_block_size.width).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.horizontal_edges.margin_left) {
        .px => |value| {
            computed.horizontal_edges.margin_left = .{ .px = value };
            used.setValue(.margin_inline_start, solve.length(.px, value));
        },
        .percentage => |value| {
            computed.horizontal_edges.margin_left = .{ .percentage = value };
            used.setValue(.margin_inline_start, solve.percentage(value, containing_block_size.width));
        },
        .calc => |value| {
            computed.horizontal_edges.margin_left = .{ .calc = value };
            used.setValue(.margin_inline_start, solve.calc(env, value, containing_block_size.width).?);
        },
        .auto => {
            computed.horizontal_edges.margin_left = .auto;
            used.setValue(.margin_inline_start, 0);
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.horizontal_edges.margin_right) {
        .px => |value| {
            computed.horizontal_edges.margin_right = .{ .px = value };
            used.setValue(.margin_inline_end, solve.length(.px, value));
        },
        .percentage => |value| {
            computed.horizontal_edges.margin_right = .{ .percentage = value };
            used.setValue(.margin_inline_end, solve.percentage(value, containing_block_size.width));
        },
        .calc => |value| {
            computed.horizontal_edges.margin_right = .{ .calc = value };
            used.setValue(.margin_inline_end, solve.calc(env, value, containing_block_size.width).?);
        },
        .auto => {
            computed.horizontal_edges.margin_right = .auto;
            used.setValue(.margin_inline_end, 0);
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.content_width.min_width) {
        .auto => {
            computed.content_width.min_width = .auto;
            used.min_inline_size = 0;
        },
        .px => |value| {
            computed.content_width.min_width = .{ .px = value };
            used.min_inline_size = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.content_width.min_width = .{ .percentage = value };
            used.min_inline_size = solve.positivePercentage(value, containing_block_size.width);
        },
        .calc => |value| {
            computed.content_width.min_width = .{ .calc = value };
            used.min_inline_size = solve.positiveCalc(env, value, containing_block_size.width).?;
        },
        // CSS Sizing 3 §3.2 keywords: lengths when the box is finished
        // (`sizing.settleInline`); `stretch` below (`flow.solveStretchSizes`).
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_width.min_width = tag;
            used.min_inline_size = 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.content_width.max_width) {
        .px => |value| {
            computed.content_width.max_width = .{ .px = value };
            used.max_inline_size = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.content_width.max_width = .{ .percentage = value };
            used.max_inline_size = solve.positivePercentage(value, containing_block_size.width);
        },
        .calc => |value| {
            computed.content_width.max_width = .{ .calc = value };
            used.max_inline_size = solve.positiveCalc(env, value, containing_block_size.width).?;
        },
        .none => {
            computed.content_width.max_width = .none;
            used.max_inline_size = std.math.maxInt(Unit);
        },
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_width.max_width = tag;
            used.max_inline_size = std.math.maxInt(Unit);
        },
        .em => unreachable,
        .rem => unreachable,
    }

    switch (specified.content_width.width) {
        .px => |value| {
            computed.content_width.width = .{ .px = value };
            used.setValue(.inline_size, solve.positiveLength(.px, value));
        },
        .percentage => |value| {
            computed.content_width.width = .{ .percentage = value };
            used.setValue(.inline_size, solve.positivePercentage(value, containing_block_size.width));
        },
        .calc => |value| {
            computed.content_width.width = .{ .calc = value };
            used.setValue(.inline_size, solve.positiveCalc(env, value, containing_block_size.width).?);
        },
        .auto => {
            computed.content_width.width = .auto;
            used.setAuto(.inline_size);
        },
        // Shrunk to fit like `auto`, then sized by the keyword.
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_width.width = tag;
            used.setAuto(.inline_size);
        },
        .em => unreachable,
        .rem => unreachable,
    }
    flow.addScrollbarGutters(computer, specified.content_width.box_sizing, &used);

    {
        const multiplier = solve.borderWidthMultiplier(border_styles.top);
        switch (solve.borderWidthCalcPx(computer.env, specified.vertical_edges.border_top)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.vertical_edges.border_top = .{ .px = width };
                used.border_block_start = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.vertical_edges.border_top = .{ .px = width };
                used.border_block_start = solve.positiveLength(.px, width);
            },
        }
    }
    {
        const multiplier = solve.borderWidthMultiplier(border_styles.bottom);
        switch (solve.borderWidthCalcPx(computer.env, specified.vertical_edges.border_bottom)) {
            .px => |value| {
                const width = solve.snapBorderWidth(value) * multiplier;
                computed.vertical_edges.border_bottom = .{ .px = width };
                used.border_block_end = solve.positiveLength(.px, width);
            },
            // Font-relative widths were resolved with the other edges.
            .em, .rem, .calc => unreachable,
            inline .thin, .medium, .thick => |_, tag| {
                const width = solve.borderWidth(tag) * multiplier;
                computed.vertical_edges.border_bottom = .{ .px = width };
                used.border_block_end = solve.positiveLength(.px, width);
            },
        }
    }
    switch (specified.vertical_edges.padding_top) {
        .px => |value| {
            computed.vertical_edges.padding_top = .{ .px = value };
            used.padding_block_start = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.vertical_edges.padding_top = .{ .percentage = value };
            used.padding_block_start = solve.positivePercentage(value, containing_block_size.width);
        },
        .calc => |value| {
            computed.vertical_edges.padding_top = .{ .calc = value };
            used.padding_block_start = solve.positiveCalc(env, value, containing_block_size.width).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.vertical_edges.padding_bottom) {
        .px => |value| {
            computed.vertical_edges.padding_bottom = .{ .px = value };
            used.padding_block_end = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.vertical_edges.padding_bottom = .{ .percentage = value };
            used.padding_block_end = solve.positivePercentage(value, containing_block_size.width);
        },
        .calc => |value| {
            computed.vertical_edges.padding_bottom = .{ .calc = value };
            used.padding_block_end = solve.positiveCalc(env, value, containing_block_size.width).?;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.vertical_edges.margin_top) {
        .px => |value| {
            computed.vertical_edges.margin_top = .{ .px = value };
            used.margin_block_start = solve.length(.px, value);
        },
        .percentage => |value| {
            computed.vertical_edges.margin_top = .{ .percentage = value };
            used.margin_block_start = solve.percentage(value, containing_block_size.width);
        },
        .calc => |value| {
            computed.vertical_edges.margin_top = .{ .calc = value };
            used.margin_block_start = solve.calc(env, value, containing_block_size.width).?;
        },
        .auto => {
            computed.vertical_edges.margin_top = .auto;
            used.margin_block_start = 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.vertical_edges.margin_bottom) {
        .px => |value| {
            computed.vertical_edges.margin_bottom = .{ .px = value };
            used.margin_block_end = solve.length(.px, value);
        },
        .percentage => |value| {
            computed.vertical_edges.margin_bottom = .{ .percentage = value };
            used.margin_block_end = solve.percentage(value, containing_block_size.width);
        },
        .calc => |value| {
            computed.vertical_edges.margin_bottom = .{ .calc = value };
            used.margin_block_end = solve.calc(env, value, containing_block_size.width).?;
        },
        .auto => {
            computed.vertical_edges.margin_bottom = .auto;
            used.margin_block_end = 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.content_height.min_height) {
        .auto => {
            computed.content_height.min_height = .auto;
            used.min_block_size = 0;
        },
        .px => |value| {
            computed.content_height.min_height = .{ .px = value };
            used.min_block_size = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.content_height.min_height = .{ .percentage = value };
            used.min_block_size = if (containing_block_size.height) |h|
                solve.positivePercentage(value, h)
            else
                0;
        },
        .calc => |value| {
            computed.content_height.min_height = .{ .calc = value };
            used.min_block_size = solve.positiveCalc(env, value, containing_block_size.height) orelse 0;
        },
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_height.min_height = tag;
            used.min_block_size = 0;
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.content_height.max_height) {
        .px => |value| {
            computed.content_height.max_height = .{ .px = value };
            used.max_block_size = solve.positiveLength(.px, value);
        },
        .percentage => |value| {
            computed.content_height.max_height = .{ .percentage = value };
            used.max_block_size = if (containing_block_size.height) |h|
                solve.positivePercentage(value, h)
            else
                std.math.maxInt(Unit);
        },
        .calc => |value| {
            computed.content_height.max_height = .{ .calc = value };
            used.max_block_size = solve.positiveCalc(env, value, containing_block_size.height) orelse std.math.maxInt(Unit);
        },
        .none => {
            computed.content_height.max_height = .none;
            used.max_block_size = std.math.maxInt(Unit);
        },
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_height.max_height = tag;
            used.max_block_size = std.math.maxInt(Unit);
        },
        .em => unreachable,
        .rem => unreachable,
    }
    switch (specified.content_height.height) {
        .px => |value| {
            computed.content_height.height = .{ .px = value };
            used.setValue(.block_size, solve.positiveLength(.px, value));
        },
        .percentage => |value| {
            computed.content_height.height = .{ .percentage = value };
            if (containing_block_size.height) |h|
                used.setValue(.block_size, solve.positivePercentage(value, h))
            else
                used.setAuto(.block_size);
        },
        .calc => |value| {
            computed.content_height.height = .{ .calc = value };
            if (solve.positiveCalc(env, value, containing_block_size.height)) |h|
                used.setValue(.block_size, h)
            else
                used.setAuto(.block_size);
        },
        .auto => {
            computed.content_height.height = .auto;
            used.setAuto(.block_size);
        },
        // The automatic size on the block axis (CSS Sizing 3 §3.2).
        inline .min_content, .max_content, .fit_content, .stretch => |_, tag| {
            computed.content_height.height = tag;
            used.setAuto(.block_size);
        },
        .em => unreachable,
        .rem => unreachable,
    }

    computed.insets = solve.insets(specified.insets);
    flow.solveInsets(computed.insets, position, &used);

    // box-sizing: border-box (CSS Box Sizing §4) — a specified width/height
    // includes padding and border; the engine works in content-box sizes.
    // Same adjustment as flow.solveAllSizes; inline-blocks used to skip it,
    // so a `box-sizing: border-box` input/button was padding+border wider
    // than its specified width.
    computed.content_width.box_sizing = specified.content_width.box_sizing;
    computed.content_width.aspect_ratio = specified.content_width.aspect_ratio;
    if (specified.content_width.box_sizing == .border_box) {
        // The sizes were clamped as border-box sizes when set; from here on the
        // limits are the content box's.
        flow.borderBoxMinMax(&used);
        if (used.get(.inline_size)) |w| {
            const h_adjustment = used.border_inline_start +| used.border_inline_end +|
                used.padding_inline_start +| used.padding_inline_end;
            used.setValue(.inline_size, @max(0, w -| h_adjustment));
        }
        if (used.get(.block_size)) |h| {
            const v_adjustment = used.border_block_start +| used.border_block_end +|
                used.padding_block_start +| used.padding_block_end;
            used.setValue(.block_size, @max(0, h -| v_adjustment));
        }
    }
    // CSS Sizing 3 §4.2: `stretch` fills the containing block.
    flow.solveStretchSizes(&used, containing_block_size.width, containing_block_size.height, .{});
    // An atomic inline replaced element (CSS 2.1 §10.3.2, §10.6.2).
    replaced.applyNaturalSize(env, computer.current.node, &used, used.isAuto(.inline_size), flow.stretchWidth(used, containing_block_size.width), specified.content_width.aspect_ratio, specified.content_width.box_sizing);
    flow.applyAspectRatio(computer, specified, &used);
    flow.settleRatioBlockSize(&used);
    // The specified width before its limits, as `flow.solveAllSizes` keeps it: a
    // percentage `min-width` / `max-width` limits it anew against every containing
    // block, and the box's intrinsic contributions take it with the limits of their
    // constraint (CSS Sizing 3 §5.2.1, `intrinsic.zig`).
    if (used.intrinsic.width == .fixed and !used.intrinsic.own_width_auto and used.get(.inline_size) != null) {
        const w: ?Unit = switch (specified.content_width.width) {
            .px => |value| solve.positiveLength(.px, value),
            .calc => |value| solve.positiveCalc(env, value, containing_block_size.width),
            else => null,
        };
        if (w) |width| used.intrinsic.specified_inline_size = if (specified.content_width.box_sizing == .border_box)
            @max(0, width -| (used.border_inline_start +| used.border_inline_end +| used.padding_inline_start +| used.padding_inline_end))
        else
            width;
    }

    computer.setComputedValue(.box_gen, .content_width, computed.content_width);
    computer.setComputedValue(.box_gen, .horizontal_edges, computed.horizontal_edges);
    computer.setComputedValue(.box_gen, .content_height, computed.content_height);
    computer.setComputedValue(.box_gen, .vertical_edges, computed.vertical_edges);
    computer.setComputedValue(.box_gen, .insets, computed.insets);
    computer.setComputedValue(.box_gen, .border_styles, border_styles);

    return used;
}

fn ifcSolveMetrics(ifc: *Ifc, subtree: Subtree.View, fonts: *const Fonts) void {
    var font = fonts.get(ifc.font);
    const ifc_slice = ifc.slice();
    const glyphs_slice = ifc.glyphs.slice();
    const runs = ifc.font_runs.items;

    // Track the current font run: each run's extents must come from the face
    // (weight/style variant) and size it was shaped with — glyph indices are
    // per face. Runs cover text glyphs only; special glyphs (BoxStart, etc.)
    // fall between runs.
    var run_idx: usize = 0;
    var current_run: ?usize = null;

    var i: usize = 0;
    while (i < glyphs_slice.len) : (i += 1) {
        const glyph_index = glyphs_slice.items(.index)[i];
        const metrics = &glyphs_slice.items(.metrics)[i];

        if (glyph_index == 0) {
            i +|= 1;
            const special = Ifc.Special.decode(glyphs_slice.items(.index)[i]);
            const kind = @as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(special.kind)));
            switch (kind) {
                .ZeroGlyphIndex => {
                    // Advance already stored from hb_shape; fill extents only.
                    setMetricsGlyphExtents(metrics, font, 0);
                },
                .BoxStart => {
                    const inline_box_index = @as(Ifc.Size, special.data);
                    setMetricsBoxStart(metrics, ifc_slice, inline_box_index);
                },
                .BoxEnd => {
                    const inline_box_index = @as(Ifc.Size, special.data);
                    setMetricsBoxEnd(metrics, ifc_slice, inline_box_index);
                },
                .InlineBlock => {
                    const block_box_index = @as(Subtree.Size, special.data);
                    setMetricsInlineBlock(metrics, subtree, block_box_index);
                },
                .LineBreak => setMetricsLineBreak(metrics),
                // Advance set by line breaking (the next tab stop).
                .Tab => metrics.* = .{ .offset = 0, .advance = 0, .width = 0 },
                // Out of flow, a float: no space in the line.
                .OutOfFlowInline, .OutOfFlowBlock, .Float => metrics.* = .{ .offset = 0, .advance = 0, .width = 0 },
                .Symbol => {
                    const w = ifc.symbols.items[special.data].width;
                    metrics.* = .{ .offset = 0, .advance = w, .width = w };
                },
            }
        } else {
            // Advance to the font run covering this glyph; restore its face and size.
            while (run_idx < runs.len and runs[run_idx].glyph_end <= i) {
                run_idx +|= 1;
            }
            if (run_idx < runs.len and i >= runs[run_idx].glyph_start and current_run != run_idx) {
                current_run = run_idx;
                const run = runs[run_idx];
                if (run.hb_font) |run_font| {
                    font = run_font;
                    Fonts.setFaceSize(run.ft_face.?, run_font, run.font_size);
                    Fonts.setVariations(run_font, run.variation);
                }
            }
            // Advance already stored from hb_shape; fill extents only.
            setMetricsGlyphExtents(metrics, font, glyph_index);
        }
    }
}

/// Compute the max-content inline size of an IFC from its shaped glyphs.
/// CSS Box Sizing §5: max-content = size if no soft wrap opportunities were taken.
/// The lines of `ifc` are about to be split again, in a containing block `width`
/// wide that is not the one its atomic inline-level boxes were sized in: each takes
/// the width it has there (`sizing.atomicInlineSize`: a percentage, a shrink-to-fit
/// width, a `<box-size>` keyword), its content is laid out at it, and its place in
/// the line (the metrics of its glyph) follows.
pub fn resizeInlineBlocks(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, ifc: *Ifc, width: Unit) void {
    if (!ifc.has_inline_blocks) return;
    const glyphs = ifc.glyphs.slice();
    const indices = glyphs.items(.index);
    var i: usize = 0;
    while (i + 1 < glyphs.len) : (i += 1) {
        if (indices[i] != 0) continue;
        const special = Ifc.Special.decode(indices[i + 1]);
        if (special.kind == .InlineBlock) {
            const block: Subtree.Size = special.data;
            if (subtree.items(.type)[block] == .block) {
                relayout.resizeItem(layout, subtree, subtree_id, block, sizing.atomicInlineSize(layout, subtree, subtree_id, block, width));
                setMetricsInlineBlock(&glyphs.items(.metrics)[i], subtree, block);
            }
        }
        i += 1;
    }
}

/// This is the sum of all glyph advances — everything on one line.
/// Includes inline-block/inline-flex element widths (InlineBlock specials).
pub fn computeMaxContentWidth(ifc: *const Ifc, subtree: ?Subtree.View) Unit {
    if (ifc.glyphs.len == 0) return 0;
    const glyphs = ifc.glyphs.slice();
    const indices = glyphs.items(.index);
    const metrics = glyphs.items(.metrics);

    var total: Unit = 0;
    var i: usize = 0;
    while (i < glyphs.len) : (i += 1) {
        const gi = indices[i];
        if (gi == 0) {
            // Special glyph pair: [0, encoded_special].
            // Decode the second entry to check for InlineBlock.
            if (i + 1 < glyphs.len) {
                const special = Ifc.Special.decode(indices[i + 1]);
                if (special.kind == .InlineBlock) {
                    if (subtree) |st| {
                        const block_box_index: Subtree.Size = special.data;
                        const box_offsets = st.items(.box_offsets)[block_box_index];
                        const margins = st.items(.margins)[block_box_index];
                        total +|= box_offsets.border_size.w +| margins.left +| margins.right;
                    }
                }
            }
            i +|= 1;
            continue;
        }
        total += metrics[i].advance;
    }
    return total;
}

/// Compute the min-content inline size of an IFC from its shaped glyphs.
/// CSS Box Sizing §5: min-content = size if all soft wrap opportunities were taken.
/// For text with whitespace collapsing, word boundaries are at space glyphs.
/// Space glyphs have width=0 (no ink) but advance>0 (they take horizontal room).
/// We track word segments between spaces and return the widest word's advance.
pub fn computeMinContentWidth(ifc: *const Ifc) Unit {
    if (ifc.glyphs.len == 0) return 0;
    const glyphs = ifc.glyphs.slice();
    const indices = glyphs.items(.index);
    const metrics = glyphs.items(.metrics);

    var max_word_width: Unit = 0;
    var current_word_width: Unit = 0;
    var i: usize = 0;
    while (i < glyphs.len) : (i += 1) {
        const gi = indices[i];
        if (gi == 0) {
            // Special glyph — skip the second element of the pair
            i +|= 1;
            continue;
        }
        const m = metrics[i];
        if (m.width == 0 and m.advance > 0) {
            // Space glyph (ink-width=0 but positive advance).
            // End current word, start a new one.
            max_word_width = @max(max_word_width, current_word_width);
            current_word_width = 0;
        } else {
            current_word_width +|= m.advance;
        }
    }
    // Don't forget the last word
    max_word_width = @max(max_word_width, current_word_width);

    return max_word_width;
}

/// Fill only offset (x_bearing) and width (ink width) from glyph extents.
/// Advance is already stored from HarfBuzz shaped output — do not overwrite.
fn setMetricsGlyphExtents(metrics: *Ifc.Metrics, font_opt: ?*hb.hb_font_t, glyph_index: GlyphIndex) void {
    // No resolved font for this IFC (font resolution can fail for unusual
    // scripts/families): glyph advances were already stored at shape time,
    // so lay out with zero ink extents instead of crashing. The text won't
    // paint, but the boxes must still flow.
    const font = font_opt orelse {
        metrics.offset = 0;
        metrics.width = 0;
        return;
    };
    const key: ExtentsKey = .{ .font = fontKey(font), .glyph = glyph_index };
    const entry = extents_cache.getOrPut(shape_arena.allocator(), key) catch {
        metrics.offset, metrics.width = glyphExtents(font, glyph_index);
        return;
    };
    if (!entry.found_existing) entry.value_ptr.* = glyphExtents(font, glyph_index);
    metrics.offset, metrics.width = entry.value_ptr.*;
}

/// Ink offset and width of one glyph in layout units. `hb_font_get_glyph_
/// extents` loads the glyph outline through FreeType; a 3000-row table asks
/// for the same few dozen glyphs ~60k times per layout, so results are kept
/// in `extents_cache` (per layout, reset with the shaping cache).
fn glyphExtents(font: *hb.hb_font_t, glyph_index: GlyphIndex) struct { Unit, Unit } {
    var extents: hb.hb_glyph_extents_t = undefined;
    if (hb.hb_font_get_glyph_extents(font, glyph_index, &extents) == 0) return .{ 0, 0 };
    const per_unit: i32 = @divExact(Fonts.hb_units_per_px, units_per_pixel);
    return .{
        @divFloor(extents.x_bearing, per_unit),
        @divFloor(extents.width, per_unit),
    };
}

fn setMetricsBoxStart(metrics: *Ifc.Metrics, ifc_slice: Ifc.Slice, inline_box_index: Ifc.Size) void {
    const inline_start = ifc_slice.items(.inline_start)[inline_box_index];
    const margin = ifc_slice.items(.margins)[inline_box_index].start;
    const width = inline_start.border +| inline_start.padding;
    const advance = width +| margin;
    metrics.* = .{ .offset = margin, .advance = advance, .width = width };
}

fn setMetricsBoxEnd(metrics: *Ifc.Metrics, ifc_slice: Ifc.Slice, inline_box_index: Ifc.Size) void {
    const inline_end = ifc_slice.items(.inline_end)[inline_box_index];
    const margin = ifc_slice.items(.margins)[inline_box_index].end;
    const width = inline_end.border +| inline_end.padding;
    const advance = width +| margin;
    metrics.* = .{ .offset = 0, .advance = advance, .width = width };
}

fn setMetricsLineBreak(metrics: *Ifc.Metrics) void {
    metrics.* = .{ .offset = 0, .advance = 0, .width = 0 };
}

fn setMetricsInlineBlock(metrics: *Ifc.Metrics, subtree: Subtree.View, block_box_index: Subtree.Size) void {
    const box_offsets = subtree.items(.box_offsets)[block_box_index];
    const margins = subtree.items(.margins)[block_box_index];

    const width = box_offsets.border_size.w;
    const advance = width +| margins.left +| margins.right;
    metrics.* = .{ .offset = margins.left, .advance = advance, .width = width };
}

const LineContext = struct {
    layout: *Layout,
    subtree: Subtree.View,
    ifc: *Ifc,
};

/// Where inline-block `index` sits on its line (CSS 2.1 §10.8.1): its
/// margin box's extent above the root baseline from `vertical-align`
/// against its parent inline box `parent`. With `baseline` its own baseline
/// (`inlineBlockBaseline`, else its bottom margin edge) is on the parent's.
fn inlineBlockPlacement(layout: *Layout, subtree: Subtree.View, ifc: *Ifc, index: Subtree.Size, cursor: Unit, at: usize, parent: Ifc.Size) IFCLineSplitState.InlineBlockInfo {
    const upp: f32 = @floatFromInt(units_per_pixel);
    const box_offsets = subtree.items(.box_offsets)[index];
    const margins = subtree.items(.margins)[index];
    const height = box_offsets.border_size.h +| margins.top +| margins.bottom;
    const boxes = ifc.inline_boxes.slice();
    const p_shift = boxes.items(.shift)[parent];
    const p_em: f32 = @floatFromInt(boxes.items(.em)[parent]);
    const align_value: zss.values.types.VerticalAlign = blk: {
        const node = subtree.items(.node)[index] orelse break :blk .baseline;
        const box_style = layout.computer.committedValue(.box_gen, .box_style, node) orelse break :blk .baseline;
        break :blk box_style.vertical_align;
    };
    const baseline_ascent: Unit = if (inlineBlockBaseline(layout, subtree, index)) |b| margins.top + b else height;
    // Its margin box's extent above the parent's baseline.
    const ascent: Unit = switch (align_value) {
        .baseline, .top, .bottom => baseline_ascent,
        .sub => baseline_ascent -| @as(Unit, zss.math.unitsFromFloat(p_em / 5.0 + upp)),
        .super => baseline_ascent +| @as(Unit, zss.math.unitsFromFloat(p_em / 3.0 + upp)),
        .text_top => boxes.items(.ascent)[parent],
        .text_bottom => height -| boxes.items(.descent)[parent],
        // Its vertical midpoint at the parent's baseline plus half the
        // parent's x-height.
        .middle => @divFloor(height, 2) +| boxes.items(.half_x_height)[parent],
        .baseline_middle => @divFloor(height, 2),
        .px => |v| baseline_ascent +| @as(Unit, zss.math.unitsFromFloat(v * upp)),
        .em => |v| baseline_ascent +| @as(Unit, zss.math.unitsFromFloat(v * p_em)),
        .rem => |v| baseline_ascent +| @as(Unit, zss.math.unitsFromFloat(v * layout.computer.resolvedRootFontSizePx(.box_gen) * upp)),
        // Percentages refer to the element's own line-height; an
        // inline-block's is its parent's here (it inherits).
        .percentage => |v| baseline_ascent +| solve.percentage(v, boxes.items(.above)[parent] +| boxes.items(.below)[parent]),
    };
    return .{
        .offset = &subtree.items(.offset)[index],
        .cursor = cursor,
        .at = at,
        .above = ascent -| p_shift,
        .height = height,
        .line_relative = switch (align_value) {
            .top => .top,
            .bottom => .bottom,
            else => .no,
        },
    };
}

const IFCLineSplitState = struct {
    allocator: Allocator,
    cursor: Unit,
    line_box: Ifc.LineBox,
    inline_blocks_in_this_line_box: std.ArrayListUnmanaged(InlineBlockInfo),
    top_height: Unit,
    max_top_height: Unit,
    bottom_height: Unit,
    /// The current line's extent below its baseline: the strut's, or more
    /// when an inline-block hangs below the baseline.
    max_bottom_height: Unit,
    longest_line_box_length: Unit,
    inline_box_stack: std.ArrayListUnmanaged(Ifc.Size) = .{},
    current_inline_box: Ifc.Size = undefined,
    /// The inline boxes open where the current line starts.
    line_start_boxes: std.ArrayListUnmanaged(Ifc.Size) = .{},
    /// No content yet on the current line (collapsible spaces here are removed).
    at_line_start: bool = true,
    /// A dry run (`planBreaks`) records every line it ends here.
    record: ?*std.ArrayListUnmanaged(LineRecord) = null,
    /// The line being ended ends at a forced break.
    ending_forced: bool = false,

    const InlineBlockInfo = struct {
        offset: *zss.math.Vector,
        cursor: Unit,
        /// The glyph index of its placeholder: on a line only if before the
        /// line's end (a rewound line re-places it on the next line).
        at: usize,
        /// Its margin box's extent above the root baseline (negative: below)
        /// and its height.
        above: Unit,
        height: Unit,
        /// `vertical-align: top / bottom` align it to the line box. The
        /// static position of an out-of-flow box: at the top of this line
        /// where it was met, or at the start of the next line (a block-level
        /// hypothetical box) — it takes no space in the line.
        line_relative: enum { no, top, bottom, static_in_line, static_next_line } = .no,
    };

    fn init(allocator: Allocator, top_height: Unit, bottom_height: Unit) IFCLineSplitState {
        return IFCLineSplitState{
            .allocator = allocator,
            .cursor = 0,
            .line_box = .{ .baseline = 0, .elements = [2]usize{ 0, 0 }, .inline_box = undefined },
            .inline_blocks_in_this_line_box = .{},
            .top_height = top_height,
            .max_top_height = top_height,
            .bottom_height = bottom_height,
            .max_bottom_height = bottom_height,
            .longest_line_box_length = 0,
        };
    }

    fn deinit(self: *IFCLineSplitState, allocator: Allocator) void {
        self.inline_blocks_in_this_line_box.deinit(allocator);
        self.inline_box_stack.deinit(allocator);
        self.line_start_boxes.deinit(allocator);
    }

    /// CSS 2.1 §10.8.1: the line box's height covers the strut, the layout
    /// box of every inline box on the line (open at its start or started on
    /// it), and the margin box of every inline-block on it; then the
    /// inline-blocks aligned to the line box itself.
    /// `right` is the line box's end edge (the containing block's, or a
    /// right float's).
    fn finishLineBox(self: *IFCLineSplitState, lc: LineContext, phantom: bool, right: Unit) !void {
        // CSS Text 3 §4.1.2: spaces at the end of the line hang (they take
        // no width), past the inline box edges after them.
        {
            const g = lc.ifc.glyphs.slice();
            var k = self.line_box.elements[1];
            while (k > self.line_box.elements[0]) {
                const j = k -| 1;
                if (j >= 1 and j - 1 >= self.line_box.elements[0] and g.items(.index)[j - 1] == 0) {
                    const special = Ifc.Special.decode(g.items(.index)[j]);
                    switch (special.kind) {
                        // No content: the spaces before them hang too (a
                        // forced break is in the line when box ends follow it).
                        .BoxStart, .BoxEnd, .OutOfFlowInline, .OutOfFlowBlock, .Float, .LineBreak => {},
                        else => break,
                    }
                    k -|= 2;
                    continue;
                }
                if (spaceAt(lc.ifc, j) == null) break;
                self.cursor -= g.items(.metrics)[j].advance;
                self.line_box.trail_start = j;
                k -|= 1;
            }
        }
        const boxes = lc.ifc.inline_boxes.slice();
        var above = self.top_height;
        var below = self.bottom_height;
        // A phantom line box has zero height (CSS Inline 3 §2.3).
        if (phantom) {
            above = 0;
            below = 0;
        } else for (self.line_start_boxes.items) |b| {
            above = @max(above, boxes.items(.above)[b] -| boxes.items(.shift)[b]);
            below = @max(below, boxes.items(.below)[b] +| boxes.items(.shift)[b]);
        }
        const glyphs = lc.ifc.glyphs.slice();
        var j = self.line_box.elements[0];
        while (!phantom and j + 1 < self.line_box.elements[1]) : (j += 1) {
            if (glyphs.items(.index)[j] != 0) continue;
            j +|= 1;
            const special = Ifc.Special.decode(glyphs.items(.index)[j]);
            if (special.kind != .BoxStart) continue;
            const b: Ifc.Size = @intCast(special.data);
            above = @max(above, boxes.items(.above)[b] -| boxes.items(.shift)[b]);
            below = @max(below, boxes.items(.below)[b] +| boxes.items(.shift)[b]);
        }
        const blocks = self.inline_blocks_in_this_line_box.items;
        for (blocks) |info| {
            if (info.at >= self.line_box.elements[1] or info.line_relative != .no) continue;
            above = @max(above, info.above);
            below = @max(below, info.height -| info.above);
        }
        for (blocks) |info| {
            if (info.at >= self.line_box.elements[1]) continue;
            switch (info.line_relative) {
                .top => if (info.height > above +| below) {
                    below = info.height -| above;
                },
                .bottom => if (info.height > above +| below) {
                    above = info.height -| below;
                },
                .no, .static_in_line, .static_next_line => {},
            }
        }
        self.max_top_height = above;
        self.max_bottom_height = below;
        self.line_box.above = above;
        self.line_box.below = below;
        self.line_box.baseline +|= above;
        self.longest_line_box_length = @max(self.longest_line_box_length, self.cursor);

        // CSS Text 3 §7.1 (horizontal-tb): `cursor` is the end of the line's
        // content, its hanging spaces left out (§4.1.2).
        const remaining = right -| self.cursor;
        const aligned: Unit = if (remaining <= 0) 0 else alignShift(lc.ifc, remaining);
        // A phantom line is aligned too: the inline boxes on it have a position
        // (Chromium measured: an empty span alone in a centered block is at the middle).
        const shift: Unit = aligned;
        self.line_box.align_shift = shift;
        if (!phantom) if (self.record) |r| try r.append(self.allocator, .{
            .start = self.line_box.elements[0],
            .end = self.line_box.elements[1],
            .width = self.cursor -| self.line_box.x_offset,
            .available = right -| self.line_box.x_offset,
            .forced = self.ending_forced,
        });
        self.ending_forced = false;

        for (blocks) |info| {
            if (info.at >= self.line_box.elements[1]) continue;
            const top = switch (info.line_relative) {
                .no => self.line_box.baseline -| info.above,
                .top, .static_in_line => self.line_box.baseline -| above,
                .bottom => self.line_box.baseline +| below -| info.height,
                .static_next_line => self.line_box.baseline +| below,
            };
            // A static position among the line's trailing spaces is at the
            // end of its content: those spaces hang (CSS Text 3 §4.1.2).
            const x = switch (info.line_relative) {
                .static_next_line => self.line_box.x_offset,
                // Aligned also on a line with nothing else (CSS 2.1 §9.4.2: a
                // zero-height line still has its place; Chromium measured).
                .static_in_line => @min(info.cursor, self.cursor) +| aligned,
                else => info.cursor +| shift,
            };
            info.offset.* = .{ .x = x, .y = top };
        }
    }

    fn newLineBox(self: *IFCLineSplitState, skipped_glyphs: usize) void {
        self.cursor = 0;
        self.line_box = .{
            .baseline = self.line_box.baseline +| self.max_bottom_height,
            .elements = [2]usize{ self.line_box.elements[1] + skipped_glyphs, self.line_box.elements[1] + skipped_glyphs },
            .inline_box = self.current_inline_box,
        };
        self.max_top_height = self.top_height;
        self.max_bottom_height = self.bottom_height;
        self.at_line_start = true;
        self.inline_blocks_in_this_line_box.clearRetainingCapacity();
        // The boxes open here continue on the new line.
        self.line_start_boxes.clearRetainingCapacity();
        self.line_start_boxes.appendSlice(self.allocator, self.inline_box_stack.items) catch {};
        self.line_start_boxes.append(self.allocator, self.current_inline_box) catch {};
    }

    fn pushInlineBox(self: *IFCLineSplitState, allocator: Allocator, index: Ifc.Size) !void {
        if (index != 0) {
            try self.inline_box_stack.append(allocator, self.current_inline_box);
        }
        self.current_inline_box = index;
    }

    fn popInlineBox(self: *IFCLineSplitState, index: Ifc.Size) void {
        assert(self.current_inline_box == index);
        if (index != 0) {
            self.current_inline_box = self.inline_box_stack.pop().?;
        } else {
            self.current_inline_box = undefined;
        }
    }
};

/// A line a dry run of the line splitter ended (`planBreaks`).
const LineRecord = struct {
    /// Its glyphs [start, end): a line that ends softly ends after glyph `end - 1`.
    start: usize,
    end: usize,
    /// Its content's width, hanging spaces left out (CSS Text 3 §4.1.2).
    width: Unit,
    /// The width it had to fit in.
    available: Unit,
    /// It ends at a forced break.
    forced: bool,
};

/// Breaks chosen before line breaking: a line that starts inside a glyph range
/// [from, to) of `ranges` ends after a glyph of `ends` (sorted) or at a forced
/// break, never because its content overflows it.
const BreakPlan = struct {
    ranges: []const [2]usize = &.{},
    ends: []const usize = &.{},

    fn decides(p: BreakPlan, i: usize) bool {
        for (p.ranges) |r| if (i >= r[0] and i < r[1]) return true;
        return false;
    }

    fn endsAfter(p: BreakPlan, i: usize) bool {
        if (p.ends.len == 0) return false;
        const order = struct {
            fn f(key: usize, item: usize) std.math.Order {
                return std.math.order(key, item);
            }
        }.f;
        return std.sort.binarySearch(usize, p.ends, i, order) != null;
    }
};

const Plan = struct {
    ranges: std.ArrayListUnmanaged([2]usize) = .{},
    ends: std.ArrayListUnmanaged(usize) = .{},

    fn deinit(p: *Plan, allocator: Allocator) void {
        p.ranges.deinit(allocator);
        p.ends.deinit(allocator);
    }

    fn view(p: *const Plan) BreakPlan {
        return .{ .ranges = p.ranges.items, .ends = p.ends.items };
    }
};

/// Lines `text-wrap-style: balance` balances: Blink's `kMaxLinesForBalance`; `pretty`
/// optimizes the last `kMaxLinesForOptimal` lines of a paragraph.
const max_lines_balance = 6;
const max_lines_pretty = 4;

/// CSS Text 4 §6.2 leaves the choice of breaks under `balance` and `pretty` to the
/// UA; these are Blink's, ported (third_party/blink/renderer/core/layout/inline:
/// `score_line_breaker.cc`, `paragraph_line_breaker.cc`, `inline_layout_algorithm.cc`
/// `LineBreakStrategy`). Fills `plan` and returns true when some lines take other
/// breaks than the greedy ones.
///
/// `balance`: the first paragraph (up to the first forced break), when it has 2 to 6
/// greedy lines and none overflows, takes the breaks of the score line breaker (a
/// least-squares fit of the lines' slack, with a penalty per line and against a
/// last line of one word — `scoreBreaks`) when they give as many lines as the
/// greedy breaks; otherwise the whole IFC, when it has 2 to 6 lines and none
/// overflows, is broken greedily at the narrowest width (to 1 px) that keeps its
/// line count (`bisectWidth`). `text-align` still aligns in the full width.
/// `pretty`: in each paragraph whose last line is shorter than a third of the line
/// and holds no break opportunity, the last 4 lines (or fewer) take the score line
/// breaker's breaks — the last line scored by its penalty only.
///
/// NOT DONE (as in Blink these leave the lines greedy): IFCs beside floats; tabs.
/// NOT FOLLOWED: Blink's `EstimateNumLines` pre-check before bisection (it only
/// declines paragraphs whose text is long for 12 lines of spaces).
fn planBreaks(layout: *Layout, subtree: Subtree.View, ifc: *Ifc, max: Unit, plan: *Plan) !bool {
    const allocator = layout.allocator;
    if (max <= 0) return false;
    const g = ifc.glyphs.slice();
    var paras: std.ArrayListUnmanaged([2]usize) = .{};
    defer paras.deinit(allocator);
    {
        var start: usize = 2;
        var i: usize = 2;
        while (i < g.len) : (i += 1) {
            if (g.items(.index)[i] != 0) continue;
            switch (Ifc.Special.decode(g.items(.index)[i + 1]).kind) {
                // A tab's advance depends on where its line starts.
                .Tab => return false,
                .LineBreak => {
                    try paras.append(allocator, .{ start, i });
                    start = i + 2;
                },
                else => {},
            }
            i += 1;
        }
        try paras.append(allocator, .{ start, g.len });
    }

    var lines: std.ArrayListUnmanaged(LineRecord) = .{};
    defer lines.deinit(allocator);
    try dryRun(layout, subtree, ifc, max, &lines);
    var cands: std.ArrayListUnmanaged(Candidate) = .{};
    defer cands.deinit(allocator);
    const justified = ifc.text_align == .justify;

    if (ifc.text_wrap_style == .balance) {
        const n0 = linesOfParagraph(lines.items, paras.items, 0);
        const first = lines.items[n0[0]..n0[1]];
        if (first.len >= 2 and first.len <= max_lines_balance and !anyOverflow(first)) {
            try collectCandidates(allocator, ifc, paras.items[0][0], paras.items[0][1], &cands);
            if (try scoreBreaks(allocator, cands.items, first.len, max, ifc.font_size, justified, true, &plan.ends)) {
                try plan.ranges.append(allocator, paras.items[0]);
                return true;
            }
        }
        return bisectWidth(layout, subtree, ifc, max, lines.items, plan);
    }

    for (paras.items, 0..) |para, k| {
        const range = linesOfParagraph(lines.items, paras.items, k);
        const para_lines = lines.items[range[0]..range[1]];
        if (para_lines.len <= 1 or anyOverflow(para_lines)) continue;
        // Blink `ShouldOptimize`: a short last line that cannot be broken.
        const last = para_lines[para_lines.len - 1];
        if (!(last.width < @divTrunc(last.available, 3) and !canBreakInside(ifc, last))) continue;
        const window = para_lines[para_lines.len - @min(para_lines.len, max_lines_pretty) ..];
        try collectCandidates(allocator, ifc, window[0].start, para[1], &cands);
        const mark = plan.ends.items.len;
        if (try scoreBreaks(allocator, cands.items, window.len, max, ifc.font_size, justified, false, &plan.ends)) {
            try plan.ranges.append(allocator, .{ window[0].start, para[1] });
        } else plan.ends.shrinkRetainingCapacity(mark);
    }
    return plan.ranges.items.len > 0;
}

/// Splits the IFC's lines at `width` without keeping them.
fn dryRun(layout: *Layout, subtree: Subtree.View, ifc: *Ifc, width: Unit, lines: *std.ArrayListUnmanaged(LineRecord)) !void {
    lines.clearRetainingCapacity();
    const base = ifc.line_boxes.items.len;
    defer ifc.line_boxes.shrinkRetainingCapacity(base);
    _ = try splitLines(layout, subtree, ifc, width, null, .{}, lines);
}

/// The lines [first, end) of paragraph `k` (the paragraph a line starts in).
fn linesOfParagraph(lines: []const LineRecord, paras: []const [2]usize, k: usize) [2]usize {
    var first: usize = lines.len;
    var end: usize = lines.len;
    for (lines, 0..) |line, i| {
        var p: usize = 0;
        while (p + 1 < paras.len and paras[p + 1][0] <= line.start) p += 1;
        if (p == k and first == lines.len) first = i;
        if (p > k) {
            end = i;
            break;
        }
    }
    if (first > end) first = end;
    return .{ first, end };
}

fn anyOverflow(lines: []const LineRecord) bool {
    for (lines) |line| if (line.width > line.available) return true;
    return false;
}

/// Blink `LineBreaker::CanBreakInside(line)`: a soft wrap opportunity before the
/// line's last content.
fn canBreakInside(ifc: *const Ifc, line: LineRecord) bool {
    const g = ifc.glyphs.slice();
    var last: ?usize = null;
    var i = line.start;
    while (i < line.end) : (i += 1) {
        if (g.items(.index)[i] == 0) {
            i += 1;
            if (!transparentSpecial(Ifc.Special.decode(g.items(.index)[i]).kind)) last = i;
        } else if (spaceAt(ifc, i) == null) last = i;
    }
    const l = last orelse return false;
    i = line.start;
    while (i < l) : (i += 1) if (isBreakAfter(ifc, i)) return true;
    return false;
}

fn transparentSpecial(kind: Ifc.Special.Kind) bool {
    return switch (kind) {
        .BoxStart, .BoxEnd, .OutOfFlowInline, .OutOfFlowBlock, .Float, .LineBreak => true,
        else => false,
    };
}

/// Blink `LineBreakCandidate`: a place a line may end. Positions are px from the
/// start of the text the candidates cover.
const Candidate = struct {
    /// The line ends after this glyph.
    glyph: usize,
    /// Where the next line starts if it ends here (after the spaces that hang).
    no_break: f32,
    /// Where the line's content ends if it ends here (spaces left out).
    if_break: f32,
    penalty: f32 = 0,
};

/// The break candidates of the glyphs [from, to): a sentinel at the start, every
/// soft wrap opportunity before the last content, and the end.
fn collectCandidates(allocator: Allocator, ifc: *const Ifc, from: usize, to: usize, out: *std.ArrayListUnmanaged(Candidate)) !void {
    out.clearRetainingCapacity();
    try out.append(allocator, .{ .glyph = from, .no_break = 0, .if_break = 0 });
    const g = ifc.glyphs.slice();
    const px = struct {
        fn f(u: Unit) f32 {
            return @as(f32, @floatFromInt(u)) / units_per_pixel_f;
        }
    }.f;
    var pos: Unit = 0;
    var trail: Unit = 0;
    var last_content: usize = from;
    var started = false;
    var i = from;
    while (i < to) : (i += 1) {
        const advance = g.items(.metrics)[i].advance;
        var transparent = false;
        var space = false;
        if (g.items(.index)[i] == 0) {
            i += 1;
            transparent = transparentSpecial(Ifc.Special.decode(g.items(.index)[i]).kind);
        } else space = spaceAt(ifc, i) != null;
        // Collapsible spaces at the start of the first line are removed (CSS Text 3
        // §4.1.2).
        if (space and !started) {
            if (spaceAt(ifc, i)) |sp| if (sp.collapsible) continue;
        }
        pos +|= advance;
        if (space) {
            trail +|= advance;
        } else if (!transparent) {
            trail = 0;
            last_content = i;
            started = true;
        }
        if (isBreakAfter(ifc, i)) try out.append(allocator, .{ .glyph = i, .no_break = px(pos), .if_break = px(pos -| trail) });
    }
    // An opportunity after the last content is the end.
    var n = out.items.len;
    while (n > 1 and out.items[n - 1].glyph >= last_content) n -= 1;
    out.shrinkRetainingCapacity(n);
    try out.append(allocator, .{ .glyph = to -| 1, .no_break = px(pos), .if_break = px(pos -| trail) });
}

const units_per_pixel_f: f32 = @floatFromInt(zss.math.units_per_pixel);

/// Blink `ScoreLineBreaker::Optimize` (`ComputeScores`, `ComputeBreakPoints`, the
/// penalties of `SetupParameters` — Minikin's): appends to `ends` the glyphs the
/// chosen lines end after (the last line's end left out) when they are `n_lines`
/// lines, as the greedy ones. Zoom is 1.
fn scoreBreaks(allocator: Allocator, cands: []Candidate, n_lines: usize, available: Unit, font_size: f32, justified: bool, balanced: bool, ends: *std.ArrayListUnmanaged(usize)) !bool {
    // Sentinels at both ends: fewer than three opportunities is nothing to choose.
    const min_candidates = 3;
    if (cands.len < min_candidates + 2) return false;
    // Against typographic orphans: the last opportunity costs more.
    const orphans_penalty: f32 = 10000;
    cands[cands.len - 2].penalty += orphans_penalty;

    const width_px = @as(f32, @floatFromInt(@max(available, 0))) / units_per_pixel_f;
    const width_times_font_size = width_px * font_size;
    const hyphen_penalty = if (justified) width_times_font_size / 2 else width_times_font_size * 2;
    const line_penalty: f32 = if (justified) 0 else hyphen_penalty * 2;
    // `AvailableWidthToFit`: the width plus a layout unit (as `LineBreaker`).
    const fit = @as(f32, @floatFromInt(available +| 1)) / units_per_pixel_f;
    const score_infinity = std.math.floatMax(f32);
    const score_overfull: f32 = 1e12;
    const last_line_penalty_multiplier: f32 = 4;

    const Score = struct { score: f32, prev: usize, line: usize };
    const scores = try allocator.alloc(Score, cands.len);
    defer allocator.free(scores);
    scores[0] = .{ .score = 0, .prev = 0, .line = 0 };
    var active: usize = 0;
    for (1..cands.len) |end| {
        const end_cand = cands[end];
        const is_last = end == cands.len - 1;
        var best = score_infinity;
        var best_prev: usize = 0;
        const start_edge = end_cand.if_break - fit;
        var best_hope: f32 = 0;
        var start = active;
        while (start < end) : (start += 1) {
            const start_score = scores[start].score;
            if (start_score + best_hope >= best) continue;
            const delta = cands[start].no_break - start_edge;
            var width_score: f32 = 0;
            var additional: f32 = 0;
            if ((is_last or !justified) and delta < 0) {
                width_score = score_overfull;
            } else if (is_last and !balanced) {
                additional = last_line_penalty_multiplier * cands[start].penalty;
            } else if (delta < 0) {
                width_score = score_overfull;
            } else {
                width_score = delta * delta;
            }
            if (delta < 0) active = start + 1 else best_hope = width_score;
            const score = start_score + width_score + additional;
            if (score <= best) {
                best = score;
                best_prev = start;
            }
        }
        scores[end] = .{ .score = best + end_cand.penalty + line_penalty, .prev = best_prev, .line = scores[best_prev].line + 1 };
    }
    const last = cands.len - 1;
    if (scores[last].line != n_lines) return false;
    const mark = ends.items.len;
    var i = scores[last].prev;
    while (i > 0) : (i = scores[i].prev) try ends.append(allocator, cands[i].glyph);
    std.mem.reverse(usize, ends.items[mark..]);
    return true;
}

/// Blink `ParagraphLineBreaker::AttemptParagraphBalancing`: the narrowest width,
/// to 1 px, at which the IFC keeps its greedy line count (2 to 6, none
/// overflowing); its lines are those of that width.
fn bisectWidth(layout: *Layout, subtree: Subtree.View, ifc: *Ifc, max: Unit, greedy: []const LineRecord, plan: *Plan) !bool {
    const allocator = layout.allocator;
    const n = greedy.len;
    if (n <= 1 or n > max_lines_balance or anyOverflow(greedy)) return false;
    var sum: Unit = 0;
    for (greedy) |line| sum +|= line.width;
    const average: Unit = @divTrunc(sum, @as(Unit, @intCast(n)));
    var lower: Unit = @intFromFloat(@round(@as(f32, @floatFromInt(average)) * 0.8));
    var upper: Unit = max;
    const epsilon: Unit = zss.math.units_per_pixel;
    var trial: std.ArrayListUnmanaged(LineRecord) = .{};
    defer trial.deinit(allocator);
    while (lower +| epsilon < upper) {
        const middle = @divTrunc(upper +| lower, 2);
        try dryRun(layout, subtree, ifc, middle, &trial);
        if (trial.items.len <= n and !anyOverflow(trial.items)) upper = middle else lower = middle;
    }
    if (upper >= max) return false;
    try dryRun(layout, subtree, ifc, upper, &trial);
    try plan.ranges.append(allocator, .{ 2, ifc.glyphs.len });
    for (trial.items[0 .. trial.items.len -| 1]) |line| if (!line.forced) try plan.ends.append(allocator, line.end - 1);
    return true;
}

pub const IFCLineSplitResult = struct {
    height: Unit,
    longest_line_box_length: Unit,
};

/// The line boxes of an IFC beside floats (CSS 2.1 §9.5, §9.5.1), as Blink lays
/// them out (measured): a line box's space is what the floats leave over its whole
/// height — first taken over the strut's height, and taken again when the line is
/// taller; a line whose first content does not fit that space moves down below the
/// floats in its way, while some are; a float met on a line is placed at the line's
/// top when it fits beside what the line holds (the content before it moves with
/// the line's start for a left float), else below the line, as are the floats met
/// after it on that line. A line laid out again starts from what `Snapshot` kept at
/// its start.
const Lines = struct {
    floats: ?flow.FloatContext,
    max_w: Unit,
    strut_h: Unit,
    /// The current line box's top, from the IFC's top.
    top: Unit = 0,
    /// The height the current line's space is taken over.
    height: Unit = 0,
    left: Unit = 0,
    right: Unit,
    /// CSS Text 3 §8.1: `text-indent`, a margin at the start edge of the IFC's first
    /// line when that is its block container's first formatted line (0 otherwise).
    indent: Unit = 0,
    /// CSS Writing Modes 4 §2.1: the lines' start edge is the right one (the indent is
    /// there, CSS Text 3 §8.1).
    rtl: bool = false,
    /// The current line is the IFC's first.
    first: bool = true,
    /// Floats met on the current line that did not fit on it.
    deferred: std.ArrayListUnmanaged(Subtree.Size) = .empty,
    snapshot: Snapshot = .{},
    /// Times the current line was laid out again (bounded).
    attempts: u16 = 0,
    /// The glyph of the first float met on the current line.
    first_float: ?usize = null,
    /// The glyph the current line ends after, when it was laid out again to end
    /// at a soft wrap opportunity before a float it had met (Blink: the float is
    /// then met again on the next line).
    force_end: ?usize = null,

    const Snapshot = struct {
        /// The glyph the line starts at.
        i: usize = 2,
        cursor: Unit = 0,
        line_box: Ifc.LineBox = undefined,
        current_inline_box: Ifc.Size = 0,
        at_line_start: bool = true,
        max_top_height: Unit = 0,
        max_bottom_height: Unit = 0,
        longest_line_box_length: Unit = 0,
        ending_forced: bool = false,
        stack: std.ArrayListUnmanaged(Ifc.Size) = .empty,
        line_start_boxes: std.ArrayListUnmanaged(Ifc.Size) = .empty,
        mark: ?flow.FloatContext.Mark = null,
    };

    fn deinit(self: *Lines, allocator: Allocator) void {
        self.deferred.deinit(allocator);
        self.snapshot.stack.deinit(allocator);
        self.snapshot.line_start_boxes.deinit(allocator);
    }

    const Band = struct { left: Unit, right: Unit };

    /// The space the floats leave over [y, y + h).
    fn band(self: *const Lines, y: Unit, h: Unit) Band {
        const f = self.floats orelse return .{ .left = 0, .right = self.max_w };
        const ex = f.getLineExclusion(y, @max(h, 1), self.max_w);
        return .{ .left = ex.left_offset, .right = ex.right_limit };
    }

    /// The highest float bottom below `y` among the floats over [y, y + h).
    fn nextBottom(self: *const Lines, y: Unit, h: Unit) ?Unit {
        const f = self.floats orelse return null;
        var lowest: ?Unit = null;
        for (f.floats.items) |fl| {
            if (fl.y +| fl.h <= y or fl.y >= y +| @max(h, 1)) continue;
            lowest = @min(lowest orelse fl.y +| fl.h, fl.y +| fl.h);
        }
        return lowest;
    }

    /// The current line starts at `top` (its baseline is there until the line
    /// is finished): its space, and what laying it out again starts from.
    fn startLine(self: *Lines, s: *IFCLineSplitState) !void {
        self.top = s.line_box.baseline;
        self.height = self.strut_h;
        self.attempts = 0;
        self.first_float = null;
        self.force_end = null;
        const b = self.band(self.top, self.height);
        self.left = b.left;
        self.right = self.lineEnd(b);
        s.line_box.x_offset = self.lineStart(b);
        s.cursor = s.line_box.x_offset;
        const snap = &self.snapshot;
        snap.i = @max(s.line_box.elements[0], 2);
        snap.cursor = s.cursor;
        snap.line_box = s.line_box;
        snap.current_inline_box = s.current_inline_box;
        snap.at_line_start = s.at_line_start;
        snap.max_top_height = s.max_top_height;
        snap.max_bottom_height = s.max_bottom_height;
        snap.longest_line_box_length = s.longest_line_box_length;
        snap.ending_forced = s.ending_forced;
        snap.stack.clearRetainingCapacity();
        try snap.stack.appendSlice(s.allocator, s.inline_box_stack.items);
        snap.line_start_boxes.clearRetainingCapacity();
        try snap.line_start_boxes.appendSlice(s.allocator, s.line_start_boxes.items);
        snap.mark = if (self.floats) |f| if (f.placer) |p| p.mark(p.ctx) else null else null;
    }

    /// The finished current line, if it must be laid out again: the glyph to
    /// start it at, the state put back to its start, at its new top / space.
    fn redo(self: *Lines, s: *IFCLineSplitState) !?usize {
        if (self.floats == null or self.attempts >= 64) return null;
        const h = s.line_box.above +| s.line_box.below;
        if (s.cursor > self.right +| 1 and (self.left > 0 or self.right < self.max_w)) {
            // §9.5: its content does not fit beside the floats — below them.
            if (self.nextBottom(self.top, @max(h, self.strut_h))) |y| {
                try self.restore(s, y, self.strut_h);
                return self.snapshot.i;
            }
        }
        if (h > self.height) {
            const b = self.band(self.top, h);
            if (b.left != self.left or self.lineEnd(b) != self.right) {
                try self.restore(s, self.top, h);
                return self.snapshot.i;
            }
        }
        return null;
    }

    fn restore(self: *Lines, s: *IFCLineSplitState, top: Unit, height: Unit) !void {
        const snap = &self.snapshot;
        self.attempts += 1;
        self.first_float = null;
        if (snap.mark) |m| {
            const p = self.floats.?.placer.?;
            p.reset(p.ctx, m);
        }
        self.deferred.clearRetainingCapacity();
        s.cursor = snap.cursor;
        s.line_box = snap.line_box;
        s.current_inline_box = snap.current_inline_box;
        s.at_line_start = snap.at_line_start;
        s.max_top_height = snap.max_top_height;
        s.max_bottom_height = snap.max_bottom_height;
        s.longest_line_box_length = snap.longest_line_box_length;
        s.ending_forced = snap.ending_forced;
        s.inline_box_stack.clearRetainingCapacity();
        try s.inline_box_stack.appendSlice(s.allocator, snap.stack.items);
        s.line_start_boxes.clearRetainingCapacity();
        try s.line_start_boxes.appendSlice(s.allocator, snap.line_start_boxes.items);
        s.inline_blocks_in_this_line_box.clearRetainingCapacity();
        self.top = top;
        self.height = height;
        const b = self.band(top, height);
        self.left = b.left;
        self.right = self.lineEnd(b);
        s.line_box.baseline = top;
        s.line_box.x_offset = self.lineStart(b);
        s.cursor = s.line_box.x_offset;
    }

    /// Where the current line's content starts in the space `b` the floats leave:
    /// its start edge, past the indent on the first line.
    fn lineStart(self: *const Lines, b: Band) Unit {
        return b.left +| (if (self.first and !self.rtl) self.indent else 0);
    }

    /// Where the current line's space ends in the space `b`: in `rtl` the indent is
    /// at that (start) edge.
    fn lineEnd(self: *const Lines, b: Band) Unit {
        return b.right -| (if (self.first and self.rtl) self.indent else 0);
    }

    /// The floats the finished line deferred go below it.
    fn placeDeferred(self: *Lines, bottom: Unit) !void {
        defer self.deferred.clearRetainingCapacity();
        const f = self.floats orelse return;
        const p = f.placer orelse return;
        for (self.deferred.items) |index| try p.place(p.ctx, index, bottom);
    }

    /// A float met on the current line (§9.5.1): placed now, at the line's top,
    /// when no float before it on the line was deferred and it fits beside the
    /// line's content (Blink: its margin box in the space the line has left), or
    /// when the line has no content yet; else deferred below the line.
    fn meetFloat(self: *Lines, s: *IFCLineSplitState, index: Subtree.Size, at: usize, last_break_cursor: *Unit) !void {
        const f = self.floats orelse return;
        const p = f.placer orelse return;
        if (self.first_float == null) self.first_float = at;
        const w = p.size(p.ctx, index);
        const empty = s.at_line_start and s.cursor == s.line_box.x_offset;
        if (self.deferred.items.len > 0 or !(empty or s.cursor +| w <= self.right +| 1)) {
            try self.deferred.append(s.allocator, index);
            return;
        }
        try p.place(p.ctx, index, self.top);
        const b = self.band(self.top, self.height);
        const d = b.left -| self.left;
        if (d != 0) {
            // The line's start moves: what it holds moves with it.
            s.line_box.x_offset +|= d;
            s.cursor +|= d;
            last_break_cursor.* +|= d;
            for (s.inline_blocks_in_this_line_box.items) |*info| info.cursor +|= d;
        }
        self.left = b.left;
        self.right = self.lineEnd(b);
    }

    /// The line ends at the soft wrap opportunity after glyph `break_at`: when a
    /// float was met after it, the line is laid out again from its start to end
    /// there (the float is met again on the next line). Returns the glyph to go
    /// on from then.
    fn rewindPastFloat(self: *Lines, s: *IFCLineSplitState, break_at: usize) !?usize {
        const first = self.first_float orelse return null;
        if (first <= break_at or self.attempts >= 64) return null;
        try self.restore(s, self.top, self.height);
        self.force_end = break_at;
        return self.snapshot.i;
    }

    fn endsAfter(self: *const Lines, i: usize) bool {
        return self.force_end == i;
    }

    /// Ends the current line box and starts the next one below it. Returns the
    /// glyph to go on from when the line must be laid out again instead.
    fn next(self: *Lines, s: *IFCLineSplitState, lc: LineContext, skipped: usize) !?usize {
        try s.finishLineBox(lc, false, self.right);
        if (try self.redo(s)) |restart| return restart;
        try lc.layout.box_tree.appendLineBox(lc.ifc, s.line_box);
        try self.placeDeferred(s.line_box.baseline +| s.max_bottom_height);
        s.newLineBox(skipped);
        self.first = false;
        try self.startLine(s);
        return null;
    }
};

/// The phantom line (CSS Inline 3 §2.3) of an IFC without visible content, placed in
/// the space [left, right) the floats leave at its block offset (`bfc.zig`, once that
/// resolves): its start (past `text-indent`) and its `text-align` shift, and with
/// them the static positions of the out-of-flow boxes on it. It holds no content: its
/// content ends at its start.
/// CSS Text 3 §7.1: the shift of a line's content, `remaining` short of its line box's
/// end, by `text-align`; `start` / `end` are the edges of the block container's inline
/// base direction (CSS Writing Modes 4 §2.1: start is right in `rtl`). Justification is
/// not done (start-aligned).
fn alignShift(ifc: *const Ifc, remaining: Unit) Unit {
    const rtl = ifc.direction == .rtl;
    return switch (ifc.text_align) {
        .center, .@"-webkit-center" => @divFloor(remaining, 2),
        .right, .@"-webkit-right" => remaining,
        .left, .@"-webkit-left" => 0,
        .end => if (rtl) 0 else remaining,
        .start, .justify => if (rtl) remaining else 0,
    };
}

pub fn placePhantomLine(ifc: *Ifc, subtree: Subtree.View, left: Unit, right: Unit, width: Unit) void {
    if (ifc.line_boxes.items.len != 1) return;
    const line = &ifc.line_boxes.items[0];
    if (!line.phantom) return;
    // CSS Text 3 §8.1: the indent is at the start edge (the right one in `rtl`).
    const indent: Unit = if (ifc.first_formatted_line) ifc.text_indent.units(width) else 0;
    const rtl = ifc.direction == .rtl;
    const x = left +| (if (rtl) 0 else indent);
    const remaining = (right -| (if (rtl) indent else 0)) -| x;
    const shift: Unit = if (remaining <= 0) 0 else alignShift(ifc, remaining);
    // `finishLineBox`: an out-of-flow box met on the line is at the line's content
    // end, aligned; a block-level one at the line's start.
    const in_line = (x +| shift) -| (line.x_offset +| line.align_shift);
    const next_line = x -| line.x_offset;
    line.x_offset = x;
    line.align_shift = shift;
    if (in_line == 0 and next_line == 0) return;
    const glyphs = ifc.glyphs.slice();
    var j = line.elements[0];
    while (j + 1 < line.elements[1]) : (j += 1) {
        if (glyphs.items(.index)[j] != 0) continue;
        j += 1;
        const special = Ifc.Special.decode(glyphs.items(.index)[j]);
        switch (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(special.kind)))) {
            .OutOfFlowInline => subtree.items(.offset)[@as(Subtree.Size, special.data)].x +|= in_line,
            .OutOfFlowBlock => subtree.items(.offset)[@as(Subtree.Size, special.data)].x +|= next_line,
            else => {},
        }
    }
}

/// Whether `line` has content for CSS Inline 3 §2.3: text or preserved
/// white space left after line-start removal, an atomic inline, a tab, or
/// an inline box with non-zero inline-axis margins, padding, or borders.
/// Out-of-flow boxes are not content.
fn lineHasContent(ifc: *const Ifc, line: Ifc.LineBox) bool {
    const glyphs = ifc.glyphs.slice();
    const boxes = ifc.inline_boxes.slice();
    var j = line.elements[0];
    while (j < line.elements[1]) : (j += 1) {
        if (glyphs.items(.index)[j] != 0) {
            if (j >= line.lead_end) return true;
            continue;
        }
        j +|= 1;
        const special = Ifc.Special.decode(glyphs.items(.index)[j]);
        switch (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(special.kind)))) {
            .BoxStart, .BoxEnd => {
                const b: Ifc.Size = @intCast(special.data);
                const start = boxes.items(.inline_start)[b];
                const end = boxes.items(.inline_end)[b];
                const m = boxes.items(.margins)[b];
                if (start.border != 0 or start.padding != 0 or end.border != 0 or end.padding != 0 or m.start != 0 or m.end != 0) return true;
            },
            .OutOfFlowInline, .OutOfFlowBlock, .Float => {},
            else => return true,
        }
    }
    return false;
}

/// Whether a soft wrap opportunity follows glyph `i`.
fn isBreakAfter(ifc: *const Ifc, i: usize) bool {
    const order = struct {
        fn f(key: u32, item: u32) std.math.Order {
            return std.math.order(key, item);
        }
    }.f;
    const key: u32 = @intCast(i);
    return std.sort.binarySearch(u32, ifc.break_opportunities.items, key, order) != null or
        std.sort.binarySearch(u32, ifc.atomic_breaks.items, key, order) != null;
}

/// The space glyph `i` is, if it is one line breaking treats specially.
fn spaceAt(ifc: *const Ifc, i: usize) ?Ifc.Space {
    const order = struct {
        fn f(key: u32, item: Ifc.Space) std.math.Order {
            return std.math.order(key, item.glyph);
        }
    }.f;
    const index = std.sort.binarySearch(Ifc.Space, ifc.spaces.items, @as(u32, @intCast(i)), order) orelse return null;
    return ifc.spaces.items[index];
}

/// CSS Text 3 §5 / CSS Text 4 §6.2: split an IFC's content into line boxes of
/// `max_line_box_length`. Lines break greedily (`text-wrap-style: auto | stable`);
/// under `balance` / `pretty` the breaks of some lines are chosen first
/// (`planBreaks`).
pub fn splitIntoLineBoxes(
    layout: *Layout,
    subtree: Subtree.View,
    ifc: *Ifc,
    max_line_box_length: Unit,
    parent_float_ctx: ?flow.FloatContext,
) !IFCLineSplitResult {
    const result = try splitIntoLineBoxesLogical(layout, subtree, ifc, max_line_box_length, parent_float_ctx);
    try bidiVisualOrders(layout.box_tree.ptr.allocator, ifc, subtree);
    return result;
}

fn splitIntoLineBoxesLogical(
    layout: *Layout,
    subtree: Subtree.View,
    ifc: *Ifc,
    max_line_box_length: Unit,
    parent_float_ctx: ?flow.FloatContext,
) !IFCLineSplitResult {
    if ((ifc.text_wrap_style == .balance or ifc.text_wrap_style == .pretty) and parent_float_ctx == null) {
        var plan: Plan = .{};
        defer plan.deinit(layout.allocator);
        if (try planBreaks(layout, subtree, ifc, max_line_box_length, &plan))
            return splitLines(layout, subtree, ifc, max_line_box_length, null, plan.view(), null);
    }
    return splitLines(layout, subtree, ifc, max_line_box_length, parent_float_ctx, .{}, null);
}

fn splitLines(
    layout: *Layout,
    subtree: Subtree.View,
    ifc: *Ifc,
    max_line_box_length: Unit,
    parent_float_ctx: ?flow.FloatContext,
    plan: BreakPlan,
    record: ?*std.ArrayListUnmanaged(LineRecord),
) !IFCLineSplitResult {
    assert(max_line_box_length >= 0);

    // The strut: the root inline box's layout box (CSS 2.1 §10.8.1).
    const top_height = ifc.inline_boxes.items(.above)[0];
    const bottom_height = ifc.inline_boxes.items(.below)[0];
    const nominal_line_h: Unit = top_height +| bottom_height;
    ifc.ascender = top_height;
    ifc.descender = bottom_height;
    const lc: LineContext = .{ .layout = layout, .subtree = subtree, .ifc = ifc };

    var s = IFCLineSplitState.init(layout.allocator, top_height, bottom_height);
    defer s.deinit(layout.allocator);
    s.record = record;

    const glyphs = ifc.glyphs.slice();

    // Word-boundary break-opportunity tracking (Option P).
    // We walk `ifc.break_opportunities` in parallel with the glyph stream
    // and capture state at each break glyph so that a later overflow can
    // rewind to the word boundary instead of breaking mid-word.
    //
    // CRITICAL: we also capture `current_inline_box` and the inline-box
    // stack depth at the break point. If the stack state has changed by
    // the time an overflow occurs (i.e. we crossed a BoxStart or BoxEnd
    // between the break opportunity and the overflow glyph), the rewind
    // is UNSAFE because the recursive inline box state would be inconsistent
    // after re-processing the moved glyphs. In that case we fall back to
    // the char-level break path (same as pre-fix behavior). This protects
    // against the 2026-04-14 popInlineBox assertion crash observed on
    // real-wikipedia / real-lobsters paragraphs with <i>, <b>, <a> inlines.
    var last_break_i: ?usize = null;
    var last_break_cursor: Unit = 0;
    var last_break_elements_1: usize = 0;
    var last_break_current_inline_box: Ifc.Size = 0;
    // The inline boxes open at the last soft wrap opportunity, restored when
    // the line is rewound to it.
    var last_break_stack: std.ArrayListUnmanaged(Ifc.Size) = .{};
    defer last_break_stack.deinit(layout.allocator);
    // CSS Text 3 §5: a word longer than the line overflows it; the line
    // ends at the next soft wrap opportunity.
    var overflowing = false;
    // The advance of the collapsible spaces since the line's last content: removed
    // if the line ends after them (CSS Text 3 §4.1.2), inline box ends between them
    // and the line's end or not.
    var trailing_spaces: Unit = 0;
    var lines: Lines = .{
        .floats = parent_float_ctx,
        .strut_h = nominal_line_h,
        .max_w = max_line_box_length,
        .right = max_line_box_length,
        // A percentage of the block container's own inline size (the line length
        // without floats).
        .indent = if (ifc.first_formatted_line) ifc.text_indent.units(max_line_box_length) else 0,
        .rtl = ifc.direction == .rtl,
    };
    defer lines.deinit(layout.allocator);

    {
        const gi = glyphs.items(.index)[0];
        assert(gi == 0);
        const special = Ifc.Special.decode(glyphs.items(.index)[1]);
        assert(special.kind == .BoxStart);
        assert(@as(Ifc.Size, special.data) == 0);
        s.pushInlineBox(layout.allocator, 0) catch unreachable;
        s.line_box.elements[1] = 2;
        s.line_box.inline_box = null;
        // The first line's space beside the floats.
        try lines.startLine(&s);
    }

    var i: usize = 2;
    outer: while (true) {
    while (i < glyphs.len) : (i += 1) {
        const gi = glyphs.items(.index)[i];
        var metrics = glyphs.items(.metrics)[i];
        const marker = i;
        // Whether the line held content before this glyph.
        const line_had_content = !s.at_line_start;
        if (!line_had_content) trailing_spaces = 0;

        if (gi == 0) {
            i +|= 1;
            const special = Ifc.Special.decode(glyphs.items(.index)[i]);
            switch (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(special.kind)))) {
                .BoxStart => try s.pushInlineBox(layout.allocator, @as(Ifc.Size, special.data)),
                .BoxEnd => s.popInlineBox(@as(Ifc.Size, special.data)),
                .LineBreak => {
                    // CSS 2.1 §9.4.2: an inline box is split where a line ends inside
                    // it. A box whose end follows the break at once has no content
                    // after it: it is not split, and ends — with its end margin,
                    // border and padding — on the line the break ends. That line
                    // then holds the break and those ends; otherwise a break is
                    // between two lines.
                    var ends: usize = 0;
                    while (i + 2 < glyphs.len and glyphs.items(.index)[i + 1] == 0) {
                        const after = Ifc.Special.decode(glyphs.items(.index)[i + 2]);
                        if (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(after.kind))) != .BoxEnd) break;
                        s.popInlineBox(@as(Ifc.Size, after.data));
                        s.cursor +|= glyphs.items(.metrics)[i + 1].advance;
                        i += 2;
                        ends += 2;
                    }
                    if (ends != 0) s.line_box.elements[1] += 2 + ends;
                    s.ending_forced = true;
                    overflowing = false;
                    last_break_i = null;
                    if (try lines.next(&s, lc, if (ends != 0) 0 else 2)) |restart| i = restart -| 1;
                    continue;
                },
                .Tab => {
                    // CSS Text 3 §4.2: to the next tab stop (tab-size 8 spaces),
                    // skipping one closer than half a space.
                    s.at_line_start = false;
                    const space: Unit = special.data;
                    const stop: Unit = @max(1, 8 * space);
                    var advance = stop -| @mod(s.cursor -| s.line_box.x_offset, stop);
                    if (advance * 2 < space) advance +|= stop;
                    glyphs.items(.metrics)[marker].advance = advance;
                    metrics.advance = advance;
                },
                .InlineBlock, .ZeroGlyphIndex, .Symbol => s.at_line_start = false,
                // Out of flow, a float: not content of the line (spaces around
                // it collapse as if it were not there).
                .OutOfFlowInline, .OutOfFlowBlock, .Float => {},
            }
        } else if (s.at_line_start) {
            if (spaceAt(ifc, i)) |space| {
                if (space.collapsible) {
                    // CSS Text 3 §4.1.2: removed at the start of a line.
                    s.line_box.elements[1] += 1;
                    s.line_box.lead_end = i + 1;
                    continue;
                }
            }
            s.at_line_start = false;
        }

        // CSS Text 3 §5: content fits by its advance measure (as Blink
        // compares inline item widths); ink past a glyph's advance does not
        // count. Spaces never start the break: they hang or are removed at
        // the end of the line (§4.1.2); other glyphs without ink (U+00A0, a
        // zero-width space) count by their advance, as in Blink. A line with
        // content that has no advance yet (a zero-width space, an empty atomic
        // inline) is ended as well (Blink, measured).
        // An inline box's start or end counts by its margin, border and padding
        // (Blink's open / close tag items: a `margin-right` alone ends a line).
        const box_edge = gi == 0 and switch (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(Ifc.Special.decode(glyphs.items(.index)[i]).kind)))) {
            .BoxStart, .BoxEnd => true,
            else => false,
        };
        const counts = metrics.width > 0 or (metrics.advance > 0 and (box_edge or (gi != 0 and spaceAt(ifc, i) == null)));
        // An inline box's end (its padding, border, margin) after collapsible spaces
        // fits if it fits without them: the line can end after the box, with the
        // spaces removed (Chromium measured: `<a style="padding-right:14.4px">View
        // data on GitHub </a>` stays on a line exactly as wide as its max-content).
        const is_box_end = gi == 0 and @as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(Ifc.Special.decode(glyphs.items(.index)[i]).kind))) == .BoxEnd;
        const fit_cursor = if (is_box_end) s.cursor -| trailing_spaces else s.cursor;
        // On a line the plan decides (one that starts in a planned range), content
        // never ends the line by overflowing it (Blink's `SetBreakAt`: the
        // available width is "nearly max"). The first line's elements start at the
        // root inline box's start (glyph 0).
        const by_width = !plan.decides(@max(s.line_box.elements[0], 2));
        // Blink `LineBreaker`: content fits in the available width plus one layout
        // unit (`AvailableWidthToFit`, `LayoutUnit::AddEpsilon`; measured: 9345/64 px
        // of text stays on a 146px line, 9346/64 does not).
        const fit_right = lines.right +| 1;
        if (by_width and !overflowing and counts and !(s.cursor > s.line_box.x_offset or line_had_content) and
            s.cursor +| metrics.advance > fit_right and ifc.overflow_wrap != .break_word)
        {
            // The line's first content overflows it: the line ends at the next
            // soft wrap opportunity (Blink, measured).
            overflowing = true;
        } else if (by_width and !overflowing and (s.cursor > s.line_box.x_offset or line_had_content) and counts and fit_cursor +| metrics.advance > fit_right) {
            if (last_break_i != null and last_break_elements_1 > s.line_box.elements[0]) {
                if (try lines.rewindPastFloat(&s, last_break_i.?)) |restart| {
                    overflowing = false;
                    last_break_i = null;
                    i = restart -| 1;
                    continue;
                }
                // End the line at the last soft wrap opportunity and lay
                // out what follows it again on the next line.
                s.cursor = last_break_cursor;
                s.line_box.elements[1] = last_break_elements_1;
                s.inline_box_stack.clearRetainingCapacity();
                try s.inline_box_stack.appendSlice(layout.allocator, last_break_stack.items);
                s.current_inline_box = last_break_current_inline_box;
                i = last_break_i.?; // the loop's i += 1 resumes after it
                last_break_i = null;
                if (try lines.next(&s, lc, 0)) |restart| i = restart -| 1;
                continue;
            } else if (ifc.overflow_wrap == .break_word) {
                // overflow-wrap: break-word — an unbreakable word may break
                // anywhere when the line has no other opportunity.
                if (try lines.next(&s, lc, 0)) |restart| {
                    overflowing = false;
                    last_break_i = null;
                    i = restart -| 1;
                    continue;
                }
            } else {
                overflowing = true;
            }
        }

        if (gi == 0) {
            const special = Ifc.Special.decode(glyphs.items(.index)[i]);
            switch (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(special.kind)))) {
                .InlineBlock => {
                    const block_box_index = @as(Subtree.Size, special.data);
                    try s.inline_blocks_in_this_line_box.append(layout.allocator, inlineBlockPlacement(layout, subtree, ifc, block_box_index, s.cursor, i, s.current_inline_box));
                },
                // Its static position (CSS 2.1 §10.3.7), set with the line's.
                .OutOfFlowInline, .OutOfFlowBlock => |kind| {
                    const block_box_index = @as(Subtree.Size, special.data);
                    try s.inline_blocks_in_this_line_box.append(layout.allocator, .{
                        .offset = &subtree.items(.offset)[block_box_index],
                        .cursor = s.cursor,
                        .at = i,
                        .above = 0,
                        .height = 0,
                        .line_relative = if (kind == .OutOfFlowInline) .static_in_line else .static_next_line,
                    });
                },
                // CSS 2.1 §9.5.1: placed here, on this line or below it.
                .Float => try lines.meetFloat(&s, @as(Subtree.Size, special.data), i, &last_break_cursor),
                .LineBreak => unreachable,
                else => {},
            }
            // A soft wrap opportunity just before an out-of-flow box moves
            // past it: taking no space, it stays on the line it follows when
            // the line ends there (as Blink does).
            const kind_tag = @as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(special.kind)));
            const moves_break = (kind_tag == .OutOfFlowInline or kind_tag == .OutOfFlowBlock or kind_tag == .Float) and
                last_break_i != null and last_break_elements_1 == s.line_box.elements[1];
            s.line_box.elements[1] += 2;
            if (moves_break) {
                last_break_i = i;
                last_break_elements_1 = s.line_box.elements[1];
                if (lines.endsAfter(i)) {
                    overflowing = false;
                    last_break_i = null;
                    if (try lines.next(&s, lc, 0)) |restart| i = restart -| 1;
                }
                continue;
            }
        } else {
            s.line_box.elements[1] += 1;
        }

        s.cursor +|= metrics.advance;
        if (gi != 0) {
            const space = spaceAt(ifc, i);
            trailing_spaces = if (space != null and space.?.collapsible) trailing_spaces +| metrics.advance else 0;
        } else switch (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(Ifc.Special.decode(glyphs.items(.index)[i]).kind)))) {
            .BoxStart, .BoxEnd, .OutOfFlowInline, .OutOfFlowBlock, .Float => {},
            else => trailing_spaces = 0,
        }

        if (plan.endsAfter(i) or lines.endsAfter(i)) {
            overflowing = false;
            last_break_i = null;
            if (try lines.next(&s, lc, 0)) |restart| i = restart -| 1;
            continue;
        }

        if (isBreakAfter(ifc, i)) {
            if (overflowing) {
                // The overflowing word ends here — after the spaces that follow
                // it when there is an opportunity after them: they hang (§4.1.2;
                // an opportunity after an atomic inline comes before them).
                var last_space: ?usize = null;
                var j = i + 1;
                while (j < glyphs.len and spaceAt(ifc, j) != null) : (j += 1) last_space = j;
                if (last_space) |l| if (isBreakAfter(ifc, l)) continue;
                overflowing = false;
                if (!(by_width and nextItemFits(glyphs, i, s.cursor, fit_right))) {
                    last_break_i = null;
                    if (try lines.next(&s, lc, 0)) |restart| i = restart -| 1;
                    continue;
                }
                // The next item brings the line back within its width: the line
                // goes on, and may still end here.
            }
            last_break_i = i;
            last_break_cursor = s.cursor;
            last_break_elements_1 = s.line_box.elements[1];
            last_break_current_inline_box = s.current_inline_box;
            last_break_stack.clearRetainingCapacity();
            try last_break_stack.appendSlice(layout.allocator, s.inline_box_stack.items);
        }
    }

    // CSS Inline 3 §2.3: the last line box (the only one not ended by a
    // forced or soft break) is a phantom when it has no content — after a
    // trailing <br> or preserved newline, or the only line of an IFC that
    // holds nothing but inter-element white space and out-of-flow boxes. It
    // has zero height for what is positioned in it (out-of-flow static
    // positions: a block-level one goes below the line, which is at the
    // IFC's top; inline boxes: zero-size at its start) and does not exist
    // otherwise — it is kept, flagged, so that those boxes have a position,
    // and adds no height.
    if (s.line_box.elements[1] > s.line_box.elements[0]) {
        if (!lineHasContent(ifc, s.line_box)) {
            const top = s.line_box.baseline;
            try s.finishLineBox(lc, true, lines.right);
            s.line_box.phantom = true;
            try layout.box_tree.appendLineBox(ifc, s.line_box);
            // A phantom line has no height: its floats go at its top.
            try lines.placeDeferred(top);
            return .{ .height = top, .longest_line_box_length = s.longest_line_box_length };
        }
        try s.finishLineBox(lc, false, lines.right);
        if (try lines.redo(&s)) |restart| {
            overflowing = false;
            last_break_i = null;
            i = restart;
            continue :outer;
        }
        try layout.box_tree.appendLineBox(ifc, s.line_box);
        try lines.placeDeferred(s.line_box.baseline +| s.max_bottom_height);
    }
    break;
    }

    return IFCLineSplitResult{
        .height = if (ifc.line_boxes.items.len > 0)
            ifc.line_boxes.items[ifc.line_boxes.items.len - 1].baseline +| s.max_bottom_height
        else
            0, // TODO: This is never reached because the root inline box always creates at least 1 line box.
        .longest_line_box_length = s.longest_line_box_length,
    };
}

/// On a line that overflows, does the item after the soft wrap opportunity at
/// glyph `i` bring the line back within its width? An inline box start whose
/// negative margin moves the cursor back to `fit_right` or before it, or an
/// atomic inline whose whole margin box (with a negative margin) ends there:
/// the opportunity then does not end the line (Blink `LineBreaker::
/// HandleOpenTag`, measured: only the next item counts — an atomic inline that
/// first adds width ends the line —, and an atomic inline must fit whole).
fn nextItemFits(glyphs: anytype, i: usize, cursor: Unit, fit_right: Unit) bool {
    if (i + 2 >= glyphs.len or glyphs.items(.index)[i + 1] != 0) return false;
    const special = Ifc.Special.decode(glyphs.items(.index)[i + 2]);
    return switch (@as(std.meta.Tag(BoxTreeManaged.SpecialGlyph), @enumFromInt(@intFromEnum(special.kind)))) {
        .BoxStart, .InlineBlock => cursor +| glyphs.items(.metrics)[i + 1].advance <= fit_right,
        else => false,
    };
}

/// The baseline of inline-block `index`, as a distance from its border-box
/// top, or null when it has none (it then aligns by its bottom margin
/// edge). CSS 2.1 §10.8.1: the baseline of its last line box in normal
/// flow, unless it has no in-flow line boxes or it is a scroll container
/// (CSS Overflow 3 §3.1 / CSS Inline 3 §4.2: `overflow: clip` keeps it). A flex or grid container's baseline comes from its first item
/// (CSS Flexbox 1 §8.5, CSS Grid 1 §9.3; its last baseline from its last
/// item), synthesized from the item's bottom border edge when the item has
/// none.
fn inlineBlockBaseline(layout: *Layout, subtree: Subtree.View, index: Subtree.Size) ?Unit {
    // CSS Contain 2 §3.2 item 7: a layout containment box is treated as having no
    // baseline (size and paint containment keep it: measured).
    if (subtree.items(.intrinsic)[index].layout_contained) return null;
    if (subtree.items(.node)[index]) |node| {
        if (form_controls.baseline(layout, node, subtree.items(.box_offsets)[index])) |b| return b;
    }
    // An inline-level table: its first row's (`table.baseline`).
    if (subtree.items(.node)[index]) |node| if (layout.computer.committedValue(.box_gen, .box_style, node)) |v| if (v.display == .inline_table)
        return table.baseline(layout, subtree, index);
    return switch (subtree.items(.inner_block)[index]) {
        .flex, .grid => boxBaseline(layout, subtree, index, .first),
        .flow => if (subtree.items(.overflow)[index].scrollContainer()) null else boxBaseline(layout, subtree, index, .last),
    };
}

const BaselineSet = enum { first, last };

/// The first or last baseline of block `index` (CSS Box Alignment 3 §9.1),
/// from its border-box top: from its in-flow children (the first or last
/// one that has a baseline; for a flex or grid container the first or last
/// item, synthesized from the item's bottom border edge if it has none).
fn boxBaseline(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, comptime set: BaselineSet) ?Unit {
    const skips = subtree.items(.skip);
    const end = index + skips[index];
    const content_top = subtree.items(.box_offsets)[index].content_pos.y;
    const is_container = subtree.items(.inner_block)[index] != .flow;
    var result: ?Unit = null;
    var child = index + 1;
    while (child < end) : (child += skips[child]) {
        if (subtree.items(.out_of_flow)[child]) continue;
        if (!is_container and subtree.items(.type)[child] == .block and subtree.items(.float_side)[child] != .none) continue;
        // An inline-block's last line box (CSS 2.1 §10.8.1) is not one inside a
        // scroll container: an in-flow scroll container, even an empty one, leaves
        // the box without a baseline unless a line follows it (Chromium measured).
        if (set == .last and !is_container and subtree.items(.type)[child] == .block and subtree.items(.overflow)[child].scrollContainer()) {
            result = null;
            continue;
        }
        const own = entryBaseline(layout, subtree, child, set) orelse
            (if (is_container and subtree.items(.type)[child] == .block) subtree.items(.box_offsets)[child].border_pos.y + subtree.items(.box_offsets)[child].border_size.h else null);
        if (own) |b| {
            const baseline = content_top + subtree.items(.offset)[child].y + b;
            if (set == .first) return baseline;
            result = baseline;
        }
    }
    return result;
}

/// The baseline of subtree entry `index` (a block, an IFC or a subtree
/// proxy), from the entry's offset origin.
fn entryBaseline(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, comptime set: BaselineSet) ?Unit {
    const box_tree = layout.box_tree.ptr;
    const bo = subtree.items(.box_offsets)[index];
    return switch (subtree.items(.type)[index]) {
        .ifc_container => |ifc_id| blk: {
            const ifc = box_tree.getIfc(ifc_id);
            if (!ifc.has_visible_content) break :blk null;
            // A phantom line box has no baseline (CSS Inline 3 §2.3).
            const lines = ifc.line_boxes.items;
            const line = if (set == .first) first: {
                for (lines) |l| if (!l.phantom) break :first l;
                break :blk null;
            } else last: {
                var k = lines.len;
                while (k > 0) : (k -|= 1) if (!lines[k -| 1].phantom) break :last lines[k -| 1];
                break :blk null;
            };
            break :blk bo.border_pos.y +| line.baseline;
        },
        // CSS Contain 2 §3.2 item 7: a layout containment box has no baseline; its
        // container's baseline comes from the boxes around it (a closed details'
        // content leaves the summary's).
        .block => if (subtree.items(.intrinsic)[index].layout_contained)
            null
        else if (boxBaseline(layout, subtree, index, set)) |b| bo.border_pos.y + b else null,
        .subtree_proxy => |child_id| blk: {
            const child_subtree = box_tree.getSubtree(child_id).view();
            const own = entryBaseline(layout, child_subtree, 0, set) orelse break :blk null;
            break :blk child_subtree.items(.offset)[0].y +| own;
        },
    };
}

/// Resolve em values in horizontal edges to px.
fn resolveHorizontalEdgesEm(edges: ComputedValues(.horizontal_edges), basis: zss.values.types.FontBasis) ComputedValues(.horizontal_edges) {
    return .{
        .margin_left = edges.margin_left.resolveEm(basis),
        .margin_right = edges.margin_right.resolveEm(basis),
        .padding_left = edges.padding_left.resolveEm(basis),
        .padding_right = edges.padding_right.resolveEm(basis),
        .border_left = edges.border_left.resolveEm(basis),
        .border_right = edges.border_right.resolveEm(basis),
    };
}

/// Resolve em values in vertical edges to px.
fn resolveVerticalEdgesEm(edges: ComputedValues(.vertical_edges), basis: zss.values.types.FontBasis) ComputedValues(.vertical_edges) {
    return .{
        .margin_top = edges.margin_top.resolveEm(basis),
        .margin_bottom = edges.margin_bottom.resolveEm(basis),
        .padding_top = edges.padding_top.resolveEm(basis),
        .padding_bottom = edges.padding_bottom.resolveEm(basis),
        .border_top = edges.border_top.resolveEm(basis),
        .border_bottom = edges.border_bottom.resolveEm(basis),
    };
}
