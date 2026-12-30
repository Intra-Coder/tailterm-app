// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "RemoteControl",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "RemoteControl", targets: ["RemoteControl"])],
    dependencies: [.package(path: "../RemoteScreen")],
    targets: [
        .target(name: "RemoteControl", dependencies: ["RemoteScreen"]),
        .testTarget(name: "RemoteControlTests", dependencies: ["RemoteControl", "RemoteScreen"]),
    ],
    swiftLanguageModes: [.v6]
)
