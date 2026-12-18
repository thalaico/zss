//! Creates and manages declaration blocks. A declaration block stores declared values
//! from a list of CSS declarations. Create a new block with `openBlock`. Then, add
//! declarations to the currently open block using `addValues` and `addAll`. Finish by
//! calling `closeBlock`.
//!
//! When adding declarations from a list to a declaration block, it is important to
//! add them in the *reverse* order that they appear in the list. The reason for this
//! design is because in CSS, later declarations overwrite previous ones. By adding
//! declarations in reverse order, it allows us to simply discard declarations that
//! would have been overwritten anyway. The end result is that declaration blocks
//! don't actually store declared values, but instead values that are, in a sense,
//! between declared values and cascaded values. We refer to these values as
//! "partially cascaded values".
//!
//! Each CSS declaration can be either important (if it ends in "!important"), or
//! normal. Important declarations within a declaration block will always have a
//! higher cascade order than normal declarations within the same block. Conceptually,
//! this splits each declaration block into two: one that only stores important
//! declarations, and one that only stores normal ones. It is useful to treat these as
//! separate entities. For this reason, there is an `importance` parameter in every
//! API that sets or retrieves values.
//!
//! This struct manages its own memory. When declarations are added, a full copy of
//! all the required memory is made. Once a block is closed, it is immutable, and
//! pointers to multi-valued data will never be invalidated.

const Declarations = @This();

const zss = @import("zss.zig");
const CssWideKeyword = zss.values.types.CssWideKeyword;

const groups = zss.values.groups;
const DeclaredValueTag = groups.DeclaredValueTag;
const MultiValue = groups.MultiValue;
const SingleValue = groups.SingleValue;

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ArenaAllocator = std.heap.ArenaAllocator;

headers: Headers = .{},
/// CSS Logical 1 §4 with CSS Cascade 5 §6.4 (logical property groups): the headers of
/// the flow-relative groups (`isFlowGroup`) of each block that declares a logical
/// property, as an element whose `direction` is `rtl` maps them — inline-start is
/// right there (`flipField`). `headers` map them as `ltr`. Physical declarations are
/// in both; the cascade takes these for an `rtl` element (`cascade.Storage.rtl_map`).
rtl_headers: Headers = .{},
meta: std.ArrayListUnmanaged(Meta) = .empty,
arena: ArenaAllocator.State = .{},
/// Custom properties per block. Each block can declare --name: value pairs.
custom_props_map: std.AutoHashMapUnmanaged(std.meta.Tag(Block), CustomPropsBlock) = .empty,
/// Declarations whose value contains var() per block (CSS Variables 1 §3:
/// parsed after substitution, at computed-value time).
pending_map: std.AutoHashMapUnmanaged(std.meta.Tag(Block), PendingBlock) = .empty,
current: struct {
    block: std.meta.Tag(Block) = 0,
    meta: Meta = undefined,
    /// Custom properties being added to current block
    custom_props: CustomPropsBlock = .empty,
    pending: PendingBlock = .empty,
} = .{},
debug: Debug = .{},
/// Whether any block declares `display: contents`: box generation looks
/// for such elements only then (`Layout.skipContents`).
has_display_contents: bool = false,

/// Storage for custom CSS properties (--name: value)
pub const CustomProp = struct {
    name: []const u8,  // Property name without -- prefix
    value: []const u8, // Unparsed value string
    importance: Importance,
};

pub const CustomPropsBlock = std.ArrayListUnmanaged(CustomProp);

/// A declaration of `property` whose value contains var(). It claims the
/// property's fields in `mask` (bit i = the i-th field of
/// `Property.affectedFields`, the ones no later declaration in the block
/// set) with `unset` until it is substituted.
pub const Pending = struct {
    property: zss.property.Property,
    text: []const u8,
    importance: Importance,
    mask: u32,
};

pub const PendingBlock = std.ArrayListUnmanaged(Pending);

pub const Block = enum(u32) {
    _,

    pub fn earlierThan(lhs: Block, rhs: Block) bool {
        return @intFromEnum(lhs) < @intFromEnum(rhs);
    }
};

