# Troubleshooting

## Collect Basic Status

```bash
opencode --version
node --version
bun --version
systemctl --user status claude-mem-worker.service
systemctl --user status claude-mem-opencode.service
systemctl --user status claude-mem-opencode-bridge.service
curl -i http://127.0.0.1:37700/health
curl -i http://127.0.0.1:37710/health
```

The Bridge health response reports `"upstream":true` when its authenticated OpenCode health request succeeds. Direct `37711` checks require the Basic Auth values in `~/.claude-mem/opencode-server.env`; do not print those values in diagnostic output.

Inspect service logs with:

```bash
journalctl --user -u claude-mem-worker.service --since today
journalctl --user -u claude-mem-opencode.service --since today
journalctl --user -u claude-mem-opencode-bridge.service --since today
```

Do not include `~/.claude-mem/settings.json`, `~/.claude-mem/opencode-server.env`, OpenCode authentication files, tokens, raw private conversations, databases, or unredacted logs in a public issue.

## Bridge Health Check Fails

The Bridge is an independent systemd service. It does not depend on an interactive OpenCode window and does not require that application to be restarted.

```bash
systemctl --user restart claude-mem-opencode.service
systemctl --user restart claude-mem-opencode-bridge.service
```

If Bridge health returns `503`, check OpenCode health and the OpenCode service journal first. The Bridge waits up to 30 seconds for `127.0.0.1:37711` during startup.

Check fixed port ownership:

```bash
ss -ltnp 'sport = :37700'
ss -ltnp 'sport = :37710'
ss -ltnp 'sport = :37711'
```

## Worker Health Check Fails

```bash
systemctl --user status claude-mem-worker.service
journalctl --user -u claude-mem-worker.service --since today
```

If Bun or the upstream Worker moved, rerun `./install.sh`. It regenerates the service using the current absolute paths.

## OpenCode Service Fails

Confirm the configured executable and dedicated work directory exist:

```bash
systemctl --user cat claude-mem-opencode.service
ls -ld ~/.claude-mem/opencode-bridge-workdir
```

Verify `openai/gpt-5.6-luna-fast` appears in `opencode models` and works through the same OpenCode authentication. The Bridge cannot repair OAuth, account access, provider rate limits, or model entitlement.

Both dedicated units must reference `~/.claude-mem/opencode-server.env`. Do not use `systemctl show` to print the service environment in shared logs.

## Unauthorized Response

`401 Unauthorized` means the Worker and Bridge do not share the same local Bridge Token. Do not put an OpenAI, OpenRouter, or OAuth credential in this field.

Rerun the installer to preserve an existing valid Bridge configuration or generate a new token when the Bridge configuration is absent:

```bash
./install.sh
```

## Herdr State Appears In Internal Sessions

Both dedicated units must contain this directive:

```ini
UnsetEnvironment=HERDR_ENV HERDR_PANE_ID HERDR_SOCKET_PATH HERDR_TAB_ID HERDR_WORKSPACE_ID
```

The OpenCode unit must also start with `serve --pure`. Regenerate the units with `./install.sh` if either condition is missing.

## HTTP Error Reference

| Status | Meaning |
|---|---|
| `400` | Invalid JSON or missing/empty `messages` |
| `401` | Missing or incorrect Bridge Token |
| `404` | Method or path is not supported |
| `413` | Request body exceeds `2 MiB` |
| `429` | The bounded request queue is full |
| `500` | Session creation, inference, or response parsing failed |
| `503` | The dedicated OpenCode Server is unavailable |
| `504` | OpenCode inference exceeded 120 seconds |

An empty Assistant response with `finish: stop` and no error is a valid skip result, so the Bridge returns HTTP `200`. `OpenCode returned an incomplete empty response` means the empty response lacked a normal completion state and requires inspection of the original OpenCode session.

## Services Stop After Logout

Check whether the user systemd manager is allowed to remain active:

```bash
loginctl show-user "$USER" -p Linger
```

If the result is `Linger=no`, enabling it depends on local host policy and privileges. The installer does not change Linger automatically.

## Upgrading From The Former Plugin Bridge

The installer detects the former `claude-mem.js` wrapper by its `claude-mem-vendor.js` reference. If the vendor bundle is present, it restores the official plugin and removes the former `plugins/claude-mem-opencode-bridge.js` file.

If the wrapper exists but the vendor bundle is missing, stop and rerun the official pinned claude-mem installer before retrying. Do not copy the wrapper into the vendor path.
