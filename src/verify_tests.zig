const std = @import("std");
const config = @import("config");
const verify = @import("verify");
const testing = std.testing;
const io = testing.io;
const Dir = std.Io.Dir;

fn put(root: Dir, path: []const u8, bytes: []const u8) !void {
    const file = try root.createFile(io, path, .{});
    defer file.close(io);
    try file.writeStreamingAll(io, bytes);
}

fn expectFindings(root: Dir, cfg: config.Config, count: usize) !void {
    var output = std.Io.Writer.Allocating.init(testing.allocator);
    defer output.deinit();
    const result = try verify.run(testing.allocator, io, root, cfg, &output.writer);
    if (count != result.findings) std.debug.print("{s}", .{output.writer.buffered()});
    try testing.expectEqual(count, result.findings);
}

fn peImage(machine: u16, subsystem: u16) [1024]u8 {
    var bytes: [1024]u8 = @splat(0);
    @memcpy(bytes[0..2], "MZ");
    std.mem.writeInt(u32, bytes[60..64], 640, .little);
    const pe = bytes[640..];
    @memcpy(pe[0..4], "PE\x00\x00");
    std.mem.writeInt(u16, pe[4..6], machine, .little);
    std.mem.writeInt(u16, pe[20..22], if (machine == 0x14c) 224 else 240, .little);
    std.mem.writeInt(u16, pe[24..26], if (machine == 0x14c) 0x10b else 0x20b, .little);
    std.mem.writeInt(u16, pe[92..94], subsystem, .little);
    return bytes;
}

test "Query: GUI x64 image, pinned dependency and nonempty license" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = tmp.dir;
    try put(root, "Query.exe", &peImage(0x8664, 2));
    try put(root, "dependency.dll", "abc");
    try put(root, "LICENSE.txt", "Redistribution terms");
    var items = [_]config.Artifact{
        .{ .source = "Query.exe", .destination = "dist/Query.exe", .kind = "pe-x64", .subsystem = 2 },
        .{ .source = "dependency.dll", .destination = "dist/dependency.dll", .sha256 = "BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD" },
    };
    const cfg: config.Config = .{ .artifacts = &items, .licenses = &.{"LICENSE.txt"} };
    try expectFindings(root, cfg, 0);
    try put(root, "LICENSE.txt", "");
    try expectFindings(root, cfg, 1);
    try put(root, "dependency.dll", "abd");
    try expectFindings(root, cfg, 2);
    try put(root, "dependency.dll", "abc");
    items[1].sha256 = "ba78";
    try expectFindings(root, cfg, 2);
    try expectFindings(root, .{ .licenses = &.{ "missing", "../outside" } }, 2);
}

test "PE: architecture, optional header, subsystem and hostile offsets" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = tmp.dir;
    var items = [_]config.Artifact{.{ .source = "app.exe", .destination = "dist/app.exe", .kind = "pe-x64", .subsystem = 2 }};
    const item = &items[0];
    const cfg: config.Config = .{ .artifacts = &items };
    try put(root, "app.exe", &peImage(0x8664, 3));
    try expectFindings(root, cfg, 1);
    try put(root, "app.exe", &peImage(0xaa64, 2));
    try expectFindings(root, cfg, 1);
    item.kind = "pe-arm64";
    try expectFindings(root, cfg, 0);
    item.kind = "pe-x86";
    var bytes = peImage(0x14c, 2);
    try put(root, "app.exe", &bytes);
    try expectFindings(root, cfg, 0);
    try put(root, "app.exe", bytes[0..740]);
    try expectFindings(root, cfg, 1);
    bytes[665] = 2;
    try put(root, "app.exe", &bytes);
    try expectFindings(root, cfg, 1);
    std.mem.writeInt(u32, bytes[60..64], 0xffffffff, .little);
    try put(root, "app.exe", &bytes);
    try expectFindings(root, cfg, 1);
}

const manifest = [_][]const u8{ "workbench-desktop.exe", "WebView2Loader.dll", "WebView2-LICENSE.txt", "data/README-setup.txt" };
const archive = "workbench-desktop-windows-x64.zip";

// Stored ZIP with one byte ('a') per member, including CRC and local offsets.
fn writeZip(root: Dir, names: []const []const u8, corrupt_local: bool) !void {
    var bytes: [2048]u8 = @splat(0);
    var pos: usize = 0;
    for (names) |name| {
        const h = bytes[pos..];
        @memcpy(h[0..4], "PK\x03\x04");
        h[4] = 20;
        std.mem.writeInt(u32, h[14..18], 0xe8b7be43, .little);
        h[18] = 1;
        h[22] = 1;
        h[26] = @intCast(name.len);
        @memcpy(h[30..][0..name.len], name);
        h[30 + name.len] = 'a';
        pos += 31 + name.len;
    }
    if (corrupt_local) bytes[30] = 'x';
    const cd = pos;
    var local: usize = 0;
    for (names) |name| {
        const h = bytes[pos..];
        @memcpy(h[0..4], "PK\x01\x02");
        h[4] = 20;
        @memcpy(h[6..30], bytes[local + 4 ..][0..24]);
        std.mem.writeInt(u32, h[42..46], @intCast(local), .little);
        @memcpy(h[46..][0..name.len], name);
        local += 31 + name.len;
        pos += 46 + name.len;
    }
    const end = bytes[pos..];
    @memcpy(end[0..4], "PK\x05\x06");
    end[8] = @intCast(names.len);
    end[10] = end[8];
    std.mem.writeInt(u32, end[12..16], @intCast(pos - cd), .little);
    std.mem.writeInt(u32, end[16..20], @intCast(cd), .little);
    try put(root, archive, bytes[0 .. pos + 22]);
}

test "Portico Workbench: exact unordered four-file ZIP manifest" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = tmp.dir;
    const cfg: config.Config = .{ .artifacts = &.{.{ .source = archive, .destination = "dist/" ++ archive, .kind = "zip", .entries = &manifest }} };
    try writeZip(root, &.{ manifest[3], manifest[1], manifest[0], manifest[2] }, false);
    try expectFindings(root, cfg, 0);
    try writeZip(root, manifest[0..3], false);
    try expectFindings(root, cfg, 1);
    try writeZip(root, &.{ manifest[0], manifest[1], manifest[2], manifest[3], "extra.txt" }, false);
    try expectFindings(root, cfg, 1);
    for ([_][]const u8{ manifest[0], "other.txt", "../setup.txt" }) |replacement| {
        var altered = manifest;
        altered[3] = replacement;
        try writeZip(root, &altered, false);
        try expectFindings(root, cfg, 1);
    }
    try writeZip(root, &manifest, true);
    try expectFindings(root, cfg, 1);
    try put(root, archive, "PK\x03\x04workbench-desktop.exe");
    try expectFindings(root, cfg, 1);
}
