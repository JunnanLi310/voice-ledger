# voice-ledger

作者自用的 iOS 语音记账 App。核心交互："说一句话自动记账"。

## 架构

```
┌──────────────────┐                 ┌────────────────────────────┐
│  iPhone (SwiftUI)│  Tailscale/LAN  │   Mac (FastAPI + MLX)      │
│                  │ ───────────────▶│                            │
│  · 本地 GRDB 副本 │                 │  · SQLite 权威数据源         │
│  · 离线队列       │ ◀────────────── │  · 本地 LLM (Qwen3.5-9B-8bit)│
│  · 语音/STT       │      JSON       │  · yfinance / Sina 行情     │
└──────────────────┘                 └────────────────────────────┘
```

- **iPhone（SwiftUI · Swift 6）**：前端 + 本地 GRDB 副本 + 离线队列
- **Mac（FastAPI + MLX）**：后端 + 本地 LLM 解析 + 权威 SQLite
- **通信**：HTTP over Tailscale / 局域网，shared-secret 鉴权
- **LLM**：`mlx-community/qwen3.5-9b-8bit`（mlx-vlm，text-only 路径）

## 功能

- 🎙️ **语音记账** — iOS Speech → LLM 混合 tool calling 解析成结构化 entry
- 💰 **多币种** — CNY / USD / HKD / SGD / JPY / KRW / EUR，Frankfurter 每日汇率刷新
- 📈 **持仓跟踪** — 美股 / A 股 / 港股 / ETF + 黄金（SGE AU99.99 实时报价），entry ↔ holding 精确反扣
- 🛫 **离线队列** — 网络不可用时本地入队，恢复后自动同步
- 📅 **统计 Tab** — 日历网格 · 月 / 年 / 自定义范围 · 分类 TOP N 钻取
- ⚡️ **SSE 进度流** — `/parse/stream` 实时反馈 tool 调用阶段
- 🔄 **撤销 / 编辑** — 3 秒撤销窗 + pending review 审批页

## 跑起来

### 后端（Mac）

```bash
cd server
python3 -m venv .venv
./.venv/bin/pip install -e ".[dev]"
./.venv/bin/pip install yfinance akshare

cp .env.example .env
# 编辑 .env 填入你的 LEDGER_AUTH_TOKEN

./.venv/bin/uvicorn ledger_server.app:app --host 0.0.0.0 --port 8000
# 首次 MLX 加载 30-90 秒
```

### iOS 客户端

```bash
cd ios
xcodegen generate
open VoiceLedger.xcodeproj
```

在 Xcode 里选设备编译运行，首次启动在「设置」里填入后端 URL + Token。

## 测试

```bash
# 后端
cd server && ./.venv/bin/pytest

# LedgerKit
cd ios/LedgerKit && swift test

# iOS
cd ios && xcodebuild -scheme VoiceLedger \
  -destination 'platform=iOS Simulator,name=iPhone 17' test
```

## 状态

个人自用项目，功能按作者需求迭代。不保证向后兼容。
欢迎参考，不建议直接部署到有强安全要求的环境。

---

*In English: A voice-driven personal finance iOS app. SwiftUI frontend + FastAPI/MLX backend with a local LLM for natural-language transaction parsing. Designed for single-user deployment over Tailscale.*
