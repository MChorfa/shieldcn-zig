//! Scripted TCP peers on 127.0.0.1, for tests only. Nothing in the server imports this.
//!
//! The sockets are plain descriptors, the same kind server/http.zig reads from, so
//! `listen`, `connect`, `accept`, `send` and `readRequest` can also drive its handler.
//! Nothing here sleeps: every wait is a poll on a socket, and every wait has a bound.
const std = @import("std");
const c = std.c;

/// How long a peer waits for the other side before it gives up.
pub const patience_ms = 3000;

pub const Listener = struct { fd: i32, port: u16 };

/// Listen on 127.0.0.1, on a port the kernel picks.
pub fn listen() !Listener {
    const fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    if (fd < 0) return error.SocketFailed;
    errdefer close(fd);
    var addr = address(0);
    var len: c.socklen_t = @sizeOf(c.sockaddr.in);
    if (c.bind(fd, @ptrCast(&addr), len) != 0) return error.BindFailed;
    if (c.listen(fd, 8) != 0) return error.ListenFailed;
    if (c.getsockname(fd, @ptrCast(&addr), &len) != 0) return error.NoAddress;
    return .{ .fd = fd, .port = std.mem.bigToNative(u16, addr.port) };
}

pub fn connect(port: u16) !i32 {
    const fd = c.socket(c.AF.INET, c.SOCK.STREAM, 0);
    if (fd < 0) return error.SocketFailed;
    errdefer close(fd);
    var addr = address(port);
    if (c.connect(fd, @ptrCast(&addr), @sizeOf(c.sockaddr.in)) != 0) return error.ConnectFailed;
    return fd;
}

fn address(port: u16) c.sockaddr.in {
    return .{
        .family = c.AF.INET,
        .port = std.mem.nativeToBig(u16, port),
        .addr = std.mem.nativeToBig(u32, 0x7F000001),
    };
}

pub fn accept(listener_fd: i32) !i32 {
    const fd = c.accept(listener_fd, null, null);
    if (fd < 0) return error.AcceptFailed;
    return fd;
}

pub fn close(fd: i32) void {
    _ = c.close(fd);
}

/// Close with a reset instead of an orderly end.
pub fn reset(fd: i32) void {
    const linger: extern struct { on: c_int, seconds: c_int } = .{ .on = 1, .seconds = 0 };
    _ = c.setsockopt(fd, c.SOL.SOCKET, c.SO.LINGER, &linger, @sizeOf(@TypeOf(linger)));
    close(fd);
}

/// True if there is something to read, or a connection to accept, within `ms`.
pub fn readable(fd: i32, ms: i32) bool {
    var fds = [1]c.pollfd{.{ .fd = fd, .events = c.POLL.IN, .revents = 0 }};
    return c.poll(&fds, 1, ms) > 0;
}

/// Send all of `bytes`. False if the other side has gone.
pub fn send(fd: i32, bytes: []const u8) bool {
    var sent: usize = 0;
    while (sent < bytes.len) {
        const n = c.send(fd, bytes[sent..].ptr, bytes.len - sent, c.MSG.NOSIGNAL);
        if (n <= 0) return false;
        sent += @intCast(n);
    }
    return true;
}

/// Wait up to `ms` for the other side to close. Bytes it sends meanwhile are dropped.
pub fn hungUp(fd: i32, ms: i32) bool {
    var buf: [256]u8 = undefined;
    while (readable(fd, ms)) {
        if (c.recv(fd, &buf, buf.len, 0) <= 0) return true;
    }
    return false;
}

/// Read up to the blank line that ends a request without a body.
pub fn readRequest(fd: i32, buf: []u8) []const u8 {
    var used: usize = 0;
    while (used < buf.len and readable(fd, patience_ms)) {
        const n = c.recv(fd, buf[used..].ptr, buf.len - used, 0);
        if (n <= 0) break;
        used += @intCast(n);
        if (std.mem.indexOf(u8, buf[0..used], "\r\n\r\n") != null) break;
    }
    return buf[0..used];
}

/// What the server does with one connection, after it has read the request.
pub const Reply = union(enum) {
    /// Send these bytes and close. A short body here is a connection dropped part way.
    send: []const u8,
    /// Send these bytes and reset the connection.
    reset: []const u8,
    /// Never answer.
    silent,
    /// Send this head, then a body byte every 10 ms for as long as the client stays.
    dribble: []const u8,
};

const max_replies = 4;

/// Answers one connection for each reply, in order, on its own thread.
pub const Server = struct {
    listener: Listener,
    replies: []const Reply,
    thread: std.Thread,
    stopping: std.atomic.Value(bool),
    /// The rest is safe to read after `stop`.
    count: usize,
    /// For `silent` and `dribble`: the client closed first, not this server.
    client_left: bool,
    buffers: [max_replies][2048]u8,
    lengths: [max_replies]usize,

    /// `self` must not move until `stop` returns.
    pub fn start(self: *Server, replies: []const Reply) !void {
        std.debug.assert(replies.len <= max_replies);
        self.listener = try listen();
        errdefer close(self.listener.fd);
        self.replies = replies;
        self.stopping = .init(false);
        self.count = 0;
        self.client_left = false;
        self.thread = try std.Thread.spawn(.{}, run, .{self});
    }

    pub fn stop(self: *Server) void {
        self.stopping.store(true, .release);
        self.thread.join();
        close(self.listener.fd);
    }

    /// The raw bytes of the n-th request.
    pub fn request(self: *const Server, n: usize) []const u8 {
        return self.buffers[n][0..self.lengths[n]];
    }

    pub fn url(self: *const Server, buf: []u8, path: []const u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}{s}", .{ self.listener.port, path });
    }

    fn run(self: *Server) void {
        for (self.replies) |reply| {
            const fd = self.nextClient() orelse return;
            self.lengths[self.count] = readRequest(fd, &self.buffers[self.count]).len;
            self.count += 1;
            self.answer(fd, reply);
        }
    }

    /// Null once `stop` is called and no connection is waiting.
    fn nextClient(self: *Server) ?i32 {
        while (true) {
            const last_look = self.stopping.load(.acquire);
            if (readable(self.listener.fd, 10)) return accept(self.listener.fd) catch null;
            if (last_look) return null;
        }
    }

    fn answer(self: *Server, fd: i32, reply: Reply) void {
        switch (reply) {
            .send => |bytes| _ = send(fd, bytes),
            .reset => |bytes| {
                _ = send(fd, bytes);
                return reset(fd);
            },
            .silent => self.client_left = hungUp(fd, patience_ms),
            .dribble => |head| self.client_left = dribble(fd, head),
        }
        close(fd);
    }
};

/// True if the client gave up before the body ran out, which takes `patience_ms`.
fn dribble(fd: i32, head: []const u8) bool {
    if (!send(fd, head)) return true;
    for (0..patience_ms / 10) |_| {
        if (hungUp(fd, 10) or !send(fd, "x")) return true;
    }
    return false;
}
