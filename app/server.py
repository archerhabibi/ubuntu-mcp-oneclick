"""One-click Ubuntu MCP starter: read-only host monitoring and allowlisted diagnostics."""
import hmac
import os
import subprocess
from datetime import datetime, timezone
from pathlib import Path

import psutil
from mcp.server.fastmcp import FastMCP
from mcp.server.transport_security import TransportSecuritySettings
from starlette.responses import JSONResponse
from starlette.routing import Route

TOKEN = os.environ.get("MCP_BEARER_TOKEN", "")
DOMAIN = os.environ.get("MCP_DOMAIN", "localhost")
LOG_ROOTS = [Path(p).resolve() for p in os.environ.get("MCP_LOG_ROOTS", "/var/log/nginx,/var/log/apache2").split(",") if p]
SERVICES = set(os.environ.get("MCP_SERVICES", "nginx,apache2,mysql,mariadb,postgresql,redis-server").split(","))

mcp = FastMCP("Ubuntu MCP OneClick")

def run_readonly(argv):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=10, check=False)
        return {"exit_code": p.returncode, "stdout": p.stdout[-10000:], "stderr": p.stderr[-2000:]}
    except (FileNotFoundError, subprocess.TimeoutExpired) as e:
        return {"error": str(e)}

@mcp.tool()
def system_status() -> dict:
    """CPU, memory, root filesystem, load and uptime."""
    mem, disk = psutil.virtual_memory(), psutil.disk_usage("/")
    return {
        "host": os.uname().nodename,
        "time_utc": datetime.now(timezone.utc).isoformat(),
        "cpu_percent": psutil.cpu_percent(interval=0.5),
        "memory": {"total": mem.total, "used": mem.used, "percent": mem.percent},
        "root_disk": {"total": disk.total, "used": disk.used, "percent": disk.percent},
        "load_average": list(os.getloadavg()),
        "uptime_seconds": int(datetime.now().timestamp() - psutil.boot_time()),
    }

@mcp.tool()
def service_status() -> dict:
    """Read systemd status for the small configured service allowlist."""
    return {name: run_readonly(["systemctl", "is-active", name]) for name in sorted(SERVICES)}

@mcp.tool()
def service_logs(service: str, lines: int = 80) -> dict:
    """Read recent journal entries for an allowlisted service (max 200 lines)."""
    if service not in SERVICES:
        raise ValueError("Service is not allowlisted")
    n = max(1, min(int(lines), 200))
    return run_readonly(["journalctl", "-u", service, "-n", str(n), "--no-pager", "-o", "short-iso"])

@mcp.tool()
def read_log_file(path: str) -> dict:
    """Read a text log under /var/log/nginx or /var/log/apache2; max 256 KB."""
    p = Path(path).resolve(strict=True)
    if not any(p == root or root in p.parents for root in LOG_ROOTS):
        raise ValueError("Path outside configured log roots")
    if not p.is_file() or p.stat().st_size > 256_000:
        raise ValueError("Not a regular file or file exceeds 256 KB")
    return {"path": str(p), "content": p.read_text(encoding="utf-8", errors="replace")}

@mcp.tool()
def webserver_config_test(server: str = "nginx") -> dict:
    """Run a read-only syntax test for Nginx or Apache."""
    commands = {"nginx": ["nginx", "-t"], "apache": ["apache2ctl", "configtest"]}
    if server not in commands:
        raise ValueError("server must be nginx or apache")
    return run_readonly(commands[server])

async def health(_request):
    return JSONResponse({"ok": True, "service": "ubuntu-mcp-oneclick"})

class BearerGate:
    def __init__(self, app, token):
        self.app, self.token = app, token.encode()
    async def __call__(self, scope, receive, send):
        if scope["type"] == "http" and scope.get("path") == "/mcp":
            supplied = dict(scope.get("headers", [])).get(b"authorization", b"")
            if not self.token or not hmac.compare_digest(supplied, b"Bearer " + self.token):
                response = JSONResponse({"error": "Unauthorized"}, status_code=401,
                                         headers={"WWW-Authenticate": "Bearer"})
                return await response(scope, receive, send)
        return await self.app(scope, receive, send)

if not TOKEN:
    raise RuntimeError("MCP_BEARER_TOKEN is required")
app = mcp.streamable_http_app(
    transport_security=TransportSecuritySettings(
        allowed_hosts=[DOMAIN, f"{DOMAIN}:*"],
        allowed_origins=[f"https://{DOMAIN}", f"http://{DOMAIN}"],
    ),
    custom_starlette_routes=[Route("/healthz", health, methods=["GET"])],
)
app.add_middleware(BearerGate, token=TOKEN)
