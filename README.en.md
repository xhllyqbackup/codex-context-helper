# Codex Context Helper

[简体中文](README.md) | English | [Releases](https://github.com/xhllyqbackup/codex-context-helper/releases) | [Usage](docs/USAGE.md)

An independent, open-source desktop utility for inspecting and editing local Codex model context and auto-compaction settings. Not an official OpenAI product.

| Platform | Version | Requirements |
| --- | --- | --- |
| Windows | 2.3.0 | x64, .NET Framework 4.x |
| macOS | 1.1.0 | Apple Silicon (arm64); macOS 13 deployment target |

Download the portable EXE or DMG from Releases and verify SHA256SUMS.txt. Drag the macOS app to Applications. The Mac build is ad-hoc signed and not notarized; Windows Authenticode has not been verified.

## Features
- Simplified Chinese by default; switch to English in the upper-right corner. Language preference persists.
- Inspect local model metadata, default context, configurable limits and compaction thresholds. Import a complete official catalog.
- Per-model and batch editing, linked ratios, reset to defaults, automatic backups and restore.
- Review changes before saving; preserve unrelated config and verify file writes.

## Getting started
Initialize Codex, open the helper, select config.toml, and load the model catalog. Select a model; uncheck default settings to edit. Use tokens or K tokens (1K=1000). Stage batch edits, then click Save Settings and review changes. Restart Codex when idle and verify that a new chat uses the configuration. Restore a backup if necessary.

## Limitations
This tool edits local configuration, not server-side limits or model access. It does not guarantee higher usable context, successful inference, or exact compaction timing. Actual behavior depends on Codex version and server. It does not need API keys or credentials. Never include private config, auth files or chat logs when reporting a bug.

[Build and tests](docs/BUILD.md) · [Contributing](CONTRIBUTING.md) · [Security](SECURITY.md) · [Changelog](CHANGELOG.md) · [MIT License](LICENSE)

OpenAI and Codex are marks of their respective owners. This project is independent and not endorsed by OpenAI.
