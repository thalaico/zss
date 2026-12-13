//! The Unicode Bidirectional Algorithm (UAX #9) for inline content (CSS Writing Modes 4
//! §2.4), through ICU's `ubidi`. Text here is UTF-8 (the IFC's `break_text`); ICU's is
//! UTF-16: levels come back one per byte of the UTF-8 text (every byte of a character
//! has its level).
//!
//! Paragraphs: ICU splits the text at bidi type B characters (the `\n` of forced line
//! breaks, WM4 §2.4) and gives each the paragraph level asked for (§2.4.1: from the
//! containing block's `direction`, not P2/P3).
const std = @import("std");
const icu = @import("icu");
const Allocator = std.mem.Allocator;

pub const Level = u8;

threadlocal var ubidi: ?*icu.c.UBiDi = null;
threadlocal var utf16: std.ArrayListUnmanaged(u16) = .{};
threadlocal var unit_of_byte: std.ArrayListUnmanaged(u32) = .{};

fn handle() ?*icu.c.UBiDi {
    if (ubidi == null) ubidi = icu.func("ubidi_open")();
    return ubidi;
}

/// Whether `cp` makes text need the bidi algorithm in an ltr paragraph: its bidi class
/// is R, AL or AN, or it is an explicit formatting character (RLE, LRE, RLO, LRO, PDF,
/// RLI, LRI, FSI, PDI). Text without one is all at level 0 there.
pub fn isBidiChar(cp: u21) bool {
    if (cp < 0x0590) return false;
    if (cp >= 0x202A and cp <= 0x202E) return true;
    if (cp >= 0x2066 and cp <= 0x2069) return true;
    const dir = icu.func("u_charDirection")(@intCast(cp));
    return dir == icu.c.U_RIGHT_TO_LEFT or dir == icu.c.U_RIGHT_TO_LEFT_ARABIC or dir == icu.c.U_ARABIC_NUMBER;
}

/// Whether `text` holds a character of `isBidiChar`.
pub fn hasBidiChar(text: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) {
        if (text[i] < 0xD6) {
            // Below U+0590 (lead bytes up to 0xD5): ASCII, continuation bytes, and
            // two-byte characters before Hebrew.
            i += 1;
            continue;
        }
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch {
            i += 1;
            continue;
        };
        if (i + len <= text.len) if (std.unicode.utf8Decode(text[i .. i + len])) |cp| {
            if (isBidiChar(cp)) return true;
        } else |_| {};
        i += len;
    }
    return false;
}

/// Whether `cp` is a strong character (bidi class L, R or AL): the text after it is
/// resolved as if nothing before it existed but its class (W2, W7, N1 look back to the
/// first strong type).
pub fn isStrong(cp: u21) bool {
    if (cp < 0x80) return std.ascii.isAlphabetic(@intCast(cp));
    const dir = icu.func("u_charDirection")(@intCast(cp));
    return dir == icu.c.U_LEFT_TO_RIGHT or dir == icu.c.U_RIGHT_TO_LEFT or dir == icu.c.U_RIGHT_TO_LEFT_ARABIC;
}

/// Whether the character has the Bidi_Mirrored property, and its mirror (UAX #9 L4).
pub fn mirror(cp: u21) ?u21 {
    if (icu.func("u_isMirrored")(@intCast(cp)) == 0) return null;
    const m = icu.func("u_charMirror")(@intCast(cp));
    if (m == cp) return null;
    return @intCast(m);
}

