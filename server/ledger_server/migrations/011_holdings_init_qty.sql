-- M10 B: holdings.init_qty
-- /holdings/init 写入,作为该 holding 的初始贡献 (非买卖类) 的数量锚。
-- 重算 avg_cost 时:init_qty*init_cost + Σ(entry.delta*entry.unit_price) 归一化。
ALTER TABLE holdings ADD COLUMN init_qty REAL;
