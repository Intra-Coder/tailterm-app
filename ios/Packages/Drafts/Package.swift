// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Drafts",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "Drafts", targets: ["Drafts"])],
    dependencies: [.package(path: "../Machines")],
    targets: [
        .systemLibrary(name: "CDraftCrypto"),
        .target(
            name: "Drafts",
            dependencies: [
                .product(name: "Machines", package: "Machines"),
                .target(name: "CDraftCrypto", condition: .when(platforms: [.linux])),
            ],
            linkerSettings: [.linkedLibrary(":libcrypto.so.3", .when(platforms: [.linux]))]
        ),
        .testTarget(name: "DraftsTests", dependencies: ["Drafts"]),
    ],
    swiftLanguageModes: [.v6]
)
