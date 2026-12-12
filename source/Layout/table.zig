//! Tables: CSS 2.1 §17 with the automatic table layout algorithm
//! (§17.5.2.2) and the column width distribution of CSS Tables 3 (§3.9-3.10,
//! the algorithm Chromium's AutoTableLayout implements).
//!
//! Table parts are identified by their computed `display` (§17.2), never by
//! tag name. Each part is generated as an ordinary flow block
//! (`flow.blockElement`: styles, pseudo-elements and stacking contexts as
//! for any block) and tagged with its `Role`; the table records its structure
//! while its descendants are generated. When the table element closes
//! (`layoutTable`, called from `BoxGen.popFlowBlock`):
//!
//! 1. rows are ordered (header groups, then body rows, then footer groups)
//!    and cells get grid slots, honouring colspan and rowspan;
//! 2. every cell's min-content and max-content border-box width is measured
//!    from its generated boxes (`intrinsic.zig`);
//! 3. column measures start from the column elements (`<col>`, `<colgroup>`:
//!    `Table.columns`), take in the single-column cells, then spanning cells
//!    in order of increasing span distribute their excess;
//! 4. the table's used width is its specified width (at least the minimum)
//!    or, for `width: auto`, the maximum width clamped to the available
//!    space (never below the minimum);
//! 5. that width is distributed to columns by interpolating between the
//!    min-content, min-percentage, min-specified and max-content guesses,
//!    and excess beyond the max-content guess goes to auto columns in
//!    proportion to their max-content widths;
//! 6. each cell is relaid out at its column width (`relayout.zig`), rows
//!    take the height of their tallest cell (§17.5.3), rowspans extend
//!    their last row, and rows, groups and cells are positioned with
//!    `border-spacing` (separated borders model, §17.6.1).
//!
//! The collapsing border model (§17.6.2) resolves every grid edge between
//! the cells' and the table's borders (§17.6.2.1: hidden wins, then the
//! wider border, then the style order double > solid > dashed > dotted >
//! ridge > outset > groove > inset, then cell over table); each cell's box
//! takes half of each resolved edge and the table's box the outer halves,
//! as Chromium lays them out. Row and row-group borders do not take part
//! yet.
//!
//! Anonymous table objects (§17.2.1) are made in the box tree's view before
//! box generation (`zss.table_fixup`): an anonymous table, row or cell is a
//! node like any other here.
//!
//! Not supported yet (documented, not approximated): row/row-group borders in the collapsing
//! model, painting collapsed borders other than solid, column and
//! column-group backgrounds and borders, `visibility: collapse` columns.
const std = @import("std");
const Allocator = std.mem.Allocator;

const zss = @import("../zss.zig");
const NodeId = zss.Environment.NodeId;
const Unit = zss.math.Unit;
const math = zss.math;
const types = zss.values.types;
const solve = @import("./solve.zig");
const Layout = zss.Layout;
const BoxTree = zss.BoxTree;
const BoxStyle = BoxTree.BoxStyle;
const Subtree = BoxTree.Subtree;
const BoxGen = Layout.BoxGen;
const BlockUsedSizes = BoxGen.BlockUsedSizes;

const flow = @import("./flow.zig");
const intrinsic = @import("./intrinsic.zig");
const relayout = @import("./relayout.zig");

/// A block's part in a table.
pub const Role = enum(u3) { none, table, row_group, row, cell, caption };

const GroupKind = enum(u2) { header, body, footer };

const Group = struct {
    /// The row-group block; null for the anonymous group of rows that are
    /// direct children of the table.
    block: ?Subtree.Size,
    kind: GroupKind,
    rows: std.ArrayListUnmanaged(u32) = .{},
    /// Specified `height` as a length (content-box), if any.
    height: ?Unit = null,
    /// Specified `height` as a percentage (the number, 10 for 10%), if any.
    percent: ?f32 = null,
};

const Row = struct {
    block: Subtree.Size,
    cells: std.ArrayListUnmanaged(u32) = .{},
    /// Specified `height` as a length (content-box), if any.
    height: ?Unit,
    /// Specified `height` as a percentage (the number), if any.
    percent: ?f32 = null,
};

const Cell = struct {
    block: Subtree.Size,
    node: NodeId,
    /// The cell's own border widths (left, right, top, bottom) before the
    /// collapsing model replaced them with half edges.
    own_borders: ?[4]Unit = null,
    /// The cell's own left + right padding, read from its box the first time the table
    /// is laid out (`restoreCellEdges`): a cell narrower than its padding and border
    /// keeps no trace of them in its box.
    padding_w: ?Unit = null,
    colspan: u32,
    /// 0 = to the end of the row group (HTML).
    rowspan: u32,
    vertical_align: zss.values.types.VerticalAlign,
    /// Specified `height` as a length (content-box), if any.
    height: ?Unit,
    /// Specified `height` as a percentage (the number), if any.
    percent: ?f32 = null,
    // Filled by layout:
    row: u32 = 0,
    col: u32 = 0,
    span_rows: u32 = 1,
};

const Caption = struct {
    block: Subtree.Size,
    /// `caption-side: bottom`: below the grid (CSS 2.1 §17.4.1).
    bottom: bool,
};

/// A column element as the column measures take it (CSS Tables 3 §3.9.2 "outer
/// min-content and outer max-content widths for colgroups"; Blink
/// `TableTypes::CreateColumn`): a `table-column` box, or a `table-column-group` box
/// without `table-column` children, standing for `span` columns.
pub const ColumnElement = struct {
    /// A fixed `width` (a length, or a math function without a percentage), border-box
    /// whatever `box-sizing` is: a column has no padding or border (Blink).
    width: ?Unit = null,
    /// A fixed `min-width`.
    min: ?Unit = null,
    /// A percentage `width` (0..1; a math function that is only a percentage too),
    /// at most a percentage `max-width`; 0 = none.
    percent: f32 = 0,
    /// The width of the column group it is in (its `width` raised to its `min-width`),
    /// for a column of no `width` of its own in auto layout.
    group_width: ?Unit = null,
    span: u32 = 1,

    /// The column's constraints before any cell (`CreateColumn`): its min-content
    /// width is its `min-width`, its max-content width its width.
    fn constraint(e: ColumnElement, fixed: bool) Column {
        var width = e.width orelse (if (fixed) null else e.group_width);
        if (e.min) |m| if (width) |w| {
            width = @max(w, m);
        };
        return .{
            .min = e.min orelse 0,
            .max = width orelse 0,
            .constrained = width != null,
            .percent = e.percent,
            .mergeable = !fixed and (width orelse 0) == 0 and e.percent == 0,
            .element = true,
        };
    }
};

const Column = struct {
    min: Unit = 0,
    max: Unit = 0,
    /// A cell in this column has a fixed `width`.
    constrained: bool = false,
    /// Largest percentage `width` of a cell in this column (0..1), 0 = none.
    percent: f32 = 0,
    /// Fixed mode: the border and padding of the cell that gave `percent`, when its
    /// `box-sizing` is `content-box` (added to the resolved percentage, as Blink).
    percent_edges: Unit = 0,
    width: Unit = 0,
    /// Auto layout: no width of its own, so a column element past the last cell that
    /// is dropped (Blink `is_mergeable`).
    mergeable: bool = true,
    /// It comes from a column element (`ColumnElement.constraint`).
    element: bool = false,

    /// Take in the cells of the column that span only it (Blink
    /// `TableTypes::Column::Encompass`): in fixed layout a constrained column keeps its
    /// width; else the min-content width grows to the cells', and so does the
    /// max-content width — by their min-content width alone in a constrained column
    /// whose cells are not.
    fn encompass(col: *Column, cells: Column, fixed: bool) void {
        if (col.constrained and fixed) return;
        col.mergeable = fixed and col.mergeable;
        col.min = @max(col.min, cells.min);
        col.max = if (col.constrained) @max(col.max, if (cells.constrained) cells.max else cells.min) else @max(col.max, cells.max);
        col.max = @max(col.min, col.max);
        if (cells.percent > col.percent) {
            col.percent = cells.percent;
            col.percent_edges = cells.percent_edges;
        }
        col.constrained = col.constrained or cells.constrained;
    }
};

/// A column element (`table-column`, or `table-column-group`) child of an open table,
/// its values read while it is the current node of box generation: what it adds to
/// `Table.columns`, if anything.
pub const PendingColumn = struct { table: *Table, group: bool, element: ColumnElement };

pub fn columnOf(box_gen: *BoxGen, node: NodeId) ?PendingColumn {
    const layout = box_gen.getLayout();
    const display = (layout.computer.getComputedValue(.box_gen, .box_style) orelse return null).display;
    if (display != .table_column and display != .table_column_group) return null;
    const info = box_gen.stacks.block_info.top orelse return null;
    if (info.table_role != .table) return null;
    if (box_gen.table_context.open.items.len == 0) return null;
    const t = box_gen.table_context.open.items[box_gen.table_context.open.items.len - 1];
    return .{ .table = t, .group = display == .table_column_group, .element = columnElement(layout, node) };
}

/// The current node's column values (Blink `InlineSizesFromStyle` with no border or
/// padding: only fixed lengths and percentages count, a math function with both a
/// length and a percentage is ignored, `max-width` caps only a percentage).
fn columnElement(layout: *Layout, node: NodeId) ColumnElement {
    const env = layout.inputs.env;
    const cw = layout.computer.getSpecifiedValue(.box_gen, .content_width);
    const basis = layout.computer.fontBasis(.box_gen);
    var e: ColumnElement = .{ .span = env.getNodeProperty(.colspan, node) };
    switch (cw.width.resolveEm(basis)) {
        .px => |v| e.width = solve.positiveLength(.px, v),
        .percentage => |pc| e.percent = @max(0, pc.fraction()),
        .calc => |c| if (!solve.calcHasPercentage(env, c)) {
            e.width = solve.positiveCalc(env, c, null);
        } else if (env.calc.linearOf(c.id) != null and env.calc.percentageOnly(c.id)) {
            e.percent = @max(0, (env.calc.evalCalc(c, 100) orelse 0) / 100);
        },
        else => {},
    }
    switch (cw.min_width.resolveEm(basis)) {
        .px => |v| e.min = solve.positiveLength(.px, v),
        .calc => |c| if (!solve.calcHasPercentage(env, c)) {
            e.min = solve.positiveCalc(env, c, null);
        },
        else => {},
    }
    if (e.percent > 0) switch (cw.max_width) {
        .percentage => |pc| e.percent = @min(e.percent, @max(0, pc.fraction())),
        else => {},
    };
    return e;
}

/// After the column element `pending` was committed: a column adds itself; a column
/// group adds its `table-column` children (each committed here: box generation does
/// not visit a box-less element's children), with its width as their default, or
/// itself for its `span` when it has none (HTML §4.9.3; Blink `VisitLayoutTableColumn`:
/// a group with children ignores its `span`).
pub fn recordColumn(box_gen: *BoxGen, node: NodeId, pending: PendingColumn) !void {
    const layout = box_gen.getLayout();
    const allocator = layout.allocator;
    const t = pending.table;
    if (!pending.group) return t.columns.append(allocator, pending.element);
    var group_width = pending.element.width;
    if (pending.element.min) |m| if (group_width) |w| {
        group_width = @max(w, m);
    };
    const env = layout.inputs.env;
    var has_children = false;
    var child = env.boxFirstChild(node);
    while (child) |c| : (child = env.boxNextSibling(c)) {
        if (env.getNodeProperty(.category, c) != .element) continue;
        try layout.computer.setCurrentNode(.box_gen, c);
        const specified = layout.computer.getSpecifiedValue(.box_gen, .box_style);
        const computed, _ = solve.boxStyle(specified, .not_root, false);
        layout.computer.setComputedValue(.box_gen, .box_style, layout.computer.withBoxStyleMetrics(.box_gen, c, computed));
        if (computed.display == .table_column) {
            var e = columnElement(layout, c);
            e.group_width = group_width;
            try t.columns.append(allocator, e);
            has_children = true;
        }
        layout.computer.stageCosmeticValues(.box_gen);
        layout.computer.commitNode(.box_gen);
    }
    if (!has_children) try t.columns.append(allocator, pending.element);
}