const Headers = blk: {
    const ns = struct {
        fn fieldMap(comptime group: groups.Tag) struct { type, ?*const anyopaque } {
            const T = std.AutoHashMapUnmanaged(std.meta.Tag(Block), Header(group));
            return .{ T, &T.empty };
        }
    };
    break :blk zss.meta.EnumFieldMapStruct(groups.Tag, ns.fieldMap);
};

const Meta = struct {
    active_groups_normal: Set = .{},
    active_groups_important: Set = .{},
    all_normal: ?CssWideKeyword = null,
    all_important: ?CssWideKeyword = null,
    /// The block declares a property that disables native appearance for widgets
    /// (CSS UI 4 §7.2.1), of either importance.
    disables_native_appearance: bool = false,
    /// The block has `rtl_headers` (it declares a logical property).
    has_rtl: bool = false,

    const Set = std.EnumSet(groups.Tag);
};

const Debug = switch (zss.debug.runtime_safety) {
    true => struct {
        is_block_opened: bool = false,

        fn openBlock(debug: *Debug) void {
            assert(!debug.is_block_opened);
            debug.is_block_opened = true;
        }

        fn closeBlock(debug: *Debug) void {
            assert(debug.is_block_opened);
            debug.is_block_opened = false;
        }

        fn assertBlockOpened(debug: Debug) void {
            assert(debug.is_block_opened);
        }
    },
    false => struct {
        fn openBlock(_: *Debug) void {}

        fn closeBlock(_: *Debug) void {}

        fn assertBlockOpened(_: Debug) void {}
    },
};

pub fn deinit(decls: *Declarations, allocator: Allocator) void {
    var arena = decls.arena.promote(allocator);
    defer decls.arena = arena.state;
    arena.deinit();

    decls.meta.deinit(allocator);
    inline for (std.meta.fields(Headers)) |field| {
        @field(decls.headers, field.name).deinit(allocator);
        @field(decls.rtl_headers, field.name).deinit(allocator);
    }
    
    // Deinit custom properties
    var it = decls.custom_props_map.valueIterator();
    while (it.next()) |block| {
        block.deinit(allocator);
    }
    decls.custom_props_map.deinit(allocator);
    var pending_it = decls.pending_map.valueIterator();
    while (pending_it.next()) |block| block.deinit(allocator);
    decls.pending_map.deinit(allocator);
}

/// Whether `block` declares a property that disables native appearance for
/// widgets (CSS UI 4 §7.2.1: the background properties, the border colors,
/// styles, widths, images and radii), or `all`.
pub fn disablesNativeAppearance(decls: *const Declarations, block: Block) bool {
    const index = @intFromEnum(block);
    if (index >= decls.meta.items.len) return false;
    return decls.meta.items[index].disables_native_appearance;
}

/// Note that the block being parsed declares such a property.
pub fn noteDisablesNativeAppearance(decls: *Declarations) void {
    decls.current.meta.disables_native_appearance = true;
}

/// The block `openBlock` gives next (for a host that records where a style
/// sheet's blocks begin).
pub fn nextBlock(decls: *const Declarations) Block {
    return @enumFromInt(decls.current.block);
}

pub fn openBlock(decls: *Declarations, allocator: Allocator) !Block {
    decls.debug.openBlock();
    if (decls.current.block == std.math.maxInt(std.meta.Tag(Block))) return error.OutOfDeclBlockIds;
    decls.current.meta = .{};
    decls.current.custom_props = .empty; // Reset custom props for new block
    decls.current.pending = .empty;
    try decls.pending_map.ensureUnusedCapacity(allocator, 1);
    try decls.meta.ensureUnusedCapacity(allocator, 1);
    try decls.custom_props_map.ensureUnusedCapacity(allocator, 1); // Pre-allocate for closeBlock
    return @enumFromInt(decls.current.block);
}

pub fn closeBlock(decls: *Declarations) void {
    decls.debug.closeBlock();
    decls.meta.appendAssumeCapacity(decls.current.meta);
    
    // Store custom properties for this block if any were added
    if (decls.current.pending.items.len > 0) {
        decls.pending_map.putAssumeCapacity(decls.current.block, decls.current.pending);
    }
    if (decls.current.custom_props.items.len > 0) {
        const block_id = decls.current.block;
        decls.custom_props_map.putAssumeCapacity(block_id, decls.current.custom_props);
    }
    
    decls.current.block += 1;
    decls.current.meta = undefined;
}

