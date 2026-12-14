const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const config = b.createModule(.{ .root_source_file = b.path("src/manifest/config.zig") });
    const path = b.createModule(.{ .root_source_file = b.path("src/manifest/path.zig") });
    const rules = b.createModule(.{
        .root_source_file = b.path("src/manifest/rules.zig"),
        .imports = &.{ .{ .name = "config", .module = config }, .{ .name = "path", .module = path } },
    });
    const fs_paths = b.createModule(.{
        .root_source_file = b.path("src/fs/paths.zig"),
        .imports = &.{.{ .name = "path", .module = path }},
    });
    const manifest_io = b.createModule(.{
        .root_source_file = b.path("src/fs/manifest_io.zig"),
        .imports = &.{.{ .name = "config", .module = config }},
    });
    const discover = b.createModule(.{
        .root_source_file = b.path("src/fs/discover.zig"),
        .imports = &.{
            .{ .name = "config", .module = config },
            .{ .name = "path", .module = path },
            .{ .name = "fs_paths", .module = fs_paths },
        },
    });
    const checked_files = &[_]std.Build.Module.Import{
        .{ .name = "config", .module = config },
        .{ .name = "path", .module = path },
        .{ .name = "fs_paths", .module = fs_paths },
        .{ .name = "rules", .module = rules },
    };
    const operations = b.createModule(.{ .root_source_file = b.path("src/fs/operations.zig"), .imports = checked_files });
    const verify = b.createModule(.{ .root_source_file = b.path("src/fs/verify.zig"), .imports = checked_files });
    const install = b.createModule(.{
        .root_source_file = b.path("src/fs/install.zig"),
        .imports = &.{
            .{ .name = "config", .module = config },
            .{ .name = "fs_paths", .module = fs_paths },
            .{ .name = "verify", .module = verify },
        },
    });
    const tools = b.createModule(.{
        .root_source_file = b.path("src/exec/tools.zig"),
        .imports = &.{.{ .name = "config", .module = config }},
    });
    const runner = b.createModule(.{
        .root_source_file = b.path("src/exec/runner.zig"),
        .imports = &.{
            .{ .name = "config", .module = config },
            .{ .name = "tools", .module = tools },
            .{ .name = "fs_paths", .module = fs_paths },
        },
    });
    const workflow = b.createModule(.{
        .root_source_file = b.path("src/app/workflow.zig"),
        .imports = &.{
            .{ .name = "config", .module = config },
            .{ .name = "rules", .module = rules },
            .{ .name = "fs_paths", .module = fs_paths },
            .{ .name = "manifest_io", .module = manifest_io },
            .{ .name = "discover", .module = discover },
            .{ .name = "operations", .module = operations },
            .{ .name = "verify", .module = verify },
            .{ .name = "install", .module = install },
            .{ .name = "tools", .module = tools },
            .{ .name = "runner", .module = runner },
        },
    });
    const main = b.createModule(.{
        .root_source_file = b.path("src/cli/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "workflow", .module = workflow }},
    });
    const exe = b.addExecutable(.{ .name = "zig-publish", .root_module = main });
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run", "Run zig-publish").dependOn(&run.step);
    const test_step = b.step("test", "Run publish fixtures");
    const fixtures = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/publish_test.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "config", .module = config },
            .{ .name = "path", .module = path },
            .{ .name = "operations", .module = operations },
            .{ .name = "verify", .module = verify },
            .{ .name = "install", .module = install },
        },
    }) });
    const verify_fixtures = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("tests/verify_tests.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "config", .module = config },
            .{ .name = "verify", .module = verify },
            .{ .name = "rules", .module = rules },
            .{ .name = "runner", .module = runner },
        },
    }) });
    test_step.dependOn(&b.addRunArtifact(fixtures).step);
    test_step.dependOn(&b.addRunArtifact(verify_fixtures).step);
}
