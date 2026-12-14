//! Move only previously declared outputs out of the build's way. Never move dist or a whole tree.
const std = @import("std");
const paths = @import("fs_paths");
const receipt = @import("receipt.zig");
const Artifact = @import("config").Artifact;
const Io = std.Io;
const Text = []const u8;

pub fn prepare(a: std.mem.Allocator, io: Io, root: Io.Dir, artifacts: []const Artifact, plan: Text, manifest: Text) !void {
    var previous: std.ArrayList(Text) = .empty;
    for (0..artifacts.len + 1) |i| {
        const rel = if (i == 0) receipt.file else artifacts[i - 1].source;
        if (i != 0 and std.ascii.eqlIgnoreCase(rel, receipt.file)) return error.ReservedReceiptPath;
        if (std.ascii.eqlIgnoreCase(rel, plan) or std.ascii.eqlIgnoreCase(rel, manifest)) return error.BuildInputOverlap;
        try paths.ensureNoSymlink(io, root, rel);
        const info = try paths.stat(io, root, rel) orelse continue;
        if (info.kind != .file) return error.ExpectedFile;
        try previous.append(a, rel);
    }
    if (previous.items.len == 0) return;
    var random: [16]u8 = undefined;
    io.random(&random);
    const backup = try std.fmt.allocPrint(a, "zig-out/.previous-{s}", .{std.fmt.bytesToHex(random, .lower)});
    try root.createDir(io, backup, .default_dir);
    errdefer std.debug.print("Previous staging files retained under {s}\n", .{backup});
    {
        const dir = try root.openDir(io, backup, .{ .follow_symlinks = false });
        defer dir.close(io);
        for (previous.items) |rel| {
            // Several destinations can share a single source.
            if (try paths.stat(io, root, rel) == null) continue;
            const name = rel["zig-out/".len..];
            if (std.fs.path.dirnamePosix(name)) |parent| try dir.createDirPath(io, parent);
            try root.renamePreserve(rel, dir, name, io);
        }
    }
    // Only the files moved above can be present; no project commands have run since creation.
    try paths.preflightTree(a, io, root, backup);
    try root.deleteTree(io, backup);
}
