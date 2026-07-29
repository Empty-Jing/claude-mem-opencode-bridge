import { createServer } from "node:http"
import { timingSafeEqual } from "node:crypto"
import { mkdirSync, readFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

const HOST = process.env.CLAUDE_MEM_BRIDGE_HOST || "127.0.0.1"
const PORT = Number.parseInt(process.env.CLAUDE_MEM_BRIDGE_PORT || "37710", 10)
const OPENCODE_URL = process.env.CLAUDE_MEM_OPENCODE_URL || "http://127.0.0.1:37711"
const OPENCODE_USERNAME = process.env.OPENCODE_SERVER_USERNAME || "opencode"
const OPENCODE_PASSWORD = process.env.OPENCODE_SERVER_PASSWORD || ""
const MODEL = { providerID: "openai", modelID: "gpt-5.6-luna-fast" }
const AGENT = "claude-mem-compressor"
const SETTINGS_PATH = join(homedir(), ".claude-mem", "settings.json")
const WORKDIR = join(homedir(), ".claude-mem", "opencode-bridge-workdir")
const MAX_BODY_BYTES = 2 * 1024 * 1024
const REQUEST_TIMEOUT_MS = 120_000
const STARTUP_TIMEOUT_MS = 30_000
const MAX_QUEUED_REQUESTS = 8

if (!OPENCODE_PASSWORD) {
  throw new Error("OPENCODE_SERVER_PASSWORD is required")
}

class RequestError extends Error {
  constructor(status, message) {
    super(message)
    this.status = status
  }
}

function bridgeToken() {
  try {
    const settings = JSON.parse(readFileSync(SETTINGS_PATH, "utf8"))
    return settings.CLAUDE_MEM_OPENROUTER_API_KEY || ""
  } catch {
    return ""
  }
}

function tokenMatches(received, expected) {
  const receivedBuffer = Buffer.from(received)
  const expectedBuffer = Buffer.from(`Bearer ${expected}`)
  return receivedBuffer.length === expectedBuffer.length &&
    timingSafeEqual(receivedBuffer, expectedBuffer)
}

function send(response, status, body, headers = {}) {
  const data = JSON.stringify(body)
  response.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(data),
    "Cache-Control": "no-store",
    Connection: "close",
    ...headers,
  })
  response.end(data)
}

function messageText(content) {
  if (typeof content === "string") return content
  if (!Array.isArray(content)) return ""
  return content
    .filter((part) => part?.type === "text" && typeof part.text === "string")
    .map((part) => part.text)
    .join("\n")
}

function buildPrompt(messages) {
  const transcript = messages.map((message) => ({
    role: message?.role,
    content: messageText(message?.content),
  }))
  return [
    "Process this conversation as a memory-compression model.",
    "Follow the final user instruction using the preceding messages as context.",
    "Return only the requested structured response, without Markdown fences or commentary.",
    JSON.stringify(transcript),
  ].join("\n\n")
}

async function readBody(request) {
  const chunks = []
  let size = 0
  for await (const chunk of request) {
    size += chunk.length
    if (size > MAX_BODY_BYTES) throw new RequestError(413, "request body exceeds 2 MiB")
    chunks.push(chunk)
  }
  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"))
  } catch {
    throw new RequestError(400, "request body must be valid JSON")
  }
}

async function opencodeRequest(path, options = {}, signal) {
  const response = await fetch(`${OPENCODE_URL}${path}`, {
    ...options,
    headers: {
      Authorization: `Basic ${Buffer.from(`${OPENCODE_USERNAME}:${OPENCODE_PASSWORD}`).toString("base64")}`,
      "Content-Type": "application/json",
      ...options.headers,
    },
    signal,
  })
  const text = await response.text()
  let body
  try {
    body = text ? JSON.parse(text) : undefined
  } catch {
    body = text
  }
  if (!response.ok) {
    throw new Error(`OpenCode HTTP ${response.status}: ${JSON.stringify(body)}`)
  }
  return body
}

async function upstreamHealthy() {
  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), 1_000)
  try {
    const health = await opencodeRequest("/global/health", {}, controller.signal)
    return health?.healthy === true
  } catch {
    return false
  } finally {
    clearTimeout(timeout)
  }
}

async function waitForUpstream() {
  const deadline = Date.now() + STARTUP_TIMEOUT_MS
  while (Date.now() < deadline) {
    if (await upstreamHealthy()) return
    await new Promise((resolve) => setTimeout(resolve, 500))
  }
  throw new Error(`OpenCode server did not become healthy at ${OPENCODE_URL}`)
}

function assistantResponse(result) {
  const payload = result?.data || result
  const content = (payload?.parts || [])
    .filter((part) => part?.type === "text" && typeof part.text === "string")
    .map((part) => part.text)
    .join("\n")
    .trim()
  return {
    content,
    finishedNormally: payload?.info?.role === "assistant" &&
      payload.info.finish === "stop" &&
      !payload.info.error,
  }
}

