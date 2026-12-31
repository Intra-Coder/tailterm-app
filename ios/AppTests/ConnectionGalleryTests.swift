#if TAILTERMTEST && targetEnvironment(simulator)
@testable import Access
@testable import Machines
import FileBrowser
import SwiftUI
import WorkspaceLayout
import XCTest
@testable import Tailterm

/// Draws every ending and both identity sheets in light and dark. The interface tests reach the
/// endings that the test server can cause; here are also those that need a real tailnet.
@MainActor
final class ConnectionGalleryTests: XCTestCase {
    private static let endings: [(String, ConnectionEnding)] = [
        ("vpn", .failed(.vpnOff, machine: "aurora")),
        ("unreachable", .failed(.unreachable, machine: "aurora")),
        ("outside", .failed(.outsideTailnet, machine: "aurora")),
        ("login", .failed(.loginRefused, machine: "aurora")),
        ("policy", .failed(.policyDenied, machine: "aurora")),
        ("user", .failed(.unknownLoginUser, machine: "aurora")),
        ("declined", .failed(.declined, machine: "aurora")),
        ("unanswered", .failed(.unanswered, machine: "aurora")),
        ("denied", .failed(.approvalDenied, machine: "aurora")),
        ("expired", .failed(.approvalExpired, machine: "aurora")),
        ("approval-dropped", .failed(.dropped, machine: "aurora", approving: true)),
        ("question-dropped", .failed(.dropped, machine: "aurora", asking: .session)),
        ("seed-question-dropped", .failed(.dropped, machine: "aurora", asking: .firstSeed)),
        ("dropped", .failed(.dropped, machine: "aurora", wasOpen: true)),
        ("removed", .failed(.machineRemoved, machine: "aurora", wasOpen: true)),
        ("replaced", .failed(.identityReplaced, machine: "aurora", wasOpen: true)),
        ("closed", .disconnected("aurora")),
        ("missing", .missing(Machine(manual: "aurora"))),
        ("choose-short", .choose(Machine(manual: "aurora"))),
        ("unreadable", .failed(.trust(.unavailableNow), machine: "aurora")),
        ("unverified", .failed(.trust(.corrupt), machine: "aurora")),
        ("unsaved", .failed(.trust(.writeFailed), machine: "aurora")),
        ("changed", .failed(.trustWithdrawn, machine: "aurora")),
        ("terminal-refused", .failed(.channelRefused, machine: "aurora", terminal: true)),
        ("terminal-closed", .failed(.channelEnded, machine: "aurora", terminal: true)),
        ("early-drop", .failed(.dropped, machine: "aurora")),
        ("choose", .failed(.chooseMachine, machine: "aurora.exemplo.ts.net")),
    ]

