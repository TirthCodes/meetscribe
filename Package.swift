// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "meetscribe",
    platforms: [.macOS("26.4")],
    targets: [
        .executableTarget(
            name: "meetscribe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "meetscribeTests",
            dependencies: ["meetscribe"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
