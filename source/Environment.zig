const Environment = @This();

const zss = @import("zss.zig");
const cascade = zss.cascade;
const syntax = zss.syntax;
const Ast = syntax.Ast;
const Declarations = zss.Declarations;
const SourceCode = syntax.SourceCode;
const Stylesheet = zss.Stylesheet;
const Utf8StringInterner = zss.Utf8StringInterner;

const std = @import("std");
const icu = @import("icu");
const assert = std.debug.assert;
const panic = std.debug.panic;
const Allocator = std.mem.Allocator;
const ArrayListUnmanaged = std.ArrayListUnmanaged;
const MultiArrayList = std.MultiArrayList;

allocator: Allocator,

type_names: Utf8StringInterner,
attribute_names: Utf8StringInterner,
id_names: Utf8StringInterner,
class_names: Utf8StringInterner,
attribute_values_insensitive: Utf8StringInterner,
attribute_values_sensitive: Utf8StringInterner,
attribute_values_sensitive_to_insensitive: std.ArrayList(usize),
namespaces: Namespaces,
texts: Texts,
case_options: CaseOptions,
id_class_sensitivity: Utf8StringInterner.Case,

decls: Declarations,
cascade_db: cascade.Database,

document_tree_vtable: *const DocumentTreeVtable,
/// Opaque per-document state for `document_tree_vtable` (e.g. the host's
/// NodeId <-> DOM-node map). Set by the host after the Environment has its
/// final address; zss never reads it except to pass `env` to the vtable.
document_tree_context: ?*anyopaque = null,
next_node_group: ?std.meta.Tag(NodeGroup),
root_node: ?NodeId,
node_properties: NodeProperties,
ids_to_nodes: std.AutoHashMapUnmanaged(IdName, NodeId),
nodes_to_ids: std.AutoHashMapUnmanaged(NodeId, IdName) = .empty,

nodes_to_classes: std.AutoHashMapUnmanaged(NodeId, []const ClassName) = .empty,
nodes_to_attributes: std.AutoHashMapUnmanaged(NodeId, []const NodeAttribute) = .empty,
node_count: u32 = 0,
/// The nodes that are the `::placeholder` of their parent, an input or
/// textarea (CSS Pseudo-Elements 4 §4.2): the host shows the placeholder text as an
/// element of its own and names it here. The cascade gives such a node its parent's
/// `::placeholder` declarations and nothing matched against itself.
placeholder_nodes: std.AutoHashMapUnmanaged(NodeId, void) = .empty,
/// ::before / ::after pseudo-element nodes (CSS Pseudo 4 §2.6) that
/// generate a box, created after the cascade by `createPseudoNodes`. They
/// live in their own node group with node values after the document's, so
/// per-node tables index them like any node; zss owns their tree relations.
/// Only box generation visits them (`boxFirstChild` / `boxNextSibling`):
/// selectors and the document do not see them.
pseudo_group: ?NodeGroup = null,
pseudo_nodes: std.AutoHashMapUnmanaged(cascade.Database.PseudoKey, NodeId) = .empty,
pseudo_links: std.AutoHashMapUnmanaged(usize, PseudoLink) = .empty,
/// NodeId values of discarded ::before / ::after nodes and their text
/// nodes, reused by `createPseudoNodes`.
free_pseudo_values: std.ArrayListUnmanaged(usize) = .empty,
/// The ::marker of each list item that has one (CSS Lists 3 §2, `zss.counters`), by
/// its marker node's value: what its contents are and which UA rules it took.
markers: std.AutoHashMapUnmanaged(usize, Marker) = .empty,
/// The UA declaration blocks of markers (`zss.counters`), parsed once.
marker_ua_blocks: ?[4]zss.Declarations.Block = null,
/// The box tree of each `details` element (HTML §15.5.4, `zss.details`), by the
/// element's value: its summary and its ::details-content node.
details: std.AutoHashMapUnmanaged(usize, Details) = .empty,
/// The UA declaration blocks of `zss.details`, parsed once.
details_ua_blocks: ?[4]zss.Declarations.Block = null,
/// The label node of each `select` element rendered as a drop-down box (HTML
/// §15.5.16, `zss.select`), by the element's value.
selects: std.AutoHashMapUnmanaged(usize, Select) = .empty,
/// The UA declaration blocks of `zss.select`, parsed once.
select_ua_blocks: ?[2]zss.Declarations.Block = null,
/// Anonymous table objects (CSS 2.1 §17.2.1, `zss.table_fixup`): each wrapper node, by
/// its value.
table_wrappers: std.AutoHashMapUnmanaged(usize, TableWrapper) = .empty,
/// A box-tree child that a wrapper holds, by its value: its innermost wrapper.
table_wrapped: std.AutoHashMapUnmanaged(usize, NodeId) = .empty,
/// The wrappers made among the children of a box (an element, a pseudo node or a
/// wrapper), by its value, in order.
table_wrapper_children: std.AutoHashMapUnmanaged(usize, TableWrapperList) = .empty,
/// The UA declaration blocks of `zss.table_fixup`, parsed once.
table_wrapper_ua_blocks: ?[4]zss.Declarations.Block = null,
next_url_id: ?UrlId.Int,
urls_to_images: std.AutoArrayHashMapUnmanaged(UrlId, zss.Images.Handle),
/// The text of a declaration's `url()`, as written (the host records and resolves it):
/// what a computed value is serialized from.
url_texts: std.AutoHashMapUnmanaged(UrlId, []const u8) = .empty,
/// Images by the text of the URL they were loaded for: every url() with that text
/// shows the image, whenever it was declared (`imageForUrl`).
url_text_images: std.StringHashMapUnmanaged(zss.Images.Handle) = .empty,
/// Every gradient a declaration named, once each (by its canonical text).
gradients: std.StringHashMapUnmanaged(*const zss.values.types.Gradient) = .empty,
/// Colors that keep their color space, and color-mix() values with currentcolor
/// (`internFloatColor`, `internColorMix`): declared values point at them.
float_colors: std.StringHashMapUnmanaged(*const zss.values.types.FloatColor) = .empty,
color_mixes: std.StringHashMapUnmanaged(*const zss.values.types.ColorMix) = .empty,
/// Interned `box-shadow` lists (`internShadowList`).
shadow_lists: std.StringHashMapUnmanaged(*const zss.values.types.ShadowList) = .empty,
/// Interned `filter` lists (`internFilterList`).
filter_lists: std.StringHashMapUnmanaged(*const zss.values.types.FilterList) = .empty,
/// `font-variation-settings` lists (`internVariationList`).
variation_lists: std.StringHashMapUnmanaged(*const zss.values.types.VariationList) = .empty,
/// `font-feature-settings` lists (`internFeatureList`).
feature_lists: std.StringHashMapUnmanaged(*const zss.values.types.FeatureList) = .empty,
/// `font-variant-alternates` values (`internAlternates`), by their serialization; the
/// values and their names live in `alternates_arena`.
alternates: std.StringHashMapUnmanaged(*const zss.values.types.Alternates) = .empty,
alternates_arena: std.heap.ArenaAllocator.State = .{},
/// The `@font-feature-values` rules of the document's style sheets (CSS Fonts 4 §6.9),
/// set by the host from `Stylesheet.font_feature_values` before layout; text shaping
/// resolves `font-variant-alternates` names with it.
font_feature_values: ?*const zss.font_feature_values.Table = null,
/// `stroke-dasharray` lists (`internDashList`).
dash_lists: std.StringHashMapUnmanaged(*const zss.values.types.DashList) = .empty,
/// Names of counters and counter styles (<custom-ident>s, case-sensitive) that
/// declarations used: id = index + 1 (`internIdent`; id 0 is `list-item`).
idents: std.ArrayListUnmanaged([]const u8) = .empty,
ident_ids: std.StringHashMapUnmanaged(u32) = .empty,
/// Interned counter-reset / -set / -increment lists (`internCounterList`).
counter_lists: std.StringHashMapUnmanaged(*const zss.values.types.CounterList) = .empty,
/// Interned `content` lists and `quotes` pairs (`internContentList`, `internQuotes`).
content_lists: std.StringHashMapUnmanaged(*const zss.values.types.ContentList) = .empty,
/// `quotes: auto` marks by content language (`zss.quotes`).
quotes_cache: zss.quotes.Cache = .empty,
quote_lists: std.StringHashMapUnmanaged(*const zss.values.types.QuotePairs) = .empty,
/// Interned `<basic-shape>`s of `clip-path` (`internBasicShape`).
basic_shapes: std.StringHashMapUnmanaged(*const zss.values.types.BasicShape) = .empty,
/// Interned transform lists (`internTransformList`).
transform_lists: std.StringHashMapUnmanaged(*const zss.values.types.TransformList) = .empty,
/// Grid identifiers (line and area names): `grid_idents.items[id - 1]` is the name of
/// `id`.
grid_idents: std.ArrayListUnmanaged([]const u8) = .empty,
grid_ident_ids: std.StringHashMapUnmanaged(zss.values.types.GridIdent) = .empty,
/// Every grid track list and `grid-template-areas` value a declaration named, once
/// each (by its canonical text).
grid_track_lists: std.StringHashMapUnmanaged(*const zss.values.types.GridTrackList) = .empty,
grid_areas: std.StringHashMapUnmanaged(*const zss.values.types.GridAreas) = .empty,

/// Viewport dimensions in CSS pixels, used for @media query evaluation.
/// Set to 0 to disable media query filtering (all @media blocks included).
viewport_width_px: u32 = 0,
viewport_height_px: u32 = 0,
/// True once the host has set the viewport (a 0×0 viewport is then real —
/// an iframe sized to nothing — not "unknown"). While false, every @media
/// block is included.
viewport_configured: bool = false,
/// The media type and user preferences media queries are evaluated for, next
/// to the viewport (`mediaDevice`).
media_settings: MediaSettings = .{},
/// Names of the registered custom fonts, matched ASCII case-insensitively
/// (lifetime owned by caller): the @font-face families and the system
/// families `system_fonts` registered. `.custom = i` is `custom_font_names[i]`.
custom_font_names: []const []const u8 = &.{},
/// The host's installed fonts. A <family-name> no @font-face rule defines is
/// available when the system has a font for it (CSS Fonts 4 §5.1); the host
/// decides that and registers the family as a custom font (appending it to
/// `custom_font_names`), returning its index. Null: no system fonts.
system_fonts: ?SystemFonts = null,
/// Bit i: some parsed `font-family` value resolved to `custom_font_names[i]`
/// (its first available family) — the custom fonts style rules refer to
/// (CSS Fonts 4 §4.9: only those may be downloaded).
custom_fonts_referenced: u32 = 0,
/// Bit i: the custom family `custom_font_names[i]` has no font loaded yet (the host's
/// font loading, CSS Fonts 4 §4.4): a `font-family` value skips it, as an unavailable
/// family, and records it as `pending` (the text uses the next family meanwhile).
custom_fonts_pending: u32 = 0,
/// How many of `custom_font_names` (the first ones) are @font-face families; the
/// others are installed families the host registered.
font_face_families: usize = 0,
/// The distinct font chains (`zss.values.types.FontChain`), indexed by id - 1.
font_chains: std.ArrayListUnmanaged([]const zss.values.types.FontFamily) = .empty,
font_chain_ids: std.StringHashMapUnmanaged(u32) = .empty,
/// The distinct specified font-family lists, serialized (CSSOM), indexed by
/// `FontFamilyList` - 1 (`zss.values.types.FontFamilyList`).
font_family_lists: std.ArrayListUnmanaged([]const u8) = .empty,
/// The serializations of the `animation-*` values in use; an `AnimationValue` is an index + 1.
animation_values: std.ArrayListUnmanaged([]const u8) = .empty,
/// A `transition-*` declaration was parsed into this environment: elements may have
/// transitions (CSS Transitions 1), and the host runs its style change events.
transitions_declared: bool = false,
animation_value_ids: std.StringHashMapUnmanaged(u32) = .empty,
/// The distinct `container-name` lists in use, each as its names joined with a NUL
/// (an identifier holds none); a `ContainerNames` is an index + 1.
container_name_lists: std.ArrayListUnmanaged([]const u8) = .empty,
container_name_list_ids: std.StringHashMapUnmanaged(u32) = .empty,
/// `will-change` lists as written (`internWillChange`), and their ids.
will_change_lists: std.ArrayListUnmanaged([]const u8) = .empty,
will_change_list_ids: std.StringHashMapUnmanaged(u32) = .empty,
/// The document's query containers as of its last layout (`zss.containers`).
containers: zss.containers.Map = .{},
/// The last remembered sizes of elements (CSS Sizing 4 §5.2.1): content-box width and
/// height in layout units, by node. The host records them at ResizeObserver timing
/// and keeps them across layouts; an element with `contain-intrinsic-*: auto` that
/// skips its contents takes them as its explicit intrinsic inner size.
last_remembered: std.AutoHashMapUnmanaged(NodeId, [2]zss.math.Unit) = .empty,
/// A declaration with `contain-intrinsic-*: auto` was parsed: the host has sizes to
/// remember (§5.2.1). Never reset by a parse without one.
uses_contain_intrinsic_auto: bool = false,
font_family_list_ids: std.StringHashMapUnmanaged(u32) = .empty,
/// The math-function values (calc(), min(), ...) that did not fold to a
/// plain length or percentage at parse time.
calc: zss.values.calc.Table = .{},
/// "property:text" → the declaration block that parsing the var()-
/// substituted text gave (null: no valid declaration), shared by every
/// element and every cascade run (`zss.custom_properties`). Declaration
/// blocks are immutable once closed, so a block stays valid however often
/// the cascade re-runs. Each key is the tail of an allocation that starts
/// two bytes earlier ("x{" + key + "}").
substituted_blocks: std.StringHashMapUnmanaged(?Declarations.Block) = .empty,
/// The registered custom properties (CSS Properties and Values API 1), by name
/// without the `--`: set by the host before the cascade (the `@property` rules'
/// `Stylesheet.registrations`, then `CSS.registerProperty()`'s, which win, §3).
/// The registrations' strings are the host's; this map is the environment's.
registered: std.StringArrayHashMapUnmanaged(zss.registered_properties.Registration) = .empty,
testing: Testing,

pub const CaseOptions = struct {
    type_names: Utf8StringInterner.Case,
    attribute_names: Utf8StringInterner.Case,
    attribute_values: Utf8StringInterner.Case,

    pub const all_insensitive: CaseOptions = .{
        .type_names = .insensitive,
        .attribute_names = .insensitive,
        .attribute_values = .insensitive,
    };
};

/// Corresponds to the DOM concept of a [document's mode](https://dom.spec.whatwg.org/#concept-document-quirks).
pub const DomQuirksMode = enum {
    no_quirks,
    quirks,
    limited_quirks,
};

pub const SystemFonts = struct {
    ctx: *anyopaque,
    /// The custom font index of the installed family `name` (as written,
    /// unquoted), registering it on first use; null when no installed font
    /// is that family or no index is left.
    find: *const fn (ctx: *anyopaque, env: *Environment, name: []const u8) ?u8,
};

pub fn init(
    allocator: Allocator,
    document_tree_vtable: *const DocumentTreeVtable,
    case_options: CaseOptions,
    /// If the document is not a DOM document, set to `no_quirks`.
    dom_quirks_mode: DomQuirksMode,
) Environment {
    const id_class_sensitivity: Utf8StringInterner.Case = switch (dom_quirks_mode) {
        .no_quirks, .limited_quirks => .sensitive,
        .quirks => .insensitive,
    };

    return Environment{
        .allocator = allocator,

        .type_names = .init(.{
            .max_size = TypeName.max_unique_values,
            .case = case_options.type_names,
        }),
        .attribute_names = .init(.{
            .max_size = AttributeName.max_unique_values,
            .case = case_options.attribute_names,
        }),
        .id_names = .init(.{
            .max_size = IdName.max_unique_values,
            .case = id_class_sensitivity,
        }),
        .class_names = .init(.{
            .max_size = ClassName.max_unique_values,
            .case = id_class_sensitivity,
        }),
        .attribute_values_insensitive = .init(.{
            .max_size = AttributeValue.max_unique_values,
            .case = .insensitive,
        }),
        .attribute_values_sensitive = .init(.{
            .max_size = AttributeValue.max_unique_values,
            .case = .sensitive,
        }),
        .attribute_values_sensitive_to_insensitive = .empty,
        .namespaces = .{},
        .texts = .{},
        .case_options = case_options,
        .id_class_sensitivity = id_class_sensitivity,

        .decls = .{},
        .cascade_db = .{},

        .document_tree_vtable = document_tree_vtable,
        .next_node_group = 0,
        .root_node = null,
        .node_properties = .{},
        .ids_to_nodes = .empty,
        .nodes_to_ids = .empty,
        .nodes_to_classes = .empty,

        .next_url_id = 0,
        .urls_to_images = .empty,

        .testing = .{},
    };
}

