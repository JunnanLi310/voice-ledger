import sqlite3
import time
import uuid
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException
from pydantic import BaseModel

from ..auth import require_auth
from ..db import get_conn
from ..models import (
    CategoryIn, CategoryKind, CategoryOut,
    TRADE_PENDING_SUGGESTED_CATEGORY,
)

router = APIRouter(prefix="/categories", dependencies=[Depends(require_auth)])


def _row_to_cat(row: sqlite3.Row) -> CategoryOut:
    # M6 R1: 新列 icon_name/icon_color 可能对老行为空
    keys = row.keys() if hasattr(row, "keys") else []
    return CategoryOut(
        id=row["id"], name=row["name"], kind=row["kind"],
        is_archived=bool(row["is_archived"]),
        icon_name=row["icon_name"] if "icon_name" in keys else None,
        icon_color=row["icon_color"] if "icon_color" in keys else None,
    )


@router.post("", response_model=CategoryOut)
def create_category(payload: CategoryIn, conn: sqlite3.Connection = Depends(get_conn)) -> CategoryOut:
    cid = str(uuid.uuid4())
    try:
        conn.execute(
            "INSERT INTO categories (id, name, kind, is_archived, icon_name, icon_color) "
            "VALUES (?,?,?,?,?,?)",
            (cid, payload.name, payload.kind, int(payload.is_archived),
             payload.icon_name, payload.icon_color),
        )
    except sqlite3.IntegrityError as e:
        if "UNIQUE" in str(e).upper():
            raise HTTPException(409, detail=f"category exists: {payload.name}/{payload.kind}")
        raise
    return CategoryOut(
        id=cid, name=payload.name, kind=payload.kind, is_archived=payload.is_archived,
        icon_name=payload.icon_name, icon_color=payload.icon_color,
    )


@router.get("", response_model=list[CategoryOut])
def list_categories(conn: sqlite3.Connection = Depends(get_conn)) -> list[CategoryOut]:
    cur = conn.execute("SELECT * FROM categories ORDER BY kind, name")
    return [_row_to_cat(r) for r in cur.fetchall()]


class _SeedResult(BaseModel):
    added: int


@router.post("/seed_defaults", response_model=_SeedResult)
def seed_defaults(conn: sqlite3.Connection = Depends(get_conn)) -> _SeedResult:
    """幂等地写入 20 条默认分类（已存在的跳过）。返回新增条数。"""
    from ..categories_seed import seed_default_categories
    added = seed_default_categories(conn)
    return _SeedResult(added=added)


class _CategoryPatch(BaseModel):
    name: Optional[str] = None
    kind: Optional[CategoryKind] = None
    is_archived: Optional[bool] = None
    icon_name: Optional[str] = None       # M6 R1
    icon_color: Optional[str] = None      # M6 R1


# ---- M8 ②：LLM suggested_category 审批 ----------------------------------------

class _SuggestionEntrySample(BaseModel):
    id: str
    amount: float
    currency: str
    merchant: Optional[str] = None
    occurred_at: int


class _SuggestionGroup(BaseModel):
    suggested_name: str
    count: int
    sample_entries: list[_SuggestionEntrySample]


class _SuggestionsList(BaseModel):
    groups: list[_SuggestionGroup]


@router.get("/suggestions", response_model=_SuggestionsList)
def list_suggestions(conn: sqlite3.Connection = Depends(get_conn)) -> _SuggestionsList:
    """聚合所有 entries.suggested_category 不为空的条目（按建议名称分组）。
    trade_pending sentinel 占位 entry 走独立审批页(PendingReviewView),这里排除,
    避免用户在分类审批里 dismiss 掉 sentinel 导致 LedgerStore.balance 误计入。"""
    rows = conn.execute(
        """
        SELECT id, amount, currency, merchant, occurred_at, suggested_category
        FROM entries
        WHERE suggested_category IS NOT NULL
          AND suggested_category != ''
          AND suggested_category != ?
        ORDER BY suggested_category, occurred_at DESC
        """,
        (TRADE_PENDING_SUGGESTED_CATEGORY,),
    ).fetchall()

    grouped: dict[str, _SuggestionGroup] = {}
    for r in rows:
        name = r["suggested_category"]
        g = grouped.get(name)
        if g is None:
            g = _SuggestionGroup(suggested_name=name, count=0, sample_entries=[])
            grouped[name] = g
        g.count += 1
        if len(g.sample_entries) < 5:
            g.sample_entries.append(_SuggestionEntrySample(
                id=r["id"], amount=r["amount"], currency=r["currency"],
                merchant=r["merchant"], occurred_at=r["occurred_at"],
            ))
    return _SuggestionsList(groups=list(grouped.values()))


