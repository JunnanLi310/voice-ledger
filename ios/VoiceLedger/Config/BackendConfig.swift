import Foundation

/// 连接 Mac ledger-server 的配置。
///
/// URL + Token 持久化到 `UserDefaults`。对单用户本地 App 而言足够；
/// Tailscale 本身提供传输层加密与认证，此处的 token 是第二道防线。
/// 未来迁移 Keychain 的注意事项见本文件底部 TODO。
struct BackendConfig: Equatable {
    static let defaultsKeyBaseURL = "voiceledger.backend.baseURL"
    static let defaultsKeyAuthToken = "voiceledger.backend.authToken"

    /// 默认值为空——首次启动需要用户在「设置」里填入自己的后端 URL 和 Token。
    /// 推荐 Mac 跑后端 + 设备走 Tailscale / 同局域网连接。
    /// 配置保存在 UserDefaults，未来可迁移 Keychain（见本文件底部 TODO）。
    static let defaultBaseURLString = ""
    static let defaultAuthToken = ""

    private let defaults: UserDefaults

    var baseURL: URL?
    var authToken: String

    var isComplete: Bool {
        baseURL != nil && !authToken.isEmpty
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let s = defaults.string(forKey: Self.defaultsKeyBaseURL),
           let url = URL(string: s), url.scheme != nil {
            self.baseURL = url
        } else {
            // 首次启动：用户需在「设置」填入；空字符串 → nil URL
            self.baseURL = URL(string: Self.defaultBaseURLString)
        }
        if let stored = defaults.string(forKey: Self.defaultsKeyAuthToken), !stored.isEmpty {
            self.authToken = stored
        } else {
            self.authToken = Self.defaultAuthToken
        }
    }

    /// 将输入的字符串解析为 URL；无效输入清空 baseURL。
    mutating func setBaseURLString(_ s: String) {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            self.baseURL = nil
            return
        }
        guard let url = URL(string: trimmed), let scheme = url.scheme,
              scheme == "http" || scheme == "https" else {
            self.baseURL = nil
            return
        }
        self.baseURL = url
    }

    func save() {
        if let url = baseURL {
            defaults.set(url.absoluteString, forKey: Self.defaultsKeyBaseURL)
        } else {
            defaults.removeObject(forKey: Self.defaultsKeyBaseURL)
        }
        if authToken.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKeyAuthToken)
        } else {
            defaults.set(authToken, forKey: Self.defaultsKeyAuthToken)
        }
    }

    // TODO: 未来迁移 Keychain：token 存 `kSecClassGenericPassword`；
    //       迁移时保留一个 UserDefaults→Keychain 的一次性搬运逻辑，
    //       完成后从 UserDefaults 里删 key。
}

// MARK: - Equatable

extension BackendConfig {
    static func == (lhs: BackendConfig, rhs: BackendConfig) -> Bool {
        lhs.baseURL == rhs.baseURL && lhs.authToken == rhs.authToken
    }
}