/// The resolved embedding levels (UAX #9 up to I2) of `text`, one per byte, into `out`
/// (`out.len == text.len`), with paragraph level `para` (0 ltr, 1 rtl) for every
/// paragraph of it. An ill-formed sequence is one U+FFFD per byte.
pub fn levels(text: []const u8, para: Level, out: []Level) !void {
    const allocator = std.heap.c_allocator;
    std.debug.assert(out.len == text.len);
    if (text.len == 0) return;
    utf16.clearRetainingCapacity();
    unit_of_byte.clearRetainingCapacity();
    try utf16.ensureTotalCapacity(allocator, text.len);
    try unit_of_byte.ensureTotalCapacity(allocator, text.len);
    var i: usize = 0;
    while (i < text.len) {
        var len: usize = 1;
        var cp: u21 = 0xFFFD;
        if (std.unicode.utf8ByteSequenceLength(text[i])) |l| {
            if (i + l <= text.len) if (std.unicode.utf8Decode(text[i .. i + l])) |c| {
                cp = c;
                len = l;
            } else |_| {};
        } else |_| {}
        const unit: u32 = @intCast(utf16.items.len);
        if (cp >= 0x10000) {
            const v = cp - 0x10000;
            try utf16.append(allocator, @intCast(0xD800 + (v >> 10)));
            try utf16.append(allocator, @intCast(0xDC00 + (v & 0x3FF)));
        } else try utf16.append(allocator, @intCast(cp));
        for (0..len) |_| try unit_of_byte.append(allocator, unit);
        i += len;
    }
    const b = handle() orelse return error.OutOfMemory;
    var status: icu.c.UErrorCode = icu.c.U_ZERO_ERROR;
    icu.func("ubidi_setPara")(b, utf16.items.ptr, @intCast(utf16.items.len), para, null, &status);
    if (status > icu.c.U_ZERO_ERROR) return error.OutOfMemory; // ICU fails only to allocate (U_MEMORY_ALLOCATION_ERROR) for valid input
    const lv = icu.func("ubidi_getLevels")(b, &status);
    if (status > icu.c.U_ZERO_ERROR or lv == null) return error.OutOfMemory; // ICU fails only to allocate (U_MEMORY_ALLOCATION_ERROR) for valid input
    for (out, unit_of_byte.items) |*o, u| o.* = lv[u];
}

/// UAX #9 L2 for one line: `order` gets the indices 0..levels.len in visual order (left
/// to right), reversing every maximal run at or above each level from the highest
/// down to the lowest odd one. `levels` must already have L1 applied.
pub fn visualOrder(line_levels: []const Level, order: []u32) void {
    std.debug.assert(order.len == line_levels.len);
    for (order, 0..) |*o, k| o.* = @intCast(k);
    if (line_levels.len == 0) return;
    var highest: Level = 0;
    var lowest_odd: Level = std.math.maxInt(Level);
    for (line_levels) |l| {
        highest = @max(highest, l);
        if (l % 2 == 1) lowest_odd = @min(lowest_odd, l);
    }
    if (lowest_odd == std.math.maxInt(Level)) return;
    var level = highest;
    while (level >= lowest_odd) : (level -= 1) {
        var k: usize = 0;
        while (k < order.len) {
            if (line_levels[order[k]] < level) {
                k += 1;
                continue;
            }
            var end = k;
            while (end < order.len and line_levels[order[end]] >= level) end += 1;
            std.mem.reverse(u32, order[k..end]);
            k = end;
        }
        if (level == 0) break;
    }
}

test "visualOrder" {
    var order: [5]u32 = undefined;
    visualOrder(&.{ 0, 1, 1, 0, 2 }, &order);
    try std.testing.expectEqualSlices(u32, &.{ 0, 2, 1, 3, 4 }, &order);
    visualOrder(&.{ 1, 2, 2, 1, 1 }, &order);
    try std.testing.expectEqualSlices(u32, &.{ 4, 3, 1, 2, 0 }, &order);
}

const zss = @import("../zss.zig");
const Ifc = zss.BoxTree.InlineFormattingContext;
const Size = Ifc.Size;
const Unit = zss.math.Unit;

/// A line in visual order (`LineBox.visual`, CSS Writing Modes 4 §2.4.5), laid out: where
/// each of its glyph slots is and the fragments of its inline boxes.
pub const LineLayout = struct {
    /// Per slot of the line (`slot - elements[0]`): the x of its left edge from the
    /// line's start; a special's payload slot repeats its marker's.
    x: []Unit,
    /// Per slot: its advance as placed (0 for an inline box start or end: edges are the
    /// fragments').
    advance: []Unit,
    /// Per slot: the innermost inline box it is in (a box start or end: that box).
    box: []Size,
    frags: []Frag,
    width: Unit,

    pub const Frag = struct {
        box: Size,
        /// The border area's left and right (margins outside).
        x0: Unit = 0,
        x1: Unit = 0,
        /// It has the box's left / right margin, border and padding.
        left: bool,
        right: bool,
    };

    pub fn deinit(l: *LineLayout, allocator: Allocator) void {
        allocator.free(l.x);
        allocator.free(l.advance);
        allocator.free(l.box);
        allocator.free(l.frags);
    }
};