pub const Importance = enum {
    normal,
    important,
};

pub fn addCustomProperty(
    decls: *Declarations,
    allocator: Allocator,
    importance: Importance,
    name: []const u8,
    value: []const u8,
) !void {
    decls.debug.assertBlockOpened();
    
    // Allocate copies of name and value in arena
    var arena = decls.arena.promote(allocator);
    defer decls.arena = arena.state;
    const arena_allocator = arena.allocator();
    
    const name_copy = try arena_allocator.dupe(u8, name);
    const value_copy = try arena_allocator.dupe(u8, value);
    
    // Add to current block's custom properties
    try decls.current.custom_props.append(allocator, .{
        .name = name_copy,
        .value = value_copy,
        .importance = importance,
    });
}

/// Add a var()-containing declaration to the open block (see `Pending`).
pub fn addPending(decls: *Declarations, allocator: Allocator, pending: Pending) !void {
    decls.debug.assertBlockOpened();
    var arena = decls.arena.promote(allocator);
    defer decls.arena = arena.state;
    var copy = pending;
    copy.text = try arena.allocator().dupe(u8, pending.text);
    try decls.current.pending.append(allocator, copy);
}

/// Whether `field` of `group` already has a value of `importance` in the
/// open block (declarations are added last to first, so it was declared
/// later in the source).
pub fn currentHasValue(decls: *const Declarations, comptime group: groups.Tag, comptime field: group.FieldEnum(), importance: Importance) bool {
    const header = @field(decls.headers, @tagName(group)).getPtr(decls.current.block) orelse return false;
    switch (comptime group.size()) {
        .single => {
            const counts = switch (importance) {
                .important => header.important_counts,
                .normal => header.normal_counts,
            };
            return @field(counts, @tagName(field)) != ValueCount.undeclared;
        },
        .multi => {
            const tags = switch (importance) {
                .important => header.important_tags,
                .normal => header.normal_tags,
            };
            return tags[@intFromEnum(field)] != ValueCount.undeclared;
        },
    }
}

/// Add values to the currently open declaration block.
/// See also: `addAll`.
///
/// `values` must be a struct such that each field is named after a group.
/// Each field of `values` must also be a struct, such that each field:
///     is named after a group field, and
///     has a type of either `SingleValue` or `MultiValue` (depending on the group)
/// The groups a logical property maps into whose physical fields depend on the
/// inline base direction (CSS Logical 1 §4; horizontal-tb: inline-start is left in
/// `ltr`, right in `rtl`).
pub fn isFlowGroup(comptime group: groups.Tag) bool {
    return switch (group) {
        .horizontal_edges, .insets, .border_styles, .border_colors, .border_radii => true,
        else => false,
    };
}

/// The field an `rtl` element maps a logical declaration of `field` (its `ltr`
/// mapping) to: left and right swapped (`padding_left` ↔ `padding_right`,
/// `top_left` ↔ `top_right`); other fields are themselves.
pub fn flipField(comptime group: groups.Tag, comptime field: group.FieldEnum()) group.FieldEnum() {
    const name = @tagName(field);
    const flipped = comptime blk: {
        if (std.mem.indexOf(u8, name, "left")) |i| break :blk name[0..i] ++ "right" ++ name[i + 4 ..];
        if (std.mem.indexOf(u8, name, "right")) |i| break :blk name[0..i] ++ "left" ++ name[i + 5 ..];
        break :blk name;
    };
    return comptime std.meta.stringToEnum(group.FieldEnum(), flipped) orelse @compileError("no field " ++ flipped);
}

/// Whether `block` has `rtl_headers`.
pub fn hasRtl(decls: *const Declarations, block: Block) bool {
    const index = @intFromEnum(block);
    if (index >= decls.meta.items.len) return false;
    return decls.meta.items[index].has_rtl;
}

pub fn addValues(decls: *Declarations, allocator: Allocator, importance: Importance, values: anytype) !void {
    return decls.addValuesOf(allocator, importance, values, false);
}

