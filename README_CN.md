[English](README.md)

# zig-publish：从构建到本地交付

在消费项目根读取 `zig-publish.json`。它能执行项目声明的检查、构建和冒烟，把暂存文件安装到 `dist/`，再按白名单清理。它不创建 Git 标签，不上传产物，也不需要在消费项目链接 Zig 模块。

| 需要做什么 | 使用哪份指南 | 可复制示例 |
|---|---|---|
| 从零安装，发布一个控制台程序 | [快速开始](docs/01-快速开始.md) | [console-app](examples/console-app/) |
| 迁移已有 BAT 或 PowerShell 流程 | [已有项目接入](docs/02-已有项目接入指南.md) | [desktop-app](examples/desktop-app/) |
| 发布目录、许可与默认配置 | [清单字段](docs/03-配置字段完整说明.md) | [assets-app](examples/assets-app/) |
| 保护用户数据、清理与重装 | [打包与清理策略](docs/04-打包与清理策略.md) | [资源清单](examples/assets-app/zig-publish.json) |
| 凭证、退出码与恢复 | [命令行与排障](docs/05-命令行与故障排查.md) | [控制台清单](examples/console-app/zig-publish.json) |

**只对可信项目执行 build。** 声明中的命令以当前用户权限运行。清单检查不等于沙箱。
