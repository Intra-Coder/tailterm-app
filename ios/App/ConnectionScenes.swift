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
        weak var files: FilesModel?
    }
    struct SearchEntry {
        let scene: ObjectIdentifier
        let activate: @MainActor (@escaping @MainActor () -> Void) -> Void
        let close: @MainActor () -> Void
    }
    private var searches: [UUID: SearchEntry] = [:]

    func keep(_ scene: UIWindowScene, for window: ListAsker.Window, services: MachineServices) {
        keep(SearchEntry(scene: ObjectIdentifier(scene), activate: { [weak scene] failed in
            guard let scene, UIApplication.shared.connectedScenes.contains(scene) else { return failed() }
            #if DEBUG && TAILTERMTEST && targetEnvironment(simulator)
            if TestWindows.failsActivation() { return failed() }
            #endif
            Self.show(scene, failed: failed)
        }, close: {
            services.asker?.update(window, active: false, showsList: false)
            Task { await services.asker?.close(window, list: services.list) }
        }), for: window.scene)
    }

    func keep(_ entry: SearchEntry, for id: UUID) { searches[id] = entry }

    func showSearch(_ id: UUID, failed: @escaping @MainActor () -> Void) {
        guard let entry = searches[id] else { return failed() }
        entry.activate(failed)
    }

    private var sessions: [ObjectIdentifier: @MainActor () -> Void] = [:]

    func keep(_ scene: UIWindowScene, tabs: SessionTabs) -> SessionTabWindow {
        let id = scene.session.persistentIdentifier
        let window = tabs.window(id)
        window.scene = scene
        sessions[ObjectIdentifier(scene)] = { [weak tabs, weak window, weak scene] in
            guard let window, window.scene === scene else { return }
            tabs?.closeWindow(id)
        }
        return window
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

    func keep(_ scene: UIWindowScene, for connection: ConnectionWindow, files: FilesModel? = nil) {
        entries = entries.filter { $0.value.connection != nil }
        entries[connection.scene] = Entry(scene: scene, connection: connection, files: files)
    }

    /// The window was closed. SwiftUI may keep its state for longer than the question may wait.
    func closed(_ id: ObjectIdentifier) {
        sessions.removeValue(forKey: id)?()
        for (key, entry) in searches where entry.scene == id {
            searches[key] = nil
            entry.close()
        }
        for (key, entry) in entries where entry.scene.map(ObjectIdentifier.init) == id {
            entry.files?.close()
            entry.connection?.leave()
            entries[key] = nil
        }
    }

    /// Brings to the front the window that asks now. A window that was closed leaves this page as it is,
    /// until Access says who asks next.
    func showAsker(of connection: ConnectionWindow) {
        guard let asker = connection.elsewhere else { return }
        if searches[asker] != nil {
            return showSearch(asker) { [weak connection] in connection?.failedToShow(asker) }
        }
        Self.show(entries[asker]?.scene) { [weak connection] in connection?.failedToShow(asker) }
    }

    /// Never creates a window: one that was closed stays closed.
    static func show(_ scene: UIWindowScene?, failed: @escaping @MainActor () -> Void) {
        guard let scene, UIApplication.shared.connectedScenes.contains(scene) else { return }
        UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: scene.session, userActivity: nil, options: nil)) { _ in
            Task { @MainActor in failed() }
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
