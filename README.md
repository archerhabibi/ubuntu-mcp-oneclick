# Ubuntu MCP OneClick

A reusable installer for Ubuntu 22.04/24.04 with either Docker Compose or native Python + systemd. It accepts a custom domain and can add an Nginx reverse-proxy site without replacing existing Nginx configuration.

## Quick install

Clone the repository, then run:

```bash
git clone https://github.com/archerhabibi/ubuntu-mcp-oneclick.git
cd ubuntu-mcp-oneclick
sudo bash install.sh
```

The interactive installer asks for mode, domain and Let's Encrypt email.

Non-interactive examples:

```bash
sudo bash install.sh --docker --domain mcp.example.com --email admin@example.com
sudo bash install.sh --native --domain mcp.example.com --email admin@example.com
```

Nginx integration is enabled by default. To skip Nginx and TLS setup (for example, when another proxy handles TLS):

```bash
sudo bash install.sh --native --domain mcp.example.com --no-nginx
```

## Requirements before running

- A DNS A record for the chosen domain pointing to this server.
- TCP ports 80 and 443 reachable from the internet for automatic Let's Encrypt.
- Nginx may already be installed; the installer adds a separate site file named `ubuntu-mcp-oneclick`, tests Nginx configuration and reloads it. Existing site files are not intentionally replaced.
- Run as root/sudo. Review the script before running it on a production server.

## Modes

- `--docker`: installs Docker Engine/Compose packages from Ubuntu repositories if Compose is unavailable, builds the app image and runs Compose.
- `--native`: creates a Python virtual environment and a systemd service under a dedicated unprivileged `mcp` account.

Both modes bind the MCP HTTP service to localhost port 8000 and use the same Nginx reverse proxy. The Docker mode is container-isolated and does not have host systemd access; use native mode for host service status/log inspection.

## Tools currently exposed

- `system_status`: CPU, RAM, root filesystem, load and uptime.
- `service_status`: status for a small allowlist of systemd services (native mode).
- `service_logs`: recent journal entries for an allowlisted service (native mode).
- `read_log_file`: read-only access to configured web-server log roots.
- `webserver_config_test`: Nginx/Apache syntax check where the binary is available.

This is deliberately a read-only starter. It does not offer arbitrary shell commands, unrestricted Docker socket access, database writes, arbitrary file writes/deletes, or service restarts.

## Authentication

A random 256-bit bearer token is generated and stored in `/etc/ubuntu-mcp-oneclick.env`. Keep it secret. MCP clients must send:

```
Authorization: Bearer YOUR_TOKEN
```

The endpoint is `https://YOUR_DOMAIN/mcp`. Health check: `https://YOUR_DOMAIN/healthz`.

Some hosted MCP clients require OAuth 2.1 and may not accept a manually supplied static bearer token. This installer does not implement OAuth; check your client's current remote-MCP authentication requirements before production deployment.

## Management

```bash
sudo systemctl status ubuntu-mcp-oneclick
sudo journalctl -u ubuntu-mcp-oneclick -n 100 --no-pager
sudo bash install.sh --uninstall
```

Uninstall removes the application service/container and its Nginx site file, but intentionally leaves system-wide Docker/Nginx packages and Let's Encrypt certificates in place. Review before running.

## Security notes

- The native service runs as an unprivileged account.
- The Docker container drops Linux capabilities, runs as a non-root UID, uses a read-only root filesystem and does not mount the Docker socket.
- The bearer token is stored outside the repository with mode 0600.
- The Nginx configuration is written as a dedicated site file and checked with `nginx -t` before reload.
- Review permissions, firewall policy, backups and client authentication before enabling any future write-capable tools.
