// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Editor",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "Editor", targets: ["Editor"])],
    dependencies: [.package(path: "../Drafts"), .package(path: "../Machines")],
    targets: [
        .target(name: "Editor", dependencies: ["Drafts"]),
        .testTarget(name: "EditorTests", dependencies: ["Editor", "Drafts", "Machines"]),
    ],
    swiftLanguageModes: [.v6]
)
