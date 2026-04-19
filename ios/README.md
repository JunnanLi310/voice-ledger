# voice-ledger iOS

M2b 后状态：SwiftUI 4 Tab + 手动记账端到端打通，等 M3 加上语音、M4 加 FX + 离线队列、M5 加 Widget。

## 在本机跑起来

### 1. 装工具

```bash
brew install xcodegen
```

### 2. 生成 Xcode 工程

```bash
cd ios
xcodegen generate
open VoiceLedger.xcodeproj
```

### 3. 选模拟器运行

Xcode 顶部选 "iPhone 17" 或其他 iOS 17+ 模拟器，按 ⌘R。

### 4. 启动本地 Mac 后端（另一个终端）

```bash
cd ../server
./.venv/bin/uvicorn ledger_server.app:app --port 8000
```

### 5. 在 App 里配后端

- 底部 Tab 切到 "设置"
- 点 "后端连接 & 通用"
- Mac 地址填：`http://127.0.0.1:8000`（模拟器里 localhost 通 Mac）
- Token 填：`.env` 里的 `LEDGER_AUTH_TOKEN`
- 点 "保存"，再点 "测试连接"
- 应该显示 "在线 v0.1.0"

### 6. 端到端冒烟

1. 切到 "账户" Tab → 右上 + → 新建 "支付宝" (payment, CNY)，初始余额 1000
2. 切到 "设置" → "分类管理" → 新建 "餐饮"(expense)
3. 切到 "首页" → 右上 + → 记一支出：35，支付宝，餐饮，"星巴克"，保存
4. 回到首页：总资产显示 ¥965，"最近记录"里看得到这条
5. 切 "账户" → 支付宝余额显示 ¥965
6. 在另一个终端 `curl -H "X-Auth-Token: <yourtoken>" http://127.0.0.1:8000/entries`，确认 Mac 侧也有这一条

## 语音记账冒烟（M3b）

前置：Mac 后端 `/health` 返回 `"llm":"loaded"`（真模型已加载）。

1. iPhone 模拟器本身没有麦克风，但可以用 **Device > Microphone > Internal Microphone** 模式让 Mac 麦克风接管
2. 打开 App，首页底部按住大麦克风按钮，说一句话，如 "今天在星巴克花了35块支付宝"
3. 松开 → 麦克风变蓝色 spinner → 等 2-5 秒 → 弹出绿色吐司 "已记 ¥35 支出 · 星巴克"
4. 10 秒内点"撤销" → 条目删除；不点 → 10 秒后吐司消失，条目正式落库
5. 如果 LLM 解析失败或账户名不在列表里，条目进 `pending_review`，首页会显示黄色"N 笔待处理"条幅
6. 点条幅 → 待处理列表 → 点条目 → 编辑 sheet 改金额/分类 → 保存

真机运行：Info.plist 的麦克风和语音识别权限会在首次使用时弹授权对话框，同意即可。

## 测试

```bash
cd ios
xcodebuild -project VoiceLedger.xcodeproj -scheme VoiceLedger \
    -destination 'platform=iOS Simulator,name=iPhone 17' \
    test
```

预期：约 27 个 XCTest 全绿（含 LedgerKit 的 42 个，若用同一 scheme 跑所有包依赖）。

## 目录

- `project.yml` — xcodegen 配置（真相源）
- `VoiceLedger.xcodeproj/` — 自动生成，gitignored
- `VoiceLedger/` — SwiftUI App 源
- `VoiceLedgerTests/` — XCTest 单元测试
- `LedgerKit/` — 本地 SPM 包（M2a）

## M2b 不做的

- 语音 + STT + /parse 真实调用（M3）
- 多币种资产折算（M4）
- 汇率页真实数据（M4）
- 离线队列（M4）
- Widget（M5）
- Keychain 迁移（后续打磨）

## 真机运行

模拟器用 `http://127.0.0.1` 连本机 Mac 即可；真机必须走 Tailscale：
1. Mac 装 Tailscale，`tailscale up`，记下域名如 `mac.tail-xxxx.ts.net`
2. iPhone 装 Tailscale，登录同一账号
3. App 设置里填 `https://mac.tail-xxxx.ts.net:8000`（或保留 http 并依赖 `NSAllowsLocalNetworking`）

## M4b · 离线队列 + 汇率 Tab

### 离线记账

如果录音/打字时 Mac 不可达，条目会先入 iPhone 本地 `offline_queue` 表，回主屏时 App 重启会自动 `drain`（M4b 目前靠 `.task` 在 HomeView 入场触发；未来 M5 可加后台刷新）。

触发方式：停掉 Mac uvicorn → 在 App 用打字输入一句话 → 会看到状态 "已排队"。重新启动 uvicorn 后重开 App（或杀掉重进），自动重试。

### 汇率

底部 "汇率" Tab 显示 5 个币种对 CNY 的最新汇率 + 7 日 Sparkline。数据来自 Mac 端 `/fx-rates/latest` 和 `/fx-rates?quote=X&days=7`。下拉刷新。

如果看到 "—"，说明该币种还没汇率数据。去 Mac 上跑一次 `./.venv/bin/python -m ledger_server.fx_updater`。

### 多币种总资产

首页顶部"总资产（CNY）"现在会把所有账户（含 USD/EUR/JPY/KRW/SGD）按**账户最新一笔交易的 fx_rate_to_base** 折算进来。对一个刚建的空 USD 账户（无历史 fx_rate），显示 0，等有第一笔交易后才进入总资产。
