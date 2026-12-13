const BoxGen = @This();

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const MultiArrayList = std.MultiArrayList;

const zss = @import("../zss.zig");
const math = zss.math;
const Environment = zss.Environment;
const Fonts = zss.Fonts;
const Images = zss.Images;
const NodeId = Environment.NodeId;
const Stack = zss.Stack;

const Layout = @import("../Layout.zig");
const IsRoot = Layout.IsRoot;

const flow = @import("flow.zig");
const form_controls = @import("form_controls.zig");
const grid = @import("grid.zig");
const markers = @import("./markers.zig");
const fieldset = @import("./fieldset.zig");
const multicol = @import("./multicol.zig");
const flex = @import("flex.zig");
const intrinsic = @import("intrinsic.zig");
const bfc = @import("bfc.zig");
const line_clamp = @import("line_clamp.zig");
const initial = @import("initial.zig");
const @"inline" = @import("inline.zig");
const solve = @import("solve.zig");
const sizing = @import("sizing.zig");
const positioned = @import("positioned.zig");
const table = @import("table.zig");
const reuse = @import("reuse.zig");
const relayout = @import("relayout.zig");

const BoxTree = zss.BoxTree;
const BackgroundImage = BoxTree.BackgroundImage;
const BackgroundImages = BoxTree.BackgroundImages;
const BlockRef = BoxTree.BlockRef;
const GeneratedBox = BoxTree.GeneratedBox;
const Ifc = BoxTree.InlineFormattingContext;
const Subtree = BoxTree.Subtree;

/// A stack used to keep track of block formatting contexts.
bfc_stack: zss.Stack(usize) = .init(undefined),
inline_context: @"inline".Context = .{},
table_context: table.Context = .{},
stacks: Stacks = .{},

/// Per-grid-container info preserved past initial layout so nested grids
/// can be re-laid-out when their parent grid resolves a smaller cell width.
/// Without this, relayoutSubtree only updates block widths and leaves the
/// inner grid's track sizes stale at the original (wider) container width.
grid_containers: std.AutoHashMapUnmanaged(GridContainerKey, GridContainerInfo) = .{},
/// The placement of every grid item that has one (keyed by the item's block; an
/// item without an entry is auto-placed).
grid_items: std.AutoHashMapUnmanaged(GridContainerKey, GridItemPlacement) = .{},
/// Per-flex-container info preserved past initial layout so nested flex
/// containers can be re-laid-out when their parent grid resolves a smaller
/// cell width. Without this, relayoutSubtree only updates block widths and
/// leaves flex item sizes stale at the original (wider) container width.
flex_containers: std.AutoHashMapUnmanaged(FlexContainerKey, FlexContainerInfo) = .{},

/// The four <grid-line>s of a grid item (`grid-row-start` …, CSS Grid 2 §8.3).
pub const GridItemPlacement = struct {
    row_start: zss.values.types.GridLine = .auto,
    column_start: zss.values.types.GridLine = .auto,
    row_end: zss.values.types.GridLine = .auto,
    column_end: zss.values.types.GridLine = .auto,

    pub fn isAuto(self: GridItemPlacement) bool {
        return self.row_start.kind == .auto and self.column_start.kind == .auto and self.row_end.kind == .auto and self.column_end.kind == .auto;
    }
};

pub const GridContainerKey = struct {
    subtree_id: Subtree.Id,
    block_idx: Subtree.Size,
};

/// What a grid container's layout reads of its computed style (CSS Grid 2 §7):
/// the box generation records it, `grid.zig` lays the items out from it.
pub const GridContainerInfo = struct {
    /// The container's `direction` is `rtl`: the column axis runs right to left
    /// (CSS Grid 2 §1.1: the inline axis; column line 1 is the right edge).
    rtl: bool = false,
    column_gap: zss.values.types.Gap = .normal,
    row_gap: zss.values.types.Gap = .normal,
    columns: ?*const zss.values.types.GridTrackList = null,
    rows: ?*const zss.values.types.GridTrackList = null,
    areas: ?*const zss.values.types.GridAreas = null,
    auto_flow: zss.values.types.GridAutoFlow = .{},
    auto_columns: ?*const zss.values.types.GridTrackList = null,
    auto_rows: ?*const zss.values.types.GridTrackList = null,
    /// `justify-content`: how the columns are distributed (CSS Box Alignment 3 §5).
    justify_content: zss.values.types.JustifyContent = .normal,
    /// `align-content`: how the rows are.
    align_content: zss.values.types.JustifyContent = .normal,
    align_content_overflow: zss.values.types.OverflowPosition = .none,
    /// The container's and the root's font sizes, for `em` / `rem` track sizes.
    font_size_px: f32 = 16,
    root_font_size_px: f32 = 16,
    /// The container's font metrics record (`ex`, `ch`, …; `types.FontBasis`).
    metrics: zss.values.calc.MetricsRef = .none,
    /// `align-items` / `justify-items` (CSS Box Alignment 3 §6.1, §6.2).
    align_items: zss.values.types.AlignItems = .normal,
    justify_items: zss.values.types.AlignItems = .normal,
    /// Size containment (CSS Contain 2 §3.1): the grid is sized as an empty grid —
    /// its explicit tracks without items — on the contained axes, or by its explicit
    /// intrinsic height (CSS Sizing 4 §5.2; -1: none).
    contain: zss.values.types.ContainerType = .normal,
    explicit_height: math.Unit = -1,
};

pub const FlexContainerKey = struct {
    subtree_id: Subtree.Id,
    block_idx: Subtree.Size,
};

/// What a flex container's layout reads of its computed style (CSS Flexbox 1 §5,
/// §8): the box generation records it, `flex.zig` lays the items out from it.
pub const FlexContainerInfo = struct {
    /// A `-webkit-box` / `-webkit-inline-box` (Compat §3.4.4, §3.4.5): the flex layout
    /// with Chromium's legacy rules (`flow.webkitBox`).
    webkit_box: bool = false,
    direction: zss.values.types.FlexDirection = .row,
    wrap: zss.values.types.FlexWrap = .nowrap,
    /// The container's `direction` is `rtl`: its inline axis runs right to left
    /// (Flexbox 1 §2: a row's main-start, a column's cross-start is the right).
    rtl: bool = false,
    justify_content: zss.values.types.JustifyContent = .normal,
    align_items: zss.values.types.AlignItems = .normal,
    align_content: zss.values.types.JustifyContent = .normal,
    align_content_overflow: zss.values.types.OverflowPosition = .none,
    row_gap: zss.values.types.Gap = .normal,
    column_gap: zss.values.types.Gap = .normal,
    /// The container's and the root's font sizes, for `em` / `rem` gaps.
    font_size_px: f32 = 16,
    root_font_size_px: f32 = 16,
    /// The container's font metrics record (`ex`, `ch`, …; `types.FontBasis`).
    metrics: zss.values.calc.MetricsRef = .none,
    env: ?*const zss.Environment = null,

    pub fn fontBasis(info: *const FlexContainerInfo) zss.values.types.FontBasis {
        return .{ .font_size = info.font_size_px, .root_font_size = info.root_font_size_px, .metrics = info.metrics };
    }

    pub fn isColumn(info: *const FlexContainerInfo) bool {
        return info.direction == .column or info.direction == .column_reverse;
    }

    pub fn isReverse(info: *const FlexContainerInfo) bool {
        return info.direction == .row_reverse or info.direction == .column_reverse;
    }

    /// The main axis runs against its physical axis (right to left, bottom to top):
    /// `-reverse`, or a row in `direction: rtl` (Flexbox 1 §5.1).
    pub fn mainFlipped(info: *const FlexContainerInfo) bool {
        return info.isReverse() != (info.rtl and !info.isColumn());
    }

    /// The cross axis runs against its physical axis: `wrap-reverse`, or a
    /// column's in `direction: rtl` (Flexbox 1 §5.2).
    pub fn crossFlipped(info: *const FlexContainerInfo) bool {
        return (info.wrap == .wrap_reverse) != (info.rtl and info.isColumn());
    }

    /// The gap between the items of a line: `column-gap` in a row, `row-gap` in a
    /// column (CSS Box Alignment 3 §8); `main_size`: the container's inner main
    /// size when definite.
    pub fn mainGap(info: *const FlexContainerInfo, main_size: ?zss.math.Unit) zss.math.Unit {
        return solve.gap(info.env.?, if (info.isColumn()) info.row_gap else info.column_gap, info.fontBasis(), main_size);
    }

    /// The gap between lines.
    pub fn crossGap(info: *const FlexContainerInfo, cross_size: ?zss.math.Unit) zss.math.Unit {
        return solve.gap(info.env.?, if (info.isColumn()) info.column_gap else info.row_gap, info.fontBasis(), cross_size);
    }
};

pub const Stacks = struct {
    mode: zss.Stack(Mode) = .{},
    subtree: zss.Stack(struct {
        id: Subtree.Id,
        depth: Subtree.Size,
    }) = .{},
    block: zss.Stack(Block) = .{},
    block_info: zss.Stack(BlockInfo) = .{},

    containing_block_size: zss.Stack(ContainingBlockSize) = .{},
};

pub const Mode = enum {
    flow,
    @"inline",
};

pub fn getLayout(box_gen: *BoxGen) *Layout {
    return @fieldParentPtr("box_gen", box_gen);
}

pub fn deinit(box_gen: *BoxGen) void {
    const allocator = box_gen.getLayout().allocator;
    box_gen.bfc_stack.deinit(allocator);
    box_gen.inline_context.deinit(allocator);
    box_gen.table_context.deinit(allocator);
    box_gen.stacks.mode.deinit(allocator);
    box_gen.stacks.subtree.deinit(allocator);
    box_gen.stacks.block.deinit(allocator);
    box_gen.stacks.block_info.deinit(allocator);
    box_gen.stacks.containing_block_size.deinit(allocator);
    box_gen.grid_containers.deinit(allocator);
    box_gen.grid_items.deinit(allocator);
    box_gen.flex_containers.deinit(allocator);
}

pub fn run(box_gen: *BoxGen) !void {
    const allocator = box_gen.getLayout().allocator;
    box_gen.table_context = table.Context.init(allocator);
    const t_analyze = Layout.now();
    try analyzeAllNodes(box_gen);
    reuse.finish(box_gen.getLayout());
    try reuse.repaint(box_gen.getLayout());
    Layout.profile.analyze_ns +|= Layout.now() -| t_analyze;
    // Absolutely positioned boxes: final sizes and positions.
    const t_abs = Layout.now();
    positioned.run(box_gen.getLayout());
    Layout.profile.abs_ns +|= Layout.now() -| t_abs;
}

