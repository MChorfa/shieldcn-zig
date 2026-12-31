//! Pinned inputs and small helpers shared by the pipeline.
//! Every image is pinned by digest and every downloaded tool by SHA-256.
const std = @import("std");
const dagger = @import("dagger_sdk");

// alpine 3.20 (multi-arch index digest)
pub const alpine = "alpine:3.20@sha256:d9e853e87e55526f6b2917df91a2115c36dd7c696a35be12163d44e6e2a4b6bc";
// registry 2, only used to rehearse a publish inside the engine
pub const registry = "registry:2@sha256:a3d8aaa63ed8681a604f1dea0aa03f100d5895b6a58ace528858a7b332415373";

/// A file fetched over HTTPS. The engine refuses it if the checksum differs.
pub const Download = struct { url: []const u8, sha256: []const u8 };

pub const Arch = enum {
    x86_64,
    aarch64,

    pub fn platform(self: Arch) []const u8 {
        return switch (self) {
            .x86_64 => "linux/amd64",
            .aarch64 => "linux/arm64",
        };
    }

    pub fn muslTarget(self: Arch) []const u8 {
        return switch (self) {
            .x86_64 => "x86_64-linux-musl",
            .aarch64 => "aarch64-linux-musl",
        };
    }
};

// Zig 0.17.1, checksums from https://ziglang.org/download/index.json
const zig_x86_64: Download = .{
    .url = "https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz",
    .sha256 = "3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a",
};
const zig_aarch64: Download = .{
    .url = "https://ziglang.org/download/0.17.1/zig-aarch64-linux-0.17.1.tar.xz",
    .sha256 = "a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795",
};

// Release tool checksums are the asset digests GitHub reports for each tag.
const gh = "https://github.com/";
const melange_x86_64: Download = .{
    .url = gh ++ "chainguard-dev/melange/releases/download/v0.67.0/melange_0.67.0_linux_amd64.tar.gz",
    .sha256 = "a74cd2f28f8087698dcd58b007831656700e39e3f994e780dc4b19e9cabf9345",
};
const melange_aarch64: Download = .{
    .url = gh ++ "chainguard-dev/melange/releases/download/v0.67.0/melange_0.67.0_linux_arm64.tar.gz",
    .sha256 = "489a7e8f51d1f1a28daa228bf6e966b2a377a234f95596f7b20f88e4de6e3580",
};
const apko_x86_64: Download = .{
    .url = gh ++ "chainguard-dev/apko/releases/download/v1.5.24/apko_1.5.24_linux_amd64.tar.gz",
    .sha256 = "45abf52f499f6bd8e835886560b9dfe424d95ff8a1de6db12028f77e5867e801",
};
const apko_aarch64: Download = .{
    .url = gh ++ "chainguard-dev/apko/releases/download/v1.5.24/apko_1.5.24_linux_arm64.tar.gz",
    .sha256 = "87abe6fbcbadca2856f97dd83e8b6c34dea7058102f0fa357cdddc326b3646f5",
};
const cosign_x86_64: Download = .{
    .url = gh ++ "sigstore/cosign/releases/download/v3.1.7/cosign-linux-amd64",
    .sha256 = "51c91de4d1a42872db0067b48518175e8cb08f6c1d53c21bdc8cb1c552f53afe",
};
const cosign_aarch64: Download = .{
    .url = gh ++ "sigstore/cosign/releases/download/v3.1.7/cosign-linux-arm64",
    .sha256 = "c84ae4e7cf6e53144927a255cc74f160d737d916332d2e78eec681ec33b90977",
};

/// Architecture of the engine that runs the pipeline.
pub fn engineArch(ctx: *dagger.module.Context) !Arch {
    const platform = try ctx.dag().defaultPlatform();
    if (std.mem.startsWith(u8, platform, "linux/amd64")) return .x86_64;
    if (std.mem.startsWith(u8, platform, "linux/arm64")) return .aarch64;
    return error.UnsupportedEngineArch;
}

fn fetch(ctx: *dagger.module.Context, item: Download) !dagger.File {
    const checksum = try std.fmt.allocPrint(ctx.allocator(), "sha256:{s}", .{item.sha256});
    return ctx.dag().http(item.url, null, null, checksum, null, null);
}

pub fn exec(ctr: dagger.Container, args: []const []const u8) !dagger.Container {
    return ctr.withExec(args, null, null, null, null, null, null, null, null, null, null);
}

/// Run a step and, if it fails, print what it said: the Zig SDK reports only
/// the exit code of a failed exec, which is not enough to fix anything.
pub fn run(ctr: dagger.Container, args: []const []const u8) !dagger.Container {
    return runWith(ctr, args, false);
}

/// `run` with root capabilities in the engine. Only melange's sandbox needs it.
pub fn runPrivileged(ctr: dagger.Container, args: []const []const u8) !dagger.Container {
    return runWith(ctr, args, true);
}

