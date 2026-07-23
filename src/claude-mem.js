import { homedir } from "node:os"
import { join, resolve } from "node:path"

import ClaudeMemPlugin from "../claude-mem-vendor.js"

const BRIDGE_WORKDIR = resolve(
  join(homedir(), ".claude-mem", "opencode-bridge-workdir"),
)

export default async function ClaudeMemOpenCodePlugin(input, options) {
  if (resolve(input.directory) === BRIDGE_WORKDIR) {
    return {}
  }

  return ClaudeMemPlugin(input, options)
}