fn analyzeAllNodes(box_gen: *BoxGen) !void {
    {
        try initial.beginMode(box_gen);
        const root_node, const root_box_style = (try analyzeNode(box_gen.getLayout(), .root, false, null)) orelse {
            try box_gen.dispatchNullNode(.root, {});
            return;
        };
        try box_gen.dispatch(.root, {}, root_node, root_box_style);
    }

    while (box_gen.stacks.mode.top) |mode| {
        const parent_blockifies = if (box_gen.stacks.block_info.top) |parent_info|
            parent_info.is_flex_container or parent_info.is_grid_container
        else
            false;
        // A fieldset whose rendered legend is still to come (HTML §15.3.12).
        const legend_parent: ?NodeId = if (box_gen.stacks.block_info.top) |parent_info|
            (if (parent_info.fieldset == .awaiting_legend) parent_info.node else null)
        else
            null;
        const t0 = Layout.now();
        const analyzed = try analyzeNode(box_gen.getLayout(), .not_root, parent_blockifies, legend_parent);
        const t1 = Layout.now();
        Layout.profile.analyze_node_ns +|= t1 -| t0;
        const node, const box_style = analyzed orelse {
            try box_gen.dispatchNullNode(.not_root, mode);
            Layout.profile.null_ns +|= Layout.now() -| t1;
            continue;
        };
        try box_gen.dispatch(.not_root, mode, node, box_style);
        Layout.profile.dispatch_ns[@intFromEnum(mode)] +|= Layout.now() -| t1;
    }

    try box_gen.dispatchNullNode(.root, {});
}

/// Returns the next node and its box style, or `null` if there is no next node.
/// `parent_blockifies` is true when the parent block is a flex or grid
/// container, triggering CSS Display §2.7 blockification.
/// `legend_parent` is a fieldset parent block that has no rendered legend yet.
fn analyzeNode(layout: *Layout, comptime is_root: IsRoot, parent_blockifies: bool, legend_parent: ?NodeId) !?struct { NodeId, BoxTree.BoxStyle } {
    const node = (try layout.currentNode()) orelse return null;
    try layout.computer.setCurrentNode(.box_gen, node);

    switch (layout.inputs.env.getNodeProperty(.category, node)) {
        .text => {
            return .{ node, .text };
        },
        .element => {
            var specified_box_style = layout.computer.getSpecifiedValue(.box_gen, .box_style);
            // CSS Pseudo 4 §2.6: a ::before / ::after whose content computes
            // to none generates no box.
            if (layout.inputs.env.isPseudoElement(node)) switch (layout.computer.getSpecifiedValue(.box_gen, .generated_content).content) {
                .normal, .none => specified_box_style.display = .none,
                else => {},
            };
            const computed_box_style, var used_box_style = solve.boxStyle(specified_box_style, is_root, parent_blockifies);
            layout.computer.setComputedValue(.box_gen, .box_style, layout.computer.withBoxStyleMetrics(.box_gen, node, computed_box_style));
            // CSS 2.1 §9.2.2: an inline-level replaced element is an atomic
            // inline-level box, laid out as an inline-block with no content.
            if (used_box_style.outer == .@"inline" and used_box_style.outer.@"inline" == .@"inline" and
                layout.inputs.env.getNodeProperty(.replaced, node) != .no)
                used_box_style.outer = .{ .@"inline" = .{ .block = .flow } };
            // HTML §15.3.6 (`br { display-outside: newline; }`): a `br` that
            // generates a box is a line break whatever its `display`, `float`
            // or `position` (Chromium measured: `display: block` too).
            if (used_box_style.outer != .none and layout.inputs.env.nodeTagEql(node, "br"))
                used_box_style = .{ .outer = .{ .@"inline" = .@"inline" }, .position = .static };
            // A fieldset's rendered legend is blockified, its computed `display` kept
            // (HTML §15.3.12).
            if (legend_parent) |f| if (used_box_style.outer == .@"inline" and
                fieldset.isRenderedLegend(layout.inputs.env, f, node, used_box_style, computed_box_style.float))
            {
                used_box_style = fieldset.blockified(used_box_style);
            };
            return .{ node, used_box_style };
        },
    }
}

fn dispatch(
    box_gen: *BoxGen,
    comptime is_root: IsRoot,
    current_mode: switch (is_root) {
        .root => void,
        .not_root => Mode,
    },
    node: NodeId,
    box_style: BoxTree.BoxStyle,
) !void {
    switch (box_style.outer) {
        .none => {
            // No box, but the element still has computed values
            // (CSS-CASCADE-4§4.4 — computation does not depend on box
            // generation): commit them so `BoxTree.computed_styles` covers it.
            // Its descendants are not visited — but for a column group's columns:
            // a column element of a table gives its widths to the table's columns
            // (`table.recordColumn`, CSS Tables 3 §3.9.2).
            const layout = box_gen.getLayout();
            const column = table.columnOf(box_gen, node);
            layout.computer.stageCosmeticValues(.box_gen);
            layout.computer.commitNode(.box_gen);
            if (column) |c| try table.recordColumn(box_gen, node, c);
            layout.advanceNode();
        },
        .block => try box_gen.dispatchBlockElement(is_root, current_mode, node, box_style),
        .@"inline" => try box_gen.dispatchInlineElement(is_root, current_mode, node, box_style),
        .absolute => {
            // An absolutely positioned box (CSS 2.1 §9.6) is generated like
            // a block in flow, out of flow for its parent; its size and
            // position are finished by `positioned.run` once every
            // containing block is laid out.
            const block_box_style: BoxTree.BoxStyle = .{
                .outer = .{ .block = box_style.outer.absolute },
                .position = box_style.position,
            };
            try box_gen.dispatchBlockElement(is_root, current_mode, node, block_box_style);
        },
    }
}

fn dispatchBlockElement(
    box_gen: *BoxGen,
    comptime is_root: IsRoot,
    current_mode: switch (is_root) {
        .root => void,
        .not_root => Mode,
    },
    node: NodeId,
    box_style: BoxTree.BoxStyle,
) !void {

    // Regular block element handling
    // Get inner box style based on outer type
    const inner_box_style = switch (box_style.outer) {
        .block => |b| b,
        .absolute => |b| b,
        else => unreachable, // dispatchBlockElement should only be called with block or absolute
    };
    switch (is_root) {
        .root => try initial.blockElement(box_gen, node, inner_box_style, box_style.position),
        .not_root => sw: switch (current_mode) {
            // The inline arm comes back here with its parent's mode (`continue :sw`).
            .flow => {
                // CSS 2.1 §10.3.7: the static position is that of the box the element
                // would have with `position: static` — an inline-level one when its
                // display before blockification was (§9.7): it starts the inline
                // formatting context there, as an inline would, and is its marker
                // (`text-align` places it; Chromium measured). Not in a flex or grid
                // container: Flexbox §4.1 / Grid §9 give its static position.
                if ((box_style.position == .absolute or box_style.position == .fixed) and originallyInlineLevel(box_gen) and !parentIsItemContainer(box_gen)) {
                    try beginInlineMode(box_gen, .not_root, flow.beforeInlineMode());
                    try @"inline".reopenSplitInlines(box_gen);
                    return @"inline".outOfFlowElement(box_gen, node, inner_box_style, box_style.position);
                }
                // An unchanged element takes over its previous boxes.
                if (try reuse.tryReuse(box_gen, node, box_style)) return;
                // Table boxes by computed `display` (CSS 2.1 §17.2), not by
                // tag name — also when the element ends an inline run.
                if (try table.dispatch(box_gen, node, box_style)) return;
                try flow.blockElement(box_gen, node, inner_box_style, box_style.position);
            },
            .@"inline" => {
                const in_item_container = if (box_gen.stacks.block_info.top) |parent_info|
                    parent_info.is_flex_container or parent_info.is_grid_container
                else
                    false;
                // Out of flow: the line goes on (CSS 2.1 §9.6). Not a child of a flex
                // or grid container (outside the inline boxes of the anonymous item it
                // would join): it is no item and in no anonymous item (Flexbox 1 §4,
                // Grid 2 §6.1); it ends the anonymous item and takes the static
                // position of the container's sole item (Flexbox §4.1), in flow mode.
                if (box_style.position == .absolute or box_style.position == .fixed) {
                    if (!in_item_container or box_gen.inline_context.ifc.top.?.depth > 1) {
                        return @"inline".outOfFlowElement(box_gen, node, inner_box_style, box_style.position);
                    }
                }
                // A float: the line goes on too (CSS 2.1 §9.5.1). Not a table: it
                // is generated by the table's own path, as block-in-inline. Not a
                // child of a flex or grid container: `float` does not apply to an
                // item (Flexbox 1 §3, Grid 2 §6.1), it ends the anonymous item.
                const computer = &box_gen.getLayout().computer;
                const is_table = if (computer.getComputedValue(.box_gen, .box_style)) |v| v.display == .table else false;
                if (computer.getSpecifiedValue(.box_gen, .box_style).float != .none and !is_table and !in_item_container) {
                    return @"inline".floatElement(box_gen, node, inner_box_style, box_style.position);
                }
                const result = try @"inline".blockElement(box_gen);
                box_gen.afterInlineMode(result);
                const parent_mode = box_gen.stacks.mode.top orelse {
                    return dispatchBlockElement(box_gen, .root, {}, node, box_style);
                };
                continue :sw parent_mode;
            },
        },
    }
}

/// The current element's display before blockification is inline-level.
fn originallyInlineLevel(box_gen: *BoxGen) bool {
    const specified = box_gen.getLayout().computer.getSpecifiedValue(.box_gen, .box_style);
    return switch (specified.display) {
        .@"inline", .inline_block, .inline_flex, .inline_grid, .inline_table => true,
        else => false,
    };
}

/// The block the current element is generated in is a flex or grid container.
fn parentIsItemContainer(box_gen: *BoxGen) bool {
    const parent_info = box_gen.stacks.block_info.top orelse return false;
    return parent_info.is_flex_container or parent_info.is_grid_container;
}

fn dispatchInlineElement(
    box_gen: *BoxGen,
    comptime is_root: IsRoot,
    current_mode: switch (is_root) {
        .root => void,
        .not_root => Mode,
    },
    node: NodeId,
    box_style: BoxTree.BoxStyle,
) !void {
    // Regular inline element handling
    switch (is_root) {
        .root => {
            const size_mode = initial.beforeInlineMode();
            try beginInlineMode(box_gen, .root, size_mode);
        },
        .not_root => blk: {
            const size_mode: SizeMode = switch (current_mode) {
                .flow => flow.beforeInlineMode(),
                .@"inline" => break :blk,
            };
            try beginInlineMode(box_gen, .not_root, size_mode);
            // The inline boxes a block split go on in this IFC (CSS 2.1
            // §9.2.1.1).
            try @"inline".reopenSplitInlines(box_gen);
        },
    }
    return @"inline".inlineElement(box_gen, node, box_style.outer.@"inline", box_style.position);
}

