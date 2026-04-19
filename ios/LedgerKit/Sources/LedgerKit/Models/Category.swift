import Foundation

public enum CategoryKind: String, Codable, CaseIterable, Sendable, Hashable {
    case expense, income
}

public struct Category: Codable, Equatable, Identifiable, Sendable, Hashable {
    public let id: String
    public var name: String
    public var kind: CategoryKind
    public var isArchived: Bool
    // M6 R1: SF Symbol + SwiftUI 系统色 token（服务器 snake_case 经 .convertFromSnakeCase 自动映射）
    public var iconName: String?
    public var iconColor: String?

    public init(
        id: String,
        name: String,
        kind: CategoryKind,
        isArchived: Bool,
        iconName: String? = nil,
        iconColor: String? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isArchived = isArchived
        self.iconName = iconName
        self.iconColor = iconColor
    }
}
