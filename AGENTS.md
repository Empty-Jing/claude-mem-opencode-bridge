# Agent Installation Protocol

Use this protocol only when the user explicitly asks to install this bridge. The installer supports Linux with a systemd user session and writes to the current user's global OpenCode and claude-mem configuration.

## Safety Rules

- Read `README.md`, `SECURITY.md`, and `install.sh` before running installation commands.
- Never read, print, copy, or include the contents of OpenCode authentication files in tool output.
- Never print the value of `CLAUDE_MEM_OPENROUTER_API_KEY` from `~/.claude-mem/settings.json`.
- Never read or print `~/.claude-mem/opencode-server.env` or the OpenCode Server password.
- Never copy `claude-mem-vendor.js`, `settings.json`, databases, logs, or Chroma data into this repository.
- Do not run `uninstall.sh` or delete stored memories unless the user explicitly requests it.
- Stop and report the issue if the installed claude-mem version is not `13.12.4`, required paths are missing, or `install.sh --dry-run` prints warnings.

## Installation Flow

1. Confirm the host is Linux and the current user has a working systemd user session.
2. Confirm `node`, `bun`, `opencode`, and `systemctl` are available without displaying credentials.
3. Confirm OpenCode lists `openai/gpt-5.6-luna-fast`. Model listing alone does not prove OAuth inference works, so ask the user to verify one normal OpenCode request with that model if it has not already been tested.
4. If claude-mem `13.12.4` is not already installed for OpenCode, explain that its official installer is interactive and ask before running:

   ```bash
   npx claude-mem@13.12.4 install --ide opencode
   ```

5. Run the bridge installer in read-only mode and report all resolved paths and warnings:

   ```bash
   ./install.sh --dry-run
   ```

6. After the user confirms the planned global changes, install the bridge:

   ```bash
   ./install.sh
   ```

7. Verify all three endpoints without sending conversation content or credentials. The independent services do not require restarting interactive OpenCode:

   ```bash
   curl --fail --silent --show-error http://127.0.0.1:37700/health
   curl --fail --silent --show-error http://127.0.0.1:37710/health
   ```

   A healthy Bridge response with `"upstream":true` verifies the authenticated `37711` connection without reading or exposing `opencode-server.env`.

8. Confirm `claude-mem-worker.service`, `claude-mem-opencode.service`, and `claude-mem-opencode-bridge.service` are enabled and active. If operation after logout is required, check `loginctl show-user "$USER" -p Linger` without changing it automatically.
9. Report the commands run, whether each service and health check passed, and any remaining manual action. Do not include tokens or private configuration values in the report.