fn dispatchNullNode(
    box_gen: *BoxGen,
    comptime is_root: IsRoot,
    current_mode: switch (is_root) {
        .root => void,
        .not_root => Mode,
    },
) !void {
    switch (is_root) {
        .root => initial.nullNode(box_gen),
        .not_root => switch (current_mode) {
            // The end of a split inline box's element (CSS 2.1 §9.2.1.1)
            // closes its last fragment in an IFC after the block, not the
            // block.
            .flow => {
                if (@"inline".splitInlineEnds(box_gen)) {
                    try beginInlineMode(box_gen, .not_root, flow.beforeInlineMode());
                    try @"inline".reopenSplitInlines(box_gen);
                    const result = (try @"inline".nullNode(box_gen)) orelse return;
                    afterInlineMode(box_gen, result);
                    return;
                }
                flow.nullNode(box_gen) orelse return;
                afterFlowMode(box_gen);
            },
            .@"inline" => {
                const result = (try @"inline".nullNode(box_gen)) orelse return;
                afterInlineMode(box_gen, result);
            },
        },
    }
}

pub fn beginFlowMode(box_gen: *BoxGen, comptime is_root: IsRoot) !void {
    switch (is_root) {
        .root => box_gen.stacks.mode.top = .flow,
        .not_root => try box_gen.stacks.mode.push(box_gen.getLayout().allocator, .flow),
    }
    try flow.beginMode(box_gen);
}

fn afterFlowMode(box_gen: *BoxGen) void {
    assert(box_gen.stacks.mode.pop() == .flow);
    const parent_mode = box_gen.stacks.mode.top orelse {
        return initial.afterFlowMode(box_gen);
    };
    switch (parent_mode) {
        .flow => flow.afterFlowMode(),
        .@"inline" => @"inline".afterFlowMode(box_gen),
    }
}

fn beginInlineMode(box_gen: *BoxGen, comptime is_root: IsRoot, size_mode: SizeMode) !void {
    switch (is_root) {
        .root => box_gen.stacks.mode.top = .@"inline",
        .not_root => try box_gen.stacks.mode.push(box_gen.getLayout().allocator, .@"inline"),
    }
    try @"inline".beginMode(box_gen, size_mode, box_gen.containingBlockSize());
}

fn afterInlineMode(box_gen: *BoxGen, _: @"inline".Result) void {
    assert(box_gen.stacks.mode.pop() == .@"inline");
    const parent_mode = box_gen.stacks.mode.top orelse {
        return initial.afterInlineMode();
    };
    switch (parent_mode) {
        .flow => flow.afterInlineMode(),
        .@"inline" => @"inline".afterInlineMode(),
    }
}

pub const SizeMode = enum { normal, stf };

pub fn currentSubtree(box_gen: *BoxGen) Subtree.Id {
    return box_gen.stacks.subtree.top.?.id;
}

pub fn pushInitialSubtree(box_gen: *BoxGen) !void {
    const layout = box_gen.getLayout();
    const subtree = try layout.box_tree.newSubtree();
    // An incremental layout's root subtree takes the storage the tree
    // before the previous one used (it is about as large).
    if (layout.incremental) |inc| {
        subtree.blocks = inc.previous.spare_blocks;
        inc.previous.spare_blocks = .{};
        // The first incremental layout after a full one has no spare
        // storage: size it once rather than growing it block by block.
        if (inc.previous.subtrees.items.len > 0) {
            try subtree.blocks.ensureTotalCapacity(layout.box_tree.ptr.allocator, inc.previous.subtrees.items[0].blocks.len);
        }
    }
    box_gen.stacks.subtree.top = .{ .id = subtree.id, .depth = 0 };
}

pub fn pushSubtree(box_gen: *BoxGen) !Subtree.Id {
    const layout = box_gen.getLayout();
    const subtree = try layout.box_tree.newSubtree();
    try box_gen.stacks.subtree.push(layout.allocator, .{ .id = subtree.id, .depth = 0 });
    return subtree.id;
}

pub fn popSubtree(box_gen: *BoxGen) void {
    const item = box_gen.stacks.subtree.pop();
    assert(item.depth == 0);
    const layout = box_gen.getLayout();
    const subtree = layout.box_tree.ptr.getSubtree(item.id).view();
    subtree.items(.offset)[0] = .zero;
}

pub const ContainingBlockSize = struct {
    width: math.Unit,
    height: ?math.Unit,
};

pub fn containingBlockSize(box_gen: *BoxGen) ContainingBlockSize {
    return box_gen.stacks.containing_block_size.top.?;
}

/// The containing block of an absolutely positioned (or fixed) box being
/// generated (CSS 2.1 §10.1): the padding box of the nearest positioned
/// ancestor, else (and for `fixed`) the viewport. Its height is null while
/// the ancestor's height is auto (it is known only after its layout; see
/// `positioned.run`).
pub fn absoluteContainingBlockSize(box_gen: *BoxGen, position: BoxTree.BoxStyle.Position) ContainingBlockSize {
    const viewport = box_gen.getLayout().containingViewport().size;
    const icb: ContainingBlockSize = .{ .width = viewport.w, .height = viewport.h };
    if (position == .fixed) return icb;
    const stack = &box_gen.stacks.block_info;
    var i: usize = stack.rest.items.len + 1;
    while (i > 0) {
        i -|= 1;
        const info: *const BlockInfo = if (i == stack.rest.items.len) &(stack.top orelse return icb) else &stack.rest.items[i];
        if (info.position == .static) continue;
        const sizes = info.sizes;
        const width = sizes.get(.inline_size) orelse return box_gen.containingBlockSize();
        return .{
            .width = width +| sizes.padding_inline_start +| sizes.padding_inline_end -| sizes.scrollbar_gutters[0] -| sizes.scrollbar_gutters[1],
            .height = if (sizes.get(.block_size)) |h| h +| sizes.padding_block_start +| sizes.padding_block_end else null,
        };
    }
    return icb;
}

const Block = struct {
    index: Subtree.Size,
    skip: Subtree.Size,
};

pub const BlockInfo = struct {
    sizes: BlockUsedSizes,
    node: NodeId,
    out_of_flow: bool,
    position: BoxTree.BoxStyle.Position = .static,
    /// The block's part in a table (CSS 2.1 §17.2), set by `table.zig`.
    /// Rows and row groups are positioned by the table when it closes.
    table_role: table.Role = .none,
    /// This block's computed text-align: the legacy -webkit-* values align
    /// block-level children (`flow.alignToParentTextAlign`).
    text_align: zss.values.types.TextAlign = .start,
    /// Its `direction` (CSS Writing Modes 4 §2.1): its in-flow children's containing
    /// block's, for CSS 2.1 §10.3.3 (`IntrinsicFlags.cb_rtl`).
    direction: zss.values.types.InlineDirection = .ltr,
    is_flex_container: bool = false,
    /// An inline-level flex or grid container with an auto width: the
    /// available inline size it was generated against. popFlowBlock gives
    /// it its shrink-to-fit width (CSS 2.1 §10.3.9) before running the
    /// flex or grid algorithm.
    fit_content_available: ?math.Unit = null,
    /// An inline-block of automatic width: the width available to it (CSS 2.1
    /// §10.3.9), its limits not applied. Its children are generated as any block's,
    /// at the available width (`inline.afterFlowMode` then pops it `.stf`).
    stf_available: ?math.Unit = null,
    /// An inline-level box (an inline-block, an inline flex or grid container):
    /// its inline margins are never the over-constrained ones of CSS 2.1 §10.3.3.
    inline_level: bool = false,
    /// A flex container's style (CSS Flexbox 1 §5, §8).
    flex: FlexContainerInfo = .{},
    /// Grid layout container (display: grid)
    is_grid_container: bool = false,
    /// A grid container's style (CSS Grid 2 §7).
    grid: GridContainerInfo = .{},
    /// This block's placement as a grid item (§8.3).
    grid_placement: GridItemPlacement = .{},
    /// CSS float property for this block
    float_side: zss.values.types.Float = .none,
    /// A float met in inline content (`inline.floatElement`): its flow mode's
    /// end leaves it to the inline mode to pop (`inline.afterFlowMode`).
    inline_float: bool = false,
    /// CSS clear property for this block
    clear_side: zss.values.types.Clear = .none,
    /// Block establishes a new BFC (table cell, float, overflow!=visible).
    /// Prevents parent-child margin escape through this block.
    is_bfc: bool = false,
    /// Vertical alignment for table cell content (CSS vertical-align on td/th)
    /// flex-grow factor for this block (used when parent is a flex container)
    flex_grow: f32 = 0.0,
    /// flex-shrink factor for this block (used when parent is a flex container)
    flex_shrink: f32 = 1.0,
    /// align-self override for this item (default .auto = defer to container's
    /// align-items). See BoxTree.Subtree.Block.align_self for full semantics.
    align_self: zss.values.types.AlignSelf = .auto,
    justify_self: zss.values.types.AlignSelf = .auto,
    /// An in-flow block-level child was generated in this block: an IFC that
    /// starts after it holds no first formatted line (CSS Text 3 §8.1).
    has_flow_child: bool = false,
    /// A float was generated in this BFC root's formatting context:
    /// `bfc.zig` lays the context out when the root is finished.
    bfc_has_floats: bool = false,
    /// A fieldset (HTML §15.3.12, `fieldset.zig`): whether its rendered legend was
    /// generated yet.
    fieldset: fieldset.State = .no,
    /// A multicol container's used columns (CSS Multi-column 1 §3.4, `multicol.zig`).
    multicol: ?multicol.Columns = null,

};

fn newBlock(box_gen: *BoxGen) !BlockRef {
    const layout = box_gen.getLayout();
    const subtree = layout.box_tree.ptr.getSubtree(box_gen.stacks.subtree.top.?.id);
    const index = try layout.box_tree.appendBlockBox(subtree);
    return .{ .subtree = subtree.id, .index = index };
}

fn pushBlock(box_gen: *BoxGen) !BlockRef {
    const ref = try box_gen.newBlock();
    try box_gen.stacks.block.push(box_gen.getLayout().allocator, .{
        .index = ref.index,
        .skip = 1,
    });
    box_gen.stacks.subtree.top.?.depth += 1;
    return ref;
}

fn popBlock(box_gen: *BoxGen) Block {
    const block = box_gen.stacks.block.pop();
    box_gen.stacks.subtree.top.?.depth -= 1;
    box_gen.addSkip(block.skip);
    return block;
}

pub fn addSkip(box_gen: *BoxGen, skip: Subtree.Size) void {
    if (box_gen.stacks.subtree.top.?.depth > 0) {
        box_gen.stacks.block.top.?.skip += skip;
    }
}

pub fn pushInitialContainingBlock(box_gen: *BoxGen, size: math.Size) !BlockRef {
    const ref = try box_gen.newBlock();
    box_gen.stacks.block.top = .{
        .index = ref.index,
        .skip = 1,
    };
    assert(box_gen.stacks.subtree.top.?.depth == 0);
    box_gen.stacks.subtree.top.?.depth += 1;

    box_gen.stacks.block_info.top = .{
        .sizes = BlockUsedSizes.icb(size),
        .node = undefined,
        .out_of_flow = false,
    };
    box_gen.stacks.containing_block_size.top = .{
        .width = size.w,
        .height = size.h,
    };

    return ref;
}

