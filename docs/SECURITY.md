# Security

A reverse tunnel is a door into one machine, held open from the other. These
are the assumptions the tool makes and the ones you have to hold up.

## Threat model

| Actor | Can they? |
| --- | --- |
| Anyone who can reach `remote:remotePort` | Reach `localHost:localPort` on the client |
| Anyone who steals the private key | Open a port forward on the server **until the key is revoked** |
| Anyone with the `config.json` | Read the inline key if you used `keyInline` |

`revtunnel` does not add authentication, encryption, or filtering on top of SSH.
It is a supervisor, not a security boundary.

## Keys

**Use a dedicated key.** Never reuse the key you log in with; if the tunnel key
leaks, you revoke one line in `authorized_keys` and nothing else breaks.

**Restrict it in `authorized_keys`:**

```
restrict,port-forwarding ssh-ed25519 AAAA... tunnel
```

- `restrict` turns off PTY, agent forwarding, X11 forwarding, `~/.ssh/rc`, and
  command execution.
- `port-forwarding` turns port forwarding back on.

Add `permitlisten="127.0.0.1:17890"` if you want to pin the one port the key may
open:

```
restrict,port-forwarding,permitlisten="127.0.0.1:17890" ssh-ed25519 AAAA... tunnel
```

Test that the restriction actually holds:

```bash
ssh -i tunnel_key tunnel@HOST echo hello
# expected: command execution is disabled, the tunnel still works
```

## Key at rest

- `auth.keyPath` pointing at a normal key file: the file is protected by OS
  permissions. `revtunnel` does not change permissions unless the key is inline.
- `auth.keyInline`: convenient for a one-file deployment, but the key is then in
  `config.json`. Keep that file out of Git (it is in `.gitignore`), out of
  backups you do not control, and out of chat windows. The tool writes the key
  with owner-only ACLs on Windows and `0600` elsewhere.

## Bind address

`forward.bindAddress` is resolved **on the server**.

- `127.0.0.1` (default): only local processes on the server can use the tunnel.
  This is almost always what you want.
- `0.0.0.0`: the tunnel is reachable from the network. Only do this behind a
  firewall rule that restricts source addresses, and only for a port you have
  consciously decided to expose.

Remember that `GatewayPorts no` in `sshd_config` overrides `0.0.0.0` anyway; the
server will still bind loopback. Check `ss -lntp` rather than trusting the
config file.

## What the tunnel exposes

The forwarded port has exactly the trust of the local service. If the local
target is an HTTP proxy with no authentication, then anyone who reaches the
remote port has an open proxy. If the local target is an admin panel, they have
the panel.

Practical rules:

1. Prefer `127.0.0.1` on the server side.
2. Do not forward a port that speaks an unauthenticated protocol to a
   `0.0.0.0` bind.
3. If the local target is a proxy, restrict what it will proxy. `revtunnel`'s
   probe only checks that a port answers - it cannot tell a locked-down proxy
   from an open relay.

## Logging

`revtunnel.log` contains hostnames, usernames, ports, and `ssh` diagnostics. It
does not contain key material. Treat it as internal data; strip it before pasting
into a public issue.

## Reporting a vulnerability

Open a private security advisory on GitHub rather than a public issue.
