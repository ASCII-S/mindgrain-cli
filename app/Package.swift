// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Mindgrain",
    platforms: [.macOS(.v14)],
    targets: [.executableTarget(name: "Mindgrain", swiftSettings: [.swiftLanguageMode(.v5)])]
)
