-- M10 B: entries.holding_unit_price
-- 该 entry 对应的单价 (buy/sell 价 per 股)。avg_cost 重算时作为基数。
ALTER TABLE entries ADD COLUMN holding_unit_price REAL;
