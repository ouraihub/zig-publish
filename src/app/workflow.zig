//! Orchestrate publishing from typed options. Only build executes manifest commands.
const std = @import("std");
const config = @import("config");
const rules = @import("rules");
const fs_paths = @import("fs_paths");
const manifest_io = @import("manifest_io");
const discover = @import("discover");
const operations = @import("operations");
const verify = @import("verify");
const install = @import("install");
const tools = @import("tools");
const runner = @import("runner");
const receipt = @import("receipt.zig");

pub const Options = struct {
    pub const Command = enum { init, check, clean, verify, build, run };
    pub const Mode = enum { none, light, full };
    dry_run: bool = false,
    verbose: bool = false,
    no_build: bool = false,
    name: ?[]const u8 = null,
    args: []const []const u8 = &.{},

    command: Command,
    file: []const u8 = "zig-publish.json",
    apply: bool = false,
    mode: Mode,
    release_plan: ?[]const u8 = null,
};

pub const Stage = enum(u8) {
    usage = 2,
    manifest = 3,
    toolchain = 4,
    checks = 5,
    build = 6,
    smoke = 7,
    verify = 8,
    install = 9,
    preserve = 10,
    clean = 11,
    launch = 12,
};

pub const Failure = struct {
    stage: Stage,
    cause: anyerror,
};

pub const Outcome = union(enum) { exited: u8, failed: Failure };

pub fn run(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, opts: Options, out: *std.Io.Writer) Outcome {
    var stage: Stage = .manifest;
    var code: u8 = 0;
    execute(a, io, env, opts, &stage, out, &code) catch |err| return .{ .failed = .{ .stage = stage, .cause = err } };
    return .{ .exited = code };
}

fn execute(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, opts: Options, stage: *Stage, out: *std.Io.Writer, code: *u8) !void {
    const root = std.Io.Dir.cwd();
    try fs_paths.checkRoot(io);
    try fs_paths.ensureNoSymlink(io, root, opts.file);
    if (opts.command == .init) {
        if (!std.mem.eql(u8, opts.file, "zig-publish.json")) return error.InitRequiresDefaultConfig;
        if (try fs_paths.stat(io, root, opts.file) == null) {
            try fs_paths.ensureNoSymlink(io, root, "build.zig");
            return @import("initialize.zig").create(a, io, root, opts.name, opts.dry_run, out);
        }
    }
    var cfg = try manifest_io.load(a, io, root, opts.file);
    const application = if (opts.command == .run) try runner.application(cfg.artifacts, opts.name) else null;
    try discover.expand(a, io, root, &cfg);
    try operations.check(a, io, root, cfg);
    try rules.validateCommands(cfg);
    if (opts.command == .clean) {
        stage.* = .clean;
        if (opts.mode != .none) _ = try operations.clean(io, root, cfg, opts.mode == .full, opts.apply, out);
        return;
    }
    if (cfg.artifacts.len == 0) return error.MissingArtifacts;
    if (opts.command == .init) {
        if (cfg.build.len == 0) return error.MissingBuild;
        return out.writeAll("Kept zig-publish.json. Next: zig-publish build\n");
    }
    if (opts.command == .check) {
        try out.print("checked {d} artifacts\n", .{cfg.artifacts.len});
        return;
    }
    stage.* = .verify;
    if (opts.release_plan != null) try rules.requireVersionPolicy(cfg);
    const source = if (opts.release_plan) |plan| try receipt.input(a, io, plan, opts.file) else null;
    if (source != null and opts.command == .build) {
        const tracked = try std.process.run(a, io, .{ .argv = &.{ "git", "--no-optional-locks", "ls-files", "-z", "--", "zig-out/" }, .stdout_limit = .limited(1024 * 1024) });
        if (!tracked.term.success()) @import("diagnostics").child("git", if (tracked.term == .exited) tracked.term.exited else 128, null, tracked.stderr);
        if (!tracked.term.success() or tracked.stdout.len != 0) return error.TrackedStagingFiles;
    }
    const version = if (source) |input| try rules.parseReleaseVersion(input.proposed_version) else null;
    if (opts.command == .verify or opts.no_build) {
        const files = try a.dupe(config.Artifact, cfg.artifacts);
        for (files) |*item| item.source = try std.fmt.allocPrint(a, "dist/{s}", .{item.destination});
        cfg.artifacts = files;
        if ((try verify.run(a, io, root, cfg, version, out)).findings != 0) return error.InvalidArtifact;
        if (source) |input| try receipt.finish(a, io, cfg, input, false);
        try out.print("verified {d} installed files\n", .{files.len});
        if (application) |name| {
            stage.* = .launch;
            try out.flush();
            code.* = try runner.launch(a, io, name, opts.args);
        }
        return;
    }
    stage.* = .manifest;
    if (cfg.build.len == 0) return error.MissingBuild;
    stage.* = .toolchain;
    try tools.probe(a, io, env, cfg);
    stage.* = .preserve;
    const before = try install.Snapshot.capture(a, io, root, cfg);
    stage.* = .checks;
    try runner.run(a, io, env, cfg, cfg.verify, version);
    stage.* = .build;
    // A previous install or receipt must not satisfy this invocation.
    if (opts.release_plan) |plan| try @import("staging.zig").prepare(a, io, root, cfg.artifacts, plan, opts.file);
    try runner.run(a, io, env, cfg, cfg.build, version);
    if (source != null) {
        stage.* = .verify;
        try operations.check(a, io, root, cfg);
        for (cfg.artifacts) |item| {
            const info = try fs_paths.stat(io, root, item.source) orelse return error.MissingBuildOutput;
            if (info.kind != .file) return error.MissingBuildOutput;
        }
    }
    stage.* = .smoke;
    try runner.run(a, io, env, cfg, cfg.smoke, version);
    stage.* = .verify;
    try operations.check(a, io, root, cfg);
    if ((try verify.run(a, io, root, cfg, version, out)).findings != 0) return error.InvalidArtifact;
    stage.* = .preserve;
    try before.confirm(io, root);
    if (source) |input| {
        stage.* = .verify;
        const current = try receipt.input(a, io, opts.release_plan.?, opts.file);
        if (!std.meta.eql(input.plan_sha256, current.plan_sha256) or
            !std.meta.eql(input.manifest_sha256, current.manifest_sha256)) return error.BuildInputChanged;
    }
    stage.* = .install;
    try install.run(a, io, root, cfg, version);
    stage.* = .preserve;
    try before.confirm(io, root);
    if (source) |input| {
        stage.* = .verify;
        const current = try receipt.input(a, io, opts.release_plan.?, opts.file);
        if (!std.mem.eql(u8, &input.plan_sha256, &current.plan_sha256) or
            !std.mem.eql(u8, &input.manifest_sha256, &current.manifest_sha256)) return error.BuildInputChanged;
        try receipt.finish(a, io, cfg, input, true);
    }
    try out.print("installed and verified {d} artifacts\n", .{cfg.artifacts.len});
    if (application) |name| {
        stage.* = .launch;
        try out.flush();
        code.* = try runner.launch(a, io, name, opts.args);
        return;
    }
    if (opts.mode != .none) {
        stage.* = .clean;
        _ = try operations.clean(io, root, cfg, opts.mode == .full, true, out);
        try before.confirm(io, root);
    }
}
