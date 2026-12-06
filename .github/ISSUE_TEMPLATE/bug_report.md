---
name: Bug report
about: Something does not work
title: ''
labels: bug
assignees: ''
---

**What happened**

A clear description of the failure.

**What you expected**

What you thought would happen instead.

**Environment**

- Windows version:
- PowerShell version (`$PSVersionTable.PSVersion`):
- OpenSSH client version (`ssh -V`):
- revtunnel version (`.\revtunnel.ps1 -Version`):

**Config**

Paste `config.json` **with secrets removed** (replace the key, host, user).

```json
```

**Dry run output**

```
.\revtunnel.ps1 -DryRun
```

**Log**

Last 30 lines of `revtunnel.log`, with hostnames redacted.

```
```

**Does the raw ssh command work?**

```
ssh -p PORT -i KEY -N -R 127.0.0.1:REMOTEPORT:127.0.0.1:LOCALPORT USER@HOST
```
