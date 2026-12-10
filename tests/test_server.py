import os
import pytest

os.environ["MCP_BEARER_TOKEN"] = "t" * 64
os.environ["MCP_DOMAIN"] = "mcp.example.com"

from starlette.testclient import TestClient  # noqa: E402
from app import server  # noqa: E402

H = {"Authorization": "Bearer " + "t" * 64, "Host": "mcp.example.com",
     "Accept": "application/json, text/event-stream", "Content-Type": "application/json"}


def rpc(client, method, params=None, headers=H):
    return client.post("/mcp", headers=headers, json={"jsonrpc": "2.0", "id": 1, "method": method, "params": params or {}})


@pytest.fixture(scope="module")
def client():
    with TestClient(server.app, base_url="http://mcp.example.com") as c:
        yield c


def test_health_is_public(client):
    assert client.get("/healthz").json()["ok"] is True


def test_mcp_requires_token(client):
    assert client.post("/mcp").status_code == 401
    bad = {**H, "Authorization": "Bearer wrong"}
    assert rpc(client, "tools/list", headers=bad).status_code == 401


def test_unknown_paths_are_gated(client):
    assert client.get("/anything").status_code == 401


def test_rejects_foreign_host(client):
    assert rpc(client, "tools/list", headers={**H, "Host": "evil.com"}).status_code == 421


def test_lists_only_readonly_tools(client):
    tools = rpc(client, "tools/list").json()["result"]["tools"]
    assert len(tools) >= 9
    assert all(t["annotations"]["readOnlyHint"] for t in tools)


def test_system_status_call(client):
    r = rpc(client, "tools/call", {"name": "system_status", "arguments": {}}).json()
    assert not r["result"].get("isError")


def test_failed_auth_is_throttled():
    from starlette.applications import Starlette
    from starlette.responses import PlainTextResponse
    from starlette.routing import Route

    async def ok(_):
        return PlainTextResponse("ok")

    app = Starlette(routes=[Route("/mcp", ok, methods=["GET", "POST"])])
    app.add_middleware(server.BearerGate, token="t" * 64)
    c = TestClient(app)
    codes = [c.post("/mcp").status_code for _ in range(25)]
    assert codes[0] == 401 and 429 in codes
    good = c.post("/mcp", headers={"Authorization": "Bearer " + "t" * 64})
    assert good.status_code == 200  # the real owner is never locked out


def test_log_path_confined(tmp_path, monkeypatch):
    root = tmp_path / "logs"; root.mkdir()
    (root / "a.log").write_text("\n".join(f"l{i}" for i in range(50)))
    secret = tmp_path / "secret.txt"; secret.write_text("x")
    (root / "link").symlink_to(secret)
    monkeypatch.setattr(server, "LOG_ROOTS", [root.resolve()])
    out = server.read_log_file(str(root / "a.log"), tail_lines=5)
    assert out["content"].splitlines() == [f"l{i}" for i in range(45, 50)]
    with pytest.raises(ValueError):
        server.read_log_file(str(secret))
    with pytest.raises(ValueError):
        server.read_log_file(str(root / "link"))
    with pytest.raises(ValueError):
        server.read_log_file(str(root / ".." / "secret.txt"))


def test_service_allowlist():
    with pytest.raises(ValueError):
        server.service_logs("sshd")
    with pytest.raises(ValueError):
        server.webserver_config_test("bash")


def test_top_processes_by_cpu_is_primed():
    rows = server.top_processes(limit=5, sort_by="cpu")
    assert 1 <= len(rows) <= 5


def test_config_test_reports_syntax(monkeypatch):
    monkeypatch.setattr(server, "run_readonly", lambda argv: {"exit_code": 1, "stdout": "", "stderr": "syntax is ok"})
    assert server.webserver_config_test("nginx")["syntax_ok"] is True
