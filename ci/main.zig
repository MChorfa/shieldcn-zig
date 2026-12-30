const std = @import("std");
const dagger = @import("dagger_sdk");
const tools = @import("tools.zig");
const compile = @import("compile.zig");
const release_steps = @import("release.zig");
const dockerfile = @import("dockerfile.zig");

/// shieldcn-zig — ci/main.zig
/// Dagger module for building, testing, packaging and releasing shieldcn.
const ShieldcnModule = struct {
    /// Build the project for x86_64-linux-musl.
    pub fn build(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
    ) !dagger.Directory {
        _ = self;
        return compile.buildForTarget(ctx, src, tools.Arch.x86_64.muslTarget());
    }

    /// Build the project for aarch64-linux-musl.
    pub fn buildAarch64(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
    ) !dagger.Directory {
        _ = self;
        return compile.buildForTarget(ctx, src, tools.Arch.aarch64.muslTarget());
    }

    /// Run `zig build check` to validate compilation.
    pub fn lint(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
    ) ![]const u8 {
        _ = self;
        const ctr = try compile.buildContainer(ctx, src, null);
        _ = try ctr.sync();
        return "lint passed";
    }

    /// Run the unit tests and return Zig's summary, which says how many passed.
    pub fn @"test"(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
    ) ![]const u8 {
        _ = self;
        var ctr = try tools.run(
            try compile.sourceContainer(ctx, src),
            &.{ "zig", "build", "test", "--system", "zig-pkg", "-Doptimize=ReleaseSafe", "--summary", "all" },
        );
        return ctr.stderr();
    }

    /// Fail if any workflow step refers to an action without a full commit SHA.
    pub fn pins(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
    ) ![]const u8 {
        _ = self;
        var ctr = try tools.mountDir(try tools.baseImage(ctx), "/src", src);
        ctr = try ctr.withWorkdir("/src", null);
        ctr = try tools.run(ctr, &.{ "sh", "ci/scripts/check-pins.sh" });
        return ctr.stdout();
    }

    /// Build a runnable Alpine container with the compiled binary.
    pub fn container(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
        arch: []const u8,
    ) !dagger.Container {
        _ = self;
        const target: tools.Arch = if (std.mem.eql(u8, arch, "amd64"))
            .x86_64
        else if (std.mem.eql(u8, arch, "aarch64"))
            .aarch64
        else
            return error.InvalidArch;
        return compile.runtimeContainer(ctx, src, target);
    }

    /// The image from the Dockerfile for one platform, for example linux/arm64.
    pub fn dockerImage(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
        platform: []const u8,
    ) !dagger.Container {
        _ = self;
        _ = ctx;
        return dockerfile.image(src, platform);
    }

    /// Run the Dockerfile image as a service and check its health endpoint.
    pub fn dockerfileCheck(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
        platform: []const u8,
    ) ![]const u8 {
        _ = self;
        return dockerfile.check(ctx, src, platform);
    }

    /// Signed apk packages for both architectures and the public key.
    pub fn packages(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
    ) !dagger.Directory {
        _ = self;
        return release_steps.packages(ctx, src);
    }

    /// Rehearse a release against a registry that only exists in the engine.
    pub fn releaseCheck(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
    ) !dagger.Directory {
        _ = self;
        return release_steps.rehearse(ctx, src);
    }

    /// Build the packages and push the image. Returns the release files and
    /// image-ref.txt, the pushed image by digest.
    pub fn release(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        src: dagger.Directory,
        repository: []const u8,
        tag: []const u8,
        user: []const u8,
        token: dagger.Secret,
    ) !dagger.Directory {
        _ = self;
        return release_steps.release(ctx, src, .{
            .repository = repository,
            .tag = tag,
            .login = .{ .user = user, .token = token },
        });
    }

    /// Sign a pushed image by digest, keyless, with the CI job's OIDC token.
    pub fn sign(
        self: *const ShieldcnModule,
        ctx: *dagger.module.Context,
        image_ref: []const u8,
        user: []const u8,
        token: dagger.Secret,
        oidc_url: dagger.Secret,
        oidc_token: dagger.Secret,
    ) ![]const u8 {
        _ = self;
        const login: release_steps.Login = .{ .user = user, .token = token };
        return release_steps.sign(ctx, image_ref, login, oidc_url, oidc_token);
    }
};

pub fn main(init: std.process.Init) !void {
    return dagger.module.serve(init, ShieldcnModule{});
}
