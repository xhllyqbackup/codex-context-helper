# 使用指南 / User guide

## Windows
下载 EXE 放在有写权限的普通目录，双击启动。不需要开发环境；如 .NET Framework 缺失，按程序环境检查及 Microsoft 官方说明安装受支持的运行库。语言设置保存在程序旁 save 目录。

Download the portable EXE to a writable folder. Run it directly; if .NET Framework is missing, follow the environment diagnostic and official Microsoft guidance. Preferences are stored beside the portable app.

## macOS
下载 DMG，将 APP 拖至 Applications。Apple Silicon 原生；macOS 13 为部署目标，尚未覆盖所有版本。当前为 ad-hoc 签名，未公证；如系统阻止，优先检查来源与 SHA-256，不应关闭系统安全机制。偏好位于 ~/Library/Application Support/CodexContextHelper。

Download the DMG and copy the app to Applications. Apple Silicon only. Verify provenance and hash before opening. Do not disable system security protections.

## 配置 / Configuration
- 选择本机 config.toml，加载 models_cache.json 或完整官方模型目录。
- Select the model, disable the appropriate default, enter a positive token count (1K = 1000). Set linked ratio or independent threshold.
- 批量操作先暂存；确认保存后生成自动备份。Save Settings commits the reviewed changes. Restart Codex when idle.
- 恢复：选择助手生成的备份清单/目录，恢复前会备份当前状态。Restore a matching helper backup; current files are backed up first.

本工具不会扩大服务端支持的模型上下文，也不保证当前聊天热更新。使用隔离副本验证；提交问题时仅提供脱敏片段。
