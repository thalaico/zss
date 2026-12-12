const BoxTreeManaged = @This();

const std = @import("std");
const zss = @import("../zss.zig");

const BoxTree = zss.BoxTree;
const BackgroundImage = BoxTree.BackgroundImage;
const BackgroundImages = BoxTree.BackgroundImages;
const BlockRef = BoxTree.BlockRef;
const GeneratedBox = BoxTree.GeneratedBox;
const Ifc = BoxTree.InlineFormattingContext;
const Subtree = BoxTree.Subtree;

ptr: *BoxTree,

pub fn setGeneratedBox(box_tree: BoxTreeManaged, node: zss.Environment.NodeId, generated_box: GeneratedBox) !void {
    try box_tree.ptr.node_to_generated_box.putNoClobber(box_tree.ptr.allocator, node, generated_box);
}

pub fn newSubtree(box_tree: BoxTreeManaged) !*Subtree {
    const all_subtrees = &box_tree.ptr.subtrees;
    const id_int = std.math.cast(std.meta.Tag(Subtree.Id), all_subtrees.items.len) orelse return error.SizeLimitExceeded;

    try all_subtrees.ensureUnusedCapacity(box_tree.ptr.allocator, 1);
    const subtree = try box_tree.ptr.allocator.create(Subtree);
    all_subtrees.appendAssumeCapacity(subtree);
    subtree.* = .{ .id = @enumFromInt(id_int), .parent = null };
    return subtree;
}

pub fn appendBlockBox(box_tree: BoxTreeManaged, subtree: *Subtree) !Subtree.Size {
    const new_len = std.math.add(Subtree.Size, @intCast(subtree.blocks.len), 1) catch return error.SizeLimitExceeded;
    try subtree.blocks.resize(box_tree.ptr.allocator, new_len);
    // One slice for every column: `items` computes all of them on each call.
    const blocks = subtree.blocks.slice();
    blocks.items(.intrinsic)[new_len - 1] = .{};
    blocks.items(.percent_width)[new_len - 1] = .{ .percentage = .{ .number = 0 } };
    blocks.items(.specified_margins)[new_len - 1] = .{ 0, 0 };
    blocks.items(.block_margins)[new_len - 1] = .{ 0, 0 };
    blocks.items(.min_block_size)[new_len - 1] = 0;
    blocks.items(.max_block_size)[new_len - 1] = std.math.maxInt(zss.math.Unit);
    blocks.items(.min_inline_size)[new_len - 1] = 0;
    blocks.items(.max_inline_size)[new_len - 1] = std.math.maxInt(zss.math.Unit);
    blocks.items(.bfc_floats)[new_len - 1] = false;
    blocks.items(.containing_block)[new_len - 1] = .{ -1, -1 };
    blocks.items(.creates_absolute_cb)[new_len - 1] = false;
    blocks.items(.fixed_position)[new_len - 1] = false;
    blocks.items(.collapsed_borders)[new_len - 1] = false;
    blocks.items(.caption_extents)[new_len - 1] = .{ 0, 0 };
    return new_len - 1;
}

pub fn newIfc(box_tree: BoxTreeManaged, parent_block: BlockRef) !*Ifc {
    const all_ifcs = &box_tree.ptr.ifcs;
    const id_int = std.math.cast(std.meta.Tag(Ifc.Id), all_ifcs.items.len) orelse return error.SizeLimitExceeded;

    try all_ifcs.ensureUnusedCapacity(box_tree.ptr.allocator, 1);
    const ifc = try box_tree.ptr.allocator.create(Ifc);
    all_ifcs.appendAssumeCapacity(ifc);
    ifc.* = .{ .id = @enumFromInt(id_int), .parent_block = parent_block };
    return ifc;
}

