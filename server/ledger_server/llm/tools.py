"""M5e: LLM 可调用的只读查询工具。

设计：
- 工具列表在 Qwen3.5 的 chat template 中作为 `tools` 注入
- LLM 决定何时调用，service 层循环执行 tool → 回灌 result
- 这里实现 tool 本身的执行逻辑；格式转换在 service.py
"""
from __future__ import annotations

import json
import os
import re
import sqlite3
from contextlib import contextmanager
from dataclasses import dataclass
from typing import Any, Callable


@contextmanager
def _no_proxy():
    """临时清 HTTP(S)_PROXY 环境变量。用于 akshare 等国内数据源
    (代理 VPN 会劫持 eastmoney.com 导致 RemoteDisconnected)。"""
    saved = {}
    for k in ("HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "ALL_PROXY", "all_proxy"):
        if k in os.environ:
            saved[k] = os.environ.pop(k)
    try:
        yield
    finally:
        os.environ.update(saved)


@dataclass
class ToolContext:
    """工具执行时的上下文。conn 供工具访问 DB。"""
    conn: sqlite3.Connection


@dataclass
class ToolDefinition:
    name: str
    description: str
    parameters: dict  # JSON Schema
    execute: Callable[[dict, ToolContext], dict]  # (args, ctx) → result
    brief_before: Callable[[dict], str] | None = None
    brief_after: Callable[[dict, dict], str] | None = None

    def schema(self) -> dict:
        """Qwen3.5 tools 参数格式（OpenAI-compatible）。"""
        return {
            "type": "function",
            "function": {
                "name": self.name,
                "description": self.description,
                "parameters": self.parameters,
            },
        }


# ============================================================
# 新浪财经 API helpers (A 股 / ETF 数据源)
# ============================================================


def _sina_symbol(symbol: str) -> str | None:
    """把 regular symbol 转成 Sina 格式。支持 A 股/港股/美股。
    - 513100.SS → sh513100
    - 000858.SZ → sz000858
    - 00700.HK → hk00700
    - AAPL → gb_aapl
    """
    if symbol.endswith(".SS"):
        return "sh" + symbol[:-3]
    if symbol.endswith(".SZ"):
        return "sz" + symbol[:-3]
    if symbol.endswith(".HK"):
        return "hk" + symbol[:-3]
    if "." not in symbol:
        return "gb_" + symbol.lower()
    return None


def _sina_name(symbol: str) -> str | None:
    """用 Sina 实时行情 API 拉 symbol 的中文名。统一来源,稳定。
    不同市场的字段位置不同:
    - A 股 (sh/sz): 字段 0 = 中文名
    - 港股 (hk): 字段 1 = 中文名 (字段 0 是英文)
    - 美股 (gb_): 字段 0 = 中文名
    """
    import requests
    sina_code = _sina_symbol(symbol)
    if sina_code is None:
        return None
    try:
        r = requests.get(
            f"https://hq.sinajs.cn/list={sina_code}",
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
    if sina_code.startswith("hk") and len(parts) >= 2:
        name = parts[1].strip()
    else:
        name = parts[0].strip() if parts else ""
    return name or None


def _sina_suggest(query: str) -> list[dict]:
    """新浪 suggest API：按名字/代码搜索。返回候选列表。
    每项含 {name, sina_code, market, currency, symbol}.
    sina_code 例: "sh600519" / "00700" / "aapl"
    """
    import requests
    try:
        r = requests.get(
            "https://suggest3.sinajs.cn/suggest/type=&key=" + query,
            headers={"Referer": "https://finance.sina.com.cn/"},
            proxies={"http": None, "https": None}, timeout=5,
        )
    except Exception:
        return []
    text = r.content.decode("gbk", errors="ignore")
    import re as _re
    m = _re.search(r'="([^"]*)"', text)
    if not m or not m.group(1):
        return []
    results: list[dict] = []
    for item in m.group(1).split(";"):
        parts = item.split(",")
        if len(parts) < 4:
            continue
        name = parts[0].strip()
        type_code = parts[1].strip()
        raw_code = parts[2].strip()
        sina_code = parts[3].strip()
        # type: 11=A股 31=港股 41=美股 (其他如基金、期货跳过)
        market: str
        currency: str
        symbol: str
        if type_code == "11":  # A 股 / 沪深
            market = "cn"; currency = "CNY"
            if sina_code.startswith("sh"):
                symbol = sina_code[2:] + ".SS"
            elif sina_code.startswith("sz"):
                symbol = sina_code[2:] + ".SZ"
            else:
                continue
        elif type_code == "31":  # 港股
            market = "hk"; currency = "HKD"
            # sina_code 是 "00700" 这样 5 位
            symbol = sina_code.zfill(5) + ".HK"
        elif type_code == "41":  # 美股
            market = "us"; currency = "USD"
            symbol = sina_code.upper()
        else:
            continue
        results.append({
            "name": name, "symbol": symbol,
            "market": market, "currency": currency,
            "sina_code": sina_code,
        })
    return results


def _fetch_sina_quote(symbol: str) -> dict | None:
    """从新浪财经实时行情拉数据。支持 A 股 / 港股 / 美股。
    不同市场字段位置不同,见代码内注释。
    返回 dict 含 name, price, change_pct 或 None(失败)。
    """
    import requests
    sina_code = _sina_symbol(symbol)
    if sina_code is None:
        return None
    try:
        r = requests.get(
            f"https://hq.sinajs.cn/list={sina_code}",
            headers={"Referer": "https://finance.sina.com.cn/"},
            proxies={"http": None, "https": None},
            timeout=5,
        )
    except Exception:
        return None
    text = r.content.decode("gbk", errors="ignore")
    import re as _re
    m = _re.search(r'="([^"]*)"', text)
    if not m or not m.group(1):
        return None
    parts = m.group(1).split(",")

    try:
        if sina_code.startswith(("sh", "sz")):
            # A 股: [名称, 今开, 昨收, 当前价, 最高, 最低, ...]
            if len(parts) < 4:
                return None
            name = parts[0].strip() or None
            current = float(parts[3])
            prev_close = float(parts[2])
        elif sina_code.startswith("hk"):
            # 港股: [英文名, 中文名, 今开, 昨收, 最高, 最低, 当前价, 涨跌, 涨跌%, ...]
            if len(parts) < 9:
                return None
            name = (parts[1].strip() or parts[0].strip()) or None
            current = float(parts[6])
            prev_close = float(parts[3])
        elif sina_code.startswith("gb_"):
            # 美股: [中文名, 当前价, 涨跌%, 日期时间, 涨跌, 开盘, 最高, 最低, 52w_hi, 52w_lo, ...]
            if len(parts) < 3:
                return None
            name = parts[0].strip() or None
            current = float(parts[1])
            # 美股字段 2 就是涨跌%(字符串或数值)
            change_pct_raw = parts[2].strip()
            prev_close = 0.0  # 不用算
            change_pct: float | None
            try:
                change_pct = float(change_pct_raw)
            except ValueError:
                change_pct = None
            if current <= 0:
                return None
            return {"name": name, "price": current, "change_pct": change_pct}
        else:
            return None
    except (ValueError, IndexError):
        return None

    if current <= 0:
        return None
    change_pct = None
    if prev_close > 0:
        change_pct = (current - prev_close) / prev_close * 100
    return {"name": name, "price": current, "change_pct": change_pct}


# 向后兼容别名
_fetch_sina_cn = _fetch_sina_quote


# ============================================================
# 工具实现
# ============================================================

_CN_SS_PREFIXES = ("5", "6", "9")  # 沪市（9 开头是 B 股）
_CN_SZ_PREFIXES = ("0", "3", "2")  # 深市


def _normalize_symbol(code: str) -> tuple[str, str, str | None]:
    """按交易所规则补全代码。返回 (normalized_symbol, market, currency_hint)。

    已带后缀的保持不变；字母代码视为美股；纯数字按开头判断市场。
    """
    s = code.strip().upper()
    if "." in s:
        if s.endswith(".SS") or s.endswith(".SZ"):
            return s, "cn", "CNY"
        if s.endswith(".HK"):
            return s, "hk", "HKD"
        return s, "us", "USD"
    if s.isdigit():
        if len(s) == 6:
            if s[0] in _CN_SS_PREFIXES:
                return f"{s}.SS", "cn", "CNY"
            if s[0] in _CN_SZ_PREFIXES:
                return f"{s}.SZ", "cn", "CNY"
        if len(s) == 5 or len(s) == 4:
            # 港股 5 位补齐；4 位前面补 0 也是港股常见
            padded = s.zfill(5)
            return f"{padded}.HK", "hk", "HKD"
    # 字母 → 美股
    return s, "us", "USD"


def tool_search_stock_by_code(args: dict, ctx: ToolContext) -> dict:
    """根据代码**或中文名字**查询股票。
    - 输入是代码（如 "513100"、"AAPL"）→ 规则补全 → 新浪/雅虎查名字
    - 输入是中文名字（如 "茅台"、"腾讯"）→ 新浪 suggest 搜 → 取最佳匹配
    - 黄金（"黄金" / "金" / "AU9999" / "上金所"）→ SGE AU99.99 现货
    - 找不到返回 error;找到返回 {symbol, market, currency, name, [unit]}
    """
    q = args.get("code") or args.get("query") or args.get("name")
    if not isinstance(q, str) or not q.strip():
        return {"error": "参数缺失(code / query / name)"}
    q = q.strip()

    # M8 ⑦: 黄金别名直达——不走 sina suggest（避免被 ETF / 基金等同名搞混）
    if q in ("黄金", "金", "AU9999", "Au9999", "au9999", "上金所", "AU99.99", "沪金"):
        return {
            "symbol": "AU9999", "market": "cn", "currency": "CNY",
            "name": "上金所 AU99.99 黄金现货",
            "unit": "克",
        }

    # 判断是"纯代码"还是"名字"
    # 纯代码:含数字/字母/点/下划线,不含中文
    is_pure_code = all(
        c.isalnum() or c in "._-" for c in q
    ) and not any("\u4e00" <= c <= "\u9fff" for c in q)

    if is_pure_code:
        symbol, market, currency = _normalize_symbol(q)
        # 统一用 Sina 实时行情拿中文名(A 股/港股/美股 都支持)
        name = _sina_name(symbol)
        return {"symbol": symbol, "market": market,
                "currency": currency, "name": name}

    # 名字搜索：调 Sina suggest
    hits = _sina_suggest(q)
    if not hits:
        return {"error": f"搜索 '{q}' 无结果;请提供具体代码(如 600519、00700.HK、AAPL)"}

    # M8 ⑤：中文名查询时把美股 ADR 推到末尾——避免"腾讯"返回 TCEHY 而不是 00700.HK。
    # 港股/A 股的中文公司一般以本地交易所为主体；ADR 是美股市场对该公司的派生上市。
    has_chinese = any("\u4e00" <= c <= "\u9fff" for c in q)
    if has_chinese:
        # 稳定排序: hk → cn → us (其他保持后面)
        priority = {"hk": 0, "cn": 1, "us": 2}
        hits = sorted(hits, key=lambda h: priority.get(h.get("market", ""), 9))

    # 取第一个匹配(suggest 已按相关性排序;中文名查询已按市场再排过)。
    # alternatives 供 LLM 参考——首选错时它能从这里找到正主
    best = hits[0]
    return {
        "symbol": best["symbol"], "market": best["market"],
        "currency": best["currency"], "name": best["name"],
        "alternatives": [
            {"symbol": h["symbol"], "name": h["name"], "market": h["market"]}
            for h in hits[1:5]
        ] if len(hits) > 1 else [],
    }


def tool_get_stock_price(args: dict, ctx: ToolContext) -> dict:
    """查最新股价。
    - 先查 stock_prices 表（5 分钟内的数据直接用）
    - 过期或没有 → 实时调 yfinance/akshare
    - 成功拉到就 upsert 到表里
    """
    symbol = args.get("symbol")
    if not isinstance(symbol, str) or not symbol.strip():
        return {"error": "symbol 参数缺失"}
    symbol = symbol.strip()

    import time
    now = int(time.time())
    cache_ttl = 5 * 60  # 5 分钟

    row = ctx.conn.execute(
        "SELECT * FROM stock_prices WHERE symbol = ? ORDER BY fetched_at DESC LIMIT 1",
        (symbol,),
    ).fetchone()
    if row and (now - row["fetched_at"]) < cache_ttl:
        return {
            "symbol": symbol, "price": row["price"],
            "currency": row["currency"], "change_pct": row["change_pct"],
            "fetched_at": row["fetched_at"], "source": row["source"],
            "cached": True,
        }

    # 实时拉
    _, market, _ = _normalize_symbol(symbol)
    from ..stock_updater import default_fetcher
    try:
        quote = default_fetcher(symbol, market)
    except Exception as e:
        if row:
            # 失败但有旧数据,返回旧的,附上 warning
            return {
                "symbol": symbol, "price": row["price"],
                "currency": row["currency"], "change_pct": row["change_pct"],
                "fetched_at": row["fetched_at"], "source": row["source"],
                "cached": True, "warning": f"实时拉取失败,用缓存：{e}",
            }
        return {"error": f"无法获取 {symbol} 股价: {e}"}
    if quote is None:
        if row:
            return {
                "symbol": symbol, "price": row["price"],
                "currency": row["currency"], "change_pct": row["change_pct"],
                "fetched_at": row["fetched_at"], "source": row["source"],
                "cached": True, "warning": "实时拉取无数据,用缓存",
            }
        return {"error": f"{symbol} 数据源返回空"}

    ctx.conn.execute(
        "INSERT INTO stock_prices (symbol, price, currency, change_pct, fetched_at, source)"
        " VALUES (?,?,?,?,?,?)",
        (quote.symbol, quote.price, quote.currency, quote.change_pct, now, quote.source),
    )
    return {
        "symbol": quote.symbol, "price": quote.price,
        "currency": quote.currency, "change_pct": quote.change_pct,
        "fetched_at": now, "source": quote.source, "cached": False,
    }


def tool_list_holdings(args: dict, ctx: ToolContext) -> dict:
    """列出当前持仓。可按账户名过滤。"""
    account_name = args.get("account_name")
    if account_name:
        rows = ctx.conn.execute(
            "SELECT h.symbol, h.quantity, h.avg_cost, h.currency, h.market, a.name AS account"
            " FROM holdings h JOIN accounts a ON a.id = h.account_id"
            " WHERE a.name = ?"
            " ORDER BY h.symbol",
            (account_name,),
        ).fetchall()
    else:
        rows = ctx.conn.execute(
            "SELECT h.symbol, h.quantity, h.avg_cost, h.currency, h.market, a.name AS account"
            " FROM holdings h JOIN accounts a ON a.id = h.account_id"
            " ORDER BY a.name, h.symbol"
        ).fetchall()
    return {
        "holdings": [
            {
                "symbol": r["symbol"], "quantity": r["quantity"],
                "avg_cost": r["avg_cost"], "currency": r["currency"],
                "market": r["market"], "account": r["account"],
            }
            for r in rows
        ],
    }


# ============================================================
# Brief helpers（≤40 字中文进度描述，供 SSE 进度推送使用）
# ============================================================

_BRIEF_MAX_LEN: int = 40  # UI single-line budget for SSE step rows

# Helpers pre-truncate inputs as a courtesy (leaves room for template chars like
# '查询 ""' or ' 行情'); registry enforces _BRIEF_MAX_LEN as the final backstop.
def _brief_search_before(args: dict) -> str:
    code = str(args.get("code", ""))[:30]
    return f'查询 "{code}"'


def _brief_search_after(args: dict, result: dict) -> str:
    if "error" in result or not result.get("symbol"):
        code = str(args.get("code", ""))[:24]
        return f'未找到 "{code}"'
    symbol = result.get("symbol", "")
    name = result.get("name", "")
    return f"{symbol} {name}"[:40]


def _brief_price_before(args: dict) -> str:
    symbol = str(args.get("symbol", ""))[:30]
    return f"获取 {symbol} 行情"


def _brief_price_after(args: dict, result: dict) -> str:
    if "error" in result or "price" not in result:
        return "行情不可用"
    price = float(result.get("price", 0))
    currency = result.get("currency", "")
    change = result.get("change_percent", 0)
    return f"{price:.2f} {currency} ({change:+.2f}%)"[:40]


def _brief_holdings_before(args: dict) -> str:
    name = args.get("account_name") or "全部"
    return f"读取 {name} 持仓"[:40]


def _brief_holdings_after(args: dict, result: dict) -> str:
    holdings = result.get("holdings", [])
    n = len(holdings) if isinstance(holdings, list) else 0
    return f"{n} 只持仓"


# ============================================================
# 注册表
# ============================================================

DEFAULT_TOOLS: list[ToolDefinition] = [
    ToolDefinition(
        name="search_stock_by_code",
        description=(
            "按代码或中文名字查询股票/ETF/港股/美股。"
            "输入可以是代码(如 513100、600519、00700、AAPL),也可以是中文名(如 茅台、腾讯、苹果、阿里巴巴)。"
            "返回 {symbol, market, currency, name}。"
            "⚠️ 用户说中文公司名或 ETF 名字时,**必须先调此工具**拿到规范 symbol,**不要**直接把中文名当 symbol 用。"
        ),
        parameters={
            "type": "object",
            "properties": {
                "code": {"type": "string", "description": "代码(如 513100、AAPL)或中文名字(如 茅台、腾讯)"},
            },
            "required": ["code"],
        },
        execute=tool_search_stock_by_code,
        brief_before=_brief_search_before,
        brief_after=_brief_search_after,
    ),
    ToolDefinition(
        name="get_stock_price",
        description="查询股票当前价格。5 分钟内缓存过就用缓存,否则实时从数据源拉取。symbol 需要是带市场后缀的规范格式(如 AAPL、00700.HK、513100.SS)。",
        parameters={
            "type": "object",
            "properties": {
                "symbol": {"type": "string", "description": "规范化的股票代码,含市场后缀"},
            },
            "required": ["symbol"],
        },
        execute=tool_get_stock_price,
        brief_before=_brief_price_before,
        brief_after=_brief_price_after,
    ),
    ToolDefinition(
        name="list_holdings",
        description="列出用户当前的股票持仓。可选按账户名过滤。用来判断用户说的是新开仓还是加仓。",
        parameters={
            "type": "object",
            "properties": {
                "account_name": {"type": "string", "description": "账户名,省略则列所有"},
            },
            "required": [],
        },
        execute=tool_list_holdings,
        brief_before=_brief_holdings_before,
        brief_after=_brief_holdings_after,
    ),
]


class ToolRegistry:
    """按名字查工具,执行后返回 dict 结果。"""

    def __init__(self, tools: list[ToolDefinition] | None = None) -> None:
        self._tools = {t.name: t for t in (tools or DEFAULT_TOOLS)}

    def schemas(self) -> list[dict]:
        """返回 Qwen chat template 要的 tools 格式。"""
        return [t.schema() for t in self._tools.values()]

    def execute(self, name: str, args: dict, ctx: ToolContext) -> dict:
        tool = self._tools.get(name)
        if tool is None:
            return {"error": f"unknown tool: {name}"}
        try:
            return tool.execute(args, ctx)
        except Exception as e:
            return {"error": f"tool {name} execution failed: {e}"}

    def brief_for_call(self, name: str, args: dict) -> str:
        """返回工具调用前的进度描述（≤40 字），供 SSE 推送。"""
        tool = self._tools.get(name)
        if tool is None or tool.brief_before is None:
            return name
        try:
            brief = tool.brief_before(args)
        except Exception:
            return name
        return brief[:_BRIEF_MAX_LEN]

    def brief_for_result(self, name: str, args: dict, result: dict) -> str:
        """返回工具调用后的进度描述（≤40 字），供 SSE 推送。"""
        tool = self._tools.get(name)
        if tool is None or tool.brief_after is None:
            return "完成"
        try:
            brief = tool.brief_after(args, result)
        except Exception:
            return "完成"
        return brief[:_BRIEF_MAX_LEN]


# ============================================================
# tool_call 解析（Qwen3.5 输出中抽取 <tool_call>...</tool_call>）
# ============================================================

# JSON 格式：<tool_call>{"name": ..., "arguments": {...}}</tool_call>
_TOOL_CALL_JSON_RE = re.compile(r"<tool_call>\s*(\{.*?\})\s*</tool_call>", re.DOTALL)

# Hermes 格式（Qwen3.5 实际输出的）：
# <tool_call>
# <function=NAME>
# <parameter=P>VALUE</parameter>
# </function>
# </tool_call>
_TOOL_CALL_BLOCK_RE = re.compile(r"<tool_call>(.*?)</tool_call>", re.DOTALL)
_FUNCTION_RE = re.compile(r"<function=([^>]+)>(.*?)</function>", re.DOTALL)
_PARAMETER_RE = re.compile(r"<parameter=([^>]+)>(.*?)</parameter>", re.DOTALL)


@dataclass
class ParsedToolCall:
    name: str
    arguments: dict


def extract_tool_calls(raw: str) -> list[ParsedToolCall]:
    """从 LLM 输出里找所有 tool_call。支持两种格式：
    1. JSON 格式：`<tool_call>{"name": ..., "arguments": {...}}</tool_call>`（OpenAI 兼容）
    2. Hermes 格式：`<tool_call><function=NAME><parameter=P>V</parameter></function></tool_call>`
       （Qwen3 chat template 默认输出这种，mlx-vlm 走这条路径）
    """
    out: list[ParsedToolCall] = []
    for m in _TOOL_CALL_BLOCK_RE.finditer(raw):
        block = m.group(1).strip()

        # 先尝试 JSON 格式
        json_match = re.match(r"^\s*(\{.*\})\s*$", block, re.DOTALL)
        if json_match:
            try:
                obj = json.loads(json_match.group(1))
                if isinstance(obj, dict) and "name" in obj:
                    args = obj.get("arguments", {})
                    if not isinstance(args, dict):
                        args = {}
                    out.append(ParsedToolCall(name=obj["name"], arguments=args))
                    continue
            except json.JSONDecodeError:
                pass

        # 尝试 Hermes 格式
        func_match = _FUNCTION_RE.search(block)
        if func_match:
            fname = func_match.group(1).strip()
            fbody = func_match.group(2)
            args: dict = {}
            for pm in _PARAMETER_RE.finditer(fbody):
                pname = pm.group(1).strip()
                pvalue = pm.group(2).strip()
                # 尝试识别数字/布尔/None
                args[pname] = _coerce_value(pvalue)
            out.append(ParsedToolCall(name=fname, arguments=args))

    return out


def _coerce_value(raw: str):
    """Hermes 格式参数都是字符串。尝试把明显的数字/布尔转换成正确类型。"""
    s = raw.strip()
    if s.lower() in ("true", "false"):
        return s.lower() == "true"
    if s.lower() in ("null", "none"):
        return None
    # 尝试 int 再 float
    try:
        if "." not in s and "e" not in s.lower():
            return int(s)
    except ValueError:
        pass
    try:
        return float(s)
    except ValueError:
        pass
    # 纯 JSON object/array
    if (s.startswith("{") and s.endswith("}")) or (s.startswith("[") and s.endswith("]")):
        try:
            return json.loads(s)
        except json.JSONDecodeError:
            pass
    return s
