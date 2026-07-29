# claude-mem OpenCode OAuth Bridge

[![CI](https://github.com/Empty-Jing/claude-mem-opencode-bridge/actions/workflows/ci.yml/badge.svg)](https://github.com/Empty-Jing/claude-mem-opencode-bridge/actions/workflows/ci.yml)

[English](README.md) | [架构说明](docs/architecture.zh-CN.md) | [故障排查](docs/troubleshooting.md)

这是一个非官方、本机专用的协议桥，让 [claude-mem](https://github.com/thedotmack/claude-mem) `13.12.4` 复用 [OpenCode](https://github.com/anomalyco/opencode) 管理的 ChatGPT OAuth 会话完成记忆压缩。它只实现 `claude-mem` 所需的非流式 OpenAI Chat Completions 接口，不是通用 OpenAI API 代理。

本项目与 claude-mem、OpenCode、OpenAI 或 Anthropic 不存在隶属、认证或官方支持关系。

## 架构

Bridge 不再作为插件运行在交互式 OpenCode 进程中。安装器会创建三个 systemd 用户服务：

| 服务 | 地址 | 作用 |
|---|---|---|
| `claude-mem-worker.service` | `127.0.0.1:37700` | 接收并存储 claude-mem 事件 |
| `claude-mem-opencode.service` | `127.0.0.1:37711` | 独立运行 `opencode serve --pure` 推理进程 |
| `claude-mem-opencode-bridge.service` | `127.0.0.1:37710` | 为 Worker 提供 OpenAI 兼容接口 |

独立 OpenCode 服务会清除 Herdr 环境变量、使用 `--pure`，并要求 `37711` 的请求通过 HTTP Basic Auth。Bridge 为每次压缩创建临时 OpenCode Session，通过隐藏 Agent `claude-mem-compressor` 调用 `openai/gpt-5.6-luna-fast`，转换响应后删除 Session。整个链路不会读取或复制 OpenCode OAuth 凭据文件。

模型正常结束时返回的空文本会转换为 HTTP `200` 和空 Assistant 内容，这是 claude-mem 用于“主动跳过本次 Observation”的协议结果。只有缺少正常 `finish: stop` 状态的空响应才会被视为错误。

## 前置条件

- Linux，并且 systemd 用户会话可用。
- Node.js `>=20.12.0`。
- 已安装 OpenCode，并通过 OpenAI/ChatGPT OAuth 登录。
- `opencode models` 中可以使用 `openai/gpt-5.6-luna-fast`。
- 已为 OpenCode 安装 `claude-mem 13.12.4`。
- 已安装 Bun，官方 `claude-mem` 安装器通常会自动安装。
- 运行路径不包含空白字符，以便生成无歧义的 systemd unit。

当前安装器不支持 Windows、macOS 和自定义 `CLAUDE_MEM_DATA_DIR`。

## 快速安装

1. 安装固定版本的上游 `claude-mem`：

   ```bash
   npx claude-mem@13.12.4 install --ide opencode
   ```

2. 确认 OpenCode 已认证且目标模型可用：

   ```bash
   opencode models
   ```

3. 以只读方式检查安装计划：

   ```bash
   git clone https://github.com/Empty-Jing/claude-mem-opencode-bridge.git
   cd claude-mem-opencode-bridge
   ./install.sh --dry-run
   ```

4. 安装并启动服务：

   ```bash
   ./install.sh
   ```

5. 验证三个端点：

   ```bash
   curl --fail http://127.0.0.1:37700/health
   set -a; source ~/.claude-mem/opencode-server.env; set +a
   curl --fail --user "$OPENCODE_SERVER_USERNAME:$OPENCODE_SERVER_PASSWORD" \
     http://127.0.0.1:37711/global/health
   curl --fail http://127.0.0.1:37710/health
   ```

不需要重启交互式 OpenCode。安装器不会接收或复制 OAuth Token；它会生成独立的随机 Bridge Token，并以 `600` 权限写入 `~/.claude-mem/settings.json`。

## 安装文件

| 项目文件 | 安装位置 |
|---|---|
| `src/bridge.mjs` | `~/.local/lib/claude-mem-opencode-bridge/bridge.mjs` |
| `config/opencode.json` | `~/.local/lib/claude-mem-opencode-bridge/opencode.json` |
| `src/claude-mem-compressor.md` | `~/.config/opencode/agent/claude-mem-compressor.md` |
| 动态生成的 OpenCode 凭据 | `~/.claude-mem/opencode-server.env` |
| 动态生成的 Worker unit | `~/.config/systemd/user/claude-mem-worker.service` |
| 动态生成的 OpenCode unit | `~/.config/systemd/user/claude-mem-opencode.service` |
| 动态生成的 Bridge unit | `~/.config/systemd/user/claude-mem-opencode-bridge.service` |

安装器不会覆盖 `~/.config/opencode/plugins/claude-mem.js`。如果检测到旧版插件式 Bridge wrapper，安装器会先从已保存的 vendor bundle 恢复官方插件，再删除旧 Bridge 插件。原始受管文件、服务状态和配置字段记录在 `~/.claude-mem/opencode-bridge-state/`。

安装器支持：

```bash
./install.sh --dry-run
./install.sh --no-start
```

## 卸载

```bash
./uninstall.sh
```

卸载脚本会恢复原始受管文件、服务状态以及本项目修改的配置字段。它不会删除 `claude-mem.db`、Chroma 数据、日志、官方 claude-mem 插件或其他历史记忆。

## 安全边界

- 所有 HTTP 服务只监听 `127.0.0.1`。
- 压缩请求使用与 OAuth 凭据无关的随机 Bearer Token，并使用恒定时间比较。
- 独立 OpenCode API 使用另一份随机 Basic Auth 密码。
- 压缩 Agent 禁止全部工具；请求中同时禁用已知工具。
- 请求体最大为 `2 MiB`，响应设置 `Cache-Control: no-store`。
- Bridge 单并发执行，最多允许 8 个请求等待。
- 临时 OpenCode Session 使用排除目录并执行尽力删除。
- 两个独立服务都会清除 Herdr 进程环境变量。

发送到 Bridge 的对话内容仍会由 OpenCode 配置的模型 Provider 处理。处理敏感内容前，请核对 OpenCode 和对应 Provider 的隐私政策。安全报告和运维要求见 [SECURITY.md](SECURITY.md)。

## 更多文档

- [详细架构和已验证行为](docs/architecture.zh-CN.md)
- [手工安装与恢复](docs/manual-install.md)
- [故障排查](docs/troubleshooting.md)
- [安全策略](SECURITY.md)

## 许可证

本项目采用 [Apache License 2.0](LICENSE)。上游项目保留各自版权和许可证，详见 [NOTICE](NOTICE)。
