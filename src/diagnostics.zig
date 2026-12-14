//! CLI-only failure records. Never serialize raw argv, environment or child output.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Str = []const u8;
const windows = builtin.os.tag == .windows;
const limit = 5 * 1024 * 1024;
const max_files = 20;
const lifetime = 30 * std.time.s_per_day;
const usage = "logs [--last | --open | --clean]";
const eq = std.mem.eql;

// Retain known diagnostic phrases, not arbitrary text from repositories or programs.
const Child = struct {
    program: Str,
    exit_code: u8,
    command_index: ?usize,
    stderr: Str,
};
threadlocal var failed_child: ?Child = null;

pub fn child(program: Str, code: u8, index: ?usize, stderr: Str) void {
    const safe = for ([_]Str{ "git", "zig", "node", "pnpm", "zig-wiki", "zig-publish", "application" }) |name| {
        if (std.ascii.eqlIgnoreCase(program, name)) break name;
    } else "project command";
    const summary = for ([_]Str{
        "not a git repository",      "unknown revision",       "bad object",            "no commits yet",     "not a valid object name",
        "unable to access",          "could not resolve host", "authentication failed", "permission denied",  "access denied",
        "no such file or directory", "file not found",         "out of memory",         "compilation errors", "build failed",
        "cannot open wiki",          "invalidartifact",        "buildreceiptmismatch",  "error:",             "fatal:",
    }) |phrase| {
        if (std.ascii.findIgnoreCase(stderr, phrase) != null) break phrase;
    } else if (stderr.len == 0) "" else "[redacted]";
    failed_child = .{ .program = safe, .exit_code = code, .command_index = index, .stderr = summary };
}

