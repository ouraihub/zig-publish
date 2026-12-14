//! Expand explicit asset sets from their authoritative indexes.
const std = @import("std");
const config = @import("config");
const paths = @import("path");
const fs_paths = @import("fs_paths");
const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;

pub fn expand(a: Allocator, io: std.Io, root: Dir, cfg: *config.Config) !void {
    if (cfg.assets.len == 0) return;
    var list: std.ArrayList(config.Artifact) = .empty;
    try list.appendSlice(a, cfg.artifacts);
    for (cfg.assets) |set| {
        try fs_paths.ensureNoSymlink(io, root, set.index);
        try paths.validate(set.source);
        try paths.validate(set.destination);
        const dir = try root.openDir(io, set.index, .{ .iterate = true, .follow_symlinks = false });
        defer dir.close(io);
        var walk = try dir.walkSelectively(a);
        defer walk.deinit();
        const before = list.items.len;
        while (try walk.next(io)) |entry| {
            if (entry.kind == .directory) {
                try walk.enter(io, entry);
                continue;
            }
            if (entry.kind != .file) return error.UnsafeAsset;
            for (set.suffixes) |suffix| {
                if (!std.mem.endsWith(u8, entry.basename, suffix)) continue;
                const file = try a.dupe(u8, entry.path);
                std.mem.replaceScalar(u8, file, '\\', '/');
                try list.append(a, .{
                    .source = try std.fmt.allocPrint(a, "{s}/{s}", .{ set.source, file }),
                    .destination = try std.fmt.allocPrint(a, "{s}/{s}", .{ set.destination, file }),
                });
                break;
            }
        }
        if (before == list.items.len) return error.EmptyAssetSet;
    }
    cfg.artifacts = list.items;
}
