// swift-tools-version: 6.2
// MusicMateCore：纯逻辑包。只依赖 Foundation / ImageIO / CryptoKit / ZIPFoundation，
// 禁止 import SwiftUI、UIKit、MusicKit、StoreKit（见 docs/dev/CONVENTIONS.md）。
import PackageDescription

let package = Package(
    name: "MusicMateCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "MusicMateCore", targets: ["MusicMateCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/weichsel/ZIPFoundation.git", from: "0.9.19"),
    ],
    targets: [
        .target(
            name: "MusicMateCore",
            dependencies: [
                .product(name: "ZIPFoundation", package: "ZIPFoundation"),
            ]
        ),
        .testTarget(
            name: "MusicMateCoreTests",
            dependencies: ["MusicMateCore"]
        ),
    ]
)
