const std = @import("std");
const Config = @import("config").Config;

pub const LoadError = error{ InvalidConfig, OutOfMemory };

pub fn load(allocator: std.mem.Allocator, io: std.Io, root: std.Io.Dir, path: []const u8) LoadError!Config {
    const bytes = root.readFileAlloc(io, path, allocator, .limited(1024 * 1024)) catch return error.InvalidConfig;
    const cfg = std.json.parseFromSliceLeaky(Config, allocator, bytes, .{ .ignore_unknown_fields = false }) catch return error.InvalidConfig;
    const name = cfg.name orelse return cfg;
    // Short form is deliberately disjoint: never discard an explicit protection or command.
    const short = std.json.parseFromSliceLeaky(@import("config").Simple, allocator, bytes, .{}) catch return error.InvalidConfig;
    @import("config").checkName(name) catch return error.InvalidConfig;
    return short.expand(allocator) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.InvalidConfig,
    };
}
