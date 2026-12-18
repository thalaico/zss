const zss = @import("zss.zig");
const Ast = zss.syntax.Ast;
const Stylesheet = zss.Stylesheet;
const Utf8StringInterner = zss.Utf8StringInterner;

const Environment = zss.Environment;
const AttributeName = Environment.AttributeName;
const AttributeValue = Environment.AttributeValue;
const ClassName = Environment.ClassName;
const ElementAttribute = Environment.ElementAttribute;
const ElementType = Environment.ElementType;
const IdName = Environment.IdName;
const NamespaceId = Environment.Namespaces.Id;
const NodeId = Environment.NodeId;
const TypeName = Environment.TypeName;

const std = @import("std");
const assert = std.debug.assert;
const panic = std.debug.panic;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;
const MultiArrayList = std.MultiArrayList;

pub const Parser = @import("selectors/parse.zig").Parser;

/// A data component of a complex selector.
/// Every complex selector is represented as a list of this data type.
///
/// When you have a list of this type, it should be laid out as follows:
/// <list> = [ `next_complex_selector` <complex-selector> ]*
/// <complex-selector> = [ <compound-selector> `trailing` ]+
/// <compound-selector> = [ `simple_selector_tag` <simple-selector> ]+
/// <simple-selector> = <variable data, depending on the previous `simple_selector_tag`>
pub const Data = union {
    /// The index of the start of the next complex selector.
    /// If this is the last complex selector within the data list, then this just points to the end of the data list.
    next_complex_selector: ListIndex,
    /// Found after every compound selector.
    trailing: Trailing,
    simple_selector_tag: SimpleSelectorTag,
    type_selector: ElementType,
    id_selector: IdName,
    class_selector: ClassName,
    attribute_selector: ElementAttribute,
    attribute_selector_value: AttributeValue,
    pseudo_class_selector: PseudoClass,
    /// Argument of the :nth-*() pseudo-classes (follows their `pseudo_class_selector`).
    nth: Nth,
    /// Argument of :lang() (follows its `pseudo_class_selector`).
    lang_value: AttributeValue,
    pseudo_element_selector: PseudoElement,
    /// :is() pseudo-class with nested selector list
    is_selector_list: NestedSelectorList,
    /// :where() pseudo-class with nested selector list
    where_selector_list: NestedSelectorList,
    /// :not() pseudo-class with nested selector list
    not_selector_list: NestedSelectorList,
    /// :has() pseudo-class with nested relative selector list (each one starts
    /// with a `has_anchor` compound)
    has_selector_list: NestedSelectorList,

    /// Selectors 4 §3 An+B: matches sibling indices `a*n + b` for n >= 0.
    pub const Nth = packed struct {
        a: i16,
        b: i16,

        pub fn matches(nth: Nth, index: i32) bool {
            const a: i32 = nth.a;
            const b: i32 = nth.b;
            if (a == 0) return index == b;
            const diff = index - b;
            return @rem(diff, a) == 0 and @divTrunc(diff, a) >= 0;
        }
    };

    /// Reference to a list of nested selectors (for :is/:where/:not/:has)
    pub const NestedSelectorList = packed struct {
        /// Index of first complex selector in the nested list
        start: ListIndex,
        /// Number of complex selectors in the list
        count: u8,
    };

    pub const ListIndex = u24;

    // TODO: Make this an extern struct to avoid issues with undefined values within packed types.
    pub const Trailing = packed struct {
        /// The combinator applied to this compound selector (the left-hand side) and the compound selector after it (the right-hand side).
        /// If this is the last compound selector in a complex selector, this field is undefined and should not be used.
        combinator: Combinator,
        /// The index of the start of this compound selector (i.e. the first `simple_selector_tag` within this compound).
        compound_selector_start: ListIndex,
    };

    // TODO: Put payloads into this union, fit it all into 4 bytes
    pub const SimpleSelectorTag = union(enum) {
        /// The next Data is a `type_selector`
        type,
        /// The next Data is a `id_selector`
        id,
        /// The next Data is a `class_selector`
        class,
        /// The next Data is a `attribute_selector`
        /// If non-null, then there is also an `attribute_selector_value` following the `attribute_selector`
        attribute: ?AttributeOperatorCase,
        /// The next Data is a `pseudo_class_selector`
        pseudo_class,
        /// The next Data is a `pseudo_element_selector`
        pseudo_element,
        /// :is() pseudo-class: next Data is an `is_selector_list`
        is,
        /// :where() pseudo-class: next Data is a `where_selector_list`
        where,
        /// :not() with a selector list argument (Selectors 4 §4.3): next Data
        /// is a `not_selector_list`
        not,
        /// :has() (Selectors 4 §4.5): next Data is a `has_selector_list`
        has,
        /// The anchor of a relative selector — the element :has() is matched
        /// against. No payload. Only ever the whole first compound of a
        /// complex selector nested in a :has() list; its trailing carries the
        /// relative selector's leading combinator.
        has_anchor,
    };

    pub const AttributeOperatorCase = struct {
        operator: AttributeOperator,
        case: AttributeCase,
    };
};

comptime {
    if (!zss.debug.runtime_safety) assert(@sizeOf(Data) == 4);
}

pub const Combinator = enum(u8) {
    descendant,
    child,
    next_sibling,
    subsequent_sibling,
    column,
    /// Used only in the last trailing of a complex selector to indicate no pseudo-element.
    end_none,
    /// Used only in the last trailing of a complex selector to indicate ::before.
    end_before,
    /// Used only in the last trailing of a complex selector to indicate ::after.
    end_after,
    end_marker,
    /// `::placeholder` (CSS Pseudo-Elements 4 §4.2).
    end_placeholder,
    /// Used only in the last trailing of a complex selector to indicate ::slotted().
    end_slotted,
};

/// `slotted` is `::slotted(<compound-selector>)` (CSS Scoping 1 §3.2): the
/// pseudo-element entry is followed by an `:is` entry holding the argument
/// list, which the matcher skips (the cascade checks it on the elements
/// assigned to the slot the rest of the selector matched).
/// `placeholder` is `::placeholder` (CSS Pseudo-Elements 4 §4.2, also
/// `::-webkit-input-placeholder`): the placeholder text of an input or textarea,
/// which the host shows as a node of its own (`Environment.placeholder_nodes`).
pub const PseudoElement = enum { before, after, marker, placeholder, slotted, unrecognized };

pub const PseudoClass = enum {
    root,
    /// `:host` / `:host(<compound>)` (CSS Scoping 1 §3.1): the shadow host of the
    /// tree scope the rule's style sheet belongs to.
    host,
    link,
    visited,
    hover,
    active,
    focus,
    first_child,
    last_child,
    only_child,
    enabled,
    disabled,
    checked,
    empty,
    first_of_type,
    last_of_type,
    only_of_type,
    /// Followed by a `nth` Data (Selectors 4 §3: An+B).
    nth_child,
    nth_last_child,
    nth_of_type,
    nth_last_of_type,
    /// Followed by a `lang_value` Data (the language range).
    lang,
    any_link,
    scope,
    focus_within,
    focus_visible,
    target,
    required,
    optional,
    read_only,
    read_write,
    placeholder_shown,
    default,
    indeterminate,
    defined,
    valid,
    invalid,
    in_range,
    out_of_range,
    /// `:dir(ltr)` / `:dir(rtl)` (Selectors 4 §8.1): the element's directionality
    /// as the document language defines it (HTML §3.2.6.4, `Environment.directionalityRtl`).
    dir_ltr,
    dir_rtl,
    /// Blink's `:-internal-list-box`, parsed in the UA sheet only: a `select`
    /// rendered as a list box (HTML §15.5.16: a `multiple` attribute or a display
    /// size above 1; `zss.select.isDropDown` is the other kind).
    internal_list_box,
    /// A pseudo-class this implementation does not support: matches nothing.
    unrecognized,
};

/// Bits naming the user-action pseudo-classes (Selectors 4 §13.2) a selector
/// list depends on. A host that owns pointer/focus state uses this to skip
/// restyling when the state changes but no rule can observe it.
pub const UserActionMask = packed struct(u8) {
    hover: bool = false,
    active: bool = false,
    focus: bool = false,
    focus_within: bool = false,
    focus_visible: bool = false,
    _pad: u3 = 0,

    pub const none: UserActionMask = .{};

    pub fn merge(a: UserActionMask, b: UserActionMask) UserActionMask {
        return @bitCast(@as(u8, @bitCast(a)) | @as(u8, @bitCast(b)));
    }

    pub fn any(m: UserActionMask) bool {
        return @as(u8, @bitCast(m)) != 0;
    }
};

/// The user-action pseudo-classes appearing anywhere in the complex selector
/// at `complex_selector_index` — every compound, including :is()/:where()
/// arguments and :not() negations (a `:hover > span` rule changes the span).
pub fn complexSelectorUserActionMask(data: []const Data, complex_selector_index: Data.ListIndex) UserActionMask {
    const first_compound: Data.ListIndex = complex_selector_index + 1;
    var trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    var mask: UserActionMask = .none;
    while (true) {
        const start = data[trailing_idx].trailing.compound_selector_start;
        mask = mask.merge(compoundUserActionMask(data, start, trailing_idx));
        if (start <= first_compound) break;
        trailing_idx = start - 1;
    }
    return mask;
}

fn compoundUserActionMask(data: []const Data, start: Data.ListIndex, end: Data.ListIndex) UserActionMask {
    var mask: UserActionMask = .none;
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .pseudo_class => {
                idx += 1;
                const pc = data[idx].pseudo_class_selector;
                switch (pc) {
                    .hover => mask.hover = true,
                    .active => mask.active = true,
                    .focus => mask.focus = true,
                    .focus_within => mask.focus_within = true,
                    .focus_visible => mask.focus_visible = true,
                    else => {},
                }
                idx += pseudoClassPayload(pc);
            },
            .type, .id, .class, .pseudo_element => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            .has_anchor => {},
            inline .is, .where, .not, .has => |_, tag| {
                idx += 1;
                const list = nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| {
                    mask = mask.merge(complexSelectorUserActionMask(data, sel_idx));
                    sel_idx = data[sel_idx].next_complex_selector;
                }
                idx = sel_idx - 1;
            },
        }
    }
    return mask;
}

/// Whether the compound `data[start..end]` has a pseudo-class of an element's
/// state other than a user-action one (`compoundUserActionMask`) or a structural
/// one — a control's state (`:checked`, `:indeterminate`, `:placeholder-shown`,
/// validity) or one read from attributes without an attribute selector
/// (`:required`, `:read-only`, `:link`, `:default`, `:disabled`, `:lang()`,
/// `:defined`, `:target`) — directly or in an `:is()` / `:where()` / `:not()`
/// list. The arguments of `:has()` are other elements' compounds.
fn compoundTestsState(data: []const Data, start: Data.ListIndex, end: Data.ListIndex) bool {
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .pseudo_class => {
                idx += 1;
                const pc = data[idx].pseudo_class_selector;
                switch (pc) {
                    .root, .scope, .host, .unrecognized, .hover, .active, .focus, .focus_within, .focus_visible => {},
                    .first_child, .last_child, .only_child, .first_of_type, .last_of_type, .only_of_type, .nth_child, .nth_last_child, .nth_of_type, .nth_last_of_type, .empty => {},
                    .link, .visited, .any_link, .enabled, .disabled, .checked, .lang, .target, .required, .optional, .read_only, .read_write, .placeholder_shown, .default, .indeterminate, .defined, .valid, .invalid, .in_range, .out_of_range, .internal_list_box, .dir_ltr, .dir_rtl => return true,
                }
                idx += pseudoClassPayload(pc);
            },
            .type, .id, .class, .pseudo_element => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            .has_anchor => {},
            inline .is, .where, .not, .has => |_, tag| {
                idx += 1;
                const list = nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| {
                    if (tag != .has) {
                        // The rightmost compound of a nested selector is this element's.
                        const inner_end = data[sel_idx].next_complex_selector - 1;
                        const inner_start = data[inner_end].trailing.compound_selector_start;
                        if (compoundTestsState(data, inner_start, inner_end)) return true;
                    }
                    sel_idx = data[sel_idx].next_complex_selector;
                }
                idx = sel_idx - 1;
            },
        }
    }
    return false;
}

