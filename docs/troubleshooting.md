# Troubleshooting

## Collect Basic Status

```bash
opencode --version
node --version
bun --version
systemctl --user status claude-mem-worker.service
curl -i http://127.0.0.1:37700/health
curl -i http://127.0.0.1:37710/health
```

Logs are normally available at:

```text
~/.claude-mem/logs/
~/.local/share/opencode/log/opencode.log
```

Do not include `~/.claude-mem/settings.json`, OpenCode authentication files, Bearer tokens, or raw private conversations in a public issue.

## Bridge Health Check Fails

The bridge runs inside OpenCode, not in the systemd Worker. Completely quit every OpenCode process and start OpenCode again after installing or changing the plugin.

Check whether another process owns port `37710`:

```bash
ss -ltnp 'sport = :37710'
```

Only one OpenCode process can host this bridge on a machine at a time.

## Worker Health Check Fails

Inspect the user service:

```bash
systemctl --user status claude-mem-worker.service
journalctl --user -u claude-mem-worker.service --since today
```

If Bun or the upstream Worker moved, rerun `./install.sh`. The installer regenerates the service from the current `bun` command and Worker path.

## Unauthorized Response

`401 Unauthorized` means the Worker and bridge do not share the same local Bridge Token. Do not put an OpenAI, OpenRouter, or OAuth credential in this field.

Rerun the installer to preserve an existing valid bridge configuration or generate a new token when the bridge configuration is absent:

```bash
./install.sh
```

## Model Or OAuth Failure

Verify the model appears in OpenCode and can answer in a normal session:

```bash
opencode models
```

The bridge cannot repair OpenCode OAuth, account access, provider rate limits, or model entitlement.

## Plugin Export Is Not A Function

Check the wrapper export:

```bash
node -e 'import("file://" + process.env.HOME + "/.config/opencode/plugins/claude-mem.js").then(m => console.log(Object.fromEntries(Object.entries(m).map(([k,v]) => [k, typeof v]))))'
```

Expected output:

```text
{ default: 'function' }
```

If `~/.config/opencode/claude-mem-vendor.js` is missing or contains the wrapper, rerun the official pinned installer to regenerate the upstream Bundle before reinstalling this bridge.

## HTTP Error Reference

| Status | Meaning |
|---|---|
| `400` | Empty body, invalid JSON, or missing/empty `messages` |
| `401` | Missing or incorrect Bridge Token |
| `404` | Method or path is not supported |
| `413` | Request body exceeds `2 MiB` |
| `429` | The bounded request queue is full |
| `500` | Session creation, inference, or response parsing failed |
| `504` | OpenCode inference exceeded 120 seconds after acquiring the execution slot |

## Residual Internal Sessions

Session deletion is best-effort. Use the database query documented in [the architecture document](architecture.zh-CN.md#135-递归检查) only after confirming the local OpenCode database schema and location for your version.

## Upstream Repair Overwrote The Wrapper

The official `claude-mem` installer or repair flow may replace `~/.config/opencode/plugins/claude-mem.js`. Once compatibility with the installed upstream version is confirmed, rerun this project's installer.

Do not reinstall this bridge across a different `claude-mem` version without reviewing compatibility first.
