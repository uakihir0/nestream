// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Nestream",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Nestream", targets: ["NestreamApp"]),
        .executable(name: "nestream-agent", targets: ["NestreamAgent"]),
    ],
    targets: [
        // 配信の監督処理・設定・YouTube API など、アプリとエージェントで共有するロジック。
        .target(name: "NestreamCore"),
        // launchd から常駐起動される配信エージェント。
        .executableTarget(
            name: "NestreamAgent",
            dependencies: ["NestreamCore"]
        ),
        // 設定と状態確認のための SwiftUI アプリ。
        .executableTarget(
            name: "NestreamApp",
            dependencies: ["NestreamCore"]
        ),
        .testTarget(
            name: "NestreamCoreTests",
            dependencies: ["NestreamCore"]
        ),
    ]
)