/// What a set of selectors observes, for restyling only the elements a
/// document change can affect (a coarse form of Blink's RuleFeatureSet).
/// The element that changed is always restyled; these say how far beyond
/// it a change can reach.
pub const InvalidationFeatures = struct {
    /// Class, ID and attribute names that occur in a compound with a
    /// combinator to its right (directly or in a nested selector list), and
    /// what those combinators reach (`Reach`): changing one on an element can
    /// change whether its descendants, its following siblings or their
    /// descendants match. A name in a subject compound only is not here: the
    /// element that changed is restyled anyway.
    /// `lang` and `disabled` are here when `:lang()` or `:disabled` /
    /// `:enabled` are used: those match on an ancestor's attribute.
    classes: std.AutoHashMapUnmanaged(ClassName, Reach) = .empty,
    ids: std.AutoHashMapUnmanaged(IdName, Reach) = .empty,
    attributes: std.AutoHashMapUnmanaged(AttributeName, Reach) = .empty,
    /// For the names above whose reach goes down (`Reach.descendants` or
    /// `children`): the elements below that a change of the name can restyle
    /// (`Targets`). A name missing here with such a reach reaches every one.
    class_targets: std.AutoHashMapUnmanaged(ClassName, Targets) = .empty,
    id_targets: std.AutoHashMapUnmanaged(IdName, Targets) = .empty,
    attribute_targets: std.AutoHashMapUnmanaged(AttributeName, Targets) = .empty,
    /// The attribute selectors with a value (`[a=v]`, `[a^=v]`, ...) in a compound
    /// with a combinator to its right, by attribute name (`AttributeCondition`):
    /// they reach anything only for a change that makes one hold where it did not,
    /// or not hold where it did (`attributes` has the ones without a value).
    attribute_conditions: std.AutoHashMapUnmanaged(AttributeName, std.ArrayListUnmanaged(AttributeCondition)) = .empty,
    /// A pseudo-class that depends on an element's siblings or children
    /// (:first-child, :nth-*(), :empty, ...) in some selector.
    structural: bool = false,
    /// :has() in some selector: a change can restyle ancestors and earlier
    /// siblings (`has_anchors`).
    has: bool = false,
    /// The compounds with a state pseudo-class — a user-action one (`:hover`),
    /// one of a control's state (`:checked`) or one read from attributes other
    /// than by an attribute selector (`:required`, `:link`) — and a combinator
    /// to their right (`.menu:hover .item`, `.peer:checked ~ .label`): a state
    /// or attribute change on an element can restyle more than the element
    /// through such a pseudo-class only when the element may match such a
    /// compound (`Anchor`).
    state_anchors: std.ArrayListUnmanaged(Anchor) = .empty,
    /// The compounds with a structural pseudo-class: when a parent's children
    /// come or go (or its text, for `:empty`), the parent and its other
    /// children match differently only where they may match such a compound,
    /// and from them what its combinators reach.
    structural_anchors: std.ArrayListUnmanaged(Anchor) = .empty,
    /// The compounds right of a `+` or `~`: when a parent's children come or
    /// go, a later child matches differently through a sibling combinator only
    /// where it may match such a compound.
    sibling_anchors: std.ArrayListUnmanaged(Anchor) = .empty,
    /// The compounds with `:has()` (Selectors 4 §17.2): `HasAnchor`.
    has_anchors: std.ArrayListUnmanaged(HasAnchor) = .empty,

    pub fn deinit(f: *InvalidationFeatures, allocator: Allocator) void {
        inline for (.{ &f.class_targets, &f.id_targets, &f.attribute_targets }) |map| {
            var it = map.valueIterator();
            while (it.next()) |t| t.deinit(allocator);
            map.deinit(allocator);
        }
        {
            var it = f.attribute_conditions.valueIterator();
            while (it.next()) |list| {
                for (list.items) |*cond| cond.targets.deinit(allocator);
                list.deinit(allocator);
            }
            f.attribute_conditions.deinit(allocator);
        }
        f.classes.deinit(allocator);
        f.ids.deinit(allocator);
        f.attributes.deinit(allocator);
        inline for (.{ &f.state_anchors, &f.structural_anchors, &f.sibling_anchors }) |list| {
            for (list.items) |*a| a.deinit(allocator);
            list.deinit(allocator);
        }
        for (f.has_anchors.items) |*a| a.deinit(allocator);
        f.has_anchors.deinit(allocator);
    }

    /// A compound with `:has()`. An element matches `:has()` by what is below
    /// it or after it, so a change somewhere can change the match of the
    /// elements an argument is relative to: the ancestors of the change and,
    /// when an argument starts at a sibling (`sibling_argument`), the earlier
    /// siblings of the change and of its ancestors. Of those, only an element
    /// that may match the compound (`anchor`) can match differently, only when
    /// the change concerns one of the compound's arguments (the `...Concerns`
    /// functions), and from it what the compound's combinators reach.
    ///
    /// A complex selector inside an argument — `:has(:is(.a .b))` — is also
    /// matched by elements outside the anchor (`.a` above it); a change to
    /// those reaches the anchor as with any selector with a combinator
    /// (`classes`, `ids`, `attributes`, and the state, structural and sibling anchors).
    pub const HasAnchor = struct {
        anchor: Anchor,
        /// Every compound of the arguments, those of nested lists too.
        arguments: []Argument = &.{},
        /// Some argument has a `+` or `~` of its own (`:has(+ .a)`, `:has(~ .a .b)`,
        /// also `:has(.a + .b)`: not told apart).
        sibling_argument: bool = false,
        /// A structural pseudo-class or a sibling combinator somewhere in an
        /// argument: inserting, removing or reordering nodes, or changing text,
        /// can change the match though no element an argument names is involved.
        structural: bool = false,
        /// A pseudo-class in an argument that is neither structural nor a
        /// user-action one (`:checked`, `:disabled`, `:lang()`, ...): what such a
        /// match depends on (an ancestor's attribute, a control's value) is not
        /// followed, so every attribute or state change concerns the compound.
        other_state: bool = false,

        pub const Argument = struct {
            tests: Anchor,
            /// It tests an ID, a class or an attribute.
            by_attribute: bool,
            /// It has a user-action pseudo-class.
            user_action: bool,
        };

        fn deinit(a: *HasAnchor, allocator: Allocator) void {
            a.anchor.deinit(allocator);
            for (a.arguments) |*arg| arg.tests.deinit(allocator);
            allocator.free(a.arguments);
        }

        /// Whether a change of `node`'s attributes can change the compound's match:
        /// `node` as it is when asked — ask before and after the change.
        pub fn attributeConcerns(a: *const HasAnchor, env: *const Environment, node: NodeId) bool {
            if (a.other_state) return true;
            for (a.arguments) |*arg| if (arg.by_attribute and arg.tests.mayMatch(env, node)) return true;
            return false;
        }

        /// Whether a change of `node`'s user-action state can.
        pub fn stateConcerns(a: *const HasAnchor, env: *const Environment, node: NodeId) bool {
            if (a.other_state) return true;
            for (a.arguments) |*arg| if (arg.user_action and arg.tests.mayMatch(env, node)) return true;
            return false;
        }

        /// Whether the element `node` coming to or leaving a place in the tree can
        /// (`structural` aside): it may match a compound of an argument.
        pub fn names(a: *const HasAnchor, env: *const Environment, node: NodeId) bool {
            for (a.arguments) |*arg| if (arg.tests.mayMatch(env, node)) return true;
            return false;
        }
    };

    const HasBuilder = struct {
        arguments: std.ArrayListUnmanaged(HasAnchor.Argument) = .empty,
        sibling_argument: bool = false,
        structural: bool = false,
        other_state: bool = false,

        fn deinit(b: *HasBuilder, allocator: Allocator) void {
            for (b.arguments.items) |*arg| arg.tests.deinit(allocator);
            b.arguments.deinit(allocator);
        }

        /// The compounds of the complex selector at `complex_selector_index` of a
        /// `:has()` argument (`top`: the relative selector itself, not a selector
        /// nested in it).
        fn addComplex(b: *HasBuilder, allocator: Allocator, data: []const Data, complex_selector_index: Data.ListIndex, top: bool) Allocator.Error!void {
            const first_compound: Data.ListIndex = complex_selector_index + 1;
            const last_trailing = data[complex_selector_index].next_complex_selector - 1;
            var trailing_idx = last_trailing;
            while (true) {
                const start = data[trailing_idx].trailing.compound_selector_start;
                if (trailing_idx != last_trailing) switch (data[trailing_idx].trailing.combinator) {
                    .next_sibling, .subsequent_sibling => {
                        b.structural = true;
                        if (top) b.sibling_argument = true;
                    },
                    else => {},
                };
                try b.addCompound(allocator, data, start, trailing_idx);
                if (start <= first_compound) break;
                trailing_idx = start - 1;
            }
        }

        fn addCompound(b: *HasBuilder, allocator: Allocator, data: []const Data, start: Data.ListIndex, end: Data.ListIndex) Allocator.Error!void {
            // The `:has()` anchor itself (the left end of a relative selector).
            if (end == start + 1 and data[start].simple_selector_tag == .has_anchor) return;
            var user_action = false;
            var idx = start;
            while (idx < end) : (idx += 1) {
                switch (data[idx].simple_selector_tag) {
                    .pseudo_class => {
                        idx += 1;
                        const pc = data[idx].pseudo_class_selector;
                        switch (pc) {
                            .hover, .active, .focus, .focus_within, .focus_visible => user_action = true,
                            .first_child, .last_child, .only_child, .first_of_type, .last_of_type, .only_of_type, .nth_child, .nth_last_child, .nth_of_type, .nth_last_of_type, .empty => b.structural = true,
                            .root, .scope, .host, .unrecognized => {},
                            else => b.other_state = true,
                        }
                        idx += pseudoClassPayload(pc);
                    },
                    .type, .id, .class, .pseudo_element => idx += 1,
                    .attribute => |op_case| {
                        idx += 1;
                        if (op_case != null) idx += 1;
                    },
                    .has_anchor => {},
                    inline .is, .where, .not, .has => |_, tag| {
                        idx += 1;
                        const list = nestedList(data[idx], tag);
                        var sel_idx = list.start;
                        for (0..list.count) |_| {
                            try b.addComplex(allocator, data, sel_idx, false);
                            sel_idx = data[sel_idx].next_complex_selector;
                        }
                        idx = sel_idx - 1;
                    },
                }
            }
            var tests = try makeAnchor(allocator, data, null, start, end, .{}, null);
            errdefer tests.deinit(allocator);
            try b.arguments.append(allocator, .{
                .tests = tests,
                .by_attribute = tests.ids.len + tests.classes.len + tests.attributes.len != 0,
                .user_action = user_action,
            });
        }
    };

    

    /// A compound from which a change of match reaches other elements (one
    /// with a user-action pseudo-class and a combinator to its right, or one
    /// with `:has()`), reduced to the type, ID, class and attribute-presence
    /// tests it makes — its own and those of an `:is()` / `:where()` whose
    /// argument is one compound; every other simple selector (pseudo-classes,
    /// attribute values, other nested lists) is taken to match, so `mayMatch`
    /// never misses an element the compound matches in some state.
    pub const Anchor = struct {
        element_type: ?ElementType = null,
        ids: []IdName = &.{},
        classes: []ClassName = &.{},
        attributes: []AttributeName = &.{},
        /// What its combinators reach from a matching element (`Reach`).
        descendants: bool,
        children: u8,
        siblings: bool,
        sibling_descendants: bool,
        /// The compound holds `:host`: only a shadow host matches it (CSS
        /// Scoping 1 §3.1). Without it a rule like `:host(:hover) .x` made every
        /// element of the document an anchor that reaches its subtree.
        host: bool = false,
        /// The key of the subject compound of the selector the compound is in
        /// (`Targets`): below an element matching the compound, only an element
        /// with that key can match the selector. Null: any element can (a subject
        /// that names nothing, or a compound nested right of a combinator).
        target: ?Targets.Key = null,

        fn deinit(a: *Anchor, allocator: Allocator) void {
            allocator.free(a.ids);
            allocator.free(a.classes);
            allocator.free(a.attributes);
        }

        pub fn reach(a: *const Anchor) Reach {
            return .{ .descendants = a.descendants, .children = a.children, .siblings = a.siblings, .sibling_descendants = a.sibling_descendants };
        }

        pub fn mayMatch(a: *const Anchor, env: *const Environment, node: NodeId) bool {
            if (a.host and env.nodeHostScope(node) == 0) return false;
            if (a.element_type) |t| if (!matchTypeSelector(t, env.getNodeProperty(.type, node))) return false;
            for (a.ids) |id| if (!env.nodeHasId(node, id)) return false;
            for (a.classes) |class| if (!env.nodeHasClass(node, class)) return false;
            for (a.attributes) |name| if (!env.nodeHasAttribute(node, name)) return false;
            return true;
        }
    };

    const AnchorTests = struct {
        element_type: ?ElementType = null,
        ids: std.ArrayListUnmanaged(IdName) = .empty,
        classes: std.ArrayListUnmanaged(ClassName) = .empty,
        attributes: std.ArrayListUnmanaged(AttributeName) = .empty,

        fn deinit(t: *AnchorTests, allocator: Allocator) void {
            t.ids.deinit(allocator);
            t.classes.deinit(allocator);
            t.attributes.deinit(allocator);
        }

        /// The tests every element matching the compound `data[start..end]` passes.
        fn collect(t: *AnchorTests, allocator: Allocator, data: []const Data, start: Data.ListIndex, end: Data.ListIndex) Allocator.Error!void {
            var idx = start;
            while (idx < end) : (idx += 1) {
                switch (data[idx].simple_selector_tag) {
                    .type => {
                        idx += 1;
                        if (t.element_type == null) t.element_type = data[idx].type_selector;
                    },
                    .id => {
                        idx += 1;
                        try t.ids.append(allocator, data[idx].id_selector);
                    },
                    .class => {
                        idx += 1;
                        try t.classes.append(allocator, data[idx].class_selector);
                    },
                    .attribute => |op_case| {
                        idx += 1;
                        try t.attributes.append(allocator, data[idx].attribute_selector.name);
                        if (op_case != null) idx += 1;
                    },
                    .pseudo_class => {
                        idx += 1;
                        idx += pseudoClassPayload(data[idx].pseudo_class_selector);
                    },
                    .pseudo_element => idx += 1,
                    .has_anchor => {},
                    inline .is, .where, .not, .has => |_, tag| {
                        idx += 1;
                        const list = nestedList(data[idx], tag);
                        // `:is(X)` / `:where(X)` with X one compound: the element matches X.
                        if ((tag == .is or tag == .where) and list.count == 1) {
                            const inner_end = data[list.start].next_complex_selector - 1;
                            const inner_start = data[inner_end].trailing.compound_selector_start;
                            if (inner_start <= list.start + 1) try t.collect(allocator, data, inner_start, inner_end);
                        }
                        idx = nestedListEnd(data, list) - 1;
                    },
                }
            }
        }
    };

    /// A compound, by its place in the selector data.
    const Range = struct { start: Data.ListIndex, end: Data.ListIndex };

    /// The anchor of the compound `data[start..end]`. `subject`: the compound whose
    /// argument lists this one is the rightmost compound of a selector in (`.a` for
    /// the `:last-child` of `.a:not(:last-child)`): both are compounds of one
    /// element, which passes the tests of both.
    fn makeAnchor(allocator: Allocator, data: []const Data, subject: ?Range, start: Data.ListIndex, end: Data.ListIndex, right: Right, key: ?Targets.Key) !Anchor {
        var tests: AnchorTests = .{};
        defer tests.deinit(allocator);
        if (subject) |outer| try tests.collect(allocator, data, outer.start, outer.end);
        try tests.collect(allocator, data, start, end);
        var anchor: Anchor = .{ .element_type = tests.element_type, .descendants = right.descendants, .children = right.children, .siblings = right.siblings, .sibling_descendants = right.sibling_descendants, .target = key };
        anchor.host = compoundHasHost(data, start, end) or (if (subject) |outer| compoundHasHost(data, outer.start, outer.end) else false);
        anchor.ids = try tests.ids.toOwnedSlice(allocator);
        errdefer allocator.free(anchor.ids);
        anchor.classes = try tests.classes.toOwnedSlice(allocator);
        errdefer allocator.free(anchor.classes);
        anchor.attributes = try tests.attributes.toOwnedSlice(allocator);
        return anchor;
    }

    fn addAnchor(list: *std.ArrayListUnmanaged(Anchor), allocator: Allocator, data: []const Data, subject: ?Range, start: Data.ListIndex, end: Data.ListIndex, right: Right, key: ?Targets.Key) !void {
        var anchor = try makeAnchor(allocator, data, subject, start, end, right, key);
        errdefer anchor.deinit(allocator);
        try list.append(allocator, anchor);
    }

    /// Add what the complex selector at `complex_selector_index` observes.
    pub fn addSelector(f: *InvalidationFeatures, allocator: Allocator, env: *Environment, data: []const Data, complex_selector_index: Data.ListIndex) anyerror!void {
        try f.addComplex(allocator, env, data, complex_selector_index, .{}, null, null);
    }

    /// The combinators to the right of a compound (in its complex selector,
    /// and in the selectors whose argument lists it is nested in): what a
    /// change of an element matching the compound reaches — its descendants,
    /// its following siblings, those siblings' descendants.
    /// What the combinators right of a compound reach from an element matching it:
    /// the elements that the compounds further right can be of.
    pub const Reach = struct {
        /// Every descendant (a descendant combinator to the right before any
        /// sibling one, or a child combinator with such a reach behind it).
        descendants: bool = false,
        /// The descendants down to this many levels (only child combinators to
        /// the right: `a > b > c` reaches two levels from `a`); 0 with `descendants`.
        children: u8 = 0,
        /// The following siblings (`+` or `~` to the right).
        siblings: bool = false,
        /// And the following siblings' descendants (a descendant or child
        /// combinator right of the sibling one).
        sibling_descendants: bool = false,

        pub fn any(r: Reach) bool {
            return r.descendants or r.siblings or r.children != 0;
        }

        pub fn merge(a: Reach, b: Reach) Reach {
            const descendants = a.descendants or b.descendants;
            return .{
                .descendants = descendants,
                .children = if (descendants) 0 else @max(a.children, b.children),
                .siblings = a.siblings or b.siblings,
                .sibling_descendants = a.sibling_descendants or b.sibling_descendants,
            };
        }

        /// The reach of the compound left of `combinator`, where `right` is the
        /// reach of the compound right of it. What is right of a descendant or
        /// child combinator lies in the left element's subtree — also the
        /// siblings a later combinator reaches, which are children of the same
        /// parent; what is right of a sibling combinator lies in the subtrees of
        /// the left element's following siblings, none of it in its own.
        fn leftOf(right: Reach, combinator: Combinator) Reach {
            return switch (combinator) {
                .next_sibling, .subsequent_sibling => .{
                    .siblings = true,
                    .sibling_descendants = right.sibling_descendants or right.descendants or right.children != 0,
                },
                .child => if (right.descendants or right.sibling_descendants or right.children == std.math.maxInt(u8))
                    .{ .descendants = true }
                else
                    .{ .children = right.children + 1 },
                else => .{ .descendants = true },
            };
        }
    };
    const Right = Reach;

    /// What the selectors a name is left of can restyle below an element whose
    /// name changed: the subjects of those selectors, each known by one name of
    /// its compound that every element it matches has — an ID, a class, an
    /// attribute or a type, in that order (the compound matches only elements with
    /// all its simple selectors). A descendant that has none of `keys` matches
    /// none of the selectors before or after the change. `whole` when some such
    /// compound has none (`*`, pseudo-classes only), or the selector is nested in
    /// another one's argument right of a combinator: then every element below.
    /// (Blink's descendant invalidation sets; an implementation choice, measured on
    /// vuetifyjs.com: a class change reached 1873 elements through
    /// `[class^=rounded-].v-field--variant-outlined .v-field__outline__start`.)
    pub const Targets = struct {
        whole: bool = false,
        keys: std.ArrayListUnmanaged(Key) = .empty,

        pub const Key = union(enum) { id: IdName, class: ClassName, attribute: AttributeName, type: TypeName };
        /// Past this many keys a walk that tests each is no cheaper than taking
        /// every element.
        const max_keys = 32;

        pub fn deinit(t: *Targets, allocator: Allocator) void {
            t.keys.deinit(allocator);
        }

        fn add(t: *Targets, allocator: Allocator, key: ?Key) !void {
            if (t.whole) return;
            const k = key orelse return t.setWhole(allocator);
            for (t.keys.items) |x| if (std.meta.eql(x, k)) return;
            if (t.keys.items.len >= max_keys) return t.setWhole(allocator);
            try t.keys.append(allocator, k);
        }

        fn setWhole(t: *Targets, allocator: Allocator) void {
            t.whole = true;
            t.keys.clearAndFree(allocator);
        }
    };

    /// The key of the compound [start, end) (`Targets`), or null when it names no
    /// ID, class, attribute or type.
    fn compoundKey(env: *Environment, data: []const Data, start: Data.ListIndex, end: Data.ListIndex) !?Targets.Key {
        var class: ?ClassName = null;
        var attribute: ?AttributeName = null;
        var type_name: ?TypeName = null;
        var idx = start;
        while (idx < end) : (idx += 1) {
            switch (data[idx].simple_selector_tag) {
                .id => return .{ .id = data[idx + 1].id_selector },
                .class => {
                    idx += 1;
                    if (class == null) class = data[idx].class_selector;
                },
                .attribute => |op_case| {
                    idx += 1;
                    const a = data[idx].attribute_selector;
                    // `[class~=name]` is `.name`.
                    if (op_case) |oc| if (oc.operator == .list_contains and a.namespace == .none and
                        a.name == try env.addAttributeNameFromString("class") and oc.case != .ignore_case)
                    {
                        if (class == null) {
                            const value = try env.getAttributeValueString(env.allocator, data[idx + 1].attribute_selector_value, .sensitive);
                            defer env.allocator.free(value);
                            class = try env.addClassNameFromString(value);
                        }
                    };
                    if (attribute == null) attribute = a.name;
                    if (op_case != null) idx += 1;
                },
                .type => {
                    idx += 1;
                    const t = data[idx].type_selector.name;
                    if (t != .any and t != .anonymous and type_name == null) type_name = t;
                },
                .pseudo_class => {
                    idx += 1;
                    idx += pseudoClassPayload(data[idx].pseudo_class_selector);
                },
                .pseudo_element => idx += 1,
                .has_anchor => {},
                inline .is, .where, .not, .has => |_, tag| {
                    idx += 1;
                    const list = nestedList(data[idx], tag);
                    var sel_idx = list.start;
                    for (0..list.count) |_| sel_idx = data[sel_idx].next_complex_selector;
                    idx = sel_idx - 1;
                },
            }
        }
        if (class) |c| return .{ .class = c };
        if (attribute) |a| return .{ .attribute = a };
        if (type_name) |t| return .{ .type = t };
        return null;
    }

    /// An attribute selector with a value, and what changing whether an element
    /// matches it reaches (`Reach`, `Targets`). Each simple selector of a compound
    /// has its own entry (a class in `classes`, ...): a change that leaves this
    /// one's match as it was changes the compound's match only through another.
    pub const AttributeCondition = struct {
        attribute: Environment.ElementAttribute,
        operator_case: Data.AttributeOperatorCase,
        value: AttributeValue,
        reach: Reach = .{},
        targets: Targets = .{},

        /// Whether an element with `attrs` matches it (Selectors 4 §6.1, §6.2,
        /// §6.4: as `Matcher.matchAttributeOperator`).
        pub fn holds(cond: *const AttributeCondition, env: *const Environment, allocator: Allocator, attrs: []const Environment.NodeAttribute) bool {
            const M = Matcher(EnvTree);
            const case = M.attributeCase(env, cond.attribute.name, cond.operator_case);
            const wanted = env.getAttributeValueString(allocator, cond.value, case) catch return true;
            defer allocator.free(wanted);
            for (attrs) |attr| {
                if (attr.name != cond.attribute.name or !Environment.attributeNamespaceMatches(attr.namespace, cond.attribute.namespace)) continue;
                const actual = env.getAttributeValueString(allocator, attr.value, case) catch return true;
                defer allocator.free(actual);
                const yes = if (cond.operator_case.operator == .equals) std.mem.eql(u8, actual, wanted) else M.operatorMatches(cond.operator_case.operator, actual, wanted);
                if (yes) return true;
            }
            return false;
        }
    };

    fn putCondition(f: *InvalidationFeatures, allocator: Allocator, attribute: Environment.ElementAttribute, oc: Data.AttributeOperatorCase, value: AttributeValue, right: Right, key: ?Targets.Key) !void {
        const gop = try f.attribute_conditions.getOrPut(allocator, attribute.name);
        if (!gop.found_existing) gop.value_ptr.* = .empty;
        const cond = for (gop.value_ptr.items) |*c| {
            if (std.meta.eql(c.attribute, attribute) and std.meta.eql(c.operator_case, oc) and c.value == value) break c;
        } else blk: {
            try gop.value_ptr.append(allocator, .{ .attribute = attribute, .operator_case = oc, .value = value, .reach = right });
            break :blk &gop.value_ptr.items[gop.value_ptr.items.len - 1];
        };
        cond.reach = cond.reach.merge(right);
        if (right.descendants or right.children != 0) try cond.targets.add(allocator, key);
    }

    fn putTargets(map: anytype, allocator: Allocator, name: anytype, key: ?Targets.Key) !void {
        const gop = try map.getOrPut(allocator, name);
        if (!gop.found_existing) gop.value_ptr.* = .{};
        try gop.value_ptr.add(allocator, key);
    }

    fn putReach(map: anytype, allocator: Allocator, key: anytype, right: Right) !void {
        const gop = try map.getOrPut(allocator, key);
        gop.value_ptr.* = if (gop.found_existing) gop.value_ptr.merge(right) else right;
    }

    fn addComplex(f: *InvalidationFeatures, allocator: Allocator, env: *Environment, data: []const Data, complex_selector_index: Data.ListIndex, outer_right: Right, subject: ?Range, outer_key: ?Targets.Key) anyerror!void {
        const first_compound: Data.ListIndex = complex_selector_index + 1;
        const last_trailing = data[complex_selector_index].next_complex_selector - 1;
        // The subject's key (`Targets`): of this selector's rightmost compound when
        // nothing is right of it. Nested in a compound right of which there is a
        // combinator, the key of the selector that compound is in (`outer_key`): an
        // element that does not match a complex selector's rightmost compound
        // matches the selector in no state of the document (Selectors 4 §4.1, §16:
        // a complex selector represents the elements its last compound does, under
        // the conditions its combinators add), whatever is nested where.
        const key: ?Targets.Key = if (outer_right.any()) outer_key else try compoundKey(env, data, data[last_trailing].trailing.compound_selector_start, last_trailing);
        var trailing_idx = last_trailing;
        var right = outer_right;
        while (true) {
            const start = data[trailing_idx].trailing.compound_selector_start;
            if (trailing_idx != last_trailing) right = right.leftOf(data[trailing_idx].trailing.combinator);
            // The combinator to its left.
            const after_sibling = start > first_compound and switch (data[start - 1].trailing.combinator) {
                .next_sibling, .subsequent_sibling => true,
                else => false,
            };
            try f.addCompound(allocator, env, data, start, trailing_idx, right, after_sibling, if (trailing_idx == last_trailing) subject else null, key);
            if (start <= first_compound) break;
            trailing_idx = start - 1;
        }
    }

    fn addCompound(f: *InvalidationFeatures, allocator: Allocator, env: *Environment, data: []const Data, start: Data.ListIndex, end: Data.ListIndex, right: Right, after_sibling: bool, subject: ?Range, key: ?Targets.Key) anyerror!void {
        const down = right.descendants or right.children != 0;
        if (right.any() and (compoundUserActionMask(data, start, end).any() or compoundTestsState(data, start, end))) {
            try addAnchor(&f.state_anchors, allocator, data, subject, start, end, right, key);
        }
        if (after_sibling) try addAnchor(&f.sibling_anchors, allocator, data, subject, start, end, right, key);
        var structural = false;
        var has: ?HasBuilder = null;
        defer if (has) |*b| b.deinit(allocator);
        var idx = start;
        while (idx < end) : (idx += 1) {
            switch (data[idx].simple_selector_tag) {
                .id => {
                    idx += 1;
                    if (right.any()) try putReach(&f.ids, allocator, data[idx].id_selector, right);
                    if (down) try putTargets(&f.id_targets, allocator, data[idx].id_selector, key);
                },
                .class => {
                    idx += 1;
                    if (right.any()) try putReach(&f.classes, allocator, data[idx].class_selector, right);
                    if (down) try putTargets(&f.class_targets, allocator, data[idx].class_selector, key);
                },
                .attribute => |op_case| {
                    idx += 1;
                    const attribute = data[idx].attribute_selector;
                    if (op_case != null) idx += 1;
                    if (!right.any()) continue;
                    // `[class~=name]` is `.name` (Tailwind's `[class~=not-prose] *`; unless the
                    // selector says `i`: `class` values compare case-sensitively, Selectors 4
                    // §6.4): a change of other classes does not concern it.
                    if (op_case) |oc| if (oc.operator == .list_contains and attribute.namespace == .none and
                        attribute.name == try env.addAttributeNameFromString("class") and oc.case != .ignore_case)
                    {
                        const value = try env.getAttributeValueString(allocator, data[idx].attribute_selector_value, .sensitive);
                        defer allocator.free(value);
                        const class = try env.addClassNameFromString(value);
                        try putReach(&f.classes, allocator, class, right);
                        if (down) try putTargets(&f.class_targets, allocator, class, key);
                        continue;
                    };
                    if (op_case) |oc| {
                        try f.putCondition(allocator, attribute, oc, data[idx].attribute_selector_value, right, key);
                        continue;
                    }
                    try putReach(&f.attributes, allocator, attribute.name, right);
                    if (down) try putTargets(&f.attribute_targets, allocator, attribute.name, key);
                },
                .pseudo_class => {
                    idx += 1;
                    const pc = data[idx].pseudo_class_selector;
                    switch (pc) {
                        .first_child, .last_child, .only_child, .first_of_type, .last_of_type, .only_of_type, .nth_child, .nth_last_child, .nth_of_type, .nth_last_of_type, .empty, .placeholder_shown => {
                            f.structural = true;
                            structural = true;
                        },
                        // An ancestor's attribute: its descendants match by it.
                        // (Every descendant: `Targets` whole.)
                        .lang => {
                            const name = try env.addAttributeNameFromString("lang");
                            try putReach(&f.attributes, allocator, name, right.merge(.{ .descendants = true }));
                            try putTargets(&f.attribute_targets, allocator, name, null);
                        },
                        .disabled, .enabled => {
                            const name = try env.addAttributeNameFromString("disabled");
                            try putReach(&f.attributes, allocator, name, right.merge(.{ .descendants = true }));
                            try putTargets(&f.attribute_targets, allocator, name, null);
                        },
                        // An ancestor's `dir` decides the directionality of its
                        // descendants; a `dir=auto` element's comes from its
                        // contents (children) and an input's `value` / `type`.
                        .dir_ltr, .dir_rtl => {
                            inline for (.{ "dir", "value", "type" }) |name| {
                                const attr = try env.addAttributeNameFromString(name);
                                try putReach(&f.attributes, allocator, attr, right.merge(.{ .descendants = true }));
                                try putTargets(&f.attribute_targets, allocator, attr, null);
                            }
                            f.structural = true;
                            structural = true;
                        },
                        // From the select's own attributes.
                        .internal_list_box => inline for (.{ "multiple", "size" }) |name| {
                            const attr = try env.addAttributeNameFromString(name);
                            try putReach(&f.attributes, allocator, attr, right);
                            if (down) try putTargets(&f.attribute_targets, allocator, attr, null);
                        },
                        else => {},
                    }
                    idx += pseudoClassPayload(pc);
                },
                .type, .pseudo_element => idx += 1,
                .has_anchor => {},
                inline .is, .where, .not, .has => |_, tag| {
                    idx += 1;
                    const list = nestedList(data[idx], tag);
                    var sel_idx = list.start;
                    if (tag == .has and has == null) has = .{};
                    for (0..list.count) |_| {
                        if (tag == .has) try has.?.addComplex(allocator, data, sel_idx, true);
                        // The rightmost compound of a selector in `:is()` / `:where()` / `:not()` is a
                        // compound of this element; an argument of `:has()` is of another.
                        const inner_subject: ?Range = if (tag == .has) null else (subject orelse Range{ .start = start, .end = end });
                        try f.addComplex(allocator, env, data, sel_idx, right, inner_subject, key);
                        sel_idx = data[sel_idx].next_complex_selector;
                    }
                    idx = sel_idx - 1;
                },
            }
        }
        if (structural) try addAnchor(&f.structural_anchors, allocator, data, subject, start, end, right, key);
        // One anchor per compound, however many `:has()` it holds.
        if (has) |*b| {
            f.has = true;
            var anchor: HasAnchor = .{
                .anchor = try makeAnchor(allocator, data, subject, start, end, right, key),
                .sibling_argument = b.sibling_argument,
                .structural = b.structural,
                .other_state = b.other_state,
            };
            errdefer anchor.deinit(allocator);
            anchor.arguments = try b.arguments.toOwnedSlice(allocator);
            try f.has_anchors.append(allocator, anchor);
        }
    }
};

