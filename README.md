# revtunnel

**A zero-dependency reverse SSH tunnel runner for Windows.**

Keeps an `ssh -R` tunnel alive: it launches the connection, watches it, and
reconnects with exponential backoff when the link drops. Optionally it probes a
list of local proxy ports and forwards whichever one is actually answering,
which means a restarted proxy does not kill your tunnel.

No modules, no background service, no external binaries beyond the OpenSSH
client that ships with Windows 10/11 and Windows Server 2019+.

```
   your machine                         remote host
  +----------------+      SSH      +-------------------+
  | revtunnel.ps1  | ------------> |  sshd (AllowTCP   |
  |   ssh -R       |               |   Forwarding yes) |
  |                |               |                   |
  | 127.0.0.1:7890 | <------------ | 127.0.0.1:17890   |
  +----------------+   forwarded   +-------------------+
                                    ^
                                    | any process on the remote host
                                    | connects to this port
```

---

## Why

`ssh -R` works until it does not. Laptops sleep, proxies restart on another
port, Wi-Fi drops for three seconds, and the forwarded port quietly dies while
`ssh` stays connected doing nothing. Wrapping it in a `while ($true)` loop is
easy to get wrong: you need backoff, log rotation, a health check, and a way to
notice that the local target moved.

`revtunnel` is that wrapper, written once and tested.

## Features

- **Reconnect loop** with exponential backoff, a configurable ceiling, and
  optional jitter so several machines do not retry in lockstep.
- **Local proxy probing** - instead of pinning `localPort`, give it a candidate
  list; it performs a real HTTP request through each port and forwards the one
  that works.
- **Inline or file-based keys** - point at an existing key, or embed one in the
  config so a single file is enough to run.
- **Log rotation** - one file, size capped, no log4net, no log directories.
- **Scheduled task install** - one flag registers it to start at logon.
- **Dry run** - prints the exact `ssh` command line without connecting.
- **Pure ASCII** - safe on Windows PowerShell 5.1, which reads `.ps1` files as
  the system ANSI code page when there is no BOM.

## Requirements

| Item | Version |
| --- | --- |
| PowerShell | 5.1 or 7.x |
| OpenSSH client | any build shipped with Windows 10 1809+ |
| Remote host | OpenSSH server with `AllowTcpForwarding yes` |

## Quick start

1. Copy the two files next to each other, for example
   `%USERPROFILE%\revtunnel\`.

   ```
   revtunnel.ps1
   revtunnel.cmd
   ```

2. Create `config.json` from the example and edit the top block:

   ```powershell
   Copy-Item config.example.json config.json
   notepad config.json
   ```

   ```json
   {
     "remote":  { "host": "HOST", "port": 22, "user": "USER" },
     "forward": { "remotePort": 17890, "localPort": 7890 }
   }
   ```

3. Verify the command line it will run:

   ```powershell
   .\revtunnel.ps1 -DryRun
   ```

4. Start it:

   ```powershell
   .\revtunnel.ps1
   ```

   Or double-click `revtunnel.cmd`.

5. Optional - start automatically at logon:

   ```powershell
   .\revtunnel.ps1 -InstallTask
   ```

## Configuration reference

Every key is optional except `remote.host` and `remote.user`; missing keys fall
back to the defaults below.

| Key | Default | Meaning |
| --- | --- | --- |
| `remote.host` | `HOST` | Remote SSH host |
| `remote.port` | `22` | Remote SSH port |
| `remote.user` | `USER` | Remote SSH user |
| `forward.remotePort` | `17890` | Port opened on the remote host |
| `forward.bindAddress` | `127.0.0.1` | Bind address **on the remote host** |
| `forward.localHost` | `127.0.0.1` | Local target host |
| `forward.localPort` | `17890` | Local target port (ignored when probing is on) |
| `auth.keyPath` | `%USERPROFILE%\.ssh\id_ed25519` | Private key path; `%VAR%` and `${env:VAR}` are expanded |
| `auth.keyInline` | `null` | PEM body; written to `keyPath` on start and locked down |
| `localProxyProbe.enabled` | `false` | Probe candidate ports instead of using `localPort` |
| `localProxyProbe.candidates` | `[17890, 7890, 7891, 7897, 10809, 1080]` | Ports to try, in order |
| `localProxyProbe.probeUrl` | `http://www.gstatic.com/generate_204` | URL fetched through each candidate |
| `localProxyProbe.timeoutSeconds` | `3` | Per-candidate timeout |
| `retry.initialSeconds` | `5` | First backoff step |
| `retry.maxSeconds` | `30` | Backoff ceiling |
| `retry.factor` | `1.5` | Backoff multiplier |
| `retry.jitter` | `true` | Randomise the delay by +/-20% |
| `log.path` | `revtunnel.log` | Log file, relative to the script |
| `log.maxBytes` | `2097152` | Rotate when the file grows past this |
| `ssh.executable` | `ssh.exe` | Client binary; use `ssh` on Unix |
| `ssh.extraOptions` | see `config.example.json` | Extra `ssh -o` options |

