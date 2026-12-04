//! Soft wrap opportunities in text (CSS Text 3 §5, §5.5 "Line Breaking Details").
//!
//! CSS leaves the opportunities of a writing system to the Unicode Line Breaking
//! Algorithm (UAX #14) as tailored by the UA. Blink's tailoring, measured
//! (`scripts/measure-ascii-line-breaks.cjs`): between two printable ASCII characters
//! ('!' .. '~') a table of its own decides (`ascii_breaks`; e.g. no break after '/',
//! a break after '?' before a letter), except that a hyphen-minus before a digit is
//! a break only after an ASCII letter or digit ("ABCD-1234", "1234-5678"; not where
//! it may be a minus sign); every other boundary is ICU's line break iterator's, as
//! in Blink. The whole collapsed text of an inline formatting context is given to
//! the iterator at once, so the opportunity between two characters sees its context
//! across inline box boundaries (§5.5: "Out-of-flow boxes and inline box boundaries
//! do not introduce a forced line break or soft wrap opportunity").
//!
//! While box generation adds text, `Segment.flush` (inline.zig) appends the collapsed
//! text of each shaped run to `Ifc.break_text` and one `Ifc.BreakUnit` per typographic
//! character unit (a HarfBuzz cluster): where it ends in that text and its last glyph.
//! An atomic inline stands in the text as U+FFFC OBJECT REPLACEMENT CHARACTER (UAX #14
//! class CB) and a forced break as U+000A; neither has a unit: the opportunities
//! beside an atomic inline are `Ifc.atomic_breaks` (§5.5: one before and after each,
//! for web compatibility) and a forced break ends the line anyway. `finish` turns the
//! iterator's boundaries into `Ifc.break_opportunities` (the glyphs a line may end
//! after) where `white-space` allows wrapping there. Which `white-space` that is
//! follows Blink, measured (§5.5 says: the box directly containing a character that
//! disappears at the break; the nearest common ancestor of two characters
//! otherwise): after a space or a tab, the white space character's own; between two
//! characters of one text node, the node's; between two text nodes, a soft wrap
//! opportunity whatever their `white-space` (`<span style="white-space: nowrap">a-
//! </span>b` and two `nowrap` siblings break after the '-', also inside a `nowrap`
//! ancestor).
//! Beside an atomic inline the nearest common ancestor's `white-space` decides, as
//! §5.5 says (inline.zig `addAtomicInline`, `Context.noteContent`: the shallowest
//! inline box between the atomic inline and the content next to it); the atomic
//! inline's own does not count (a text input is `pre`), and an opportunity there is
//! placed before the inline boxes that start at it ("at its margin edge").
//!
//! Not done: `word-break`, `line-break` and `hyphens` (not parsed; their initial
//! values are what this gives), the content language (the iterator's locale is the
//! root one), characters of the BK and NL classes other than U+000A as forced breaks
//! (§5.5), the nearest common ancestor's `white-space` between two text nodes (not
//! followed: Blink's measured behaviour is).
const std = @import("std");
const Allocator = std.mem.Allocator;
const icu_import = @import("icu");
const icu = icu_import.c;
const func = icu_import.func;

const zss = @import("../zss.zig");
const Ifc = zss.BoxTree.InlineFormattingContext;

/// One line break iterator per thread (an iterator holds its text), the text it
/// holds and that text's range in the break text. Never freed: a thread lays out for
/// the process's life.
threadlocal var iterator: ?*icu.UBreakIterator = null;
threadlocal var utext: icu.UText = undefined;

/// U+FFFC OBJECT REPLACEMENT CHARACTER, for an atomic inline.
pub const object_replacement = "\u{FFFC}";