/// The initial containing block's size once the root element's style is known
/// (the viewport's scrollbar gutters, `Layout.viewport_gutter`).
pub fn narrowInitialContainingBlock(box_gen: *BoxGen, size: math.Size) void {
    box_gen.stacks.block_info.top.?.sizes = BlockUsedSizes.icb(size);
    box_gen.stacks.containing_block_size.top = .{ .width = size.w, .height = size.h };
}

pub fn popInitialContainingBlock(box_gen: *BoxGen) void {
    const block = box_gen.stacks.block.pop();
    box_gen.stacks.subtree.top.?.depth -= 1;
    assert(box_gen.stacks.subtree.top.?.depth == 0);
    const block_info = box_gen.stacks.block_info.pop();
    _ = box_gen.stacks.containing_block_size.pop();

    const box_tree = box_gen.getLayout().box_tree;
    const subtree = box_tree.ptr.getSubtree(box_gen.stacks.subtree.top.?.id).view();
    const index = block.index;
    // CSS 2.1 Section 8.3.1: The margins of the root element's box do not collapse.
    // Treat the ICB as having a non-zero edge to prevent margin escape through it.
    const parent_edge: @TypeOf(block_info.sizes.border_block_start) = 1;
    _ = flow.offsetChildBlocks(subtree, index, block.skip, block_info.sizes.get(.inline_size).?, parent_edge, box_tree.ptr);
    const width = block_info.sizes.get(.inline_size).?;
    const height = block_info.sizes.get(.block_size).?;
    subtree.items(.skip)[index] = block.skip;
    subtree.items(.type)[index] = .block;
    subtree.items(.node)[index] = null;
    subtree.items(.box_offsets)[index] = .{
        // After the viewport's inline-start scrollbar gutter (`both-edges`).
        .border_pos = .{ .x = box_gen.getLayout().viewport_gutter[0], .y = 0 },
        .content_pos = .{ .x = 0, .y = 0 },
        .content_size = .{ .w = width, .h = height },
        .border_size = .{ .w = width, .h = height },
    };
    subtree.items(.borders)[index] = .{};
    subtree.items(.margins)[index] = .{};
    subtree.items(.insets)[index] = .{ .x = 0, .y = 0 };
    subtree.items(.out_of_flow)[index] = false;
    subtree.items(.float_side)[index] = .none;
    subtree.items(.clear_side)[index] = .none;
    subtree.items(.visibility)[index] = .visible;
    subtree.items(.flex_grow)[index] = 0.0;
    subtree.items(.flex_shrink)[index] = 1.0;
    subtree.items(.align_self)[index] = .auto;
    subtree.items(.border_colors)[index] = .{};
    subtree.items(.border_radii)[index] = .{};
    subtree.items(.background)[index] = .{};
    subtree.items(.overflow)[index] = .{};
    subtree.items(.opacity)[index] = 1.0;
    subtree.items(.creates_absolute_cb)[index] = false;
    subtree.items(.fixed_position)[index] = false;
}

pub fn pushFlowBlock(
    box_gen: *BoxGen,
    box_style: BoxTree.BoxStyle,
    sizes: BlockUsedSizes,
    available_width: union(SizeMode) {
        normal,
        stf: math.Unit,
    },
    node: NodeId,
) !BlockRef {
    const ref = try box_gen.pushBlock();

    const layout = box_gen.getLayout();
    try box_gen.stacks.block_info.push(layout.allocator, .{
        .sizes = sizes,
        .node = node,
        .out_of_flow = box_style.position == .absolute or box_style.position == .fixed,
        .position = box_style.position,
    });
    try box_gen.stacks.containing_block_size.push(layout.allocator, .{
        .width = switch (available_width) {
            .normal => sizes.get(.inline_size).?,
            .stf => |aw| aw,
        },
        .height = sizes.get(.block_size),
    });

    return ref;
}

/// A float was just finished: mark the root of the formatting context it
/// is in (the nearest ancestor that is a BFC root, CSS 2.1 §9.4.1), which
/// lays the context out with `bfc.zig` when it is finished.
fn markFloat(box_gen: *BoxGen) void {
    const stack = &box_gen.stacks.block_info;
    if (stack.top == null) return;
    var i: usize = stack.rest.items.len + 1;
    while (i > 0) {
        i -|= 1;
        const info: *BlockInfo = if (i == stack.rest.items.len) &stack.top.? else &stack.rest.items[i];
        const parent: ?*const BlockInfo = if (i == 0) null else &stack.rest.items[i - 1];
        const is_root = info.is_bfc or info.out_of_flow or info.float_side != .none or
            info.is_flex_container or info.is_grid_container or info.table_role != .none or
            // i == 1: the root element (i == 0 is the initial containing block).
            i <= 1 or (if (parent) |p| p.is_flex_container or p.is_grid_container else true);
        if (is_root) {
            info.bfc_has_floats = true;
            return;
        }
    }
}

/// Pop the current float block from the stack, set its box tree data,
/// and register it in the parent's float_ctx. Called from flow.popBlock
/// for bfc_depth == 0 leaf blocks that would normally skip popFlowBlock.
/// The parent's popFlowBlock will later finalizeFloatRectangles + resplit.
pub fn registerFloatLeaf(box_gen: *BoxGen) void {
    const block_info_top = box_gen.stacks.block_info.top;
    if (block_info_top == null) return;
    if (block_info_top.?.float_side == .none or block_info_top.?.inline_float) return;

    const block = box_gen.popBlock();
    var block_info = box_gen.stacks.block_info.pop();
    _ = box_gen.stacks.containing_block_size.pop();

    // Set box tree data for the float so finalizeFloatRectangles
    // (called in the parent's popFlowBlock) can read dimensions.
    {
        const layout = box_gen.getLayout();
        const subtree = layout.box_tree.ptr.getSubtree(box_gen.currentSubtree()).view();
        const width = block_info.sizes.get(.inline_size) orelse return;
        const height = block_info.sizes.get(.block_size) orelse return;
        const inner_block: BoxTree.BoxStyle.InnerBlock = .flow;
        setDataBlock(subtree, block.index, block_info.sizes, block.skip, width, height, block_info.node, true, inner_block);
        subtree.items(.float_side)[block.index] = block_info.float_side;
        subtree.items(.clear_side)[block.index] = block_info.clear_side;
        subtree.items(.visibility)[block.index] = .visible;
        subtree.items(.is_bfc)[block.index] = true; // floats are BFC roots
        const cb = box_gen.stacks.containing_block_size.top orelse ContainingBlockSize{ .width = 0, .height = null };
        writeBlockCosmetic(layout, subtree, block.index, block_info.node, cb.width, cb.height, block_info.position) catch {};
    }

    box_gen.markFloat();
}

/// CSS 2.1 §10.3.9 shrink-to-fit inline size of an inline-level container
/// generated with an auto width: min(max(min-content, available),
/// max-content), clamped by min/max-width.
fn fitContentWidth(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, skip: Subtree.Size, sizes: *BlockUsedSizes, available: math.Unit) void {
    // (The box's flags reach the subtree when it is finished: inline-size
    // containment is read from `sizes`.)
    const content: intrinsic.Sizes = if (sizes.intrinsic.contain != .normal) intrinsic.containedSizes(layout, subtree, subtree_id, index, index + skip, sizes.intrinsic) else intrinsic.contentBoxSizesOfHeight(layout, subtree, subtree_id, index, skip, sizes.get(.block_size));
    // CSS Sizing 3 §3.2: `min-content` / `max-content` take that size; `auto` and
    // `fit-content` are the shrink-to-fit width. (`setValue` clamps: the limits
    // that are keywords come with `sizing.settleInline`.)
    sizes.setValue(.inline_size, switch (sizes.intrinsic.width) {
        .min_content => content.min,
        .max_content => content.max,
        else => @min(@max(content.min, available), content.max),
    });
}

