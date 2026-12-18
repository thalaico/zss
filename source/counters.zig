//! CSS Lists 3 §4 counters and §2 the ::marker of list items, after the cascade.
//!
//! `run` walks the elements and pseudo-elements in tree order as box generation
//! sees them (`Environment.boxFirstChild` / `boxNextSibling`: ::marker, ::before,
//! children, ::after; the flat tree), keeps the CSS counters set of §4.3 — a
//! counter is in scope for its creator's descendants and following siblings, a
//! new one replaces one of a previous sibling and nests in one of an ancestor,
//! values flow in tree order — and applies each element's `counter-reset`,
//! `counter-increment` (with the implicit `list-item` increment of §4.4) and
//! `counter-set`, in that order. An element that generates no box (`display:
//! none`, `contents`) changes no counter (§4.5); a `display: none` subtree is not
//! entered. A reversed counter instantiated without a value (§4.3.2) takes the
//! value of the spec's algorithm, computed by a first walk.
//!
//! Every list item (`display: list-item`) then gets its ::marker node (§2.1): its
//! text is the marker string — `::marker { content }` when not `normal`, else the
//! `list-style-type` representation of the item's `list-item` counter with the
//! counter style's prefix and suffix (Counter Styles 3 §2.2), or the string; no
//! marker for `none`. `disc`, `circle`, `square` and the disclosure styles are
//! drawn as shapes (`types.MarkerShape`). The node's cascaded values are those of
//! the element's `::marker` rules that apply to a marker (CSS Pseudo 4 §3.4, with
//! the properties Chromium also applies: line-height, letter / word spacing,
//! text-transform, cursor) over the UA rules of CSS Lists 3 §3.1 and Blink's
//! marker margins (`MarkerUa`).
//!
//! A `content` list (CSS Content 3 §1.1) of a ::before / ::after or a ::marker gets
//! its text where the walk reaches the pseudo-element (after the pseudo-element's own
//! counter properties): `counter()` is the innermost counter of the name in the
//! counter style (CSS Lists 3 §4.6; a counter not in scope is instantiated on the
//! pseudo-element at 0, §4.5), `counters()` all of them outermost first, joined by
//! the separator; `attr()` the originating element's attribute (or the fallback);
//! quotes by the quote depth (CSS Content 3 §2.2), kept in the walk's order: an
//! open-quote takes the pair of the current depth (the last pair beyond them) and
//! increments it, a close-quote decrements it first and produces nothing at depth 0.
//! The marks are the `quotes` value's, or for `auto` the content language's
//! (`zss.quotes`).
//!
//! Not done: `list-style-image` (the image is not shown: the marker is the counter
//! style's, as for an image that does not load), `@counter-style`, `symbols()`.
//! The content language is the `lang` attribute's only (not `xml:lang`, the
//! `Content-Language` header or meta).

const std = @import("std");
const Allocator = std.mem.Allocator;

const zss = @import("zss.zig");
const Environment = zss.Environment;
const NodeId = Environment.NodeId;
const Storage = zss.cascade.Database.Storage;
const groups = zss.values.groups;
const types = zss.values.types;
const counter_styles = types.counter_styles;

/// The UA rules a marker takes (CSS Lists 3 §3.1 `::marker { white-space: pre;
/// text-transform: none }`; the box and margins as Blink's `ListMarker`
/// `InlineMarginsForInside`: a symbol inside -1px / 1em, a disclosure 0 / 0.4em). An
/// outside marker is a block that its list item places (`Layout/markers.zig`).
pub const MarkerUa = enum(u2) {
    outside,
    inside_text,
    inside_symbol,
    inside_disclosure,

    const css = [4][]const u8{
        "display: block; width: max-content; white-space: pre; text-transform: none",
        "display: inline; white-space: pre; text-transform: none",
        "display: inline; white-space: pre; text-transform: none; margin-left: -1px; margin-right: 1em",
        "display: inline; white-space: pre; text-transform: none; margin-right: 0.4em",
    };
};

