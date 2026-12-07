//! Query containers and the conditions of `@container` rules (CSS Conditional 5 §5,
//! formerly CSS Containment 3).
//!
//! A style rule inside `@container` applies to an element only if the rule's
//! <container-condition> is true for the element's *query container*: the nearest
//! ancestor (for a pseudo-element: its originating element, or an ancestor of it)
//! that has the condition's name, if it gives one, and is a container on the axes the
//! condition's size features read (§5.3).
//!
//! The answer depends on the container's laid-out size, so style depends on layout.
//! Size containment (§5.1: `container-type: inline-size | size`) makes a container's
//! size on the queried axes independent of its contents, which orders the work from
//! the outside in: the cascade reads the containers as the last layout left them
//! (`Environment.containers`), and a host repeats restyle and layout while `update`
//! reports containers that changed — every pass settles one more level of nested
//! containers. Before the first layout there are no containers: every container
//! query is unknown, and its rules do not apply.

const std = @import("std");
const Allocator = std.mem.Allocator;

const zss = @import("zss.zig");
const BoxTree = zss.BoxTree;
const Environment = zss.Environment;
const NodeId = Environment.NodeId;
const media = zss.media;
const types = zss.values.types;
const Unit = zss.math.Unit;

/// One query container, as of the last layout.
pub const Entry = struct {
    type: types.ContainerType,
    names: types.ContainerNames,
    /// Whether the element has a principal box that takes size containment (a block
    /// box: size containment has no effect on an inline box, CSS Contain 2 §3.1).
    /// Without one its size features are unknown.
    has_box: bool,
    /// Its content box, in layout units.
    width: Unit,
    height: Unit,
    font_size_px: f32,
};

/// The query containers of a document: every element whose computed `container-type`
/// is not `normal` or whose `container-name` is not `none`.
pub const Map = struct {
    entries: std.AutoHashMapUnmanaged(NodeId, Entry) = .empty,
    root_font_size_px: f32 = 16,

    pub fn deinit(map: *Map, allocator: Allocator) void {
        map.entries.deinit(allocator);
    }

    pub fn clear(map: *Map) void {
        map.entries.clearRetainingCapacity();
        map.root_font_size_px = 16;
    }
};

/// The <container-condition> of one `@container` rule (§5): `[ <container-name> ]?
/// <container-query>`. An id is an index + 1 into a cascade source's conditions
/// (`zss.cascade.Source.container_conditions`); 0 is "none".
pub const Condition = struct {
    /// The condition of the `@container` rule this one is nested in (both must hold,
    /// each for its own query container), or 0.
    parent: Id = 0,
    /// The <container-name>, in the source's condition arena.
    name: ?[]const u8 = null,
    /// The <container-query>, in the source's condition arena.
    query: media.Condition,
    /// The axes its size features read.
    axes: media.ContainerAxes,

    pub const Id = u32;
};

/// Whether the condition `id` of `conditions`, and every condition it is nested in,
/// is true for `node` — for one of `node`'s pseudo-elements when `pseudo` is set
/// (its originating element may be the query container).
pub fn holds(env: *const Environment, conditions: []const Condition, id: Condition.Id, node: NodeId, pseudo: bool, allocator: Allocator) bool {
    var current = id;
    while (current != 0) {
        const condition = &conditions[current - 1];
        if (!holdsOne(env, condition, node, pseudo, allocator)) return false;
        current = condition.parent;
    }
    return true;
}

fn holdsOne(env: *const Environment, condition: *const Condition, node: NodeId, pseudo: bool, allocator: Allocator) bool {
    const map = &env.containers;
    // §5.3: "If the <container-query> contains unknown or unsupported container
    // features, no query container will be selected for that <container-condition>."
    if (condition.axes.unknown) return false;
    if (map.entries.count() == 0) return false;
    var ancestor: ?NodeId = if (pseudo) node else node.parent(env);
    while (ancestor) |candidate| : (ancestor = candidate.parent(env)) {
        const entry = map.entries.getPtr(candidate) orelse continue;
        // §5.3: among the ancestor query containers with the name, the nearest one
        // that is a container for all the query's features.
        if (condition.name) |name| if (!env.containerNamesInclude(entry.names, name)) continue;
        if (condition.axes.inline_axis and !entry.type.inlineAxis()) continue;
        if (condition.axes.block_axis and !entry.type.blockAxis()) continue;
        const upp: f32 = @floatFromInt(zss.math.units_per_pixel);
        return media.containerQueryHolds(condition.query, allocator, .{
            .width_px = if (entry.has_box and entry.type.inlineAxis()) @as(f32, @floatFromInt(entry.width)) / upp else null,
            .height_px = if (entry.has_box and entry.type.blockAxis()) @as(f32, @floatFromInt(entry.height)) / upp else null,
            .font_size_px = entry.font_size_px,
            .root_font_size_px = map.root_font_size_px,
            .viewport_width_px = @floatFromInt(env.viewport_width_px),
            .viewport_height_px = @floatFromInt(env.viewport_height_px),
        });
    }
    // No eligible query container: the query is unknown.
    return false;
}

