# claude-mem 独立 OpenCode 压缩服务架构

## 1. 目的

本方案让 `claude-mem 13.12.4` 通过本机 OpenAI Chat Completions 最小兼容接口调用 OpenCode 中的 `openai/gpt-5.6-luna-fast`，复用 OpenCode 已有 ChatGPT OAuth 登录状态完成记忆压缩。

Bridge 不读取、复制或修改 OpenCode OAuth 凭据文件。模型鉴权、Token 刷新和推理请求都由独立 OpenCode Server 处理。

## 2. 设计变化

旧方案把 Bridge 作为插件加载到交互式 OpenCode 进程。该进程可能继承 Herdr 的 workspace、tab、pane 和 socket 环境，内部压缩 Session 也会与用户会话共享生命周期。

新方案将推理链路拆为独立 systemd 用户服务：

- 交互式 OpenCode 只加载官方 `claude-mem` 插件。
- 独立 OpenCode Server 使用 `opencode serve --pure` 运行。
- 独立 Bridge 通过 OpenCode HTTP Session API 调用压缩 Agent。
- 两个独立服务都清除 `HERDR_ENV`、`HERDR_PANE_ID`、`HERDR_SOCKET_PATH`、`HERDR_TAB_ID`、`HERDR_WORKSPACE_ID`。
- 不再部署 `claude-mem.js` wrapper 或 OpenCode Bridge 插件。
- 不需要重启交互式 OpenCode 才能启动 Bridge。

## 3. 总体架构

```mermaid
flowchart LR
    U[交互式 OpenCode] -->|Hook 事件| P[官方 claude-mem Plugin]
    P --> W[claude-mem Worker<br/>127.0.0.1:37700]
    W -->|OpenAI 兼容请求<br/>Bearer Bridge Token| B[独立 Bridge<br/>127.0.0.1:37710]
    B -->|HTTP Session API| O[独立 OpenCode Server<br/>127.0.0.1:37711]
    O --> A[claude-mem-compressor]
    A --> M[openai/gpt-5.6-luna-fast]
    M --> A
    A --> O
    O --> B
    B --> W
    W --> D[(SQLite / Chroma)]
```

## 4. 服务与组件

### 4.1 claude-mem Worker

服务：`claude-mem-worker.service`

- 监听 `127.0.0.1:37700`。
- 接收官方 OpenCode 插件上报的 Session、Observation 和 Summary 事件。
- 将压缩请求发送到 `http://127.0.0.1:37710/v1`。
- 将结果写入 SQLite 和 Chroma。

### 4.2 独立 OpenCode Server

服务：`claude-mem-opencode.service`

- 监听 `127.0.0.1:37711`。
- 工作目录固定为 `~/.claude-mem/opencode-bridge-workdir`。
- 使用 `opencode serve --pure`，不加载普通插件。
- 使用专用 `opencode.json` 禁用已确认无关的 `ssh_mcp`、`yocto_agent` 和 `gitnexus` MCP。
- 通过 `OPENCODE_SERVER_PASSWORD` 为 HTTP API 启用 Basic Auth。
- 清除 Herdr 环境变量。
- 继续使用 OpenCode 自身维护的 OAuth Provider。

### 4.3 独立 Bridge

服务：`claude-mem-opencode-bridge.service`

- 监听 `127.0.0.1:37710`。
- 提供 `GET /health` 和 `POST /v1/chat/completions`。
- 从 `~/.claude-mem/settings.json` 动态读取 Bridge Token。
- 将 OpenAI Messages 转换成纯文本压缩 Prompt。
- 通过 `127.0.0.1:37711` 创建、调用并删除临时 OpenCode Session。
- 从 systemd 环境读取独立 OpenCode 用户名和密码，并为全部上游请求添加 Basic Auth。
- 将结果转换成 OpenAI Chat Completions JSON。
- 清除 Herdr 环境变量。

固定运行参数：

| 参数 | 值 |
|---|---|
| Provider | `openai` |
| Model | `gpt-5.6-luna-fast` |
| Agent | `claude-mem-compressor` |
| 最大请求体 | `2 MiB` |
| 推理超时 | `120000 ms` |
| 同时执行请求 | `1` |
| 最大等待请求 | `8` |
| 上游启动等待 | `30000 ms` |

