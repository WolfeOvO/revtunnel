# Contributing

Thanks for taking the time. This is a small tool; the bar is "it behaves the
same on Windows PowerShell 5.1 and PowerShell 7", not "it has a plugin system".

## Ground rules

1. **ASCII only.** Every `.ps1` and `.cmd` file must contain bytes below 0x80.
   PowerShell 5.1 reads BOM-less scripts using the system ANSI code page, and a
   UTF-8 character in a comment can break parsing. `tests/smoke.ps1` enforces
   this.
2. **No new dependencies.** No Pester, no PSScriptAnalyzer requirement at
   runtime, no modules. The OpenSSH client is the only external binary.
3. **Do not weaken the reconnect loop.** Backoff must stay capped and jittered.
4. **Keep the default bind address on loopback.** Changes that make
   `0.0.0.0` a default will be rejected.

## Before opening a pull request

```powershell
pwsh -NoProfile -File tests/smoke.ps1
```

All checks must pass. Add a line to `CHANGELOG.md` under `[Unreleased]`.

## Style

- PowerShell approved-verb naming: `Get-`, `Set-`, `Test-`, `New-`, `Resolve-`.
- Functions that return more than one thing should return an object, not a
  formatted string.
- Prefer `[System.IO.File]::WriteAllText` over `Set-Content` when exact bytes
  matter.
- Comment the non-obvious: why a newline is appended to a key, why a delay is
  clamped, why a check uses `[regex]::Replace` instead of `-replace`.

## Reporting bugs

Include:

- Windows version and `$PSVersionTable.PSVersion`
- `revtunnel.ps1 -DryRun` output
- The last 30 lines of `revtunnel.log`
- Whether the same `ssh` command works when typed by hand

Redact hostnames, IP addresses, usernames, and key paths.

## Security issues

Do not open a public issue. Use GitHub's private security advisory.
