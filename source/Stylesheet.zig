/// The set of namespace prefixes and their corresponding namespace ids.
namespaces: Namespaces,
/// URLs found while parsing declaration blocks.
decl_urls: Urls,
cascade_source: cascade.Source,
/// The custom properties its `@property` rules register (CSS Properties and Values
/// API 1 §3), by name without the `--`: of several valid rules for one name the
/// one last in cascade order wins (Chromium, measured: layer order first, then
/// order of appearance). Its strings are in `property_arena`.
registrations: std.StringArrayHashMapUnmanaged(zss.registered_properties.Registration) = .empty,
property_arena: std.heap.ArenaAllocator.State = .{},
/// The `@font-feature-values` rules (CSS Fonts 4 §6.9), in document order.
font_feature_values: zss.font_feature_values.Table = .{},
/// The valid `@property` rules while the sheets are processed, in order.
property_rules: std.ArrayListUnmanaged(PropertyRule) = .empty,
/// The cascade layers of this source (CSS Cascade 5 §6.4): kept, a sheet
/// appended later is ranked against them (`appendSheets`).
layers: Layers = .{},
/// Per appended sheet, the lengths it started at (a `Mark`): `removeTailSheet`
/// truncates to one.
marks: std.ArrayListUnmanaged(Mark) = .empty,

const PropertyRule = struct {
    name: []const u8,
    registration: zss.registered_properties.Registration,
    layer: Layers.Id,
};

pub const Namespaces = struct {
    indexer: zss.Utf8StringInterner = .init(.{ .max_size = NamespaceId.max_unique_values, .case = .sensitive }),
    /// Maps namespace prefixes to namespace ids.
    ids: std.ArrayListUnmanaged(NamespaceId) = .empty,
    /// The default namespace, or `null` if there is no default namespace.
    default: ?NamespaceId = null,

    pub fn deinit(namespaces: *Namespaces, allocator: Allocator) void {
        namespaces.indexer.deinit(allocator);
        namespaces.ids.deinit(allocator);
    }
};

const Stylesheet = @This();

const zss = @import("zss.zig");
const cascade = zss.cascade;
const Ast = zss.syntax.Ast;
const AtRule = zss.syntax.Token.AtRule;
const Declarations = zss.Declarations;
const Environment = zss.Environment;
const Importance = Declarations.Importance;
const NamespaceId = Environment.Namespaces.Id;
const SourceCode = zss.syntax.SourceCode;
const Urls = zss.values.parse.Urls;

const selectors = zss.selectors;
const Specificity = selectors.Specificity;

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

/// Releases all resources associated with the stylesheet.
pub fn deinit(stylesheet: *Stylesheet, allocator: Allocator) void {
    stylesheet.namespaces.deinit(allocator);
    stylesheet.decl_urls.deinit(allocator);
    stylesheet.cascade_source.deinit(allocator);
    stylesheet.registrations.deinit(allocator);
    stylesheet.property_rules.deinit(allocator);
    stylesheet.property_arena.promote(allocator).deinit();
    stylesheet.font_feature_values.deinit(allocator);
    stylesheet.layers.deinit(allocator);
    stylesheet.marks.deinit(allocator);
}

/// `registrations` from the `@property` rules collected (`property_rules`).
fn settleRegistrations(stylesheet: *Stylesheet, allocator: Allocator, layer_order: []const u32) !void {
    const Winner = struct { rank: u32, index: usize };
    var winners: std.StringArrayHashMapUnmanaged(Winner) = .empty;
    defer winners.deinit(allocator);
    for (stylesheet.property_rules.items, 0..) |rule, i| {
        const rank = if (rule.layer < layer_order.len) layer_order[rule.layer] else 0;
        const gop = try winners.getOrPut(allocator, rule.name);
        if (!gop.found_existing or rank >= gop.value_ptr.rank) gop.value_ptr.* = .{ .rank = rank, .index = i };
    }
    for (winners.keys(), winners.values()) |name, w| {
        try stylesheet.registrations.put(allocator, name, stylesheet.property_rules.items[w.index].registration);
    }
    stylesheet.property_rules.clearAndFree(allocator);
}

/// One `@font-face` rule (CSS Fonts 4 §4): its descriptors as written.
pub const FontFaceRule = struct {
    descriptors: []const Descriptor,

    pub const Descriptor = struct {
        /// ASCII-lowercased.
        name: []const u8,
        /// The value's source text, without surrounding whitespace.
        value: []const u8,
    };

    /// The value of the descriptor `name`; a repeated descriptor's last
    /// declaration wins, as in any declaration block.
    pub fn get(rule: FontFaceRule, name: []const u8) ?[]const u8 {
        var i = rule.descriptors.len;
        while (i > 0) {
            i -= 1;
            if (std.mem.eql(u8, rule.descriptors[i].name, name)) return rule.descriptors[i].value;
        }
        return null;
    }
};

/// The `@font-face` rules of the style sheet in `ast` that apply — those at
/// the top level and those inside `@media` / `@supports` rules whose
/// condition holds for `env` — in order. Everything returned is allocated
/// with `arena`. A host runs this before `create`, because the names of the
/// families the rules define decide how `font-family` values are parsed
/// (`Environment.custom_font_names`).
pub fn collectFontFaceRules(
    allocator: Allocator,
    arena: Allocator,
    ast: Ast,
    rule_list_index: Ast.Index,
    source_code: SourceCode,
    env: *Environment,
) ![]const FontFaceRule {
    var stylesheet = Stylesheet{ .namespaces = .{}, .decl_urls = .init(env), .cascade_source = .{} };
    defer stylesheet.deinit(allocator);
    var collector: FontFaceCollector = .{ .arena = arena };
    var ctx = RuleProcessor{
        .allocator = allocator,
        .ast = ast,
        .source_code = source_code,
        .env = env,
        .stylesheet = &stylesheet,
        .selector_parser = selectors.Parser.init(env, allocator, source_code, ast, &stylesheet.namespaces),
        .font_faces = &collector,
    };
    defer ctx.selector_parser.deinit();
    try ctx.processRuleList(rule_list_index);
    return collector.rules.items;
}

/// One `@keyframes` rule (CSS Animations 1 §3): its name and keyframes as written.
pub const KeyframesRule = struct {
    name: []const u8,
    keyframes: []const Keyframe,

    pub const Keyframe = struct {
        /// The keyframe selector's offsets, 0 (`from`) to 1 (`to`).
        offsets: []const f32,
        declarations: []const Declaration,
    };

    pub const Declaration = struct {
        /// ASCII-lowercased, except a custom property's.
        name: []const u8,
        /// The value's source text, without surrounding whitespace.
        value: []const u8,
    };
};

/// The `@keyframes` rules of the style sheet in `ast` that apply — at the top
/// level and inside `@media` / `@supports` rules whose condition holds for
/// `env` — in order (of two rules with one name the later one is used, §3).
/// Everything returned is allocated with `arena`. Declarations are not
/// validated here: whoever applies a keyframe's values parses them as
/// declarations for the animated element. A keyframe with an invalid selector
/// is left out, as is a declaration with `!important` (§3.1).
pub fn collectKeyframesRules(
    allocator: Allocator,
    arena: Allocator,
    ast: Ast,
    rule_list_index: Ast.Index,
    source_code: SourceCode,
    env: *Environment,
) ![]const KeyframesRule {
    var stylesheet = Stylesheet{ .namespaces = .{}, .decl_urls = .init(env), .cascade_source = .{} };
    defer stylesheet.deinit(allocator);
    var font_faces: FontFaceCollector = .{ .arena = arena };
    var collector: KeyframesCollector = .{ .arena = arena };
    var ctx = RuleProcessor{
        .allocator = allocator,
        .ast = ast,
        .source_code = source_code,
        .env = env,
        .stylesheet = &stylesheet,
        .selector_parser = selectors.Parser.init(env, allocator, source_code, ast, &stylesheet.namespaces),
        // Collecting: qualified rules and @namespace are skipped.
        .font_faces = &font_faces,
        .keyframes = &collector,
    };
    defer ctx.selector_parser.deinit();
    try ctx.processRuleList(rule_list_index);
    return collector.rules.items;
}

const KeyframesCollector = struct {
    arena: Allocator,
    rules: std.ArrayListUnmanaged(KeyframesRule) = .empty,
};

const FontFaceCollector = struct {
    arena: Allocator,
    rules: std.ArrayListUnmanaged(FontFaceRule) = .empty,
};

pub fn parseAndCreate(allocator: Allocator, source_code: SourceCode, env: *Environment) !Stylesheet {
    var parser = zss.syntax.Parser.init(source_code, allocator);
    defer parser.deinit();
    var ast, const rule_list_index = try parser.parseCssStylesheet(allocator);
    defer ast.deinit(allocator);
    return create(allocator, ast, rule_list_index, source_code, env);
}

