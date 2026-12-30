const std = @import("std");
const types = @import("../core/types.zig");
const svg_layout = @import("svg_layout.zig");
const svg_text = @import("svg_text.zig");
const svg_markup = @import("svg_markup.zig");

/// shieldcn-zig — render/svg.zig
/// Pure SVG XML builder for single badges. Other files import this one.
///
/// Text is vectorized: each character is emitted as a `<path>` glyph
/// extracted from an embedded font table (see `glyphs.zig`), matching
/// upstream shieldcn's Satori-style output. This makes badges
/// font-independent — they render identically everywhere (GitHub, browsers,
/// image viewers) without relying on the viewer having Inter installed.
///
/// `renderBadgeSvg` emits a complete `<svg>` document for one badge.
/// `renderBadgeInner` emits the clip path + clipped content for one badge
/// wrapped in a `<g transform="translate(0,y)">`, with a caller-supplied
/// `id_suffix` so multiple badges can share one SVG document without
/// `clipPath id` collisions. `renderBadgeGroupSvg` composes N inner badges
/// into a single stacked `<svg>` (see `group.zig`).
pub const badgeWidth = svg_layout.badgeWidth;
pub const badgeHeight = svg_layout.badgeHeight;
pub const renderGlyphText = svg_text.renderGlyphText;
pub const measureGlyphWidth = svg_text.measureGlyphWidth;
pub const computeBaselineY = svg_text.computeBaselineY;
pub const renderBadgeInner = svg_markup.renderBadgeInner;

// ------------------------------------------------------------------
// Single badge render: emit SVG XML into an ArrayList(u8)
// ------------------------------------------------------------------

pub fn renderBadgeSvg(
    allocator: std.mem.Allocator,
    config: types.BadgeConfig,
) ![]const u8 {
    const box = svg_layout.computeLayout(config);
    var list: std.ArrayList(u8) = .empty;
    errdefer list.deinit(allocator);

    // SVG header — minimal, matching upstream shieldcn structure.
    // No role/aria-label/title (upstream doesn't include them).
    try list.print(
        allocator,
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"{d:.0}\" height=\"{d}\" viewBox=\"0 0 {d:.0} {d}\">",
        .{ box.total_w, box.h, box.total_w, box.h },
    );

    const inner = try renderBadgeInner(allocator, config, "", 0);
    defer allocator.free(inner);
    try list.appendSlice(allocator, inner);

    try list.appendSlice(allocator, "</svg>");

    return try list.toOwnedSlice(allocator);
}

// ------------------------------------------------------------------
// Convenience: render from resolved colors directly
// ------------------------------------------------------------------

pub fn renderSimple(
    allocator: std.mem.Allocator,
    label: []const u8,
    value: []const u8,
    colors: types.ResolvedColors,
) ![]const u8 {
    const config = types.BadgeConfig{
        .label = label,
        .value = value,
        .colors = colors,
    };
    return try renderBadgeSvg(allocator, config);
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "renderSimple produces valid SVG" {
    const allocator = std.testing.allocator;
    const colors = types.ResolvedColors{
        .label_bg = "#27272a",
        .label_fg = "#fafafa",
        .value_bg = "#27272a",
        .value_fg = "#fafafa",
        .border = null,
    };
    const svg = try renderSimple(allocator, "npm", "v1.0.0", colors);
    defer allocator.free(svg);

    try std.testing.expect(std.mem.startsWith(u8, svg, "<svg"));
    // Text is vectorized as <path> glyphs — check for path elements, not text
    try std.testing.expect(std.mem.indexOf(u8, svg, "<path") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "<text") == null);
    // viewBox should be present
    try std.testing.expect(std.mem.indexOf(u8, svg, "viewBox") != null);
    // Single-surface mode: no clipPath (background is a rounded path)
    try std.testing.expect(std.mem.indexOf(u8, svg, "clipPath") == null);
    // No accessibility attributes (matching upstream)
    try std.testing.expect(std.mem.indexOf(u8, svg, "role=") == null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "aria-label=") == null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "<title>") == null);
}

test "renderBadgeSvg with split mode" {
    const allocator = std.testing.allocator;
    const colors = types.ResolvedColors{
        .label_bg = "#27272a",
        .label_fg = "#a1a1aa",
        .value_bg = "#22c55e",
        .value_fg = "#ffffff",
        .border = null,
    };
    const config = types.BadgeConfig{
        .label = "build",
        .value = "passing",
        .colors = colors,
        .split = true,
        .status_color = "#22c55e",
        .status_dot = true,
    };
    const svg = try renderBadgeSvg(allocator, config);
    defer allocator.free(svg);

    try std.testing.expect(std.mem.indexOf(u8, svg, "clip-path") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "circle") != null);
}

test "renderBadgeInner uses unique clip id in split mode" {
    const allocator = std.testing.allocator;
    const colors = types.ResolvedColors{
        .label_bg = "#27272a",
        .label_fg = "#fafafa",
        .value_bg = "#27272a",
        .value_fg = "#fafafa",
        .border = null,
    };
    const config = types.BadgeConfig{
        .label = "a",
        .value = "b",
        .colors = colors,
        .split = true,
    };
    const inner = try renderBadgeInner(allocator, config, "_2", 40);
    defer allocator.free(inner);

    // Split mode uses clipPath with satori naming for rounded corners
    try std.testing.expect(std.mem.indexOf(u8, inner, "id=\"satori_cp-id_2\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, inner, "url(#satori_cp-id_2)") != null);
    try std.testing.expect(std.mem.indexOf(u8, inner, "satori_om-id_2") != null);
    // y_offset > 0 emits transform wrapper
    try std.testing.expect(std.mem.indexOf(u8, inner, "translate(0,40)") != null);
}

test "renderBadgeInner single-surface has no clipPath" {
    const allocator = std.testing.allocator;
    const colors = types.ResolvedColors{
        .label_bg = "#16a34a",
        .label_fg = "#fff",
        .value_bg = "#16a34a",
        .value_fg = "#fff",
        .border = null,
    };
    const config = types.BadgeConfig{
        .label = "build",
        .value = "passing",
        .colors = colors,
    };
    const inner = try renderBadgeInner(allocator, config, "", 0);
    defer allocator.free(inner);

    // Single-surface mode: no clipPath, no transform wrapper group
    try std.testing.expect(std.mem.indexOf(u8, inner, "clipPath") == null);
    try std.testing.expect(std.mem.indexOf(u8, inner, "clip-path") == null);
    // No wrapper <g transform="translate(0,...)"> (glyph paths still use transform)
    try std.testing.expect(std.mem.indexOf(u8, inner, "<g transform=\"translate(0,") == null);
    // Background path should be directly present
    try std.testing.expect(std.mem.indexOf(u8, inner, "<path fill=\"#16a34a\"") != null);
}
