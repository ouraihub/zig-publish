//! Build commands and explicit, verified application launches use direct argv.
const std = @import("std");
const tools = @import("tools");
const config = @import("config");
const fs_paths = @import("fs_paths");
const Str = []const u8;

pub fn application(files: []const config.Artifact, wanted: ?Str) !Str {
    var chosen: ?Str = null;
    for (files) |file| {
        const leaf = std.fs.path.basenamePosix(file.destination);
        if (!std.ascii.endsWithIgnoreCase(leaf, ".exe") or file.initialize or
            !(std.mem.eql(u8, file.kind, "file") or std.mem.startsWith(u8, file.kind, "pe-"))) continue;
        if (wanted) |name| if (!std.ascii.eqlIgnoreCase(name, leaf[0 .. leaf.len - 4])) continue;
        if (chosen != null) return error.SelectApplication;
        chosen = file.destination;
    }
    return chosen orelse error.SelectApplication;
}

pub fn launch(a: std.mem.Allocator, io: std.Io, name: Str, args: []const Str) !u8 {
    const rel = try std.fmt.allocPrint(a, "dist/{s}", .{name});
    try fs_paths.ensureNoSymlink(io, .cwd(), rel);
    const argv = try a.alloc(Str, args.len + 1);
    argv[0] = try std.Io.Dir.cwd().realPathFileAlloc(io, rel, a);
    @memcpy(argv[1..], args);
    const status = try execute(io, .{ .argv = argv }, "application", null);
    if (status != .exited) return error.ApplicationTerminated;
    return status.exited;
}

fn sdk(a: std.mem.Allocator, env: *const std.process.Environ.Map) !Str {
    if (env.get("WEBVIEW2_SDK")) |s| {
        if (!std.fs.path.isAbsolute(s)) return error.ExpectedAbsoluteSdk;
        return s;
    }
    const profile = env.get("USERPROFILE") orelse return error.MissingSdk;
    return std.fs.path.join(a, &.{ profile, ".nuget/packages/microsoft.web.webview2/1.0.4370.26" });
}

/// The caller's command arena owns argv and the expanded arguments.
pub fn arguments(a: std.mem.Allocator, env: *const std.process.Environ.Map, cfg: config.Config, command: config.Command, version: ?std.SemanticVersion) ![]const Str {
    const argv = try a.alloc(Str, command.args.len + 1);
    argv[0] = try tools.executable(env, command.program);
    var used: usize = 1;
    for (command.args) |arg| {
        argv[used] = if (std.mem.eql(u8, arg, "{release-version}"))
            try std.fmt.allocPrint(a, "-Drelease-version={f}", .{version orelse continue})
        else if (std.mem.eql(u8, arg, "{target}"))
            try std.fmt.allocPrint(a, "-Dtarget={s}", .{cfg.target orelse return error.TargetRequired})
        else if (std.mem.eql(u8, arg, "{optimize}"))
            try std.fmt.allocPrint(a, "-Doptimize={s}", .{cfg.optimize orelse return error.ModeRequired})
        else if (std.mem.eql(u8, arg, "{webview2-sdk}"))
            try std.fmt.allocPrint(a, "-Dwebview2-sdk={s}", .{try sdk(a, env)})
        else
            arg;
        used += 1;
    }
    return argv[0..used];
}

pub fn run(a: std.mem.Allocator, io: std.Io, env: *const std.process.Environ.Map, cfg: config.Config, commands: []const config.Command, version: ?std.SemanticVersion) !void {
    var child_env = std.process.Environ.Map.init(a);
    defer child_env.deinit();
    const override = env.get("ZIG_EXE");
    if (commands.len != 0 and override != null) {
        const zig = try tools.executable(env, "zig");
        const dir = std.fs.path.dirname(zig) orelse return error.ExpectedAbsoluteToolPath;
        for (env.keys(), env.values()) |key, value| try child_env.put(key, value);
        if (env.get("PATH")) |previous| {
            const path = try std.fmt.allocPrint(a, "{s}{c}{s}", .{ dir, std.fs.path.delimiter, previous });
            defer a.free(path);
            try child_env.put("PATH", path);
        } else try child_env.put("PATH", dir);
    }
    for (commands, 0..) |command, i| {
        if (std.mem.indexOfAny(u8, command.program, "/\\") != null) try fs_paths.ensureNoSymlink(io, .cwd(), command.program);
        const argv = try arguments(a, env, cfg, command, version);
        std.debug.print("  command {d}: {s}\n", .{ i + 1, command.program });
        const term = try execute(io, .{
            .argv = argv,
            .stdin = .ignore,
            .environ_map = if (override != null) &child_env else null,
        }, command.program, i + 1);
        if (term != .exited or term.exited != 0) {
            std.debug.print("  child: {any}\n", .{term});
            return error.CommandFailed;
        }
    }
}

fn execute(io: std.Io, options: std.process.SpawnOptions, program: Str, index: ?usize) !std.process.Child.Term {
    // Direct inheritance keeps terminal behavior and avoids waiting for descendants' EOF.
    var child = try std.process.spawn(io, options);
    defer child.kill(io);
    const status = try child.wait(io);
    if (!status.success()) @import("diagnostics").child(program, if (status == .exited) status.exited else 128, index, "");
    return status;
}
