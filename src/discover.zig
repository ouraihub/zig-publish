//! Resolve trusted host tools and explicit asset sets; no shell or environment expansion.
const std = @import("std");
const config = @import("config");
const paths = @import("path");
const Str = []const u8;
const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;

pub fn executable(env: *const std.process.Environ.Map, name: Str) !Str {
    const override = if (std.mem.eql(u8, name, "zig")) env.get("ZIG_EXE") else if (std.mem.eql(u8, name, "pnpm")) env.get("PNPM_EXE") else null;
    if (override) |path| {
        if (!std.fs.path.isAbsolute(path)) return error.ExpectedAbsoluteToolPath;
        return path;
    }
    return name;
}

pub fn sdk(a: Allocator, env: *const std.process.Environ.Map) !Str {
    if (env.get("WEBVIEW2_SDK")) |s| {
        if (!std.fs.path.isAbsolute(s)) return error.ExpectedAbsoluteSdk;
        return s;
    }
    const profile = env.get("USERPROFILE") orelse return error.MissingSdk;
    return std.fs.path.join(a,&.{profile,".nuget/packages/microsoft.web.webview2/1.0.4370.26"});
}

pub fn probe(a: Allocator, io: std.Io, env: *const std.process.Environ.Map, cfg: config.Config) !void {
    const tools = cfg.toolchain orelse return;
    inline for (.{ "zig", "node", "pnpm" }) |name| {
        if (@field(tools, name)) |expected| {
            const bin = try executable(env, name);
            const arg = if (comptime std.mem.eql(u8, name, "zig")) "version" else "--version";
            const res = try std.process.run(a, io, .{ .argv = &.{bin, arg}, .stdout_limit = .limited(1024), .stderr_limit = .limited(4096) });
            if (res.term != .exited or res.term.exited != 0) return error.ProbeFailed;
            const version = std.mem.trim(u8, res.stdout, " \r\n\t");
            const is_node = comptime std.mem.eql(u8, name, "node");
            const actual = if (is_node and std.mem.startsWith(u8, version, "v")) version[1..] else version;
            const major = std.mem.indexOfScalar(u8, actual, '.') orelse actual.len;
            if (!std.mem.eql(u8, actual, expected) and !(is_node and std.mem.eql(u8, actual[0..major], expected))) {
                std.debug.print("{s}: expected {s}, got {s}\n", .{name,expected,actual});
                return error.VersionMismatch;
            }
        }
    }
}

pub fn expand(a: Allocator, io: std.Io, root: Dir, cfg: *config.Config) !void {
    if (cfg.assets.len == 0) return;
    var list: std.ArrayList(config.Artifact) = .empty;
    try list.appendSlice(a, cfg.artifacts);
    for (cfg.assets) |set| {
        try paths.ensureNoSymlink(io,root,set.index);
        try paths.validate(set.source);
        try paths.validate(set.destination);
        const dir = try root.openDir(io,set.index,.{ .iterate=true, .follow_symlinks=false });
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
                if (!std.mem.endsWith(u8,entry.basename,suffix)) continue;
                const file = try a.dupe(u8,entry.path);
                std.mem.replaceScalar(u8,file,'\\','/');
                try list.append(a,.{
                    .source=try std.fmt.allocPrint(a,"{s}/{s}",.{set.source,file}),
                    .destination=try std.fmt.allocPrint(a,"{s}/{s}",.{set.destination,file}),
                });
                break;
            }
        }
        if (before == list.items.len) return error.EmptyAssetSet;
    }
    cfg.artifacts = list.items;
}
