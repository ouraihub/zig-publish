"""Run with Python 3 on Windows x64 after zig build install (Zig on PATH)."""
import json
import os
from pathlib import Path
import subprocess
import tempfile


exe = Path(__file__).resolve().parents[1] / 'zig-out/bin/zig-publish.exe'


def invoke(root, *args, expected=0, stderr=subprocess.PIPE):
    result = subprocess.run([exe, *args], cwd=root, env=env, stdout=subprocess.PIPE, stderr=stderr, timeout=60)
    assert result.returncode == expected, (args, result.returncode, result.stdout, result.stderr)
    return result


with tempfile.TemporaryDirectory(prefix='publish-cli-') as tmp:
    project = Path(tmp) / 'project'
    project.mkdir()
    env = dict(os.environ, LOCALAPPDATA=tmp, XDG_STATE_HOME=tmp)
    if os.name == 'nt':
        # Changing LOCALAPPDATA must not force a cold Zig toolchain build.
        env.setdefault('ZIG_GLOBAL_CACHE_DIR', str(Path(os.environ['LOCALAPPDATA']) / 'zig'))
    build = project / 'build.zig'
    manifest = project / 'zig-publish.json'
    source = '''const std = @import("std");
const app_name = "console";
pub fn build(builder: *std.Build) void { install(builder); }
fn install(graph: *std.Build) void {
    const selected = app_name;
    const app = graph.addExecutable(.{
        .root_module = graph.createModule(.{
            .root_source_file = graph.path("main.zig"),
            .target = graph.standardTargetOptions(.{}),
            .optimize = graph.standardOptimizeOption(.{}),
        }),
        .name = selected,
    });
    graph.installArtifact(app);
}
'''
    (project / 'main.zig').write_text('''const std = @import("std");
pub fn main(init: std.process.Init) !u8 {
    const stderr = std.Io.File.stderr();
    const info = try stderr.stat(init.io);
    if (info.kind != .file) return 38;
    try stderr.writeStreamingAll(init.io, "app stderr\\n");
    return 37;
}
''', encoding='utf-8')
    for unsupported in (source.replace('= app_name;', '= getName();'),
                        source.replace('install(builder);', 'install(builder); install(builder);')):
        build.write_text(unsupported, encoding='utf-8')
        invoke(project, 'init', expected=3)
        assert not manifest.exists()
    build.write_text(source, encoding='utf-8')
    invoke(project, 'init')
    assert json.loads(manifest.read_bytes())['name'] == 'console'
    for args in (['run'], ['run', '--no-build', '--app', 'console']):
        stderr_path = Path(tmp) / 'stderr.txt'
        with stderr_path.open('wb') as stderr:
            invoke(project, *args, '--', '--token=omit-me', expected=37, stderr=stderr)
        output = stderr_path.read_bytes()
        assert b'app stderr' in output and b'stage=launch' not in output
        raw = invoke(project, 'logs', '--last').stdout
        record = json.loads(raw)
        assert b'omit-me' not in raw and record['child']['exit_code'] == 37
        assert record['child']['stderr'] == ''
    (project / 'dist/console.exe').unlink()
    invoke(project, 'run', '--no-build', expected=8)
    print('AST discovery, dynamic/ambiguous rejection, exit propagation and missing install passed.')
