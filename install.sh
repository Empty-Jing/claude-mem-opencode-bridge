#!/usr/bin/env bash

set -euo pipefail

CLAUDE_MEM_VERSION="13.12.4"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
OPENCODE_CONFIG_DIR="${OPENCODE_CONFIG_DIR:-$XDG_CONFIG_HOME/opencode}"
PLUGIN_DIR="$OPENCODE_CONFIG_DIR/plugins"
AGENT_DIR="$OPENCODE_CONFIG_DIR/agent"
DATA_DIR="$HOME/.claude-mem"
SETTINGS_PATH="$DATA_DIR/settings.json"
OPENCODE_ENV_PATH="$DATA_DIR/opencode-server.env"
WORKDIR="$DATA_DIR/opencode-bridge-workdir"
STATE_DIR="$DATA_DIR/opencode-bridge-state"
ORIGINAL_DIR="$STATE_DIR/original"
RUNTIME_DIR="$HOME/.local/lib/claude-mem-opencode-bridge"
BRIDGE_RUNTIME_PATH="$RUNTIME_DIR/bridge.mjs"
OPENCODE_RUNTIME_CONFIG="$RUNTIME_DIR/opencode.json"
SERVICE_DIR="$XDG_CONFIG_HOME/systemd/user"
WORKER_SERVICE_PATH="$SERVICE_DIR/claude-mem-worker.service"
OPENCODE_SERVICE_PATH="$SERVICE_DIR/claude-mem-opencode.service"
BRIDGE_SERVICE_PATH="$SERVICE_DIR/claude-mem-opencode-bridge.service"
UPSTREAM_ROOT="${CLAUDE_MEM_ROOT:-$HOME/.claude/plugins/marketplaces/thedotmack}"
VERSION_MARKER="$UPSTREAM_ROOT/.install-version"
WORKER_SCRIPT="${CLAUDE_MEM_WORKER_SCRIPT:-$UPSTREAM_ROOT/plugin/scripts/worker-service.cjs}"
DRY_RUN=false
NO_START=false

