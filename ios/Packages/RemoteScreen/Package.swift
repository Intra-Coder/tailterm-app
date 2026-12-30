// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "RemoteScreen",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "RemoteScreen", targets: ["RemoteScreen"])],
    dependencies: [.package(path: "../PrivateRoute"), .package(path: "../Access")],
    targets: [
        .target(name: "CVNC", linkerSettings: [.linkedLibrary(":libcrypto.so.3", .when(platforms: [.linux]))]),
        .target(name: "RemoteScreen", dependencies: ["CVNC", "PrivateRoute"]),
        .testTarget(name: "RemoteScreenTests", dependencies: [
            "RemoteScreen", "PrivateRoute", .product(name: "AccessTesting", package: "Access"),
        ]),
    ],
    swiftLanguageModes: [.v6]
)