/// Add every attribute name the complex selector tests (directly or in a
/// nested list) to `names`.
pub fn collectAttributeNames(data: []const Data, complex_selector_index: Data.ListIndex, names: *std.AutoHashMapUnmanaged(AttributeName, void), allocator: Allocator) Allocator.Error!void {
    const first_compound: Data.ListIndex = complex_selector_index + 1;
    var trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    while (true) {
        const start = data[trailing_idx].trailing.compound_selector_start;
        var idx = start;
        while (idx < trailing_idx) : (idx += 1) {
            switch (data[idx].simple_selector_tag) {
                .attribute => |op_case| {
                    idx += 1;
                    try names.put(allocator, data[idx].attribute_selector.name, {});
                    if (op_case != null) idx += 1;
                },
                .pseudo_class => {
                    idx += 1;
                    idx += pseudoClassPayload(data[idx].pseudo_class_selector);
                },
                .type, .id, .class, .pseudo_element => idx += 1,
                .has_anchor => {},
                inline .is, .where, .not, .has => |_, tag| {
                    idx += 1;
                    const list = nestedList(data[idx], tag);
                    var sel_idx = list.start;
                    for (0..list.count) |_| {
                        try collectAttributeNames(data, sel_idx, names, allocator);
                        sel_idx = data[sel_idx].next_complex_selector;
                    }
                    idx = sel_idx - 1;
                },
            }
        }
        if (start <= first_compound) break;
        trailing_idx = start - 1;
    }
}