/// The column constraints from the column elements and the cells that span one column
/// (Blink `ComputeColumnElementConstraints`, `ApplyCellConstraintsToColumnConstraints`):
/// one column per column element span, then default columns up to `ncells` columns, or
/// the mergeable columns past them dropped; each of the first `ncells` takes in its
/// cells (`Column.encompass`). The result has at least `ncells` columns.
fn mergeColumns(allocator: Allocator, t: *const Table, cells: []const Column, has_cells: []const bool) ![]Column {
    const ncells = cells.len;
    var list: std.ArrayListUnmanaged(Column) = .{};
    errdefer list.deinit(allocator);
    for (t.columns.items) |e| {
        const c = e.constraint(t.fixed);
        try list.appendNTimes(allocator, c, @max(1, e.span));
    }
    if (list.items.len < ncells) {
        try list.appendNTimes(allocator, .{ .mergeable = !t.fixed }, ncells - list.items.len);
    } else {
        var n = list.items.len;
        while (n > ncells and list.items[n - 1].mergeable) n -= 1;
        list.shrinkRetainingCapacity(n);
    }
    for (list.items[0..ncells], cells, has_cells) |*col, cell, has| {
        if (!has) continue;
        if (col.element) col.encompass(cell, t.fixed) else col.* = cell;
    }
    return list.toOwnedSlice(allocator);
}

/// The recorded structure of one table, kept after layout so a relayout of
/// an enclosing box can rerun the table algorithm at a new width.
pub const Table = struct {
    block: Subtree.Size,
    subtree_id: Subtree.Id,
    spacing_h: Unit,
    spacing_v: Unit,
    groups: std.ArrayListUnmanaged(Group) = .{},
    rows: std.ArrayListUnmanaged(Row) = .{},
    cells: std.ArrayListUnmanaged(Cell) = .{},
    captions: std.ArrayListUnmanaged(Caption) = .{},
    /// The width of `width: auto`/fixed resolution: true when the table's
    /// specified width is not auto.
    specified_width: bool,
    node: NodeId,
    collapse: bool,
    /// Laid out in fixed mode (CSS Tables 3 §3.5.1: `table-layout: fixed` and a
    /// specified width other than `auto` / `max-content`).
    fixed: bool = false,
    /// The block size the table's grid is given (CSS Tables 3 §3.10.1: a specified
    /// `height`, or `min-height`, is a minimum for the grid; content-box), if any.
    block_size: ?Unit = null,
    /// Collapsing model: the table's own border widths (left, right, top,
    /// bottom) as specified, and the outer half edges its box takes.
    own_borders: [4]Unit = .{ 0, 0, 0, 0 },
    outer: [4]Unit = .{ 0, 0, 0, 0 },
    /// The column elements in document order (`recordColumn`).
    columns: std.ArrayListUnmanaged(ColumnElement) = .{},
    /// The table grid box's border + padding (left, right, top, bottom; the collapsed
    /// outer halves in that model): captions are outside them (CSS Tables 3 §2.1).
    edges: [4]Unit = .{ 0, 0, 0, 0 },
    /// The heights of the captions above and below the grid in the last layout.
    caption_extents: [2]Unit = .{ 0, 0 },
    outer_colors: [4]math.Color = .{ .transparent, .transparent, .transparent, .transparent },

    fn deinit(t: *Table, allocator: Allocator) void {
        for (t.groups.items) |*g| g.rows.deinit(allocator);
        for (t.rows.items) |*r| r.cells.deinit(allocator);
        t.groups.deinit(allocator);
        t.rows.deinit(allocator);
        t.cells.deinit(allocator);
        t.captions.deinit(allocator);
        t.columns.deinit(allocator);
    }
};

const TableKey = struct { subtree_id: Subtree.Id, block: Subtree.Size };

pub const Context = struct {
    /// Tables whose elements are open, innermost last.
    open: std.ArrayListUnmanaged(*Table) = .{},
    /// Laid-out tables, for relayout.
    finished: std.AutoHashMapUnmanaged(TableKey, *Table) = .{},

    pub fn init(_: Allocator) Context {
        return .{};
    }

    pub fn deinit(ctx: *Context, allocator: Allocator) void {
        for (ctx.open.items) |t| {
            t.deinit(allocator);
            allocator.destroy(t);
        }
        var it = ctx.finished.valueIterator();
        while (it.next()) |t| {
            t.*.deinit(allocator);
            allocator.destroy(t.*);
        }
        ctx.open.deinit(allocator);
        ctx.finished.deinit(allocator);
    }
};

/// Generate the box of a block-level element whose computed `display` is a
/// table display type, if its parent allows it. Returns false when the
/// element is not a table part here (the caller lays it out as a plain
/// block: a table part `zss.table_fixup` left misparented — in an inline box,
/// which would take an anonymous inline-table — or a blockified one).
pub fn dispatch(box_gen: *BoxGen, node: NodeId, box_style: BoxStyle) !bool {
    const layout = box_gen.getLayout();
    const box_style_values = layout.computer.getComputedValue(.box_gen, .box_style) orelse return false;
    const display = box_style_values.display;
    // HTML §15.5.3, §15.3.12: a button, a fieldset or its legend whose `display` is
    // a table type behaves as `flow-root`.
    if (zss.table_fixup.tableDisplayIgnored(layout.inputs.env, node)) return false;
    const parent_role: Role = if (box_gen.stacks.block_info.top) |info| info.table_role else .none;
    const open_table: ?*Table = if (box_gen.table_context.open.items.len > 0) box_gen.table_context.open.items[box_gen.table_context.open.items.len - 1] else null;

    const role: Role = switch (display) {
        .table => .table,
        .table_row_group, .table_header_group, .table_footer_group => if (parent_role == .table) .row_group else return false,
        .table_row => if (parent_role == .table or parent_role == .row_group) .row else return false,
        .table_cell => if (parent_role == .row) .cell else return false,
        .table_caption => if (parent_role == .table) .caption else return false,
        else => return false,
    };

    const allocator = layout.allocator;
    // Values that must be read while the element is the current node.
    const font = layout.computer.computedFont(.box_gen);
    const vertical_align = layout.computer.getSpecifiedValue(.box_gen, .box_style).vertical_align;
    const content_width = layout.computer.getSpecifiedValue(.box_gen, .content_width);

    try flow.blockElement(box_gen, node, .flow, box_style.position);
    const info = &box_gen.stacks.block_info.top.?;
    info.table_role = role;
    // Not done: the `<box-size>` keywords (CSS Sizing 3 §3.2) on a row group, a row
    // or a cell. Their sizes come from the table's layout, which reads lengths and
    // percentages: a keyword there is sized as `auto` (no minimum, no maximum).
    if (role != .table) {
        if (info.sizes.intrinsic.width.keyword() != .none) info.sizes.intrinsic.width = .auto;
        info.sizes.intrinsic.min_width_keyword = .none;
        info.sizes.intrinsic.max_width_keyword = .none;
    }
    const block_index = box_gen.stacks.block.top.?.index;
    // CSS Tables 3 §3.10.1: for a row's minimum height a percentage counts as 0px; it
    // is kept apart for the height distribution (`distributeBlockSize`). A math
    // function with a percentage is neither (as Blink: TODO(1105272) there).
    const height_percent: ?f32 = if (info.sizes.intrinsic.height_percentage) |pc| pc.number else null;
    const specified_height: ?Unit = if (height_percent != null or info.sizes.intrinsic.height_calc_percentage) null else info.sizes.get(.block_size);

    switch (role) {
        .table => try beginTable(box_gen, node, .{ .font = font, .content_width = content_width, .table_layout = box_style_values.table_layout }),
        .row_group => {
            const t = open_table.?;
            try t.groups.append(allocator, .{
                .block = block_index,
                .kind = switch (display) {
                    .table_header_group => .header,
                    .table_footer_group => .footer,
                    else => .body,
                },
                .height = specified_height,
                .percent = height_percent,
            });
        },
        .row => {
            const t = open_table.?;
            const group_index: u32 = blk: {
                if (parent_role == .row_group) break :blk @intCast(t.groups.items.len - 1);
                // Consecutive rows directly in the table share one anonymous
                // body group.
                if (t.groups.items.len > 0 and t.groups.items[t.groups.items.len - 1].block == null) {
                    break :blk @intCast(t.groups.items.len - 1);
                }
                try t.groups.append(allocator, .{ .block = null, .kind = .body });
                break :blk @intCast(t.groups.items.len - 1);
            };
            try t.rows.append(allocator, .{ .block = block_index, .height = specified_height, .percent = height_percent });
            try t.groups.items[group_index].rows.append(allocator, @intCast(t.rows.items.len - 1));
        },
        .cell => {
            // Cells establish a block formatting context (CSS 2.1 §17.4).
            info.is_bfc = true;
            const t = open_table.?;
            const env = layout.inputs.env;
            try t.cells.append(allocator, .{
                .block = block_index,
                .node = node,
                .colspan = env.getNodeProperty(.colspan, node),
                .rowspan = env.getNodeProperty(.rowspan, node),
                .vertical_align = vertical_align,
                .height = specified_height,
                .percent = height_percent,
            });
            try t.rows.items[t.rows.items.len - 1].cells.append(allocator, @intCast(t.cells.items.len - 1));
        },
        .caption => try open_table.?.captions.append(allocator, .{ .block = block_index, .bottom = font.caption_side == .bottom }),
        .none => unreachable,
    }
    return true;
}

/// What a table reads of its element's style, while the element is the current node
/// (`styleOf`).
pub const TableStyle = struct {
    font: zss.values.groups.Tag.ComputedValues(.font),
    content_width: zss.values.groups.Tag.SpecifiedValues(.content_width),
    table_layout: types.TableLayout,
};

/// The current element's `TableStyle`.
pub fn styleOf(layout: *Layout) TableStyle {
    return .{
        .font = layout.computer.computedFont(.box_gen),
        .content_width = layout.computer.getSpecifiedValue(.box_gen, .content_width),
        .table_layout = (layout.computer.getComputedValue(.box_gen, .box_style) orelse unreachable).table_layout,
    };
}

/// The block just pushed (`block_info.top`) for element `node` is a table, block-level
/// or inline-level (`inline.zig`, `display: inline-table`): it establishes a block
/// formatting context (CSS 2.1 §17.4), and records its structure while its
/// descendants are generated, for `layoutTable`.
pub fn beginTable(box_gen: *BoxGen, node: NodeId, style: TableStyle) !void {
    const layout = box_gen.getLayout();
    const info = &box_gen.stacks.block_info.top.?;
    info.table_role = .table;
    info.is_bfc = true;
    const font = style.font;
    const width = style.content_width.width;
    const t = try layout.allocator.create(Table);
    t.* = .{
        .block = box_gen.stacks.block.top.?.index,
        .subtree_id = box_gen.currentSubtree(),
        // §17.6.2: no spacing between cells in the collapsing model.
        .spacing_h = if (font.border_collapse == .collapse) 0 else font.border_spacing.units()[0],
        .spacing_v = if (font.border_collapse == .collapse) 0 else font.border_spacing.units()[1],
        // CSS Sizing 3 §3.2: a content keyword is no specified width — the
        // table's width comes from its columns (`keywordAvailable`).
        .specified_width = switch (width) {
            .auto, .min_content, .max_content, .fit_content => false,
            .px, .em, .rem, .percentage, .calc, .stretch => true,
        },
        .node = node,
        .collapse = font.border_collapse == .collapse,
        .fixed = style.table_layout == .fixed and switch (width) {
            .auto, .max_content => false,
            else => true,
        },
    };
    try box_gen.table_context.open.append(layout.allocator, t);
}

