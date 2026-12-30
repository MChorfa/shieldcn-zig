const std = @import("std");
const audit = @import("../util/audit.zig");

/// shieldcn-zig — server/socket.zig
/// Raw POSIX sockets (Zig 0.16 std.Io.net lacks listen() API): the listener,
/// reading one request, and the health probe.
pub fn openListener(host: []const u8, port: u16) !i32 {
    // Create socket using raw POSIX syscalls
    const sock_fd = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    if (sock_fd < 0) {
        return error.SocketCreateFailed;
    }

    // Enable SO_REUSEADDR
    var opt: c_int = 1;
    _ = std.c.setsockopt(sock_fd, std.c.SOL.SOCKET, std.c.SO.REUSEADDR, &opt, @sizeOf(c_int));

    // Parse address and bind
    const parsed_host = try parseIpv4(host);
    var addr: std.c.sockaddr.in = .{
        .family = std.c.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, parsed_host),
    };

    const rc = std.c.bind(sock_fd, @ptrCast(&addr), @sizeOf(std.c.sockaddr.in));
    if (rc < 0) {
        _ = std.c.close(sock_fd);
        return error.BindFailed;
    }

    // Call listen()
    const listen_rc = std.c.listen(sock_fd, 128);
    if (listen_rc < 0) {
        _ = std.c.close(sock_fd);
        return error.ListenFailed;
    }
    return sock_fd;
}

fn parseIpv4(host: []const u8) !u32 {
    if (std.mem.eql(u8, host, "0.0.0.0")) return 0;
    if (std.mem.eql(u8, host, "127.0.0.1")) return 0x7F000001;
    if (std.mem.eql(u8, host, "localhost")) return 0x7F000001;

    var parts = std.mem.splitScalar(u8, host, '.');
    var result: u32 = 0;
    var i: u32 = 0;
    while (parts.next()) |part| : (i += 1) {
        if (i >= 4) return error.InvalidIp;
        const num = std.fmt.parseInt(u8, part, 10) catch return error.InvalidIp;
        result = (result << 8) | num;
    }
    if (i != 4) return error.InvalidIp;
    return result;
}

/// Read until the headers, and the body they announce, are complete. TCP may deliver a
/// request in pieces. A client gets 5 seconds in all, so that slow ones cannot use up the threads.
pub fn readRequest(fd: i32, buf: []u8) ![]const u8 {
    const limit: std.c.timeval = .{ .sec = 5, .usec = 0 };
    _ = std.c.setsockopt(fd, std.c.SOL.SOCKET, std.c.SO.RCVTIMEO, &limit, @sizeOf(std.c.timeval));
    _ = std.c.setsockopt(fd, std.c.SOL.SOCKET, std.c.SO.SNDTIMEO, &limit, @sizeOf(std.c.timeval));
    const start = audit.monoNs();
    var used: usize = 0;
    while (used < buf.len) {
        if (audit.elapsedUs(start) > 5 * std.time.us_per_s) return error.ReadFailed;
        const n = std.c.recv(fd, buf[used..].ptr, buf.len - used, 0);
        if (n <= 0) return error.ReadFailed;
        used += @intCast(n);
        const head = std.mem.indexOf(u8, buf[0..used], "\r\n\r\n") orelse continue;
        if (used >= head + 4 + contentLength(buf[0..head])) return buf[0..used];
    }
    return error.RequestTooLarge;
}

fn contentLength(head: []const u8) usize {
    var lines = std.mem.splitSequence(u8, head, "\r\n");
    while (lines.next()) |line| {
        const name = "content-length:";
        if (line.len < name.len or !std.ascii.eqlIgnoreCase(line[0..name.len], name)) continue;
        return std.fmt.parseInt(u32, std.mem.trim(u8, line[name.len..], " \t"), 10) catch 0;
    }
    return 0;
}

/// Both strings point into the request.
pub const RequestLine = struct {
    method: []const u8,
    path: []const u8,
};

/// Null when the first line has no path.
pub fn parseRequestLine(request: []const u8) ?RequestLine {
    var request_it = std.mem.splitScalar(u8, request, '\r');
    const request_line = request_it.next() orelse return null;
    var parts_it = std.mem.splitScalar(u8, request_line, ' ');
    const method = parts_it.next() orelse return null;
    const path = parts_it.next() orelse return null;
    return .{ .method = method, .path = path };
}

/// What follows the headers, up to the next blank line.
pub fn requestBody(request: []const u8) []const u8 {
    var body_it = std.mem.splitSequence(u8, request, "\r\n\r\n");
    _ = body_it.next();
    return body_it.next() orelse "";
}

/// Ask a running server for /health. Used by `shieldcn health`, for containers with no shell.
pub fn isHealthy(host: []const u8, port: u16) bool {
    const fd = std.c.socket(std.c.AF.INET, std.c.SOCK.STREAM, 0);
    if (fd < 0) return false;
    defer _ = std.c.close(fd);
    const limit: std.c.timeval = .{ .sec = 2, .usec = 0 };
    _ = std.c.setsockopt(fd, std.c.SOL.SOCKET, std.c.SO.RCVTIMEO, &limit, @sizeOf(std.c.timeval));
    const addr: std.c.sockaddr.in = .{
        .family = std.c.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, parseIpv4(host) catch return false),
    };
    if (std.c.connect(fd, @ptrCast(&addr), @sizeOf(std.c.sockaddr.in)) != 0) return false;
    const ask = "GET /health HTTP/1.1\r\n\r\n";
    if (std.c.send(fd, ask, ask.len, 0) != ask.len) return false;
    var buf: [256]u8 = undefined;
    const n = std.c.recv(fd, &buf, buf.len, 0);
    return n > 0 and std.mem.startsWith(u8, buf[0..@intCast(n)], "HTTP/1.1 200 ");
}