/// Set `ifc.break_opportunities` from its break text and empty the text (box
/// generation of the IFC is over).
///
/// The iterator sees one word at a time, and only a word with a non-ASCII
/// character: every boundary after a space or a tab is decided without it (Blink),
/// one between two ASCII characters by the table or as none, and UAX #14 decides a
/// boundary that is not after a space from the characters back to the space before
/// it and on to the space after it (the rules that look across spaces, LB14–LB17
/// and LB8, decide boundaries after spaces). The word is given with those spaces;
/// it starts after an atomic inline's U+FFFC (Blink, measured).
pub fn finish(allocator: Allocator, ifc: *Ifc) !void {
    defer {
        ifc.break_text.clearAndFree(allocator);
        ifc.break_units.clearAndFree(allocator);
        ifc.break_box_ends.clearAndFree(allocator);
    }
    ifc.break_opportunities.clearRetainingCapacity();
    const text = ifc.break_text.items;
    const units = ifc.break_units.items;

    // The word the iterator holds: [word_start, word_end) of `text`.
    var word_start: usize = 0;
    var word_end: usize = 0;
    var have_word = false;
    defer if (have_word) {
        _ = func("utext_close")(&utext);
    };

    for (units, 0..) |unit, k| {
        const at = unit.end;
        if (at >= text.len) break;
        const before = text[at - 1];
        const after = text[at];
        // §5.5 as Blink applies it (measured): after a space or a tab, its own
        // `white-space`; inside a text node, the node's; between two text nodes,
        // an opportunity whatever theirs.
        const wraps = if (isSpace(before) or k + 1 == units.len or units[k + 1].node == unit.node)
            unit.wrap
        else
            true;
        if (!wraps) continue;
        // Beside an atomic inline: `Ifc.atomic_breaks`, by its `white-space` —
        // but for the opportunity after a space, which is the space's.
        if (!isSpace(before) and std.mem.startsWith(u8, text[at..], object_replacement)) continue;
        const take = if (isSpace(before))
            // Blink: after a space or a tab before anything but one, whatever comes
            // (UAX #14 LB13 keeps " ]" and " /" together; Blink breaks them).
            !isSpace(after)
        else if (before < 0x80 and after < 0x80)
            isTableAscii(before) and isTableAscii(after) and
                asciiBreak(if (at >= 2) text[at - 2] else 0, before, after)
        else blk: {
            if (!have_word or at <= word_start or at >= word_end) {
                if (have_word) _ = func("utext_close")(&utext);
                have_word = false;
                // Back to a space (given), or to an atomic inline (not given:
                // Blink takes text after one as the start of the text — a
                // combining mark there is a letter, LB10, not of the atomic).
                word_start = at;
                while (word_start > 0 and !isWordEnd(text[word_start - 1]) and
                    !std.mem.endsWith(u8, text[0..word_start], object_replacement)) word_start -= 1;
                if (word_start > 0 and isWordEnd(text[word_start - 1])) word_start -= 1;
                // On to a space or an atomic inline (given, as what follows).
                word_end = at;
                while (word_end < text.len and !isWordEnd(text[word_end]) and
                    !std.mem.startsWith(u8, text[word_end..], object_replacement)) word_end += 1;
                if (std.mem.startsWith(u8, text[word_end..], object_replacement))
                    word_end += object_replacement.len
                else if (word_end < text.len)
                    word_end += 1;
                try setText(text[word_start..word_end]);
                have_word = true;
            }
            break :blk func("ubrk_isBoundary")(iterator.?, @intCast(at - word_start)) != 0 or
                enDashBreak(text, at);
        };
        if (take) try ifc.break_opportunities.append(allocator, unit.glyph);
    }

    // Blink, measured: the end of an inline box whose text wraps is a soft wrap
    // opportunity when U+0020 or a tab follows that does not wrap
    // (`<span>a</span><span style="white-space: nowrap"> b</span>` breaks before the
    // space; the space is then at the start of the next line). An opening tag, a
    // `nowrap` box's end, U+00A0 or U+3000 give none.
    var added = false;
    var u: usize = 0;
    for (ifc.break_box_ends.items) |box_end| {
        const at = box_end.end;
        if (at >= text.len or !isSpace(text[at])) continue;
        while (u < units.len and units[u].end <= at) u += 1;
        if (u == units.len or units[u].wrap) continue;
        try ifc.break_opportunities.append(allocator, box_end.glyph);
        added = true;
    }
    if (added) {
        const list = ifc.break_opportunities.items;
        std.sort.pdq(u32, list, {}, std.sort.asc(u32));
        var n: usize = 0;
        for (list) |g| {
            if (n > 0 and list[n - 1] == g) continue;
            list[n] = g;
            n += 1;
        }
        ifc.break_opportunities.shrinkRetainingCapacity(n);
    }
}

/// Unicode 17 put U+2013 EN DASH into UAX #14 LB20a ("do not break after a
/// word-initial hyphen" before a letter); Blink's ICU does not have it, and breaks
/// after a word-initial en dash as after any other (LB21a still holds: none after
/// an en dash that follows a Hebrew letter).
fn enDashBreak(text: []const u8, at: usize) bool {
    const en_dash = "\u{2013}";
    if (at < en_dash.len or !std.mem.eql(u8, text[at - en_dash.len .. at], en_dash)) return false;
    const after = codePointAt(text, at) orelse return false;
    const after_class = func("u_getIntPropertyValue")(after, icu.UCHAR_LINE_BREAK);
    if (after_class != icu.U_LB_ALPHABETIC and after_class != icu.U_LB_HEBREW_LETTER) return false;
    const start = at - en_dash.len;
    var b = start;
    while (b > 0 and text[b - 1] & 0xc0 == 0x80) b -= 1;
    if (b > 0) b -= 1;
    while (b > 0 and text[b] & 0xc0 == 0x80) b -= 1;
    if (b < start) {
        const before = codePointAt(text, b) orelse return false;
        if (func("u_getIntPropertyValue")(before, icu.UCHAR_LINE_BREAK) == icu.U_LB_HEBREW_LETTER) return false;
    }
    return true;
}

