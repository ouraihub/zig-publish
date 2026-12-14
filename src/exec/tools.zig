//! Resolve and probe trusted host tools.
const std = @import("std");
const config = @import("config");
const Str = []const u8;
const Allocator = std.mem.Allocator;

pub fn executable(env: *const std.process.Environ.Map, name: Str) !Str {
    const override = if (std.mem.eql(u8, name, "zig")) env.get("ZIG_EXE") else if (std.mem.eql(u8, name, "pnpm")) env.get("PNPM_EXE") else null;
    if (override) |path| {
        if (!std.fs.path.isAbsolute(path)) return error.ExpectedAbsoluteToolPath;
        return path;
    }
    return name;
}

pub fn probe(a: Allocator, io: std.Io, env: *const std.process.Environ.Map, cfg: config.Config) !void {
    const tools = cfg.toolchain orelse return;
    inline for (.{ "zig", "node", "pnpm" }) |name| {
        if (@field(tools, name)) |expected| {
            const bin = try executable(env, name);
            const arg = if (comptime std.mem.eql(u8, name, "zig")) "version" else "--version";
            const res = try std.process.run(a, io, .{ .argv = &.{ bin, arg }, .stdout_limit = .limited(1024), .stderr_limit = .limited(4096) });
            if (!res.term.success()) {
                @import("diagnostics").child(name, if (res.term == .exited) res.term.exited else 128, null, res.stderr);
                return error.ProbeFailed;
            }
            const version = std.mem.trim(u8, res.stdout, " \r\n\t");
            const is_node = comptime std.mem.eql(u8, name, "node");
            const actual = if (is_node and std.mem.startsWith(u8, version, "v")) version[1..] else version;
            const major = std.mem.indexOfScalar(u8, actual, '.') orelse actual.len;
            if (!std.mem.eql(u8, actual, expected) and !(is_node and std.mem.eql(u8, actual[0..major], expected))) {
                std.debug.print("{s}: expected {s}, got {s}\n", .{ name, expected, actual });
                return error.VersionMismatch;
            }
        }
    }
}