/// The inherited and non-inherited values the walk needs of an element.
const Frame = struct {
    node: NodeId,
    /// `active.items.len` after the element's own counters: what its children
    /// instantiate comes after, and goes out of scope with the element.
    mark: usize,
    /// CSS Contain 2 §3.3: under an element with style containment, increments
    /// and sets reach only counters instantiated in its subtree (from this index
    /// of `active`).
    floor: usize = 0,
    /// CSS Contain 2 §3.4: under style containment the changes of the quote depth
    /// stay in the subtree: the depth to restore when the walk leaves the element.
    quote_restore: ?u32 = null,
    display: types.Display,
    list_style_type: types.ListStyleType,
    list_style_position: types.ListStylePosition,
    list_style_image: types.BackgroundImage,
    quotes: types.Quotes,
    counters: groups.Counters,
};

/// The text a ::before / ::after with a `content` list gets (`Walk.contentText`).
const TextWant = struct {
    /// The originating element.
    element: NodeId,
    text_node: NodeId,
    text: []const u8,
};

const Counter = struct {
    name: types.CounterName,
    creator: NodeId,
    value: i64,
    reversed: bool,
    /// The §4.3.2 computation this counter feeds (first walk only).
    calc: ?u32 = null,
};

const CalcKey = struct { creator: usize, name: types.CounterName };
/// §4.3.2 "the initial value" of a reversed counter instantiated without one.
const Calc = struct {
    key: CalcKey,
    num: i64 = 0,
    last_nonzero: i64 = 0,
    done: bool = false,
};

const Wanted = struct {
    element: NodeId,
    shape: types.MarkerShape,
    ua: MarkerUa,
    text: []const u8,
    /// A `content` list's text runs (`types.ContentList.segmentCount`), each a text
    /// node of its own; null: `text` alone.
    runs: ?[]const []const u8 = null,
};

