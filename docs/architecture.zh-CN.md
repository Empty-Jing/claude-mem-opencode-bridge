# claude-mem OpenCode Bridge 架构说明

## 1. 文档目的

本文说明如何让 `claude-mem 13.12.0` 通过本地 OpenAI Chat Completions 最小兼容接口调用 OpenCode 中的 `openai/gpt-5.3-codex-spark`，并复用 OpenCode 已有的 ChatGPT OAuth 登录状态完成记忆压缩。该接口只覆盖 `claude-mem` 当前需要的非流式文本请求，不是通用 OpenAI API 实现。

方案不读取、不复制、不修改 OpenCode 的 OAuth 凭据文件。模型鉴权、Token 刷新和实际推理请求均由 OpenCode 自身处理。

## 2. 背景与目标

### 2.1 背景

`claude-mem` Worker 支持通过 OpenRouter 风格的 OpenAI 兼容接口调用压缩模型，但目标模型 `gpt-5.3-codex-spark` 由 OpenCode Provider 提供，并依赖 OpenCode 已登录的 OAuth 会话。

因此需要在两者之间增加一个仅监听本机回环地址的协议桥：

- 对 `claude-mem` 暴露 `/v1/chat/completions`。
- 在桥内部通过 OpenCode Plugin SDK 创建临时 Session。
- 使用隐藏的纯文本 Agent 调用 `openai/gpt-5.3-codex-spark`。
- 将 OpenCode 返回值转换为 OpenAI Chat Completions 响应。
- 推理结束后删除内部 Session。

### 2.2 目标

- 固定使用 `openai/gpt-5.3-codex-spark` 生成记忆。
- 复用 OpenCode OAuth，不向桥暴露 OAuth 凭据。
- 保持 `claude-mem` 原有 Worker、SQLite 和 Chroma 存储链路。
- 避免内部压缩 Session 被 `claude-mem` 再次捕获而形成递归。
- 兼容 OpenCode 对插件导出函数的加载要求。
- 提供本机鉴权、请求限流、超时和错误日志。

## 3. 总体架构

```mermaid
flowchart LR
    U[OpenCode 用户会话] -->|事件和工具调用| P[claude-mem OpenCode Plugin]
    P -->|Session Init / Observation / Summary| W[claude-mem Worker<br/>127.0.0.1:37700]
    W -->|OpenAI Compatible Request<br/>Bearer Bridge Token| B[OpenCode Bridge Plugin<br/>127.0.0.1:37710]
    B -->|Create Temporary Session| O[OpenCode Session API]
    O -->|Hidden Agent| A[claude-mem-compressor]
    A -->|OAuth Provider Inference| M[openai/gpt-5.3-codex-spark]
    M --> A
    A --> O
    O --> B
    B -->|Chat Completions Response| W
    W --> D[(SQLite<br/>claude-mem.db)]
    W --> C[(Chroma Vector Store)]
    B -->|Delete Temporary Session| O
```

## 4. 组件说明

### 4.1 claude-mem OpenCode Plugin

文件：`~/.config/opencode/plugins/claude-mem.js`

职责：

- 只向 OpenCode 导出一个 `default` 插件函数。
- 从 `~/.config/opencode/claude-mem-vendor.js` 加载官方 `claude-mem` Bundle。
- 当 OpenCode Session 的工作目录为内部桥目录时返回空 Hook，阻止递归采集。
- 其他普通项目继续调用官方 `ClaudeMemPlugin`。

兼容包装器用于解决以下问题：

- `claude-mem 13.12.0` 官方 Bundle 可能包含 `REAL_OPENCODE_EVENT_TYPES`、`REGISTERED_OPENCODE_HOOKS`、`parseSearchResponse` 等非插件导出。
- OpenCode 会把模块导出作为 Plugin 函数加载，非函数导出会触发 `Plugin export is not a function`。
- 包装器只导出 `default` 函数，因此 OpenCode 不会处理官方 Bundle 的其他命名导出。

### 4.2 OpenCode Bridge Plugin

文件：`~/.config/opencode/plugins/claude-mem-opencode-bridge.js`

职责：