pub fn popFlowBlock(
    box_gen: *BoxGen,
    auto_width: union(SizeMode) {
        normal,
        stf: math.Unit,
    },
) void {
    const layout = box_gen.getLayout();
    const block = box_gen.popBlock();
    var block_info = box_gen.stacks.block_info.pop();
    _ = box_gen.stacks.containing_block_size.pop();
    if (box_gen.stacks.block_info.top) |*parent| {
        if (!block_info.out_of_flow and block_info.float_side == .none and !block_info.inline_level and !block_info.inline_float)
            parent.has_flow_child = true;
    }
    // The specified block margins, before child margins are folded into them.
    const specified_margin_top = block_info.sizes.margin_block_start;
    const specified_margin_bottom = block_info.sizes.margin_block_end;
    // The root element establishes the initial formatting context.
    // (Below it on the stack is only the initial containing block.)
    if (box_gen.stacks.block_info.rest.items.len == 0 and !block_info.out_of_flow) block_info.is_bfc = true;
    // Flex and grid items establish formatting contexts (CSS Flexbox §3,
    // Grid §3).
    if (box_gen.stacks.block_info.top) |parent_info| {
        if (parent_info.is_flex_container or parent_info.is_grid_container) block_info.is_bfc = true;
    }

    // A grid item's placement (CSS Grid 2 §8.3). An anonymous item (a text run) has
    // none, and an out-of-flow child is no grid item (§9).
    if (box_gen.stacks.block_info.top) |*parent_info| {
        if (parent_info.is_grid_container and !block_info.out_of_flow) {
            const key: GridContainerKey = .{ .subtree_id = box_gen.currentSubtree(), .block_idx = block.index };
            if (block_info.grid_placement.isAuto()) {
                _ = box_gen.grid_items.remove(key);
            } else {
                box_gen.grid_items.put(layout.allocator, key, block_info.grid_placement) catch {};
            }
        }
    }

    const subtree = layout.box_tree.ptr.getSubtree(box_gen.currentSubtree()).view();
    // A fieldset's block-start border, when its box is generated with the legend's space.
    var fieldset_border_top: ?math.Unit = null;
    const auto_height = if (block_info.is_flex_container) blk: {
        const key = FlexContainerKey{
            .subtree_id = box_gen.currentSubtree(),
            .block_idx = block.index,
        };
        box_gen.flex_containers.put(box_gen.getLayout().allocator, key, block_info.flex) catch {};
        if (block_info.fit_content_available) |available| fitContentWidth(layout, subtree, box_gen.currentSubtree(), block.index, block.skip, &block_info.sizes, available);
        const container_width = block_info.sizes.get(.inline_size).?;
        const container_height = block_info.sizes.get(.block_size);
        const height = flex.layoutFlex(layout, subtree, box_gen.currentSubtree(), block.index, block.skip, container_width, container_height, block_info.sizes.min_block_size, block_info.sizes.max_block_size, &block_info.flex);
        break :blk height;
    } else if (block_info.is_grid_container) blk: {
        const container_height = block_info.sizes.get(.block_size);
        // The container's style is kept past box generation: a relayout of the
        // container at another width (an outer grid or flex item, a shrink-to-fit
        // box) runs the grid layout again.
        const key = GridContainerKey{
            .subtree_id = box_gen.currentSubtree(),
            .block_idx = block.index,
        };
        box_gen.grid_containers.put(layout.allocator, key, block_info.grid) catch break :blk 0;
        // The grid reads the container's node (its used tracks are recorded by
        // node) and min / max sizes (auto-repeat counts, the rows of an `auto`
        // height that they limit) before the block is finished.
        subtree.items(.node)[block.index] = block_info.node;
        subtree.items(.min_inline_size)[block.index] = block_info.sizes.min_inline_size;
        subtree.items(.max_inline_size)[block.index] = block_info.sizes.max_inline_size;
        subtree.items(.min_block_size)[block.index] = block_info.sizes.min_block_size;
        subtree.items(.max_block_size)[block.index] = block_info.sizes.max_block_size;
        if (block_info.fit_content_available) |available| fitContentWidth(layout, subtree, box_gen.currentSubtree(), block.index, block.skip, &block_info.sizes, available);
        const grid_width = block_info.sizes.get(.inline_size).?;
        // `fitContentWidth` may have run grid layouts that moved the map.
        const info = box_gen.grid_containers.getPtr(key).?;
        break :blk grid.layoutGrid(layout, subtree, box_gen.currentSubtree(), block.index, block.skip, grid_width, container_height, info);
    } else if (block_info.table_role == .table)
        // CSS 2.1 §17.5 / CSS Tables 3: columns, the table's used width,
        // cell relayout, rows and positions. Sets the used inline size.
        table.layoutTable(box_gen, subtree, box_gen.currentSubtree(), block.index, &block_info.sizes, block_info.inline_level)
    else if (block_info.table_role == .row or block_info.table_role == .row_group)
        // Sized and positioned by the table's layout when the table closes.
        0
    else blk: {
        const container_width = switch (auto_width) {
            .normal => block_info.sizes.get(.inline_size).?,
            .stf => |aw| aw,
        };
        // A fieldset's content starts below its rendered legend (HTML §15.3.12): the
        // block-start space is its border while the box is generated (`fieldset.finish`
        // gives the border back), a specified block size loses the legend's spill.
        if (block_info.fieldset == .has_legend) {
            const space = fieldset.blockStartSpace(subtree, block.index, block.skip, block_info.sizes.border_block_start);
            const spill = space -| block_info.sizes.border_block_start;
            fieldset_border_top = block_info.sizes.border_block_start;
            block_info.sizes.border_block_start = space;
            if (spill > 0) {
                block_info.sizes.min_block_size = @max(0, block_info.sizes.min_block_size -| spill);
                if (block_info.sizes.max_block_size != std.math.maxInt(math.Unit)) block_info.sizes.max_block_size = @max(0, block_info.sizes.max_block_size -| spill);
                if (block_info.sizes.get(.block_size)) |h| block_info.sizes.setValue(.block_size, @max(0, h -| spill));
            }
        }
        var parent_edge = block_info.sizes.border_block_start +| block_info.sizes.padding_block_start;
        // BFC roots (absolutely positioned boxes among them) prevent
        // parent-child margin collapsing (CSS 2.1 §8.3.1, §9.4.1).
        const bfc_root = block_info.is_bfc or block_info.out_of_flow;
        if (bfc_root and parent_edge == 0) parent_edge = 1;
        var result = flow.offsetChildBlocks(subtree, block.index, block.skip, container_width, parent_edge, layout.box_tree.ptr);
        // A multicol container: the strip just laid out, cut into columns (CSS
        // Multi-column 1, `multicol.zig`). (Its floats stay in the strip.)
        if (block_info.multicol) |cols| {
            const strip_end = if (block_info.bfc_has_floats) parts: {
                const parts = bfc.layoutBfcParts(layout, subtree, box_gen.currentSubtree(), block.index, block.skip, cols.width);
                break :parts @max(parts.content, parts.floats);
            } else result.auto_height;
            break :blk multicol.layOut(layout, subtree, block.index, block.skip, cols, strip_end, block_info.sizes.get(.block_size), block_info.sizes.max_block_size);
        }
        // A formatting context with floats is laid out top-down instead.
        if (block_info.bfc_has_floats) {
            const parts = bfc.layoutBfcParts(layout, subtree, box_gen.currentSubtree(), block.index, block.skip, container_width);
            const height = @max(parts.content, parts.floats);
            // A line-clamp container (CSS Overflow 4 §5.1.1): its lines are placed beside
            // the floats; its height ends at the clamp point, or the floats' bottom.
            if (block_info.sizes.intrinsic.line_clamp != 0) if (line_clamp.clamp(layout, subtree, block.index, .{ .skip = block.skip, .content_w = container_width, .edge = parent_edge }, block_info.sizes.intrinsic.line_clamp, false)) |h| break :blk @max(h, parts.floats);
            break :blk @max(height, markers.place(layout, subtree, block.index, block.skip, block_info.sizes.border_inline_start +| block_info.sizes.padding_inline_start, itemBorderWidth(block_info.sizes), null));
        }
        // A line-clamp container: its content ends at the clamp point (CSS Overflow 4 §5.1.1).
        if (block_info.sizes.intrinsic.line_clamp != 0) if (line_clamp.clamp(layout, subtree, block.index, .{ .skip = block.skip, .content_w = container_width, .edge = parent_edge }, block_info.sizes.intrinsic.line_clamp, true)) |h| break :blk h;
        // An outside list marker (CSS Lists 3 §3.5): placed against the first line.
        const marker_floor = markers.place(layout, subtree, block.index, block.skip, block_info.sizes.border_inline_start +| block_info.sizes.padding_inline_start, itemBorderWidth(block_info.sizes), &result);
        // Parent-child margin collapsing: adjust parent's margin to absorb
        // the first child's escaped margin (CSS 2.1 Section 8.3.1).
        if (!bfc_root) block_info.sizes.margin_block_start = result.escaped_top.with(block_info.sizes.margin_block_start).sum();
        // The last child's bottom margin collapses with this block's.
        const end_edges = block_info.sizes.border_block_end +| block_info.sizes.padding_block_end;
        if (marker_floor == 0 and flow.collapsesBottomMargin(bfc_root, block_info.sizes.get(.block_size) == null, end_edges, result, block_info.sizes.min_block_size, block_info.sizes.max_block_size)) {
            block_info.sizes.margin_block_end = result.trailing.with(block_info.sizes.margin_block_end).sum();
            break :blk result.content_end;
        }
        break :blk @max(flow.autoHeight(bfc_root, block_info.sizes.get(.block_size) == null, end_edges, result), marker_floor);
    };
    const width = switch (auto_width) {
        .normal => block_info.sizes.get(.inline_size).?,
        .stf => |aw| blk: {
            // CSS 2.1 §10.3.9, the shrink-to-fit width: min(max(preferred minimum
            // width, available width), preferred width) — from the content's
            // intrinsic sizes, as a float's and an absolutely positioned box's
            // are; `aw` is the width its content was generated at. `min-content` /
            // `max-content` take that size (CSS Sizing 3 §3.2).
            const available = block_info.stf_available orelse break :blk flow.solveUsedWidth(aw, block_info.sizes.min_inline_size, block_info.sizes.max_inline_size);
            const content: intrinsic.Sizes = if (block_info.sizes.intrinsic.contain != .normal) intrinsic.containedSizes(layout, subtree, box_gen.currentSubtree(), block.index, block.index + block.skip, block_info.sizes.intrinsic) else intrinsic.contentBoxSizesOfHeight(layout, subtree, box_gen.currentSubtree(), block.index, block.skip, block_info.sizes.get(.block_size));
            const fit = switch (block_info.sizes.intrinsic.width) {
                .min_content => content.min,
                .max_content => content.max,
                else => @min(@max(content.min, available), content.max),
            };
            break :blk flow.solveUsedWidth(fit, block_info.sizes.min_inline_size, block_info.sizes.max_inline_size);
        },
    };
    // CSS Sizing 3 §3.2: on the block axis a content keyword of `min-height` /
    // `max-height` is the content's height.
    // (A replaced element has no content: `replaced.applyNaturalSize` gave it them.)
    const natural_height = if (block_info.sizes.intrinsic.list_box_rows != 0)
        flow.listBoxHeight(subtree, block.index, block.skip, block_info.sizes.intrinsic)
    else
        form_controls.lineIfEmpty(layout, block_info.node, auto_height);
    const block_keywords = (block_info.sizes.intrinsic.min_height_keyword.intrinsic() or block_info.sizes.intrinsic.max_height_keyword.intrinsic()) and
        layout.inputs.env.getNodeProperty(.replaced, block_info.node) != .object;
    if (block_keywords) {
        if (block_info.sizes.intrinsic.min_height_keyword.intrinsic()) block_info.sizes.min_block_size = natural_height;
        if (block_info.sizes.intrinsic.max_height_keyword.intrinsic()) block_info.sizes.max_block_size = natural_height;
        if (block_info.sizes.get(.block_size)) |specified_height| block_info.sizes.setValue(.block_size, specified_height);
    }
    const height = flow.solveUsedHeight(block_info.sizes, width, natural_height);
    const inner_block: BoxTree.BoxStyle.InnerBlock =
        if (block_info.is_flex_container) .flex else if (block_info.is_grid_container) .grid else .flow;
    setDataBlock(subtree, block.index, block_info.sizes, block.skip, width, height, block_info.node, block_info.out_of_flow, inner_block);
    if (fieldset_border_top) |top| fieldset.finish(subtree, block.index, block.skip, top);
    // CSS Box Alignment 3 §5.1.1: the contents as a unit in the content box.
    if (inner_block == .flow) flow.setContentExtent(subtree, block.index, natural_height);
    subtree.items(.block_margins)[block.index] = .{ specified_margin_top, specified_margin_bottom };
    subtree.items(.bfc_floats)[block.index] = block_info.bfc_has_floats;
    subtree.items(.float_side)[block.index] = block_info.float_side;
    subtree.items(.clear_side)[block.index] = block_info.clear_side;
    subtree.items(.visibility)[block.index] = .visible;
    // Mirror the BFC flag onto the subtree so layout-time consumers
    // (e.g. flow.resplitWalk) can scope outer-float exclusion correctly.
    // Flex/grid items are also BFCs per CSS Flexbox §3 and Grid §3.
    const parent_was_flex_or_grid = if (box_gen.stacks.block_info.top) |parent_info|
        (parent_info.is_flex_container or parent_info.is_grid_container)
    else
        false;
    subtree.items(.is_bfc)[block.index] = block_info.is_bfc or parent_was_flex_or_grid;
    subtree.items(.flex_grow)[block.index] = block_info.flex_grow;
    subtree.items(.flex_shrink)[block.index] = block_info.flex_shrink;
    subtree.items(.align_self)[block.index] = block_info.align_self;
    subtree.items(.intrinsic)[block.index].justify_self = block_info.justify_self;

    // A shrink-to-fit inline-block's content was laid out against the
    // available width, before its own width was known (CSS 2.1 §10.3.9):
    // lay it out again in its content box, so block children fill it
    // (§10.3.3) and lines align in it (§16.2), as a float's is (bfc.zig).
    switch (auto_width) {
        .normal => {},
        .stf => relayoutAtUsedWidth(layout, subtree, box_gen.currentSubtree(), block.index, width, block_info.sizes, block_info.node),
    }
    const cb = box_gen.stacks.containing_block_size.top orelse ContainingBlockSize{ .width = 0, .height = null };
    // CSS Sizing 3 §3.2: the box was generated with the width `auto` gives it and
    // limits that limit nothing; its content is there now, and the keywords of
    // its inline-axis sizing properties become lengths. A block-level box of a
    // block formatting context is sized as CSS 2.1 §10.3.3 has it; any other box
    // gets its width here and its place from its formatting context, which sizes
    // it again if the space it has there is another (`sizing.zig`). A table and
    // its parts are sized by the table's layout.
    if (block_info.sizes.intrinsic.hasInlineKeyword() and block_info.table_role == .none) {
        // (A fieldset's rendered legend is placed in the inline direction as a block is,
        // HTML §15.3.12.)
        const atomic = block_info.inline_level or (block_info.out_of_flow and !block_info.sizes.intrinsic.legend) or block_info.float_side != .none or parent_was_flex_or_grid or
            switch (auto_width) {
                .normal => false,
                .stf => true,
            };
        sizing.settleInline(layout, subtree, box_gen.currentSubtree(), block.index, cb.width, if (atomic) .atomic else .block);
    }
    writeBlockCosmetic(layout, subtree, block.index, block_info.node, cb.width, cb.height, block_info.position) catch {};
    if (block_info.table_role == .table) table.afterTableCosmetic(box_gen, subtree, box_gen.currentSubtree(), block.index);

    if (block_info.float_side != .none) box_gen.markFloat();
}