/// `addValues` for a declaration of a property that is `logical` (flow-relative,
/// mapped as `ltr` in `values`) or not.
pub fn addValuesOf(decls: *Declarations, allocator: Allocator, importance: Importance, values: anytype, comptime logical: bool) !void {
    decls.debug.assertBlockOpened();

    const group_fields = @typeInfo(@TypeOf(values)).@"struct".fields;
    if (group_fields.len == 0) return;

    const meta = &decls.current.meta;
    // TODO: The 'all' property does not affect some properties
    const all = switch (importance) {
        .important => meta.all_important,
        .normal => meta.all_normal,
    };
    if (all != null) return;

    var arena = decls.arena.promote(allocator);
    defer decls.arena = arena.state;

    inline for (group_fields) |group_field| {
        const value_fields = @typeInfo(group_field.type).@"struct".fields;
        if (value_fields.len == 0) continue;

        const group = comptime std.enums.nameCast(groups.Tag, group_field.name);
        const size = comptime group.size();

        const header = blk: {
            const gop_result = try @field(decls.headers, @tagName(group)).getOrPut(allocator, decls.current.block);
            if (!gop_result.found_existing) gop_result.value_ptr.* = .{};
            break :blk gop_result.value_ptr;
        };
        const set = switch (importance) {
            .important => &meta.active_groups_important,
            .normal => &meta.active_groups_normal,
        };
        set.insert(group);
        inline for (value_fields) |value_field| {
            // TODO: If a value of equal or higher importance already exists, then do not add this value.

            const field = comptime std.enums.nameCast(group.FieldEnum(), value_field.name);
            const value = @field(@field(values, group_field.name), value_field.name);
            if (comptime isFlowGroup(group) and size == .single) {
                const rtl_map = &@field(decls.rtl_headers, @tagName(group));
                if (logical) {
                    // (Created as the `ltr` header is before this value: the
                    // declarations it holds so far are physical, the same in both.)
                    const gop = try rtl_map.getOrPut(allocator, decls.current.block);
                    if (!gop.found_existing) {
                        gop.value_ptr.* = header.*;
                        meta.has_rtl = true;
                    }
                    gop.value_ptr.set(comptime flipField(group, field), importance, value);
                } else if (rtl_map.getPtr(decls.current.block)) |rtl_header| {
                    rtl_header.set(field, importance, value);
                }
            }
            switch (size) {
                .single => header.set(field, importance, value),
                .multi => try header.set(field, importance, value, &arena),
            }
            if (comptime group == .box_style and std.mem.eql(u8, value_field.name, "display")) {
                if (value == .declared and value.declared == .contents) decls.has_display_contents = true;
            }
        }
    }
}

/// Adds a declaration for the 'all' CSS property to the currently open declaration block.
/// See also: `addValues`.
pub fn addAll(decls: *Declarations, importance: Importance, value: CssWideKeyword) void {
    decls.debug.assertBlockOpened();
    const all = switch (importance) {
        .important => &decls.current.meta.all_important,
        .normal => &decls.current.meta.all_normal,
    };
    if (all.* == null) all.* = value;
}

/// Returns `true` if `block` has any declared values with importance `importance`.
pub fn hasValues(decls: *const Declarations, block: Block, importance: Importance) bool {
    const meta = decls.meta.items[@intFromEnum(block)];
    const all, const set = switch (importance) {
        .important => .{ meta.all_important, meta.active_groups_important },
        .normal => .{ meta.all_normal, meta.active_groups_normal },
    };
    if (all != null or set.count() != 0) return true;
    // A block may declare only custom properties.
    if (decls.custom_props_map.get(@intFromEnum(block))) |custom_props| {
        for (custom_props.items) |prop| if (prop.importance == importance) return true;
    }
    return false;
}

/// Gets the value of the 'all' property with importance `importance` for `block`, or null if such a property was never declared.
pub fn getAll(decls: *const Declarations, block: Block, importance: Importance) ?CssWideKeyword {
    const meta = decls.meta.items[@intFromEnum(block)];
    return switch (importance) {
        .important => meta.all_important,
        .normal => meta.all_normal,
    };
}

