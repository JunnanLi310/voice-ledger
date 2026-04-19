"""POST /parse/stream SSE 端到端测试。"""
import json
from fastapi.testclient import TestClient
from ledger_server.app import create_app
from ledger_server.llm.mlx_runner import FakeLLMRunner
from ledger_server.llm.service import LLMService


def _parse_sse(raw: bytes) -> list[dict]:
    """按 `data: ...\n\n` 分割 SSE 流,返回 event dict 列表。"""
    events = []
    for block in raw.decode("utf-8").split("\n\n"):
        block = block.strip()
        if not block.startswith("data:"):
            continue
        payload = block[len("data:"):].strip()
        if payload:
            events.append(json.loads(payload))
    return events


def _make_app(fake_responses):
    app = create_app()
    app.state.llm_service = LLMService(
        runner=FakeLLMRunner(chat_responses=fake_responses),
        max_tool_rounds=5,
    )
    return app


def _seed_accounts(db_path: str):
    from ledger_server.db import connect, init_db
    init_db(db_path)
    conn = connect(db_path)
    conn.execute(
        "INSERT INTO accounts (id,name,type,currency,initial_balance,is_archived,created_at,updated_at) "
        "VALUES ('a1','支付宝','payment','CNY',0,0,0,0)"
    )
    conn.execute(
        "INSERT INTO categories (id,name,kind,description,is_archived) "
        "VALUES ('c1','餐饮','expense','堂食外卖',0)"
    )
    conn.commit()
    conn.close()


def _stream_body(client, path, json_body, headers) -> bytes:
    """TestClient.stream() context manager を使い SSE ボディを収集する。
    注: `with TestClient(app)` を使わず TestClient(app) 直接渡しなので lifespan は起動しない。"""
    with client.stream("POST", path, json=json_body, headers=headers) as resp:
        return resp.status_code, dict(resp.headers), b"".join(resp.iter_bytes())


def test_parse_stream_no_tools_success(env_setup, auth_token, tmp_db_path):
    _seed_accounts(tmp_db_path)
    app = _make_app([
        '{"entries":[{"type":"expense","amount":35,"currency":"CNY","account":"支付宝","category":"餐饮","occurred_at":"2026-04-15T10:00:00+08:00"}],"trades":[]}',
    ])

    client = TestClient(app)
    client.headers.update({"X-Auth-Token": auth_token})
    status, headers, body = _stream_body(
        client, "/parse/stream",
        {"text": "今天花了 35", "now_ts": 1745000000, "tz": "Asia/Shanghai"},
        {"X-Auth-Token": auth_token},
    )
    assert status == 200
    assert headers.get("content-type", "").startswith("text/event-stream")
    events = _parse_sse(body)
    types = [e["type"] for e in events]
    assert types[0] == "started"
    assert "done" in types
    done = events[-1]
    assert done["type"] == "done"
    assert len(done["result"]["entries"]) == 1
    assert done["result"]["entries"][0]["amount"] == 35


def test_parse_stream_with_tool_call(env_setup, auth_token, tmp_db_path):
    _seed_accounts(tmp_db_path)
    from ledger_server.db import connect
    c = connect(tmp_db_path)
    c.execute(
        "INSERT INTO accounts (id,name,type,currency,initial_balance,is_archived,created_at,updated_at) "
        "VALUES ('a2','IBKR','investment','USD',0,0,0,0)"
    )
    c.commit(); c.close()

    app = _make_app([
        '<tool_call>\n{"name":"search_stock_by_code","arguments":{"code":"AAPL"}}\n</tool_call>',
        '{"entries":[],"trades":[{"action":"buy","symbol":"AAPL","quantity":1,"price":200,"currency":"USD","market":"us","account":"IBKR"}]}',
    ])

    client = TestClient(app)
    _, _, body = _stream_body(
        client, "/parse/stream",
        {"text": "买 1 股 AAPL", "now_ts": 1745000000, "tz": "Asia/Shanghai"},
        {"X-Auth-Token": auth_token},
    )
    events = _parse_sse(body)
    types = [e["type"] for e in events]
    assert "tool_start" in types
    assert "tool_end" in types
    ts = next(e for e in events if e["type"] == "tool_start")
    te = next(e for e in events if e["type"] == "tool_end")
    assert ts["call_id"] == te["call_id"]
    done = next(e for e in events if e["type"] == "done")
    assert "result" in done


def test_parse_stream_llm_service_error(env_setup, auth_token, tmp_db_path):
    """LLM runner 抛异常时,_parse_core 内部捕获并返回 status=failed 的 ParsedBatch。
    stream 端点收到正常 ParsedBatch,因此发出 done 事件(而非 error),
    done.result.entries[0].status == 'failed'。"""
    _seed_accounts(tmp_db_path)
    # FakeLLMRunner 没有 chat_responses → generate_chat 会抛 IndexError
    # → LLMService 包装成 LLMServiceError → _parse_core 捕获,返回 status=failed 条目
    app = _make_app([])

    client = TestClient(app)
    _, _, body = _stream_body(
        client, "/parse/stream",
        {"text": "hi", "now_ts": 1745000000, "tz": "Asia/Shanghai"},
        {"X-Auth-Token": auth_token},
    )
    events = _parse_sse(body)
    done = next(e for e in events if e["type"] == "done")
    assert done["result"]["entries"][0]["status"] == "failed"


def test_parse_stream_unauthorized(env_setup, auth_token, tmp_db_path):
    _seed_accounts(tmp_db_path)
    app = _make_app([])
    client = TestClient(app)
    resp = client.post(
        "/parse/stream",
        json={"text": "x", "now_ts": 1745000000, "tz": "Asia/Shanghai"},
        headers={"X-Auth-Token": "wrong"},
    )
    assert resp.status_code == 401
