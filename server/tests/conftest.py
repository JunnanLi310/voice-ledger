import pytest


@pytest.fixture
def auth_token() -> str:
    return "test-token-abc"


@pytest.fixture
def tmp_db_path(tmp_path) -> str:
    return str(tmp_path / "test_ledger.db")


@pytest.fixture
def env_setup(monkeypatch, auth_token, tmp_db_path):
    from ledger_server.config import get_settings
    monkeypatch.setenv("LEDGER_AUTH_TOKEN", auth_token)
    monkeypatch.setenv("LEDGER_DB_PATH", tmp_db_path)
    monkeypatch.setenv("LEDGER_HOST", "127.0.0.1")
    monkeypatch.setenv("LEDGER_PORT", "8000")
    get_settings.cache_clear()
    yield
    get_settings.cache_clear()
