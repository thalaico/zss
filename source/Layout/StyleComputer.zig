const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ArrayListUnmanaged = std.ArrayListUnmanaged;

const zss = @import("../zss.zig");
const CascadeStorage = zss.cascade.Database.Storage;
const Environment = zss.Environment;
const NodeId = Environment.NodeId;
const Stack = zss.Stack;
const selectors = zss.selectors;
const Fonts = zss.Fonts;
const types = zss.values.types;

const groups = zss.values.groups;
const SpecifiedValues = groups.Tag.SpecifiedValues;
const ComputedValues = groups.Tag.ComputedValues;

const solve = @import("./solve.zig");
const form_controls = @import("./form_controls.zig");

/// `StageData.current_entry`: the current node keeps no entry in the table
/// (a text node, whose computed values are transient).
const no_entry = std.math.maxInt(u32);

const StyleComputer = @This();

pub const Stage = enum {
    box_gen,

    fn ComputedValues(comptime stage: Stage) type {
        return switch (stage) {
            .box_gen => BoxGenComputedValues,
        };
    }
};

/// The computed values (CSS-CASCADE-4§4.4) of every property group for one
/// element, as filled in during box generation. A group is `null` when the
/// layout pass did not compute it for this element.
pub const NodeComputedValues = BoxGenComputedValues;

/// The per-element computed values retained after layout. `entries` holds
/// one entry per node that has computed values (elements and pseudo-elements,
/// in the order they were first computed); `index` maps a node value to its
/// entry (`none`: no computed values - text nodes, and the values past the
/// document a table reserves for future nodes). A node-indexed table of full
/// entries cost every Lexbor node a slot (~2.5 KB each, text nodes included);
/// this keeps 4 bytes a node for the slots and the entry bytes for the
/// ~2300 elements of a page. Slices inside the values (multi-value groups
/// such as `background`) point into the `Environment`'s cascade storage, so
/// the table is only valid while that `Environment` is alive.
pub const ComputedStyles = struct {
    entries: []NodeComputedValues = &.{},
    index: []u32 = &.{},

    pub const empty: ComputedStyles = .{};
    pub const none: u32 = std.math.maxInt(u32);

    pub fn deinit(cs: *ComputedStyles, allocator: Allocator) void {
        allocator.free(cs.entries);
        allocator.free(cs.index);
        cs.* = .empty;
    }

    /// The stored entry of `value` (mutable), for a caller that restores one
    /// it saved (`PageLayout.dropStyleOnly`).
    pub fn entryOf(cs: *ComputedStyles, value: u32) ?*NodeComputedValues {
        if (value >= cs.index.len) return null;
        const e = cs.index[value];
        if (e == none) return null;
        return &cs.entries[e];
    }

    /// The computed values for `node`, or `null` if layout never computed
    /// styles for it. Every element that box generation visits is covered —
    /// including `display: none` elements themselves — but the descendants of
    /// a `display: none` element are not visited and so have no entry. Text
    /// nodes have no entry (computed values belong to elements).
    pub fn get(cs: *const ComputedStyles, node: NodeId) ?*const NodeComputedValues {
        const index = node.value;
        if (index >= cs.index.len) return null;
        const e = cs.index[index];
        if (e == none) return null;
        const values = &cs.entries[e];
        if (values.box_style == null) return null;
        return values;
    }
};

const BoxGenComputedValues = struct {
    box_style: ?ComputedValues(.box_style) = null,
    content_width: ?ComputedValues(.content_width) = null,
    horizontal_edges: ?ComputedValues(.horizontal_edges) = null,
    content_height: ?ComputedValues(.content_height) = null,
    vertical_edges: ?ComputedValues(.vertical_edges) = null,
    border_styles: ?ComputedValues(.border_styles) = null,
    insets: ?ComputedValues(.insets) = null,
    z_index: ?ComputedValues(.z_index) = null,
    font: ?ComputedValues(.font) = null,
    grid_template: ?ComputedValues(.grid_template) = null,
    generated_content: ?ComputedValues(.generated_content) = null,
    transform: ?ComputedValues(.transform) = null,
    box_shadow: ?ComputedValues(.box_shadow) = null,
    /// CSS Lists 3 §4 (read by `counters.zig` and getComputedStyle).
    counters: ?ComputedValues(.counters) = null,
    /// SVG 2 §13 (read by the SVG painter and getComputedStyle).
    svg_paint: ?ComputedValues(.svg_paint) = null,
    /// CSS Text Decoration 3 §2 (read by the painter and getComputedStyle).
    text_decoration: ?ComputedValues(.text_decoration) = null,
    /// CSS UI 4 §5 (read by the painter and getComputedStyle).
    outline: ?ComputedValues(.outline) = null,
    /// CSS Multi-column 1 / CSS Fragmentation 3 (read by getComputedStyle).
    multicol: ?ComputedValues(.multicol) = null,
    text_shadow: ?ComputedValues(.text_shadow) = null,
    // Cosmetic groups (merged from CosmeticComputedValues to avoid second pass)
    border_colors: ?ComputedValues(.border_colors) = null,
    border_radii: ?ComputedValues(.border_radii) = null,
    background_color: ?ComputedValues(.background_color) = null,
    background_clip: ?ComputedValues(.background_clip) = null,
    background: ?ComputedValues(.background) = null,
    color: ?ComputedValues(.color) = null,
    opacity: ?ComputedValues(.opacity) = null,
    /// CSS Masking 1 §7 (read by the painter, `paint_order` and getComputedStyle).
    mask: ?ComputedValues(.mask) = null,
    /// CSS Images 3 §5.5, §5.6 (read by the painter and getComputedStyle).
    object: ?ComputedValues(.object) = null,
    /// SVG 2 Pservers §6.4 (read by the SVG writer and getComputedStyle).
    svg_stop: ?ComputedValues(.svg_stop) = null,
    clip_path: ?ComputedValues(.clip_path) = null,
    /// CSS Filter Effects 1 §5 (read by the painter, `paint_order`, box generation and
    /// getComputedStyle).
    filter: ?ComputedValues(.filter) = null,
};

const Current = struct {
    node: NodeId,
    cascaded_values: *const CascadeStorage,
};

env: *const Environment,
/// For the font metrics of `ex`, `ch`, `cap`, `ic`, `lh` (`fontBasis`); none: they are 0.
fonts: ?*const Fonts = null,
current: Current,
allocator: Allocator,
active_stage: Stage = undefined,
box_gen_stage: StageData(.box_gen) = .{},

fn StageData(comptime stage: Stage) type {
    return struct {
        /// As `ComputedStyles.entries`: dense, grown by append.
        entries: ArrayListUnmanaged(stage.ComputedValues()) = .empty,
        /// As `ComputedStyles.index`: node value -> entry (`ComputedStyles.none`).
        /// Grown to cover every node value a layout visits (pseudo-element
        /// values go past the document's count).
        index: []u32 = &.{},
        current_computed: stage.ComputedValues() = undefined,
        /// The node value and the entry of `current_computed`.
        current_index: u32 = 0,
        current_entry: u32 = 0,
        /// The nodes this layout has visited: their entries were reset on
        /// the first visit (`setCurrentNode`).
        visited: std.DynamicBitSetUnmanaged = .{},
        /// The entry the current node had before its first visit reset it
        /// (`keepCurrentNode` puts it back).
        saved: stage.ComputedValues() = undefined,
        /// A retained table (`adoptTable`): entries not reset are still
        /// valid, and `completeTable` leaves the unvisited ones alone.
        /// Indexed by node value; values past its end count as blocked.
        blocked: ?[]const bool = null,

        fn entryAt(s: *const @This(), value: usize) ?u32 {
            if (value >= s.index.len) return null;
            const e = s.index[value];
            return if (e == ComputedStyles.none) null else e;
        }

        /// The entry of `value`, appended when it has none. The entries grow in
        /// fixed chunks: the c_allocator never gives spare capacity back (its
        /// resize accepts a shrink without freeing), so a 1.5x growth step
        /// would stay resident; a chunk wastes at most 255 entries and costs
        /// one copy per 256 new ones.
        fn ensureEntry(s: *@This(), allocator: Allocator, value: usize) !u32 {
            if (s.entryAt(value)) |e| return e;
            if (s.entries.items.len == s.entries.capacity) {
                const want = std.mem.alignForward(usize, s.entries.items.len + 1, 256);
                try s.entries.ensureTotalCapacityPrecise(allocator, want);
            }
            try s.entries.append(allocator, .{});
            const e: u32 = @intCast(s.entries.items.len - 1);
            s.index[value] = e;
            return e;
        }

        /// Make `index` cover `value` (the node value), filling new slots with none.
        fn ensureIndex(s: *@This(), allocator: Allocator, value: u32) !void {
            if (value < s.index.len) return;
            const old_len = s.index.len;
            const new_len = @max(@as(usize, value) + 1, old_len + old_len / 4);
            s.index = try allocator.realloc(s.index, new_len);
            @memset(s.index[old_len..], ComputedStyles.none);
        }

        /// The current-node state, for computing another element's values
        /// in the middle of the current one's (`Layout.commitContents`).
        pub const SavedCurrent = struct {
            computed: stage.ComputedValues(),
            index: u32,
            entry: u32,
            saved: stage.ComputedValues(),
        };

        pub fn saveCurrent(s: *const @This()) SavedCurrent {
            return .{ .computed = s.current_computed, .index = s.current_index, .entry = s.current_entry, .saved = s.saved };
        }

        pub fn restoreCurrent(s: *@This(), c: SavedCurrent) void {
            s.current_computed = c.computed;
            s.current_index = c.index;
            s.current_entry = c.entry;
            s.saved = c.saved;
        }
    };
}

pub fn init(env: *const Environment, allocator: Allocator) StyleComputer {
    // The fonts of this layout may not be those of the last (a web font arrived).
    if (env.calc.metrics_store) |store| store.startLayout();
    return .{
        .env = env,
        .allocator = allocator,
        .current = undefined,
    };
}

pub fn deinit(self: *StyleComputer) void {
    self.box_gen_stage.visited.deinit(self.allocator);
}

fn stagePtr(sc: *StyleComputer, comptime stage: Stage) *StageData(stage) {
    return switch (stage) {
        .box_gen => &sc.box_gen_stage,
    };
}

