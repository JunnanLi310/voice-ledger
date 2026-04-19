// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "LedgerKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),  // 为了让 swift test 能在 Mac CLI 跑
    ],
    products: [
        .library(name: "LedgerKit", targets: ["LedgerKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "6.29.0"),
    ],
    targets: [
        .target(
            name: "LedgerKit",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "LedgerKitTests",
            dependencies: ["LedgerKit"]
        ),
    ]
)
