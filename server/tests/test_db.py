import sqlite3
from pathlib import Path
from ledger_server.db import connect, init_db


def test_init_db_creates_tables(tmp_path):
    db_path = tmp_path / "t.db"
    init_db(str(db_path))

    conn = sqlite3.connect(str(db_path))
    cur = conn.cursor()
    cur.execute("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name;")
    tables = [row[0] for row in cur.fetchall()]
    conn.close()

    assert "accounts" in tables
    assert "categories" in tables
    assert "entries" in tables


def test_connect_enables_foreign_keys(tmp_path):
    db_path = tmp_path / "t.db"
    init_db(str(db_path))
    conn = connect(str(db_path))
    cur = conn.execute("PRAGMA foreign_keys;")
    assert cur.fetchone()[0] == 1
    conn.close()


def test_entries_check_transfer_requires_counter(tmp_path):
    db_path = tmp_path / "t.db"
    init_db(str(db_path))
    conn = connect(str(db_path))
    # 先建一个账户以满足 FK
    conn.execute(
        "INSERT INTO accounts (id, name, type, currency, initial_balance, is_archived, created_at, updated_at)"
        " VALUES ('a1','支付宝','payment','CNY',0,0,0,0)"
    )
    # 插入 transfer 但缺少 counter_account_id 应当失败
    import pytest
    with pytest.raises(sqlite3.IntegrityError):
        conn.execute(
            "INSERT INTO entries (id,type,amount,currency,account_id,occurred_at,created_at)"
            " VALUES ('e1','transfer',10,'CNY','a1',0,0)"
        )
    conn.close()
