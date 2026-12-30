//! providerFetch against real sockets on 127.0.0.1. The shipped policy allows neither
//! loopback nor http, so these tests pass their own.
const std = @import("std");
const fetch = @import("fetch.zig");
const egress = @import("../net/egress.zig");
const backoff = @import("../cache/backoff.zig");
const loopback = @import("../util/loopback.zig");
const router = @import("../server/router.zig");
const providers = @import("../server/providers.zig");
const memo = @import("../db/memo.zig");
const token_pool = @import("../db/token_pool.zig");

const testing = std.testing;
const Server = loopback.Server;
const Policy = fetch.testing.TestPolicy;
const limit = fetch.testing.body_limit;

fn loopbackOnly(url: []const u8) bool {
    return std.mem.startsWith(u8, url, "http://127.0.0.1:");
}

/// Long enough that no healthy fetch comes near it, in any build mode.
const roomy: Policy = .{ .allows = loopbackOnly, .deadline = .fromSeconds(5), .log_failures = false };
/// For peers that will never finish.
const quick: Policy = .{ .allows = loopbackOnly, .deadline = .fromMilliseconds(200), .log_failures = false };

fn get(policy: Policy, provider: []const u8, url: []const u8, bearer: ?[]const u8) ![]const u8 {
    return fetch.testing.fetch(policy, testing.allocator, provider, url, 60, bearer, testing.io);
}

/// One reply, one fetch.
fn exchange(policy: Policy, reply: loopback.Reply) ![]const u8 {
    var server: Server = undefined;
    try server.start(&.{reply});
    defer server.stop();
    var buf: [64]u8 = undefined;
    return get(policy, "test", try server.url(&buf, "/"), null);
}

fn expectBody(want: []const u8, reply: loopback.Reply) !void {
    const body = try exchange(roomy, reply);
    defer testing.allocator.free(body);
    try testing.expectEqualSlices(u8, want, body);
}

fn expectFailure(reply: loopback.Reply) !void {
    if (exchange(roomy, reply)) |body| {
        std.debug.print("accepted a body of {d} bytes\n", .{body.len});
        testing.allocator.free(body);
        return error.TestUnexpectedResult;
    } else |err| try testing.expectEqual(error.RequestFailed, err);
}

fn ok(comptime headers: []const u8, comptime body: []const u8) []const u8 {
    return "HTTP/1.1 200 OK\r\n" ++ headers ++ "\r\n" ++ body;
}

/// A response with a Content-Length that matches `body`, which may be binary.
fn sized(comptime headers: []const u8, body: []const u8) ![]u8 {
    return std.fmt.allocPrint(
        testing.allocator,
        "HTTP/1.1 200 OK\r\n" ++ headers ++ "Content-Length: {d}\r\n\r\n{s}",
        .{ body.len, body },
    );
}

/// `count` copies of `byte`, gzip-compressed.
fn gzipped(byte: u8, count: usize) ![]u8 {
    const flate = std.compress.flate;
    var out: std.Io.Writer.Allocating = try .initCapacity(testing.allocator, 64);
    defer out.deinit();
    const window = try testing.allocator.alloc(u8, flate.max_window_len);
    defer testing.allocator.free(window);
    const compress = try testing.allocator.create(flate.Compress);
    defer testing.allocator.destroy(compress);
    compress.* = try .init(&out.writer, window, .gzip, .fastest);
    try compress.writer.splatByteAll(byte, count);
    try compress.finish();
    return out.toOwnedSlice();
}

// ---- the shipped policy -------------------------------------------------

test "the shipped policy is the egress rule, with a 5 s deadline" {
    const shipped = fetch.testing.shipped_policy;
    try testing.expectEqual(&egress.isAllowedHost, shipped.allows);
    try testing.expectEqual(5, shipped.deadline.toSeconds());
    try testing.expect(shipped.log_failures);
    for ([_][]const u8{
        "https://api.github.com/repos/o/r", "https://gitlab.com/api/v4/projects/o%2Fr",
        "https://registry.npmjs.org/p",     "https://api.npmjs.org/downloads/point/last-week/p",
    }) |url| try testing.expect(shipped.allows(url));
    for ([_][]const u8{
        "http://127.0.0.1:80/",   "https://127.0.0.1/",         "https://localhost/",
        "http://api.github.com/", "http://registry.npmjs.org/", "http://api.npmjs.org/",
        "http://gitlab.com/",
    }) |url| try testing.expect(!shipped.allows(url));
}

