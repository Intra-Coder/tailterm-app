// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Transfers",
    platforms: [.iOS("26.0"), .macOS("15.4")],
    products: [.library(name: "Transfers", targets: ["Transfers"]),
               .library(name: "SFTPTransfers", targets: ["SFTPTransfers"]),
               .library(name: "PreviewTransfers", targets: ["PreviewTransfers"])],
    dependencies: [.package(path: "../Access"), .package(path: "../Preview"), .package(path: "../Machines"), .package(path: "../FileBrowser"), .package(path: "../FileListing")],
    targets: [
        .target(name: "Transfers", dependencies: ["Machines", "FileBrowser", "FileListing"]),
        .target(name: "PreviewTransfers", dependencies: ["Transfers", "Preview", "FileListing", "FileBrowser"]),
        .target(name: "SFTPTransfers", dependencies: ["Access", "Transfers", "PreviewTransfers", "FileListing", "FileBrowser"]),
        .testTarget(name: "TransfersTests", dependencies: ["SFTPTransfers", "Access", "Machines", .product(name: "AccessTesting", package: "Access"), "PreviewTransfers", "Preview", "Transfers", "FileBrowser", "FileListing"]),
    ],
    swiftLanguageModes: [.v6]
)
