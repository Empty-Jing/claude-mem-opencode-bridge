#!/usr/bin/env bash

set -euo pipefail

CLAUDE_MEM_VERSION="13.12.0"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
OPENCODE_CONFIG_DIR="${OPENCODE_CONFIG_DIR:-$XDG_CONFIG_HOME/opencode}"
PLUGIN_DIR="$OPENCODE_CONFIG_DIR/plugins"
AGENT_DIR="$OPENCODE_CONFIG_DIR/agent"
DATA_DIR="$HOME/.claude-mem"
SETTINGS_PATH="$DATA_DIR/settings.json"
WORKDIR="$DATA_DIR/opencode-bridge-workdir"
STATE_DIR="$DATA_DIR/opencode-bridge-state"
ORIGINAL_DIR="$STATE_DIR/original"
SERVICE_DIR="$XDG_CONFIG_HOME/systemd/user"
SERVICE_PATH="$SERVICE_DIR/claude-mem-worker.service"
UPSTREAM_ROOT="${CLAUDE_MEM_ROOT:-$HOME/.claude/plugins/marketplaces/thedotmack}"
VERSION_MARKER="$UPSTREAM_ROOT/.install-version"
WORKER_SCRIPT="${CLAUDE_MEM_WORKER_SCRIPT:-$UPSTREAM_ROOT/plugin/scripts/worker-service.cjs}"
DRY_RUN=false
NO_START=false

usage() {
  cat <<'EOF'
Usage: ./install.sh [--dry-run] [--no-start]

Installs the claude-mem OpenCode bridge for the current Linux user.

Options:
  --dry-run   Show resolved paths and preflight results without changing files.
  --no-start  Install files but do not enable or start the systemd user service.
  -h, --help  Show this help.
EOF
}

log() {
  printf '[claude-mem-opencode-bridge] %s\n' "$*"
}

fail() {
  printf '[claude-mem-opencode-bridge] ERROR: %s\n' "$*" >&2
  exit 1
}

command_path() {
  command -v "$1" 2>/dev/null || true
}

backup_once() {
  local source=$1
  local name=$2
  if [[ -e "$ORIGINAL_DIR/$name" || -e "$ORIGINAL_DIR/$name.absent" ]]; then
    return
  fi
  if [[ -e "$source" ]]; then
    cp -a -- "$source" "$ORIGINAL_DIR/$name"
  else
    : >"$ORIGINAL_DIR/$name.absent"
  fi
}

for argument in "$@"; do
  case "$argument" in
    --dry-run) DRY_RUN=true ;;
    --no-start) NO_START=true ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; fail "unknown argument: $argument" ;;
  esac
done

[[ "$(uname -s)" == "Linux" ]] || fail "only Linux is supported"

NODE_BIN="$(command_path node)"
BUN_BIN="$(command_path bun)"
OPENCODE_BIN="$(command_path opencode)"

if $DRY_RUN; then
  log "dry run; no files will be changed"
  log "OpenCode config: $OPENCODE_CONFIG_DIR"
  log "claude-mem data: $DATA_DIR"
  log "upstream install: $UPSTREAM_ROOT"
  log "worker script: $WORKER_SCRIPT"
  log "systemd service: $SERVICE_PATH"
  log "node: ${NODE_BIN:-not found}"
  log "bun: ${BUN_BIN:-not found}"
  log "opencode: ${OPENCODE_BIN:-not found}"
  [[ -f "$VERSION_MARKER" ]] || log "warning: upstream version marker not found"
  [[ -f "$WORKER_SCRIPT" ]] || log "warning: worker script not found"
  [[ -f "$PLUGIN_DIR/claude-mem.js" || -f "$OPENCODE_CONFIG_DIR/claude-mem-vendor.js" ]] || \
    log "warning: official OpenCode plugin bundle not found"
  exit 0
fi

[[ -n "$NODE_BIN" ]] || fail "Node.js >=20.12.0 is required"
[[ -n "$BUN_BIN" ]] || fail "Bun is required; run the official claude-mem installer first"
[[ -n "$OPENCODE_BIN" ]] || fail "OpenCode is required"
command -v systemctl >/dev/null 2>&1 || fail "systemctl is required"

