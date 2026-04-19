"""LLM suggested_category 审批 endpoint 测试。"""
from __future__ import annotations

import uuid

from fastapi.testclient import TestClient


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def _seed_entries_with_suggestion(env_setup) -> str:
    """直接 INSERT 几条 entry 带 suggested_category。返回 account_id 给后续用。"""
    from ledger_server.config import get_settings
    from ledger_server.db import connect, init_db
    init_db(get_settings().db_path)
    conn = connect(get_settings().db_path)

    acct = str(uuid.uuid4())
    conn.execute(
        "INSERT INTO accounts (id, name, type, currency, initial_balance, is_archived,"
        " created_at, updated_at) VALUES (?, '招商', 'bank', 'CNY', 0, 0, 100, 100)",
        (acct,),
    )

    def add(eid: str, amount: float, merchant: str, suggested: str | None, type_: str = "expense"):
        conn.execute(
            "INSERT INTO entries (id, type, amount, currency, account_id, counter_account_id,"
            " category_id, merchant, note, occurred_at, created_at, status, source,"
            " suggested_category, raw_text, llm_meta, fx_rate_to_base)"
            " VALUES (?, ?, ?, 'CNY', ?, NULL, NULL, ?, NULL, ?, ?, 'confirmed', 'voice',"
            " ?, NULL, NULL, 1.0)",
            (eid, type_, amount, acct, merchant, 1_700_000_000, 1_700_000_000, suggested),
        )

    add("e1", 35.5, "美团",      "外卖")
    add("e2", 28.0, "饿了么",    "外卖")
    add("e3", 12.0, "瑞幸",      "咖啡")
    add("e4", 88.0, "海底捞",    None)
    conn.commit()
    conn.close()
    return acct


def test_list_suggestions_groups_by_name(env_setup, auth_token):
    _seed_entries_with_suggestion(env_setup)
    c = _client(env_setup, auth_token)
    r = c.get("/categories/suggestions")
    assert r.status_code == 200
    body = r.json()
    groups = {g["suggested_name"]: g for g in body["groups"]}
    assert set(groups.keys()) == {"外卖", "咖啡"}
    assert groups["外卖"]["count"] == 2
    assert groups["咖啡"]["count"] == 1
    assert len(groups["外卖"]["sample_entries"]) == 2


def test_approve_creates_new_category_and_merges(env_setup, auth_token):
    _seed_entries_with_suggestion(env_setup)
    c = _client(env_setup, auth_token)
    r = c.post("/categories/suggestions/approve", json={
        "suggested_name": "外卖",
        "target_category_id": None,
        "new_category_kind": "expense",
    })
    assert r.status_code == 200
    body = r.json()
    assert body["merged"] == 2
    new_cat_id = body["category_id"]

    # 新分类已建
    cats = {c2["name"]: c2 for c2 in c.get("/categories").json()}
    assert "外卖" in cats
    assert cats["外卖"]["id"] == new_cat_id

    # 被合并的 entries.suggested_category 已清空, category_id 已设置
    remaining = c.get("/categories/suggestions").json()["groups"]
    assert {g["suggested_name"] for g in remaining} == {"咖啡"}


def test_approve_into_existing_category(env_setup, auth_token):
    _seed_entries_with_suggestion(env_setup)
    c = _client(env_setup, auth_token)
    target = c.post("/categories", json={"name": "外卖支出", "kind": "expense"}).json()["id"]
    r = c.post("/categories/suggestions/approve", json={
        "suggested_name": "外卖",
        "target_category_id": target,
    })
    assert r.status_code == 200
    assert r.json()["category_id"] == target
    assert r.json()["merged"] == 2


def test_approve_unknown_target_category_404(env_setup, auth_token):
    _seed_entries_with_suggestion(env_setup)
    c = _client(env_setup, auth_token)
    r = c.post("/categories/suggestions/approve", json={
        "suggested_name": "外卖",
        "target_category_id": "no-such-id",
    })
    assert r.status_code == 404


def test_approve_new_requires_kind(env_setup, auth_token):
    _seed_entries_with_suggestion(env_setup)
    c = _client(env_setup, auth_token)
    r = c.post("/categories/suggestions/approve", json={
        "suggested_name": "外卖",
        "target_category_id": None,
    })
    assert r.status_code == 422


def test_approve_reuses_existing_same_name_kind(env_setup, auth_token):
    _seed_entries_with_suggestion(env_setup)
    c = _client(env_setup, auth_token)
    pre = c.post("/categories", json={"name": "外卖", "kind": "expense"}).json()["id"]
    r = c.post("/categories/suggestions/approve", json={
        "suggested_name": "外卖",
        "target_category_id": None,
        "new_category_kind": "expense",
    })
    assert r.status_code == 200
    assert r.json()["category_id"] == pre  # 复用已存在,不建重复


def test_dismiss_clears_without_assigning_category(env_setup, auth_token):
    _seed_entries_with_suggestion(env_setup)
    c = _client(env_setup, auth_token)
    r = c.post("/categories/suggestions/dismiss", json={"suggested_name": "外卖"})
    assert r.status_code == 200
    assert r.json()["dismissed"] == 2
    remaining = c.get("/categories/suggestions").json()["groups"]
    assert {g["suggested_name"] for g in remaining} == {"咖啡"}


def test_suggestions_endpoints_require_auth(env_setup):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    assert c.get("/categories/suggestions").status_code == 401
    assert c.post("/categories/suggestions/approve",
                  json={"suggested_name": "x"}).status_code == 401
    assert c.post("/categories/suggestions/dismiss",
                  json={"suggested_name": "x"}).status_code == 401