const Walk = struct {
    env: *Environment,
    arena: Allocator,
    /// The counters in scope, innermost last.
    active: std.ArrayListUnmanaged(Counter) = .empty,
    /// First walk: computations of reversed counters' initial values.
    calcs: ?*std.ArrayListUnmanaged(Calc),
    /// Second walk: their results.
    initial: *const std.AutoHashMapUnmanaged(CalcKey, i64),
    reversed_without_value: bool = false,
    /// Final walk: the markers the list items get.
    wanted: ?*std.ArrayListUnmanaged(Wanted),
    /// The texts of ::before / ::after with a `content` list.
    texts: ?*std.ArrayListUnmanaged(TextWant) = null,
    /// CSS Content 3 §2.2: the nesting depth of quotes, in the walk's order.
    quote_depth: u32 = 0,
    /// First walk: `details` elements get their nodes (`zss.details`) as the walk
    /// reaches them, before it goes down into them.
    details: ?struct {
        names: zss.details.Names,
        seen: *std.AutoHashMapUnmanaged(usize, void),
        /// Drop-down selects get their label node (`zss.select`) the same way.
        select_names: zss.select.Names,
        selects_seen: *std.AutoHashMapUnmanaged(usize, void),
        /// The boxes the walk reached that have anonymous table objects among their children.
        table_seen: *std.AutoHashMapUnmanaged(usize, void),
        allocator: Allocator,
        changed: ?*std.ArrayListUnmanaged(NodeId),
    } = null,

    fn innermost(w: *Walk, name: types.CounterName) ?*Counter {
        return w.innermostFrom(name, 0);
    }

    /// The innermost counter of `name` at index `floor` of `active` or later.
    fn innermostFrom(w: *Walk, name: types.CounterName, floor: usize) ?*Counter {
        var i = w.active.items.len;
        while (i > floor) {
            i -= 1;
            if (w.active.items[i].name == name) return &w.active.items[i];
        }
        return null;
    }

    /// §4.3.2 "instantiate a counter".
    fn instantiate(w: *Walk, name: types.CounterName, element: NodeId, reversed: bool, value: ?i64, parent_mark: usize) !*Counter {
        // Step 2: one of the element or of a previous sibling is replaced.
        var i = w.active.items.len;
        while (i > 0) {
            i -= 1;
            if (w.active.items[i].name != name) continue;
            if (i >= parent_mark) _ = w.active.orderedRemove(i);
            break;
        }
        var counter: Counter = .{ .name = name, .creator = element, .value = value orelse 0, .reversed = reversed };
        if (reversed and value == null) {
            const key: CalcKey = .{ .creator = element.value, .name = name };
            if (w.calcs) |calcs| {
                counter.calc = @intCast(calcs.items.len);
                try calcs.append(w.arena, .{ .key = key });
                w.reversed_without_value = true;
            } else {
                counter.value = w.initial.get(key) orelse 0;
            }
        }
        try w.active.append(w.arena, counter);
        return &w.active.items[w.active.items.len - 1];
    }

    /// One element (or pseudo-element): returns the frame its children see, or
    /// null when they are not visited.
    fn visit(w: *Walk, node: NodeId, parent: *const Frame, is_root: bool) !?Frame {
        const env = w.env;
        var storage: ?*const Storage = env.cascade_db.getStorage(node);
        var display = field(.box_style, "display", storage, parent.display);
        if (display == .contents) {
            if (is_root) display = .block else if (zss.Layout.StyleComputer.displayContentsIsNone(env, node)) display = .none;
        }
        // CSS Pseudo 4 §2.6: a ::before / ::after exists only while its content
        // generates a box (`Environment.createPseudoNodes`).
        if (display == .none) return null;
        if (w.details) |d| if (!is_root and env.pseudoLink(node) == null and d.names.isDetails(env, node)) {
            try d.seen.put(w.arena, node.value, {});
            try zss.details.update(env, d.names, node, d.allocator, d.changed);
            // Making nodes may move the storage table.
            storage = env.cascade_db.getStorage(node);
        };
        if (w.details) |d| if (!is_root and env.pseudoLink(node) == null and d.select_names.isSelect(env, node) and zss.select.isDropDown(env, node)) {
            try d.selects_seen.put(w.arena, node.value, {});
            const native = field(.box_style, "appearance", storage, zss.values.types.Appearance.none).native();
            try zss.select.update(env, node, native, w.arena, d.allocator, d.changed);
            storage = env.cascade_db.getStorage(node);
        };
        // Anonymous table objects among its children (`zss.table_fixup`).
        if (w.details) |d| {
            try zss.table_fixup.update(env, node, display, parent.display, w.arena, d.allocator, d.changed);
            if (env.table_wrapper_children.contains(node.value)) try d.table_seen.put(w.arena, node.value, {});
            storage = env.cascade_db.getStorage(node);
        }
        var frame: Frame = .{
            .node = node,
            .mark = 0,
            .floor = parent.floor,
            .display = display,
            .list_style_type = field(.font, "list_style_type", storage, parent.list_style_type),
            .list_style_position = field(.font, "list_style_position", storage, parent.list_style_position),
            .list_style_image = field(.font, "list_style_image", storage, parent.list_style_image),
            .quotes = field(.font, "quotes", storage, parent.quotes),
            .counters = .{
                .counter_reset = field(.counters, "counter_reset", storage, parent.counters.counter_reset),
                .counter_increment = field(.counters, "counter_increment", storage, parent.counters.counter_increment),
                .counter_set = field(.counters, "counter_set", storage, parent.counters.counter_set),
            },
        };
        const list_item = display == .list_item;
        // §4.5: an element that generates no box changes no counter.
        if (display != .contents) try w.applyCounters(node, &frame.counters, list_item, parent.mark, parent.floor);
        if (w.texts) |texts| if (env.pseudoLink(node)) |link| if (link.kind == .before or link.kind == .after) {
            switch (field(.generated_content, "content", storage, @as(types.Content, .normal))) {
                .list => |list| {
                    var runs: std.ArrayListUnmanaged([]const u8) = .empty;
                    try w.contentRuns(list, node, link.parent, frame.quotes, parent.mark, &runs);
                    var text_node = link.child;
                    for (runs.items) |run_text| {
                        const t = text_node orelse break;
                        try texts.append(w.arena, .{ .element = link.parent, .text_node = t, .text = run_text });
                        text_node = env.pseudoLink(t).?.next;
                    }
                },
                else => {},
            }
        };
        frame.mark = w.active.items.len;
        // CSS Contain 2 §3.3: style containment scopes `counter-increment` and
        // `counter-set` to the subtree (`types.Containment.of`: `contain: style`,
        // `content-visibility: hidden`, a query container).
        if (types.Containment.of(
            display,
            env.getNodeProperty(.replaced, node) != .no,
            field(.box_style, "contain", storage, types.Contain.none),
            field(.box_style, "container_type", storage, types.ContainerType.normal),
            field(.box_style, "content_visibility", storage, types.ContentVisibility.visible),
        ).style) {
            frame.floor = frame.mark;
            frame.quote_restore = w.quote_depth;
        }
        if (list_item) if (w.wanted) |wanted| try w.marker(node, &frame, wanted);
        return frame;
    }

    fn applyCounters(w: *Walk, node: NodeId, counters: *const groups.Counters, list_item: bool, parent_mark: usize, floor: usize) !void {
        // counter-reset: a name given more than once counts once, its last (§4.1).
        if (entriesOf(counters.counter_reset)) |entries| for (entries, 0..) |entry, i| {
            if (namedAfter(entries, i, entry.name)) continue;
            _ = try w.instantiate(entry.name, node, entry.reversed, if (entry.value) |v| @as(i64, v) else null, parent_mark);
        };
        const increments = entriesOf(counters.counter_increment) orelse &.{};
        const sets = entriesOf(counters.counter_set) orelse &.{};
        // §4.4: a list item increments `list-item` unless its counter-increment names it.
        const implicit = list_item and for (increments) |e| {
            if (e.name == types.list_item_counter) break false;
        } else true;
        if (implicit) {
            const c = w.innermostFrom(types.list_item_counter, floor) orelse try w.instantiate(types.list_item_counter, node, false, null, parent_mark);
            const by: i64 = if (c.reversed) -1 else 1;
            c.value +|= by;
            w.noteCalc(c, by, null);
        }
        // §4.2: increments of one name compound, the last set wins; the counter is
        // instantiated (at 0) where there is none.
        for (increments, 0..) |entry, i| {
            if (firstIndex(increments, entry.name) != i) continue;
            var by: i64 = 0;
            for (increments[i..]) |e| if (e.name == entry.name) {
                by +|= e.value orelse 1;
            };
            const set: ?i64 = lastSet(sets, entry.name);
            const c = w.innermostFrom(entry.name, floor) orelse try w.instantiate(entry.name, node, false, null, parent_mark);
            c.value +|= by;
            if (set) |v| c.value = v;
            w.noteCalc(c, by, set);
        }
        for (sets, 0..) |entry, i| {
            if (namedAfter(sets, i, entry.name)) continue;
            if (firstIndex(increments, entry.name) != null) continue; // done above
            const v: i64 = entry.value orelse 0;
            const c = w.innermostFrom(entry.name, floor) orelse try w.instantiate(entry.name, node, false, null, parent_mark);
            c.value = v;
            w.noteCalc(c, 0, v);
        }
    }

    /// §4.3.2 step 3 for one element that increments by `by` and / or sets to `set`.
    fn noteCalc(w: *Walk, c: *const Counter, by: i64, set: ?i64) void {
        const calcs = w.calcs orelse return;
        const index = c.calc orelse return;
        const calc = &calcs.items[index];
        if (calc.done) return;
        const negated = 0 -| by;
        if (negated != 0) calc.last_nonzero = negated;
        if (set) |v| {
            calc.num +|= v;
            calc.done = true;
            return;
        }
        calc.num +|= negated;
    }

    /// The text of a `content` list at this point of the walk, for pseudo-element (or
    /// marker) `creator` of `element`; a counter not in scope is instantiated on
    /// `creator` (`parent_mark`: as for its counter properties).
    /// The text runs of a `content` list (`types.ContentList.segmentCount`).
    fn contentRuns(w: *Walk, list: *const types.ContentList, creator: NodeId, element: NodeId, quotes_value: types.Quotes, parent_mark: usize, runs: *std.ArrayListUnmanaged([]const u8)) !void {
        var out: std.ArrayList(u8) = .empty;
        for (list.items, 0..) |item, i| {
            try w.contentItem(&out, item, creator, element, quotes_value, parent_mark);
            const joins_next = i + 1 < list.items.len and types.ContentList.isStringLike(item) and types.ContentList.isStringLike(list.items[i + 1]);
            if (joins_next) continue;
            try runs.append(w.arena, out.items);
            out = .empty;
        }
    }

    fn contentItem(w: *Walk, out: *std.ArrayList(u8), item: types.ContentItem, creator: NodeId, element: NodeId, quotes_value: types.Quotes, parent_mark: usize) !void {
        const env = w.env;
        switch (item) {
            .string => |id| try out.appendSlice(w.arena, env.getText(id)),
            .counter => |c| {
                const value = if (w.innermost(c.name)) |counter| counter.value else (try w.instantiate(c.name, creator, false, null, parent_mark)).value;
                if (c.style) |s| try counter_styles.represent(out, w.arena, env.counterStyle(s), value);
            },
            .counters => |c| {
                if (w.innermost(c.name) == null) _ = try w.instantiate(c.name, creator, false, null, parent_mark);
                var first = true;
                for (w.active.items) |counter| {
                    if (counter.name != c.name) continue;
                    if (!first) try out.appendSlice(w.arena, env.getText(c.separator));
                    first = false;
                    if (c.style) |s| try counter_styles.represent(out, w.arena, env.counterStyle(s), counter.value);
                }
            },
            .attr => |a| {
                if (env.nodeAttributeValueByName(element, env.getText(a.name))) |value| {
                    const text = try env.getAttributeValueString(w.arena, value, .sensitive);
                    try out.appendSlice(w.arena, text);
                } else if (a.fallback) |f| try out.appendSlice(w.arena, env.getText(f));
            },
            .open_quote => {
                try w.appendQuote(out, quotes_value, element, w.quote_depth, 0);
                w.quote_depth +|= 1;
            },
            .close_quote => if (w.quote_depth > 0) {
                w.quote_depth -= 1;
                try w.appendQuote(out, quotes_value, element, w.quote_depth, 1);
            },
            .no_open_quote => w.quote_depth +|= 1,
            .no_close_quote => w.quote_depth -|= 1,
        }
    }

    /// The open (`which` 0) or close (1) quote of depth `depth` (Blink's
    /// `QuotesData`: the last pair for a depth beyond them).
    fn appendQuote(w: *Walk, out: *std.ArrayList(u8), quotes_value: types.Quotes, element: NodeId, depth: u32, which: usize) !void {
        const env = w.env;
        switch (quotes_value) {
            .none => {},
            .pairs => |p| {
                const pair = p.pairs[@min(depth, p.pairs.len - 1)];
                try out.appendSlice(w.arena, env.getText(pair[which]));
            },
            .auto => {
                // Blink (`HTMLQuoteElement::AdjustPseudoStyleLocale`, csswg-drafts
                // #5478): the pseudo-elements of a `q` or `blockquote` take the
                // language of its parent.
                const from = if (env.nodeTagEql(element, "q") or env.nodeTagEql(element, "blockquote")) element.parent(env) else element;
                const lang = if (from) |f| try languageOf(env, w.arena, f) else "";
                const marks = zss.quotes.forLanguage(&env.quotes_cache, env.allocator, lang);
                const mark = marks[@as(usize, @min(depth, 1)) * 2 + which];
                var buf: [4]u8 = undefined;
                const n = std.unicode.utf8Encode(mark, &buf) catch return;
                try out.appendSlice(w.arena, buf[0..n]);
            },
        }
    }

    /// CSS Lists 3 §2.1: the marker of list item `node`.
    fn marker(w: *Walk, node: NodeId, frame: *const Frame, wanted: *std.ArrayListUnmanaged(Wanted)) !void {
        const env = w.env;
        const outside = frame.list_style_position == .outside;
        const marker_storage = env.cascade_db.getPseudoStorage(node, .marker);
        const content: types.Content = if (marker_storage) |s| if (s.getPtr(.generated_content)) |gc| switch (gc.content) {
            .declared => |c| c,
            else => .normal,
        } else .normal else .normal;
        switch (content) {
            .none => return,
            .empty_string => return wanted.append(w.arena, .{ .element = node, .shape = .text, .ua = if (outside) .outside else .inside_text, .text = "" }),
            .string => |id| return wanted.append(w.arena, .{ .element = node, .shape = .text, .ua = if (outside) .outside else .inside_text, .text = env.getText(id) }),
            .list => |list| {
                const marker_quotes = if (marker_storage) |s| field(.font, "quotes", s, frame.quotes) else frame.quotes;
                var runs: std.ArrayListUnmanaged([]const u8) = .empty;
                try w.contentRuns(list, node, node, marker_quotes, frame.mark, &runs);
                return wanted.append(w.arena, .{ .element = node, .shape = .text, .ua = if (outside) .outside else .inside_text, .text = "", .runs = runs.items });
            },
            .normal => {},
        }
        switch (frame.list_style_type) {
            .none => return,
            .string => |id| return wanted.append(w.arena, .{ .element = node, .shape = .text, .ua = if (outside) .outside else .inside_text, .text = env.getText(id) }),
            .counter_style => |name| {
                const style = env.counterStyle(name);
                const value: i64 = if (w.innermost(types.list_item_counter)) |c| c.value else 0;
                var text: std.ArrayList(u8) = .empty;
                try counter_styles.markerString(&text, w.arena, style, value);
                const shape: types.MarkerShape = if (!style.isSymbolMarker()) .text else if (std.mem.eql(u8, style.name, "disc"))
                    .disc
                else if (std.mem.eql(u8, style.name, "circle"))
                    .circle
                else if (std.mem.eql(u8, style.name, "square"))
                    .square
                else if (std.mem.eql(u8, style.name, "disclosure-open"))
                    .disclosure_open
                else
                    .disclosure_closed;
                const ua: MarkerUa = if (outside) .outside else switch (shape) {
                    .text => .inside_text,
                    .disc, .circle, .square => .inside_symbol,
                    .disclosure_open, .disclosure_closed => .inside_disclosure,
                };
                try wanted.append(w.arena, .{ .element = node, .shape = shape, .ua = ua, .text = text.items });
            },
        }
    }

    fn run(w: *Walk) !void {
        const env = w.env;
        const root = env.root_node orelse return;
        const initial_font = groups.Tag.initialValues(.font);
        const top: Frame = .{
            .node = root,
            .mark = 0,
            .display = groups.Tag.initialValues(.box_style).display,
            .list_style_type = initial_font.list_style_type,
            .list_style_position = initial_font.list_style_position,
            .list_style_image = initial_font.list_style_image,
            .quotes = initial_font.quotes,
            .counters = groups.Counters.initial_values,
        };
        var stack: std.ArrayListUnmanaged(Frame) = .empty;
        var next: ?NodeId = root;
        while (true) {
            if (next) |n| {
                const parent = if (stack.items.len > 0) &stack.items[stack.items.len - 1] else &top;
                const descend: ?Frame = switch (env.getNodeProperty(.category, n)) {
                    .text => null,
                    .element => if (env.pseudoLink(n)) |link| (if (link.kind == .marker) null else try w.visit(n, parent, false)) else try w.visit(n, parent, stack.items.len == 0),
                };
                if (descend) |frame| {
                    try stack.append(w.arena, frame);
                    next = env.boxFirstChild(n);
                } else {
                    next = if (stack.items.len == 0) null else env.boxNextSibling(n);
                }
                continue;
            }
            const frame = stack.pop() orelse break;
            if (frame.quote_restore) |depth| w.quote_depth = depth;
            // What the element's children instantiated goes out of scope with it.
            w.active.shrinkRetainingCapacity(@min(frame.mark, w.active.items.len));
            next = if (stack.items.len == 0) null else env.boxNextSibling(frame.node);
        }
    }
};

