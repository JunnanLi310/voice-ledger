-- M4a 汇率表。追加历史，查询时按 fetched_at DESC 取最新或就近。
CREATE TABLE IF NOT EXISTS fx_rates (
  base        TEXT NOT NULL,                   -- 固定 'CNY'
  quote       TEXT NOT NULL,                   -- USD / SGD / JPY / KRW / EUR
  rate        REAL NOT NULL,                   -- 1 unit quote = rate 单位 base
  fetched_at  INTEGER NOT NULL,                -- epoch seconds
  source      TEXT NOT NULL,                   -- 'frankfurter' / 'manual'
  PRIMARY KEY (base, quote, fetched_at)
);

CREATE INDEX IF NOT EXISTS idx_fx_latest ON fx_rates(base, quote, fetched_at DESC);
