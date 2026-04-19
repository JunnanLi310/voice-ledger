import Foundation
import GRDB

enum Schema {
    /// 初始建表 SQL，与 Mac 后端 migrations/001_initial.sql 对齐，
    /// 并追加 iPhone 特有的 offline_queue 表。
    static let v1: String = """
    PRAGMA foreign_keys = ON;

    CREATE TABLE IF NOT EXISTS accounts (
      id               TEXT PRIMARY KEY,
      name             TEXT NOT NULL UNIQUE,
      type             TEXT NOT NULL CHECK (type IN ('cash','bank','payment','credit','investment')),
      currency         TEXT NOT NULL DEFAULT 'CNY',
      initial_balance  REAL NOT NULL DEFAULT 0,
      is_archived      INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0,1)),
      created_at       INTEGER NOT NULL,
      updated_at       INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS categories (
      id           TEXT PRIMARY KEY,
      name         TEXT NOT NULL,
      kind         TEXT NOT NULL CHECK (kind IN ('expense','income')),
      is_archived  INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0,1)),
      UNIQUE (name, kind)
    );

    CREATE TABLE IF NOT EXISTS entries (
      id                  TEXT PRIMARY KEY,
      type                TEXT NOT NULL CHECK (type IN ('expense','income','transfer')),
      amount              REAL NOT NULL CHECK (amount > 0),
      currency            TEXT NOT NULL,
      account_id          TEXT NOT NULL REFERENCES accounts(id),
      counter_account_id  TEXT REFERENCES accounts(id),
      category_id         TEXT REFERENCES categories(id),
      merchant            TEXT,
      note                TEXT,
      occurred_at         INTEGER NOT NULL,
      created_at          INTEGER NOT NULL,
      status              TEXT NOT NULL DEFAULT 'confirmed'
                            CHECK (status IN ('confirmed','pending_review','failed')),
      source              TEXT NOT NULL DEFAULT 'voice'
                            CHECK (source IN ('voice','manual','imported')),
      suggested_category  TEXT,
      raw_text            TEXT,
      llm_meta            TEXT,
      fx_rate_to_base     REAL,
      CHECK (
        (type = 'transfer' AND counter_account_id IS NOT NULL AND counter_account_id != account_id AND category_id IS NULL)
        OR
        (type IN ('expense','income') AND counter_account_id IS NULL)
      )
    );

    CREATE TABLE IF NOT EXISTS offline_queue (
      id           TEXT PRIMARY KEY,
      raw_text     TEXT NOT NULL,
      recorded_at  INTEGER NOT NULL,
      retry_count  INTEGER NOT NULL DEFAULT 0,
      last_error   TEXT
    );

    CREATE INDEX IF NOT EXISTS idx_entries_occurred ON entries(occurred_at DESC);
    CREATE INDEX IF NOT EXISTS idx_entries_account  ON entries(account_id);
    CREATE INDEX IF NOT EXISTS idx_entries_status   ON entries(status);
    """

    /// M5d：股票持仓 + 行情快照。
    static let v2_stocks: String = """
    CREATE TABLE IF NOT EXISTS holdings (
      id         TEXT PRIMARY KEY,
      account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
      symbol     TEXT NOT NULL,
      quantity   REAL NOT NULL CHECK (quantity > 0),
      avg_cost   REAL NOT NULL,
      currency   TEXT NOT NULL,
      market     TEXT NOT NULL CHECK (market IN ('us','hk','cn')),
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      UNIQUE (account_id, symbol)
    );

    CREATE INDEX IF NOT EXISTS idx_holdings_account ON holdings(account_id);

    CREATE TABLE IF NOT EXISTS stock_prices (
      symbol     TEXT NOT NULL,
      price      REAL NOT NULL,
      currency   TEXT NOT NULL,
      change_pct REAL,
      fetched_at INTEGER NOT NULL,
      source     TEXT NOT NULL,
      PRIMARY KEY (symbol, fetched_at)
    );

    CREATE INDEX IF NOT EXISTS idx_stock_prices_latest ON stock_prices(symbol, fetched_at DESC);
    """

    /// M5e UX: holdings.name 字段
    static let v3_holdings_name: String = """
    ALTER TABLE holdings ADD COLUMN name TEXT;
    """

    /// M6 R1: categories 加 SF Symbol icon 字段（与 server migration 006 对齐）
    static let v4_category_icons: String = """
    ALTER TABLE categories ADD COLUMN icon_name TEXT;
    ALTER TABLE categories ADD COLUMN icon_color TEXT;
    """