/// Lay out the content of shrink-to-fit block `index` again in its content
/// box of width `width`, then give an `auto` height its used value from the
/// new content height (the one-line minimum of a form control, min/max-height:
/// CSS 2.1 §10.7) as the first pass did.
fn relayoutAtUsedWidth(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, width: math.Unit, sizes: BlockUsedSizes, node: NodeId) void {
    relayout.relayoutContent(layout, subtree, subtree_id, index, width);
    if (sizes.get(.block_size) != null or !sizes.intrinsic.ratio.none()) return;
    const content_h = subtree.items(.box_offsets)[index].content_size.h;
    const natural = if (sizes.intrinsic.list_box_rows != 0) flow.listBoxHeight(subtree, index, subtree.items(.skip)[index], sizes.intrinsic) else form_controls.lineIfEmpty(layout, node, content_h);
    relayout.setContentHeight(subtree, index, flow.solveUsedHeight(sizes, width, natural));
}

pub fn addSubtreeProxy(box_gen: *BoxGen, id: Subtree.Id) !void {
    box_gen.addSkip(1);

    const box_tree = box_gen.getLayout().box_tree;
    const ref = try box_gen.newBlock();
    const parent_subtree = box_tree.ptr.getSubtree(box_gen.stacks.subtree.top.?.id);
    const child_subtree = box_tree.ptr.getSubtree(id);
    setDataSubtreeProxy(parent_subtree.view(), ref.index, child_subtree);
    child_subtree.parent = ref;
}

pub fn pushIfc(box_gen: *BoxGen) !*Ifc {
    const box_tree = box_gen.getLayout().box_tree;
    const container = try box_gen.pushBlock();
    const ifc = try box_tree.newIfc(container);
    return ifc;
}

pub fn popIfc(box_gen: *BoxGen, ifc: Ifc.Id, containing_block_width: math.Unit, height: math.Unit) void {
    const block = box_gen.popBlock();

    const box_tree = box_gen.getLayout().box_tree;
    const subtree = box_tree.ptr.getSubtree(box_gen.stacks.subtree.top.?.id).view();
    setDataIfcContainer(subtree, ifc, block.index, block.skip, containing_block_width, height);
}


pub const BlockComputedSizes = struct {
    content_width: ComputedValues(.content_width),
    horizontal_edges: ComputedValues(.horizontal_edges),
    content_height: ComputedValues(.content_height),
    vertical_edges: ComputedValues(.vertical_edges),
    insets: ComputedValues(.insets),

    const ComputedValues = zss.values.groups.Tag.ComputedValues;
};

/// Fields ending with `_untagged` each have an associated flag.
/// If the flag is `.auto`, then the field will have a value of `0`.
// TODO: The field names of this struct are misleading.
//       zss currently does not support logical properties.
pub const BlockUsedSizes = struct {
    border_inline_start: math.Unit,
    border_inline_end: math.Unit,
    padding_inline_start: math.Unit,
    padding_inline_end: math.Unit,
    margin_inline_start_untagged: math.Unit,
    margin_inline_end_untagged: math.Unit,
    inline_size_untagged: math.Unit,
    min_inline_size: math.Unit,
    max_inline_size: math.Unit,

    border_block_start: math.Unit,
    border_block_end: math.Unit,
    padding_block_start: math.Unit,
    padding_block_end: math.Unit,
    margin_block_start: math.Unit,
    margin_block_end: math.Unit,
    block_size_untagged: math.Unit,
    min_block_size: math.Unit,
    max_block_size: math.Unit,

    inset_inline_start_untagged: math.Unit,
    inset_inline_end_untagged: math.Unit,
    inset_block_start_untagged: math.Unit,
    inset_block_end_untagged: math.Unit,

    flags: Flags,

    /// True when the cascaded `inline-size` (width) was `auto` BEFORE
    /// `adjustWidthAndMargins` filled it in with the containing-block's
    /// width. Used by `popFlowBlock` to distinguish auto-width floats
    /// (which register their IFC line-exclusion rectangle at the
    /// shrink-to-fit width) from explicitly-sized floats (which keep their
    /// author-specified width). After `adjustWidthAndMargins`, `flags
    /// .inline_size` is `.value` for both auto AND explicit.
    was_auto_inline_size: bool = false,
    /// The scrollbar gutters (CSS Overflow 3 §5.2) in `padding_inline_start` and
    /// `padding_inline_end` (`flow.addScrollbarGutters`): not part of the box's
    /// scrollport, nor of the containing block it is for absolutely positioned boxes.
    scrollbar_gutters: [2]math.Unit = .{ 0, 0 },
    /// Specified width / inline margin kinds, copied to the box for
    /// intrinsic contributions. Set by every size solver.
    intrinsic: BoxTree.Subtree.IntrinsicFlags = .{},
    percent_width: BoxTree.Subtree.PercentWidth = .{ .percentage = .{ .number = 0 } },
    specified_margins: [2]math.Unit = .{ 0, 0 },
    /// `box-sizing: border-box`: the sizes as border-box sizes, before they were made
    /// content sizes (floored at 0 there, which loses a size smaller than the box's own
    /// padding and border). A table in the collapsing model, whose border is then not
    /// its own (CSS 2.1 §17.6.2), takes its content sizes from these.
    border_box_sizes: BorderBoxSizes = .{},

    pub const BorderBoxSizes = struct {
        inline_size: ?math.Unit = null,
        min_inline_size: math.Unit = 0,
        max_inline_size: math.Unit = std.math.maxInt(math.Unit),
        block_size: ?math.Unit = null,
        min_block_size: math.Unit = 0,
        max_block_size: math.Unit = std.math.maxInt(math.Unit),
    };

    pub const Flags = packed struct {
        inline_size: IsAutoTag,
        margin_inline_start: IsAutoTag,
        margin_inline_end: IsAutoTag,
        block_size: IsAutoTag,
        inset_inline_start: IsAutoOrPercentageTag,
        inset_inline_end: IsAutoOrPercentageTag,
        inset_block_start: IsAutoOrPercentageTag,
        inset_block_end: IsAutoOrPercentageTag,

        const Field = std.meta.FieldEnum(Flags);
    };

    pub const IsAutoTag = enum(u1) { value, auto };
    pub const IsAuto = union(IsAutoTag) {
        value: math.Unit,
        auto,
    };

    pub const IsAutoOrPercentageTag = enum(u2) { value, auto, percentage };
    pub const IsAutoOrPercentage = union(IsAutoOrPercentageTag) {
        value: math.Unit,
        auto,
        percentage: zss.values.types.Percentage,
    };

    pub fn setValue(self: *BlockUsedSizes, comptime field: Flags.Field, value: math.Unit) void {
        @field(self.flags, @tagName(field)) = .value;
        const clamped_value = switch (field) {
            .inline_size => solve.clampSize(value, self.min_inline_size, self.max_inline_size),
            .margin_inline_start, .margin_inline_end => value,
            .block_size => solve.clampSize(value, self.min_block_size, self.max_block_size),
            .inset_inline_start, .inset_inline_end, .inset_block_start, .inset_block_end => value,
        };
        @field(self, @tagName(field) ++ "_untagged") = clamped_value;
    }

    pub fn setValueFlagOnly(self: *BlockUsedSizes, comptime field: Flags.Field) void {
        @field(self.flags, @tagName(field)) = .value;
    }

    pub fn setAuto(self: *BlockUsedSizes, comptime field: Flags.Field) void {
        @field(self.flags, @tagName(field)) = .auto;
        @field(self, @tagName(field) ++ "_untagged") = 0;
    }

    pub fn setPercentage(self: *BlockUsedSizes, comptime field: Flags.Field, value: zss.values.types.Percentage) void {
        @field(self.flags, @tagName(field)) = .percentage;
        @field(self, @tagName(field) ++ "_untagged") = @bitCast(value.number);
    }

    pub fn GetReturnType(comptime field: Flags.Field) type {
        return switch (@FieldType(Flags, @tagName(field))) {
            IsAutoTag => ?math.Unit,
            IsAutoOrPercentageTag => IsAutoOrPercentage,
            else => comptime unreachable,
        };
    }

    pub fn get(self: BlockUsedSizes, comptime field: Flags.Field) GetReturnType(field) {
        const flag = @field(self.flags, @tagName(field));
        const value = @field(self, @tagName(field) ++ "_untagged");
        return switch (@FieldType(Flags, @tagName(field))) {
            IsAutoTag => switch (flag) {
                .value => value,
                .auto => null,
            },
            IsAutoOrPercentageTag => switch (flag) {
                .value => .{ .value = value },
                .auto => .auto,
                .percentage => .{ .percentage = .{ .number = @bitCast(value) } },
            },
            else => comptime unreachable,
        };
    }

    pub fn isAuto(self: BlockUsedSizes, comptime field: Flags.Field) bool {
        return @field(self.flags, @tagName(field)) == .auto;
    }

    fn icb(size: math.Size) BlockUsedSizes {
        return .{
            .border_inline_start = 0,
            .border_inline_end = 0,
            .padding_inline_start = 0,
            .padding_inline_end = 0,
            .margin_inline_start_untagged = 0,
            .margin_inline_end_untagged = 0,
            .inline_size_untagged = size.w,
            .min_inline_size = size.w,
            .max_inline_size = size.w,

            .border_block_start = 0,
            .border_block_end = 0,
            .padding_block_start = 0,
            .padding_block_end = 0,
            .margin_block_start = 0,
            .margin_block_end = 0,
            .block_size_untagged = size.h,
            .min_block_size = size.h,
            .max_block_size = size.h,

            .inset_inline_start_untagged = 0,
            .inset_inline_end_untagged = 0,
            .inset_block_start_untagged = 0,
            .inset_block_end_untagged = 0,

            .flags = .{
                .inline_size = .value,
                .margin_inline_start = .value,
                .margin_inline_end = .value,
                .block_size = .value,
                .inset_inline_start = .value,
                .inset_inline_end = .value,
                .inset_block_start = .value,
                .inset_block_end = .value,
            },
        };
    }
};

