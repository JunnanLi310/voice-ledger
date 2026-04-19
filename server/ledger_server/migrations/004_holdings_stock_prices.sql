-- M5d: 股票持仓 + 行情数据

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