    /// M8 ④: entries.holding_ref_id 弱关联 holdings.id（删 holding 时 SET NULL）
    static let v5_entries_holding_ref: String = """
    ALTER TABLE entries ADD COLUMN holding_ref_id TEXT REFERENCES holdings(id) ON DELETE SET NULL;
    CREATE INDEX IF NOT EXISTS idx_entries_holding_ref ON entries(holding_ref_id);
    """

    /// M8 ⑦ revised: accounts.type 加 'metal'（贵金属独立账户）。SQLite 不能直接改 CHECK,
    /// rebuild 表 + INSERT 复制数据。entries / holdings 的 FK 在 rename 后名字不变,FK 自动保留。
    static let v6_accounts_metal: String = """
    CREATE TABLE IF NOT EXISTS accounts_metal_temp (
      id               TEXT PRIMARY KEY,
      name             TEXT NOT NULL UNIQUE,
      type             TEXT NOT NULL CHECK (type IN ('cash','bank','payment','credit','investment','metal')),
      currency         TEXT NOT NULL DEFAULT 'CNY',
      initial_balance  REAL NOT NULL DEFAULT 0,
      is_archived      INTEGER NOT NULL DEFAULT 0 CHECK (is_archived IN (0,1)),
      created_at       INTEGER NOT NULL,
      updated_at       INTEGER NOT NULL
    );
    INSERT OR IGNORE INTO accounts_metal_temp
      SELECT id, name, type, currency, initial_balance, is_archived, created_at, updated_at
      FROM accounts;
    DROP TABLE accounts;
    ALTER TABLE accounts_metal_temp RENAME TO accounts;
    """

    /// entries +holding_delta_qty/holding_unit_price; holdings +init_qty/init_cost;
    /// holdings.quantity CHECK 放宽到 >= 0 (sell 到 0 保留行)。SQLite 改 CHECK 要 rebuild。
    static let v7_holding_delta: String = """
    ALTER TABLE entries ADD COLUMN holding_delta_qty REAL;
    ALTER TABLE entries ADD COLUMN holding_unit_price REAL;
    ALTER TABLE holdings ADD COLUMN init_qty REAL;
    ALTER TABLE holdings ADD COLUMN init_cost REAL;

    CREATE TABLE IF NOT EXISTS holdings_m10b_temp (
      id         TEXT PRIMARY KEY,
      account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
      symbol     TEXT NOT NULL,
      name       TEXT,
      quantity   REAL NOT NULL CHECK (quantity >= 0),
      avg_cost   REAL NOT NULL,
      currency   TEXT NOT NULL,
      market     TEXT NOT NULL CHECK (market IN ('us','hk','cn')),
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      init_qty   REAL,
      init_cost  REAL,
      UNIQUE (account_id, symbol)
    );
    INSERT OR IGNORE INTO holdings_m10b_temp
      SELECT id, account_id, symbol, name, quantity, avg_cost, currency, market,
             created_at, updated_at, init_qty, init_cost
        FROM holdings;
    DROP TABLE holdings;
    ALTER TABLE holdings_m10b_temp RENAME TO holdings;
    CREATE INDEX IF NOT EXISTS idx_holdings_account ON holdings(account_id);
    """

    /// 注册到 GRDB DatabaseMigrator。
    static func migrator() -> DatabaseMigrator {
        var m = DatabaseMigrator()
        m.registerMigration("v1_initial") { db in
            try db.execute(sql: v1)
        }
        m.registerMigration("v2_stocks") { db in
            try db.execute(sql: v2_stocks)
        }
        m.registerMigration("v3_holdings_name") { db in
            try db.execute(sql: v3_holdings_name)
        }
        m.registerMigration("v4_category_icons") { db in
            try db.execute(sql: v4_category_icons)
        }
        m.registerMigration("v5_entries_holding_ref") { db in
            try db.execute(sql: v5_entries_holding_ref)
        }
        // GRDB 默认在 migration 块外开启 immediate FK；rebuild table 必须用 deferred,
        // 否则 DROP TABLE accounts 会因 FK 引用立刻失败。
        m.registerMigration("v6_accounts_metal", foreignKeyChecks: .deferred) { db in
            try db.execute(sql: v6_accounts_metal)
        }
        m.registerMigration("v7_holding_delta", foreignKeyChecks: .deferred) { db in
            try db.execute(sql: v7_holding_delta)
        }
        return m
    }
}