/// Read-only view of a stage's data. A pointer, not a copy: StageData
/// carries `current_computed` (every computed-value group, ~1 KB), and the
/// by-value version was copied on every inherited-value lookup — 10% of a
/// 3000-row table's layout time.
fn stageConst(sc: *const StyleComputer, comptime stage: Stage) *const StageData(stage) {
    return switch (stage) {
        .box_gen => &sc.box_gen_stage,
    };
}

/// Allocate the per-node index for `stage` with `allocator` — the allocator
/// that will own the table once `takeStage` hands it to the `BoxTree`.
pub fn ensureCapacity(sc: *StyleComputer, comptime stage: Stage, allocator: Allocator, count: u32) !void {
    const s = sc.stagePtr(stage);
    // The index is a quarter longer than the document: pseudo-element values
    // (::before / ::after / ::marker and their text runs) go past the
    // document's node count, and the incremental layouts after DOM insertions
    // grow into it rather than copying it (`adoptTable`). Entries are
    // allocated as they are computed: a text node costs its 4-byte index slot
    // only, not a full entry.
    const len = count + count / 4;
    s.index = try allocator.alloc(u32, len);
    @memset(s.index, ComputedStyles.none);
    s.entries = .empty;
    try s.visited.resize(sc.allocator, count, false);
    s.visited.unsetAll();
    s.blocked = null;
}

/// Start the stage from the table a previous layout of the same document
/// left (`ComputedStyles`), grown to `count` nodes. The entries of the
/// `blocked` nodes — those whose computed values may have changed — are
/// reset; the others are kept as they are for the nodes layout does not
/// visit again (`Layout/reuse.zig`). Takes ownership of `previous`, which
/// must have been allocated with `allocator`.
pub fn adoptTable(sc: *StyleComputer, comptime stage: Stage, allocator: Allocator, previous: *ComputedStyles, count: u32, blocked: []const bool) !void {
    comptime assert(stage == .box_gen);
    const s = sc.stagePtr(stage);
    s.entries = .{ .items = previous.entries, .capacity = previous.entries.len };
    previous.entries = &.{};
    s.index = previous.index;
    previous.index = &.{};
    // The table may be longer than the document (values past the node count
    // are pseudo-elements'); it grows by a quarter at a time, as mutations
    // add nodes a few at a time and each growth copies the index only.
    if (s.index.len < count) {
        const old_len = s.index.len;
        const new_len = @max(count, old_len + old_len / 4);
        s.index = try allocator.realloc(s.index, new_len);
        @memset(s.index[old_len..], ComputedStyles.none);
    }
    for (0..@min(count, s.index.len)) |value| {
        if (value >= blocked.len or blocked[value]) {
            if (s.entryAt(value)) |e| s.entries.items[e] = .{};
        }
    }
    try s.visited.resize(sc.allocator, count, false);
    s.visited.unsetAll();
    s.blocked = blocked;
}

/// Recompute the groups that do not affect layout (`color`, backgrounds,
/// border colors) of an element whose table entry is otherwise current —
/// one whose boxes a layout took over while only those changed
/// (`Layout/reuse.zig` repaint). Its parent's entry must be current.
pub fn refreshPaintValues(sc: *StyleComputer, comptime stage: Stage, node: NodeId) void {
    const s = sc.stagePtr(stage);
    if (sc.env.getNodeProperty(.category, node) != .element) return;
    const entry = &s.entries.items[s.entryAt(node.value) orelse return];
    if (entry.box_style == null) return;
    const cascaded: *const CascadeStorage = sc.env.cascade_db.getStorage(node) orelse &.{};
    entry.color = sc.getSpecifiedValueForElement(stage, .color, node, cascaded);
    entry.border_colors = sc.getSpecifiedValueForElement(stage, .border_colors, node, cascaded);
    entry.background_color = sc.getSpecifiedValueForElement(stage, .background_color, node, cascaded);
    entry.background_clip = sc.getSpecifiedValueForElement(stage, .background_clip, node, cascaded);
    entry.background = sc.getSpecifiedValueForElement(stage, .background, node, cascaded);
    entry.opacity = sc.getSpecifiedValueForElement(stage, .opacity, node, cascaded);
    entry.z_index = sc.getSpecifiedValueForElement(stage, .z_index, node, cascaded);
    entry.mask = sc.getSpecifiedValueForElement(stage, .mask, node, cascaded);
    entry.object = sc.getSpecifiedValueForElement(stage, .object, node, cascaded);
    entry.svg_stop = sc.getSpecifiedValueForElement(stage, .svg_stop, node, cascaded);
    entry.clip_path = computeClipPath(sc.getSpecifiedValueForElement(stage, .clip_path, node, cascaded), sc.fontBasisForNode(stage, node));
    const filter = sc.getSpecifiedValueForElement(stage, .filter, node, cascaded);
    entry.filter = computeFilter(filter, sc.filterBasis(stage, node, entry.font, filter.filter));
    const font_px: f32 = if (entry.font) |f| f.font_size.px_val() else 16;
    const box_shadow = sc.getSpecifiedValueForElement(stage, .box_shadow, node, cascaded);
    entry.box_shadow = computeBoxShadow(box_shadow, sc.shadowBasis(stage, node, entry.font, box_shadow.box_shadow));
    entry.transform = computeTransform(sc.getSpecifiedValueForElement(stage, .transform, node, cascaded), if (entry.font) |f| sc.fontBasisOf(stage, node, f) else .of(16, rootFontSizePx(stage, sc, node)));
    entry.svg_paint = computeSvgPaint(sc.getSpecifiedValueForElement(stage, .svg_paint, node, cascaded), font_px, rootFontSizePx(stage, sc, node));
    entry.text_decoration = computeTextDecoration(sc.getSpecifiedValueForElement(stage, .text_decoration, node, cascaded), .of(font_px, rootFontSizePx(stage, sc, node)));
    entry.outline = computeOutline(sc.env, sc.getSpecifiedValueForElement(stage, .outline, node, cascaded), .of(font_px, rootFontSizePx(stage, sc, node)));
    const text_shadow = sc.getSpecifiedValueForElement(stage, .text_shadow, node, cascaded);
    entry.text_shadow = computeTextShadow(text_shadow, sc.shadowBasis(stage, node, entry.font, text_shadow.text_shadow));
}

/// Whether this layout visited `node` (generated its boxes, or computed its
/// values) rather than keeping its previous entry.
pub fn visitedNode(sc: *const StyleComputer, comptime stage: Stage, node: NodeId) bool {
    const s = sc.stageConst(stage);
    return node.value < s.visited.bit_length and s.visited.isSet(node.value);
}

/// The current node's boxes were taken over from the previous layout
/// (`Layout/reuse.zig`): restore its entry from before this layout's visit,
/// and treat it as not visited (its table entry is complete).
pub fn keepCurrentNode(sc: *StyleComputer, comptime stage: Stage) void {
    const s = sc.stagePtr(stage);
    if (s.current_entry == no_entry) return;
    s.entries.items[s.current_entry] = s.saved;
    s.visited.unset(s.current_index);
}

pub fn deinitStage(sc: *StyleComputer, comptime stage: Stage, allocator: Allocator) void {
    const s = sc.stagePtr(stage);
    s.entries.deinit(allocator);
    if (s.index.len > 0) allocator.free(s.index);
    s.index = &.{};
}

/// Move the box-generation stage's table out of the computer so it
/// outlives layout. The caller (`Layout.run`) stores it on the `BoxTree`.
pub fn takeStage(sc: *StyleComputer, comptime stage: Stage) ComputedStyles {
    comptime assert(stage == .box_gen);
    const s = sc.stagePtr(stage);
    const entries = s.entries.items;
    s.entries = .empty;
    const index = s.index;
    s.index = &.{};
    return .{ .entries = entries, .index = index };
}

/// Stage whichever of the inherited/cosmetic groups of the current element
/// (font with its font-size resolved to px, color, borders, background,
/// opacity) are not staged yet, without committing. Mirrors what the
/// flow/inline paths stage before they commit a box, for elements that
/// generate no box but still have computed values. Groups a layout path
/// already staged are left alone — absolute leaf blocks, for instance, commit
/// their cosmetic groups without ever committing `box_style`.
pub fn stageCosmeticValues(sc: *StyleComputer, comptime stage: Stage) void {
    const cur = &sc.stagePtr(stage).current_computed;
    if (cur.font == null) {
        cur.font = sc.computedFont(stage);
    }
    if (cur.color == null) cur.color = sc.getSpecifiedValue(stage, .color);
    if (cur.border_colors == null) cur.border_colors = sc.getSpecifiedValue(stage, .border_colors);
    if (cur.border_radii == null) cur.border_radii = sc.computedBorderRadii(stage);
    if (cur.background_color == null) cur.background_color = sc.getSpecifiedValue(stage, .background_color);
    if (cur.background_clip == null) cur.background_clip = sc.getSpecifiedValue(stage, .background_clip);
    if (cur.background == null) cur.background = sc.getSpecifiedValue(stage, .background);
    if (cur.opacity == null) cur.opacity = sc.getSpecifiedValue(stage, .opacity);
    if (cur.counters == null) cur.counters = sc.getSpecifiedValue(stage, .counters);
    if (cur.svg_paint == null) cur.svg_paint = computeSvgPaint(sc.getSpecifiedValue(stage, .svg_paint), cur.font.?.font_size.px_val(), rootFontSizePx(stage, sc, sc.current.node));
    if (cur.text_decoration == null) cur.text_decoration = computeTextDecoration(sc.getSpecifiedValue(stage, .text_decoration), .of(cur.font.?.font_size.px_val(), rootFontSizePx(stage, sc, sc.current.node)));
    // With the font's metrics (`ex`, `ch`, ...), as `completeComputedValues`: the
    // computed width is an absolute length whether the element has a box or not.
    if (cur.outline == null) cur.outline = computeOutline(sc.env, sc.getSpecifiedValue(stage, .outline), sc.fontBasis(stage));
    if (cur.multicol == null) cur.multicol = computeMulticol(sc.env, sc.getSpecifiedValue(stage, .multicol), sc.fontBasis(stage));
    if (cur.text_shadow == null) {
        const specified = sc.getSpecifiedValue(stage, .text_shadow);
        cur.text_shadow = if (specified.text_shadow == .none)
            specified
        else
            computeTextShadow(specified, sc.shadowBasis(stage, sc.current.node, cur.font.?, specified.text_shadow));
    }
    if (cur.box_shadow == null) {
        const specified = sc.getSpecifiedValue(stage, .box_shadow);
        cur.box_shadow = if (specified.box_shadow == .none)
            specified
        else
            computeBoxShadow(specified, sc.shadowBasis(stage, sc.current.node, cur.font.?, specified.box_shadow));
    }
    // Box generation reads it (a transformed box is a containing block for all
    // its descendants, CSS Transforms 1 §2).
    if (cur.transform == null) {
        const specified = sc.getSpecifiedValue(stage, .transform);
        // Almost every element has the initial values: no root font size to find.
        cur.transform = if (zss.values.transform.isInitial(specified))
            specified
        else
            computeTransform(specified, sc.fontBasisOf(stage, sc.current.node, cur.font.?));
    }
}