usage() {
  cat <<'EOF'
Usage: ./install.sh [--dry-run] [--no-start]

Installs the isolated claude-mem OpenCode bridge for the current Linux user.

Options:
  --dry-run   Show resolved paths and preflight results without changing files.
  --no-start  Install files but do not enable or start the systemd user services.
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

save_service_state() {
  local service=$1
  local state_file=$2
  if [[ -f "$state_file" ]]; then
    return
  fi
  {
    systemctl --user is-enabled "$service" 2>/dev/null || true
    systemctl --user is-active "$service" 2>/dev/null || true
  } >"$state_file"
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
  log "OpenCode server credentials: $OPENCODE_ENV_PATH"
  log "bridge runtime: $RUNTIME_DIR"
  log "upstream install: $UPSTREAM_ROOT"
  log "worker script: $WORKER_SCRIPT"
  log "worker service: $WORKER_SERVICE_PATH"
  log "OpenCode service: $OPENCODE_SERVICE_PATH"
  log "bridge service: $BRIDGE_SERVICE_PATH"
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

for path in "$HOME" "$NODE_BIN" "$BUN_BIN" "$OPENCODE_BIN" "$WORKER_SCRIPT"; do
  [[ "$path" != *[[:space:]]* ]] || fail \
    "paths containing whitespace are not supported by the generated systemd units"
done

mkdir -p -- \
  "$PLUGIN_DIR" "$AGENT_DIR" "$DATA_DIR" "$WORKDIR" "$ORIGINAL_DIR" \
  "$RUNTIME_DIR" "$SERVICE_DIR"
chmod 700 "$DATA_DIR" "$WORKDIR" "$STATE_DIR" "$ORIGINAL_DIR" "$RUNTIME_DIR"

VENDOR_PATH="$OPENCODE_CONFIG_DIR/claude-mem-vendor.js"
PLUGIN_PATH="$PLUGIN_DIR/claude-mem.js"
LEGACY_BRIDGE_PATH="$PLUGIN_DIR/claude-mem-opencode-bridge.js"
AGENT_PATH="$AGENT_DIR/claude-mem-compressor.md"

if [[ -f "$PLUGIN_PATH" ]] && grep -q 'claude-mem-vendor\.js' "$PLUGIN_PATH"; then
  [[ -f "$VENDOR_PATH" ]] || fail \
    "the legacy wrapper is installed, but its official vendor bundle is missing: $VENDOR_PATH"
  install -m 0644 "$VENDOR_PATH" "$PLUGIN_PATH"
  : >"$STATE_DIR/legacy-wrapper-restored"
  log "restored the official OpenCode plugin from the legacy wrapper"
fi
[[ -f "$PLUGIN_PATH" ]] || fail \
  "official OpenCode plugin not found; rerun the official claude-mem installer"

backup_once "$LEGACY_BRIDGE_PATH" "claude-mem-opencode-bridge.js"
backup_once "$AGENT_PATH" "claude-mem-compressor.md"
backup_once "$BRIDGE_RUNTIME_PATH" "bridge.mjs"
backup_once "$OPENCODE_RUNTIME_CONFIG" "opencode.json"
backup_once "$OPENCODE_ENV_PATH" "opencode-server.env"
backup_once "$WORKER_SERVICE_PATH" "claude-mem-worker.service"
backup_once "$OPENCODE_SERVICE_PATH" "claude-mem-opencode.service"
backup_once "$BRIDGE_SERVICE_PATH" "claude-mem-opencode-bridge.service"

if [[ -f "$STATE_DIR/service-state" && ! -f "$STATE_DIR/worker-service-state" ]]; then
  cp -- "$STATE_DIR/service-state" "$STATE_DIR/worker-service-state"
fi
save_service_state claude-mem-worker.service "$STATE_DIR/worker-service-state"
save_service_state claude-mem-opencode.service "$STATE_DIR/opencode-service-state"
save_service_state claude-mem-opencode-bridge.service "$STATE_DIR/bridge-service-state"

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

if [[ ! -f "$OPENCODE_ENV_PATH" ]]; then
  OPENCODE_ENV_PATH="$OPENCODE_ENV_PATH" "$NODE_BIN" <<'NODE'
const crypto = require("node:crypto")
const fs = require("node:fs")
const password = `ocs_${crypto.randomBytes(24).toString("hex")}`
fs.writeFileSync(
  process.env.OPENCODE_ENV_PATH,
  `OPENCODE_SERVER_USERNAME=opencode\nOPENCODE_SERVER_PASSWORD=${password}\n`,
  { mode: 0o600 },
)
NODE
elif ! grep -q '^OPENCODE_SERVER_PASSWORD=.' "$OPENCODE_ENV_PATH"; then
  fail "OpenCode server credential file is missing OPENCODE_SERVER_PASSWORD: $OPENCODE_ENV_PATH"
fi
chmod 600 "$OPENCODE_ENV_PATH"

rm -f -- "$LEGACY_BRIDGE_PATH"
install -m 0644 "$SCRIPT_DIR/src/bridge.mjs" "$BRIDGE_RUNTIME_PATH"
install -m 0600 "$SCRIPT_DIR/config/opencode.json" "$OPENCODE_RUNTIME_CONFIG"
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
  CLAUDE_MEM_OPENROUTER_MODEL: "gpt-5.6-luna-fast",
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
cat >"$WORKER_SERVICE_PATH" <<EOF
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

cat >"$OPENCODE_SERVICE_PATH" <<EOF
[Unit]
Description=Dedicated OpenCode server for claude-mem compression
After=network.target

[Service]
Type=simple
WorkingDirectory=$WORKDIR
UnsetEnvironment=HERDR_ENV HERDR_PANE_ID HERDR_SOCKET_PATH HERDR_TAB_ID HERDR_WORKSPACE_ID
Environment=OPENCODE_PURE=1
Environment=OPENCODE_CONFIG=$OPENCODE_RUNTIME_CONFIG
EnvironmentFile=$OPENCODE_ENV_PATH
ExecStart="$OPENCODE_BIN" serve --pure --hostname 127.0.0.1 --port 37711
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
EOF

cat >"$BRIDGE_SERVICE_PATH" <<EOF
[Unit]
Description=OpenAI-compatible bridge from claude-mem to OpenCode
Requires=claude-mem-opencode.service
After=claude-mem-opencode.service

[Service]
Type=simple
UnsetEnvironment=HERDR_ENV HERDR_PANE_ID HERDR_SOCKET_PATH HERDR_TAB_ID HERDR_WORKSPACE_ID
EnvironmentFile=$OPENCODE_ENV_PATH
ExecStart="$NODE_BIN" "$BRIDGE_RUNTIME_PATH"
Restart=on-failure
RestartSec=2

[Install]
WantedBy=default.target
EOF
chmod 600 "$WORKER_SERVICE_PATH" "$OPENCODE_SERVICE_PATH" "$BRIDGE_SERVICE_PATH"

systemctl --user daemon-reload
if ! $NO_START; then
  "$BUN_BIN" "$WORKER_SCRIPT" stop >/dev/null 2>&1 || true
  systemctl --user enable \
    claude-mem-worker.service \
    claude-mem-opencode.service \
    claude-mem-opencode-bridge.service
  systemctl --user restart claude-mem-worker.service
  systemctl --user restart claude-mem-opencode.service
  systemctl --user restart claude-mem-opencode-bridge.service
fi

log "installation complete"
log "worker health: curl http://127.0.0.1:37700/health"
log "bridge health: curl http://127.0.0.1:37710/health (upstream=true verifies OpenCode)"