fn codePointAt(text: []const u8, at: usize) ?u21 {
    const len = std.unicode.utf8ByteSequenceLength(text[at]) catch return null;
    if (at + len > text.len) return null;
    return std.unicode.utf8Decode(text[at .. at + len]) catch null;
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// A space, a tab or a forced break: the ends of the iterator's words.
fn isWordEnd(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n';
}

/// Give the thread's iterator `word` (held by `utext` until closed).
fn setText(word: []const u8) !void {
    var status: icu.UErrorCode = icu.U_ZERO_ERROR;
    if (iterator == null) {
        // `line-break: auto` is ICU's "normal" strictness in Blink (CSS Text 3
        // §5.3: a break before small kana and U+30FC, class CJ as ID).
        iterator = func("ubrk_open")(icu.UBRK_LINE, "und@lb=normal", null, 0, &status);
        if (status > icu.U_ZERO_ERROR) {
            iterator = null;
            return error.OutOfMemory;
        }
    }
    utext = std.mem.zeroes(icu.UText);
    utext.magic = icu.UTEXT_MAGIC;
    utext.sizeOfStruct = @sizeOf(icu.UText);
    _ = func("utext_openUTF8")(&utext, word.ptr, @intCast(word.len), &status);
    func("ubrk_setUText")(iterator.?, &utext, &status);
    if (status > icu.U_ZERO_ERROR) {
        _ = func("utext_close")(&utext);
        return error.OutOfMemory;
    }
}

fn isTableAscii(c: u8) bool {
    return c >= 0x21 and c <= 0x7e;
}

/// Blink's decision between two printable ASCII characters `before` and `after`;
/// `before_before` is the byte before `before` (0 at the start).
fn asciiBreak(before_before: u8, before: u8, after: u8) bool {
    if (before == '-' and std.ascii.isDigit(after)) return std.ascii.isAlphanumeric(before_before);
    return (ascii_breaks[before - 0x21] >> @intCast(after - 0x21)) & 1 != 0;
}

/// Whether a soft wrap may come between two printable ASCII characters, by
/// row (the character before) and bit (the one after), from '!' (0x21) to '~'.
const ascii_breaks = [_]u128{
    0x40000000400000008000080, // "!"
    0x40000000400000008000080, // "\""
    0x40000000400000008000080, // "#"
    0x0, // "$"
    0x40000000400000008000080, // "%"
    0x40000000400000008000080, // "&"
    0x0, // "'"
    0x0, // "("
    0x40000000400000008000080, // ")"
    0x40000000400000008000080, // "*"
    0x40000000400000008000080, // "+"
    0x40000000400000008000080, // ","
    0x2fffffffefffffffb9ff96f6, // "-"
    0x40000000400000008000080, // "."
    0x0, // "/"
    0x0, // "0"
    0x0, // "1"
    0x0, // "2"
    0x0, // "3"
    0x0, // "4"
    0x0, // "5"
    0x0, // "6"
    0x0, // "7"
    0x0, // "8"
    0x0, // "9"
    0x40000000400000008000080, // ":"
    0x40000000400000008000080, // ";"
    0x0, // "<"
    0x40000000400000008000080, // "="
    0x40000000400000008000080, // ">"
    0x2fffffffefffffffb9ff96bc, // "?"
    0x0, // "@"
    0x0, // "A"
    0x0, // "B"
    0x0, // "C"
    0x0, // "D"
    0x0, // "E"
    0x0, // "F"
    0x0, // "G"
    0x0, // "H"
    0x0, // "I"
    0x0, // "J"
    0x0, // "K"
    0x0, // "L"
    0x0, // "M"
    0x0, // "N"
    0x0, // "O"
    0x0, // "P"
    0x0, // "Q"
    0x0, // "R"
    0x0, // "S"
    0x0, // "T"
    0x0, // "U"
    0x0, // "V"
    0x0, // "W"
    0x0, // "X"
    0x0, // "Y"
    0x0, // "Z"
    0x0, // "["
    0x40000000400000008000080, // "\\"
    0x40000000400000008000080, // "]"
    0x0, // "^"
    0x0, // "_"
    0x0, // "`"
    0x0, // "a"
    0x0, // "b"
    0x0, // "c"
    0x0, // "d"
    0x0, // "e"
    0x0, // "f"
    0x0, // "g"
    0x0, // "h"
    0x0, // "i"
    0x0, // "j"
    0x0, // "k"
    0x0, // "l"
    0x0, // "m"
    0x0, // "n"
    0x0, // "o"
    0x0, // "p"
    0x0, // "q"
    0x0, // "r"
    0x0, // "s"
    0x0, // "t"
    0x0, // "u"
    0x0, // "v"
    0x0, // "w"
    0x0, // "x"
    0x0, // "y"
    0x0, // "z"
    0x0, // "{"
    0x40000000400000008000080, // "|"
    0x40000000400000008000080, // "}"
    0x40000000400000008000080, // "~"
};