/// Lay out the table whose element is closing (block `table_index` of
/// `subtree`): sets `sizes`' used inline size (and auto margins) and returns
/// the table's content height.
pub fn layoutTable(box_gen: *BoxGen, subtree: Subtree.View, subtree_id: Subtree.Id, table_index: Subtree.Size, sizes: *BlockUsedSizes, inline_level: bool) Unit {
    const layout = box_gen.getLayout();
    const ctx = &box_gen.table_context;
    const t = ctx.open.pop().?;
    std.debug.assert(t.block == table_index);
    ctx.finished.put(layout.allocator, .{ .subtree_id = subtree_id, .block = table_index }, t) catch {};
    restoreCellEdges(subtree, t);

    // `sizes.inline_size` is the specified width, or for `auto` the width the
    // table would take as a plain block: the available space.
    var available = keywordAvailable(sizes.intrinsic.width, sizes.get(.inline_size).?);
    if (t.collapse) {
        // §17.6.2: the table's box takes the outer halves of the collapsed
        // edges as its border, and has no padding.
        t.own_borders = .{ sizes.border_inline_start, sizes.border_inline_end, sizes.border_block_start, sizes.border_block_end };
        prepareCollapsed(layout, subtree, t);
        const old_h = sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end;
        sizes.border_inline_start = t.outer[0];
        sizes.border_inline_end = t.outer[1];
        sizes.border_block_start = t.outer[2];
        sizes.border_block_end = t.outer[3];
        sizes.padding_inline_start = 0;
        sizes.padding_inline_end = 0;
        sizes.padding_block_start = 0;
        sizes.padding_block_end = 0;
        // The content sizes follow from the collapsed edges: for `auto` (and `stretch`,
        // `fit-content`), the space less them; for a border-box size (the UA's for
        // tables), the specified border-box size less them, which the box's own border
        // and padding were taken off before (measured: `width:300px; border:4px` over a
        // 6px cell border is 300px wide in Chromium, as content-box is 300px + the outer
        // halves; it was 297; `min-width:300px` likewise; `height:100px; border:4px`
        // over 2px cell borders is 100px high; it was 96).
        const outer_h = t.outer[0] +| t.outer[1];
        const outer_v = t.outer[2] +| t.outer[3];
        const none = std.math.maxInt(Unit);
        const bb = sizes.border_box_sizes;
        const border_box = sizes.intrinsic.border_box;
        if (border_box and t.specified_width and bb.inline_size != null)
            available = @max(0, bb.inline_size.? -| outer_h)
        else if (sizes.intrinsic.width != .min_content and (!t.specified_width or sizes.intrinsic.width == .stretch))
            available +|= old_h -| outer_h;
        if (border_box) {
            sizes.min_inline_size = @max(0, bb.min_inline_size -| outer_h);
            if (bb.max_inline_size != none) sizes.max_inline_size = @max(0, bb.max_inline_size -| outer_h);
            sizes.min_block_size = @max(0, bb.min_block_size -| outer_v);
            if (bb.max_block_size != none) sizes.max_block_size = @max(0, bb.max_block_size -| outer_v);
            if (sizes.get(.block_size) != null) if (bb.block_size) |h| sizes.setValue(.block_size, @max(0, h -| outer_v));
        }
    }
    t.block_size = blk: {
        const min = sizes.min_block_size;
        const max = @max(min, sizes.max_block_size);
        if (sizes.get(.block_size)) |h| break :blk std.math.clamp(h, min, max);
        break :blk if (min > 0) min else null;
    };
    t.edges = .{
        sizes.border_inline_start +| sizes.padding_inline_start, sizes.border_inline_end +| sizes.padding_inline_end,
        sizes.border_block_start +| sizes.padding_block_start,   sizes.border_block_end +| sizes.padding_block_end,
    };
    const result = layoutGrid(layout, subtree, t, available, sizes.min_inline_size);
    sizes.setValue(.inline_size, result.width);
    // The captions are outside the grid's border and padding, inside the table's box
    // (the wrapper's): they add to its vertical edges (`Block.caption_extents`).
    t.caption_extents = result.captions;
    sizes.padding_block_start +|= result.captions[0];
    sizes.padding_block_end +|= result.captions[1];
    // The table's box is its grid (at least its height) and its captions, never
    // less (§3.10.1: the height is a minimum; `max-height` does not cut the grid).
    // (Not `setValue`: that clamps to `max-height`, which capped the distribution.)
    sizes.setValueFlagOnly(.block_size);
    sizes.block_size_untagged = result.height;

    // An inline-level table's margins are as specified (`auto` is 0: §10.3.9); a flex
    // or grid item's are its container's to resolve (Flexbox 1 §8.1, Grid 2 §11.3).
    if (inline_level) return result.height;
    if (box_gen.stacks.block_info.top) |parent| if (parent.is_flex_container or parent.is_grid_container) return result.height;
    // CSS 2.1 §10.3.3 for the table's used width: auto margins share the
    // remaining space (block-level tables center with `margin: auto`).
    const cb_width: Unit = if (box_gen.stacks.containing_block_size.top) |cb| cb.width else result.width;
    const edges = sizes.border_inline_start +| sizes.border_inline_end +| sizes.padding_inline_start +| sizes.padding_inline_end;
    const remaining = cb_width -| result.width -| edges;
    const flags = sizes.intrinsic;
    if (flags.margin_start_auto and flags.margin_end_auto) {
        const start = @max(0, @divFloor(remaining, 2));
        sizes.setValue(.margin_inline_start, start);
        sizes.setValue(.margin_inline_end, remaining -| start);
    } else if (flags.margin_start_auto) {
        sizes.setValue(.margin_inline_start, remaining -| sizes.margin_inline_end_untagged);
    } else if (flags.margin_end_auto) {
        sizes.setValue(.margin_inline_end, remaining -| sizes.margin_inline_start_untagged);
    } else if (box_gen.stacks.block_info.top) |parent| {
        // A table is a non-auto-width box for legacy alignment.
        const saved_width_kind = sizes.intrinsic.width;
        sizes.intrinsic.width = .fixed;
        // Over-constrained: the margin at the containing block's end is solved (the
        // left one in `rtl`, `solve.inlineMargins`).
        const m = solve.inlineMargins(remaining, false, false, sizes.specified_margins[0], sizes.specified_margins[1], flags.cb_rtl);
        sizes.setValue(.margin_inline_start, m[0]);
        sizes.setValue(.margin_inline_end, m[1]);
        flow.alignToParentTextAlign(sizes, cb_width, parent.text_align);
        sizes.intrinsic.width = saved_width_kind;
    }
    return result.height;
}

/// The space the columns of a table of `auto` width are sized in (CSS 2.1
/// §17.5.2): what its containing block offers — or, for `width: min-content` /
/// `max-content` (CSS Sizing 3 §3.2, §5.1), a zero-sized or an infinitely-sized
/// containing block.
fn keywordAvailable(width: BoxTree.Subtree.IntrinsicFlags.Width, available: Unit) Unit {
    return switch (width) {
        .min_content => 0,
        .max_content => std.math.maxInt(Unit),
        else => available,
    };
}

/// Rerun the table algorithm for a table block being relaid out with a
/// content box `content_w` wide. Returns the new content height, or null if
/// `index` is not a laid-out table.
pub fn relayoutTable(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size, content_w: Unit) ?Unit {
    const t = layout.box_gen.table_context.finished.get(.{ .subtree_id = subtree_id, .block = index }) orelse return null;
    restoreCellEdges(subtree, t);
    if (t.collapse) prepareCollapsed(layout, subtree, t);
    const available = if (t.specified_width) subtree.items(.box_offsets)[index].content_size.w else keywordAvailable(subtree.items(.intrinsic)[index].width, content_w);
    const result = layoutGrid(layout, subtree, t, available, subtree.items(.min_inline_size)[index]);
    const bo = &subtree.items(.box_offsets)[index];
    const edges = bo.border_size.w -| bo.content_size.w;
    bo.content_size.w = result.width;
    bo.border_size.w = result.width +| edges;
    // Captions of another height move the content box and the vertical edges.
    const old = t.caption_extents;
    bo.content_pos.y = bo.content_pos.y -| old[0] +| result.captions[0];
    bo.border_size.h = bo.border_size.h -| old[0] -| old[1] +| result.captions[0] +| result.captions[1];
    t.caption_extents = result.captions;
    subtree.items(.caption_extents)[index] = result.captions;
    return result.height;
}

/// The baseline of table block `index`, from its border box top (CSS 2.1 §10.8.1 "the
/// baseline of an 'inline-table' is the baseline of the first row of the table"): the
/// baseline of the first row (in display order: the topmost) that has one, null for a
/// table without (its box is then aligned as one without a baseline: its bottom margin
/// edge, measured). `display` tells the parts apart, as box generation did (`dispatch`).
pub fn baseline(layout: *Layout, subtree: Subtree.View, index: Subtree.Size) ?Unit {
    const skips = subtree.items(.skip);
    const bo = subtree.items(.box_offsets);
    const offsets = subtree.items(.offset);
    const content_top = bo[index].content_pos.y;
    var best: ?struct { top: Unit, baseline: Unit } = null;
    var child = index + 1;
    while (child < index + skips[index]) : (child += skips[child]) {
        if (subtree.items(.type)[child] != .block) continue;
        const top = content_top +| offsets[child].y +| bo[child].border_pos.y;
        switch (displayOf(layout, subtree, child)) {
            .table_row => if (rowBaseline(layout, subtree, child)) |b| {
                if (best == null or top < best.?.top) best = .{ .top = top, .baseline = top +| b };
            },
            .table_row_group, .table_header_group, .table_footer_group => {
                const group_content = top +| bo[child].content_pos.y;
                var row = child + 1;
                while (row < child + skips[child]) : (row += skips[row]) {
                    if (subtree.items(.type)[row] != .block or displayOf(layout, subtree, row) != .table_row) continue;
                    const row_top = group_content +| offsets[row].y +| bo[row].border_pos.y;
                    const b = rowBaseline(layout, subtree, row) orelse continue;
                    if (best == null or row_top < best.?.top) best = .{ .top = row_top, .baseline = row_top +| b };
                }
            },
            else => {},
        }
    }
    return if (best) |b| b.baseline else null;
}

/// The computed `display` of the element of block `index` (none: `.none`).
fn displayOf(layout: *const Layout, subtree: Subtree.View, index: Subtree.Size) types.Display {
    const node = subtree.items(.node)[index] orelse return .none;
    const box_style = layout.computer.committedValue(.box_gen, .box_style, node) orelse return .none;
    return box_style.display;
}

/// The baseline of row block `row`, from its border box top (CSS 2.1 §17.5.3): the
/// baseline of its cells that are aligned to it (`cellBaselineAligned`; `layoutGrid`
/// aligned them to one) and have one — a cell's baseline is its first in-flow line
/// box's or table row's — else the bottom content edge of its lowest cell among those
/// that span this one row (Chromium measured: a taller rowspanning cell does not move
/// the baseline of the first row). Null for a row without such cells.
fn rowBaseline(layout: *Layout, subtree: Subtree.View, row: Subtree.Size) ?Unit {
    const skips = subtree.items(.skip);
    const bo = subtree.items(.box_offsets);
    const offsets = subtree.items(.offset);
    const env = layout.inputs.env;
    const content_top = bo[row].content_pos.y;
    var aligned: ?Unit = null;
    var bottom: ?Unit = null;
    var cell = row + 1;
    while (cell < row + skips[row]) : (cell += skips[cell]) {
        if (subtree.items(.type)[cell] != .block) continue;
        const node = subtree.items(.node)[cell] orelse continue;
        const box_style = layout.computer.committedValue(.box_gen, .box_style, node) orelse continue;
        if (box_style.display != .table_cell) continue;
        const top = content_top +| offsets[cell].y +| bo[cell].border_pos.y;
        if (cellBaselineAligned(box_style.vertical_align, subtree.items(.intrinsic)[cell])) {
            if (@import("./flex.zig").firstBaseline(layout, subtree, cell)) |own| {
                aligned = @max(aligned orelse top +| own, top +| own);
                continue;
            }
        }
        if (env.getNodeProperty(.rowspan, node) != 1) continue;
        const content_bottom = bo[cell].content_pos.y +| bo[cell].content_size.h;
        bottom = @max(bottom orelse top +| content_bottom, top +| content_bottom);
    }
    return aligned orelse bottom;
}

/// Whether block `index` is a laid-out table.
pub fn isTable(layout: *const Layout, subtree_id: Subtree.Id, index: Subtree.Size) bool {
    return layout.box_gen.table_context.finished.contains(.{ .subtree_id = subtree_id, .block = index });
}

/// Min/max-content border-box width of a laid-out table block, or null if
/// `index` is not one (used by `intrinsic.zig` for tables nested in cells).
pub fn intrinsicSizes(layout: *Layout, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) ?intrinsic.Sizes {
    const t = layout.box_gen.table_context.finished.get(.{ .subtree_id = subtree_id, .block = index }) orelse return null;
    // Measured with the cells' own edges; no layout need follow, so a cell squeezed
    // below them gets its laid-out width back after.
    const box_offsets = subtree.items(.box_offsets);
    const saved: ?[]Unit = if (squeezedCells(subtree, t)) blk: {
        const widths = layout.allocator.alloc(Unit, t.cells.items.len) catch return null;
        for (t.cells.items, widths) |cell, *w| w.* = box_offsets[cell.block].border_size.w;
        break :blk widths;
    } else null;
    defer if (saved) |widths| {
        for (t.cells.items, widths) |cell, w| box_offsets[cell.block].border_size.w = w;
        layout.allocator.free(widths);
    };
    restoreCellEdges(subtree, t);
    var measured = measure(layout, subtree, t) catch return null;
    defer measured.deinit();
    const bo = subtree.items(.box_offsets)[index];
    const edges = bo.border_size.w -| bo.content_size.w;
    // A percentage width behaves as `auto` for the contributions (CSS Sizing 3
    // §5.2.1): the width it resolved to is the containing block's of the last layout.
    if (t.specified_width and subtree.items(.intrinsic)[index].width != .percentage) {
        const w = @max(bo.content_size.w, measured.table_min) +| edges;
        return .{ .min = @max(measured.table_min +| edges, w), .max = w };
    }
    // A fixed-mode table with a percentage width offers 1,000,000px as its max-content
    // width (Blink `kTableMaxInlineSize`; Gecko alike): it takes all the room there is.
    if (t.fixed and subtree.items(.intrinsic)[index].width == .percentage)
        return .{ .min = measured.table_min +| edges, .max = @max(measured.table_min +| edges, @as(Unit, 1_000_000 * zss.math.units_per_pixel)) };
    return .{ .min = measured.table_min +| edges, .max = measured.table_max +| edges };
}