"$NODE_BIN" -e '
  const [major, minor] = process.versions.node.split(".").map(Number)
  if (major < 20 || (major === 20 && minor < 12)) process.exit(1)
' || fail "Node.js >=20.12.0 is required; found $("$NODE_BIN" --version)"

[[ -f "$VERSION_MARKER" ]] || fail \
  "claude-mem is not installed; run: npx claude-mem@$CLAUDE_MEM_VERSION install --ide opencode"
INSTALLED_VERSION="$("$NODE_BIN" -e '
  const fs = require("node:fs")
  const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"))
  process.stdout.write(String(data.version || ""))
' "$VERSION_MARKER")"
[[ "$INSTALLED_VERSION" == "$CLAUDE_MEM_VERSION" ]] || fail \
  "expected claude-mem $CLAUDE_MEM_VERSION, found ${INSTALLED_VERSION:-unknown}"
[[ -f "$WORKER_SCRIPT" ]] || fail "worker script not found: $WORKER_SCRIPT"
[[ "$HOME$BUN_BIN$WORKER_SCRIPT" != *[[:space:]]* ]] || fail \
  "paths containing whitespace are not supported by the generated systemd unit"

mkdir -p -- "$PLUGIN_DIR" "$AGENT_DIR" "$DATA_DIR" "$WORKDIR" "$ORIGINAL_DIR" "$SERVICE_DIR"
chmod 700 "$DATA_DIR" "$WORKDIR" "$STATE_DIR" "$ORIGINAL_DIR"

VENDOR_PATH="$OPENCODE_CONFIG_DIR/claude-mem-vendor.js"
PLUGIN_PATH="$PLUGIN_DIR/claude-mem.js"
BRIDGE_PATH="$PLUGIN_DIR/claude-mem-opencode-bridge.js"
AGENT_PATH="$AGENT_DIR/claude-mem-compressor.md"

if [[ ! -f "$VENDOR_PATH" ]]; then
  [[ -f "$PLUGIN_PATH" ]] || fail \
    "official OpenCode plugin not found; rerun the official claude-mem installer"
  if grep -q 'claude-mem-vendor\.js' "$PLUGIN_PATH"; then
    fail "the current plugin is already the bridge wrapper, but the vendor bundle is missing; rerun the official claude-mem installer"
  fi
  cp -- "$PLUGIN_PATH" "$VENDOR_PATH"
  : >"$STATE_DIR/vendor-created"
  log "saved the official plugin bundle as $VENDOR_PATH"
elif grep -q 'claude-mem-vendor\.js' "$VENDOR_PATH"; then
  fail "vendor bundle appears to contain the bridge wrapper: $VENDOR_PATH"
fi

backup_once "$BRIDGE_PATH" "claude-mem-opencode-bridge.js"
backup_once "$AGENT_PATH" "claude-mem-compressor.md"
backup_once "$SERVICE_PATH" "claude-mem-worker.service"

if [[ ! -f "$STATE_DIR/service-state" ]]; then
  {
    systemctl --user is-enabled claude-mem-worker.service 2>/dev/null || true
    systemctl --user is-active claude-mem-worker.service 2>/dev/null || true
  } >"$STATE_DIR/service-state"
fi

if [[ ! -f "$STATE_DIR/settings-original.json" ]]; then
  SETTINGS_PATH="$SETTINGS_PATH" STATE_PATH="$STATE_DIR/settings-original.json" "$NODE_BIN" <<'NODE'
const fs = require("node:fs")
const keys = [
  "CLAUDE_MEM_RUNTIME",
  "CLAUDE_MEM_PROVIDER",
  "CLAUDE_MEM_OPENROUTER_API_KEY",
  "CLAUDE_MEM_OPENROUTER_MODEL",
  "CLAUDE_MEM_OPENROUTER_BASE_URL",
  "CLAUDE_MEM_OPENROUTER_APP_NAME",
  "CLAUDE_MEM_EXCLUDED_PROJECTS",
]
let settings = {}
if (fs.existsSync(process.env.SETTINGS_PATH)) {
  settings = JSON.parse(fs.readFileSync(process.env.SETTINGS_PATH, "utf8"))
}
const original = Object.fromEntries(keys.map((key) => [key, {
  present: Object.prototype.hasOwnProperty.call(settings, key),
  value: settings[key],
}]))
fs.writeFileSync(process.env.STATE_PATH, `${JSON.stringify(original, null, 2)}\n`, { mode: 0o600 })
NODE
fi