/// The content language of `element` (HTML §3.2.6.2): the `lang` attribute of it or
/// its nearest ancestor that has one; empty when none or `lang=""`.
fn languageOf(env: *const Environment, arena: Allocator, element: NodeId) ![]const u8 {
    var e: ?NodeId = element;
    while (e) |node| : (e = node.parent(env)) {
        if (env.getNodeProperty(.category, node) != .element) break;
        const value = env.nodeAttributeValueByName(node, "lang") orelse continue;
        return try env.getAttributeValueString(arena, value, .sensitive);
    }
    return "";
}

fn entriesOf(value: types.Counters) ?[]const types.CounterEntry {
    return switch (value) {
        .none => null,
        .list => |l| l.entries,
    };
}

fn namedAfter(entries: []const types.CounterEntry, i: usize, name: types.CounterName) bool {
    for (entries[i + 1 ..]) |e| if (e.name == name) return true;
    return false;
}

fn firstIndex(entries: []const types.CounterEntry, name: types.CounterName) ?usize {
    for (entries, 0..) |e, i| if (e.name == name) return i;
    return null;
}

fn lastSet(sets: []const types.CounterEntry, name: types.CounterName) ?i64 {
    var result: ?i64 = null;
    for (sets) |e| if (e.name == name) {
        result = e.value orelse 0;
    };
    return result;
}

