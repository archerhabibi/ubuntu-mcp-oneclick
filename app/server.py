"""Ubuntu MCP OneClick: read-only host monitoring exposed over MCP (streamable HTTP).

Design rules:
  * Strictly read-only. No shell, no writes, no service control.
  * Deny-by-default auth: every path except /healthz needs the bearer token.
  * Every tool is allowlisted / bounded (size, count, time).
"""
from __future__ import annotations

import hmac
import os
import subprocess
import time
from collections import defaultdict, deque
from datetime import datetime, timezone
from pathlib import Path

import psutil
from mcp.server.fastmcp import FastMCP
from mcp.server.transport_security import TransportSecuritySettings
from mcp.types import ToolAnnotations
from starlette.requests import Request
from starlette.responses import JSONResponse

__version__ = "2.0.0"


def _csv(name: str, default: str) -> list[str]:
    return [x.strip() for x in os.environ.get(name, default).split(",") if x.strip()]


TOKEN = os.environ.get("MCP_BEARER_TOKEN", "")
DOMAIN = os.environ.get("MCP_DOMAIN", "localhost")
LOG_ROOTS = [Path(p).resolve() for p in _csv("MCP_LOG_ROOTS", "/var/log/nginx,/var/log/apache2")]
SERVICES = set(_csv("MCP_SERVICES", "nginx,apache2,mysql,mariadb,postgresql,redis-server"))
MAX_LOG_BYTES = 256_000
READONLY = ToolAnnotations(readOnlyHint=True, destructiveHint=False, idempotentHint=True, openWorldHint=False)

mcp = FastMCP(
    "Ubuntu MCP OneClick",
    stateless_http=True,
    json_response=True,
    transport_security=TransportSecuritySettings(
        enable_dns_rebinding_protection=True,
        allowed_hosts=[DOMAIN, f"{DOMAIN}:*", "localhost:*", "127.0.0.1:*"],
        allowed_origins=[f"https://{DOMAIN}", f"http://{DOMAIN}"],
    ),
)


def run_readonly(argv: list[str], timeout: int = 10) -> dict:
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=timeout, check=False)
        return {"exit_code": p.returncode, "stdout": p.stdout[-10_000:], "stderr": p.stderr[-2_000:]}
    except (FileNotFoundError, subprocess.TimeoutExpired, PermissionError) as e:
        return {"error": f"{type(e).__name__}: {e}"}


def _inside_log_roots(p: Path) -> bool:
    return any(p == root or root in p.parents for root in LOG_ROOTS)


@mcp.tool(annotations=READONLY)
def system_status() -> dict:
    """CPU, memory, swap, root filesystem, load average and uptime."""
    mem, swap, disk = psutil.virtual_memory(), psutil.swap_memory(), psutil.disk_usage("/")
    return {
        "host": os.uname().nodename,
        "time_utc": datetime.now(timezone.utc).isoformat(),
        "cpu_count": psutil.cpu_count(),
        "cpu_percent": psutil.cpu_percent(interval=0.5),
        "memory": {"total": mem.total, "used": mem.used, "percent": mem.percent},
        "swap": {"total": swap.total, "used": swap.used, "percent": swap.percent},
        "root_disk": {"total": disk.total, "used": disk.used, "percent": disk.percent},
        "load_average": list(os.getloadavg()),
        "uptime_seconds": int(time.time() - psutil.boot_time()),
    }


@mcp.tool(annotations=READONLY)
def disk_usage() -> list[dict]:
    """Usage for every real mounted filesystem."""
    out = []
    for part in psutil.disk_partitions(all=False):
        try:
            u = psutil.disk_usage(part.mountpoint)
        except OSError:
            continue
        out.append({"mount": part.mountpoint, "device": part.device, "fstype": part.fstype,
                    "total": u.total, "used": u.used, "percent": u.percent})
    return out


@mcp.tool(annotations=READONLY)
def top_processes(limit: int = 10, sort_by: str = "memory") -> list[dict]:
    """Top processes by 'memory' or 'cpu' (limit 1-50). Command lines are not exposed."""
    if sort_by not in ("memory", "cpu"):
        raise ValueError("sort_by must be 'memory' or 'cpu'")
    n = max(1, min(int(limit), 50))
    if sort_by == "cpu":
        # The first cpu_percent() reading of a process is always 0.0: prime, wait, then read.
        for p in psutil.process_iter(["cpu_percent"]):
            pass
        time.sleep(0.5)
    procs = list(psutil.process_iter(["pid", "name", "username", "memory_percent", "cpu_percent"]))
    key = "memory_percent" if sort_by == "memory" else "cpu_percent"
    procs.sort(key=lambda p: p.info.get(key) or 0, reverse=True)
    return [{**p.info, "memory_percent": round(p.info.get("memory_percent") or 0, 2)} for p in procs[:n]]


@mcp.tool(annotations=READONLY)
def network_listeners() -> list[dict]:
    """TCP sockets currently in LISTEN state (address and port only)."""
    seen, out = set(), []
    try:
        conns = psutil.net_connections(kind="tcp")
    except psutil.AccessDenied:
        return [{"error": "access denied"}]
    for c in conns:
        if c.status == psutil.CONN_LISTEN and c.laddr:
            k = (c.laddr.ip, c.laddr.port)
            if k not in seen:
                seen.add(k)
                out.append({"address": c.laddr.ip, "port": c.laddr.port})
    return sorted(out, key=lambda x: x["port"])


