const std = @import("std");
const types = @import("../core/types.zig");
const glyphs = @import("glyphs.zig");
const svg_layout = @import("svg_layout.zig");
const svg_text = @import("svg_text.zig");
const paint = @import("paint.zig");

/// shieldcn-zig — render/svg_markup.zig
/// The elements of one badge, written in document order: background,
/// status dot, icon, label and value.
const Layout = svg_layout.Layout;
const Buffer = std.ArrayList(u8);

/// Clip path + clipped content of one badge, inside a translated `<g>` when
/// `y_offset` > 0. The caller picks an `id_suffix` that is unique in the document.
pub fn renderBadgeInner(
    allocator: std.mem.Allocator,
    config: types.BadgeConfig,
    id_suffix: []const u8,
    y_offset: u32,
) ![]const u8 {
    const layout = svg_layout.computeLayout(config);
    var list: Buffer = .empty;
    errdefer list.deinit(allocator);

    // Only emit transform wrapper when y_offset > 0 (group rendering).
    // For single badges, flatten structure to match upstream.
    const has_transform = y_offset > 0;
    if (has_transform) {
        try list.print(allocator, "<g transform=\"translate(0,{d})\">", .{y_offset});
    }

    try writeBackground(&list, allocator, config, layout, id_suffix);

    var x = layout.left_padding;
    if (config.status_dot) {
        const dot_advance = try writeStatusDot(&list, allocator, config, layout, x);
        x += dot_advance;
    }
    const icon_advance = try writeIcon(&list, allocator, config, layout, x);
    x += icon_advance;

    // Baseline position: vertically center the text using actual font metrics.
    // baseline_y = badge_center + font_size * (ascent - descent) / (2 * upem)
    const font = glyphs.forFont(config.font);
    const baseline_y = svg_text.computeBaselineY(font, layout.h, layout.fs);
    try writeLabel(&list, allocator, config, layout, font, x, baseline_y);
    try writeValue(&list, allocator, config, layout, font, baseline_y, id_suffix);

    // Close transform group (if present)
    if (has_transform) {
        try list.appendSlice(allocator, "</g>");
    }

    return try list.toOwnedSlice(allocator);
}

/// A gradient spans the whole badge, so split mode then has no halves to draw.
fn halves(config: types.BadgeConfig) bool {
    return config.split and config.gradient == null;
}

/// With `halves` this draws the label's half and leaves its `<g>` open for the text.
fn writeBackground(
    list: *Buffer,
    allocator: std.mem.Allocator,
    config: types.BadgeConfig,
    layout: Layout,
    id_suffix: []const u8,
) !void {
    if (config.gradient) |*gradient| {
        try writeGradientSurface(list, allocator, config, gradient, layout, id_suffix);
    } else if (config.split) {
        try writeSplitBackground(list, allocator, config.colors.label_bg, layout, id_suffix);
    } else if (config.style == .outline) {
        try writeOutline(list, allocator, config.colors.border orelse "#3f3f46", layout, id_suffix);
    } else if (config.style == .ghost) {
        // Ghost variant: no background path at all — text renders directly.
    } else {
        try writeSurface(list, allocator, config.colors, layout);
    }
}