/// The specified value of one property from an element's cascaded values (the
/// rules of `StyleComputer.getSpecifiedValueForElement`, for one field).
pub fn field(comptime group: groups.Tag, comptime name: []const u8, storage: ?*const Storage, parent: anytype) @TypeOf(parent) {
    const initial = @field(group.initialValues(), name);
    const inherited = comptime group.inheritanceType() == .inherited;
    const s = storage orelse return if (inherited) parent else initial;
    const default_inherit = if (s.all) |all| switch (all) {
        .initial => false,
        .inherit => true,
        .unset => inherited,
    } else inherited;
    const cascaded = s.getPtr(group) orelse return if (default_inherit) parent else initial;
    return switch (@field(cascaded.*, name)) {
        .declared => |v| v,
        .inherit => parent,
        .initial => initial,
        .unset => if (inherited) parent else initial,
        .undeclared => if (default_inherit) parent else initial,
    };
}

/// Compute the counters and give every list item its ::marker node (creating,
/// updating or removing marker nodes). Appends to `changed` each list item whose
/// marker came, went or changed: a layout may not take its boxes over. Run after
/// the cascade, custom properties and `Environment.createPseudoNodes`; after a
/// restyle, `restyled` are the elements restyled (their ::marker values may have
/// changed: a marker keeps its node and takes them anew).
pub fn run(env: *Environment, allocator: Allocator, restyled: []const NodeId, changed: ?*std.ArrayListUnmanaged(NodeId)) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var initial: std.AutoHashMapUnmanaged(CalcKey, i64) = .empty;
    var calcs: std.ArrayListUnmanaged(Calc) = .empty;
    var wanted: std.ArrayListUnmanaged(Wanted) = .empty;
    var texts: std.ArrayListUnmanaged(TextWant) = .empty;
    var details_seen: std.AutoHashMapUnmanaged(usize, void) = .empty;
    var selects_seen: std.AutoHashMapUnmanaged(usize, void) = .empty;
    var table_seen: std.AutoHashMapUnmanaged(usize, void) = .empty;
    {
        var first: Walk = .{ .env = env, .arena = arena, .calcs = &calcs, .initial = &initial, .wanted = &wanted, .texts = &texts, .details = .{
            .names = try zss.details.Names.init(env),
            .seen = &details_seen,
            .select_names = try zss.select.Names.init(env),
            .selects_seen = &selects_seen,
            .table_seen = &table_seen,
            .allocator = allocator,
            .changed = changed,
        } };
        try first.run();
        try zss.details.prune(env, &details_seen, arena, allocator, changed);
        try zss.select.prune(env, &selects_seen, arena, allocator, changed);
        try zss.table_fixup.prune(env, &table_seen, arena);
        if (first.reversed_without_value) {
            for (calcs.items) |calc| try initial.put(arena, calc.key, calc.num +| calc.last_nonzero);
            wanted.clearRetainingCapacity();
            texts.clearRetainingCapacity();
            var second: Walk = .{ .env = env, .arena = arena, .calcs = null, .initial = &initial, .wanted = &wanted, .texts = &texts };
            try second.run();
        }
    }
    try reconcile(env, allocator, arena, wanted.items, restyled, changed);
    // The texts of ::before / ::after `content` lists: an element whose
    // pseudo-element's text changed is laid out again.
    for (texts.items) |want| {
        const old = env.getText(env.getNodeProperty(.text, want.text_node));
        if (std.mem.eql(u8, old, want.text)) continue;
        try env.setNodeProperty(.text, want.text_node, try env.addTextFromString(want.text));
        if (changed) |list| try list.append(allocator, want.element);
    }
}

