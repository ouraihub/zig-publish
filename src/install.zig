//! Each managed file is replaced atomically, not the whole directory.
const std = @import("std");
const Config = @import("config").Config;
const paths = @import("path");
const Io = std.Io;
const Sha = std.crypto.hash.sha2.Sha256;
const Digest = [Sha.digest_length]u8;
const Allocator = std.mem.Allocator;
const Str = []const u8;

fn digest(io: Io, root: Io.Dir, path: Str) !Digest {
    const file = try root.openFile(io,path,.{.follow_symlinks=false,.allow_directory=false});
    defer file.close(io);
    var hash = Sha.init(.{});
    var buf: [65536]u8 = undefined;
    var pos: u64 = 0;
    while (true) {
        const n = try file.readPositionalAll(io,&buf,pos);
        hash.update(buf[0..n]);
        pos += n;
        if (n != buf.len) return hash.finalResult();
    }
}

const Files = std.StringHashMapUnmanaged(?Digest);

/// The caller owns an arena for all snapshot paths, including formerly absent files.
pub const Snapshot = struct {
    files: Files = .empty,
    pub fn capture(a: Allocator, io: Io, root: Io.Dir, cfg: Config) !Snapshot {
        var self = Snapshot{};
        for (cfg.preserve) |p| {
            try paths.ensureNoSymlink(io,root,p);
            const info = try paths.stat(io,root,p) orelse {
                try self.files.put(a,p,null);
                continue;
            };
            if (info.kind == .file) {
                try self.files.put(a,p,try digest(io,root,p));
                continue;
            }
            try paths.preflightTree(a,io,root,p);
            const dir = try root.openDir(io,p,.{.iterate=true,.follow_symlinks=false});
            defer dir.close(io);
            var walk = try dir.walkSelectively(a);
            defer walk.deinit();
            while (try walk.next(io)) |entry| {
                if (entry.kind == .directory) {
                    try walk.enter(io,entry);
                    continue;
                }
                const name = try std.fmt.allocPrint(a,"{s}/{s}",.{p,entry.path});
                std.mem.replaceScalar(u8,name,'\\','/');
                try self.files.put(a,name,try digest(io,entry.dir,entry.basename));
            }
        }
        return self;
    }
    pub fn confirm(self: *const Snapshot, io: Io, root: Io.Dir) !void {
        var it = self.files.iterator();
        while (it.next()) |item| {
            const p = item.key_ptr.*;
            errdefer std.debug.print("preserve: {s}\n",.{p});
            try paths.ensureNoSymlink(io,root,p);
            if (item.value_ptr.*) |expected| {
                if (!std.mem.eql(u8,&expected,&try digest(io,root,p))) return error.PreservedFileChanged;
            } else if (try paths.stat(io,root,p) != null) return error.PreservedFileCreated;
        }
    }
};

fn destination(a: Allocator, name: Str) !Str {
    return std.fmt.allocPrint(a,"dist/{s}",.{name});
}

pub fn run(a: Allocator,io: Io,root: Io.Dir,cfg: Config) !void {
    // Probe all existing targets first so a busy target cannot partially upgrade its peers.
    for (cfg.artifacts) |item| {
        const dest = try destination(a,item.destination);
        errdefer std.debug.print("preflight: {s}\n",.{dest});
        try paths.ensureNoSymlink(io,root,dest);
        const info = try paths.stat(io,root,dest) orelse continue;
        if (info.kind != .file) return error.ExpectedFile;
        if (item.initialize) continue;
        const handle = try root.openFile(io,dest,.{.mode=.read_write,.follow_symlinks=false,.lock=.exclusive,.lock_nonblocking=true});
        handle.close(io);
    }
    for (cfg.artifacts) |item| {
        const dest = try destination(a,item.destination);
        errdefer std.debug.print("install: {s} -> {s}\n",.{item.source,dest});
        try paths.ensureNoSymlink(io,root,dest);
        if (item.initialize and try paths.stat(io,root,dest) != null) continue;
        try paths.ensureNoSymlink(io,root,item.source);
        const expected = try digest(io,root,item.source);
        const parent = std.fs.path.dirname(dest).?;
        const dir = try root.createDirPathOpen(io,parent,.{.open_options=.{.follow_symlinks=false}});
        defer dir.close(io);
        const name = std.fs.path.basename(dest);
        var random: [16]u8 = undefined;
        io.random(&random);
        const tmp = std.fmt.bytesToHex(random,.lower);
        const src = try root.openFile(io,item.source,.{.follow_symlinks=false,.allow_directory=false});
        defer src.close(io);
        const file = try dir.createFile(io,&tmp,.{.exclusive=true,.permissions=(try src.stat(io)).permissions});
        var pending = true;
        defer if (pending) dir.deleteFile(io,&tmp) catch {};
        {
            defer file.close(io);
            var buffer: [65536]u8 = undefined;
            var pos: u64 = 0;
            while (true) {
                const n = try src.readPositionalAll(io,&buffer,pos);
                try file.writePositionalAll(io,buffer[0..n],pos);
                pos += n;
                if (n != buffer.len) break;
            }
        }
        if (!std.mem.eql(u8,&expected,&try digest(io,dir,&tmp))) return error.CopyMismatch;
        if (item.initialize) try dir.renamePreserve(&tmp,dir,name,io) else try dir.rename(&tmp,dir,name,io);
        pending=false;
        if (!std.mem.eql(u8,&expected,&try digest(io,dir,name))) return error.InstallMismatch;
    }
}