/// One style sheet of a document's author origin: its parsed text (`ast`, whose locations
/// are byte offsets into `source_code`) and the index of its `rule_list` node. The Ast does
/// not refer to the text: a host may keep one parsed sheet and use it with any copy of the
/// same text.
/// The cascade layers of a cascade source (CSS Cascade 5 §6.4): a tree of
/// names, each layer made where it is first named. Layer 0 is the implicit
/// outer layer: the rules in no layer.
pub const Layers = struct {
    nodes: std.ArrayListUnmanaged(Node) = .empty,

    pub const Id = u32;
    const Node = struct {
        parent: Id,
        /// Owned; empty for an anonymous layer.
        name: []const u8,
    };

    pub fn deinit(layers: *Layers, allocator: Allocator) void {
        for (layers.nodes.items) |node| allocator.free(node.name);
        layers.nodes.deinit(allocator);
    }

    fn add(layers: *Layers, allocator: Allocator, parent: Id, name: []const u8) !Id {
        if (layers.nodes.items.len == 0) try layers.nodes.append(allocator, .{ .parent = 0, .name = &.{} });
        const owned = try allocator.dupe(u8, name);
        errdefer allocator.free(owned);
        try layers.nodes.append(allocator, .{ .parent = parent, .name = owned });
        return @intCast(layers.nodes.items.len - 1);
    }

    /// The layer `name` of `parent`, made last among its siblings when new.
    fn named(layers: *Layers, allocator: Allocator, parent: Id, name: []const u8) !Id {
        for (layers.nodes.items, 0..) |node, i| {
            if (i != 0 and node.parent == parent and std.mem.eql(u8, node.name, name)) return @intCast(i);
        }
        return layers.add(allocator, parent, name);
    }

    /// A new anonymous layer of `parent`.
    fn anonymous(layers: *Layers, allocator: Allocator, parent: Id) !Id {
        return layers.add(allocator, parent, &.{});
    }

    /// The place of each layer in the layer order (§6.4.3): higher wins for
    /// normal declarations, lower for important ones. Sibling layers are
    /// ordered as first named, a layer's own rules come after its sublayers',
    /// the rules in no layer last. Free with `allocator`.
    fn order(layers: *const Layers, allocator: Allocator) ![]u32 {
        const ranks = try allocator.alloc(u32, @max(layers.nodes.items.len, 1));
        var next: u32 = 0;
        layers.rank(0, ranks, &next);
        return ranks;
    }

    fn rank(layers: *const Layers, id: Id, ranks: []u32, next: *u32) void {
        for (layers.nodes.items, 0..) |node, i| {
            if (i != 0 and node.parent == id) layers.rank(@intCast(i), ranks, next);
        }
        ranks[id] = next.*;
        next.* += 1;
    }
};

pub const Sheet = struct {
    ast: Ast,
    rule_list_index: Ast.Index,
    source_code: SourceCode,
};

/// Create one `Stylesheet` (one cascade source) from a document's style sheets, in order:
/// their rules keep their order across sheets (CSS Cascade 4 §6.4.4: order of appearance),
/// and specificity decides across sheets as within one. Each sheet is parsed on its own,
/// as the CSS Syntax spec parses a style sheet: its `@namespace` rules are its own, and an
/// unclosed block ends with it. The text of each URL is kept in the environment
/// (`Urls.recordTexts`) per sheet. Free using `deinit`.
pub fn createFromSheets(allocator: Allocator, sheets: []const Sheet, env: *Environment) !Stylesheet {
    var stylesheet = Stylesheet{
        .namespaces = .{},
        .decl_urls = .init(env),
        .cascade_source = .{},
    };
    errdefer stylesheet.deinit(allocator);
    _ = try appendSheets(allocator, &stylesheet, sheets, env);
    return stylesheet;
}

/// What appended sheets held that the incremental path cannot update in place.
pub const AppendResult = struct {
    /// At-rules whose effects the environment is set up with once: web fonts,
    /// CSS animations, registered properties, font feature values, imports.
    font_face: bool = false,
    keyframes: bool = false,
    property: bool = false,
    font_feature_values: bool = false,
    import_rules: bool = false,

    pub fn blocked(result: AppendResult) bool {
        return result.font_face or result.keyframes or result.property or result.font_feature_values or result.import_rules;
    }
};

/// A `Stylesheet`'s state before a sheet was appended, for `removeTailSheet`.
pub const Mark = struct {
    first_block: Declarations.Block,
    selector_data: usize,
    container_conditions: usize,
    layers: usize,
};

/// The at-rules of `sheet` that `appendSheets` cannot update in place (fonts,
/// animations, registrations, font features, imports), found before appending
/// anything: every rule list, nested ones included.
pub fn scanAppend(ast: Ast, rule_list_index: Ast.Index, result: *AppendResult) Allocator.Error!void {
    var rules = rule_list_index.children(ast);
    while (rules.nextSkipSpaces(ast)) |index| switch (index.tag(ast)) {
        .at_rule => {
            if (index.extra(ast).at_rule) |at_rule| switch (at_rule) {
                .import => result.import_rules = true,
                .@"font-face" => result.font_face = true,
                .keyframes, .@"-webkit-keyframes" => result.keyframes = true,
                .property => result.property = true,
                .@"font-feature-values" => result.font_feature_values = true,
                else => {},
            };
            var children = index.children(ast);
            while (children.nextKeepSpaces(ast)) |child| switch (child.tag(ast)) {
                .rule_list => try scanAppend(ast, child, result),
                .style_block => try scanAppendBlock(ast, child, result),
                else => {},
            };
        },
        .qualified_rule => {
            const prelude = ast.qualifiedRulePrelude(index);
            if (prelude.end.tag(ast) == .style_block) try scanAppendBlock(ast, prelude.end, result);
        },
        else => {},
    };
}

fn scanAppendBlock(ast: Ast, block: Ast.Index, result: *AppendResult) Allocator.Error!void {
    var children = block.children(ast);
    while (children.nextSkipSpaces(ast)) |index| switch (index.tag(ast)) {
        .at_rule => {
            if (index.extra(ast).at_rule) |at_rule| switch (at_rule) {
                .import => result.import_rules = true,
                .@"font-face" => result.font_face = true,
                .keyframes, .@"-webkit-keyframes" => result.keyframes = true,
                .property => result.property = true,
                .@"font-feature-values" => result.font_feature_values = true,
                else => {},
            };
            var nested = index.children(ast);
            while (nested.nextKeepSpaces(ast)) |child| switch (child.tag(ast)) {
                .rule_list => try scanAppend(ast, child, result),
                .style_block => try scanAppendBlock(ast, child, result),
                else => {},
            };
        },
        .qualified_rule => {
            const prelude = ast.qualifiedRulePrelude(index);
            if (prelude.end.tag(ast) == .style_block) try scanAppendBlock(ast, prelude.end, result);
        },
        else => {},
    };
}

/// The mark of the next sheet to append (its blocks and selectors will be newer
/// than everything in the stylesheet now).
pub fn mark(stylesheet: *const Stylesheet, env: *const Environment) Mark {
    return .{
        .first_block = env.decls.nextBlock(),
        .selector_data = stylesheet.cascade_source.selector_data.items.len,
        .container_conditions = stylesheet.cascade_source.container_conditions.items.len,
        .layers = stylesheet.layers.nodes.items.len,
    };
}

/// Append `sheets` to `stylesheet`'s cascade source (CSSOM "add a CSS style
/// sheet"): their rules come after the ones already there, and both selector
/// lists are sorted again by layer, specificity and order of appearance. The
/// layers are the stylesheet's, kept across calls. Only a sheet appended at the
/// end can be appended (and only it removed, `removeTailSheet`). Free nothing:
/// the stylesheet keeps the strings.
pub fn appendSheets(allocator: Allocator, stylesheet: *Stylesheet, sheets: []const Sheet, env: *Environment) !AppendResult {
    var result: AppendResult = .{};
    for (sheets) |sheet| {
        try stylesheet.marks.append(allocator, mark(stylesheet, env));
        // The URLs parsed here are numbered after every URL the environment has
        // (others were parsed since the last sheet): `commit` starts from now.
        stylesheet.decl_urls.clear(env);
        stylesheet.namespaces.deinit(allocator);
        stylesheet.namespaces = .{};
        var ctx = RuleProcessor{
            .allocator = allocator,
            .ast = sheet.ast,
            .source_code = sheet.source_code,
            .env = env,
            .stylesheet = stylesheet,
            .selector_parser = selectors.Parser.init(env, allocator, sheet.source_code, sheet.ast, &stylesheet.namespaces),
            .layers = &stylesheet.layers,
            .appended = &result,
        };
        defer ctx.selector_parser.deinit();
        defer ctx.parents.deinit(allocator);
        try ctx.processRuleList(sheet.rule_list_index);
        stylesheet.decl_urls.recordTexts(env, sheet.source_code);
        stylesheet.decl_urls.commit(env);
        stylesheet.decl_urls.clear(env);
    }
    try sortSelectors(allocator, stylesheet);
    return result;
}

