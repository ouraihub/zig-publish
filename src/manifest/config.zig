const std = @import("std");
const Str = []const u8;

pub fn checkName(name: Str) !void {
    if (name.len == 0 or !std.ascii.isAlphanumeric(name[0]) or std.ascii.endsWithIgnoreCase(name, ".exe")) return error.InvalidName;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '-') return error.InvalidName;
}

pub const Simple = struct {
    name: Str,
    target: Str = "x86_64-windows-gnu",
    optimize: Str = "ReleaseSafe",

    pub fn expand(self: Simple, a: std.mem.Allocator) !Config {
        var parts = std.mem.splitScalar(u8, self.target, '-');
        const arch = parts.first();
        if (!std.mem.eql(u8, parts.next() orelse "", "windows")) return error.UnsupportedTarget;
        if (parts.next()) |abi| {
            if ((!std.mem.eql(u8, abi, "gnu") and !std.mem.eql(u8, abi, "msvc")) or parts.next() != null) return error.UnsupportedTarget;
        }
        const kind: Str = if (std.mem.eql(u8, arch, "x86_64")) "pe-x64" else if (std.mem.eql(u8, arch, "aarch64")) "pe-arm64" else if (std.mem.eql(u8, arch, "x86")) "pe-x86" else return error.UnsupportedTarget;
        // Zig 0.17 also accepts the traditional -Doptimize names on the command line.
        const Legacy = enum { Debug, ReleaseSafe, ReleaseFast, ReleaseSmall };
        if (std.meta.stringToEnum(std.builtin.Optimize, self.optimize) == null and
            std.meta.stringToEnum(Legacy, self.optimize) == null) return error.InvalidOptimize;
        const exe = try std.fmt.allocPrint(a, "{s}.exe", .{self.name});
        const src = try std.fmt.allocPrint(a, "zig-out/bin/{s}", .{exe});
        const files = try a.alloc(Artifact, 1);
        files[0] = .{ .source = src, .destination = exe, .kind = kind };
        const full = try a.alloc(Str, 3);
        full[0] = ".zig-cache";
        full[1] = src;
        full[2] = try std.fmt.allocPrint(a, "zig-out/bin/{s}.pdb", .{self.name});
        return .{ .target = self.target, .optimize = self.optimize, .build = &.{.{ .program = "zig", .args = &.{ "build", "{target}", "{optimize}", "install" } }}, .artifacts = files, .preserve = &.{ "dist/data", "dist/logs" }, .clean = .{ .light = &.{".zig-cache"}, .full = full } };
    }
};

pub const Artifact = struct {
    source: []const u8,
    destination: []const u8,
    kind: []const u8 = "file",
    sha256: ?[]const u8 = null,
    entries: []const []const u8 = &.{},
    subsystem: ?u16 = null,
    check_release_version: bool = false,
    initialize: bool = false,
};

pub const Clean = struct {
    light: []const []const u8 = &.{},
    full: []const []const u8 = &.{},
};

pub const Command = struct {
    program: []const u8,
    args: []const []const u8 = &.{},
};

// The source index is authoritative, not leftover files in the staging directory.
pub const Assets = struct {
    index: []const u8,
    source: []const u8,
    destination: []const u8,
    suffixes: []const []const u8,
};

pub const Config = struct {
    name: ?[]const u8 = null,
    toolchain: ?struct {
        zig: ?[]const u8 = null,
        node: ?[]const u8 = null,
        pnpm: ?[]const u8 = null,
    } = null,
    target: ?[]const u8 = null,
    optimize: ?[]const u8 = null,
    verify: []const Command = &.{},
    build: []const Command = &.{},
    smoke: []const Command = &.{},
    assets: []const Assets = &.{},
    licenses: []const []const u8 = &.{},
    artifacts: []const Artifact = &.{},
    preserve: []const []const u8 = &.{},
    clean: Clean = .{},
};
