# voice-ledger · Mac ledger-server (M1)

本目录是 voice-ledger 项目的 Mac 后端。M1 提供 FastAPI 骨架 + SQLite + 账户/分类/交易 CRUD + `/parse` stub。

## 开发启动

```bash
cd server
python3.12 -m venv .venv
./.venv/bin/pip install -e ".[dev]"
cp .env.example .env   # 编辑 LEDGER_AUTH_TOKEN 换成你自己的值

./.venv/bin/uvicorn ledger_server.app:app --reload --port 8000
```

## 测试

```bash
./.venv/bin/pytest -v
```

## 手动冒烟

```bash
TOKEN="change-me-dev-token"   # 与 .env 对齐
BASE="http://127.0.0.1:8000"

curl -s "$BASE/health"

# 建账户
ACC=$(curl -s -X POST "$BASE/accounts" \
  -H "X-Auth-Token: $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"支付宝","type":"payment","currency":"CNY"}' | jq -r .id)

# 建分类
CAT=$(curl -s -X POST "$BASE/categories" \
  -H "X-Auth-Token: $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"餐饮","kind":"expense"}' | jq -r .id)

# 手动记一笔
curl -s -X POST "$BASE/entries/manual" \
  -H "X-Auth-Token: $TOKEN" -H "Content-Type: application/json" \
  -d "{\"type\":\"expense\",\"amount\":35,\"currency\":\"CNY\",\"account_id\":\"$ACC\",\"category_id\":\"$CAT\",\"occurred_at\":$(date +%s)}" | jq

# /parse stub
curl -s -X POST "$BASE/parse" \
  -H "X-Auth-Token: $TOKEN" -H "Content-Type: application/json" \
  -d '{"text":"星巴克花了35块","now_ts":1700000000,"tz":"Asia/Shanghai"}' | jq
```

## M1 范围

- [x] FastAPI 骨架 + `/health`
- [x] SQLite schema（accounts / categories / entries）
- [x] `X-Auth-Token` shared-secret 鉴权
- [x] `/accounts` CRUD
- [x] `/categories` CRUD
- [x] `/entries/manual`、`GET /entries`、`PATCH /entries/{id}`、`DELETE /entries/{id}`
- [x] `/parse` stub（返回固定示例，未接 LLM）

## 不在 M1 范围

- ❌ MLX LLM 集成（M3）
- ❌ FX 抓取（M4）
- ❌ `fx_rate_to_base` 的交易时锁定逻辑（M4）
- ❌ `launchd` LaunchAgent 部署脚本（M5）

## LLM 集成（M3a）

`/parse` 端点现在会真实调用本地 MLX 模型（默认 `mlx-community/qwen3.5-9b-8bit`，可通过 `LEDGER_MLX_MODEL` 改）。这是一个 VLM（多模态），但我们只走文本路径（`image=None`）——通过 `mlx-vlm` 框架驱动。

首次启动会加载模型到内存，9B-8bit 大概占 ~10GB RAM，加载需要 30-90 秒（视磁盘 I/O）。加载失败时（非 Apple Silicon、模型未下载等）服务仍能启动，但 `/parse` 所有请求都会进 `failed` 状态——手动记账 (`/entries/manual`) 不受影响。

### 换一个模型

编辑 `.env`：

```
LEDGER_MLX_MODEL=你的/本地/模型ID
```

第一次加载 `mlx-vlm` 会自动从 HuggingFace 下载（如果模型 id 是 HF repo）。纯文本的 `mlx-lm` 模型理论上也兼容，但当前 `MLXRunner` 按 VLM API 写；换纯文本模型时可能要调 `mlx_runner.py` 的两处导入。

### 跑 golden set

手动跑 30+ 条"语音文本 → 期望 JSON"的回归测试：

```bash
./.venv/bin/pytest tests/test_parse_golden.py -v -m llm
```

样本在 `golden_parse_cases.jsonl`，每次改 prompt 前后都跑一下对比准确率。

### 冒烟一次 /parse

```bash
TOKEN=$(grep LEDGER_AUTH_TOKEN .env | cut -d= -f2)
BASE="http://127.0.0.1:8000"

# 先准备账户和分类
ACC=$(curl -s -X POST "$BASE/accounts" -H "X-Auth-Token: $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"支付宝","type":"payment"}' | jq -r .id)
curl -s -X POST "$BASE/categories" -H "X-Auth-Token: $TOKEN" -H "Content-Type: application/json" \
  -d '{"name":"餐饮","kind":"expense"}' > /dev/null

# 跑一条 /parse
curl -s -X POST "$BASE/parse" -H "X-Auth-Token: $TOKEN" -H "Content-Type: application/json" \
  -d '{"text":"今天在星巴克花了35块支付宝","now_ts":'$(date +%s)',"tz":"Asia/Shanghai"}' | jq
```

预期返回 status="confirmed"、account_id 指向刚建的支付宝。

## 汇率（M4a）

5 个币种对 CNY 的汇率走 [Frankfurter](https://www.frankfurter.app/)（免费、基于 ECB 数据）。

### 初始化一次

新装后手动跑一次,确保 /parse 和 /entries/manual 能处理非 CNY：

```bash
./.venv/bin/python -m ledger_server.fx_updater
```

日志会告诉你写了几条（预期 5 条：USD/SGD/JPY/KRW/EUR）。

### 每日自动更新

```bash
cp deploy/com.voiceledger.fx-updater.plist ~/Library/LaunchAgents/
# 编辑里面的绝对路径,把 /Users/ljn 换成你自己的
launchctl load ~/Library/LaunchAgents/com.voiceledger.fx-updater.plist
```

默认每天 09:00 本地时间跑一次；`RunAtLoad=true` 所以装上那一刻也会跑一次。

### 查当前汇率

```bash
curl -s -H "X-Auth-Token: $LEDGER_AUTH_TOKEN" http://127.0.0.1:$LEDGER_PORT/fx-rates/latest | jq
curl -s -H "X-Auth-Token: $LEDGER_AUTH_TOKEN" "http://127.0.0.1:$LEDGER_PORT/fx-rates?quote=USD&days=7" | jq
```

### 非 CNY 交易

现在 `/entries/manual` 和 `/parse` 都接受非 CNY。汇率逻辑：

1. 按交易 `occurred_at` 查找 **≤ 该时间** 的最新 FX 样本 → 锁定 `fx_rate_to_base`
2. 找不到就近 fallback（取库里最新一条）
3. 完全没数据（第一次没跑 updater）→ entry 落库 `pending_review`,`fx_rate_to_base=null`；补上 fx 数据后手动 PATCH 或留着未来精细修

这保证了**历史账单稳定**：哪怕今天汇率变了,你上个月的 USD 交易折算值不会跟着变。