const GridResult = struct { width: Unit, height: Unit, captions: [2]Unit = .{ 0, 0 } };

/// Steps 1-4 shared by layout and intrinsic sizing: row order, grid slots,
/// column measures and the table's min/max content widths (excluding the
/// table's own padding and border).
const Measured = struct {
    allocator: Allocator,
    order: std.ArrayListUnmanaged(u32) = .{},
    group_order: std.ArrayListUnmanaged(u32) = .{},
    cols: []Column = &.{},
    measures: []intrinsic.Sizes = &.{},
    nrows: u32 = 0,
    ncols: u32 = 0,
    spacing_total: Unit = 0,
    table_min: Unit = 0,
    table_max: Unit = 0,

    fn deinit(m: *Measured) void {
        m.order.deinit(m.allocator);
        m.group_order.deinit(m.allocator);
        m.allocator.free(m.cols);
        m.allocator.free(m.measures);
    }
};

fn measure(layout: *Layout, subtree: Subtree.View, t: *Table) !Measured {
    const allocator = layout.allocator;
    const box_offsets = subtree.items(.box_offsets);
    var result: Measured = .{ .allocator = allocator };
    errdefer result.deinit();

    // 1. Row order: header groups, body rows, footer groups (CSS 2.1 §17.2).
    const order = &result.order;
    const group_order = &result.group_order;
    inline for (.{ GroupKind.header, GroupKind.body, GroupKind.footer }) |kind| {
        for (t.groups.items, 0..) |g, gi| {
            if (g.kind != kind) continue;
            try group_order.append(allocator, @intCast(gi));
            for (g.rows.items) |r| try order.append(allocator, r);
        }
    }
    result.nrows = @intCast(order.items.len);

    const ncols = try assignSlots(allocator, t, group_order.items);
    // 2-3. Column measures.
    result.ncols = ncols;
    result.cols = try allocator.alloc(Column, ncols);
    var cols = result.cols;
    @memset(cols, .{});
    result.measures = try allocator.alloc(intrinsic.Sizes, t.cells.items.len);
    const measures = result.measures;
    // The columns some cell sized (the first row's in fixed layout, the single-column
    // cells' in auto layout): those the column elements' constraints take in.
    const has_cells = try allocator.alloc(bool, ncols);
    defer allocator.free(has_cells);
    @memset(has_cells, false);
    if (t.fixed) {
        measureFixed(layout, subtree, t, cols, measures);
        for (t.cells.items) |cell| {
            if (cell.row != 0) continue;
            for (has_cells[@min(ncols, cell.col)..@min(ncols, cell.col +| cell.colspan)]) |*h| h.* = true;
        }
    } else for (t.cells.items, 0..) |cell, ci| {
        var m = intrinsic.blockBorderBoxSizes(layout, subtree, t.subtree_id, cell.block);
        const flags = subtree.items(.intrinsic)[cell.block];
        if (flags.width == .fixed) {
            // CSS Tables 3 §3.9.2: the outer min-content width of a cell is
            // max(min-width, min-content width) — its `width` is no minimum; the
            // max-content width of a cell in a constrained column is
            // max(min-width, width, min-content width). The width still wins
            // where there is room, through the min-content-specified guess.
            const content = intrinsic.contentBorderBoxSizes(layout, subtree, t.subtree_id, cell.block);
            // (The specified width, not the one the cell was last laid out at.)
            const bo = box_offsets[cell.block];
            const edges = bo.border_size.w -| bo.content_size.w;
            const width = if (flags.specified_inline_size >= 0) flags.specified_inline_size +| edges else bo.border_size.w;
            m.min = @max(content.min, subtree.items(.min_inline_size)[cell.block] +| edges);
            m.max = @max(m.min, width);
        }
        measures[ci] = m;
        if (cell.colspan == 1) {
            has_cells[cell.col] = true;
            const col = &cols[cell.col];
            col.min = @max(col.min, m.min);
            if (flags.width == .fixed) {
                col.max = if (col.constrained) @max(col.max, m.max) else m.max;
                col.constrained = true;
            } else if (!col.constrained) {
                col.max = @max(col.max, m.max);
            }
            if (flags.width == .percentage) col.percent = @max(col.percent, subtree.items(.percent_width)[cell.block].fraction());
            col.max = @max(col.max, col.min);
        }
    }
    // The column elements (CSS Tables 3 §3.9.2): their constraints, with the cells'
    // taken in; there may be more columns than cells (those with a width, past them).
    if (t.columns.items.len > 0) {
        const merged = try mergeColumns(allocator, t, cols, has_cells);
        allocator.free(result.cols);
        result.cols = merged;
        result.ncols = @intCast(merged.len);
        cols = merged;
    }
    const ncols_all = result.ncols;
    if (t.fixed) scaleFixedPercentages(result.cols);
    // Spanning cells, narrowest span first.
    var span: u32 = 2;
    while (!t.fixed and span <= ncols) : (span +|= 1) {
        for (t.cells.items, 0..) |cell, ci| {
            if (cell.colspan != span) continue;
            const spanned = cols[cell.col..@min(ncols, cell.col +| span)];
            const spacing_inside = t.spacing_h * @as(Unit, @intCast(spanned.len - 1));
            distributeExcess(spanned, measures[ci].min -| spacing_inside, .min);
            distributeExcess(spanned, measures[ci].max -| spacing_inside, .max);
            for (spanned) |*col| col.max = @max(col.max, col.min);
        }
    }

    // 4. The table's used content width.
    const spacing_total: Unit = if (ncols_all > 0) t.spacing_h *| @as(Unit, @intCast(ncols_all + 1)) else 0;
    var sum_min: Unit = 0;
    var sum_max: Unit = 0;
    var sum_percent: f32 = 0;
    var max_non_percent: Unit = 0;
    for (cols) |col| {
        // Fixed mode: a fixed column's minimum is its width (Blink
        // `ComputeGridInlineMinMax`).
        sum_min +|= if (t.fixed and col.constrained and col.percent == 0) col.max else col.min;
        sum_max +|= col.max;
        sum_percent += col.percent;
        if (col.percent == 0) max_non_percent +|= col.max;
    }
    var table_max = sum_max +| spacing_total;
    if (sum_percent > 0) {
        // Percentage columns widen the table's max-content width so each
        // keeps its share (Chromium AutoTableLayout).
        const pct_total = @min(sum_percent, 1.0);
        for (cols) |col| {
            if (col.percent > 0) table_max = @max(table_max, @as(Unit, zss.math.unitsFromFloat(@as(f32, @floatFromInt(col.max)) / col.percent)) + spacing_total);
        }
        if (pct_total < 1.0) table_max = @max(table_max, @as(Unit, zss.math.unitsFromFloat(@as(f32, @floatFromInt(max_non_percent)) / (1.0 - pct_total))) + spacing_total);
    }
    // CSS Tables 3 §3.9.3: the table is at least as wide as its widest caption's
    // min-content contribution (CAPMIN), as it is at least GRIDMIN.
    var capmin: Unit = 0;
    for (t.captions.items) |cap| capmin = @max(capmin, intrinsic.blockContribution(layout, subtree, t.subtree_id, cap.block).min);
    result.spacing_total = spacing_total;
    // The caption is as wide as the table's border box (CSS Tables 3 §2.1: it is in the
    // wrapper, outside the grid's border and padding; measured).
    result.table_min = @max(sum_min +| spacing_total, capmin -| (t.edges[0] +| t.edges[1]));
    result.table_max = @max(table_max, result.table_min);
    return result;
}

