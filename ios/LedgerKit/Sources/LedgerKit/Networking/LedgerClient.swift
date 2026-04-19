import Foundation

public enum LedgerClientError: Error, Equatable {
    case unauthenticated
    case notFound
    case badRequest(String)
    case server(status: Int, body: String)
    case decode(String)
    case transport(String)
}

/// HTTP client to the Mac `ledger-server` backend.
///
/// Safe to share across actors — all stored properties are `let` and
/// the underlying types (URL, String, URLSession) are Sendable.
public final class LedgerClient: Sendable {
    private let baseURL: URL
    private let authToken: String
    private let session: URLSession

    public init(baseURL: URL, authToken: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.authToken = authToken
        self.session = session
    }

    // MARK: - /health

    public func health() async throws -> HealthResponse {
        try await request(method: "GET", path: "/health", body: Optional<Bool>.none)
    }

    // MARK: - /accounts

    public func listAccounts() async throws -> [Account] {
        try await request(method: "GET", path: "/accounts", body: Optional<Bool>.none)
    }

    public func createAccount(_ req: AccountCreateRequest) async throws -> Account {
        try await request(method: "POST", path: "/accounts", body: req)
    }

    // MARK: - /categories

    public func listCategories() async throws -> [Category] {
        try await request(method: "GET", path: "/categories", body: Optional<Bool>.none)
    }

    public func createCategory(_ req: CategoryCreateRequest) async throws -> Category {
        try await request(method: "POST", path: "/categories", body: req)
    }

    // MARK: - /fx-rates

    public func fetchFXLatest() async throws -> FXLatestResponse {
        try await request(method: "GET", path: "/fx-rates/latest", body: Optional<Bool>.none)
    }

    public func fetchFXTrend(quote: Currency, days: Int = 7) async throws -> FXTrendResponse {
        let items = [
            URLQueryItem(name: "quote", value: quote.rawValue),
            URLQueryItem(name: "days", value: String(days)),
        ]
        return try await request(
            method: "GET", path: "/fx-rates",
            queryItems: items, body: Optional<Bool>.none
        )
    }

    // MARK: - /entries