### `bindAddress` matters

`forward.bindAddress` is evaluated **on the remote host**. `127.0.0.1` means only
processes running on the server can reach the forwarded port - the safe default.
Set it to `0.0.0.0` only if you have a firewall rule and a reason.

## Command line

```
revtunnel.ps1 [-Config <path>] [-Once] [-DryRun]
              [-InstallTask] [-UninstallTask] [-Version]
```

| Flag | Effect |
| --- | --- |
| `-Config <path>` | Use a specific config file (default: `config.json` next to the script) |
| `-Once` | One attempt, then exit with the `ssh` exit code |
| `-DryRun` | Print the resolved `ssh` command and exit |
| `-InstallTask` | Register a logon scheduled task named `revtunnel` |
| `-UninstallTask` | Remove that task |
| `-Version` | Print the version |

Exit codes: `0` success, `2` bad config, `3` ssh missing, `4` no usable local
port, `5` scheduled task operation failed.

## Remote host setup

On the server, in `/etc/ssh/sshd_config`:

```
AllowTcpForwarding yes
```

`GatewayPorts no` (the default) is correct when `bindAddress` is `127.0.0.1`.
Restart `sshd` after editing, then confirm from the server:

```bash
ss -lntp | grep 17890
```

Leave the server-side port unprivileged and do not point it at a port that is
already in use - `ssh` exits with `remote port forwarding failed` and
`revtunnel` will keep retrying.

## Security notes

The tunnel is only as safe as the key that opens it.

- **Use a dedicated key.** Do not reuse the key you log in with.
- **Restrict it.** In `~/.ssh/authorized_keys`, prefix the key with options so it
  can forward ports and nothing else:

  ```
  restrict,port-forwarding ssh-ed25519 AAAA... tunnel-key
  ```

  A stolen key then cannot open a shell or read files.

- **Keep `bindAddress` on `127.0.0.1`** unless you have deliberately exposed the
  port, and never forward a port that is reachable from the internet without a
  firewall rule in front of it.
- **The forwarded port inherits the trust of the local target.** Anything that
  can reach `remote:remotePort` can reach `localHost:localPort` exactly as if it
  were on your machine.

See [docs/SECURITY.md](docs/SECURITY.md) for the longer version.

## Troubleshooting

| Symptom | Cause | Fix |
| --- | --- | --- |
| `remote port forwarding failed for listen port` | Something on the server already owns that port | Change `forward.remotePort` or kill the old session (`ss -lntp`) |
| `Permission denied (publickey)` | Key not authorised, or wrong `remote.user` | Check `~/.ssh/authorized_keys` on the server |
| `Load key ... error in libcrypto` | Key file has no trailing newline | Write the key with a final `\n` - `keyInline` already does this |
| `WARNING: UNPROTECTED PRIVATE KEY FILE` | Key readable by other users | `keyInline` sets ACLs automatically; for a manual key run `icacls key /inheritance:r /grant:r "%USERNAME%:(R)"` |
| Parser errors mentioning `Unexpected token` | `.ps1` contains non-ASCII and was saved without BOM | Keep the file ASCII, or save as UTF-8 **with** BOM |
| Tunnel connects but the remote port is dead | Local target died | Enable `localProxyProbe`, or check the local service |
| Reconnects every few seconds | `ExitOnForwardFailure` firing on a busy remote port | See the first row |

More detail in [docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md).

## FAQ

**Why not just use `autossh`?**
`autossh` is fine on Unix. This runs on the Windows client without WSL, MSYS2,
or a package manager.

**Does it need administrator rights?**
No, not to run. Registering a scheduled task for the current user normally does
not need elevation either; if your policy blocks it, run the install step from
an elevated shell.

**Can it forward more than one port?**
Not yet - one forward per process. Run two copies with two config files; that is
cheaper than the complexity of multiplexing.

**Does it work on Linux/macOS?**
The script is PowerShell and avoids Windows-only APIs on the hot path, so it
runs under `pwsh` with `"ssh.executable": "ssh"`. The scheduled-task flags are
Windows-only.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Keep the scripts ASCII-only, add a line
to [CHANGELOG.md](CHANGELOG.md), and make sure `tests/smoke.ps1` passes.

## License

MIT - see [LICENSE](LICENSE).