/// `min_width`: the table's used `min-width` (content box). CSS Tables 3 §3.9.3:
/// the used min-width of a table is the greater of it, CAPMIN and GRIDMIN; an
/// `auto` table's used width the greater of min(GRIDMAX, the available width) and that.
fn layoutGrid(layout: *Layout, subtree: Subtree.View, t: *Table, available: Unit, min_width: Unit) GridResult {
    const allocator = layout.allocator;
    const box_offsets = subtree.items(.box_offsets);
    var measured = measure(layout, subtree, t) catch return .{ .width = available, .height = 0 };
    defer measured.deinit();
    const order = &measured.order;
    const group_order = &measured.group_order;
    const cols = measured.cols;
    const nrows = measured.nrows;
    const ncols = measured.ncols;
    const spacing_total = measured.spacing_total;
    const used_min = @max(measured.table_min, min_width);
    const width: Unit = if (t.specified_width)
        @max(available, used_min)
    else
        @max(used_min, @min(measured.table_max, available));

    // 5. Distribute to columns.
    if (t.fixed) distributeWidthFixed(cols, width -| spacing_total) else distributeWidth(cols, width -| spacing_total);

    // 6. Cells at their widths.
    const col_x = allocator.alloc(Unit, ncols +| 1) catch return .{ .width = width, .height = 0 };
    defer allocator.free(col_x);
    {
        var x = t.spacing_h;
        for (cols, 0..) |col, c| {
            col_x[c] = x;
            x +|= col.width +| t.spacing_h;
        }
        col_x[ncols] = x;
    }
    const cell_heights = allocator.alloc(Unit, t.cells.items.len) catch return .{ .width = width, .height = 0 };
    defer allocator.free(cell_heights);
    for (t.cells.items, 0..) |cell, ci| {
        const end_col = @min(ncols, cell.col +| cell.colspan);
        const cell_w = col_x[end_col] -| t.spacing_h -| col_x[cell.col];
        const bo = &box_offsets[cell.block];
        const edges = bo.border_size.w -| bo.content_size.w;
        // The cell's border box is its columns' width, even below its own padding and
        // border (measured: a 5px-border, 4px-padding cell in a 0px fixed-layout column
        // is 0px wide in Chromium; it was 18). Its content box is then empty.
        const content_w = @max(0, cell_w -| edges);
        bo.border_size.w = @max(0, cell_w);
        bo.content_size.w = content_w;
        // Cells have no margins (CSS 2.1 §17.5).
        subtree.items(.margins)[cell.block].left = 0;
        subtree.items(.margins)[cell.block].right = 0;
        bo.border_pos = .{ .x = 0, .y = 0 };
        relayout.relayoutContent(layout, subtree, t.subtree_id, cell.block, content_w);
        // A cell's specified height is a minimum (§17.5.3): the cell is as high as its
        // content needs when that is more. The content was laid out in the specified
        // height (its percentages resolve against it, as Blink's), so its extent is
        // read, not the content box (measured: `height: 20px` over 60px of content is
        // 62px high in Chromium; it was 22).
        if (cell.height) |h| {
            const needed = @max(h, subtree.items(.intrinsic)[cell.block].content_extent);
            if (bo.content_size.h != needed) relayout.setContentHeight(subtree, cell.block, needed);
        }
        cell_heights[ci] = bo.border_size.h;
    }

    // Baseline alignment (CSS 2.1 §17.5.3): the cells aligned to their row's baseline
    // (`baselineAligned`) that have a baseline set the baseline of the first row they
    // span, the lowest of theirs; each is moved down by what its own baseline is above
    // it, which adds to the height it needs (a rowspanning one's too, as the rows it
    // spans share it out). A cell without a baseline (no line box, no row) stays at the
    // top (Chromium measured: an empty 40px cell neither sets nor follows it).
    const shifts = allocator.alloc(Unit, t.cells.items.len) catch return .{ .width = width, .height = 0 };
    defer allocator.free(shifts);
    @memset(shifts, 0);
    {
        const own = allocator.alloc(?Unit, t.cells.items.len) catch return .{ .width = width, .height = 0 };
        defer allocator.free(own);
        const row_baseline = allocator.alloc(?Unit, nrows) catch return .{ .width = width, .height = 0 };
        defer allocator.free(row_baseline);
        @memset(row_baseline, null);
        for (t.cells.items, own) |cell, *b| {
            b.* = null;
            if (!baselineAligned(subtree, cell)) continue;
            flow.shiftBlockContent(subtree, cell.block, 0);
            b.* = @import("./flex.zig").firstBaseline(layout, subtree, cell.block);
            if (b.*) |v| row_baseline[cell.row] = @max(row_baseline[cell.row] orelse v, v);
        }
        for (t.cells.items, own, shifts, cell_heights) |cell, b, *shift, *h| if (b) |v| {
            shift.* = row_baseline[cell.row].? -| v;
            h.* +|= shift.*;
        };
    }

    // Row heights (§17.5.3).
    const row_h = allocator.alloc(Unit, nrows) catch return .{ .width = width, .height = 0 };
    defer allocator.free(row_h);
    for (order.items, 0..) |r, pos| row_h[pos] = t.rows.items[r].height orelse 0;
    for (t.cells.items, 0..) |cell, ci| {
        if (cell.span_rows == 1) row_h[cell.row] = @max(row_h[cell.row], cell_heights[ci]);
    }
    // Rowspans, row group heights and the table's height (§3.10).
    const empty_group_h = allocator.alloc(Unit, t.groups.items.len) catch return .{ .width = width, .height = 0 };
    defer allocator.free(empty_group_h);
    distributeBlockSize(allocator, t, order.items, group_order.items, row_h, cell_heights, empty_group_h);
    const row_y = allocator.alloc(Unit, nrows) catch return .{ .width = width, .height = 0 };
    defer allocator.free(row_y);
    const empty_group_y = allocator.alloc(Unit, t.groups.items.len) catch return .{ .width = width, .height = 0 };
    defer allocator.free(empty_group_y);

    // Captions (CSS Tables 3 §2.1, the table wrapper box; `caption-side`, CSS 2.1
    // §17.4.1): outside the grid's border and padding, as wide as the table's border
    // box and flush with its edges (measured: a 5px-border, 10px-padding table's caption
    // is its full width at its left edge, above the border). Those above the grid, in
    // order; their offsets are from the content box, which starts below them and the
    // top border and padding.
    const outer_w = width +| t.edges[0] +| t.edges[1];
    var cap_top: Unit = 0;
    for (t.captions.items) |cap| if (!cap.bottom) {
        cap_top = placeCaption(layout, subtree, t, cap.block, outer_w, -t.edges[0], cap_top);
    };
    for (t.captions.items) |cap| if (!cap.bottom) {
        subtree.items(.offset)[cap.block].y -|= cap_top +| t.edges[2];
    };
    var y: Unit = 0;
    const grid_top = y;
    if (nrows > 0) y +|= t.spacing_v;
    {
        // Rows by group; a group without rows sits right after what precedes it, with
        // no border-spacing before it (measured: an empty tbody after a 20px thead row
        // starts at 22 with 2px spacing; the next group's row is spaced as usual).
        var pos: usize = 0;
        for (group_order.items) |gi| {
            const n = t.groups.items[gi].rows.items.len;
            if (n == 0) {
                empty_group_y[gi] = if (nrows > 0) y -| t.spacing_v else y;
                y +|= empty_group_h[gi];
                continue;
            }
            for (0..n) |_| {
                row_y[pos] = y;
                y +|= row_h[pos] +| t.spacing_v;
                pos += 1;
            }
        }
    }
    // The table's height is a minimum for its grid (§3.10.1; Blink: also for a table
    // without rows, `minimal_table_grid_block_size`); the captions add to it.
    if (t.block_size) |bs| y = @max(y, grid_top +| bs);
    // Captions below it, after the bottom padding and border, in order.
    const below = y +| t.edges[3];
    var cap_end = below;
    for (t.captions.items) |cap| if (cap.bottom) {
        cap_end = placeCaption(layout, subtree, t, cap.block, outer_w, -t.edges[0], cap_end);
    };
    const grid_width = @max(0, width -| 2 *| t.spacing_h);

    // Groups and rows.
    var pos: u32 = 0;
    for (group_order.items) |gi| {
        const g = t.groups.items[gi];
        if (g.rows.items.len == 0) {
            if (g.block) |gb| placeBox(subtree, gb, t.spacing_h, empty_group_y[gi], grid_width, empty_group_h[gi]);
            continue;
        }
        const first = pos;
        const last = pos + @as(u32, @intCast(g.rows.items.len)) - 1;
        const group_top = row_y[first];
        const group_bottom = row_y[last] +| row_h[last];
        // Rows are offset within their group, or within the table for the
        // anonymous group.
        const origin_x: Unit = if (g.block != null) 0 else t.spacing_h;
        const origin_y: Unit = if (g.block != null) group_top else 0;
        if (g.block) |gb| placeBox(subtree, gb, t.spacing_h, group_top, grid_width, group_bottom - group_top);
        for (g.rows.items) |r| {
            placeBox(subtree, t.rows.items[r].block, origin_x, row_y[pos] -| origin_y, grid_width, row_h[pos]);
            pos +|= 1;
        }
    }

    // Cells within their row: x from the column grid, height spanning rows.
    for (t.cells.items, shifts) |cell, shift| {
        const bo = &box_offsets[cell.block];
        var h = t.spacing_v * @as(Unit, @intCast(cell.span_rows - 1));
        for (row_h[cell.row .. cell.row + cell.span_rows]) |rh| h += rh;
        // The cell's content box fills the row(s); its content is aligned in it
        // (CSS 2.1 §17.5.4 `vertical-align`, or `align-content`, CSS Box Alignment 3
        // §5.1.1: `flow.setContentAlignment`) by moving the children.
        const top_edge = bo.content_pos.y;
        const bottom_edge = bo.border_size.h -| bo.content_pos.y -| bo.content_size.h;
        bo.border_size.h = h;
        bo.content_size.h = @max(0, h -| top_edge -| bottom_edge);
        flow.alignBlockContent(subtree, cell.block);
        if (shift != 0) flow.shiftBlockContent(subtree, cell.block, shift);
        subtree.items(.offset)[cell.block] = .{ .x = col_x[cell.col] - t.spacing_h, .y = 0 };
    }

    return .{ .width = width, .height = y, .captions = .{ cap_top, cap_end -| below } };
}

/// Whether `cell` is aligned to its row's baseline (CSS 2.1 §17.5.4): `vertical-align`
/// other than `top`, `middle` and `bottom` ("other values do not apply to cells; the
/// cell is aligned at the baseline instead"), unless its `align-content` is not
/// `normal` (CSS Box Alignment 3 §5.1.1; Chromium measured: `align-content: end` wins).
fn baselineAligned(subtree: Subtree.View, cell: Cell) bool {
    return cellBaselineAligned(cell.vertical_align, subtree.items(.intrinsic)[cell.block]);
}

fn cellBaselineAligned(vertical_align: types.VerticalAlign, flags: Subtree.IntrinsicFlags) bool {
    if (flags.align_content != .normal) return false;
    return switch (vertical_align) {
        .top, .middle, .bottom => false,
        else => true,
    };
}

/// Lays out a caption at the table's width with its top margin edge at `y`; returns
/// the y after its bottom margin.
fn placeCaption(layout: *Layout, subtree: Subtree.View, t: *const Table, cap: Subtree.Size, width: Unit, x: Unit, y: Unit) Unit {
    relayout.relayoutBlock(layout, subtree, t.subtree_id, cap, width);
    subtree.items(.offset)[cap] = .{ .x = x, .y = y };
    const m = subtree.items(.margins)[cap];
    return y +| subtree.items(.box_offsets)[cap].border_size.h +| m.top +| m.bottom;
}

/// A row as the height distribution sees it (Blink `TableTypes::Row`).
const DistRow = struct {
    size: Unit,
    /// The largest percentage of the row and its cells spanning it alone.
    percent: ?f32 = null,
    /// The row or one of its cells spanning it alone has a specified height.
    constrained: bool = false,
    /// A cell spanning several rows starts in this row.
    rowspan_start: bool = false,
    /// `distributeToRows`' classification of the row in its current call.
    class: RowClass = .{},
};

const RowClass = struct { empty: bool = false, constrained: bool = false, percent_deficit: bool = false, rowspan_start: bool = false };

/// A row group (Blink `TableTypes::Section`): rows `start ..< start + count` by position.
const DistSection = struct {
    /// Its index in `Table.groups`.
    group: u32,
    start: u32,
    count: u32,
    size: Unit,
    percent: ?f32,
    constrained: bool,
    tbody: bool,
    redistribute: bool = false,
};

fn mulDiv(a: Unit, b: Unit, c: Unit) Unit {
    if (c == 0) return 0;
    return zss.math.saturate(@divTrunc(@as(i64, a) * @as(i64, b), @as(i64, c)));
}

fn percentOf(percent: f32, size: Unit) Unit {
    return zss.math.unitsFromFloat((percent * @as(f32, @floatFromInt(size)) / 100));
}

/// Height distribution (CSS Tables 3 §3.10). §3.10.5 is an editorial draft (equal
/// increments) that no engine follows; Blink's algorithm (`table_layout_utils.cc`,
/// csswg-drafts#4418) is used, measured: a row group's specified height to its rows
/// (`ComputeSectionMinimumRowBlockSizes`), then the table's block size to the row
/// groups (`DistributeTableBlockSizeToSections`) and theirs to their rows
/// (`DistributeExcessBlockSizeToRows`). `row_h` is by row position.
/// `empty_group_h` (by group index) gets the heights of the row groups without rows.
fn distributeBlockSize(allocator: std.mem.Allocator, t: *const Table, order: []const u32, group_order: []const u32, row_h: []Unit, cell_heights: []const Unit, empty_group_h: []Unit) void {
    @memset(empty_group_h, 0);
    const rows = allocator.alloc(DistRow, row_h.len) catch return;
    defer allocator.free(rows);
    for (rows, 0..) |*r, pos| {
        const row = t.rows.items[order[pos]];
        r.* = .{ .size = row_h[pos], .percent = row.percent, .constrained = row.height != null or row.percent != null };
    }
    for (t.cells.items) |cell| {
        const r = &rows[cell.row];
        if (cell.span_rows != 1) {
            r.rowspan_start = true;
            continue;
        }
        if (cell.height != null or cell.percent != null) r.constrained = true;
        if (cell.percent) |p| r.percent = @max(r.percent orelse 0, p);
    }
    // Cells spanning rows, in Blink's order (`RowspanCell::operator<`): a cell
    // enclosed by another first, then the lower start row; of two over the same rows
    // the taller first.
    const spans = allocator.alloc(u32, t.cells.items.len) catch return;
    defer allocator.free(spans);
    var nspans: usize = 0;
    for (t.cells.items, 0..) |cell, ci| if (cell.span_rows > 1) {
        spans[nspans] = @intCast(ci);
        nspans += 1;
    };
    const SpanOrder = struct {
        cells: []const Cell,
        heights: []const Unit,
        fn enclosed(a: Cell, b: Cell) bool {
            return a.row >= b.row and a.row + a.span_rows <= b.row + b.span_rows;
        }
        fn lessThan(ctx: @This(), ia: u32, ib: u32) bool {
            const a = ctx.cells[ia];
            const b = ctx.cells[ib];
            if (a.row == b.row and a.span_rows == b.span_rows) return ctx.heights[ia] > ctx.heights[ib];
            if (enclosed(a, b)) return true;
            if (enclosed(b, a)) return false;
            return a.row < b.row;
        }
    };
    std.sort.insertion(u32, spans[0..nspans], SpanOrder{ .cells = t.cells.items, .heights = cell_heights }, SpanOrder.lessThan);

    var sections: std.ArrayListUnmanaged(DistSection) = .empty;
    defer sections.deinit(allocator);
    var pos: u32 = 0;
    for (group_order) |gi| {
        const g = t.groups.items[gi];
        const count: u32 = @intCast(g.rows.items.len);
        if (count == 0) {
            // A row group without rows is a section too (Blink `ComputeRows` takes every
            // section): its specified height, and what the table's height gives it
            // (measured: an empty tbody beside a thead in a 200px table takes 174px).
            sections.append(allocator, .{
                .group = gi,
                .start = pos,
                .count = 0,
                .size = g.height orelse 0,
                .percent = g.percent,
                .constrained = g.height != null,
                .tbody = g.kind == .body,
            }) catch return;
            continue;
        }
        for (spans[0..nspans]) |ci| {
            const cell = t.cells.items[ci];
            if (cell.row < pos or cell.row >= pos + count) continue;
            const end = @min(cell.row + cell.span_rows, pos + count);
            distributeToRows(rows[cell.row..end], cell_heights[ci], true, t.spacing_v, null);
        }
        // Within a group the row percentages add up to at most 100%.
        var total_percent: f32 = 0;
        var size: Unit = t.spacing_v *| @as(Unit, @intCast(count - 1));
        for (rows[pos .. pos + count]) |*r| {
            if (r.percent) |p| {
                r.percent = @min(100 - total_percent, p);
                total_percent += r.percent.?;
            }
            size +|= r.size;
        }
        // A group's specified height is a minimum for its rows.
        if (g.height) |h| if (h > size) {
            distributeToRows(rows[pos .. pos + count], h, false, t.spacing_v, h);
            size = h;
        };
        sections.append(allocator, .{
            .group = gi,
            .start = pos,
            .count = count,
            .size = size,
            .percent = g.percent,
            .constrained = g.height != null,
            .tbody = g.kind == .body,
        }) catch return;
        pos += count;
    }

    if (t.block_size) |table_size| {
        distributeToSections(sections.items, t.spacing_v, table_size);
        for (sections.items) |sec| if (sec.redistribute)
            distributeToRows(rows[sec.start .. sec.start + sec.count], sec.size, false, t.spacing_v, sec.size);
    }
    for (rows, 0..) |r, i| row_h[i] = r.size;
    for (sections.items) |sec| if (sec.count == 0) {
        empty_group_h[sec.group] = sec.size;
    };
}

