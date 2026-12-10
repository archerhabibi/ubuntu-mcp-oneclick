# Changelog

## 2.0.1 — 2026-12-10

- Fixed the service crash-looping after upgrading a v1 install: the old root-only `.env` in the app directory is now migrated (token kept) and moved to `/etc/ubuntu-mcp-oneclick.env.v1.bak`, and the unit no longer runs from a directory that can hold a `.env`.
- The installer now prints the last service log lines when the health check fails.
- CI simulates an upgrade over a v1 install.

## 2.0.0 — 2026-12-10

- Fixed a startup crash in the server and a fresh native install failing on file permissions.
- Added `--port` with automatic free-port selection, `--update`, `--rotate-token`, `--show-token`, `--status`.
- New tools: `disk_usage`, `top_processes`, `network_listeners`, `list_log_files`.
- Deny-by-default auth, failure throttling, hardened systemd unit and container.
- The installer now starts Nginx when it is installed but not running, instead of failing on reload.
- Unit tests, ShellCheck and end-to-end install tests on Ubuntu 22.04/24.04, in both native and Docker mode.
- Tagged releases are built and published by CI, with `install.sh` and `SHA256SUMS` attached.
- Persian documentation and MIT license.