/// True if any selector of the nested list uses a pseudo-class the matcher
/// cannot answer, directly or within its own nested lists.
pub fn listHasUnsupported(data: []const Data, list: Data.NestedSelectorList) bool {
    var sel_idx = list.start;
    for (0..list.count) |_| {
        const next = data[sel_idx].next_complex_selector;
        if (complexSelectorHasUnsupported(data, sel_idx)) return true;
        sel_idx = next;
    }
    return false;
}

/// True if the complex selector at `complex_selector_index` uses a
/// pseudo-class or pseudo-element the matcher cannot answer.
pub fn complexSelectorHasUnsupported(data: []const Data, complex_selector_index: Data.ListIndex) bool {
    var trailing_idx = data[complex_selector_index].next_complex_selector - 1;
    while (true) {
        const start = data[trailing_idx].trailing.compound_selector_start;
        var idx = start;
        while (idx < trailing_idx) : (idx += 1) {
            switch (data[idx].simple_selector_tag) {
                .pseudo_class => {
                    idx += 1;
                    const pc = data[idx].pseudo_class_selector;
                    if (pc == .unrecognized) return true;
                    idx += pseudoClassPayload(pc);
                },
                .pseudo_element => {
                    idx += 1;
                    if (data[idx].pseudo_element_selector == .unrecognized) return true;
                },
                .type, .id, .class => idx += 1,
                .attribute => |op_case| {
                    idx += 1;
                    if (op_case != null) idx += 1;
                },
                .has_anchor => {},
                inline .is, .where, .not, .has => |_, tag| {
                    idx += 1;
                    const list = nestedList(data[idx], tag);
                    if (listHasUnsupported(data, list)) return true;
                    idx = nestedListEnd(data, list) - 1;
                },
            }
        }
        if (start <= complex_selector_index + 1) return false;
        trailing_idx = start - 1;
    }
}

