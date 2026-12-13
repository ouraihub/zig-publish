# zig-publish contributor rules

For the ecosystem pilot, consult `../zigui/docs/17-Zig应用生态统一实施任务列表.md` (接手先读 and latest checkpoint) before resuming. Record P20–P26 results, blockers and next actions there at each checkpoint. This is a workspace handoff reference, not a build dependency.

- Keep this repository standalone: Zig 0.17.1 and the standard library only.
- Every source file must remain at or below 500 physical lines.
- Commands operate from a consumer repository root and use only declared relative paths.
- Refuse absolute paths, traversal, symlinks and junctions; never follow links while cleaning.
- `clean` is preview-only unless `--apply` is explicit.
- Only explicit `build` executes trusted repository commands as argv. No shell interpolation, Git publication or implicit builds. Check/verify may probe tool versions only.
- Focused tests use temporary fixtures; do not commit release artifacts or caches.
