const std = @import("std");
const embedded = @import("embedded.zig");
const extract = @import("extract.zig");

/// shieldcn-zig — icons/resolver.zig
/// Icon resolution using embedded developer-icons data.
/// - Auto dark/light variant selection based on badge mode
/// - Wordmark variant support
/// - SVG shape extraction, in extract.zig
/// - Zero runtime file I/O — all icons baked into the binary
///
/// Resolve an icon slug to embedded SVG bytes, considering dark/light mode.
/// Returns null if no matching icon is found.
pub fn resolveIcon(slug: []const u8, dark_mode: bool) ?[]const u8 {
    // Direct match first
    if (embedded.getEmbeddedIcon(slug)) |data| return data;

    // Try mode-specific variant
    const suffix = if (dark_mode) "-dark" else "-light";
    var buf: [64]u8 = undefined;
    if (slug.len + suffix.len < buf.len) {
        @memcpy(buf[0..slug.len], slug);
        @memcpy(buf[slug.len .. slug.len + suffix.len], suffix);
        const variant_slug = buf[0 .. slug.len + suffix.len];
        if (embedded.getEmbeddedIcon(variant_slug)) |data| return data;
    }

    // Try wordmark if requested (slug ends with -wordmark)
    if (std.mem.endsWith(u8, slug, "-wordmark")) {
        const base = slug[0 .. slug.len - 9];
        const wordmark_suffix = if (dark_mode) "-wordmark-dark" else "-wordmark-light";
        if (base.len + wordmark_suffix.len < buf.len) {
            @memcpy(buf[0..base.len], base);
            @memcpy(buf[base.len .. base.len + wordmark_suffix.len], wordmark_suffix);
            const wordmark_slug = buf[0 .. base.len + wordmark_suffix.len];
            if (embedded.getEmbeddedIcon(wordmark_slug)) |data| return data;
        }
    }

    return null;
}

pub const parseSvgPaths = extract.parseSvgPaths;
pub const ParsedSvg = extract.ParsedSvg;

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "resolveIcon direct match returns embedded SVG" {
    const data = resolveIcon("reactjs", true);
    try std.testing.expect(data != null);
    try std.testing.expect(std.mem.startsWith(u8, data.?, "<svg"));
}

test "resolveIcon dark mode fallback returns embedded SVG" {
    // github has no generic, but has dark variant
    const dark = resolveIcon("github", true);
    try std.testing.expect(dark != null);
    try std.testing.expect(std.mem.startsWith(u8, dark.?, "<svg"));

    const light = resolveIcon("github", false);
    try std.testing.expect(light != null);
    try std.testing.expect(std.mem.startsWith(u8, light.?, "<svg"));
}

test "resolveIcon unknown returns null" {
    try std.testing.expectEqual(null, resolveIcon("nonexistent-icon-12345", true));
}

test "parseSvgPaths extracts viewBox and paths" {
    const allocator = std.testing.allocator;
    const svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 100 100\"><path fill=\"#61DAFB\" d=\"M50 50\"/></svg>";
    var parsed = try parseSvgPaths(allocator, svg);
    defer parsed.deinit(allocator);

    try std.testing.expectEqualStrings("0 0 100 100", parsed.view_box.?);
    try std.testing.expectEqual(@as(usize, 1), parsed.paths.items.len);
    try std.testing.expectEqualStrings("M50 50", parsed.paths.items[0].d);
    try std.testing.expectEqualStrings("#61DAFB", parsed.paths.items[0].fill.?);
}
