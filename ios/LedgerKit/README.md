# LedgerKit

voice-ledger iOS App 的本地库：Models + GRDB 本地存储 + Mac 后端 HTTP Client。

## 使用

```swift
import LedgerKit

// 本地 DB
let store = try LedgerStore(path: "/path/to/ledger.db")
try store.upsertAccount(...)
let accounts = try store.listAccounts()
let balance = try store.balance(accountId: "...")

// HTTP Client（背后连 Mac 的 ledger-server）
let client = LedgerClient(
    baseURL: URL(string: "https://mac.tail-xxx.ts.net:8000")!,
    authToken: "shared-secret"
)
let health = try await client.health()
let serverAccounts = try await client.listAccounts()
let entry = try await client.createManualEntry(EntryManualRequest(...))
```

## 构建与测试

```bash
cd ios/LedgerKit
swift build
swift test
```

首次运行会下载 GRDB，可能需要几十秒。

## 目录

- `Sources/LedgerKit/Models/` — Account, Category, Entry, Currency（与 Mac 后端 JSON 字段对齐）
- `Sources/LedgerKit/Storage/` — Schema (与 Mac 后端 `migrations/001_initial.sql` 一致) + `LedgerStore`（GRDB 封装）
- `Sources/LedgerKit/Networking/` — `LedgerClient`（URLSession async/await），`APITypes` 请求体
- `Tests/LedgerKitTests/` — 单元测试；网络测试通过 `TestURLProtocol` mock

## 与 Mac 后端的字段对齐

所有响应用 `snake_case → camelCase` 转换（`JSONDecoder.ledger`）。每个枚举的 `rawValue` 与 Mac 后端字符串完全一致（e.g., `EntryStatus.pendingReview` → `"pending_review"`）。

## 范围

M2a 仅做本地库和 HTTP client。以下未做：
- iOS App 壳（M2b）
- 离线队列运行时（M4）
- 语音录音 + STT（M3）
- 汇率锁定（M4）
