//! Reject ambiguous manifests before any child process or filesystem mutation.
const std = @import("std");
const Config = @import("config").Config;
const paths = @import("path");
const Io = std.Io;
const Str = []const u8;
const eq = std.ascii.eqlIgnoreCase;

fn checkClean(io: Io, root: Io.Dir, cfg: Config, rel: Str) !void {
    try paths.ensureNoSymlink(io,root,rel);
    if (!std.mem.eql(u8,rel,".zig-cache")) {
        if (!std.mem.startsWith(u8,rel,"zig-out/")) return error.UnsafeClean;
        const base = std.fs.path.basename(rel);
        const ext = std.fs.path.extension(base);
        if (!eq(ext,".exe") and !eq(ext,".pdb") and !eq(base,"WebView2Loader.dll") and !eq(base,"WebView2-LICENSE.txt")) return error.UnsafeClean;
        var parts = std.mem.splitScalar(u8,rel,'/');
        while (parts.next()) |part| {
            for ([_]Str{"dist","sdk","data","node_modules","zig-pkg","src","logs",".git"}) |protected| {
                if (eq(part,protected)) return error.UnsafeClean;
            }
        }
        if (try paths.stat(io,root,rel)) |info| if (info.kind != .file) return error.ExpectedFile;
    }
    for (cfg.preserve) |p| if (paths.overlaps(p,rel)) return error.PreserveOverlap;
    for (cfg.assets) |s| if (paths.overlaps(s.index,rel)) return error.UnsafeClean;
}

pub fn check(a: std.mem.Allocator, io: Io, root: Io.Dir, cfg: Config) !void {
    for (cfg.preserve) |rel| {
        try paths.ensureNoSymlink(io,root,rel);
        if (paths.overlaps("zig-out",rel) or paths.overlaps(".zig-cache",rel)) return error.PreserveOverlap;
    }
    for (cfg.licenses) |rel| try paths.ensureNoSymlink(io,root,rel);
    for ([_][]const Str{cfg.clean.light,cfg.clean.full}) |items| {
        for (items) |rel| {
            errdefer std.debug.print("clean path: {s}\n",.{rel});
            try checkClean(io,root,cfg,rel);
        }
    }
    try paths.ensureNoSymlink(io,root,".zig-cache");
    try paths.ensureNoSymlink(io,root,"zig-out");
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(a);
    for (cfg.artifacts) |item| {
        errdefer std.debug.print("artifact: {s} -> {s}\n",.{item.source,item.destination});
        try paths.ensureNoSymlink(io,root,item.source);
        if (!std.mem.startsWith(u8,item.source,"zig-out/")) return error.InvalidStaging;
        if (paths.contains("dist",item.source) or paths.contains(".zig-cache",item.source)) return error.InvalidStaging;
        try paths.validate(item.destination);
        const dest = try std.fmt.allocPrint(a,"dist/{s}",.{item.destination});
        try paths.ensureNoSymlink(io,root,dest);
        if (try paths.stat(io,root,dest)) |info| if (info.kind != .file) return error.ExpectedFile;
        for (cfg.preserve) |rel| if (paths.overlaps(dest,rel) or paths.overlaps(item.source,rel)) return error.PreserveOverlap;
        const key = try std.ascii.allocLowerString(a,dest);
        if ((try seen.getOrPut(a,key)).found_existing) return error.DuplicateDestination;
        if (item.sha256) |hex| {
            if (hex.len != 64) return error.InvalidSha256;
            for (hex) |c| if (!std.ascii.isHex(c)) return error.InvalidSha256;
        }
        if (std.mem.eql(u8,item.kind,"zip") != (item.entries.len > 0)) return error.InvalidManifest;
        for (item.entries) |entry| try paths.validate(entry);
        for ([_]Str{"file","license","zip","pe-x64","pe-x86","pe-arm64"}) |kind| {
            if (std.mem.eql(u8,item.kind,kind)) break;
        } else return error.UnknownArtifactKind;
    }
    var keys = seen.keyIterator();
    while (keys.next()) |key| {
        var name = key.*;
        while (std.fs.path.dirname(name)) |parent| {
            if (seen.contains(parent)) return error.OverlappingDestination;
            name = parent;
        }
    }
}

pub fn clean(io: Io, root: Io.Dir, cfg: Config, full: bool, apply: bool, out: anytype) !usize {
    const items = if (full) cfg.clean.full else cfg.clean.light;
    for (items) |rel| {
        errdefer std.debug.print("preflight: {s}\n",.{rel});
        try checkClean(io,root,cfg,rel);
        if (std.mem.eql(u8,rel,".zig-cache")) try paths.preflightTree(std.heap.page_allocator,io,root,rel);
    }
    for (items) |rel| {
        try out.print("{s} {s}\n", .{ if (apply) "remove" else "would remove", rel });
        if (!apply) continue;
        errdefer std.debug.print("cleanup failed: {s}\n",.{rel});
        try paths.ensureNoSymlink(io,root,rel);
        if (std.mem.eql(u8,rel,".zig-cache")) {
            try root.deleteTree(io,rel);
        } else root.deleteFile(io,rel) catch |err| if (err != error.FileNotFound) return err;
    }
    return 0;
}
