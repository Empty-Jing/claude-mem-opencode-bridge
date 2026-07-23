# claude-mem OpenCode OAuth Bridge

[![CI](https://github.com/Empty-Jing/claude-mem-opencode-bridge/actions/workflows/ci.yml/badge.svg)](https://github.com/Empty-Jing/claude-mem-opencode-bridge/actions/workflows/ci.yml)

[简体中文](README.zh-CN.md) | [Architecture](docs/architecture.zh-CN.md) | [Troubleshooting](docs/troubleshooting.md)

An unofficial, local-only bridge that lets [claude-mem](https://github.com/thedotmack/claude-mem) `13.12.0` use an [OpenCode](https://github.com/anomalyco/opencode)-managed ChatGPT OAuth session for memory compression. It exposes the minimal non-streaming OpenAI Chat Completions surface required by `claude-mem`; it is not a general OpenAI API proxy.

This project is not affiliated with or endorsed by claude-mem, OpenCode, OpenAI, or Anthropic.

## Why This Exists

`claude-mem` can send compression requests to an OpenRouter-style endpoint. This bridge accepts those requests on `127.0.0.1`, creates a temporary hidden OpenCode session, runs `openai/gpt-5.3-codex-spark` through OpenCode's existing OAuth provider, returns an OpenAI-compatible response, and deletes the temporary session.

The bridge never reads or copies OpenCode's OAuth credential files.

## Status

Experimental. The complete flow has been verified on Linux with:

| Component | Verified version |
|---|---|
| claude-mem | `13.12.0` |
| OpenCode | `1.18.3` |
| Node.js | `25.2.1` |
| Bun | `1.3.14` |
| Service manager | systemd user service |
| Compression model | `openai/gpt-5.3-codex-spark` |

Other OpenCode versions may work because the bridge uses the public Plugin SDK, but they have not yet been clean-room verified by this project.

## Requirements

- Linux with a working systemd user session.
- Node.js `>=20.12.0`.
- OpenCode installed and authenticated with an OpenAI/ChatGPT OAuth account.
- Access to `openai/gpt-5.3-codex-spark` in `opencode models`.
- `claude-mem 13.12.0` installed for OpenCode.
- Bun, normally installed by the official `claude-mem` installer.
- Runtime paths without whitespace, as required by the generated systemd unit.

Windows and macOS are not supported by the installer in this release.
Custom `CLAUDE_MEM_DATA_DIR` locations are not supported; the bridge uses `~/.claude-mem`.

## Quick Start

1. Install the pinned upstream version for OpenCode:

   ```bash
   npx claude-mem@13.12.0 install --ide opencode
   ```

2. Confirm that OpenCode is logged in and the target model is available:

   ```bash
   opencode models
   ```

3. Clone this repository and inspect the planned paths:

   ```bash
   git clone https://github.com/Empty-Jing/claude-mem-opencode-bridge.git
   cd claude-mem-opencode-bridge
   ./install.sh --dry-run
   ```

4. Install the bridge:

   ```bash
   ./install.sh
   ```

5. Completely quit and restart OpenCode. Plugins and agents are loaded only at startup.

6. Verify both local services:

   ```bash
   curl http://127.0.0.1:37700/health
   curl http://127.0.0.1:37710/health
   ```

The installer does not accept or copy an OAuth token. It generates a separate random local Bridge Token and stores it in `~/.claude-mem/settings.json` with mode `600`.

## Install With An AI Agent

This repository includes [AGENTS.md](AGENTS.md), which defines a credential-safe installation protocol for coding agents. After cloning the repository, give the agent this instruction:

```text
Read AGENTS.md and install this bridge for the current user. Follow every
safety gate, show me the dry-run result before making global changes, and
never read or print authentication files, Bridge Tokens, or memory data.
```

The agent must pause after `./install.sh --dry-run` and obtain confirmation before changing global OpenCode, claude-mem, or systemd user files. OpenCode must still be restarted manually before the bridge health check can pass.

## What The Installer Changes

| Source | Destination |
|---|---|
| `src/claude-mem.js` | `~/.config/opencode/plugins/claude-mem.js` |
| `src/claude-mem-opencode-bridge.js` | `~/.config/opencode/plugins/claude-mem-opencode-bridge.js` |
| `src/claude-mem-compressor.md` | `~/.config/opencode/agent/claude-mem-compressor.md` |
| generated service | `~/.config/systemd/user/claude-mem-worker.service` |

Before replacing the upstream OpenCode plugin, the installer saves its generated bundle as `~/.config/opencode/claude-mem-vendor.js`. It records original managed files and settings under `~/.claude-mem/opencode-bridge-state/` so uninstall can restore them without replacing unrelated settings.

Supported installer options:

```bash
./install.sh --dry-run
./install.sh --no-start
```

## Uninstall

```bash
./uninstall.sh
```

Uninstall restores the original managed files and only the settings fields changed by this project. It does not delete `claude-mem.db`, Chroma data, logs, or other stored memories. Completely restart OpenCode after uninstalling.

## Security Model

- Both HTTP services bind to `127.0.0.1` only.
- Compression requests require a random Bearer token separate from OAuth credentials.
- Bearer tokens are compared with a constant-time comparison.
- The hidden compression agent denies all tools by default.
- The bridge also disables known tools in each prompt request for compatibility with older OpenCode versions.
- Request bodies are limited to `2 MiB`.
- Responses use `Cache-Control: no-store`.
- Temporary OpenCode sessions use a dedicated excluded work directory and are deleted on a best-effort basis.

Conversation content sent to the bridge is processed by the model provider configured in OpenCode. Review OpenCode and provider privacy policies before using this with sensitive material.

See [SECURITY.md](SECURITY.md) for reporting and operational guidance.

## Upgrade Notes

This integration is pinned to `claude-mem 13.12.0`. Running the upstream installer or repair command can overwrite `~/.config/opencode/plugins/claude-mem.js`.

After upgrading `claude-mem`:

1. Check upstream release notes and Plugin exports.
2. Verify the generated Bundle still has a callable default `ClaudeMemPlugin` export.
3. Update this project's pinned version and compatibility table.
4. Run clean-room install, repeat-install, uninstall, and end-to-end memory tests.
5. Reinstall this bridge only after compatibility is confirmed.

## Documentation

- [Detailed architecture and verified behavior](docs/architecture.zh-CN.md)
- [Manual installation and recovery](docs/manual-install.md)
- [Troubleshooting](docs/troubleshooting.md)
- [Security policy](SECURITY.md)

## License

Licensed under the [Apache License 2.0](LICENSE). Upstream projects retain their own copyrights and licenses. See [NOTICE](NOTICE).
