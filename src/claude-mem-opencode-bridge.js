import { createServer } from "node:http"
import { timingSafeEqual } from "node:crypto"
import { mkdirSync, readFileSync } from "node:fs"
import { homedir } from "node:os"
import { join } from "node:path"

const HOST = "127.0.0.1"
const PORT = 37710
const MODEL = { providerID: "openai", modelID: "gpt-5.3-codex-spark" }
const AGENT = "claude-mem-compressor"
const SETTINGS_PATH = join(homedir(), ".claude-mem", "settings.json")
const WORKDIR = join(homedir(), ".claude-mem", "opencode-bridge-workdir")
const MAX_BODY_BYTES = 2 * 1024 * 1024
const REQUEST_TIMEOUT_MS = 120_000
const MAX_QUEUED_REQUESTS = 8
const BRIDGE_STATE = Symbol.for("claude-mem.opencode-bridge")

class HttpError extends Error {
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

function send(response, status, body) {
  const data = JSON.stringify(body)
  response.writeHead(status, {
    "Content-Type": "application/json; charset=utf-8",
    "Content-Length": Buffer.byteLength(data),
    "Cache-Control": "no-store",
    Connection: "close",
  })
  response.end(data)
}

function authorized(header, token) {
  if (!token || typeof header !== "string") return false
  const expected = Buffer.from(`Bearer ${token}`)
  const actual = Buffer.from(header)
  return actual.length === expected.length && timingSafeEqual(actual, expected)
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
  const contentLength = Number(request.headers["content-length"])
  if (Number.isFinite(contentLength) && contentLength > MAX_BODY_BYTES) {
    throw new HttpError(413, "request body exceeds 2 MiB")
  }

  const chunks = []
  let size = 0
  for await (const chunk of request) {
    size += chunk.length
    if (size > MAX_BODY_BYTES) throw new HttpError(413, "request body exceeds 2 MiB")
    chunks.push(chunk)
  }

  if (size === 0) throw new HttpError(400, "request body must not be empty")
  try {
    return JSON.parse(Buffer.concat(chunks).toString("utf8"))
  } catch {
    throw new HttpError(400, "request body must be valid JSON")
  }
}

function responseText(result) {
  return (result?.data?.parts || [])
    .filter((part) => part?.type === "text" && typeof part.text === "string")
    .map((part) => part.text)
    .join("\n")
    .trim()
}

export default async ({ client }) => {
  if (globalThis[BRIDGE_STATE]) return {}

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
    const pathname = (request.url || "/").split("?", 1)[0]

    if (request.method === "GET" && pathname === "/health") {
      send(response, 200, {
        status: "ok",
        model: `${MODEL.providerID}/${MODEL.modelID}`,
        busy: active,
        queued,
      })
      return
    }

    if (request.method !== "POST" || pathname !== "/v1/chat/completions") {
      send(response, 404, { error: { message: "not found" } })
      return
    }

    const token = bridgeToken()
    if (!authorized(request.headers.authorization, token)) {
      send(response, 401, { error: { message: "unauthorized" } })
      return
    }
    const releaseTurn = await acquireTurn()
    if (!releaseTurn) {
      send(response, 429, { error: { message: "bridge is busy" } })
      return
    }

    let sessionID
    const controller = new AbortController()
    const timeout = setTimeout(() => controller.abort(), REQUEST_TIMEOUT_MS)

    try {
      const payload = await readBody(request)
      if (!Array.isArray(payload.messages) || payload.messages.length === 0) {
        send(response, 400, { error: { message: "messages must be a non-empty array" } })
        return
      }

      const created = await client.session.create({
        query: { directory: WORKDIR },
        body: { title: "[claude-mem-internal] compression" },
        signal: controller.signal,
      })
      if (created.error || !created.data?.id) {
        throw new Error(`failed to create OpenCode session: ${JSON.stringify(created.error || {})}`)
      }
      sessionID = created.data.id

      const result = await client.session.prompt({
        path: { id: sessionID },
        query: { directory: WORKDIR },
        body: {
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
        },
        signal: controller.signal,
      })
      if (result.error) throw new Error(`OpenCode inference failed: ${JSON.stringify(result.error)}`)

      const content = responseText(result)
      if (!content) throw new Error("OpenCode returned an empty response")

      send(response, 200, {
        id: `chatcmpl-opencode-${Date.now()}`,
        object: "chat.completion",
        created: Math.floor(Date.now() / 1000),
        model: MODEL.modelID,
        choices: [{ index: 0, message: { role: "assistant", content }, finish_reason: "stop" }],
        usage: { prompt_tokens: 0, completion_tokens: 0, total_tokens: 0 },
      })
    } catch (error) {
      const timedOut = controller.signal.aborted
      const message = timedOut ? "OpenCode inference timed out" : String(error?.message || error)
      const status = timedOut ? 504 : error instanceof HttpError ? error.status : 500
      await client.app.log({
        body: {
          service: "claude-mem-opencode-bridge",
          level: "error",
          message,
          extra: { sessionID: sessionID || "not-created" },
        },
      }).catch(() => {})
      send(response, status, {
        error: { message },
      })
    } finally {
      clearTimeout(timeout)
      if (sessionID) {
        await client.session.delete({
          path: { id: sessionID },
          query: { directory: WORKDIR },
        }).catch(() => {})
      }
      releaseTurn()
    }
  })

  await new Promise((resolve, reject) => {
    server.once("error", reject)
    server.listen(PORT, HOST, resolve)
  })
  server.unref()
  globalThis[BRIDGE_STATE] = server

  return {
    dispose: async () => {
      await new Promise((resolve) => server.close(resolve))
      delete globalThis[BRIDGE_STATE]
    },
  }
}