/// Iterates over every group that has had values added to it.
pub fn groupIterator(decls: *const Declarations, block: Block, importance: Importance) std.EnumSet(groups.Tag).Iterator {
    const meta = decls.meta.items[@intFromEnum(block)];
    switch (importance) {
        .important => return meta.active_groups_important.iterator(),
        .normal => return meta.active_groups_normal.iterator(),
    }
}

/// Applies a declaration block to "dest".
/// See `zss.cascade` for info about the "apply" operation.
pub fn apply(
    decls: *const Declarations,
    comptime group: groups.Tag,
    block: Block,
    importance: Importance,
    dest: *group.CascadedValues(),
) void {
    const default_value = if (decls.getAll(block, importance)) |all|
        zss.meta.coerceEnum(DeclaredValueTag, all)
    else
        .undeclared;

    return decls.applyHeader(group, @field(decls.headers, @tagName(group)).get(@intFromEnum(block)), importance, dest, default_value);
}

/// `apply` as an element whose `direction` is `rtl` takes the block: its
/// `rtl_headers` where it has them.
pub fn applyRtl(
    decls: *const Declarations,
    comptime group: groups.Tag,
    block: Block,
    importance: Importance,
    dest: *group.CascadedValues(),
) void {
    const default_value = if (decls.getAll(block, importance)) |all|
        zss.meta.coerceEnum(DeclaredValueTag, all)
    else
        .undeclared;
    const header = @field(decls.rtl_headers, @tagName(group)).get(@intFromEnum(block)) orelse
        @field(decls.headers, @tagName(group)).get(@intFromEnum(block));
    return decls.applyHeader(group, header, importance, dest, default_value);
}

fn applyHeader(
    _: *const Declarations,
    comptime group: groups.Tag,
    header_or_null: ?Header(group),
    importance: Importance,
    dest: *group.CascadedValues(),
    default_value: DeclaredValueTag,
) void {
    if (header_or_null) |header| {
        return header.apply(importance, dest, default_value);
    }

    if (default_value == .undeclared) return; // Applying a default value of `undeclared` would have no effect.
    inline for (group.fields()) |field| {
        const dest_field = &@field(dest, field.name);
        if (dest_field.* == .undeclared) {
            dest_field.* = zss.meta.unionInitVoid(@TypeOf(dest_field.*), default_value);
        }
    }
}

/// Represents a number of non-keyword CSS values.
/// If `num` is 0 (i.e. there are 0 non-keyword values), then this represents either
/// a CSS-wide keyword (`keyword != .none`), or
/// the absence of a declared value (`keyword == .none`).
const ValueCount = packed struct(u8) {
    keyword: Keyword,
    num: u6,

    const Keyword = enum(u2) {
        none,
        initial,
        inherit,
        unset,

        fn fromTag(tag: DeclaredValueTag) Keyword {
            return switch (tag) {
                .undeclared => .none,
                .initial => .initial,
                .inherit => .inherit,
                .unset => .unset,
                .declared => unreachable,
            };
        }
    };

    /// Represents the absence of a declared value.
    const undeclared = ValueCount{ .keyword = .none, .num = 0 };

    fn fromInt(num: u6) ValueCount {
        assert(num > 0);
        return .{ .keyword = .none, .num = num };
    }

    fn fromTag(tag: DeclaredValueTag) ValueCount {
        return .{ .keyword = Keyword.fromTag(tag), .num = 0 };
    }
};

/// The maximum number of values allowed in a multi-sized group field.
pub const max_list_len = std.math.maxInt(@FieldType(ValueCount, "num"));

fn Header(comptime group: groups.Tag) type {
    switch (group.size()) {
        .single => return SingleValueHeader(group),
        .multi => return MultiValueHeader(group),
    }
}

