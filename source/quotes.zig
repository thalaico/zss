//! `quotes: auto` (CSS Content 3 §2.1): the quotation marks of the content language,
//! as Blink takes them (`LayoutLocale::GetQuotesData`): the language (BCP 47, `-` as
//! ICU's `_`) is looked up among ICU's available locales, ASCII case-insensitively,
//! then again without its last subtag, until one is found; the locale's CLDR
//! delimiters (`ulocdata_getDelimiter`: quotation start / end, alternate start /
//! end) are the two pairs when each is one UTF-16 unit. Otherwise — no language, none
//! found — the marks are “ ” ‘ ’ (Blink's `BasicQuotesData`).

const std = @import("std");
const icu = @import("icu");

/// Open and close of the outer pair, then of the inner pair.
pub const Marks = [4]u21;

pub const basic: Marks = .{ 0x201c, 0x201d, 0x2018, 0x2019 };

/// Results by language (ASCII-lowercased), for `Environment.quotes_cache`.
pub const Cache = std.StringHashMapUnmanaged(Marks);

/// The marks of language `lang` (a `lang` attribute's value; empty: none).
pub fn forLanguage(cache: *Cache, allocator: std.mem.Allocator, lang: []const u8) Marks {
    if (lang.len == 0 or lang.len > 64) return basic;
    var buf: [64]u8 = undefined;
    for (lang, 0..) |ch, i| buf[i] = if (ch == '-') '_' else std.ascii.toLower(ch);
    const key = buf[0..lang.len];
    if (cache.get(key)) |m| return m;
    const marks = lookup(key) orelse basic;
    const owned = allocator.dupe(u8, key) catch return marks;
    cache.put(allocator, owned, marks) catch allocator.free(owned);
    return marks;
}

fn lookup(normalized: []const u8) ?Marks {
    var len = normalized.len;
    while (len > 0) {
        if (forLanguageExactly(normalized[0..len])) |m| return m;
        len = std.mem.lastIndexOfScalar(u8, normalized[0..len], '_') orelse return null;
    }
    return null;
}

/// `GetQuotesDataForLanguage`: the ICU locale whose name equals `lang`.
fn forLanguageExactly(lang: []const u8) ?Marks {
    var status: icu.c.UErrorCode = icu.c.U_ZERO_ERROR;
    const locales = icu.func("uloc_openAvailableByType")(icu.c.ULOC_AVAILABLE_DEFAULT, &status) orelse return null;
    defer icu.func("uenum_close")(locales);
    if (status > icu.c.U_ZERO_ERROR) return null;
    while (true) {
        var name_len: i32 = 0;
        const name_ptr = icu.func("uenum_next")(locales, &name_len, &status) orelse return null;
        if (status > icu.c.U_ZERO_ERROR) return null;
        const name = std.mem.span(name_ptr);
        if (std.ascii.eqlIgnoreCase(name, lang)) return forIcuLocale(name_ptr);
    }
}

/// `GetQuotesDataForIcuLocale`.
fn forIcuLocale(locale: [*c]const u8) ?Marks {
    var status: icu.c.UErrorCode = icu.c.U_ZERO_ERROR;
    const data = icu.func("ulocdata_open")(locale, &status) orelse return null;
    defer icu.func("ulocdata_close")(data);
    if (status > icu.c.U_ZERO_ERROR) return null;
    const kinds = [_]c_uint{ icu.c.ULOCDATA_QUOTATION_START, icu.c.ULOCDATA_QUOTATION_END, icu.c.ULOCDATA_ALT_QUOTATION_START, icu.c.ULOCDATA_ALT_QUOTATION_END };
    var marks: Marks = undefined;
    for (kinds, 0..) |kind, i| {
        var unit: [1]u16 = undefined;
        const n = icu.func("ulocdata_getDelimiter")(data, @intCast(kind), &unit, 1, &status);
        if (status > icu.c.U_ZERO_ERROR or n != 1) return null;
        marks[i] = unit[0];
    }
    return marks;
}