pub fn appendInlineBox(box_tree: BoxTreeManaged, ifc: *Ifc) !Ifc.Size {
    const new_len = std.math.add(Ifc.Size, @intCast(ifc.inline_boxes.len), 1) catch return error.SizeLimitExceeded;
    try ifc.inline_boxes.resize(box_tree.ptr.allocator, new_len);
    return new_len - 1;
}

pub fn appendGlyph(box_tree: BoxTreeManaged, ifc: *Ifc, glyph: Ifc.GlyphIndex) !void {
    ifc.shape_tail = null;
    try ifc.glyphs.append(box_tree.ptr.allocator, .{ .index = glyph, .metrics = undefined });
}

/// This enum is derived from `Ifc.Special.Kind`
pub const SpecialGlyph = union(enum(u16)) {
    ZeroGlyphIndex = 1,
    BoxStart: Ifc.Size,
    BoxEnd: Ifc.Size,
    InlineBlock: Subtree.Size,
    Tab: u16,
    /// Represents a mandatory line break in the text.
    /// data indexes `Ifc.line_break_nodes` (`Ifc.no_line_break_node`: none).
    LineBreak: u16,
    /// Where an absolutely positioned box would have been in the line (its
    /// static position, CSS 2.1 §10.3.7), for a box that was inline-level
    /// before it was blockified: in the line. Takes no space.
    /// data is the index of the block box.
    OutOfFlowInline: Subtree.Size,
    /// Likewise for a block-level one: at the start of the next line.
    OutOfFlowBlock: Subtree.Size,
    /// A list marker's shape: the index of its `Ifc.Symbol`.
    Symbol: u16,
    /// A float in the content: data is the index of the block box.
    Float: Subtree.Size,
};

pub fn appendSpecialGlyph(
    box_tree: BoxTreeManaged,
    ifc: *Ifc,
    comptime tag: std.meta.Tag(SpecialGlyph),
    data: @TypeOf(@field(@as(SpecialGlyph, undefined), @tagName(tag))),
) !void {
    const special: Ifc.Special = .{
        .kind = zss.meta.coerceEnum(Ifc.Special.Kind, tag),
        .data = switch (tag) {
            .ZeroGlyphIndex => undefined,
            .LineBreak, .BoxStart, .BoxEnd, .InlineBlock, .Tab, .OutOfFlowInline, .OutOfFlowBlock, .Symbol, .Float => data,
        },
    };
    // Anything but the start or end of an inline box breaks shaping (CSS Text 3 §7.3;
    // the box's own edges are judged by the caller, `inline.zig`).
    if (tag != .BoxStart and tag != .BoxEnd) ifc.shape_tail = null;
    try ifc.glyphs.append(box_tree.ptr.allocator, .{ .index = 0, .metrics = undefined });
    try ifc.glyphs.append(box_tree.ptr.allocator, .{ .index = @bitCast(special), .metrics = undefined });
}

pub fn appendLineBox(box_tree: BoxTreeManaged, ifc: *Ifc, line_box: Ifc.LineBox) !void {
    try ifc.line_boxes.append(box_tree.ptr.allocator, line_box);
}

pub fn allocBackgroundImages(box_tree: BoxTreeManaged, count: BackgroundImages.Size) !struct { BackgroundImages.Handle, []BackgroundImage } {
    const bi = &box_tree.ptr.background_images;
    const handle_int = std.math.add(std.meta.Tag(BackgroundImages.Handle), @intCast(bi.slices.items.len), 1) catch return error.SizeLimitExceeded;
    const begin: BackgroundImages.Size = @intCast(bi.images.items.len);
    const end = std.math.add(BackgroundImages.Size, begin, count) catch return error.SizeLimitExceeded;

    try bi.slices.ensureUnusedCapacity(box_tree.ptr.allocator, 1);
    const images = try bi.images.addManyAsSlice(box_tree.ptr.allocator, count);
    bi.slices.appendAssumeCapacity(.{ .begin = begin, .end = end });

    return .{ @enumFromInt(handle_int), images };
}
