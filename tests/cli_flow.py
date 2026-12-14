"""Run with Python 3 on Windows x64 after zig build install (Zig on PATH)."""
import json
from pathlib import Path
import subprocess
import tempfile


exe = Path(__file__).resolve().parents[1] / 'zig-out/bin/zig-publish.exe'


def invoke(root, *args, expected=0):
    result = subprocess.run([exe, *args], cwd=root, capture_output=True, timeout=60)
    assert result.returncode == expected, (args, result.returncode, result.stdout, result.stderr)
    return result


with tempfile.TemporaryDirectory(prefix='publish-cli-') as tmp:
    project = Path(tmp)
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
    (project / 'main.zig').write_text('pub fn main() u8 { return 37; }\n', encoding='utf-8')
    for unsupported in (source.replace('= app_name;', '= getName();'),
                        source.replace('install(builder);', 'install(builder); install(builder);')):
        build.write_text(unsupported, encoding='utf-8')
        invoke(project, 'init', expected=3)
        assert not manifest.exists()
    build.write_text(source, encoding='utf-8')
    invoke(project, 'init')
    assert json.loads(manifest.read_bytes())['name'] == 'console'
    for args in (['run'], ['run', '--no-build', '--app', 'console']):
        assert b'stage=launch' not in invoke(project, *args, expected=37).stderr
    (project / 'dist/console.exe').unlink()
    invoke(project, 'run', '--no-build', expected=8)
    print('AST discovery, dynamic/ambiguous rejection, exit propagation and missing install passed.')
