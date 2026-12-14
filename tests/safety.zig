const std = @import("std");
const t = std.testing;
const io = t.io;
const Config = @import("config").Config;
const ops = @import("operations");
const install = @import("install");
const paths = @import("path");
const Str = []const u8;

extern "kernel32" fn CreateHardLinkW(
    new_file: [*:0]const u16,
    existing_file: [*:0]const u16,
    security_attributes: ?*anyopaque,
) callconv(.winapi) std.os.windows.BOOL;

fn hardLink(root: std.Io.Dir, source: Str, target: Str) !void {
    if (@import("builtin").os.tag != .windows)
        return root.hardLink(source, root, target, io, .{});

    const a = t.allocator;
    const dir = try root.realPathFileAlloc(io, ".", a);
    defer a.free(dir);
    const from = try std.fs.path.join(a, &.{ dir, source });
    defer a.free(from);
    const to = try std.fs.path.join(a, &.{ dir, target });
    defer a.free(to);
    const from_w = try std.unicode.utf8ToUtf16LeAllocZ(a, from);
    defer a.free(from_w);
    const to_w = try std.unicode.utf8ToUtf16LeAllocZ(a, to);
    defer a.free(to_w);
    if (CreateHardLinkW(to_w, from_w, null) == .FALSE) return error.CreateFixtureHardLinkFailed;
}

fn put(root: std.Io.Dir, p: Str, bytes: Str) !void {
    try root.writeFile(io, .{ .sub_path = p, .data = bytes });
}
fn expect(root: std.Io.Dir, p: Str, bytes: Str) !void {
    const actual = try root.readFileAlloc(io, p, t.allocator, .limited(100));
    defer t.allocator.free(actual);
    try t.expectEqualStrings(bytes, actual);
}

test "full cleanup preflights every item before deleting even the first" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = tmp.dir;
    try root.createDirPath(io, ".zig-cache");
    try put(root, ".zig-cache/keep", "first");
    var output = std.Io.Writer.Allocating.init(t.allocator);
    defer output.deinit();
    for ([_]Str{ "dist", "src", "sdk", "node_modules", "zig-out", "zig-out/sdk/loader.exe" }) |bad| {
        const cfg = Config{ .clean = .{ .full = &.{ ".zig-cache", bad } } };
        try t.expectError(error.UnsafeClean, ops.clean(io, root, cfg, true, true, &output.writer));
        try expect(root, ".zig-cache/keep", "first");
    }
    for ([_]Str{ "../src", "D:/test", "/tmp", "src/../dist", "dist\\aux", "app.exe.", "nul.txt" }) |name| try t.expectError(error.UnsafePath, paths.validate(name));
    const cfg = Config{ .clean = .{ .light = &.{".zig-cache"} }, .preserve = &.{".zig-cache/sdk"} };
    try t.expectError(error.PreserveOverlap, ops.clean(io, root, cfg, false, true, &output.writer));
    try hardLink(root, ".zig-cache/keep", "data");
    try t.expectError(error.UnsafePath, ops.clean(io, root, .{ .clean = cfg.clean }, false, true, &output.writer));
    try expect(root, ".zig-cache/keep", "first");
}

test "atomic installation preserves ten files and existing initialization, detects mutation" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = tmp.dir;
    try root.createDirPath(io, "dist/data");
    try root.createDirPath(io, "zig-out");
    for (0..10) |i| {
        const name = try std.fmt.allocPrint(a, "dist/data/{d}", .{i});
        try put(root, name, name);
    }
    const cfg = Config{ .artifacts = &.{ .{ .source = "zig-out/new", .destination = "app" }, .{ .source = "zig-out/new", .destination = "config", .initialize = true } }, .preserve = &.{"dist/data"} };
    try put(root, "dist/app", "old");
    try put(root, "zig-out/new", "revision one");
    const snap = try install.Snapshot.capture(a, io, root, cfg);
    try ops.check(a, io, root, cfg);
    try install.run(a, io, root, cfg, null);
    try put(root, "zig-out/new", "revision two");
    try install.run(a, io, root, cfg, null);
    try expect(root, "dist/app", "revision two");
    try expect(root, "dist/config", "revision one");
    for (0..10) |i| {
        const name = try std.fmt.allocPrint(a, "dist/data/{d}", .{i});
        try expect(root, name, name);
    }
    try snap.confirm(io, root);
    try put(root, "dist/data/5", "changed");
    try t.expectError(error.PreservedFileChanged, snap.confirm(io, root));
    const locked = try root.openFile(io, "dist/app", .{ .mode = .read_write, .lock = .exclusive });
    defer locked.close(io);
    try put(root, "zig-out/new", "revision three");
    try t.expectError(error.WouldBlock, install.run(a, io, root, cfg, null));
    // A failed install leaves the existing initialized file and user data intact.
    try expect(root, "dist/config", "revision one");
    try expect(root, "dist/data/5", "changed");
    try hardLink(root, "dist/config", "other");
    try t.expectError(error.UnsafePath, ops.check(a, io, root, cfg));
}

