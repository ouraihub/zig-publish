const std = @import("std");
const config = @import("config");
const paths = @import("path");
const Io = std.Io;
const eql = std.mem.eql;

pub const Result = struct { findings: usize = 0 };

pub fn run(allocator: std.mem.Allocator, io: Io, root: Io.Dir, cfg: config.Config, out: anytype) !Result {
    var result: Result = .{};
    for (cfg.licenses) |name| {
        _ = checkFile(io, root, name) catch |err| {
            try out.print("license {s}: {s}\n", .{ name, @errorName(err) });
            result.findings += 1;
            continue;
        };
    }
    for (cfg.artifacts) |artifact| {
        checkArtifact(allocator, io, root, artifact) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            try out.print("verify {s} -> {s} ({s}): {s}\n", .{ artifact.source, artifact.destination, artifact.kind, @errorName(err) });
            result.findings += 1;
        };
    }
    return result;
}

fn checkFile(io: Io, root: Io.Dir, name: []const u8) !u64 {
    try paths.ensureNoSymlink(io, root, name);
    const stat = try root.statFile(io, name, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.NotOrdinaryFile;
    if (stat.size == 0) return error.EmptyFile;
    return stat.size;
}

fn checkArtifact(allocator: std.mem.Allocator, io: Io, root: Io.Dir, a: config.Artifact) !void {
    try paths.validate(a.destination);
    const size = try checkFile(io, root, a.source);
    const machine: ?u16 = if (eql(u8, a.kind, "pe-x64")) 0x8664 else if (eql(u8, a.kind, "pe-x86")) 0x14c else if (eql(u8, a.kind, "pe-arm64")) 0xaa64 else null;
    const zip = eql(u8, a.kind, "zip");
    if (!zip and machine == null and !eql(u8, a.kind, "file") and !eql(u8, a.kind, "license")) return error.UnknownArtifactKind;
    if (a.subsystem != null and machine == null) return error.SubsystemRequiresPE;
    if (a.entries.len != 0 and !zip) return error.EntriesRequireZip;
    if (machine == null and !zip and a.sha256 == null) return;
    const file = try root.openFile(io, a.source, .{});
    defer file.close(io);
    if (machine) |target| try checkPE(io, file, size, target, a.subsystem);
    if (zip) try checkZip(allocator, io, file, size, a.entries);
    if (a.sha256) |hex| try checkHash(io, file, size, hex);
}

fn checkHash(io: Io, file: Io.File, size: u64, hex: []const u8) !void {
    const Sha256 = std.crypto.hash.sha2.Sha256;
    var expected: [Sha256.digest_length]u8 = undefined;
    if (hex.len != expected.len * 2) return error.InvalidSha256;
    _ = std.fmt.hexToBytes(&expected, hex) catch return error.InvalidSha256;
    var hash = Sha256.init(.{});
    var buf: [64 * 1024]u8 = undefined;
    var offset: u64 = 0;
    while (true) {
        const n = try file.readPositionalAll(io, &buf, offset);
        hash.update(buf[0..n]);
        offset += n;
        if (n < buf.len) break;
    }
    if (offset != size or !eql(u8, &expected, &hash.finalResult())) return error.Sha256Mismatch;
}

fn checkPE(io: Io, file: Io.File, size: u64, machine: u16, subsystem: ?u16) !void {
    var dos: [64]u8 = undefined;
    if (try file.readPositionalAll(io, &dos, 0) != dos.len or !eql(u8, dos[0..2], "MZ")) return error.InvalidDosHeader;
    const offset: u64 = std.mem.readInt(u32, dos[60..64], .little);
    // Signature, COFF header and optional header through Subsystem.
    var pe: [24 + 70]u8 = undefined;
    if (offset < dos.len or offset + pe.len > size or try file.readPositionalAll(io, &pe, offset) != pe.len) return error.TruncatedPE;
    if (!eql(u8, pe[0..4], "PE\x00\x00")) return error.InvalidPESignature;
    if (std.mem.readInt(u16, pe[4..6], .little) != machine) return error.WrongArchitecture;
    const optional_size = std.mem.readInt(u16, pe[20..22], .little);
    if (optional_size < 70 or offset + 24 + optional_size > size) return error.TruncatedOptionalHeader;
    const magic: u16 = if (machine == 0x14c) 0x10b else 0x20b;
    if (std.mem.readInt(u16, pe[24..26], .little) != magic) return error.WrongPEFormat;
    if (subsystem) |expected| {
        if (std.mem.readInt(u16, pe[92..94], .little) != expected) return error.WrongSubsystem;
    }
}

fn checkZip(allocator: std.mem.Allocator, io: Io, file: Io.File, size: u64, names: []const []const u8) !void {
    if (names.len == 0) return error.MissingZipManifest;
    var pending: std.StringHashMapUnmanaged(void) = .empty;
    defer pending.deinit(allocator);
    for (names) |name| {
        try paths.validate(name);
        if ((try pending.getOrPut(allocator, name)).found_existing) return error.DuplicateManifestEntry;
    }
    var buf: [8192]u8 = undefined;
    var reader = file.reader(io, &buf);
    var it = try std.zip.Iterator.init(&reader);
    if (it.cd_zip_offset > size or it.cd_size > size - it.cd_zip_offset) return error.InvalidZipDirectory;
    if (it.cd_record_count != names.len) return error.ZipEntryCountMismatch;
    var filename: [std.math.maxInt(u16)]u8 = undefined;
    while (try it.next()) |entry| {
        const name = try entry.getFilename(&reader, &filename, .{});
        if (!pending.remove(name)) return error.UnexpectedOrDuplicateZipEntry;
        // Check the local record too: a central listing alone can conceal a different name.
        if (entry.file_offset >= it.cd_zip_offset) return error.InvalidZipOffset;
        try reader.seekTo(entry.file_offset);
        const local = try reader.interface.takeStruct(std.zip.LocalFileHeader, .little);
        if (!eql(u8, &local.signature, &std.zip.local_file_header_sig) or local.filename_len != name.len or local.compression_method != entry.compression_method or local.flags.encrypted) return error.InvalidZipLocalHeader;
        const start = entry.file_offset + @sizeOf(std.zip.LocalFileHeader) + name.len + local.extra_len;
        if (start > it.cd_zip_offset or entry.compressed_size > it.cd_zip_offset - start) return error.TruncatedZipEntry;
        var remaining: []const u8 = name;
        while (remaining.len != 0) {
            const n = @min(remaining.len, buf.len);
            if (!eql(u8, try reader.interface.take(n), remaining[0..n])) return error.ZipLocalNameMismatch;
            remaining = remaining[n..];
        }
    }
    if (pending.count() != 0) return error.MissingZipEntry;
}