/// Blink `DistributeTableBlockSizeToSections`.
fn distributeToSections(sections: []DistSection, spacing: Unit, table_size: Unit) void {
    if (sections.len == 0) return;
    const distributable_table = @max(0, table_size -| spacing *| @as(Unit, @intCast(sections.len + 1)));
    const percentSize = struct {
        fn f(sec: DistSection, d: Unit) Unit {
            return @max(sec.size, percentOf(sec.percent.?, d));
        }
    }.f;
    var minimum_guess: Unit = 0;
    var percent_guess: Unit = 0;
    var has_tbody = false;
    for (sections) |sec| {
        minimum_guess +|= sec.size;
        percent_guess +|= if (sec.percent != null) percentSize(sec, distributable_table) else sec.size;
        has_tbody = has_tbody or sec.tbody;
    }
    if (distributable_table <= minimum_guess) return;

    // Percentage groups grow towards their percentage, in proportion to what each lacks.
    var any_percent = false;
    for (sections) |sec| any_percent = any_percent or sec.percent != null;
    if (any_percent and percent_guess > minimum_guess) {
        const distributable = @min(percent_guess, distributable_table) -| minimum_guess;
        const difference = percent_guess -| minimum_guess;
        var remaining = distributable;
        var last: ?usize = null;
        for (sections, 0..) |*sec, i| {
            if (sec.percent == null) continue;
            const delta = mulDiv(distributable, percentSize(sec.*, distributable_table) -| sec.size, difference);
            sec.size +|= delta;
            sec.redistribute = true;
            remaining -|= delta;
            minimum_guess +|= delta;
            last = i;
        }
        sections[last.?].size +|= remaining;
        minimum_guess +|= remaining;
    }

    // The rest goes to tbody-like groups if there are any: auto ones, else fixed
    // ones, else percentage ones; in proportion to their sizes.
    const Kind = enum { auto, fixed, percent };
    const kindOf = struct {
        fn f(sec: DistSection) Kind {
            return if (sec.percent != null) .percent else if (sec.constrained) .fixed else .auto;
        }
    }.f;
    var chosen: Kind = .percent;
    for ([_]Kind{ .auto, .fixed, .percent }) |k| {
        var found = false;
        for (sections) |sec| if ((!has_tbody or sec.tbody) and kindOf(sec) == k) {
            found = true;
        };
        if (found) {
            chosen = k;
            break;
        }
    }
    var grow_size: Unit = 0;
    var grow_count: Unit = 0;
    var last: ?usize = null;
    for (sections, 0..) |sec, i| if ((!has_tbody or sec.tbody) and kindOf(sec) == chosen) {
        grow_size +|= sec.size;
        grow_count += 1;
        last = i;
    };
    const distributable = distributable_table -| minimum_guess;
    if (distributable <= 0 or last == null) return;
    var remaining = distributable;
    for (sections) |*sec| if ((!has_tbody or sec.tbody) and kindOf(sec.*) == chosen) {
        const delta = if (grow_size > 0) mulDiv(distributable, sec.size, grow_size) else @divTrunc(distributable, grow_count);
        sec.size +|= delta;
        sec.redistribute = true;
        remaining -|= delta;
    };
    sections[last.?].size +|= remaining;
}

/// Blink `DistributeExcessBlockSizeToRows` for `rows` (one group's, or a rowspan's):
/// they grow to fill `desired` (spacing between them included); percentages resolve
/// against `percent_basis`.
fn distributeToRows(rows: []DistRow, desired: Unit, is_rowspan: bool, spacing: Unit, percent_basis: ?Unit) void {
    if (rows.len == 0) return;
    var total: Unit = 0;
    var percent_deficit: Unit = 0;
    var unconstrained_nonempty_size: Unit = 0;
    var n_unconstrained_nonempty: usize = 0;
    var n_empty: usize = 0;
    var n_unconstrained_empty: usize = 0;
    var n_constrained_nonempty: usize = 0;
    var n_nonempty: usize = 0;
    const deficitOf = struct {
        fn f(r: DistRow, basis: Unit) Unit {
            return @max(0, percentOf(r.percent.?, basis) -| r.size);
        }
    }.f;
    // Classification as Blink: a percentage row short of its percentage is not empty;
    // a percentage row is constrained only where its percentage resolves.
    var n_rowspan_starts: usize = 0;
    for (rows, 0..) |*row, i| {
        const r = row.*;
        const c = &row.class;
        total +|= r.size;
        var empty = r.size == 0;
        var has_deficit = false;
        if (r.percent) |p| if (p != 0) if (percent_basis) |basis| {
            const d = deficitOf(r, basis);
            if (d != 0) {
                has_deficit = true;
                percent_deficit +|= d;
                empty = false;
            }
        };
        const constrained = r.constrained and (r.percent == null or percent_basis != null);
        const rowspan_start = is_rowspan and i != 0 and r.rowspan_start;
        if (rowspan_start) n_rowspan_starts += 1;
        c.* = .{ .empty = empty, .constrained = constrained, .percent_deficit = has_deficit, .rowspan_start = rowspan_start };
        if (empty) {
            n_empty += 1;
            if (!constrained) n_unconstrained_empty += 1;
        } else {
            n_nonempty += 1;
            if (constrained) n_constrained_nonempty += 1 else {
                n_unconstrained_nonempty += 1;
                unconstrained_nonempty_size +|= r.size;
            }
        }
    }
    var distributable = desired -| spacing *| @as(Unit, @intCast(rows.len - 1)) -| total;
    if (distributable <= 0) return;

    // Step 1: percentage rows grow to no more than their percentage.
    if (percent_deficit > 0) {
        const share = @min(percent_deficit, distributable);
        var remaining = share;
        var last: usize = 0;
        for (rows, 0..) |*r, i| if (r.class.percent_deficit) {
            const delta = mulDiv(share, deficitOf(r.*, percent_basis.?), percent_deficit);
            r.size +|= delta;
            total +|= delta;
            distributable -|= delta;
            remaining -|= delta;
            last = i;
        };
        rows[last].size +|= remaining;
        distributable -|= remaining;
        if (distributable <= 0) return;
    }

    // Step 2 (a rowspan's): rows where another spanning cell starts share it equally.
    if (n_rowspan_starts > 0) {
        const share = @divTrunc(distributable, @as(Unit, @intCast(n_rowspan_starts)));
        var remaining = distributable;
        var last: usize = 0;
        for (rows, 0..) |*r, i| if (r.class.rowspan_start) {
            r.size +|= share;
            remaining -|= share;
            last = i;
        };
        rows[last].size = @max(0, rows[last].size +| remaining);
        return;
    }

    // Step 3: unconstrained non-empty rows grow in proportion to their size.
    if (n_unconstrained_nonempty > 0) {
        var remaining = distributable;
        var last: usize = 0;
        for (rows, 0..) |*r, i| if (!r.class.empty and !r.class.constrained) {
            const delta = mulDiv(distributable, r.size, unconstrained_nonempty_size);
            r.size +|= delta;
            remaining -|= delta;
            last = i;
        };
        rows[last].size +|= remaining;
        return;
    }

    // Step 4: empty rows. A rowspan of empty rows goes to the last one; otherwise
    // they grow when every row is empty or every non-empty one constrained.
    if (n_empty > 0 and is_rowspan) {
        if (n_empty == rows.len) {
            rows[rows.len - 1].size +|= distributable;
            return;
        }
    } else if (n_empty > 0 and (n_empty == rows.len or n_empty + n_constrained_nonempty == rows.len)) {
        const only_unconstrained = n_unconstrained_empty > 0;
        const n: Unit = @intCast(if (only_unconstrained) n_unconstrained_empty else n_empty);
        var remaining = distributable;
        var last: usize = 0;
        for (rows, 0..) |*r, i| if (r.class.empty and (!only_unconstrained or !r.class.constrained)) {
            const delta = @divTrunc(distributable, n);
            r.size = delta;
            remaining -|= delta;
            last = i;
        };
        rows[last].size +|= remaining;
        return;
    }

    // Step 5: non-empty rows grow in proportion to their size.
    if (n_nonempty > 0) {
        var remaining = distributable;
        var last: usize = 0;
        for (rows, 0..) |*r, i| if (!r.class.empty) {
            const delta = mulDiv(distributable, r.size, total);
            r.size +|= delta;
            remaining -|= delta;
            last = i;
        };
        rows[last].size +|= remaining;
    }
}

/// A cell's box carries its own padding and border (border box minus content box)
/// while it is at least as wide as them. `layoutGrid` makes one in a narrower column
/// that column's width with an empty content box (as Chromium), which loses them; they
/// are put back here before the table is measured or its collapsed borders replaced,
/// so every pass (`measure`, `intrinsic`, `setCellBorders`) reads the style's, not the
/// last layout's. The padding is read from the box the first time (as generated).
fn restoreCellEdges(subtree: Subtree.View, t: *Table) void {
    const box_offsets = subtree.items(.box_offsets);
    const borders = subtree.items(.borders);
    for (t.cells.items) |*cell| {
        const bo = &box_offsets[cell.block];
        const b = borders[cell.block];
        const own = b.left +| b.right;
        if (cell.padding_w) |pad| {
            if (bo.content_size.w == 0) bo.border_size.w = own +| pad;
        } else cell.padding_w = @max(0, bo.border_size.w -| bo.content_size.w -| own);
    }
}

/// Whether a cell of `t` is narrower than its own padding and border.
fn squeezedCells(subtree: Subtree.View, t: *const Table) bool {
    const box_offsets = subtree.items(.box_offsets);
    const borders = subtree.items(.borders);
    for (t.cells.items) |cell| {
        const pad = cell.padding_w orelse continue;
        const bo = box_offsets[cell.block];
        const b = borders[cell.block];
        if (bo.content_size.w == 0 and bo.border_size.w < b.left +| b.right +| pad) return true;
    }
    return false;
}

fn placeBox(subtree: Subtree.View, index: Subtree.Size, x: Unit, y: Unit, w: Unit, h: Unit) void {
    const bo = &subtree.items(.box_offsets)[index];
    const margins = &subtree.items(.margins)[index];
    margins.* = .{};
    bo.border_pos = .{ .x = 0, .y = 0 };
    const edges_w = bo.border_size.w -| bo.content_size.w;
    const edges_h = bo.border_size.h -| bo.content_size.h;
    bo.border_size = .{ .w = w, .h = h };
    bo.content_size = .{ .w = @max(0, w -| edges_w), .h = @max(0, h -| edges_h) };
    subtree.items(.offset)[index] = .{ .x = x, .y = y };
}

/// Grow the spanned columns so together they reach `target` for the given
/// measure, in proportion to their max-content widths (equally when those
/// are all zero).
fn distributeExcess(spanned: []Column, target: Unit, comptime which: enum { min, max }) void {
    var have: Unit = 0;
    var weight: i64 = 0;
    for (spanned) |col| {
        have +|= @field(col, @tagName(which));
        weight +|= col.max;
    }
    if (target <= have) return;
    const excess = target -| have;
    var given: Unit = 0;
    for (spanned, 0..) |*col, i| {
        const share: Unit = if (i == spanned.len - 1)
            excess -| given
        else if (weight > 0)
            @intCast(@divFloor(@as(i64, excess) * col.max, weight))
        else
            @divFloor(excess, @as(Unit, @intCast(spanned.len)));
        @field(col, @tagName(which)) +|= share;
        given +|= share;
    }
}