pub fn setCurrentNode(sc: *StyleComputer, comptime stage: Stage, node: NodeId) !void {
    const cascaded_values: *const CascadeStorage = switch (sc.env.getNodeProperty(.category, node)) {
        .element => sc.env.cascade_db.getStorage(node) orelse &.{},
        .text => undefined,
    };
    sc.current = .{
        .node = node,
        .cascaded_values = cascaded_values,
    };

    const index: u32 = @intCast(node.value);
    const s = sc.stagePtr(stage);
    s.current_index = index;
    // Only elements keep computed values in the table: a text node's are
    // transient (nothing reads them back after its visit; `InheritedValue`
    // reads its parent's entry). Creating one would cost a full entry per
    // text node - the slots this table no longer has.
    if (sc.env.getNodeProperty(.category, node) != .element) {
        s.current_entry = no_entry;
        s.current_computed = .{};
        return;
    }
    try s.ensureIndex(sc.allocator, index);
    if (s.visited.isSet(index)) {
        s.current_entry = s.index[index];
        s.current_computed = s.entries.items[s.current_entry];
    } else {
        // First visit in this layout: start from no computed values, as a
        // fresh table would (a retained table holds the previous layout's).
        s.visited.set(index);
        if (s.entryAt(index)) |e| {
            s.current_entry = e;
            if (s.blocked != null) {
                s.saved = s.entries.items[e];
                s.entries.items[e] = .{};
            }
        } else {
            // No entry yet: append one. (`ensureEntry` may move the entries;
            // no pointer into them is held across this call.)
            s.current_entry = s.ensureEntry(sc.allocator, index) catch |err| {
                s.visited.unset(index);
                return err;
            };
        }
        s.current_computed = .{};
    }
}

pub fn commitNode(sc: *StyleComputer, comptime stage: Stage) void {
    const s = sc.stagePtr(stage);
    if (s.current_entry == no_entry) return;
    s.entries.items[s.current_entry] = s.current_computed;
}

/// Fill in the groups layout itself never stages (it reads their specified
/// values on the fly), so the retained table holds the full computed value
/// set for the current element. Computed values of lengths have `em`
/// resolved against the element's own font-size (CSS-VALUES-4 §6.1.2);
/// percentages and `auto` stay as declared (CSS-CASCADE-4 §4.4). Runs after
/// box generation — layout stages some of these groups itself (inline boxes
/// set `horizontal_edges` after their first commit), and `setComputedValue`
/// requires each group to be set once.
fn completeComputedValues(sc: *StyleComputer, comptime stage: Stage) void {
    const cur = &sc.stagePtr(stage).current_computed;
    const basis = sc.fontBasis(stage);
    const font_px = basis.font_size;
    const root_px = basis.root_font_size;

    inline for (.{ .content_width, .content_height, .horizontal_edges, .vertical_edges, .insets }) |group| {
        if (@field(cur, @tagName(group)) == null) {
            @field(cur, @tagName(group)) = resolveEmLengths(sc.env, group, sc.getSpecifiedValue(stage, group), basis);
        }
    }
    if (cur.z_index == null) cur.z_index = sc.getSpecifiedValue(stage, .z_index);
    if (cur.border_styles == null) cur.border_styles = sc.getSpecifiedValue(stage, .border_styles);
    // The grid properties keep their font-relative lengths (a track list is shared
    // by the elements that declare it): who reads them resolves `em` / `rem`.
    if (cur.grid_template == null) cur.grid_template = sc.getSpecifiedValue(stage, .grid_template);
    if (cur.transform == null) cur.transform = computeTransform(sc.getSpecifiedValue(stage, .transform), basis);
    if (cur.counters == null) cur.counters = sc.getSpecifiedValue(stage, .counters);
    // The layers keep `em` / `rem` and math functions: the painter resolves them
    // against the element's font (as a background's are, `solve.backgroundImage`).
    if (cur.mask == null) cur.mask = sc.getSpecifiedValue(stage, .mask);
    // As a mask's position, the object position is resolved by the painter.
    if (cur.object == null) cur.object = sc.getSpecifiedValue(stage, .object);
    if (cur.svg_stop == null) cur.svg_stop = sc.getSpecifiedValue(stage, .svg_stop);
    if (cur.clip_path == null) cur.clip_path = computeClipPath(sc.getSpecifiedValue(stage, .clip_path), basis);
    if (cur.filter == null) cur.filter = computeFilter(sc.getSpecifiedValue(stage, .filter), basis);
    if (cur.box_shadow == null) cur.box_shadow = computeBoxShadow(sc.getSpecifiedValue(stage, .box_shadow), basis);
    if (cur.svg_paint == null) cur.svg_paint = computeSvgPaint(sc.getSpecifiedValue(stage, .svg_paint), font_px, root_px);
    if (cur.text_decoration == null) cur.text_decoration = computeTextDecoration(sc.getSpecifiedValue(stage, .text_decoration), .of(font_px, root_px));
    if (cur.outline == null) cur.outline = computeOutline(sc.env, sc.getSpecifiedValue(stage, .outline), basis);
    if (cur.multicol == null) cur.multicol = computeMulticol(sc.env, sc.getSpecifiedValue(stage, .multicol), basis);
    if (cur.text_shadow == null) cur.text_shadow = computeTextShadow(sc.getSpecifiedValue(stage, .text_shadow), basis);
}

/// CSS UI 4 §5.2 / §5.4: the width an absolute length snapped as a border width (Chromium
/// measured: 2.7px is 2px), zero when the style is `none`; the offset in px.
pub fn computeOutline(env: *const zss.Environment, specified: SpecifiedValues(.outline), basis: zss.values.types.FontBasis) ComputedValues(.outline) {
    var v = specified;
    const px: f32 = switch (solve.resolveBorderWidth(env, v.width, basis)) {
        .px => |p| solve.snapBorderWidth(p),
        .thin => 1,
        .medium => 3,
        .thick => 5,
        .em, .rem, .calc => unreachable,
    };
    v.width = .{ .px = if (v.style == .none) 0 else px };
    v.offset = v.offset.resolveEm(basis);
    return v;
}

/// CSS Multi-column 1 §3.1, §4.3: `column-width` an absolute length, a math function
/// included (it takes no percentage), clamped at zero (`<length [0,∞]>`, CSS Values 4
/// §10.12; Chromium: `calc(-5px)` computes to 0px); so `inherit` takes the parent's
/// length, not its tree re-resolved against the child's font; `column-rule-width` an absolute length snapped as a
/// border width, zero when the rule style is `none` or `hidden` (Chromium measured:
/// `column-rule-width: 5px` alone computes to 0px).
pub fn computeMulticol(env: *const zss.Environment, specified: SpecifiedValues(.multicol), basis: zss.values.types.FontBasis) ComputedValues(.multicol) {
    var v = specified;
    v.column_width = switch (v.column_width.resolveEm(basis)) {
        .px => |p| .{ .px = @max(0, p) },
        .calc => |c| .{ .px = @max(0, env.calc.evalCalc(c, null) orelse 0) },
        else => |w| w,
    };
    const px: f32 = switch (solve.resolveBorderWidth(env, v.rule_width, basis)) {
        .px => |p| solve.snapBorderWidth(p),
        .thin => 1,
        .medium => 3,
        .thick => 5,
        .em, .rem, .calc => unreachable,
    };
    v.rule_width = .{ .px = if (v.rule_style == .none or v.rule_style == .hidden) 0 else px };
    return v;
}

/// CSS Text Decoration 4 §2.5: a thickness length computes to px; the color stays
/// as specified (`currentcolor` is resolved where the line is drawn).
pub fn computeTextDecoration(specified: SpecifiedValues(.text_decoration), basis: zss.values.types.FontBasis) ComputedValues(.text_decoration) {
    var v = specified;
    v.thickness = v.thickness.resolveEm(basis);
    return v;
}

/// SVG 2 §13: lengths made absolute (`em` / `rem`; a dash list records the font
/// sizes, as `computeBoxShadow`); percentages stay; paints are as specified.
pub fn computeSvgPaint(specified: SpecifiedValues(.svg_paint), font_px: f32, root_px: f32) ComputedValues(.svg_paint) {
    var v = specified;
    v.stroke_width = v.stroke_width.resolveEm(.of(font_px, root_px));
    v.stroke_dashoffset = v.stroke_dashoffset.resolveEm(.of(font_px, root_px));
    switch (v.stroke_dasharray) {
        .none => {},
        // An inherited list keeps the font sizes of the element that declared it
        // (its computed value); only a list declared here has none yet.
        .list => |*l| if (l.font_size == 0) {
            l.font_size = font_px;
            l.root_font_size = root_px;
        },
    }
    return v;
}

/// CSS Backgrounds 3 §6.1: lengths made absolute. The list is shared by the elements
/// that declare it: its value records the font sizes `em` / `rem` resolve against.
pub fn computeBoxShadow(specified: SpecifiedValues(.box_shadow), basis: types.FontBasis) ComputedValues(.box_shadow) {
    var v = specified;
    switch (v.box_shadow) {
        .none => {},
        .list => |*l| {
            l.font_size = basis.font_size;
            l.root_font_size = basis.root_font_size;
            if (l.metrics == .pending) l.metrics = basis.metrics;
        },
    }
    return v;
}

