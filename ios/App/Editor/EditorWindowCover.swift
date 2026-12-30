import SwiftUI
import UIKit

/// A cover above the scene's presentations, including any sheet.
struct EditorWindowCover: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        init() {
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            let events = NotificationCenter.default
            events.addObserver(self, selector: #selector(coverScene(_:)), name: UIScene.willDeactivateNotification, object: nil)
            events.addObserver(self, selector: #selector(coverScene(_:)), name: UIScene.didEnterBackgroundNotification, object: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window, let scene = window.windowScene, scene.activationState != .foregroundActive {
                EditorPrivacyWindows.shared.cover(scene, frame: window.frame)
            }
        }

        @objc private func coverScene(_ notification: Notification) {
            guard let window, let scene = window.windowScene, (notification.object as? UIScene) === scene else { return }
            EditorPrivacyWindows.shared.cover(scene, frame: window.frame)
        }
    }
}

/// A scene can remove its editor while inactive. Its cover lasts until the scene returns.
@MainActor
private final class EditorPrivacyWindows: NSObject {
    static let shared = EditorPrivacyWindows()
    private var covers: [ObjectIdentifier: UIWindow] = [:]

    private override init() {
        super.init()
        let events = NotificationCenter.default
        events.addObserver(self, selector: #selector(uncover(_:)), name: UIScene.didActivateNotification, object: nil)
        events.addObserver(self, selector: #selector(uncover(_:)), name: UIScene.didDisconnectNotification, object: nil)
    }

    func cover(_ scene: UIWindowScene, frame: CGRect) {
        let key = ObjectIdentifier(scene)
        guard covers[key] == nil else { return }
        let shield = UIWindow(windowScene: scene)
        shield.frame = frame
        let surface = UIViewController()
        surface.view.backgroundColor = .systemBackground
        shield.rootViewController = surface
        shield.windowLevel = .alert + 1
        shield.isUserInteractionEnabled = false
        shield.accessibilityElementsHidden = true
        covers[key] = shield
        shield.isHidden = false
    }

    @objc private func uncover(_ notification: Notification) {
        guard let scene = notification.object as? UIScene else { return }
        covers.removeValue(forKey: ObjectIdentifier(scene))?.isHidden = true
    }
}
