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
