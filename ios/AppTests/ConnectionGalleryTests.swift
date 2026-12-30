#if TAILTERMTEST && targetEnvironment(simulator)
@testable import Access
@testable import Machines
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
        ("dropped", .failed(.dropped, machine: "aurora", wasOpen: true)),
        ("removed", .failed(.machineRemoved, machine: "aurora", wasOpen: true)),
        ("replaced", .failed(.identityReplaced, machine: "aurora", wasOpen: true)),
        ("closed", .disconnected("aurora")),
        ("unreadable", .failed(.trust(.unavailableNow), machine: "aurora")),
        ("unverified", .failed(.trust(.corrupt), machine: "aurora")),
        ("unsaved", .failed(.trust(.writeFailed), machine: "aurora")),
        ("changed", .failed(.trustWithdrawn, machine: "aurora")),
        ("early-drop", .failed(.dropped, machine: "aurora")),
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
        // The longest text at the largest size, with the title and the end of the page.
        try await draw("large-policy", .light, page(machine, .ended(.failed(.policyDenied, machine: "aurora")))
            .environment(\.dynamicTypeSize, .accessibility5))
        try await draw("large-elsewhere", .light, page(ConnectionWindow(example: machine, phase: .connecting, elsewhere: true))
            .environment(\.dynamicTypeSize, .accessibility5))
    }

    private func page(_ machine: Machine, _ phase: ConnectionWindow.Phase) -> some View {
        page(ConnectionWindow(example: machine, phase: phase))
    }

    private func page(_ window: ConnectionWindow) -> some View {
        NavigationStack { ConnectionView(window: window, retry: {}, back: {}, options: {}, show: {}) }
    }

    private func draw(_ name: String, _ style: UIUserInterfaceStyle, _ view: some View) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = style
        window.rootViewController = UIHostingController(rootView: view.background(Color("Surface"))
            .tint((style == .dark ? WorkspacePalette.dark : .light).color(.primary)))
        window.isHidden = false
        try await Task.sleep(for: .milliseconds(150))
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