- 监听 `127.0.0.1:37710`。
- 提供 `GET /health`。
- 提供 `POST /v1/chat/completions`。
- 从 `~/.claude-mem/settings.json` 动态读取 Bridge Token。
- 将 OpenAI Messages 转换为内部文本 Prompt。
- 通过 OpenCode SDK 创建临时 Session 并调用目标 Agent。
- 将结果转换为 OpenAI Chat Completions 响应。
- 无论请求成功或失败，最终都尝试删除内部 Session；删除失败不会覆盖原请求结果。

固定参数：

| 参数 | 值 |
|---|---|
| 监听地址 | `127.0.0.1` |
| 监听端口 | `37710` |
| Provider | `openai` |
| Model | `gpt-5.3-codex-spark` |
| Agent | `claude-mem-compressor` |
| 最大请求体 | `2 MiB` |
| 推理处理超时 | `120000 ms`，从请求取得队列执行权后开始计时 |
| 最大排队请求数 | `8` |

### 4.3 压缩 Agent

文件：`~/.config/opencode/agent/claude-mem-compressor.md`

职责：

- 固定模型为 `openai/gpt-5.3-codex-spark`。
- 作为隐藏 Subagent，只执行文本压缩。
- Agent 文件通过通配权限默认禁止全部工具；桥在每次 Prompt 中进一步禁用已知工具，为旧版 OpenCode 提供第二层兼容防护。
- 只根据 Prompt 中提供的对话生成结构化内容。

### 4.4 claude-mem Worker

服务：`claude-mem-worker.service`

职责：

- 监听 `127.0.0.1:37700`。
- 接收 OpenCode Plugin 上报的 Session、Observation 和 Summary 事件。
- 通过配置的 OpenRouter 兼容 Base URL 调用本地桥。
- 将 Observation 和 Session Summary 写入 SQLite。
- 将检索数据同步到 Chroma。

### 4.5 存储

| 存储 | 默认路径 | 用途 |
|---|---|---|
| SQLite | `~/.claude-mem/claude-mem.db` | Session、Observation、Summary、队列状态 |
| Chroma | `~/.claude-mem/chroma` | 向量检索 |
| Worker 日志 | `~/.claude-mem/logs/` | Worker、Provider、存储和错误日志 |
| OpenCode 日志 | `~/.local/share/opencode/log/opencode.log` | 插件加载和桥错误日志 |

## 5. 完整逻辑流程

```mermaid
sequenceDiagram
    autonumber
    participant User as 用户
    participant OC as OpenCode
    participant CMP as claude-mem Plugin
    participant Worker as claude-mem Worker :37700
    participant Bridge as OpenCode Bridge :37710
    participant Session as OpenCode Session API
    participant Agent as claude-mem-compressor
    participant Model as gpt-5.3-codex-spark
    participant DB as SQLite / Chroma

    User->>OC: 进行正常对话和工具调用
    OC->>CMP: 触发 Session / Tool Hooks
    CMP->>Worker: 上报 Prompt、Observation、Summary 事件
    Worker->>Worker: 将事件加入处理队列
    Worker->>Bridge: POST /v1/chat/completions
    Bridge->>Bridge: 校验 Bearer Token
    Bridge->>Bridge: 检查队列容量并串行排队
    Bridge->>Bridge: 校验请求体和 Messages
    Bridge->>Session: 创建内部临时 Session
    Note over CMP,Session: Session 工作目录为 opencode-bridge-workdir，包装器返回空 Hook，不采集该 Session
    Bridge->>Session: Prompt 指定 Model、Agent 和禁用工具
    Session->>Agent: 执行纯文本压缩任务
    Agent->>Model: 由 OpenCode Provider 使用 OAuth 发起推理
    Model-->>Agent: 返回结构化记忆内容
    Agent-->>Session: 返回文本结果
    Session-->>Bridge: 返回 Prompt Result
    Bridge-->>Worker: 返回 OpenAI Chat Completions JSON
    Note over Worker,Session: 响应返回后，Worker 持久化与 Bridge 清理分别执行
    Bridge->>Session: 尝试删除内部临时 Session
    Worker->>DB: 写入 Observation / Summary 并同步向量
    Worker-->>CMP: 更新处理状态
```

## 6. 请求处理流程