/// Drop what the sheet appended at `mark` added (the tail sheet): its selector
/// entries (their blocks are at or after the mark's), its selector data, its
/// container conditions and the layers it first named. Then sorts again.
pub fn removeTailSheet(stylesheet: *Stylesheet, allocator: Allocator, k: usize) !void {
    const marked = stylesheet.marks.items[k];
    stylesheet.marks.shrinkRetainingCapacity(k);
    for ([_]*std.MultiArrayList(cascade.Source.SelectorBlock){ &stylesheet.cascade_source.selectors_important, &stylesheet.cascade_source.selectors_normal }) |list| {
        var i: usize = 0;
        while (i < list.len) {
            if (@intFromEnum(list.items(.block)[i]) >= @intFromEnum(marked.first_block)) {
                _ = list.swapRemove(i); // order does not matter, it is sorted again
            } else i += 1;
        }
    }
    stylesheet.cascade_source.selector_data.shrinkRetainingCapacity(marked.selector_data);
    stylesheet.cascade_source.container_conditions.shrinkRetainingCapacity(marked.container_conditions);
    for (stylesheet.layers.nodes.items[marked.layers..]) |node| allocator.free(node.name);
    stylesheet.layers.nodes.shrinkRetainingCapacity(marked.layers);
    try sortSelectors(allocator, stylesheet);
}

/// Create a `Stylesheet` from an Ast `rule_list` node.
/// Free using `deinit`.
pub fn create(
    allocator: Allocator,
    ast: Ast,
    rule_list_index: Ast.Index,
    source_code: SourceCode,
    env: *Environment,
) !Stylesheet {
    return createWith(allocator, ast, rule_list_index, source_code, env, false);
}

/// `create` for the UA sheet: Blink's internal pseudo-classes are parsed
/// (`selectors.Parser.user_agent`).
pub fn createUserAgent(
    allocator: Allocator,
    ast: Ast,
    rule_list_index: Ast.Index,
    source_code: SourceCode,
    env: *Environment,
) !Stylesheet {
    return createWith(allocator, ast, rule_list_index, source_code, env, true);
}

fn createWith(
    allocator: Allocator,
    ast: Ast,
    rule_list_index: Ast.Index,
    source_code: SourceCode,
    env: *Environment,
    user_agent: bool,
) !Stylesheet {
    var stylesheet = Stylesheet{
        .namespaces = .{},
        .decl_urls = .init(env),
        .cascade_source = .{},
    };
    errdefer stylesheet.deinit(allocator);

    var ctx = RuleProcessor{
        .allocator = allocator,
        .ast = ast,
        .source_code = source_code,
        .env = env,
        .stylesheet = &stylesheet,
        .selector_parser = selectors.Parser.init(env, allocator, source_code, ast, &stylesheet.namespaces),
        .layers = &stylesheet.layers,
    };
    ctx.selector_parser.user_agent = user_agent;
    defer ctx.selector_parser.deinit();
    defer ctx.parents.deinit(allocator);

    try ctx.processRuleList(rule_list_index);

    stylesheet.decl_urls.commit(env);

    try sortSelectors(allocator, &stylesheet);
    return stylesheet;
}

fn sortSelectors(allocator: Allocator, stylesheet: *Stylesheet) !void {
    const layer_order = try stylesheet.layers.order(allocator);
    defer allocator.free(layer_order);
    try stylesheet.settleRegistrations(allocator, layer_order);
    // Sort the selectors such that items with a higher cascade order appear earlier in each list:
    // by layer (CSS Cascade 5 §6.4.3: for normal declarations the layer declared last wins and
    // the rules in no layer win over all; for important ones the order is reversed), then
    // specificity, then order of appearance.
    for ([_]Importance{ .important, .normal }) |importance| {
        const list = switch (importance) {
            .important => &stylesheet.cascade_source.selectors_important,
            .normal => &stylesheet.cascade_source.selectors_normal,
        };
        const SortContext = struct {
            blocks: []const Declarations.Block,
            specificities: []const Specificity,
            layers: []const Layers.Id,
            layer_order: []const u32,
            important: bool,

            pub fn lessThan(sort_ctx: @This(), a_index: usize, b_index: usize) bool {
                const a_layer = sort_ctx.layer_order[sort_ctx.layers[a_index]];
                const b_layer = sort_ctx.layer_order[sort_ctx.layers[b_index]];
                if (a_layer != b_layer) return (a_layer > b_layer) != sort_ctx.important;
                switch (sort_ctx.specificities[a_index].order(sort_ctx.specificities[b_index])) {
                    .lt => return false,
                    .gt => return true,
                    .eq => {},
                }

                const a_block = sort_ctx.blocks[a_index];
                const b_block = sort_ctx.blocks[b_index];
                return b_block.earlierThan(a_block);
            }
        };
        list.sortUnstable(SortContext{
            .blocks = list.items(.block),
            .specificities = list.items(.specificity),
            .layers = list.items(.layer),
            .layer_order = layer_order,
            .important = importance == .important,
        });
    }
}

