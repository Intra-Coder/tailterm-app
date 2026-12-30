#if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
import Darwin
import Dispatch
import Foundation
import Observation

/// A launch has its own channel. The test posts only after seeing the state that precedes the event.
@Observable @MainActor
final class TestEvents {
    static let shared = TestEvents()
    static let holdsIdentity = ProcessInfo.processInfo.environment["TAILTERM_STILLNESS"] == "manual"
    private static let channel = ProcessInfo.processInfo.environment["TAILTERM_SAMPLE_EVENTS"]
    private(set) var identityIsStill = false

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
        listen("open-window", on: channel) { TestWindows.open() }
        listen("close-asker", on: channel) { TestWindows.closeAsker() }
        listen("close-extra-window", on: channel) { TestWindows.closeExtra() }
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
#endif
