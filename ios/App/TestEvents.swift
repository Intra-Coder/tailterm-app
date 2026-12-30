#if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
import Darwin
import Dispatch
import Foundation
import notify
import Observation
import UIKit

/// A launch has its own channel. The test posts only after seeing the state that precedes the event.
@Observable @MainActor
final class TestEvents {
    static let shared = TestEvents()
    static let holdsIdentity = ProcessInfo.processInfo.environment["TAILTERM_STILLNESS"] == "manual"
    private static let channel = ProcessInfo.processInfo.environment["TAILTERM_SAMPLE_EVENTS"]
    private(set) var identityIsStill = false
    private static let resolution = AsyncStream<Void>.makeStream()

    static func waitForSettings() async {
        guard ProcessInfo.processInfo.arguments.contains("-sample-held-query") else { return }
        for await _ in resolution.stream { return }
    }

    static func start(_ services: MachineServices) {
        guard let channel else { return }
        let args = ProcessInfo.processInfo.arguments
        listen("report-machine", on: channel) {
            guard services.sample, args.contains("-sample-removal-returns") else { return }
            await RemovalSample.reportAgain(trust: services.trust, list: services.list)
        }
        listen("take-machine-out", on: channel) {
            guard services.sample else { return }
            await RemovalSample.takeOut(Set(args), list: services.list)
        }
        listen("identity-still", on: channel) {
            if holdsIdentity { shared.identityIsStill = true }
        }
        listen("query-again", on: channel) {
            guard services.sample, args.contains("-sample-query") else { return }
            if args.contains("-sample-held-query") {
                resolution.continuation.finish()
            } else {
                await services.list.refresh()
            }
        }
        listen("open-window", on: channel) { TestWindows.open() }
        listen("close-asker", on: channel) { TestWindows.closeAsker() }
        listen("close-extra-window", on: channel) { TestWindows.closeExtra() }
    }

    static func reportQueuedQuestion() {
        if let channel { _ = notify_post(address("seed-question-queued", on: channel)) }
    }

    static func reportWindowClosed() {
        if let channel { _ = notify_post(address("window-closed", on: channel)) }
    }

    private static func address(_ event: String, on channel: String) -> String {
        "tech.intrador.tailterm.tests.\(channel).\(event)"
    }

    private static func listen(_ event: String, on channel: String, perform: @escaping @MainActor @Sendable () async -> Void) {
        var registration: Int32 = 0
        let status = notify_register_dispatch(address(event, on: channel), &registration, .main) { _ in
            Task { await perform() }
        }
        assert(status == 0, "Could not register the example event \(event)")
    }
}

/// XCTest asks the app to open and close its example windows.
@MainActor
enum TestWindows {
    private static let arguments = ProcessInfo.processInfo.arguments
    private static var first: Set<String>?
    private static var asker: UISceneSession?
    private static var closing: Set<String> = []

    private static var failNextActivation = arguments.contains("-sample-fail-first-activation")

    static func failsActivation() -> Bool {
        defer { failNextActivation = false }
        return failNextActivation
    }

    static func open() {
        guard first == nil, arguments.contains("-sample-windows") || arguments.contains("-sample-windows-removal") else { return }
        first = Set(UIApplication.shared.openSessions.map(\.persistentIdentifier))
        UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(role: .windowApplication, userActivity: nil, options: nil), errorHandler: nil)
    }

    static func rememberAsker(_ session: UISceneSession) {
        if arguments.contains("-sample-windows") { asker = session }
    }

    static func closeAsker() {
        guard let session = asker else { return }
        asker = nil
        close(session)
    }

    static func closeExtra() {
        guard arguments.contains("-sample-windows-removal"), let first else { return }
        for session in UIApplication.shared.openSessions where !first.contains(session.persistentIdentifier) { close(session) }
    }

    static func disconnected(_ session: UISceneSession) {
        if closing.remove(session.persistentIdentifier) != nil, closing.isEmpty { TestEvents.reportWindowClosed() }
    }

    private static func close(_ session: UISceneSession) {
        closing.insert(session.persistentIdentifier)
        UIApplication.shared.requestSceneSessionDestruction(session, options: nil, errorHandler: nil)
    }
}
#endif
