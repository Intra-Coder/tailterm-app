// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Machines",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "Machines", targets: ["Machines"])],
    dependencies: [.package(path: "../TailtermKit")],
    targets: [
        .systemLibrary(name: "COpenSSL"),
        .target(
            name: "Machines",
            dependencies: [
                .product(name: "Directory", package: "TailtermKit"),
                .target(name: "COpenSSL", condition: .when(platforms: [.linux])),
            ],
            linkerSettings: [.linkedLibrary(":libcrypto.so.3", .when(platforms: [.linux]))]
        ),
        .testTarget(name: "MachinesTests", dependencies: ["Machines"]),
    ],
    swiftLanguageModes: [.v6]
)
