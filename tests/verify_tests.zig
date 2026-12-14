const std = @import("std");
const config = @import("config");
const verify = @import("verify");
const rules = @import("rules");
const runner = @import("runner");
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
    const result = try verify.run(testing.allocator, io, root, cfg, null, &output.writer);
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

test "planned EXEs require version injection and PE version checks together" {
    var files = [_]config.Artifact{.{ .source = "zig-out/bin/editor.exe", .destination = "editor.exe", .kind = "pe-x64" }};
    var cfg = config.Config{ .artifacts = &files };
    try testing.expectError(error.MissingVersionPolicy, rules.requireVersionPolicy(cfg));
    files[0].check_release_version = true;
    try testing.expectError(error.MissingVersionPolicy, rules.requireVersionPolicy(cfg));
    cfg.build = &.{.{ .program = "zig", .args = &.{ "build", "{release-version}" } }};
    try rules.requireVersionPolicy(cfg);
    files[0].check_release_version = false;
    try testing.expectError(error.MissingVersionPolicy, rules.requireVersionPolicy(cfg));
}

test "single executable supports Zig command line optimization spellings" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "ReleaseSafe", "safe" }) |mode| {
        const cfg = try (config.Simple{ .name = "editor", .optimize = mode }).expand(a);
        try testing.expectEqualStrings("zig-out/bin/editor.exe", cfg.artifacts[0].source);
        try testing.expectEqualStrings("editor.exe", cfg.artifacts[0].destination);
        try testing.expectEqualStrings("pe-x64", cfg.artifacts[0].kind);
    }
    try testing.expectError(error.UnsupportedTarget, (config.Simple{ .name = "editor", .target = "x86_64-windowsbad" }).expand(a));
}

test "run selects a unique declared application and rejects external paths" {
    const files = [_]config.Artifact{
        .{ .source = "zig-out/a.exe", .destination = "a.exe", .kind = "pe-x64" },
        .{ .source = "zig-out/b.exe", .destination = "demos/b.exe", .kind = "pe-x64" },
        .{ .source = "zig-out/init.exe", .destination = "init.exe", .initialize = true },
    };
    try testing.expectError(error.SelectApplication, runner.application(&files, null));
    try testing.expectError(error.SelectApplication, runner.application(&files, "../a"));
    try testing.expectError(error.SelectApplication, runner.application(&files, "init"));
    try testing.expectEqualStrings("demos/b.exe", try runner.application(&files, "b"));
}

test "release plan accepts only canonical unsigned triples" {
    const zero = try rules.parseReleaseVersion("0.0.0");
    try testing.expectEqual(@as(usize, 0), zero.patch);
    for ([_][]const u8{ "", ".1.2", "1..2", "1.2.", "1.2", "1.2.3.0", "01.2.3", "1.02.3", "1.2.03", "-1.2.3", "1.+2.3", "1.2.3-rc1", "1.2.3+build", "1.2.3_0", "1.2.3\n", "v1.2.3", "18446744073709551616.2.3" }) |bad| {
        try testing.expectError(error.InvalidReleaseVersion, rules.parseReleaseVersion(bad));
    }
}

test "only an exact release argument is expanded or removed, preserving later arguments" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    const command: config.Command = .{ .program = "zig", .args = &.{ "build", "{release-version}", "x{release-version}", "{target}" } };
    const cfg: config.Config = .{ .target = "native" };
    const plain = try runner.arguments(a, &env, cfg, command, null);
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "zig", "build", "x{release-version}", "-Dtarget=native" }), plain);
    const planned = try runner.arguments(a, &env, cfg, command, try rules.parseReleaseVersion("1.0.65536"));
    try testing.expectEqualDeep(@as([]const []const u8, &.{ "zig", "build", "-Drelease-version=1.0.65536", "x{release-version}", "-Dtarget=native" }), planned);
}

test "release check requires PE and a plan; a PE without version info fails closed" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var item: config.Artifact = .{ .source = "app.exe", .destination = "app.exe", .check_release_version = true };
    try testing.expectError(error.ReleaseVersionRequiresPE, rules.checkVerificationMetadata(item));
    item.kind = "pe-x64";
    try put(tmp.dir, item.source, &peImage(0x8664, 3));
    const cfg: config.Config = .{ .artifacts = &.{item} };
    try expectFindings(tmp.dir, cfg, 0);
    var output = std.Io.Writer.Allocating.init(testing.allocator);
    defer output.deinit();
    const v = try rules.parseReleaseVersion("1.2.3");
    const result = try verify.run(testing.allocator, io, tmp.dir, cfg, v, &output.writer);
    try testing.expectEqual(@as(usize, 1), result.findings);
    item.check_release_version = false;
    try verify.checkArtifact(testing.allocator, io, tmp.dir, item.source, item, v);
}

test "both fixed versions must match all four words without truncation" {
    const pe = verify.pe_version;
    const expected = try pe.expectedVersion(try rules.parseReleaseVersion("65535.2.65535"));
    try testing.expectEqual([2]u32{ 0xffff0002, 0xffff0000 }, expected);
    for ([_][]const u8{ "65536.0.0", "0.65536.0", "0.0.65536" }) |bad| {
        try testing.expectError(error.ReleaseVersionOverflow, pe.expectedVersion(try rules.parseReleaseVersion(bad)));
    }
    var fixed = [_]u32{ 0xfeef04bd, 0x10000, 0xffff0002, 0xffff0000, 0xffff0002, 0xffff0000, 0, 0, 0, 0, 0, 0, 0 };
    const bytes = std.mem.asBytes(&fixed);
    try pe.checkFixed(bytes, expected);
    try testing.expectError(error.InvalidVersionInfo, pe.checkFixed(bytes[0..24], expected));
    for (2..6) |i| {
        fixed[i] ^= 1;
        try testing.expectError(error.ReleaseVersionMismatch, pe.checkFixed(bytes, expected));
        fixed[i] ^= 1;
    }
    fixed[1] = 0;
    try testing.expectError(error.InvalidVersionInfo, pe.checkFixed(bytes, expected));
    fixed[1] = 0x10000;
    fixed[0] = 0;
    try testing.expectError(error.InvalidVersionInfo, pe.checkFixed(bytes, expected));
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