/// Column measures in fixed mode (CSS Tables 3 §3.5.1, §3.9.3.1; Blink
/// `ComputeSectionInlineConstraints`, `CreateCellInlineConstraint`,
/// `DistributeColspanCellToColumnsFixed`): only the cells of the first row of the
/// first row group count, their content does not (a cell's minimum is 0), and a
/// cell's width is its specified width (border box), or its max-content width.
fn measureFixed(layout: *Layout, subtree: Subtree.View, t: *const Table, cols: []Column, measures: []intrinsic.Sizes) void {
    const box_offsets = subtree.items(.box_offsets);
    @memset(measures, .{ .min = 0, .max = 0 });
    // `cell.row == 0`: the first row of the first row group that has rows. Blink's
    // `ComputeColumnConstraints` skips empty sections (`IsEmptyTableSection`) before it
    // takes the first one; a leading empty `<thead>` or `<tbody>` does not count.
    // Single-column cells first, then spanning ones (the first row has no
    // overlap between them).
    inline for (.{ false, true }) |spanning| {
        for (t.cells.items, 0..) |cell, ci| {
            if (cell.row != 0 or (cell.colspan > 1) != spanning) continue;
            const flags = subtree.items(.intrinsic)[cell.block];
            const bo = box_offsets[cell.block];
            const edges = bo.border_size.w -| bo.content_size.w;
            const constrained = flags.width == .fixed;
            // Blink `CreateCellInlineConstraint`: the specified width, else the content's
            // max-content width, at most a fixed `max-width` (itself at least a fixed
            // `min-width`); `min-width` raises nothing else here.
            const preferred: Unit = if (constrained)
                (if (flags.specified_inline_size >= 0) flags.specified_inline_size +| edges else bo.border_size.w)
            else
                intrinsic.contentBorderBoxSizes(layout, subtree, t.subtree_id, cell.block).max;
            const max_w = subtree.items(.max_inline_size)[cell.block];
            const fixed_max = max_w != std.math.maxInt(Unit) and flags.max_width_keyword == .none and flags.max_width_percentage == null;
            const fixed_min = flags.min_width_keyword == .none and flags.min_width_percentage == null;
            const max: Unit = if (fixed_max) blk: {
                const min_w: Unit = if (fixed_min) subtree.items(.min_inline_size)[cell.block] else 0;
                break :blk @max(0, @min(preferred, @max(min_w, max_w) +| edges));
            } else preferred;
            measures[ci] = .{ .min = 0, .max = max };
            const percent: f32 = if (flags.width == .percentage) subtree.items(.percent_width)[cell.block].fraction() else 0;
            const percent_edges: Unit = if (percent > 0 and !flags.border_box) edges else 0;
            const end = @min(cols.len, cell.col +| cell.colspan);
            if (cell.col >= end) continue;
            if (!spanning) {
                cols[cell.col] = .{ .min = 0, .max = max, .constrained = constrained, .percent = percent, .percent_edges = percent_edges };
                continue;
            }
            // Spread evenly over the spanned columns that no cell has sized.
            const spanned = cols[cell.col..end];
            const n: Unit = @intCast(spanned.len);
            const inner_spacing = t.spacing_h *| (n - 1);
            const share_total: Unit = @max(0, max -| inner_spacing);
            const share: Unit = zss.math.unitsFromFloat((@as(f32, @floatFromInt(share_total)) / @as(f32, @floatFromInt(n))));
            var remaining = share_total;
            for (spanned) |*col| {
                col.* = .{ .min = 0, .max = share, .constrained = constrained, .percent = if (!constrained) percent / @as(f32, @floatFromInt(n)) else 0 };
                remaining -|= share;
            }
            spanned[spanned.len - 1].max +|= remaining;
        }
    }
}

/// Fixed layout: percentages adding up to more than 100% are scaled to 100% (Blink
/// `ApplyCellConstraintsToColumnConstraints`), after the column elements are in.
fn scaleFixedPercentages(cols: []Column) void {
    var total: f32 = 0;
    for (cols) |col| total += col.percent;
    if (total > 1.0) for (cols) |*col| {
        col.percent = col.percent / total;
    };
}

/// Column widths in fixed mode (Blink `SynchronizeAssignableTableInlineSizeAndColumnsFixed`;
/// CSS Tables 3 §3.9.3.1 leaves the details open): fixed columns get their widths
/// (scaled down when they do not fit, up when nothing else can take the room), then
/// percentage columns their percentages of `target` (scaled likewise), then auto
/// columns equal shares of the rest; the last sized column takes the rounding.
fn distributeWidthFixed(cols: []Column, target: Unit) void {
    if (cols.len == 0) return;
    const treatAsFixed = struct {
        fn f(c: Column) bool {
            return c.constrained and c.percent == 0 and c.max != 0;
        }
    }.f;
    const zeroConstrained = struct {
        fn f(c: Column) bool {
            return c.constrained and c.percent == 0 and c.max == 0;
        }
    }.f;
    const resolvePercent = struct {
        fn f(c: Column, size: Unit) Unit {
            return @max(c.min, @as(Unit, zss.math.unitsFromFloat((c.percent * @as(f32, @floatFromInt(size))))) +| c.percent_edges);
        }
    }.f;
    const scaled = struct {
        fn f(scale: f32, v: Unit) Unit {
            return zss.math.unitsFromFloat((scale * @as(f32, @floatFromInt(v))));
        }
    }.f;
    var n_percent: usize = 0;
    var n_auto: usize = 0;
    var n_fixed: usize = 0;
    var n_zero: usize = 0;
    var total_percent: Unit = 0;
    var total_fixed: Unit = 0;
    for (cols) |c| {
        if (c.percent > 0) {
            n_percent += 1;
            total_percent +|= resolvePercent(c, target);
        } else if (treatAsFixed(c)) {
            n_fixed += 1;
            total_fixed +|= c.max;
        } else if (zeroConstrained(c)) {
            n_zero += 1;
        } else n_auto += 1;
    }
    for (cols) |*c| c.width = 0;
    var assigned: Unit = 0;
    var last: ?usize = null;
    if (n_fixed > 0) {
        var scale: f32 = 1;
        var scale_available = true;
        const target_fixed: Unit = @max(0, target -| total_percent);
        const scale_up = total_fixed < target_fixed and n_auto == 0;
        const scale_down = total_fixed > target;
        if (scale_up or scale_down) {
            if (total_fixed != 0) scale = @as(f32, @floatFromInt(target_fixed)) / @as(f32, @floatFromInt(total_fixed)) else scale_available = false;
        }
        for (cols, 0..) |*c, i| if (treatAsFixed(c.*)) {
            last = i;
            c.width = if (scale_available) scaled(scale, c.max) else zss.math.unitsFromFloat((@as(f32, @floatFromInt(target)) / @as(f32, @floatFromInt(n_fixed))));
            assigned +|= c.width;
        };
    }
    if (assigned >= target) return;
    if (n_percent > 0) {
        var scale: f32 = 1;
        var scale_available = true;
        const room = target -| assigned;
        const scale_up = total_percent < room and n_auto == 0;
        const scale_down = total_percent > room;
        if (scale_up or scale_down) {
            if (total_percent != 0) scale = @as(f32, @floatFromInt(room)) / @as(f32, @floatFromInt(total_percent)) else scale_available = false;
        }
        for (cols, 0..) |*c, i| if (c.percent > 0) {
            last = i;
            c.width = if (scale_available) scaled(scale, resolvePercent(c.*, target)) else zss.math.unitsFromFloat((@as(f32, @floatFromInt(room)) / @as(f32, @floatFromInt(n_percent))));
            assigned +|= c.width;
        };
    }
    // Auto columns share the rest equally; zero-width constrained ones only when
    // every column is one.
    const rest = target -| assigned;
    const zero_grow = n_zero == cols.len;
    const share_n: usize = if (zero_grow) n_zero else n_auto;
    for (cols, 0..) |*c, i| {
        if (c.percent > 0 or treatAsFixed(c.*)) continue;
        if (zeroConstrained(c.*) and !zero_grow) continue;
        last = i;
        c.width = zss.math.unitsFromFloat((@as(f32, @floatFromInt(rest)) / @as(f32, @floatFromInt(share_n))));
        assigned +|= c.width;
    }
    if (last) |l| cols[l].width +|= target -| assigned;
}

/// CSS Tables 3 §3.10: distribute `target` (the table width minus spacing)
/// to the columns.
fn distributeWidth(cols: []Column, target: Unit) void {
    if (cols.len == 0) return;
    const guesses = [_]Guess{ .min, .min_percent, .min_specified, .max };
    var sums: [guesses.len]Unit = undefined;
    for (guesses, 0..) |g, gi| {
        var sum: Unit = 0;
        for (cols) |col| sum +|= guess(col, g, target);
        sums[gi] = sum;
    }
    if (target <= sums[0]) {
        for (cols) |*col| col.width = col.min;
        return;
    }
    // Interpolate between the two guesses bracketing the target.
    var gi: usize = 0;
    while (gi + 1 < guesses.len) : (gi += 1) {
        if (target <= sums[gi +| 1]) {
            const span = sums[gi +| 1] -| sums[gi];
            var given: Unit = 0;
            for (cols, 0..) |*col, c| {
                const a = guess(col.*, guesses[gi], target);
                const b = guess(col.*, guesses[gi +| 1], target);
                col.width = if (c == cols.len - 1)
                    target -| given
                else if (span > 0)
                    a + @as(Unit, @intCast(@divFloor(@as(i64, b - a) * (target - sums[gi]), span)))
                else
                    a;
                given +|= col.width;
            }
            return;
        }
    }
    // Beyond the max-content guess: excess to auto columns with a max-content
    // width, else to all auto columns, else to constrained columns, else to
    // percentage columns, in proportion to max-content widths.
    for (cols) |*col| col.width = guess(col.*, .max, target);
    const excess = target - sums[guesses.len - 1];
    const Pick = enum { auto_with_max, auto_any, constrained, percent, all };
    inline for (.{ Pick.auto_with_max, Pick.auto_any, Pick.constrained, Pick.percent, Pick.all }) |pick| {
        var count: usize = 0;
        var weight: i64 = 0;
        for (cols) |col| {
            if (picked(col, pick)) {
                count += 1;
                weight +|= col.max;
            }
        }
        if (count > 0) {
            var given: Unit = 0;
            var seen: usize = 0;
            for (cols) |*col| {
                if (!picked(col.*, pick)) continue;
                seen +|= 1;
                const share: Unit = if (seen == count)
                    excess -| given
                else if (weight > 0 and pick != .auto_any and pick != .all)
                    @intCast(@divFloor(@as(i64, excess) * col.max, weight))
                else
                    @divFloor(excess, @as(Unit, @intCast(count)));
                col.width +|= share;
                given +|= share;
            }
            return;
        }
    }
}

fn picked(col: Column, pick: anytype) bool {
    const is_auto = !col.constrained and col.percent == 0;
    return switch (pick) {
        .auto_with_max => is_auto and col.max > 0,
        .auto_any => is_auto,
        .constrained => col.constrained and col.percent == 0,
        .percent => col.percent > 0,
        .all => true,
    };
}

const Guess = enum { min, min_percent, min_specified, max };

fn guess(col: Column, g: Guess, target: Unit) Unit {
    const percent_width: Unit = zss.math.unitsFromFloat(col.percent * @as(f32, @floatFromInt(target)));
    return switch (g) {
        .min => col.min,
        .min_percent => if (col.percent > 0) @max(col.min, percent_width) else col.min,
        .min_specified => if (col.percent > 0) @max(col.min, percent_width) else if (col.constrained) col.max else col.min,
        .max => if (col.percent > 0) @max(col.min, percent_width) else col.max,
    };
}

/// Row order (header groups, body, footer groups — CSS 2.1 §17.2) into
/// `group_order` / `order`.
fn orderRows(allocator: Allocator, t: *const Table, order: *std.ArrayListUnmanaged(u32), group_order: *std.ArrayListUnmanaged(u32)) !void {
    inline for (.{ GroupKind.header, GroupKind.body, GroupKind.footer }) |kind| {
        for (t.groups.items, 0..) |g, gi| {
            if (g.kind != kind) continue;
            try group_order.append(allocator, @intCast(gi));
            for (g.rows.items) |r| try order.append(allocator, r);
        }
    }
}

