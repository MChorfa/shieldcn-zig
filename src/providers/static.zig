const std = @import("std");
const types = @import("../core/types.zig");

/// shieldcn-zig — providers/static.zig
/// Static badge: /badge/{label}-{message}-{color}.svg
/// Shields.io-compatible URL pattern. `_` is a space, `__` an underscore and `--` a hyphen.
///
/// A single hyphen separates parts. Extra ones stay in the label, as before.
pub fn parseStaticBadge(allocator: std.mem.Allocator, segments: [][]const u8) !types.BadgeData {
    if (segments.len < 2) return error.InvalidPath;

    const content = segments[1];

    const last_dash = lastSeparator(content) orelse {
        return types.BadgeData{ .label = "badge", .value = "invalid" };
    };

    // `message-color` with no label is valid too.
    const split = lastSeparator(content[0..last_dash]);
    const label = if (split) |at| content[0..at] else "";
    const message = content[if (split) |at| at + 1 else 0..last_dash];
    const color = content[last_dash + 1 ..];

    return types.BadgeData{
        .label = try unescape(allocator, label),
        .value = try unescape(allocator, message),
        .color = try allocator.dupe(u8, color),
        .allocator = allocator,
        .owned_label = true,
        .owned_value = true,
        .owned_color = true,
    };
}

/// Position of the last hyphen that is not part of a `--` pair.
fn lastSeparator(text: []const u8) ?usize {
    var i = text.len;
    while (i > 0) {
        i -= 1;
        if (text[i] != '-') continue;
        const end = i;
        while (i > 0 and text[i - 1] == '-') i -= 1;
        // An odd run is pairs plus one separator. Pairs belong to the text before it.
        if ((end - i + 1) % 2 == 1) return end;
    }
    return null;
}

fn unescape(allocator: std.mem.Allocator, input: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        const c = input[i];
        const pair = i + 1 < input.len and input[i + 1] == c;
        if ((c == '-' or c == '_') and pair) {
            try out.append(allocator, c);
            i += 1;
        } else try out.append(allocator, if (c == '_') ' ' else c);
    }
    return out.toOwnedSlice(allocator);
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "parseStaticBadge basic" {
    const allocator = std.testing.allocator;
    var segs = [_][]const u8{ "badge", "build-passing-green" };
    const data = try parseStaticBadge(allocator, &segs);
    defer data.deinit();
    try std.testing.expectEqualStrings("build", data.label);
    try std.testing.expectEqualStrings("passing", data.value);
    try std.testing.expectEqualStrings("green", data.color.?);
}

test "parseStaticBadge with underscores" {
    const allocator = std.testing.allocator;
    var segs = [_][]const u8{ "badge", "hello_world-message_here-blue" };
    const data = try parseStaticBadge(allocator, &segs);
    defer data.deinit();
    try std.testing.expectEqualStrings("hello world", data.label);
    try std.testing.expectEqualStrings("message here", data.value);
}

test "parseStaticBadge with escaped hyphens" {
    const allocator = std.testing.allocator;
    const cases = [_][3][]const u8{
        .{ "version-1.0.0--rc1-blue", "version", "1.0.0-rc1" },
        .{ "multi--arch-amd64-18181b", "multi-arch", "amd64" },
        .{ "a__b-c--d--e-red", "a_b", "c-d-e" },
        .{ "offline-18181b", "", "offline" },
        .{ "old-style-label-ok-green", "old-style-label", "ok" },
    };
    for (cases) |case| {
        var segs = [_][]const u8{ "badge", case[0] };
        const data = try parseStaticBadge(allocator, &segs);
        defer data.deinit();
        try std.testing.expectEqualStrings(case[1], data.label);
        try std.testing.expectEqualStrings(case[2], data.value);
    }
}
