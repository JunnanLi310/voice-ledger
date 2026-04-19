"""CSV 导出 endpoint 测试。"""
from __future__ import annotations

import io
import csv

from fastapi.testclient import TestClient


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def _seed_basic(c) -> tuple[str, str, str]:
    """建一个 CNY 账户 + 1 个 expense 分类 + 2 笔 entry。返回 (acct_id, cat_id, _) 备用。"""
    acct = c.post("/accounts", json={"name": "招商", "type": "bank", "currency": "CNY"}).json()["id"]
    cat = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]
    c.post("/entries/manual", json={
        "type": "expense", "amount": 25.5, "currency": "CNY",
        "account_id": acct, "category_id": cat, "merchant": "瑞幸",
        "note": "拿铁,回家路上", "occurred_at": 1_700_000_100,
    })
    c.post("/entries/manual", json={
        "type": "expense", "amount": 88.0, "currency": "CNY",
        "account_id": acct, "category_id": cat, "merchant": "海底捞",
        "occurred_at": 1_700_000_500,
    })
    return acct, cat, ""


def test_export_csv_returns_all_entries_with_header(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    _seed_basic(c)
    r = c.get("/export/csv")
    assert r.status_code == 200
    assert r.headers["content-type"].startswith("text/csv")
    assert "attachment" in r.headers["content-disposition"]

    body = r.text
    assert body.startswith("\ufeff"), "Excel 友好的 UTF-8 BOM 必须在头部"
    reader = csv.reader(io.StringIO(body.lstrip("\ufeff")))
    rows = list(reader)
    assert rows[0] == [
        "id", "occurred_at", "type", "account", "counter_account", "category",
        "amount", "currency", "fx_rate", "amount_cny", "merchant", "note",
        "status", "source",
    ]
    assert len(rows) == 3  # header + 2 entries

    # 倒序：海底捞 (1_700_000_500) 在前
    assert rows[1][3] == "招商"
    assert rows[1][5] == "餐饮"
    assert rows[1][6] == "88.00"
    assert rows[1][10] == "海底捞"
    assert rows[2][10] == "瑞幸"
    assert rows[2][11] == "拿铁,回家路上"  # 含逗号被 csv 模块正确转义


def test_export_csv_respects_since_until(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    _seed_basic(c)
    r = c.get("/export/csv", params={"since": 1_700_000_300, "until": 1_700_000_999})
    body = r.text.lstrip("\ufeff")
    rows = list(csv.reader(io.StringIO(body)))
    assert len(rows) == 2  # header + 海底捞
    assert rows[1][10] == "海底捞"


def test_export_csv_handles_transfer_and_missing_fields(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    a1 = c.post("/accounts", json={"name": "现金", "type": "cash", "currency": "CNY"}).json()["id"]
    a2 = c.post("/accounts", json={"name": "招商", "type": "bank", "currency": "CNY"}).json()["id"]
    c.post("/entries/manual", json={
        "type": "transfer", "amount": 1000, "currency": "CNY",
        "account_id": a1, "counter_account_id": a2,
        "occurred_at": 1_700_000_100,
    })
    r = c.get("/export/csv")
    rows = list(csv.reader(io.StringIO(r.text.lstrip("\ufeff"))))
    assert len(rows) == 2
    # transfer 行：account=现金 / counter_account=招商 / category 为空
    assert rows[1][2] == "transfer"
    assert rows[1][3] == "现金"
    assert rows[1][4] == "招商"
    assert rows[1][5] == ""


def test_export_csv_without_auth_rejected(env_setup):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    r = c.get("/export/csv")
    assert r.status_code == 401
