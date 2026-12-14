//! Manifest validation rules that operate on values alone.
const std = @import("std");
const config = @import("config");
const paths = @import("path");
const Str = []const u8;
const eq = std.ascii.eqlIgnoreCase;

pub fn checkPreserve(rel: Str) !void {
    if (paths.overlaps("zig-out", rel) or paths.overlaps(".zig-cache", rel)) return error.PreserveOverlap;
}

pub fn checkCleanPath(rel: Str) !void {
    if (std.mem.eql(u8, rel, ".zig-cache")) return;
    if (!std.mem.startsWith(u8, rel, "zig-out/")) return error.UnsafeClean;
    const base = std.fs.path.basename(rel);
    const ext = std.fs.path.extension(base);
    if (!eq(ext, ".exe") and !eq(ext, ".pdb") and !eq(base, "WebView2Loader.dll") and !eq(base, "WebView2-LICENSE.txt")) return error.UnsafeClean;
    var parts = std.mem.splitScalar(u8, rel, '/');
    while (parts.next()) |part| {
        for ([_]Str{ "dist", "sdk", "data", "node_modules", "zig-pkg", "src", "logs", ".git" }) |protected| {
            if (eq(part, protected)) return error.UnsafeClean;
        }
    }
}

pub fn checkCleanOverlap(cfg: config.Config, rel: Str) !void {
    for (cfg.preserve) |p| if (paths.overlaps(p, rel)) return error.PreserveOverlap;
    for (cfg.assets) |s| if (paths.overlaps(s.index, rel)) return error.UnsafeClean;
}

pub fn checkStaging(source: Str) !void {
    if (!std.mem.startsWith(u8, source, "zig-out/")) return error.InvalidStaging;
    if (paths.contains("dist", source) or paths.contains(".zig-cache", source)) return error.InvalidStaging;
}

pub fn checkArtifactOverlap(cfg: config.Config, source: Str, dest: Str) !void {
    for (cfg.preserve) |rel| if (paths.overlaps(dest, rel) or paths.overlaps(source, rel)) return error.PreserveOverlap;
}

pub const Destinations = struct {
    seen: std.StringHashMapUnmanaged(void) = .empty,

    pub fn deinit(self: *Destinations, a: std.mem.Allocator) void {
        var keys = self.seen.keyIterator();
        while (keys.next()) |key| a.free(key.*);
        self.seen.deinit(a);
    }

    pub fn add(self: *Destinations, a: std.mem.Allocator, dest: Str) !void {
        const key = try std.ascii.allocLowerString(a, dest);
        errdefer a.free(key);
        if ((try self.seen.getOrPut(a, key)).found_existing) return error.DuplicateDestination;
    }

    pub fn checkOverlaps(self: *const Destinations) !void {
        var keys = self.seen.keyIterator();
        while (keys.next()) |key| {
            var name = key.*;
            while (std.fs.path.dirname(name)) |parent| {
                if (self.seen.contains(parent)) return error.OverlappingDestination;
                name = parent;
            }
        }
    }
};

pub const ArtifactKind = enum {
    file,
    license,
    zip,
    @"pe-x64",
    @"pe-x86",
    @"pe-arm64",

    pub fn parse(kind: Str) !ArtifactKind {
        return std.meta.stringToEnum(ArtifactKind, kind) orelse return error.UnknownArtifactKind;
    }

    pub fn machine(self: ArtifactKind) ?u16 {
        return switch (self) {
            .@"pe-x64" => 0x8664,
            .@"pe-x86" => 0x14c,
            .@"pe-arm64" => 0xaa64,
            .file, .license, .zip => null,
        };
    }
};

pub fn checkArtifactMetadata(a: std.mem.Allocator, item: config.Artifact) !void {
    if (item.sha256) |hex| {
        if (hex.len != 64) return error.InvalidSha256;
        for (hex) |c| if (!std.ascii.isHex(c)) return error.InvalidSha256;
    }
    if (try checkVerificationMetadata(item) == .zip) {
        var entries = try zipManifest(a, item.entries);
        entries.deinit(a);
    }
}

pub fn zipManifest(a: std.mem.Allocator, names: []const Str) !std.StringHashMapUnmanaged(void) {
    if (names.len == 0) return error.MissingZipManifest;
    var entries: std.StringHashMapUnmanaged(void) = .empty;
    errdefer entries.deinit(a);
    for (names) |name| {
        try paths.validate(name);
        if ((try entries.getOrPut(a, name)).found_existing) return error.DuplicateManifestEntry;
    }
    return entries;
}

pub fn checkVerificationMetadata(item: config.Artifact) !ArtifactKind {
    const kind = try ArtifactKind.parse(item.kind);
    if (item.subsystem != null and kind.machine() == null) return error.SubsystemRequiresPE;
    if (item.check_release_version and kind.machine() == null) return error.ReleaseVersionRequiresPE;
    if (item.entries.len != 0 and kind != .zip) return error.EntriesRequireZip;
    return kind;
}

pub fn parseReleaseVersion(text: Str) !std.SemanticVersion {
    // SemanticVersion also accepts suffixes and its integer parser allows underscores.
    for (text) |ch| if (ch != '.' and !std.ascii.isDigit(ch)) return error.InvalidReleaseVersion;
    return std.SemanticVersion.parse(text) catch return error.InvalidReleaseVersion;
}

/// A receipt is not proof of the executable's version. Require both ends of the contract.
pub fn requireVersionPolicy(cfg: config.Config) !void {
    var injected = false;
    for (cfg.build) |command| {
        for (command.args) |arg| if (std.mem.eql(u8, arg, "{release-version}")) {
            injected = true;
            break;
        };
    }
    for (cfg.artifacts) |item| {
        if (std.ascii.endsWithIgnoreCase(item.destination, ".exe") and
            (!injected or !item.check_release_version or item.initialize)) return error.MissingVersionPolicy;
    }
}

pub fn validateCommands(cfg: config.Config) !void {
    for ([_][]const config.Command{ cfg.verify, cfg.build, cfg.smoke }) |commands| {
        for (commands) |command| {
            const program = command.program;
            try paths.validate(program);
            const name = std.fs.path.stem(program);
            for ([_]Str{ "cmd", "powershell", "pwsh", "bash", "sh", "git", "zig-release" }) |blocked| {
                if (std.ascii.eqlIgnoreCase(name, blocked)) return error.UnsafeProgram;
            }
            const ext = std.fs.path.extension(program);
            if (ext.len != 0 and !std.ascii.eqlIgnoreCase(ext, ".exe")) return error.UnsafeProgram;
            for (command.args) |arg| if (std.mem.indexOfScalar(u8, arg, 0) != null) return error.InvalidArgument;
        }
    }
}
