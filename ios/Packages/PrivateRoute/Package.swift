// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "PrivateRoute",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "PrivateRoute", targets: ["PrivateRoute"])],
    dependencies: [.package(path: "../Access"), .package(path: "../Machines")],
    targets: [
        .target(name: "PrivateRoute", dependencies: ["Access", "Machines"]),
        .testTarget(name: "PrivateRouteTests", dependencies: [
            "PrivateRoute", "Machines", "Access", .product(name: "AccessTesting", package: "Access"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