/// CSS Filter Effects 1 §6.2: lengths made absolute (as `computeBoxShadow`: the list
/// records the font basis); a `drop-shadow()` color stays (`currentcolor` is the
/// element's color where it is read).
pub fn computeFilter(specified: SpecifiedValues(.filter), basis: types.FontBasis) ComputedValues(.filter) {
    var v = specified;
    switch (v.filter) {
        .none => {},
        .list => |*l| {
            l.font_size = basis.font_size;
            l.root_font_size = basis.root_font_size;
            if (l.metrics == .pending) l.metrics = basis.metrics;
        },
    }
    return v;
}

/// What a filter list resolves against (as `shadowBasis`).
fn filterBasis(sc: *const StyleComputer, comptime stage: Stage, node: NodeId, font: ?ComputedValues(.font), filter: types.Filter) types.FontBasis {
    const root_px = rootFontSizePx(stage, sc, node);
    const f = font orelse return .of(16, root_px);
    const pending = switch (filter) {
        .none => false,
        .list => |l| l.metrics == .pending,
    };
    return if (pending) sc.fontBasisOf(stage, node, f) else .of(f.font_size.px_val(), root_px);
}

/// What a shadow list resolves against: the element's metrics record is made only
/// when a length of the list has a font-metric unit (`ex`, `ch`, ...).
fn shadowBasis(sc: *const StyleComputer, comptime stage: Stage, node: NodeId, font: ?ComputedValues(.font), shadow: types.BoxShadow) types.FontBasis {
    const root_px = rootFontSizePx(stage, sc, node);
    const f = font orelse return .of(16, root_px);
    const pending = switch (shadow) {
        .none => false,
        .list => |l| l.metrics == .pending,
    };
    return if (pending) sc.fontBasisOf(stage, node, f) else .of(f.font_size.px_val(), root_px);
}

/// CSS Text Decoration 3 §4: lengths made absolute. The property inherits: an
/// inherited list keeps the font sizes of the element that declared it (its computed
/// value); only a list declared here has none yet (as a dash list, `computeSvgPaint`).
pub fn computeTextShadow(specified: SpecifiedValues(.text_shadow), basis: types.FontBasis) ComputedValues(.text_shadow) {
    var v = specified;
    switch (v.text_shadow) {
        .none => {},
        .list => |*l| if (l.font_size == 0) {
            l.font_size = basis.font_size;
            l.root_font_size = basis.root_font_size;
            if (l.metrics == .pending) l.metrics = basis.metrics;
        },
    }
    return v;
}

/// CSS Transforms 1 §3-§4, 2 §5: lengths made absolute. A transform list is shared by
/// the elements that declare it: its value records the font sizes its `em` / `rem`
/// lengths resolve against.
/// `clip-path`: the shape's `em` / `rem` lengths and math functions resolve against the
/// element's font sizes, recorded in the value (as `computeTransform`).
pub fn computeClipPath(specified: SpecifiedValues(.clip_path), basis: types.FontBasis) ComputedValues(.clip_path) {
    var v = specified;
    switch (v.clip_path) {
        .none, .box => {},
        .shape => |*sh| {
            sh.font_size = basis.font_size;
            sh.root_font_size = basis.root_font_size;
            sh.metrics = basis.metrics;
        },
    }
    return v;
}

pub fn computeTransform(specified: SpecifiedValues(.transform), basis: types.FontBasis) ComputedValues(.transform) {
    var v = specified;
    switch (v.transform) {
        .none => {},
        .list => |*l| {
            l.font_size = basis.font_size;
            l.root_font_size = basis.root_font_size;
            l.metrics = basis.metrics;
        },
    }
    switch (v.translate) {
        .none => {},
        .xyz => |*t| {
            t.x = t.x.resolveEm(basis);
            t.y = t.y.resolveEm(basis);
            t.z = t.z.resolveEm(basis);
        },
    }
    v.origin.x = v.origin.x.resolveEm(basis);
    v.origin.y = v.origin.y.resolveEm(basis);
    v.origin.z = v.origin.z.resolveEm(basis);
    return v;
}

/// Finish the per-element table after box generation (CSS-CASCADE-4 §4.4:
/// every element has computed values for every property, whether or not it
/// generates a box):
/// - elements box generation never visited — the descendants of
///   `display: none` elements — get their box style and cosmetic groups;
/// - every element gets the groups layout reads on the fly without staging
///   (sizes, edges, insets, z-index, border styles).
/// Inheritance resolves through `InheritedValue`, which computes a missing
/// parent on the fly, so node order does not matter.
pub fn completeTable(sc: *StyleComputer, comptime stage: Stage, group: Environment.NodeGroup) !void {
    const s = sc.stagePtr(stage);
    for (0..@min(s.index.len, sc.env.node_count)) |index| {
        // Pseudo-element nodes share the document's node values in a group of their
        // own: completed under the document's group they would have no parent, and
        // their `rem` would take their own font size as the root's.
        const node: NodeId = .{ .group = if (sc.env.pseudo_group) |g| (if (sc.env.pseudo_links.contains(index)) g else group) else group, .value = index };
        // A retained table: an entry layout neither visited nor reset is
        // the previous layout's complete one, still valid.
        if (s.blocked) |blocked| {
            if (!s.visited.isSet(index) and index < blocked.len and !blocked[index]) continue;
        }
        if (sc.env.getNodeProperty(.category, node) != .element) continue;
        try sc.setCurrentNode(stage, node);
        if (s.current_computed.box_style == null) {
            const specified = sc.getSpecifiedValue(stage, .box_style);
            const computed, _ = solve.boxStyle(specified, .not_root, false);
            sc.setComputedValue(stage, .box_style, sc.withBoxStyleMetrics(stage, node, computed));
            sc.stageCosmeticValues(stage);
        }
        sc.completeComputedValues(stage);
        sc.commitNode(stage);
    }
}

/// Box generation's table brought up to date for computed values only (CSS Cascade 4
/// §4.4: computing values does not depend on boxes), without generating boxes: what a
/// style change event compares (CSS Transitions 1 §3, the after-change style).
/// `table` is a complete table of the document (a layout's, or one brought up to date
/// here before); it is changed in place, and `saved` keeps each entry it changes as it
/// was before the first change (the caller puts them back before the next layout, which
/// then starts from the table it would have had).
///
/// Computed again: the elements `restyled` names (by node value; null: every element),
/// the elements without an entry (new to the table), and, in tree order (a parent
/// before its children), the children of every element whose entry changed in what a
/// child computes from (`childrenTakeChange`: an inherited group, `box_style`, or a
/// group a child declares `inherit`) — in the document and in the box tree's view (a
/// `details` element's ::details-content, a table's anonymous wrappers, ::before /
/// ::after / ::marker). An element whose own cascaded values did not change and whose
/// parent's computed values did not change in those computes as before: its values
/// depend on those and on the root's font size (`rem`; when the root's entry changes,
/// every element is computed again), not on the boxes.
/// An element is computed as box generation does (`BoxGen.analyzeNode`, `dispatch`,
/// then `completeTable`): its box style with the root's rule and with blockification
/// under a flex or grid container (the nearest box ancestor through `display:
/// contents`, as `stacks.block_info`), a ::before / ::after whose content computes to
/// none `display: none`; under a `display: none` ancestor or outside the box tree's
/// view (box generation does not visit it) as `completeTable` does. `computed` is set
/// for each element computed again.
///
/// `box_unknown` (one per node value) is set where the boxes of the layout before may
/// not say whether the node has a box now: an element new to the table, one whose
/// `display`, `position` or `content-visibility` changed, one outside the box tree's
/// view. The
/// caller treats a node under such a node (in the box tree's view) as unknown too.
pub fn restyleInPlace(
    env: *const Environment,
    fonts: ?*const Fonts,
    allocator: Allocator,
    table: *ComputedStyles,
    restyled: ?[]const bool,
    saved: *std.AutoArrayHashMapUnmanaged(u32, NodeComputedValues),
    computed: []bool,
    box_unknown: []bool,
) !void {
    const count: usize = env.node_count;
    assert(computed.len >= count and box_unknown.len >= count);
    if (table.index.len < count) {
        // As `adoptTable`: a quarter at a time.
        const old_len = table.index.len;
        table.index = try allocator.realloc(table.index, @max(count, old_len + old_len / 4));
        @memset(table.index[old_len..], ComputedStyles.none);
    }
    var sc = StyleComputer.init(env, allocator);
    sc.fonts = fonts;
    defer sc.deinit();
    sc.active_stage = .box_gen;
    const s = &sc.box_gen_stage;
    s.entries = .{ .items = table.entries, .capacity = table.entries.len };
    defer s.entries = .empty;
    defer table.entries = s.entries.items;
    s.index = table.index;
    defer s.index = &.{};
    defer table.index = s.index;
    try s.visited.resize(allocator, count, false);
    s.visited.unsetAll();
    // (`setCurrentNode` empties an entry at its first visit, as for a blocked node.)
    s.blocked = &.{};
    defer s.blocked = null;

    const root = env.root_node orelse return;
    // The elements to compute whatever their parents: restyled or new.
    var starts: std.ArrayListUnmanaged(struct { node: NodeId, depth: u32 }) = .empty;
    defer starts.deinit(allocator);
    var all = restyled == null;
    if (all) {
        try starts.append(allocator, .{ .node = root, .depth = 0 });
    } else {
        const doc_group = root.group;
        for (0..count) |value| {
            const listed = value < restyled.?.len and restyled.?[value];
            if (!listed) {
                if (s.entryAt(value)) |e| if (s.entries.items[e].box_style != null) continue;
            }
            const node: NodeId = .{ .group = if (env.pseudo_group) |g| (if (env.pseudo_links.contains(value)) g else doc_group) else doc_group, .value = value };
            if (env.getNodeProperty(.category, node) != .element) continue;
            var depth: u32 = 0;
            var up = node.parent(env);
            while (up) |u| : (up = u.parent(env)) depth += 1;
            try starts.append(allocator, .{ .node = node, .depth = depth });
            // Its ::before / ::after nodes: the cascade reports a pseudo-element's
            // change as its element's (the Change list holds the element), so their
            // entry may have changed although the element's own did not - and then
            // `childrenTakeChange` below does not reach them.
            inline for (.{ .before, .after }) |pseudo| {
                if (env.pseudoElementNode(node, pseudo)) |pn| try starts.append(allocator, .{ .node = pn, .depth = depth + 1 });
            }
        }
        std.mem.sort(@TypeOf(starts.items[0]), starts.items, {}, struct {
            fn lessThan(_: void, a: @TypeOf(starts.items[0]), b: @TypeOf(starts.items[0])) bool {
                return a.depth < b.depth;
            }
        }.lessThan);
    }

    var done: std.DynamicBitSetUnmanaged = try .initEmpty(allocator, count);
    defer done.deinit(allocator);
    var stack: std.ArrayListUnmanaged(NodeId) = .empty;
    defer stack.deinit(allocator);
    for (starts.items) |start| {
        try stack.append(allocator, start.node);
        while (stack.pop()) |node| {
            const value = node.value;
            if (value >= count or done.isSet(value)) continue;
            done.set(value);
            if (env.getNodeProperty(.category, node) != .element) continue;
            const before: NodeComputedValues = if (s.entryAt(value)) |e| s.entries.items[e] else .{};
            if (!saved.contains(@intCast(value))) try saved.put(allocator, @intCast(value), before);
            const is_root = root.eql(node);
            // Box generation visits it unless a box ancestor is `display: none`, or it
            // is not in the box tree's view (its box ancestors do not reach the root).
            var visited = true;
            var top = node;
            var up = env.boxParent(node);
            while (up) |a| : (up = env.boxParent(a)) {
                top = a;
                if (s.entryAt(a.value)) |e| if (s.entries.items[e].box_style) |b| if (b.display == .none) {
                    visited = false;
                };
            }
            const in_view = is_root or root.eql(top);
            if (!in_view) visited = false;

            try sc.setCurrentNode(.box_gen, node);
            var specified = sc.getSpecifiedValue(.box_gen, .box_style);
            const box_style = if (!visited) blk: {
                const c, _ = solve.boxStyle(specified, .not_root, false);
                break :blk c;
            } else blk: {
                if (env.isPseudoElement(node)) switch (sc.getSpecifiedValue(.box_gen, .generated_content).content) {
                    .normal, .none => specified.display = .none,
                    else => {},
                };
                if (is_root) {
                    const c, _ = solve.boxStyle(specified, .root, false);
                    break :blk c;
                }
                const c, _ = solve.boxStyle(specified, .not_root, parentBlockifies(env, s, node));
                break :blk c;
            };
            sc.setComputedValue(.box_gen, .box_style, sc.withBoxStyleMetrics(.box_gen, node, box_style));
            sc.stageCosmeticValues(.box_gen);
            sc.completeComputedValues(.box_gen);
            sc.commitNode(.box_gen);
            computed[value] = true;

            if (!in_view) box_unknown[value] = true;
            if (before.box_style) |b| {
                // Whether it has a box, and whether that is a flex or grid item (an
                // in-flow child: `position`), follow these.
                if (b.display != box_style.display or b.position != box_style.position or b.content_visibility != box_style.content_visibility) box_unknown[value] = true;
            } else box_unknown[value] = true;

            const after = s.entries.items[s.current_entry];
            const changed = !std.meta.eql(before, after);
            // `rem` everywhere follows the root's font size.
            if (is_root and changed and !all) {
                const font_before: ?f32 = if (before.font) |f| f.font_size.px_val() else null;
                const font_now: ?f32 = if (after.font) |f| f.font_size.px_val() else null;
                if (font_before != font_now) all = true;
            }
            if (!all and !(changed and childrenTakeChange(env, node, &before, &after))) continue;
            // The children (in the document, then in the box tree's view, which is
            // walked first).
            var child = node.firstChild(env);
            while (child) |c| : (child = c.nextSibling(env)) try stack.append(allocator, c);
            child = env.boxFirstChild(node);
            while (child) |c| : (child = env.boxNextSibling(c)) try stack.append(allocator, c);
        }
    }
}

