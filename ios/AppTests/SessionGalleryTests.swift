#if TAILTERMTEST && targetEnvironment(simulator)
import Access
@testable import Machines
import Shell
import SwiftUI
import TerminalInput
import XCTest
@testable import Tailterm

/// Draws the states of the Session page that the interface tests cannot cause.
@MainActor
final class SessionGalleryTests: XCTestCase {
    func testEveryPanelDrawsUnderReadableOutput() async throws {
        let key = try XCTUnwrap(HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")).display
        try await draw("late-copy") { terminal, live in
            live.setVisible(false)
            terminal.say("\u{1b}]52;c;dGV4dG8=\u{7}")
        }
        try await draw("check") { terminal, live in
            terminal.state.withLock { $0.holdsProbe = true }
            live.suspend()
            live.resume()
            live.send(.text("a"))
        }
        try await draw("exit") { terminal, _ in terminal.end(.remoteExit(7)) }
        try await draw("dropped") { terminal, _ in terminal.end(.dropped, cause: .dropped) }
        try await draw("no-status") { terminal, _ in terminal.end(.dropped, cause: .channelEnded) }
        try await draw("away") { terminal, live in
            live.suspend()
            terminal.end(.dropped, cause: .dropped)
        }
        try await draw("identity") { terminal, _ in terminal.end(.hostKeyMismatch, cause: .hostKeyMismatch(key)) }
        try await draw("replaced") { terminal, _ in terminal.end(.dropped, cause: .identityReplaced) }
        try await draw("elsewhere") { _, live in live.take(SceneID()) }
        try await draw("signal") { terminal, _ in terminal.end(.remoteSignal("")) }
        try await draw("refused") { terminal, _ in terminal.end(.dropped, cause: .channelRefused) }
        try await draw("removed") { terminal, _ in terminal.end(.dropped, cause: .machineRemoved) }
        // Reconectar when the Machine is not in the list, or cannot be told from another one.
        try await draw("missing", answer: .removed) { terminal, _ in terminal.end(.remoteExit(7)) }
        try await draw("choose", answer: .choose) { terminal, _ in terminal.end(.remoteExit(7)) }
        // The write of another window has no room to leave.
        func stuck(_ terminal: ScriptedTerminal, _ live: LiveSession) async throws {
            let window = try XCTUnwrap(live.holder)
            for _ in 0..<200 where !live.status.canWrite { try await Task.sleep(for: .milliseconds(10)) }
            terminal.state.withLock { $0.isFull = true }
            live.send(.text("a"))
            for _ in 0..<200 where terminal.state.withLock({ $0.waiting.isEmpty }) { try await Task.sleep(for: .milliseconds(10)) }
            live.release(window)
            live.take(window)
            // The first key shows the wait.
            live.send(.text("b"))
        }
        try await draw("coming") { try await stuck($0, $1) }
        try await draw("coming-stuck", comingLimit: .milliseconds(200)) { try await stuck($0, $1) }
        try await draw("large-coming-stuck", size: .accessibility5, comingLimit: .milliseconds(200)) { try await stuck($0, $1) }
        try await draw("lost") { _, live in
            let window = try XCTUnwrap(live.holder)
            for _ in 0..<200 where !live.status.canWrite { try await Task.sleep(for: .milliseconds(10)) }
            let text = live.drop(in: window)
            live.send(.key(.enter))
            text?.arrive(nil)
        }
        try await draw("copied") { _, live in live.copyVisible() }
        try await draw("new-output") { terminal, live in
            terminal.say((1...200).map { "linha \($0)\r\n" }.joined())
            for _ in 0..<200 where live.input.firstVisibleRow < 100 { try await Task.sleep(for: .milliseconds(10)) }
            live.input.scroll(rows: 20)
            terminal.say("mais uma\r\n")
        }
        try await draw("large-terminal", size: .accessibility5) { _, _ in }
        try await draw("large-exit", size: .accessibility5) { terminal, _ in terminal.end(.remoteExit(7)) }
        try await draw("large-elsewhere", size: .accessibility5) { _, live in live.take(SceneID()) }
    }

    private func draw(_ name: String, size: DynamicTypeSize = .large, answer: Reopening? = nil, comingLimit: Duration = .seconds(10),
                      _ change: (ScriptedTerminal, LiveSession) async throws -> Void) async throws {
        let terminal = ScriptedTerminal()
        let live = LiveSession(Machine(manual: "gaivota"), terminal, comingLimit: comingLimit)
        let page = ConnectionWindow(example: live.machine, phase: .open(live))
        live.take(page.id)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack {
            SessionScreen(live: live, window: page, keys: nil, covered: false, retry: {}, closeTab: {}, machines: {}, options: {})
        }.environment(\.dynamicTypeSize, size))
        window.isHidden = false
        terminal.say("\u{1b}[32mdemo\u{1b}[0m:~$ ola\r\nOlá do servidor de teste.\r\n\u{1b}[32mdemo\u{1b}[0m:~$ sair 7\r\núltima saída\r\n")
        for _ in 0..<200 where live.input.visibleLine(3)?.text.hasPrefix("última") != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await change(terminal, live)
        if let answer {
            for _ in 0..<200 where !live.hasEnded { try await Task.sleep(for: .milliseconds(10)) }
            page.retry(user: { _ in "demo" }, access: nil, reopening: { _ in answer })
        }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(live.notice != nil, ["copied", "lost"].contains(name), "The notice in " + name)
        XCTAssertEqual(live.coming != nil, name.contains("coming"), "The banner of the wait in " + name)
        if live.canvas != nil { XCTAssertEqual(live.input.font.size, size == .large ? 12 : 20, "The letter in " + name) }
        XCTAssertEqual(page.refusal != nil, answer != nil, "The answer to Reconectar in " + name)
        if name == "new-output" { XCTAssertTrue(live.status.newOutput) }
        XCTAssertEqual(live.lateCopy != nil, name == "late-copy", "The banner of a late copy in " + name)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), name)
        }
        if let canvas = live.canvas {
            let output = canvas.convert(canvas.bounds, to: window)
            XCTAssertGreaterThan(try litPixels(image, in: output), 300, "No output to read in " + name)
        } else {
            XCTAssertTrue(name.hasSuffix("elsewhere"), "No terminal in " + name)
        }
        window.isHidden = true
        window.rootViewController = nil
        let item = XCTAttachment(image: image)
        item.name = "TTExample-panel-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    /// Text is light and its background is nearly black.
    private func litPixels(_ image: UIImage, in area: CGRect) throws -> Int {
        let scaled = CGRect(x: area.minX * image.scale, y: area.minY * image.scale,
                            width: area.width * image.scale, height: area.height * image.scale).integral
        let part = try XCTUnwrap(image.cgImage?.cropping(to: scaled))
        var grey = [UInt8](repeating: 0, count: part.width * part.height)
        try grey.withUnsafeMutableBytes { bytes in
            let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: part.width, height: part.height,
                                                  bitsPerComponent: 8, bytesPerRow: part.width,
                                                  space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(part, in: CGRect(x: 0, y: 0, width: part.width, height: part.height))
        }
        return grey.count { $0 > 110 }
    }
}
#endif