/// Mutable context for processing CSS rules during stylesheet creation.
/// Extracted so @media can recursively process nested rule lists.
const RuleProcessor = struct {
    allocator: Allocator,
    ast: Ast,
    source_code: SourceCode,
    env: *Environment,
    stylesheet: *Stylesheet,
    selector_parser: selectors.Parser,
    /// Set while appending sheets: what the new text holds that cannot be
    /// updated in place (`AppendResult`).
    appended: ?*AppendResult = null,
    /// The layers of the cascade source being built; null in the passes that
    /// collect `@font-face` / `@keyframes` rules or evaluate a condition.
    layers: ?*Layers = null,
    /// The layer of the rules being processed (0: none).
    layer: Layers.Id = 0,
    /// The `@container` condition the rules being processed stand under (0: none),
    /// an id of `cascade_source.container_conditions`.
    container: zss.containers.Condition.Id = 0,
    /// The style rules the rules being processed are nested in (CSS Nesting 1),
    /// outermost first.
    parents: std.ArrayListUnmanaged(ParentRule) = .empty,
    /// Their preludes, for the selector parser (`parents` in step).
    parent_preludes: [max_nesting]Ast.Sequence = undefined,

    /// Set by `collectFontFaceRules`: the pass only gathers `@font-face`
    /// rules; style rules and `@namespace` are left to `create`.
    font_faces: ?*FontFaceCollector = null,
    /// Set (with `font_faces`, which makes the pass skip style rules) to collect `@keyframes` rules.
    keyframes: ?*KeyframesCollector = null,

    /// A style rule deeper than this is dropped with its contents.
    const max_nesting = 16;

    const ParentRule = struct {
        /// The rule's first complex selector, and how many it has.
        first_selector: selectors.Data.ListIndex,
        /// Their specificities; in `RuleProcessor.allocator`.
        specificities: []const Specificity,
    };

    /// Process all rules in a rule_list AST node.
    fn processRuleList(ctx: *RuleProcessor, rule_list_index: Ast.Index) anyerror!void {
        assert(rule_list_index.tag(ctx.ast) == .rule_list);
        var rule_sequence = rule_list_index.children(ctx.ast);
        while (rule_sequence.nextSkipSpaces(ctx.ast)) |index| {
            switch (index.tag(ctx.ast)) {
                .at_rule => try ctx.processAtRule(index),
                .qualified_rule => {
                    if (ctx.font_faces == null) try ctx.processQualifiedRule(index);
                },
                else => unreachable,
            }
        }
    }

    /// Process a single qualified rule (selector + declarations).
    /// A style rule: its selector list — in a nested rule relative to the
    /// parent rule's (CSS Nesting 1 §2.1) — and the contents of its block.
    fn processQualifiedRule(ctx: *RuleProcessor, index: Ast.Index) anyerror!void {
        const selector_sequence = ctx.ast.qualifiedRulePrelude(index);
        const depth = ctx.parents.items.len;
        if (depth == max_nesting) return;
        const first_complex_selector: selectors.Data.ListIndex = @intCast(ctx.stylesheet.cascade_source.selector_data.items.len);
        ctx.selector_parser.nesting = ctx.parent_preludes[0..depth];
        ctx.selector_parser.parseComplexSelectorList(&ctx.stylesheet.cascade_source.selector_data, ctx.allocator, selector_sequence) catch |err| switch (err) {
            error.ParseError => return,
            else => |e| return e,
        };
        const block = selector_sequence.end;
        if (block.tag(ctx.ast) != .style_block) return;

        // The nested rules' selectors are parsed with the same parser.
        const specificities = try ctx.allocator.dupe(Specificity, ctx.selector_parser.specificities.items);
        defer ctx.allocator.free(specificities);
        try ctx.parents.append(ctx.allocator, .{ .first_selector = first_complex_selector, .specificities = specificities });
        defer _ = ctx.parents.pop();
        ctx.parent_preludes[depth] = selector_sequence;
        try ctx.processStyleBlock(block);
    }

    /// The contents of a style rule's block, or of a conditional group rule's or
    /// `@layer`'s block inside one: each run of declarations between rules applies
    /// to the elements the innermost style rule matches, with its selectors'
    /// specificities, at its place in the order of appearance (CSS Nesting 1 §2.3
    /// "nested declarations rule"); nested rules and at-rules are processed in turn.
    fn processStyleBlock(ctx: *RuleProcessor, block: Ast.Index) anyerror!void {
        assert(block.tag(ctx.ast) == .style_block);
        var children = block.children(ctx.ast);
        var last_declaration: Ast.Size = 0;
        while (children.nextSkipSpaces(ctx.ast)) |child| {
            switch (child.tag(ctx.ast)) {
                .declaration_normal, .declaration_important => {
                    // A declaration with no previous one starts a run (the parser
                    // also starts one after a nested rule it then discarded).
                    if (last_declaration != 0 and @intFromEnum(child.extra(ctx.ast).index) == 0) try ctx.addDeclarations(@enumFromInt(last_declaration));
                    last_declaration = @intFromEnum(child);
                },
                .at_rule, .qualified_rule => {
                    if (last_declaration != 0) try ctx.addDeclarations(@enumFromInt(last_declaration));
                    last_declaration = 0;
                    if (child.tag(ctx.ast) == .qualified_rule) {
                        if (ctx.font_faces == null) try ctx.processQualifiedRule(child);
                    } else {
                        try ctx.processAtRule(child);
                    }
                },
                else => {},
            }
        }
        if (last_declaration != 0) try ctx.addDeclarations(@enumFromInt(last_declaration));
    }

    /// Add the run of declarations ending at `last_declaration` for the
    /// selectors of the innermost style rule.
    fn addDeclarations(ctx: *RuleProcessor, last_declaration: Ast.Index) !void {
        if (ctx.font_faces != null) return;
        const parent = ctx.parents.items[ctx.parents.items.len - 1];
        var buffer: [zss.property.recommended_buffer_size]u8 = undefined;
        const decl_block = try zss.property.parseDeclarationsFromAst(ctx.env, ctx.ast, ctx.source_code, &buffer, last_declaration, ctx.stylesheet.decl_urls.toManaged(ctx.allocator, ctx.env));

        var index_of_complex_selector = parent.first_selector;
        const data = ctx.stylesheet.cascade_source.selector_data.items;
        for (parent.specificities) |specificity| {
            // Defensive bounds check: in some cases the specificities
            // can exceed the length of the `next_complex_selector` chain
            // appended to `selector_data` for this rule (observed on
            // lobste.rs). Break cleanly rather than reading past the end.
            if (index_of_complex_selector >= data.len) {
                zss.log.warn("Selector specificity/data mismatch — skipping remaining selectors in rule", .{});
                break;
            }
            for ([_]Importance{ .important, .normal }) |importance| {
                const destination_list = switch (importance) {
                    .important => &ctx.stylesheet.cascade_source.selectors_important,
                    .normal => &ctx.stylesheet.cascade_source.selectors_normal,
                };
                if (!ctx.env.decls.hasValues(decl_block, importance)) continue;

                try destination_list.append(ctx.allocator, .{
                    .selector = index_of_complex_selector,
                    .block = decl_block,
                    .condition = ctx.container,
                    .specificity = specificity,
                    .layer = ctx.layer,
                });
            }

            index_of_complex_selector = data[index_of_complex_selector].next_complex_selector;
        }
    }

    /// An at-rule of a rule list or of a style rule's block.
    fn processAtRule(ctx: *RuleProcessor, index: Ast.Index) anyerror!void {
        const at_rule = index.extra(ctx.ast).at_rule orelse {
            zss.log.warn("Ignoring unknown at-rule: @{f}", .{ctx.source_code.formatAtKeywordToken(index.location(ctx.ast))});
            return;
        };
        ctx.handleAtRule(at_rule, index) catch |err| switch (err) {
            error.InvalidAtRule => zss.log.warn("Ignoring invalid @{s} at-rule", .{@tagName(at_rule)}),
            error.UnrecognizedAtRule => zss.log.warn("Ignoring unknown at-rule: @{s}", .{@tagName(at_rule)}),
            else => |e| return e,
        };
    }

    /// The block of a conditional group rule or `@layer`: a rule list, or
    /// inside a style rule a style block.
    fn processBlock(ctx: *RuleProcessor, block: Ast.Index) anyerror!void {
        switch (block.tag(ctx.ast)) {
            .rule_list => try ctx.processRuleList(block),
            .style_block => if (ctx.parents.items.len != 0) try ctx.processStyleBlock(block),
            else => unreachable,
        }
    }

    /// The prelude of an at-rule and its block, if it has one.
    fn atRuleParts(ctx: *RuleProcessor, at_rule_index: Ast.Index) struct { Ast.Sequence, ?Ast.Index } {
        var prelude = at_rule_index.children(ctx.ast);
        var probe = prelude;
        while (probe.nextKeepSpaces(ctx.ast)) |child| {
            switch (child.tag(ctx.ast)) {
                .rule_list, .style_block => {
                    prelude.end = child;
                    return .{ prelude, child };
                },
                else => {},
            }
        }
        return .{ prelude, null };
    }

    /// `@layer` (CSS Cascade 5 §6.4.3): the statement `@layer <layer-name>#;`
    /// names layers in order; the block `@layer <layer-name>? { <rule-list> }`
    /// puts its rules in the named layer, or in a new anonymous one. A name
    /// is relative to the layer the rule stands in.
    fn handleLayerRule(ctx: *RuleProcessor, at_rule_index: Ast.Index) !void {
        var prelude, const block = ctx.atRuleParts(at_rule_index);
        const layers = ctx.layers orelse {
            if (block) |b| try ctx.processBlock(b);
            return;
        };
        // Check the whole prelude before naming any layer.
        var check = prelude;
        var names: usize = 0;
        while (true) {
            if (check.emptySkipSpaces(ctx.ast)) break;
            if (names != 0) {
                const comma = check.nextKeepSpaces(ctx.ast).?;
                if (comma.tag(ctx.ast) != .token_comma) return error.InvalidAtRule;
            }
            if (!try ctx.layerName(&check, null)) return error.InvalidAtRule;
            names += 1;
        }
        if (block) |b| {
            if (names > 1) return error.InvalidAtRule;
            const saved = ctx.layer;
            defer ctx.layer = saved;
            if (names == 0) {
                ctx.layer = try layers.anonymous(ctx.allocator, saved);
            } else {
                _ = try ctx.layerName(&prelude, &ctx.layer);
            }
            try ctx.processBlock(b);
        } else {
            if (names == 0) return error.InvalidAtRule;
            for (0..names) |i| {
                if (i != 0) _ = prelude.nextSkipSpaces(ctx.ast);
                var layer = ctx.layer;
                _ = try ctx.layerName(&prelude, &layer);
            }
        }
    }

    /// <layer-name> = <ident> [ '.' <ident> ]* (no white space; no CSS-wide
    /// keyword). Consumes it from `sequence`; false if there is none. With
    /// `layer`, the layer it names below `layer.*` is found or made and
    /// written back.
    fn layerName(ctx: *RuleProcessor, sequence: *Ast.Sequence, layer: ?*Layers.Id) !bool {
        _ = sequence.skipSpaces(ctx.ast);
        while (true) {
            const ident = sequence.nextKeepSpaces(ctx.ast) orelse return false;
            if (ident.tag(ctx.ast) != .token_ident) return false;
            const location = ident.location(ctx.ast);
            inline for (.{ "initial", "inherit", "unset", "revert", "revert-layer", "default" }) |keyword| {
                if (ctx.source_code.identifierEqlIgnoreCase(location, keyword)) return false;
            }
            if (layer) |l| {
                var name: std.ArrayListUnmanaged(u8) = .empty;
                defer name.deinit(ctx.allocator);
                var it = ctx.source_code.identTokenIterator(location);
                while (it.next()) |codepoint| {
                    var utf8: [4]u8 = undefined;
                    const n = std.unicode.utf8Encode(codepoint, &utf8) catch continue;
                    try name.appendSlice(ctx.allocator, utf8[0..n]);
                }
                l.* = try ctx.layers.?.named(ctx.allocator, l.*, name.items);
            }
            var after = sequence.*;
            const dot = after.nextKeepSpaces(ctx.ast) orelse return true;
            if (dot.tag(ctx.ast) != .token_delim or dot.extra(ctx.ast).codepoint != '.') return true;
            sequence.* = after;
        }
    }

    /// Handle a recognized at-rule.
    fn handleAtRule(ctx: *RuleProcessor, at_rule: AtRule, at_rule_index: Ast.Index) !void {
        if (ctx.appended) |appended| switch (at_rule) {
            .import => appended.import_rules = true,
            .@"font-face" => appended.font_face = true,
            .keyframes, .@"-webkit-keyframes" => appended.keyframes = true,
            .property => appended.property = true,
            .@"font-feature-values" => appended.font_feature_values = true,
            else => {},
        };
        switch (at_rule) {
            .import => return error.UnrecognizedAtRule,
            .namespace => {
                if (ctx.font_faces != null) return;
                try handleNamespace(ctx.stylesheet, ctx.allocator, ctx.ast, ctx.source_code, ctx.env, at_rule_index);
            },
            .media => {
                try ctx.handleMediaRule(at_rule_index);
            },
            .supports => {
                try ctx.handleSupportsRule(at_rule_index);
            },
            .layer => try ctx.handleLayerRule(at_rule_index),
            .container => try ctx.handleContainerRule(at_rule_index),
            .@"font-face" => {
                if (ctx.keyframes != null) return;
                if (ctx.font_faces) |collector| try ctx.collectFontFace(collector, at_rule_index);
            },
            .keyframes, .@"-webkit-keyframes" => {
                if (ctx.keyframes) |collector| try ctx.collectKeyframes(collector, at_rule_index);
            },
            .property => {
                if (ctx.font_faces != null) return;
                try ctx.handlePropertyRule(at_rule_index);
            },
            .@"font-feature-values" => {
                if (ctx.font_faces != null) return;
                // Not inside a style rule (Chromium, measured; CSS Nesting 1 §3 lists the
                // rules allowed there).
                if (ctx.parents.items.len != 0) return error.InvalidAtRule;
                try zss.font_feature_values.addRule(&ctx.stylesheet.font_feature_values, ctx.allocator, ctx.ast, ctx.source_code, ctx.env, at_rule_index);
            },
        }
    }

    /// `@property <custom-property-name> { <declaration-list> }` (CSS Properties and
    /// Values API 1 §3): valid with a `syntax` and an `inherits` descriptor, and an
    /// `initial-value` unless the syntax is `*` (§3.1–§3.3); unknown descriptors are
    /// ignored, a repeated one's last value counts. Not valid inside a style rule
    /// (Chromium, measured). Conditional group rules and `@layer` apply as to style rules.
    fn handlePropertyRule(ctx: *RuleProcessor, at_rule_index: Ast.Index) !void {
        if (ctx.parents.items.len != 0) return error.InvalidAtRule;
        const stylesheet = ctx.stylesheet;
        var arena_state = stylesheet.property_arena.promote(ctx.allocator);
        defer stylesheet.property_arena = arena_state.state;
        const arena = arena_state.allocator();
        var children = at_rule_index.children(ctx.ast);
        var name: ?[]const u8 = null;
        const block = while (children.nextSkipSpaces(ctx.ast)) |child| {
            switch (child.tag(ctx.ast)) {
                .simple_block_curly => break child,
                .token_ident => {
                    if (name != null) return error.InvalidAtRule;
                    const text = try ctx.source_code.copyIdentifier(child.location(ctx.ast), .{ .allocator = arena });
                    if (text.len < 3 or !std.mem.startsWith(u8, text, "--")) return error.InvalidAtRule;
                    name = text[2..];
                },
                else => return error.InvalidAtRule,
            }
        } else return error.InvalidAtRule;
        const property_name = name orelse return error.InvalidAtRule;
        const rule: FontFaceRule = .{ .descriptors = try ctx.blockDescriptors(arena, block) };

        // syntax: one <string>.
        const syntax_value = rule.get("syntax") orelse return error.InvalidAtRule;
        const syntax_text = (try stringToken(arena, syntax_value)) orelse return error.InvalidAtRule;
        const inherits_value = rule.get("inherits") orelse return error.InvalidAtRule;
        const inherits = if (std.ascii.eqlIgnoreCase(inherits_value, "true"))
            true
        else if (std.ascii.eqlIgnoreCase(inherits_value, "false"))
            false
        else
            return error.InvalidAtRule;
        const registration = zss.registered_properties.register(arena, syntax_text, inherits, rule.get("initial-value")) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return error.InvalidAtRule,
        };
        try stylesheet.property_rules.append(ctx.allocator, .{ .name = property_name, .registration = registration, .layer = ctx.layer });
    }

    /// The text of `value` if it is one <string-token> (and white space), else null.
    fn stringToken(arena: Allocator, value: []const u8) !?[]const u8 {
        const source = SourceCode.init(value) catch return null;
        var parser = zss.syntax.Parser.init(source, arena);
        defer parser.deinit();
        var ast, const root = parser.parseListOfComponentValues(arena) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        defer ast.deinit(arena);
        var seq = root.children(ast);
        const token = seq.nextSkipSpaces(ast) orelse return null;
        if (token.tag(ast) != .token_string or !seq.emptySkipSpaces(ast)) return null;
        return try source.copyString(token.location(ast), .{ .allocator = arena });
    }

    /// `@keyframes <keyframes-name> { <keyframe-block>* }` with <keyframe-block> =
    /// <keyframe-selector># { <declaration-list> } (CSS Animations 1 §3). The block
    /// was parsed as a list of component values: a keyframe is the components up
    /// to a `{}` block (its selector) and that block.
    fn collectKeyframes(ctx: *RuleProcessor, collector: *KeyframesCollector, at_rule_index: Ast.Index) !void {
        const arena = collector.arena;
        var children = at_rule_index.children(ctx.ast);
        // The prelude: one <custom-ident> (not `none`, not a CSS-wide keyword) or <string>.
        var name: ?[]const u8 = null;
        const block = while (children.nextSkipSpaces(ctx.ast)) |child| {
            switch (child.tag(ctx.ast)) {
                .simple_block_curly => break child,
                .token_ident => {
                    if (name != null) return error.InvalidAtRule;
                    const location = child.location(ctx.ast);
                    if (ctx.source_code.mapIdentifierValue(location, void, &.{
                        .{ "none", {} },   .{ "initial", {} }, .{ "inherit", {} },      .{ "unset", {} },
                        .{ "revert", {} }, .{ "default", {} }, .{ "revert-layer", {} },
                    }) != null) return error.InvalidAtRule;
                    name = try ctx.source_code.copyIdentifier(location, .{ .allocator = arena });
                },
                .token_string => {
                    if (name != null) return error.InvalidAtRule;
                    name = try ctx.source_code.copyString(child.location(ctx.ast), .{ .allocator = arena });
                },
                else => return error.InvalidAtRule,
            }
        } else return error.InvalidAtRule;
        const rule_name = name orelse return error.InvalidAtRule;

        var keyframes: std.ArrayListUnmanaged(KeyframesRule.Keyframe) = .empty;
        var contents = block.children(ctx.ast);
        var offsets: std.ArrayListUnmanaged(f32) = .empty;
        var selector_valid = true;
        var expect_offset = true;
        while (contents.nextSkipSpaces(ctx.ast)) |component| {
            switch (component.tag(ctx.ast)) {
                .simple_block_curly => {
                    // A selector may not be empty or end with a comma.
                    if (selector_valid and offsets.items.len > 0 and !expect_offset) {
                        try keyframes.append(arena, .{
                            .offsets = try arena.dupe(f32, offsets.items),
                            .declarations = try ctx.keyframeDeclarations(arena, component, blockEnd(ctx, component)),
                        });
                    }
                    offsets.clearRetainingCapacity();
                    selector_valid = true;
                    expect_offset = true;
                },
                .token_comma => {
                    if (expect_offset) selector_valid = false;
                    expect_offset = true;
                },
                .token_ident => {
                    const offset = ctx.source_code.mapIdentifierValue(component.location(ctx.ast), f32, &.{ .{ "from", 0.0 }, .{ "to", 1.0 } });
                    if (!expect_offset or offset == null) selector_valid = false else try offsets.append(arena, offset.?);
                    expect_offset = false;
                },
                .token_percentage => {
                    // The token's number is as written (50% = 50); an offset is a fraction.
                    const percentage: ?f32 = if (component.extra(ctx.ast).number) |n| n / 100.0 else null;
                    if (!expect_offset or percentage == null or percentage.? < 0 or percentage.? > 1) selector_valid = false else try offsets.append(arena, percentage.?);
                    expect_offset = false;
                },
                .token_semicolon => {
                    // Not part of a keyframe block: what came before it is dropped.
                    offsets.clearRetainingCapacity();
                    selector_valid = true;
                    expect_offset = true;
                },
                else => selector_valid = false,
            }
        }
        try collector.rules.append(arena, .{ .name = rule_name, .keyframes = keyframes.items });
    }

    /// The offset in the source of the closing brace of the `{}` block `block`
    /// (the end of the text for an unclosed one).
    fn blockEnd(ctx: *RuleProcessor, block: Ast.Index) usize {
        const text = ctx.source_code.text;
        var tokenizer = zss.syntax.Tokenizer.init(ctx.source_code);
        tokenizer.setLocation(block.location(ctx.ast));
        var depth: usize = 0;
        while (true) {
            const token, const location = (tokenizer.next() catch return text.len) orelse return text.len;
            switch (token) {
                .token_left_curly, .token_left_paren, .token_left_square, .token_function => depth += 1,
                .token_right_curly, .token_right_paren, .token_right_square => {
                    depth -|= 1;
                    if (depth == 0) return @intFromEnum(location);
                },
                else => {},
            }
        }
    }

    /// The declarations of a keyframe's `{}` block: `name: value` up to each
    /// top-level `;` (CSS Syntax 3 §5.4.5), the value as source text.
    fn keyframeDeclarations(ctx: *RuleProcessor, arena: Allocator, block: Ast.Index, block_end: usize) ![]const KeyframesRule.Declaration {
        const text = ctx.source_code.text;
        var declarations: std.ArrayListUnmanaged(KeyframesRule.Declaration) = .empty;
        var contents = block.children(ctx.ast);
        while (true) {
            const name_index = contents.nextSkipSpaces(ctx.ast) orelse break;
            if (name_index.tag(ctx.ast) == .token_semicolon) continue;
            var colon: ?Ast.Index = null;
            var end: usize = block_end;
            var first = true;
            var more = false;
            while (contents.nextKeepSpaces(ctx.ast)) |component| {
                switch (component.tag(ctx.ast)) {
                    .token_semicolon => {
                        end = @intFromEnum(component.location(ctx.ast));
                        more = true;
                        break;
                    },
                    .token_whitespace, .token_comments => {},
                    else => |tag| {
                        if (first and tag == .token_colon) colon = component;
                        first = false;
                    },
                }
            }
            if (name_index.tag(ctx.ast) == .token_ident) {
                if (colon) |colon_index| {
                    const name = try ctx.source_code.copyIdentifier(name_index.location(ctx.ast), .{ .allocator = arena });
                    if (!std.mem.startsWith(u8, name, "--")) for (name) |*ch| {
                        ch.* = std.ascii.toLower(ch.*);
                    };
                    const value_start = @intFromEnum(colon_index.location(ctx.ast)) + 1;
                    const value = std.mem.trim(u8, text[@min(value_start, end)..end], " \t\r\n\x0c");
                    // `!important` makes a keyframe declaration invalid (§3.1).
                    const important = std.mem.lastIndexOfScalar(u8, value, '!') != null and std.ascii.endsWithIgnoreCase(value, "important");
                    if (value.len > 0 and !important) try declarations.append(arena, .{ .name = name, .value = try arena.dupe(u8, value) });
                }
            }
            if (!more) break;
        }
        return declarations.items;
    }

    /// `@font-face { <declaration-list> }`: record each `name: value`
    /// declaration of the block. The block is a list of component values;
    /// declarations end at top-level semicolons (CSS Syntax 3 §5.4.5).
    fn collectFontFace(ctx: *RuleProcessor, collector: *FontFaceCollector, at_rule_index: Ast.Index) !void {
        var children = at_rule_index.children(ctx.ast);
        const block = while (children.nextSkipSpaces(ctx.ast)) |child| {
            if (child.tag(ctx.ast) == .simple_block_curly) break child;
        } else return;
        try collector.rules.append(collector.arena, .{ .descriptors = try ctx.blockDescriptors(collector.arena, block) });
    }

    /// The declarations of an at-rule's `{}` block (parsed as component values) as
    /// descriptors: names lowercased, values as written, in `arena`.
    fn blockDescriptors(ctx: *RuleProcessor, arena: Allocator, block: Ast.Index) ![]const FontFaceRule.Descriptor {
        const text = ctx.source_code.text;
        // The end of the block: its closing brace, or the end of the text.
        const block_end: usize = blk: {
            var tokenizer = zss.syntax.Tokenizer.init(ctx.source_code);
            tokenizer.setLocation(block.location(ctx.ast));
            var depth: usize = 0;
            while (true) {
                const token, const location = (tokenizer.next() catch break :blk text.len) orelse break :blk text.len;
                switch (token) {
                    .token_left_curly, .token_left_paren, .token_left_square, .token_function => depth += 1,
                    .token_right_curly, .token_right_paren, .token_right_square => {
                        depth -|= 1;
                        if (depth == 0) break :blk @intFromEnum(location);
                    },
                    else => {},
                }
            }
        };

        var descriptors: std.ArrayListUnmanaged(FontFaceRule.Descriptor) = .empty;
        var contents = block.children(ctx.ast);
        while (true) {
            // One declaration: <ident> : <value> up to the next top-level `;`.
            const name_index = contents.nextSkipSpaces(ctx.ast) orelse break;
            var colon: ?Ast.Index = null;
            var end: usize = block_end;
            if (name_index.tag(ctx.ast) == .token_semicolon) continue;
            var first = true;
            var more = false;
            while (contents.nextKeepSpaces(ctx.ast)) |component| {
                switch (component.tag(ctx.ast)) {
                    .token_semicolon => {
                        end = @intFromEnum(component.location(ctx.ast));
                        more = true;
                        break;
                    },
                    .token_whitespace, .token_comments => {},
                    else => |tag| {
                        if (first and tag == .token_colon) colon = component;
                        first = false;
                    },
                }
            }
            if (name_index.tag(ctx.ast) == .token_ident) {
                if (colon) |colon_index| {
                    const name = try ctx.source_code.copyIdentifier(name_index.location(ctx.ast), .{ .allocator = arena });
                    for (name) |*ch| ch.* = std.ascii.toLower(ch.*);
                    const value_start = @intFromEnum(colon_index.location(ctx.ast)) + 1;
                    const value = std.mem.trim(u8, text[@min(value_start, end)..end], " \t\r\n\x0c");
                    try descriptors.append(arena, .{ .name = name, .value = try arena.dupe(u8, value) });
                }
            }
            if (!more) break;
        }
        return descriptors.items;
    }

    /// @media (CSS Conditional 3 §5): process the contained rules if the media
    /// query list in the prelude matches the environment's device.
    fn handleMediaRule(ctx: *RuleProcessor, at_rule_index: Ast.Index) !void {
        const prelude, const rule_list = ctx.atRuleParts(at_rule_index);
        // @media without a block.
        const nested_rule_list = rule_list orelse return;
        const device = ctx.env.mediaDevice();
        if (device.configured) {
            var queries = try zss.media.QueryList.parseSequence(ctx.allocator, ctx.ast, ctx.source_code, prelude);
            defer queries.deinit();
            if (!queries.matches(ctx.allocator, device)) return;
        }
        try ctx.processBlock(nested_rule_list);
    }

    /// `@container <container-condition> { … }` (CSS Conditional 5 §5): the style
    /// rules inside apply to an element only if the condition is true for the
    /// element's query container, which the cascade finds per element
    /// (`zss.containers.holds`) — the rules are kept, each with the condition. A
    /// prelude that is not `[ <container-name> ]? <container-query>` makes the rule
    /// invalid. The rules that define names for the whole style sheet (`@keyframes`,
    /// `@font-face`, `@layer`) are not constrained by the condition (§5).
    fn handleContainerRule(ctx: *RuleProcessor, at_rule_index: Ast.Index) !void {
        var prelude, const rule_list = ctx.atRuleParts(at_rule_index);
        const block = rule_list orelse return error.InvalidAtRule;
        // A pass that collects `@font-face` / `@keyframes` rules, or evaluates a condition.
        if (ctx.font_faces != null) return ctx.processBlock(block);

        const source = &ctx.stylesheet.cascade_source;
        var arena = source.container_arena.promote(ctx.allocator);
        defer source.container_arena = arena.state;

        // <container-name> = <custom-ident>, but `none`, `and`, `or` and `not`.
        var name: ?[]const u8 = null;
        var look = prelude;
        if (look.nextSkipSpaces(ctx.ast)) |first| {
            if (first.tag(ctx.ast) == .token_ident and !ctx.source_code.identifierEqlIgnoreCase(first.location(ctx.ast), "not")) {
                inline for (.{ "none", "and", "or", "initial", "inherit", "unset", "revert", "revert-layer", "default" }) |keyword| {
                    if (ctx.source_code.identifierEqlIgnoreCase(first.location(ctx.ast), keyword)) return error.InvalidAtRule;
                }
                name = try ctx.source_code.copyIdentifier(first.location(ctx.ast), .{ .allocator = arena.allocator() });
                prelude = look;
            }
        }
        const query = (try zss.media.parseContainerQuery(arena.allocator(), ctx.ast, ctx.source_code, prelude)) orelse return error.InvalidAtRule;

        try source.container_conditions.append(ctx.allocator, .{
            .parent = ctx.container,
            .name = name,
            .query = query,
            .axes = zss.media.containerAxes(query),
        });
        const saved = ctx.container;
        defer ctx.container = saved;
        ctx.container = @intCast(source.container_conditions.items.len);
        try ctx.processBlock(block);
    }

    /// @supports (CSS Conditional 3 §6): process the contained rules if the
    /// condition in the prelude holds. A prelude that is not a
    /// <supports-condition> makes the whole rule invalid.
    fn handleSupportsRule(ctx: *RuleProcessor, at_rule_index: Ast.Index) !void {
        var prelude, const rule_list = ctx.atRuleParts(at_rule_index);
        const nested_rule_list = rule_list orelse return;
        const holds = (try ctx.supportsCondition(&prelude)) orelse return error.InvalidAtRule;
        if (holds) try ctx.processBlock(nested_rule_list);
    }

    /// <supports-condition> = not <supports-in-parens>
    ///                      | <supports-in-parens> [ and <supports-in-parens> ]*
    ///                      | <supports-in-parens> [ or <supports-in-parens> ]*
    /// Consumes all of `sequence`. Null if it does not match the grammar.
    fn supportsCondition(ctx: *RuleProcessor, sequence: *Ast.Sequence) anyerror!?bool {
        const first = sequence.nextSkipSpaces(ctx.ast) orelse return null;
        if (first.tag(ctx.ast) == .token_ident and ctx.source_code.identifierEqlIgnoreCase(first.location(ctx.ast), "not")) {
            const operand = sequence.nextSkipSpaces(ctx.ast) orelse return null;
            const value = (try ctx.supportsInParens(operand)) orelse return null;
            if (!sequence.emptySkipSpaces(ctx.ast)) return null;
            return !value;
        }
        var result = (try ctx.supportsInParens(first)) orelse return null;
        const Op = enum { @"and", @"or" };
        var op: ?Op = null;
        while (sequence.nextSkipSpaces(ctx.ast)) |keyword| {
            if (keyword.tag(ctx.ast) != .token_ident) return null;
            const this_op = ctx.source_code.mapIdentifierValue(keyword.location(ctx.ast), Op, &.{
                .{ "and", .@"and" },
                .{ "or", .@"or" },
            }) orelse return null;
            // and/or may not be mixed without parentheses.
            if (op != null and op.? != this_op) return null;
            op = this_op;
            const operand = sequence.nextSkipSpaces(ctx.ast) orelse return null;
            const value = (try ctx.supportsInParens(operand)) orelse return null;
            result = switch (this_op) {
                .@"and" => result and value,
                .@"or" => result or value,
            };
        }
        return result;
    }

    /// <supports-in-parens> = ( <supports-condition> ) | <supports-feature> | <general-enclosed>
    /// <supports-feature> = <supports-selector-fn> | ( <declaration> )
    /// <general-enclosed> (any other ()-block or function) is false.
    fn supportsInParens(ctx: *RuleProcessor, index: Ast.Index) anyerror!?bool {
        switch (index.tag(ctx.ast)) {
            .simple_block_paren => {
                var inner = index.children(ctx.ast);
                var look = inner;
                const head = look.nextSkipSpaces(ctx.ast) orelse return false;
                if (head.tag(ctx.ast) == .token_ident) {
                    if (look.nextSkipSpaces(ctx.ast)) |after| {
                        if (after.tag(ctx.ast) == .token_colon) return try ctx.supportsDeclaration(index);
                    }
                }
                return (try ctx.supportsCondition(&inner)) orelse false;
            },
            .function => {
                if (ctx.source_code.identifierEqlIgnoreCase(index.location(ctx.ast), "selector")) {
                    return try ctx.supportsSelector(index);
                }
                return false;
            },
            else => return null,
        }
    }

    /// ( <declaration> ): supported if this implementation parses the
    /// property and value (a custom property, or a value with var(), always
    /// parses). The text between the parentheses is parsed as a one-declaration
    /// style block, the way `zss.custom_properties` parses substituted values.
    fn supportsDeclaration(ctx: *RuleProcessor, block_index: Ast.Index) !bool {
        const text = ctx.source_code.text;
        const open: u32 = @intFromEnum(block_index.location(ctx.ast));
        var tokenizer = zss.syntax.Tokenizer.init(ctx.source_code);
        tokenizer.setLocation(@enumFromInt(open + 1));
        var depth: usize = 1;
        const close: u32 = while (true) {
            const token, const location = (tokenizer.next() catch return false) orelse return false;
            switch (token) {
                .token_left_paren, .token_function => depth += 1,
                .token_right_paren => {
                    depth -= 1;
                    if (depth == 0) break @intFromEnum(location);
                },
                else => {},
            }
        };
        return declarationParses(ctx.allocator, ctx.env, text[open + 1 .. close], .any);
    }

    /// selector( <complex-selector> ) (CSS Conditional 4 §6.1): supported if
    /// the selector parses and uses nothing this implementation cannot match.
    fn supportsSelector(ctx: *RuleProcessor, function_index: Ast.Index) !bool {
        var data_list: std.ArrayList(selectors.Data) = .empty;
        defer data_list.deinit(ctx.allocator);
        ctx.selector_parser.parseComplexSelectorList(&data_list, ctx.allocator, function_index.children(ctx.ast)) catch |err| switch (err) {
            error.ParseError => return false,
            else => |e| return e,
        };
        if (ctx.selector_parser.specificities.items.len != 1) return false;
        return !selectors.complexSelectorHasUnsupported(data_list.items, 0);
    }
};