/// The nested selector list carried by the Data following an :is(), :where(),
/// :not() or :has() tag.
pub fn nestedList(payload: Data, comptime tag: std.meta.Tag(Data.SimpleSelectorTag)) Data.NestedSelectorList {
    return switch (tag) {
        .is => payload.is_selector_list,
        .where => payload.where_selector_list,
        .not => payload.not_selector_list,
        .has => payload.has_selector_list,
        else => @compileError("not a selector-list pseudo-class"),
    };
}

/// The index just past the last complex selector of a nested list.
pub fn nestedListEnd(data: []const Data, list: Data.NestedSelectorList) Data.ListIndex {
    var sel_idx = list.start;
    for (0..list.count) |_| sel_idx = data[sel_idx].next_complex_selector;
    return sel_idx;
}

/// Number of extra Data entries that follow a `pseudo_class_selector` of
/// this kind (its argument).
pub fn pseudoClassPayload(pseudo_class: PseudoClass) Data.ListIndex {
    return switch (pseudo_class) {
        .nth_child, .nth_last_child, .nth_of_type, .nth_last_of_type, .lang => 1,
        else => 0,
    };
}

pub const AttributeOperator = enum { equals, list_contains, equals_or_prefix_dash, starts_with, ends_with, contains };

pub const AttributeCase = enum { default, same_case, ignore_case };

/// Represents the specificity of a complex selector.
// TODO: Make this a normal struct
pub const Specificity = packed struct {
    a: u8 = 0,
    b: u8 = 0,
    c: u8 = 0,

    pub fn order(lhs: Specificity, rhs: Specificity) std.math.Order {
        return std.math.order(lhs.toInt(), rhs.toInt());
    }

    fn toInt(specificity: Specificity) u24 {
        // TODO: Figure out how to avoid this byte swapping
        return std.mem.nativeToBig(u24, @as(u24, @bitCast(specificity)));
    }
};

test "Specificity.order" {
    const Order = std.math.Order;
    const order = Specificity.order;
    const ex = std.testing.expectEqual;

    try ex(Order.lt, order(.{}, .{ .c = 1 }));
    try ex(Order.lt, order(.{}, .{ .b = 1 }));
    try ex(Order.lt, order(.{}, .{ .a = 1 }));

    try ex(Order.eq, order(.{ .a = 1 }, .{ .a = 1 }));
    try ex(Order.gt, order(.{ .a = 1, .b = 1 }, .{ .a = 1 }));
    try ex(Order.gt, order(.{ .a = 1, .c = 1 }, .{ .a = 1 }));
    try ex(Order.lt, order(.{ .a = 1, .c = 1 }, .{ .a = 1, .b = 1 }));

    try ex(Order.lt, order(.{}, .{ .a = 255, .b = 255, .c = 255 }));
}

/// Extract the pseudo-element (::before/::after) from the rightmost compound selector.
/// Returns null if no pseudo-element is present or if it's unrecognized.
/// The pseudo-element is encoded in the combinator field of the last trailing, set during parsing.
pub fn extractPseudoElement(data: []const Data, complex_selector_index: Data.ListIndex) ?PseudoElement {
    const last_trailing = data[complex_selector_index].next_complex_selector - 1;
    const trailing = data[last_trailing].trailing;
    return switch (trailing.combinator) {
        .end_before => .before,
        .end_after => .after,
        .end_marker => .marker,
        .end_placeholder => .placeholder,
        .end_slotted => .slotted,
        .end_none => null,
        // Older data or non-last trailing: no pseudo-element.
        else => null,
    };
}

/// Returns true if the given pseudo-class matches the element.
/// Used by both .pseudo_class and .not_pseudo_class matching.
/// HTML attributes whose values selectors match ASCII case-insensitively
/// (Selectors 4 §6.4 / HTML "case-sensitivity of selectors").
const case_insensitive_html_attributes = [_][]const u8{
    "accept",   "accept-charset", "align",  "alink",    "axis",      "bgcolor",    "charset",  "checked",
    "clear",    "codetype",       "color",  "compact",  "declare",   "defer",      "dir",      "direction",
    "disabled", "enctype",        "face",   "frame",    "hreflang",  "http-equiv", "lang",     "language",
    "link",     "media",          "method", "multiple", "nohref",    "noresize",   "noshade",  "nowrap",
    "readonly", "rel",            "rev",    "rules",    "scope",     "scrolling",  "selected", "shape",
    "target",   "text",           "type",   "valign",   "valuetype", "vlink",
};

fn isCaseInsensitiveHtmlAttribute(env: *const Environment, name: AttributeName) bool {
    if (name == .anonymous) return false;
    for (case_insensitive_html_attributes) |candidate| {
        var it = env.attribute_names.iterator(@intFromEnum(name));
        if (it.eql(candidate)) return true;
    }
    return false;
}

fn sameElementType(a: ElementType, b: ElementType) bool {
    return a.namespace == b.namespace and a.name == b.name;
}

/// The `input` types that take text (HTML §4.10.5): the ones whose controls
/// are `:read-write` unless readonly/disabled, and the ones that show a
/// placeholder.
pub fn isTextEntryInputType(type_value: []const u8) bool {
    const text_types = [_][]const u8{ "text", "search", "url", "tel", "email", "password", "date", "month", "week", "time", "datetime-local", "number" };
    for (text_types) |t| if (std.ascii.eqlIgnoreCase(type_value, t)) return true;
    return false;
}

/// Returns `true` if the complex selector matches `match_candidate`.
/// Asserts that `match_candidate` is an element node.
pub fn matchElement(
    data: []const Data,
    complex_selector_index: Data.ListIndex,
    env: *const Environment,
    match_candidate: NodeId,
    allocator: std.mem.Allocator,
) bool {
    return Matcher(EnvTree).matchElement(data, complex_selector_index, env, .{ .env = env }, match_candidate, allocator);
}

/// `matchElement` for a selector of a style sheet scoped to the tree scope
/// `scope` (`cascade.Source.scope`; `any_scope` = unscoped): the selector sees
/// only its own tree — the shadow host is the parent of the tree's top-level
/// elements, and the elements outside the tree have no parent.
pub fn matchElementInScope(
    data: []const Data,
    complex_selector_index: Data.ListIndex,
    env: *const Environment,
    match_candidate: NodeId,
    allocator: std.mem.Allocator,
    scope: u32,
) bool {
    return Matcher(EnvTree).matchElement(data, complex_selector_index, env, .{ .env = env, .scope_id = scope }, match_candidate, allocator);
}

pub const any_scope = std.math.maxInt(u32);

/// Whether the compound selector `data[start..end]` holds `:host` itself.
fn compoundHasHost(data: []const Data, start: Data.ListIndex, end: Data.ListIndex) bool {
    var idx = start;
    while (idx < end) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .pseudo_class => {
                idx += 1;
                const pc = data[idx].pseudo_class_selector;
                if (pc == .host) return true;
                idx += pseudoClassPayload(pc);
            },
            .type, .id, .class, .pseudo_element => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            inline .is, .where, .not => |_, tag| {
                idx += 1;
                const list = nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| sel_idx = data[sel_idx].next_complex_selector;
                idx = sel_idx - 1;
            },
            .has, .has_anchor => {
                if (data[idx].simple_selector_tag == .has) {
                    idx += 1;
                    idx = nestedListEnd(data, data[idx].has_selector_list) - 1;
                }
            },
        }
    }
    return false;
}

/// Whether `element` matches the argument of the `::slotted()` ending the
/// complex selector (the argument is evaluated on the slotted element alone,
/// in its own tree). False when the selector has no `::slotted()`.
pub fn matchSlottedArgument(
    data: []const Data,
    complex_selector_index: Data.ListIndex,
    env: *const Environment,
    element: NodeId,
    allocator: std.mem.Allocator,
) bool {
    const last_trailing = data[complex_selector_index].next_complex_selector - 1;
    var idx = data[last_trailing].trailing.compound_selector_start;
    while (idx < last_trailing) : (idx += 1) {
        switch (data[idx].simple_selector_tag) {
            .pseudo_element => {
                idx += 1;
                if (data[idx].pseudo_element_selector != .slotted) continue;
                const list = nestedList(data[idx + 2], .is);
                const tree: EnvTree = .{ .env = env };
                var sel_idx = list.start;
                for (0..list.count) |_| {
                    const next = data[sel_idx].next_complex_selector;
                    if (Matcher(EnvTree).matchComplexSelector(data, sel_idx + 1, next - 1, env, tree, element, allocator, null)) return true;
                    sel_idx = next;
                }
                return false;
            },
            .type, .id, .class => idx += 1,
            .attribute => |op_case| {
                idx += 1;
                if (op_case != null) idx += 1;
            },
            .pseudo_class => {
                idx += 1;
                idx += pseudoClassPayload(data[idx].pseudo_class_selector);
            },
            inline .is, .where, .not => |_, tag| {
                idx += 1;
                const list = nestedList(data[idx], tag);
                var sel_idx = list.start;
                for (0..list.count) |_| sel_idx = data[sel_idx].next_complex_selector;
                idx = sel_idx - 1;
            },
            .has, .has_anchor => {
                if (data[idx].simple_selector_tag == .has) {
                    idx += 1;
                    idx = nestedListEnd(data, data[idx].has_selector_list) - 1;
                }
            },
        }
    }
    return false;
}

/// The Environment's own retained document tree, as the matcher sees it:
/// what the cascade matches against.
pub const EnvTree = struct {
    env: *const Environment,
    /// The `:scope` element; null means the root element.
    scope: ?NodeId = null,
    /// The tree scope of the style sheet being matched (`any_scope`: none).
    scope_id: u32 = any_scope,

    pub const Node = NodeId;

    /// `:host`: the shadow host of this selector's tree scope.
    pub fn matchesHost(t: EnvTree, n: NodeId) bool {
        // The document tree (scope 0) has no host: `nodeHostScope` is 0 for every
        // element that hosts nothing.
        return t.scope_id != any_scope and t.scope_id != 0 and t.env.nodeHostScope(n) == t.scope_id;
    }

    pub fn isElement(t: EnvTree, n: NodeId) bool {
        return t.env.getNodeProperty(.category, n) == .element;
    }
    pub fn parent(t: EnvTree, n: NodeId) ?NodeId {
        const p = t.env.selectorRelative(n, .parent);
        if (t.scope_id == any_scope) return p;
        // A scoped selector sees its tree only: the host above the top-level
        // elements, nothing above the host or beside the tree.
        if (t.env.nodeScope(n) != t.scope_id) return null;
        return p orelse t.env.scopeHost(t.scope_id);
    }
    pub fn previousSibling(t: EnvTree, n: NodeId) ?NodeId {
        return t.env.selectorRelative(n, .previous_sibling);
    }
    pub fn nextSibling(t: EnvTree, n: NodeId) ?NodeId {
        return t.env.selectorRelative(n, .next_sibling);
    }
    pub fn firstChild(t: EnvTree, n: NodeId) ?NodeId {
        return t.env.selectorRelative(n, .first_child);
    }
    pub fn isRoot(t: EnvTree, n: NodeId) bool {
        return t.env.root_node != null and std.meta.eql(n, t.env.root_node.?);
    }
    pub fn scopeNode(t: EnvTree) ?NodeId {
        return t.scope;
    }
    pub fn typeMatches(t: EnvTree, n: NodeId, selector_type: ElementType) bool {
        return matchTypeSelector(selector_type, t.env.getNodeProperty(.type, n));
    }
    pub fn sameType(t: EnvTree, a: NodeId, b: NodeId) bool {
        return sameElementType(t.env.getNodeProperty(.type, a), t.env.getNodeProperty(.type, b));
    }
    pub fn hasId(t: EnvTree, n: NodeId, id: IdName) bool {
        return t.env.nodeHasId(n, id);
    }
    pub fn hasClass(t: EnvTree, n: NodeId, class_name: ClassName) bool {
        return t.env.nodeHasClass(n, class_name);
    }
    pub fn hasAttribute(t: EnvTree, n: NodeId, sel: Environment.ElementAttribute) bool {
        return t.env.nodeAttributeMatching(n, sel, 0) != null;
    }
    pub fn hasAttributeByName(t: EnvTree, n: NodeId, name: []const u8) bool {
        return t.env.nodeHasAttributeByName(n, name);
    }
    pub fn attributeEquals(t: EnvTree, n: NodeId, sel: Environment.ElementAttribute, value: AttributeValue, case: Utf8StringInterner.Case) bool {
        var nth: usize = 0;
        while (t.env.nodeAttributeMatching(n, sel, nth)) |node_value| : (nth += 1) {
            if (t.env.eqlAttributeValues(case, node_value, value)) return true;
        }
        return false;
    }
    pub fn attributeString(t: EnvTree, allocator: Allocator, n: NodeId, sel: Environment.ElementAttribute, nth: usize, case: Utf8StringInterner.Case) Allocator.Error!?[]u8 {
        const node_value = t.env.nodeAttributeMatching(n, sel, nth) orelse return null;
        return try t.env.getAttributeValueString(allocator, node_value, case);
    }
    pub fn attributeStringByName(t: EnvTree, allocator: Allocator, n: NodeId, name: []const u8, case: Utf8StringInterner.Case) Allocator.Error!?[]u8 {
        const node_value = t.env.nodeAttributeValueByName(n, name) orelse return null;
        return try t.env.getAttributeValueString(allocator, node_value, case);
    }
    pub fn tagEql(t: EnvTree, n: NodeId, tag: []const u8) bool {
        return t.env.nodeTagEql(n, tag);
    }
    pub fn hasText(t: EnvTree, n: NodeId) bool {
        return switch (t.env.getNodeProperty(.category, n)) {
            .element => false,
            .text => t.env.getText(t.env.getNodeProperty(.text, n)).len > 0,
        };
    }
    pub fn state(t: EnvTree, n: NodeId, s: Environment.ElementState) bool {
        return t.env.nodeState(n, s);
    }
};

