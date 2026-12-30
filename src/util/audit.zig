const std = @import("std");

/// shieldcn-zig — util/audit.zig
/// One line per request on stderr: `info: <ts_ns> <method> <path> <status> <latency_us>`.
pub const AuditRecord = struct {
    method: []const u8,
    path: []const u8,
    status: u16 = 200,
    latency_us: u64 = 0,
};

/// Monotonic nanoseconds since an arbitrary epoch.
/// Suitable for latency measurement; not wall-clock time.
pub fn monoNs() i128 {
    var ts: std.c.timespec = undefined;
    _ = std.c.clock_gettime(std.c.CLOCK.MONOTONIC, &ts);
    return @as(i128, ts.sec) * 1_000_000_000 + @as(i128, ts.nsec);
}

/// Compute elapsed microseconds between a start (from monoNs) and now.
pub fn elapsedUs(start_ns: i128) u64 {
    const now_ns = monoNs();
    const delta = now_ns - start_ns;
    if (delta <= 0) return 0;
    return @intCast(@divTrunc(delta, 1000));
}

/// The text of one request's line. The path is what the client sent, so bytes that could
/// start a new line or drive a terminal are written as `\xNN`.
const Line = struct {
    ts_ns: i128,
    rec: AuditRecord,

    pub fn format(line: Line, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{d} {f} {f} {d} {d}", .{
            line.ts_ns,
            std.ascii.hexEscape(line.rec.method, .lower),
            std.ascii.hexEscape(line.rec.path, .lower),
            line.rec.status,
            line.rec.latency_us,
        });
    }
};

/// Print a record.
pub fn print(rec: AuditRecord) void {
    std.log.info("{f}", .{Line{ .ts_ns = monoNs(), .rec = rec }});
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "the printed line escapes control characters and bytes above 0x7E" {
    var buf: [256]u8 = undefined;
    const line = try std.fmt.bufPrint(&buf, "{f}", .{Line{ .ts_ns = 7, .rec = .{
        .method = "G\rT",
        .path = "/a\rb\nc\x1b[31md\x7fe\x80f\xffg h~",
        .status = 404,
        .latency_us = 9,
    } }});
    try std.testing.expectEqualStrings(
        "7 G\\x0dT /a\\x0db\\x0ac\\x1b[31md\\x7fe\\x80f\\xffg h~ 404 9",
        line,
    );
    for (line) |c| try std.testing.expect(std.ascii.isPrint(c));
}

test "elapsedUs counts microseconds, and none for a start still to come" {
    const us = elapsedUs(monoNs() - 2 * std.time.ns_per_s);
    try std.testing.expect(us >= 2 * std.time.us_per_s and us < 3 * std.time.us_per_s);
    try std.testing.expectEqual(0, elapsedUs(monoNs() + std.time.ns_per_s));
}