### 4.4 压缩 Agent

文件：`~/.config/opencode/agent/claude-mem-compressor.md`

- 固定使用 `openai/gpt-5.6-luna-fast`。
- 作为隐藏 Subagent，只处理 Prompt 中的文本。
- 通过通配权限禁止全部工具。
- Bridge 的 Session 请求继续显式禁用已知工具。

## 5. 请求流程

```mermaid
sequenceDiagram
    participant User as 用户会话
    participant Plugin as 官方 claude-mem Plugin
    participant Worker as Worker :37700
    participant Bridge as Bridge :37710
    participant OC as OpenCode :37711
    participant Model as gpt-5.6-luna-fast
    participant DB as SQLite / Chroma

    User->>Plugin: Session 与工具事件
    Plugin->>Worker: 上报事件
    Worker->>Bridge: POST /v1/chat/completions
    Bridge->>Bridge: 校验 Token、请求体和队列
    Bridge->>OC: 创建临时 Session
    Bridge->>OC: 发送压缩 Prompt
    OC->>Model: OAuth 推理
    Model-->>OC: 返回文本
    OC-->>Bridge: 返回 Session 消息
    Bridge-->>Worker: Chat Completions 响应
    Bridge->>OC: 删除临时 Session
    Worker->>DB: 持久化记忆
```

Bridge 优先读取 Prompt 调用的直接返回值。如果返回值中没有文本，再读取该 Session 的消息列表并选择最后一条 Assistant 文本。Session ID 创建成功后，无论推理成功、失败还是超时，Bridge 都会在 `finally` 中尝试删除 Session。

claude-mem 的观察生成协议允许模型在不值得长期保存时返回空内容。Bridge 会保留 OpenCode Assistant 的完成元数据：当响应为 `finish: stop`、无错误且文本为空时，返回 HTTP `200`、`content: ""` 和 `finish_reason: "stop"`；仅当空响应没有正常完成状态时，才返回 `500`。这样可以避免对合法跳过结果进行无效重试，同时不掩盖未完成的推理。

## 6. 隔离策略

本方案使用三层隔离：

1. 独立 OpenCode 进程使用 `--pure`，不加载官方 `claude-mem` 插件，因此内部 Session 不会再次上报给 Worker。
2. 内部 Session 固定使用 `~/.claude-mem/opencode-bridge-workdir`。
3. `CLAUDE_MEM_EXCLUDED_PROJECTS` 同时排除该目录及其子路径。

由于递归隔离由独立进程边界完成，不再需要修改或包装官方 `plugins/claude-mem.js`。

## 7. 并发与生命周期

- Bridge 同一时间只执行一个压缩请求。
- 最多允许 8 个请求等待；超过上限返回 `429` 和 `Retry-After: 5`。
- 推理操作超时为 120 秒，超时返回 `504`。
- Bridge 启动时等待 OpenCode Server 最多 30 秒。
- Bridge unit 使用 `Requires=` 和 `After=` 依赖 OpenCode unit。
- 三个 unit 都安装到 `default.target`，启用后随 systemd 用户会话启动。
- 若系统启用了用户 Linger，退出登录后服务仍可持续运行。

## 8. 安全边界

- 三个 HTTP 服务只监听 `127.0.0.1`。
- `/v1/chat/completions` 必须携带 Bridge Token。
- Bridge Token 与 OAuth 凭据无关，使用恒定时间比较。
- `127.0.0.1:37711` 必须携带另一份独立的 OpenCode Server Basic Auth 凭据。
- `settings.json` 权限设置为 `600`，运行目录权限设置为 `700`。
- `opencode-server.env` 权限设置为 `600`，密码不写入 unit 或源码。
- Bridge 不读取 OpenCode OAuth 文件。
- 压缩 Agent 与 Session 请求两层禁用工具。
- 请求体限制为 `2 MiB`，响应设置 `Cache-Control: no-store`。
- 临时 Session 采用尽力删除，删除失败会写入 Bridge service 日志。

## 9. 配置

`~/.claude-mem/settings.json` 的受管字段如下，实际 Token 必须使用随机值：

