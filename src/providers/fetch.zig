const std = @import("std");
const builtin = @import("builtin");
const egress = @import("../net/egress.zig");
const backoff = @import("../cache/backoff.zig");
const lru = @import("../cache/lru.zig");

/// shieldcn-zig — providers/fetch.zig
/// Shared HTTP fetch wrapper with:
///   - an egress allowlist
///   - a cache, so one busy README does not spend the API rate limit
///   - per-provider exponential backoff
///   - a deadline, so a provider that never answers cannot hold a request open
var cache: ?lru.LruCache = null;
const max_cached = 512;
const max_body = 4 << 20;

/// Guards the cache and the backoff table. Never held during a network call.
var lock: std.Io.Mutex = .init;

/// Call once at start-up. Until then, nothing is cached and backoff does nothing.
pub fn init(allocator: std.mem.Allocator) void {
    cache = lru.LruCache.init(allocator, max_cached);
    backoff.init(allocator);
}

pub fn deinit() void {
    if (cache) |*c| c.deinit();
    cache = null;
    backoff.deinit();
}

pub const FetchError = error{ EgressBlocked, ProviderBackedOff, RequestFailed };

/// What a fetch is allowed to do. The type is private, so the rest of the server can only
/// get the shipped value, through providerFetch.
const Policy = struct {
    /// Says whether the first URL may be requested at all.
    allows: *const fn (url: []const u8) bool,
    deadline: std.Io.Duration,
    /// False only in tests, which cause failures on purpose. The test runner fails a run
    /// that logs an error.
    log_failures: bool,
};

const shipped: Policy = .{
    .allows = egress.isAllowedHost,
    .deadline = .fromSeconds(5),
    .log_failures = true,
};

/// Empty unless this is a test build, so shipped code cannot name another policy.
pub const testing = if (builtin.is_test) struct {
    pub const TestPolicy = Policy;
    pub const shipped_policy = shipped;
    pub const body_limit = max_body;
    pub const fetch = fetchWith;
} else struct {};

fn logFailure(policy: Policy, comptime format: []const u8, args: anytype) void {
    if (policy.log_failures) std.log.err(format, args) else std.log.debug(format, args);
}

const Response = struct { status: std.http.Status, body: []const u8 };
const Reply = error{RequestFailed}!Response;
const Race = union(enum) { reply: Reply, late: std.Io.Cancelable!void };

/// Return the body of a successful GET. The caller owns it.
pub fn providerFetch(
    allocator: std.mem.Allocator,
    provider: []const u8,
    url: []const u8,
    ttl_seconds: u32,
    auth_token: ?[]const u8,
    io: std.Io,
) FetchError![]const u8 {
    return fetchWith(shipped, allocator, provider, url, ttl_seconds, auth_token, io);
}

fn fetchWith(
    policy: Policy,
    allocator: std.mem.Allocator,
    provider: []const u8,
    url: []const u8,
    ttl_seconds: u32,
    auth_token: ?[]const u8,
    io: std.Io,
) FetchError![]const u8 {
    if (!policy.allows(url)) {
        logFailure(policy, "Egress blocked: {s}", .{url});
        return FetchError.EgressBlocked;
    }
    {
        lock.lockUncancelable(io);
        defer lock.unlock(io);
        if (cache) |*c| if (c.get(url, lru.nowMillis())) |hit| {
            return allocator.dupe(u8, hit) catch FetchError.RequestFailed;
        };
        if (backoff.isBackedOff(provider)) return FetchError.ProviderBackedOff;
    }

    // The request runs in its own task, so give it memory that no other thread uses.
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const reply = race(policy, arena.allocator(), url, auth_token, io) catch |err| {
        if (err == error.Timeout and policy.log_failures) {
            std.log.warn("Provider {s} did not answer within {f}", .{ provider, policy.deadline });
        }
        lock.lockUncancelable(io);
        defer lock.unlock(io);
        if (err == error.Timeout) backoff.recordBackoff(provider);
        return FetchError.RequestFailed;
    };

    const status = reply.status;
    if (status == .too_many_requests or status.class() == .server_error) {
        std.log.warn("Provider {s} rate-limited/server-error: {s}", .{ provider, @tagName(status) });
        lock.lockUncancelable(io);
        defer lock.unlock(io);
        backoff.recordBackoff(provider);
        return FetchError.ProviderBackedOff;
    }
    if (status.class() != .success) {
        logFailure(policy, "HTTP {d} for {s}", .{ @intFromEnum(status), url });
        return FetchError.RequestFailed;
    }

    const body = allocator.dupe(u8, reply.body) catch return FetchError.RequestFailed;
    remember(provider, url, body, ttl_seconds, io);
    return body;
}

