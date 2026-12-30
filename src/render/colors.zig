const std = @import("std");

/// shieldcn-zig — render/colors.zig
/// Turns a color from a URL into a hex value that is safe to write into an SVG attribute.
const Named = struct { name: []const u8, normal: []const u8, wcag3: []const u8 };

/// `normal` follows upstream shieldcn. `wcag3` reaches an APCA contrast of 60 with white text.
const names = [_]Named{
    .{ .name = "brightgreen", .normal = "#4c1", .wcag3 = "#166534" },
    .{ .name = "green", .normal = "#16a34a", .wcag3 = "#166534" },
    .{ .name = "success", .normal = "#16a34a", .wcag3 = "#166534" },
    .{ .name = "yellow", .normal = "#d97706", .wcag3 = "#92400e" },
    .{ .name = "yellowgreen", .normal = "#a3e635", .wcag3 = "#92400e" },
    .{ .name = "orange", .normal = "#ea580c", .wcag3 = "#9a3412" },
    .{ .name = "red", .normal = "#dc2626", .wcag3 = "#991b1b" },
    .{ .name = "critical", .normal = "#dc2626", .wcag3 = "#991b1b" },
    .{ .name = "blue", .normal = "#2563eb", .wcag3 = "#1e40af" },
    .{ .name = "informational", .normal = "#2563eb", .wcag3 = "#1e40af" },
    .{ .name = "blueviolet", .normal = "#9333ea", .wcag3 = "#6b21a8" },
    .{ .name = "purple", .normal = "#9333ea", .wcag3 = "#6b21a8" },
    .{ .name = "lightgrey", .normal = "#9ca3af", .wcag3 = "#1f2937" },
    .{ .name = "grey", .normal = "#6b7280", .wcag3 = "#1f2937" },
    .{ .name = "gray", .normal = "#6b7280", .wcag3 = "#1f2937" },
    .{ .name = "important", .normal = "#ea580c", .wcag3 = "#9a3412" },
};

/// Accepts a name above, or 3 or 6 hex digits with or without `#`. Null for anything else.
/// The result may point into `buf`.
pub fn resolve(text: []const u8, wcag3: bool, buf: *[7]u8) ?[]const u8 {
    for (names) |n| {
        if (std.mem.eql(u8, n.name, text)) return if (wcag3) n.wcag3 else n.normal;
    }
    const digits = if (std.mem.startsWith(u8, text, "#")) text[1..] else text;
    if (digits.len != 3 and digits.len != 6) return null;
    buf[0] = '#';
    for (digits, buf[1..][0..digits.len]) |c, *out| {
        if (!std.ascii.isHex(c)) return null;
        out.* = c;
    }
    return buf[0 .. 1 + digits.len];
}

test "resolve accepts names and hex, and nothing else" {
    var buf: [7]u8 = undefined;
    try std.testing.expectEqualStrings("#16a34a", resolve("green", false, &buf).?);
    try std.testing.expectEqualStrings("#166534", resolve("green", true, &buf).?);
    try std.testing.expectEqualStrings("#ff6b6b", resolve("ff6b6b", false, &buf).?);
    try std.testing.expectEqualStrings("#abc", resolve("#abc", false, &buf).?);
    for ([_][]const u8{ "", "#", "nope", "#12345", "#\"/><x", "\"/><s", "+1+2+3" }) |bad| {
        try std.testing.expectEqual(null, resolve(bad, false, &buf));
    }
}
