"""M6 R1: categories 表加 icon_name / icon_color 列的测试."""
import sqlite3
from pathlib import Path

from ledger_server.db import init_db


def test_migration_adds_icon_columns(tmp_path: Path) -> None:
    db_path = tmp_path / "test.db"
    init_db(str(db_path))
    conn = sqlite3.connect(db_path)
    try:
        cols = {row[1] for row in conn.execute("PRAGMA table_info(categories)")}
        assert "icon_name" in cols, "migration 006 should add icon_name column"
        assert "icon_color" in cols, "migration 006 should add icon_color column"
    finally:
        conn.close()


def test_can_insert_category_with_icons(tmp_path: Path) -> None:
    db_path = tmp_path / "test.db"
    init_db(str(db_path))
    conn = sqlite3.connect(db_path)
    try:
        conn.execute(
            "INSERT INTO categories (id, name, kind, is_archived, icon_name, icon_color) "
            "VALUES (?, ?, ?, 0, ?, ?)",
            ("cat-test", "Food", "expense", "fork.knife", "orange"),
        )
        conn.commit()
        row = conn.execute(
            "SELECT icon_name, icon_color FROM categories WHERE id = 'cat-test'"
        ).fetchone()
        assert row == ("fork.knife", "orange")
    finally:
        conn.close()