fn reconcile(env: *Environment, allocator: Allocator, arena: Allocator, wanted: []const Wanted, restyled: []const NodeId, changed: ?*std.ArrayListUnmanaged(NodeId)) !void {
    var restyled_set: std.AutoHashMapUnmanaged(usize, void) = .empty;
    for (restyled) |node| try restyled_set.put(arena, node.value, {});
    var seen: std.AutoHashMapUnmanaged(usize, void) = .empty;
    for (wanted) |want| {
        try seen.put(arena, want.element.value, {});
        const new_marker: Environment.Marker = .{ .shape = want.shape, .ua = @intFromEnum(want.ua) };
        const runs: []const []const u8 = want.runs orelse &.{want.text};
        if (env.pseudo_nodes.get(.{ .node = want.element, .pseudo = .marker })) |node| {
            const old = env.markers.get(node.value) orelse new_marker;
            const known = env.markers.contains(node.value);
            // A restyled element's ::marker values are taken anew; a change in them
            // is reported with the element's own (`cascade.restyle`).
            if (restyled_set.contains(want.element.value) or old.ua != new_marker.ua or !known) try buildStorage(env, want.element, node, want.ua);
            const text_changed = try env.setPseudoTextRuns(node, runs);
            if (!text_changed and std.meta.eql(old, new_marker) and known) continue;
            try env.markers.put(env.allocator, node.value, new_marker);
        } else {
            const node = try env.createMarkerNode(want.element, .empty_string);
            _ = try env.setPseudoTextRuns(node, runs);
            try buildStorage(env, want.element, node, want.ua);
            try env.markers.put(env.allocator, node.value, new_marker);
        }
        if (changed) |list| try list.append(allocator, want.element);
    }
    // Markers of elements that are no list items (or have no marker) any more.
    var gone: std.ArrayListUnmanaged(NodeId) = .empty;
    var it = env.pseudo_nodes.iterator();
    while (it.next()) |entry| {
        if (entry.key_ptr.pseudo != .marker) continue;
        if (!seen.contains(entry.key_ptr.node.value)) try gone.append(arena, entry.key_ptr.node);
    }
    for (gone.items) |element| {
        env.discardMarkerNode(element);
        if (changed) |list| try list.append(allocator, element);
    }
}

