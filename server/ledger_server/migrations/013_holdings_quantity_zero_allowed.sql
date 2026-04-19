-- M10 B: 放宽 holdings.quantity CHECK 从 > 0 到 >= 0。
-- sell-to-zero 时 holdings 保留 qty=0 行,让 delete sell entry 能还原 qty。
-- SQLite 不能直接改 CHECK,需要 rebuild table。

PRAGMA foreign_keys = OFF;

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

PRAGMA foreign_keys = ON;