```mermaid
flowchart TD
    S[收到 HTTP 请求] --> H{GET /health?}
    H -->|是| HR[返回状态、模型、busy、queued]
    H -->|否| C{POST 且路径以 /chat/completions 结尾?}
    C -->|否| N[返回 404]
    C -->|是| T{Bearer Token 正确?}
    T -->|否| A[返回 401]
    T -->|是| Q{排队请求少于 8?}
    Q -->|否| R[返回 429]
    Q -->|是| B[读取请求体]
    B --> V{请求体不超过 2 MiB<br/>且 Messages 非空?}
    V -->|Messages 为空| E4[返回 400]
    V -->|空请求体或 JSON 非法| E7[返回 400]
    V -->|请求体超限| E8[返回 413]
    V -->|是| CS[创建 OpenCode 内部 Session]
    CS --> P[调用压缩 Agent]
    P --> TO{120 秒内完成?}
    TO -->|否| E5[记录日志并返回 504]
    TO -->|是| RT{返回文本非空?}
    RT -->|否| E6[记录日志并返回 500]
    RT -->|是| OK[转换为 Chat Completions 响应并返回 200]
    E4 --> D[如已创建则尝试删除内部 Session并释放队列]
    E7 --> D
    E8 --> D
    E5 --> D
    E6 --> D
    OK --> D
```

## 7. 递归隔离逻辑

桥调用 OpenCode 推理时会创建新的 OpenCode Session。如果官方 `claude-mem` Plugin 对这个内部 Session 继续上报事件，则 Worker 会再次调用桥，形成以下递归：

```text
Worker -> Bridge -> OpenCode Internal Session -> claude-mem Plugin
       -> Worker -> Bridge -> OpenCode Internal Session -> ...
```

本方案使用双层隔离：

1. 桥创建 Session 时固定使用 `~/.claude-mem/opencode-bridge-workdir`。
2. `claude-mem.js` 包装器检测 `input.directory`，命中该目录时直接返回 `{}`。
3. `CLAUDE_MEM_EXCLUDED_PROJECTS` 同时配置该目录及其子路径，作为 Worker 侧补充约束。

包装器隔离是主要防线，`CLAUDE_MEM_EXCLUDED_PROJECTS` 是补充防线。

## 8. 并发与生命周期

### 8.1 进程级单例

桥通过 `Symbol.for("claude-mem.opencode-bridge")` 在 `globalThis` 保存 Server 实例。同一 OpenCode 进程重复加载插件时，后续加载直接返回空 Hook，避免重复监听 `37710`。

### 8.2 有界串行队列

- 同一时间只执行一个 OpenCode 压缩请求。
- 最多允许 8 个请求处于等待状态。
- 超出容量立即返回 `429 bridge is busy`。
- 串行化可以避免多个内部 Session 同时竞争 OpenCode Provider 和 OAuth 推理资源。

### 8.3 Session 清理

内部 Session ID 创建成功后，无论推理成功、失败还是超时，都在 `finally` 中调用 `client.session.delete()` 尝试删除。删除异常会被忽略，因此该逻辑是尽力清理，不是绝对无残留保证；应通过数据库检查监控残留 Session。

## 9. 安全设计

- 仅监听 `127.0.0.1`，不向局域网或公网暴露。
- `/v1/chat/completions` 必须携带与设置文件一致的 Bearer Token。
- Bridge Token 从 `~/.claude-mem/settings.json` 读取，不写入源码。
- `settings.json` 权限应设置为 `600`。
- 桥不读取 `~/.local/share/opencode/auth.json`。
- OAuth Token 和刷新流程均保留在 OpenCode Provider 内部。
- 压缩 Agent 通过通配权限默认禁止全部工具；桥的 `session.prompt()` 请求再显式禁用已知工具，完整边界由两层配置共同形成。
- HTTP 响应设置 `Cache-Control: no-store`。
- 请求体限制为 `2 MiB`，防止无界内存占用。

## 10. 配置说明

`~/.claude-mem/settings.json` 的关键配置如下。实际 Token 必须使用随机值，不能使用示例文本。

