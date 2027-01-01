//! Packaging with melange and apko, publishing, and signing.
//!
//! The apk signing key is generated, used and deleted inside one exec, on a
//! tmpfs. It is never in a layer, an exported directory or a CI artifact.
const std = @import("std");
const dagger = @import("dagger_sdk");
const tools = @import("tools.zig");
const compile = @import("compile.zig");

const build_script = @embedFile("scripts/build-apk.sh");
const check_script = @embedFile("scripts/check-apk.sh");
const publish_script = @embedFile("scripts/publish.sh");
const rehearse_script = @embedFile("scripts/check-publish.sh");
const sign_script = @embedFile("scripts/sign.sh");

// go-containerregistry speaks plain HTTP to *.localhost names.
const rehearsal_repo = "registry.localhost:5000/shieldcn";

pub const Login = struct { user: []const u8, token: dagger.Secret };

pub const Target = struct {
    repository: []const u8,
    tag: []const u8,
    login: ?Login = null,
    /// Set only for the rehearsal, where the registry runs inside the engine.
    registry: ?dagger.Service = null,
};

fn withScript(ctr: dagger.Container, name: []const u8, text: []const u8) !dagger.Container {
    var buf: [64]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, "/scripts/{s}", .{name});
    return ctr.withNewFile(path, text, null, null, null);
}

fn bind(ctr: dagger.Container, alias: []const u8, service: dagger.Service) !dagger.Container {
    var svc = service;
    const id = try svc.id();
    return ctr.withServiceBinding(alias, id.value);
}

fn withSecret(ctr: dagger.Container, name: []const u8, secret: dagger.Secret) !dagger.Container {
    var value = secret;
    const id = try value.id();
    return ctr.withSecretVariable(name, id.value);
}

/// Everything melange needs for one architecture: the config, the binary and
/// the licence texts.
fn melangeInput(ctx: *dagger.module.Context, src: dagger.Directory, arch: tools.Arch) !dagger.Directory {
    var build_out = try compile.buildForTarget(ctx, src, arch.muslTarget());
    var binary = try build_out.file("./bin/shieldcn");
    var config = try src.file("melange.yaml");
    const binary_id = try binary.id();
    const config_id = try config.id();

    var dir = try ctx.directory();
    dir = try dir.withFile("zig-out/bin/shieldcn", binary_id.value, 0o755, null);
    dir = try dir.withFile("melange.yaml", config_id.value, null, null);
    return compile.withLicences(src, dir, .source);
}

/// Signed apk repository for x86_64 and aarch64, plus the public key.
/// Needs a host that can run both architectures (binfmt), and runs melange's
/// bubblewrap sandbox, so this one step has root capabilities in the engine.
pub fn packages(ctx: *dagger.module.Context, src: dagger.Directory) !dagger.Directory {
    var ctr = try tools.melangeContainer(ctx);
    ctr = try tools.mountDir(ctr, "/in/x86_64", try melangeInput(ctx, src, .x86_64));
    ctr = try tools.mountDir(ctr, "/in/aarch64", try melangeInput(ctx, src, .aarch64));
    ctr = try withScript(ctr, "build-apk.sh", build_script);
    ctr = try withScript(ctr, "check-apk.sh", check_script);
    ctr = try ctr.withMountedTemp("/keys", null, null);
    ctr = try ctr.withWorkdir("/in", null);
    ctr = try tools.runPrivileged(ctr, &.{ "sh", "/scripts/build-apk.sh" });
    return ctr.directory("/out", null);
}

/// apko with the apk repository, the public key and apko.yaml in place.
fn apkoWith(ctx: *dagger.module.Context, src: dagger.Directory, pkgs: dagger.Directory) !dagger.Container {
    var ctr = try tools.apkoContainer(ctx);
    ctr = try tools.mountFile(ctr, "/cfg/apko.yaml", try src.file("apko.yaml"), null);
    ctr = try tools.mountDir(ctr, "/pkg", pkgs);
    ctr = try ctr.withWorkdir("/tmp", null);
    return tools.exec(ctr, &.{ "mkdir", "-p", "/out" });
}

/// The multi-arch image as a tarball, without pushing it anywhere.
pub fn imageTarball(ctx: *dagger.module.Context, src: dagger.Directory, pkgs: dagger.Directory) !dagger.File {
    var ctr = try apkoWith(ctx, src, pkgs);
    ctr = try tools.run(ctr, &.{
        "apko",          "build",            "/cfg/apko.yaml",       "shieldcn:check",
        "/out/apko.tar", "--arch",           "amd64,arm64",          "--repository-append",
        "/pkg/packages", "--keyring-append", "/pkg/melange.rsa.pub", "--sbom=false",
    });
    return ctr.file("/out/apko.tar", null);
}

