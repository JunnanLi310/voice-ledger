-- M10 B: holdings.init_cost
-- 与 init_qty 配对,记录初始持仓的单位成本。
ALTER TABLE holdings ADD COLUMN init_cost REAL;
