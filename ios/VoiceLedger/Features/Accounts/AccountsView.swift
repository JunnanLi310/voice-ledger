// Editorial Finance Redesign (2026-04-18): spec §5.3
// 空态保留 EmptyStateView；非空态改 hero + inset grouped rows by currency

import SwiftUI
import LedgerKit

struct AccountsView: View {
    @Environment(AppEnvironment.self) private var env
    @State private var vm: AccountsViewModel?
    @State private var showingNewForm = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.ledgerBase.ignoresSafeArea()
                AccentAmbientGlow(tint: .ledgerAccent)
                if let vm {
                    AccountsList(vm: vm, showingNewForm: $showingNewForm)
                        .environment(env)
                }
            }
            .preferredColorScheme(.dark)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Text("账户")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: { showingNewForm = true }) {
                        Image(systemName: "plus")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .disabled(env.client == nil)
                }
            }
        }
        .onAppear {
            if vm == nil { vm = AccountsViewModel(env: env) }
        }
        .task(id: env.dataVersion) {
            vm?.reload()
        }
    }
}

private struct AccountsList: View {
    @Bindable var vm: AccountsViewModel
    @Binding var showingNewForm: Bool
    @Environment(AppEnvironment.self) private var env
    @State private var pendingDelete: Account?
    @State private var navTarget: Account?

    var body: some View {
        Group {
            if vm.accounts.isEmpty {
                EmptyStateView(
                    symbol: "building.columns",
                    title: "还没有账户",
                    message: "先加一个账户——现金、银行卡、信用卡、投资账户都可以。之后就能开始记账了。",
                    primary: .init("添加第一个账户", systemImage: "plus") {
                        showingNewForm = true
                    }
                )
            } else {
                nonEmptyContent
            }
        }
        .alert(
            deleteAlertTitle,
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { account in
            Button("取消", role: .cancel) { pendingDelete = nil }
            Button("删除", role: .destructive) {
                let id = account.id
                pendingDelete = nil
                Task { await vm.deleteAccount(id: id) }
            }
        } message: { account in
            let n = vm.referencingEntryCount(for: account.id)
            if n > 0 {
                Text("将同时删除 \(n) 条相关记录，此操作不可撤销。")
            } else {
                Text("此账户暂无相关记录，此操作不可撤销。")
            }
        }
        .sheet(isPresented: $showingNewForm) {
            AccountFormView(vm: vm) { showingNewForm = false }
        }
        .navigationDestination(item: $navTarget) { account in
            AccountDetailView(account: account).environment(env)
        }
    }

    private var nonEmptyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HeroStatCard(
                    caption: "总资产 · CNY",
                    value: MoneyFormatter.format(vm.totalAssetsCNY(), currency: .cny),
                    mainMeta: heroMeta
                )

                ForEach(grouped(), id: \.kind) { group in
                    SectionLabel(
                        text: group.kind.title,
                        trailing: sectionTrailing(for: group)
                    )
                    InsetGroupedCard {
                        ForEach(Array(group.accounts.enumerated()), id: \.element.id) { idx, a in
                            if idx > 0 { InsetGroupedDivider(insetLeading: 56) }
                            SwipeToDeleteRow(
                                onDelete: { pendingDelete = a },
                                onTap: { navTarget = a }
                            ) {
                                AccountRow(account: a, balance: vm.balance(for: a.id))
                                    .background(Color.ledgerBase)   // 覆盖底下的 delete button
                            }
                        }
                    }
                }

                if let err = vm.lastError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 28)
                        .padding(.top, 10)
                }

                Color.clear.frame(height: 60)
            }
            .padding(.top, 8)
        }
        .refreshable {
            if let client = env.client {
                // 后端拉最新汇率（账户跨币种总资产用） + 股价（投资账户市值用）。失败不阻塞 sync。
                async let fx: Int? = try? await client.refreshFXRates()
                async let stk: Int? = try? await client.refreshStockPrices()
                _ = await (fx, stk)
                let coord = SyncCoordinator(store: env.store, client: client)
                do {
                    try await coord.syncAll()
                    env.bumpDataVersion()
                } catch {
                    vm.lastError = "同步失败：\(error)"
                }
                _ = await OfflineQueueService(env: env).drain()
            }
            vm.reload()
        }
    }

    // MARK: - Derived values

    private var heroMeta: String {
        let currencies = Set(vm.accounts.map(\.currency)).count
        return "\(vm.accounts.count) 个账户 · \(currencies) 种货币"
    }

    private var deleteAlertTitle: String {
        if let a = pendingDelete { return "删除 \(a.name)?" }
        return "删除账户?"
    }

    /// 顶层按"日常 / 投资 / 贵金属"分组；同组内按货币顺序再按名字。
    private func grouped() -> [AccountGroup] {
        let daily = vm.accounts.filter { $0.type != .investment && $0.type != .metal }.sorted(by: accountOrder)
        let investment = vm.accounts.filter { $0.type == .investment }.sorted(by: accountOrder)
        let metal = vm.accounts.filter { $0.type == .metal }.sorted(by: accountOrder)
        var groups: [AccountGroup] = []
        if !daily.isEmpty { groups.append(AccountGroup(kind: .daily, accounts: daily)) }
        if !investment.isEmpty { groups.append(AccountGroup(kind: .investment, accounts: investment)) }
        if !metal.isEmpty { groups.append(AccountGroup(kind: .metal, accounts: metal)) }
        return groups
    }

    private func accountOrder(_ a: Account, _ b: Account) -> Bool {
        let order: [Currency] = [.cny, .usd, .hkd, .sgd, .jpy, .krw, .eur]
        let ao = order.firstIndex(of: a.currency) ?? 999
        let bo = order.firstIndex(of: b.currency) ?? 999
        if ao != bo { return ao < bo }
        return a.name < b.name
    }

    /// 分组 trailing：单币种 → 显示该币种小计；跨币种 → 显示 "N 个账户"
    private func sectionTrailing(for group: AccountGroup) -> String {
        let currencies = Set(group.accounts.map(\.currency))
        if currencies.count == 1, let c = currencies.first {
            let sum = group.accounts.reduce(0) { $0 + vm.balance(for: $1.id) }
            return "\(c.rawValue) · \(MoneyFormatter.format(sum, currency: c))"
        }
        return "\(group.accounts.count) 个账户"
    }
}

