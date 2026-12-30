const std = @import("std");
const types = @import("../core/types.zig");
const glyphs = @import("glyphs.zig");
const svg_text = @import("svg_text.zig");

/// shieldcn-zig — render/svg_layout.zig
/// Where each part of a single badge goes, in SVG user units.
pub const Layout = struct {
    total_w: f32,
    total_h: f32,
    h: u32,
    fs: u32,
    r: u32,
    icon_sz: u32,
    gap: u32,
    label_section_w: f32,
    mid_gap: f32,
    left_padding: f32,
};

pub fn computeLayout(config: types.BadgeConfig) Layout {
    const fs = config.font_size;
    const gap: f32 = @floatFromInt(config.gap);

    // Glyph advance widths, so that the layout matches the drawn text.
    const font = glyphs.forFont(config.font);
    const label_w = svg_text.measureGlyphWidth(font, config.label, fs);
    const value_w = svg_text.measureGlyphWidth(font, config.value, fs);

    const has_icon = config.icon != null or config.icon_paths != null;
    const icon_block_w: f32 = if (has_icon) @as(f32, @floatFromInt(config.icon_size)) + gap else 0;
    const dot_block_w: f32 = if (config.status_dot) dotRadius(fs) * 2 + gap else 0;

    const padding: f32 = @floatFromInt(config.pad_x);
    const mid_gap: f32 = if (config.label.len == 0) 0 else @floatFromInt(config.label_gap);

    const label_section_w = padding + dot_block_w + icon_block_w + label_w + mid_gap / 2;
    const value_section_w = mid_gap / 2 + value_w + padding;

    return .{
        .total_w = label_section_w + value_section_w,
        .total_h = @floatFromInt(config.height),
        .h = config.height,
        .fs = fs,
        .r = config.radius,
        .icon_sz = config.icon_size,
        .gap = config.gap,
        .label_section_w = label_section_w,
        .mid_gap = mid_gap,
        .left_padding = padding,
    };
}

pub fn dotRadius(font_size: u32) f32 {
    return @as(f32, @floatFromInt(font_size)) * 0.25;
}

/// Total badge width in SVG user units (float).
pub fn badgeWidth(config: types.BadgeConfig) f32 {
    return computeLayout(config).total_w;
}

/// Total badge height in pixels.
pub fn badgeHeight(config: types.BadgeConfig) u32 {
    return config.height;
}
