"""默认分类清单 + seed 逻辑。

设计原则：
- MECE：15 条支出 + 7 条收入，互斥完备，覆盖日常生活（两条"余额调整"分别属 expense / income）
- description：供 LLM prompt 使用，描述该分类的覆盖范围，提高识别准确率
- icon_name / icon_color（M6 R1）：SF Symbol + SwiftUI 系统色 token，iOS 端展示
- 首装时（categories 表空）由 init_db 自动 seed
- 用户手动触发：POST /categories/seed_defaults（幂等：按 name+kind 去重插入）
"""
from __future__ import annotations

import sqlite3
import uuid
from dataclasses import dataclass


@dataclass(frozen=True)
class DefaultCategory:
    name: str
    kind: str  # "expense" | "income"
    description: str
    icon_name: str    # M6 R1: SF Symbol
    icon_color: str   # M6 R1: SwiftUI 系统色 token


DEFAULT_CATEGORIES: list[DefaultCategory] = [
    # 支出（15 条）
    DefaultCategory("餐饮", "expense", "堂食、外卖、买菜食材、饮品零食（奶茶咖啡）", "fork.knife", "orange"),
    DefaultCategory("交通", "expense", "公交地铁、打车、油费停车、机票高铁", "car.fill", "blue"),
    DefaultCategory("住宿", "expense", "差旅酒店民宿（非长租房租）", "bed.double.fill", "teal"),
    DefaultCategory("居住", "expense", "房租、物业、水电燃气、宽带话费", "house.fill", "indigo"),
    DefaultCategory("购物", "expense", "服饰鞋包、美妆个护、日用百货", "bag.fill", "pink"),
    DefaultCategory("数码家居", "expense", "手机电脑家电、家具、工具", "tv.fill", "gray"),
    DefaultCategory("医疗", "expense", "看病、药品、体检、保健品", "cross.case.fill", "red"),
    DefaultCategory("运动健身", "expense", "健身房、运动器材、体育课", "figure.run", "green"),
    DefaultCategory("娱乐", "expense", "电影演出、游戏、景点玩乐、流媒体订阅", "gamecontroller.fill", "purple"),
    DefaultCategory("学习", "expense", "书籍、课程、付费知识、培训", "book.fill", "indigo"),
    DefaultCategory("人情", "expense", "红包礼物、请客聚餐、婚丧往来", "gift.fill", "pink"),
    DefaultCategory("金融", "expense", "手续费、利息、保险、信用卡年费、工具类订阅", "creditcard.fill", "gray"),
    DefaultCategory("投资买入", "expense", "买入股票/基金产生的现金流出（语音买卖自动生成）", "arrow.down.circle.fill", "red"),
    DefaultCategory("其他支出", "expense", "以上都不匹配的支出", "minus.circle.fill", "gray"),
    DefaultCategory("余额调整", "expense", "对账自动生成（不建议手选）", "slider.horizontal.3", "gray"),
    # 收入（7 条）
    DefaultCategory("工资", "income", "基本工资、绩效", "dollarsign.circle.fill", "green"),
    DefaultCategory("奖金", "income", "年终奖、项目奖、公司发钱", "star.circle.fill", "yellow"),
    DefaultCategory("投资收益", "income", "股票基金利息、理财收益", "chart.line.uptrend.xyaxis", "green"),
    DefaultCategory("投资卖出", "income", "卖出股票/基金产生的现金流入（语音买卖自动生成）", "arrow.up.circle.fill", "red"),
    DefaultCategory("红包礼金", "income", "收到的红包、婚丧嫁娶礼金", "gift.fill", "yellow"),
    DefaultCategory("其他收入", "income", "退款、兼职、零散收入", "plus.circle.fill", "green"),
    DefaultCategory("余额调整", "income", "对账自动生成", "slider.horizontal.3", "gray"),
]


def seed_default_categories(conn: sqlite3.Connection) -> int:
    """把默认分类幂等写入 categories 表。

    判重按 (name, kind) —— 已存在的跳过。返回新增的条数。
    """
    added = 0
    for c in DEFAULT_CATEGORIES:
        cur = conn.execute(
            "SELECT 1 FROM categories WHERE name = ? AND kind = ?",
            (c.name, c.kind),
        )
        if cur.fetchone() is not None:
            continue
        conn.execute(
            "INSERT INTO categories (id, name, kind, is_archived, description, icon_name, icon_color)"
            " VALUES (?, ?, ?, 0, ?, ?, ?)",
            (str(uuid.uuid4()), c.name, c.kind, c.description, c.icon_name, c.icon_color),
        )
        added += 1
    return added


def seed_if_empty(conn: sqlite3.Connection) -> int:
    """首装专用：只在 categories 表完全为空时 seed。"""
    cur = conn.execute("SELECT COUNT(*) FROM categories")
    count = cur.fetchone()[0]
    if count > 0:
        return 0
    return seed_default_categories(conn)