/// The marker node's cascaded values: the element's `::marker` values that apply
/// to a marker, then the UA rules under them.
fn buildStorage(env: *Environment, element: NodeId, node: NodeId, ua: MarkerUa) !void {
    const db = &env.cascade_db;
    const slot = &db.node_storage[@intCast(node.value)];
    slot.custom_properties.deinit(env.allocator);
    try Storage.releaseGroups(slot, db, env.allocator);
    slot.* = .{};
    if (db.getPseudoStorage(element, .marker)) |src| {
        _ = try slot.copyGroup(db, env.allocator, src, .color);
        _ = try slot.copyGroup(db, env.allocator, src, .generated_content);
        if (try slot.copyGroup(db, env.allocator, src, .font)) |font| {
            // CSS Pseudo 4 §3.4 (and Chromium): of the font group only these apply.
            inline for (std.meta.fields(@TypeOf(font.*))) |f| {
                const keep = comptime for ([_][]const u8{
                    "font",         "font_family",    "font_family_list", "font_chain", "font_size", "font_size_info",
                    "generic_monospace", "font_weight", "font_style",  "line_height", "letter_spacing", "word_spacing",
                    "text_transform", "white_space_collapse", "text_wrap_mode", "text_wrap_style", "cursor",
                }) |allowed| {
                    if (std.mem.eql(u8, f.name, allowed)) break true;
                } else false;
                if (!keep) @field(font, f.name) = .undeclared;
            }
        }
    }
    const blocks = try uaBlocks(env);
    try slot.applyDeclBlock(db, env.allocator, &env.decls, blocks[@intFromEnum(ua)], .normal);
}

