// swift-tools-version: 6.2

import Foundation
import PackageDescription

// The regular Linux job runs offline. Only the differential test links SwiftTerm.
let differential = ProcessInfo.processInfo.environment["SHELL_SWIFTTERM"] == "1"
let package = Package(
    name: "Shell",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "Shell", targets: ["Shell"])],
    dependencies: differential ? [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git",
                 revision: "2ac12e98beadedc67cd56e622285a38f369075b8"), // v1.99.6
    ] : [],
    targets: [
        .target(name: "Shell"),
        .testTarget(name: "ShellTests", dependencies: differential
            ? ["Shell", .product(name: "SwiftTerm", package: "SwiftTerm")]
            : ["Shell"]),
    ],
    swiftLanguageModes: [.v6]
)