/// Whether `declaration` ("property: value") is one declaration this
/// implementation parses (a custom property, or a value with var(), always
/// parses): `@supports (declaration)`, `CSS.supports()`. It is parsed as a
/// one-declaration style block, the way `zss.custom_properties` parses
/// substituted values; `env` only gains an unreferenced declaration block.
fn declarationParses(allocator: Allocator, env: *Environment, declaration: []const u8, importance: enum { any, normal }) !bool {
    const block = try parseOneDeclaration(allocator, env, declaration) orelse return false;
    return switch (importance) {
        .any => env.decls.hasValues(block, .normal) or env.decls.hasValues(block, .important),
        .normal => env.decls.hasValues(block, .normal),
    };
}

/// `value` parsed as the value of `transform` (CSS Transforms 1 §3) in `env` (the
/// lists and math functions it holds are added to it): null when it does not parse
/// or is a CSS-wide keyword. The interpolation of transform lists resolves the rest
/// of a list to a matrix with it.
pub fn parseTransformValue(allocator: Allocator, env: *Environment, value: []const u8) !?zss.values.types.Transform {
    const declaration = try std.fmt.allocPrint(allocator, "transform:{s}", .{value});
    defer allocator.free(declaration);
    const block = try parseOneDeclaration(allocator, env, declaration) orelse return null;
    var cascaded: zss.values.groups.Tag.DeclaredValues(.transform) = .{};
    env.decls.apply(.transform, block, .normal, &cascaded);
    return switch (cascaded.transform) {
        .declared => |t| t,
        else => null,
    };
}