/// Upstream paints the gradient behind every variant, and keeps the variant's border.
fn writeGradientSurface(
    list: *Buffer,
    allocator: std.mem.Allocator,
    config: types.BadgeConfig,
    gradient: *const types.Gradient,
    layout: Layout,
    id_suffix: []const u8,
) !void {
    const line = paint.gradientLine(gradient.angle, layout.total_w, @floatFromInt(layout.h));
    try list.print(
        allocator,
        "<defs><linearGradient id=\"gradient{s}\" gradientUnits=\"userSpaceOnUse\"" ++
            " x1=\"{d:.3}\" y1=\"{d:.3}\" x2=\"{d:.3}\" y2=\"{d:.3}\">",
        .{ id_suffix, line[0], line[1], line[2], line[3] },
    );
    const last: f32 = @floatFromInt(gradient.count - 1);
    for (gradient.colors(), 0..) |c, i| {
        try list.print(
            allocator,
            "<stop offset=\"{d:.4}\" stop-color=\"#{x:0>2}{x:0>2}{x:0>2}\"/>",
            .{ @as(f32, @floatFromInt(i)) / last, c.r, c.g, c.b },
        );
    }
    try list.appendSlice(allocator, "</linearGradient></defs>");

    const url = try std.fmt.allocPrint(allocator, "url(#gradient{s})", .{id_suffix});
    defer allocator.free(url);
    const outline = config.style == .outline and !config.split;
    var colors = config.colors;
    colors.label_bg = url;
    if (outline or config.split) colors.border = null;
    try writeSurface(list, allocator, colors, layout);
    if (outline) try writeOutline(list, allocator, config.colors.border orelse "#3f3f46", layout, id_suffix);
}

/// Where the last corner arc starts along one side.
fn arcStart(side: f32, r: f32) f32 {
    return if (side - r < r) r else side - r;
}

/// The `d` of a rounded rectangle: both clip paths and the plain background.
fn writeRoundedPath(list: *Buffer, allocator: std.mem.Allocator, w: f32, h: f32, r: f32) !void {
    const wr = arcStart(w, r);
    const hr = arcStart(h, r);
    try list.print(
        allocator,
        "M{d:.0} 0H{d:.0}A{d:.0} {d:.0} 0 0 1 {d:.0} {d:.0}V{d:.0}A{d:.0} {d:.0} 0 0 1 {d:.0} {d:.0}H{d:.0}A{d:.0} {d:.0} 0 0 1 0 {d:.0}V{d:.0}A{d:.0} {d:.0} 0 0 1 {d:.0} 0",
        .{ r, wr, r, r, w, r, hr, r, r, wr, h, r, r, r, hr, r, r, r, r },
    );
}

/// Upstream uses a rounded <path> clipPath + a <mask> element.
/// Structure: clipPath, mask, label bg, <g>label text</g>, value bg, <g>value text</g>
fn writeSplitBackground(
    list: *Buffer,
    allocator: std.mem.Allocator,
    label_bg: []const u8,
    layout: Layout,
    id_suffix: []const u8,
) !void {
    const w = layout.total_w;
    const h: f32 = @floatFromInt(layout.h);
    const r: f32 = @floatFromInt(layout.r);

    // clipPath with rounded path geometry (matches non-split background path).
    try list.print(allocator, "<clipPath id=\"satori_cp-id{s}\"><path d=\"", .{id_suffix});
    try writeRoundedPath(list, allocator, w, h, r);
    try list.appendSlice(allocator, "\"/></clipPath>");
    // mask element covering the full badge area.
    try list.print(
        allocator,
        "<mask id=\"satori_om-id{s}\"><path fill=\"#fff\" d=\"M0 0H{d:.0}V{d:.0}H0z\"/></mask>",
        .{ id_suffix, w, h },
    );

    // Label section background rect (clipped + masked).
    try list.print(
        allocator,
        "<path fill=\"{s}\" d=\"M0 0H{d:.0}V{d:.0}H0z\" clip-path=\"url(#satori_cp-id{s})\" mask=\"url(#satori_om-id{s})\"/>",
        .{ label_bg, layout.label_section_w, h, id_suffix, id_suffix },
    );
    try openClippedGroup(list, allocator, id_suffix);
}

fn openClippedGroup(list: *Buffer, allocator: std.mem.Allocator, id_suffix: []const u8) !void {
    try list.print(
        allocator,
        "<g clip-path=\"url(#satori_cp-id{s})\" mask=\"url(#satori_om-id{s})\">",
        .{ id_suffix, id_suffix },
    );
}

