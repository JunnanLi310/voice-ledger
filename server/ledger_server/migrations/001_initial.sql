-- M1 初始 schema
-- 注意：fx_rates 表在 M4 引入，此处不建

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
  -- 若 type=transfer：必须提供 counter_account_id 且不等于 account_id；category_id 必须为空
  -- 若 type IN (expense,income)：counter_account_id 必须为空
  CHECK (
    (type = 'transfer' AND counter_account_id IS NOT NULL AND counter_account_id != account_id AND category_id IS NULL)
    OR
    (type IN ('expense','income') AND counter_account_id IS NULL)
  )
);

CREATE INDEX IF NOT EXISTS idx_entries_occurred ON entries(occurred_at DESC);
CREATE INDEX IF NOT EXISTS idx_entries_account  ON entries(account_id);
CREATE INDEX IF NOT EXISTS idx_entries_status   ON entries(status);