fn SingleValueHeader(comptime group: groups.Tag) type {
    const Group = group.SpecifiedValues();
    const FieldEnum = group.FieldEnum();
    const Counts = std.enums.EnumFieldStruct(FieldEnum, ValueCount, .undeclared);

    return struct {
        normal: Group = undefined,
        important: Group = undefined,
        normal_counts: Counts = .{},
        important_counts: Counts = .{},

        fn set(header: *@This(), comptime field: FieldEnum, importance: Importance, value: SingleValue(group.FieldType(field))) void {
            const counts, const values = switch (importance) {
                .important => .{ &header.important_counts, &header.important },
                .normal => .{ &header.normal_counts, &header.normal },
            };
            const count = &@field(counts, @tagName(field));
            if (count.* != ValueCount.undeclared) return;

            switch (value) {
                .declared => |val| {
                    count.* = .fromInt(1);
                    @field(values, @tagName(field)) = val;
                },
                .initial, .inherit, .unset, .undeclared => count.* = .fromTag(value),
            }
        }

        fn apply(header: *const @This(), importance: Importance, dest: *group.CascadedValues(), default_value: DeclaredValueTag) void {
            const counts, const values = switch (importance) {
                .important => .{ header.important_counts, header.important },
                .normal => .{ header.normal_counts, header.normal },
            };
            inline for (group.fields()) |field| {
                const dest_field = &@field(dest, field.name);
                if (dest_field.* == .undeclared) {
                    const count = @field(counts, field.name);
                    dest_field.* = switch (count.keyword) {
                        .none => blk: {
                            if (count.num == 0) {
                                break :blk zss.meta.unionInitVoid(SingleValue(field.type), default_value);
                            } else {
                                assert(count.num == 1);
                                break :blk .{ .declared = @field(values, field.name) };
                            }
                        },
                        .initial => .initial,
                        .inherit => .inherit,
                        .unset => .unset,
                    };
                }
            }
        }
    };
}

fn MultiValueHeader(comptime group: groups.Tag) type {
    const FieldEnum = group.FieldEnum();
    const field_enum_values = comptime std.enums.values(FieldEnum);
    const default_counts = std.enums.directEnumArrayDefault(FieldEnum, ValueCount, .undeclared, 0, .{});
    const Counts = @TypeOf(default_counts);

    const max_alignment = comptime blk: {
        var result = 0;
        for (group.fields()) |field| {
            result = @max(result, @alignOf(field.type));
        }
        break :blk result;
    };
    return struct {
        data: std.ArrayListAligned(u8, .fromByteUnits(max_alignment)) = .empty,
        normal_tags: Counts = default_counts,
        important_tags: Counts = default_counts,

        fn set(
            header: *@This(),
            comptime field: FieldEnum,
            importance: Importance,
            noalias value: MultiValue(group.FieldType(field)), // TODO: This can't alias header.data.items
            arena: *ArenaAllocator,
        ) !void {
            const counts = switch (importance) {
                .important => &header.important_tags,
                .normal => &header.normal_tags,
            };
            const count = &counts[@intFromEnum(field)];
            if (count.* != ValueCount.undeclared) return;

            switch (value) {
                .declared => |slice| {
                    assert(slice.len > 0);
                    if (slice.len > max_list_len) return error.TooManyListItems;
                    count.* = .fromInt(@intCast(slice.len));

                    const Field = group.FieldType(field);
                    const byte_range_start = byteRangeStart(header, field, importance);
                    const byte_range_len = @sizeOf(Field) * slice.len;
                    const range = try header.data.addManyAt(arena.allocator(), byte_range_start, std.mem.alignForward(usize, byte_range_len, max_alignment));
                    @memcpy(range[0..byte_range_len], std.mem.sliceAsBytes(slice));
                },
                .initial, .inherit, .unset, .undeclared => count.* = .fromTag(value),
            }
        }

        fn apply(header: *const @This(), importance: Importance, dest: *group.CascadedValues(), default_value: DeclaredValueTag) void {
            const counts = switch (importance) {
                .important => header.important_tags,
                .normal => header.normal_tags,
            };
            var byte_range_start = byteRangeStart(header, field_enum_values[0], importance);
            inline for (group.fields(), 0..) |field, field_index| {
                const count = counts[field_index];
                // `count.num` is a u6: widen it before the product (four 16-byte
                // background positions are 64 bytes — a panic in the cascade).
                const byte_range_end = byte_range_start + @sizeOf(field.type) * @as(usize, count.num);
                defer byte_range_start = std.mem.alignForward(usize, byte_range_end, max_alignment);

                const dest_field = &@field(dest, field.name);
                if (dest_field.* == .undeclared) {
                    dest_field.* = switch (count.keyword) {
                        .none => blk: {
                            if (count.num == 0) {
                                break :blk zss.meta.unionInitVoid(MultiValue(field.type), default_value);
                            } else {
                                const bytes: []align(max_alignment) const u8 = @alignCast(header.data.items[byte_range_start..byte_range_end]);
                                break :blk .{ .declared = std.mem.bytesAsSlice(field.type, bytes) };
                            }
                        },
                        .initial => .initial,
                        .inherit => .inherit,
                        .unset => .unset,
                    };
                }
            }
        }

        fn byteRangeStart(header: *const @This(), field: FieldEnum, importance: Importance) usize {
            var current_index: usize = 0;
            for ([_]Importance{ .normal, .important }) |current_importance| {
                const counts = switch (current_importance) {
                    .important => header.important_tags,
                    .normal => header.normal_tags,
                };
                for (field_enum_values) |current_field| {
                    const count = counts[@intFromEnum(current_field)];
                    if (current_importance == importance and current_field == field) {
                        assert(current_index % max_alignment == 0);
                        return current_index;
                    } else {
                        const size: usize = switch (current_field) {
                            inline else => |comptime_field| @sizeOf(group.FieldType(comptime_field)),
                        };
                        current_index = std.mem.alignForward(usize, current_index + size * count.num, max_alignment);
                    }
                }
            }
            unreachable;
        }
    };
}

