#!/usr/bin/env bash
# Ubuntu MCP OneClick installer. Idempotent: safe to re-run.
set -Eeuo pipefail

APP_DIR="/opt/ubuntu-mcp-oneclick"
SERVICE="ubuntu-mcp-oneclick"
ENV_FILE="/etc/${SERVICE}.env"
REPO_URL="https://github.com/archerhabibi/ubuntu-mcp-oneclick.git"
# BASH_SOURCE is empty when the script is piped (curl ... | sudo bash).
SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-/dev/null}")" 2>/dev/null && pwd || true)"
MODE=""; DOMAIN=""; EMAIL=""; PORT=""; NGINX=""; TLS=""; ACTION="install"

usage() {
  cat <<'USAGE'
Ubuntu MCP OneClick
Install:
  sudo bash install.sh --docker|--native --domain mcp.example.com --email you@example.com [--no-tls] [--no-nginx]
Maintain:
  sudo bash install.sh --update          Pull new code, rebuild, restart (keeps token and config)
  sudo bash install.sh --rotate-token    Generate a new bearer token and restart
  sudo bash install.sh --show-token      Print the current bearer token
  sudo bash install.sh --status          Service + health summary
  sudo bash install.sh --uninstall       Remove app, service and Nginx site (certs/packages kept)
Options:
  --port N     Local port (default 8000; next free port is picked if busy)
  --no-tls     Nginx on port 80 only (when TLS is terminated elsewhere)
  --no-nginx   Do not touch Nginx at all (app stays on 127.0.0.1:8000)
USAGE
}

banner() { printf '\n\033[1;38;5;208m  Ubuntu MCP OneClick\033[0m\n  \033[2mA read-only window into your server\033[0m\n\n'; }
log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m  %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx\033[0m  %s\n' "$*" >&2; exit 1; }
trap 'die "Failed at line $LINENO. Fix the cause and re-run: the installer is idempotent."' ERR

while (($#)); do
  case "$1" in
    --docker) MODE=docker; shift ;;
    --native) MODE=native; shift ;;
    --domain) DOMAIN="${2:?Missing domain}"; shift 2 ;;
    --email)  EMAIL="${2:?Missing email}"; shift 2 ;;
    --port)   PORT="${2:?Missing port}"; shift 2 ;;
    --no-nginx) NGINX=no; shift ;;
    --no-tls) TLS=no; shift ;;
    --update) ACTION=update; shift ;;
    --rotate-token) ACTION=rotate; shift ;;
    --show-token) ACTION=show; shift ;;
    --status) ACTION=status; shift ;;
    --uninstall) ACTION=uninstall; shift ;;
    -h|--help) usage; exit 0 ;;
    *) warn "Unknown option: $1"; usage; exit 1 ;;
  esac
done
[[ $EUID -eq 0 ]] || die "Run with sudo/root"

env_get() { grep -E "^$1=" "$ENV_FILE" 2>/dev/null | head -n1 | cut -d= -f2- || true; }
detect_mode() { [[ -n "$MODE" ]] || MODE="$(env_get MCP_MODE)"; [[ "$MODE" == docker || "$MODE" == native ]] || die "Cannot detect install mode; pass --docker or --native"; }
new_token() { openssl rand -hex 32; }

# Upsert KEY=VALUE in the env file; other lines (token, custom settings) are untouched.
env_set() {
  if grep -qE "^$1=" "$ENV_FILE"; then sed -i "s|^$1=.*|$1=$2|" "$ENV_FILE"; else printf '%s=%s\n' "$1" "$2" >>"$ENV_FILE"; fi
}
app_port() { local p; p="$(env_get MCP_PORT)"; echo "${p:-8000}"; }
port_busy() { [[ -n "$(ss -Hltn "sport = :$1" 2>/dev/null)" ]]; }
compose() { (cd "$APP_DIR" && MCP_ENV_FILE="$ENV_FILE" MCP_PORT="$(app_port)" docker compose "$@"); }
ask() { local reply; read -rp "$1" reply </dev/tty || die "No terminal for questions; pass flags instead (see --help)"; echo "$reply"; }

