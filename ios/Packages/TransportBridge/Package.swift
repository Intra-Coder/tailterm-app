// swift-tools-version: 6.2

import PackageDescription

// ios/Scripts/transport.sh makes this framework from ios/Transport. It is never committed,
// and only a Mac can link it. Linux builds and tests what does not touch the generated classes.
#if os(macOS)
let framework: [Target] = [.binaryTarget(name: "Transport", path: "build/Transport.xcframework")]
#else
let framework: [Target] = []
#endif

let package = Package(
    name: "TransportBridge",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "TransportBridge", targets: ["TransportBridge"])],
    dependencies: [.package(path: "../Access")],
    targets: framework + [
        .target(
            name: "TransportBridge",
            dependencies: framework.map { .target(name: $0.name) } + ["Access"],
            // The Swift side of the Go tag. The code also asks for the simulator.
            swiftSettings: [.define("TAILTERMTEST", .when(configuration: .debug))],
            linkerSettings: [
                .linkedLibrary("resolv", .when(platforms: [.iOS])),
                .linkedFramework("CoreFoundation", .when(platforms: [.iOS])),
                .linkedFramework("Security", .when(platforms: [.iOS])),
            ]
        ),
        .testTarget(name: "TransportBridgeTests", dependencies: ["TransportBridge", "Access"]),
    ],
    swiftLanguageModes: [.v6]
)
