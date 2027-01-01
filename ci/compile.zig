//! Compiling the server with Zig inside the engine.
const std = @import("std");
const dagger = @import("dagger_sdk");
const tools = @import("tools.zig");

/// Zig plus a writable copy of the source, without local build output.
pub fn sourceContainer(ctx: *dagger.module.Context, src: dagger.Directory) !dagger.Container {
    var ctr = try tools.zigContainer(ctx);
    ctr = try tools.mountDir(ctr, "/src-ro", src);
    ctr = try ctr.withWorkdir("/src-ro", null);
    ctr = try tools.sh(ctr, "mkdir -p /tmp/build && cd /src-ro && tar cf - . | (cd /tmp/build && tar xf -) && " ++
        "rm -rf /tmp/build/zig-out /tmp/build/.zig-cache /tmp/build/zig-cache && echo copied");
    return ctr.withWorkdir("/tmp/build", null);
}

/// Run the build. Pass `null` for target to run `zig build check` instead.
/// ReleaseSafe, as in the tests: a bug then stops the server and is not undefined behavior.
/// `--system zig-pkg` uses the vendored dependencies and never fetches.
pub fn buildContainer(
    ctx: *dagger.module.Context,
    src: dagger.Directory,
    target: ?[]const u8,
) !dagger.Container {
    const ctr = try sourceContainer(ctx, src);

    const args: []const []const u8 = if (target) |t| b: {
        const target_arg = try std.fmt.allocPrint(ctx.allocator(), "-Dtarget={s}", .{t});
        break :b &.{ "zig", "build", "--system", "zig-pkg", "-Doptimize=ReleaseSafe", target_arg };
    } else &.{ "zig", "build", "check", "--system", "zig-pkg" };

    return tools.run(ctr, args);
}

/// Build for a musl target and return the `zig-out` directory.
pub fn buildForTarget(
    ctx: *dagger.module.Context,
    src: dagger.Directory,
    target: []const u8,
) !dagger.Directory {
    const ctr = try buildContainer(ctx, src, target);
    return ctr.directory("./zig-out", null);
}

/// The project licence, and one for each part that is built into the server.
pub const licence_files = [_][]const u8{
    "LICENSE",
    "fonts/Geist-OFL.txt",
    "fonts/Inter-OFL.txt",
    "licenses/developer-icons.txt",
    "licenses/musl.txt",
    "licenses/zig.txt",
    "licenses/zigimg.txt",
};

/// Where the server looks for the certificates it trusts.
const certificates = "/etc/ssl/certs/ca-certificates.crt";

/// Fail unless the image has CA certificates. Without them every HTTPS request fails, so each
/// live badge says "unavailable", and /health still answers.
pub fn requireCertificates(image: dagger.Container) !void {
    var ctr = image;
    var file = try ctr.file(certificates, null);
    const text = file.contents(null, null) catch |err| {
        std.debug.print("cannot read CA certificates from {s} in the image\n", .{certificates});
        return err;
    };
    if (std.mem.indexOf(u8, text, "-----BEGIN CERTIFICATE-----") == null) return error.MissingCertificates;
}

pub const Layout = enum {
    /// Same relative paths as the source tree, for melange.
    source,
    /// Flat, as installed under /usr/share/licenses/shieldcn.
    installed,

    fn path(self: Layout, file: []const u8) []const u8 {
        return switch (self) {
            .source => file,
            .installed => std.fs.path.basenamePosix(file),
        };
    }
};

/// Add every licence text to `dest`.
pub fn withLicences(src: dagger.Directory, dest: dagger.Directory, layout: Layout) !dagger.Directory {
    var out = dest;
    for (licence_files) |name| {
        var file = try src.file(name);
        const file_id = try file.id();
        out = try out.withFile(layout.path(name), file_id.value, null, null);
    }
    return out;
}

/// A runnable Alpine container with the compiled binary and the licences.
pub fn runtimeContainer(
    ctx: *dagger.module.Context,
    src: dagger.Directory,
    arch: tools.Arch,
) !dagger.Container {
    var build_out = try buildForTarget(ctx, src, arch.muslTarget());
    const binary = try build_out.file("./bin/shieldcn");
    const licences = try withLicences(src, try ctx.directory(), .installed);

    // The base image has to match the binary, not the machine that builds it.
    var ctr = try ctx.dag().container(arch.platform());
    ctr = try ctr.from(tools.alpine, null);
    ctr = try tools.mountFile(ctr, "/usr/bin/shieldcn", binary, null);
    ctr = try tools.mountDir(ctr, "/usr/share/licenses/shieldcn", licences);
    ctr = try ctr.withUser("65534:65534");
    return ctr.withEntrypoint(&.{"/usr/bin/shieldcn"}, null);
}
