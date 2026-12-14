# zig-publish

[中文接入指南](README_CN.md) · [Console](examples/console-app/) · [Windows GUI subsystem](examples/desktop-app/) · [Assets and initialization](examples/assets-app/)

Run `zig build` here and put `zig-out/bin` on `PATH`. From a trusted example directory, run `zig-publish check`, `zig-publish build --mode none`, then `zig-publish verify`. The two EXE examples run Windows x64 programs during smoke testing.

Standalone, standard-library-only release artifact checker for Zig 0.17.1.

## Commands

Run from a consumer repository root:

```text
zig-publish check [--config zig-publish.json]
zig-publish build [--mode none|light|full] [--config zig-publish.json] [--release-plan FILE]
zig-publish clean [--mode none|light|full] [--dry-run|--apply] [--config zig-publish.json]
zig-publish verify [--config zig-publish.json] [--release-plan FILE]
```

`check` validates the manifest. `verify` checks installed files in `dist/` against the declared artifact kinds, PE architecture and subsystem, SHA-256 digests, and ZIP entry lists. Paths must be relative to the project root. Traversal, symlinks, junctions, and hard-linked files are rejected.

`build` runs the declared tool version probes, checks, build and smoke commands, then verifies and installs artifacts. Use trusted manifests for `build`: commands run as argv. The default post-install cleanup mode is `light`. `clean` defaults to `full` and previews unless `--apply` is given. Mode `none` skips cleanup. `clean.light` and `clean.full` are separate explicit lists.

For a reviewed release, run `zig-publish build --release-plan .zig-release/plan.json` from a clean Git root, then `zig-publish verify --release-plan .zig-release/plan.json`. The trusted build records the plan, code revision, manifest and installed SHA-256 digests in `zig-out/zig-publish-receipt.json`. Keep build outputs ignored by Git. Committed documentation changes are allowed; another code revision, changed outputs or missing receipt require rebuilding. Ordinary `verify` checks structure only. Local receipts detect stale builds, not deliberate forgery.

A release plan must supply `proposed_version` as a string of exactly three unsigned decimal components (`MAJOR.MINOR.PATCH`), without leading zeros, signs, prefixes or suffixes. Use `"args": ["build", "{release-version}"]` for a Zig build that accepts a release override. In any `verify`, `build` or `smoke` command, only that exact argument becomes `-Drelease-version=MAJOR.MINOR.PATCH`. Without `--release-plan`, the argument is omitted entirely so the project's `build.zig.zon` default applies. No plan is discovered implicitly.

Set `"check_release_version": true` on a PE artifact to require both fixed **FileVersion** and **ProductVersion** to equal `MAJOR.MINOR.PATCH.0` with an explicit plan. `build` checks staging before installation; `verify` checks the installed file in `dist/` in addition to the receipt. The check uses Windows Version.dll without running the file. Non-Windows hosts, components above 65535, missing or malformed version data and mismatches fail the check. The default is `false`; without a plan or without opt-in, version resources and Windows are not required.

Set `ZIG_EXE` to an absolute path to pin Zig. Its directory also comes first on the child PATH for nested tool invocations. Plan-bound builds and verification require Git. Preserved directories must retain the same files and subdirectories, including empty ones. A pre-existing `initialize` target must pass its artifact checks before any replacement; invalid user configuration is never overwritten.

The CLI reports the failed stage on stderr. Codes are 2 for usage, 3 for manifest validation, 4 for toolchain, 5 for pre-build checks, 6 for build, 7 for smoke, 8 for artifact verification, 9 for install, 10 for preservation checks, and 11 for cleanup. If cleanup fails after installation, the installed artifacts remain in `dist/`.
