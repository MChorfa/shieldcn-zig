const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    // ── Main executable ───────────────────────────
    const zigimg = b.dependency("zigimg", .{
        .target = target,
        .optimize = optimize,
    });

    const exe_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    exe_mod.addImport("zigimg", zigimg.module("zigimg"));

    const exe = b.addExecutable(.{
        .name = "shieldcn",
        .root_module = exe_mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    addPassthru(b, run_cmd);

    const run_step = b.step("run", "Run shieldcn server");
    run_step.dependOn(&run_cmd.step);

    // ── Unit tests ────────────────────────────────
    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    test_mod.addImport("zigimg", zigimg.module("zigimg"));

    const unit_tests = b.addTest(.{
        .name = "unit-tests",
        .root_module = test_mod,
        // Zig 0.16.0's own x86_64 backend crashed on these tests in Debug mode. Not tried with 0.17.
        .use_llvm = true,
    });

    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_unit_tests.step);

    // ── Check (fast compile for CI) ───────────────
    const check_exe = b.addExecutable(.{
        .name = "shieldcn-check",
        .root_module = exe_mod,
    });
    const check_step = b.step("check", "Check compilation");
    check_step.dependOn(&check_exe.step);

    // ── Dagger CI Module ─────────────────────────
    const dagger_sdk = b.dependency("dagger_sdk", .{
        .target = target,
        .optimize = optimize,
    });

    const ci_mod = b.createModule(.{
        .root_source_file = b.path("ci/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    ci_mod.addImport("dagger_sdk", dagger_sdk.module("dagger_sdk"));

    const ci_exe = b.addExecutable(.{
        .name = "module",
        .root_module = ci_mod,
    });
    b.installArtifact(ci_exe);

    const ci_step = b.step("ci", "Build Dagger CI module");
    ci_step.dependOn(&ci_exe.step);

    // The Dagger SDK looks for a step with this name, and without it builds everything. It
    // brings its own Zig 0.16.0, which cannot compile the server any more. So this file and
    // ci/ have to work with both versions.
    const runtime_step = b.step("module-runtime", "Install the Dagger CI module for the SDK");
    runtime_step.dependOn(&b.addInstallArtifact(ci_exe, .{}).step);
}

fn addPassthru(b: *std.Build, run: *std.Build.Step.Run) void {
    if (comptime @hasDecl(std.Build.Step.Run, "addPassthruArgs")) {
        run.addPassthruArgs();
    } else if (comptime @hasField(std.Build, "args")) {
        if (@field(b, "args")) |args| {
            run.addArgs(args);
        }
    }
}
