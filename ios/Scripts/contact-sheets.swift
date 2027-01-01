// Run with the Mac's Swift interpreter after both simulator suites pass. After a failure, check.sh
// adds "partial": what is missing is skipped and named, and the rest is printed.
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

var printedMedia: [String] = []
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
    printedMedia.append(filename)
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
func emit(_ data: Data, as filename: String) {
    print("TAILTERM-MEDIA BEGIN \(filename)")
    printedMedia.append(filename)
}
func printScreen(_ image: String, as filename: String) { emit(Data(), as: filename) }
func capture(_ name: String, in folder: URL, attachments: [Export.Attachment]) -> String { name }
func draw(_ names: [String], in folder: URL, attachments: [Export.Attachment], filename: String) { emit(Data(), as: filename) }
#endif

let partial = CommandLine.arguments.dropFirst(2).first == "partial"
/// Whether to go on with this name. Without "partial", what is missing fails further on.
func present(_ name: String, _ found: Bool) -> Bool {
    if partial && !found { print("Missing: \(name)") }
    return !partial || found
}
func has(_ name: String, in attachments: [Export.Attachment]) -> Bool {
    attachments.filter { $0.suggestedHumanReadableName?.hasPrefix("TTExample-" + name + "_") == true }.count == 1
}

func sheet(_ names: [String], in folder: URL, attachments: [Export.Attachment], filename: String) {
    guard present(filename, names.allSatisfy { has($0, in: attachments) }) else { return }
    for name in names where names.count == 3 || name.hasSuffix("-500pt") || name.hasSuffix("-834pt") {
        printScreen(capture(name, in: folder, attachments: attachments), as: folder.lastPathComponent + "-" + name + ".png")
    }
    draw(names, in: folder, attachments: attachments, filename: filename)
}

let results = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let selection = try String(contentsOf: results.appendingPathComponent("ui-classes"), encoding: .utf8)
let single = CommandLine.arguments.count == 5
if !single && selection != "all" { print("TAILTERM-UI " + selection) }

