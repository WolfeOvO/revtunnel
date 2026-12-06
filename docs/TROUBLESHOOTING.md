# Troubleshooting

Every entry here comes from a real failure, not a guess. Start with the log
(`revtunnel.log` next to the script) - it records the exact `ssh` line and exit
code.

## The tunnel exits immediately

### `remote port forwarding failed for listen port 17890`

Something on the server already owns the remote port.

```bash
ss -lntp | grep 17890
```

Kill the old session or choose another `forward.remotePort`. A stale
`ssh -R` from a previous run, a crashed service, or a second copy of
`revtunnel` all look the same from here.

### `Permission denied (publickey)`

Three usual causes:

1. The public key is not in `~/.ssh/authorized_keys` for that user.
2. The key file is not readable (or is too readable - see the next entry).
3. `remote.user` is wrong; `root@` and `ubuntu@` are not interchangeable.

Test outside the tool:

```powershell
ssh -i "$env:USERPROFILE\.ssh\tunnel_ed25519" -p 22 tunnel@HOST
```

### `WARNING: UNPROTECTED PRIVATE KEY FILE`

OpenSSH refuses keys that other users can read.

```powershell
icacls "$env:USERPROFILE\.ssh\tunnel_ed25519" /inheritance:r /grant:r "$($env:USERNAME):(R)"
```

With `auth.keyInline`, `revtunnel` applies this automatically on every start.

### `Load key "...": error in libcrypto`

The key file is malformed. The most common reason is a missing trailing newline
in a hand-written file, or a key that was pasted with `\r\n` and then truncated.

`auth.keyInline` normalises line endings and appends the newline. For a manual
file, make sure the last line is `-----END OPENSSH PRIVATE KEY-----` followed by
a newline.

## The tunnel stays up but the far end is dead

`ssh` is connected, `ss` shows the listener, but requests hang or return `000`.

The remote port is a dumb pipe: if nothing listens on `localHost:localPort`, the
connection is accepted and then closed. Check the local side first.

If the local target is a proxy that moves ports (typical with Clash, v2ray, or
anything with a mixed/inbound port setting), enable the probe:

```json
"localProxyProbe": {
  "enabled": true,
  "candidates": [17890, 7890, 7891, 7897, 10809, 1080]
}
```

The probe opens a real HTTP request through each candidate and only forwards one
that answers with a non-error status.

## The script will not parse

```
Unexpected token '}' in expression or statement.
The string is missing the terminator: '.
```

Almost always an encoding problem, not a syntax problem. Windows PowerShell 5.1
reads a `.ps1` without a UTF-8 BOM using the system ANSI code page. UTF-8
multibyte sequences get decoded as two ANSI characters, and a trailing byte in a
string literal can swallow the closing quote.

Fix: keep the file ASCII-only (this project does), or save it as **UTF-8 with
BOM**.

## Reconnect loop is too aggressive

`retry.initialSeconds` and `retry.factor` control the curve:

```
delay = min(maxSeconds, initialSeconds * factor^(attempt-1)) * jitter
```

Defaults: 5, 10, 15, 22, 30, 30... Set `retry.jitter` to `false` if you need
deterministic timing for monitoring.

## `-InstallTask` fails

`Register-ScheduledTask` needs the ScheduledTasks module (Windows 8+). If your
policy forbids creating tasks, the command fails with an access error - run it
from an elevated shell, or skip auto-start and use a shortcut in
`shell:startup`.

## It works on my desktop but not on battery

Windows can throttle background processes. The installed task sets
`-AllowStartIfOnBatteries` and `-DontStopIfGoingOnBatteries` for this reason. If
you start it by hand, add the same behaviour in the power plan.

## Still stuck

Collect these three things before opening an issue:

1. `revtunnel.ps1 -DryRun` output (it contains no secrets beyond the key path).
2. The last 30 lines of `revtunnel.log`.
3. `ssh -vvv` output for the same host, user and key.

Redact hostnames, IPs and key paths before posting.
