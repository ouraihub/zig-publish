//! Read literal executable declarations without evaluating build.zig.
const std = @import("std");
const config = @import("config");
const fs = @import("fs_paths");
const Str = []const u8;
const Io = std.Io;
const Ast = std.zig.Ast;

const Node = Ast.Node.Index;
const eq = std.mem.eql;

fn ident(tree: *const Ast, node: Node, text: Str) bool {
    return tree.nodeTag(node) == .identifier and eq(u8, tree.tokenSlice(tree.nodeMainToken(node)), text);
}

fn function(tree: *const Ast, name: Str) ?Node {
    for (tree.rootDecls()) |decl| {
        if (tree.nodeTag(decl) != .fn_decl) continue;
        var buf: [1]Node = undefined;
        const proto = tree.fullFnProto(&buf, decl) orelse continue;
        if (eq(u8, tree.tokenSlice(proto.name_token orelse continue), name)) return decl;
    }
    return null;
}

fn constant(tree: *const Ast, decls: []const Node, name: Str) ?Node {
    for (decls) |node| {
        const decl = tree.fullVarDecl(node) orelse continue;
        if (tree.tokenTag(decl.ast.mut_token) != .keyword_const) continue;
        if (eq(u8, tree.tokenSlice(decl.ast.mut_token + 1), name)) return decl.ast.init_node.unwrap();
    }
    return null;
}

const Scope = struct {
    tree: *const Ast,
    builder: Str,
    statements: []const Node,

    fn resolve(self: Scope, expr: Node) !Node {
        var node = expr;
        // Only immutable aliases; recursive or computed names need explicit configuration.
        for (0..16) |_| {
            if (self.tree.nodeTag(node) != .identifier) return node;
            const key = self.tree.tokenSlice(self.tree.nodeMainToken(node));
            node = constant(self.tree, self.statements, key) orelse
                constant(self.tree, self.tree.rootDecls(), key) orelse return error.UnknownExecutable;
        }
        return error.UnknownExecutable;
    }

    fn method(self: Scope, expr: Node, method_name: Str) bool {
        if (self.tree.nodeTag(expr) != .field_access) return false;
        const field = self.tree.nodeData(expr).node_and_token;
        return ident(self.tree, field[0], self.builder) and eq(u8, self.tree.tokenSlice(field[1]), method_name);
    }

    fn executable(self: Scope, expr: Node) !Str {
        const tree = self.tree;
        var call_buf: [1]Node = undefined;
        const call = tree.fullCall(&call_buf, try self.resolve(expr)) orelse return error.UnknownExecutable;
        if (!self.method(call.ast.fn_expr, "addExecutable") or call.ast.params.len != 1) return error.UnknownExecutable;
        var buf: [2]Node = undefined;
        const options = tree.fullStructInit(&buf, try self.resolve(call.ast.params[0])) orelse return error.UnknownExecutable;
        for (options.ast.fields) |field| {
            if (!eq(u8, tree.tokenSlice(tree.firstToken(field) - 2), "name")) continue;
            const node = try self.resolve(field);
            if (tree.nodeTag(node) != .string_literal) return error.UnknownExecutable;
            const literal = tree.tokenSlice(tree.nodeMainToken(node));
            return literal[1 .. literal.len - 1];
        }
        return error.UnknownExecutable;
    }
};