# Authenticated MCP round trip: proves token, Host allowlist and protocol all work.
mcp_check() {
  curl -fsS --max-time 10 "http://127.0.0.1:$(app_port)/mcp" \
    -H @<(printf 'Authorization: Bearer %s\n' "$(env_get MCP_BEARER_TOKEN)") \
    -H "Host: $(env_get MCP_DOMAIN)" -H 'Content-Type: application/json' \
    -H 'Accept: application/json, text/event-stream' \
    -d '{"jsonrpc":"2.0","id":1,"method":"tools/list"}' | grep -q system_status
}

health_check() {
  for _ in $(seq 1 30); do
    if curl -fsS --max-time 3 "http://127.0.0.1:$(app_port)/healthz" >/dev/null 2>&1; then return 0; fi
    sleep 1
  done
  return 1
}

restart_app() {
  if [[ "$MODE" == docker ]]; then
    compose up -d --build --force-recreate
  else
    systemctl restart "$SERVICE"
  fi
}

# ---------- simple actions ----------
case "$ACTION" in
  show)   [[ -f "$ENV_FILE" ]] || die "Not installed"; env_get MCP_BEARER_TOKEN; exit 0 ;;
  status)
    [[ -f "$ENV_FILE" ]] || die "Not installed"
    echo "mode:   $(env_get MCP_MODE)"; echo "domain: $(env_get MCP_DOMAIN)"; echo "port:   $(app_port)"
    systemctl is-active "$SERVICE" 2>/dev/null | sed 's/^/unit:   /' || true
    if health_check; then echo "health: OK"; else echo "health: FAILING"; exit 1; fi
    if mcp_check; then echo "mcp:    OK"; else echo "mcp:    FAILING"; exit 1; fi
    exit 0 ;;
  rotate)
    [[ -f "$ENV_FILE" ]] || die "Not installed"; detect_mode
    t="$(new_token)"; sed -i "s/^MCP_BEARER_TOKEN=.*/MCP_BEARER_TOKEN=$t/" "$ENV_FILE"
    restart_app; health_check || die "Service unhealthy after rotation"
    log "New token (update your MCP client now):"; echo "$t"; exit 0 ;;
  uninstall)
    systemctl disable --now "$SERVICE" 2>/dev/null || true
    if command -v docker >/dev/null 2>&1 && [[ -f "$APP_DIR/compose.yaml" ]]; then
      compose down --remove-orphans --rmi local || true
    fi
    rm -f "/etc/nginx/sites-enabled/$SERVICE" "/etc/nginx/sites-available/$SERVICE"
    nginx -t 2>/dev/null && systemctl reload nginx 2>/dev/null || true
    rm -rf "$APP_DIR" "/etc/systemd/system/$SERVICE.service" "$ENV_FILE" "$ENV_FILE.v1.bak"
    systemctl daemon-reload
    log "Removed. TLS certificates, the 'mcp' user and system packages were left untouched."
    exit 0 ;;
esac

# ---------- preflight ----------
banner
# shellcheck disable=SC1091
. /etc/os-release 2>/dev/null || true
[[ "${ID:-}" == ubuntu ]] || warn "Tested on Ubuntu 22.04/24.04; detected '${ID:-unknown}'."

[[ "$ACTION" != update || -f "$ENV_FILE" ]] || die "Not installed; run a normal install first"
OLD_MODE="$(env_get MCP_MODE)"; OLD_PORT="$(env_get MCP_PORT)"
# Flags win; otherwise keep what the existing install already uses.
MODE="${MODE:-$OLD_MODE}"
DOMAIN="${DOMAIN:-$(env_get MCP_DOMAIN)}"
NGINX="${NGINX:-$(env_get MCP_NGINX)}"; NGINX="${NGINX:-yes}"
TLS="${TLS:-$(env_get MCP_TLS)}"; TLS="${TLS:-yes}"