/// The block of the one declaration `declaration` (no `;`, no `{}`), or null when
/// it is not exactly one declaration.
fn parseOneDeclaration(allocator: Allocator, env: *Environment, declaration: []const u8) !?Declarations.Block {
    const source_text = try std.fmt.allocPrint(allocator, "x{{{s}}}", .{declaration});
    defer allocator.free(source_text);
    const source = SourceCode.init(source_text) catch return null;
    var parser = zss.syntax.Parser.init(source, env.allocator);
    defer parser.deinit();
    var ast, const rules_index = parser.parseCssStylesheet(env.allocator) catch return null;
    defer ast.deinit(env.allocator);
    var rules = rules_index.children(ast);
    const rule = rules.nextSkipSpaces(ast) orelse return null;
    if (rule.tag(ast) != .qualified_rule) return null;
    // One rule: the declaration did not close the block.
    if (rules.nextSkipSpaces(ast) != null) return null;
    const last_declaration = ast.qualifiedRulePrelude(rule).end.extra(ast).index;
    // Exactly one declaration.
    if (@intFromEnum(last_declaration) == 0) return null;
    if (@intFromEnum(last_declaration.extra(ast).index) != 0) return null;
    var buffer: [zss.property.recommended_buffer_size]u8 = undefined;
    var urls = Urls.init(env);
    defer urls.deinit(env.allocator);
    return try zss.property.parseDeclarationsFromAst(env, ast, source, &buffer, last_declaration, urls.toManaged(env.allocator, env));
}