@mcp.tool(annotations=READONLY)
def service_status() -> dict:
    """systemd 'is-active' state for the configured service allowlist."""
    return {name: run_readonly(["systemctl", "is-active", name]) for name in sorted(SERVICES)}


@mcp.tool(annotations=READONLY)
def service_logs(service: str, lines: int = 80) -> dict:
    """Recent journal entries for an allowlisted service (max 200 lines)."""
    if service not in SERVICES:
        raise ValueError("Service is not allowlisted")
    n = max(1, min(int(lines), 200))
    return run_readonly(["journalctl", "-u", service, "-n", str(n), "--no-pager", "-o", "short-iso"])


@mcp.tool(annotations=READONLY)
def list_log_files() -> list[dict]:
    """Regular files available under the configured log roots."""
    out = []
    for root in LOG_ROOTS:
        if not root.is_dir():
            continue
        for f in sorted(root.rglob("*")):
            try:
                if f.is_file() and not f.is_symlink():
                    out.append({"path": str(f), "size": f.stat().st_size})
            except OSError:
                continue
    return out[:500]


@mcp.tool(annotations=READONLY)
def read_log_file(path: str, tail_lines: int = 200) -> dict:
    """Last N lines (max 1000) of a log under the configured roots; reads at most 256 KB from the end."""
    p = Path(path).resolve(strict=True)
    if not _inside_log_roots(p):
        raise ValueError("Path outside configured log roots")
    if not p.is_file():
        raise ValueError("Not a regular file")
    n = max(1, min(int(tail_lines), 1000))
    size = p.stat().st_size
    with p.open("rb") as fh:
        fh.seek(max(0, size - MAX_LOG_BYTES))
        data = fh.read(MAX_LOG_BYTES)
    text = data.decode("utf-8", errors="replace")
    lines = text.splitlines()[-n:]
    return {"path": str(p), "size": size, "truncated": size > MAX_LOG_BYTES, "content": "\n".join(lines)}


@mcp.tool(annotations=READONLY)
def webserver_config_test(server: str = "nginx") -> dict:
    """Syntax test for Nginx or Apache (needs read access to their config)."""
    commands = {"nginx": ["nginx", "-t"], "apache": ["apache2ctl", "configtest"]}
    if server not in commands:
        raise ValueError("server must be nginx or apache")
    result = run_readonly(commands[server])
    # Unprivileged runs can exit non-zero on the pid/log files even when the syntax itself is fine.
    output = result.get("stdout", "") + result.get("stderr", "")
    result["syntax_ok"] = "syntax is ok" in output or "Syntax OK" in output
    return result


@mcp.custom_route("/healthz", methods=["GET"])
async def health(_request: Request) -> JSONResponse:
    return JSONResponse({"ok": True, "service": "ubuntu-mcp-oneclick", "version": __version__})


class BearerGate:
    """Pure-ASGI auth. Deny-by-default; only /healthz is public. Throttles repeated failures per client."""

    PUBLIC = {"/healthz"}
    MAX_FAILS, WINDOW, MAX_CLIENTS = 20, 60.0, 4096

    def __init__(self, app, token: str):
        self.app, self.token = app, token.encode()
        self.fails: dict[str, deque] = defaultdict(deque)

    def _client(self, scope) -> str:
        c = scope.get("client")
        return c[0] if c else "unknown"

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http" or scope.get("path") in self.PUBLIC:
            return await self.app(scope, receive, send)
        supplied = dict(scope.get("headers", [])).get(b"authorization", b"")
        if self.token and hmac.compare_digest(supplied, b"Bearer " + self.token):
            # A valid token is never throttled, so a stranger behind the same proxy cannot lock you out.
            return await self.app(scope, receive, send)
        who, now = self._client(scope), time.monotonic()
        if len(self.fails) >= self.MAX_CLIENTS:
            self.fails.clear()
        q = self.fails[who]
        while q and now - q[0] > self.WINDOW:
            q.popleft()
        if len(q) >= self.MAX_FAILS:
            resp = JSONResponse({"error": "Too many failed attempts"}, status_code=429, headers={"Retry-After": "60"})
        else:
            q.append(now)
            resp = JSONResponse({"error": "Unauthorized"}, status_code=401, headers={"WWW-Authenticate": "Bearer"})
        return await resp(scope, receive, send)


def build_app(token: str | None = None):
    token = TOKEN if token is None else token
    if not token or len(token) < 32:
        raise RuntimeError("MCP_BEARER_TOKEN is required (>= 32 chars)")
    application = mcp.streamable_http_app()
    application.add_middleware(BearerGate, token=token)
    return application


app = build_app() if TOKEN else None
if app is None and os.environ.get("MCP_ALLOW_IMPORT_WITHOUT_TOKEN") != "1":
    raise RuntimeError("MCP_BEARER_TOKEN is required")
