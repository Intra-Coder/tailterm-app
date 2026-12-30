#if canImport(SwiftTerm)
import Foundation
import SwiftTerm
import Testing
@testable import Shell

final class Probe: TerminalDelegate {
    var queries = 0
    var writes = 0
    var images = 0
    var sent: [UInt8] = []
    var clipboardAccesses = 0
    var titles: [String] = []
    /// As in the app, the delegate denies the write, the read and the asynchronous read.
    /// Only a positive control allows them, to show that the spy would notice.
    var allowSentinel = false

    func send(source: Terminal, data: ArraySlice<UInt8>) { sent += data }
    func clipboardCopy(source: Terminal, content: Data) {
        writes += 1
        if allowSentinel { clipboardAccesses += 1 }
    }
    func setTerminalTitle(source: Terminal, title: String) { titles.append(title) }
    func clipboardReadRequest(source: Terminal, selection: String) -> Bool {
        queries += 1
        return false
    }
    func clipboardRead(source: Terminal) -> Data? {
        guard allowSentinel else { return nil }
        clipboardAccesses += 1
        return Data("sentinel".utf8)
    }
    func kittyClipboardCapabilities(source: Terminal) -> KittyClipboardCapabilities { [] }
    func createImageFromBitmap(source: Terminal, bytes: inout [UInt8], width: Int, height: Int) {
        images += 1
    }
    func createImage(source: Terminal, data: Data, width: ImageSizeRequest,
                     height: ImageSizeRequest, preserveAspectRatio: Bool) { images += 1 }

    /// The headless Terminal of the app, with the options of its SwiftTermScreen.
    func makeTerminal(cols: Int = 20, rows: Int = 3) -> Terminal {
        var options = TerminalOptions(cols: cols, rows: rows)
        options.kittyClipboardPolicy = []
        options.kittyGraphics.storageLimitBytesPerScreen = 0
        options.inlineImages.maximumPixelDimension = 0
        options.enableSixelReported = false
        options.enableOsc8Hyperlinks = false
        options.maximumOscBytes = 100_016
        options.scrollback = 0
        let terminal = Terminal(delegate: self, options: options)
        // The core decodes OSC 1337 before the image delegate sees the bytes.
        terminal.registerOscHandler(code: 1337) { _ in }
        return terminal
    }
}

/// Returns what the unfiltered bytes managed to request, as a positive control.
@discardableResult
func compareWithEmulator(_ raw: [[UInt8]], _ observed: Observed, index: Int, cuts: [Int],
                         repliesAllowed: Bool = false) -> Int {
    // The original parser may accept more than Shell (e.g. invalid selectors).
    // Compare dispatches on that stream and on the exact chunks a view would get.
    let before = Probe()
    let original = before.makeTerminal()
    for part in raw { original.feed(byteArray: part) }
    #expect(before.clipboardAccesses == 0)
    let after = Probe()
    let filtered = after.makeTerminal()
    for part in observed.chunks { filtered.feed(byteArray: part) }
    let diagnostic = "case \(index), cuts \(cuts), raw reads \(before.queries), writes \(before.writes)"
    #expect(after.writes == 0 && after.queries == 0, "\(diagnostic)")
    #expect(after.clipboardAccesses == 0 && after.images == 0, "\(diagnostic)")
    #expect(repliesAllowed || after.sent.isEmpty, "\(diagnostic)")
    // An unsupported 5522 may never reach the delegate. Inspect dispatch itself too.
    var intercepted = 0
    let instrumented = after.makeTerminal()
    for code in [52, 5522] {
        instrumented.registerOscHandler(code: code) { _ in intercepted += 1 }
    }
    for part in observed.chunks { instrumented.feed(byteArray: part) }
    #expect(intercepted == 0, "\(diagnostic)")
    return before.queries + before.writes + before.images
}

/// Whether the raw bytes make the emulator ask for the clipboard. The delegate denies it anyway.
func reaches(_ parts: [[UInt8]]) -> Bool {
    let meter = Meter()
    let asked = parts.map { meter.feed($0) }.contains(true)
    #expect(meter.probe.clipboardAccesses == 0)
    #expect(!String(decoding: meter.probe.sent, as: UTF8.self).contains("]52;"))
    return asked
}

/// One emulator for many inputs. Each one that asks for something is reported.
final class Meter {
    let probe = Probe()
    private let terminal: Terminal
    private var seen = 0
    private var intercepted = 0