```json
{
  "CLAUDE_MEM_RUNTIME": "worker",
  "CLAUDE_MEM_PROVIDER": "openrouter",
  "CLAUDE_MEM_OPENROUTER_API_KEY": "<BRIDGE_TOKEN>",
  "CLAUDE_MEM_OPENROUTER_MODEL": "gpt-5.3-codex-spark",
  "CLAUDE_MEM_OPENROUTER_BASE_URL": "http://127.0.0.1:37710/v1",
  "CLAUDE_MEM_OPENROUTER_APP_NAME": "claude-mem-opencode-bridge",
  "CLAUDE_MEM_EXCLUDED_PROJECTS": "/home/<USER>/.claude-mem/opencode-bridge-workdir,/home/<USER>/.claude-mem/opencode-bridge-workdir/**"
}
```

## 11. 部署文件

| 交付文件 | 目标位置 |
|---|---|
| `src/claude-mem-opencode-bridge.js` | `~/.config/opencode/plugins/claude-mem-opencode-bridge.js` |
| `src/claude-mem.js` | `~/.config/opencode/plugins/claude-mem.js` |
| `src/claude-mem-compressor.md` | `~/.config/opencode/agent/claude-mem-compressor.md` |
| `config/settings.example.json` | 参考后更新 `~/.claude-mem/settings.json` |
| `config/claude-mem-worker.service` | `~/.config/systemd/user/claude-mem-worker.service` |
| `install.sh` | 推荐的自动安装、备份和服务部署入口 |
| `uninstall.sh` | 按字段恢复配置和原始受管文件 |

官方 Bundle 需要保存在：

```text
~/.config/opencode/claude-mem-vendor.js
```

该 Bundle 是 `claude-mem 13.12.0` 的生成文件，不属于本方案手工修改源码，因此未复制到交付目录。

Bundle 来源取决于 `claude-mem` 安装器版本。部署时应先运行对应版本的 OpenCode 安装流程，再将安装器生成的官方 `plugins/claude-mem.js` 保存为上述 Vendor 路径，最后用本方案的包装器覆盖 `plugins/claude-mem.js`。保存后应检查 Vendor 文件包含官方 `ClaudeMemPlugin` 默认导出，并记录文件哈希用于后续升级核对。

## 12. 启动顺序

推荐先执行 `./install.sh --dry-run` 核对路径，再执行 `./install.sh` 自动完成第 2 至第 6 步。以下顺序保留为手工安装参考：

1. 安装 `claude-mem 13.12.0` 和 Worker 运行依赖。
2. 保存官方 Bundle 为 `~/.config/opencode/claude-mem-vendor.js`。
3. 部署桥插件、兼容包装器和压缩 Agent。
4. 手工配置时，将 `settings.example.json` 中的 `<USER>` 替换为实际 Linux 用户名；systemd 样例使用 `%h` 表示当前用户主目录。
5. 更新 `~/.claude-mem/settings.json` 并设置权限为 `600`。
6. 将 systemd 服务样例部署到用户服务目录，执行 `systemctl --user daemon-reload`，然后启用并启动 `claude-mem-worker.service`。
7. 完全退出并重新启动 OpenCode，使插件和 Agent 生效。
8. 检查 Worker 和桥健康状态。

## 13. 验证方法

### 13.1 Worker 健康检查

```bash
curl http://127.0.0.1:37700/health
```

预期：

```json
{"status":"ok","activeSessions":0}
```

### 13.2 桥健康检查

```bash
curl http://127.0.0.1:37710/health
```

预期：

```json
{
  "status": "ok",
  "model": "openai/gpt-5.3-codex-spark",
  "busy": false,
  "queued": 0
}
```

### 13.3 插件导出检查

```bash
node -e 'import("file://" + process.env.HOME + "/.config/opencode/plugins/claude-mem.js").then(m => console.log(Object.fromEntries(Object.entries(m).map(([k,v]) => [k, typeof v]))))'
```

预期：

```text
{ default: 'function' }
```

### 13.4 未授权请求检查

```bash
curl -i \
  -H 'Content-Type: application/json' \
  -d '{"messages":[{"role":"user","content":"test"}]}' \
  http://127.0.0.1:37710/v1/chat/completions
```

预期 HTTP 状态：`401 Unauthorized`。

