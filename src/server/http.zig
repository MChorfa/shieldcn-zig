const std = @import("std");
const memo = @import("../db/memo.zig");
const token_pool = @import("../db/token_pool.zig");
const fetch = @import("../providers/fetch.zig");
const audit = @import("../util/audit.zig");
const providers = @import("providers.zig");
const socket = @import("socket.zig");
const response = @import("response.zig");
const badge = @import("badge.zig");
const router = @import("router.zig");

/// shieldcn-zig — server/http.zig
/// HTTP server: accepts connections and routes the one request each of them sends.
///
/// Each connection gets a thread, a request and an answer, and is then closed.
/// Past this many at once, a client gets a 503 right away.
const max_clients = 64;

pub const isHealthy = socket.isHealthy;

pub const Server = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    server_fd: i32,
    /// Guards the memo store and the token pools.
    lock: std.Io.Mutex = .init,
    active: std.atomic.Value(u32) = .init(0),
    memo_store: memo.MemoStore,
    github_tokens: token_pool.TokenPool,
    gitlab_tokens: token_pool.TokenPool,
    /// When true, all network providers (github, gitlab, npm) return "offline"
    /// badges immediately without attempting any HTTP egress. Static badges,
    /// memo, and group providers remain fully functional.
    offline: bool = false,

    pub fn init(allocator: std.mem.Allocator, io: std.Io, host: []const u8, port: u16) !Server {
        const sock_fd = try socket.openListener(host, port);
        fetch.init(allocator);
        return .{
            .allocator = allocator,
            .io = io,
            .server_fd = sock_fd,
            .memo_store = memo.MemoStore.init(allocator),
            .github_tokens = token_pool.TokenPool.init(allocator),
            .gitlab_tokens = token_pool.TokenPool.init(allocator),
        };
    }

    pub fn deinit(self: *Server) void {
        _ = std.c.close(self.server_fd);
        self.memo_store.deinit();
        self.github_tokens.deinit();
        self.gitlab_tokens.deinit();
        fetch.deinit();
    }

    pub fn listen(self: *Server) !void {
        std.log.info("shieldcn server listening", .{});

        while (true) {
            var client_addr: std.c.sockaddr.in = undefined;
            var addr_len: std.c.socklen_t = @sizeOf(std.c.sockaddr.in);
            const client_fd = std.c.accept(self.server_fd, @ptrCast(&client_addr), &addr_len);
            if (client_fd < 0) {
                std.log.err("Accept failed", .{});
                continue;
            }

            if (self.active.fetchAdd(1, .acq_rel) >= max_clients) {
                self.refuse(client_fd);
                continue;
            }
            const thread = std.Thread.spawn(.{ .stack_size = 1 << 20 }, serveClient, .{ self, client_fd }) catch {
                self.refuse(client_fd);
                continue;
            };
            thread.detach();
        }
    }

    fn refuse(self: *Server, client_fd: i32) void {
        _ = self.active.fetchSub(1, .acq_rel);
        response.respond(client_fd, 503, "text/plain", "Busy");
        _ = std.c.close(client_fd);
    }

    fn serveClient(self: *Server, client_fd: i32) void {
        defer _ = self.active.fetchSub(1, .acq_rel);
        defer _ = std.c.close(client_fd);
        // Everything a request allocates goes at once, however it ends.
        var arena = std.heap.ArenaAllocator.init(self.allocator);
        defer arena.deinit();
        self.handleClient(arena.allocator(), client_fd) catch |err| {
            std.log.err("Client handler error: {}", .{err});
        };
    }

    fn handleClient(self: *Server, allocator: std.mem.Allocator, client_fd: i32) !void {
        var read_buf: [4096]u8 = undefined;
        const request = try socket.readRequest(client_fd, &read_buf);

        // One audit line for every request that was read, however it ends.
        const start_ns = audit.monoNs();
        var record: audit.AuditRecord = .{ .method = "", .path = "" };
        defer {
            record.latency_us = audit.elapsedUs(start_ns);
            audit.print(record);
        }

        const line = socket.parseRequestLine(request) orelse {
            record.status = 400;
            return error.InvalidRequest;
        };
        record.method = line.method;
        record.path = line.path;

        if (std.mem.eql(u8, line.method, "PUT") and std.mem.startsWith(u8, line.path, "/memo/")) {
            return self.putMemo(allocator, client_fd, line.path, socket.requestBody(request), &record);
        }
        if (!std.mem.eql(u8, line.method, "GET")) {
            record.status = 405;
            response.respond(client_fd, 405, "text/plain", "Method Not Allowed");
            return;
        }
        if (std.mem.eql(u8, line.path, "/health")) {
            response.respond(client_fd, 200, "application/json", "{\"status\":\"ok\"}");
            return;
        }
        try badge.serve(.{
            .allocator = allocator,
            .io = self.io,
            .lock = &self.lock,
            .memo_store = &self.memo_store,
            .github_tokens = &self.github_tokens,
            .gitlab_tokens = &self.gitlab_tokens,
            .offline = self.offline,
        }, client_fd, line.path, &record);
    }

    /// `PUT /memo/{name}` stores a label and a value for later badges.
    fn putMemo(
        self: *Server,
        allocator: std.mem.Allocator,
        client_fd: i32,
        path: []const u8,
        json_body: []const u8,
        record: *audit.AuditRecord,
    ) void {
        const key = router.memoKey(allocator, path) catch {
            record.status = 400;
            response.respond(client_fd, 400, "application/json", "{\"error\":\"invalid key\"}");
            return;
        };

        const parsed = std.json.parseFromSlice(struct {
            label: []const u8,
            value: []const u8,
            color: ?[]const u8 = null,
        }, allocator, json_body, .{}) catch {
            record.status = 400;
            response.respond(client_fd, 400, "application/json", "{\"error\":\"invalid json\"}");
            return;
        };
        defer parsed.deinit();

        self.lock.lockUncancelable(self.io);
        defer self.lock.unlock(self.io);
        self.memo_store.set(key, parsed.value.label, parsed.value.value, parsed.value.color, null, null) catch {
            record.status = 503;
            response.respond(client_fd, 503, "application/json", "{\"error\":\"memo store is full\"}");
            return;
        };
        response.respond(client_fd, 200, "application/json", "{\"status\":\"ok\"}");
    }
};
