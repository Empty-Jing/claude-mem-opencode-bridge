# claude-mem OpenCode OAuth Bridge

[![CI](https://github.com/Empty-Jing/claude-mem-opencode-bridge/actions/workflows/ci.yml/badge.svg)](https://github.com/Empty-Jing/claude-mem-opencode-bridge/actions/workflows/ci.yml)

[English](README.md) | [架构说明](docs/architecture.zh-CN.md) | [故障排查](docs/troubleshooting.md)

这是一个非官方、本机专用的协议桥，让 [claude-mem](https://github.com/thedotmack/claude-mem) `13.12.0` 复用 [OpenCode](https://github.com/anomalyco/opencode) 管理的 ChatGPT OAuth 会话完成记忆压缩。它只实现 `claude-mem` 所需的最小非流式 OpenAI Chat Completions 接口，不是通用 OpenAI API 代理。

本项目与 claude-mem、OpenCode、OpenAI 或 Anthropic 不存在隶属、认证或官方支持关系。

## 解决的问题

`claude-mem` 可以把压缩请求发送到 OpenRouter 风格的接口。本桥接器在 `127.0.0.1` 接收请求，创建临时隐藏 OpenCode Session，通过 OpenCode 已有 OAuth Provider 调用 `openai/gpt-5.3-codex-spark`，转换响应后删除临时 Session。

桥接器不会读取或复制 OpenCode 的 OAuth 凭据文件。

## 当前状态

项目目前为实验性版本，完整链路已在以下 Linux 环境验证：

| 组件 | 已验证版本 |
|---|---|
| claude-mem | `13.12.0` |
| OpenCode | `1.18.3` |
| Node.js | `25.2.1` |
| Bun | `1.3.14` |
| 服务管理 | systemd 用户服务 |
| 压缩模型 | `openai/gpt-5.3-codex-spark` |

桥接器使用公开 Plugin SDK，因此其他 OpenCode 版本可能兼容，但本项目尚未完成其他版本的干净环境验证。

## 前置条件

- Linux，并且 systemd 用户会话可用。
- Node.js `>=20.12.0`。
- 已安装 OpenCode，并通过 OpenAI/ChatGPT OAuth 登录。
- `opencode models` 中可以使用 `openai/gpt-5.3-codex-spark`。
- 已为 OpenCode 安装 `claude-mem 13.12.0`。
- 已安装 Bun，官方 `claude-mem` 安装器通常会自动安装。
- 运行路径不包含空白字符，以便生成无歧义的 systemd unit。

当前版本的安装器不支持 Windows 和 macOS。
当前不支持自定义 `CLAUDE_MEM_DATA_DIR`，桥接器固定使用 `~/.claude-mem`。

## 快速安装

1. 为 OpenCode 安装固定版本的上游 `claude-mem`：

   ```bash
   npx claude-mem@13.12.0 install --ide opencode
   ```

2. 确认 OpenCode 已登录并且目标模型可用：

   ```bash
   opencode models
   ```

3. 克隆本项目并检查安装路径：

   ```bash
   git clone https://github.com/Empty-Jing/claude-mem-opencode-bridge.git
   cd claude-mem-opencode-bridge
   ./install.sh --dry-run
   ```

4. 执行安装：

   ```bash
   ./install.sh
   ```

5. 完全退出并重新启动 OpenCode。插件和 Agent 只会在启动时加载。

6. 检查两个本地服务：

   ```bash
   curl http://127.0.0.1:37700/health
   curl http://127.0.0.1:37710/health
   ```

安装器不会接收或复制 OAuth Token。它会生成独立的随机 Bridge Token，并以 `600` 权限写入 `~/.claude-mem/settings.json`。

## 使用 AI Agent 安装

仓库中的 [AGENTS.md](AGENTS.md) 定义了面向编码 Agent 的凭据安全安装流程。克隆仓库后，可以向 Agent 发送以下指令：

```text
请先阅读 AGENTS.md，然后为当前用户安装本桥接器。必须遵守所有安全
门禁，修改全局配置前先向我展示 dry-run 结果，禁止读取或输出认证文件、
Bridge Token 和记忆数据。
```

Agent 必须在执行 `./install.sh --dry-run` 后暂停并获得确认，才能修改全局 OpenCode、claude-mem 或 systemd 用户文件。安装后仍需由用户完全重启 OpenCode，桥健康检查才能通过。

## 安装器修改内容

| 项目文件 | 安装位置 |
|---|---|
| `src/claude-mem.js` | `~/.config/opencode/plugins/claude-mem.js` |
| `src/claude-mem-opencode-bridge.js` | `~/.config/opencode/plugins/claude-mem-opencode-bridge.js` |
| `src/claude-mem-compressor.md` | `~/.config/opencode/agent/claude-mem-compressor.md` |
| 动态生成的服务 | `~/.config/systemd/user/claude-mem-worker.service` |

覆盖上游 OpenCode 插件前，安装器会把官方生成的 Bundle 保存为 `~/.config/opencode/claude-mem-vendor.js`。原始受管文件和配置字段记录在 `~/.claude-mem/opencode-bridge-state/`，卸载时不会覆盖无关设置。

安装器支持：

```bash
./install.sh --dry-run
./install.sh --no-start
```

## 卸载

```bash
./uninstall.sh
```

卸载脚本会恢复原始受管文件，并且只恢复本项目修改的配置字段。它不会删除 `claude-mem.db`、Chroma 数据、日志或其他历史记忆。卸载后需要完全重启 OpenCode。

## 安全边界

- 两个 HTTP 服务都只监听 `127.0.0.1`。
- 压缩请求使用与 OAuth 凭据无关的随机 Bearer Token。
- Bearer Token 使用恒定时间比较。
- 隐藏压缩 Agent 默认禁止全部工具。
- 桥接器在每次 Prompt 请求中继续禁用已知工具，兼容旧版 OpenCode。
- 请求体最大为 `2 MiB`。
- HTTP 响应设置 `Cache-Control: no-store`。
- 临时 OpenCode Session 使用独立排除目录，并执行尽力删除。

发送到桥接器的对话内容仍会由 OpenCode 配置的模型 Provider 处理。处理敏感内容前，请核对 OpenCode 和对应 Provider 的隐私政策。

安全报告和运维要求见 [SECURITY.md](SECURITY.md)。

## 升级说明

本项目固定兼容 `claude-mem 13.12.0`。重新运行上游安装或修复命令可能覆盖 `~/.config/opencode/plugins/claude-mem.js`。

升级 `claude-mem` 后应：

1. 检查上游发布说明和 Plugin 导出。
2. 验证生成 Bundle 仍提供可调用的默认 `ClaudeMemPlugin` 导出。
3. 更新本项目固定版本和兼容矩阵。
4. 在干净环境验证安装、重复安装、卸载和端到端记忆流程。
5. 兼容性确认后再重新安装本桥接器。

## 更多文档

- [详细架构和已验证行为](docs/architecture.zh-CN.md)
- [手工安装与恢复](docs/manual-install.md)
- [故障排查](docs/troubleshooting.md)
- [安全策略](SECURITY.md)

## 许可证

本项目采用 [Apache License 2.0](LICENSE)。上游项目保留各自版权和许可证，详见 [NOTICE](NOTICE)。