test "the shipped rule stops a loopback URL before it connects" {
    var server: Server = undefined;
    try server.start(&.{.{ .send = ok("Content-Length: 2\r\n", "no") }});
    var quiet = fetch.testing.shipped_policy;
    quiet.log_failures = false;
    var buf: [64]u8 = undefined;
    const result = get(quiet, "test", try server.url(&buf, "/"), null);
    server.stop();
    defer if (result) |body| testing.allocator.free(body) else |_| {};
    try testing.expectError(error.EgressBlocked, result);
    try testing.expectEqual(0, server.count);
}

// ---- credentials and redirects ------------------------------------------

fn expectNoCredential(request: []const u8, sentinel: []const u8) !void {
    try testing.expect(std.ascii.indexOfIgnoreCase(request, "authorization") == null);
    try testing.expect(std.mem.indexOf(u8, request, sentinel) == null);
}

fn checkRedirect(comptime status: []const u8) !void {
    // Made up on each run, and sent only to 127.0.0.1.
    var random: [16]u8 = undefined;
    testing.io.random(&random);
    const sentinel = std.fmt.bytesToHex(random, .lower);

    var target: Server = undefined;
    try target.start(&.{.{ .send = ok("Content-Length: 5\r\n", "moved") }});
    var target_running = true;
    defer if (target_running) target.stop();

    var location_buf: [256]u8 = undefined;
    const location = try std.fmt.bufPrint(&location_buf, "HTTP/1.1 " ++ status ++
        "\r\nLocation: http://127.0.0.1:{d}/new\r\nContent-Length: 0\r\n\r\n", .{target.listener.port});
    var origin: Server = undefined;
    // The first request, then the same URL again without the credential.
    try origin.start(&.{ .{ .send = location }, .{ .send = location } });
    var origin_running = true;
    defer if (origin_running) origin.stop();

    var buf: [64]u8 = undefined;
    const body = try get(roomy, "test", try origin.url(&buf, "/old"), &sentinel);
    defer testing.allocator.free(body);
    origin.stop();
    origin_running = false;
    target.stop();
    target_running = false;

    try testing.expectEqualStrings("moved", body);
    // The origin did get it, so its absence at the target means something.
    try testing.expect(std.ascii.indexOfIgnoreCase(origin.request(0), "\r\nauthorization: ") != null);
    try testing.expect(std.mem.indexOf(u8, origin.request(0), &sentinel) != null);
    try testing.expectEqual(1, target.count);
    try testing.expect(std.mem.startsWith(u8, target.request(0), "GET /new HTTP/1.1\r\n"));
    try expectNoCredential(target.request(0), &sentinel);
    try testing.expectEqual(2, origin.count);
    try expectNoCredential(origin.request(1), &sentinel);
}

test "a credential does not follow a 301, 302, 307 or 308" {
    try checkRedirect("301 Moved Permanently");
    try checkRedirect("302 Found");
    try checkRedirect("307 Temporary Redirect");
    try checkRedirect("308 Permanent Redirect");
}

// ---- peers that misbehave -----------------------------------------------

/// The peer never finishes. The deadline must end the fetch, and back the provider off.
fn expectDeadline(reply: loopback.Reply) !void {
    fetch.init(testing.allocator);
    defer fetch.deinit();
    var server: Server = undefined;
    try server.start(&.{reply});
    var buf: [64]u8 = undefined;
    const started = std.Io.Timestamp.now(testing.io, .awake);
    const result = get(quick, "slow-provider", try server.url(&buf, "/"), null);
    const took = started.durationTo(.now(testing.io, .awake));
    server.stop();
    defer if (result) |body| testing.allocator.free(body) else |_| {};

    try testing.expectError(error.RequestFailed, result);
    try testing.expect(server.client_left);
    try testing.expect(took.toMilliseconds() < 2000);
    try testing.expectError(
        error.ProviderBackedOff,
        get(roomy, "slow-provider", "http://127.0.0.1:1/", null),
    );

    // Another provider is not affected, and this one works again once its backoff ends.
    try expectBody("fine", .{ .send = ok("Content-Length: 4\r\n", "fine") });
    backoff.clearBackoff("slow-provider");
    var healthy: Server = undefined;
    try healthy.start(&.{.{ .send = ok("Content-Length: 4\r\n", "back") }});
    defer healthy.stop();
    const body = try get(roomy, "slow-provider", try healthy.url(&buf, "/again"), null);
    defer testing.allocator.free(body);
    try testing.expectEqualStrings("back", body);
}

test "a provider that never answers is cut off at the deadline" {
    try expectDeadline(.silent);
}

test "a body that trickles in is cut off at the deadline" {
    try expectDeadline(.{ .dribble = ok("Content-Length: 100000\r\n", "") });
}