class _ApproveBody(BaseModel):
    suggested_name: str
    target_category_id: Optional[str] = None      # None ⇒ 新建
    new_category_kind: Optional[CategoryKind] = None  # 仅在 target_category_id 为 None 时必填


class _ApproveResult(BaseModel):
    merged: int
    category_id: str


@router.post("/suggestions/approve", response_model=_ApproveResult)
def approve_suggestion(
    payload: _ApproveBody,
    conn: sqlite3.Connection = Depends(get_conn),
) -> _ApproveResult:
    """合并某 suggested_name 下所有 entries 到指定/新建分类,清空它们的 suggested_category。"""
    if payload.suggested_name == TRADE_PENDING_SUGGESTED_CATEGORY:
        raise HTTPException(422, detail="trade_pending is a reserved sentinel; handle in PendingReview instead")
    target_id = payload.target_category_id
    if target_id is None:
        if payload.new_category_kind is None:
            raise HTTPException(422, detail="new_category_kind required when target_category_id is null")
        # 已存在同名同 kind → 复用,否则新建
        existing = conn.execute(
            "SELECT id FROM categories WHERE name = ? AND kind = ?",
            (payload.suggested_name, payload.new_category_kind),
        ).fetchone()
        if existing:
            target_id = existing["id"]
        else:
            target_id = str(uuid.uuid4())
            conn.execute(
                "INSERT INTO categories (id, name, kind, is_archived, icon_name, icon_color)"
                " VALUES (?, ?, ?, 0, NULL, NULL)",
                (target_id, payload.suggested_name, payload.new_category_kind),
            )
    else:
        if conn.execute("SELECT 1 FROM categories WHERE id = ?", (target_id,)).fetchone() is None:
            raise HTTPException(404, detail="target category not found")

    # transfer 类 entry 不允许带 category_id（schema CHECK）,只更新 expense/income
    cur = conn.execute(
        """
        UPDATE entries
        SET category_id = ?, suggested_category = NULL
        WHERE suggested_category = ? AND type IN ('expense','income')
        """,
        (target_id, payload.suggested_name),
    )
    # 顺手把 type=transfer 的 suggested_category 也清掉（不应该有,但保险）
    conn.execute(
        "UPDATE entries SET suggested_category = NULL"
        " WHERE suggested_category = ? AND type = 'transfer'",
        (payload.suggested_name,),
    )
    return _ApproveResult(merged=cur.rowcount, category_id=target_id)


class _DismissBody(BaseModel):
    suggested_name: str


class _DismissResult(BaseModel):
    dismissed: int


@router.post("/suggestions/dismiss", response_model=_DismissResult)
def dismiss_suggestion(
    payload: _DismissBody,
    conn: sqlite3.Connection = Depends(get_conn),
) -> _DismissResult:
    """忽略某 suggested_name：把这些 entries 的 suggested_category 清空,但不动 category_id。"""
    if payload.suggested_name == TRADE_PENDING_SUGGESTED_CATEGORY:
        raise HTTPException(422, detail="trade_pending is a reserved sentinel; handle in PendingReview instead")
    cur = conn.execute(
        "UPDATE entries SET suggested_category = NULL WHERE suggested_category = ?",
        (payload.suggested_name,),
    )
    return _DismissResult(dismissed=cur.rowcount)


# ------------------------------------------------------------------------------


@router.patch("/{category_id}", response_model=CategoryOut)
def update_category(
    category_id: str,
    payload: _CategoryPatch,
    conn: sqlite3.Connection = Depends(get_conn),
) -> CategoryOut:
    cur = conn.execute("SELECT * FROM categories WHERE id = ?", (category_id,))
    row = cur.fetchone()
    if row is None:
        raise HTTPException(404, detail="category not found")

    fields, values = [], []
    for k in ("name", "kind", "is_archived", "icon_name", "icon_color"):
        v = getattr(payload, k)
        if v is not None:
            if k == "is_archived":
                v = int(v)
            fields.append(f"{k} = ?")
            values.append(v)
    if not fields:
        return _row_to_cat(row)

    values.append(category_id)
    try:
        conn.execute(f"UPDATE categories SET {', '.join(fields)} WHERE id = ?", values)
    except sqlite3.IntegrityError as e:
        if "UNIQUE" in str(e).upper():
            raise HTTPException(409, detail="category conflict")
        raise
    cur = conn.execute("SELECT * FROM categories WHERE id = ?", (category_id,))
    return _row_to_cat(cur.fetchone())
