# Codex Context Helper · Codex 上下文调整助手

[English](README.en.md) | 简体中文 | [下载 Releases](https://github.com/xhllyqbackup/codex-context-helper/releases) | [使用指南](docs/USAGE.md)

一个独立的开源桌面工具，用于查看和管理 Codex 本地模型配置、上下文容量和自动压缩阈值。不是 OpenAI 官方产品，不提供模型访问权限，也不能突破服务端模型上限。

## 下载

| 平台 | 版本 | 系统 |
| --- | --- | --- |
| Windows | 2.3.0 | x64，.NET Framework 4.x |
| macOS | 1.1.0 | Apple Silicon (arm64)，最低部署目标 macOS 13 |

前往 [Releases](https://github.com/xhllyqbackup/codex-context-helper/releases)，选择 EXE 或 DMG。安装包校验值见 SHA256SUMS.txt。Windows 为便携 EXE；Mac 将应用拖到 Applications。当前 Mac 包为 ad-hoc 签名、未公证；Windows 未验证 Authenticode 签名。只从本仓库下载并核对哈希。

## 功能
- 默认简体中文，右上角切换 English 并记忆偏好。
- 读取本机模型目录，查看默认容量、Codex 可配置上限和压缩阈值；支持导入官方 JSON。
- 按模型调整参数、按比例联动、批量设置、恢复默认。
- 保存前检查并备份，保留非目标配置字段；写入后核验，支持恢复备份。

## 快速开始
1. 启动 Codex 完成初始化，然后打开助手，选择 config.toml。
2. 查看模型列表；如缺少目录，刷新 Codex 模型缓存或导入完整官方 models JSON。
3. 选模型，取消对应的默认选项，输入整数 token 或 K token（1K=1000）。可选择联动比例或独立阈值。
4. 批量修改只暂存列表；确认后点蓝色「保存设置」，核对文件和自动备份。
5. 在 Codex 空闲时重新启动，验证新聊天是否采用。助手不会自动结束你的任务。

## 重要边界
配置通过 model_catalog_json、model 及官方相关字段管理，不修改模型官方最大上限。实际可用模型、容量、自动压缩行为取决于客户端版本和服务端。本地文件写入成功不等于真实推理验证成功。请先备份；不要导入认证、聊天历史或云盘敏感资料。没有任何额外账号或 API 密钥要求。

## 开发
源码位于 windows/ 和 macos/；[构建和测试](docs/BUILD.md)；[贡献指南](CONTRIBUTING.md)；[安全问题](SECURITY.md)；[变更记录](CHANGELOG.md)。

许可证：[MIT](LICENSE)。商标归各自所有者；本项目与 OpenAI 无隶属或背书关系。
