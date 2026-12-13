const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const config = b.createModule(.{.root_source_file=b.path("src/config.zig"),.target=target,.optimize=optimize});
    const path = b.createModule(.{.root_source_file=b.path("src/path.zig"),.target=target,.optimize=optimize});
    const deps = &[_]std.Build.Module.Import{.{.name="config",.module=config},.{.name="path",.module=path}};
    const main = b.createModule(.{.root_source_file=b.path("src/main.zig"),.target=target,.optimize=optimize,.imports=deps});
    inline for (.{"operations","verify","install"}) |name| {
        main.addImport(name,b.createModule(.{.root_source_file=b.path("src/"++name++".zig"),.target=target,.optimize=optimize,.imports=deps}));
    }
    const exe = b.addExecutable(.{.name="zig-publish",.root_module=main});
    b.installArtifact(exe);
    const run=b.addRunArtifact(exe);
    run.addPassthruArgs();
    b.step("run","Run zig-publish").dependOn(&run.step);
    const test_step=b.step("test","Run publish fixtures");
    for ([_][]const u8{"tests/publish_test.zig","src/verify_tests.zig"}) |file| {
        const mod=b.createModule(.{.root_source_file=b.path(file),.target=target,.optimize=optimize});
        var imports = main.import_table.iterator();
        while (imports.next()) |entry| mod.addImport(entry.key_ptr.*,entry.value_ptr.*);
        const tests=b.addTest(.{.root_module=mod});
        test_step.dependOn(&b.addRunArtifact(tests).step);
    }
}
