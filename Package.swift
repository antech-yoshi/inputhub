// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "InputHub",
    platforms: [.macOS(.v14)],
    targets: [
        // UI を含まない中核部分（ルール判定・デバイス判定・イベントタップ）
        .target(name: "InputHubCore", path: "Sources/InputHubCore"),
        // メニューバー常駐アプリ本体
        .executableTarget(name: "InputHub", dependencies: ["InputHubCore"], path: "Sources/InputHub"),
        // 権限なしで動かせる自己テスト兼診断ツール
        .executableTarget(name: "inputhub-selftest", dependencies: ["InputHubCore"], path: "Sources/SelfTest"),
    ],
    swiftLanguageVersions: [.v5]
)
