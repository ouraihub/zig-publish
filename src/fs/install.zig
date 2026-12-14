//! Each managed file is replaced atomically, not the whole directory.
const std = @import("std");
const Config = @import("config").Config;
const paths = @import("fs_paths");
const verify = @import("verify");
const Io = std.Io;
const Sha = std.crypto.hash.sha2.Sha256;
const Digest = [Sha.digest_length]u8;
const Allocator = std.mem.Allocator;
const Str = []const u8;

pub fn digest(io: std.Io, root: std.Io.Dir, path: []const u8) ![32]u8 {
    try paths.ensureNoSymlink(io, root, path);
    const file = try root.openFile(io, path, .{ .follow_symlinks = false, .allow_directory = false });
    defer file.close(io);
    var hash = Sha.init(.{});
    var buf: [65536]u8 = undefined;
    var pos: u64 = 0;
    while (true) {
        const n = try file.readPositionalAll(io, &buf, pos);
        hash.update(buf[0..n]);
        pos += n;
        if (n != buf.len) return hash.finalResult();
    }
}

const Entry = union(enum) { absent, directory, file: Digest };
const Files = std.StringHashMapUnmanaged(Entry);

/// The caller owns the manifest and an arena for the snapshot paths.
pub const Snapshot = struct {
    preserve: []const Str,
    files: Files = .empty,

    pub fn capture(a: Allocator, io: Io, root: Io.Dir, cfg: Config) !Snapshot {
        var self = Snapshot{ .preserve = cfg.preserve };
        for (cfg.preserve) |p| {
            try paths.ensureNoSymlink(io, root, p);
            const info = try paths.stat(io, root, p) orelse {
                try self.files.put(a, p, .absent);
                continue;
            };
            if (info.kind == .file) {
                try self.files.put(a, p, .{ .file = try digest(io, root, p) });
                continue;
            }
            try self.files.put(a, p, .directory);
            const dir = try root.openDir(io, p, .{ .iterate = true, .follow_symlinks = false });
            defer dir.close(io);
            var walk = try dir.walkSelectively(a);
            defer walk.deinit();
            errdefer while (walk.stack.items.len != 0) walk.leave(io);
            while (try walk.next(io)) |entry| {
                const name = try std.fmt.allocPrint(a, "{s}/{s}", .{ p, entry.path });
                std.mem.replaceScalar(u8, name, std.fs.path.sep, '/');
                if (entry.kind == .directory) {
                    const child = try paths.stat(io, entry.dir, entry.basename) orelse return error.TreeChanged;
                    if (child.kind != .directory) return error.TreeChanged;
                    try self.files.put(a, name, .directory);
                    try walk.enter(io, entry);
                } else {
                    try self.files.put(a, name, .{ .file = try digest(io, entry.dir, entry.basename) });
                }
            }
        }
        return self;
    }

    pub fn confirm(self: *const Snapshot, io: Io, root: Io.Dir) !void {
        var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
        defer arena.deinit();
        const current = try capture(arena.allocator(), io, root, .{ .preserve = self.preserve });
        var it = self.files.iterator();
        while (it.next()) |item| {
            const p = item.key_ptr.*;
            errdefer std.debug.print("preserve: {s}\n", .{p});
            const actual = current.files.get(p) orelse return error.PreservedFileChanged;
            if (!std.meta.eql(item.value_ptr.*, actual)) {
                if (item.value_ptr.* == .absent) return error.PreservedFileCreated;
                return error.PreservedFileChanged;
            }
        }
        if (current.files.count() != self.files.count()) return error.PreservedFileCreated;
    }
};

fn destination(a: Allocator, name: Str) !Str {
    return std.fmt.allocPrint(a, "dist/{s}", .{name});
}

pub fn run(a: Allocator, io: Io, root: Io.Dir, cfg: Config, version: ?std.SemanticVersion) !void {
    // Probe all existing targets first so a busy target cannot partially upgrade its peers.
    for (cfg.artifacts) |item| {
        const dest = try destination(a, item.destination);
        defer a.free(dest);
        errdefer std.debug.print("preflight: {s}\n", .{dest});
        try paths.ensureNoSymlink(io, root, dest);
        const info = try paths.stat(io, root, dest) orelse continue;
        if (info.kind != .file) return error.ExpectedFile;
        if (item.initialize) {
            try verify.checkArtifact(a, io, root, dest, item, version);
            continue;
        }
        const handle = try root.openFile(io, dest, .{ .mode = .read_write, .follow_symlinks = false, .lock = .exclusive, .lock_nonblocking = true });
        handle.close(io);
    }
    for (cfg.artifacts) |item| {
        const dest = try destination(a, item.destination);
        defer a.free(dest);
        errdefer std.debug.print("install: {s} -> {s}\n", .{ item.source, dest });
        try paths.ensureNoSymlink(io, root, dest);
        if (item.initialize and try paths.stat(io, root, dest) != null) continue;
        const expected = try digest(io, root, item.source);
        const parent = std.fs.path.dirname(dest).?;
        const dir = try root.createDirPathOpen(io, parent, .{ .open_options = .{ .follow_symlinks = false } });
        defer dir.close(io);
        const name = std.fs.path.basename(dest);
        var random: [16]u8 = undefined;
        io.random(&random);
        const tmp = std.fmt.bytesToHex(random, .lower);
        const src = try root.openFile(io, item.source, .{ .follow_symlinks = false, .allow_directory = false });
        defer src.close(io);
        const file = try dir.createFile(io, &tmp, .{ .exclusive = true, .permissions = (try src.stat(io)).permissions });
        var pending = true;
        defer if (pending) dir.deleteFile(io, &tmp) catch {};
        {
            defer file.close(io);
            var buffer: [65536]u8 = undefined;
            var pos: u64 = 0;
            while (true) {
                const n = try src.readPositionalAll(io, &buffer, pos);
                try file.writePositionalAll(io, buffer[0..n], pos);
                pos += n;
                if (n != buffer.len) break;
            }
        }
        if (!std.mem.eql(u8, &expected, &try digest(io, dir, &tmp))) return error.CopyMismatch;
        if (item.initialize) try dir.renamePreserve(&tmp, dir, name, io) else try dir.rename(&tmp, dir, name, io);
        pending = false;
        if (!std.mem.eql(u8, &expected, &try digest(io, dir, name))) return error.InstallMismatch;
    }
}