function assistantResponseFromMessages(messages) {
  if (!Array.isArray(messages)) return { content: "", finishedNormally: false }
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    const message = messages[index]
    if (message?.info?.role !== "assistant") continue
    return assistantResponse(message)
  }
  return { content: "", finishedNormally: false }
}

mkdirSync(WORKDIR, { recursive: true, mode: 0o700 })
let active = false
let queued = 0
let queueTail = Promise.resolve()

async function acquireTurn() {
  if (queued >= MAX_QUEUED_REQUESTS) return null
  queued += 1
  let release
  const turn = new Promise((resolve) => {
    release = resolve
  })
  const previous = queueTail
  queueTail = queueTail.then(() => turn)
  await previous
  queued -= 1
  active = true
  return () => {
    active = false
    release()
  }
}

const server = createServer(async (request, response) => {
  if (request.method === "GET" && request.url === "/health") {
    const upstream = await upstreamHealthy()
    send(response, upstream ? 200 : 503, {
      status: upstream ? "ok" : "degraded",
      model: `${MODEL.providerID}/${MODEL.modelID}`,
      active,
      queued,
      upstream,
    })
    return
  }

  if (request.method !== "POST" || !request.url?.endsWith("/chat/completions")) {
    send(response, 404, { error: { message: "not found" } })
    return
  }

  const token = bridgeToken()
  if (!token || !tokenMatches(request.headers.authorization || "", token)) {
    send(response, 401, { error: { message: "unauthorized" } })
    return
  }

  const releaseTurn = await acquireTurn()
  if (!releaseTurn) {
    send(
      response,
      429,
      { error: { message: "bridge is busy" } },
      { "Retry-After": "5" },
    )
    return
  }

  let sessionID
  const controller = new AbortController()
  const timeout = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS)
  const directory = encodeURIComponent(WORKDIR)

  try {
    const payload = await readBody(request)
    if (!Array.isArray(payload.messages) || payload.messages.length === 0) {
      send(response, 400, { error: { message: "messages must be a non-empty array" } })
      return
    }

    if (!(await upstreamHealthy())) {
      send(response, 503, { error: { message: "OpenCode server is unavailable" } })
      return
    }

    const created = await opencodeRequest(
      `/session?directory=${directory}`,
      {
        method: "POST",
        body: JSON.stringify({ title: "[claude-mem-internal] compression" }),
      },
      controller.signal,
    )
    if (!created?.id) throw new Error("OpenCode did not return a session id")
    sessionID = created.id

    const result = await opencodeRequest(
      `/session/${encodeURIComponent(sessionID)}/message?directory=${directory}`,
      {
        method: "POST",
        body: JSON.stringify({
          model: MODEL,
          agent: AGENT,
          tools: {
            apply_patch: false,
            bash: false,
            edit: false,
            glob: false,
            grep: false,
            question: false,
            read: false,
            skill: false,
            task: false,
            todowrite: false,
            webfetch: false,
            write: false,
          },
          parts: [{ type: "text", text: buildPrompt(payload.messages) }],
        }),
      },
      controller.signal,
    )

    let completion = assistantResponse(result)
    if (!completion.content && !completion.finishedNormally) {
      const messages = await opencodeRequest(
        `/session/${encodeURIComponent(sessionID)}/message?directory=${directory}`,
        {},
        controller.signal,
      )
      completion = assistantResponseFromMessages(messages)
    }
    if (!completion.content && !completion.finishedNormally) {
      throw new Error("OpenCode returned an incomplete empty response")
    }

    send(response, 200, {
      id: `chatcmpl-opencode-${Date.now()}`,
      object: "chat.completion",
      created: Math.floor(Date.now() / 1000),
      model: MODEL.modelID,
      choices: [{
        index: 0,
        message: { role: "assistant", content: completion.content },
        finish_reason: "stop",
      }],
      usage: { prompt_tokens: 0, completion_tokens: 0, total_tokens: 0 },
    })
  } catch (error) {
    const timedOut = controller.signal.aborted
    const message = timedOut ? "OpenCode inference timed out" : String(error?.message || error)
    const status = timedOut ? 504 : error instanceof RequestError ? error.status : 500
    console.error(`[claude-mem-opencode-bridge] ${message}`)
    if (!response.headersSent) {
      send(response, status, { error: { message } })
    }
  } finally {
    clearTimeout(timeout)
    if (sessionID) {
      await opencodeRequest(
        `/session/${encodeURIComponent(sessionID)}?directory=${directory}`,
        { method: "DELETE" },
      ).catch((error) => {
        console.error(`[claude-mem-opencode-bridge] session cleanup failed: ${error.message}`)
      })
    }
    releaseTurn()
  }
})

server.on("clientError", (_error, socket) => {
  socket.end("HTTP/1.1 400 Bad Request\r\n\r\n")
})

await waitForUpstream()
server.listen(PORT, HOST, () => {
  console.log(`[claude-mem-opencode-bridge] listening on http://${HOST}:${PORT}`)
})

function shutdown() {
  server.close(() => process.exit(0))
}

process.on("SIGINT", shutdown)
process.on("SIGTERM", shutdown)