/// `CSS.supports(conditionText)` (CSS Conditional 3 §6.1): whether
/// `condition_text`, parsed and evaluated as a <supports-condition> — or,
/// failing that, wrapped in parentheses — is true.
pub fn supportsConditionText(allocator: Allocator, env: *Environment, condition_text: []const u8) !bool {
    if (try evaluateSupportsCondition(allocator, env, condition_text) orelse false) return true;
    const wrapped = try std.fmt.allocPrint(allocator, "({s})", .{condition_text});
    defer allocator.free(wrapped);
    return try evaluateSupportsCondition(allocator, env, wrapped) orelse false;
}

/// `text` parsed as a list of component values (CSS Syntax 3 §5.3.10) and
/// evaluated as a <supports-condition>; null if it does not match the
/// grammar.
fn evaluateSupportsCondition(allocator: Allocator, env: *Environment, text: []const u8) !?bool {
    const source = SourceCode.init(text) catch return null;
    var parser = zss.syntax.Parser.init(source, allocator);
    defer parser.deinit();
    var ast, const list = parser.parseListOfComponentValues(allocator) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        else => return null,
    };
    defer ast.deinit(allocator);
    var stylesheet = Stylesheet{ .namespaces = .{}, .decl_urls = .init(env), .cascade_source = .{} };
    defer stylesheet.deinit(allocator);
    var ctx = RuleProcessor{
        .allocator = allocator,
        .ast = ast,
        .source_code = source,
        .env = env,
        .stylesheet = &stylesheet,
        .selector_parser = selectors.Parser.init(env, allocator, source, ast, &stylesheet.namespaces),
    };
    defer ctx.selector_parser.deinit();
    var sequence = list.children(ast);
    return ctx.supportsCondition(&sequence);
}

/// `CSS.supports(property, value)` (CSS Conditional 3 §6.1): whether
/// `property` is a supported property (ASCII case-insensitive) or a custom
/// property name and `value` parses for it. `value` must be a value alone:
/// no `!important`, nothing that ends the declaration or its block.
pub fn supportsPropertyValue(allocator: Allocator, env: *Environment, property: []const u8, value: []const u8) !bool {
    const declaration = try propertyValueDeclaration(allocator, property, value) orelse return false;
    defer allocator.free(declaration);
    return declarationParses(allocator, env, declaration, .normal);
}

