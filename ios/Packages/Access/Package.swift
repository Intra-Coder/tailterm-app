// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Access",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [
        .library(name: "Access", targets: ["Access"]),
        // Only test targets may depend on this one. It opens Machines' internals, so it does
        // not compile in a release build.
        .library(name: "AccessTesting", targets: ["AccessTesting"]),
    ],
    dependencies: [.package(path: "../Machines")],
    targets: [
        .target(name: "Access", dependencies: ["Machines"]),
        .target(name: "AccessTesting", dependencies: ["Access", "Machines"]),
        .testTarget(name: "AccessTests", dependencies: ["Access", "AccessTesting", "Machines"]),
    ],
    swiftLanguageModes: [.v6]
)
