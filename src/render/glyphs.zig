const std = @import("std");
const types = @import("../core/types.zig");
const compositions = @import("compose.zig");

/// shieldcn-zig — render/glyphs.zig
/// The three embedded fonts, as vector outlines for Western European text.
pub const Glyph = struct {
    advance_width: u32,
    path: []const u8,
};

pub const Font = struct {
    units_per_em: u32,
    ascent: u32,
    descent: u32,
    /// Indexed by code point minus 0x20.
    ascii: []const Glyph,
    /// Everything else, sorted by code point.
    more: []const Extra,

    pub const Extra = struct { code: u21, glyph: Glyph };

    /// A character the font lacks is drawn as `?`, so that it is not lost silently.
    pub fn get(self: *const Font, code: u21) Glyph {
        return self.find(code) orelse self.ascii['?' - 0x20];
    }

    fn find(self: *const Font, code: u21) ?Glyph {
        if (code >= 0x20 and code <= 0x7E) return self.ascii[code - 0x20];
        const at = std.sort.binarySearch(Extra, self.more, code, struct {
            fn order(want: u21, e: Extra) std.math.Order {
                return std.math.order(want, e.code);
            }
        }.order);
        return if (at) |i| self.more[i].glyph else null;
    }

    /// Distance from the vertical centre of a badge to the text baseline, per pixel of font size.
    pub fn baselineRatio(self: *const Font) f32 {
        return @as(f32, @floatFromInt(self.ascent - self.descent)) / @as(f32, @floatFromInt(2 * self.units_per_em));
    }
};

/// Iterate over characters, not bytes. A letter and the combining mark after it (macOS often
/// writes `é` that way) read as one character if the font can draw it.
/// Text that is not UTF-8 reads as a single `?`.
pub fn characters(font: *const Font, text: []const u8) Characters {
    const view = std.unicode.Utf8View.init(text) catch std.unicode.Utf8View.initUnchecked("?");
    return .{ .font = font, .code_points = view.iterator() };
}

pub const Characters = struct {
    font: *const Font,
    code_points: std.unicode.Utf8Iterator,

    pub fn nextCodepoint(self: *Characters) ?u21 {
        var code = self.code_points.nextCodepoint() orelse return null;
        // Take marks while there is a glyph for the result. A mark left over is read next.
        while (true) {
            var ahead = self.code_points;
            const mark = ahead.nextCodepoint() orelse return code;
            const joined = compose(code, mark) orelse return code;
            if (self.font.find(joined) == null) return code;
            code = joined;
            self.code_points = ahead;
        }
    }
};

fn compose(base: u21, mark: u21) ?u21 {
    for (compositions.pairs) |pair| {
        if (pair[0] == base and pair[1] == mark) return pair[2];
    }
    return null;
}

pub fn forFont(font: types.BadgeFont) *const Font {
    return switch (font) {
        .inter => &@import("fonts/inter.zig").font,
        .geist => &@import("fonts/geist.zig").font,
        .geist_mono => &@import("fonts/geist_mono.zig").font,
    };
}

test "every font covers French, and unknown characters show" {
    for ([_]types.BadgeFont{ .inter, .geist, .geist_mono }) |name| {
        const font = forFont(name);
        const missing = font.get(0x4E2D); // a Chinese character
        try std.testing.expectEqualStrings(font.get('?').path, missing.path);
        var it = characters(font, "àâäçéèêëîïôöùûüÿœæÀÂÇÉÈÊËÎÏÔÙÛÜŒÆ«»’–—…€°");
        while (it.nextCodepoint()) |c| {
            try std.testing.expect(font.get(c).path.len > 0);
            try std.testing.expect(font.get(c).path.ptr != missing.path.ptr);
        }
        for (font.more[0 .. font.more.len - 1], font.more[1..]) |a, b| try std.testing.expect(a.code < b.code);
    }
}

test "characters does not trust its input" {
    var it = characters(forFont(.inter), "\xff\xfe");
    try std.testing.expectEqual('?', it.nextCodepoint().?);
    try std.testing.expectEqual(null, it.nextCodepoint());
}