/// The inline boxes open where `line` starts, outermost (the root) first.
pub fn openBoxes(ifc: *const Ifc, line: Ifc.LineBox, out: []Size) []const Size {
    const innermost = line.inline_box orelse return out[0..0];
    var count: usize = 0;
    var box = innermost;
    while (count < out.len) {
        out[count] = box;
        count += 1;
        if (box == 0) break;
        box = parentBox(ifc.inline_boxes.items(.skip), box);
    }
    std.mem.reverse(Size, out[0..count]);
    return out[0..count];
}

/// The inline box `box` is directly in (a box's descendants follow it in pre-order,
/// `skip` of them with itself).
pub fn parentBox(skip: []const Size, box: Size) Size {
    var p: usize = box;
    while (p > 0) {
        p -= 1;
        if (p + skip[p] > box) return @intCast(p);
    }
    return 0;
}

/// Lay out a line in visual order. An inline box's fragments on it are the runs of
/// visually consecutive entries it holds (§2.4.5.1); its edges go to the fragments
/// §2.4.5.2 names: for an ltr box, the left edge to its left-most fragment on the line
/// it starts on and the right edge to its right-most on the line it ends on; for an rtl
/// one the right edge on the line it starts on (right-most fragment) and the left on
/// the line it ends on (left-most). A box's direction is taken as the container's
/// (`unicode-bidi` is not parsed: nothing else makes a box's direction matter).
pub fn layoutLine(allocator: Allocator, ifc: *const Ifc, line: Ifc.LineBox) !LineLayout {
    const glyphs = ifc.glyphs.slice();
    const indices = glyphs.items(.index);
    const metrics = glyphs.items(.metrics);
    const ib = ifc.inline_boxes.slice();
    const skip = ib.items(.skip);
    const a = line.elements[0];
    const n = line.elements[1] - a;
    const visual = ifc.bidi.?.visual.items[line.visual.?[0]..line.visual.?[1]];

    const xs = try allocator.alloc(Unit, n);
    errdefer allocator.free(xs);
    const adv = try allocator.alloc(Unit, n);
    errdefer allocator.free(adv);
    const boxes = try allocator.alloc(Size, n);
    errdefer allocator.free(boxes);
    @memset(xs, 0);
    @memset(adv, 0);
    @memset(boxes, 0);

    // Logical pass: each slot's box and advance; the boxes that start and end here.
    var open_buf: [64]Size = undefined;
    var stack: [64]Size = undefined;
    var depth: usize = 0;
    for (openBoxes(ifc, line, &open_buf)) |ob| if (depth < stack.len) {
        stack[depth] = ob;
        depth += 1;
    };
    var starts_here: std.AutoHashMapUnmanaged(Size, void) = .{};
    defer starts_here.deinit(allocator);
    var ends_here: std.AutoHashMapUnmanaged(Size, void) = .{};
    defer ends_here.deinit(allocator);
    var j: usize = 0;
    while (j < n) : (j += 1) {
        const slot = a + j;
        boxes[j] = if (depth > 0) stack[depth - 1] else 0;
        if (indices[slot] != 0) {
            adv[j] = line.advance(slot, true, metrics[slot].advance);
            continue;
        }
        if (j + 1 >= n) break;
        const special = Ifc.Special.decode(indices[slot + 1]);
        switch (special.kind) {
            .BoxStart => {
                const box: Size = @intCast(special.data);
                boxes[j] = box;
                try starts_here.put(allocator, box, {});
                if (depth < stack.len) {
                    stack[depth] = box;
                    depth += 1;
                }
            },
            .BoxEnd => {
                boxes[j] = @intCast(special.data);
                try ends_here.put(allocator, @intCast(special.data), {});
                if (depth > 0) depth -= 1;
            },
            else => adv[j] = metrics[slot].advance,
        }
        boxes[j + 1] = boxes[j];
        j += 1;
    }

    // Visual pass 1: the fragments, as runs of visual positions.
    const Run = struct { box: Size, p0: usize, p1: usize };
    var runs: std.ArrayListUnmanaged(Run) = .{};
    defer runs.deinit(allocator);
    var open_runs: [64]usize = undefined;
    var open_count: usize = 0;
    var chain: [64]Size = undefined;
    for (visual, 0..) |slot, p| {
        // The boxes holding the entry, outermost first (the root has no fragments).
        var len: usize = 0;
        var box = boxes[slot - a];
        while (box != 0 and len < chain.len) {
            chain[len] = box;
            len += 1;
            box = parentBox(skip, box);
        }
        std.mem.reverse(Size, chain[0..len]);
        var keep: usize = 0;
        while (keep < open_count and keep < len and runs.items[open_runs[keep]].box == chain[keep]) keep += 1;
        while (open_count > keep) {
            open_count -= 1;
            runs.items[open_runs[open_count]].p1 = p;
        }
        while (open_count < len) {
            open_runs[open_count] = runs.items.len;
            try runs.append(allocator, .{ .box = chain[open_count], .p0 = p, .p1 = p });
            open_count += 1;
        }
    }
    while (open_count > 0) {
        open_count -= 1;
        runs.items[open_runs[open_count]].p1 = visual.len;
    }
    const frags = try allocator.alloc(LineLayout.Frag, runs.items.len);
    errdefer allocator.free(frags);
    // Edges (§2.4.5.2).
    const rtl = ifc.direction == .rtl;
    for (runs.items, frags, 0..) |r, *f, k| {
        var leftmost = true;
        var rightmost = true;
        for (runs.items, 0..) |o, m| if (m != k and o.box == r.box) {
            if (o.p0 < r.p0) leftmost = false;
            if (o.p0 > r.p0) rightmost = false;
        };
        const starts = starts_here.contains(r.box);
        const ends = ends_here.contains(r.box);
        f.* = .{
            .box = r.box,
            .left = leftmost and (if (rtl) ends else starts),
            .right = rightmost and (if (rtl) starts else ends),
        };
    }

    // Visual pass 2: positions.
    var x: Unit = 0;
    for (visual, 0..) |slot, p| {
        for (runs.items, frags) |r, *f| if (r.p0 == p) {
            const is = ib.items(.inline_start)[r.box];
            if (f.left) {
                x +|= ib.items(.margins)[r.box].start;
                f.x0 = x;
                x +|= is.border +| is.padding;
            } else f.x0 = x;
        };
        const k = slot - a;
        xs[k] = x;
        if (k + 1 < n and indices[slot] == 0) xs[k + 1] = x;
        x +|= adv[k];
        // Fragments ending after this entry, innermost (latest opened) first.
        var m = runs.items.len;
        while (m > 0) {
            m -= 1;
            if (runs.items[m].p1 != p + 1) continue;
            const f = &frags[m];
            if (f.right) {
                const ie = ib.items(.inline_end)[f.box];
                x +|= ie.border +| ie.padding;
                f.x1 = x;
                x +|= ib.items(.margins)[f.box].end;
            } else f.x1 = x;
        }
    }
    return .{ .x = xs, .advance = adv, .box = boxes, .frags = frags, .width = x };
}

/// Whether `cp` continues the extended grapheme cluster before it rather than starting
/// one (UAX #29 GB9 / GB9a: Grapheme_Cluster_Break Extend, ZWJ or SpacingMark), or
/// follows a ZWJ (GB11, for emoji sequences).
pub fn extendsGrapheme(prev: u21, cp: u21) bool {
    if (prev == 0x200D) return true;
    if (cp < 0x0300) return false;
    const gcb = icu.func("u_getIntPropertyValue")(@intCast(cp), icu.c.UCHAR_GRAPHEME_CLUSTER_BREAK);
    return gcb == icu.c.U_GCB_EXTEND or gcb == icu.c.U_GCB_ZWJ or gcb == icu.c.U_GCB_SPACING_MARK;
}
