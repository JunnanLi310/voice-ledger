-- M8 ④：entries.holding_ref_id ↔ holdings.id 弱关联。
-- buy 时 INSERT entry 写入 holding_ref_id；
-- 删 buy entry 时业务层手动联带删 holding（仅当这是该 holding 的唯一关联 entry）；
-- 删 holding 时 SET NULL 保留现金流历史（sell entry 等）。
-- SQLite ALTER TABLE ADD COLUMN 支持带 REFERENCES + ON DELETE SET NULL。

ALTER TABLE entries ADD COLUMN holding_ref_id TEXT REFERENCES holdings(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_entries_holding_ref ON entries(holding_ref_id);