    func testEveryPageDrawsInBothThemes() async throws {
        let machine = Machine(manual: "aurora")
        let key = try XCTUnwrap(HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")).display
        for (theme, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            for (name, ending) in Self.endings {
                try await draw("\(theme)-\(name)", style, page(machine, .ended(ending)))
            }
            try await draw("\(theme)-connecting", style, page(machine, .connecting))
            try await draw("\(theme)-elsewhere", style, page(ConnectionWindow(example: machine, phase: .connecting, elsewhere: true)))
            let address = try XCTUnwrap(ApprovalURL("https://login.tailscale.com/a/exemplo".utf8))
            try await draw("\(theme)-page-failed", style, page(ConnectionWindow(example: machine, phase: .connecting, pageFailed: address)))
            try await draw("\(theme)-question", style, IdentityQuestionSheet(
                question: .init(machine: "aurora", key: key), trust: {}, refuse: {}))
            for open in [false, true] {
                try await draw("\(theme)-mismatch-\(open ? "open" : "login")", style, IdentityMismatchSheet(
                    mismatch: .init(machine: machine, key: open ? nil : key, wasOpen: open),
                    example: .init(), close: {}))
            }
        }
        for (theme, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let questions: [(String, MachineRemoval.Step, MachineRemoval.Change?)] =
                [("changed", .question, .deciding), ("changed-texts", .question, .afterTexts), ("changed-part", .question, .afterPart)]
            let ends: [(String, MachineRemoval.Step, MachineRemoval.Change?)] =
                [("failed", .failed, nil), ("unfinished", .unfinished, nil)]
            let doubts: [(String, MachineRemoval.Step, MachineRemoval.Change?)] =
                [("unconfirmed", .unconfirmed, nil), ("stopped", .appeared(erased: true, informed: true), nil)]
            for (name, step, changed) in questions + ends + doubts {
                try await draw("\(theme)-removal-\(name)", style, removal(step, changed: changed))
            }
            try await draw("\(theme)-removal-unidentified", style, removal(.question, .withoutIdentity))
            try await draw("\(theme)-removal-identified", style, removal(.appeared(erased: false, informed: true), .withoutIdentity))
            try await draw("\(theme)-removal-notices", style, Notices())
        }
        // The longest text at the largest size, with the title and the end of the page.
        try await draw("large-policy", .light, page(machine, .ended(.failed(.policyDenied, machine: "aurora")))
            .environment(\.dynamicTypeSize, .accessibility5))
        try await draw("large-choose", .light, page(machine, .ended(.failed(.chooseMachine, machine: "aurora.exemplo.ts.net")))
            .environment(\.dynamicTypeSize, .accessibility5))
        try await draw("large-elsewhere", .light, page(ConnectionWindow(example: machine, phase: .connecting, elsewhere: true))
            .environment(\.dynamicTypeSize, .accessibility5))
        // Both fingerprints of a changed identity: the top of the sheet and its end.
        try await drawLarge("large-mismatch", IdentityMismatchSheet(
            mismatch: .init(machine: machine, key: key, wasOpen: false),
            example: .init(saved: [HostKey(algorithm: key.algorithm,
                                           fingerprint: "SHA256:" + String(key.fingerprint.dropFirst(7).reversed()))]),
            close: {}))
    }

    /// The contact sheets of CI have a closed list of names. Only the large drop is in it; the others are
    /// attachments of the test.
    func testDropsAndChangedIdentitiesOutsideTheSheets() async throws {
        let machine = Machine(manual: "aurora")
        let key = try XCTUnwrap(HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")).display
        // Another key: any fingerprint will do for the eye.
        let saved = HostKey(algorithm: key.algorithm, fingerprint: "SHA256:" + String(key.fingerprint.dropFirst(7).reversed()))
        // Saved keys of other types than the one received.
        let others = ["ecdsa-sha2-nistp256", "ssh-rsa"].map { HostKey(algorithm: $0, fingerprint: saved.fingerprint) }
        let cases = [
            (name: "listed", facts: IdentityMismatchSheet.Facts(saved: [saved])),
            (name: "manual", facts: .init(saved: [saved], reinstalled: RemovalText.reinstalled(canRemove: true))),
            (name: "types", facts: .init(saved: others)),
        ]
        for (theme, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            try await draw("\(theme)-question-dropped-elsewhere", style,
                           page(machine, .ended(.failed(.dropped, machine: "aurora", asking: .elsewhere))))
            try await draw("\(theme)-removed-before", style,
                           page(machine, .ended(.failed(.machineRemoved, machine: "aurora"))))
            try await draw("\(theme)-replaced-before", style,
                           page(machine, .ended(.failed(.identityReplaced, machine: "aurora"))))
            // With the orientation, without it, and with saved keys of other types.
            for each in cases {
                try await draw("\(theme)-mismatch-\(each.name)", style, IdentityMismatchSheet(
                    mismatch: .init(machine: machine, key: key, wasOpen: false), example: each.facts, close: {}))
            }
        }
        try await drawLargeDrop(machine)
    }

    func testTheSymbolGivesItsPlaceToTheTextAtAccessibilitySizes() async throws {
        let machine = Machine(manual: "aurora")
        let ended = ConnectionWindow.Phase.ended(.failed(.dropped, machine: "aurora", approving: true))
        let address = try XCTUnwrap(ApprovalURL("https://login.tailscale.com/a/exemplo".utf8))
        func page(_ phase: ConnectionWindow.Phase) -> ConnectionWindow { ConnectionWindow(example: machine, phase: phase) }
        let elsewhere = ConnectionWindow(example: machine, phase: .connecting, elsewhere: true)
        let approval = ConnectionWindow(example: machine, phase: .connecting, pageFailed: address)
        let cases: [(String, ConnectionWindow, DynamicTypeSize, Bool)] = [
            ("ended", page(ended), .large, true), ("ended", page(ended), .accessibility1, false),
            ("ended", page(ended), .accessibility5, false), ("connecting", page(.connecting), .accessibility5, true),
            ("elsewhere", elsewhere, .large, true), ("elsewhere", elsewhere, .accessibility5, false),
            ("approval", approval, .large, true), ("approval", approval, .accessibility5, false),
        ]
        for (name, model, size, drawn) in cases {
            var symbol = false
            let shown = expectation(description: "\(name) at \(size)")
            let view = ConnectionView(window: model, retry: {}, back: {}, options: {}, machines: {}, show: {},
                                      symbolAppeared: { symbol = true })
            // The page appears after what it holds.
            let window = try host(.light, NavigationStack { view.onAppear { shown.fulfill() } }
                .environment(\.dynamicTypeSize, size))
            defer { window.isHidden = true }
            let result = await XCTWaiter().fulfillment(of: [shown], timeout: 5)
            XCTAssertEqual(result, .completed, "\(name) at \(size)")
            window.layoutIfNeeded()
            XCTAssertEqual(symbol, drawn, "\(name) at \(size)")
            if name == "connecting" {
                XCTAssertNotNil(subview(UIActivityIndicatorView.self, in: window))
            }
        }
    }

    private func drawLarge(_ name: String, _ view: some View) async throws {
        let window = try host(.light, view.environment(\.dynamicTypeSize, .accessibility5))
        defer { window.isHidden = true }
        await Task.yield()
        window.layoutIfNeeded()
        attach(window, name)
        scrollToEnd(try XCTUnwrap(subview(UIScrollView.self, in: window)))
        await Task.yield()
        attach(window, name + "-end")
    }

    private func scrollToEnd(_ scroll: UIScrollView) {
        let insets = scroll.adjustedContentInset
        let end = scroll.contentSize.height - scroll.bounds.height + insets.bottom
        scroll.setContentOffset(CGPoint(x: 0, y: max(-insets.top, end)), animated: false)
    }

    /// The top and the end of a page at the largest size, and on an iPhone also lying on its side.
    private func drawLargeDrop(_ machine: Machine) async throws {
        let view = page(machine, .ended(.failed(.dropped, machine: "aurora", approving: true)))
            .environment(\.dynamicTypeSize, .accessibility5)
        let window = try host(.light, view)
        defer { window.isHidden = true }
        await Task.yield()
        window.layoutIfNeeded()
        attach(window, "large-approval-dropped")
        let scroll = try XCTUnwrap(subview(UIScrollView.self, in: window))
        scrollToEnd(scroll)
        await Task.yield()
        attach(window, "large-approval-dropped-end")

        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        let scene = try XCTUnwrap(window.windowScene)
        window.makeKeyAndVisible()
        func turn(_ orientations: UIInterfaceOrientationMask, until done: () -> Bool) async throws {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: orientations)) { XCTFail($0.localizedDescription) }
            let deadline = ContinuousClock.now + .seconds(8)
            while !done(), ContinuousClock.now < deadline { await Task.yield() }
            _ = try XCTUnwrap(done() ? true : nil, "The screen did not turn")
            window.layoutIfNeeded()
        }
        try await turn(.landscapeRight) { window.bounds.width > window.bounds.height }
        scroll.setContentOffset(CGPoint(x: 0, y: -scroll.adjustedContentInset.top), animated: false)
        await Task.yield()
        attach(window, "large-approval-dropped-landscape")
        // What is left for the text between the bar and the buttons, against the height of one line.
        let traits = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        let line = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
        let insets = scroll.adjustedContentInset
        let measures = "screen \(window.bounds.size), bar \(insets.top), buttons \(insets.bottom), "
            + "left \(scroll.bounds.height - insets.top - insets.bottom), line \(line)"
        print("Landscape at accessibility5: \(measures)")
        let note = XCTAttachment(string: measures)
        note.name = "large-approval-dropped-landscape-measures"
        note.lifetime = .keepAlways
        add(note)
        try await turn(.portrait) { window.bounds.height > window.bounds.width }
    }