fn expectSameBadge(font: types.BadgeFont, composed: []const u8, decomposed: []const u8) !void {
    const svg = @import("svg.zig");
    const png = @import("png.zig");
    const allocator = std.testing.allocator;
    const colors: types.ResolvedColors = .{
        .label_bg = "#166534",
        .label_fg = "#fff",
        .value_bg = "#1e40af",
        .value_fg = "#fff",
        .border = null,
    };
    const a: types.BadgeConfig = .{ .label = composed, .value = composed, .font = font, .colors = colors };
    const b: types.BadgeConfig = .{ .label = decomposed, .value = decomposed, .font = font, .colors = colors };
    inline for (.{ svg.renderBadgeSvg, png.renderBadgePng }) |render| {
        const want = try render(allocator, a);
        defer allocator.free(want);
        const got = try render(allocator, b);
        defer allocator.free(got);
        try std.testing.expectEqualSlices(u8, want, got);
    }
}

test "decomposed French draws the same badge as precomposed" {
    const composed = "Déjà reçu: à l'Île où Noël coûte, ÇA HÂTE ÊTRE FÛT À ÉTÉ Ïambe ÿ";
    const decomposed = "De\u{301}ja\u{300} rec\u{327}u: a\u{300} l'I\u{302}le ou\u{300} Noe\u{308}l cou\u{302}te, " ++
        "C\u{327}A HA\u{302}TE E\u{302}TRE FU\u{302}T A\u{300} E\u{301}TE\u{301} I\u{308}ambe y\u{308}";
    try std.testing.expect(!std.mem.eql(u8, composed, decomposed));
    for ([_]types.BadgeFont{ .inter, .geist, .geist_mono }) |font| {
        try expectSameBadge(font, composed, decomposed);
    }
}

fn expectCharacters(font: types.BadgeFont, text: []const u8, want: []const u21) !void {
    var it = characters(forFont(font), text);
    for (want) |code| try std.testing.expectEqual(code, it.nextCodepoint());
    try std.testing.expectEqual(null, it.nextCodepoint());
}

test "a mark that cannot be composed is kept, and drawn as ?" {
    try expectCharacters(.inter, "e\u{301}", &.{'é'});
    try expectCharacters(.inter, "e\u{301}\u{301}", &.{ 'é', 0x301 });
    try expectCharacters(.geist, "c\u{327}\u{301}e\u{301}", &.{ 'ç', 0x301, 'é' });
    try expectCharacters(.inter, "c\u{327}\u{301}e\u{301}", &.{ 0x1E09, 'é' });
    try expectCharacters(.inter, "é\u{301}", &.{ 'é', 0x301 });
    try expectCharacters(.inter, "\u{301}e\u{301}", &.{ 0x301, 'é' });
    try expectCharacters(.inter, "x\u{301}y", &.{ 'x', 0x301, 'y' });
    try expectCharacters(.inter, "e", &.{'e'});
    try expectCharacters(.inter, "", &.{});
    try expectCharacters(.inter, "e\u{301}\xff", &.{'?'});
    const font = forFont(.inter);
    try std.testing.expectEqualStrings(font.get('?').path, font.get(0x301).path);
}

test "a mark is composed when that font can draw the result" {
    // Vietnamese e with circumflex and acute. Inter and Geist Mono have it, Geist does not.
    try expectCharacters(.inter, "e\u{302}\u{301}", &.{0x1EBF});
    try expectCharacters(.geist_mono, "e\u{302}\u{301}", &.{0x1EBF});
    try expectCharacters(.geist, "e\u{302}\u{301}", &.{ 'ê', 0x301 });
}

test "every character a font can draw also works as a letter and a mark" {
    var joined = [_]usize{ 0, 0, 0 };
    for ([_]types.BadgeFont{ .inter, .geist, .geist_mono }, &joined) |name, *count| {
        for (compositions.pairs) |pair| {
            if (forFont(name).find(pair[2]) == null) continue;
            var text: [8]u8 = undefined;
            var len: usize = try std.unicode.utf8Encode(pair[0], &text);
            len += try std.unicode.utf8Encode(pair[1], text[len..]);
            try expectCharacters(name, text[0..len], &.{pair[2]});
            count.* += 1;
        }
    }
    // No entry is there for nothing: some font draws each of them.
    try std.testing.expectEqual(compositions.pairs.len, @max(joined[0], joined[1], joined[2]));
}
