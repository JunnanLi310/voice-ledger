import sqlite3
from pathlib import Path
from typing import Iterator

from .config import get_settings


_MIGRATIONS_DIR = Path(__file__).parent / "migrations"


def connect(db_path: str) -> sqlite3.Connection:
    """Open a SQLite connection with FK enforcement and Row factory.

    Note: isolation_level=None (autocommit) is safe only while each handler
    issues a single write statement. Multi-step writes (SELECT → UPDATE → SELECT
    patterns) need explicit BEGIN/COMMIT added by the caller.

    check_same_thread=False: FastAPI 同步 yield 依赖 (get_conn) 和 endpoint 可能
    被 threadpool 分派到不同 worker thread, default True 会抛 ProgrammingError。
    安全因为: 每个请求一个独立 conn (get_conn 生成器), 没有跨请求共享, 也没有
    一个 conn 被两个请求同时用的情况。
    """
    conn = sqlite3.connect(db_path, isolation_level=None, check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON;")
    return conn


def init_db(db_path: str) -> None:
    """Initialize the DB: run all migration SQL files.

    Idempotency: CREATE TABLE/INDEX 都用 IF NOT EXISTS；但 SQLite 的
    `ALTER TABLE ADD COLUMN` 不支持 IF NOT EXISTS。为让 migration 可重跑，
    这里吞掉"已存在"类错误。每个 migration 文件必须只含一条这种语句，
    否则后续语句会被整个 script 的回滚干扰（所以 003+ migrations 单条 ALTER per file）。
    """
    Path(db_path).parent.mkdir(parents=True, exist_ok=True)
    conn = connect(db_path)
    try:
        for sql_file in sorted(_MIGRATIONS_DIR.glob("*.sql")):
            sql = sql_file.read_text(encoding="utf-8")
            try:
                conn.executescript(sql)
            except sqlite3.OperationalError as e:
                msg = str(e).lower()
                if "duplicate column name" in msg or "already exists" in msg:
                    continue
                raise
    finally:
        conn.close()

    # M10 B: backfill holding_delta_qty / unit_price + holdings.init_qty/cost
    # 从 note 字符串解析老数据。idempotent,只处理字段为 NULL 的行。
    from .holdings_backfill import run_backfill
    try:
        run_backfill(db_path)
    except Exception:
        # backfill 失败不应 block 启动;真出问题用户会在删 entry 时看到
        pass


def seed_defaults_if_empty(db_path: str) -> int:
    """M5c: 首装自动 seed 默认分类。仅在 categories 表为空时触发。
    独立于 init_db，便于测试不自动 seed。生产启动（create_app）会调用它。
    返回新增条数。
    """
    from .categories_seed import seed_if_empty
    conn = connect(db_path)
    try:
        return seed_if_empty(conn)
    finally:
        conn.close()


def get_conn() -> Iterator[sqlite3.Connection]:
    """FastAPI dependency: yields a connection scoped to one request."""
    conn = connect(get_settings().db_path)
    try:
        yield conn
    finally:
        conn.close()
