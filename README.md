# zig-publish

Standalone, standard-library-only release artifact checker for Zig 0.17.1.

## Commands

Run from a consumer repository root:

```text
zig-publish check [--config zig-publish.json]
zig-publish clean [--mode light|full] [--apply] [--config zig-publish.json]
zig-publish verify [--config zig-publish.json]
```

`clean` previews by default and only removes declared paths with `--apply`. Relative paths are required, traversal and symlink components are refused. `verify` checks ordinary files and `pe-x64` artifacts (MZ/PE signatures and AMD64 machine type).

Configuration follows the contract in the ecosystem design: `artifacts`, `preserve`, and `clean.light`/`clean.full`; unknown JSON fields are rejected.
