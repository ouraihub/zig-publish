//! Commands are trusted argv from reviewed projects, never release-plan content.
const std = @import("std");
const config = @import("config");
const paths = @import("path");
const operations = @import("operations");
const verify = @import("verify");
const install = @import("install");
const runner = @import("runner.zig");
const discover = @import("discover.zig");
const eq = std.mem.eql;
const Command = enum {check,clean,verify,build};
const Mode = enum {none,light,full};
const Stage = enum(u8){usage=2,manifest=3,toolchain=4,checks=5,build=6,smoke=7,verify=8,install=9,preserve=10,clean=11};
const Args = struct {
    command: Command,
    file: []const u8 = "zig-publish.json",
    apply: bool=false,
    mode: Mode,

    fn parse(init: std.process.Init) !Args {
        var iter=try std.process.Args.Iterator.initAllocator(init.minimal.args,init.arena.allocator());
        _=iter.next();
        const cmd=std.meta.stringToEnum(Command,iter.next() orelse return error.MissingCommand) orelse return error.UnknownCommand;
        var result=Args{.command=cmd,.mode=if(cmd==.clean) .full else .light};
        var dry=false;
        var explicit_mode=false;
        while(iter.next()) |arg| {
            if(eq(u8,arg,"--apply") and cmd==.clean) result.apply=true
            else if(eq(u8,arg,"--dry-run") and (cmd==.clean or cmd==.check)) dry=true
            else if(eq(u8,arg,"--config") or eq(u8,arg,"-c")) result.file=iter.next() orelse return error.MissingFile
            else if(std.mem.startsWith(u8,arg,"--config=")) result.file=arg[9..]
            else if(!explicit_mode and (cmd==.build or cmd==.clean) and (eq(u8,arg,"--mode") or std.mem.startsWith(u8,arg,"--mode="))) {
                const text=if(arg.len==6) iter.next() orelse return error.MissingMode else arg[7..];
                result.mode=std.meta.stringToEnum(Mode,text) orelse return error.InvalidMode;
                explicit_mode=true;
            } else return error.UnknownArgument;
        }
        if(dry and result.apply) return error.ConflictingModes;
        return result;
    }
};

fn execute(init:std.process.Init,stage:*Stage,out:*std.Io.Writer) !void {
    const args=try Args.parse(init);
    const root=std.Io.Dir.cwd();
    const io=init.io;
    const a=init.arena.allocator();
    stage.*=.manifest;
    try paths.checkRoot(io);
    try paths.ensureNoSymlink(io,root,args.file);
    var cfg=try config.load(a,io,root,args.file);
    try discover.expand(a,io,root,&cfg);
    try operations.check(a,io,root,cfg);
    try runner.validate(cfg);
    if(args.command==.clean){
        stage.*=.clean;
        if(args.mode!=.none) _=try operations.clean(io,root,cfg,args.mode==.full,args.apply,out);
        return;
    }
    if(cfg.artifacts.len==0) return error.MissingArtifacts;
    if(args.command==.check){
        try out.print("checked {d} artifacts\n",.{cfg.artifacts.len});
        return;
    }
    if(args.command==.verify){
        stage.*=.verify;
        const files=try a.dupe(config.Artifact,cfg.artifacts);
        for(files) |*item| item.source=try std.fmt.allocPrint(a,"dist/{s}",.{item.destination});
        cfg.artifacts=files;
        if((try verify.run(a,io,root,cfg,out)).findings!=0) return error.InvalidArtifact;
        try out.print("verified {d} installed files\n",.{files.len});
        return;
    }
    if(cfg.build.len==0) return error.MissingBuild;
    stage.*=.toolchain;
    try discover.probe(a,io,init.environ_map,cfg);
    stage.*=.preserve;
    const before=try install.Snapshot.capture(a,io,root,cfg);
    stage.*=.checks;
    try runner.run(init,cfg,cfg.verify);
    stage.*=.build;
    try runner.run(init,cfg,cfg.build);
    stage.*=.smoke;
    try runner.run(init,cfg,cfg.smoke);
    stage.*=.verify;
    try operations.check(a,io,root,cfg);
    if((try verify.run(a,io,root,cfg,out)).findings!=0) return error.InvalidArtifact;
    stage.*=.preserve;
    try before.confirm(io,root);
    stage.*=.install;
    try install.run(a,io,root,cfg);
    stage.*=.preserve;
    try before.confirm(io,root);
    try out.print("installed and verified {d} artifacts\n",.{cfg.artifacts.len});
    if(args.mode!=.none){
        stage.*=.clean;
        _=try operations.clean(io,root,cfg,args.mode==.full,true,out);
        try before.confirm(io,root);
    }
}

pub fn main(init: std.process.Init) !void {
    var stage:Stage=.usage;
    var buf:[4096]u8=undefined;
    var writer=std.Io.File.stdout().writer(init.io,&buf);
    const out=&writer.interface;
    execute(init,&stage,out) catch |err| {
        out.flush() catch {};
        std.debug.print("stage={s} error={s}\n",.{@tagName(stage),@errorName(err)});
        if(stage==.usage) std.debug.print("zig-publish check|verify|build|clean [--config FILE] [--mode none|light|full] [--dry-run|--apply]\n",.{});
        std.process.exit(@intFromEnum(stage));
    };
    try out.flush();
}
