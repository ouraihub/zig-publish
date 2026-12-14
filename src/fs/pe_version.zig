//! Only plan-bound PE checks load the system Version.dll, never the artifact.
const std = @import("std");
const win = std.os.windows;
const wide = std.unicode.utf8ToUtf16LeStringLiteral;

// VS_FIXEDFILEINFO stores each pair of version components in one DWORD.
const Fixed = extern struct {
    signature: u32,
    structure_version: u32,
    file: [2]u32,
    product: [2]u32,
    flags_os_type_and_date: [7]u32,
};

pub fn expectedVersion(v: std.SemanticVersion) ![2]u32 {
    if (v.major > 65535 or v.minor > 65535 or v.patch > 65535) return error.ReleaseVersionOverflow;
    return .{ @intCast((v.major << 16) | v.minor), @intCast(v.patch << 16) };
}

pub fn checkFixed(bytes: []const u8, expected: [2]u32) !void {
    if (bytes.len != @sizeOf(Fixed)) return error.InvalidVersionInfo;
    const fixed = std.mem.bytesToValue(Fixed, bytes[0..@sizeOf(Fixed)]);
    if (fixed.signature != 0xfeef04bd or fixed.structure_version != 0x10000) return error.InvalidVersionInfo;
    if (!std.mem.eql(u32, &fixed.file, &expected) or !std.mem.eql(u32, &fixed.product, &expected))
        return error.ReleaseVersionMismatch;
}

extern "kernel32" fn GetFinalPathNameByHandleW(win.HANDLE, [*]u16, u32, u32) callconv(.winapi) u32;
extern "kernel32" fn LoadLibraryExW([*:0]const u16, ?win.HANDLE, u32) callconv(.winapi) ?win.HMODULE;
extern "kernel32" fn GetProcAddress(win.HMODULE, [*:0]const u8) callconv(.winapi) ?win.FARPROC;
extern "kernel32" fn FreeLibrary(win.HMODULE) callconv(.winapi) win.BOOL;

pub fn check(a: std.mem.Allocator, file: std.Io.File, version: std.SemanticVersion) !void {
    const expected = try expectedVersion(version);
    if (@import("builtin").os.tag != .windows) return error.ReleaseVersionRequiresWindows;

    // Derive the absolute UTF-16 path from the same no-follow handle checked as PE.
    var path: [win.PATH_MAX_WIDE + 1]u16 = undefined;
    const n = GetFinalPathNameByHandleW(file.handle, &path, path.len, 0);
    if (n == 0 or n >= path.len) return error.InvalidVersionPath;
    const name = path[0..n :0];

    const search_system32 = 0x00000800;
    const dll = LoadLibraryExW(wide("Version.dll"), null, search_system32) orelse return error.VersionApiUnavailable;
    defer _ = FreeLibrary(dll);
    const sizeOfInfo: *const fn ([*:0]const u16, ?*u32) callconv(.winapi) u32 =
        @ptrCast(GetProcAddress(dll, "GetFileVersionInfoSizeW") orelse return error.VersionApiUnavailable);
    const getInfo: *const fn ([*:0]const u16, u32, u32, [*]u8) callconv(.winapi) win.BOOL =
        @ptrCast(GetProcAddress(dll, "GetFileVersionInfoW") orelse return error.VersionApiUnavailable);
    const query: *const fn ([*]const u8, [*:0]const u16, *?[*]const u8, *u32) callconv(.winapi) win.BOOL =
        @ptrCast(GetProcAddress(dll, "VerQueryValueW") orelse return error.VersionApiUnavailable);

    const size = sizeOfInfo(name, null);
    if (size == 0) return error.MissingVersionInfo;
    // VS_VERSION_INFO starts with three WORDs and a NUL-terminated UTF-16 key.
    const key = std.mem.sliceAsBytes(@as([]const u16, wide("VS_VERSION_INFO\x00")));
    const fixed_offset = std.mem.alignForward(usize, 6 + key.len, 4);
    if (size < fixed_offset + @sizeOf(Fixed)) return error.InvalidVersionInfo;
    const data = try a.alloc(u8, size);
    defer a.free(data);
    if (getInfo(name, 0, size, data.ptr) == .FALSE) return error.InvalidVersionInfo;

    // The root value is binary, not a localized FileVersion/ProductVersion string.
    const root_len = std.mem.readInt(u16, data[0..2], .little);
    if (root_len > data.len or root_len < fixed_offset + @sizeOf(Fixed) or
        std.mem.readInt(u16, data[2..4], .little) != @sizeOf(Fixed) or
        std.mem.readInt(u16, data[4..6], .little) != 0 or
        !std.mem.eql(u8, data[6..][0..key.len], key)) return error.InvalidVersionInfo;
    var value: ?[*]const u8 = null;
    var len: u32 = 0;
    if (query(data.ptr, wide("\\"), &value, &len) == .FALSE) return error.InvalidVersionInfo;
    const fixed: []const u8 = data[fixed_offset..][0..@sizeOf(Fixed)];
    if (value != fixed.ptr or len != fixed.len) return error.InvalidVersionInfo;
    try checkFixed(fixed, expected);
}
