import SwiftUI
import LedgerKit

@main
struct VoiceLedgerApp: App {
    @State private var env: AppEnvironment

    init() {
        let fm = FileManager.default
        let supportURL: URL
        do {
            supportURL = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                    appropriateFor: nil, create: true)
        } catch {
            fatalError("failed to resolve Application Support directory: \(error)")
        }
        let dbURL = supportURL.appendingPathComponent("ledger.db")
        let store: LedgerStore
        do {
            store = try LedgerStore(path: dbURL.path)
        } catch {
            fatalError("failed to open local ledger DB at \(dbURL.path): \(error)")
        }
        let cfg = BackendConfig()
        let environment = AppEnvironment(store: store, config: cfg)
        environment.rebuildClient()
        _env = State(initialValue: environment)
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environment(env)
                .task(id: env.client != nil) {
                    guard let client = env.client else { return }
                    let coord = SyncCoordinator(store: env.store, client: client)
                    do {
                        try await coord.syncAll()
                        env.bumpDataVersion()
                    } catch {
                        // 非致命：UI 会显示本地缓存。记录到 console 方便日后调试。
                        print("[voice-ledger] initial sync failed: \(error)")
                    }
                }
        }
    }
}

struct RootTabView: View {
    enum Tab: Hashable { case home, accounts, stats, fx, settings }
    @State private var selected: Tab = .home

    var body: some View {
        TabView(selection: $selected) {
            HomeView()
                .tabItem { Label("首页", systemImage: "house.fill") }
                .tag(Tab.home)
            AccountsView()
                .tabItem { Label("账户", systemImage: "creditcard.fill") }
                .tag(Tab.accounts)
            StatsView()
                .tabItem { Label("统计", systemImage: "chart.bar.xaxis") }
                .tag(Tab.stats)
            FXView()
                .tabItem { Label("汇率", systemImage: "dollarsign.arrow.circlepath") }
                .tag(Tab.fx)
            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(Tab.settings)
        }
        // M6 R2: Liquid Glass tab bar 风格
        .tint(Color.ledgerAccent)
        .toolbarBackground(.ultraThinMaterial, for: .tabBar)
        .preferredColorScheme(.dark)
    }
}
