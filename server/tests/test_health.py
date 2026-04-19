from fastapi.testclient import TestClient


def test_health_ok(env_setup):
    from ledger_server.app import create_app
    app = create_app()
    client = TestClient(app)
    r = client.get("/health")
    assert r.status_code == 200
    body = r.json()
    assert body["status"] == "ok"
    assert "version" in body
    # 未经 lifespan 启动的 app.state.llm_available 默认 False → "fallback"
    assert body["llm"] in ("loaded", "fallback")