    public func listEntries(since: Int = 0, limit: Int = 500) async throws -> [Entry] {
        let queryItems = [
            URLQueryItem(name: "since", value: String(since)),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        return try await request(
            method: "GET",
            path: "/entries",
            queryItems: queryItems,
            body: Optional<Bool>.none
        )
    }

    public func createManualEntry(_ req: EntryManualRequest) async throws -> Entry {
        try await request(method: "POST", path: "/entries/manual", body: req)
    }

    public func deleteEntry(id: String) async throws {
        try await requestNoContent(
            method: "DELETE",
            path: "/entries/\(id)",
            body: Optional<Bool>.none
        )
    }

    /// M5b：服务端级联删账户 + 所有引用它的 entries。返回 204。
    public func deleteAccount(id: String) async throws {
        try await requestNoContent(
            method: "DELETE",
            path: "/accounts/\(id)",
            body: Optional<Bool>.none
        )
    }

    /// M11: POST /accounts/{id}/adjust-balance — 直接对账到 targetBalance,
    /// 服务端原子计算 diff 并插入一条 "余额调整" 类别的 entry。
    /// `entryCreated` 为 nil 当 diff == 0。
    public func adjustBalance(
        accountId: String,
        target: Double,
        note: String?
    ) async throws -> AdjustBalanceResponse {
        let req = AdjustBalanceRequest(targetBalance: target, note: note)
        return try await request(
            method: "POST",
            path: "/accounts/\(accountId)/adjust-balance",
            body: req
        )
    }

    /// M5c：POST /categories/seed_defaults，幂等写入默认分类。返回新增条数。
    public func seedDefaultCategories() async throws -> Int {
        let resp: SeedCategoriesResponse = try await request(
            method: "POST",
            path: "/categories/seed_defaults",
            body: Optional<Bool>.none
        )
        return resp.added
    }

    // MARK: - /holdings (M5d)

    public func buyHolding(_ req: TradeRequest) async throws -> TradeResult {
        try await request(method: "POST", path: "/holdings/buy", body: req)
    }

    /// M8 ⑦ revised: 初始化用户已持有的资产（不动现金、不创建 entry）
    public func initHolding(_ req: HoldingInitRequest) async throws -> Holding {
        try await request(method: "POST", path: "/holdings/init", body: req)
    }

    public func sellHolding(_ req: TradeRequest) async throws -> TradeResult {
        try await request(method: "POST", path: "/holdings/sell", body: req)
    }

    public func listHoldings(accountId: String? = nil) async throws -> [Holding] {
        let queryItems: [URLQueryItem]? = accountId.map { [URLQueryItem(name: "account_id", value: $0)] }
        return try await request(
            method: "GET", path: "/holdings",
            queryItems: queryItems, body: Optional<Bool>.none
        )
    }

    public func patchHolding(id: String, quantity: Double? = nil, avgCost: Double? = nil) async throws -> Holding {
        struct Body: Codable { let quantity: Double?; let avgCost: Double? }
        return try await request(method: "PATCH", path: "/holdings/\(id)",
                                 body: Body(quantity: quantity, avgCost: avgCost))
    }

    public func deleteHolding(id: String) async throws {
        try await requestNoContent(method: "DELETE", path: "/holdings/\(id)",
                                   body: Optional<Bool>.none)
    }

    public func latestStockPrices(symbols: [String] = []) async throws -> [StockPrice] {
        var queryItems: [URLQueryItem]? = nil
        if !symbols.isEmpty {
            queryItems = [URLQueryItem(name: "symbols", value: symbols.joined(separator: ","))]
        }
        return try await request(
            method: "GET", path: "/stock-prices",
            queryItems: queryItems, body: Optional<Bool>.none
        )
    }

    @discardableResult
    public func refreshStockPrices() async throws -> Int {
        struct Resp: Codable { let updated: Int; let error: String? }
        let r: Resp = try await request(method: "POST", path: "/stock-prices/refresh",
                                        body: Optional<Bool>.none)
        return r.updated
    }

    /// 触发后端 Frankfurter 抓取最新汇率。下滑刷新触发,代替 launchd 定时任务。
    @discardableResult
    public func refreshFXRates() async throws -> Int {
        struct Resp: Codable { let updated: Int; let error: String? }
        let r: Resp = try await request(method: "POST", path: "/fx-rates/refresh",
                                        body: Optional<Bool>.none)
        return r.updated
    }

    // MARK: - /parse

    /// M5a+M5d：`/parse` 返回 ParseResponse（entries + trades）。
    public func parseVoice(_ req: ParseRequest) async throws -> ParseResponse {
        try await request(method: "POST", path: "/parse", body: req)
    }

    // MARK: - /entries PATCH

    public func patchEntry(id: String, _ req: EntryPatchRequest) async throws -> Entry {
        try await request(method: "PATCH", path: "/entries/\(id)", body: req)
    }

    // MARK: - /categories/suggestions (M8 ②)

    public func fetchCategorySuggestions() async throws -> CategorySuggestionsResponse {
        try await request(method: "GET", path: "/categories/suggestions",
                          body: Optional<Bool>.none)
    }

    @discardableResult
    public func approveCategorySuggestion(_ req: CategorySuggestionApproveRequest)
        async throws -> CategorySuggestionApproveResponse
    {
        try await request(method: "POST", path: "/categories/suggestions/approve", body: req)
    }

    @discardableResult
    public func dismissCategorySuggestion(_ req: CategorySuggestionDismissRequest)
        async throws -> CategorySuggestionDismissResponse
    {
        try await request(method: "POST", path: "/categories/suggestions/dismiss", body: req)
    }

    // MARK: - /export

    /// 拉取全量 entries CSV（含 BOM,Excel 友好）。可选时间筛选。
    public func exportCsv(since: Int = 0, until: Int? = nil) async throws -> Data {
        var items: [URLQueryItem] = [URLQueryItem(name: "since", value: String(since))]
        if let until { items.append(URLQueryItem(name: "until", value: String(until))) }
        return try await requestData(method: "GET", path: "/export/csv", queryItems: items)
    }

    // MARK: - Helpers

    func request<RequestBody: Encodable, ResponseBody: Decodable>(
        method: String,
        path: String,
        queryItems: [URLQueryItem]? = nil,
        body: RequestBody?
    ) async throws -> ResponseBody {
        let url: URL
        if let queryItems, !queryItems.isEmpty {
            var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            comps.queryItems = queryItems
            url = comps.url!
        } else {
            url = baseURL.appendingPathComponent(path)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(authToken, forHTTPHeaderField: "X-Auth-Token")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder.ledger.encode(body)
        }

        let (data, resp): (Data, URLResponse)
        do {
            (data, resp) = try await session.data(for: req)
        } catch {
            throw LedgerClientError.transport(String(describing: error))
        }

        guard let http = resp as? HTTPURLResponse else {
            throw LedgerClientError.transport("non-http response")
        }

        switch http.statusCode {
        case 200...299:
            do {
                return try JSONDecoder.ledger.decode(ResponseBody.self, from: data)
            } catch {
                throw LedgerClientError.decode(String(describing: error))
            }
        case 204:
            // No content — caller should use overload for non-returning
            throw LedgerClientError.decode("unexpected 204 for decoding call")
        case 400:
            throw LedgerClientError.badRequest(String(data: data, encoding: .utf8) ?? "")
        case 401:
            throw LedgerClientError.unauthenticated
        case 404:
            throw LedgerClientError.notFound
        default:
            throw LedgerClientError.server(status: http.statusCode,
                                            body: String(data: data, encoding: .utf8) ?? "")
        }
    }

    /// For endpoints that return raw bytes (e.g. CSV download).
    func requestData(
        method: String,
        path: String,
        queryItems: [URLQueryItem]? = nil
    ) async throws -> Data {
        let url: URL
        if let queryItems, !queryItems.isEmpty {
            var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
            comps.queryItems = queryItems
            url = comps.url!
        } else {
            url = baseURL.appendingPathComponent(path)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue(authToken, forHTTPHeaderField: "X-Auth-Token")
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw LedgerClientError.transport("non-http response")
        }
        switch http.statusCode {
        case 200...299: return data
        case 401: throw LedgerClientError.unauthenticated
        case 404: throw LedgerClientError.notFound
        default: throw LedgerClientError.server(status: http.statusCode,
                                                 body: String(data: data, encoding: .utf8) ?? "")
        }
    }

    /// For endpoints that return 204 No Content.
    func requestNoContent<RequestBody: Encodable>(
        method: String,
        path: String,
        body: RequestBody?
    ) async throws {
        var req = URLRequest(url: baseURL.appendingPathComponent(path))
        req.httpMethod = method
        req.setValue(authToken, forHTTPHeaderField: "X-Auth-Token")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONEncoder.ledger.encode(body)
        }
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw LedgerClientError.transport("non-http response")
        }
        switch http.statusCode {
        case 204: return
        case 401: throw LedgerClientError.unauthenticated
        case 404: throw LedgerClientError.notFound
        default: throw LedgerClientError.server(status: http.statusCode,
                                                 body: String(data: data, encoding: .utf8) ?? "")
        }
    }
}