### 13.5 递归检查

检查 OpenCode 数据库中是否残留内部 Session：

```sql
SELECT COUNT(*)
FROM session
WHERE directory = '/home/<USER>/.claude-mem/opencode-bridge-workdir'
   OR title LIKE '[claude-mem-internal]%';
```

预期结果为 `0`。

检查 `claude-mem.db`：

```sql
SELECT COUNT(*) FROM pending_messages;
```

空闲状态下预期结果为 `0`。

## 14. 错误处理

| HTTP 状态 | 场景 |
|---|---|
| `400` | `messages` 缺失或为空 |
| `401` | Bridge Token 缺失或不匹配 |
| `404` | 请求方法或路径不支持 |
| `429` | 等待队列达到上限 |
| `400` | `messages` 缺失或为空、请求体为空或 JSON 非法 |
| `413` | 请求体超过 `2 MiB` |
| `500` | OpenCode Session 创建、推理或响应解析失败 |
| `504` | 取得队列执行权后，OpenCode 处理超过 120 秒且当前操作可响应取消 |

桥错误通过 `client.app.log()` 写入 OpenCode 日志，Service 名称为 `claude-mem-opencode-bridge`。

当前实现的超时不是完整端到端请求超时：排队等待时间不计入 120 秒；`readBody()` 也不会因为 `AbortSignal` 自动中断，因此慢速且不结束的请求体可能占用执行槽超过 120 秒。该接口仅监听本机回环地址并由受信任的 Worker 使用，但运维监控仍应关注 `busy`、`queued` 和进程日志。

## 15. 已知约束

- OpenCode 插件和 Agent 不支持热加载，修改后必须完全重启 OpenCode。
- 同一台机器上只能有一个进程监听 `127.0.0.1:37710`。
- 重新执行 `claude-mem` OpenCode 安装命令可能覆盖 `plugins/claude-mem.js` 包装器。
- 升级 `claude-mem` 后需要重新核对官方 Bundle 的导出和 Hook 行为。
- Bridge Token 仅用于本机桥鉴权，不是 OpenRouter Key，也不是 OpenCode OAuth Token。
- 当前响应中的 Token Usage 固定返回 `0`，仅用于满足 OpenAI 兼容响应结构。
- 当前不支持自定义 `CLAUDE_MEM_DATA_DIR`，桥接器固定使用 `~/.claude-mem`。
- 该桥忽略请求中的 `model`、`stream`、采样参数和工具调用字段，只读取字符串内容或 `type: "text"` 的 Content Part，并始终使用固定模型。
- POST 请求只接受精确路径 `/v1/chat/completions`。
- `client.session.delete()` 采用尽力清理，删除失败可能留下内部 Session，需要定期检查。
- 飞书导入 Markdown 后，`mermaid` 围栏可能显示为代码块而不是图形；如需图形展示，应在飞书中使用 Mermaid/流程图插件重新渲染。

## 16. 回滚方法

1. 停止并禁用 `claude-mem-worker.service`。
2. 删除或移走 `claude-mem-opencode-bridge.js`。
3. 将 `claude-mem.js` 恢复为官方 Bundle。
4. 恢复原 `~/.claude-mem/settings.json` Provider 配置。
5. 完全退出并重新启动 OpenCode。

回滚不会删除 `~/.claude-mem/claude-mem.db` 或 Chroma 数据。如需清除历史记忆，必须单独执行数据清理流程。

## 17. 当前验证结论

本方案已验证以下项目：

- 桥健康检查正常。
- Worker 健康检查正常。
- 实际 OAuth 推理可返回预期文本。
- 目标模型为 `openai/gpt-5.3-codex-spark`。
- 未授权请求返回 `401`。
- 并发请求由有界队列串行处理。
- Observation 和 Session Summary 可写入 SQLite。
- 最新记忆记录的 `generated_by_model` 为 `gpt-5.3-codex-spark`。
- 内部 Session 无残留。
- `pending_messages` 在空闲状态下为 `0`。
- 重启后未再出现 `Plugin export is not a function`。

本轮验证环境使用 OpenCode `1.18.3.jing`。官方 OpenCode 版本兼容性仍需在干净环境中单独验证。
