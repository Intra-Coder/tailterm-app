// swift-tools-version: 6.2

import Foundation
import PackageDescription

// The app always links SwiftTerm. Linux tests run both offline and with the pinned emulator.
#if os(macOS)
let emulator = true
#else
let emulator = ProcessInfo.processInfo.environment["TERMINAL_SWIFTTERM"] == "1"
#endif
let package = Package(
    name: "TerminalInput",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "TerminalInput", targets: ["TerminalInput"])],
    dependencies: [.package(path: "../Shell")] + (emulator ? [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git",
                 revision: "2ac12e98beadedc67cd56e622285a38f369075b8"), // 1.99.6
    ] : []),
    targets: [
        .target(name: "TerminalInput", dependencies: emulator
            ? ["Shell", .product(name: "SwiftTerm", package: "SwiftTerm")] : ["Shell"]),
        .testTarget(name: "TerminalInputTests", dependencies: ["TerminalInput", "Shell"]),
    ],
    swiftLanguageModes: [.v6]
)
