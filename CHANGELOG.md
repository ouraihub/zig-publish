# Changelog

## [v0.1.0](https://github.com/ouraihub/zig-publish/releases/tag/v0.1.0) (2026-12-14)

- 在标准 Windows 单程序项目根运行 `zig-publish init` 生成清单。`build` 打包到 `dist/`，`run` 构建并启动程序，`verify` 核验产物。
- `clean` 默认只预览；确认范围后用 `clean --apply` 执行。多产物项目请使用[完整清单](docs/03-配置字段完整说明.md)。
- 审核构建隔离旧暂存文件。升级时须重新构建以生成 schema 2 凭证；审核发布 EXE 须声明版本注入和 PE 版本检查。普通打包仍支持简化清单。
