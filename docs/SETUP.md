# Setup

This walks through a first run on the two machines involved: the one that
**originates** the tunnel (your PC) and the one that **receives** it (the
server).

## 1. Server side

### 1.1 Allow TCP forwarding

`/etc/ssh/sshd_config`:

```
AllowTcpForwarding yes
GatewayPorts no
```

`GatewayPorts no` keeps the forwarded port bound to `127.0.0.1` on the server,
which is what you want unless you are deliberately exposing it.

Restart sshd and make sure it is healthy:

```bash
sudo systemctl restart sshd
sudo systemctl status sshd --no-pager
```

### 1.2 Authorise the key

Generate the key on the **client** (see below), then append the public half to
`~/.ssh/authorized_keys` on the server with restrictions:

```
restrict,port-forwarding ssh-ed25519 AAAA... you@example tunnel
```

`restrict` disables everything, `port-forwarding` adds port forwarding back.
The key can no longer open a shell, run a command, or forward an agent.

### 1.3 Check the port is free

```bash
ss -lntp | grep 17890
```

Empty output means free. If something is listening, pick another
`forward.remotePort`.

## 2. Client side

### 2.1 Generate a dedicated key

```powershell
ssh-keygen -t ed25519 -C "tunnel" -f "$env:USERPROFILE\.ssh\tunnel_ed25519"
```

No passphrase is the point: the tunnel has to start unattended. Protect the key
with file permissions instead of a passphrase - `revtunnel` does this for you
when you use `auth.keyInline`; for a key you generated yourself, run:

```powershell
icacls "$env:USERPROFILE\.ssh\tunnel_ed25519" /inheritance:r /grant:r "$($env:USERNAME):(R)"
```

Copy the `.pub` file to the server and add it to `authorized_keys` as above.

### 2.2 Get the files

Put `revtunnel.ps1` and `revtunnel.cmd` in one folder, for example
`C:\Tools\revtunnel`.

### 2.3 Configure

Run the wizard:

```powershell
.\install.ps1
```

or copy the example by hand:

```powershell
Copy-Item config.example.json config.json
notepad config.json
```

Minimum viable config:

```json
{
  "remote":  { "host": "203.0.113.10", "port": 22, "user": "tunnel" },
  "forward": { "remotePort": 17890, "localPort": 7890 },
  "auth":    { "keyPath": "%USERPROFILE%\\.ssh\\tunnel_ed25519" }
}
```

Anything you leave out falls back to the defaults in the README table.

### 2.4 Test

```powershell
.\revtunnel.ps1 -DryRun
```

This prints the resolved command and exits without connecting. Check that the
`-R` specification matches what you expect.

Then a single real attempt:

```powershell
.\revtunnel.ps1 -Once
```

`-Once` returns the `ssh` exit code, so `0` after a Ctrl+C is expected; `255`
means it could not connect.

### 2.5 Run it

```powershell
.\revtunnel.ps1
```

Double-clicking `revtunnel.cmd` does the same thing.

### 2.6 Auto-start (optional)

```powershell
.\revtunnel.ps1 -InstallTask
```

This registers a task named `revtunnel` that runs at logon, hidden, and restarts
itself if it exits. Remove it with:

```powershell
.\revtunnel.ps1 -UninstallTask
```

## 3. Verify from the server

```bash
ss -lntp | grep 17890
curl -sS -m 5 http://127.0.0.1:17890/ -o /dev/null -w '%{http_code}\n'
```

The first command proves the listener exists; the second proves the far end
answers. A `000` means ssh is listening but the local target is dead - check
`localProxyProbe` or the service behind `localPort`.

## 4. Running several tunnels

One config per tunnel, one process per config:

```powershell
Start-Process powershell -ArgumentList '-NoProfile','-File','C:\Tools\revtunnel\revtunnel.ps1','-Config','C:\Tools\revtunnel\db.json' -WindowStyle Hidden
```

Do not try to multiplex two `-R` forwards of the same remote port; ssh will
refuse the second bind.