    func testAddressNoticesAfterDrop() async throws {
        let services = await addressGallery()
        let rows = await services.list.state.machines
        let machine = try XCTUnwrap(rows.first { $0.id == MachineID("100.64.0.1") })
        let navigation = WorkspaceNavigation(.connection)
        let terminal = ScriptedTerminal(), live = LiveSession(machine, terminal)
        let window = navigation.connection
        Sessions.shared.add(live)
        defer {
            navigation.closeFiles()
            if let next = window.session { Sessions.shared.remove(next); next.disconnect() }
            window.leave()
            Sessions.shared.remove(live)
        }
        func wait(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !done(), ContinuousClock.now < deadline { await Task.yield() }
            _ = try XCTUnwrap(done() ? true : nil)
        }
        XCTAssertTrue(window.goBack(to: live))
        terminal.say("demo\r\núltima saída\r\n")
        try await wait { live.input.visibleLine(0)?.text.contains("demo") == true }
        let files = try XCTUnwrap(navigation.browse(machine, services: services))
        try await wait { files.model.state.phase == .ready }
        let login = files.login.window
        let access = try XCTUnwrap(services.access as? TestAccess)
        access.transport.connections.last?.end(.dropped)
        terminal.end(.dropped, cause: .dropped)
        try await wait { live.hasEnded && files.model.state.phase == .ended(.dropped) }
        let reconnect = {
            window.retry(user: services.user, access: services.access, trust: services.trust, reopening: services.reopening)
        }
        reconnect()
        await files.model.perform(.reconnect)
        try await wait { window.isInDoubt && login.isInDoubt && files.model.state.phase == .ended(.chooseMachine) }
        let failure = ConnectionWindow(example: machine, phase: .ended(.choose(machine)))
        let tablet = UIDevice.current.userInterfaceIdiom == .pad
        for (theme, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let variants = [("regular", DynamicTypeSize.large, true), ("largest", DynamicTypeSize.accessibility5, true),
                            ("missing", DynamicTypeSize.accessibility5, false)]
            for (variant, size, present) in variants {
                let shown = present ? rows : rows.filter { $0.id != machine.id }
                let sessionAction = try XCTUnwrap(navigation.notice(in: window, rows: shown, services: services))
                let filesAction = try XCTUnwrap(navigation.notice(in: login, rows: shown, services: services))
                XCTAssertEqual(sessionAction.connect != nil, present)
                XCTAssertEqual(filesAction.connect != nil, present)
                let prefix = "address-\(theme)-\(variant)"
                let page = NavigationStack {
                    ConnectionView(window: failure, retry: {}, back: {}, options: {}, machines: {}, show: {}, address: sessionAction)
                }
                let session = NavigationStack {
                    SessionScreen(live: live, window: window, keys: nil, covered: false, retry: reconnect, closeTab: {}, machines: {},
                                  options: nil, address: sessionAction)
                }
                let visit = NavigationStack {
                    FilesView(model: files.model, login: login, stack: !tablet, close: {}, machines: {}, address: filesAction)
                }
                try await draw(prefix + "-failure", style, page.environment(\.dynamicTypeSize, size))
                if tablet {
                    let panes = HStack(spacing: 0) { session; Divider(); visit.frame(width: Page.panel) }
                    try await draw(prefix + "-beside", style, panes.environment(\.dynamicTypeSize, size))
                } else {
                    try await draw(prefix + "-session", style, session.environment(\.dynamicTypeSize, size))
                    try await draw(prefix + "-files", style, visit.environment(\.dynamicTypeSize, size))
                }
            }
        }
        let connect = try XCTUnwrap(navigation.notice(in: window, rows: rows, services: services)?.connect)
        connect()
        try await wait { window.session != nil && window.session !== live }
        XCTAssertFalse(Sessions.shared.has(live))
        XCTAssertTrue(login.isInDoubt)
    }

