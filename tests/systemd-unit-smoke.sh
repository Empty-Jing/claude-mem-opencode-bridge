#!/usr/bin/env bash

set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT

RUNTIME_HOME="$TEST_ROOT/home"
BUN_PATH="$RUNTIME_HOME/.bun/bin/bun"
OPENCODE_PATH="$RUNTIME_HOME/.opencode/bin/opencode"
WORKER_PATH="$RUNTIME_HOME/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs"
RUNTIME_DIR="$RUNTIME_HOME/.local/lib/claude-mem-opencode-bridge"
WORKDIR="$RUNTIME_HOME/.claude-mem/opencode-bridge-workdir"
ENV_PATH="$RUNTIME_HOME/.claude-mem/opencode-server.env"
UNIT_DIR="$TEST_ROOT/units"

install -D -m 0755 /bin/true "$BUN_PATH"
install -D -m 0755 /bin/true "$OPENCODE_PATH"
mkdir -p -- "$(dirname -- "$WORKER_PATH")" "$RUNTIME_DIR" "$WORKDIR" "$UNIT_DIR"
: >"$WORKER_PATH"
: >"$RUNTIME_DIR/bridge.mjs"
: >"$RUNTIME_DIR/opencode.json"
: >"$ENV_PATH"

RUNTIME_HOME="$RUNTIME_HOME" REPO_DIR="$REPO_DIR" UNIT_DIR="$UNIT_DIR" node <<'NODE'
const fs = require("node:fs")
const path = require("node:path")
for (const name of [
  "claude-mem-worker.service",
  "claude-mem-opencode.service",
  "claude-mem-opencode-bridge.service",
]) {
  const template = fs.readFileSync(path.join(process.env.REPO_DIR, "config", name), "utf8")
  const rendered = template
    .replaceAll("%h", process.env.RUNTIME_HOME)
    .replaceAll("/usr/local/bin/node", "/bin/true")
  fs.writeFileSync(path.join(process.env.UNIT_DIR, name), rendered)
}
NODE

systemd-analyze verify "$UNIT_DIR"/*.service
printf 'systemd unit smoke test passed\n'
