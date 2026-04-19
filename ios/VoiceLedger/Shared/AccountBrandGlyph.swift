// 账户品牌识别（2026-04-18 post-M7）。
//
// 加载优先级：
//   1) Assets.xcassets/Brands/brand_<key> 真实品牌 logo（用户自行下载放入）
//   2) SF Symbol 字母圈 + 品牌色（兜底，签出即可用）
//
// 命名约定 + 下载指引见 docs/brand-logos-guide.md。

import SwiftUI
import UIKit
import LedgerKit

struct AccountBrandGlyph {
    let systemName: String
    let tint: Color
    let assetName: String?

    init(systemName: String, tint: Color, assetName: String? = nil) {
        self.systemName = systemName
        self.tint = tint
        self.assetName = assetName
    }

    static func resolve(for account: Account) -> AccountBrandGlyph {
        let n = account.name.lowercased()
        if let branded = matchBrand(nameLower: n, type: account.type) {
            return branded
        }
        return typeDefault(for: account.type)
    }

    // MARK: - View

    /// 账户 icon。优先用 Assets.xcassets/Brands/<assetName>，缺失就退回 SF Symbol + 品牌色。
    @ViewBuilder
    func iconView(size: CGFloat = 30, filled: Bool = false) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(bubbleColor(filled: filled))
                .frame(width: size, height: size)
            if hasAsset, let asset = assetName {
                Image(asset)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size * 0.62, height: size * 0.62)
            } else {
                Image(systemName: systemName)
                    .font(.system(size: size * 0.6, weight: filled ? .medium : .regular))
                    .symbolVariant(filled ? .fill : .none)
                    .foregroundStyle(tint)
            }
        }
        .frame(width: size, height: size)
    }

    private var hasAsset: Bool {
        guard let n = assetName else { return false }
        return UIImage(named: n) != nil
    }

    private func bubbleColor(filled: Bool) -> Color {
        // 有 brand asset → neutral 中性 bubble，让 logo 原色直接显示
        if hasAsset { return Color.white.opacity(0.06) }
        // 无 asset → 用品牌色铺底
        return tint.opacity(filled ? 0.18 : 0.08)
    }

    // MARK: - Brand matching

    private static func matchBrand(nameLower n: String, type: AccountType) -> AccountBrandGlyph? {
        // 第三方支付
        if n.contains("支付宝") || n.contains("alipay") {
            return .init(systemName: "a.circle",
                         tint: Color(red: 0.09, green: 0.46, blue: 1.0),
                         assetName: "brand_alipay")
        }
        if n.contains("微信") || n.contains("wechat") {
            return .init(systemName: "w.circle",
                         tint: Color(red: 0.03, green: 0.76, blue: 0.38),
                         assetName: "brand_wechat")
        }
        if n.contains("美团") || n.contains("meituan") {
            return .init(systemName: "m.circle",
                         tint: Color(red: 1.0, green: 0.77, blue: 0.0),
                         assetName: "brand_meituan")
        }
        if n.contains("云闪付") || n.contains("unionpay") || n.contains("银联") {
            return .init(systemName: "u.circle",
                         tint: Color(red: 0.82, green: 0.15, blue: 0.18),
                         assetName: "brand_unionpay")
        }
        if n.contains("paypal") {
            return .init(systemName: "p.circle",
                         tint: Color(red: 0.0, green: 0.44, blue: 0.73),
                         assetName: "brand_paypal")
        }
        if n.contains("apple pay") || n.contains("applepay") || n.contains("apple.pay") {
            return .init(systemName: "applelogo",
                         tint: .white,
                         assetName: "brand_applepay")
        }

        // 中国银行
        if n.contains("招商") || n.contains("招行") || n.contains("cmb") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.77, green: 0.10, blue: 0.19),
                         assetName: "brand_cmb")
        }
        if n.contains("建设") || n.contains("建行") || n.contains("ccb") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.0, green: 0.40, blue: 0.66),
                         assetName: "brand_ccb")
        }
        if n.contains("工商") || n.contains("工行") || n.contains("icbc") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.77, green: 0.05, blue: 0.10),
                         assetName: "brand_icbc")
        }
        if n.contains("中国银行") || n.contains("中行") || n.contains("boc") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.78, green: 0.06, blue: 0.17),
                         assetName: "brand_boc")
        }
        if n.contains("农业") || n.contains("农行") || n.contains("abc") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.0, green: 0.58, blue: 0.36),
                         assetName: "brand_abc")
        }
        if n.contains("交通银行") || n.contains("交行") || n.contains("bocom") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.0, green: 0.42, blue: 0.65),
                         assetName: "brand_bocom")
        }
        if n.contains("邮储") || n.contains("邮政") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.0, green: 0.52, blue: 0.27),
                         assetName: "brand_psbc")
        }
        if n.contains("民生") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.0, green: 0.34, blue: 0.65),
                         assetName: "brand_cmbc")
        }
        if n.contains("兴业") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.05, green: 0.31, blue: 0.55),
                         assetName: "brand_cib")
        }
        if n.contains("浦发") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.0, green: 0.36, blue: 0.66),
                         assetName: "brand_spdb")
        }
        if n.contains("中信") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.78, green: 0.10, blue: 0.19),
                         assetName: "brand_citic")
        }
        if n.contains("光大") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.78, green: 0.14, blue: 0.23),
                         assetName: "brand_ceb")
        }

        // 国际银行
        if n.contains("hsbc") || n.contains("汇丰") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.84, green: 0.0, blue: 0.05),
                         assetName: "brand_hsbc")
        }
        if n.contains("chase") {
            return .init(systemName: "building.columns",
                         tint: Color(red: 0.06, green: 0.34, blue: 0.6),
                         assetName: "brand_chase")
        }

        // 券商 / 投资
        if n.contains("富途") || n.contains("futu") || n.contains("moomoo") {
            return .init(systemName: "chart.line.uptrend.xyaxis",
                         tint: Color(red: 0.98, green: 0.42, blue: 0.05),
                         assetName: "brand_futu")
        }
        if n.contains("老虎") || n.contains("tiger") {
            return .init(systemName: "chart.line.uptrend.xyaxis",
                         tint: Color(red: 0.95, green: 0.55, blue: 0.0),
                         assetName: "brand_tiger")
        }
        if n.contains("盈透") || n.contains("ibkr") || n.contains("interactive broker") {
            return .init(systemName: "chart.line.uptrend.xyaxis",
                         tint: Color(red: 0.87, green: 0.14, blue: 0.18),
                         assetName: "brand_ibkr")
        }
        if n.contains("雪球") || n.contains("雪盈") {
            return .init(systemName: "chart.line.uptrend.xyaxis",
                         tint: Color(red: 0.09, green: 0.73, blue: 0.85),
                         assetName: "brand_xueqiu")
        }
        if n.contains("长桥") || n.contains("longbridge") {
            return .init(systemName: "chart.line.uptrend.xyaxis",
                         tint: Color(red: 0.16, green: 0.45, blue: 0.99),
                         assetName: "brand_longbridge")
        }
        if n.contains("robinhood") {
            return .init(systemName: "chart.line.uptrend.xyaxis",
                         tint: Color(red: 0.0, green: 0.78, blue: 0.5),
                         assetName: "brand_robinhood")
        }
        if n.contains("fidelity") {
            return .init(systemName: "chart.line.uptrend.xyaxis",
                         tint: Color(red: 0.0, green: 0.45, blue: 0.36),
                         assetName: "brand_fidelity")
        }

        return nil
    }

    // MARK: - Type-based fallback

    private static func typeDefault(for type: AccountType) -> AccountBrandGlyph {
        switch type {
        case .cash:
            return .init(systemName: "banknote", tint: .orange)
        case .bank:
            return .init(systemName: "building.columns", tint: .blue)
        case .payment:
            return .init(systemName: "arrow.left.arrow.right", tint: .pink)
        case .credit:
            return .init(systemName: "creditcard", tint: Color.ledgerTextSecondary)
        case .investment:
            return .init(systemName: "chart.line.uptrend.xyaxis", tint: .ledgerAccent)
        case .metal:
            // 贵金属：金色 hexagon
            return .init(systemName: "circle.hexagongrid.fill",
                         tint: Color(red: 0.93, green: 0.75, blue: 0.27))
        }
    }
}