/// `property: value` as the text of one declaration (caller frees), or null when
/// `property` is not one identifier or `value` would end or nest the declaration.
/// The value is parsed as a list of component values (CSS Syntax 3 §5.3.10), where
/// the end of the input closes the functions and blocks still open.
pub fn propertyValueDeclaration(allocator: Allocator, property: []const u8, value: []const u8) !?[]u8 {
    // The property: one <ident-token>.
    {
        const source = SourceCode.init(property) catch return null;
        var tokenizer = zss.syntax.Tokenizer.init(source);
        const first, _ = (tokenizer.next() catch return null) orelse return null;
        if (first != .token_ident) return null;
        if ((tokenizer.next() catch return null) != null) return null;
    }
    // The value: with no `;` and no `{}` block outside a function or block (they
    // would end or nest the declaration). It is parsed as a list of component values
    // (CSS Syntax 3 §5.3.10), where the end of the input closes the functions and
    // blocks still open: their closers are appended, innermost first, so that the
    // block the value is wrapped in is not taken into them.
    var closers: std.ArrayListUnmanaged(u8) = .empty;
    defer closers.deinit(allocator);
    {
        const source = SourceCode.init(value) catch return null;
        var tokenizer = zss.syntax.Tokenizer.init(source);
        while (tokenizer.next() catch return null) |next| {
            const token, _ = next;
            switch (token) {
                .token_left_paren, .token_function => try closers.append(allocator, ')'),
                .token_left_square => try closers.append(allocator, ']'),
                // A closer that does not end the innermost block is a token of it.
                .token_right_paren, .token_right_square => {
                    const want: u8 = if (token == .token_right_paren) ')' else ']';
                    if (closers.items.len == 0) return null;
                    if (closers.items[closers.items.len - 1] == want) _ = closers.pop();
                },
                .token_left_curly, .token_right_curly => return null,
                .token_semicolon => if (closers.items.len == 0) return null,
                else => {},
            }
        }
    }
    std.mem.reverse(u8, closers.items);
    return try std.fmt.allocPrint(allocator, "{s}:{s}{s}", .{ property, value, closers.items });
}

/// Handle @namespace at-rule (separated because it doesn't need RuleProcessor context).
fn handleNamespace(
    stylesheet: *Stylesheet,
    allocator: Allocator,
    ast: Ast,
    source_code: SourceCode,
    env: *Environment,
    at_rule_index: Ast.Index,
) !void {
    // TODO: There are rules involving how some at-rules must be ordered
    //       Example 1: @namespace rules must come after @charset and @import
    //       Example 2: @import and @namespace must come before any other non-ignored at-rules and style rules

    const parse = zss.values.parse;
    var parse_ctx: parse.Context = .init(ast, source_code);

    // Spec: CSS Namespaces Level 3 Editor's Draft
    // Syntax: <namespace-prefix>? [ <string> | <url> ]
    //         <namespace-prefix> = <ident>

    parse_ctx.initSequence(at_rule_index.children(ast));
    const prefix_or_null = parse.identifier(&parse_ctx);
    const namespace: Environment.NamespaceLocation =
        if (parse.string(&parse_ctx)) |location|
            .{ .string_token = location }
        else if (parse.url(&parse_ctx)) |url|
            switch (url) {
                .string_token => |location| .{ .string_token = location },
                .url_token => |location| .{ .url_token = location },
            }
        else
            return error.InvalidAtRule;
    if (!parse_ctx.empty()) return error.InvalidAtRule;

    const id = try env.addNamespaceFromToken(namespace, source_code);
    if (prefix_or_null) |prefix| {
        const index = try stylesheet.namespaces.indexer.addFromIdentToken(.sensitive, allocator, prefix, source_code);
        if (index == stylesheet.namespaces.ids.items.len) {
            try stylesheet.namespaces.ids.append(allocator, id);
        } else {
            // NOTE: Later @namespace rules override previous ones.
            stylesheet.namespaces.ids.items[index] = id;
        }
    } else {
        // NOTE: Later @namespace rules override previous ones.
        stylesheet.namespaces.default = id;
    }
}

test "border-radius values (CSS Backgrounds 3 §5.1)" {
    const allocator = std.testing.allocator;
    var env = Environment.init(allocator, &.empty_document, .all_insensitive, .no_quirks);
    defer env.deinit();
    for ([_][2][]const u8{
        .{ "border-radius", "50%" },                     .{ "border-radius", "10px 20% 3px" },
        .{ "border-radius", "10px / 20px" },             .{ "border-radius", "1px 2px 3px 4px / 5% 6px" },
        .{ "border-radius", "0" },                       .{ "border-radius", "calc(50% - 10px)" },
        .{ "border-radius", "min(10px, 2em)" },          .{ "border-top-left-radius", "10px 20%" },
        .{ "border-bottom-right-radius", "1em" },
    }) |ok| try std.testing.expect(try supportsPropertyValue(allocator, &env, ok[0], ok[1]));
    for ([_][2][]const u8{
        .{ "border-radius", "-1px" },             .{ "border-radius", "1px 2px 3px 4px 5px" },
        .{ "border-radius", "1px /" },            .{ "border-radius", "/ 1px" },
        .{ "border-radius", "1px / 2px / 3px" },  .{ "border-top-left-radius", "1px 2px 3px" },
        .{ "border-top-left-radius", "1px / 2px" }, .{ "border-radius", "-5%" },
        .{ "border-radius", "min(50%, 20px)" },
    }) |bad| try std.testing.expect(!try supportsPropertyValue(allocator, &env, bad[0], bad[1]));
}

test "create a stylesheet" {
    const allocator = std.testing.allocator;

    const input =
        \\@charset "utf-8";
        \\@import "import.css";
        \\@namespace test "example.com";
        \\@namespace test src("foo.bar");
        \\@namespace src("xyz");
        \\@namespace url(xyz);
        \\@namespace url("xyz");
        \\test {display: block}
    ;
    const source_code = try SourceCode.init(input);

    var ast, const rule_list_index = blk: {
        var parser = zss.syntax.Parser.init(source_code, allocator);
        defer parser.deinit();
        break :blk try parser.parseCssStylesheet(allocator);
    };
    defer ast.deinit(allocator);

    var env = Environment.init(allocator, &.empty_document, .all_insensitive, .no_quirks);
    defer env.deinit();

    var stylesheet = try create(allocator, ast, rule_list_index, source_code, &env);
    defer stylesheet.deinit(allocator);
}

test "@media rule processing" {
    const allocator = std.testing.allocator;

    const input =
        \\div { color: red; }
        \\@media screen and (min-width: 300px) {
        \\  #hnmain { min-width: 0; width: 100%; }
        \\}
        \\@media print {
        \\  body { display: none; }
        \\}
    ;
    const source_code = try SourceCode.init(input);

    var ast, const rule_list_index = blk: {
        var parser = zss.syntax.Parser.init(source_code, allocator);
        defer parser.deinit();
        break :blk try parser.parseCssStylesheet(allocator);
    };
    defer ast.deinit(allocator);

    var env = Environment.init(allocator, &.empty_document, .all_insensitive, .no_quirks);
    defer env.deinit();

    // Set viewport to 800x600 — the @media screen rule should match,
    // but @media print should not.
    env.viewport_width_px = 800;
    env.viewport_height_px = 600;
    env.viewport_configured = true;

    var stylesheet = try create(allocator, ast, rule_list_index, source_code, &env);
    defer stylesheet.deinit(allocator);

    // We should have selectors from "div" and "#hnmain" (2 rules),
    // but NOT from "body" (inside @media print).
    // The cascade_source should have selector data for the matching rules.
    const total_selectors = stylesheet.cascade_source.selectors_normal.len +
        stylesheet.cascade_source.selectors_important.len;
    // div + #hnmain = 2 normal selectors (no !important)
    try std.testing.expect(total_selectors == 2);
}

test "a sheet appended at the end equals parsing it with the others, and removing it undoes that" {
    const allocator = std.testing.allocator;
    var env = Environment.init(allocator, &.empty_document, .all_insensitive, .no_quirks);
    defer env.deinit();
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const SheetOf = struct {
        fn make(a: Allocator, text: []const u8) !Sheet {
            const source_code = try SourceCode.init(text);
            var parser = zss.syntax.Parser.init(source_code, a);
            defer parser.deinit();
            const ast, const rule_list = try parser.parseCssStylesheet(a);
            return .{ .ast = ast, .rule_list_index = rule_list, .source_code = source_code };
        }
    };
    const first = try SheetOf.make(arena.allocator(), "@layer base, utilities; @layer utilities { .a { color: red } } div { margin: 1px }");
    const second = try SheetOf.make(arena.allocator(), "@layer utilities { @layer theme { .b { color: blue } } } div { padding: 2px }");
    const sameSelectors = struct {
        fn check(a: *const Stylesheet, b: *const Stylesheet) !void {
            for ([_][2]@TypeOf(a.cascade_source.selectors_normal){ .{ a.cascade_source.selectors_normal, b.cascade_source.selectors_normal }, .{ a.cascade_source.selectors_important, b.cascade_source.selectors_important } }) |pair| {
                try std.testing.expectEqual(pair[0].len, pair[1].len);
                for (pair[0].items(.selector), pair[1].items(.selector)) |x, y| try std.testing.expectEqual(x, y);
                for (pair[0].items(.specificity), pair[1].items(.specificity)) |x, y| try std.testing.expect(x.order(y) == .eq);
                for (pair[0].items(.layer), pair[1].items(.layer)) |x, y| try std.testing.expectEqual(x, y);
            }
        }
    }.check;

    var both = try createFromSheets(allocator, &.{ first, second }, &env);
    defer both.deinit(allocator);
    var appended = try createFromSheets(allocator, &.{first}, &env);
    defer appended.deinit(allocator);
    const result = try appendSheets(allocator, &appended, &.{second}, &env);
    try std.testing.expect(!result.blocked());
    try sameSelectors(&both, &appended);
    try removeTailSheet(&appended, allocator, 1);
    var only_first = try createFromSheets(allocator, &.{first}, &env);
    defer only_first.deinit(allocator);
    try sameSelectors(&only_first, &appended);
}
