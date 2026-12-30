// Run with the Mac's Swift interpreter after both simulator suites pass.
// Only named attachments from the synthetic Debug screens are eligible.
// On Linux it only names what it would print: test_sheets.py compares that with extract-sheets.py.
#if canImport(AppKit)
import AppKit
import CryptoKit
#else
import Foundation
#endif

struct Export: Decodable {
    struct Attachment: Decodable {
        let suggestedHumanReadableName: String?
        let exportedFileName: String
    }
    let attachments: [Attachment]
}

func fail(_ reason: String) -> Never {
    print("::error::\(reason)")
    exit(1)
}

#if canImport(AppKit)
func emit(_ data: Data, as filename: String) {
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    print("::group::\(filename) (\(data.count) bytes)")
    print("TAILTERM-MEDIA BEGIN \(filename) \(digest)")
    var remaining = data.base64EncodedString()[...]
    while !remaining.isEmpty {
        print("TAILTERM-MEDIA DATA " + remaining.prefix(4096))
        remaining = remaining.dropFirst(4096)
    }
    print("TAILTERM-MEDIA END")
    print("::endgroup::")
}

func printScreen(_ image: NSImage, as filename: String) {
    // The wallpaper behind two windows takes far more bytes than the app.
    for longest in [1800, 1440, 1080, 800, 600] {
        let scale = CGFloat(longest) / max(image.size.width, image.size.height)
        let width = Int(image.size.width * scale)
        let height = Int(image.size.height * scale)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fail("Cannot create PNG canvas") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: NSRect(origin: .zero, size: bitmap.size))
        NSGraphicsContext.restoreGraphicsState()
        if let png = bitmap.representation(using: .png, properties: [:]), png.count <= 320 * 1024 {
            emit(png, as: filename)
            return
        }
    }
    fail("\(filename) exceeded 320 KiB")
}

func capture(_ name: String, in folder: URL, attachments: [Export.Attachment]) -> NSImage {
    let matches = attachments.filter { $0.suggestedHumanReadableName?.hasPrefix("TTExample-" + name + "_") == true }
    guard matches.count == 1, let file = matches.first?.exportedFileName,
          !file.contains("/"), !file.hasPrefix(".") else { fail("Expected one synthetic capture for \(name)") }
    let url = folder.appendingPathComponent(file)
    guard url.resolvingSymlinksInPath().deletingLastPathComponent().path == folder.resolvingSymlinksInPath().path,
          let image = NSImage(contentsOf: url) else { fail("Invalid image for \(name)") }
    return image
}

func draw(_ names: [String], in folder: URL, attachments: [Export.Attachment], filename: String) {
    let columns = names.count == 3 ? 3 : 2
    let rows = names.count / columns
    let portrait = filename.contains("-portrait")
    let width = portrait ? 540 : 720
    let height = portrait ? 880 : (filename.hasPrefix("iPhone") ? 380 : 576)
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: width * columns, pixelsHigh: height * rows,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fail("Cannot create JPEG canvas") }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    NSColor(white: 0.19, alpha: 1).setFill()
    NSRect(origin: .zero, size: bitmap.size).fill()
    for (index, name) in names.enumerated() {
        let image = capture(name, in: folder, attachments: attachments)
        let x = CGFloat((index % columns) * width)
        let y = CGFloat((rows - index / columns - 1) * height)
        let area = NSRect(x: x + 8, y: y + 8, width: CGFloat(width - 16), height: CGFloat(height - 44))
        let scale = min(area.width / image.size.width, area.height / image.size.height)
        let size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
        image.draw(in: NSRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                              width: size.width, height: size.height))
        (name as NSString).draw(at: NSPoint(x: x + 10, y: area.maxY + 6), withAttributes: [
            .foregroundColor: NSColor.white, .font: NSFont.systemFont(ofSize: 17, weight: .medium)
        ])
    }
    NSGraphicsContext.restoreGraphicsState()

    for quality in [0.84, 0.70, 0.52, 0.36] {
        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: quality]),
              data.count <= 180 * 1024 else { continue }
        emit(data, as: filename)
        return
    }
    fail("\(filename) exceeded 180 KiB")
}
#else
func emit(_ data: Data, as filename: String) { print("TAILTERM-MEDIA BEGIN \(filename)") }
func printScreen(_ image: String, as filename: String) { emit(Data(), as: filename) }
func capture(_ name: String, in folder: URL, attachments: [Export.Attachment]) -> String { name }
func draw(_ names: [String], in folder: URL, attachments: [Export.Attachment], filename: String) { emit(Data(), as: filename) }
#endif

func sheet(_ names: [String], in folder: URL, attachments: [Export.Attachment], filename: String) {
    for name in names where names.count == 3 || name.hasSuffix("-500pt") || name.hasSuffix("-834pt") {
        printScreen(capture(name, in: folder, attachments: attachments), as: folder.lastPathComponent + "-" + name + ".png")
    }
    draw(names, in: folder, attachments: attachments, filename: filename)
}