#if DEBUG
#Preview("AccountBrandGlyph · 全品牌矩阵") {
    let samples: [(String, AccountType)] = [
        ("支付宝", .payment),
        ("微信零钱", .payment),
        ("美团支付", .payment),
        ("云闪付", .payment),
        ("PayPal", .payment),
        ("招商银行储蓄", .bank),
        ("建设银行", .bank),
        ("工商银行", .bank),
        ("农业银行", .bank),
        ("HSBC HK", .bank),
        ("富途证券", .investment),
        ("IBKR 主账户", .investment),
        ("雪球", .investment),
        ("现金红包", .cash),
        ("招行信用卡", .credit),
        ("未知账户", .bank),
    ]
    return ScrollView {
        VStack(spacing: 12) {
            ForEach(samples, id: \.0) { (name, type) in
                let acct = Account(id: name, name: name, type: type, currency: .cny,
                                   initialBalance: 0, isArchived: false, createdAt: 1, updatedAt: 1)
                let brand = AccountBrandGlyph.resolve(for: acct)
                HStack(spacing: 14) {
                    brand.iconView(size: 30, filled: false)
                    Text(name)
                        .font(.system(size: 15))
                        .foregroundStyle(.white)
                    Spacer()
                    Text(brand.assetName ?? brand.systemName)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(brand.tint)
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.vertical, 24)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color.ledgerBase)
    .preferredColorScheme(.dark)
}
#endif