/// Whether an element that inherits from `node` (its children, in the document and in the
/// box tree's view) can compute other values now that `node`'s entry is `after` instead of
/// `before`: a group changed that another element's computed values derive from (not
/// `cascade.ownValuesGroup`: an inherited group, or `box_style`, by which a flex or grid
/// container blockifies its children), or a child declares a property of a group that
/// changed `inherit` (`cascade.childDeclaresInherit`). A child computes from its own
/// cascaded values and those (`InheritedValue`, `parentBlockifies`), and from the root's
/// font (`all` in `restyleInPlace`).
fn childrenTakeChange(env: *const Environment, node: NodeId, before: *const NodeComputedValues, after: *const NodeComputedValues) bool {
    var changed: zss.cascade.GroupSet = .initEmpty();
    inline for (std.meta.fields(NodeComputedValues)) |field| {
        const tag = @field(groups.Tag, field.name);
        if (!std.meta.eql(@field(before, field.name), @field(after, field.name))) {
            if (comptime !zss.cascade.ownValuesGroup(tag)) return true;
            changed.insert(tag);
        }
    }
    return changed.count() != 0 and zss.cascade.childDeclaresInherit(env, node, changed);
}

/// Whether box generation blockifies `node` (CSS Display 3 §2.7): its nearest box
/// ancestor, through `display: contents` elements, is a flex or grid container.
fn parentBlockifies(env: *const Environment, s: *const StageData(.box_gen), node: NodeId) bool {
    var parent = env.boxParent(node) orelse return false;
    while (true) {
        const e = s.entryAt(parent.value) orelse return false;
        const b = s.entries.items[e].box_style orelse return false;
        switch (b.display) {
            .flex, .inline_flex, .webkit_box, .webkit_inline_box, .grid, .inline_grid => return true,
            .contents => parent = env.boxParent(parent) orelse return false,
            else => return false,
        }
    }
}

/// The committed entry of `node` in the stage's table (null if it has none),
/// for a reader outside the computer.
pub fn stageEntry(sc: *const StyleComputer, comptime stage: Stage, node: NodeId) ?*const stage.ComputedValues() {
    const s = sc.stageConst(stage);
    const e = s.entryAt(node.value) orelse return null;
    return &s.entries.items[e];
}

pub fn getText(sc: *const StyleComputer) []const u8 {
    const node = sc.current.node;
    assert(sc.env.getNodeProperty(.category, node) == .text);
    const id = sc.env.getNodeProperty(.text, node);
    return sc.env.getText(id);
}

pub fn getTextFont(sc: *const StyleComputer, comptime stage: Stage) ComputedValues(.font) {
    const node = sc.current.node;
    assert(sc.env.getNodeProperty(.category, node) == .text);
    var inherited_value = InheritedValue(.font){ .node = node };
    return inherited_value.get(sc, stage);
}

/// Get the current element's resolved font-size in px.
/// Resolves em values against the parent's computed font-size.
/// The current element's computed font size in px.
/// The root element's computed font size, for `rem` (CSS Values 4 §6.1.1).
/// What the current element's font-relative lengths resolve against (CSS Values 4 §6.1).
pub fn fontBasis(sc: *const StyleComputer, comptime stage: Stage) types.FontBasis {
    return sc.fontBasisOf(stage, sc.current.node, sc.computedFont(stage));
}

pub fn fontBasisForNode(sc: *const StyleComputer, comptime stage: Stage, node: NodeId) types.FontBasis {
    return sc.fontBasisOf(stage, node, sc.computedFontForNode(stage, node));
}

/// The basis of `node` whose computed `font` is `font`. Its metrics record is made
/// only when a value of the document has a `Metric` unit (the parser made the store).
pub fn fontBasisOf(sc: *const StyleComputer, comptime stage: Stage, node: NodeId, font: ComputedValues(.font)) types.FontBasis {
    return .{
        .font_size = font.font_size.px_val(),
        .root_font_size = rootFontSizePx(stage, sc, node),
        .metrics = sc.metricsRecord(stage, node, font),
    };
}

/// CSS Values 4 §6.1.1: `ex`, `cap` of the first available font, `ch`, `ic` of the
/// font that renders "0" / "水", `lh` the computed `line-height`; the `r` units the
/// root element's (on the root too: these units are not taken in the font properties).
fn metricsRecord(sc: *const StyleComputer, comptime stage: Stage, node: NodeId, font: ComputedValues(.font)) zss.values.calc.MetricsRef {
    const store = sc.env.calc.metrics_store orelse return .none;
    const fonts = sc.fonts orelse return .none;
    const own = fontUnits(sc, store, fonts, font);
    const root_units = store.root_units orelse blk: {
        var root = node;
        while (root.parent(sc.env)) |p| root = p;
        const units = if (root.value == node.value) own else fontUnits(sc, store, fonts, sc.computedFontForNode(stage, root));
        store.root_units = units;
        break :blk units;
    };
    return store.record(own, root_units);
}

fn fontUnits(sc: *const StyleComputer, store: *zss.values.calc.MetricsStore, fonts: *const Fonts, font: ComputedValues(.font)) zss.values.calc.MetricsStore.FontUnits {
    return fontUnitsOf(sc.env, store, fonts, font);
}

/// The `Metric` px of an element whose computed `font` is `font` and whose root
/// element's is `root_font`, as `metricsRecord` makes them, outside a layout (no
/// cache). ZenSurf's interpolation resolves a transform list of an element against
/// them (`computed_style.transformListMatrix`).
pub fn metricsOfFonts(env: *const Environment, fonts: *const Fonts, font: ComputedValues(.font), root_font: ComputedValues(.font)) zss.values.calc.Metrics {
    const own = fontUnitsOf(env, null, fonts, font);
    const root = fontUnitsOf(env, null, fonts, root_font);
    return .{ .px = .{ own[0], root[0], own[1], root[1], own[2], root[2], own[3], root[3], own[4], root[4] } };
}