install -m 0644 "$SCRIPT_DIR/src/claude-mem.js" "$PLUGIN_PATH"
install -m 0644 "$SCRIPT_DIR/src/claude-mem-opencode-bridge.js" "$BRIDGE_PATH"
install -m 0644 "$SCRIPT_DIR/src/claude-mem-compressor.md" "$AGENT_PATH"

SETTINGS_PATH="$SETTINGS_PATH" WORKDIR="$WORKDIR" "$NODE_BIN" <<'NODE'
const crypto = require("node:crypto")
const fs = require("node:fs")
const path = require("node:path")
let settings = {}
if (fs.existsSync(process.env.SETTINGS_PATH)) {
  settings = JSON.parse(fs.readFileSync(process.env.SETTINGS_PATH, "utf8"))
}
const bridgeBaseUrl = "http://127.0.0.1:37710/v1"
const alreadyConfigured = settings.CLAUDE_MEM_OPENROUTER_BASE_URL === bridgeBaseUrl &&
  settings.CLAUDE_MEM_OPENROUTER_APP_NAME === "claude-mem-opencode-bridge" &&
  typeof settings.CLAUDE_MEM_OPENROUTER_API_KEY === "string" &&
  settings.CLAUDE_MEM_OPENROUTER_API_KEY.length >= 32
const exclusions = new Set(
  String(settings.CLAUDE_MEM_EXCLUDED_PROJECTS || "").split(",").filter(Boolean),
)
exclusions.add(process.env.WORKDIR)
exclusions.add(`${process.env.WORKDIR}/**`)
Object.assign(settings, {
  CLAUDE_MEM_RUNTIME: "worker",
  CLAUDE_MEM_PROVIDER: "openrouter",
  CLAUDE_MEM_OPENROUTER_API_KEY: alreadyConfigured
    ? settings.CLAUDE_MEM_OPENROUTER_API_KEY
    : `ocb_${crypto.randomBytes(24).toString("hex")}`,
  CLAUDE_MEM_OPENROUTER_MODEL: "gpt-5.3-codex-spark",
  CLAUDE_MEM_OPENROUTER_BASE_URL: bridgeBaseUrl,
  CLAUDE_MEM_OPENROUTER_APP_NAME: "claude-mem-opencode-bridge",
  CLAUDE_MEM_EXCLUDED_PROJECTS: [...exclusions].join(","),
})
fs.mkdirSync(path.dirname(process.env.SETTINGS_PATH), { recursive: true, mode: 0o700 })
fs.writeFileSync(process.env.SETTINGS_PATH, `${JSON.stringify(settings, null, 2)}\n`, { mode: 0o600 })
fs.chmodSync(process.env.SETTINGS_PATH, 0o600)
NODE

WORKER_DIR="$(dirname -- "$WORKER_SCRIPT")"
BUN_DIR="$(dirname -- "$BUN_BIN")"
cat >"$SERVICE_PATH" <<EOF
[Unit]
Description=Claude Mem Worker
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
Environment="HOME=$HOME"
Environment="PATH=$BUN_DIR:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
Environment=CLAUDE_MEM_WORKER_HOST=127.0.0.1
Environment=CLAUDE_MEM_WORKER_PORT=37700
WorkingDirectory=$WORKER_DIR
ExecStart="$BUN_BIN" "$WORKER_SCRIPT"
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
chmod 600 "$SERVICE_PATH"

systemctl --user daemon-reload
if ! $NO_START; then
  "$BUN_BIN" "$WORKER_SCRIPT" stop >/dev/null 2>&1 || true
  systemctl --user enable claude-mem-worker.service
  systemctl --user restart claude-mem-worker.service
fi

log "installation complete"
log "restart OpenCode completely, then run: ./install.sh --dry-run"
log "worker health: curl http://127.0.0.1:37700/health"
log "bridge health (after OpenCode restarts): curl http://127.0.0.1:37710/health"
