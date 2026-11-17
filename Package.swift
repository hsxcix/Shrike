// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "Shrike",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "Shrike",
            path: "Sources/Shrike",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