test "adding values" {
    const allocator = std.testing.allocator;
    var decls = Declarations{};
    defer decls.deinit(allocator);

    const types = zss.values.types;
    const block = try decls.openBlock(allocator);

    try decls.addValues(allocator, .normal, .{
        .box_style = .{
            .display = SingleValue(types.Display){ .declared = .block },
            .position = SingleValue(types.Position){ .declared = .relative },
        },
    });

    const clip_values = &[_]types.BackgroundClip{ .border_box, .padding_box };
    try decls.addValues(allocator, .normal, .{
        .background_clip = .{
            .clip = MultiValue(types.BackgroundClip){ .declared = clip_values },
        },
    });
    try decls.addValues(allocator, .important, .{
        .background_clip = .{
            .clip = MultiValue(types.BackgroundClip).initial,
        },
    });

    const size_values = &[_]types.BackgroundSize{.contain};
    const repeat_values = &[_]types.BackgroundRepeat{.{ .x = .space, .y = .no_repeat }};
    const position_values = &[_]types.BackgroundPosition{.{
        .x = .{ .side = .start, .offset = .{ .percentage = .{ .number = 50 } } },
        .y = .{ .side = .start, .offset = .{ .percentage = .{ .number = 50 } } },
    }};
    try decls.addValues(allocator, .normal, .{
        .background = .{
            .size = MultiValue(types.BackgroundSize){ .declared = size_values },
            .repeat = MultiValue(types.BackgroundRepeat){ .declared = repeat_values },
            .position = MultiValue(types.BackgroundPosition){ .declared = position_values },
        },
    });

    decls.closeBlock();

    const ns = struct {
        fn getValues(d: *const Declarations, comptime group: groups.Tag, b: Block, importance: Importance) group.CascadedValues() {
            var values: group.CascadedValues() = .{};
            d.apply(group, b, importance, &values);
            return values;
        }
    };

    const box_style = ns.getValues(&decls, .box_style, block, .normal);
    try box_style.display.expectEqual(.{ .declared = .block });
    try box_style.position.expectEqual(.{ .declared = .relative });

    const background_clip_normal = ns.getValues(&decls, .background_clip, block, .normal);
    try background_clip_normal.clip.expectEqual(.{ .declared = clip_values });

    const background_clip_important = ns.getValues(&decls, .background_clip, block, .important);
    try background_clip_important.clip.expectEqual(.initial);

    const background_normal = ns.getValues(&decls, .background, block, .normal);
    try background_normal.size.expectEqual(.{ .declared = size_values });
    try background_normal.repeat.expectEqual(.{ .declared = repeat_values });
    try background_normal.position.expectEqual(.{ .declared = position_values });
}
