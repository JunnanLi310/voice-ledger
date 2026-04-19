"""M5d: 股价抓取器。

设计：
- 对 holdings 表里所有不同 symbol 拉最新价
- 按 market 分发不同数据源：
  - us (美股): yfinance（Yahoo Finance）
  - hk (港股): yfinance（加 .HK 后缀，yfinance 自动识别）
  - cn (A 股): akshare
- 结果写入 stock_prices 表
- fx_updater 的模式：可注入 fetcher 供测试

launchd 定时触发（见 deploy/）。
"""
from __future__ import annotations

import sqlite3
import time
from dataclasses import dataclass
from typing import Callable, Iterable, Optional


@dataclass
class PriceQuote:
    symbol: str
    price: float
    currency: str
    change_pct: Optional[float]  # 当日涨跌 %（对比昨日收盘）
    source: str


PriceFetcher = Callable[[str, str], Optional[PriceQuote]]
"""(symbol, market) → PriceQuote 或 None（失败/无数据）。"""


def _fetch_with_yfinance(symbol: str, market: str) -> Optional[PriceQuote]:
    """美股和港股用 yfinance。import 时不保证安装——失败直接 raise（调用方 try/except）。"""
    import yfinance as yf
    ticker = yf.Ticker(symbol)
    info = ticker.history(period="2d")
    if info.empty:
        return None
    # 拿最近一条的收盘价 + 前一条算涨跌
    last_close = float(info["Close"].iloc[-1])
    change_pct: Optional[float] = None
    if len(info) >= 2:
        prev_close = float(info["Close"].iloc[-2])
        if prev_close > 0:
            change_pct = (last_close - prev_close) / prev_close * 100
    currency = "USD" if market == "us" else "HKD"
    return PriceQuote(
        symbol=symbol, price=last_close, currency=currency,
        change_pct=change_pct, source="yfinance",
    )


def _fetch_with_sina(symbol: str, market: str) -> Optional[PriceQuote]:
    """用新浪财经 API。支持 A 股 / 港股 / 美股。"""
    from .llm.tools import _fetch_sina_quote
    data = _fetch_sina_quote(symbol)
    if data is None:
        return None
    currency = {"cn": "CNY", "hk": "HKD", "us": "USD"}.get(market, "CNY")
    return PriceQuote(
        symbol=symbol, price=data["price"], currency=currency,
        change_pct=data.get("change_pct"), source="sina",
    )


# M8 ⑦：上海黄金交易所 AU99.99 现货价（CNY/克）
# Sina endpoint: gds_AU9999 → "1060.00,0,1060.50,1070.00,1070.00,1051.00,21:43:40,1053.00,..."
# 字段：[当前价, 涨跌, 买价, 卖价, 最高, 最低, 时间, 昨收, 今开, 持仓, ..., 名称]
GOLD_SYMBOL = "AU9999"
_GOLD_SINA_CODE = "gds_AU9999"


def _fetch_sge_gold(symbol: str) -> Optional[PriceQuote]:
    """从 Sina 拉上海黄金交易所 AU9999 实物现货金价 (CNY/克)。"""
    if symbol != GOLD_SYMBOL:
        return None
    import requests
    try:
        r = requests.get(
            f"https://hq.sinajs.cn/list={_GOLD_SINA_CODE}",
            headers={"Referer": "https://finance.sina.com.cn/"},
            proxies={"http": None, "https": None}, timeout=5,
        )
    except Exception:
        return None
    text = r.content.decode("gbk", errors="ignore")
    import re as _re
    m = _re.search(r'="([^"]*)"', text)
    if not m or not m.group(1):
        return None
    parts = m.group(1).split(",")
    if len(parts) < 8:
        return None
    try:
        price = float(parts[0])
        prev_close = float(parts[7])
    except (ValueError, IndexError):
        return None
    if price <= 0:
        return None
    change_pct: Optional[float] = None
    if prev_close > 0:
        change_pct = (price - prev_close) / prev_close * 100
    return PriceQuote(
        symbol=symbol, price=price, currency="CNY",
        change_pct=change_pct, source="sina-sge",
    )


def default_fetcher(symbol: str, market: str) -> Optional[PriceQuote]:
    """默认调度：按 market / symbol 选数据源。
    港股/A 股 优先 Sina(国内稳定、代理已放行);美股 优先 yfinance 兜底 Sina;
    AU9999 → SGE 黄金现货 (sina gds_AU9999)。
    """
    # M8 ⑦：黄金优先级最高,不走标准 _fetch_with_sina 路径（symbol 不是规范股票代码）
    if symbol == GOLD_SYMBOL:
        return _fetch_sge_gold(symbol)
    if market == "cn":
        return _fetch_with_sina(symbol, market)
    if market == "hk":
        # 港股 Sina 稳定,yfinance 经常 delisted 误报
        q = _fetch_with_sina(symbol, market)
        return q or _fetch_with_yfinance(symbol, market)
    if market == "us":
        q = _fetch_with_yfinance(symbol, market)
        return q or _fetch_with_sina(symbol, market)
    return None


def update_prices_for_holdings(
    conn: sqlite3.Connection,
    fetcher: PriceFetcher = default_fetcher,
) -> int:
    """对 holdings 表里所有不同 (symbol, market) 拉一次价写入 stock_prices。返回成功条数。"""
    rows = conn.execute(
        "SELECT DISTINCT symbol, market FROM holdings"
    ).fetchall()

    now = int(time.time())
    count = 0
    for row in rows:
        sym = row["symbol"]
        market = row["market"]
        try:
            quote = fetcher(sym, market)
        except Exception as e:
            # 单个 symbol 失败不影响其他
            print(f"[stock_updater] {sym} fetch failed: {e}")
            continue
        if quote is None:
            continue
        # OR IGNORE: PK 是 (symbol, fetched_at);快速双击刷新时两个线程拿同秒,
        # 第二次 INSERT 撞 UNIQUE 会 raise → 整次刷新失败。跳过即可,单用户两次拉同
        # 数据源同一价格,无信息丢失。
        cur = conn.execute(
            "INSERT OR IGNORE INTO stock_prices"
            " (symbol, price, currency, change_pct, fetched_at, source)"
            " VALUES (?,?,?,?,?,?)",
            (quote.symbol, quote.price, quote.currency, quote.change_pct, now, quote.source),
        )
        if cur.rowcount > 0:
            count += 1
    return count


def main() -> None:
    """CLI 入口：./.venv/bin/python -m ledger_server.stock_updater"""
    from .config import get_settings
    from .db import connect
    settings = get_settings()
    conn = connect(settings.db_path)
    try:
        count = update_prices_for_holdings(conn)
        print(f"[stock_updater] updated {count} symbols")
    finally:
        conn.close()


if __name__ == "__main__":
    main()
