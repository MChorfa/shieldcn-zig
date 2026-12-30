//! Reading provider JSON. The answer may have any shape: a wrong one is null, never a panic.
const std = @import("std");
const types = @import("../core/types.zig");
const fmt = @import("../util/format.zig");

pub const Value = std.json.Value;

/// The most rows GitHub and GitLab put on one page of a list.
pub const page_size = 100;

/// Null if `value` is not an object, or has no such member.
pub fn member(value: ?Value, name: []const u8) ?Value {
    const it = value orelse return null;
    return if (it == .object) it.object.get(name) else null;
}

pub fn string(value: ?Value) ?[]const u8 {
    const it = value orelse return null;
    return if (it == .string) it.string else null;
}

/// A whole number of things, so never a negative one.
pub fn count(value: ?Value) ?u64 {
    const it = value orelse return null;
    return if (it == .integer and it.integer >= 0) @intCast(it.integer) else null;
}

/// One page is enough to tell a small number. Past that, say "100+" and not a wrong one.
pub fn pageCountText(allocator: std.mem.Allocator, body: []const u8, buf: []u8) !?[]const u8 {
    const parsed = try std.json.parseFromSlice(Value, allocator, body, .{});
    defer parsed.deinit();
    if (parsed.value != .array) return null;
    const rows = parsed.value.array.items.len;
    if (rows >= page_size) return std.fmt.comptimePrint("{d}+", .{page_size});
    return fmt.formatCount(rows, buf);
}

/// For tests: a parser may fail or answer null on a bad body, but may not make a badge.
pub fn expectNoBadge(result: anyerror!?types.BadgeData) !void {
    var badge = (result catch return) orelse return;
    defer badge.deinit();
    std.debug.print("made a badge: {s}\n", .{badge.value});
    return error.TestUnexpectedResult;
}

/// For tests: the badge a parser makes of a real answer.
pub fn expectBadge(
    result: anyerror!?types.BadgeData,
    label: []const u8,
    value: []const u8,
    link: []const u8,
) !void {
    var badge = (try result) orelse return error.TestUnexpectedResult;
    defer badge.deinit();
    try std.testing.expectEqualStrings(label, badge.label);
    try std.testing.expectEqualStrings(value, badge.value);
    try std.testing.expectEqualStrings(link, badge.link.?);
}

/// For tests: bodies that are wrong for every endpoint which wants an object or an array.
pub const never_a_badge = [_][]const u8{ "", "not json", "null", "5", "true", "\"not found\"", "{}" };
