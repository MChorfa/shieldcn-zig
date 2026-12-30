const std = @import("std");
const types = @import("../core/types.zig");
const zigimg = @import("zigimg");
const svg = @import("svg.zig");
const raster = @import("raster.zig");

/// shieldcn-zig — render/png.zig
/// PNG output: the badge's own SVG, rasterized and encoded.
const max_pixels = 1 << 20;

pub fn renderBadgePng(allocator: std.mem.Allocator, config: types.BadgeConfig) ![]const u8 {
    const markup = try svg.renderBadgeSvg(allocator, config);
    defer allocator.free(markup);
    const width: u32 = @intFromFloat(@round(svg.badgeWidth(config)));
    if (@as(u64, width) * config.height > max_pixels) return error.BadgeTooLarge;
    var surface = try raster.draw(allocator, markup, width, config.height);
    defer surface.deinit(allocator);

    var image = try zigimg.Image.create(allocator, surface.width, surface.height, .rgba32);
    defer image.deinit(allocator);
    for (image.pixels.rgba32, surface.pixels) |*out, p| {
        const a = p[3];
        const straight = if (a > 0) [3]f32{ p[0] / a, p[1] / a, p[2] / a } else [3]f32{ 0, 0, 0 };
        out.* = .{ .r = byte(straight[0]), .g = byte(straight[1]), .b = byte(straight[2]), .a = byte(a) };
    }

    // An upper bound for a badge: raw pixels plus room for headers.
    const buffer = try allocator.alloc(u8, surface.pixels.len * 5 + 4096);
    defer allocator.free(buffer);
    return allocator.dupe(u8, try image.writeToMemory(allocator, buffer, .{ .png = .{} }));
}

fn byte(v: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

fn sample(allocator: std.mem.Allocator, value: []const u8) ![]const u8 {
    return renderBadgePng(allocator, .{
        .label = "build",
        .value = value,
        .colors = .{ .label_bg = "#166534", .label_fg = "#fff", .value_bg = "#166534", .value_fg = "#fff", .border = null },
    });
}

test "PNG is a PNG and its pixels depend on the text" {
    const allocator = std.testing.allocator;
    // Digits share a width in Geist Mono, but not in Inter, so compare anagrams.
    const a = try sample(allocator, "stop");
    defer allocator.free(a);
    const b = try sample(allocator, "post");
    defer allocator.free(b);
    try std.testing.expect(std.mem.startsWith(u8, a, "\x89PNG"));
    try std.testing.expectEqualSlices(u8, a[16..24], b[16..24]); // same width and height
    try std.testing.expect(!std.mem.eql(u8, a, b));
}