/// Outline variant: fill="none" with 2px stroke, clipPath for rounded corners.
/// Upstream uses <defs><clipPath id="satori_bc-id"> + inset stroke path.
fn writeOutline(
    list: *Buffer,
    allocator: std.mem.Allocator,
    border: []const u8,
    layout: Layout,
    id_suffix: []const u8,
) !void {
    const w = layout.total_w;
    const h: f32 = @floatFromInt(layout.h);
    const r: f32 = @floatFromInt(layout.r);
    const wr = arcStart(w, r);
    const hr = arcStart(h, r);
    const inset: f32 = 1.8; // half of stroke-width=2, approximately

    // clipPath with standard rounded path geometry.
    try list.print(allocator, "<defs><clipPath id=\"satori_bc-id{s}\"><path d=\"", .{id_suffix});
    try writeRoundedPath(list, allocator, w, h, r);
    try list.appendSlice(allocator, "\"/></clipPath></defs>");
    // Stroke path: inset by 1.8px, with clip-path.
    try list.print(
        allocator,
        "<path fill=\"none\" stroke=\"{s}\" stroke-width=\"2\" d=\"M{d:.1} {d:.1}A{d:.0} {d:.0} 0 0 1 {d:.0} 0H{d:.0}A{d:.0} {d:.0} 0 0 1 {d:.0} {d:.0}V{d:.0}A{d:.0} {d:.0} 0 0 1 {d:.0} {d:.0}H{d:.0}A{d:.0} {d:.0} 0 0 1 0 {d:.0}V{d:.0}A{d:.0} {d:.0} 0 0 1 {d:.1} {d:.1}\" clip-path=\"url(#satori_bc-id{s})\"/>",
        .{
            border, inset, inset, r,         r, r, wr, r, r, w, r, hr, r, r, wr, h, r, r, r, hr, r, r,
            r,      inset, inset, id_suffix,
        },
    );
}

/// Single-surface: one rounded <path> directly under svg (no clipPath).
/// Matches upstream shieldcn geometry: <path fill="..." d="M6 0H...A6 6..."/>
fn writeSurface(
    list: *Buffer,
    allocator: std.mem.Allocator,
    colors: types.ResolvedColors,
    layout: Layout,
) !void {
    const h: f32 = @floatFromInt(layout.h);
    const r: f32 = @floatFromInt(layout.r);
    try list.print(allocator, "<path fill=\"{s}\" d=\"", .{colors.label_bg});
    try writeRoundedPath(list, allocator, layout.total_w, h, r);
    try list.appendSlice(allocator, "\"");
    if (colors.border) |b| {
        try list.print(allocator, " stroke=\"{s}\" stroke-width=\"1\"", .{b});
    }
    try list.appendSlice(allocator, "/>");
}

/// Returns how far the content after the dot moves right.
fn writeStatusDot(
    list: *Buffer,
    allocator: std.mem.Allocator,
    config: types.BadgeConfig,
    layout: Layout,
    x: f32,
) !f32 {
    const dot_color = config.status_color orelse "#22c55e";
    const dot_r = svg_layout.dotRadius(layout.fs);
    const dot_cy = layout.total_h / 2;
    try list.print(
        allocator,
        "<circle cx=\"{d:.1}\" cy=\"{d:.1}\" r=\"{d:.1}\" fill=\"{s}\"/>",
        .{ x + dot_r, dot_cy, dot_r, dot_color },
    );
    return dot_r * 2 + @as(f32, @floatFromInt(layout.gap));
}

