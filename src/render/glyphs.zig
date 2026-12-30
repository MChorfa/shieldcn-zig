const std = @import("std");
const types = @import("../core/types.zig");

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
        if (code >= 0x20 and code <= 0x7E) return self.ascii[code - 0x20];
        const at = std.sort.binarySearch(Extra, self.more, code, struct {
            fn order(want: u21, e: Extra) std.math.Order {
                return std.math.order(want, e.code);
            }
        }.order);
        return if (at) |i| self.more[i].glyph else self.ascii['?' - 0x20];
    }

    /// Distance from the vertical centre of a badge to the text baseline, per pixel of font size.
    pub fn baselineRatio(self: *const Font) f32 {
        return @as(f32, @floatFromInt(self.ascent - self.descent)) / @as(f32, @floatFromInt(2 * self.units_per_em));
    }
};

/// Iterate over characters, not bytes. Text that is not UTF-8 reads as a single `?`.
pub fn characters(text: []const u8) std.unicode.Utf8Iterator {
    const view = std.unicode.Utf8View.init(text) catch std.unicode.Utf8View.initUnchecked("?");
    return view.iterator();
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
        var it = characters("àâäçéèêëîïôöùûüÿœæÀÂÇÉÈÊËÎÏÔÙÛÜŒÆ«»’–—…€°");
        while (it.nextCodepoint()) |c| {
            try std.testing.expect(font.get(c).path.len > 0);
            try std.testing.expect(font.get(c).path.ptr != missing.path.ptr);
        }
        for (font.more[0 .. font.more.len - 1], font.more[1..]) |a, b| try std.testing.expect(a.code < b.code);
    }
}

test "characters does not trust its input" {
    var it = characters("\xff\xfe");
    try std.testing.expectEqual('?', it.nextCodepoint().?);
    try std.testing.expectEqual(null, it.nextCodepoint());
}
