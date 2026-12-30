const std = @import("std");

/// shieldcn-zig — util/hex.zig
/// Hex color parsing and luminance.

// ------------------------------------------------------------------
// RGB struct
// ------------------------------------------------------------------

pub const Rgb = struct {
    r: u8,
    g: u8,
    b: u8,
};

// ------------------------------------------------------------------
// Parse hex color (with or without #)
// ------------------------------------------------------------------

pub fn parseHex(hex_str: []const u8) ?Rgb {
    const h = if (hex_str.len > 0 and hex_str[0] == '#') hex_str[1..] else hex_str;
    if (h.len == 6) {
        const r = std.fmt.parseInt(u8, h[0..2], 16) catch return null;
        const g = std.fmt.parseInt(u8, h[2..4], 16) catch return null;
        const b = std.fmt.parseInt(u8, h[4..6], 16) catch return null;
        return .{ .r = r, .g = g, .b = b };
    }
    if (h.len == 3) {
        // Expand 3-digit hex: #4c1 -> #44cc11
        const r = std.fmt.parseInt(u4, h[0..1], 16) catch return null;
        const g = std.fmt.parseInt(u4, h[1..2], 16) catch return null;
        const b = std.fmt.parseInt(u4, h[2..3], 16) catch return null;
        return .{ .r = @as(u8, r) * 17, .g = @as(u8, g) * 17, .b = @as(u8, b) * 17 };
    }
    return null;
}

// ------------------------------------------------------------------
// Luminance (0 = black, 1 = white)
// ------------------------------------------------------------------

pub fn luminance(rgb: Rgb) f32 {
    const rf = @as(f32, @floatFromInt(rgb.r)) / 255.0;
    const gf = @as(f32, @floatFromInt(rgb.g)) / 255.0;
    const bf = @as(f32, @floatFromInt(rgb.b)) / 255.0;
    return 0.299 * rf + 0.587 * gf + 0.114 * bf;
}

// ------------------------------------------------------------------
// Is light color? (threshold 0.6)
// ------------------------------------------------------------------

pub fn isLight(rgb: Rgb) bool {
    return luminance(rgb) > 0.6;
}

// ------------------------------------------------------------------
// Gradient foreground: average luminance across stops
// ------------------------------------------------------------------

/// Upstream's rule: only light gradients get dark text.
pub fn gradientFg(gradient_stops: []const Rgb) []const u8 {
    if (gradient_stops.len == 0) return "#ffffff";
    var total: f32 = 0;
    for (gradient_stops) |stop| {
        total += luminance(stop);
    }
    const avg = total / @as(f32, @floatFromInt(gradient_stops.len));
    return if (avg > 0.7) "#18181b" else "#ffffff";
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "parseHex valid" {
    const rgb = parseHex("#27272a").?;
    try std.testing.expectEqual(@as(u8, 39), rgb.r);
    try std.testing.expectEqual(@as(u8, 39), rgb.g);
    try std.testing.expectEqual(@as(u8, 42), rgb.b);
}

test "parseHex without hash" {
    const rgb = parseHex("fafafa").?;
    try std.testing.expectEqual(@as(u8, 250), rgb.r);
}

test "parseHex invalid" {
    try std.testing.expectEqual(null, parseHex("zzz"));
    try std.testing.expectEqual(null, parseHex("#gggggg"));
}

test "luminance" {
    const white = parseHex("#ffffff").?;
    const black = parseHex("#000000").?;
    try std.testing.expect(luminance(white) > 0.99);
    try std.testing.expect(luminance(black) < 0.01);
}

test "isLight threshold" {
    try std.testing.expect(isLight(parseHex("#fafafa").?));
    try std.testing.expect(!isLight(parseHex("#18181b").?));
}

test "gradientFg is dark only on light gradients" {
    const white = parseHex("#ffffff").?;
    const black = parseHex("#000000").?;
    try std.testing.expectEqualStrings("#18181b", gradientFg(&.{ white, white, parseHex("#888888").? }));
    // The average of white and black is 0.5, below the 0.7 threshold.
    try std.testing.expectEqualStrings("#ffffff", gradientFg(&.{ white, black }));
}
