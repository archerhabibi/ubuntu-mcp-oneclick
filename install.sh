#!/usr/bin/env bash
set -Eeuo pipefail

APP_DIR="/opt/ubuntu-mcp-oneclick"
SERVICE="ubuntu-mcp-oneclick"
REPO_URL="https://github.com/archerhabibi/ubuntu-mcp-oneclick.git"
MODE=""; DOMAIN=""; EMAIL=""; NGINX="yes"; UNINSTALL="no"

usage() {
  cat <<'EOF'
Ubuntu MCP OneClick
Usage:
  sudo bash install.sh [--docker|--native] --domain mcp.example.com --email admin@example.com
  sudo bash install.sh --uninstall
Options:
  --docker       Run MCP in Docker Compose
  --native       Run MCP with Python venv + systemd
  --domain       Domain name (required)
  --email        Email for Let's Encrypt certificate (required for TLS)
  --no-nginx     Do not configure Nginx reverse proxy
  --uninstall    Remove service/container and application files
EOF
}
while (($#)); do
  case "$1" in
    --docker) MODE="docker"; shift ;;
    --native) MODE="native"; shift ;;
    --domain) DOMAIN="${2:?Missing domain}"; shift 2 ;;
    --email) EMAIL="${2:?Missing email}"; shift 2 ;;
    --no-nginx) NGINX="no"; shift ;;
    --uninstall) UNINSTALL="yes"; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1"; usage; exit 1 ;;
  esac
done
[[ $EUID -eq 0 ]] || { echo "Run with sudo/root"; exit 1; }

if [[ "$UNINSTALL" == yes ]]; then
  systemctl disable --now "$SERVICE" 2>/dev/null || true
  if command -v docker >/dev/null 2>&1 && [[ -f "$APP_DIR/compose.yaml" ]]; then
    (cd "$APP_DIR" && docker compose down --remove-orphans) || true
  fi
  rm -f "/etc/nginx/sites-enabled/$SERVICE" "/etc/nginx/sites-available/$SERVICE"
  systemctl reload nginx 2>/dev/null || true
  rm -rf "$APP_DIR" "/etc/systemd/system/$SERVICE.service" "/etc/$SERVICE.env"
  systemctl daemon-reload
  echo "Application removed. TLS certificates and system-wide Docker/Nginx packages were left untouched."
  exit 0
fi

[[ -n "$MODE" ]] || { read -rp "Install mode [docker/native]: " MODE; }
[[ "$MODE" == docker || "$MODE" == native ]] || { echo "Mode must be docker or native"; exit 1; }
[[ -n "$DOMAIN" ]] || read -rp "Domain (e.g. mcp.example.com): " DOMAIN
[[ "$DOMAIN" =~ ^([a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)+[a-zA-Z]{2,}$ ]] || { echo "Invalid domain"; exit 1; }
if [[ "$NGINX" == yes ]]; then
  [[ -n "$EMAIL" ]] || read -rp "Let's Encrypt email: " EMAIL
  [[ "$EMAIL" == *@*.* ]] || { echo "A valid email is required for TLS"; exit 1; }
fi

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl git nginx openssl
mkdir -p "$APP_DIR"
if [[ -d .git ]]; then
  cp -a . "$APP_DIR/"
else
  git clone --depth 1 "$REPO_URL" "$APP_DIR"
fi
cd "$APP_DIR"
install -d -m 0750 /var/log/"$SERVICE"
TOKEN="$(openssl rand -hex 32 2>/dev/null || head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n')"
cat >".env" <<EOF
MCP_BEARER_TOKEN=$TOKEN
MCP_DOMAIN=$DOMAIN
MCP_LOG_ROOTS=/var/log/nginx,/var/log/apache2
MCP_SERVICES=nginx,apache2,mysql,mariadb,postgresql,redis-server
EOF
chmod 600 .env
cp .env "/etc/$SERVICE.env"
chmod 600 "/etc/$SERVICE.env"

if [[ "$MODE" == docker ]]; then
  if ! docker compose version >/dev/null 2>&1; then
    apt-get install -y docker.io docker-compose-v2
    systemctl enable --now docker
  fi
  docker compose up -d --build
  cat >"/etc/systemd/system/$SERVICE.service" <<EOF
[Unit]
Description=Ubuntu MCP OneClick Docker Compose
After=docker.service
Requires=docker.service
[Service]
Type=oneshot
RemainAfterExit=yes
WorkingDirectory=$APP_DIR
ExecStart=/usr/bin/docker compose up -d
ExecStop=/usr/bin/docker compose down
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable "$SERVICE"
else
  apt-get install -y python3-venv python3-pip
  id mcp >/dev/null 2>&1 || useradd --system --home "$APP_DIR" --shell /usr/sbin/nologin mcp
  python3 -m venv "$APP_DIR/venv"
  "$APP_DIR/venv/bin/pip" install --upgrade pip
  "$APP_DIR/venv/bin/pip" install "mcp[cli]>=1.26,<2" "uvicorn[standard]>=0.30,<1" "psutil>=5.9,<7"
  chown -R mcp:mcp "$APP_DIR" /var/log/"$SERVICE"
  cat >"/etc/systemd/system/$SERVICE.service" <<EOF
[Unit]
Description=Ubuntu MCP OneClick
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
User=mcp
Group=mcp
WorkingDirectory=$APP_DIR
EnvironmentFile=/etc/$SERVICE.env
ExecStart=$APP_DIR/venv/bin/uvicorn app.server:app --host 127.0.0.1 --port 8000 --proxy-headers --forwarded-allow-ips=127.0.0.1
Restart=on-failure
RestartSec=3
NoNewPrivileges=true
PrivateTmp=true
ProtectSystem=strict
ProtectHome=true
ReadOnlyPaths=/var/log/nginx /var/log/apache2
RestrictSUIDSGID=true
UMask=0077
[Install]
WantedBy=multi-user.target
EOF
  systemctl daemon-reload
  systemctl enable --now "$SERVICE"
fi

if [[ "$NGINX" == yes ]]; then
  if [[ -e "/etc/nginx/sites-available/$SERVICE" ]]; then
    cp -a "/etc/nginx/sites-available/$SERVICE" "/etc/nginx/sites-available/$SERVICE.bak.$(date +%s)"
  fi
  cat >"/etc/nginx/sites-available/$SERVICE" <<EOF
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;
    location / {
        proxy_pass http://127.0.0.1:8000;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_buffering off;
        proxy_read_timeout 3600s;
    }
}
EOF
  ln -sfn "/etc/nginx/sites-available/$SERVICE" "/etc/nginx/sites-enabled/$SERVICE"
  nginx -t
  systemctl reload nginx
  apt-get install -y certbot python3-certbot-nginx
  certbot --nginx -d "$DOMAIN" --non-interactive --agree-tos -m "$EMAIL" --redirect
fi

echo
echo "Install finished."
echo "MCP URL: https://$DOMAIN/mcp"
echo "Health:  https://$DOMAIN/healthz"
echo "Token file: /etc/$SERVICE.env (keep secret)"
echo "Status: systemctl status $SERVICE"
echo "Logs:   journalctl -u $SERVICE -n 100 --no-pager"
echo "NOTE: This starter provides read-only diagnostics. It does not expose arbitrary shell, file writes, database mutations, or Docker socket access."
