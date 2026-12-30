const std = @import("std");

/// shieldcn-zig — cache/backoff.zig
/// Per-provider exponential backoff for rate-limited upstreams.
const first_pause_ms = 15 * 1000;
const max_pause_ms = 5 * 60 * 1000;
/// From this many pauses in a row, the pause is the longest one.
const max_count = 6;

fn nowMillis() i64 {
    var tv: std.c.timeval = undefined;
    _ = std.c.gettimeofday(&tv, null);
    return @as(i64, tv.sec) * 1000 + @divTrunc(@as(i64, tv.usec), 1000);
}

pub const BackoffState = struct {
    until: i64,
    count: u32,
};

/// The pauses in force. Time is a parameter, so tests need no clock of their own.
pub const Table = struct {
    map: std.StringHashMap(BackoffState),

    pub fn init(allocator: std.mem.Allocator) Table {
        return .{ .map = .init(allocator) };
    }

    pub fn deinit(self: *Table) void {
        self.map.deinit();
    }

    pub fn isBackedOff(self: *const Table, provider: []const u8, now: i64) bool {
        const state = self.map.get(provider) orelse return false;
        return now < state.until;
    }

    /// The count outlives the pause, so the next one is longer. Only a success resets it.
    pub fn record(self: *Table, provider: []const u8, now: i64) void {
        const last = self.map.get(provider) orelse BackoffState{ .until = now, .count = 0 };
        // Requests already on their way fail together. One pause covers them.
        if (now < last.until) return;
        const count = @min(last.count + 1, max_count);
        const pause = @min(@as(i64, first_pause_ms) << @intCast(count - 1), max_pause_ms);
        self.map.put(provider, .{ .until = now + pause, .count = count }) catch {};
    }

    pub fn clear(self: *Table, provider: []const u8) void {
        _ = self.map.remove(provider);
    }
};

/// The server's own table. Null until `init`, and then nothing backs off.
var shared: ?Table = null;

pub fn init(allocator: std.mem.Allocator) void {
    if (shared == null) shared = .init(allocator);
}

pub fn deinit() void {
    if (shared) |*t| t.deinit();
    shared = null;
}

/// Check if a provider is currently in backoff.
pub fn isBackedOff(provider: []const u8) bool {
    return if (shared) |*t| t.isBackedOff(provider, nowMillis()) else false;
}

/// Record a rate limit or server error. Pauses: 15s, 30s, 60s, 120s, 240s, then 300s.
pub fn recordBackoff(provider: []const u8) void {
    if (shared) |*t| t.record(provider, nowMillis());
}

/// Clear backoff on successful request.
pub fn clearBackoff(provider: []const u8) void {
    if (shared) |*t| t.clear(provider);
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "backoff lifecycle" {
    init(std.testing.allocator);
    defer deinit();

    try std.testing.expect(!isBackedOff("npm"));
    recordBackoff("npm");
    try std.testing.expect(isBackedOff("npm"));
    clearBackoff("npm");
    try std.testing.expect(!isBackedOff("npm"));
}

test "failures that arrive during a pause count once" {
    var table: Table = .init(std.testing.allocator);
    defer table.deinit();
    for (0..6) |_| table.record("p", 0);
    try std.testing.expect(table.isBackedOff("p", 14_999));
    try std.testing.expect(!table.isBackedOff("p", 15_000));
    // As many as the server answers at once.
    for (0..64) |_| table.record("p", 20_000);
    try std.testing.expect(table.isBackedOff("p", 49_999));
    try std.testing.expect(!table.isBackedOff("p", 50_000));
}

test "the pause doubles after each one that ran out, up to five minutes" {
    var table: Table = .init(std.testing.allocator);
    defer table.deinit();
    var now: i64 = 0;
    for (0..80) |n| {
        const seconds: i64 = if (n < 5) @as(i64, 15) << @intCast(n) else 300;
        table.record("p", now);
        try std.testing.expect(table.isBackedOff("p", now + seconds * 1000 - 1));
        now += seconds * 1000;
        try std.testing.expect(!table.isBackedOff("p", now));
    }
}

test "a success ends the pause and starts the count again" {
    var table: Table = .init(std.testing.allocator);
    defer table.deinit();
    table.record("p", 0);
    table.record("p", 15_000);
    table.record("other", 15_000);
    table.clear("p");
    try std.testing.expect(!table.isBackedOff("p", 15_001));
    try std.testing.expect(table.isBackedOff("other", 15_001));
    table.record("p", 16_000);
    try std.testing.expect(!table.isBackedOff("p", 31_000));
}
