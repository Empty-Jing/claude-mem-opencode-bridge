#!/usr/bin/env bash

set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT

RUNTIME_HOME="$TEST_ROOT/home"
BUN_PATH="$RUNTIME_HOME/.bun/bin/bun"
WORKER_PATH="$RUNTIME_HOME/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs"
UNIT_PATH="$TEST_ROOT/claude-mem-worker.service"

install -D -m 0755 /bin/true "$BUN_PATH"
mkdir -p -- "$(dirname -- "$WORKER_PATH")"
: >"$WORKER_PATH"

TEMPLATE_PATH="$REPO_DIR/config/claude-mem-worker.service" \
  UNIT_PATH="$UNIT_PATH" \
  RUNTIME_HOME="$RUNTIME_HOME" \
  node <<'NODE'
const fs = require("node:fs")
const template = fs.readFileSync(process.env.TEMPLATE_PATH, "utf8")
fs.writeFileSync(
  process.env.UNIT_PATH,
  template.replaceAll("%h", process.env.RUNTIME_HOME),
)
NODE

systemd-analyze verify "$UNIT_PATH"
printf 'systemd unit smoke test passed\n'