/// `ex`, `cap`, `ch`, `ic`, `lh` of `font`; `store`: the layout's cache, null outside one.
fn fontUnitsOf(env: *const Environment, store: ?*zss.values.calc.MetricsStore, fonts: *const Fonts, font: ComputedValues(.font)) zss.values.calc.MetricsStore.FontUnits {
    const handle: Fonts.Handle = switch (font.font) {
        .default => fonts.queryFamily(font.font_family),
        .none => .invalid,
    };
    const size = font.font_size.px_val();
    const lh_tag: u32, const lh_value: f32 = switch (font.line_height) {
        .normal => .{ 0, 0 },
        .number => |n| .{ 1, n },
        .length => |l| .{ 2, l },
        // Specified only (computed to a length by `computeFont`).
        .em => |e| .{ 2, e * size },
        .rem, .mixed => .{ 0, 0 },
    };
    const axes: Fonts.Axes = .of(font);
    const key: zss.values.calc.MetricsStore.FontKey = .{ @intFromEnum(handle), @bitCast(size), @intFromEnum(font.font_chain), @intFromEnum(font.font_weight), @as(u32, @intFromEnum(font.font_style)) | lh_tag << 8 | @as(u32, @intFromBool(axes.optical_sizing)) << 16, @bitCast(lh_value) };
    // Variation settings are not in the key: such an element's metrics are not cached.
    if (store) |s| if (axes.settings == null) if (s.cachedUnits(key)) |units| return units;
    const m = fonts.unitMetrics(handle, size, env.fontChain(font.font_chain), font.font_weight, font.font_style, axes);
    const lh: f32 = switch (lh_tag) {
        0 => m.normal_line_height,
        1 => lh_value * size,
        else => lh_value,
    };
    const units: zss.values.calc.MetricsStore.FontUnits = .{ m.ex, m.cap, m.ch, m.ic, lh };
    if (store) |s| if (axes.settings == null) s.cacheUnits(key, units);
    return units;
}

/// The box style group keeps font-relative lengths for its readers to resolve (gaps,
/// `flex-basis`, `contain-intrinsic-*`); a math function of it with `ex`, `ch`, … takes
/// the element's metrics record here, its font sizes from the reader.
pub fn withBoxStyleMetrics(sc: *const StyleComputer, comptime stage: Stage, node: NodeId, box_style: ComputedValues(.box_style)) ComputedValues(.box_style) {
    if (sc.env.calc.metrics_store == null) return box_style;
    var v = box_style;
    var basis: ?types.FontBasis = null;
    const ptrs = .{ &v.row_gap, &v.column_gap, &v.flex_basis, &v.contain_intrinsic_width.length, &v.contain_intrinsic_height.length };
    inline for (ptrs) |ptr| switch (ptr.*) {
        .calc => |*c| if (c.metrics == .pending) {
            if (basis == null) basis = sc.fontBasisForNode(stage, node);
            c.metrics = basis.?.metrics;
        },
        else => {},
    };
    return v;
}

pub fn resolvedRootFontSizePx(sc: *const StyleComputer, comptime stage: Stage) f32 {
    return rootFontSizePx(stage, sc, sc.current.node);
}

pub fn resolvedFontSizePx(sc: *const StyleComputer, comptime stage: Stage) f32 {
    return sc.computedFont(stage).font_size.px_val();
}

/// The current element's computed `font` group: its specified value with
/// the font size computed (`computeFont`).
/// The current element's insets with `em` / `rem` resolved (CSS Values 4 §6.1.1).
pub fn computedInsets(sc: *const StyleComputer, comptime stage: Stage) ComputedValues(.insets) {
    return resolveEmLengths(sc.env, .insets, sc.getSpecifiedValue(stage, .insets), sc.fontBasis(stage));
}

/// The current element's `content_width` / `content_height` group with `em` / `rem`
/// resolved (CSS Values 4 §6.1.2: a computed length is absolute), as `completeTable`
/// computes it for every element box generation does not stage it for.
pub fn computedSizes(sc: *const StyleComputer, comptime stage: Stage, comptime group: groups.Tag) ComputedValues(group) {
    comptime assert(group == .content_width or group == .content_height);
    return resolveEmLengths(sc.env, group, sc.getSpecifiedValue(stage, group), sc.fontBasis(stage));
}

/// The current element's border radii with `em` / `rem` resolved (CSS Values 4 §6.1).
pub fn computedBorderRadii(sc: *const StyleComputer, comptime stage: Stage) ComputedValues(.border_radii) {
    var v = sc.getSpecifiedValue(stage, .border_radii);
    const basis = sc.fontBasis(stage);
    inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }) |name| @field(v, name) = @field(v, name).resolveEm(basis);
    return v;
}

pub fn computedFont(sc: *const StyleComputer, comptime stage: Stage) ComputedValues(.font) {
    return computeFont(stage, sc.getSpecifiedValue(stage, .font), sc, sc.current.node);
}

/// The committed computed value of `group` for an element already visited
/// in this stage (null if it was not committed).
pub fn committedValue(sc: *const StyleComputer, comptime stage: Stage, comptime group: groups.Tag, node: NodeId) ?ComputedValues(group) {
    const s = sc.stageConst(stage);
    const value = s.entryAt(node.value) orelse return null;
    return @field(s.entries.items[value], @tagName(group));
}

/// The current element's computed value for `group`, if it has been set
/// (box_style is set by BoxGen.analyzeNode before dispatch).
pub fn getComputedValue(sc: *const StyleComputer, comptime stage: Stage, comptime group: groups.Tag) ?ComputedValues(group) {
    return @field(sc.stageConst(stage).current_computed, @tagName(group));
}

pub fn setComputedValue(sc: *StyleComputer, comptime stage: Stage, comptime group: groups.Tag, value: ComputedValues(group)) void {
    const field = &@field(sc.stagePtr(stage).current_computed, @tagName(group));
    assert(field.* == null);
    field.* = value;
}

pub fn getSpecifiedValue(sc: *const StyleComputer, comptime stage: Stage, comptime group: groups.Tag) SpecifiedValues(group) {
    return sc.getSpecifiedValueForElement(stage, group, sc.current.node, sc.current.cascaded_values);
}

/// Like getSpecifiedValue but reads from a specific node instead of sc.current.node.
/// Use when sc.current.node may not be the element you need (e.g. ::after from nullNode).
pub fn getSpecifiedValueForNode(
    sc: *const StyleComputer,
    comptime stage: Stage,
    comptime group: groups.Tag,
    node: NodeId,
) SpecifiedValues(group) {
    const cascaded_values: *const CascadeStorage = sc.env.cascade_db.getStorage(node) orelse &.{};
    return sc.getSpecifiedValueForElement(stage, group, node, cascaded_values);
}

/// The computed `font` group of a specific node (its font size and an em /
/// rem `line-height` computed to lengths).
pub fn computedFontForNode(sc: *const StyleComputer, comptime stage: Stage, node: NodeId) ComputedValues(.font) {
    const cascaded_values: *const CascadeStorage = sc.env.cascade_db.getStorage(node) orelse &.{};
    return computeFont(stage, sc.getSpecifiedValueForElement(stage, .font, node, cascaded_values), sc, node);
}

/// Like resolvedFontSizePx but for a specific node instead of sc.current.node.
pub fn resolvedFontSizePxForNode(sc: *const StyleComputer, comptime stage: Stage, node: NodeId) f32 {
    const cascaded_values: *const CascadeStorage = sc.env.cascade_db.getStorage(node) orelse &.{};
    const font = sc.getSpecifiedValueForElement(stage, .font, node, cascaded_values);
    return computeFont(stage, font, sc, node).font_size.px_val();
}

fn getSpecifiedValueForElement(
    self: *const StyleComputer,
    comptime stage: Stage,
    comptime group: groups.Tag,
    node: NodeId,
    cascaded_values: *const CascadeStorage,
) SpecifiedValues(group) {
    var specified = self.cascadedSpecifiedValue(stage, group, node, cascaded_values);
    switch (group) {
        .horizontal_edges, .vertical_edges, .border_styles, .border_colors, .border_radii => if (self.nativeToggle(stage, node, cascaded_values)) {
            // A checkbox or radio button with its native appearance honours neither
            // padding nor border (CSS UI 4 §7.2: a widget's look is the UA's; Blink
            // `LayoutTheme::AdjustCheckboxStyle` / `AdjustRadioStyle` reset both,
            // measured: computed `padding: 0px`, `border: 0px none` whatever the
            // author sets). Margins stay.
            const initial = group.initialValues();
            switch (group) {
                .horizontal_edges => inline for (.{ "padding_left", "padding_right", "border_left", "border_right" }) |f| {
                    @field(specified, f) = @field(initial, f);
                },
                .vertical_edges => inline for (.{ "padding_top", "padding_bottom", "border_top", "border_bottom" }) |f| {
                    @field(specified, f) = @field(initial, f);
                },
                else => specified = initial,
            }
        },
        .font => {
            // CSS Cascade 4 §3.2: `all` resets every property except `direction` and
            // `unicode-bidi`: one it leaves undeclared keeps inheriting.
            if (cascaded_values.all != null) {
                const declared = if (cascaded_values.getPtr(.font)) |f| f.direction != .undeclared else false;
                if (!declared) {
                    var inherited = InheritedValue(.font){ .node = node };
                    specified.direction = inherited.get(self, stage).direction;
                }
            }
            if (self.env.nodeTagEql(node, "select") and
            self.cascadedSpecifiedValue(stage, .box_style, node, cascaded_values).appearance.native())
        {
            // A select with its native appearance: `line-height: normal` whatever the
            // author sets (HTML §15.5.16 `select { line-height: initial }`, taken by
            // Blink `LayoutTheme::AdjustMenuListStyle` over `!important` too —
            // measured; under `appearance: none` the author's value stays).
            specified.line_height = .normal;
        }
        },
        else => {},
    }
    return specified;
}

/// Whether `node` is a checkbox or radio button whose `appearance` is native.
fn nativeToggle(self: *const StyleComputer, comptime stage: Stage, node: NodeId, cascaded_values: *const CascadeStorage) bool {
    if (!form_controls.isToggle(self.env, node)) return false;
    return self.cascadedSpecifiedValue(stage, .box_style, node, cascaded_values).appearance.native();
}

/// The element `node` inherits from (CSS Cascade 5 §7.2): its nearest element
/// ancestor; none for the root element, whose parent is the document.
fn inheritanceParent(env: *const Environment, node: NodeId) ?NodeId {
    var parent = node.parent(env) orelse return null;
    while (env.getNodeProperty(.category, parent) != .element) parent = parent.parent(env) orelse return null;
    return parent;
}

