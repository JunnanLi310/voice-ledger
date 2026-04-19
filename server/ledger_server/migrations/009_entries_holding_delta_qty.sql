-- M10 B: entries.holding_delta_qty
-- 记录该 entry 对 holding.quantity 的贡献 (buy 为正 / sell 为负)。删 entry 时用它精确反扣。
ALTER TABLE entries ADD COLUMN holding_delta_qty REAL;
