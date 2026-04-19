-- M5c: 给 categories 加可选 description 字段。
-- 用途：默认分类带"覆盖范围"说明，注入 LLM prompt 提高识别准确率。
-- 用户自定义分类可以不填（NULL）。
ALTER TABLE categories ADD COLUMN description TEXT;
