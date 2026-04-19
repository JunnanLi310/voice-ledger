-- M8 ⑦ revised: accounts.type 加 'metal'（贵金属独立账户类型）。
-- SQLite 不能直接改 CHECK,需要 rebuild table。
-- entries / holdings 对 accounts(id) 的 FK 在 rename 后名字仍叫 accounts,FK 自动保留。

PRAGMA foreign_keys = OFF;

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

PRAGMA foreign_keys = ON;