fn cascadedSpecifiedValue(
    self: *const StyleComputer,
    comptime stage: Stage,
    comptime group: groups.Tag,
    node: NodeId,
    cascaded_values: *const CascadeStorage,
) SpecifiedValues(group) {
    assert(self.env.getNodeProperty(.category, node) == .element);
    // CSS Logical 1 §4: an `rtl` element's flow-relative groups are those its logical
    // declarations map into as `rtl` (`cascade.Storage.rtl_map`).
    const cascaded_value = if (comptime zss.Declarations.isFlowGroup(group))
        (if (cascaded_values.rtl_active and self.cascadedSpecifiedValue(stage, .font, node, cascaded_values).direction == .rtl)
            cascaded_values.getPtrRtl(group)
        else
            cascaded_values.getPtr(group))
    else
        cascaded_values.getPtr(group);

    const inheritance_type = comptime group.inheritanceType();
    const default: enum { inherit, initial } = default: {
        // Use the value of the 'all' property.
        //
        // TODO: Handle 'direction', 'unicode-bidi', and custom properties specially here.
        // CSS-CASCADE-4§3.2: The all property is a shorthand that resets all CSS properties except direction and unicode-bidi.
        //                    [...] It does not reset custom properties.
        if (cascaded_values.all) |all| switch (all) {
            .initial => break :default .initial,
            .inherit => break :default .inherit,
            .unset => {},
        };

        // Just use the inheritance type.
        switch (inheritance_type) {
            .inherited => break :default .inherit,
            .not_inherited => break :default .initial,
        }
    };

    const initial_value = group.initialValues();
    if (cascaded_value == null and default == .initial) {
        return initial_value;
    }

    var inherited_value = InheritedValue(group){ .node = node };
    if (cascaded_value == null and default == .inherit) {
        var specified: SpecifiedValues(group) = inherited_value.get(self, stage);
        if (group == .box_style) contentsBehavesAsNone(self.env, node, &specified);
        return specified;
    }

    var specified: SpecifiedValues(group) = undefined;
    inline for (group.fields()) |field| {
        const cascaded_property = @field(cascaded_value.?, field.name);
        const specified_property = &@field(specified, field.name);
        specified_property.* = switch (cascaded_property) {
            .inherit => @field(inherited_value.get(self, stage), field.name),
            .initial => @field(initial_value, field.name),
            .unset => switch (inheritance_type) {
                .inherited => @field(inherited_value.get(self, stage), field.name),
                .not_inherited => @field(initial_value, field.name),
            },
            .undeclared => switch (default) {
                .inherit => @field(inherited_value.get(self, stage), field.name),
                .initial => @field(initial_value, field.name),
            },
            .declared => |declared| declared,
        };
    }

    if (group == .box_style) contentsBehavesAsNone(self.env, node, &specified);
    if (group == .color) if (specified.color == .mix) {
        // CSS Color 4 §4.5: currentcolor in the value of `color` is the inherited
        // color. NOT DONE: the computed value is then the mixed sRGB color, not the
        // mix in its interpolation space (getComputedStyle prints rgb()).
        const parent = inherited_value.get(self, stage).color.toFloat(.fromRgba8(0xff));
        // Into a local first: assigning `.{ .rgba = … }` sets the tag before the
        // right-hand side reads `.mix` (it panicked when the parent's color changed).
        const rgba = specified.color.mix.resolve(parent).toRgba8();
        specified.color = .{ .rgba = rgba };
    };
    return specified;
}

/// CSS Display 3 Appendix B: on elements whose rendering is not controlled
/// by CSS boxes alone (replaced elements, form controls, `br`, `wbr`,
/// frames, SVG roots), `display: contents` behaves as `display: none` —
/// and computes to `none`, as in Chromium.
fn contentsBehavesAsNone(env: *const Environment, node: NodeId, specified: *SpecifiedValues(.box_style)) void {
    if (specified.display != .contents) return;
    if (displayContentsIsNone(env, node)) specified.display = .none;
}

/// Whether `display: contents` behaves as `none` on `node` (`contentsBehavesAsNone`).
pub fn displayContentsIsNone(env: *const Environment, node: NodeId) bool {
    inline for (.{ "br", "wbr", "meter", "progress", "canvas", "embed", "object", "audio", "iframe", "img", "video", "frame", "frameset", "input", "textarea", "select", "svg" }) |tag| {
        if (env.nodeTagEql(node, tag)) return true;
    }
    return false;
}

fn InheritedValue(comptime group: groups.Tag) type {
    return struct {
        value: ?ComputedValues(group) = null,
        node: NodeId,

        fn get(self: *@This(), sc: *const StyleComputer, comptime stage: Stage) ComputedValues(group) {
            if (self.value) |value| return value;

            const s = sc.stageConst(stage);
            self.value = if (inheritanceParent(sc.env, self.node)) |parent| blk: {
                if (s.entryAt(parent.value)) |e| {
                    if (@field(s.entries.items[e], @tagName(group))) |inherited_value| {
                        break :blk inherited_value;
                    }
                }
                // TODO: Cache the parent's computed value for faster access in future calls.

                const cascaded_values: *const CascadeStorage = sc.env.cascade_db.getStorage(parent) orelse &.{};
                // TODO: Recursive call here
                const specified_value = sc.getSpecifiedValueForElement(stage, group, parent, cascaded_values);
                break :blk specifiedToComputed(stage, group, specified_value, sc, parent);
            } else group.initialValues();
            return self.value.?;
        }
    };
}

const max_font_size_px: f32 = 10000;

/// CSS Fonts 4 §2.5 computed font-size, plus Blink's generic family rule:
/// a size not derived from an absolute length is recomputed when the
/// element's family switches to or from the lone generic `monospace`
/// (FontBuilder::CheckForGenericFamilyChange): keyword sizes come from the
/// fixed-pitch keyword table, other sizes scale by 13/16 (Chrome's default
/// fixed and standard font sizes).
fn computeFont(comptime stage: Stage, specified: SpecifiedValues(.font), sc: *const StyleComputer, node: NodeId) ComputedValues(.font) {
    // InheritedValue(.font){ .node = node } is the parent's computed value.
    const parent: ComputedValues(.font) = if (node.parent(sc.env) != null) blk: {
        var inherited = InheritedValue(.font){ .node = node };
        break :blk inherited.get(sc, stage);
    } else root_parent_font;
    const size_root_px: f32 = switch (specified.font_size) {
        .rem, .calc => fontRootFontSizePx(stage, sc, node),
        else => 16,
    };
    const calc_px: f32 = switch (specified.font_size) {
        .calc => |c| sc.fontSizeCalcPx(stage, node, parent, c, size_root_px),
        else => 0,
    };
    const facts = computedFontSize(specified.font_size, specified.font_size_info, specified.generic_monospace, .{
        .px = parent.font_size.px_val(),
        .info = parent.font_size_info,
        .mono = parent.generic_monospace,
    }, size_root_px, calc_px);
    const size = facts.px;
    const info = facts.info;
    var result = specified;
    // CSS Fonts 4 §2.2: relative weights from the inherited weight.
    const parent_weight: u16 = @intFromEnum(parent.font_weight);
    switch (specified.font_weight) {
        .bolder => result.font_weight = @enumFromInt(@as(u16, if (parent_weight < 350) 400 else if (parent_weight < 550) 700 else if (parent_weight < 900) 900 else parent_weight)),
        .lighter => result.font_weight = @enumFromInt(@as(u16, if (parent_weight < 100) parent_weight else if (parent_weight < 550) 100 else if (parent_weight < 750) 400 else 700)),
        else => {},
    }
    result.font_size = .{ .px = size };
    result.font_size_info = info;
    // A table never takes the -webkit-left / -center / -right alignments (they align
    // block children, HTML Rendering §15.3.3 for `<center>` / `align`): it resets to
    // `start`, so its cells are not centered by an enclosing `<center>` (Blink
    // StyleAdjuster::AdjustStyleForHTMLElement, "Tables never support the -webkit-*
    // values for text-align").
    switch (result.text_align) {
        .@"-webkit-left", .@"-webkit-center", .@"-webkit-right" => if (sc.env.nodeTagEql(node, "table")) {
            result.text_align = .start;
        },
        else => {},
    }
    // CSS 2.1 §10.8.1: a percentage (and an em length) is relative to the
    // element's own font size; the computed value is the length.
    // CSS 2.1 §17.6.1: border-spacing computes to two absolute lengths.
    {
        const root_px = fontRootFontSizePx(stage, sc, node);
        result.border_spacing = .{
            .h = .{ .px = specified.border_spacing.h.resolvePx(size, root_px) },
            .v = .{ .px = specified.border_spacing.v.resolvePx(size, root_px) },
        };
    }
    switch (specified.line_height) {
        .em => |m| result.line_height = .{ .length = m * size },
        .rem => |m| result.line_height = .{ .length = m * fontRootFontSizePx(stage, sc, node) },
        .mixed => |m| result.line_height = .{ .length = @max(m.px + m.em * size + m.rem * fontRootFontSizePx(stage, sc, node), 0) },
        else => {},
    }
    // CSS Text Decoration 4 §2.6: a length computes to an absolute length.
    result.text_underline_offset = specified.text_underline_offset.resolveEm(.of(size, fontRootFontSizePx(stage, sc, node)));
    // CSS Text 3 §8.1: `text-indent` computes to a length and a percentage.
    result.text_indent = switch (specified.text_indent) {
        .length => specified.text_indent,
        .linear => |l| .{ .length = .{
            .px = zss.values.calc.clampPx(l.px + l.em * size + (if (l.rem != 0) l.rem * fontRootFontSizePx(stage, sc, node) else 0)),
            .percentage = l.percentage,
        } },
    };
    // CSS Text 3 §7: `letter-spacing` and `word-spacing` compute to an absolute
    // length (`normal` to zero); a percentage stays one (Chromium, measured).
    // Clamped as Blink clamps lengths (`1e9px` computes to 2^25 px).
    inline for (.{ "letter_spacing", "word_spacing" }) |field| {
        @field(result, field) = switch (@field(specified, field)) {
            .normal => .{ .length = .{ .px = 0 } },
            .length => |l| .{ .length = l },
            .linear => |l| .{ .length = .{
                .px = zss.values.calc.clampPx(l.px + l.em * size + (if (l.rem != 0) l.rem * fontRootFontSizePx(stage, sc, node) else 0)),
                .percentage = l.percentage,
            } },
        };
    }
    return result;
}

