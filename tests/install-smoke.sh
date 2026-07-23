#!/usr/bin/env bash

set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
TEST_ROOT="$(mktemp -d)"
trap 'rm -rf -- "$TEST_ROOT"' EXIT

TEST_HOME="$TEST_ROOT/home"
TEST_BIN="$TEST_ROOT/bin"
OPENCODE_DIR="$TEST_HOME/.config/opencode"
UPSTREAM_DIR="$TEST_HOME/.claude/plugins/marketplaces/thedotmack"

mkdir -p \
  "$TEST_BIN" \
  "$OPENCODE_DIR/plugins" \
  "$UPSTREAM_DIR/plugin/scripts" \
  "$TEST_HOME/.claude-mem"

cat >"$TEST_BIN/systemctl" <<'EOF'
#!/usr/bin/env bash
case " $* " in
  *" is-enabled "*) printf 'disabled\n'; exit 1 ;;
  *" is-active "*) printf 'inactive\n'; exit 3 ;;
  *) exit 0 ;;
esac
EOF
cat >"$TEST_BIN/opencode" <<'EOF'
#!/usr/bin/env bash
printf 'test-opencode\n'
EOF
cat >"$TEST_BIN/bun" <<'EOF'
#!/usr/bin/env bash
printf 'test-bun\n'
EOF
chmod +x "$TEST_BIN/systemctl" "$TEST_BIN/opencode" "$TEST_BIN/bun"

cat >"$UPSTREAM_DIR/.install-version" <<'EOF'
{"version":"13.12.0","bun":"test","uv":"test"}
EOF
cat >"$UPSTREAM_DIR/plugin/scripts/worker-service.cjs" <<'EOF'
// Test fixture only.
EOF
cat >"$OPENCODE_DIR/plugins/claude-mem.js" <<'EOF'
export default async () => ({})
EOF
cat >"$TEST_HOME/.claude-mem/settings.json" <<'EOF'
{
  "UNRELATED_SETTING": "preserve-me",
  "CLAUDE_MEM_PROVIDER": "original-provider",
  "CLAUDE_MEM_OPENROUTER_API_KEY": "original-key"
}
EOF

export HOME="$TEST_HOME"
export XDG_CONFIG_HOME="$TEST_HOME/.config"
export PATH="$TEST_BIN:$PATH"

"$REPO_DIR/install.sh"

FIRST_TOKEN="$(node -e '
  const data = require(process.argv[1])
  process.stdout.write(data.CLAUDE_MEM_OPENROUTER_API_KEY)
' "$TEST_HOME/.claude-mem/settings.json")"
[[ "$FIRST_TOKEN" == ocb_* ]]
grep -q 'claude-mem-vendor\.js' "$OPENCODE_DIR/plugins/claude-mem.js"
grep -q '"\*": deny' "$OPENCODE_DIR/agent/claude-mem-compressor.md"
[[ -f "$OPENCODE_DIR/claude-mem-vendor.js" ]]
if command -v systemd-analyze >/dev/null 2>&1; then
  systemd-analyze verify \
    "$TEST_HOME/.config/systemd/user/claude-mem-worker.service" >/dev/null 2>&1
fi

"$REPO_DIR/install.sh" --no-start
SECOND_TOKEN="$(node -e '
  const data = require(process.argv[1])
  process.stdout.write(data.CLAUDE_MEM_OPENROUTER_API_KEY)
' "$TEST_HOME/.claude-mem/settings.json")"
[[ "$SECOND_TOKEN" == "$FIRST_TOKEN" ]]

"$REPO_DIR/uninstall.sh"

grep -q 'export default async' "$OPENCODE_DIR/plugins/claude-mem.js"
[[ ! -e "$OPENCODE_DIR/plugins/claude-mem-opencode-bridge.js" ]]
[[ ! -e "$OPENCODE_DIR/agent/claude-mem-compressor.md" ]]
[[ ! -e "$OPENCODE_DIR/claude-mem-vendor.js" ]]
[[ ! -e "$TEST_HOME/.claude-mem/opencode-bridge-state" ]]
node -e '
  const data = require(process.argv[1])
  if (data.UNRELATED_SETTING !== "preserve-me") process.exit(1)
  if (data.CLAUDE_MEM_PROVIDER !== "original-provider") process.exit(1)
  if (data.CLAUDE_MEM_OPENROUTER_API_KEY !== "original-key") process.exit(1)
  if (Object.hasOwn(data, "CLAUDE_MEM_OPENROUTER_BASE_URL")) process.exit(1)
' "$TEST_HOME/.claude-mem/settings.json"

printf 'install smoke test passed\n'