pub const Log = struct {
    a: std.mem.Allocator,
    io: Io,
    env: *const std.process.Environ.Map,
    tool: Str,
    version: Str,
    start: Io.Timestamp,
    command: Str = "[unknown]",

    pub fn begin(init: std.process.Init, tool: Str, version: Str) Log {
        failed_child = null;
        return .{ .a = init.arena.allocator(), .io = init.io, .env = init.environ_map, .tool = tool, .version = version, .start = .now(init.io, .awake) };
    }

    pub fn fail(self: Log, stage: Str, cause: anyerror, code: u8) noreturn {
        self.save(stage, cause, code) catch |err| std.debug.print("Cannot save diagnostic log: {s}\n", .{@errorName(err)});
        std.process.exit(code);
    }

    pub fn manage(self: Log, args: []const Str) void {
        const option = if (args.len == 0) "" else args[0];
        if (args.len > 1 or !(args.len == 0 or eq(u8, option, "--last") or eq(u8, option, "--open") or eq(u8, option, "--clean") or eq(u8, option, "--help") or eq(u8, option, "-h"))) {
            std.debug.print("usage: {s} " ++ usage ++ "\n", .{self.tool});
            std.process.exit(2);
        }
        self.manageFiles(option) catch |err| {
            std.debug.print("{s} logs: {s}\n", .{ self.tool, @errorName(err) });
            std.process.exit(1);
        };
    }

    fn location(self: Log) !Str {
        const base = if (windows)
            self.env.get("LOCALAPPDATA") orelse return error.MissingLocalAppData
        else if (builtin.os.tag == .macos)
            try std.fs.path.join(self.a, &.{ self.env.get("HOME") orelse return error.MissingHome, "Library/Logs" })
        else
            self.env.get("XDG_STATE_HOME") orelse try std.fs.path.join(self.a, &.{ self.env.get("HOME") orelse return error.MissingHome, ".local/state" });
        if (!std.fs.path.isAbsolute(base) or (windows and std.fs.path.diskDesignator(base).len != 2)) return error.InvalidLogRoot;
        return std.fs.path.join(self.a, &.{ base, self.tool, "logs" });
    }

    fn directory(self: Log, path: Str, create: bool) !Io.Dir {
        var parts = std.fs.path.componentIterator(path);
        var dir = try Io.Dir.openDirAbsolute(self.io, parts.root().?, .{});
        errdefer dir.close(self.io);
        while (parts.next()) |part| {
            if (eq(u8, part.name, ".") or eq(u8, part.name, "..")) return error.InvalidLogRoot;
            const stat = dir.statFile(self.io, part.name, .{ .follow_symlinks = false }) catch |err| switch (err) {
                error.FileNotFound => null,
                else => return err,
            };
            if (stat) |s| {
                if (s.kind != .directory) return error.UnsafeLogDirectory;
            } else if (create) {
                dir.createDir(self.io, part.name, if (windows) .default_dir else .fromMode(0o700)) catch |err| if (err != error.PathAlreadyExists) return err;
            }
            const next = try dir.openDir(self.io, part.name, .{ .iterate = part.path.len == path.len, .follow_symlinks = false });
            dir.close(self.io);
            dir = next;
        }
        return dir;
    }

    fn save(self: Log, stage: Str, cause: anyerror, code: u8) !void {
        const elapsed = self.start.untilNow(self.io, .awake).toMilliseconds();
        const now = Io.Timestamp.now(self.io, .real);
        const path = try self.location();
        const cwd: Str = std.process.currentPathAlloc(self.io, self.a) catch "[unavailable]";
        const hide_path = !std.unicode.utf8ValidateSlice(cwd) or std.mem.indexOfAny(u8, cwd, "=@?\r\n") != null or
            std.ascii.findIgnoreCase(cwd, "bearer ") != null;
        const seconds = std.time.epoch.EpochSeconds{ .secs = @intCast(@max(0, now.toSeconds())) };
        const year = seconds.getEpochDay().calculateYearDay();
        const date = year.calculateMonthDay();
        const time = seconds.getDaySeconds();
        const stamp = try std.fmt.allocPrint(self.a, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{
            year.year, date.month.numeric(), date.day_index + 1, time.getHoursIntoDay(), time.getMinutesIntoHour(), time.getSecondsIntoMinute(),
        });
        const contents = try std.json.Stringify.valueAlloc(self.a, .{
            .timestamp = stamp,
            .tool = self.tool,
            .version = self.version,
            .os = @tagName(builtin.os.tag),
            .arch = @tagName(builtin.cpu.arch),
            .cwd = if (hide_path) "[redacted]" else @as(Str, cwd),
            .command = try std.fmt.allocPrint(self.a, "{s} {s}", .{ self.tool, self.command }),
            .stage = stage,
            .error_type = @errorName(cause),
            .exit_code = code,
            .elapsed_ms = elapsed,
            .child = failed_child,
        }, .{ .whitespace = .indent_2 });
        if (contents.len + 1 > limit) return error.LogTooLarge;
        var nonce: [8]u8 = undefined;
        self.io.random(&nonce);
        const name = try std.fmt.allocPrint(self.a, "failure-{d:0>19}-{s}.log", .{ std.math.lossyCast(u64, now.toNanoseconds()), std.fmt.bytesToHex(nonce, .lower) });
        const dir = try self.directory(path, true);
        defer dir.close(self.io);
        var file = try dir.createFileAtomic(self.io, name, .{ .permissions = if (windows) .default_file else .fromMode(0o600) });
        defer file.deinit(self.io);
        try file.file.writeStreamingAll(self.io, contents);
        try file.file.writeStreamingAll(self.io, "\n");
        try file.link(self.io);
        std.debug.print("Detailed log: {s}{c}{s}\n", .{ path, std.fs.path.sep, name });
        _ = self.history(dir, false) catch |err| std.debug.print("Log retention: {s}\n", .{@errorName(err)});
    }

    const Entry = struct {
        name: Str,
        modified: i96,
        fn newer(_: void, x: Entry, y: Entry) bool {
            if (x.modified != y.modified) return x.modified > y.modified;
            return std.mem.lessThan(u8, y.name, x.name);
        }
    };

    fn history(self: Log, dir: Io.Dir, clean: bool) ![]const Entry {
        var entries: std.ArrayList(Entry) = .empty;
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            if (entry.kind != .file or !owned(entry.name)) continue;
            const s = dir.statFile(self.io, entry.name, .{ .follow_symlinks = false }) catch |err| switch (err) {
                error.FileNotFound => continue,
                error.FileBusy => if (windows) continue else return err,
                else => return err,
            };
            if (s.kind != .file or s.nlink != 1) continue;
            try entries.append(self.a, .{ .name = try self.a.dupe(u8, entry.name), .modified = s.mtime.nanoseconds });
        }
        std.mem.sort(Entry, entries.items, {}, Entry.newer);
        const cutoff = Io.Timestamp.now(self.io, .real).nanoseconds - lifetime * std.time.ns_per_s;
        var keep: usize = 0;
        for (entries.items) |entry| {
            if (!clean and keep < max_files and entry.modified >= cutoff) {
                keep += 1;
            } else dir.deleteFile(self.io, entry.name) catch |err| if (err != error.FileNotFound) return err;
        }
        return entries.items[0..keep];
    }

    fn manageFiles(self: Log, option: Str) !void {
        const stdout = Io.File.stdout();
        if (eq(u8, option, "--help") or eq(u8, option, "-h")) return stdout.writeStreamingAll(self.io, usage ++ "\n");
        const path = try self.location();
        const show = eq(u8, option, "--open");
        const dir = self.directory(path, show) catch |err| switch (err) {
            error.FileNotFound => return stdout.writeStreamingAll(self.io, "No failure logs.\n"),
            else => return err,
        };
        defer dir.close(self.io);
        const clean = eq(u8, option, "--clean");
        const entries = try self.history(dir, clean);
        if (show) return self.openFolder(path);
        if (clean) return stdout.writeStreamingAll(self.io, "Failure logs cleared.\n");
        if (entries.len == 0) return stdout.writeStreamingAll(self.io, "No failure logs.\n");
        if (eq(u8, option, "--last")) return stdout.writeStreamingAll(self.io, try self.latest(dir, entries) orelse "No failure logs.\n");
        for (entries) |entry| try stdout.writeStreamingAll(self.io, try std.fmt.allocPrint(self.a, "{s}{c}{s}\n", .{ path, std.fs.path.sep, entry.name }));
    }

    fn latest(self: Log, dir: Io.Dir, entries: []const Entry) !?Str {
        for (entries) |entry| {
            const file = dir.openFile(self.io, entry.name, .{ .follow_symlinks = false }) catch |err| switch (err) {
                error.FileNotFound => continue,
                // On Windows an unlink still in progress can also surface as FileBusy.
                error.FileBusy => if (windows) continue else return err,
                else => return err,
            };
            defer file.close(self.io);
            const info = try file.stat(self.io);
            if (info.nlink == 0) continue;
            if (info.kind != .file or info.nlink != 1 or info.size > limit) return error.InvalidLogFile;
            const buf = try self.a.alloc(u8, @intCast(info.size));
            if (try file.readPositionalAll(self.io, buf, 0) != buf.len) return error.IncompleteRead;
            return buf;
        }
        return null;
    }

    fn openFolder(self: Log, path: Str) !void {
        const opener = switch (builtin.os.tag) {
            .windows => blk: {
                const system = try std.unicode.wtf16LeToWtf8Alloc(self.a, std.os.windows.getSystemDirectoryWtf16Le());
                break :blk try std.fs.path.join(self.a, &.{ std.fs.path.dirname(system) orelse return error.InvalidSystemPath, "explorer.exe" });
            },
            .macos => "/usr/bin/open",
            else => "xdg-open",
        };
        var proc = try std.process.spawn(self.io, .{ .argv = &.{ opener, path }, .stdin = .ignore, .stdout = .ignore });
        const status = try proc.wait(self.io);
        // Explorer can return 1 when delegating to an existing shell window.
        if (!status.success() and !(windows and status == .exited and status.exited == 1)) return error.CannotOpenDirectory;
        try Io.File.stdout().writeStreamingAll(self.io, path);
        try Io.File.stdout().writeStreamingAll(self.io, "\n");
    }
};