const Detection = struct {
    choice: ?Str = null,
    out: *Io.Writer,

    // Follow only directly called, single-builder helpers. Never run build.zig.
    fn visit(self: *Detection, tree: *const Ast, decl: Node, depth: usize) error{ UnknownExecutable, MultipleExecutables, WriteFailed }!void {
        if (depth > 8) return error.UnknownExecutable;
        var buf: [1]Node = undefined;
        const proto = tree.fullFnProto(&buf, decl) orelse return error.UnknownExecutable;
        var params = proto.iterate(tree);
        const param = params.next() orelse return error.UnknownExecutable;
        const builder = tree.tokenSlice(param.name_token orelse return error.UnknownExecutable);
        var block: [2]Node = undefined;
        const statements = tree.blockStatements(&block, tree.nodeData(decl).node_and_node[1]) orelse return error.UnknownExecutable;
        const scope = Scope{ .tree = tree, .builder = builder, .statements = statements };
        for (statements) |stmt| {
            var call_buf: [1]Node = undefined;
            const call = tree.fullCall(&call_buf, stmt) orelse continue;
            if (call.ast.params.len != 1) continue;
            const arg = call.ast.params[0];
            if (scope.method(call.ast.fn_expr, "installArtifact")) {
                const name = try scope.executable(arg);
                try self.out.print("Detected: {s}\n", .{name});
                if (self.choice != null) return error.MultipleExecutables;
                self.choice = name;
            } else if (tree.nodeTag(call.ast.fn_expr) == .identifier and ident(tree, arg, builder)) {
                const helper = function(tree, tree.tokenSlice(tree.nodeMainToken(call.ast.fn_expr))) orelse continue;
                try self.visit(tree, helper, depth + 1);
            }
        }
    }
};

fn detect(a: std.mem.Allocator, bytes: [:0]const u8, out: *Io.Writer) !Str {
    var tree = try Ast.parse(a, bytes, .{});
    defer tree.deinit(a);
    if (tree.errors.len != 0) return error.InvalidBuildFile;
    // A dynamic branch might install a second program not seen in straight-line statements.
    // Do not infer a single application when a standard installation site is unresolved.
    var installs: usize = 0;
    for (0..tree.nodes.len) |i| {
        const node: Node = @fromBackingInt(@intCast(i));
        if (tree.nodeTag(node) != .field_access) continue;
        const field = tree.tokenSlice(tree.nodeData(node).node_and_token[1]);
        if (eq(u8, field, "installArtifact")) installs += 1;
        if (eq(u8, field, "addInstallArtifact")) return error.UnknownExecutable;
    }
    var found = Detection{ .out = out };
    try found.visit(&tree, function(&tree, "build") orelse return error.UnknownExecutable, 0);
    if (installs > 1) return error.MultipleExecutables;
    return found.choice orelse error.UnknownExecutable;
}

pub fn create(a: std.mem.Allocator, io: Io, root: Io.Dir, supplied: ?Str, dry: bool, out: *Io.Writer) !void {
    const bytes = try root.readFileAllocOptions(io, "build.zig", a, .limited(1024 * 1024), .of(u8), 0);
    const name = supplied orelse try detect(a, bytes, out);
    try config.checkName(name);
    const simple = config.Simple{ .name = name, .target = switch (@import("builtin").cpu.arch) {
        .x86_64 => "x86_64-windows-gnu",
        .x86 => "x86-windows-gnu",
        .aarch64 => "aarch64-windows-gnu",
        else => return error.UnsupportedTarget,
    } };
    const cfg = try simple.expand(a);
    try @import("operations").check(a, io, root, cfg);
    const zon = "build.zig.zon";
    if (try fs.stat(io, root, zon) != null) try out.writeAll("Found build.zig.zon; executable names come from build.zig.\n");
    if (!dry) {
        var pending = try root.createFileAtomic(io, "zig-publish.json", .{});
        defer pending.deinit(io);
        const json = try std.json.Stringify.valueAlloc(a, simple, .{ .whitespace = .indent_2 });
        try pending.file.writeStreamingAll(io, json);
        try pending.file.writeStreamingAll(io, "\n");
        try pending.link(io);
    }
    try out.print("{s} zig-publish.json ({s}, {s})\nOutput: dist/{s}.exe\nNext: {s}\n", .{ if (dry) "Would create" else "Created", simple.target, simple.optimize, name, if (dry) "zig-publish init" else "zig-publish build" });
}