test "snapshot detects tree additions, empty directory removal, path and type changes" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const root = tmp.dir;
    try root.createDirPath(io, "data/sub/empty");
    try put(root, "data/file", "unchanged");
    const snap = try install.Snapshot.capture(arena.allocator(), io, root, .{ .preserve = &.{ "data", "absent" } });
    try put(root, "data/sub/new", "added");
    try t.expectError(error.PreservedFileCreated, snap.confirm(io, root));
    try root.deleteFile(io, "data/sub/new");
    try root.createDirPath(io, "data/sub/new");
    try t.expectError(error.PreservedFileCreated, snap.confirm(io, root));
    try root.deleteDir(io, "data/sub/new");
    try root.deleteDir(io, "data/sub/empty");
    try t.expectError(error.PreservedFileChanged, snap.confirm(io, root));
    try put(root, "data/sub/empty", "now a file");
    try t.expectError(error.PreservedFileChanged, snap.confirm(io, root));
    try root.deleteFile(io, "data/sub/empty");
    try root.createDirPath(io, "data/sub/empty");
    try root.rename("data/file", root, "data/renamed", io);
    try t.expectError(error.PreservedFileChanged, snap.confirm(io, root));
    try root.rename("data/renamed", root, "data/file", io);
    try snap.confirm(io, root);
    try root.createDirPath(io, "absent");
    try t.expectError(error.PreservedFileCreated, snap.confirm(io, root));
}

test "existing initializers must pass verification before any peer is replaced" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const a = t.allocator;
    const root = tmp.dir;
    try root.createDirPath(io, "dist");
    try root.createDirPath(io, "zig-out");
    try put(root, "dist/app", "old");
    try put(root, "zig-out/new", "new");
    var items = [_]@import("config").Artifact{
        .{ .source = "zig-out/new", .destination = "app" },
        .{ .source = "zig-out/new", .destination = "config", .initialize = true },
    };
    const cfg = Config{ .artifacts = &items };
    try put(root, "dist/config", "");
    try t.expectError(error.EmptyFile, install.run(a, io, root, cfg, null));
    try expect(root, "dist/app", "old");
    try expect(root, "dist/config", "");
    try put(root, "dist/config", "custom");
    items[1].kind = "pe-x64";
    try t.expectError(error.InvalidDosHeader, install.run(a, io, root, cfg, null));
    try expect(root, "dist/app", "old");
    items[1].kind = "file";
    items[1].sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    try t.expectError(error.Sha256Mismatch, install.run(a, io, root, cfg, null));
    try expect(root, "dist/app", "old");
    try expect(root, "dist/config", "custom");
    try put(root, "dist/config", "abc");
    try install.run(a, io, root, cfg, null);
    try expect(root, "dist/app", "new");
    try expect(root, "dist/config", "abc");
}

test "check rejects invalid subsystem and duplicate ZIP metadata without staging files" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const root = tmp.dir;
    try t.expectError(error.SubsystemRequiresPE, ops.check(t.allocator, io, root, .{ .artifacts = &.{.{
        .source = "zig-out/app",
        .destination = "app",
        .subsystem = 2,
    }} }));
    try t.expectError(error.DuplicateManifestEntry, ops.check(t.allocator, io, root, .{ .artifacts = &.{.{
        .source = "zig-out/app.zip",
        .destination = "app.zip",
        .kind = "zip",
        .entries = &.{ "data/item", "other", "data/item" },
    }} }));
}

test "installation and staging cannot alias preserved paths or each other" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = tmp.dir;
    for ([_]Str{ "dist/app", "src/app", ".zig-cache/app", "sdk/app" }) |bad| {
        try t.expectError(error.InvalidStaging, ops.check(a, io, root, .{ .artifacts = &.{.{ .source = bad, .destination = "app" }} }));
    }
    try t.expectError(error.PreserveOverlap, ops.check(a, io, root, .{ .artifacts = &.{.{ .source = "zig-out/app", .destination = "Data/users" }}, .preserve = &.{"dist/data"} }));
    try t.expectError(error.DuplicateDestination, ops.check(a, io, root, .{ .artifacts = &.{ .{ .source = "zig-out/app", .destination = "a" }, .{ .source = "zig-out/b", .destination = "A" } } }));
    try t.expectError(error.OverlappingDestination, ops.check(a, io, root, .{ .artifacts = &.{
        .{ .source = "zig-out/app", .destination = "bin" },
        .{ .source = "zig-out/b", .destination = "BIN/tool.exe" },
    } }));
}
