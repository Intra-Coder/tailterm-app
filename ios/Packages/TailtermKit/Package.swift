// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "TailtermKit",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "Directory", targets: ["Directory"])],
    targets: [
        .target(name: "Directory"),
        .testTarget(name: "DirectoryTests", dependencies: ["Directory"]),
    ],
    swiftLanguageModes: [.v6]
)
