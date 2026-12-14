//! Reject ambiguous manifests before any child process or filesystem mutation.
const std = @import("std");
const Config = @import("config").Config;
const paths = @import("path");
const fs_paths = @import("fs_paths");
const rules = @import("rules");
const Io = std.Io;
const Str = []const u8;

fn checkClean(io: Io, root: Io.Dir, cfg: Config, rel: Str) !void {
    try fs_paths.ensureNoSymlink(io, root, rel);
    try rules.checkCleanPath(rel);
    if (!std.mem.eql(u8, rel, ".zig-cache")) {
        if (try fs_paths.stat(io, root, rel)) |info| if (info.kind != .file) return error.ExpectedFile;
    }
    try rules.checkCleanOverlap(cfg, rel);
}

pub fn check(a: std.mem.Allocator, io: Io, root: Io.Dir, cfg: Config) !void {
    for (cfg.preserve) |rel| {
        try fs_paths.ensureNoSymlink(io, root, rel);
        try rules.checkPreserve(rel);
    }
    for (cfg.licenses) |rel| try fs_paths.ensureNoSymlink(io, root, rel);
    for ([_][]const Str{ cfg.clean.light, cfg.clean.full }) |items| {
        for (items) |rel| {
            errdefer std.debug.print("clean path: {s}\n", .{rel});
            try checkClean(io, root, cfg, rel);
        }
    }
    try fs_paths.ensureNoSymlink(io, root, ".zig-cache");
    try fs_paths.ensureNoSymlink(io, root, "zig-out");
    var destinations: rules.Destinations = .{};
    defer destinations.deinit(a);
    for (cfg.artifacts) |item| {
        errdefer std.debug.print("artifact: {s} -> {s}\n", .{ item.source, item.destination });
        try fs_paths.ensureNoSymlink(io, root, item.source);
        try rules.checkStaging(item.source);
        try paths.validate(item.destination);
        const dest = try std.fmt.allocPrint(a, "dist/{s}", .{item.destination});
        defer a.free(dest);
        try fs_paths.ensureNoSymlink(io, root, dest);
        if (try fs_paths.stat(io, root, dest)) |info| if (info.kind != .file) return error.ExpectedFile;
        try rules.checkArtifactOverlap(cfg, item.source, dest);
        try destinations.add(a, dest);
        try rules.checkArtifactMetadata(a, item);
    }
    try destinations.checkOverlaps();
}

pub fn clean(io: Io, root: Io.Dir, cfg: Config, full: bool, apply: bool, out: anytype) !usize {
    const items = if (full) cfg.clean.full else cfg.clean.light;
    for (items) |rel| {
        errdefer std.debug.print("preflight: {s}\n", .{rel});
        try checkClean(io, root, cfg, rel);
        if (std.mem.eql(u8, rel, ".zig-cache")) try fs_paths.preflightTree(std.heap.page_allocator, io, root, rel);
    }
    for (items) |rel| {
        try out.print("{s} {s}\n", .{ if (apply) "remove" else "would remove", rel });
        if (!apply) continue;
        errdefer std.debug.print("cleanup failed: {s}\n", .{rel});
        try fs_paths.ensureNoSymlink(io, root, rel);
        if (std.mem.eql(u8, rel, ".zig-cache")) {
            try root.deleteTree(io, rel);
        } else root.deleteFile(io, rel) catch |err| if (err != error.FileNotFound) return err;
    }
    return 0;
}
