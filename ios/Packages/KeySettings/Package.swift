// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "KeySettings",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "KeySettings", targets: ["KeySettings"])],
    targets: [
        .target(name: "KeySettings"),
        .testTarget(name: "KeySettingsTests", dependencies: ["KeySettings"]),
    ],
    swiftLanguageModes: [.v6]
)
