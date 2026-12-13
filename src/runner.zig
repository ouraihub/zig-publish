//! The consuming project owns commands. Only `build` can start these processes.
const std = @import("std");
const discover = @import("discover.zig");
const config = @import("config");
const paths = @import("path");
const Str = []const u8;

pub fn validate(cfg: config.Config) !void {
    for ([_][]const config.Command{cfg.verify,cfg.build,cfg.smoke}) |commands| {
        for (commands) |command| {
            const program = command.program;
            try paths.validate(program);
            const name = std.fs.path.stem(program);
            for ([_]Str{"cmd","powershell","pwsh","bash","sh","git","zig-release"}) |blocked| {
                if (std.ascii.eqlIgnoreCase(name,blocked)) return error.UnsafeProgram;
            }
            const ext = std.fs.path.extension(program);
            if (ext.len != 0 and !std.ascii.eqlIgnoreCase(ext,".exe")) return error.UnsafeProgram;
            for (command.args) |arg| if (std.mem.indexOfScalar(u8,arg,0) != null) return error.InvalidArgument;
        }
    }
}

pub fn run(init: std.process.Init, cfg: config.Config, commands: []const config.Command) !void {
    const a = init.arena.allocator();
    for (commands,0..) |command,i| {
        const argv = try a.alloc(Str,command.args.len+1);
        argv[0] = try discover.executable(init.environ_map,command.program);
        if (std.mem.indexOfAny(u8,command.program,"/\\") != null) try paths.ensureNoSymlink(init.io,.cwd(),command.program);
        for (command.args,argv[1..]) |arg,*slot| {
            slot.* = if (std.mem.eql(u8,arg,"{target}"))
                try std.fmt.allocPrint(a,"-Dtarget={s}",.{cfg.target orelse return error.TargetRequired})
            else if (std.mem.eql(u8,arg,"{optimize}"))
                try std.fmt.allocPrint(a,"-Doptimize={s}",.{cfg.optimize orelse return error.ModeRequired})
            else if (std.mem.eql(u8,arg,"{webview2-sdk}"))
                try std.fmt.allocPrint(a,"-Dwebview2-sdk={s}",.{try discover.sdk(a,init.environ_map)})
            else arg;
        }
        std.debug.print("  command {d}: {s}\n", .{i+1,command.program});
        var child = try std.process.spawn(init.io,.{.argv=argv,.stdin=.ignore});
        errdefer child.kill(init.io);
        const term = try child.wait(init.io);
        if (term != .exited or term.exited != 0) {
            std.debug.print("  child: {any}\n",.{term});
            return error.CommandFailed;
        }
    }
}
