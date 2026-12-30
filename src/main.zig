const std = @import("std");
const http_server = @import("server/http.zig");

/// shieldcn-zig — main.zig
/// CLI entry point for the clean-room badge engine.
pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;

    var args_it = init.minimal.args.iterate();
    defer args_it.deinit();

    // Skip program name
    _ = args_it.skip();

    const command = args_it.next() orelse {
        printUsage();
        return;
    };

    const is_serve = std.mem.eql(u8, command, "serve");
    if (is_serve or std.mem.eql(u8, command, "health")) {
        var host: []const u8 = "127.0.0.1";
        var port: u16 = 5335;
        var offline: bool = false;

        while (args_it.next()) |arg| {
            if (std.mem.eql(u8, arg, "--host")) {
                host = args_it.next() orelse fail("--host needs a value");
            } else if (std.mem.eql(u8, arg, "--port")) {
                const text = args_it.next() orelse fail("--port needs a value");
                port = std.fmt.parseInt(u16, text, 10) catch fail("--port must be a number from 0 to 65535");
            } else if (is_serve and std.mem.eql(u8, arg, "--offline")) {
                offline = true;
            } else fail("unknown option");
        }

        if (!is_serve) {
            if (!http_server.isHealthy(host, port)) fail("no healthy server at that address");
            return;
        }

        var server = try http_server.Server.init(allocator, init.io, host, port);
        defer server.deinit();
        server.offline = offline;
        if (init.environ_map.get("GITHUB_TOKEN")) |t| try server.github_tokens.addList(t);
        if (init.environ_map.get("GITLAB_TOKEN")) |t| try server.gitlab_tokens.addList(t);
        if (offline) std.log.info("offline mode: network providers disabled", .{});
        try server.listen();
    } else if (std.mem.eql(u8, command, "help") or std.mem.eql(u8, command, "--help") or std.mem.eql(u8, command, "-h")) {
        printUsage();
    } else {
        printUsage();
        fail("unknown command");
    }
}

fn fail(why: []const u8) noreturn {
    std.debug.print("shieldcn: {s}\n", .{why});
    std.process.exit(1);
}

fn printUsage() void {
    std.debug.print(
        \\Usage: shieldcn <command> [options]
        \\
        \\Commands:
        \\  serve                      Start the badge HTTP server
        \\    --host <ip>              Bind address (default: 127.0.0.1)
        \\    --port <num>             Port (default: 5335)
        \\    --offline                Disable all network providers (air-gap mode)
        \\                             GITHUB_TOKEN and GITLAB_TOKEN are read from the environment.
        \\  health                   Exit 0 if a server answers, 1 if not (--host, --port)
        \\  help                     Show this help message
        \\
    , .{});
}

// ------------------------------------------------------------------
// Test root: import all modules so tests are discovered
// ------------------------------------------------------------------

test {
    _ = @import("core/types.zig");
    _ = @import("util/hex.zig");
    _ = @import("util/contrast.zig");
    _ = @import("util/format.zig");
    _ = @import("render/themes.zig");
    _ = @import("render/raster.zig");
    _ = @import("render/coverage.zig");
    _ = @import("render/paint.zig");
    _ = @import("render/transform.zig");
    _ = @import("render/colors.zig");
    _ = @import("server/providers.zig");
    _ = @import("render/svg.zig");
    _ = @import("render/png.zig");
    _ = @import("render/group.zig");
    _ = @import("server/params.zig");
    _ = @import("server/router.zig");
    _ = @import("server/http.zig");
    _ = @import("server/socket_test.zig");
    _ = @import("server/badge.zig");
    _ = @import("server/badge_group.zig");
    _ = @import("server/badge_icon.zig");
    _ = @import("server/badge_style.zig");
    _ = @import("providers/static.zig");
    _ = @import("providers/npm.zig");
    _ = @import("providers/github.zig");
    _ = @import("providers/gitlab.zig");
    _ = @import("providers/fetch.zig");
    _ = @import("providers/fetch_test.zig");
    _ = @import("cache/backoff.zig");
    _ = @import("cache/lru.zig");
    _ = @import("net/egress.zig");
    _ = @import("icons/auto.zig");
    _ = @import("icons/resolver.zig");
    _ = @import("icons/extract.zig");
    _ = @import("icons/embedded.zig");
    _ = @import("db/memo.zig");
    _ = @import("db/token_pool.zig");
    _ = @import("util/audit.zig");
}
