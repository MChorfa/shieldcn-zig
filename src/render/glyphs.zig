/// shieldcn-zig — render/glyphs.zig
/// The three embedded fonts, as vector outlines for printable ASCII.
const types = @import("../core/types.zig");

pub const Glyph = struct {
    advance_width: u32,
    path: []const u8,
};

pub const Font = struct {
    units_per_em: u32,
    ascent: u32,
    descent: u32,
    /// Indexed by character code minus 0x20.
    glyphs: []const Glyph,

    /// Returns null for anything outside printable ASCII.
    pub fn get(self: *const Font, c: u8) ?Glyph {
        if (c < 0x20 or c > 0x7E) return null;
        return self.glyphs[c - 0x20];
    }

    /// Distance from the vertical centre of a badge to the text baseline, per pixel of font size.
    pub fn baselineRatio(self: *const Font) f32 {
        return @as(f32, @floatFromInt(self.ascent - self.descent)) / @as(f32, @floatFromInt(2 * self.units_per_em));
    }
};

pub fn forFont(font: types.BadgeFont) *const Font {
    return switch (font) {
        .inter => &@import("fonts/inter.zig").font,
        .geist => &@import("fonts/geist.zig").font,
        .geist_mono => &@import("fonts/geist_mono.zig").font,
    };
}
