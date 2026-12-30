const std = @import("std");
const types = @import("../core/types.zig");
const themes = @import("../render/themes.zig");
const named = @import("../render/colors.zig");
const hex_util = @import("../util/hex.zig");
const contrast = @import("../util/contrast.zig");
const params = @import("params.zig");

/// shieldcn-zig — server/badge_style.zig
/// How a badge looks, from its query: colors, split halves and sizes.
pub const Style = struct {
    colors: types.ResolvedColors,
    split: bool,
    label_text: ?[]const u8,
};

/// `path_color` is the color that the provider or the static path gave.
/// `hex_buf` backs a named color, so it must live as long as the result.
pub fn resolve(query: params.BadgeParams, path_color: ?[]const u8, hex_buf: *[7]u8) Style {
    // WCAG 3.0 mode: ?wcag=3 enables APCA-compliant shade-800 colors.
    const wcag3 = isWcag3(query.wcag);

    // Effective color: ?color= query param takes precedence over path color.
    const surface_hex: ?[]const u8 =
        if (query.color orelse path_color) |c| named.resolve(c, wcag3, hex_buf) else null;

    var colors = themes.resolveTheme(query.variant, query.mode, query.theme, surface_hex, null, query.value_color);

    // Apply the color to the whole badge, as upstream does. `split=true` keeps two halves.
    // branded already used it, destructive is always red, and outline and ghost have
    // no surface to fill, so there it colors the border or the message.
    // labelColor paints the label's half, so it implies two halves.
    const split = query.split or query.label_color != null;
    if (query.variant != .branded and query.variant != .destructive) {
        if (surface_hex) |hex| {
            paint(&colors, query, hex, split, wcag3);
        } else if (split) {
            // Split mode without a path color: label bg = secondary, value bg = border.
            colors.label_bg = "#27272a";
            colors.value_bg = "#3f3f46";
            colors.label_fg = "#fafafa";
            colors.value_fg = "#fafafa";
        }
    }

    var label_text = query.label_text_color;
    if (query.label_color) |hex| {
        colors.label_bg = hex;
        if (label_text == null) if (hex_util.parseHex(hex)) |rgb| {
            label_text = contrast.autoForeground(rgb);
        };
    }
    return .{ .colors = colors, .split = split, .label_text = label_text };
}

fn paint(colors: *types.ResolvedColors, query: params.BadgeParams, hex: []const u8, split: bool, wcag3: bool) void {
    const no_surface = !split and (query.variant == .outline or query.variant == .ghost);
    if (no_surface) {
        if (query.variant == .outline) colors.border = hex;
        if (query.variant == .ghost and query.value_color == null) colors.value_fg = hex;
    } else {
        colors.label_bg = if (split) "#27272a" else hex;
        colors.value_bg = hex;
        if (hex_util.parseHex(hex)) |rgb| {
            colors.label_fg = if (wcag3) contrast.autoForegroundApca(rgb) else contrast.autoForeground(rgb);
            if (query.value_color == null) colors.value_fg = colors.label_fg;
        }
    }
}

/// Check if ?wcag=3 is set (WCAG 3.0 APCA compliance mode).
fn isWcag3(wcag: ?[]const u8) bool {
    if (wcag) |w| {
        return std.mem.eql(u8, w, "3") or std.ascii.eqlIgnoreCase(w, "3") or
            std.ascii.eqlIgnoreCase(w, "true");
    }
    return false;
}

/// The fields that a single badge and a group member take from the query alike.
pub fn baseConfig(
    query: params.BadgeParams,
    label: []const u8,
    value: []const u8,
    colors: types.ResolvedColors,
) types.BadgeConfig {
    const preset = types.getSizePreset(query.size);
    return .{
        .label = label,
        .value = value,
        .colors = colors,
        .style = query.variant,
        .size = query.size,
        .mode = query.mode,
        .font = query.font,
        .split = query.split,
        .status_dot = query.status_dot,
        .label_opacity = query.label_opacity,
        .height = query.height orelse preset.height,
        .font_size = query.font_size orelse preset.font_size,
        .radius = query.radius orelse preset.radius,
        .pad_x = query.pad_x orelse preset.pad_x,
        .icon_size = query.icon_size orelse preset.icon_size,
        .gap = query.gap orelse preset.gap,
        .label_gap = query.label_gap orelse preset.label_gap,
        .brand_color = query.color,
        .gradient = query.gradient,
    };
}
