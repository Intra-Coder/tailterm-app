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
                    mismatch: .init(machine: machine, key: open ? nil : key, wasOpen: open), close: {}))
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

    /// The largest text on the height of a small iPhone: the words give way and scroll, the buttons keep
    /// their whole labels and nothing is drawn over anything else.
    func testAddressNoticeButtonsKeepTheirLabelsOnASmallPhone() async throws {
        let services = await addressGallery()
        let rows = await services.list.state.machines
        let machine = try XCTUnwrap(rows.first { $0.id == MachineID("100.64.0.1") })
        let navigation = WorkspaceNavigation(.connection)
        let terminal = ScriptedTerminal(), live = LiveSession(machine, terminal)
        let window = navigation.connection
        Sessions.shared.add(live)
        defer {
            window.leave()
            Sessions.shared.remove(live)
        }
        func wait(_ done: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(8)
            while !done(), ContinuousClock.now < deadline { await Task.yield() }
            _ = try XCTUnwrap(done() ? true : nil)
        }
        XCTAssertTrue(window.goBack(to: live))
        terminal.end(.dropped, cause: .dropped)
        try await wait { live.hasEnded }
        window.retry(user: services.user, access: services.access, trust: services.trust, reopening: services.reopening)
        try await wait { window.isInDoubt }
        let notice = try XCTUnwrap(navigation.notice(in: window, rows: rows, services: services))
        XCTAssertNotNil(notice.connect)

        let size = DynamicTypeSize.accessibility5
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let screen = UIWindow(windowScene: scene)
        screen.frame = CGRect(x: 0, y: 0, width: 375, height: 667)
        screen.rootViewController = UIHostingController(rootView: NavigationStack {
            SessionScreen(live: live, window: window, keys: nil, covered: false, retry: {}, closeTab: {}, machines: {},
                          options: nil, address: notice)
        }.environment(\.dynamicTypeSize, size))
        screen.isHidden = false
        defer { screen.isHidden = true }

        func element(_ id: String, in object: NSObject) -> NSObject? {
            if object.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               object.value(forKey: "accessibilityIdentifier") as? String == id { return object }
            var children = object.accessibilityElements as? [NSObject] ?? []
            if children.isEmpty, case let count = object.accessibilityElementCount(), count != NSNotFound {
                children = (0..<count).compactMap { object.accessibilityElement(at: $0) as? NSObject }
            }
            children += (object as? UIView)?.subviews ?? []
            for child in children {
                if let found = element(id, in: child) { return found }
            }
            return nil
        }
        func scrolls(_ view: UIView) -> [CGRect] {
            (view is UIScrollView ? [UIAccessibility.convertToScreenCoordinates(view.bounds, in: view)] : [])
                + view.subviews.flatMap { scrolls($0) }
        }
        let ids = ["ending-title", "session-address", "session-list"]
        func frames() -> [CGRect] { ids.compactMap { element($0, in: screen)?.accessibilityFrame } }
        // The panel measures itself and then lays out again, so two readings have to agree.
        var seen: [CGRect] = []
        try await wait {
            screen.layoutIfNeeded()
            let now = frames()
            defer { seen = now }
            return now.count == ids.count && now == seen
        }
        let (title, connect, list) = (seen[0], seen[1], seen[2])
        // What shows of the words is the area that scrolls them, the one that holds the title.
        let words = try XCTUnwrap(scrolls(screen).filter { $0.contains(CGPoint(x: title.midX, y: title.minY + 1)) }
            .min { $0.height < $1.height })
        for (first, second) in [(words, connect), (words, list), (connect, list)] {
            let shared = first.insetBy(dx: 0.5, dy: 0.5).intersection(second)
            XCTAssertTrue(shared.isNull || shared.isEmpty, "\(first) crosses \(second)")
        }
        func needed(_ button: some View, width: CGFloat) -> CGFloat {
            UIHostingController(rootView: button.environment(\.dynamicTypeSize, size))
                .sizeThatFits(in: CGSize(width: width, height: 10_000)).height
        }
        let prominent = WideButton(title: notice.display(notice.title), perform: {}).buttonStyle(.borderedProminent)
        let plain = WideButton(title: "Ver máquinas", perform: {}).buttonStyle(.bordered)
        XCTAssertGreaterThanOrEqual(connect.height, needed(prominent, width: connect.width) - 1, "Conectar a")
        XCTAssertGreaterThanOrEqual(list.height, needed(plain, width: list.width) - 1, "Ver máquinas")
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
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: view.background(Color("Surface"))
            .tint((style == .dark ? WorkspacePalette.dark : .light).color(.primary)))
        window.isHidden = false
        window.layoutIfNeeded()
        await Task.yield()
        window.layoutIfNeeded()
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), name)
        }
        window.isHidden = true
        let item = XCTAttachment(image: image)
        item.name = "TTExample-gallery-" + name
        item.lifetime = .keepAlways
        add(item)
    }
}
#endif