[[ -n "$MODE" ]] || MODE="$(ask 'Install mode [docker/native]: ')"
[[ "$MODE" == docker || "$MODE" == native ]] || die "Mode must be docker or native"
[[ -n "$DOMAIN" ]] || DOMAIN="$(ask 'Domain (e.g. mcp.example.com): ')"
[[ "$DOMAIN" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$ ]] || die "Invalid domain"
if [[ "$ACTION" == install && "$NGINX" == yes && "$TLS" == yes && -z "$EMAIL" ]]; then
  EMAIL="$(ask "Let's Encrypt email: ")"
  [[ "$EMAIL" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || die "A valid email is required for TLS"
fi

# Fail early instead of fighting another web server for port 80.
if [[ "$NGINX" == yes ]] && port_busy 80 && ! ss -Hltnp "sport = :80" | grep -q nginx; then
  die "Port 80 is used by another program. Re-run with --no-nginx and point your own proxy at the app."
fi

if [[ -n "$PORT" ]]; then
  [[ "$PORT" =~ ^[0-9]+$ ]] && ((PORT >= 1024 && PORT <= 65535)) || die "--port must be 1024-65535"
  if [[ "$PORT" != "$OLD_PORT" ]] && port_busy "$PORT"; then die "Port $PORT is already in use"; fi
elif [[ -n "$OLD_PORT" ]]; then
  PORT="$OLD_PORT"
else
  PORT=8000
  while port_busy "$PORT"; do PORT=$((PORT + 1)); ((PORT < 8100)) || die "No free port in 8000-8099; pass --port"; done
  [[ "$PORT" == 8000 ]] || warn "Port 8000 is busy; using $PORT."
fi

export DEBIAN_FRONTEND=noninteractive
log "Installing base packages"
apt-get update -qq
apt-get install -y -qq ca-certificates curl git openssl dnsutils iproute2 >/dev/null
[[ "$NGINX" == yes ]] && apt-get install -y -qq nginx >/dev/null

if [[ "$ACTION" == install && "$NGINX" == yes && "$TLS" == yes ]]; then
  pub_ip="$(curl -fsS --max-time 5 https://api.ipify.org 2>/dev/null || true)"
  dns_ip="$(dig +short A "$DOMAIN" | tail -n1 || true)"
  if [[ -z "$dns_ip" ]]; then warn "No DNS A record found for $DOMAIN; Let's Encrypt will fail until it exists."
  elif [[ -n "$pub_ip" && "$dns_ip" != "$pub_ip" ]]; then warn "$DOMAIN resolves to $dns_ip but this server appears to be $pub_ip."; fi
fi

# ---------- code ----------
log "Deploying application code to $APP_DIR"
tmp=""
if [[ "$SRC_DIR" == "$APP_DIR" || ! -f "$SRC_DIR/app/server.py" ]]; then
  # Running from the installed copy (or piped): always fetch a fresh checkout, never copy onto ourselves.
  tmp="$(mktemp -d)"; git clone --depth 1 "$REPO_URL" "$tmp" >/dev/null 2>&1; SRC="$tmp"
else
  SRC="$SRC_DIR"
  if [[ "$ACTION" == update && -d "$SRC/.git" ]]; then git -C "$SRC" pull --ff-only || warn "git pull failed; deploying the local checkout as-is"; fi
fi
install -d -m 0755 "$APP_DIR"
install -m 0755 "$SRC/install.sh" "$APP_DIR/install.sh.new"
rm -rf "$APP_DIR/app.new"; cp -a "$SRC/app" "$APP_DIR/app.new"
cp -a "$SRC/requirements.txt" "$SRC/Dockerfile" "$SRC/compose.yaml" "$APP_DIR/"
rm -rf "$APP_DIR/app"; mv "$APP_DIR/app.new" "$APP_DIR/app"
chmod -R u=rwX,go=rX "$APP_DIR/app"
chmod 644 "$APP_DIR/requirements.txt" "$APP_DIR/Dockerfile" "$APP_DIR/compose.yaml"
mv -f "$APP_DIR/install.sh.new" "$APP_DIR/install.sh"
[[ -z "$tmp" ]] || rm -rf "$tmp"

# ---------- legacy v1 config ----------
# v1 kept its settings in $APP_DIR/.env. The service user cannot read that file, and FastMCP also loads ./.env
# from the working directory, so a leftover copy crash-loops the unit. Carry the token over once, then move it away.
LEGACY_ENV="$APP_DIR/.env"
if [[ -f "$LEGACY_ENV" ]]; then
  if [[ ! -f "$ENV_FILE" ]] && grep -qE '^MCP_BEARER_TOKEN=.{32,}' "$LEGACY_ENV"; then
    (umask 077; grep -E '^MCP_(BEARER_TOKEN|LOG_ROOTS|SERVICES)=' "$LEGACY_ENV" >"$ENV_FILE")
    log "Kept the bearer token of your previous install"
  fi
  mv -f "$LEGACY_ENV" "$ENV_FILE.v1.bak"; chmod 600 "$ENV_FILE.v1.bak"
  warn "Moved the old $LEGACY_ENV to $ENV_FILE.v1.bak (delete it when you no longer need it)."
fi

# ---------- config (never regenerate an existing token) ----------
if [[ ! -f "$ENV_FILE" ]]; then
  # Subshell: the strict umask must not leak into the venv, unit or Nginx files below.
  (umask 077; cat >"$ENV_FILE" <<ENVEOF
MCP_BEARER_TOKEN=$(new_token)
MCP_LOG_ROOTS=/var/log/nginx,/var/log/apache2
MCP_SERVICES=nginx,apache2,mysql,mariadb,postgresql,redis-server
ENVEOF
  )
  FRESH=yes
fi
chmod 600 "$ENV_FILE"; chown root:root "$ENV_FILE"

# Switching runtime: stop the old one first so it releases the port.
if [[ -n "$OLD_MODE" && "$OLD_MODE" != "$MODE" ]]; then
  log "Switching from $OLD_MODE to $MODE"
  systemctl disable --now "$SERVICE" >/dev/null 2>&1 || true
  [[ "$OLD_MODE" != docker ]] || compose down --remove-orphans || true
fi
env_set MCP_MODE "$MODE"; env_set MCP_DOMAIN "$DOMAIN"; env_set MCP_PORT "$PORT"
env_set MCP_NGINX "$NGINX"; env_set MCP_TLS "$TLS"

# ---------- runtime ----------
if [[ "$MODE" == docker ]]; then
  if ! docker compose version >/dev/null 2>&1; then
    log "Installing Docker"
    apt-get install -y -qq docker.io docker-compose-v2 >/dev/null
    systemctl enable --now docker
  fi
  compose up -d --build
  cat >"/etc/systemd/system/$SERVICE.service" <<UNIT
[Unit]
Description=Ubuntu MCP OneClick (Docker Compose)
After=docker.service network-online.target
Requires=docker.service
[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=$APP_DIR
Environment=MCP_ENV_FILE=$ENV_FILE
Environment=MCP_PORT=$PORT
ExecStart=/usr/bin/docker compose up -d
ExecStop=/usr/bin/docker compose down
[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload; systemctl enable "$SERVICE" >/dev/null 2>&1
else
  log "Setting up Python virtualenv"
  apt-get install -y -qq python3-venv >/dev/null
  id mcp >/dev/null 2>&1 || useradd --system --no-create-home --shell /usr/sbin/nologin mcp
  usermod -aG adm,systemd-journal mcp   # read-only access to web logs and the journal
  [[ -d "$APP_DIR/venv" ]] || python3 -m venv "$APP_DIR/venv"
  "$APP_DIR/venv/bin/pip" install -q --upgrade pip
  "$APP_DIR/venv/bin/pip" install -q -r "$APP_DIR/requirements.txt"
  chown -R root:root "$APP_DIR"   # service user can read but never modify its own code
  cat >"/etc/systemd/system/$SERVICE.service" <<UNIT
[Unit]
Description=Ubuntu MCP OneClick
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
User=mcp
Group=mcp
WorkingDirectory=/
EnvironmentFile=$ENV_FILE
ExecStart=$APP_DIR/venv/bin/uvicorn app.server:app --app-dir $APP_DIR --host 127.0.0.1 --port $PORT --proxy-headers --forwarded-allow-ips=127.0.0.1
Restart=on-failure
RestartSec=3
# Hardening
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=true
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictSUIDSGID=true
RestrictNamespaces=true
LockPersonality=true
MemoryDenyWriteExecute=true
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
SystemCallFilter=@system-service
CapabilityBoundingSet=
MemoryMax=256M
TasksMax=128
UMask=0077
[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  systemctl enable "$SERVICE" >/dev/null 2>&1
  systemctl restart "$SERVICE"
fi

# ---------- nginx ----------
if [[ "$NGINX" == yes && "$ACTION" == install ]]; then
  SITE="/etc/nginx/sites-available/$SERVICE"
  if [[ -e "$SITE" ]]; then cp -a "$SITE" "$SITE.bak.$(date +%s)"; fi
  cat >"$SITE" <<NGX
limit_req_zone \$binary_remote_addr zone=mcp_rl:10m rate=20r/s;
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;
    add_header X-Content-Type-Options nosniff always;
    add_header Referrer-Policy no-referrer always;
    location / {
        limit_req zone=mcp_rl burst=40 nodelay;
        client_max_body_size 5m;
        proxy_pass http://127.0.0.1:$PORT;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$remote_addr;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Connection "";
        proxy_buffering off;
        proxy_read_timeout 3600s;
    }
}
NGX
  ln -sfn "$SITE" "/etc/nginx/sites-enabled/$SERVICE"
  nginx -t
  systemctl enable nginx >/dev/null 2>&1 || true
  if systemctl is-active --quiet nginx; then
    systemctl reload nginx
  else
    systemctl start nginx || die "Nginx could not start (is port 80 free?). See: journalctl -u nginx -n 50 --no-pager"
  fi
  if [[ "$TLS" == yes ]]; then
    apt-get install -y -qq certbot python3-certbot-nginx >/dev/null
    certbot --nginx -d "$DOMAIN" --non-interactive --keep-until-expiring --agree-tos -m "$EMAIL" --redirect
  fi
fi

# ---------- verify ----------
log "Waiting for the service to become healthy"
health_check || {
  warn "Health check failed. Last log lines:"
  if [[ "$MODE" == docker ]]; then docker logs --tail 25 "$SERVICE" >&2 2>&1 || true
  else journalctl -u "$SERVICE" -n 25 --no-pager >&2 2>&1 || true; fi
  warn "Full logs: journalctl -u $SERVICE -n 100 --no-pager  |  docker logs $SERVICE"
  exit 1
}

mcp_check || die "The service is up but the authenticated MCP check failed; see the service logs."

scheme=https; [[ "$NGINX" == yes && "$TLS" == yes ]] || scheme=http
echo
log "Done."
echo "  MCP URL : $scheme://$DOMAIN/mcp"
echo "  Health  : $scheme://$DOMAIN/healthz"
echo "  Local   : 127.0.0.1:$PORT"
if [[ "${FRESH:-no}" == yes ]]; then
  echo "  Token   : $(env_get MCP_BEARER_TOKEN)"
  echo "            (shown once here; retrieve later with: sudo bash $APP_DIR/install.sh --show-token)"
fi
echo "  Manage  : sudo bash $APP_DIR/install.sh --status | --update | --rotate-token | --uninstall"
[[ "$scheme" == http && "$NGINX" == yes ]] && warn "Serving plain HTTP: the bearer token is sent unencrypted. Use TLS in production."
exit 0
