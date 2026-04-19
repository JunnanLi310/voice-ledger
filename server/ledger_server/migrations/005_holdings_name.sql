-- M5e UX: holdings 存中文名,UI 显示友好。首次买入时通过 Sina 拉取。
ALTER TABLE holdings ADD COLUMN name TEXT;