/// `a` and `b` are the same as query containers (neither is one, or both are with
/// equal type, names, box, size and font size): what `ownSignature` hashes.
pub fn sameOwn(env: *const Environment, a: NodeId, b: NodeId) bool {
    const ea = env.containers.entries.get(a);
    const eb = env.containers.entries.get(b);
    if (ea == null or eb == null) return ea == null and eb == null;
    const x = ea.?;
    const y = eb.?;
    return x.type == y.type and x.names == y.names and x.has_box == y.has_box and
        x.width == y.width and x.height == y.height and x.font_size_px == y.font_size_px;
}

/// A hash of what `node` is as a query container (0: it is none): the part of an
/// element that its pseudo-elements' container queries can read.
pub fn ownSignature(env: *const Environment, node: NodeId) u64 {
    const entry = env.containers.entries.get(node) orelse return 0;
    var hasher = std.hash.Wyhash.init(0x51ed270b);
    hasher.update(std.mem.asBytes(&@as(u32, @intFromEnum(entry.type))));
    hasher.update(std.mem.asBytes(&@as(u32, @intFromEnum(entry.names))));
    hasher.update(std.mem.asBytes(&@as(u32, @intFromBool(entry.has_box))));
    hasher.update(std.mem.asBytes(&entry.width));
    hasher.update(std.mem.asBytes(&entry.height));
    hasher.update(std.mem.asBytes(&entry.font_size_px));
    return hasher.final() | 1;
}

/// Read the document's query containers from the layout `box_tree` (its computed
/// values and boxes) into `env.containers`. `changed` receives every element that
/// became, stopped being or changed as a query container — its type, names, size on
/// an axis it is a container on, or font size (what `em` in a query resolves
/// against): the container queries of its descendants and of its own pseudo-elements
/// may answer differently. `root_changed` is set when the root font size (`rem` in a
/// query) changed: every query of the document may.
pub fn update(env: *Environment, box_tree: *const BoxTree, allocator: Allocator, changed: *std.ArrayListUnmanaged(NodeId), root_changed: *bool) !void {
    const map = &env.containers;
    var seen: std.AutoHashMapUnmanaged(NodeId, void) = .empty;
    defer seen.deinit(allocator);
    root_changed.* = false;

    const root = env.root_node orelse {
        var it = map.entries.keyIterator();
        while (it.next()) |key| try changed.append(allocator, key.*);
        map.clear();
        return;
    };
    const styles = &box_tree.computed_styles;
    if (styles.get(root)) |values| if (values.font) |font| {
        const px = font.font_size.px_val();
        if (px != map.root_font_size_px) {
            if (map.entries.count() != 0) root_changed.* = true;
            map.root_font_size_px = px;
        }
    };

    // The elements, in tree order.
    var node: ?NodeId = root;
    while (node) |n| {
        visit: {
            if (env.getNodeProperty(.category, n) != .element) break :visit;
            const values = styles.get(n) orelse break :visit;
            const box_style = values.box_style.?;
            if (box_style.container_type == .normal and box_style.container_name == .none) break :visit;
            // Its pseudo-elements are nodes too, and no containers.
            if (env.pseudoLink(n) != null) break :visit;
            var entry: Entry = .{
                .type = box_style.container_type,
                .names = box_style.container_name,
                .has_box = false,
                .width = 0,
                .height = 0,
                .font_size_px = if (values.font) |font| font.font_size.px_val() else 16,
            };
            // No size containment (a table, an internal table box, an inline box):
            // the size depends on the contents, and is no answer to a query.
            if (entry.type.containment(box_style.display) != .normal) if (box_tree.node_to_generated_box.get(n)) |generated| switch (generated) {
                .block_ref => |ref| {
                    const size = box_tree.getSubtree(ref.subtree).view().items(.box_offsets)[ref.index].content_size;
                    entry.has_box = true;
                    // Only the axes it is a container on can be queried (and only
                    // they are independent of its contents).
                    if (entry.type.inlineAxis()) entry.width = size.w;
                    if (entry.type.blockAxis()) entry.height = size.h;
                },
                else => {},
            };
            try seen.put(allocator, n, {});
            const gop = try map.entries.getOrPut(env.allocator, n);
            if (!gop.found_existing or !std.meta.eql(gop.value_ptr.*, entry)) try changed.append(allocator, n);
            gop.value_ptr.* = entry;
        }
        // Next in tree order. The descendants of a `display: none` element have no
        // computed values, and are skipped by `styles.get`.
        if (n.firstChild(env)) |child| {
            node = child;
            continue;
        }
        var up: ?NodeId = n;
        node = null;
        while (up) |u| : (up = u.parent(env)) {
            if (u.nextSibling(env)) |sibling| {
                node = sibling;
                break;
            }
        }
    }

    // Elements that are no containers any more (or left the document).
    if (seen.count() != map.entries.count()) {
        var gone: std.ArrayListUnmanaged(NodeId) = .empty;
        defer gone.deinit(allocator);
        var it = map.entries.keyIterator();
        while (it.next()) |key| if (!seen.contains(key.*)) try gone.append(allocator, key.*);
        for (gone.items) |key| {
            _ = map.entries.remove(key);
            try changed.append(allocator, key);
        }
    }
}
