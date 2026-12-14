const std = @import("std");
const workflow = @import("workflow");
const Options = workflow.Options;
const Log = @import("diagnostics").Log;
const eq = std.mem.eql;
const usage =
    \\usage: zig-publish <command> [options]
    \\  init [--name NAME] [--dry-run]  configure a standard Zig executable
    \\  check                           validate configuration
    \\  build [--mode none|light|full]  build and install into dist/
    \\  run [--no-build] [--app NAME] [-- ARGS...]  run an installed application
    \\  verify                          check installed files
    \\  clean [--mode none|light|full] [--dry-run|--apply]  preview unless applied
    \\  logs [--last | --open | --clean]  manage local failure logs
    \\  build and verify: --planned or --release-plan FILE
    \\  -h, --help   -V, --version   --verbose   -c, --config FILE
    \\Example: zig-publish init, then zig-publish run
    \\
;

fn parse(args: []const []const u8) !Options {
    const cmd = std.meta.stringToEnum(Options.Command, args[1]) orelse return error.UnknownCommand;
    var result = Options{ .command = cmd, .mode = switch (cmd) {
        .clean => .full,
        .run => .none,
        else => .light,
    } };
    var explicit_mode = false;
    var i: usize = 2;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const value = if (i + 1 < args.len) args[i + 1] else null;
        if (eq(u8, arg, "--verbose")) {
            result.verbose = true;
        } else if (eq(u8, arg, "--") and cmd == .run) {
            result.args = args[i + 1 ..];
            break;
        } else if (eq(u8, arg, "--no-build") and cmd == .run) {
            result.no_build = true;
        } else if ((eq(u8, arg, "--name") and cmd == .init) or (eq(u8, arg, "--app") and cmd == .run)) {
            if (result.name != null) return error.DuplicateName;
            result.name = value orelse return error.MissingName;
            i += 1;
        } else if (eq(u8, arg, "--release-plan") or eq(u8, arg, "--planned")) {
            if ((cmd != .verify and cmd != .build) or result.release_plan != null) return error.InvalidPlan;
            if (eq(u8, arg, "--planned")) {
                result.release_plan = ".zig-release/plan.json";
            } else {
                result.release_plan = value orelse return error.MissingPlan;
                i += 1;
            }
        } else if (eq(u8, arg, "--config") or eq(u8, arg, "-c")) {
            result.file = value orelse return error.MissingFile;
            i += 1;
        } else if (std.mem.startsWith(u8, arg, "--config=")) {
            result.file = arg[9..];
        } else if ((cmd == .build or cmd == .clean) and !explicit_mode and (eq(u8, arg, "--mode") or std.mem.startsWith(u8, arg, "--mode="))) {
            const text = if (arg.len == 6) value orelse return error.MissingMode else arg[7..];
            if (arg.len == 6) i += 1;
            result.mode = std.meta.stringToEnum(Options.Mode, text) orelse return error.InvalidMode;
            explicit_mode = true;
        } else if (eq(u8, arg, "--apply") and cmd == .clean) result.apply = true else if (eq(u8, arg, "--dry-run") and (cmd == .init or cmd == .clean or cmd == .check)) result.dry_run = true else return error.UnknownArgument;
    }
    if (result.dry_run and result.apply) return error.ConflictingModes;
    return result;
}

fn exit(log: Log, failure: workflow.Failure) noreturn {
    std.debug.print("stage={s} error={s}\n", .{ @tagName(failure.stage), @errorName(failure.cause) });
    const tip: []const u8 = switch (failure.cause) {
        error.InvalidConfig => "Check zig-publish.json or run zig-publish init in the project root.\n",
        error.MissingVersionPolicy => "For planned EXEs use a full manifest: pass {release-version} to build and set check_release_version on each PE. See docs/03.\n",
        error.MissingBuildOutput => "Build did not regenerate a declared staging file. Check artifact sources and install paths.\n",
        error.TrackedStagingFiles => "Keep tracked source files outside zig-out/ before a planned build.\n",
        error.UnknownExecutable, error.MultipleExecutables => "Use init --name NAME for a standard install, or write an explicit artifacts list.\n",
        error.SelectApplication => "Choose a declared executable with run --app NAME.\n",
        error.ActiveBuildCache => "Use standalone zig-publish clean --apply after zig build exits.\n",
        else => if (failure.stage == .usage) usage else "Run zig-publish --help for options.\n",
    };
    std.debug.print("{s}", .{tip});
    log.fail(@tagName(failure.stage), failure.cause, @backingInt(failure.stage));
}

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    var log = Log.begin(init, "zig-publish", @import("cli_options").version);
    const args = init.minimal.args.toSlice(a) catch |err| log.fail("usage", err, 2);
    if (args.len > 1 and eq(u8, args[1], "logs")) return log.manage(args[2..]);
    const stdout = std.Io.File.stdout();
    if (args.len == 1 or eq(u8, args[1], "-h") or eq(u8, args[1], "--help") or
        (args.len == 3 and (eq(u8, args[2], "-h") or eq(u8, args[2], "--help")))) return stdout.writeStreamingAll(init.io, usage) catch |err| log.fail("output", err, 1);
    if (eq(u8, args[1], "--version") or eq(u8, args[1], "-V")) return stdout.writeStreamingAll(init.io, "zig-publish " ++ @import("cli_options").version ++ "\n") catch |err| log.fail("output", err, 1);
    if (std.meta.stringToEnum(Options.Command, args[1])) |cmd| log.command = @tagName(cmd);
    var opts = parse(args) catch |err| exit(log, .{ .stage = .usage, .cause = err });
    if (init.environ_map.get("ZIG_PUBLISH_BUILD_STEP") != null) {
        if (opts.apply) exit(log, .{ .stage = .usage, .cause = error.ActiveBuildCache });
        if (opts.command == .build) opts.mode = .none;
    }
    if (opts.verbose) std.debug.print("zig-publish: {s}, config={s}, mode={s}\n", .{ @tagName(opts.command), opts.file, @tagName(opts.mode) });
    var buf: [4096]u8 = undefined;
    var writer = stdout.writer(init.io, &buf);
    const out = &writer.interface;
    const outcome = workflow.run(a, init.io, init.environ_map, opts, out);
    out.flush() catch |err| if (outcome == .exited and outcome.exited == 0) log.fail("output", err, 1);
    switch (outcome) {
        .failed => |failure| exit(log, failure),
        .exited => |code| if (code != 0) log.fail("launch", error.ApplicationExited, code),
    }
}
