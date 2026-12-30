// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "FileBrowser",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "FileBrowser", targets: ["FileBrowser"])],
    dependencies: [.package(path: "../FileListing")],
    targets: [
        .target(name: "FileBrowser", dependencies: ["FileListing"]),
        .testTarget(name: "FileBrowserTests", dependencies: ["FileBrowser", "FileListing"]),
    ],
    swiftLanguageModes: [.v6]
)
