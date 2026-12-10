# Ubuntu MCP OneClick

One-command installer for a **read-only, token-protected MCP server** that lets an AI client inspect an Ubuntu host (CPU/RAM/disk, services, web logs) over HTTPS. Ubuntu 22.04 / 24.04, Docker Compose or native Python + systemd, optional Nginx + Let's Encrypt.

## Install

```bash
git clone https://github.com/archerhabibi/ubuntu-mcp-oneclick.git
cd ubuntu-mcp-oneclick
sudo bash install.sh --native --domain mcp.example.com --email you@example.com
```

Use `--docker` instead of `--native` for container mode. Run without flags for an interactive prompt.
The bearer token is printed once at the end; get it again any time with `sudo bash install.sh --show-token`.

| Flag | Meaning |
|---|---|
| `--docker` / `--native` | Runtime. Native can see host journal/services; Docker is more isolated |
| `--domain`, `--email` | Domain for Nginx/TLS, email for Let's Encrypt |
| `--no-tls` | Nginx on port 80 only (TLS handled elsewhere) |
| `--no-nginx` | Leave Nginx alone; app listens on `127.0.0.1:8000` |

Prerequisites: DNS A record → this server, ports 80/443 open. The installer warns if DNS looks wrong.

## Maintenance

```bash
sudo bash install.sh --status          # unit + health
sudo bash install.sh --update          # latest code, rebuild, restart (token/config preserved)
sudo bash install.sh --rotate-token    # new token, restart
sudo bash install.sh --uninstall       # keeps certs, packages, 'mcp' user
```

The installer is idempotent: re-running never regenerates an existing token.

## Tools (all read-only, all bounded)

| Tool | Returns |
|---|---|
| `system_status` | CPU, RAM, swap, root disk, load, uptime |
| `disk_usage` | Every mounted filesystem |
| `top_processes` | Top N by memory or CPU (no command lines) |
| `network_listeners` | Listening TCP address/ports |
| `service_status` | `systemctl is-active` for the allowlist (native) |
| `service_logs` | Recent journal lines of an allowlisted service (native) |
| `list_log_files` | Files under the configured log roots |
| `read_log_file` | Last N lines of a log, confined to the roots, symlink-safe, ≤256 KB |
| `webserver_config_test` | `nginx -t` / `apache2ctl configtest` |

No shell, no writes, no service control, no Docker socket. All tools carry the MCP `readOnlyHint` annotation.

Config lives in `/etc/ubuntu-mcp-oneclick.env` (mode 0600): `MCP_LOG_ROOTS`, `MCP_SERVICES`, `MCP_DOMAIN`, `MCP_BEARER_TOKEN`.

## Client setup

Endpoint `https://YOUR_DOMAIN/mcp`, header `Authorization: Bearer <token>`. Health: `/healthz` (the only unauthenticated path; everything else is deny-by-default).
Some hosted clients only accept OAuth 2.1 and cannot send a static bearer token; this project does not implement OAuth.

## Security model

- Bearer token (256-bit) compared in constant time; repeated failures per client IP are throttled (429).
- DNS-rebinding protection: only your domain is accepted as `Host`/`Origin`.
- Nginx adds rate limiting and a body-size cap; the app binds to localhost only.
- Native: dedicated `mcp` user, root-owned code, `ProtectSystem=strict`, empty capability set, syscall filter, memory/task limits. It joins `adm` and `systemd-journal` for read-only log access.
- Docker: non-root UID, read-only rootfs, all capabilities dropped, resource limits, healthcheck.
- Tokens live only in a root-only file. Never commit or paste your token; `--rotate-token` if it leaks.

## Development

```bash
python -m venv venv && . venv/bin/activate
pip install -r requirements-dev.txt
python -m pytest -q
```

CI runs tests, ShellCheck and a Docker build + smoke test on every push/PR.