/// Selectors 4 matching over any document tree. `EnvTree` is the reference
/// implementation of the interface a tree provides: `Node`; `isElement`,
/// `parent`, `previousSibling`, `nextSibling`, `firstChild`, `isRoot`,
/// `scopeNode`, `typeMatches`, `sameType`, `hasId`, `hasClass`,
/// `hasAttribute`, `hasAttributeByName`, `attributeEquals`,
/// `attributeString`, `attributeStringByName`, `tagEql`,
/// `hasText`, `state`. Selector names come from `env`'s interners, so a host
/// tree compares its own strings against them. An attribute selector names
/// its attribute by namespace and local name (`Environment.ElementAttribute`;
/// Selectors 4 §6.4): `*|attr` can name several attributes of one element,
/// so `attributeEquals` is "any of them equals" and `attributeString` takes
/// which (`nth`, null past the last). The `ByName` forms read an attribute
/// in no namespace.
pub fn Matcher(comptime Tree: type) type {
    return struct {
        const Node = Tree.Node;

        fn eql(a: Node, b: Node) bool {
            return std.meta.eql(a, b);
        }

        /// Returns `true` if the complex selector matches `match_candidate`.
        /// Asserts that `match_candidate` is an element node.
        pub fn matchElement(
            data: []const Data,
            complex_selector_index: Data.ListIndex,
            env: *const Environment,
            tree: Tree,
            match_candidate: Node,
            allocator: Allocator,
        ) bool {
            assert(tree.isElement(match_candidate));
            const last_trailing = data[complex_selector_index].next_complex_selector - 1;
            return matchComplexSelector(data, complex_selector_index + 1, last_trailing, env, tree, match_candidate, allocator, null);
        }

        /// Returns `true` if any complex selector in the list starting at
        /// `first_complex_selector_index` and ending at `end` matches.
        pub fn matchSelectorList(
            data: []const Data,
            first_complex_selector_index: Data.ListIndex,
            end: Data.ListIndex,
            env: *const Environment,
            tree: Tree,
            match_candidate: Node,
            allocator: Allocator,
        ) bool {
            var index = first_complex_selector_index;
            while (index < end) : (index = data[index].next_complex_selector) {
                if (@This().matchElement(data, index, env, tree, match_candidate, allocator)) return true;
            }
            return false;
        }

        fn matchComplexSelector(
            data: []const Data,
            first_compound: Data.ListIndex,
            last_trailing: Data.ListIndex,
            env: *const Environment,
            tree: Tree,
            match_candidate: Node,
            allocator: Allocator,
            /// The element a relative selector (a :has() argument) is
            /// anchored at; null for an absolute selector.
            has_anchor: ?Node,
        ) bool {
            const trailing = data[last_trailing].trailing;
            if (!matchCompoundSelector(data, trailing.compound_selector_start, last_trailing, env, tree, match_candidate, allocator, has_anchor)) return false;
            return matchLeftOfCompound(data, first_compound, trailing.compound_selector_start, env, tree, match_candidate, allocator, has_anchor);
        }

        /// Matches the part of a complex selector to the left of the compound selector
        /// starting at `compound_start`, given that compound already matched `anchor`.
        ///
        /// Selectors 4 §16 (combinators) describe a relationship between two elements;
        /// the descendant and subsequent-sibling combinators relate the anchor to ANY
        /// of several candidates, so a match of the left-hand compound against one
        /// candidate is not final: if the rest of the selector fails from there, the
        /// next candidate must be tried. `#a > div div > div` against the chain
        /// `#a > b > c > d > e` matches `e` only by anchoring the middle `div` at `b`,
        /// not at `c` (the nearest match) — committing to the nearest candidate is the
        /// classic bug Acid3 test 42 checks for.
        fn matchLeftOfCompound(
            data: []const Data,
            first_compound: Data.ListIndex,
            compound_start: Data.ListIndex,
            env: *const Environment,
            tree: Tree,
            anchor: Node,
            allocator: Allocator,
            has_anchor: ?Node,
        ) bool {
            if (compound_start == first_compound) return true;
            const trailing_index = compound_start - 1;
            const trailing = data[trailing_index].trailing;
            const left_start = trailing.compound_selector_start;
            switch (trailing.combinator) {
                .descendant => {
                    var element = tree.parent(anchor);
                    while (element) |e| : (element = tree.parent(e)) {
                        if (!tree.isElement(e)) break;
                        if (!ancestorCompoundApplies(data, left_start, trailing_index, tree, e)) continue;
                        if (matchCompoundSelector(data, left_start, trailing_index, env, tree, e, allocator, has_anchor) and
                            matchLeftOfCompound(data, first_compound, left_start, env, tree, e, allocator, has_anchor)) return true;
                    }
                    return false;
                },
                .child => {
                    const parent = tree.parent(anchor) orelse return false;
                    if (!tree.isElement(parent)) return false;
                    if (!ancestorCompoundApplies(data, left_start, trailing_index, tree, parent)) return false;
                    if (!matchCompoundSelector(data, left_start, trailing_index, env, tree, parent, allocator, has_anchor)) return false;
                    return matchLeftOfCompound(data, first_compound, left_start, env, tree, parent, allocator, has_anchor);
                },
                .subsequent_sibling => {
                    var element = tree.previousSibling(anchor);
                    while (element) |e| : (element = tree.previousSibling(e)) {
                        if (!tree.isElement(e)) continue;
                        if (matchCompoundSelector(data, left_start, trailing_index, env, tree, e, allocator, has_anchor) and
                            matchLeftOfCompound(data, first_compound, left_start, env, tree, e, allocator, has_anchor)) return true;
                    }
                    return false;
                },
                .next_sibling => {
                    var element = tree.previousSibling(anchor);
                    const sibling = while (element) |e| : (element = tree.previousSibling(e)) {
                        if (tree.isElement(e)) break e;
                    } else return false;
                    if (!matchCompoundSelector(data, left_start, trailing_index, env, tree, sibling, allocator, has_anchor)) return false;
                    return matchLeftOfCompound(data, first_compound, left_start, env, tree, sibling, allocator, has_anchor);
                },
                // Selectors 4 §16.4: the column combinator relates cells to
                // columns; no browser implements it, and neither does this.
                .column => return false,
                // end_* values only appear in the last trailing and are never reached here.
                .end_none, .end_before, .end_after, .end_marker, .end_placeholder, .end_slotted => unreachable,
            }
        }

        /// CSS Scoping 1 §3.1: inside a shadow tree the shadow host is visible
        /// to a compound only through `:host`; any other compound cannot be
        /// anchored at it.
        fn ancestorCompoundApplies(data: []const Data, start: Data.ListIndex, end: Data.ListIndex, tree: Tree, element: Node) bool {
            if (!@hasDecl(Tree, "matchesHost")) return true;
            if (!tree.matchesHost(element)) return true;
            return compoundHasHost(data, start, end);
        }

        /// Case for comparing a selector's attribute value with an element's
        /// (Selectors 4 §6.4): sensitive unless the selector says `i`, or the
        /// attribute is one HTML defines as ASCII case-insensitive.
        fn attributeCase(env: *const Environment, name: AttributeName, oc: Data.AttributeOperatorCase) Utf8StringInterner.Case {
            return switch (oc.case) {
                .default => if (isCaseInsensitiveHtmlAttribute(env, name)) .insensitive else .sensitive,
                .same_case => .sensitive,
                .ignore_case => .insensitive,
            };
        }

        fn matchAttributeOperator(
            env: *const Environment,
            tree: Tree,
            element: Node,
            sel: Environment.ElementAttribute,
            oc: Data.AttributeOperatorCase,
            selector_value: AttributeValue,
            allocator: Allocator,
        ) bool {
            const name = sel.name;
            const case = attributeCase(env, name, oc);
            if (oc.operator == .equals) return tree.attributeEquals(element, sel, selector_value, case);
            const selector_str = env.getAttributeValueString(allocator, selector_value, case) catch return false;
            defer allocator.free(selector_str);
            var nth: usize = 0;
            while (true) : (nth += 1) {
                const node_str = (tree.attributeString(allocator, element, sel, nth, case) catch return false) orelse return false;
                defer allocator.free(node_str);
                if (operatorMatches(oc.operator, node_str, selector_str)) return true;
            }
        }

        fn operatorMatches(operator: AttributeOperator, node_str: []const u8, selector_str: []const u8) bool {
            switch (operator) {
                .equals => unreachable,
                // [attr~=val]: val is one of the whitespace-separated words
                .list_contains => {
                    if (selector_str.len == 0) return false;
                    var it = std.mem.tokenizeAny(u8, node_str, " \t\n\r\x0c");
                    while (it.next()) |word| {
                        if (std.mem.eql(u8, word, selector_str)) return true;
                    }
                    return false;
                },
                // Selectors 4 §6.2: an empty value never matches the substring operators.
                .starts_with => return selector_str.len > 0 and std.mem.startsWith(u8, node_str, selector_str),
                .ends_with => return selector_str.len > 0 and std.mem.endsWith(u8, node_str, selector_str),
                .contains => return selector_str.len > 0 and std.mem.indexOf(u8, node_str, selector_str) != null,
                // [attr|=val]: val, or val followed by "-"
                .equals_or_prefix_dash => {
                    if (std.mem.eql(u8, node_str, selector_str)) return true;
                    return std.mem.startsWith(u8, node_str, selector_str) and
                        node_str.len > selector_str.len and node_str[selector_str.len] == '-';
                },
            }
        }

        fn matchCompoundSelector(
            data: []const Data,
            start: Data.ListIndex,
            end: Data.ListIndex,
            env: *const Environment,
            tree: Tree,
            element: Node,
            allocator: Allocator,
            has_anchor: ?Node,
        ) bool {
            var index = start;
            while (index < end) : (index += 1) {
                switch (data[index].simple_selector_tag) {
                    .type => {
                        index += 1;
                        if (!tree.typeMatches(element, data[index].type_selector)) return false;
                    },
                    .id => {
                        index += 1;
                        if (!tree.hasId(element, data[index].id_selector)) return false;
                    },
                    .class => {
                        index += 1;
                        if (!tree.hasClass(element, data[index].class_selector)) return false;
                    },
                    .attribute => |op_case| {
                        index += 1;
                        const attr_selector = data[index].attribute_selector;
                        if (op_case) |oc| {
                            index += 1;
                            const selector_value = data[index].attribute_selector_value;
                            if (!matchAttributeOperator(env, tree, element, attr_selector, oc, selector_value, allocator)) return false;
                        } else {
                            // [attr] — attribute just needs to exist
                            if (!tree.hasAttribute(element, attr_selector)) return false;
                        }
                    },
                    .pseudo_class => {
                        index += 1;
                        const pseudo_class = data[index].pseudo_class_selector;
                        const payload = if (pseudoClassPayload(pseudo_class) > 0) data[index + 1] else data[index];
                        index += pseudoClassPayload(pseudo_class);
                        if (!matchPseudoClass(pseudo_class, payload, element, env, tree, allocator)) return false;
                    },
                    .pseudo_element => {
                        index += 1;
                        const pseudo_element = data[index].pseudo_element_selector;
                        switch (pseudo_element) {
                            // Skip recognized pseudo-elements — the cascade handles them.
                            .before, .after, .marker, .placeholder => {},
                            // ::slotted(): skip its argument list too (an `:is` entry).
                            .slotted => {
                                index += 2; // the `.is` tag, then its list entry
                                const list = nestedList(data[index], .is);
                                var sel_idx = list.start;
                                for (0..list.count) |_| sel_idx = data[sel_idx].next_complex_selector;
                                index = sel_idx - 1;
                            },
                            .unrecognized => return false,
                        }
                    },
                    // :is() / :where() / :not(): the element matches (for :not, fails
                    // to match) any complex selector of the nested list (:is and
                    // :where differ only in specificity, which the parser handled).
                    // The nested selectors are absolute: no :has() anchor. Their
                    // data is stored inline after the list entry, chained through
                    // next_complex_selector.
                    inline .is, .where, .not => |_, tag| {
                        index += 1;
                        const list = nestedList(data[index], tag);
                        var matched = false;
                        var sel_idx = list.start;
                        for (0..list.count) |_| {
                            const next = data[sel_idx].next_complex_selector;
                            if (!matched and matchComplexSelector(data, sel_idx + 1, next - 1, env, tree, element, allocator, null)) matched = true;
                            sel_idx = next;
                        }
                        if (matched == (tag == .not)) return false;
                        index = sel_idx - 1; // -1 compensates for the while loop increment
                    },
                    .has => {
                        index += 1;
                        const list = data[index].has_selector_list;
                        if (!matchHas(data, list, env, tree, element, allocator)) return false;
                        index = nestedListEnd(data, list) - 1;
                    },
                    .has_anchor => {
                        const a = has_anchor orelse return false;
                        if (!eql(a, element)) return false;
                    },
                }
            }
            return true;
        }

        /// :has() (Selectors 4 §4.5): `subject` matches if some relative
        /// selector of the list, anchored at `subject`, matches an element.
        /// Candidates are the elements the leading combinator can reach —
        /// descendants for ` ` and `>`, following siblings for `+` and `~` —
        /// extended to their descendants when a later combinator descends,
        /// and narrowed to children (or siblings) when none does. Each is
        /// matched right to left as an ordinary complex selector whose first
        /// compound is the anchor.
        fn matchHas(
            data: []const Data,
            list: Data.NestedSelectorList,
            env: *const Environment,
            tree: Tree,
            subject: Node,
            allocator: Allocator,
        ) bool {
            var sel_idx = list.start;
            for (0..list.count) |_| {
                const next = data[sel_idx].next_complex_selector;
                const first_compound = sel_idx + 1;
                const last_trailing = next - 1;
                // The anchor compound is the single `has_anchor` tag; its trailing follows.
                const leading = data[first_compound + 1].trailing.combinator;
                var descends = false;
                var t = last_trailing;
                while (true) {
                    const start = data[t].trailing.compound_selector_start;
                    if (start <= first_compound + 2) break;
                    t = start - 1;
                    switch (data[t].trailing.combinator) {
                        .descendant, .child => descends = true,
                        else => {},
                    }
                }
                const Ctx = struct {
                    data: []const Data,
                    env: *const Environment,
                    tree: Tree,
                    subject: Node,
                    allocator: Allocator,
                    first_compound: Data.ListIndex,
                    last_trailing: Data.ListIndex,
                    fn test_(c: @This(), e: Node) bool {
                        if (!c.tree.isElement(e)) return false;
                        return matchComplexSelector(c.data, c.first_compound, c.last_trailing, c.env, c.tree, e, c.allocator, c.subject);
                    }
                    /// `root` and every element below it, in tree order.
                    fn testSubtree(c: @This(), root: Node) bool {
                        var cur: ?Node = root;
                        while (cur) |n| {
                            if (c.test_(n)) return true;
                            cur = c.nextInSubtree(n, root);
                        }
                        return false;
                    }
                    fn nextInSubtree(c: @This(), n: Node, root: Node) ?Node {
                        if (c.tree.firstChild(n)) |child| return child;
                        var cur = n;
                        while (!eql(cur, root)) {
                            if (c.tree.nextSibling(cur)) |sib| return sib;
                            cur = c.tree.parent(cur) orelse return null;
                        }
                        return null;
                    }
                };
                const ctx = Ctx{
                    .data = data,
                    .env = env,
                    .tree = tree,
                    .subject = subject,
                    .allocator = allocator,
                    .first_compound = first_compound,
                    .last_trailing = last_trailing,
                };
                const found = switch (leading) {
                    .descendant, .child => blk: {
                        var child = tree.firstChild(subject);
                        while (child) |ch| : (child = tree.nextSibling(ch)) {
                            if (leading == .child and !descends) {
                                if (ctx.test_(ch)) break :blk true;
                            } else if (tree.isElement(ch) and ctx.testSubtree(ch)) break :blk true;
                        }
                        break :blk false;
                    },
                    .next_sibling, .subsequent_sibling => blk: {
                        var sib = tree.nextSibling(subject);
                        while (sib) |sb| : (sib = tree.nextSibling(sb)) {
                            if (descends) {
                                if (tree.isElement(sb) and ctx.testSubtree(sb)) break :blk true;
                            } else if (ctx.test_(sb)) break :blk true;
                        }
                        break :blk false;
                    },
                    else => false,
                };
                if (found) return true;
                sel_idx = next;
            }
            return false;
        }

        /// 1-based position of `element` among its element siblings (Selectors 4 §14),
        /// counted from the start or the end, optionally only among siblings of the
        /// same type (the *-of-type family).
        fn siblingIndex(tree: Tree, element: Node, comptime of_type: bool, comptime from_end: bool) i32 {
            var index: i32 = 1;
            var sib = if (from_end) tree.nextSibling(element) else tree.previousSibling(element);
            while (sib) |s| : (sib = if (from_end) tree.nextSibling(s) else tree.previousSibling(s)) {
                if (!tree.isElement(s)) continue;
                if (of_type and !tree.sameType(element, s)) continue;
                index += 1;
            }
            return index;
        }

        /// Selectors 4 §14.3.1: no element children and no text children with any
        /// content (comments and processing instructions never enter the tree).
        fn isEmpty(tree: Tree, element: Node) bool {
            var child = tree.firstChild(element);
            while (child) |ch| : (child = tree.nextSibling(ch)) {
                if (tree.isElement(ch) or tree.hasText(ch)) return false;
            }
            return true;
        }

        /// Selectors 4 §8: the element's language is the nearest `lang` attribute on
        /// it or an ancestor; the range matches when it equals the language or is a
        /// dash-delimited prefix of it, ASCII case-insensitively (BCP 47 §2.1).
        fn matchLang(env: *const Environment, tree: Tree, element: Node, range: AttributeValue, allocator: Allocator) bool {
            const range_str = env.getAttributeValueString(allocator, range, .insensitive) catch return false;
            defer allocator.free(range_str);
            if (range_str.len == 0) return false;
            var e: ?Node = element;
            while (e) |node| : (e = tree.parent(node)) {
                if (!tree.isElement(node)) break;
                const lang = (tree.attributeStringByName(allocator, node, "lang", .insensitive) catch return false) orelse continue;
                defer allocator.free(lang);
                if (lang.len == 0) return false; // lang="" — the element has no language
                if (std.ascii.eqlIgnoreCase(lang, range_str)) return true;
                return lang.len > range_str.len and std.ascii.startsWithIgnoreCase(lang, range_str) and lang[range_str.len] == '-';
            }
            return false;
        }

        /// A `select` rendered as a list box (HTML §15.5.16): `multiple`, or a display
        /// size (§4.10.7: `size` by the rules for parsing non-negative integers)
        /// above 1.
        fn matchListBox(tree: Tree, element: Node, allocator: Allocator) bool {
            if (!tree.tagEql(element, "select")) return false;
            if (tree.hasAttributeByName(element, "multiple")) return true;
            const text = (tree.attributeStringByName(allocator, element, "size", .sensitive) catch return false) orelse return false;
            defer allocator.free(text);
            var i: usize = 0;
            while (i < text.len and std.mem.indexOfScalar(u8, " \t\n\r\x0c", text[i]) != null) : (i += 1) {}
            if (i < text.len and text[i] == '+') i += 1;
            var value: u32 = 0;
            while (i < text.len and std.ascii.isDigit(text[i])) : (i += 1) {
                if (value < 1_000_000) value = value * 10 + (text[i] - '0');
            }
            return value > 1;
        }

        fn inputType(tree: Tree, element: Node, allocator: Allocator) ?[]u8 {
            return (tree.attributeStringByName(allocator, element, "type", .insensitive) catch return null);
        }

        /// Selectors 4 §14.6.2: `:checked` matches checkbox and radio `input`s whose
        /// checkedness is true and `option`s whose selectedness is true. The states
        /// come from the host (`Environment.nodeState`); the `checked`/`selected`
        /// attributes are only their defaults.
        fn matchChecked(tree: Tree, element: Node, allocator: Allocator) bool {
            if (tree.tagEql(element, "option")) return tree.state(element, .selected);
            if (!tree.tagEql(element, "input")) return false;
            const type_str = inputType(tree, element, allocator) orelse return false;
            defer allocator.free(type_str);
            if (!std.ascii.eqlIgnoreCase(type_str, "checkbox") and !std.ascii.eqlIgnoreCase(type_str, "radio")) return false;
            return tree.state(element, .checked);
        }

        /// HTML §4.16.3 `:link`/`:any-link`: `a` and `area` elements with an `href`.
        fn isLink(tree: Tree, element: Node) bool {
            if (!tree.tagEql(element, "a") and !tree.tagEql(element, "area")) return false;
            return tree.hasAttributeByName(element, "href");
        }

        /// Form controls that are candidates for `:required`/`:optional`
        /// (HTML §4.16.3): input, select, textarea.
        fn isRequirable(tree: Tree, element: Node) bool {
            return tree.tagEql(element, "input") or tree.tagEql(element, "select") or tree.tagEql(element, "textarea");
        }

        /// HTML §4.16.3 `:read-write`: text-entry inputs and textareas that are
        /// neither readonly nor disabled, and editing hosts (contenteditable).
        fn isReadWrite(tree: Tree, element: Node, allocator: Allocator) bool {
            if (tree.tagEql(element, "input")) {
                const type_str = inputType(tree, element, allocator);
                defer if (type_str) |t| allocator.free(t);
                // A missing or unknown type is "text" (HTML §4.10.5.1.1).
                if (type_str != null and type_str.?.len > 0 and !isTextEntryInputType(type_str.?)) return false;
                return !tree.hasAttributeByName(element, "readonly") and !tree.state(element, .disabled);
            }
            if (tree.tagEql(element, "textarea")) {
                return !tree.hasAttributeByName(element, "readonly") and !tree.state(element, .disabled);
            }
            const ce = (tree.attributeStringByName(allocator, element, "contenteditable", .insensitive) catch return false) orelse return false;
            defer allocator.free(ce);
            return ce.len == 0 or std.mem.eql(u8, ce, "true") or std.mem.eql(u8, ce, "plaintext-only");
        }

        /// HTML §4.10.6 default button: the first submit button in tree order
        /// among the form's descendants.
        fn isDefaultButton(tree: Tree, element: Node, allocator: Allocator) bool {
            // Walk up to the form owner.
            var form: ?Node = tree.parent(element);
            while (form) |f| : (form = tree.parent(f)) {
                if (!tree.isElement(f)) return false;
                if (tree.tagEql(f, "form")) break;
            } else return false;
            // Depth-first over the form's descendants until the first submit button.
            var node: ?Node = tree.firstChild(form.?);
            while (node) |n| {
                if (tree.isElement(n) and isSubmitButton(tree, n, allocator)) return eql(n, element);
                if (tree.isElement(n)) {
                    if (tree.firstChild(n)) |c| {
                        node = c;
                        continue;
                    }
                }
                var cur = n;
                node = while (true) {
                    if (tree.nextSibling(cur)) |ns| break ns;
                    const p = tree.parent(cur) orelse break null;
                    if (eql(p, form.?)) break null;
                    cur = p;
                };
            }
            return false;
        }

        fn isSubmitButton(tree: Tree, element: Node, allocator: Allocator) bool {
            if (tree.tagEql(element, "button")) {
                const t = inputType(tree, element, allocator) orelse return true;
                defer allocator.free(t);
                return std.ascii.eqlIgnoreCase(t, "submit");
            }
            if (tree.tagEql(element, "input")) {
                const t = inputType(tree, element, allocator) orelse return false;
                defer allocator.free(t);
                return std.ascii.eqlIgnoreCase(t, "submit") or std.ascii.eqlIgnoreCase(t, "image");
            }
            return false;
        }

        /// `payload` is the Data following the `pseudo_class_selector`; only read for
        /// pseudo-classes with an argument (`pseudoClassPayload`).
        fn matchPseudoClass(pseudo_class: PseudoClass, payload: Data, element: Node, env: *const Environment, tree: Tree, allocator: Allocator) bool {
            switch (pseudo_class) {
                .root => return tree.isRoot(element),
                .host => return if (@hasDecl(Tree, "matchesHost")) tree.matchesHost(element) else false,
                // Selectors 4 §9.1: the scoping root, or the root element when
                // there is none.
                .scope => return if (tree.scopeNode()) |s| eql(s, element) else tree.isRoot(element),
                .first_child => return siblingIndex(tree, element, false, false) == 1,
                .last_child => return siblingIndex(tree, element, false, true) == 1,
                .only_child => return siblingIndex(tree, element, false, false) == 1 and siblingIndex(tree, element, false, true) == 1,
                .first_of_type => return siblingIndex(tree, element, true, false) == 1,
                .last_of_type => return siblingIndex(tree, element, true, true) == 1,
                .only_of_type => return siblingIndex(tree, element, true, false) == 1 and siblingIndex(tree, element, true, true) == 1,
                .nth_child => return payload.nth.matches(siblingIndex(tree, element, false, false)),
                .nth_last_child => return payload.nth.matches(siblingIndex(tree, element, false, true)),
                .nth_of_type => return payload.nth.matches(siblingIndex(tree, element, true, false)),
                .nth_last_of_type => return payload.nth.matches(siblingIndex(tree, element, true, true)),
                .lang => return matchLang(env, tree, element, payload.lang_value, allocator),
                .link, .any_link => return isLink(tree, element),
                // No history: nothing has been visited.
                .visited => return false,
                .hover => return tree.state(element, .hover),
                .active => return tree.state(element, .active),
                .focus => return tree.state(element, .focus),
                .focus_within => return tree.state(element, .focus_within),
                .focus_visible => return tree.state(element, .focus_visible),
                .target => return tree.state(element, .target),
                .enabled => {
                    if (!isFormElement(tree, element)) return false;
                    return !tree.state(element, .disabled);
                },
                .disabled => {
                    if (!isFormElement(tree, element)) return false;
                    return tree.state(element, .disabled);
                },
                .checked => return matchChecked(tree, element, allocator),
                .dir_rtl => return tree.state(element, .dir_rtl),
                .dir_ltr => return !tree.state(element, .dir_rtl),
                .indeterminate => return tree.state(element, .indeterminate),
                .valid => return tree.state(element, .valid),
                .invalid => return tree.state(element, .invalid),
                .in_range => return tree.state(element, .in_range),
                .out_of_range => return tree.state(element, .out_of_range),
                .placeholder_shown => {
                    if (!tree.tagEql(element, "input") and !tree.tagEql(element, "textarea")) return false;
                    return tree.state(element, .placeholder_shown);
                },
                .internal_list_box => return matchListBox(tree, element, allocator),
                .required => return isRequirable(tree, element) and tree.hasAttributeByName(element, "required"),
                .optional => return isRequirable(tree, element) and !tree.hasAttributeByName(element, "required"),
                .read_write => return isReadWrite(tree, element, allocator),
                .read_only => return !isReadWrite(tree, element, allocator),
                .default => {
                    if (tree.tagEql(element, "option")) return tree.hasAttributeByName(element, "selected");
                    if (tree.tagEql(element, "input")) {
                        const t = inputType(tree, element, allocator) orelse return false;
                        defer allocator.free(t);
                        if (std.ascii.eqlIgnoreCase(t, "checkbox") or std.ascii.eqlIgnoreCase(t, "radio")) {
                            return tree.hasAttributeByName(element, "checked");
                        }
                    }
                    return isSubmitButton(tree, element, allocator) and isDefaultButton(tree, element, allocator);
                },
                // HTML §4.16.3: custom element state "uncustomized" or "custom" —
                // the host's registry knows (`ElementState.defined`).
                .defined => return tree.state(element, .defined),
                .empty => return isEmpty(tree, element),
                .unrecognized => return false,
            }
        }

        /// Check if element is a form element (input, button, select, textarea, fieldset).
        /// Used by :enabled and :disabled pseudo-class matchers.
        fn isFormElement(tree: Tree, element: Node) bool {
            inline for (.{ "input", "button", "select", "textarea", "fieldset", "optgroup", "option" }) |tag| {
                if (tree.tagEql(element, tag)) return true;
            }
            return false;
        }
    };
}