// MARK: - Grouping types

private enum AccountGroupKind: String, Hashable {
    case daily
    case investment
    case metal

    var title: String {
        switch self {
        case .daily: return "日常账户"
        case .investment: return "投资账户"
        case .metal: return "贵金属"
        }
    }
}

private struct AccountGroup: Hashable {
    let kind: AccountGroupKind
    let accounts: [Account]
}

private struct AccountRow: View {
    let account: Account
    let balance: Double

    var body: some View {
        let brand = AccountBrandGlyph.resolve(for: account)
        HStack(spacing: 14) {
            brand.iconView(size: 30, filled: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(account.name)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(typeLabel(account.type))
                    .font(.ledgerCaption)
                    .tracking(0.8)
                    .textCase(.uppercase)
                    .foregroundStyle(Color.ledgerTextTertiary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(MoneyFormatter.format(balance, currency: account.currency))
                    .font(.ledgerMono)
                    .foregroundStyle(balance < 0 ? Color.ledgerAccent : .white)
                if account.type == .credit && balance < 0 {
                    Text("待还")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.ledgerTextTertiary)
                } else if account.type == .investment && balance < 0 {
                    // M8 ⑥: 投资账户负余额——提示先转账拨钱
                    Text("现金透支")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.ledgerAccent)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, .ledgerRowPadding)
    }

    private func typeLabel(_ t: AccountType) -> String {
        switch t {
        case .cash: return "Cash"
        case .bank: return "Bank"
        case .payment: return "Payment"
        case .credit: return "Credit"
        case .investment: return "Investment"
        case .metal: return "Metal"
        }
    }
}