/// Grid slots for every cell (row in display order, first column, rows
/// spanned), honouring colspan and rowspan. Returns the column count.
fn assignSlots(allocator: Allocator, t: *Table, group_order: []const u32) !u32 {
    // `busy[c]` = first ordered row index at which column c is free again.
    var busy: std.ArrayListUnmanaged(u32) = .{};
    defer busy.deinit(allocator);
    var ncols: u32 = 0;
    var row_pos: u32 = 0;
    for (group_order) |gi| {
        const g = t.groups.items[gi];
        const group_end = row_pos + @as(u32, @intCast(g.rows.items.len));
        for (g.rows.items) |r| {
            var col: u32 = 0;
            for (t.rows.items[r].cells.items) |ci| {
                const cell = &t.cells.items[ci];
                while (col < busy.items.len and busy.items[col] > row_pos) col += 1;
                const span_rows: u32 = if (cell.rowspan == 0) group_end - row_pos else @min(cell.rowspan, group_end - row_pos);
                cell.row = row_pos;
                cell.col = col;
                cell.span_rows = @max(1, span_rows);
                const end_col = col +| cell.colspan;
                while (busy.items.len < end_col) try busy.append(allocator, 0);
                var c = col;
                while (c < end_col) : (c +|= 1) busy.items[c] = row_pos +| cell.span_rows;
                col = end_col;
                ncols = @max(ncols, end_col);
            }
            row_pos +|= 1;
        }
    }
    return ncols;
}

// ─── Collapsing border model (CSS 2.1 §17.6.2) ──────────────────────────

const Edge = struct {
    width: Unit = 0,
    style_rank: u8 = 0,
    origin_rank: u8 = 0,
    color: math.Color = .transparent,
    hidden: bool = false,
    set: bool = false,
};

fn styleRank(style: types.BorderStyle) u8 {
    return switch (style) {
        .none, .hidden => 0,
        .inset => 1,
        .groove => 2,
        .outset => 3,
        .ridge => 4,
        .dotted => 5,
        .dashed => 6,
        .solid => 7,
        .double => 8,
    };
}

/// Offer one border to an edge (§17.6.2.1 conflict resolution). Earlier
/// offers win ties (the cell further left / higher up).
fn offer(edge: *Edge, width: Unit, style: types.BorderStyle, origin_rank: u8, color: math.Color) void {
    if (style == .hidden) {
        edge.hidden = true;
        return;
    }
    const w: Unit = if (style == .none) 0 else width;
    const rank = styleRank(style);
    if (edge.set) {
        if (w < edge.width) return;
        if (w == edge.width) {
            if (rank < edge.style_rank) return;
            if (rank == edge.style_rank and origin_rank <= edge.origin_rank) return;
        }
    }
    edge.* = .{ .width = w, .style_rank = rank, .origin_rank = origin_rank, .color = color, .hidden = edge.hidden, .set = true };
}

fn edgeWidth(e: Edge) Unit {
    return if (e.hidden) 0 else e.width;
}

const Sides = struct {
    widths: [4]Unit,
    styles: [4]types.BorderStyle,
    colors: [4]math.Color,
};

/// An element's own borders: widths as laid out before collapsing, styles
/// and colors from its committed computed values.
fn ownSides(layout: *Layout, node: NodeId, widths: [4]Unit) Sides {
    const computer = &layout.computer;
    var sides: Sides = .{ .widths = widths, .styles = .{ .none, .none, .none, .none }, .colors = .{ .transparent, .transparent, .transparent, .transparent } };
    if (computer.committedValue(.box_gen, .border_styles, node)) |bs| sides.styles = .{ bs.left, bs.right, bs.top, bs.bottom };
    const color_value = computer.committedValue(.box_gen, .color, node);
    const current: math.Color = if (color_value) |c| solve.colorProperty(c)[1] else .{ .r = 0, .g = 0, .b = 0, .a = 255 };
    if (computer.committedValue(.box_gen, .border_colors, node)) |bc| {
        const used = solve.borderColors(bc, current);
        sides.colors = .{ used.left, used.right, used.top, used.bottom };
    }
    return sides;
}

/// Resolve the collapsed edges of table `t` and give each cell's box half
/// of each of its edges (start/top halves round down, end/bottom halves
/// take the rest). Records the table's outer halves in `t.outer`.
fn prepareCollapsed(layout: *Layout, subtree: Subtree.View, t: *Table) void {
    const allocator = layout.allocator;
    var order: std.ArrayListUnmanaged(u32) = .{};
    defer order.deinit(allocator);
    var group_order: std.ArrayListUnmanaged(u32) = .{};
    defer group_order.deinit(allocator);
    orderRows(allocator, t, &order, &group_order) catch return;
    const ncols = assignSlots(allocator, t, group_order.items) catch return;
    const nrows: u32 = @intCast(order.items.len);
    if (ncols == 0 or nrows == 0) {
        t.outer = .{ @divFloor(t.own_borders[0], 2), @divFloor(t.own_borders[1], 2), @divFloor(t.own_borders[2], 2), @divFloor(t.own_borders[3], 2) };
        return;
    }
    // Vertical edges: (nrows) x (ncols + 1); horizontal: (nrows + 1) x ncols.
    const v = allocator.alloc(Edge, nrows * (ncols +| 1)) catch return;
    defer allocator.free(v);
    const h = allocator.alloc(Edge, (nrows +| 1) * ncols) catch return;
    defer allocator.free(h);
    @memset(v, .{});
    @memset(h, .{});
    const V = struct {
        fn at(edges: []Edge, n: u32, r: u32, c: u32) *Edge {
            return &edges[r * (n +| 1) +| c];
        }
    };
    const H = struct {
        fn at(edges: []Edge, n: u32, r: u32, c: u32) *Edge {
            return &edges[r * n +| c];
        }
    };

    // Cells first (origin rank 4), in row-major order so earlier cells win
    // ties, then the table (origin rank 0).
    for (t.cells.items) |*cell| {
        if (cell.own_borders == null) {
            const b = subtree.items(.borders)[cell.block];
            cell.own_borders = .{ b.left, b.right, b.top, b.bottom };
        }
        const sides = ownSides(layout, cell.node, cell.own_borders.?);
        const r0 = cell.row;
        const r1 = @min(nrows, cell.row +| cell.span_rows);
        const c0 = cell.col;
        const c1 = @min(ncols, cell.col +| cell.colspan);
        var r = r0;
        while (r < r1) : (r +|= 1) {
            offer(V.at(v, ncols, r, c0), sides.widths[0], sides.styles[0], 4, sides.colors[0]);
            offer(V.at(v, ncols, r, c1), sides.widths[1], sides.styles[1], 4, sides.colors[1]);
        }
        var c = c0;
        while (c < c1) : (c +|= 1) {
            offer(H.at(h, ncols, r0, c), sides.widths[2], sides.styles[2], 4, sides.colors[2]);
            offer(H.at(h, ncols, r1, c), sides.widths[3], sides.styles[3], 4, sides.colors[3]);
        }
    }
    const table_sides = ownSides(layout, t.node, t.own_borders);
    for (0..nrows) |r| {
        offer(V.at(v, ncols, @intCast(r), 0), table_sides.widths[0], table_sides.styles[0], 0, table_sides.colors[0]);
        offer(V.at(v, ncols, @intCast(r), ncols), table_sides.widths[1], table_sides.styles[1], 0, table_sides.colors[1]);
    }
    for (0..ncols) |c| {
        offer(H.at(h, ncols, 0, @intCast(c)), table_sides.widths[2], table_sides.styles[2], 0, table_sides.colors[2]);
        offer(H.at(h, ncols, nrows, @intCast(c)), table_sides.widths[3], table_sides.styles[3], 0, table_sides.colors[3]);
    }

    // Cells: half edges (widest segment of a spanning side).
    for (t.cells.items) |cell| {
        const r0 = cell.row;
        const r1 = @min(nrows, cell.row +| cell.span_rows);
        const c0 = cell.col;
        const c1 = @min(ncols, cell.col +| cell.colspan);
        var widths = [4]Unit{ 0, 0, 0, 0 };
        var colors = [4]math.Color{ .transparent, .transparent, .transparent, .transparent };
        var r = r0;
        while (r < r1) : (r +|= 1) {
            const left = V.at(v, ncols, r, c0).*;
            const right = V.at(v, ncols, r, c1).*;
            if (r == r0 or edgeWidth(left) > widths[0] * 2) colors[0] = left.color;
            if (r == r0 or edgeWidth(right) > widths[1] * 2) colors[1] = right.color;
            // A cell is on the end side of its left edge: it takes the
            // rounded-down half; the cell or table before it the rest.
            widths[0] = @max(widths[0], @divFloor(edgeWidth(left), 2));
            widths[1] = @max(widths[1], edgeWidth(right) -| @divFloor(edgeWidth(right), 2));
        }
        var c = c0;
        while (c < c1) : (c +|= 1) {
            const top = H.at(h, ncols, r0, c).*;
            const bottom = H.at(h, ncols, r1, c).*;
            if (c == c0) {
                colors[2] = top.color;
                colors[3] = bottom.color;
            }
            widths[2] = @max(widths[2], @divFloor(edgeWidth(top), 2));
            widths[3] = @max(widths[3], edgeWidth(bottom) -| @divFloor(edgeWidth(bottom), 2));
        }
        setCellBorders(subtree, cell.block, widths);
        subtree.items(.border_colors)[cell.block] = .{ .left = colors[0], .right = colors[1], .top = colors[2], .bottom = colors[3] };
        subtree.items(.collapsed_borders)[cell.block] = true;
        layout.box_tree.ptr.has_collapsed_borders = true;
    }

    // The table's box: outer halves — the part of each outer edge outside
    // the cells (the rounded-up half), widest along each side.
    var outer = [4]Unit{ 0, 0, 0, 0 };
    var outer_colors = [4]math.Color{ .transparent, .transparent, .transparent, .transparent };
    for (0..nrows) |r| {
        const left = V.at(v, ncols, @intCast(r), 0).*;
        const right = V.at(v, ncols, @intCast(r), ncols).*;
        const lw = edgeWidth(left) -| @divFloor(edgeWidth(left), 2);
        const rw = @divFloor(edgeWidth(right), 2);
        if (r == 0 or lw > outer[0]) outer_colors[0] = left.color;
        if (r == 0 or rw > outer[1]) outer_colors[1] = right.color;
        outer[0] = @max(outer[0], lw);
        outer[1] = @max(outer[1], rw);
    }
    for (0..ncols) |c| {
        const top = H.at(h, ncols, 0, @intCast(c)).*;
        const bottom = H.at(h, ncols, nrows, @intCast(c)).*;
        const tw = edgeWidth(top) -| @divFloor(edgeWidth(top), 2);
        const bw = @divFloor(edgeWidth(bottom), 2);
        if (c == 0 or tw > outer[2]) outer_colors[2] = top.color;
        if (c == 0 or bw > outer[3]) outer_colors[3] = bottom.color;
        outer[2] = @max(outer[2], tw);
        outer[3] = @max(outer[3], bw);
    }
    t.outer = outer;
    t.outer_colors = outer_colors;
}

/// Replace a laid-out block's border widths, keeping its padding and
/// content size.
fn setCellBorders(subtree: Subtree.View, index: Subtree.Size, widths: [4]Unit) void {
    const bo = &subtree.items(.box_offsets)[index];
    const borders = &subtree.items(.borders)[index];
    const pad_left = bo.content_pos.x -| borders.left;
    const pad_top = bo.content_pos.y -| borders.top;
    const pad_right = bo.border_size.w -| bo.content_size.w -| bo.content_pos.x -| borders.right;
    const pad_bottom = bo.border_size.h -| bo.content_size.h -| bo.content_pos.y -| borders.bottom;
    borders.* = .{ .left = widths[0], .right = widths[1], .top = widths[2], .bottom = widths[3] };
    bo.content_pos = .{ .x = widths[0] +| pad_left, .y = widths[2] +| pad_top };
    bo.border_size = .{
        .w = widths[0] +| pad_left +| bo.content_size.w +| pad_right +| widths[1],
        .h = widths[2] +| pad_top +| bo.content_size.h +| pad_bottom +| widths[3],
    };
}

/// After the table's own cosmetic values are written: in the collapsing
/// model its outer half edges take the resolved edge colors.
pub fn afterTableCosmetic(box_gen: *BoxGen, subtree: Subtree.View, subtree_id: Subtree.Id, index: Subtree.Size) void {
    const t = box_gen.table_context.finished.get(.{ .subtree_id = subtree_id, .block = index }) orelse return;
    subtree.items(.caption_extents)[index] = t.caption_extents;
    if (!t.collapse) return;
    subtree.items(.border_colors)[index] = .{ .left = t.outer_colors[0], .right = t.outer_colors[1], .top = t.outer_colors[2], .bottom = t.outer_colors[3] };
    subtree.items(.collapsed_borders)[index] = true;
    box_gen.getLayout().box_tree.ptr.has_collapsed_borders = true;
}
