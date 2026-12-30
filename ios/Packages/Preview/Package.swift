// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Preview",
    platforms: [.iOS("26.0"), .macOS(.v15)],
    products: [.library(name: "Preview", targets: ["Preview"])],
    dependencies: [.package(path: "../FileListing"), .package(path: "../FileBrowser")],
    targets: [
        .target(name: "CMarkdown",
                exclude: ["ORIGIN", "SHA256SUMS", "preview.patch", "upstream/LICENSE.md"],
                cSettings: [.define("TAILTERM_PREVIEW")]),
        .target(name: "Preview", dependencies: ["CMarkdown", "FileListing", "FileBrowser"]),
        .testTarget(name: "PreviewTests", dependencies: ["Preview", "FileListing", "FileBrowser"]),
    ],
    swiftLanguageModes: [.v6]
)