fn uaBlocks(env: *Environment) ![4]zss.Declarations.Block {
    if (env.marker_ua_blocks) |b| return b;
    var blocks: [4]zss.Declarations.Block = undefined;
    inline for (MarkerUa.css, 0..) |css, i| blocks[i] = try parseBlock(env, css);
    env.marker_ua_blocks = blocks;
    return blocks;
}

pub fn parseBlock(env: *Environment, comptime declarations: []const u8) !zss.Declarations.Block {
    const allocator = env.allocator;
    const text = "m {" ++ declarations ++ "}";
    const source_code = try zss.syntax.SourceCode.init(text);
    var parser = zss.syntax.Parser.init(source_code, allocator);
    defer parser.deinit();
    var ast, const rule_list = try parser.parseCssStylesheet(allocator);
    defer ast.deinit(allocator);
    var rules = rule_list.children(ast);
    const rule = rules.nextSkipSpaces(ast).?;
    const prelude = ast.qualifiedRulePrelude(rule);
    const last_declaration = prelude.end.extra(ast).index;
    var buffer: [zss.property.recommended_buffer_size]u8 = undefined;
    var urls = zss.values.parse.Urls.init(env);
    defer urls.deinit(allocator);
    const block = try zss.property.parseDeclarationsFromAst(env, ast, source_code, &buffer, last_declaration, urls.toManaged(allocator, env));
    urls.commit(env);
    return block;
}
