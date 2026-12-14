# zig-publish contributor rules

- Keep this repository standalone: Zig 0.17.1 and the standard library only.
- Every source file must remain at or below 500 physical lines.
- Commands operate from a consumer repository root and use only declared relative paths.
- Refuse absolute paths, traversal, symlinks and junctions; never follow links while cleaning.
- `clean` is preview-only unless `--apply` is explicit.
- Only explicit `build` executes trusted repository commands as argv. No shell interpolation, Git publication or implicit builds. Check/verify may probe tool versions only.
- Focused tests use temporary fixtures; do not commit release artifacts or caches.
