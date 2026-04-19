from fastapi.testclient import TestClient


def _client(env_setup, auth_token):
    from ledger_server.app import create_app
    c = TestClient(create_app())
    c.headers.update({"X-Auth-Token": auth_token})
    return c


def test_create_and_list_category(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    r = c.post("/categories", json={"name": "餐饮", "kind": "expense"})
    assert r.status_code == 200
    cid = r.json()["id"]

    r2 = c.get("/categories")
    assert r2.status_code == 200
    lst = r2.json()
    assert len(lst) == 1
    assert lst[0]["name"] == "餐饮"


def test_same_name_different_kind_allowed(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    assert c.post("/categories", json={"name": "其他", "kind": "expense"}).status_code == 200
    # 同名但 kind 不同，应当允许
    assert c.post("/categories", json={"name": "其他", "kind": "income"}).status_code == 200


def test_same_name_same_kind_conflict(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    c.post("/categories", json={"name": "餐饮", "kind": "expense"})
    r = c.post("/categories", json={"name": "餐饮", "kind": "expense"})
    assert r.status_code == 409


def test_patch_category(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    cid = c.post("/categories", json={"name": "餐饮", "kind": "expense"}).json()["id"]
    r = c.patch(f"/categories/{cid}", json={"is_archived": True})
    assert r.status_code == 200
    assert r.json()["is_archived"] is True


def test_seed_defaults_inserts_all_into_empty_db(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    r = c.post("/categories/seed_defaults")
    assert r.status_code == 200
    added = r.json()["added"]
    # M5c+M5d：15 expense + 7 income = 22
    assert added == 22

    lst = c.get("/categories").json()
    assert len(lst) == 22
    expense_names = {x["name"] for x in lst if x["kind"] == "expense"}
    assert "餐饮" in expense_names
    assert "余额调整" in expense_names
    assert "投资买入" in expense_names
    income_names = {x["name"] for x in lst if x["kind"] == "income"}
    assert "工资" in income_names
    assert "余额调整" in income_names
    assert "投资卖出" in income_names


def test_seed_defaults_idempotent(env_setup, auth_token):
    c = _client(env_setup, auth_token)
    c.post("/categories", json={"name": "餐饮", "kind": "expense"})
    # 其他 21 条应被加，餐饮不重复
    r = c.post("/categories/seed_defaults")
    assert r.status_code == 200
    assert r.json()["added"] == 21

    # 再 seed 一次：全部已存在，0 新增
    r2 = c.post("/categories/seed_defaults")
    assert r2.json()["added"] == 0


def test_seed_defaults_stores_descriptions(env_setup, auth_token):
    """description 字段要能被写入并通过 list 可见（即便 API 不显式返回,也可通过 prompt 调用路径读到）。"""
    from ledger_server.db import connect
    from ledger_server.config import get_settings
    c = _client(env_setup, auth_token)
    c.post("/categories/seed_defaults")

    conn = connect(get_settings().db_path)
    row = conn.execute(
        "SELECT description FROM categories WHERE name = ? AND kind = ?",
        ("餐饮", "expense"),
    ).fetchone()
    conn.close()
    assert row is not None
    assert "堂食" in row["description"]


# -------- M6 R1: icon 字段端到端 --------


def test_category_in_accepts_icon_fields():
    """CategoryIn 模型暴露 icon_name 和 icon_color 字段."""
    from ledger_server.models import CategoryIn
    c = CategoryIn(name="餐饮", kind="expense", icon_name="fork.knife", icon_color="orange")
    assert c.icon_name == "fork.knife"
    assert c.icon_color == "orange"


def test_category_out_has_icon_fields():
    """CategoryOut 模型暴露 icon_name 和 icon_color 字段."""
    from ledger_server.models import CategoryOut
    c = CategoryOut(
        id="cat-1", name="餐饮", kind="expense", is_archived=False,
        icon_name="fork.knife", icon_color="orange",
    )
    assert c.icon_name == "fork.knife"
    assert c.icon_color == "orange"


def test_category_icon_fields_optional():
    """未传 icon 时字段为 None."""
    from ledger_server.models import CategoryIn, CategoryOut
    i = CategoryIn(name="Old", kind="expense")
    assert i.icon_name is None and i.icon_color is None
    o = CategoryOut(id="x", name="Old", kind="expense", is_archived=False)
    assert o.icon_name is None and o.icon_color is None


def test_post_category_accepts_and_returns_icon(env_setup, auth_token):
    """POST /categories 接受 icon_name/icon_color 并在响应里回带."""
    c = _client(env_setup, auth_token)
    r = c.post(
        "/categories",
        json={
            "name": "测试",
            "kind": "expense",
            "icon_name": "star.fill",
            "icon_color": "yellow",
        },
    )
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["icon_name"] == "star.fill"
    assert body["icon_color"] == "yellow"

    # GET 也要返回
    lst = c.get("/categories").json()
    target = next(x for x in lst if x["name"] == "测试")
    assert target["icon_name"] == "star.fill"
    assert target["icon_color"] == "yellow"


def test_patch_category_updates_icon(env_setup, auth_token):
    """PATCH /categories/{id} 可修改 icon 字段."""
    c = _client(env_setup, auth_token)
    cid = c.post("/categories", json={"name": "Temp", "kind": "expense"}).json()["id"]
    r = c.patch(f"/categories/{cid}", json={"icon_name": "leaf.fill", "icon_color": "green"})
    assert r.status_code == 200
    assert r.json()["icon_name"] == "leaf.fill"
    assert r.json()["icon_color"] == "green"


def test_seed_categories_all_have_icons():
    """Seed 的每条默认分类都必须提供 icon_name 和 icon_color."""
    from ledger_server.categories_seed import DEFAULT_CATEGORIES
    for cat in DEFAULT_CATEGORIES:
        assert cat.icon_name, f"{cat.name}/{cat.kind} missing icon_name"
        assert cat.icon_color, f"{cat.name}/{cat.kind} missing icon_color"


def test_seed_icons_use_valid_colors():
    """icon_color 只能是允许的 SwiftUI 系统色 token."""
    from ledger_server.categories_seed import DEFAULT_CATEGORIES
    allowed = {
        "red", "orange", "yellow", "green", "mint", "teal", "cyan",
        "blue", "indigo", "purple", "pink", "brown", "gray",
    }
    for cat in DEFAULT_CATEGORIES:
        assert cat.icon_color in allowed, (
            f"{cat.name}/{cat.kind} has invalid icon_color '{cat.icon_color}'"
        )


def test_seed_writes_icons_to_db(env_setup, auth_token):
    """POST /categories/seed_defaults 之后 GET 回来每条都带 icon."""
    c = _client(env_setup, auth_token)
    c.post("/categories/seed_defaults")
    lst = c.get("/categories").json()
    assert len(lst) == 22
    for cat in lst:
        assert cat["icon_name"], f"category {cat['name']} returned without icon_name"
        assert cat["icon_color"], f"category {cat['name']} returned without icon_color"