/// Writes all of a block's data to the BoxTree.
fn setDataBlock(
    subtree: Subtree.View,
    index: Subtree.Size,
    used: BlockUsedSizes,
    skip: Subtree.Size,
    width: math.Unit,
    height: math.Unit,
    node: NodeId,
    out_of_flow: bool,
    inner_block: BoxTree.BoxStyle.InnerBlock,
) void {
    subtree.items(.skip)[index] = skip;
    subtree.items(.type)[index] = .block;
    subtree.items(.node)[index] = node;
    // Initialize insets to zero; cosmetic layout pass will set actual values for positioned elements
    subtree.items(.insets)[index] = .{ .x = 0, .y = 0 };
    subtree.items(.out_of_flow)[index] = out_of_flow;
    subtree.items(.float_side)[index] = .none;
    subtree.items(.clear_side)[index] = .none;
    subtree.items(.visibility)[index] = .visible;
    subtree.items(.flex_grow)[index] = 0.0;
    subtree.items(.flex_shrink)[index] = 1.0;
    subtree.items(.align_self)[index] = .auto;
    subtree.items(.inner_block)[index] = inner_block;
    subtree.items(.intrinsic)[index] = used.intrinsic;
    subtree.items(.percent_width)[index] = used.percent_width;
    subtree.items(.specified_margins)[index] = used.specified_margins;
    subtree.items(.block_margins)[index] = .{ used.margin_block_start, used.margin_block_end };
    subtree.items(.min_block_size)[index] = used.min_block_size;
    subtree.items(.min_inline_size)[index] = used.min_inline_size;
    subtree.items(.max_inline_size)[index] = used.max_inline_size;
    subtree.items(.max_block_size)[index] = used.max_block_size;
    subtree.items(.bfc_floats)[index] = false;
    // Default to false; popFlowBlock and other layout entry points
    // overwrite this when the block actually establishes a BFC.
    subtree.items(.is_bfc)[index] = false;
    subtree.items(.border_colors)[index] = .{};
    subtree.items(.border_radii)[index] = .{};
    subtree.items(.background)[index] = .{};
    subtree.items(.overflow)[index] = .{};
    subtree.items(.opacity)[index] = 1.0;
    subtree.items(.creates_absolute_cb)[index] = false;
    subtree.items(.fixed_position)[index] = false;

    const box_offsets = &subtree.items(.box_offsets)[index];
    const borders = &subtree.items(.borders)[index];
    const margins = &subtree.items(.margins)[index];

    // Horizontal sizes
    box_offsets.border_pos.x = used.get(.margin_inline_start).?;
    box_offsets.content_pos.x = used.border_inline_start +| used.padding_inline_start;
    box_offsets.content_size.w = width;
    box_offsets.border_size.w = box_offsets.content_pos.x +| box_offsets.content_size.w +| used.padding_inline_end +| used.border_inline_end;

    borders.left = used.border_inline_start;
    borders.right = used.border_inline_end;

    margins.left = used.get(.margin_inline_start).?;
    margins.right = used.get(.margin_inline_end).?;

    // Vertical sizes
    box_offsets.border_pos.y = used.margin_block_start;
    box_offsets.content_pos.y = used.border_block_start +| used.padding_block_start;
    box_offsets.content_size.h = height;
    box_offsets.border_size.h = box_offsets.content_pos.y +| box_offsets.content_size.h +| used.padding_block_end +| used.border_block_end;

    borders.top = used.border_block_start;
    borders.bottom = used.border_block_end;

    margins.top = used.margin_block_start;
    margins.bottom = used.margin_block_end;
}

/// CSS Overflow 3 §3.1.4: is `node` the element whose `overflow` the viewport
/// takes — the root, or the body element (the first `body` child of an `html`
/// root) when the root's computed overflow is visible and no containment is
/// active on either (CSS Contain 2 §2, `propagatingBody`)?
pub fn propagatesOverflowToViewport(layout: *Layout, node: NodeId) bool {
    const env = layout.inputs.env;
    const parent = node.parent(env) orelse return true;
    if (parent.parent(env) != null) return false;
    const body = propagatingBody(layout, parent) orelse return false;
    if (body.value != node.value) return false;
    const root_bgc = layout.computer.box_gen_stage.nodes[@intCast(parent.value)];
    const root_bs = root_bgc.box_style orelse return true;
    const computed_root, _ = solve.boxStyle(root_bs, .root, false);
    return zss.values.types.OverflowAxes.of(computed_root).isVisible();
}

fn writeBlockCosmetic(
    layout: *Layout,
    subtree: Subtree.View,
    index: Subtree.Size,
    node: NodeId,
    containing_block_width: math.Unit,
    containing_block_height: ?math.Unit,
    position: BoxTree.BoxStyle.Position,
) !void {
    const bgc = layout.computer.box_gen_stage.nodes[@intCast(node.value)];

    const color_specified = bgc.color orelse return;
    _, const used_color = solve.colorProperty(color_specified);

    if (bgc.border_colors) |bc| {
        subtree.items(.border_colors)[index] = solve.borderColors(bc, used_color);
    }
    if (bgc.border_radii) |br| {
        subtree.items(.border_radii)[index] = solve.borderRadii(layout.inputs.env, br);
    }
    if (bgc.opacity) |op| {
        subtree.items(.opacity)[index] = solve.opacity(op);
    }

    subtree.items(.creates_absolute_cb)[index] = switch (position) {
        .static => false,
        .relative, .absolute, .fixed, .sticky => true,
    };
    subtree.items(.intrinsic)[index].sticky = position == .sticky;
    subtree.items(.fixed_position)[index] = position == .fixed;
    // CSS Transforms 1 §2: a transform establishes a containing block for all
    // descendants (abspos and fixed-position ones: `positioned.zig`, the host).
    subtree.items(.intrinsic)[index].transformed = if (bgc.transform) |t|
        zss.values.transform.transformed(t)
    else
        zss.values.transform.transformed(layout.computer.getSpecifiedValueForNode(.box_gen, .transform, node));
    // CSS Filter Effects 1 §5: a filter makes the containing block of absolutely
    // positioned and fixed descendants, unless on the root element.
    subtree.items(.intrinsic)[index].filtered = node.parent(layout.inputs.env) != null and
        layout.computer.getSpecifiedValueForNode(.box_gen, .filter, node).filter != .none;
    // CSS Will Change 1 §2: naming a property whose value would make the containing
    // block makes it (filter and backdrop-filter not on the root, as their values).
    const will_change = layout.computer.getSpecifiedValueForNode(.box_gen, .box_style, node).will_change.effects;
    subtree.items(.intrinsic)[index].will_change_cb = if (will_change.fixed_cb or (will_change.fixed_cb_not_root and node.parent(layout.inputs.env) != null))
        .all
    else if (will_change.absolute_cb) .absolute else .none;
    // CSS Overflow 3 §3.3: the root element's overflow is propagated to the
    // viewport, and when the root's is visible the body element's is
    // instead; the element it is propagated from has a used value of
    // visible (it is no scroll container and clips nothing — the viewport
    // does; the host reads the propagated value from the computed styles).
    subtree.items(.overflow)[index] = if (bgc.box_style) |bs| blk: {
        const computed_bs, _ = solve.boxStyle(bs, .not_root, false);
        break :blk if (propagatesOverflowToViewport(layout, node)) .{} else zss.values.types.OverflowAxes.of(computed_bs);
    } else .{};

    if (bgc.font) |font| {
        subtree.items(.visibility)[index] = font.visibility;
    }

    // Resolve insets for positioned elements.
    const basis: zss.values.types.FontBasis = if (bgc.font) |f| layout.computer.fontBasisOf(.box_gen, node, f) else .of(16, layout.computer.resolvedRootFontSizePx(.box_gen));
    const cb_size = math.Size{
        .w = containing_block_width,
        .h = containing_block_height orelse 0,
    };
    const used_insets = &subtree.items(.insets)[index];
    switch (position) {
        // Sticky offsets depend on the scroll positions: the host's (CSS
        // Position 3 §3.4).
        .static, .sticky => {},
        .relative => {
            const insets_spec = bgc.insets orelse return;
            solveInsetsRelative(layout.inputs.env, insets_spec, cb_size, basis, used_insets);
        },
        .absolute => {
            const insets_spec = bgc.insets orelse return;
            solveInsetsAbsolute(layout.inputs.env, insets_spec, cb_size, basis, used_insets);
        },
        .fixed => {
            const insets_spec = bgc.insets orelse return;
            const icb_size = layout.containingViewport().size;
            solveInsetsAbsolute(layout.inputs.env, insets_spec, icb_size, basis, used_insets);
        },
    }

    // Resolve backgrounds (needs box_offsets which are now set by setDataBlock).
    try writeBlockBackground(layout, subtree, index, node);
}

/// The background of the block of element `node` (CSS Backgrounds 3 §3), from the
/// values of the element `backgroundSource` names, resolved against this block's
/// boxes; none when it names none.
pub fn writeBlockBackground(layout: *Layout, subtree: Subtree.View, index: Subtree.Size, node: NodeId) !void {
    const background_ptr = &subtree.items(.background)[index];
    const source = backgroundSource(layout, node) orelse {
        background_ptr.* = .{};
        return;
    };
    const entry = layout.computer.box_gen_stage.nodes[@intCast(source.value)];
    const color = entry.color orelse return;
    const bg_color = entry.background_color orelse return;
    const bg_clip = entry.background_clip orelse return;
    const bg = entry.background orelse return;
    _, const used_color = solve.colorProperty(color);
    try resolveBlockBackgrounds(
        layout,
        &subtree.items(.box_offsets)[index],
        &subtree.items(.borders)[index],
        used_color,
        if (entry.font) |f| layout.computer.fontBasisOf(.box_gen, source, f) else .of(16.0, layout.computer.resolvedRootFontSizePx(.box_gen)),
        bg_color,
        bg_clip,
        bg,
        background_ptr,
    );
}

/// The element whose background values the block of element `node` takes (CSS
/// Backgrounds 3 §2.11.2): for the root element, the body element's when the root is
/// an `html` element whose `background-image` is `none` and `background-color`
/// transparent ("the used value of background on the root element is the computed
/// value of the body's"); for that body element, none ("its used value is as if
/// initial"); itself otherwise. CSS Contain 2 §2: when any containment is active on
/// the `html` or the body element, nothing is propagated from the body.
/// (The root's background is the canvas background: the host paints it over the
/// whole canvas, §2.11.1.)
pub fn backgroundSource(layout: *Layout, node: NodeId) ?NodeId {
    const env = layout.inputs.env;
    const parent = node.parent(env) orelse {
        const body = propagatingBody(layout, node) orelse return node;
        return if (transparentBackground(layout, node)) body else node;
    };
    if (parent.parent(env) != null) return node;
    const body = propagatingBody(layout, parent) orelse return node;
    if (body.value == node.value and body.group == node.group and transparentBackground(layout, parent)) return null;
    return node;
}