pub fn matchTypeSelector(selector_type: ElementType, element_type: ElementType) bool {
    assert(element_type.namespace != .any);
    assert(element_type.name != .any);

    switch (selector_type.namespace) {
        .any => {},
        else => if (selector_type.namespace != element_type.namespace) return false,
    }

    switch (selector_type.name) {
        .any => {},
        .anonymous => return false,
        _ => if (selector_type.name != element_type.name) return false,
    }

    return true;
}

test "matching type selectors" {
    const some_namespace = @as(NamespaceId, @enumFromInt(24));
    const some_name = @as(TypeName, @enumFromInt(42));

    const e1 = ElementType{ .namespace = .none, .name = .anonymous };
    const e2 = ElementType{ .namespace = .none, .name = some_name };
    const e3 = ElementType{ .namespace = some_namespace, .name = .anonymous };
    const e4 = ElementType{ .namespace = some_namespace, .name = some_name };

    const expect = std.testing.expect;
    const matches = matchTypeSelector;

    try expect(matches(.{ .namespace = .any, .name = .any }, e1));
    try expect(matches(.{ .namespace = .any, .name = .any }, e2));
    try expect(matches(.{ .namespace = .any, .name = .any }, e3));
    try expect(matches(.{ .namespace = .any, .name = .any }, e4));

    try expect(!matches(.{ .namespace = .any, .name = .anonymous }, e1));
    try expect(!matches(.{ .namespace = .any, .name = .anonymous }, e2));
    try expect(!matches(.{ .namespace = .any, .name = .anonymous }, e3));
    try expect(!matches(.{ .namespace = .any, .name = .anonymous }, e4));

    try expect(!matches(.{ .namespace = some_namespace, .name = .any }, e1));
    try expect(!matches(.{ .namespace = some_namespace, .name = .any }, e2));
    try expect(matches(.{ .namespace = some_namespace, .name = .any }, e3));
    try expect(matches(.{ .namespace = some_namespace, .name = .any }, e4));

    try expect(!matches(.{ .namespace = .any, .name = some_name }, e1));
    try expect(matches(.{ .namespace = .any, .name = some_name }, e2));
    try expect(!matches(.{ .namespace = .any, .name = some_name }, e3));
    try expect(matches(.{ .namespace = .any, .name = some_name }, e4));

    try expect(!matches(.{ .namespace = some_namespace, .name = .anonymous }, e1));
    try expect(!matches(.{ .namespace = some_namespace, .name = .anonymous }, e2));
    try expect(!matches(.{ .namespace = some_namespace, .name = .anonymous }, e3));
    try expect(!matches(.{ .namespace = some_namespace, .name = .anonymous }, e4));

    try expect(!matches(.{ .namespace = some_namespace, .name = some_name }, e1));
    try expect(!matches(.{ .namespace = some_namespace, .name = some_name }, e2));
    try expect(!matches(.{ .namespace = some_namespace, .name = some_name }, e3));
    try expect(matches(.{ .namespace = some_namespace, .name = some_name }, e4));
}