```json
{
  "CLAUDE_MEM_RUNTIME": "worker",
  "CLAUDE_MEM_PROVIDER": "openrouter",
  "CLAUDE_MEM_OPENROUTER_API_KEY": "<BRIDGE_TOKEN>",
  "CLAUDE_MEM_OPENROUTER_MODEL": "gpt-5.6-luna-fast",
  "CLAUDE_MEM_OPENROUTER_BASE_URL": "http://127.0.0.1:37710/v1",
  "CLAUDE_MEM_OPENROUTER_APP_NAME": "claude-mem-opencode-bridge",
  "CLAUDE_MEM_EXCLUDED_PROJECTS": "/home/<USER>/.claude-mem/opencode-bridge-workdir,/home/<USER>/.claude-mem/opencode-bridge-workdir/**"
}
```

安装器仅记录并恢复这些字段，不会覆盖其他 `settings.json` 内容。

## 10. 部署文件

| 交付文件 | 目标位置 |
|---|---|
| `src/bridge.mjs` | `~/.local/lib/claude-mem-opencode-bridge/bridge.mjs` |
| `config/opencode.json` | `~/.local/lib/claude-mem-opencode-bridge/opencode.json` |
| `src/claude-mem-compressor.md` | `~/.config/opencode/agent/claude-mem-compressor.md` |
| 安装器生成的 OpenCode 凭据 | `~/.claude-mem/opencode-server.env` |
| `config/claude-mem-worker.service` | Worker unit 参考模板 |
| `config/claude-mem-opencode.service` | OpenCode unit 参考模板 |
| `config/claude-mem-opencode-bridge.service` | Bridge unit 参考模板 |

安装器会根据当前 `node`、`bun`、`opencode` 和上游 Worker 的绝对路径动态生成 unit。

## 11. 验证

```bash
systemctl --user is-enabled claude-mem-worker.service
systemctl --user is-enabled claude-mem-opencode.service
systemctl --user is-enabled claude-mem-opencode-bridge.service
systemctl --user is-active claude-mem-worker.service
systemctl --user is-active claude-mem-opencode.service
systemctl --user is-active claude-mem-opencode-bridge.service
curl --fail http://127.0.0.1:37700/health
set -a; source ~/.claude-mem/opencode-server.env; set +a
curl --fail --user "$OPENCODE_SERVER_USERNAME:$OPENCODE_SERVER_PASSWORD" \
  http://127.0.0.1:37711/global/health
curl --fail http://127.0.0.1:37710/health
```

Bridge 健康响应包含固定模型、活动状态、等待数量和上游状态：

```json
{
  "status": "ok",
  "model": "openai/gpt-5.6-luna-fast",
  "active": false,
  "queued": 0,
  "upstream": true
}
```

未携带 Bridge Token 的推理请求应返回 `401 Unauthorized`。

## 12. HTTP 错误

| 状态 | 场景 |
|---|---|
| `400` | 请求体不是有效 JSON，或 `messages` 缺失、为空 |
| `401` | Bridge Token 缺失或不匹配 |
| `404` | 方法或路径不支持 |
| `413` | 请求体超过 `2 MiB` |
| `429` | 等待队列达到上限 |
| `500` | OpenCode Session 创建、推理或响应解析失败 |
| `503` | OpenCode Server 不健康或不可用 |
| `504` | OpenCode 推理超时 |

## 13. 已知约束

- 同一台机器只能有一个进程监听每个固定端口。
- 当前响应中的 Token Usage 固定为 `0`。
- Bridge 忽略请求中的 `model`、`stream`、采样参数和工具字段，只读取文本 Message 内容。
- POST 请求接受以 `/chat/completions` 结尾的路径，标准路径为 `/v1/chat/completions`。
- Session 删除是尽力清理，失败时可能残留内部 Session。
- 当前不支持自定义 `CLAUDE_MEM_DATA_DIR`。
- 专用配置只显式禁用已确认的三个 MCP；其他全局 MCP 是否合并加载取决于 OpenCode 配置合并行为，待对应 OpenCode 版本重新确认。

## 14. 回滚

推荐执行：

```bash
./uninstall.sh
```

卸载脚本会停止当前三个服务，恢复安装前的 unit、Agent、Bridge 文件、受管配置字段以及各服务原来的启用和活动状态。它不会删除 SQLite、Chroma、日志或官方 `claude-mem` 插件。