/// The body element whose background root element `root` may take (CSS Backgrounds 3
/// §2.11.2: the first `body` child of an `html` root), unless containment is active
/// on either (CSS Contain 2 §2).
pub fn propagatingBody(layout: *Layout, root: NodeId) ?NodeId {
    const env = layout.inputs.env;
    if (!env.nodeTagEql(root, "html")) return null;
    var child = root.firstChild(env);
    const body = while (child) |ch| : (child = ch.nextSibling(env)) {
        if (env.nodeTagEql(ch, "body")) break ch;
    } else return null;
    if (containmentActive(layout, root, .root) or containmentActive(layout, body, .not_root)) return null;
    return body;
}

/// Whether any containment is active on element `node` (CSS Contain 2 §2: `contain`,
/// or what `content-visibility` and `container-type` turn on).
fn containmentActive(layout: *Layout, node: NodeId, comptime place: enum { root, not_root }) bool {
    const entry = layout.computer.box_gen_stage.nodes[@intCast(node.value)];
    const specified = entry.box_style orelse return false;
    const computed, _ = solve.boxStyle(specified, switch (place) {
        .root => .root,
        .not_root => .not_root,
    }, false);
    const c = zss.values.types.Containment.of(computed.display, false, specified.contain, specified.container_type, specified.content_visibility);
    return c.size != .normal or c.layout or c.style or c.paint;
}

/// `background-image: none` on every layer and a transparent `background-color`.
fn transparentBackground(layout: *Layout, node: NodeId) bool {
    const entry = layout.computer.box_gen_stage.nodes[@intCast(node.value)];
    const bg = entry.background orelse return true;
    for (bg.image) |image| if (image != .none) return false;
    const bg_color = entry.background_color orelse return true;
    const color = entry.color orelse return true;
    _, const used_color = solve.colorProperty(color);
    return solve.color(bg_color.color, used_color).a == 0;
}

fn solveInsetsRelative(
    env: *const zss.Environment,
    specified: zss.values.groups.Tag.SpecifiedValues(.insets),
    containing_block_size: math.Size,
    basis: zss.values.types.FontBasis,
    used: *BoxTree.Insets,
) void {
    const left: ?math.Unit = switch (specified.left) {
        .px => |v| solve.length(.px, v),
        .percentage => |v| solve.percentage(v, containing_block_size.w),
        .calc => |v| solve.calc(env, basis.calc(v), containing_block_size.w).?,
        .auto => null,
        .em => |v| solve.length(.px, v * basis.font_size),
        .rem => |v| solve.length(.px, v * basis.root_font_size),
    };
    const right: ?math.Unit = switch (specified.right) {
        .px => |v| -solve.length(.px, v),
        .percentage => |v| -solve.percentage(v, containing_block_size.w),
        .calc => |v| -solve.calc(env, basis.calc(v), containing_block_size.w).?,
        .auto => null,
        .em => |v| -solve.length(.px, v * basis.font_size),
        .rem => |v| -solve.length(.px, v * basis.root_font_size),
    };
    const top: ?math.Unit = switch (specified.top) {
        .px => |v| solve.length(.px, v),
        .percentage => |v| solve.percentage(v, containing_block_size.h),
        .calc => |v| solve.calc(env, basis.calc(v), containing_block_size.h).?,
        .auto => null,
        .em => |v| solve.length(.px, v * basis.font_size),
        .rem => |v| solve.length(.px, v * basis.root_font_size),
    };
    const bottom: ?math.Unit = switch (specified.bottom) {
        .px => |v| -solve.length(.px, v),
        .percentage => |v| -solve.percentage(v, containing_block_size.h),
        .calc => |v| -solve.calc(env, basis.calc(v), containing_block_size.h).?,
        .auto => null,
        .em => |v| -solve.length(.px, v * basis.font_size),
        .rem => |v| -solve.length(.px, v * basis.root_font_size),
    };
    used.* = .{
        .x = left orelse right orelse 0,
        .y = top orelse bottom orelse 0,
    };
}

fn solveInsetsAbsolute(
    env: *const zss.Environment,
    specified: zss.values.groups.Tag.SpecifiedValues(.insets),
    containing_block_size: math.Size,
    basis: zss.values.types.FontBasis,
    used: *BoxTree.Insets,
) void {
    var left: math.Unit = 0;
    var top: math.Unit = 0;
    switch (specified.left) {
        .px => |v| left = solve.length(.px, v),
        .percentage => |v| left = solve.percentage(v, containing_block_size.w),
        .calc => |v| left = solve.calc(env, basis.calc(v), containing_block_size.w).?,
        .auto => {},
        .em => |v| left = solve.length(.px, v * basis.font_size),
        .rem => |v| left = solve.length(.px, v * basis.root_font_size),
    }
    switch (specified.top) {
        .px => |v| top = solve.length(.px, v),
        .percentage => |v| top = solve.percentage(v, containing_block_size.h),
        .calc => |v| top = solve.calc(env, basis.calc(v), containing_block_size.h).?,
        .auto => {},
        .em => |v| top = solve.length(.px, v * basis.font_size),
        .rem => |v| top = solve.length(.px, v * basis.root_font_size),
    }
    used.* = .{ .x = left, .y = top };
}

pub fn resolveBlockBackgrounds(
    layout: *Layout,
    box_offsets: *const BoxTree.BoxOffsets,
    borders: *const BoxTree.Borders,
    current_color: math.Color,
    basis: zss.values.types.FontBasis,
    bg_color_spec: zss.values.groups.Tag.SpecifiedValues(.background_color),
    bg_clip_spec: zss.values.groups.Tag.SpecifiedValues(.background_clip),
    bg_spec: zss.values.groups.Tag.SpecifiedValues(.background),
    background_ptr: *BoxTree.BlockBoxBackground,
) !void {
    background_ptr.color = solve.color(bg_color_spec.color, current_color);

    const images = bg_spec.image;
    const clips = bg_clip_spec.clip;
    background_ptr.color_clip = solve.backgroundClip(clips[(images.len - 1) % clips.len]);

    var num_images: usize = 0;
    for (images) |image| switch (image) {
        .none => {},
        .image, .url, .gradient => num_images += 1,
    };
    if (num_images == 0) {
        background_ptr.images = .invalid;
        return;
    }

    const handle, const buffer = try layout.box_tree.allocBackgroundImages(@intCast(num_images));
    var buffer_index: usize = 0;
    for (images, 0..) |image, img_idx| {
        if (image == .none) continue;
        defer buffer_index += 1;

        const image_handle: ?zss.Images.Handle = switch (image) {
            .image => |ih| ih,
            .url => |url| layout.inputs.env.imageForUrl(url) orelse {
                buffer[buffer_index] = .{};
                continue;
            },
            .gradient => null,
            .none => unreachable,
        };

        // A gradient has no natural dimensions (CSS Images 3 §3).
        const dimensions: ?zss.Images.Dimensions = if (image_handle) |ih| layout.inputs.images.dimensions(ih) else null;
        defer if (image == .gradient) {
            buffer[buffer_index].gradient = .{
                .def = image.gradient,
                .current_color = current_color,
                .font_size_px = basis.font_size,
                .root_font_size_px = basis.root_font_size,
            };
        };
        buffer[buffer_index] = solve.backgroundImage(
            image_handle,
            dimensions,
            .{
                .origin = bg_spec.origin[img_idx % bg_spec.origin.len],
                .position = bg_spec.position[img_idx % bg_spec.position.len],
                .size = bg_spec.size[img_idx % bg_spec.size.len],
                .repeat = bg_spec.repeat[img_idx % bg_spec.repeat.len],
                .attachment = bg_spec.attachment[img_idx % bg_spec.attachment.len],
                .clip = clips[img_idx % clips.len],
            },
            box_offsets,
            borders,
            layout.inputs.env,
            basis,
        );
    }
    background_ptr.images = handle;
}

fn setDataIfcContainer(
    subtree: Subtree.View,
    ifc: Ifc.Id,
    index: Subtree.Size,
    skip: Subtree.Size,
    width: math.Unit,
    height: math.Unit,
) void {
    subtree.items(.skip)[index] = skip;
    subtree.items(.type)[index] = .{ .ifc_container = ifc };
    subtree.items(.box_offsets)[index] = .{
        .border_pos = .{ .x = 0, .y = 0 },
        .border_size = .{ .w = width, .h = height },
        .content_pos = .{ .x = 0, .y = 0 },
        .content_size = .{ .w = width, .h = height },
    };
    subtree.items(.borders)[index] = .{};
    subtree.items(.margins)[index] = .{};
    subtree.items(.insets)[index] = .{ .x = 0, .y = 0 };
    subtree.items(.out_of_flow)[index] = false;
    subtree.items(.float_side)[index] = .none;
    subtree.items(.clear_side)[index] = .none;
    subtree.items(.visibility)[index] = .visible;
    subtree.items(.flex_grow)[index] = 0.0;
    subtree.items(.flex_shrink)[index] = 1.0;
    subtree.items(.align_self)[index] = .auto;
}

fn setDataSubtreeProxy(
    subtree: Subtree.View,
    index: Subtree.Size,
    proxied_subtree: *Subtree,
) void {
    const border_size = blk: {
        const view = proxied_subtree.view();
        var border_size = view.items(.box_offsets)[0].border_size;
        const margins = view.items(.margins)[0];
        border_size.w +|= margins.left +| margins.right;
        border_size.h +|= margins.top +| margins.bottom;
        break :blk border_size;
    };

    subtree.items(.skip)[index] = 1;
    subtree.items(.type)[index] = .{ .subtree_proxy = proxied_subtree.id };
    subtree.items(.box_offsets)[index] = .{
        .border_pos = .{ .x = 0, .y = 0 },
        .border_size = border_size,
        .content_pos = .{ .x = 0, .y = 0 },
        .content_size = border_size,
    };
    subtree.items(.borders)[index] = .{};
    subtree.items(.margins)[index] = .{};
    subtree.items(.insets)[index] = .{ .x = 0, .y = 0 };
    subtree.items(.out_of_flow)[index] = false;
    subtree.items(.float_side)[index] = .none;
    subtree.items(.clear_side)[index] = .none;
    subtree.items(.visibility)[index] = .visible;
    subtree.items(.flex_grow)[index] = 0.0;
    subtree.items(.flex_shrink)[index] = 1.0;
    subtree.items(.align_self)[index] = .auto;
}

/// A list item's border box width (`markers.place`).
fn itemBorderWidth(sizes: anytype) zss.math.Unit {
    return (sizes.get(.inline_size) orelse 0) +| sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end;
}
