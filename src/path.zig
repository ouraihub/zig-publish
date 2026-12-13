//! Normalized, repository-relative paths for Windows release manifests.
const std = @import("std");
const Str = []const u8;
const Io = std.Io;
const eq = std.ascii.eqlIgnoreCase;
pub const Error = error{UnsafePath} || Io.Dir.StatFileError;

pub fn validate(rel: Str) Error!void {
    if (rel.len == 0 or rel.len > 4095 or !std.unicode.utf8ValidateSlice(rel)) return error.UnsafePath;
    for (rel) |ch| if (ch < 32 or std.mem.indexOfScalar(u8, "\\:*?\"<>|", ch) != null) return error.UnsafePath;
    var it = std.mem.splitScalar(u8, rel, '/');
    while (it.next()) |part| {
        if (part.len == 0 or part[part.len-1] == '.' or part[part.len-1] == ' ') return error.UnsafePath;
        const name = std.mem.sliceTo(part, '.');
        if (eq(name,"con") or eq(name,"aux") or eq(name,"nul") or eq(name,"prn")) return error.UnsafePath;
        if (name.len == 4 and (eq(name[0..3],"com") or eq(name[0..3],"lpt")) and std.ascii.isDigit(name[3])) return error.UnsafePath;
    }
}

pub fn contains(parent: Str, name: Str) bool {
    return std.ascii.startsWithIgnoreCase(name, parent) and (name.len == parent.len or name[parent.len] == '/');
}

pub fn overlaps(a: Str, b: Str) bool {
    return contains(a,b) or contains(b,a);
}

pub fn checkRoot(io: Io) !void {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    const path = buf[0..try std.process.currentPath(io,&buf)];
    if (std.fs.path.dirname(path) == null or std.mem.startsWith(u8,path,"\\\\")) return error.UnsafeRoot;
    var current = path;
    while (std.fs.path.dirname(current)) |parent| {
        if ((try Io.Dir.cwd().statFile(io,current,.{.follow_symlinks=false})).kind != .directory) return error.UnsafeRoot;
        current = parent;
    }
}

pub fn stat(io: Io, root: Io.Dir, name: Str) Error!?Io.File.Stat {
    const info = root.statFile(io,name,.{.follow_symlinks=false}) catch |err| switch(err) {
        error.FileNotFound => return null,
        else => return err,
    };
    if (info.kind != .directory and (info.kind != .file or info.nlink != 1)) return error.UnsafePath;
    return info;
}

pub fn ensureNoSymlink(io: Io, root: Io.Dir, rel: Str) Error!void {
    try validate(rel);
    for (rel,0..) |ch,i| {
        if (ch != '/') continue;
        const info = try stat(io,root,rel[0..i]) orelse return;
        if (info.kind != .directory) return error.UnsafePath;
    }
    _ = try stat(io,root,rel);
}

pub fn preflightTree(a: std.mem.Allocator, io: Io, root: Io.Dir, rel: Str) !void {
    try ensureNoSymlink(io, root, rel);
    const info = try stat(io,root,rel) orelse return;
    if (info.kind != .directory) return error.ExpectedDirectory;
    const dir = try root.openDir(io,rel,.{.iterate=true,.follow_symlinks=false});
    defer dir.close(io);
    var walker = try dir.walkSelectively(a);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        const item = try stat(io,entry.dir,entry.basename) orelse return error.TreeChanged;
        if (item.kind != entry.kind) return error.TreeChanged;
        if (item.kind == .directory) try walker.enter(io,entry);
    }
}
