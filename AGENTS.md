# zig-publish contributor rules

- Keep this repository standalone: Zig 0.17.1 and the standard library only.
- Every source file must remain at or below 500 physical lines.
- Commands operate from a consumer repository root and use only declared relative paths.
- Refuse absolute paths, traversal, symlinks and junctions; never follow links while cleaning.
- `clean` is preview-only unless `--apply` is explicit.
- Only `build` and explicit `run` execute trusted project commands as argv. `run --no-build` verifies the declared installed executable first. No shell interpolation or Git publication. `init` only inspects files; check/verify may probe tool versions only.
- Diagnostic logs are user-local, not project artifacts. Never persist raw argument values, environment dumps, or child output. Only `logs --open` invokes the OS file manager.
- Focused tests use temporary fixtures; do not commit release artifacts or caches.
