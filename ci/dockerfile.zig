//! The image from the repository's Dockerfile, built and probed by the engine.
const std = @import("std");
const dagger = @import("dagger_sdk");
const compile = @import("compile.zig");
const tools = @import("tools.zig");

pub fn image(src: dagger.Directory, platform: []const u8) !dagger.Container {
    var dir = src;
    return dir.dockerBuild("Dockerfile", platform, null, null, null, null, null);
}

/// Run the image as a service, then check /health from a client and with the
/// binary's own `health` command, the one the Docker HEALTHCHECK runs.
pub fn check(ctx: *dagger.module.Context, src: dagger.Directory, platform: []const u8) ![]const u8 {
    var built = try image(src, platform);
    for (compile.licence_files) |name| {
        var licence = try built.file(name, null);
        if ((try licence.contents(null, null)).len == 0) return error.MissingLicences;
    }
    try compile.requireCertificates(built);

    // Without a server the command has to fail, or a pass would mean nothing.
    var idle = try built.withExec(
        &.{ "/shieldcn", "health" },
        false,
        null,
        null,
        null,
        null,
        .FAILURE,
        null,
        null,
        null,
        null,
    );
    _ = try idle.sync();

    var exposed = try built.withExposedPort(5335, null, null, null);
    var service = try exposed.asService(null, true, null, null, null, null);
    const service_id = try service.id();

    var client = try tools.baseImage(ctx);
    client = try client.withServiceBinding("server", service_id.value);
    client = try tools.sh(client, "set -eu; wget -qO /tmp/body http://server:5335/health; " ++
        "getent hosts server | awk '{printf \"%s\", $1; exit}' > /tmp/ip; " ++
        "printf 'GET /health: '; cat /tmp/body");
    const answer = try client.stdout();
    var ip_file = try client.file("/tmp/ip", null);
    const ip = try ip_file.contents(null, null);

    var probe = try built.withServiceBinding("server", service_id.value);
    probe = try tools.exec(probe, &.{ "/shieldcn", "health", "--host", ip });
    _ = try probe.sync();

    return std.fmt.allocPrint(
        ctx.allocator(),
        "{s}\n{s}\n/shieldcn health --host {s}: exit 0\n",
        .{ platform, answer, ip },
    );
}
