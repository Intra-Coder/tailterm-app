// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "FileListing",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "FileListing", targets: ["FileListing"])],
    targets: [
        .target(name: "FileListing"),
        .testTarget(name: "FileListingTests", dependencies: ["FileListing"]),
    ],
    swiftLanguageModes: [.v6]
)
