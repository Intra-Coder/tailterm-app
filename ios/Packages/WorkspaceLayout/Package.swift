// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "WorkspaceLayout",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "WorkspaceLayout", targets: ["WorkspaceLayout"])],
    targets: [
        .target(name: "WorkspaceLayout"),
        .testTarget(name: "WorkspaceLayoutTests", dependencies: ["WorkspaceLayout"]),
    ],
    swiftLanguageModes: [.v6]
)
