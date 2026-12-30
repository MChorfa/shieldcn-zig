const std = @import("std");
const types = @import("../core/types.zig");
const svg = @import("../render/svg.zig");

/// shieldcn-zig — server/response.zig
/// Writing an answer to a client socket.
///
/// Send an HTTP response with a dynamic-length body. Header is formatted
/// into a stack buffer; header and body are sent in two write(2) calls so
/// arbitrarily large bodies (PNG, badge groups) are supported without a
/// fixed contiguous buffer.
pub fn respond(fd: i32, status: u16, content_type: []const u8, body: []const u8) void {
    const status_text = switch (status) {
        200 => "200 OK",
        400 => "400 Bad Request",
        404 => "404 Not Found",
        405 => "405 Method Not Allowed",
        500 => "500 Internal Server Error",
        503 => "503 Service Unavailable",
        else => "200 OK",
    };

    var hdr: [256]u8 = undefined;
    const header = std.fmt.bufPrint(
        &hdr,
        "HTTP/1.1 {s}\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nCache-Control: max-age=300\r\n\r\n",
        .{ status_text, content_type, body.len },
    ) catch return;

    _ = std.c.send(fd, header.ptr, header.len, 0);
    if (body.len > 0) _ = std.c.send(fd, body.ptr, body.len, 0);
}

/// A red badge that names what went wrong. Sent as 200, so that an image tag shows it.
pub fn respondError(allocator: std.mem.Allocator, fd: i32, label: []const u8, value: []const u8) void {
    const colors = types.ResolvedColors{
        .label_bg = "#dc2626",
        .label_fg = "#ffffff",
        .value_bg = "#dc2626",
        .value_fg = "#ffffff",
        .border = null,
    };
    const svg_body = svg.renderSimple(allocator, label, value, colors) catch {
        respond(fd, 500, "text/plain", "Error rendering badge");
        return;
    };
    defer allocator.free(svg_body);
    respond(fd, 200, "image/svg+xml", svg_body);
}
