const std = @import("std");
const Config = @import("config").Config;

pub const LoadError = error{InvalidConfig};

pub fn load(allocator: std.mem.Allocator, io: std.Io, root: std.Io.Dir, path: []const u8) LoadError!Config {
    const bytes = root.readFileAlloc(io, path, allocator, .limited(1024 * 1024)) catch return error.InvalidConfig;
    return std.json.parseFromSliceLeaky(Config, allocator, bytes, .{ .ignore_unknown_fields = false }) catch return error.InvalidConfig;
}
