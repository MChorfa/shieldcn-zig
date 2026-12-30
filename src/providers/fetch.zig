const std = @import("std");
const types = @import("../core/types.zig");
const egress = @import("../net/egress.zig");
const backoff = @import("../cache/backoff.zig");
const lru = @import("../cache/lru.zig");

/// shieldcn-zig — providers/fetch.zig
/// Shared HTTP fetch wrapper with:
///   - an egress allowlist
///   - a cache, so one busy README does not spend the API rate limit
///   - per-provider exponential backoff
///
/// There is no timeout: a provider that never answers blocks the server.
var cache: ?lru.LruCache = null;
const max_cached = 512;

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

pub const FetchError = error{
    EgressBlocked,
    ProviderBackedOff,
    RequestFailed,
    InvalidResponse,
};

pub fn providerFetch(
    allocator: std.mem.Allocator,
    provider: []const u8,
    url: []const u8,
    ttl_seconds: u32,
    auth_token: ?[]const u8,
    io: std.Io,
) FetchError![]const u8 {
    if (!egress.isAllowedHost(url)) {
        std.log.err("Egress blocked: {s}", .{url});
        return FetchError.EgressBlocked;
    }

    if (cache) |*c| if (c.get(url, lru.nowMillis())) |hit| {
        return allocator.dupe(u8, hit) catch FetchError.RequestFailed;
    };

    if (backoff.isBackedOff(provider)) {
        std.log.warn("Provider {s} is backed off", .{provider});
        return FetchError.ProviderBackedOff;
    }

    // Perform fetch using Zig 0.16 high-level fetch API
    var client = std.http.Client{ .allocator = allocator, .io = io };
    defer client.deinit();

    const bearer = if (auth_token) |t|
        std.fmt.allocPrint(allocator, "Bearer {s}", .{t}) catch return FetchError.RequestFailed
    else
        null;
    defer if (bearer) |b| allocator.free(b);

    var body_writer = std.Io.Writer.Allocating.init(allocator);
    errdefer body_writer.deinit();

    var redirect_buffer: [8192]u8 = undefined;

    const result = client.fetch(.{
        .location = .{ .url = url },
        .headers = .{
            .authorization = if (bearer) |b| .{ .override = b } else .omit,
            .user_agent = .{ .override = "shieldcn-zig/0.1" },
        },
        // std.http would send the token on to whatever host a redirect names. (It has
        // `privileged_headers` for this, but Zig 0.16.0 never writes those to the wire.)
        .redirect_behavior = if (bearer != null) .unhandled else null,
        .response_writer = &body_writer.writer,
        .redirect_buffer = &redirect_buffer,
    }) catch |err| {
        std.log.err("HTTP fetch to {s} failed: {}", .{ url, err });
        return FetchError.RequestFailed;
    };

    const status = result.status;
    if (bearer != null and status.class() == .redirect) {
        // Moved, for example a renamed repository. Follow it without the token.
        const moved = try providerFetch(allocator, provider, url, ttl_seconds, null, io);
        body_writer.deinit();
        return moved;
    }
    if (status == .too_many_requests or status.class() == .server_error) {
        std.log.warn("Provider {s} rate-limited/server-error: {s}", .{ provider, @tagName(status) });
        backoff.recordBackoff(provider);
        return FetchError.ProviderBackedOff;
    }
    if (status.class() != .success) {
        std.log.err("HTTP {s} for {s}", .{ @tagName(status), url });
        return FetchError.RequestFailed;
    }

    const body = body_writer.toOwnedSlice() catch |err| {
        std.log.err("HTTP body finalize for {s} failed: {}", .{ url, err });
        return FetchError.RequestFailed;
    };

    // Clear backoff on success
    backoff.clearBackoff(provider);
    if (cache) |*c| {
        const expires = lru.nowMillis() + @as(i64, ttl_seconds) * 1000;
        c.put(url, body, expires) catch |err| std.log.warn("not cached: {}", .{err});
    }

    return body;
}

// ------------------------------------------------------------------
// Convenience: fetch JSON and parse
// ------------------------------------------------------------------

pub fn fetchJson(
    allocator: std.mem.Allocator,
    provider: []const u8,
    url: []const u8,
    ttl_seconds: u32,
    auth_token: ?[]const u8,
    io: std.Io,
) FetchError!std.json.Value {
    const body = try providerFetch(allocator, provider, url, ttl_seconds, auth_token, io);
    defer allocator.free(body);

    const parsed = std.json.parseFromSlice(std.json.Value, allocator, body, .{}) catch {
        return FetchError.InvalidResponse;
    };
    // Note: caller must call parsed.deinit()
    return parsed.value;
}