/// Ready to push with publish.sh, which leaves in /out what a release needs: the
/// image reference by digest, the apk files under unique names and the public key.
fn publisher(
    ctx: *dagger.module.Context,
    src: dagger.Directory,
    pkgs: dagger.Directory,
    target: Target,
) !dagger.Container {
    var ctr = try apkoWith(ctx, src, pkgs);
    ctr = try withScript(ctr, "publish.sh", publish_script);
    ctr = try ctr.withMountedTemp("/auth", null, null);
    ctr = try tools.env(ctr, "DOCKER_CONFIG", "/auth");
    ctr = try tools.env(ctr, "REPO", target.repository);
    ctr = try tools.env(ctr, "TAG", target.tag);
    if (target.login) |login| {
        ctr = try tools.env(ctr, "REGISTRY_USER", login.user);
        ctr = try withSecret(ctr, "REGISTRY_TOKEN", login.token);
    }
    if (target.registry) |service| ctr = try bind(ctr, "registry.localhost", service);
    return ctr;
}

pub fn release(
    ctx: *dagger.module.Context,
    src: dagger.Directory,
    target: Target,
) !dagger.Directory {
    var ctr = try publisher(ctx, src, try packages(ctx, src), target);
    ctr = try tools.run(ctr, &.{ "sh", "/scripts/publish.sh" });
    return ctr.directory("/out", null);
}

fn registryService(ctx: *dagger.module.Context) !dagger.Service {
    var ctr = try ctx.container();
    ctr = try ctr.from(tools.registry, null);
    ctr = try ctr.withExposedPort(5000, null, null, null);
    return ctr.asService(null, true, null, null, null, null);
}

/// Start the apko image for this engine's architecture and ask it for /health.
fn serveImage(ctx: *dagger.module.Context, tarball: dagger.File) !void {
    var file = tarball;
    const file_id = try file.id();
    var image = try ctx.container();
    image = try image.import(file_id.value, null);

    var licences = try image.directory("/usr/share/licenses/shieldcn", null);
    if ((try licences.entries(null)).len != compile.licence_files.len) return error.MissingLicences;
    try compile.requireCertificates(image);

    image = try image.withExposedPort(5335, null, null, null);
    const service = try image.asService(null, true, null, null, null, null);
    var probe = try bind(try tools.baseImage(ctx), "server", service);
    probe = try tools.exec(probe, &.{ "wget", "-qO-", "http://server:5335/health" });
    _ = try probe.sync();
}

/// The release path without GHCR or signing: build and sign the packages,
/// publish to a throwaway registry, and run the image that was built.
pub fn rehearse(ctx: *dagger.module.Context, src: dagger.Directory) !dagger.Directory {
    const pkgs = try packages(ctx, src);
    const service = try registryService(ctx);
    // check-publish.sh sets the tag itself, because it publishes twice.
    var ctr = try publisher(ctx, src, pkgs, .{
        .repository = rehearsal_repo,
        .tag = "",
        .registry = service,
    });
    ctr = try withScript(ctr, "check-publish.sh", rehearse_script);
    ctr = try tools.run(ctr, &.{ "sh", "/scripts/check-publish.sh" });
    var out = try ctr.directory("/out", null);
    _ = try out.sync();

    try serveImage(ctx, try imageTarball(ctx, src, pkgs));
    return out;
}

/// Sign an image by digest with the workflow's own OIDC identity (keyless).
pub fn sign(
    ctx: *dagger.module.Context,
    image_ref: []const u8,
    login: Login,
    oidc_url: dagger.Secret,
    oidc_token: dagger.Secret,
) ![]const u8 {
    var ctr = try tools.cosignContainer(ctx);
    ctr = try withScript(ctr, "sign.sh", sign_script);
    ctr = try ctr.withMountedTemp("/auth", null, null);
    ctr = try tools.env(ctr, "DOCKER_CONFIG", "/auth");
    ctr = try tools.env(ctr, "IMAGE_REF", image_ref);
    ctr = try tools.env(ctr, "REGISTRY_USER", login.user);
    ctr = try withSecret(ctr, "REGISTRY_TOKEN", login.token);
    ctr = try withSecret(ctr, "ACTIONS_ID_TOKEN_REQUEST_URL", oidc_url);
    ctr = try withSecret(ctr, "ACTIONS_ID_TOKEN_REQUEST_TOKEN", oidc_token);
    ctr = try tools.run(ctr, &.{ "sh", "/scripts/sign.sh" });
    return ctr.stdout();
}
