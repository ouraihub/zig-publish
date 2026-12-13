const std = @import("std");
const t = std.testing;
const io = t.io;
const Config = @import("config").Config;
const ops = @import("operations");
const install = @import("install");
const paths = @import("path");
const Str = []const u8;

fn put(root: std.Io.Dir,p: Str,bytes: Str) !void {
    try root.writeFile(io,.{.sub_path=p,.data=bytes});
}
fn expect(root: std.Io.Dir,p: Str,bytes: Str) !void {
    const actual=try root.readFileAlloc(io,p,t.allocator,.limited(100));
    defer t.allocator.free(actual);
    try t.expectEqualStrings(bytes,actual);
}

test "full cleanup preflights every item before deleting even the first" {
    var tmp=t.tmpDir(.{});
    defer tmp.cleanup();
    const root=tmp.dir;
    try root.createDirPath(io,".zig-cache");
    try put(root,".zig-cache/keep","first");
    var output=std.Io.Writer.Allocating.init(t.allocator);
    defer output.deinit();
    for ([_]Str{"dist","src","sdk","node_modules","zig-out","zig-out/sdk/loader.exe"}) |bad| {
        const cfg=Config{.clean=.{.full=&.{".zig-cache",bad}}};
        try t.expectError(error.UnsafeClean,ops.clean(io,root,cfg,true,true,&output.writer));
        try expect(root,".zig-cache/keep","first");
    }
    for ([_]Str{"../src","D:/test","/tmp","src/../dist","dist\\aux","app.exe.","nul.txt"}) |name| try t.expectError(error.UnsafePath,paths.validate(name));
    const cfg=Config{.clean=.{.light=&.{".zig-cache"}},.preserve=&.{".zig-cache/sdk"}};
    try t.expectError(error.PreserveOverlap,ops.clean(io,root,cfg,false,true,&output.writer));
    try root.hardLink(".zig-cache/keep",root,"data",io,.{});
    try t.expectError(error.UnsafePath,ops.clean(io,root,.{.clean=cfg.clean},false,true,&output.writer));
    try expect(root,".zig-cache/keep","first");
}

test "atomic installation preserves ten files and existing initialization, detects mutation" {
    var tmp=t.tmpDir(.{});
    defer tmp.cleanup();
    var arena=std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a=arena.allocator();
    const root=tmp.dir;
    try root.createDirPath(io,"dist/data");
    try root.createDirPath(io,"zig-out");
    for(0..10) |i| {
        const name=try std.fmt.allocPrint(a,"dist/data/{d}",.{i});
        try put(root,name,name);
    }
    const cfg=Config{.artifacts=&.{.{.source="zig-out/new",.destination="app"},.{.source="zig-out/new",.destination="config",.initialize=true}},.preserve=&.{"dist/data"}};
    try put(root,"dist/app","old");
    try put(root,"zig-out/new","revision one");
    const snap=try install.Snapshot.capture(a,io,root,cfg);
    try t.expectEqual(10,snap.files.count());
    try ops.check(a,io,root,cfg);
    try install.run(a,io,root,cfg);
    try put(root,"zig-out/new","revision two");
    try install.run(a,io,root,cfg);
    try expect(root,"dist/app","revision two");
    try expect(root,"dist/config","revision one");
    try snap.confirm(io,root);
    try put(root,"dist/data/5","changed");
    try t.expectError(error.PreservedFileChanged,snap.confirm(io,root));
    const locked=try root.openFile(io,"dist/app",.{.mode=.read_write,.lock=.exclusive});
    defer locked.close(io);
    try t.expectError(error.WouldBlock,install.run(a,io,root,cfg));
    try root.hardLink("dist/config",root,"other",io,.{});
    try t.expectError(error.UnsafePath,ops.check(a,io,root,cfg));
}

test "installation and staging cannot alias preserved paths or each other" {
    var tmp=t.tmpDir(.{});
    defer tmp.cleanup();
    var arena=std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a=arena.allocator();
    const root=tmp.dir;
    for ([_]Str{"dist/app","src/app",".zig-cache/app","sdk/app"}) |bad| {
        try t.expectError(error.InvalidStaging,ops.check(a,io,root,.{.artifacts=&.{.{.source=bad,.destination="app"}}}));
    }
    try t.expectError(error.PreserveOverlap,ops.check(a,io,root,.{.artifacts=&.{.{.source="zig-out/app",.destination="Data/users"}},.preserve=&.{"dist/data"}}));
    try t.expectError(error.DuplicateDestination,ops.check(a,io,root,.{.artifacts=&.{.{.source="zig-out/app",.destination="a"},.{.source="zig-out/b",.destination="A"}}}));
}
