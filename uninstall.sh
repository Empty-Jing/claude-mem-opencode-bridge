#!/usr/bin/env bash

set -euo pipefail

XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
OPENCODE_CONFIG_DIR="${OPENCODE_CONFIG_DIR:-$XDG_CONFIG_HOME/opencode}"
PLUGIN_DIR="$OPENCODE_CONFIG_DIR/plugins"
AGENT_DIR="$OPENCODE_CONFIG_DIR/agent"
DATA_DIR="$HOME/.claude-mem"
SETTINGS_PATH="$DATA_DIR/settings.json"
WORKDIR="$DATA_DIR/opencode-bridge-workdir"
STATE_DIR="$DATA_DIR/opencode-bridge-state"
ORIGINAL_DIR="$STATE_DIR/original"
SERVICE_PATH="$XDG_CONFIG_HOME/systemd/user/claude-mem-worker.service"
VENDOR_PATH="$OPENCODE_CONFIG_DIR/claude-mem-vendor.js"
NODE_BIN="$(command -v node 2>/dev/null || true)"

log() {
  printf '[claude-mem-opencode-bridge] %s\n' "$*"
}

fail() {
  printf '[claude-mem-opencode-bridge] ERROR: %s\n' "$*" >&2
  exit 1
}

restore_file() {
  local destination=$1
  local name=$2
  if [[ -e "$ORIGINAL_DIR/$name" ]]; then
    mkdir -p -- "$(dirname -- "$destination")"
    cp -a -- "$ORIGINAL_DIR/$name" "$destination"
  elif [[ -e "$ORIGINAL_DIR/$name.absent" ]]; then
    rm -f -- "$destination"
  fi
}

[[ -d "$STATE_DIR" ]] || {
  log "no installation state found at $STATE_DIR"
  exit 0
}
[[ -n "$NODE_BIN" ]] || {
  printf 'Node.js is required to restore settings safely.\n' >&2
  exit 1
}
[[ -f "$VENDOR_PATH" ]] || fail \
  "cannot restore the official OpenCode plugin because the vendor bundle is missing: $VENDOR_PATH"

systemctl --user disable --now claude-mem-worker.service 2>/dev/null || true

install -m 0644 "$VENDOR_PATH" "$PLUGIN_DIR/claude-mem.js"
restore_file "$PLUGIN_DIR/claude-mem-opencode-bridge.js" "claude-mem-opencode-bridge.js"
restore_file "$AGENT_DIR/claude-mem-compressor.md" "claude-mem-compressor.md"
restore_file "$SERVICE_PATH" "claude-mem-worker.service"

if [[ -f "$STATE_DIR/settings-original.json" ]]; then
  SETTINGS_PATH="$SETTINGS_PATH" STATE_PATH="$STATE_DIR/settings-original.json" "$NODE_BIN" <<'NODE'
const fs = require("node:fs")
if (!fs.existsSync(process.env.SETTINGS_PATH)) process.exit(0)
const settings = JSON.parse(fs.readFileSync(process.env.SETTINGS_PATH, "utf8"))
const original = JSON.parse(fs.readFileSync(process.env.STATE_PATH, "utf8"))
for (const [key, entry] of Object.entries(original)) {
  if (entry.present) settings[key] = entry.value
  else delete settings[key]
}
fs.writeFileSync(process.env.SETTINGS_PATH, `${JSON.stringify(settings, null, 2)}\n`, { mode: 0o600 })
fs.chmodSync(process.env.SETTINGS_PATH, 0o600)
NODE
fi

if [[ -f "$STATE_DIR/vendor-created" ]]; then
  rm -f -- "$VENDOR_PATH"
fi

systemctl --user daemon-reload
if [[ -f "$STATE_DIR/service-state" ]]; then
  mapfile -t service_state <"$STATE_DIR/service-state"
  if [[ "${service_state[0]:-}" == "enabled" ]]; then
    systemctl --user enable claude-mem-worker.service >/dev/null
  fi
  if [[ "${service_state[1]:-}" == "active" ]]; then
    systemctl --user start claude-mem-worker.service
  fi
fi

rm -rf -- "$STATE_DIR"
rmdir -- "$WORKDIR" 2>/dev/null || true

log "bridge files and managed settings were restored"
log "stored memories were not deleted"
log "restart OpenCode completely to finish uninstalling"