    init() {
        terminal = probe.makeTerminal()
        // Without the policy an OSC 5522 never reaches the delegate, so count its dispatch.
        terminal.registerOscHandler(code: 5522) { [unowned self] _ in intercepted += 1 }
    }

    func feed(_ input: [UInt8]) -> Bool {
        terminal.feed(byteArray: input)
        let total = probe.queries + probe.writes + probe.images + intercepted
        defer { seen = total }
        return total > seen
    }
}

// What the owner reads is the same with and without the filter.
@Test func visibleTextSurvivesARemovedCommand() async {
    for state in states + ["\u{1b}", "\u{1b}]2;ti", "\u{1b}]5", "\u{1b}[1<\u{d8}z"] {
        for command in commands {
            let input = bytes("A" + state) + osc + bytes(command) + st + bytes("text")
            let probe = Probe()
            let original = probe.makeTerminal()
            let filtered = probe.makeTerminal()
            original.feed(byteArray: input)
            filtered.feed(byteArray: await observe([input]).output)
            let expected = original.getLine(row: 0)?.translateToString(trimRight: true)
            #expect(expected == "Atext")
            #expect(filtered.getLine(row: 0)?.translateToString(trimRight: true) == expected, "\(state.debugDescription)")
        }
    }
}

@Test func directQueryAndPositiveControls() {
    let probe = Probe()
    let terminal = probe.makeTerminal()
    let query = osc + bytes("52;c;?") + bell
    terminal.feed(byteArray: query)
    #expect(probe.queries == 1)
    #expect(probe.clipboardRead(source: terminal) == nil)
    #expect(probe.clipboardAccesses == 0 && probe.sent.isEmpty)
    terminal.feed(byteArray: osc + bytes("52;c;YQ==") + st)
    #expect(probe.writes == 1)
    probe.allowSentinel = true
    terminal.feed(byteArray: query)
    #expect(probe.clipboardAccesses == 1)
    #expect(String(decoding: probe.sent, as: UTF8.self).contains("c2VudGluZWw="))
}

@Test func directKittyAndGraphics() async {
    let probe = Probe()
    let terminal = probe.makeTerminal()
    terminal.feed(text: "\u{1b}[?5522h\u{1b}[?5522$p")
    #expect(probe.sent == bytes("\u{1b}[?5522;0$y"))
    probe.sent = []
    terminal.feed(byteArray: osc + bytes("5522;type=read;dGV4dC9wbGFpbg==") + st)
    terminal.feed(byteArray: osc + bytes("5522;type=write") + st)
    #expect(probe.writes == 0 && probe.clipboardAccesses == 0)
    #expect(String(decoding: probe.sent, as: UTF8.self).contains("type=read:status=ENOSYS"))
    #expect(String(decoding: probe.sent, as: UTF8.self).contains("type=write:status=ENOSYS"))
    #expect(!String(decoding: probe.sent, as: UTF8.self).contains("c2VudGluZWw="))
    let sixel = bytes("\u{1b}P0;0q#1;2;100;0;0#1!3~\u{1b}\\")
    let result = await observe(sixel.map { [$0] })
    #expect(result.output.isEmpty)
    terminal.feed(byteArray: result.output)
    terminal.feed(text: "\u{1b}]8;;https://example.invalid\u{7}X\u{1b}]8;;\u{7}")
    #expect(terminal.link(at: .screen(Position(col: 0, row: 0)), mode: .explicitOnly) == nil)
    terminal.feed(text: "\u{1b}]1337;File=inline=1:SGk=\u{7}")
    terminal.feed(text: "\u{1b}_Ga=T,f=24,s=1,v=1;AAAA\u{1b}\\")
    #expect(probe.images == 0)
}

/// A declared limit. No option turns Sixel off: the emulator decodes it and hands it to the
/// delegate, so only the filter keeps it out. It is an image, not access to the clipboard.
@Test func sixelIsStoppedOnlyByTheFilter() {
    let meter = Meter()
    let sixel = bytes("\u{1b}P" + image)
    #expect(meter.feed(sixel) && meter.probe.images == 1)
    #expect(meter.probe.clipboardAccesses == 0 && meter.probe.sent.isEmpty)
    #expect(!meter.feed(filtered([sixel]).output) && meter.probe.images == 1)
}
#endif