test "a connection dropped in the middle of the body is an error" {
    fetch.init(testing.allocator);
    defer fetch.deinit();
    const half = ok("Content-Length: 100\r\n", "{\"version\":");
    const chunk = ok("Transfer-Encoding: chunked\r\n", "64\r\n{\"version\":");
    try expectFailure(.{ .send = half });
    try expectFailure(.{ .reset = half });
    try expectFailure(.{ .send = chunk });
    try expectFailure(.{ .reset = chunk });
    try expectFailure(.{ .send = ok("Content-Length: 100\r\n", "") });
    // None of those counts against the provider, and the next fetch works.
    try expectBody("fine", .{ .send = ok("Content-Length: 4\r\n", "fine") });
}

test "complete bodies are accepted, sized or chunked" {
    try expectBody("hello", .{ .send = ok("Content-Length: 5\r\n", "hello") });
    const chunks = "5\r\nhello\r\n0\r\n\r\n";
    try expectBody("hello", .{ .send = ok("Transfer-Encoding: chunked\r\n", chunks) });
    try expectBody("", .{ .send = ok("Content-Length: 0\r\n", "") });
}

test "a body with neither a length nor chunks is refused" {
    // Cut short, it would look the same.
    try expectFailure(.{ .send = ok("Connection: close\r\n", "{\"version\":") });
    try expectFailure(.{ .send = ok("", "hello") });
}

// ---- size and encoding --------------------------------------------------

test "a gzip answer is decoded, sized or chunked" {
    const packed_body = try gzipped('a', 1000);
    defer testing.allocator.free(packed_body);
    const want: [1000]u8 = @splat('a');

    const plain = try sized("Content-Encoding: gzip\r\n", packed_body);
    defer testing.allocator.free(plain);
    try expectBody(&want, .{ .send = plain });
    // The same response with its end missing.
    try expectFailure(.{ .send = plain[0 .. plain.len - 6] });

    const chunked = try std.fmt.allocPrint(testing.allocator, "HTTP/1.1 200 OK\r\n" ++
        "Content-Encoding: gzip\r\nTransfer-Encoding: chunked\r\n\r\n" ++
        "{x}\r\n{s}\r\n0\r\n\r\n", .{ packed_body.len, packed_body });
    defer testing.allocator.free(chunked);
    try expectBody(&want, .{ .send = chunked });
}

test "a body over 4 MB is refused" {
    const bytes = try testing.allocator.alloc(u8, limit + 1);
    defer testing.allocator.free(bytes);
    @memset(bytes, 'b');

    const under = try sized("", bytes[0 .. limit - 1]);
    defer testing.allocator.free(under);
    try expectBody(bytes[0 .. limit - 1], .{ .send = under });

    const over = try sized("", bytes);
    defer testing.allocator.free(over);
    try expectFailure(.{ .send = over });
}

test "a small gzip answer that expands past the limit is refused" {
    const bomb = try gzipped(0, 4 * limit);
    defer testing.allocator.free(bomb);
    try testing.expect(bomb.len < limit / 32);
    const response = try sized("Content-Encoding: gzip\r\n", bomb);
    defer testing.allocator.free(response);
    try expectFailure(.{ .send = response });
}

// ---- what the badge shows -----------------------------------------------

fn expectUnavailable(io: std.Io, path: []const u8, label: []const u8) !void {
    var lock: std.Io.Mutex = .init;
    var store = memo.MemoStore.init(testing.allocator);
    defer store.deinit();
    var pool = token_pool.TokenPool.init(testing.allocator);
    defer pool.deinit();
    var route = try router.parseBadgePath(testing.allocator, path);
    defer route.deinit(testing.allocator);

    var badge = (try providers.resolveBadge(.{
        .allocator = testing.allocator,
        .io = io,
        .lock = &lock,
        .memo_store = &store,
        .github_tokens = &pool,
        .gitlab_tokens = &pool,
    }, route)).?;
    defer badge.deinit();
    try testing.expectEqualStrings(label, badge.label);
    try testing.expectEqualStrings("unavailable", badge.value);
}

test "the badge route shows unavailable when the fetch fails" {
    // An Io with no room for a second task: the shipped providerFetch fails with
    // RequestFailed before it opens a socket, so nothing leaves the machine.
    var threaded: std.Io.Threaded = .init(testing.allocator, .{ .concurrent_limit = .nothing });
    defer threaded.deinit();
    const url = "https://registry.npmjs.org/react/latest";
    try testing.expectError(
        error.RequestFailed,
        fetch.providerFetch(testing.allocator, "npm", url, 60, null, threaded.io()),
    );
    try expectUnavailable(threaded.io(), "/npm/react.svg", "npm");
    try expectUnavailable(threaded.io(), "/github/stars/o/r.svg", "stars");
    try expectUnavailable(threaded.io(), "/gitlab/stars/o/r.svg", "stars");
}
