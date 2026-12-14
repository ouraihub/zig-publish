//! Local evidence from a trusted build. Not a signature or a replacement for CI trust.
const std = @import("std");
const install = @import("install");
const paths = @import("fs_paths");
const Config = @import("config").Config;
const Str = []const u8;
const Io = std.Io;
const Allocator = std.mem.Allocator;
pub const file = "zig-out/zig-publish-receipt.json";
const Sha = std.crypto.hash.sha2.Sha256;
const Hex = [64]u8;

// A byte slice alone would also accept an array of JSON integers.
const Plan = struct { schema: u32, repository: Str, code_head: Str, proposed_version: std.json.Value };
const Input = struct { code_head: Str, proposed_version: Str, plan_sha256: Hex, manifest_sha256: Hex };
const Artifact = struct {
    destination: Str,
    sha256: Hex,

    fn less(_: void, x: Artifact, y: Artifact) bool {
        return std.mem.lessThan(u8, x.destination, y.destination);
    }
};

fn git(a: Allocator, io: Io, args: []const Str) !Str {
    const result = try std.process.run(a, io, .{
        .argv = try std.mem.concat(a, Str, &.{ &.{ "git", "--no-optional-locks", "--no-replace-objects", "--no-lazy-fetch" }, args }),
        .stdout_limit = .limited(1024 * 1024),
        .stderr_limit = .limited(65536),
    });
    if (!result.term.success()) {
        @import("diagnostics").child("git", if (result.term == .exited) result.term.exited else 128, null, result.stderr);
        return error.UnverifiedSource;
    }
    return std.mem.trimEnd(u8, result.stdout, "\r\n");
}

/// Require the exact planned code, permitting committed documentation follow-ups.
pub fn input(a: Allocator, io: Io, plan_path: Str, manifest: Str) !Input {
    const root = Io.Dir.cwd();
    try paths.ensureNoSymlink(io, root, plan_path);
    try paths.ensureNoSymlink(io, root, file);
    const bytes = try root.readFileAlloc(io, plan_path, a, .limited(4 * 1024 * 1024));
    const plan = try std.json.parseFromSliceLeaky(Plan, a, bytes, .{ .ignore_unknown_fields = true });
    if (plan.proposed_version != .string) return error.InvalidReleaseVersion;
    if (plan.schema != 1 or (plan.code_head.len != 40 and plan.code_head.len != 64)) return error.InvalidPlan;
    for (plan.code_head) |ch| if (!std.ascii.isHex(ch)) return error.InvalidPlan;
    const actual = try git(a, io, &.{ "rev-parse", "--verify", try std.fmt.allocPrint(a, "{s}^{{commit}}", .{plan.code_head}) });
    if (!std.mem.eql(u8, actual, plan.code_head)) return error.InvalidPlan;
    const name = std.fs.path.basename(try git(a, io, &.{ "rev-parse", "--show-toplevel" }));
    if (!std.mem.eql(u8, name, plan.repository) or (try git(a, io, &.{ "rev-parse", "--show-prefix" })).len != 0) return error.WrongRepository;
    _ = try git(a, io, &.{ "merge-base", "--is-ancestor", plan.code_head, "HEAD" });
    _ = try git(a, io, &.{ "diff", "--quiet", "--no-ext-diff", "--ignore-submodules=none", plan.code_head, "HEAD", "--", ".", ":(exclude)docs/", ":(exclude)wiki/" });
    const status = try git(a, io, &.{ "status", "--porcelain=v1", "-z", "--untracked-files=all", "--ignore-submodules=none" });
    var entries = std.mem.tokenizeScalar(u8, status, 0);
    while (entries.next()) |entry| {
        if (!std.mem.startsWith(u8, entry, "?? ") or !std.mem.eql(u8, entry[3..], plan_path)) return error.DirtyWorkTree;
    }
    var sum: [32]u8 = undefined;
    Sha.hash(bytes, &sum, .{});
    return .{
        .code_head = plan.code_head,
        .proposed_version = plan.proposed_version.string,
        .plan_sha256 = std.fmt.bytesToHex(sum, .lower),
        .manifest_sha256 = std.fmt.bytesToHex(try install.digest(io, root, manifest), .lower),
    };
}

/// Compare canonical receipts byte-for-byte, including the complete installed set.
pub fn finish(a: Allocator, io: Io, cfg: Config, source: Input, building: bool) !void {
    const root = Io.Dir.cwd();
    const artifacts = try a.alloc(Artifact, cfg.artifacts.len);
    for (cfg.artifacts, artifacts) |item, *entry| {
        const dest = try std.fmt.allocPrint(a, "dist/{s}", .{item.destination});
        const digest = try install.digest(io, root, dest);
        entry.* = .{ .destination = item.destination, .sha256 = std.fmt.bytesToHex(digest, .lower) };
    }
    std.mem.sort(Artifact, artifacts, {}, Artifact.less);
    const bytes = try std.json.Stringify.valueAlloc(a, .{
        // V1 did not guarantee fresh staging. Rebuild rather than trusting old receipts.
        .schema = 2,
        .source = source,
        .target = cfg.target,
        .optimize = cfg.optimize,
        .artifacts = artifacts,
    }, .{});
    try paths.ensureNoSymlink(io, root, file);
    if (!building) {
        const saved = try root.readFileAlloc(io, file, a, .limited(bytes.len + 1));
        if (!std.mem.eql(u8, saved, bytes)) return error.BuildReceiptMismatch;
        return;
    }
    var pending = try root.createFileAtomic(io, file, .{ .replace = true });
    defer pending.deinit(io);
    try pending.file.writeStreamingAll(io, bytes);
    try pending.replace(io);
}
