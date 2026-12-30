// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Transfers",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "Transfers", targets: ["Transfers"])],
    dependencies: [.package(path: "../FileBrowser"), .package(path: "../FileListing")],
    targets: [
        .target(name: "Transfers", dependencies: ["FileBrowser", "FileListing"]),
        .testTarget(name: "TransfersTests", dependencies: ["Transfers", "FileBrowser", "FileListing"]),
    ],
    swiftLanguageModes: [.v6]
)