let results = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let selection = try String(contentsOf: results.appendingPathComponent("ui-classes"), encoding: .utf8)
let classes = Set(selection.split(separator: ",").map(String.init))
func includes(_ name: String) -> Bool { selection == "all" || classes.contains(name) }
if selection != "all" { print("TAILTERM-UI " + selection) }

var clips: [String: [String]] = [:]
for family in ["iPhone", "iPad"] {
    if let selected = ProcessInfo.processInfo.environment["FAMILY"], selected != family { continue }
    let folder = results.appendingPathComponent(family, isDirectory: true)
    let data = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
    let attachments = try JSONDecoder().decode([Export].self, from: data).flatMap(\.attachments)
    let recorded = try String(contentsOf: results.appendingPathComponent("ui-clips-" + family), encoding: .utf8)
    for clip in recorded.split(separator: ",") { clips[String(clip), default: []].append(family) }
    var screens: [String] = []
    if includes("MachineUITests") {
        screens += ["list", "search", "no-match", "invalid", "add", "options", "discard", "seed-error", "seeds", "keys"]
    }
    if includes("ListStateUITests") {
        screens += ["list", "add", "options", "seeds", "keys"].map { "large-" + $0 }
        if family == "iPad" { screens += ["search-sidebar", "narrow-list"] }
        if family == "iPhone" { screens += ["large-invalid", "large-seed-error"] }
        for theme in ["light", "dark"] {
            for state in ["release", "loading", "failure", "empty", "offline", "recent",
                          "cache-loading", "cache-failure", "warnings", "repair"] {
                screens.append(theme + "-state-" + state)
            }
        }
    }
    if includes("ManualNoticeUITests") { screens += ["notice-registry", "notice-names", "notice-unavailable"] }
    if includes("PreferenceFailureUITests") { screens += ["preference-rejected", "preference-conflict", "preference-current"] }
    if includes("ConnectionUITests") {
        screens += ["identity", "open", "disconnected", "open-landscape", "identity-dark", "refused", "mismatch",
                    "cedro", "duna", "fiorde", "approval-page", "approval", "approval-denied", "large-identity",
                    "large-fingerprint", "large-fingerprint-end", "large-failure", "release"].map { "connection-" + $0 }
        if family == "iPad" { screens += ["connection-narrow-identity", "connection-narrow-open"] }
        screens += ["gallery-large-policy", "gallery-large-elsewhere"]
        for theme in ["light", "dark"] {
            for name in ["vpn", "unreachable", "outside", "login", "policy", "user", "declined", "unanswered", "denied",
                             "expired", "approval-dropped", "dropped", "removed", "replaced", "closed", "connecting", "question", "mismatch-login", "mismatch-open",
                         "elsewhere", "page-failed", "unreadable", "unverified", "unsaved", "changed", "early-drop"] {
                screens.append("gallery-" + theme + "-" + name)
            }
        }
    }
    if includes("WorkspaceWindowUITests") && family == "iPad" {
        screens += ["connection-windows-waiting", "connection-windows-shown", "connection-windows-passed"]
    }
    for name in screens {
        let image = capture(name, in: folder, attachments: attachments)
        printScreen(image, as: family + "-" + name + ".png")
    }
    guard includes("WorkspaceUITests") else { continue }
    for theme in ["light", "dark"] {
        for orientation in ["portrait", "landscape"] {
            let names = ["machines", "session", "files"].map { "\(theme)-\(orientation)-\($0)" }
            sheet(names, in: folder, attachments: attachments, filename: "\(family)-\(theme)-\(orientation).jpg")
        }
        if family == "iPad" {
            let sidebar = ["portrait", "834pt", "1194pt"].map { "\(theme)-\($0)-sidebar" }
            sheet(sidebar, in: folder, attachments: attachments, filename: "iPad-\(theme)-sidebar.jpg")
            for (group, widths) in [("narrow", [320, 375, 500, 744]), ("wide", [834, 1133, 1194, 1366])] {
                let names = widths.map { "\(theme)-\($0)pt" }
                sheet(names, in: folder, attachments: attachments, filename: "\(family)-\(theme)-\(group).jpg")
            }
        }
    }
}
// A clip recorded by both families is saved with the family, such as iPhone-connect.mp4.
let recordings = clips.flatMap { clip, families in families.count == 1 && !["connect", "files", "files-retry", "session"].contains(clip) ? [clip] : families.map { $0 + "-" + clip } }
for name in recordings.sorted() {
    let movie = try Data(contentsOf: results.appendingPathComponent(name + ".mp4"))
    guard movie.count <= 3_900_000 else { fail("Recording exceeded 3.9 MB") }
    emit(movie, as: name + ".mp4")
}
