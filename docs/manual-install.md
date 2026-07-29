# Manual Installation And Recovery

The automated installer is recommended. This document records the same Linux systemd-user file flow for auditing and recovery.

## Prerequisites

1. Install the pinned upstream version:

   ```bash
   npx claude-mem@13.12.4 install --ide opencode
   ```

2. Verify the official plugin, version marker, and Worker script exist:

   ```text
   ~/.config/opencode/plugins/claude-mem.js
   ~/.claude/plugins/marketplaces/thedotmack/.install-version
   ~/.claude/plugins/marketplaces/thedotmack/plugin/scripts/worker-service.cjs
   ```

3. Verify `node`, `bun`, and `opencode` resolve to absolute paths without whitespace.

## Deploy Runtime Files

```bash
mkdir -p -m 700 \
  ~/.local/lib/claude-mem-opencode-bridge \
  ~/.claude-mem/opencode-bridge-workdir
mkdir -p ~/.config/opencode/agent ~/.config/systemd/user
cp src/bridge.mjs ~/.local/lib/claude-mem-opencode-bridge/bridge.mjs
cp config/opencode.json ~/.local/lib/claude-mem-opencode-bridge/opencode.json
cp src/claude-mem-compressor.md \
  ~/.config/opencode/agent/claude-mem-compressor.md
chmod 600 ~/.local/lib/claude-mem-opencode-bridge/opencode.json
```

Do not replace `~/.config/opencode/plugins/claude-mem.js` and do not install the former `claude-mem-opencode-bridge.js` plugin.

## Configure claude-mem

Merge the fields from `config/settings.example.json` into `~/.claude-mem/settings.json`. Do not replace unrelated settings.

Replace `<BRIDGE_TOKEN>` with a cryptographically random local token and `<USER>` with the current Linux username, then protect the file:

```bash
chmod 600 ~/.claude-mem/settings.json
```

The Bridge Token is not an OpenRouter API key and is not an OpenCode OAuth token.

Generate a separate credential file for the dedicated OpenCode API without printing the password:

```bash
node -e '
  const crypto = require("node:crypto")
  const fs = require("node:fs")
  const password = `ocs_${crypto.randomBytes(24).toString("hex")}`
  fs.writeFileSync(
    `${process.env.HOME}/.claude-mem/opencode-server.env`,
    `OPENCODE_SERVER_USERNAME=opencode\nOPENCODE_SERVER_PASSWORD=${password}\n`,
    { mode: 0o600 },
  )
'
```

Both the OpenCode and Bridge units read this file. Do not display or publish it.

## Install Services

The example units use the verified default executable locations. If `command -v node`, `command -v bun`, `command -v opencode`, or the upstream Worker returns another path, update `ExecStart`, `PATH`, and `WorkingDirectory` before installing the units.

```bash
cp config/claude-mem-worker.service ~/.config/systemd/user/
cp config/claude-mem-opencode.service ~/.config/systemd/user/
cp config/claude-mem-opencode-bridge.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now \
  claude-mem-worker.service \
  claude-mem-opencode.service \
  claude-mem-opencode-bridge.service
```

If the services must continue after logout, confirm user Linger is enabled according to the host's systemd policy:

```bash
loginctl show-user "$USER" -p Linger
```

## Verify

```bash
curl --fail http://127.0.0.1:37700/health
set -a; source ~/.claude-mem/opencode-server.env; set +a
curl --fail --user "$OPENCODE_SERVER_USERNAME:$OPENCODE_SERVER_PASSWORD" \
  http://127.0.0.1:37711/global/health
curl --fail http://127.0.0.1:37710/health
```

No interactive OpenCode restart is required.

## Recovery

For installations created by `install.sh`, use `./uninstall.sh`; it restores the recorded files, settings fields, and service states.

For a fully manual installation, stop and remove only the files added above, restore the previous managed fields in `~/.claude-mem/settings.json`, and reload systemd:

```bash
systemctl --user disable --now \
  claude-mem-opencode-bridge.service \
  claude-mem-opencode.service \
  claude-mem-worker.service
rm -f ~/.config/systemd/user/claude-mem-opencode-bridge.service
rm -f ~/.config/systemd/user/claude-mem-opencode.service
systemctl --user daemon-reload
```

Do not delete `claude-mem.db`, Chroma data, logs, or the official OpenCode plugin unless permanent deletion is explicitly intended.