/// Upstream places icons at x=12, not pad_x=16. Returns how far the text moves right.
/// Multi-path embedded icons render each path with its own fill.
fn writeIcon(
    list: *Buffer,
    allocator: std.mem.Allocator,
    config: types.BadgeConfig,
    layout: Layout,
    x: f32,
) !f32 {
    if (config.icon_paths == null and config.icon == null) return 0;

    const place: IconPlace = .{
        .x = if (config.status_dot) x else 12.0,
        .y = (layout.total_h - @as(f32, @floatFromInt(layout.icon_sz))) / 2,
        .scale = @as(f32, @floatFromInt(layout.icon_sz)) / config.icon_viewbox_size,
        .opacity = config.icon_fill_opacity,
    };
    if (config.icon_paths) |paths| {
        for (paths) |p| {
            const fill = p.fill orelse config.icon_fill orelse config.colors.label_fg;
            try writeIconPath(list, allocator, p, fill, place);
        }
    } else if (config.icon) |icon_path| {
        const fill = config.icon_fill orelse config.colors.label_fg;
        try writeIconPath(list, allocator, .{ .d = icon_path }, fill, place);
    }
    return @as(f32, @floatFromInt(layout.icon_sz)) + @as(f32, @floatFromInt(layout.gap));
}

const IconPlace = struct {
    x: f32,
    y: f32,
    scale: f32,
    opacity: ?f32,
};

fn writeIconPath(
    list: *Buffer,
    allocator: std.mem.Allocator,
    path: types.IconPathData,
    fill: []const u8,
    place: IconPlace,
) !void {
    try list.print(allocator, "<path d=\"{s}\" fill=\"{s}\"", .{ path.d, fill });
    if (place.opacity) |base| {
        const percent: u32 = @intFromFloat(std.math.clamp(base * path.opacity, 0, 0.99) * 100);
        try list.print(allocator, " fill-opacity=\".{d:0>2}\"", .{percent});
    }
    try list.print(
        allocator,
        " transform=\"translate({d:.0} {d:.0})scale({d:.5}){s}\"",
        .{ place.x, place.y, place.scale, path.transform },
    );
    if (path.stroke) |stroke| {
        try list.print(
            allocator,
            " stroke=\"{s}\" stroke-width=\"{d}\" stroke-linecap=\"round\" stroke-linejoin=\"round\"",
            .{ stroke, path.stroke_width },
        );
    }
    try list.appendSlice(allocator, "/>");
}

/// Also closes the label's group, which in split mode the background opened.
fn writeLabel(
    list: *Buffer,
    allocator: std.mem.Allocator,
    config: types.BadgeConfig,
    layout: Layout,
    font: *const glyphs.Font,
    x: f32,
    baseline_y: f32,
) !void {
    // On the dark half of split mode, upstream always uses #fafafa for label text.
    const fill = config.label_text_color orelse
        if (halves(config)) "#fafafa" else config.colors.label_fg;
    if (!halves(config)) {
        try list.appendSlice(allocator, "<g>");
    }
    const opacity = config.label_opacity;
    try svg_text.renderGlyphText(list, allocator, font, config.label, x, baseline_y, layout.fs, fill, opacity);
    try list.appendSlice(allocator, "</g>");
}

/// In split mode the value's half is drawn here, before its text.
fn writeValue(
    list: *Buffer,
    allocator: std.mem.Allocator,
    config: types.BadgeConfig,
    layout: Layout,
    font: *const glyphs.Font,
    baseline_y: f32,
    id_suffix: []const u8,
) !void {
    const value_x = layout.label_section_w + layout.mid_gap / 2;
    const fill = config.value_color orelse config.colors.value_fg;
    if (halves(config)) {
        const w = layout.total_w;
        const h: f32 = @floatFromInt(layout.h);
        try list.print(
            allocator,
            "<path fill=\"{s}\" d=\"M{d:.0} 0H{d:.0}V{d:.0}H{d:.0}z\" clip-path=\"url(#satori_cp-id{s})\" mask=\"url(#satori_om-id{s})\"/>",
            .{ config.colors.value_bg, layout.label_section_w, w, h, layout.label_section_w, id_suffix, id_suffix },
        );
        try openClippedGroup(list, allocator, id_suffix);
    } else {
        try list.appendSlice(allocator, "<g>");
    }
    try svg_text.renderGlyphText(list, allocator, font, config.value, value_x, baseline_y, layout.fs, fill, null);
    try list.appendSlice(allocator, "</g>");
}