test "complex selector matching" {
    const ns = struct {
        fn expectMatch(expected: bool, input: []const u8, env: *Environment, allocator: Allocator, target: Environment.NodeId) !void {
            const source_code = try zss.syntax.SourceCode.init(input);
            var ast, const component_list_index = blk: {
                var parser = zss.syntax.Parser.init(source_code, allocator);
                defer parser.deinit();
                break :blk try parser.parseListOfComponentValues(allocator);
            };
            defer ast.deinit(allocator);

            var parser = Parser.init(env, allocator, source_code, ast, &.{});
            defer parser.deinit();
            var data_list: std.ArrayList(Data) = .empty;
            defer data_list.deinit(allocator);
            try parser.parseComplexSelectorList(&data_list, allocator, component_list_index.children(ast));
            try std.testing.expectEqual(expected, matchElement(data_list.items, 0, env, target, allocator));
        }
    };

    const allocator = std.testing.allocator;

    const source_code = try zss.syntax.SourceCode.init(
        \\root #alice {
        \\  first {}
        \\  second {
        \\    grandchild {}
        \\  }
        \\  ""
        \\  third #bob {}
        \\}
    );
    var document = try zss.zml.parseAndCreateDocument(allocator, source_code);
    defer document.deinit(allocator);
    const env = &document.env;

    const nodes = blk: {
        const root = document.env.root_node.?;
        const first = root.firstChild(env).?;
        const second = first.nextSibling(env).?;
        const grandchild = second.firstChild(env).?;
        const third = second.nextSibling(env).?.nextSibling(env).?;
        break :blk .{ .root = root, .first = first, .second = second, .grandchild = grandchild, .third = third };
    };

    // zig fmt: off
    try ns.expectMatch(true , "root"                  , env, allocator, nodes.root      );
    try ns.expectMatch(true , ":root"                 , env, allocator, nodes.root      );
    try ns.expectMatch(true , "first"                 , env, allocator, nodes.first     );
    try ns.expectMatch(true , "root > first"          , env, allocator, nodes.first     );
    try ns.expectMatch(true , "root first"            , env, allocator, nodes.first     );
    try ns.expectMatch(true , "second"                , env, allocator, nodes.second    );
    try ns.expectMatch(true , "first + second"        , env, allocator, nodes.second    );
    try ns.expectMatch(true , "first ~ second"        , env, allocator, nodes.second    );
    try ns.expectMatch(true , "third"                 , env, allocator, nodes.third     );
    try ns.expectMatch(true , "second + third"        , env, allocator, nodes.third     );
    try ns.expectMatch(true , "second ~ third"        , env, allocator, nodes.third     );
    try ns.expectMatch(false, "first + third"         , env, allocator, nodes.third     );
    try ns.expectMatch(true , "first ~ third"         , env, allocator, nodes.third     );
    try ns.expectMatch(true , "grandchild"            , env, allocator, nodes.grandchild);
    try ns.expectMatch(true , "second > grandchild"   , env, allocator, nodes.grandchild);
    try ns.expectMatch(true , "second grandchild"     , env, allocator, nodes.grandchild);
    try ns.expectMatch(true , "root grandchild"       , env, allocator, nodes.grandchild);
    try ns.expectMatch(true , "root second grandchild", env, allocator, nodes.grandchild);
    try ns.expectMatch(false, "root > grandchild"     , env, allocator, nodes.grandchild);
    try ns.expectMatch(true , "#alice"                , env, allocator, nodes.root      );
    try ns.expectMatch(false, "#alice"                , env, allocator, nodes.third     );
    try ns.expectMatch(true , "#alice > #bob"         , env, allocator, nodes.third     );
    // zig fmt: on
}

// TODO: Make a fuzz test
