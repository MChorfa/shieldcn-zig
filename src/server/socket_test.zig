//! Request reading against real TCP connections on 127.0.0.1.
const std = @import("std");
const socket = @import("socket.zig");
const loopback = @import("../util/loopback.zig");

const testing = std.testing;

const Reader = struct {
    fd: i32,
    buf: [4096]u8 = undefined,
    result: anyerror![]const u8 = error.NotRun,

    fn run(self: *Reader) void {
        self.result = socket.readRequest(self.fd, &self.buf);
    }
};

/// Send each part once the server has taken the one before, so that they arrive apart.
fn receive(parts: []const []const u8, reader: *Reader) !void {
    const listener = try loopback.listen();
    defer loopback.close(listener.fd);
    const client = try loopback.connect(listener.port);
    var client_open = true;
    defer if (client_open) loopback.close(client);
    reader.* = .{ .fd = try loopback.accept(listener.fd) };
    defer loopback.close(reader.fd);

    const thread = try std.Thread.spawn(.{}, Reader.run, .{reader});
    defer thread.join();
    for (parts) |part| {
        if (!loopback.send(client, part)) break; // The server stopped reading early.
        // Bounded, because a server that stopped reading leaves the bytes there.
        for (0..1_000_000) |_| {
            if (!loopback.readable(reader.fd, 0)) break;
            std.Thread.yield() catch {};
        }
    }
    // A server that still wants more sees the end now, and not after its 5 seconds.
    loopback.close(client);
    client_open = false;
}

test "a request split over several packets is read whole" {
    const head = "PUT /memo/a HTTP/1.1\r\nHost: x\r\nContent-Length: 28\r\n\r\n";
    const body = "{\"label\":\"a\",\"value\":\"b c\"}\n";
    const whole = head ++ body;
    // In the request line, inside the blank line, right after it, and inside the body.
    inline for (.{ 5, head.len - 2, head.len, head.len + 9 }) |cut| {
        var reader: Reader = undefined;
        try receive(&.{ whole[0..cut], whole[cut..] }, &reader);
        try testing.expectEqualStrings(whole, try reader.result);
    }

    var bytes: [whole.len][]const u8 = undefined;
    for (&bytes, 0..) |*b, i| b.* = whole[i..][0..1];
    var reader: Reader = undefined;
    try receive(&bytes, &reader);
    try testing.expectEqualStrings(whole, try reader.result);
    try testing.expectEqualStrings(body, socket.requestBody(try reader.result));
}

test "a request that ends early or is too large is refused" {
    var reader: Reader = undefined;
    try receive(&.{"PUT /memo/a HTTP/1.1\r\nContent-Length: 28\r\n\r\n{\"la"}, &reader);
    try testing.expectError(error.ReadFailed, reader.result);
    try receive(&.{"GET /" ++ @as([5000]u8, @splat('a'))}, &reader);
    try testing.expectError(error.RequestTooLarge, reader.result);
}
