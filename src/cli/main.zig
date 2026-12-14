const std = @import("std");
const workflow = @import("workflow");
const Options = workflow.Options;
const eq = std.mem.eql;

fn parse(args: std.process.Args, a: std.mem.Allocator) !Options {
    var iter = try std.process.Args.Iterator.initAllocator(args, a);
    _ = iter.next();
    const cmd = std.meta.stringToEnum(Options.Command, iter.next() orelse return error.MissingCommand) orelse return error.UnknownCommand;
    var result = Options{ .command = cmd, .mode = if (cmd == .clean) .full else .light };
    var dry = false;
    var explicit_mode = false;
    while (iter.next()) |arg| {
        if (eq(u8, arg, "--release-plan")) {
            if ((cmd != .verify and cmd != .build) or result.release_plan != null) return error.InvalidPlan;
            result.release_plan = iter.next() orelse return error.MissingPlan;
            continue;
        }
        if (eq(u8, arg, "--apply") and cmd == .clean) result.apply = true else if (eq(u8, arg, "--dry-run") and (cmd == .clean or cmd == .check)) dry = true else if (eq(u8, arg, "--config") or eq(u8, arg, "-c")) result.file = iter.next() orelse return error.MissingFile else if (std.mem.startsWith(u8, arg, "--config=")) result.file = arg[9..] else if (!explicit_mode and (cmd == .build or cmd == .clean) and (eq(u8, arg, "--mode") or std.mem.startsWith(u8, arg, "--mode="))) {
            const text = if (arg.len == 6) iter.next() orelse return error.MissingMode else arg[7..];
            result.mode = std.meta.stringToEnum(Options.Mode, text) orelse return error.InvalidMode;
            explicit_mode = true;
        } else return error.UnknownArgument;
    }
    if (dry and result.apply) return error.ConflictingModes;
    return result;
}

fn exit(failure: workflow.Failure) noreturn {
    std.debug.print("stage={s} error={s}\n", .{ @tagName(failure.stage), @errorName(failure.cause) });
    if (failure.stage == .usage) std.debug.print("zig-publish check|verify|build|clean [--config FILE] [--release-plan FILE] [--mode none|light|full] [--dry-run|--apply]\n", .{});
    std.process.exit(@backingInt(failure.stage));
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const opts = parse(init.minimal.args, a) catch |err| exit(.{ .stage = .usage, .cause = err });
    var buf: [4096]u8 = undefined;
    var writer = std.Io.File.stdout().writer(init.io, &buf);
    const out = &writer.interface;
    if (workflow.run(a, init.io, init.environ_map, opts, out)) |failure| {
        out.flush() catch {};
        exit(failure);
    }
    try out.flush();
}
