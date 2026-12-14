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
    pub const Command = enum { check, clean, verify, build };
    pub const Mode = enum { none, light, full };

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
};

pub const Failure = struct {
    stage: Stage,
    cause: anyerror,
};

pub fn run(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, opts: Options, out: *std.Io.Writer) ?Failure {
    var stage: Stage = .manifest;
    execute(a, io, env, opts, &stage, out) catch |err| return .{ .stage = stage, .cause = err };
    return null;
}

fn execute(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, opts: Options, stage: *Stage, out: *std.Io.Writer) !void {
    const root = std.Io.Dir.cwd();
    try fs_paths.checkRoot(io);
    try fs_paths.ensureNoSymlink(io, root, opts.file);
    var cfg = try manifest_io.load(a, io, root, opts.file);
    try discover.expand(a, io, root, &cfg);
    try operations.check(a, io, root, cfg);
    try rules.validateCommands(cfg);
    if (opts.command == .clean) {
        stage.* = .clean;
        if (opts.mode != .none) _ = try operations.clean(io, root, cfg, opts.mode == .full, opts.apply, out);
        return;
    }
    if (cfg.artifacts.len == 0) return error.MissingArtifacts;
    if (opts.command == .check) {
        try out.print("checked {d} artifacts\n", .{cfg.artifacts.len});
        return;
    }
    stage.* = .verify;
    const source = if (opts.release_plan) |plan| try receipt.input(a, io, plan, opts.file) else null;
    const version = if (source) |input| try rules.parseReleaseVersion(input.proposed_version) else null;
    if (opts.command == .verify) {
        const files = try a.dupe(config.Artifact, cfg.artifacts);
        for (files) |*item| item.source = try std.fmt.allocPrint(a, "dist/{s}", .{item.destination});
        cfg.artifacts = files;
        if ((try verify.run(a, io, root, cfg, version, out)).findings != 0) return error.InvalidArtifact;
        if (source) |input| try receipt.finish(a, io, cfg, input, false);
        try out.print("verified {d} installed files\n", .{files.len});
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
    try runner.run(a, io, env, cfg, cfg.build, version);
    stage.* = .smoke;
    try runner.run(a, io, env, cfg, cfg.smoke, version);
    stage.* = .verify;
    try operations.check(a, io, root, cfg);
    if ((try verify.run(a, io, root, cfg, version, out)).findings != 0) return error.InvalidArtifact;
    stage.* = .preserve;
    try before.confirm(io, root);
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
    if (opts.mode != .none) {
        stage.* = .clean;
        _ = try operations.clean(io, root, cfg, opts.mode == .full, true, out);
        try before.confirm(io, root);
    }
}
