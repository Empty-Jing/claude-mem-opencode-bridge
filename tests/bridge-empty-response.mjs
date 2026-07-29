import assert from "node:assert/strict"
import { createServer } from "node:http"
import { mkdtemp, mkdir, rm, writeFile } from "node:fs/promises"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { spawn } from "node:child_process"
import { fileURLToPath } from "node:url"

const repoDir = fileURLToPath(new URL("../", import.meta.url))
const testHome = await mkdtemp(join(tmpdir(), "claude-mem-bridge-test-"))
const bridgeToken = "ocb_test_bridge_token_12345678901234567890"
const serverPassword = "ocs_test_server_password"
let promptCount = 0
let latestAssistant = { info: { role: "assistant", finish: "stop" }, parts: [] }

function json(response, status, body) {
  const data = JSON.stringify(body)
  response.writeHead(status, {
    "Content-Type": "application/json",
    "Content-Length": Buffer.byteLength(data),
  })
  response.end(data)
}

const upstream = createServer((request, response) => {
  const expectedAuth = `Basic ${Buffer.from(`opencode:${serverPassword}`).toString("base64")}`
  if (request.headers.authorization !== expectedAuth) {
    json(response, 401, { error: "unauthorized" })
    return
  }

  if (request.method === "GET" && request.url === "/global/health") {
    json(response, 200, { healthy: true })
    return
  }
  if (request.method === "POST" && request.url?.startsWith("/session?")) {
    json(response, 200, { id: "session-test" })
    return
  }
  if (request.method === "POST" && request.url?.includes("/message?")) {
    promptCount += 1
    const text = promptCount === 2 ? "<observation>keep this</observation>" : ""
    latestAssistant = {
      info: { role: "assistant", finish: promptCount === 3 ? "length" : "stop" },
      parts: text ? [{ type: "text", text }] : [],
    }
    json(response, 200, latestAssistant)
    return
  }
  if (request.method === "GET" && request.url?.includes("/message?")) {
    json(response, 200, [latestAssistant])
    return
  }
  if (request.method === "DELETE" && request.url?.startsWith("/session/")) {
    json(response, 200, true)
    return
  }
  json(response, 404, { error: "not found" })
})

await new Promise((resolve) => upstream.listen(0, "127.0.0.1", resolve))
const upstreamPort = upstream.address().port

const portProbe = createServer()
await new Promise((resolve) => portProbe.listen(0, "127.0.0.1", resolve))
const bridgePort = portProbe.address().port
await new Promise((resolve) => portProbe.close(resolve))

await mkdir(join(testHome, ".claude-mem"), { recursive: true })
await writeFile(
  join(testHome, ".claude-mem", "settings.json"),
  `${JSON.stringify({ CLAUDE_MEM_OPENROUTER_API_KEY: bridgeToken })}\n`,
  { mode: 0o600 },
)

const bridge = spawn(process.execPath, [join(repoDir, "src", "bridge.mjs")], {
  env: {
    ...process.env,
    HOME: testHome,
    CLAUDE_MEM_BRIDGE_PORT: String(bridgePort),
    CLAUDE_MEM_OPENCODE_URL: `http://127.0.0.1:${upstreamPort}`,
    OPENCODE_SERVER_USERNAME: "opencode",
    OPENCODE_SERVER_PASSWORD: serverPassword,
  },
  stdio: ["ignore", "ignore", "pipe"],
})

let bridgeError = ""
bridge.stderr.on("data", (chunk) => {
  bridgeError += chunk.toString()
})

async function waitForBridge() {
  for (let attempt = 0; attempt < 50; attempt += 1) {
    if (bridge.exitCode !== null) throw new Error(`bridge exited early: ${bridgeError}`)
    try {
      const response = await fetch(`http://127.0.0.1:${bridgePort}/health`)
      if (response.ok) return
    } catch {
      // Wait for the child process to bind its port.
    }
    await new Promise((resolve) => setTimeout(resolve, 50))
  }
  throw new Error(`bridge did not become healthy: ${bridgeError}`)
}

async function completion() {
  const response = await fetch(`http://127.0.0.1:${bridgePort}/v1/chat/completions`, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${bridgeToken}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ messages: [{ role: "user", content: "test" }] }),
  })
  return { response, body: await response.json() }
}

try {
  await waitForBridge()

  const skipped = await completion()
  assert.equal(skipped.response.status, 200)
  assert.equal(skipped.body.choices[0].message.content, "")
  assert.equal(skipped.body.choices[0].finish_reason, "stop")

  const recorded = await completion()
  assert.equal(recorded.response.status, 200)
  assert.equal(recorded.body.choices[0].message.content, "<observation>keep this</observation>")
  assert.equal(recorded.body.choices[0].finish_reason, "stop")

  const incomplete = await completion()
  assert.equal(incomplete.response.status, 500)
  assert.match(incomplete.body.error.message, /incomplete empty response/)
} finally {
  if (bridge.exitCode === null) {
    const exited = new Promise((resolve) => bridge.once("exit", resolve))
    bridge.kill("SIGTERM")
    await exited
  }
  await new Promise((resolve) => upstream.close(resolve))
  await rm(testHome, { recursive: true, force: true })
}

console.log("bridge empty-response regression test passed")