pub fn deinit(env: *Environment) void {
    env.registered.deinit(env.allocator);
    env.type_names.deinit(env.allocator);
    env.attribute_names.deinit(env.allocator);
    env.id_names.deinit(env.allocator);
    env.class_names.deinit(env.allocator);
    env.attribute_values_insensitive.deinit(env.allocator);
    env.attribute_values_sensitive.deinit(env.allocator);
    env.attribute_values_sensitive_to_insensitive.deinit(env.allocator);
    env.namespaces.deinit(env.allocator);
    env.texts.deinit(env.allocator);

    env.decls.deinit(env.allocator);
    env.cascade_db.deinit(env.allocator);

    env.node_properties.deinit(env.allocator);
    env.pseudo_nodes.deinit(env.allocator);
    env.pseudo_links.deinit(env.allocator);
    env.placeholder_nodes.deinit(env.allocator);
    env.free_pseudo_values.deinit(env.allocator);
    env.markers.deinit(env.allocator);
    env.details.deinit(env.allocator);
    env.selects.deinit(env.allocator);
    {
        var it = env.table_wrappers.valueIterator();
        while (it.next()) |w| w.run.deinit(env.allocator);
        var lit = env.table_wrapper_children.valueIterator();
        while (lit.next()) |l| l.list.deinit(env.allocator);
    }
    env.table_wrappers.deinit(env.allocator);
    env.table_wrapped.deinit(env.allocator);
    env.table_wrapper_children.deinit(env.allocator);
    env.ids_to_nodes.deinit(env.allocator);
    env.nodes_to_ids.deinit(env.allocator);
    // Free the class name slices stored in nodes_to_classes, then the map itself.
    {
        var it = env.nodes_to_classes.valueIterator();
        while (it.next()) |val| {
            env.allocator.free(val.*);
        }
        env.nodes_to_classes.deinit(env.allocator);
    }
    // Free the attribute slices stored in nodes_to_attributes, then the map itself.
    {
        var it = env.nodes_to_attributes.valueIterator();
        while (it.next()) |val| {
            env.allocator.free(val.*);
        }
        env.nodes_to_attributes.deinit(env.allocator);
    }

    env.urls_to_images.deinit(env.allocator);
    {
        var it = env.url_text_images.keyIterator();
        while (it.next()) |key| env.allocator.free(key.*);
        env.url_text_images.deinit(env.allocator);
    }
    {
        var it = env.gradients.iterator();
        while (it.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.stops);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.gradients.deinit(env.allocator);
    }
    inline for (.{ &env.float_colors, &env.color_mixes }) |map| {
        var it = map.iterator();
        while (it.next()) |entry| {
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        map.deinit(env.allocator);
    }
    {
        var it = env.shadow_lists.iterator();
        while (it.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.shadows);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.shadow_lists.deinit(env.allocator);
    }
    {
        var it = env.filter_lists.iterator();
        while (it.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.functions);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.filter_lists.deinit(env.allocator);
    }
    {
        var it = env.variation_lists.iterator();
        while (it.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.variations);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.variation_lists.deinit(env.allocator);
    }
    {
        var it = env.feature_lists.iterator();
        while (it.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.features);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.feature_lists.deinit(env.allocator);
    }
    env.alternates.deinit(env.allocator);
    env.alternates_arena.promote(env.allocator).deinit();
    {
        var it = env.dash_lists.iterator();
        while (it.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.values);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.dash_lists.deinit(env.allocator);
    }
    {
        for (env.idents.items) |name| env.allocator.free(name);
        env.idents.deinit(env.allocator);
        env.ident_ids.deinit(env.allocator);
        var it = env.counter_lists.iterator();
        while (it.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.entries);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.counter_lists.deinit(env.allocator);
    }
    {
        var it = env.content_lists.iterator();
        while (it.next()) |entry| {
            const l = entry.value_ptr.*;
            env.allocator.free(l.items.ptr[0 .. l.items.len + l.alt.len]);
            env.allocator.destroy(l);
            env.allocator.free(entry.key_ptr.*);
        }
        env.content_lists.deinit(env.allocator);
        var qt = env.quote_lists.iterator();
        while (qt.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.pairs);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.quote_lists.deinit(env.allocator);
        var kt = env.quotes_cache.keyIterator();
        while (kt.next()) |k| env.allocator.free(k.*);
        env.quotes_cache.deinit(env.allocator);
    }
    {
        var it = env.basic_shapes.iterator();
        while (it.next()) |entry| {
            switch (entry.value_ptr.*.*) {
                .polygon => |p| env.allocator.free(p.points),
                .path => |p| env.allocator.free(p.segments),
                else => {},
            }
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.basic_shapes.deinit(env.allocator);
    }
    {
        var it = env.transform_lists.iterator();
        while (it.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.functions);
            env.allocator.free(entry.value_ptr.*.names);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.transform_lists.deinit(env.allocator);
    }
    {
        for (env.grid_idents.items) |name| env.allocator.free(name);
        env.grid_idents.deinit(env.allocator);
        env.grid_ident_ids.deinit(env.allocator);
        var lists = env.grid_track_lists.iterator();
        while (lists.next()) |entry| {
            const list = entry.value_ptr.*;
            env.allocator.free(list.leading);
            env.allocator.free(list.repeated);
            env.allocator.free(list.trailing);
            env.allocator.free(list.names);
            env.allocator.free(list.repeats);
            env.allocator.destroy(list);
            env.allocator.free(entry.key_ptr.*);
        }
        env.grid_track_lists.deinit(env.allocator);
        var areas = env.grid_areas.iterator();
        while (areas.next()) |entry| {
            env.allocator.free(entry.value_ptr.*.areas);
            env.allocator.destroy(entry.value_ptr.*);
            env.allocator.free(entry.key_ptr.*);
        }
        env.grid_areas.deinit(env.allocator);
    }
    {
        var it = env.url_texts.valueIterator();
        while (it.next()) |text| env.allocator.free(text.*);
        env.url_texts.deinit(env.allocator);
    }
    for (env.font_family_lists.items) |text| env.allocator.free(text);
    env.font_family_lists.deinit(env.allocator);
    for (env.font_chains.items) |chain| env.allocator.free(chain);
    env.font_chains.deinit(env.allocator);
    var chain_keys = env.font_chain_ids.keyIterator();
    while (chain_keys.next()) |key| env.allocator.free(key.*);
    env.font_chain_ids.deinit(env.allocator);
    for (env.animation_values.items) |text| env.allocator.free(text);
    env.animation_values.deinit(env.allocator);
    env.animation_value_ids.deinit(env.allocator);
    for (env.container_name_lists.items) |text| env.allocator.free(text);
    env.container_name_lists.deinit(env.allocator);
    env.container_name_list_ids.deinit(env.allocator);
    for (env.will_change_lists.items) |text| env.allocator.free(text);
    env.will_change_lists.deinit(env.allocator);
    env.will_change_list_ids.deinit(env.allocator);
    env.containers.deinit(env.allocator);
    env.last_remembered.deinit(env.allocator);
    env.font_family_list_ids.deinit(env.allocator);
    env.calc.deinit(env.allocator);
    {
        var it = env.substituted_blocks.keyIterator();
        while (it.next()) |key| {
            const start = key.ptr - 2;
            env.allocator.free(start[0 .. key.len + 3]);
        }
        env.substituted_blocks.deinit(env.allocator);
    }
}

/// The id of the serialized font-family list `text`, interning it.
pub fn internFontFamilyList(env: *Environment, text: []const u8) !zss.values.types.FontFamilyList {
    const gop = try env.font_family_list_ids.getOrPut(env.allocator, text);
    if (!gop.found_existing) {
        errdefer _ = env.font_family_list_ids.remove(text);
        const owned = try env.allocator.dupe(u8, text);
        errdefer env.allocator.free(owned);
        try env.font_family_lists.append(env.allocator, owned);
        gop.key_ptr.* = owned;
        gop.value_ptr.* = @intCast(env.font_family_lists.items.len);
    }
    return @enumFromInt(gop.value_ptr.*);
}

/// The id of the font chain `families`, interning it.
pub fn internFontChain(env: *Environment, families: []const zss.values.types.FontFamily) !zss.values.types.FontChain {
    // Keyed by two bytes a family (tag, custom index): a union's unused payload
    // bytes are undefined.
    var key_buf: [64]u8 = undefined;
    if (families.len * 2 > key_buf.len) return error.OutOfMemory;
    for (families, 0..) |family, i| {
        key_buf[2 * i] = @intFromEnum(std.meta.activeTag(family));
        key_buf[2 * i + 1] = switch (family) {
            .custom => |idx| idx,
            else => 0,
        };
    }
    const key = key_buf[0 .. families.len * 2];
    if (env.font_chain_ids.get(key)) |id| return @enumFromInt(id);
    const owned = try env.allocator.dupe(zss.values.types.FontFamily, families);
    errdefer env.allocator.free(owned);
    const owned_key = try env.allocator.dupe(u8, key);
    errdefer env.allocator.free(owned_key);
    try env.font_chains.append(env.allocator, owned);
    errdefer _ = env.font_chains.pop();
    const id: u32 = @intCast(env.font_chains.items.len);
    try env.font_chain_ids.put(env.allocator, owned_key, id);
    return @enumFromInt(id);
}

/// The families of a font chain.
pub fn fontChain(env: *const Environment, chain: zss.values.types.FontChain) []const zss.values.types.FontFamily {
    if (chain == .initial) return &.{.serif};
    return env.font_chains.items[@intFromEnum(chain) - 1];
}

/// Intern the serialization of an `animation-*` longhand's value.
pub fn internAnimationValue(env: *Environment, text: []const u8) !zss.values.types.AnimationValue {
    const gop = try env.animation_value_ids.getOrPut(env.allocator, text);
    if (!gop.found_existing) {
        errdefer _ = env.animation_value_ids.remove(text);
        const owned = try env.allocator.dupe(u8, text);
        errdefer env.allocator.free(owned);
        try env.animation_values.append(env.allocator, owned);
        gop.key_ptr.* = owned;
        gop.value_ptr.* = @intCast(env.animation_values.items.len);
    }
    return @enumFromInt(gop.value_ptr.*);
}

/// Intern a `container-name` list: its names joined with a NUL.
pub fn internContainerNames(env: *Environment, joined: []const u8) !zss.values.types.ContainerNames {
    const gop = try env.container_name_list_ids.getOrPut(env.allocator, joined);
    if (!gop.found_existing) {
        errdefer _ = env.container_name_list_ids.remove(joined);
        const owned = try env.allocator.dupe(u8, joined);
        errdefer env.allocator.free(owned);
        try env.container_name_lists.append(env.allocator, owned);
        gop.key_ptr.* = owned;
        gop.value_ptr.* = @intCast(env.container_name_lists.items.len);
    }
    return @enumFromInt(gop.value_ptr.*);
}

/// A `will-change` list as serialized (`a, b`), interned.
pub fn internWillChange(env: *Environment, text: []const u8) !zss.values.types.WillChangeList {
    const gop = try env.will_change_list_ids.getOrPut(env.allocator, text);
    if (!gop.found_existing) {
        errdefer _ = env.will_change_list_ids.remove(text);
        const owned = try env.allocator.dupe(u8, text);
        errdefer env.allocator.free(owned);
        try env.will_change_lists.append(env.allocator, owned);
        gop.key_ptr.* = owned;
        gop.value_ptr.* = @intCast(env.will_change_lists.items.len);
    }
    return @enumFromInt(gop.value_ptr.*);
}

/// The serialized `will-change` value: `auto`, or the items as written.
pub fn willChangeText(env: *const Environment, list: zss.values.types.WillChangeList) []const u8 {
    if (list == .auto) return "auto";
    return env.will_change_lists.items[@intFromEnum(list) - 1];
}

/// The names of a `container-name` value, joined with a NUL; empty for `none`.
pub fn containerNames(env: *const Environment, names: zss.values.types.ContainerNames) []const u8 {
    if (names == .none) return "";
    return env.container_name_lists.items[@intFromEnum(names) - 1];
}

/// Whether the `container-name` value `names` holds `name`.
pub fn containerNamesInclude(env: *const Environment, names: zss.values.types.ContainerNames, name: []const u8) bool {
    var it = std.mem.splitScalar(u8, env.containerNames(names), 0);
    while (it.next()) |one| if (one.len != 0 and std.mem.eql(u8, one, name)) return true;
    return false;
}

/// The serialization of an `animation-*` value, or null for the initial value.
pub fn animationValueText(env: *const Environment, value: zss.values.types.AnimationValue) ?[]const u8 {
    if (value == .initial) return null;
    return env.animation_values.items[@intFromEnum(value) - 1];
}

/// The serialized font-family list, or null for the initial value.
pub fn fontFamilyListText(env: *const Environment, list: zss.values.types.FontFamilyList) ?[]const u8 {
    if (list == .initial) return null;
    return env.font_family_lists.items[@intFromEnum(list) - 1];
}

pub const Namespaces = struct {
    // TODO: Consider using zss.Utf8StringInterner
    map: std.StringArrayHashMapUnmanaged(void) = .empty,

    /// A handle to an interned namespace string.
    pub const Id = enum(u8) {
        /// Represents the null namespace, a.k.a. no namespace.
        none = max_unique_values,
        /// Not a valid namespace id. This value is used in selectors to represent any namespace.
        any = max_unique_values + 1,
        _,

        pub const max_unique_values = (1 << 8) - 2;
    };

    pub fn deinit(namespaces: *Namespaces, allocator: Allocator) void {
        for (namespaces.map.keys()) |key| {
            allocator.free(key);
        }
        namespaces.map.deinit(allocator);
    }
};

pub const NamespaceLocation = union(enum) {
    string_token: SourceCode.Location,
    url_token: SourceCode.Location,
};

pub fn addNamespaceFromToken(env: *Environment, ns_location: NamespaceLocation, source_code: SourceCode) !Namespaces.Id {
    try env.namespaces.map.ensureUnusedCapacity(env.allocator, 1);
    const namespace = switch (ns_location) {
        .string_token => |location| try source_code.copyString(location, .{ .allocator = env.allocator }),
        .url_token => |location| try source_code.copyUrl(location, .{ .allocator = env.allocator }),
    };
    if (namespace.len == 0) {
        env.allocator.free(namespace);
        // TODO: Does an empty URL represent the null namespace?
        return .none;
    }
    const gop_result = env.namespaces.map.getOrPutAssumeCapacity(namespace);
    if (gop_result.index >= @intFromEnum(Namespaces.Id.none)) {
        env.allocator.free(namespace);
        env.namespaces.map.orderedRemoveAt(gop_result.index);
        return error.MaxNamespaceLimitReached;
    }
    if (gop_result.found_existing) {
        env.allocator.free(namespace);
    }
    return @enumFromInt(gop_result.index);
}

/// A handle to an interned type name string.
pub const TypeName = enum(u20) {
    /// A type name that compares as not equal to any other type name (including other anonymous type names).
    anonymous = max_unique_values,
    /// Not a valid type name. This value is used in selectors to represent the '*' type name selector.
    any = max_unique_values + 1,
    _,

    pub const max_unique_values = (1 << 20) - 2;
};

pub fn addTypeName(
    env: *Environment,
    /// The location of an <ident-token>.
    identifier: SourceCode.Location,
    source_code: SourceCode,
) !TypeName {
    const index = switch (env.case_options.type_names) {
        inline else => |case| try env.type_names.addFromIdentToken(case, env.allocator, identifier, source_code),
    };
    const type_name: TypeName = @enumFromInt(index);
    assert(type_name != .anonymous);
    assert(type_name != .any);
    return type_name;
}

/// A handle to an interned attribute name string.
pub const AttributeName = enum(u20) {
    /// An attribute name that compares as not equal to any other attribute name (including other anonymous attribute names).
    anonymous = max_unique_values,
    _,

    pub const max_unique_values = (1 << 20) - 1;
};

pub fn addAttributeName(
    env: *Environment,
    /// The location of an <ident-token>.
    identifier: SourceCode.Location,
    source_code: SourceCode,
) !AttributeName {
    const index = switch (env.case_options.type_names) {
        inline else => |case| try env.attribute_names.addFromIdentToken(case, env.allocator, identifier, source_code),
    };
    const attribute_name: AttributeName = @enumFromInt(index);
    assert(attribute_name != .anonymous);
    return attribute_name;
}

/// A handle to an interned ID string.
pub const IdName = enum(u32) {
    _,
    pub const max_unique_values = 1 << 32;
};

pub fn addIdName(
    env: *Environment,
    /// The location of an ID <hash-token>.
    hash_id: SourceCode.Location,
    source_code: SourceCode,
) !IdName {
    const index = switch (env.id_class_sensitivity) {
        inline else => |case| try env.id_names.addFromHashIdToken(case, env.allocator, hash_id, source_code),
    };
    return @enumFromInt(index);
}

/// A handle to an interned class name string.
pub const ClassName = enum(u32) {
    _,
    pub const max_unique_values = 1 << 32;
};

pub fn addClassName(
    env: *Environment,
    /// The location of an <ident-token>.
    identifier: SourceCode.Location,
    source_code: SourceCode,
) !ClassName {
    const index = switch (env.id_class_sensitivity) {
        inline else => |case| try env.class_names.addFromIdentToken(case, env.allocator, identifier, source_code),
    };
    return @enumFromInt(index);
}

pub const AttributeValue = enum(u32) {
    _,
    const max_unique_values = 1 << 32;
};

pub fn addAttributeValueFromIdentToken(
    env: *Environment,
    /// The location of an <ident-token>.
    identifier: SourceCode.Location,
    source_code: SourceCode,
) !AttributeValue {
    return env.addAttributeValueFromToken(Utf8StringInterner.addFromIdentToken, identifier, source_code);
}

pub fn addAttributeValueFromStringToken(
    env: *Environment,
    /// The location of a <string-token>.
    string: SourceCode.Location,
    source_code: SourceCode,
) !AttributeValue {
    return env.addAttributeValueFromToken(Utf8StringInterner.addFromStringToken, string, source_code);
}

fn addAttributeValueFromToken(
    env: *Environment,
    comptime addFromToken: anytype,
    location: SourceCode.Location,
    source_code: SourceCode,
) !AttributeValue {
    switch (env.case_options.attribute_values) {
        .insensitive => {
            const index = try addFromToken(&env.attribute_values_insensitive, .insensitive, env.allocator, location, source_code);
            return @enumFromInt(index);
        },
        .sensitive => {
            const index = try addFromToken(&env.attribute_values_sensitive, .sensitive, env.allocator, location, source_code);
            if (index == env.attribute_values_sensitive_to_insensitive.items.len) {
                const index_insensitive = try addFromToken(&env.attribute_values_insensitive, .insensitive, env.allocator, location, source_code);
                try env.attribute_values_sensitive_to_insensitive.append(env.allocator, index_insensitive);
            }
            return @enumFromInt(index);
        },
    }
}

pub fn eqlAttributeValues(env: *const Environment, case: Utf8StringInterner.Case, lhs: AttributeValue, rhs: AttributeValue) bool {
    switch (env.case_options.attribute_values) {
        .insensitive => return lhs == rhs,
        .sensitive => {
            switch (case) {
                .insensitive => {
                    const lhs_insensitive = env.attribute_values_sensitive_to_insensitive.items[@intFromEnum(lhs)];
                    const rhs_insensitive = env.attribute_values_sensitive_to_insensitive.items[@intFromEnum(rhs)];
                    return lhs_insensitive == rhs_insensitive;
                },
                .sensitive => return lhs == rhs,
            }
        },
    }
}

/// True when the interned attribute value is the empty string.
pub fn attributeValueIsEmpty(env: *const Environment, value: AttributeValue) bool {
    const interner = switch (env.case_options.attribute_values) {
        .insensitive => &env.attribute_values_insensitive,
        .sensitive => &env.attribute_values_sensitive,
    };
    const range = interner.indexer.entries.items(.value)[@intFromEnum(value)];
    return range.len == 0;
}

/// Helper to extract attribute value string for substring matching.
/// Allocates a temporary buffer — caller must free the returned slice.
/// The string of `value`, ASCII-lowercased when `case` is insensitive (so
/// that callers compare insensitively with plain equality). `value` indexes
/// the interner the environment's case option interns values in.
/// The string of `value` copied into `buf`, or null when it does not fit
/// (no allocation: for the selector matcher's state queries).
pub fn attributeValueInto(env: *const Environment, value: AttributeValue, buf: []u8) ?[]const u8 {
    const interner = switch (env.case_options.attribute_values) {
        .insensitive => &env.attribute_values_insensitive,
        .sensitive => &env.attribute_values_sensitive,
    };
    const range = interner.indexer.entries.items(.value)[@intFromEnum(value)];
    if (range.len > buf.len) return null;
    var len: usize = 0;
    var it = interner.string.iterator(range.position, range.len);
    while (it.next()) |segment| {
        @memcpy(buf[len..][0..segment.len], segment);
        len += segment.len;
    }
    return buf[0..len];
}

pub fn getAttributeValueString(env: *const Environment, allocator: std.mem.Allocator, value: AttributeValue, case: Utf8StringInterner.Case) ![]u8 {
    const interner = switch (env.case_options.attribute_values) {
        .insensitive => &env.attribute_values_insensitive,
        .sensitive => &env.attribute_values_sensitive,
    };

    const index = @intFromEnum(value);
    const range_entry = interner.indexer.entries.items(.value)[index];
    const range = range_entry;

    // Collect string from segmented storage into a contiguous buffer
    var result = std.ArrayListUnmanaged(u8){};
    errdefer result.deinit(allocator);
    try result.ensureTotalCapacity(allocator, range.len);

    var it = interner.string.iterator(range.position, range.len);
    while (it.next()) |segment| {
        result.appendSliceAssumeCapacity(segment);
    }
    if (case == .insensitive) {
        for (result.items) |*byte| byte.* = std.ascii.toLower(byte.*);
    }

    return try result.toOwnedSlice(allocator);
}

pub const Texts = struct {
    list: std.ArrayListUnmanaged([]const u8) = .empty,
    arena: std.heap.ArenaAllocator.State = .{},

    pub fn deinit(texts: *Texts, allocator: Allocator) void {
        texts.list.deinit(allocator);
        var arena = texts.arena.promote(allocator);
        defer texts.arena = arena.state;
        arena.deinit();
    }
};

pub const TextId = enum(u32) {
    _,
    pub const empty_string: TextId = @enumFromInt(0);
};

pub fn addTextFromStringToken(env: *Environment, string: SourceCode.Location, source_code: SourceCode) !TextId {
    var iterator = source_code.stringTokenIterator(string);
    if (iterator.next() == null) return .empty_string;
    const id = std.math.cast(std.meta.Tag(TextId), try std.math.add(usize, 1, env.texts.list.items.len)) orelse return error.OutOfTexts;

    try env.texts.list.ensureUnusedCapacity(env.allocator, 1);
    var arena = env.texts.arena.promote(env.allocator);
    defer env.texts.arena = arena.state;
    env.texts.list.appendAssumeCapacity(try source_code.copyString(string, .{ .allocator = arena.allocator() })); // TODO: Arena allocation wastes memory here
    return @enumFromInt(id);
}

/// `string` must be UTF-8 encoded.
pub fn addTextFromString(env: *Environment, string: []const u8) !TextId {
    if (string.len == 0) return .empty_string;
    const id = std.math.cast(std.meta.Tag(TextId), try std.math.add(usize, 1, env.texts.list.items.len)) orelse return error.OutOfTexts;

    try env.texts.list.ensureUnusedCapacity(env.allocator, 1);
    var arena = env.texts.arena.promote(env.allocator);
    defer env.texts.arena = arena.state;
    env.texts.list.appendAssumeCapacity(try arena.allocator().dupe(u8, string));
    return @enumFromInt(id);
}

pub fn getText(env: *const Environment, id: TextId) []const u8 {
    const int = @intFromEnum(id);
    if (int == 0) return "";
    return env.texts.list.items[int - 1];
}

/// A unique identifier for each URL.
pub const UrlId = enum(u16) {
    _,
    pub const Int = std.meta.Tag(@This());
};

/// Create a new URL value.
pub fn addUrl(env: *Environment) !UrlId {
    const int = if (env.next_url_id) |*int| int else return error.OutOfUrls;
    defer env.next_url_id = std.math.add(UrlId.Int, int.*, 1) catch null;
    return @enumFromInt(int.*);
}

pub fn setUrlText(env: *Environment, url: UrlId, text: []const u8) !void {
    const copy = try env.allocator.dupe(u8, text);
    errdefer env.allocator.free(copy);
    const entry = try env.url_texts.getOrPut(env.allocator, url);
    if (entry.found_existing) env.allocator.free(entry.value_ptr.*);
    entry.value_ptr.* = copy;
}

pub fn urlText(env: *const Environment, url: UrlId) ?[]const u8 {
    return env.url_texts.get(url);
}

/// The environment's copy of `gradient`: equal gradients are one object, which lives
/// as long as the environment (declared values point at it).
pub fn internGradient(env: *Environment, gradient: zss.values.types.Gradient) !*const zss.values.types.Gradient {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    // Each part printed on its own: `{any}` stops at a depth of 3, below which the
    // position of a radial gradient would not reach the key.
    try w.print("{}", .{gradient.repeating});
    switch (gradient.kind) {
        .linear => |d| try w.print(" linear {any}", .{d}),
        .radial => |r| {
            try w.print(" radial {s}", .{@tagName(r.shape)});
            switch (r.size) {
                .extent => |e| try w.print(" {s}", .{@tagName(e)}),
                .explicit => |v| try w.print(" {any} {any}", .{ v[0], v[1] }),
            }
            for ([_]zss.values.types.BackgroundPosition.SideOffset{ r.position.x, r.position.y }) |axis| {
                try w.print(" {s}", .{@tagName(axis.side)});
                switch (axis.offset) {
                    inline else => |v, tag| try w.print(" {s} {any}", .{ @tagName(tag), v }),
                }
            }
        },
    }
    if (gradient.interpolation) |i| try w.print(" in {s} {s}", .{ @tagName(i.space), @tagName(i.hue) });
    for (gradient.stops) |stop| try w.print("|{any} {any}", .{ stop.color, stop.position });
    const entry = try env.gradients.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.gradients.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const stops = try env.allocator.dupe(zss.values.types.Gradient.Stop, gradient.stops);
    errdefer env.allocator.free(stops);
    const copy = try env.allocator.create(zss.values.types.Gradient);
    copy.* = .{ .repeating = gradient.repeating, .kind = gradient.kind, .stops = stops, .interpolation = gradient.interpolation };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of `value` under `key` (a text that tells values apart),
/// one object per distinct key, living as long as the environment.
fn internKeyed(env: *Environment, comptime T: type, map: *std.StringHashMapUnmanaged(*const T), key: []const u8, value: T) !*const T {
    const entry = try map.getOrPut(env.allocator, key);
    if (entry.found_existing) return entry.value_ptr.*;
    errdefer map.removeByPtr(entry.key_ptr);
    const owned = try env.allocator.dupe(u8, key);
    errdefer env.allocator.free(owned);
    const copy = try env.allocator.create(T);
    copy.* = value;
    entry.key_ptr.* = owned;
    entry.value_ptr.* = copy;
    return copy;
}

fn colorKeyBits(v: f32) u32 {
    return if (std.math.isNan(v)) 0x7fc00000 else @bitCast(v);
}

pub fn internFloatColor(env: *Environment, color: zss.values.color.Float) !*const zss.values.types.FloatColor {
    var buf: [64]u8 = undefined;
    const key = std.fmt.bufPrint(&buf, "{d} {x} {x} {x} {x}", .{ @intFromEnum(color.space), colorKeyBits(color.c[0]), colorKeyBits(color.c[1]), colorKeyBits(color.c[2]), colorKeyBits(color.alpha) }) catch unreachable;
    return internKeyed(env, zss.values.types.FloatColor, &env.float_colors, key, .{ .color = color, .rgba = color.toRgba8() });
}

pub fn internColorMix(env: *Environment, m: zss.values.types.ColorMix) !*const zss.values.types.ColorMix {
    var buf: [192]u8 = undefined;
    const Key = struct {
        fn of(c: zss.values.types.Color) u64 {
            return switch (c) {
                .rgba => |v| v,
                .current_color, .transparent => 0,
                .float => |f| @intFromPtr(f),
                .mix => |x| @intFromPtr(x),
            };
        }
    };
    const key = std.fmt.bufPrint(&buf, "{d} {d} {s}{x} {x} {s}{x} {x} {x}", .{ @intFromEnum(m.space), @intFromEnum(m.hue), @tagName(m.a), Key.of(m.a), colorKeyBits(m.pa), @tagName(m.b), Key.of(m.b), colorKeyBits(m.pb), colorKeyBits(m.alpha_mult) }) catch unreachable;
    return internKeyed(env, zss.values.types.ColorMix, &env.color_mixes, key, m);
}

/// The environment's copy of the shadow list `list` (as `internGradient`).
/// The id of a counter or counter-style name (`types.CounterName`): 0 is `list-item`.
pub fn internIdent(env: *Environment, name: []const u8) !u32 {
    if (std.mem.eql(u8, name, "list-item")) return zss.values.types.list_item_counter;
    if (env.ident_ids.get(name)) |id| return id;
    const owned = try env.allocator.dupe(u8, name);
    errdefer env.allocator.free(owned);
    try env.idents.append(env.allocator, owned);
    errdefer _ = env.idents.pop();
    const id: u32 = @intCast(env.idents.items.len);
    try env.ident_ids.put(env.allocator, owned, id);
    return id;
}

/// The text of a name `internIdent` gave out.
pub fn identText(env: *const Environment, id: u32) []const u8 {
    if (id == zss.values.types.list_item_counter) return "list-item";
    if (id > env.idents.items.len) return "";
    return env.idents.items[id - 1];
}

/// The name of a counter style (`types.CounterStyleName`).
pub fn counterStyleNameText(env: *const Environment, name: zss.values.types.CounterStyleName) []const u8 {
    const table = zss.values.types.counter_styles.table;
    if (name < table.len) return table[name].name;
    return env.identText(name - @as(u32, table.len));
}

/// The counter style a name refers to: an unknown name is `decimal` (CSS Lists 3 §3.4).
pub fn counterStyle(env: *const Environment, name: zss.values.types.CounterStyleName) *const zss.values.types.counter_styles.Style {
    _ = env;
    const cs = zss.values.types.counter_styles;
    if (name < cs.table.len) return &cs.table[name];
    return &cs.table[cs.decimal_index];
}

/// The environment's copy of a counter list: equal lists are one object.
pub fn internCounterList(env: *Environment, list: zss.values.types.CounterList) !*const zss.values.types.CounterList {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    for (list.entries) |e| try w.print("{d} {?d} {};", .{ e.name, e.value, e.reversed });
    const entry = try env.counter_lists.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.counter_lists.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const entries = try env.allocator.dupe(zss.values.types.CounterEntry, list.entries);
    errdefer env.allocator.free(entries);
    const copy = try env.allocator.create(zss.values.types.CounterList);
    copy.* = .{ .entries = entries };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of a `content` list (`types.ContentList`): equal lists
/// are one object.
pub fn internContentList(env: *Environment, list: zss.values.types.ContentList) !*const zss.values.types.ContentList {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    inline for (.{ list.items, list.alt }) |part| {
        for (part) |item| switch (item) {
            .string => |t| try w.print("s{d};", .{@intFromEnum(t)}),
            .counter => |c| try w.print("c{d},{?d};", .{ c.name, c.style }),
            .counters => |c| try w.print("C{d},{d},{?d};", .{ c.name, @intFromEnum(c.separator), c.style }),
            .attr => |a| try w.print("a{d},{?d};", .{ @intFromEnum(a.name), if (a.fallback) |f| @intFromEnum(f) else null }),
            else => |q| try w.print("{s};", .{@tagName(q)}),
        };
        try w.writeAll("/");
    }
    const entry = try env.content_lists.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.content_lists.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const all = try env.allocator.alloc(zss.values.types.ContentItem, list.items.len + list.alt.len);
    errdefer env.allocator.free(all);
    @memcpy(all[0..list.items.len], list.items);
    @memcpy(all[list.items.len..], list.alt);
    const copy = try env.allocator.create(zss.values.types.ContentList);
    copy.* = .{ .items = all[0..list.items.len], .alt = all[list.items.len..] };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of a `quotes` list of pairs.
pub fn internQuotes(env: *Environment, value: zss.values.types.QuotePairs) !*const zss.values.types.QuotePairs {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    for (value.pairs) |p| try w.print("{d},{d};", .{ @intFromEnum(p[0]), @intFromEnum(p[1]) });
    const entry = try env.quote_lists.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.quote_lists.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const pairs = try env.allocator.dupe([2]TextId, value.pairs);
    errdefer env.allocator.free(pairs);
    const copy = try env.allocator.create(zss.values.types.QuotePairs);
    copy.* = .{ .pairs = pairs };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of the filter list `list` (as `internShadowList`).
pub fn internFilterList(env: *Environment, list: zss.values.types.FilterList) !*const zss.values.types.FilterList {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    const writeLength = struct {
        fn f(writer: anytype, l: zss.values.types.ShadowLength) !void {
            try writer.print(" {x}/{x}/{x}", .{ @as(u32, @bitCast(l.px)), @as(u32, @bitCast(l.em)), @as(u32, @bitCast(l.rem)) });
            if (l.calc) |id| try writer.print("/k{d}", .{@intFromEnum(id)});
        }
    }.f;
    for (list.functions) |function| {
        try w.print("{s}", .{@tagName(function)});
        switch (function) {
            .blur => |l| try writeLength(w, l),
            .drop_shadow => |d| {
                switch (d.color) {
                    .rgba => |v| try w.print(" c{x}", .{v}),
                    .current_color => try w.writeAll(" cc"),
                    .transparent => try w.writeAll(" ct"),
                    .float => |f| try w.print(" cf{x}", .{@intFromPtr(f)}),
                    .mix => |m| try w.print(" cm{x}", .{@intFromPtr(m)}),
                }
                for ([_]zss.values.types.ShadowLength{ d.x, d.y, d.std_dev }) |l| try writeLength(w, l);
            },
            inline .brightness, .contrast, .grayscale, .hue_rotate, .invert, .opacity, .saturate, .sepia => |v| try w.print(" {x}", .{@as(u32, @bitCast(v))}),
        }
        try w.writeByte(';');
    }
    const entry = try env.filter_lists.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.filter_lists.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const functions = try env.allocator.dupe(zss.values.types.FilterFunction, list.functions);
    errdefer env.allocator.free(functions);
    const copy = try env.allocator.create(zss.values.types.FilterList);
    copy.* = .{ .functions = functions };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

pub fn internShadowList(env: *Environment, list: zss.values.types.ShadowList) !*const zss.values.types.ShadowList {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    for (list.shadows) |s| {
        switch (s.color) {
            .rgba => |v| try w.print("c{x}", .{v}),
            .current_color => try w.writeAll("cc"),
            .transparent => try w.writeAll("ct"),
            .float => |f| try w.print("cf{x}", .{@intFromPtr(f)}),
            .mix => |m| try w.print("cm{x}", .{@intFromPtr(m)}),
        }
        for ([_]zss.values.types.ShadowLength{ s.x, s.y, s.blur, s.spread }) |l| {
            try w.print(" {x}/{x}/{x}", .{ @as(u32, @bitCast(l.px)), @as(u32, @bitCast(l.em)), @as(u32, @bitCast(l.rem)) });
            if (l.calc) |id| try w.print("/k{d}", .{@intFromEnum(id)});
        }
        try w.print(" {};", .{s.inset});
    }
    const entry = try env.shadow_lists.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.shadow_lists.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const shadows = try env.allocator.dupe(zss.values.types.Shadow, list.shadows);
    errdefer env.allocator.free(shadows);
    const copy = try env.allocator.create(zss.values.types.ShadowList);
    copy.* = .{ .shadows = shadows };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of the axis values `values` (as `internFeatureList`).
pub fn internVariationList(env: *Environment, values: []const zss.values.types.AxisValue) !*const zss.values.types.VariationList {
    const key = std.mem.sliceAsBytes(values);
    const entry = try env.variation_lists.getOrPut(env.allocator, key);
    if (entry.found_existing) return entry.value_ptr.*;
    errdefer env.variation_lists.removeByPtr(entry.key_ptr);
    const copy_values = try env.allocator.dupe(zss.values.types.AxisValue, values);
    errdefer env.allocator.free(copy_values);
    const owned_key = try env.allocator.dupe(u8, key);
    errdefer env.allocator.free(owned_key);
    const copy = try env.allocator.create(zss.values.types.VariationList);
    copy.* = .{ .variations = copy_values };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of the font features `features` (as `internDashList`): the
/// key is the features' bytes, so equal lists are one pointer.
pub fn internFeatureList(env: *Environment, features: []const zss.values.types.Feature) !*const zss.values.types.FeatureList {
    const key = std.mem.sliceAsBytes(features);
    const entry = try env.feature_lists.getOrPut(env.allocator, key);
    if (entry.found_existing) return entry.value_ptr.*;
    errdefer env.feature_lists.removeByPtr(entry.key_ptr);
    const copy_features = try env.allocator.dupe(zss.values.types.Feature, features);
    errdefer env.allocator.free(copy_features);
    const owned_key = try env.allocator.dupe(u8, key);
    errdefer env.allocator.free(owned_key);
    const copy = try env.allocator.create(zss.values.types.FeatureList);
    copy.* = .{ .features = copy_features };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of the `font-variant-alternates` value `value` (its names
/// copied), one per serialization.
pub fn internAlternates(env: *Environment, value: zss.values.types.Alternates) !*const zss.values.types.Alternates {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    defer key.deinit(env.allocator);
    try value.write(key.writer(env.allocator));
    if (env.alternates.get(key.items)) |found| return found;
    var arena = env.alternates_arena.promote(env.allocator);
    defer env.alternates_arena = arena.state;
    const a = arena.allocator();
    const dupeName = struct {
        fn f(al: std.mem.Allocator, n: ?[]const u8) !?[]const u8 {
            return if (n) |x| try al.dupe(u8, x) else null;
        }
    }.f;
    const dupeNames = struct {
        fn f(al: std.mem.Allocator, names: []const []const u8) ![]const []const u8 {
            const out = try al.alloc([]const u8, names.len);
            for (names, out) |n, *o| o.* = try al.dupe(u8, n);
            return out;
        }
    }.f;
    const copy = try a.create(zss.values.types.Alternates);
    copy.* = .{
        .stylistic = try dupeName(a, value.stylistic),
        .historical_forms = value.historical_forms,
        .styleset = try dupeNames(a, value.styleset),
        .character_variant = try dupeNames(a, value.character_variant),
        .swash = try dupeName(a, value.swash),
        .ornaments = try dupeName(a, value.ornaments),
        .annotation = try dupeName(a, value.annotation),
    };
    try env.alternates.put(env.allocator, try a.dupe(u8, key.items), copy);
    return copy;
}

/// The environment's copy of the `stroke-dasharray` entries `values` (as `internShadowList`).
pub fn internDashList(env: *Environment, values: []const zss.values.types.StrokeLength) !*const zss.values.types.DashList {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    defer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    for (values) |v| switch (v) {
        .percentage => |p| try w.print("%{x} ", .{@as(u32, @bitCast(p.number))}),
        inline else => |n, tag| try w.print("{s}{x} ", .{ @tagName(tag), @as(u32, @bitCast(n)) }),
    };
    const entry = try env.dash_lists.getOrPut(env.allocator, key.items);
    if (entry.found_existing) return entry.value_ptr.*;
    errdefer env.dash_lists.removeByPtr(entry.key_ptr);
    const owned_key = try env.allocator.dupe(u8, key.items);
    errdefer env.allocator.free(owned_key);
    const copy_values = try env.allocator.dupe(zss.values.types.StrokeLength, values);
    errdefer env.allocator.free(copy_values);
    const copy = try env.allocator.create(zss.values.types.DashList);
    copy.* = .{ .values = copy_values };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of the basic shape `shape` (as `internTransformList`), its
/// lists copied.
pub fn internBasicShape(env: *Environment, shape: zss.values.types.BasicShape) !*const zss.values.types.BasicShape {
    const T = zss.values.types;
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    const ns = struct {
        fn lp(wr: anytype, v: T.LengthPercentage) !void {
            switch (v) {
                .px, .em, .rem => |x| try wr.print("{s}{x},", .{ @tagName(v), @as(u32, @bitCast(x)) }),
                .percentage => |pc| try wr.print("%{x},", .{@as(u32, @bitCast(pc.number))}),
                .calc => |c| try wr.print("c{d}:{x}:{x},", .{ @intFromEnum(c.id), @as(u32, @bitCast(c.font_size)), @as(u32, @bitCast(c.root_font_size)) }),
            }
        }
        fn radius(wr: anytype, r: T.ShapeRadius) !void {
            switch (r) {
                .closest_side, .farthest_side => try wr.print("{s},", .{@tagName(r)}),
                .length => |v| try lp(wr, v),
            }
        }
        fn offset(wr: anytype, o: T.BackgroundPosition.Offset) !void {
            switch (o) {
                .px, .em, .rem => |x| try wr.print("{s}{x},", .{ @tagName(o), @as(u32, @bitCast(x)) }),
                .percentage => |pc| try wr.print("%{x},", .{@as(u32, @bitCast(pc.number))}),
                .calc => |c| try wr.print("c{d},", .{@intFromEnum(c.id)}),
            }
        }
        fn at(wr: anytype, p: ?T.BackgroundPosition) !void {
            const pos = p orelse return wr.writeAll("@-");
            try wr.print("@{s}", .{@tagName(pos.x.side)});
            try offset(wr, pos.x.offset);
            try wr.print("{s}", .{@tagName(pos.y.side)});
            try offset(wr, pos.y.offset);
        }
    };
    try w.print("{s}(", .{@tagName(shape)});
    switch (shape) {
        .inset => |r| {
            for (r.edges) |e| try ns.lp(w, e);
            for (r.radii) |c| {
                try ns.lp(w, c.x);
                try ns.lp(w, c.y);
            }
        },
        .circle => |c| {
            try ns.radius(w, c.radius);
            try ns.at(w, c.at);
        },
        .ellipse => |e| {
            try ns.radius(w, e.rx);
            try ns.radius(w, e.ry);
            try ns.at(w, e.at);
        },
        .polygon => |p| {
            try w.print("{},", .{p.even_odd});
            for (p.points) |pt| {
                try ns.lp(w, pt[0]);
                try ns.lp(w, pt[1]);
            }
        },
        .path => |p| {
            try w.print("{},", .{p.even_odd});
            for (p.segments) |seg| {
                try w.writeByte(seg.cmd);
                for (seg.args[0..T.PathSegment.argCount(seg.cmd)]) |a| try w.print("{x},", .{@as(u32, @bitCast(a))});
            }
        },
    }
    try w.writeByte(')');
    const entry = try env.basic_shapes.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.basic_shapes.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    var copy_value = shape;
    switch (copy_value) {
        .polygon => |*p| p.points = try env.allocator.dupe([2]T.LengthPercentage, p.points),
        .path => |*p| p.segments = try env.allocator.dupe(T.PathSegment, p.segments),
        else => {},
    }
    const copy = try env.allocator.create(T.BasicShape);
    copy.* = copy_value;
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of the transform list `list` (as `internGradient`).
pub fn internTransformList(env: *Environment, list: zss.values.types.TransformList) !*const zss.values.types.TransformList {
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    // Every field, exactly (`{any}` stops at a nesting depth: percentages would
    // share a key).
    const w = key.writer(env.allocator);
    for (list.functions, 0..) |f, i| {
        try w.print("{s}:{s}(", .{ if (i < list.names.len) @tagName(list.names[i]) else "", @tagName(f) });
        switch (f) {
            .matrix => |m| {
                for (m.m) |v| try w.print("{x},", .{@as(u32, @bitCast(v))});
                try w.print("{}", .{m.is_2d});
            },
            .translate => |t| for ([_]zss.values.types.LengthPercentage{ t.x, t.y, t.z }) |lp| switch (lp) {
                .px, .em, .rem => |v| try w.print("{s}{x},", .{ @tagName(lp), @as(u32, @bitCast(v)) }),
                .percentage => |pc| try w.print("%{x},", .{@as(u32, @bitCast(pc.number))}),
                .calc => |c| try w.print("c{d}:{x}:{x},", .{ @intFromEnum(c.id), @as(u32, @bitCast(c.font_size)), @as(u32, @bitCast(c.root_font_size)) }),
            },
            .scale => |sc| for (sc) |v| try w.print("{x},", .{@as(u32, @bitCast(v))}),
            .rotate => |r| {
                for (r.axis) |v| try w.print("{x},", .{@as(u32, @bitCast(v))});
                try w.print("{x}", .{@as(u32, @bitCast(r.angle))});
            },
            .skew => |sk| for (sk) |v| try w.print("{x},", .{@as(u32, @bitCast(v))}),
        }
        try w.writeAll(");");
    }
    const entry = try env.transform_lists.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.transform_lists.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const functions = try env.allocator.dupe(zss.values.types.TransformFunction, list.functions);
    errdefer env.allocator.free(functions);
    const names = try env.allocator.dupe(zss.values.types.TransformName, list.names);
    errdefer env.allocator.free(names);
    const copy = try env.allocator.create(zss.values.types.TransformList);
    copy.* = .{ .functions = functions, .names = names };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The id of the grid identifier `name` (a line or an area name; case-sensitive),
/// interning it. Null when the table is full.
pub fn internGridIdent(env: *Environment, name: []const u8) !?zss.values.types.GridIdent {
    if (env.grid_ident_ids.get(name)) |id| return id;
    if (env.grid_idents.items.len >= std.math.maxInt(zss.values.types.GridIdent)) return null;
    const owned = try env.allocator.dupe(u8, name);
    errdefer env.allocator.free(owned);
    try env.grid_idents.append(env.allocator, owned);
    errdefer _ = env.grid_idents.pop();
    const id: zss.values.types.GridIdent = @intCast(env.grid_idents.items.len);
    try env.grid_ident_ids.put(env.allocator, owned, id);
    return id;
}

/// The id of the grid identifier `name` if some declaration has named it.
pub fn findGridIdent(env: *const Environment, name: []const u8) ?zss.values.types.GridIdent {
    return env.grid_ident_ids.get(name);
}

/// The name of a grid identifier.
pub fn gridIdentText(env: *const Environment, id: zss.values.types.GridIdent) []const u8 {
    if (id == 0 or id > env.grid_idents.items.len) return "";
    return env.grid_idents.items[id - 1];
}

/// The environment's copy of the track list `list`: equal lists are one object, which
/// lives as long as the environment (declared values point at it).
pub fn internGridTrackList(env: *Environment, list: zss.values.types.GridTrackList) !*const zss.values.types.GridTrackList {
    const T = zss.values.types.GridTrackList;
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    try w.print("{s}", .{@tagName(list.auto_repeat)});
    for ([_][]const zss.values.types.GridTrackSize{ list.leading, list.repeated, list.trailing }) |section| {
        try w.writeAll("/");
        for (section) |track| try w.print("{any},{any},{any};", .{ track.min, track.max, track.fit_content });
    }
    for (list.names) |name| try w.print("[{d} {s} {d}]", .{ name.name, @tagName(name.section), name.line });
    for (list.repeats) |r| try w.print("<{s} {d} {d} {d}>", .{ @tagName(r.section), r.start, r.size, r.count });
    const entry = try env.grid_track_lists.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.grid_track_lists.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const leading = try env.allocator.dupe(zss.values.types.GridTrackSize, list.leading);
    errdefer env.allocator.free(leading);
    const repeated = try env.allocator.dupe(zss.values.types.GridTrackSize, list.repeated);
    errdefer env.allocator.free(repeated);
    const trailing = try env.allocator.dupe(zss.values.types.GridTrackSize, list.trailing);
    errdefer env.allocator.free(trailing);
    const names = try env.allocator.dupe(T.LineName, list.names);
    errdefer env.allocator.free(names);
    const repeats = try env.allocator.dupe(T.Repeat, list.repeats);
    errdefer env.allocator.free(repeats);
    const copy = try env.allocator.create(T);
    copy.* = .{ .leading = leading, .auto_repeat = list.auto_repeat, .repeated = repeated, .trailing = trailing, .names = names, .repeats = repeats };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The environment's copy of the `grid-template-areas` value `value` (as
/// `internGridTrackList`).
pub fn internGridAreas(env: *Environment, value: zss.values.types.GridAreas) !*const zss.values.types.GridAreas {
    const T = zss.values.types.GridAreas;
    var key: std.ArrayListUnmanaged(u8) = .empty;
    errdefer key.deinit(env.allocator);
    const w = key.writer(env.allocator);
    try w.print("{d}x{d}", .{ value.rows, value.columns });
    for (value.areas) |area| try w.print("|{d} {d} {d} {d} {d}", .{ area.name, area.row_start, area.row_end, area.column_start, area.column_end });
    const entry = try env.grid_areas.getOrPut(env.allocator, key.items);
    if (entry.found_existing) {
        key.deinit(env.allocator);
        return entry.value_ptr.*;
    }
    errdefer env.grid_areas.removeByPtr(entry.key_ptr);
    const owned_key = try key.toOwnedSlice(env.allocator);
    errdefer env.allocator.free(owned_key);
    const areas = try env.allocator.dupe(T.Area, value.areas);
    errdefer env.allocator.free(areas);
    const copy = try env.allocator.create(T);
    copy.* = .{ .rows = value.rows, .columns = value.columns, .areas = areas };
    entry.key_ptr.* = owned_key;
    entry.value_ptr.* = copy;
    return copy;
}

/// The image for every url() whose text is `text`.
pub fn linkUrlTextToImage(env: *Environment, text: []const u8, image: zss.Images.Handle) !void {
    const entry = try env.url_text_images.getOrPut(env.allocator, text);
    if (!entry.found_existing) {
        errdefer env.url_text_images.removeByPtr(entry.key_ptr);
        entry.key_ptr.* = try env.allocator.dupe(u8, text);
    }
    entry.value_ptr.* = image;
}

/// The image of a URL value: linked to the value itself, or to its text.
pub fn imageForUrl(env: *const Environment, url: UrlId) ?zss.Images.Handle {
    if (env.urls_to_images.get(url)) |image| return image;
    const text = env.url_texts.get(url) orelse return null;
    return env.url_text_images.get(text);
}

pub fn linkUrlToImage(env: *Environment, url: UrlId, image: zss.Images.Handle) !void {
    try env.urls_to_images.put(env.allocator, url, image);
}

pub const NodeGroup = enum(usize) { _ };

pub fn addNodeGroup(env: *Environment) !NodeGroup {
    const int = if (env.next_node_group) |*int| int else return error.OutOfNodeGroups;
    defer env.next_node_group = std.math.add(std.meta.Tag(NodeGroup), int.*, 1) catch null;
    return @enumFromInt(int.*);
}

pub const NodeRelative = enum {
    parent,
    previous_sibling,
    next_sibling,
    first_child,
    last_child,
};

/// Element state that lives outside the content attributes and that the host
/// (the DOM) owns: HTML §4.10.5.1.15 checkedness, §4.10.10 selectedness and
/// §4.10.18.6 "actually disabled". Selector matching asks for it through
/// `DocumentTreeVtable.nodeState`, never by reading the attributes directly —
/// once a script has toggled a checkbox, the `checked` attribute only states
/// its default.
pub const ElementState = enum {
    /// HTML §3.2.6.4: the element's directionality is 'rtl' (`:dir(rtl)`;
    /// `:dir(ltr)` is its negation). Computed here (`directionalityRtl`).
    dir_rtl,
    checked,
    selected,
    disabled,
    /// Selectors 4 §13.2 user-action pseudo-classes. The host owns the
    /// pointer and focus state; a document without a user agent has none.
    hover,
    active,
    focus,
    /// `:focus-within`: the element or a descendant has focus.
    focus_within,
    /// `:focus-visible`: focus that the UA shows (keyboard focus, or focus on
    /// a text-entry control).
    focus_visible,
    /// `:target`: the element the document URL's fragment names.
    target,
    /// `:indeterminate`: checkbox indeterminate flag, radio group with no
    /// checked member, `progress` without a value.
    indeterminate,
    /// `:placeholder-shown`: a text control with a placeholder and an empty value.
    placeholder_shown,
    /// Constraint validation state (HTML §4.10.20, §4.16.3): `:valid` /
    /// `:invalid` for a candidate control (or a form / fieldset whose
    /// controls are all valid / not), `:in-range` / `:out-of-range` for an
    /// input with range limits. Only a host that models form values knows
    /// them; the attribute defaults match nothing.
    valid,
    invalid,
    in_range,
    out_of_range,
    /// `:defined` (HTML §4.16.3): the element's custom element state is
    /// "uncustomized" or "custom" (HTML §4.13). Only a host with a custom element
    /// registry knows which elements were upgraded; the default is that an HTML
    /// element with a valid custom element name is not defined
    /// (`isUndefinedCustomElementByDefault`).
    defined,
};

/// HTML §4.13.3 valid custom element name: a PotentialCustomElementName
/// (`[a-z] (PCENChar)* '-' (PCENChar)*`, no ASCII upper alpha) that is not one of
/// the reserved SVG / MathML names.
pub fn isValidCustomElementName(name: []const u8) bool {
    var v: CustomElementNameValidator = .{};
    for (name) |byte| if (!v.feed(byte)) return false;
    return v.finish(name);
}

/// Streams a name through HTML §4.13.3's PotentialCustomElementName production
/// byte by byte (an interned name comes in segments).
pub const CustomElementNameValidator = struct {
    count: usize = 0,
    dash: bool = false,
    pending: [4]u8 = undefined,
    pending_len: u3 = 0,
    need: u3 = 0,

    pub fn feed(v: *CustomElementNameValidator, byte: u8) bool {
        if (v.need == 0) {
            if (byte < 0x80) {
                defer v.count += 1;
                if (v.count == 0) return byte >= 'a' and byte <= 'z';
                if (byte == '-') v.dash = true;
                return byte == '-' or byte == '.' or byte == '_' or (byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'z');
            }
            if (v.count == 0) return false;
            v.need = std.unicode.utf8ByteSequenceLength(byte) catch return false;
            v.pending[0] = byte;
            v.pending_len = 1;
        } else {
            v.pending[v.pending_len] = byte;
            v.pending_len += 1;
        }
        if (v.pending_len < v.need) return true;
        const cp = std.unicode.utf8Decode(v.pending[0..v.need]) catch return false;
        v.need = 0;
        v.pending_len = 0;
        v.count += 1;
        return switch (cp) {
            0xB7, 0xC0...0xD6, 0xD8...0xF6, 0xF8...0x37D, 0x37F...0x1FFF, 0x200C...0x200D, 0x203F...0x2040, 0x2070...0x218F, 0x2C00...0x2FEF, 0x3001...0xD7FF, 0xF900...0xFDCF, 0xFDF0...0xFFFD, 0x10000...0xEFFFF => true,
            else => false,
        };
    }

    /// `name` for the reserved-name check (those are ASCII and short: a longer
    /// name passed in segments can be given as "").
    pub fn finish(v: *const CustomElementNameValidator, name: []const u8) bool {
        if (v.need != 0 or !v.dash) return false;
        const reserved = [_][]const u8{ "annotation-xml", "color-profile", "font-face", "font-face-src", "font-face-uri", "font-face-format", "font-face-name", "missing-glyph" };
        for (reserved) |r| if (std.mem.eql(u8, r, name)) return false;
        return true;
    }
};

test "isValidCustomElementName (HTML §4.13.3)" {
    const valid = [_][]const u8{ "x-foo", "x-", "a-b.c_d", "x-\u{e9}", "x-\u{1F600}", "math-\u{3B1}" };
    for (valid) |name| try std.testing.expect(isValidCustomElementName(name));
    const invalid = [_][]const u8{ "x", "X-foo", "x-Foo", "-x", "1-x", "x-\u{D7}", "font-face", "annotation-xml", "missing-glyph", "" };
    for (invalid) |name| try std.testing.expect(!isValidCustomElementName(name));
}

/// Without a custom element registry's answer: an element in the HTML namespace
/// whose local name is a valid custom element name, or that carries an `is`
/// attribute (the parser created it with that is value), is in the "undefined"
/// state (HTML §4.13.3 create an element, with no definition); any other element
/// is "uncustomized".
pub fn isUndefinedCustomElementByDefault(env: *const Environment, node: NodeId) bool {
    if (env.getNodeProperty(.category, node) != .element) return false;
    const ty = env.getNodeProperty(.type, node);
    if (ty.name == .anonymous or ty.name == .any) return false;
    if (ty.namespace == .none or ty.namespace == .any) return false;
    const keys = env.namespaces.map.keys();
    const ns_index = @intFromEnum(ty.namespace);
    if (ns_index >= keys.len or !std.mem.eql(u8, keys[ns_index], "http://www.w3.org/1999/xhtml")) return false;
    if (env.nodeHasAttributeByName(node, "is")) return true;
    var buf: [32]u8 = undefined;
    var len: usize = 0;
    var v: CustomElementNameValidator = .{};
    var it = env.type_names.iterator(@intFromEnum(ty.name));
    while (it.next()) |segment| for (segment) |byte| {
        if (!v.feed(byte)) return false;
        if (len < buf.len) buf[len] = byte;
        len += 1;
    };
    return v.finish(if (len <= buf.len) buf[0..len] else "");
}

pub const DocumentTreeVtable = struct {
    // TODO: Make these functions "restricted function types"
    //       https://github.com/ziglang/zig/issues/23367

    /// Returns the node that has the relationship to `node` corresponding to `relative`, or
    /// `null` if no such node exists.
    nodeRelative: *const fn (env: *const Environment, node: NodeId, relative: NodeRelative) ?NodeId,

    /// Returns whether `node` currently has the given state. Hosts without live
    /// element state use `attributeElementState`.
    nodeState: *const fn (env: *const Environment, node: NodeId, state: ElementState) bool,

    /// Tree scoping (CSS Scoping 1, shadow trees). The tree `nodeRelative`
    /// describes is the one boxes are generated from (the flat tree); selectors
    /// match against the DOM tree of their own scope, which a host with shadow
    /// trees answers through `selectorRelative`. Hosts without shadow trees
    /// leave both null (the selectors then use `nodeRelative`).
    selectorRelative: ?*const fn (env: *const Environment, node: NodeId, relative: NodeRelative) ?NodeId = null,
    /// The tree scope `node` belongs to: 0 for the document, otherwise the id
    /// of its shadow root (the scope id of the `Source`s of that tree).
    nodeScope: ?*const fn (env: *const Environment, node: NodeId) u32 = null,
    /// The scope id of the shadow tree `node` hosts (0: not a shadow host).
    nodeHostScope: ?*const fn (env: *const Environment, node: NodeId) u32 = null,
    /// The shadow host of the tree scope `scope`.
    scopeHost: ?*const fn (env: *const Environment, scope: u32) ?NodeId = null,
    /// Appends every (slot, assigned element) pair of the tree scope `scope`,
    /// grouped by slot.
    scopeSlotAssignments: ?*const fn (env: *const Environment, scope: u32, out: *std.ArrayListUnmanaged(SlotAssignment), allocator: std.mem.Allocator) std.mem.Allocator.Error!void = null,

    pub const empty_document: DocumentTreeVtable = .{
        .nodeRelative = &empty_document_fns.nodeRelative,
        .nodeState = &empty_document_fns.nodeState,
    };

    const empty_document_fns = struct {
        fn nodeRelative(_: *const Environment, _: NodeId, _: NodeRelative) ?NodeId {
            unreachable;
        }
        fn nodeState(_: *const Environment, _: NodeId, _: ElementState) bool {
            unreachable;
        }
    };
};

/// The relative of `node` in the tree selectors match against.
pub fn selectorRelative(env: *const Environment, node: NodeId, relative: NodeRelative) ?NodeId {
    if (env.pseudoLink(node)) |link| return switch (relative) {
        .parent => link.parent,
        .first_child, .last_child => link.child,
        .previous_sibling, .next_sibling => null,
    };
    const f = env.document_tree_vtable.selectorRelative orelse return env.document_tree_vtable.nodeRelative(env, node, relative);
    return f(env, node, relative);
}

/// The scope id of the shadow tree `node` hosts (0: not a shadow host).
pub fn nodeHostScope(env: *const Environment, node: NodeId) u32 {
    const f = env.document_tree_vtable.nodeHostScope orelse return 0;
    return f(env, node);
}

pub const SlotAssignment = struct { slot: NodeId, node: NodeId };

/// The (slot, assigned element) pairs of the tree scope `scope`.
pub fn scopeSlotAssignments(env: *const Environment, scope: u32, out: *std.ArrayListUnmanaged(SlotAssignment), allocator: std.mem.Allocator) std.mem.Allocator.Error!void {
    const f = env.document_tree_vtable.scopeSlotAssignments orelse return;
    return f(env, scope, out, allocator);
}

/// The shadow host of the tree scope `scope`.
pub fn scopeHost(env: *const Environment, scope: u32) ?NodeId {
    const f = env.document_tree_vtable.scopeHost orelse return null;
    return f(env, scope);
}

/// The tree scope of `node` (0 = the document).
pub fn nodeScope(env: *const Environment, node: NodeId) u32 {
    const f = env.document_tree_vtable.nodeScope orelse return 0;
    return f(env, node);
}

pub fn nodeState(env: *const Environment, node: NodeId, state: ElementState) bool {
    return env.document_tree_vtable.nodeState(env, node, state);
}

/// `nodeState` for a document whose element state has never diverged from its
/// content attributes (a freshly parsed document, or a host without scripts):
/// HTML's defaults. Checkedness is the `checked` attribute, selectedness the
/// `selected` attribute, and an element is actually disabled (§4.10.18.6)
/// when it carries `disabled` itself or sits inside a disabled `fieldset`,
/// unless it is inside that fieldset's first `legend` child.
pub fn attributeElementState(env: *const Environment, node: NodeId, state: ElementState) bool {
    switch (state) {
        .hover, .active, .focus, .focus_within, .focus_visible, .target, .valid, .invalid, .in_range, .out_of_range => return false,
        // Without scripts nothing sets the indeterminate flag; a radio group
        // with no checked member is also indeterminate, but that needs the
        // group walk a host does from its form model.
        .indeterminate => return false,
        .placeholder_shown => {
            if (!env.nodeHasAttributeByName(node, "placeholder")) return false;
            if (env.nodeTagEql(node, "input")) {
                const v = env.nodeAttributeValueByName(node, "value") orelse return true;
                return env.attributeValueIsEmpty(v);
            }
            if (env.nodeTagEql(node, "textarea")) {
                var child = node.firstChild(env);
                while (child) |ch| : (child = ch.nextSibling(env)) {
                    switch (env.getNodeProperty(.category, ch)) {
                        .text => if (env.getText(env.getNodeProperty(.text, ch)).len > 0) return false,
                        .element => {},
                    }
                }
                return true;
            }
            return false;
        },
        .dir_rtl => return directionalityRtl(env, node),
        .checked => return env.nodeHasAttributeByName(node, "checked"),
        .selected => return env.nodeHasAttributeByName(node, "selected"),
        .defined => return !isUndefinedCustomElementByDefault(env, node),
        .disabled => {
            if (env.nodeHasAttributeByName(node, "disabled")) return true;
            var child = node;
            var ancestor = node.parent(env);
            while (ancestor) |a| : ({
                child = a;
                ancestor = a.parent(env);
            }) {
                if (!env.nodeTagEql(a, "fieldset") or !env.nodeHasAttributeByName(a, "disabled")) continue;
                if (!(env.nodeTagEql(child, "legend") and isFirstLegendChild(env, a, child))) return true;
            }
            return false;
        },
    }
}

/// The state of the `dir` attribute (HTML §3.2.6.4): an invalid value is the
/// Undefined state.
const DirState = enum { undefined, ltr, rtl, auto };

fn dirState(env: *const Environment, node: NodeId) DirState {
    const value = env.nodeAttributeValueByName(node, "dir") orelse return .undefined;
    var buf: [8]u8 = undefined;
    const text = env.attributeValueInto(value, &buf) orelse return .undefined;
    if (std.ascii.eqlIgnoreCase(text, "ltr")) return .ltr;
    if (std.ascii.eqlIgnoreCase(text, "rtl")) return .rtl;
    if (std.ascii.eqlIgnoreCase(text, "auto")) return .auto;
    return .undefined;
}

/// HTML §3.2.6.4 "the directionality of an element": true for 'rtl'.
/// Not done: shadow roots and slots (the parent of a shadow root's child is
/// taken as its parent node here; assigned nodes are not looked at).
pub fn directionalityRtl(env: *const Environment, node: NodeId) bool {
    var element = node;
    while (true) {
        switch (dirState(env, element)) {
            .ltr => return false,
            .rtl => return true,
            .auto => return autoDirectionalityRtl(env, element) orelse false,
            .undefined => {
                if (env.nodeTagEql(element, "bdi")) return autoDirectionalityRtl(env, element) orelse false;
                if (env.nodeTagEql(element, "input") and inputTypeIs(env, element, &.{"tel"})) return false;
                // The parent directionality.
                const parent_node = element.parent(env) orelse return false;
                if (env.getNodeProperty(.category, parent_node) != .element) return false;
                element = parent_node;
            },
        }
    }
}

/// Whether `input`'s `type` attribute is in one of `types`' states (a missing
/// or invalid value is the Text state, "text").
fn inputTypeIs(env: *const Environment, input: NodeId, types: []const []const u8) bool {
    var buf: [16]u8 = undefined;
    const type_text: []const u8 = if (env.nodeAttributeValueByName(input, "type")) |v|
        env.attributeValueInto(v, &buf) orelse "text"
    else
        "text";
    return inputTypeStateIs(type_text, types);
}

/// Whether the `type` attribute value `type_text` is in one of `types`' states
/// (HTML §4.10.5: an unknown value is the Text state).
pub fn inputTypeStateIs(type_text: []const u8, types: []const []const u8) bool {
    const known = [_][]const u8{ "hidden", "text", "search", "tel", "url", "email", "password", "date", "month", "week", "time", "datetime-local", "number", "range", "color", "checkbox", "radio", "file", "submit", "image", "reset", "button" };
    var state: []const u8 = "text";
    for (known) |k| if (std.ascii.eqlIgnoreCase(type_text, k)) {
        state = k;
    };
    for (types) |t| if (std.mem.eql(u8, state, t)) return true;
    return false;
}

/// The input types whose element is an auto-directionality form-associated
/// element (HTML §3.2.6.4).
pub const auto_directionality_input_types = [_][]const u8{ "hidden", "text", "search", "tel", "url", "email", "password", "submit", "reset", "button" };

/// HTML §3.2.6.4 "auto directionality": true for 'rtl', false for 'ltr', null
/// for none. Not done: an `input`'s value is its `value` attribute and a
/// `textarea`'s its text (the default values: the host's current value of a
/// control that was edited is not seen).
fn autoDirectionalityRtl(env: *const Environment, element: NodeId) ?bool {
    const is_input = env.nodeTagEql(element, "input") and inputTypeIs(env, element, &auto_directionality_input_types);
    if (is_input) {
        const v = env.nodeAttributeValueByName(element, "value") orelse return null;
        var buf: [1024]u8 = undefined;
        // A longer value: its first 1024 bytes decide unless they hold no
        // strong character (not done).
        const text = env.attributeValueInto(v, &buf) orelse return false;
        return valueDirectionalityRtl(text);
    }
    if (env.nodeTagEql(element, "textarea")) {
        var child = element.firstChild(env);
        while (child) |ch| : (child = ch.nextSibling(env)) {
            if (env.getNodeProperty(.category, ch) != .text) continue;
            const text = env.getText(env.getNodeProperty(.text, ch));
            if (valueDirectionalityRtl(text)) |rtl| return rtl;
        }
        return null;
    }
    return containedTextAutoDirectionalityRtl(env, element);
}

/// The value branch of "auto directionality": 'rtl' when an AL / R character
/// comes before any L, 'ltr' for any other non-empty value.
fn valueDirectionalityRtl(text: []const u8) ?bool {
    if (text.len == 0) return null;
    return textDirectionalityRtl(text) orelse false;
}

/// HTML §3.2.6.4 "contained text auto directionality" (canExcludeRoot false):
/// the first text node in tree order with a strong character decides,
/// skipping the subtrees of `bdi`, `script`, `style`, `textarea` and of
/// elements whose `dir` is not in the Undefined state.
fn containedTextAutoDirectionalityRtl(env: *const Environment, root: NodeId) ?bool {
    var next = root.firstChild(env);
    while (next) |node| {
        var descend = false;
        switch (env.getNodeProperty(.category, node)) {
            .text => if (textDirectionalityRtl(env.getText(env.getNodeProperty(.text, node)))) |rtl| return rtl,
            .element => descend = !(env.nodeTagEql(node, "bdi") or env.nodeTagEql(node, "script") or
                env.nodeTagEql(node, "style") or env.nodeTagEql(node, "textarea") or dirState(env, node) != .undefined),
        }
        if (descend) if (node.firstChild(env)) |first| {
            next = first;
            continue;
        };
        // The next node in tree order that is not inside `node`'s subtree.
        var at = node;
        next = while (true) {
            if (at.nextSibling(env)) |sibling| break sibling;
            const up = at.parent(env) orelse break null;
            if (up == root) break null;
            at = up;
        };
    }
    return null;
}

/// HTML §3.2.6.4 "text node directionality": the first code point of
/// bidirectional type L, AL or R (UAX #9) decides; null when there is none.
pub fn textDirectionalityRtl(text: []const u8) ?bool {
    const charDirection = icu.func("u_charDirection");
    var it = (std.unicode.Utf8View.init(text) catch return null).iterator();
    while (it.nextCodepoint()) |cp| {
        const dir = charDirection(@intCast(cp));
        if (dir == icu.c.U_LEFT_TO_RIGHT) return false;
        if (dir == icu.c.U_RIGHT_TO_LEFT or dir == icu.c.U_RIGHT_TO_LEFT_ARABIC) return true;
    }
    return null;
}

fn isFirstLegendChild(env: *const Environment, fieldset: NodeId, legend: NodeId) bool {
    var child = fieldset.firstChild(env);
    while (child) |c| : (child = c.nextSibling(env)) {
        if (env.nodeTagEql(c, "legend")) return c == legend;
    }
    return false;
}

pub const PseudoLink = struct {
    /// The originating element (for a pseudo-element node), or the
    /// pseudo-element (for its content text node).
    parent: NodeId,
    child: ?NodeId,
    kind: Kind,
    /// A text node: the next text node of its pseudo-element (one per text run of a
    /// `content` list, `types.ContentList.segmentCount`).
    next: ?NodeId = null,

    pub const Kind = enum { before, after, marker, text, details_content, default_summary, select_label, table_wrapper };
};

/// An anonymous table, row or cell (`zss.table_fixup`): a pseudo node (`PseudoLink`
/// kind `table_wrapper`, `parent` the box it is in, `child` null) that takes the
/// place of `run` among the box-tree children of `parent`.
pub const TableWrapper = struct {
    kind: Kind,
    /// The box it is in: an element, a pseudo node, or the wrapper it is nested in.
    parent: NodeId,
    /// The box-tree children it holds, in order (in the view without wrappers).
    run: std.ArrayListUnmanaged(NodeId),

    pub const Kind = enum(u2) { table, row, cell, inline_table };
};

pub const TableWrapperList = struct {
    parent: NodeId,
    list: std.ArrayListUnmanaged(NodeId) = .empty,
};

/// A drop-down box's label (HTML §15.5.16, `zss.select`): the select's only child
/// in the box tree's view, a pseudo node with a text child holding the label.
pub const Select = struct {
    node: NodeId,
    /// The select has its native appearance (the node takes the internal padding).
    native: bool,
};

/// What HTML §15.5.4's shadow tree of a `details` element makes of its children:
/// the first slot takes its first `summary` child (else holds the default
/// summary), the second — the ::details-content — the other children.
pub const Details = struct {
    /// The ::details-content node (`display: block`, and `content-visibility:
    /// hidden` while the element is not open).
    content: NodeId,
    /// The element's first `summary` child.
    summary: ?NodeId,
    /// The default summary, when it has none: a pseudo node with a text child.
    default_summary: ?NodeId,
    open: bool,
};

/// A ::marker box's contents (CSS Lists 3 §2.1).
pub const Marker = struct {
    /// `text`: the marker string is the text of its text node; otherwise the
    /// counter style is drawn as a shape (`BoxTree.InlineFormattingContext.Symbol`).
    shape: zss.values.types.MarkerShape,
    /// Which UA rules the marker took (`zss.counters.MarkerUa`).
    ua: u2,
};

/// The marker of a ::marker node.
pub fn marker(env: *const Environment, node: NodeId) ?Marker {
    const link = env.pseudoLink(node) orelse return null;
    if (link.kind != .marker) return null;
    return env.markers.get(node.value);
}

/// The marker node whose text node is `text_node`, if it is one.
pub fn markerOfText(env: *const Environment, text_node: NodeId) ?Marker {
    const link = env.pseudoLink(text_node) orelse return null;
    if (link.kind != .text) return null;
    return env.marker(link.parent);
}

pub fn pseudoLink(env: *const Environment, node: NodeId) ?PseudoLink {
    const group = env.pseudo_group orelse return null;
    if (node.group != group) return null;
    return env.pseudo_links.get(node.value);
}

/// The ::before / ::after pseudo-element node generated for `element`, if
/// it has one (its `content` computes to something other than none).
pub fn pseudoElementNode(env: *const Environment, element: NodeId, pseudo: zss.selectors.PseudoElement) ?NodeId {
    return env.pseudo_nodes.get(.{ .node = element, .pseudo = pseudo });
}

/// Whether `node` is a ::before / ::after pseudo-element node (a ::marker node
/// is not one: its `content` is resolved by `zss.counters`).
pub fn isPseudoElement(env: *const Environment, node: NodeId) bool {
    const link = env.pseudoLink(node) orelse return false;
    return link.kind == .before or link.kind == .after;
}

/// The first child of `node` in the box tree's view of the document: its
/// ::marker, its ::before, then its children, then its ::after (CSS Pseudo 4
/// §2.6, CSS Lists 3 §2: the marker comes before ::before).
/// A `details` element's children are its summary (or the default summary) and
/// its ::details-content, which holds the others (HTML §15.5.4, `zss.details`).
pub fn boxFirstChild(env: *const Environment, node: NodeId) ?NodeId {
    if (env.table_wrappers.count() == 0) return env.rawBoxFirstChild(node);
    if (env.table_wrappers.get(node.value)) |w| return env.childStartingAt(node, w.run.items[0]);
    return env.liftWrapped(env.rawBoxFirstChild(node));
}

/// The next sibling of `node` in the box tree's view of the document.
pub fn boxNextSibling(env: *const Environment, node: NodeId) ?NodeId {
    if (env.table_wrappers.count() == 0) return env.rawBoxNextSibling(node);
    if (env.table_wrappers.get(node.value)) |w| {
        const last = w.run.items[w.run.items.len - 1];
        // Nested in a wrapper that ends with it.
        if (env.table_wrappers.get(w.parent.value)) |outer| if (outer.run.items[outer.run.items.len - 1].eql(last)) return null;
        return env.liftWrapped(env.rawBoxNextSibling(last));
    }
    if (env.table_wrapped.get(node.value)) |wrapper| {
        const run = env.table_wrappers.get(wrapper.value).?.run.items;
        if (run[run.len - 1].eql(node)) return null;
    }
    return env.liftWrapped(env.rawBoxNextSibling(node));
}

/// The parent of `node` in the box tree's view of the document: a child of a
/// `details` element other than its summary is in its ::details-content; a box an
/// anonymous table object holds is in it.
pub fn boxParent(env: *const Environment, node: NodeId) ?NodeId {
    if (env.table_wrappers.count() != 0) {
        if (env.table_wrappers.get(node.value)) |w| return w.parent;
        if (env.table_wrapped.get(node.value)) |w| return w;
    }
    return env.rawBoxParent(node);
}

/// `child` (a box-tree child in the view without wrappers), or the outermost
/// wrapper that starts with it.
fn liftWrapped(env: *const Environment, child: ?NodeId) ?NodeId {
    const c = child orelse return null;
    var w = env.table_wrapped.get(c.value) orelse return c;
    if (!env.table_wrappers.get(w.value).?.run.items[0].eql(c)) return c;
    while (true) {
        const outer = env.table_wrappers.get(w.value).?.parent;
        const o = env.table_wrappers.get(outer.value) orelse return w;
        if (!o.run.items[0].eql(c)) return w;
        w = outer;
    }
}

/// The child of wrapper `wrapper` that starts with `first`, its first: `first`
/// itself or a wrapper nested in it.
fn childStartingAt(env: *const Environment, wrapper: NodeId, first: NodeId) NodeId {
    var w = env.table_wrapped.get(first.value).?;
    if (w.eql(wrapper)) return first;
    while (true) {
        const outer = env.table_wrappers.get(w.value).?.parent;
        if (outer.eql(wrapper)) return w;
        w = outer;
    }
}

/// The first child of `node` in the box tree's view without anonymous table objects.
pub fn rawBoxFirstChild(env: *const Environment, node: NodeId) ?NodeId {
    if (env.getNodeProperty(.replaced, node) != .no) return null;
    if (env.pseudoLink(node)) |link| switch (link.kind) {
        .details_content => return env.slottedAfter(link.parent, null),
        // A list item: its ::marker first.
        .default_summary => return env.pseudo_nodes.get(.{ .node = node, .pseudo = .marker }) orelse link.child,
        else => return link.child,
    };
    if (env.markers.count() != 0) if (env.pseudo_nodes.get(.{ .node = node, .pseudo = .marker })) |m| return m;
    return env.boxChildAfterMarker(node);
}

fn boxChildAfterMarker(env: *const Environment, node: NodeId) ?NodeId {
    if (env.pseudo_nodes.get(.{ .node = node, .pseudo = .before })) |before| return before;
    return env.flatFirstChild(node) orelse env.pseudo_nodes.get(.{ .node = node, .pseudo = .after });
}

/// The first child of `node` in the flat tree as boxes see it (after ::before).
fn flatFirstChild(env: *const Environment, node: NodeId) ?NodeId {
    if (env.pseudoLink(node)) |link| return link.child;
    if (env.details.count() != 0) if (env.details.get(node.value)) |d| return d.summary orelse d.default_summary orelse d.content;
    if (env.selects.count() != 0) if (env.selects.get(node.value)) |s| return s.node;
    return node.firstChild(env);
}

/// The next child of `details` after `after` (from its first when null) that
/// its ::details-content holds: any but its summary.
fn slottedAfter(env: *const Environment, details: NodeId, after: ?NodeId) ?NodeId {
    const d = env.details.get(details.value) orelse return null;
    var n = if (after) |a| a.nextSibling(env) else details.firstChild(env);
    while (n) |c| : (n = c.nextSibling(env)) {
        if (d.summary) |s| if (s.value == c.value and s.group == c.group) continue;
        return c;
    }
    return null;
}

/// The next sibling of `node` in the box tree's view without anonymous table objects.
pub fn rawBoxNextSibling(env: *const Environment, node: NodeId) ?NodeId {
    if (env.pseudoLink(node)) |link| return switch (link.kind) {
        .marker => env.boxChildAfterMarker(link.parent),
        .before => env.flatFirstChild(link.parent) orelse env.pseudo_nodes.get(.{ .node = link.parent, .pseudo = .after }),
        .default_summary => if (env.details.get(link.parent.value)) |d| d.content else null,
        .details_content, .select_label => env.pseudo_nodes.get(.{ .node = link.parent, .pseudo = .after }),
        .after, .table_wrapper => null,
        .text => link.next,
    };
    if (env.details.count() != 0) if (node.parent(env)) |p| if (env.details.get(p.value)) |d| {
        if (d.summary) |s| if (s.value == node.value and s.group == node.group) return d.content;
        return env.slottedAfter(p, node);
    };
    if (node.nextSibling(env)) |next| return next;
    if (env.pseudo_nodes.count() == 0) return null;
    const parent_node = node.parent(env) orelse return null;
    return env.pseudo_nodes.get(.{ .node = parent_node, .pseudo = .after });
}

/// The parent of `node` in the box tree's view without anonymous table objects.
fn rawBoxParent(env: *const Environment, node: NodeId) ?NodeId {
    const parent = node.parent(env) orelse return null;
    if (env.details.count() == 0 or env.pseudoLink(node) != null) return parent;
    const d = env.details.get(parent.value) orelse return parent;
    if (d.summary) |s| if (s.value == node.value and s.group == node.group) return parent;
    return d.content;
}

/// Create a node for each ::before / ::after whose cascaded `content`
/// generates a box (not `normal` or `none`), with a text child holding
/// the content string, and move its cascaded values to the node. Run after
/// the cascade; idempotent across cascade runs.
pub fn createPseudoNodes(env: *Environment) !void {
    const allocator = env.allocator;
    var keys: std.ArrayListUnmanaged(cascade.Database.PseudoKey) = .empty;
    defer keys.deinit(allocator);
    var texts: std.ArrayListUnmanaged(TextId) = .empty;
    defer texts.deinit(allocator);
    // The number of text nodes each gets (a `content` list: one per text run).
    var runs: std.ArrayListUnmanaged(usize) = .empty;
    defer runs.deinit(allocator);
    // Whether each kept node's text is resolved by `zss.counters` (a `content` list).
    var lists: std.ArrayListUnmanaged(bool) = .empty;
    defer lists.deinit(allocator);
    {
        var it = env.cascade_db.pseudo_map.iterator();
        while (it.next()) |entry| {
            // ::marker values stay keyed by element: `zss.counters` builds marker nodes.
            if (entry.key_ptr.pseudo == .unrecognized or entry.key_ptr.pseudo == .marker) continue;
            const text = generatedText(entry.value_ptr) orelse continue;
            const declared = entry.value_ptr.getPtr(.generated_content).?;
            try keys.append(allocator, entry.key_ptr.*);
            try texts.append(allocator, text);
            try lists.append(allocator, declared.content.declared == .list);
            try runs.append(allocator, switch (declared.content.declared) {
                .list => |list| @max(1, list.segmentCount()),
                else => 1,
            });
        }
    }
    if (keys.items.len == 0) return;
    const group = env.pseudo_group orelse blk: {
        const g = try env.addNodeGroup();
        env.pseudo_group = g;
        break :blk g;
    };

    // A node kept from an earlier run with another number of text runs is made anew.
    for (keys.items, runs.items) |key, n| {
        const element = env.pseudo_nodes.get(key) orelse continue;
        var count: usize = 0;
        var t = env.pseudo_links.get(element.value).?.child;
        while (t) |text_node| : (t = env.pseudo_links.get(text_node.value).?.next) count += 1;
        if (count == n) continue;
        _ = env.pseudo_nodes.remove(key);
        env.freePseudoNode(element);
    }
    var new_count: u32 = 0;
    for (keys.items, runs.items) |key, n| {
        if (!env.pseudo_nodes.contains(key)) new_count += @intCast(1 + n);
    }
    // At most this many values beyond `node_count` (fewer when discarded
    // ones are reused).
    const total = env.node_count + new_count;
    if (env.node_properties.nodes.len < total) {
        const old = env.node_properties.nodes.len;
        env.node_properties.nodes = try allocator.realloc(env.node_properties.nodes, total);
        @memset(env.node_properties.nodes[old..], .{});
    }
    if (env.cascade_db.node_storage.len < total) {
        const old = env.cascade_db.node_storage.len;
        env.cascade_db.node_storage = try allocator.realloc(env.cascade_db.node_storage, total);
        @memset(env.cascade_db.node_storage[old..], .{});
    }

    for (keys.items, texts.items, runs.items, lists.items) |key, text, n, list| {
        const kept = env.pseudo_nodes.contains(key);
        const element: NodeId = env.pseudo_nodes.get(key) orelse blk: {
            const element: NodeId = .{ .group = group, .value = env.allocPseudoValue() };
            const text_node: NodeId = .{ .group = group, .value = env.allocPseudoValue() };
            try env.pseudo_nodes.put(allocator, key, element);
            try env.pseudo_links.put(allocator, element.value, .{
                .parent = key.node,
                .child = text_node,
                .kind = if (key.pseudo == .before) .before else .after,
            });
            try env.pseudo_links.put(allocator, text_node.value, .{ .parent = element, .child = null, .kind = .text });
            var last = text_node;
            for (1..n) |_| {
                const next: NodeId = .{ .group = group, .value = env.allocPseudoValue() };
                try env.pseudo_links.put(allocator, next.value, .{ .parent = element, .child = null, .kind = .text });
                env.pseudo_links.getPtr(last.value).?.next = next;
                env.node_properties.nodes[@intCast(next.value)] = .{ .category = .text, .text = .empty_string };
                last = next;
            }
            env.node_properties.nodes[@intCast(element.value)] = .{ .category = .element };
            break :blk element;
        };
        const text_node = env.pseudo_links.get(element.value).?.child.?;
        // A kept node's list text stays as `zss.counters` resolved it (it compares
        // and reports a change).
        if (!(kept and list)) env.node_properties.nodes[@intCast(text_node.value)] = .{ .category = .text, .text = text };
        const removed = env.cascade_db.pseudo_map.fetchRemove(key).?;
        const slot = &env.cascade_db.node_storage[@intCast(element.value)];
        slot.custom_properties.deinit(allocator);
        try cascade.Database.Storage.release(slot, &env.cascade_db, allocator);
        slot.* = removed.value;
    }
}

// TODO: Make this a normal struct
pub const NodeId = packed struct {
    group: NodeGroup,
    value: usize,
    // TODO: generational nodes?

    pub fn eql(a: NodeId, b: NodeId) bool {
        return a.value == b.value and a.group == b.group;
    }

    pub fn parent(node: NodeId, env: *const Environment) ?NodeId {
        if (env.pseudoLink(node)) |link| return link.parent;
        return env.document_tree_vtable.nodeRelative(env, node, .parent);
    }

    pub fn previousSibling(node: NodeId, env: *const Environment) ?NodeId {
        if (env.pseudoLink(node) != null) return null;
        return env.document_tree_vtable.nodeRelative(env, node, .previous_sibling);
    }

    pub fn nextSibling(node: NodeId, env: *const Environment) ?NodeId {
        if (env.pseudoLink(node) != null) return null;
        return env.document_tree_vtable.nodeRelative(env, node, .next_sibling);
    }

    pub fn firstChild(node: NodeId, env: *const Environment) ?NodeId {
        if (env.pseudoLink(node)) |link| return link.child;
        return env.document_tree_vtable.nodeRelative(env, node, .first_child);
    }

    pub fn lastChild(node: NodeId, env: *const Environment) ?NodeId {
        if (env.pseudoLink(node)) |link| return link.child;
        return env.document_tree_vtable.nodeRelative(env, node, .last_child);
    }
};

// TODO: Consider having a category for uninitialized nodes.
pub const NodeCategory = enum { element, text };

pub const ElementType = packed struct {
    namespace: Namespaces.Id,
    name: TypeName,
};

pub const ElementAttribute = packed struct {
    namespace: Namespaces.Id,
    name: AttributeName,
};

/// A DOM node's attribute: interned name paired with interned value.
/// Used for CSS attribute selector matching ([attr], [attr=val], etc.).
pub const NodeAttribute = struct {
    /// The attribute's local name.
    name: AttributeName,
    value: AttributeValue,
    /// The attribute's namespace; `.none` for an attribute in no namespace
    /// (every attribute HTML itself reads, and the only ones a selector
    /// without a namespace prefix matches — Selectors 4 §6.4).
    namespace: Namespaces.Id = .none,
};

/// Whether an attribute in `actual` is named by a selector's attribute
/// namespace `wanted` (`.any` is `*|attr`, `.none` is `attr` and `|attr`).
pub fn attributeNamespaceMatches(actual: Namespaces.Id, wanted: Namespaces.Id) bool {
    return wanted == .any or actual == wanted;
}

/// The id of a namespace given as a string (a host tree's attribute
/// namespace), interned with the style sheets' `@namespace` URLs.
pub fn addNamespaceFromString(env: *Environment, namespace: []const u8) !Namespaces.Id {
    if (namespace.len == 0) return .none;
    if (env.namespaces.map.getIndex(namespace)) |index| return @enumFromInt(index);
    if (env.namespaces.map.count() >= @intFromEnum(Namespaces.Id.none)) return error.MaxNamespaceLimitReached;
    const owned = try env.allocator.dupe(u8, namespace);
    errdefer env.allocator.free(owned);
    try env.namespaces.map.put(env.allocator, owned, {});
    return @enumFromInt(env.namespaces.map.count() - 1);
}

/// The `nth` (from 0) of the node's attributes that the selector attribute
/// `sel` names, or null: more than one can match `*|attr`.
pub fn nodeAttributeMatching(env: *const Environment, node: NodeId, sel: ElementAttribute, nth: usize) ?AttributeValue {
    const attrs = env.nodes_to_attributes.get(node) orelse return null;
    var seen: usize = 0;
    for (attrs) |attr| {
        if (attr.name != sel.name or !attributeNamespaceMatches(attr.namespace, sel.namespace)) continue;
        if (seen == nth) return attr.value;
        seen += 1;
    }
    return null;
}

pub const NodeProperty = struct {
    category: NodeCategory = .text,
    type: ElementType = .{ .namespace = .none, .name = .anonymous },
    text: TextId = .empty_string,
    /// HTML `colspan` of a cell, or `span` of a `col` / `colgroup` (1..1000), and `rowspan` (0..65534; 0 = to the end of
    /// the row group), parsed by the host with the HTML rules.
    colspan: u16 = 1,
    rowspan: u16 = 1,
    /// Whether the element is a replaced element (CSS 2.1 §3.1), set by the host.
    replaced: Replaced = .no,
    /// The natural dimensions and ratio of a replaced element (CSS Images 3
    /// §4.1) in CSS px, set by the host; null = none (Layout/replaced.zig).
    natural_width: ?f32 = null,
    natural_height: ?f32 = null,
    /// width / height.
    /// The natural aspect ratio as a width and a height (any scale: the natural
    /// size, an SVG's `viewBox`); layout keeps it as a `zss.math.LayoutRatio`.
    natural_ratio: ?[2]f32 = null,
};

/// A replaced element's content is outside the CSS formatting model: its
/// children and its ::before / ::after generate no boxes (`boxFirstChild`),
/// `display: inline` makes it an atomic inline-level box (CSS 2.1 §9.2.2),
/// and its auto sizes come from its natural ones (Layout/replaced.zig).
pub const Replaced = enum(u2) {
    no,
    /// An object sized by CSS 2.1 §10.3.2 / §10.6.2 in full: an `<svg>` root,
    /// a `<canvas>`, an image whose natural size is known.
    object,
    /// An image whose natural size the host does not know (not loaded,
    /// broken): sized like an empty box. Its alternative text and a broken
    /// image's rendering (HTML §15.4.1) are not implemented.
    unsized_image,
};

const NodeProperties = struct {
    nodes: []NodeProperty = &.{},
    /// Only used to store cascaded values.
    arena: std.heap.ArenaAllocator.State = .{},

    pub fn initNodes(np: *NodeProperties, allocator: Allocator, count: u32) !void {
        np.nodes = try allocator.alloc(NodeProperty, count);
        @memset(np.nodes, .{});
    }

    fn deinit(np: *NodeProperties, allocator: Allocator) void {
        allocator.free(np.nodes);
        np.nodes = &.{};
        np.arena.promote(allocator).deinit();
    }

    fn getOrPutNode(np: *NodeProperties, _: Allocator, node: NodeId) *NodeProperty {
        return &np.nodes[@intCast(node.value)];
    }
};

pub fn setNodeProperty(
    env: *Environment,
    comptime field: std.meta.FieldEnum(NodeProperty),
    node: NodeId,
    value: @FieldType(NodeProperty, @tagName(field)),
) !void {
    const value_ptr = env.node_properties.getOrPutNode(env.allocator, node);
    @field(value_ptr, @tagName(field)) = value;
}

pub fn getNodeProperty(
    env: *const Environment,
    comptime field: std.meta.FieldEnum(NodeProperty),
    node: NodeId,
) @FieldType(NodeProperty, @tagName(field)) {
    const index: u32 = @intCast(node.value);
    if (index >= env.node_properties.nodes.len) return @field(@as(NodeProperty, .{}), @tagName(field));
    return @field(env.node_properties.nodes[index], @tagName(field));
}

pub fn getNodePropertyPtr(
    env: *Environment,
    comptime field: std.meta.FieldEnum(NodeProperty),
    node: NodeId,
) *@FieldType(NodeProperty, @tagName(field)) {
    const value_ptr = env.node_properties.getOrPutNode(env.allocator, node);
    return &@field(value_ptr, @tagName(field));
}

/// Record `node`'s ID. Several elements may carry the same ID (an ID
/// selector matches each of them); `getElementById` answers the first one
/// registered.
pub fn registerId(env: *Environment, id: IdName, node: NodeId) !void {
    try env.nodes_to_ids.put(env.allocator, node, id);
    const gop = try env.ids_to_nodes.getOrPut(env.allocator, id);
    if (!gop.found_existing) gop.value_ptr.* = node;
}

pub fn getElementById(env: *const Environment, id: IdName) ?NodeId {
    return env.ids_to_nodes.get(id);
}

/// Whether `node` carries the ID `id`.
pub fn nodeHasId(env: *const Environment, node: NodeId, id: IdName) bool {
    const own = env.nodes_to_ids.get(node) orelse return false;
    return own == id;
}

/// Make room in the per-node tables for `count` nodes: a host that keeps
/// one environment across document mutations maps new nodes after the
/// first cascade.
pub fn ensureNodeCapacity(env: *Environment, count: u32) !void {
    const nodes = &env.node_properties.nodes;
    if (nodes.len >= count) return;
    const old = nodes.len;
    nodes.* = try env.allocator.realloc(nodes.*, @max(count, old + old / 2));
    @memset(nodes.*[old..], .{});
}

/// Forget what the environment knows about `node` — its properties, ID,
/// classes and attributes — so the host can describe it again (its
/// attributes changed) or retire it (it left the document; its NodeId is
/// not reused).
pub fn clearNodeData(env: *Environment, node: NodeId) void {
    _ = env.placeholder_nodes.remove(node);
    if (env.nodes_to_classes.fetchRemove(node)) |kv| env.allocator.free(kv.value);
    if (env.nodes_to_attributes.fetchRemove(node)) |kv| env.allocator.free(kv.value);
    if (env.nodes_to_ids.fetchRemove(node)) |kv| {
        if (env.ids_to_nodes.get(kv.value)) |owner| {
            if (std.meta.eql(owner, node)) _ = env.ids_to_nodes.remove(kv.value);
        }
    }
    env.resetNodeProperties(node);
}

/// Reset `node`'s `NodeProperty` slot to the defaults.
pub fn resetNodeProperties(env: *Environment, node: NodeId) void {
    const index: usize = @intCast(node.value);
    if (index < env.node_properties.nodes.len) env.node_properties.nodes[index] = .{};
}

/// Return to the pool what the cascade held for `node`, which is gone for good
/// (a NodeId is not reused): its storage's cascaded values and pending lists.
pub fn releaseNodeStorage(env: *Environment, node: NodeId) void {
    const index: usize = @intCast(node.value);
    if (index >= env.cascade_db.node_storage.len) return;
    const storage = &env.cascade_db.node_storage[index];
    storage.custom_properties.deinit(env.allocator);
    cascade.Database.Storage.release(storage, &env.cascade_db, env.allocator) catch {};
    storage.* = .{};
}

/// Remove every ::before / ::after node `createPseudoNodes` made (before a
/// full cascade over a retained environment; the cascade creates them
/// anew). Their NodeId values are reused.
pub fn discardAllPseudoNodes(env: *Environment) void {
    // The anonymous table objects (`zss.table_fixup` makes them again).
    roots: while (true) {
        var it = env.table_wrapper_children.valueIterator();
        while (it.next()) |l| if (!env.table_wrappers.contains(l.parent.value)) {
            env.discardTableWrappersOf(l.parent);
            continue :roots;
        };
        break;
    }
    var it = env.pseudo_nodes.valueIterator();
    while (it.next()) |element| env.freePseudoNode(element.*);
    env.pseudo_nodes.clearRetainingCapacity();
    var dit = env.details.valueIterator();
    while (dit.next()) |d| {
        env.freePseudoNode(d.content);
        if (d.default_summary) |s| env.freePseudoNode(s);
    }
    env.details.clearRetainingCapacity();
    var sit = env.selects.valueIterator();
    while (sit.next()) |s| env.freePseudoNode(s.node);
    env.selects.clearRetainingCapacity();
}

/// Make an anonymous table object of kind `kind` among the box-tree children of
/// `parent` (`zss.table_fixup`), holding `run`, with the UA declarations `block`.
pub fn addTableWrapper(env: *Environment, parent: NodeId, kind: TableWrapper.Kind, run: []const NodeId, block: zss.Declarations.Block) !void {
    const allocator = env.allocator;
    const node = try env.createPseudoNode(parent, .table_wrapper, null);
    const db = &env.cascade_db;
    try db.node_storage[@intCast(node.value)].applyDeclBlock(db, allocator, &env.decls, block, .normal);
    var owned: std.ArrayListUnmanaged(NodeId) = .empty;
    try owned.appendSlice(allocator, run);
    try env.table_wrappers.put(allocator, node.value, .{ .kind = kind, .parent = parent, .run = owned });
    for (run) |child| try env.table_wrapped.put(allocator, child.value, node);
    const entry = try env.table_wrapper_children.getOrPut(allocator, parent.value);
    if (!entry.found_existing) entry.value_ptr.* = .{ .parent = parent };
    try entry.value_ptr.list.append(allocator, node);
}

/// Remove the anonymous table objects made among the children of `parent` (and
/// those nested in them): its children are its own again.
pub fn discardTableWrappersOf(env: *Environment, parent: NodeId) void {
    var kv = env.table_wrapper_children.fetchRemove(parent.value) orelse return;
    for (kv.value.list.items) |w| env.discardTableWrapper(w);
    kv.value.list.deinit(env.allocator);
}

fn discardTableWrapper(env: *Environment, wrapper: NodeId) void {
    var kv = env.table_wrappers.fetchRemove(wrapper.value) orelse return;
    env.discardTableWrappersOf(wrapper);
    const outer = env.table_wrappers.contains(kv.value.parent.value);
    for (kv.value.run.items) |child| {
        if (outer) {
            if (env.table_wrapped.getPtr(child.value)) |w| w.* = kv.value.parent;
        } else _ = env.table_wrapped.remove(child.value);
    }
    kv.value.run.deinit(env.allocator);
    env.freePseudoNode(wrapper);
}

/// The element or pseudo node whose children the wrapper `wrapper` was made among.
fn tableWrapperRoot(env: *const Environment, wrapper: NodeId) NodeId {
    var w = wrapper;
    while (env.table_wrappers.get(w.value)) |rec| w = rec.parent;
    return w;
}

/// Remove the label node `zss.select` made for `element` (no drop-down box in the
/// box tree any more).
pub fn discardSelect(env: *Environment, element: NodeId) void {
    const kv = env.selects.fetchRemove(element.value) orelse return;
    env.freePseudoNode(kv.value.node);
}

/// Remove the nodes `zss.details` made for `element` (no `details` element in the
/// box tree any more).
pub fn discardDetails(env: *Environment, element: NodeId) void {
    const kv = env.details.fetchRemove(element.value) orelse return;
    env.freePseudoNode(kv.value.content);
    if (kv.value.default_summary) |s| env.discardDefaultSummary(s);
}

/// Remove a default summary node and its ::marker.
pub fn discardDefaultSummary(env: *Environment, node: NodeId) void {
    env.discardMarkerNode(node);
    env.freePseudoNode(node);
}

/// Remove `element`'s ::before / ::after / ::marker nodes (before restyling it,
/// `cascade.restyle`).
/// (Its ::marker stays: `zss.counters` updates it in place.)
/// The text a ::before / ::after with cascaded values `storage` starts with, or
/// null when its `content` generates no box (`normal`, `none`: CSS Pseudo 4 §2.6).
fn generatedText(storage: *const cascade.Database.Storage) ?TextId {
    const declared = storage.getPtr(.generated_content) orelse return null;
    return switch (declared.content) {
        .declared => |content| switch (content) {
            .normal, .none => null,
            .empty_string => .empty_string,
            .string => |id| id,
            // Its text is resolved by `zss.counters` (counters, quotes and
            // attributes where the box is).
            .list => .empty_string,
        },
        else => null,
    };
}

/// After a restyle of `element` that kept its ::before / ::after nodes
/// (`cascade.restyle`): remove those whose pseudo-element no longer generates a
/// box (no declarations apply, or `content` is `normal` / `none`).
pub fn discardStalePseudoNodesOf(env: *Environment, element: NodeId) void {
    inline for (.{ .before, .after }) |pseudo| {
        const key: cascade.Database.PseudoKey = .{ .node = element, .pseudo = pseudo };
        if (env.pseudo_nodes.get(key)) |node| {
            const generates = if (env.cascade_db.pseudo_map.getPtr(key)) |storage| generatedText(storage) != null else false;
            if (!generates) {
                _ = env.pseudo_nodes.remove(key);
                env.freePseudoNode(node);
            }
        }
    }
}

pub fn discardPseudoNodesOf(env: *Environment, element: NodeId) void {
    inline for (.{ .before, .after }) |pseudo| {
        if (env.pseudo_nodes.fetchRemove(.{ .node = element, .pseudo = pseudo })) |kv| env.freePseudoNode(kv.value);
    }
}

/// Remove `element`'s ::marker node (`zss.counters`: it is no list item any more).
pub fn discardMarkerNode(env: *Environment, element: NodeId) void {
    if (env.pseudo_nodes.fetchRemove(.{ .node = element, .pseudo = .marker })) |kv| env.freePseudoNode(kv.value);
}

/// A new ::marker node for `element`, with a text node holding `text`; its
/// cascaded values are empty (`zss.counters` sets them).
pub fn createMarkerNode(env: *Environment, element: NodeId, text: TextId) !NodeId {
    const node = try env.createPseudoNode(element, .marker, text);
    try env.pseudo_nodes.put(env.allocator, .{ .node = element, .pseudo = .marker }, node);
    return node;
}

/// A new pseudo node of `kind` whose parent is `parent`, with a text child holding
/// `text` if given; its cascaded values are empty (the caller sets them). The
/// caller records it (`pseudo_nodes`, `details`).
pub fn createPseudoNode(env: *Environment, parent: NodeId, kind: PseudoLink.Kind, text: ?TextId) !NodeId {
    const allocator = env.allocator;
    const group = env.pseudo_group orelse blk: {
        const g = try env.addNodeGroup();
        env.pseudo_group = g;
        break :blk g;
    };
    const total = env.node_count + 2;
    if (env.node_properties.nodes.len < total) {
        const old = env.node_properties.nodes.len;
        env.node_properties.nodes = try allocator.realloc(env.node_properties.nodes, total);
        @memset(env.node_properties.nodes[old..], .{});
    }
    if (env.cascade_db.node_storage.len < total) {
        const old = env.cascade_db.node_storage.len;
        env.cascade_db.node_storage = try allocator.realloc(env.cascade_db.node_storage, total);
        @memset(env.cascade_db.node_storage[old..], .{});
    }
    const node: NodeId = .{ .group = group, .value = env.allocPseudoValue() };
    const text_node: ?NodeId = if (text != null) .{ .group = group, .value = env.allocPseudoValue() } else null;
    try env.pseudo_links.put(allocator, node.value, .{ .parent = parent, .child = text_node, .kind = kind });
    env.node_properties.nodes[@intCast(node.value)] = .{ .category = .element };
    if (text_node) |t| {
        try env.pseudo_links.put(allocator, t.value, .{ .parent = node, .child = null, .kind = .text });
        env.node_properties.nodes[@intCast(t.value)] = .{ .category = .text, .text = text.? };
    }
    const slot = &env.cascade_db.node_storage[@intCast(node.value)];
    slot.custom_properties.deinit(allocator);
    try cascade.Database.Storage.release(slot, &env.cascade_db, allocator);
    slot.* = .{};
    return node;
}

/// Give pseudo node `node` one text node per string of `runs` (a `content` list's
/// text runs, `types.ContentList.segmentCount`), reusing its text nodes. Returns
/// whether any text changed.
pub fn setPseudoTextRuns(env: *Environment, node: NodeId, runs: []const []const u8) !bool {
    const allocator = env.allocator;
    var old: std.ArrayListUnmanaged(NodeId) = .empty;
    defer old.deinit(allocator);
    var t = env.pseudo_links.get(node.value).?.child;
    while (t) |text_node| : (t = env.pseudo_links.get(text_node.value).?.next) try old.append(allocator, text_node);
    if (old.items.len == runs.len) {
        for (old.items, runs) |text_node, run| {
            if (!std.mem.eql(u8, env.getText(env.getNodeProperty(.text, text_node)), run)) break;
        } else return false;
    }
    if (runs.len > old.items.len) {
        const total = env.node_count + (runs.len - old.items.len);
        if (env.node_properties.nodes.len < total) {
            const len = env.node_properties.nodes.len;
            env.node_properties.nodes = try allocator.realloc(env.node_properties.nodes, total);
            @memset(env.node_properties.nodes[len..], .{});
        }
        if (env.cascade_db.node_storage.len < total) {
            const len = env.cascade_db.node_storage.len;
            env.cascade_db.node_storage = try allocator.realloc(env.cascade_db.node_storage, total);
            @memset(env.cascade_db.node_storage[len..], .{});
        }
    }
    var prev: ?NodeId = null;
    for (runs, 0..) |run, i| {
        const text_node: NodeId = if (i < old.items.len) old.items[i] else blk: {
            const n: NodeId = .{ .group = node.group, .value = env.allocPseudoValue() };
            try env.pseudo_links.put(allocator, n.value, .{ .parent = node, .child = null, .kind = .text });
            break :blk n;
        };
        if (prev) |p| env.pseudo_links.getPtr(p.value).?.next = text_node else env.pseudo_links.getPtr(node.value).?.child = text_node;
        env.node_properties.nodes[@intCast(text_node.value)] = .{ .category = .text, .text = try env.addTextFromString(run) };
        prev = text_node;
    }
    if (prev) |p| env.pseudo_links.getPtr(p.value).?.next = null else env.pseudo_links.getPtr(node.value).?.child = null;
    if (old.items.len > runs.len) for (old.items[runs.len..]) |extra| {
        _ = env.pseudo_links.remove(extra.value);
        try env.free_pseudo_values.append(allocator, extra.value);
    };
    return true;
}

fn freePseudoNode(env: *Environment, element: NodeId) void {
    _ = env.markers.remove(element.value);
    // Its cascaded values go with it (the NodeId is reused: a new node starts empty).
    env.releaseNodeStorage(element);
    // Anonymous table objects that hold it or are made among its children go:
    // `zss.table_fixup` makes them again.
    if (env.table_wrapper_children.count() != 0 and !env.table_wrappers.contains(element.value)) {
        if (env.table_wrapped.get(element.value)) |w| env.discardTableWrappersOf(env.tableWrapperRoot(w));
        env.discardTableWrappersOf(element);
    }
    const link = env.pseudo_links.fetchRemove(element.value) orelse return;
    var next = link.value.child;
    while (next) |text| {
        next = if (env.pseudo_links.fetchRemove(text.value)) |t| t.value.next else null;
        env.free_pseudo_values.append(env.allocator, text.value) catch {};
    }
    env.free_pseudo_values.append(env.allocator, element.value) catch {};
}

/// A NodeId value for a pseudo-element node: a discarded one, else the next
/// free value (the host's document nodes take values from `node_count` too).
fn allocPseudoValue(env: *Environment) usize {
    if (env.free_pseudo_values.pop()) |value| return value;
    defer env.node_count += 1;
    return env.node_count;
}

/// Discard every cascaded value so the cascade can run again over the
/// (possibly changed) document.
pub fn resetCascade(env: *Environment) !void {
    env.cascade_db.deinit(env.allocator);
    env.cascade_db = .{};
    try env.cascade_db.initNodes(env.allocator, env.node_count);
}

/// Store the class names associated with a DOM node.
/// The caller must pass an allocator-owned slice; ownership transfers to the Environment.
pub fn registerClasses(env: *Environment, node: NodeId, class_names_slice: []const ClassName) !void {
    try env.nodes_to_classes.put(env.allocator, node, class_names_slice);
}

/// Returns true if the given node has the specified class name.
pub fn nodeHasClass(env: *const Environment, node: NodeId, class_name: ClassName) bool {
    const classes = env.nodes_to_classes.get(node) orelse return false;
    for (classes) |cn| {
        if (cn == class_name) return true;
    }
    return false;
}

/// Intern a class name from a raw UTF-8 string (e.g. from a DOM class attribute).
/// Uses the same case sensitivity as the class_names interner was initialized with.
pub fn addClassNameFromString(env: *Environment, string: []const u8) !ClassName {
    const index = switch (env.id_class_sensitivity) {
        inline else => |case| try env.class_names.addFromString(case, env.allocator, string),
    };
    return @enumFromInt(index);
}

/// Intern an ID name from a raw UTF-8 string (e.g. from a DOM id attribute).
pub fn addIdNameFromString(env: *Environment, string: []const u8) !IdName {
    const index = switch (env.id_class_sensitivity) {
        inline else => |case| try env.id_names.addFromString(case, env.allocator, string),
    };
    return @enumFromInt(index);
}

/// Intern a type name from a raw UTF-8 string.
pub fn typeNameFromString(env: *Environment, string: []const u8) !TypeName {
    const index = switch (env.case_options.type_names) {
        inline else => |case| try env.type_names.addFromString(case, env.allocator, string),
    };
    return @enumFromInt(index);
}

/// Intern an attribute name from a raw UTF-8 string (e.g. from a DOM attribute name).
pub fn addAttributeNameFromString(env: *Environment, string: []const u8) !AttributeName {
    const index = switch (env.case_options.type_names) {
        inline else => |case| try env.attribute_names.addFromString(case, env.allocator, string),
    };
    return @enumFromInt(index);
}

/// Intern an attribute value from a raw UTF-8 string.
/// Uses sensitive interning; the case-insensitive variant is populated automatically.
pub fn addAttributeValueFromString(env: *Environment, string: []const u8) !AttributeValue {
    switch (env.case_options.attribute_values) {
        .insensitive => {
            const index = try env.attribute_values_insensitive.addFromString(.insensitive, env.allocator, string);
            return @enumFromInt(index);
        },
        .sensitive => {
            const index = try env.attribute_values_sensitive.addFromString(.sensitive, env.allocator, string);
            if (index == env.attribute_values_sensitive_to_insensitive.items.len) {
                const index_insensitive = try env.attribute_values_insensitive.addFromString(.insensitive, env.allocator, string);
                try env.attribute_values_sensitive_to_insensitive.append(env.allocator, index_insensitive);
            }
            return @enumFromInt(index);
        },
    }
}

/// Store the attributes associated with a DOM node.
/// The caller must pass an allocator-owned slice; ownership transfers to the Environment.
pub fn registerAttributes(env: *Environment, node: NodeId, attrs: []const NodeAttribute) !void {
    try env.nodes_to_attributes.put(env.allocator, node, attrs);
}

/// Return the value of the node's attribute `name` in no namespace, or
/// null if it is absent.
pub fn nodeGetAttributeValue(env: *const Environment, node: NodeId, name: AttributeName) ?AttributeValue {
    return env.nodeAttributeMatching(node, .{ .namespace = .none, .name = name }, 0);
}

/// Return true if the node has an attribute with the given local name in
/// any namespace — a necessary condition for every attribute selector
/// naming it (the invalidation prefilters ask this).
pub fn nodeHasAttribute(env: *const Environment, node: NodeId, name: AttributeName) bool {
    return env.nodeAttributeMatching(node, .{ .namespace = .any, .name = name }, 0) != null;
}

/// The value of the node's attribute whose interned name matches the given
/// (lowercase) string, without interning the name — for matchers that run on
/// a `const Environment` (`:lang()`).
pub fn nodeAttributeValueByName(env: *const Environment, node: NodeId, name_str: []const u8) ?AttributeValue {
    const attrs = env.nodes_to_attributes.get(node) orelse return null;
    for (attrs) |attr| {
        if (attr.namespace != .none) continue;
        var it = env.attribute_names.iterator(@intFromEnum(attr.name));
        if (it.eql(name_str)) return attr.value;
    }
    return null;
}

/// Return true if the node has an attribute whose interned name matches the given string.
/// Used by pseudo-class matchers (:enabled, :disabled, :checked) that need to check
/// for specific attribute names without interning (const Environment constraint).
/// Assumes name_str is lowercase (HTML attribute names from Lexbor are always lowercase).
pub fn nodeHasAttributeByName(env: *const Environment, node: NodeId, name_str: []const u8) bool {
    const attrs = env.nodes_to_attributes.get(node) orelse return false;
    for (attrs) |attr| {
        if (attr.namespace != .none) continue;
        var it = env.attribute_names.iterator(@intFromEnum(attr.name));
        if (it.eql(name_str)) return true;
    }
    return false;
}

/// True if `node` is an element whose type (tag) name is `tag`. Handles the
/// `anonymous`/`any` sentinels, which have no interned string — zml's `*`
/// elements are anonymous, and indexing the interner with a sentinel is out
/// of bounds. Assumes `tag` is lowercase.
pub fn nodeTagEql(env: *const Environment, node: NodeId, tag: []const u8) bool {
    if (env.getNodeProperty(.category, node) != .element) return false;
    const type_name = env.getNodeProperty(.type, node).name;
    if (type_name == .anonymous or type_name == .any) return false;
    var it = env.type_names.iterator(@intFromEnum(type_name));
    return it.eql(tag);
}

pub const Testing = struct {
    pub fn expectEqualTypeNames(testing: *const Testing, expected: []const u8, type_name: TypeName) !void {
        const env: *const Environment = @alignCast(@fieldParentPtr("testing", testing));
        var iterator = env.type_names.iterator(@intFromEnum(type_name));
        try std.testing.expect(iterator.eql(expected));
    }
};

pub const MediaSettings = struct {
    media_type: zss.media.Device.MediaType = .screen,
    color_scheme: zss.media.Device.ColorScheme = .light,
    reduced_motion: zss.media.Device.Reduce = .@"no-preference",
    contrast: zss.media.Device.Contrast = .@"no-preference",
    forced_colors: zss.media.Device.ForcedColors = .none,
};

/// The device `@media` rules of this environment are evaluated for.
pub fn mediaDevice(env: *const Environment) zss.media.Device {
    return .{
        .width_px = @floatFromInt(env.viewport_width_px),
        .height_px = @floatFromInt(env.viewport_height_px),
        .configured = env.viewport_configured,
        .media_type = env.media_settings.media_type,
        .color_scheme = env.media_settings.color_scheme,
        .reduced_motion = env.media_settings.reduced_motion,
        .contrast = env.media_settings.contrast,
        .forced_colors = env.media_settings.forced_colors,
    };
}
