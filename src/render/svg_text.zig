const std = @import("std");
const glyphs = @import("glyphs.zig");

/// shieldcn-zig — render/svg_text.zig
/// Text as vector paths: drawing, measuring and vertical placement.
///
/// Render a text string as vectorized `<path>` glyphs.
/// Each character is looked up in the embedded glyph table and emitted
/// as a `<path>` with a translate transform. This matches upstream
/// shieldcn's Satori-style output — badges are font-independent.
///
/// `x` is the starting X position (left edge of first glyph).
/// `y` is the text baseline in SVG coordinates.
/// `font_size` is the desired pixel size.
/// `fill` is the fill color.
/// `opacity` is the fill-opacity (0.0–1.0), or null for no opacity.
pub fn renderGlyphText(
    list: *std.ArrayList(u8),
    allocator: std.mem.Allocator,
    font: *const glyphs.Font,
    text: []const u8,
    x: f32,
    y: f32,
    font_size: u32,
    fill: []const u8,
    opacity: ?f32,
) !void {
    const scale = @as(f32, @floatFromInt(font_size)) / @as(f32, @floatFromInt(font.units_per_em));
    var pen_x = x;

    // Upstream emits a bare <g> with no attributes; fill/opacity live on each <path>.
    var op_buf: [8]u8 = undefined;
    const op_str = formatOpacity(&op_buf, opacity);

    var it = glyphs.characters(font, text);
    while (it.nextCodepoint()) |c| {
        const glyph = font.get(c);

        if (glyph.path.len > 0) {
            // Emit glyph path with fill/opacity on the path itself (matching upstream).
            if (op_str.len > 0) {
                try list.print(
                    allocator,
                    "<path fill=\"{s}\" fill-opacity=\"{s}\" d=\"{s}\" transform=\"translate({d:.1},{d:.1}) scale({d:.5})\"/>",
                    .{ fill, op_str, glyph.path, pen_x, y, scale },
                );
            } else {
                try list.print(
                    allocator,
                    "<path fill=\"{s}\" d=\"{s}\" transform=\"translate({d:.1},{d:.1}) scale({d:.5})\"/>",
                    .{ fill, glyph.path, pen_x, y, scale },
                );
            }
        }

        // Advance pen by the glyph's advance width
        pen_x += @as(f32, @floatFromInt(glyph.advance_width)) * scale;
    }
}

/// `.7` rather than `0.70`, as upstream writes it. Empty when no attribute is needed.
fn formatOpacity(buf: *[8]u8, opacity: ?f32) []const u8 {
    if (opacity) |op| {
        if (op < 1.0) {
            const s = std.fmt.bufPrint(buf, "{d:.1}", .{op}) catch "0.7";
            return if (s.len > 0 and s[0] == '0') s[1..] else s;
        }
    }
    return "";
}

/// Measure the width of a text string using glyph advance widths.
pub fn measureGlyphWidth(font: *const glyphs.Font, text: []const u8, font_size: u32) f32 {
    const scale = @as(f32, @floatFromInt(font_size)) / @as(f32, @floatFromInt(font.units_per_em));
    var width: f32 = 0;
    var it = glyphs.characters(font, text);
    while (it.nextCodepoint()) |c| {
        const glyph = font.get(c);
        width += @as(f32, @floatFromInt(glyph.advance_width)) * scale;
    }
    return width;
}

/// Compute the text baseline Y position for vertically centered text.
/// Uses the font's baseline offset ratio for accurate centering.
pub fn computeBaselineY(font: *const glyphs.Font, height: u32, font_size: u32) f32 {
    return @as(f32, @floatFromInt(height)) / 2 + @as(f32, @floatFromInt(font_size)) * font.baselineRatio();
}
