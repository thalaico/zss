const zss = @import("../zss.zig");
const BoxTree = zss.BoxTree;
const NodeId = zss.Environment.NodeId;
const StyleComputer = zss.Layout.StyleComputer;

const BoxGen = zss.Layout.BoxGen;

const flow = @import("./flow.zig");
const solve = @import("./solve.zig");

pub fn beginMode(box_gen: *BoxGen) !void {
    const layout = box_gen.getLayout();
    try box_gen.pushInitialSubtree();
    const ref = try box_gen.pushInitialContainingBlock(layout.viewport);
    layout.box_tree.ptr.initial_containing_block = ref;
}

fn endMode(box_gen: *BoxGen) void {
    box_gen.popInitialContainingBlock();
    box_gen.popSubtree();
}

pub fn blockElement(box_gen: *BoxGen, node: NodeId, inner_block: BoxTree.BoxStyle.InnerBlock, position: BoxTree.BoxStyle.Position) !void {
    const layout = box_gen.getLayout();
    const box_style_specified = layout.computer.getSpecifiedValue(.box_gen, .box_style);
    // CSS Overflow 3 §5.2: the root element's `scrollbar-gutter` (and CSS Scrollbars 1
    // §3 its `scrollbar-width`) apply to the viewport, a scroll container in either
    // axis; not the body's. The initial containing block is the viewport without the
    // gutters (Chromium, measured: as with a classic scrollbar).
    {
        const g = zss.values.types.scrollbarGutters(.auto, box_style_specified.scrollbar_gutter, box_style_specified.scrollbar_width);
        layout.viewport_gutter = .{ solve.positiveLength(.px, g[0]), solve.positiveLength(.px, g[1]) };
        box_gen.narrowInitialContainingBlock(layout.containingViewport().size);
    }
    const cv = layout.containingViewport();
    const sizes = flow.solveAllSizes(&layout.computer, position, .{ .normal = cv.size.w }, cv.size.h, false);
    flow.commitZIndex(&layout.computer);
    layout.computer.commitNode(.box_gen);

    const font_specified = layout.computer.computedFont(.box_gen);
    layout.computer.setComputedValue(.box_gen, .font, font_specified);
    layout.computer.setComputedValue(.box_gen, .color, layout.computer.getSpecifiedValue(.box_gen, .color));
    layout.computer.setComputedValue(.box_gen, .border_colors, layout.computer.getSpecifiedValue(.box_gen, .border_colors));
    layout.computer.setComputedValue(.box_gen, .border_radii, layout.computer.computedBorderRadii(.box_gen));
    layout.computer.setComputedValue(.box_gen, .background_color, layout.computer.getSpecifiedValue(.box_gen, .background_color));
    layout.computer.setComputedValue(.box_gen, .background_clip, layout.computer.getSpecifiedValue(.box_gen, .background_clip));
    layout.computer.setComputedValue(.box_gen, .background, layout.computer.getSpecifiedValue(.box_gen, .background));
    layout.computer.setComputedValue(.box_gen, .opacity, layout.computer.getSpecifiedValue(.box_gen, .opacity));
    layout.computer.commitNode(.box_gen);

    switch (inner_block) {
        .flow, .flex, .grid => {
            const box_style = BoxTree.BoxStyle{ .outer = .{ .block = inner_block }, .position = position };
            const ref = try box_gen.pushFlowBlock(box_style, sizes, .normal, node);
            try layout.box_tree.setGeneratedBox(node, .{ .block_ref = ref });
            // The root element can be a flex or grid container as any other block.
            flow.setupContainer(box_gen, inner_block, box_style_specified);
            try layout.pushNode();
            return box_gen.beginFlowMode(.root);
        },
    }
}

pub fn nullNode(box_gen: *BoxGen) void {
    endMode(box_gen);
}

pub fn afterFlowMode(box_gen: *BoxGen) void {
    box_gen.popFlowBlock(.normal);
    box_gen.getLayout().popNode();
}

pub fn afterStfMode() noreturn {
    unreachable;
}

pub fn beforeInlineMode() BoxGen.SizeMode {
    return .normal;
}

pub fn afterInlineMode() void {}