fn owned(name: Str) bool {
    if (name.len != 48 or !std.mem.startsWith(u8, name, "failure-") or name[27] != '-' or !std.mem.endsWith(u8, name, ".log")) return false;
    for (name[8..27]) |c| if (!std.ascii.isDigit(c)) return false;
    for (name[28..44]) |c| if (!std.ascii.isHex(c)) return false;
    return true;
}

fn unlinkedCwd(_: ?*anyopaque, _: []u8) std.process.CurrentPathError!usize {
    return error.CurrentDirUnlinked;
}

test "an unavailable working directory does not prevent saving a failure log" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(io, ".", a);
    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    try env.put(switch (builtin.os.tag) {
        .windows => "LOCALAPPDATA",
        .macos => "HOME",
        else => "XDG_STATE_HOME",
    }, base);
    var vtable = io.vtable.*;
    vtable.processCurrentPath = unlinkedCwd;
    const log: Log = .{
        .a = a,
        .io = .{ .userdata = io.userdata, .vtable = &vtable },
        .env = &env,
        .tool = "fixture",
        .version = "0.0.0",
        .start = .now(io, .awake),
        .command = "check",
    };
    try log.save("check", error.InvalidInput, 2);
    const dir = try log.directory(try log.location(), false);
    defer dir.close(io);
    const entries = try log.history(dir, false);
    try std.testing.expectEqual(@as(usize, 1), entries.len);
    const record = try std.json.parseFromSliceLeaky(struct {
        cwd: Str,
        command: Str,
        error_type: Str,
        exit_code: u8,
    }, a, (try log.latest(dir, entries)).?, .{ .ignore_unknown_fields = true });
    try std.testing.expectEqualStrings("[unavailable]", record.cwd);
    try std.testing.expectEqualStrings("fixture check", record.command);
    try std.testing.expectEqualStrings("InvalidInput", record.error_type);
    try std.testing.expectEqual(@as(u8, 2), record.exit_code);
}

test "latest falls back when cleanup removes files after scanning" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var env = std.process.Environ.Map.init(a);
    defer env.deinit();
    const log: Log = .{ .a = a, .io = io, .env = &env, .tool = "fixture", .version = "0.0.0", .start = .now(io, .awake) };
    const entries = [_]Log.Entry{
        .{ .name = "failure-0000000000000000002-0000000000000002.log", .modified = 2 },
        .{ .name = "failure-0000000000000000001-0000000000000001.log", .modified = 1 },
    };
    try tmp.dir.writeFile(io, .{ .sub_path = entries[0].name, .data = "latest" });
    try tmp.dir.writeFile(io, .{ .sub_path = entries[1].name, .data = "previous" });
    try tmp.dir.deleteFile(io, entries[0].name);
    try std.testing.expectEqualStrings("previous", (try log.latest(tmp.dir, &entries)).?);
    try tmp.dir.deleteFile(io, entries[1].name);
    try std.testing.expectEqual(@as(?Str, null), try log.latest(tmp.dir, &entries));
}