fn runWith(ctr: dagger.Container, args: []const []const u8, privileged: bool) !dagger.Container {
    // The status goes to a file: the SDK cannot decode Container.exitCode.
    const wrapper = [_][]const u8{ "sh", "-c", "\"$@\"; echo $? > /tmp/.status", "run" };
    var argv: [32][]const u8 = undefined;
    if (wrapper.len + args.len > argv.len) return error.TooManyArguments;
    @memcpy(argv[0..wrapper.len], &wrapper);
    @memcpy(argv[wrapper.len..][0..args.len], args);

    var base = ctr;
    var done = try base.withExec(argv[0 .. wrapper.len + args.len], null, null, null, null, null, null, null, privileged, null, null);
    var status = try done.file("/tmp/.status", null);
    if (!std.mem.eql(u8, std.mem.trim(u8, try status.contents(null, null), "\n"), "0")) {
        std.debug.print("{s}\n{s}\n", .{ try done.stdout(), try done.stderr() });
        return error.StepFailed;
    }
    return done;
}

pub fn sh(ctr: dagger.Container, script: []const u8) !dagger.Container {
    return exec(ctr, &.{ "sh", "-c", script });
}

pub fn env(ctr: dagger.Container, name: []const u8, value: []const u8) !dagger.Container {
    return ctr.withEnvVariable(name, value, null);
}

pub fn mountDir(ctr: dagger.Container, path: []const u8, dir: dagger.Directory) !dagger.Container {
    const dir_id = try dir.id();
    return ctr.withDirectory(path, dir_id.value, null, null, null, null, null, null);
}

pub fn mountFile(ctr: dagger.Container, path: []const u8, file: dagger.File, mode: ?i64) !dagger.Container {
    const file_id = try file.id();
    return ctr.withFile(path, file_id.value, mode, null, null);
}

pub fn baseImage(ctx: *dagger.module.Context) !dagger.Container {
    var ctr = try ctx.container();
    return ctr.from(alpine, null);
}

/// Alpine with Zig 0.17.1 unpacked from a checksum-verified tarball.
pub fn zigContainer(ctx: *dagger.module.Context) !dagger.Container {
    const archive = switch (try engineArch(ctx)) {
        .x86_64 => zig_x86_64,
        .aarch64 => zig_aarch64,
    };
    var ctr = try baseImage(ctx);
    ctr = try exec(ctr, &.{ "apk", "add", "--no-cache", "tar", "xz", "git", "ca-certificates" });
    ctr = try mountFile(ctr, "/tmp/zig.tar.xz", try fetch(ctx, archive), null);
    return sh(ctr, "mkdir /usr/local/zig && " ++
        "tar -xJf /tmp/zig.tar.xz -C /usr/local/zig --strip-components=1 && " ++
        "rm /tmp/zig.tar.xz && ln -s /usr/local/zig/zig /usr/local/bin/zig && zig version");
}

/// Unpack one binary from a release tarball into /usr/local/bin.
fn withTarTool(
    ctx: *dagger.module.Context,
    base: dagger.Container,
    item: Download,
    name: []const u8,
) !dagger.Container {
    var ctr = try mountFile(base, "/tmp/tool.tar.gz", try fetch(ctx, item), null);
    ctr = try env(ctr, "TOOL", name);
    return sh(ctr, "mkdir /tmp/tool && tar -xzf /tmp/tool.tar.gz -C /tmp/tool && " ++
        "install -m755 \"$(find /tmp/tool -type f -name \"$TOOL\")\" \"/usr/local/bin/$TOOL\" && " ++
        "rm -rf /tmp/tool /tmp/tool.tar.gz && \"$TOOL\" version");
}

/// melange with the bubblewrap runner, plus readelf to check what it packaged.
pub fn melangeContainer(ctx: *dagger.module.Context) !dagger.Container {
    const item = switch (try engineArch(ctx)) {
        .x86_64 => melange_x86_64,
        .aarch64 => melange_aarch64,
    };
    var ctr = try baseImage(ctx);
    ctr = try exec(ctr, &.{ "apk", "add", "--no-cache", "bubblewrap", "binutils", "tar", "ca-certificates" });
    return withTarTool(ctx, ctr, item, "melange");
}

pub fn apkoContainer(ctx: *dagger.module.Context) !dagger.Container {
    const item = switch (try engineArch(ctx)) {
        .x86_64 => apko_x86_64,
        .aarch64 => apko_aarch64,
    };
    var ctr = try baseImage(ctx);
    ctr = try exec(ctr, &.{ "apk", "add", "--no-cache", "ca-certificates" });
    return withTarTool(ctx, ctr, item, "apko");
}

pub fn cosignContainer(ctx: *dagger.module.Context) !dagger.Container {
    const item = switch (try engineArch(ctx)) {
        .x86_64 => cosign_x86_64,
        .aarch64 => cosign_aarch64,
    };
    var ctr = try baseImage(ctx);
    ctr = try exec(ctr, &.{ "apk", "add", "--no-cache", "ca-certificates" });
    ctr = try mountFile(ctr, "/usr/local/bin/cosign", try fetch(ctx, item), 0o755);
    return exec(ctr, &.{ "cosign", "version" });
}