/// A math-function or `Metric` font size of `node`, before the family rescale: CSS
/// Values 4 §6.1.1, font-relative lengths in `font-size` are of the parent element's
/// font (`em`, `ex`, `ch`, `cap`, `ic`; `lh` its `line-height`), the root variants of
/// the root's, and on the root element of the initial font; percentages are of the
/// parent's font size (CSS Fonts 4 §2.5).
fn fontSizeCalcPx(sc: *const StyleComputer, comptime stage: Stage, node: NodeId, parent: ComputedValues(.font), c: types.FontSizeCalc, root_px: f32) f32 {
    const parent_px = parent.font_size.px_val();
    const metrics: ?zss.values.calc.Metrics = if (sc.env.calc.hasMetrics(c.id)) blk: {
        const store = sc.env.calc.metrics_store orelse break :blk null;
        const fonts = sc.fonts orelse break :blk null;
        const ref = if (node.parent(sc.env)) |p|
            sc.metricsRecord(stage, p, parent)
        else ref: {
            const initial = fontUnits(sc, store, fonts, parent);
            break :ref store.record(initial, initial);
        };
        break :blk sc.env.calc.metricsOf(ref);
    } else null;
    return sc.env.calc.eval(c.id, .{ .font_size = parent_px, .root_font_size = root_px, .metrics = metrics }, parent_px) orelse 0;
}

/// The parent facts of the root element: the initial `medium`.
const root_parent_font: ComputedValues(.font) = blk: {
    var font = groups.Tag.font.initialValues();
    font.font_size = .{ .px = 16.0 };
    break :blk font;
};

/// Chrome's <absolute-size> tables (Blink FontSizeFunctions, for a 16px
/// standard and a 13px fixed-pitch default size).
/// What decides a computed font size and the sizes computed from it.
pub const FontSizeFacts = struct {
    px: f32,
    info: zss.values.types.FontSizeInfo,
    /// The family is the lone generic `monospace`.
    mono: bool,
};

/// The facts of the root element's parent (the initial font).
pub const initial_font_size_facts: FontSizeFacts = .{ .px = 16, .info = .{}, .mono = false };

/// CSS Fonts 4 §2.5 computed font-size from the specified one (`size`, `info`,
/// `mono`), the parent's facts and the root element's size (for `rem`), plus Blink's
/// generic family rule (`computeFont`). Shared with the custom property pass, which
/// computes registered lengths against it (zss `custom_properties`).
/// `calc_px` is the value of a `.calc` size, evaluated against the parent's font
/// (`fontSizeCalcPx`).
pub fn computedFontSize(size: zss.values.types.FontSize, info_in: zss.values.types.FontSizeInfo, mono: bool, parent: FontSizeFacts, root_px: f32, calc_px: f32) FontSizeFacts {
    var info = info_in;
    var px: f32 = switch (size) {
        // Declared absolute, or inherited with the parent's facts.
        .px => |v| v,
        .keyword => |k| keywordFontSize(k, mono),
        .em => |v| v * parent.px,
        .rem => |v| v * root_px,
        // CSS Fonts 4 §2.5: Chrome scales by 1.2.
        .larger => parent.px * 1.2,
        .smaller => parent.px / 1.2,
        // CSS Values 4 §10.12: a negative result clamps to the property's range.
        .calc => @max(calc_px, 0),
    };
    // Which sizes follow a change of the generic family to or from `monospace`
    // (Chromium measured): `rem` and math functions other than percentages are
    // absolute; `em`, `%`, `larger`, `smaller` and the other font-relative units are
    // as absolute as the parent's size.
    switch (size) {
        .px, .keyword => {},
        .rem => info = .{ .keyword = 0, .absolute = true },
        .calc => |c| info = .{ .keyword = 0, .absolute = !c.relative or parent.info.absolute },
        .em, .larger, .smaller => info = .{ .keyword = 0, .absolute = parent.info.absolute },
    }
    if (!info.absolute and mono != parent.mono) {
        px = if (info.keyword != 0)
            keywordFontSize(@intCast(info.keyword - 1), mono)
        else if (parent.mono)
            px * 16.0 / 13.0
        else
            px * 13.0 / 16.0;
    }
    // Blink's maximum font size (FontSize kMaximumAllowedFontSize, measured:
    // `font-size: 1e12px` computes to 10000px in Chromium).
    return .{ .px = @min(px, max_font_size_px), .info = info, .mono = mono };
}

fn keywordFontSize(k: u3, monospace: bool) f32 {
    const standard = [8]f32{ 9, 10, 13, 16, 18, 24, 32, 48 };
    const fixed = [8]f32{ 9, 10, 12, 13, 16, 20, 26, 39 };
    return if (monospace) fixed[k] else standard[k];
}

/// The root element's computed font size, for `rem` (and the other root-relative units)
/// outside the font properties: on the root itself its own font size (CSS Values 4
/// §6.1.2; Chromium measured: `padding-left: 2rch` on a 30px root).
fn rootFontSizePx(comptime stage: Stage, sc: *const StyleComputer, node: NodeId) f32 {
    if (node.parent(sc.env) == null) return sc.resolvedFontSizePxForNode(stage, node);
    return fontRootFontSizePx(stage, sc, node);
}

/// The root element's computed font size for `rem` in the font properties: on the root
/// itself the initial font size (CSS Values 4 §6.1.2).
fn fontRootFontSizePx(comptime stage: Stage, sc: *const StyleComputer, node: NodeId) f32 {
    var root = node;
    while (root.parent(sc.env)) |p| root = p;
    // The root's own `rem` refers to the initial font size.
    if (root.value == node.value) return 16.0;
    const s = sc.stageConst(stage);
    if (s.entryAt(root.value)) |e| if (s.entries.items[e].font) |font| return font.font_size.px_val();
    const cascaded_values: *const CascadeStorage = sc.env.cascade_db.getStorage(root) orelse &.{};
    const specified = sc.getSpecifiedValueForElement(stage, .font, root, cascaded_values);
    return computeFont(stage, specified, sc, root).font_size.px_val();
}

/// The length fields of the groups whose computed values differ from their specified
/// values only by `em` / `rem` (CSS-VALUES-4 §6.1.2: against the element's own font
/// size; percentages and `auto` stay).
fn resolveEmLengths(env: *const zss.Environment, comptime group: groups.Tag, specified: SpecifiedValues(group), basis: types.FontBasis) ComputedValues(group) {
    const fields = comptime switch (group) {
        .content_width => .{ "width", "min_width", "max_width" },
        .content_height => .{ "height", "min_height", "max_height" },
        .horizontal_edges => .{ "padding_left", "padding_right", "border_left", "border_right", "margin_left", "margin_right" },
        .vertical_edges => .{ "padding_top", "padding_bottom", "border_top", "border_bottom", "margin_top", "margin_bottom" },
        .insets => .{ "left", "right", "top", "bottom" },
        else => @compileError("no em lengths in " ++ @tagName(group)),
    };
    var v = specified;
    inline for (fields) |name| {
        // A border width is an absolute length (CSS Backgrounds 3 §3.3): its math
        // function too.
        if (@TypeOf(@field(v, name)) == types.BorderWidth)
            @field(v, name) = solve.resolveBorderWidth(env, @field(v, name), basis)
        else
            @field(v, name) = @field(v, name).resolveEm(basis);
    }
    return v;
}

/// Given a specified value, returns a computed value: the parent's value for an
/// `inherit` (also of a non-inherited property: `width: inherit`, `all: inherit`) when
/// the parent's computed values are not committed yet. The same rules as the table
/// (`completeComputedValues`, `stageCosmeticValues`): box style solved, the font
/// computed, em lengths resolved; every other group's computed value is its specified
/// value.
fn specifiedToComputed(comptime stage: Stage, comptime group: groups.Tag, specified: SpecifiedValues(group), sc: *const StyleComputer, node: NodeId) ComputedValues(group) {
    switch (group) {
        .box_style => {
            const parent = node.parent(sc.env);
            // parent_blockifies=false here: cascade-time computation doesn't
            // know layout-time parent flex/grid context. BoxGen.analyzeNode
            // passes the real flag when it computes used_box_style.
            const computed_value, _ = if (parent == null) // TODO: Should check for equality with the root node instead
                solve.boxStyle(specified, .root, false)
            else
                solve.boxStyle(specified, .not_root, false);
            return sc.withBoxStyleMetrics(stage, node, computed_value);
        },
        .font => return computeFont(stage, specified, sc, node),
        .content_width, .content_height, .horizontal_edges, .vertical_edges, .insets => {
            return resolveEmLengths(sc.env, group, specified, sc.fontBasisForNode(stage, node));
        },
        .transform => return computeTransform(specified, sc.fontBasisForNode(stage, node)),
        .clip_path => return computeClipPath(specified, sc.fontBasisForNode(stage, node)),
        .filter => return computeFilter(specified, sc.fontBasisForNode(stage, node)),
        .box_shadow => return computeBoxShadow(specified, sc.fontBasisForNode(stage, node)),
        .svg_paint => return computeSvgPaint(specified, sc.resolvedFontSizePxForNode(stage, node), rootFontSizePx(stage, sc, node)),
        .text_decoration => return computeTextDecoration(specified, .of(sc.resolvedFontSizePxForNode(stage, node), rootFontSizePx(stage, sc, node))),
        .outline => return computeOutline(sc.env, specified, .of(sc.resolvedFontSizePxForNode(stage, node), rootFontSizePx(stage, sc, node))),
        .multicol => return computeMulticol(sc.env, specified, sc.fontBasisForNode(stage, node)),
        .text_shadow => return computeTextShadow(specified, sc.fontBasisForNode(stage, node)),
        .border_radii => {
            var v = specified;
            const basis = sc.fontBasisForNode(stage, node);
            inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }) |name| @field(v, name) = @field(v, name).resolveEm(basis);
            return v;
        },
        else => return specified,
    }
}
