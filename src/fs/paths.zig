//! Guard filesystem access with lexical validation and no-follow checks.
const std = @import("std");
const path = @import("path");
const Str = []const u8;
const Io = std.Io;
const Error = path.Error || Io.Dir.StatFileError;

pub fn checkRoot(io: Io) !void {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const name = buf[0..try std.process.currentPath(io, &buf)];
    if (std.fs.path.dirname(name) == null or std.mem.startsWith(u8, name, "\\\\")) return error.UnsafeRoot;
    var current: Str = name;
    while (std.fs.path.dirname(current)) |parent| {
        if ((try Io.Dir.cwd().statFile(io, current, .{ .follow_symlinks = false })).kind != .directory) return error.UnsafeRoot;
        current = parent;
    }
}

pub fn stat(io: Io, root: Io.Dir, name: Str) Error!?Io.File.Stat {
    const info = root.statFile(io, name, .{ .follow_symlinks = false }) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    if (info.kind != .directory and (info.kind != .file or info.nlink != 1)) return error.UnsafePath;
    return info;
}

pub fn ensureNoSymlink(io: Io, root: Io.Dir, rel: Str) Error!void {
    try path.validate(rel);
    for (rel, 0..) |ch, i| {
        if (ch != '/') continue;
        const info = try stat(io, root, rel[0..i]) orelse return;
        if (info.kind != .directory) return error.UnsafePath;
    }
    _ = try stat(io, root, rel);
}

pub fn preflightTree(a: std.mem.Allocator, io: Io, root: Io.Dir, rel: Str) !void {
    try ensureNoSymlink(io, root, rel);
    const info = try stat(io, root, rel) orelse return;
    if (info.kind != .directory) return error.ExpectedDirectory;
    const dir = try root.openDir(io, rel, .{ .iterate = true, .follow_symlinks = false });
    defer dir.close(io);
    var walker = try dir.walkSelectively(a);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        const item = try stat(io, entry.dir, entry.basename) orelse return error.TreeChanged;
        if (item.kind != entry.kind) return error.TreeChanged;
        if (item.kind == .directory) try walker.enter(io, entry);
    }
}
