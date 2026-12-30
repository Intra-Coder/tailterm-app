import Machines
import SwiftUI
import UIKit

/// Which window of the app holds each connection. Access names the window that asks only by the
/// UUID that `ConnectionWindow` gave it.
@MainActor
final class ConnectionScenes {
    static let shared = ConnectionScenes()

    private struct Entry {
        weak var scene: UIWindowScene?
        weak var connection: ConnectionWindow?
    }
    private var entries: [UUID: Entry] = [:]

    init() {
        _ = NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification, object: nil, queue: .main) { [weak self] note in
            guard let scene = note.object as? UIScene else { return }
            MainActor.assumeIsolated {
                self?.closed(ObjectIdentifier(scene))
                #if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
                TestWindows.disconnected(scene.session)
                #endif
            }
        }
    }

    func keep(_ scene: UIWindowScene, for connection: ConnectionWindow) {
        entries = entries.filter { $0.value.connection != nil }
        entries[connection.scene] = Entry(scene: scene, connection: connection)
    }

    /// Open on this Machine now, in every window. Removing the Machine ends them.
    func sessions(on machine: MachineID) -> Int {
        entries.values.count { $0.connection?.machine?.id == machine && $0.connection?.phase == .open }
    }

    /// The window was closed. SwiftUI may keep its state for longer than the question may wait.
    func closed(_ id: ObjectIdentifier) {
        for (key, entry) in entries where entry.scene.map(ObjectIdentifier.init) == id {
            entry.connection?.leave()
            entries[key] = nil
        }
    }

    /// Brings to the front the window that asks now. It never creates one: a window that was closed
    /// leaves this page as it is, until Access says who asks next.
    func showAsker(of connection: ConnectionWindow) {
        guard let asker = connection.elsewhere, let scene = entries[asker]?.scene,
              UIApplication.shared.connectedScenes.contains(scene) else { return }
        UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: scene.session, userActivity: nil, options: nil)) { [weak connection] _ in
            Task { @MainActor [weak connection] in connection?.failedToShow(asker) }
        }
        #if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
        TestWindows.rememberAsker(scene.session)
        #endif
    }
}

/// Tells which window a view is in.
struct SceneReader: UIViewRepresentable {
    let found: (UIWindowScene) -> Void

    func makeUIView(context: Context) -> Probe { Probe(found) }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private let found: (UIWindowScene) -> Void
        init(_ found: @escaping (UIWindowScene) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
        }
        @available(*, unavailable) required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let scene = window?.windowScene { found(scene) }
        }
    }
}
