from ledger_server.config import Settings


def test_settings_reads_env(monkeypatch, tmp_path):
    monkeypatch.setenv("LEDGER_AUTH_TOKEN", "secret-xyz")
    monkeypatch.setenv("LEDGER_DB_PATH", str(tmp_path / "t.db"))
    monkeypatch.setenv("LEDGER_HOST", "0.0.0.0")
    monkeypatch.setenv("LEDGER_PORT", "9999")
    s = Settings()
    assert s.auth_token == "secret-xyz"
    assert s.db_path == str(tmp_path / "t.db")
    assert s.host == "0.0.0.0"
    assert s.port == 9999


def test_settings_defaults(monkeypatch, tmp_path):
    monkeypatch.setenv("LEDGER_AUTH_TOKEN", "dev")
    monkeypatch.setenv("LEDGER_DB_PATH", str(tmp_path / "t.db"))
    monkeypatch.delenv("LEDGER_HOST", raising=False)
    monkeypatch.delenv("LEDGER_PORT", raising=False)
    s = Settings()
    assert s.host == "127.0.0.1"
    assert s.port == 8000


def test_settings_reads_mlx_model(monkeypatch, tmp_path):
    monkeypatch.setenv("LEDGER_AUTH_TOKEN", "x")
    monkeypatch.setenv("LEDGER_DB_PATH", str(tmp_path / "t.db"))
    monkeypatch.setenv("LEDGER_MLX_MODEL", "mlx-community/My-Model-8bit")
    from ledger_server.config import Settings
    s = Settings()
    assert s.mlx_model == "mlx-community/My-Model-8bit"


def test_settings_mlx_model_has_default(monkeypatch, tmp_path):
    monkeypatch.setenv("LEDGER_AUTH_TOKEN", "x")
    monkeypatch.setenv("LEDGER_DB_PATH", str(tmp_path / "t.db"))
    monkeypatch.delenv("LEDGER_MLX_MODEL", raising=False)
    from ledger_server.config import Settings
    s = Settings()
    # 默认填作者实际有的 Qwen3.5-9B-8bit（VLM，走 text-only 路径）
    assert s.mlx_model == "mlx-community/qwen3.5-9b-8bit"
