//! Normalized, repository-relative paths for Windows release manifests.
const std = @import("std");
const Str = []const u8;
const eq = std.ascii.eqlIgnoreCase;
pub const Error = error{UnsafePath};

pub fn validate(rel: Str) Error!void {
    if (rel.len == 0 or rel.len > 4095 or !std.unicode.utf8ValidateSlice(rel)) return error.UnsafePath;
    for (rel) |ch| if (ch < 32 or std.mem.indexOfScalar(u8, "\\:*?\"<>|", ch) != null) return error.UnsafePath;
    var it = std.mem.splitScalar(u8, rel, '/');
    while (it.next()) |part| {
        if (part.len == 0 or part[part.len - 1] == '.' or part[part.len - 1] == ' ') return error.UnsafePath;
        const name = std.mem.sliceTo(part, '.');
        if (eq(name, "con") or eq(name, "aux") or eq(name, "nul") or eq(name, "prn")) return error.UnsafePath;
        if (name.len == 4 and (eq(name[0..3], "com") or eq(name[0..3], "lpt")) and std.ascii.isDigit(name[3])) return error.UnsafePath;
    }
}

pub fn contains(parent: Str, name: Str) bool {
    return std.ascii.startsWithIgnoreCase(name, parent) and (name.len == parent.len or name[parent.len] == '/');
}

pub fn overlaps(a: Str, b: Str) bool {
    return contains(a, b) or contains(b, a);
}
