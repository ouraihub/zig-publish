const std = @import("std");
const config = @import("config");
const operations = @import("operations");
const verify = @import("verify");
const paths = @import("path");

const testing = std.testing;

test {
    _ = @import("safety.zig");
}

test "config check and clean preview preserve files" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, ".zig-cache/sub");
    var f = try tmp.dir.createFile(testing.io, ".zig-cache/sub/item.txt", .{});
    f.close(testing.io);
    const cfg: config.Config = .{ .clean = .{ .light = &.{".zig-cache"} }, .preserve = &.{"data"} };
    var output = std.Io.Writer.Allocating.init(testing.allocator);
    defer output.deinit();
    const w = &output.writer;
    try testing.expectEqual(@as(usize, 0), try operations.clean(testing.io, tmp.dir, cfg, false, false, w));
    try testing.expectEqual(.file, (try tmp.dir.statFile(testing.io, ".zig-cache/sub/item.txt", .{})).kind);
}

test "verify ordinary artifact and reject traversal" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var f = try tmp.dir.createFile(testing.io, "app.dat", .{});
    try f.writeStreamingAll(testing.io, "data");
    f.close(testing.io);
    const cfg: config.Config = .{ .artifacts = &.{.{ .source = "app.dat", .destination = "app.dat" }} };
    var output = std.Io.Writer.Allocating.init(testing.allocator);
    defer output.deinit();
    const w = &output.writer;
    try testing.expectEqual(@as(usize, 0), (try verify.run(testing.allocator, testing.io, tmp.dir, cfg, null, w)).findings);
    try testing.expectError(error.UnsafePath, paths.validate("../outside"));
}

test "a truncated executable cannot pass with only MZ and an AMD64 signature" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var bytes: [128]u8 = undefined;
    @memset(&bytes, 0);
    bytes[0] = 'M';
    bytes[1] = 'Z';
    std.mem.writeInt(u32, bytes[60..64], 64, .little);
    @memcpy(bytes[64..68], "PE\x00\x00");
    std.mem.writeInt(u16, bytes[68..70], 0x8664, .little);
    var f = try tmp.dir.createFile(testing.io, "app.exe", .{});
    try f.writeStreamingAll(testing.io, &bytes);
    f.close(testing.io);
    const cfg: config.Config = .{ .artifacts = &.{.{ .source = "app.exe", .destination = "app.exe", .kind = "pe-x64" }} };
    var output = std.Io.Writer.Allocating.init(testing.allocator);
    defer output.deinit();
    const w = &output.writer;
    try testing.expectEqual(@as(usize, 1), (try verify.run(testing.allocator, testing.io, tmp.dir, cfg, null, w)).findings);
}
