[English](README.md)

# zig-publish：从构建到本地交付

[MIT 许可证](LICENSE)

**终端命令｜在有 `zig-publish.json` 的项目根目录打包：**

```powershell
zig-publish build
```

成品在 `dist/`。这一条命令已经执行项目配置的检查、构建、冒烟、安装与核验，成功后按 `light` 清理。只对可信项目执行。不会上传文件、打标签或推送 Git。

| 其他操作（按需选一条） | 项目根终端命令 |
|---|---|
| 打包并保留缓存 | `zig-publish build --mode none` |
| 只核对已安装文件 | `zig-publish verify` |
| 预览清理范围 | `zig-publish clean` |
| 确认清理清单内的缓存和暂存文件 | `zig-publish clean --apply` |

没有清单？标准 Windows 单程序项目在项目根执行 **`zig-publish init`**。运行用 `zig-publish run`，复用已安装文件用 `zig-publish run --no-build`。找不到命令时先[安装](docs/01-快速开始.md)，非标准项目参见[完整清单](docs/02-已有项目接入指南.md)。

命令失败时，终端显示本机日志路径。执行 `zig-publish logs --last` 查看最近一次失败，`zig-publish logs --open` 打开文件夹。[日志管理与隐私](docs/05-命令行与故障排查.md#本机异常日志)

## 项目维护者参考

| 需要做什么 | 使用哪份指南 | 可复制示例 |
|---|---|---|
| 从零安装，发布一个控制台程序 | [快速开始](docs/01-快速开始.md) | [console-app](examples/console-app/) |
| 迁移已有 BAT 或 PowerShell 流程 | [已有项目接入](docs/02-已有项目接入指南.md) | [desktop-app](examples/desktop-app/) |
| 发布目录、许可与默认配置 | [清单字段](docs/03-配置字段完整说明.md) | [assets-app](examples/assets-app/) |
| 保护用户数据、清理与重装 | [打包与清理策略](docs/04-打包与清理策略.md) | [资源清单](examples/assets-app/zig-publish.json) |
| 凭证、退出码与恢复 | [命令行与排障](docs/05-命令行与故障排查.md) | [控制台清单](examples/console-app/zig-publish.json) |

**只对可信项目执行 build。** 声明中的命令以当前用户权限运行。清单检查不等于沙箱。
