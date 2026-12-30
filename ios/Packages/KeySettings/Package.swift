// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "KeySettings",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "KeySettings", targets: ["KeySettings"])],
    dependencies: [.package(path: "../Machines")],
    targets: [
        .target(name: "KeySettings", dependencies: ["Machines"]),
        .testTarget(name: "KeySettingsTests", dependencies: ["KeySettings", "Machines"]),
    ],
    swiftLanguageModes: [.v6]
)
