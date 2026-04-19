from fastapi import FastAPI, Depends
from fastapi.testclient import TestClient
from ledger_server.auth import require_auth


def _make_app(env_setup) -> FastAPI:
    app = FastAPI()

    @app.get("/protected")
    def protected(_=Depends(require_auth)) -> dict:
        return {"ok": True}

    return app


def test_missing_token_returns_401(env_setup):
    client = TestClient(_make_app(env_setup))
    r = client.get("/protected")
    assert r.status_code == 401


def test_wrong_token_returns_401(env_setup):
    client = TestClient(_make_app(env_setup))
    r = client.get("/protected", headers={"X-Auth-Token": "wrong"})
    assert r.status_code == 401


def test_correct_token_returns_200(env_setup, auth_token):
    client = TestClient(_make_app(env_setup))
    r = client.get("/protected", headers={"X-Auth-Token": auth_token})
    assert r.status_code == 200
    assert r.json() == {"ok": True}