let batched = selection.contains(":")
for batch in batched ? ["first", "rest"] : [""] {
if single && batch != CommandLine.arguments[3] { continue }
let directory = batch.isEmpty ? results : results.appendingPathComponent(batch)
var recordings: [String] = []
for family in ["iPhone", "iPad"] {
    if single && family != CommandLine.arguments[4] { continue }
    let list = directory.appendingPathComponent("ui-classes-" + family)
    if batched && !FileManager.default.fileExists(atPath: list.path) { continue }
    let chosen = batched ? try String(contentsOf: list, encoding: .utf8) : selection
    if chosen.isEmpty { continue }
    let classes = Set(chosen.split(separator: ",").map(String.init))
    func includes(_ name: String) -> Bool { chosen == "all" || classes.contains(name) }
    let recorded = try String(contentsOf: directory.appendingPathComponent("ui-clips-" + family), encoding: .utf8)
    for clip in recorded.split(separator: ",") {
        recordings.append((["connect", "files", "files-retry", "session"].contains(clip) ? family + "-" : "") + clip)
    }
    let folder = directory.appendingPathComponent(family, isDirectory: true)
    let manifest = folder.appendingPathComponent("manifest.json")
    guard present(family, FileManager.default.fileExists(atPath: manifest.path)) else { continue }
    let data = try Data(contentsOf: manifest)
    let attachments = try JSONDecoder().decode([Export].self, from: data).flatMap(\.attachments)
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
    if includes("ManualNoticeUITests") {
        screens += ["registry", "names", "replace", "conflict", "unavailable"].map { "notice-" + $0 }
        if family == "iPhone" { screens.append("notice-conflict-large") }
    }
    if includes("PreferenceFailureUITests") {
        screens += ["rejected", "conflict", "current", "digits", "digits-saved", "large-digits", "large-digits-saved", "removed", "removed-later"].map { "preference-" + $0 }
    }
    if includes("ProtectionUITests") {
        screens += ["damage", "question", "after", "storage", "registry-dark", "registry-landscape", "large", "large-question", "large-question-end"].map { "protection-" + $0 }
        if family == "iPad" { screens.append("protection-narrow") }
    }
    if includes("ConnectionUITests") {
        screens += ["identity", "open", "disconnected", "open-landscape", "identity-dark", "refused", "mismatch",
                    "cedro", "duna", "fiorde", "approval-page", "approval", "approval-denied", "large-identity",
                    "large-fingerprint", "large-fingerprint-end", "large-failure", "release", "choose"].map { "connection-" + $0 }
        if family == "iPad" { screens += ["connection-narrow-identity", "connection-narrow-open", "connection-doubt"] }
    }
    if includes("SessionUITests") {
        screens += ["open", "output", "history", "landscape", "keyboard", "menu", "exit", "dropped", "question", "selection", "row",
                    "latched"]
            .map { "session-" + $0 }
        screens += (family == "iPad" ? ["opened-landscape", "reopened-landscape"] : ["landscape-closed"]).map { "session-" + $0 }
    }
    if includes("HomonymUITests") {
        screens += ["list", "search", "options", "large-list", "large-options", "narrow-list", "narrow-options", "identity",
                    "large-identity", "unavailable", "large-unavailable", "add-one", "add-two",
                    "large-add-one", "large-add-two", "add-address", "large-add-address"].map { "homonym-" + $0 }
    }
    if includes("RemovalUITests") {
        screens += ["unmark-stays", "options", "question", "question-landscape", "typed", "appeared", "seed",
                    "large-question", "large-question-end", "unidentified", "typed-row-left", "typed-row-left-again",
                    "taken-removed", "taken-unmarked"].map { "removal-" + $0 }
    }
    if includes("WorkspaceWindowUITests") && family == "iPad" {
        screens += ["connection-windows-waiting", "connection-windows-shown", "connection-windows-passed",
                    "connection-windows-before-removal", "connection-windows-after-removal"]
    }
    if includes("FilesUITests") {
        screens += ["home", "details", "links", "permission", "jump-error", "dropped", "empty",
                    "hidden", "landscape", "approval", "sftp", "choose", "choose-scrolled"].map { "files-" + $0 }
        if family == "iPad" { screens += ["files-beside", "files-narrow", "files-doubt", "files-protection"] }
        if family == "iPhone" { screens += ["files-large-approval", "files-large-approval-end"] }
    }
    if !batched || includes("FilesGalleryTests") {
        screens += ["large", "dark", "mismatch", "large-details", "large-error", "large-jump", "large-approval", "dark-drop", "mismatch-list", "long", "long-wide", "invisible", "two-errors",
                    "approval-wide", "choose", "dark-choose", "large-choose"].map { "gallery-files-" + $0 }
    }
    // Without a plan of the Mac, the hosted tests always run.
    if !batched || includes("SessionGalleryTests") {
        screens += ["check", "late-copy", "exit", "dropped", "no-status", "away", "identity", "replaced", "elsewhere",
                    "signal", "refused", "removed", "missing", "choose", "coming", "coming-stuck", "large-coming-stuck", "lost", "copied", "new-output", "large-terminal", "large-exit", "large-elsewhere"].map { "panel-" + $0 }
    }
    if !batched || includes("ListGalleryTests") {
        screens += ["homonyms", "homonyms-dark", "ended", "empty", "notice", "large"].map { "list-outside-" + $0 }
    }
    if !batched || includes("ConnectionGalleryTests") {
        screens += ["gallery-large-policy", "gallery-large-elsewhere", "gallery-large-choose",
                    "gallery-large-approval-dropped", "gallery-large-approval-dropped-end",
                    "gallery-large-mismatch", "gallery-large-mismatch-end"]
        if family == "iPhone" { screens.append("gallery-large-approval-dropped-landscape") }
        for theme in ["light", "dark"] {
            let panes = family == "iPad" ? ["failure", "beside"] : ["failure", "session", "files"]
            for variant in ["regular", "largest", "missing"] {
                screens += panes.map { "gallery-address-" + theme + "-" + variant + "-" + $0 }
            }
            for name in ["vpn", "unreachable", "outside", "login", "policy", "user", "declined", "unanswered", "denied",
                         "expired", "approval-dropped", "question-dropped", "seed-question-dropped", "dropped", "removed", "replaced", "closed", "connecting", "question",
                         "mismatch-login", "mismatch-open", "elsewhere", "page-failed", "unreadable", "unverified", "unsaved",
                         "changed", "early-drop", "missing", "choose", "choose-short", "terminal-refused", "terminal-closed",
                         "removal-changed", "removal-failed", "removal-unfinished", "removal-unconfirmed", "removal-stopped",
                         "removal-notices", "removal-changed-texts", "removal-changed-part", "removal-unidentified", "removal-identified"] {
                screens.append("gallery-" + theme + "-" + name)
            }
        }
    }
    for name in screens {
        guard present(family + "-" + name, has(name, in: attachments)) else { continue }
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
for name in recordings.sorted() {
    let file = directory.appendingPathComponent(name + ".mp4")
    guard present(name + ".mp4", FileManager.default.fileExists(atPath: file.path)) else { continue }
    let movie = try Data(contentsOf: file)
    guard movie.count <= 3_900_000 else { fail("Recording exceeded 3.9 MB") }
    emit(movie, as: name + ".mp4")
}
}
if single && partial {
    let path = results.appendingPathComponent(CommandLine.arguments[3])
        .appendingPathComponent("printed-" + CommandLine.arguments[4])
    try printedMedia.joined(separator: "\n").write(to: path, atomically: true, encoding: .utf8)
}
