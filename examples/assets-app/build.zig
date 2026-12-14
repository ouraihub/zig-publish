const std = @import("std");

pub fn build(b: *std.Build) void {
    b.installFile("assets/help/start.txt", "assets/help/start.txt");
    b.installFile("defaults.ini", "defaults.ini");
    b.installFile("NOTICE", "NOTICE");
}
