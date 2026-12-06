# Changelog

All notable changes to this project are documented here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and
the project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [1.0.2] - 2026-12-07

### Fixed

- `-DryRun` no longer probes for a live local port, so the preview works on a
  machine where the proxy is not running (it used to loop forever with
  "No usable local port").
- `%USERPROFILE%`, `$HOME` and `%APPDATA%` now expand to each other's
  equivalents on the other platform, and path separators are normalised, so one
  config file works on Windows and Linux.

### Added

- Regression test: `-DryRun` must finish quickly with proxy probing enabled.

## [1.0.1] - 2026-12-07

### Fixed

- Inline key files were locked down with read-only rights, so the second start
  failed with `Access to the path ... is denied`. Permissions are now owner-only
  **full control** (the Windows equivalent of `0600`), and an existing key file
  has its ACL repaired before it is overwritten.

## [1.0.0] - 2026-12-07

### Added

- Reconnect loop with exponential backoff, ceiling, and optional jitter.
- Optional local proxy probing: tries a candidate list of ports and forwards the
  first one that answers a real HTTP request.
- Inline private key support (`auth.keyInline`) with automatic ACL tightening on
  Windows and `0600` elsewhere.
- Log file with size-based rotation.
- `-InstallTask` / `-UninstallTask` for a logon scheduled task.
- `-DryRun` to print the resolved `ssh` command without connecting.
- `-Once` for a single attempt, returning the `ssh` exit code.
- `install.ps1` interactive setup wizard.
- Dependency-free smoke tests (`tests/smoke.ps1`).

### Notes

- Scripts are ASCII-only by design. Windows PowerShell 5.1 reads `.ps1` files
  without a BOM using the system ANSI code page, and UTF-8 comment text can break
  parsing in ways that look like syntax errors.
