<p align="center"><img src="docs/banner.svg" alt="Ubuntu MCP OneClick" width="100%"></p>

<p align="center">
<a href="https://github.com/archerhabibi/ubuntu-mcp-oneclick/actions/workflows/ci.yml"><img src="https://github.com/archerhabibi/ubuntu-mcp-oneclick/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
<a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue" alt="MIT"></a>
<img src="https://img.shields.io/badge/Ubuntu-22.04%20%7C%2024.04-E95420" alt="Ubuntu 22.04 | 24.04">
</p>

<p align="center"><b>English</b> | <a href="README.fa.md">فارسی</a></p>

# Ubuntu MCP OneClick

One-command installer for a **read-only, token-protected MCP server** that lets an AI client inspect an Ubuntu host (CPU/RAM/disk, services, web logs) over HTTPS. Ubuntu 22.04 / 24.04, Docker Compose or native Python + systemd, optional Nginx + Let's Encrypt.

## Install

```bash
curl -fsSL https://raw.githubusercontent.com/archerhabibi/ubuntu-mcp-oneclick/main/install.sh \
  | sudo bash -s -- --native --domain mcp.example.com --email you@example.com
```

Or clone and read the script first (recommended on production):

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
| `--port` | Local port. Default 8000; the next free one is picked if busy |
| `--no-tls` | Nginx on port 80 only (TLS handled elsewhere) |
| `--no-nginx` | Leave Nginx alone; app listens on localhost only (for your own proxy or a Cloudflare Tunnel) |

Prerequisites: DNS A record → this server, ports 80/443 open. The installer warns if DNS looks wrong.

## How it works

```mermaid
flowchart LR
  C[AI client] -- HTTPS + bearer token --> N[Nginx or your proxy]
  N --> A[MCP server on 127.0.0.1]
  A -- read only --> H[(metrics, journal, web logs)]
```

## Maintenance

```bash
sudo bash install.sh --status          # unit + health
sudo bash install.sh --update          # latest code, rebuild, restart (token/config preserved)
sudo bash install.sh --rotate-token    # new token, restart
sudo bash install.sh --uninstall       # keeps certs, packages, 'mcp' user
```

Run these from `/opt/ubuntu-mcp-oneclick`. Re-running the installer is safe: the token is kept, and new flags (domain, mode, port) are applied.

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

- Bearer token (256-bit) compared in constant time; repeated failures per client IP are throttled (429); the valid token is never locked out.
- Log lines are untrusted input: they can contain text aimed at the AI, or secrets in URLs. Narrow `MCP_LOG_ROOTS` if that matters.
- `webserver_config_test` runs unprivileged; check `syntax_ok`. It cannot validate configs that need root-only TLS keys.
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

CI runs unit tests, ShellCheck, and a full install → re-run → rotate → uninstall cycle on Ubuntu 22.04 and 24.04, in both modes.

## License

[MIT](LICENSE)
