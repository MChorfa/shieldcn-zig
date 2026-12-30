const std = @import("std");

/// shieldcn-zig — util/audit.zig
/// One line per request on stderr: `info: <ts_ns> <method> <path> <status> <latency_us>`.
///
/// `formatRecord` writes the same record as JSON into a buffer, for other sinks.
pub const AuditRecord = struct {
    method: []const u8,
    path: []const u8,
    provider: []const u8 = "",
    format: []const u8 = "",
    status: u16 = 200,
    latency_us: u64 = 0,
    cache_hit: bool = false,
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

/// Print a record. The path is what the client sent, so bytes that could start a new line
/// or drive a terminal are printed as `\xNN`.
pub fn print(rec: AuditRecord) void {
    std.log.info("{d} {f} {f} {d} {d}", .{
        monoNs(),
        std.ascii.hexEscape(rec.method, .lower),
        std.ascii.hexEscape(rec.path, .lower),
        rec.status,
        rec.latency_us,
    });
}

/// Format an audit record as a single JSON line (without trailing newline)
/// into `buf`. Returns the slice written, or null if it does not fit.
pub fn formatRecord(buf: []u8, rec: AuditRecord) ?[]const u8 {
    var pos: usize = 0;

    const prefix = std.fmt.bufPrint(buf[pos..], "{{\"ts_ns\":{d},\"method\":\"", .{monoNs()}) catch return null;
    pos += prefix.len;

    if (!appendJson(buf, &pos, rec.method)) return null;
    if (!appendLiteral(buf, &pos, "\",\"path\":\"")) return null;
    if (!appendJson(buf, &pos, rec.path)) return null;
    if (!appendLiteral(buf, &pos, "\",\"provider\":\"")) return null;
    if (!appendJson(buf, &pos, rec.provider)) return null;
    if (!appendLiteral(buf, &pos, "\",\"format\":\"")) return null;
    if (!appendJson(buf, &pos, rec.format)) return null;

    const suffix = std.fmt.bufPrint(buf[pos..], "\",\"status\":{d},\"latency_us\":{d},\"cache_hit\":{}}}", .{ rec.status, rec.latency_us, rec.cache_hit }) catch return null;
    pos += suffix.len;

    return buf[0..pos];
}

fn appendLiteral(buf: []u8, pos: *usize, s: []const u8) bool {
    if (pos.* + s.len > buf.len) return false;
    @memcpy(buf[pos.*..][0..s.len], s);
    pos.* += s.len;
    return true;
}

fn appendJson(buf: []u8, pos: *usize, s: []const u8) bool {
    for (s) |c| {
        switch (c) {
            '"' => if (!appendLiteral(buf, pos, "\\\"")) return false,
            '\\' => if (!appendLiteral(buf, pos, "\\\\")) return false,
            '\n' => if (!appendLiteral(buf, pos, "\\n")) return false,
            '\r' => if (!appendLiteral(buf, pos, "\\r")) return false,
            '\t' => if (!appendLiteral(buf, pos, "\\t")) return false,
            0...8, 11, 12, 14...31 => {
                var hexbuf: [6]u8 = undefined;
                const hex = std.fmt.bufPrint(&hexbuf, "\\u{x:0>4}", .{c}) catch return false;
                if (!appendLiteral(buf, pos, hex)) return false;
            },
            else => {
                if (pos.* >= buf.len) return false;
                buf[pos.*] = c;
                pos.* += 1;
            },
        }
    }
    return true;
}

// ------------------------------------------------------------------
// Tests
// ------------------------------------------------------------------

test "formatRecord produces valid JSON line" {
    var buf: [1024]u8 = undefined;
    const line = formatRecord(&buf, .{
        .method = "GET",
        .path = "/npm/react.svg",
        .provider = "npm",
        .format = "svg",
        .status = 200,
        .latency_us = 42,
        .cache_hit = false,
    }) orelse return error.FormatFailed;

    try std.testing.expect(std.mem.startsWith(u8, line, "{\"ts_ns\":"));
    try std.testing.expect(std.mem.endsWith(u8, line, "}"));
    try std.testing.expect(std.mem.indexOf(u8, line, "\"method\":\"GET\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "\"path\":\"/npm/react.svg\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "\"provider\":\"npm\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "\"format\":\"svg\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "\"status\":200") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "\"latency_us\":42") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "\"cache_hit\":false") != null);
    // No trailing newline from formatRecord
    try std.testing.expect(!std.mem.endsWith(u8, line, "\n"));
}

test "formatRecord escapes special chars" {
    var buf: [1024]u8 = undefined;
    const line = formatRecord(&buf, .{
        .method = "GET",
        .path = "/badge/a\"b\\c",
        .provider = "badge",
        .format = "svg",
        .status = 200,
    }) orelse return error.FormatFailed;

    try std.testing.expect(std.mem.indexOf(u8, line, "\\\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, line, "\\\\") != null);
}

test "elapsedUs is non-negative" {
    const start = monoNs();
    const us = elapsedUs(start);
    try std.testing.expect(us >= 0);
}