/// A success ends the provider's backoff, and the body is kept for later.
fn remember(provider: []const u8, url: []const u8, body: []const u8, ttl_seconds: u32, io: std.Io) void {
    lock.lockUncancelable(io);
    defer lock.unlock(io);
    backoff.clearBackoff(provider);
    if (cache) |*c| {
        const expires = lru.nowMillis() + @as(i64, ttl_seconds) * 1000;
        c.put(url, body, expires) catch |err| std.log.warn("not cached: {}", .{err});
    }
}

/// Run the request against the clock. Returns only when both tasks have stopped.
fn race(policy: Policy, arena: std.mem.Allocator, url: []const u8, token: ?[]const u8, io: std.Io) error{ Timeout, RequestFailed }!Response {
    var results: [2]Race = undefined;
    var select = std.Io.Select(Race).init(io, &results);
    defer select.cancelDiscard(); // Nothing to free: both use the arena.
    select.concurrent(.reply, request, .{ policy, arena, url, token, io }) catch return error.RequestFailed;
    select.concurrent(.late, std.Io.sleep, .{ io, policy.deadline, .awake }) catch return error.RequestFailed;
    return switch (select.await() catch return error.RequestFailed) {
        .reply => |r| r,
        .late => error.Timeout,
    };
}

fn request(policy: Policy, arena: std.mem.Allocator, url: []const u8, token: ?[]const u8, io: std.Io) Reply {
    const first = try get(policy, arena, url, token, io);
    if (token == null or first.status.class() != .redirect) return first;
    // Moved, for example a renamed repository. Follow it without the token.
    return get(policy, arena, url, null, io);
}

fn get(policy: Policy, arena: std.mem.Allocator, url: []const u8, token: ?[]const u8, io: std.Io) Reply {
    return getOrFail(arena, url, token, io) catch |err| {
        if (err != error.Canceled) logFailure(policy, "HTTP fetch to {s} failed: {}", .{ url, err });
        return error.RequestFailed;
    };
}

/// Like std.http.Client.fetch, which in Zig 0.16.0 crashes if the connection fails while
/// the body is arriving.
fn getOrFail(arena: std.mem.Allocator, url: []const u8, token: ?[]const u8, io: std.Io) !Response {
    var client = std.http.Client{ .allocator = arena, .io = io };
    defer client.deinit();
    var req = try client.request(.GET, try std.Uri.parse(url), .{
        .keep_alive = false,
        .headers = .{
            .authorization = if (token) |t| .{ .override = try std.fmt.allocPrint(arena, "Bearer {s}", .{t}) } else .omit,
            .user_agent = .{ .override = "shieldcn-zig/0.1" },
        },
        // std.http would send the token on to whatever host a redirect names. (It has
        // `privileged_headers` for this, but Zig 0.16.0 never writes those to the wire.)
        .redirect_behavior = if (token != null) .unhandled else @enumFromInt(3),
    });
    defer req.deinit();
    try req.sendBodiless();

    var redirect_buffer: [8192]u8 = undefined;
    var response = try req.receiveHead(&redirect_buffer);
    const status = response.head.status;
    if (status.class() != .success) return .{ .status = status, .body = "" };
    // With neither a length nor chunks, a body cut short looks complete, and std lets TLS
    // end without a close notice. It would be cached. The four hosts always send one.
    if (response.head.transfer_encoding == .none and response.head.content_length == null) {
        return error.UndelimitedBody;
    }

    const window: []u8 = switch (response.head.content_encoding) {
        .identity => &.{},
        .zstd => try arena.alloc(u8, std.compress.zstd.default_window_len),
        .deflate, .gzip => try arena.alloc(u8, std.compress.flate.max_window_len),
        .compress => return error.UnsupportedEncoding,
    };
    var transfer: [1024]u8 = undefined;
    var decompress: std.http.Decompress = undefined;
    const reader = response.readerDecompressing(&transfer, &decompress, window);
    const body = try reader.allocRemaining(arena, .limited(max_body));
    // Zig 0.16.0 reports a connection closed short of Content-Length as a normal end.
    if (req.reader.state == .body_remaining_content_length) return error.HttpRequestTruncated;
    return .{ .status = status, .body = body };
}