    /// What only a failing disk or a search in the middle shows.
    private func removal(_ step: MachineRemoval.Step, changed: MachineRemoval.Change? = nil, _ presence: Removal.Presence = .omitted) -> some View {
        let answer = MachineSource(seed: "atlas", answeredAt: Date(timeIntervalSinceNow: -200))
        let facts = RemovalFacts(
            removal: Removal(machine: MachineID("nas.tail1234.ts.net")!, presence: presence, answer: answer, seed: nil, isManual: true, addition: 1,
                             mark: IdentityMark(epoch: nil, all: 0, own: 0), options: MachineOptions(), keys: [:], sighting: nil, isInformed: false),
            drafts: RemovalDrafts(texts: 2, unattributed: 1), sessions: 2)
        return RemovalSheet(sheet: RemovalText.sheet(step, facts, changed: changed, repeated: true, now: Date()), revision: 0, working: false) { _, _ in }
    }

    private struct Notices: View {
        @AccessibilityFocusState private var focus: Bool
        var body: some View {
            Form {
                UnmarkSection(state: .failed, row: .stays, name: "nas.tail1234.ts.net") {}
                UnmarkSection(state: .unconfirmed, row: .leaves, name: "nas.tail1234.ts.net") {}
                RemoveSection(offer: .blocked, name: "nas.tail1234.ts.net", focus: $focus) {}
            }
        }
    }

    private func page(_ machine: Machine, _ phase: ConnectionWindow.Phase) -> some View {
        page(ConnectionWindow(example: machine, phase: phase))
    }

    private func page(_ window: ConnectionWindow) -> some View {
        NavigationStack { ConnectionView(window: window, retry: {}, back: {}, options: {}, machines: {}, show: {}) }
    }

    private func draw(_ name: String, _ style: UIUserInterfaceStyle, _ view: some View) async throws {
        let window = try host(style, view)
        defer { window.isHidden = true }
        await Task.yield()
        window.layoutIfNeeded()
        attach(window, name)
    }

    private func host(_ style: UIUserInterfaceStyle, _ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: view.background(Color("Surface"))
            .tint((style == .dark ? WorkspacePalette.dark : .light).color(.primary)))
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private func subview<T: UIView>(_ type: T.Type, in view: UIView) -> T? {
        view as? T ?? view.subviews.lazy.compactMap { self.subview(type, in: $0) }.first
    }

    private func attach(_ window: UIWindow, _ name: String) {
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), name)
        }
        let item = XCTAttachment(image: image)
        item.name = "TTExample-gallery-" + name
        item.lifetime = .keepAlways
        add(item)
    }
}
#endif
