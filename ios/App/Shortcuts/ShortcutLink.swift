import Machines
import SafariServices
import SwiftUI
import UIKit
import WorkspaceLayout

/// Receives the shortcuts of the icon. SwiftUI keeps the window, and the system tells this what was tapped.
final class ShortcutAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        if session.role == .windowApplication { configuration.delegateClass = ShortcutSceneDelegate.self }
        return configuration
    }
}

final class ShortcutSceneDelegate: NSObject, UIWindowSceneDelegate {
    /// A tap that opens the app, or a new window, arrives with the connection of the window.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        if let item = options.shortcutItem { receive(item, in: session) }
    }

    func windowScene(_ windowScene: UIWindowScene, performActionFor item: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        completionHandler(receive(item, in: windowScene.session))
    }

    @discardableResult
    private func receive(_ item: UIApplicationShortcutItem, in session: UISceneSession) -> Bool {
        guard let request = ShortcutRequest(type: item.type, name: item.userInfo?[ShortcutItemFormat.machine] as? String,
                                            title: item.localizedTitle) else { return false }
        ShortcutInbox.shared.receive(request, in: session.persistentIdentifier)
        return true
    }
}

extension ShortcutEntry {
    var item: UIApplicationShortcutItem {
        UIApplicationShortcutItem(type: ShortcutItemFormat.type, localizedTitle: title, localizedSubtitle: subtitle,
                                  icon: UIApplicationShortcutIcon(systemImageName: "terminal"),
                                  userInfo: [ShortcutItemFormat.machine: name as NSString])
    }
}

/// Ties one window to the icon: the shortcuts follow its list, and the tap that reached it is carried out.
struct ShortcutLink: ViewModifier {
    let state: MachineListState?
    let route: Route
    /// Files or a sheet is open over the list or the Session.
    let covered: Bool
    /// Opens the Machine, or resumes what is already open with it.
    let open: (Machine) -> Void
    @Environment(\.scenePhase) private var phase
    @State private var presenter = ShortcutPresenter()

    private struct Inputs: Equatable {
        let state: MachineListState?
        let covered: Bool
        let phase: ScenePhase
        let window: String?
        let arrival: Int
    }

    private var inputs: Inputs {
        var remote = false
        if case .remoteScreen = route { remote = true }
        return Inputs(state: state, covered: covered || remote, phase: phase, window: presenter.window,
                      arrival: ShortcutInbox.shared.arrival(in: presenter.window))
    }

    func body(content: Content) -> some View {
        content
            .background {
                SceneReader { scene in
                    presenter.scene = scene
                    presenter.window = scene.session.persistentIdentifier
                }
            }
            .onChange(of: state, initial: true) { _, state in
                if let entries = state.flatMap(ShortcutEntry.all) { UIApplication.shared.shortcutItems = entries.map(\.item) }
            }
            .onChange(of: inputs, initial: true) { _, inputs in
                presenter.open = open
                presenter.update(inputs.state, covered: inputs.covered, active: inputs.phase == .active)
            }
    }
}

/// Carries out the tap of one window. While something waits or is said, it looks again at what is on the
/// screen: a sheet, an alert and a page of the system come and go without telling this window.
@MainActor @Observable
final class ShortcutPresenter {
    var window: String?
    @ObservationIgnored weak var scene: UIWindowScene?
    @ObservationIgnored var open: (Machine) -> Void = { _ in }
    @ObservationIgnored private var state: MachineListState?
    @ObservationIgnored private var covered = false
    @ObservationIgnored private var active = false
    private let notice = ShortcutNotice()
    @ObservationIgnored private var watching: Task<Void, Never>?

    private var isBusy: Bool { notice.isWanted || window.map { ShortcutInbox.shared.isPending(in: $0) } == true }

    func update(_ state: MachineListState?, covered: Bool, active: Bool) {
        (self.state, self.covered, self.active) = (state, covered, active)
        proceed()
        guard watching == nil, isBusy else { return }
        watching = Task { [weak self] in
            while self?.isBusy == true {
                try? await Task.sleep(for: .milliseconds(250))
                self?.proceed()
            }
            self?.watching = nil
        }
    }

    /// Only an active window acts: VoiceOver does not hear what is said before that.
    private func proceed() {
        guard active, let window else { return }
        let screen = ShortcutScreen(scene)
        let step = ShortcutInbox.shared.next(in: window, state, covered: covered || screen.isPresenting)
        if let text = step.notice {
            if case .wait = step { notice.want(text, waiting: true) } else { notice.want(text, waiting: false) }
        } else if case .open(let machine) = step {
            notice.dismiss()
            open(machine)
        }
        notice.place(on: screen.top)
    }
}

/// What is on top in a window. The search of the list is presented too, and covers nothing.
@MainActor
struct ShortcutScreen {
    private(set) var top: UIViewController?
    private(set) var isPresenting = false

    init(_ scene: UIWindowScene?) {
        top = scene?.windows.first { $0.windowLevel == .normal && $0.rootViewController != nil }?.rootViewController
        var next = top?.presentedViewController
        while let presented = next {
            if !(presented is UISearchController) { (top, isPresenting) = (presented, true) }
            next = presented.presentedViewController
        }
    }
}

/// A line over the bottom of what is on top, sheets included. It moves nothing, and stays until Fechar or
/// until its screen leaves.
@MainActor
final class ShortcutNotice {
    /// Below this, a keyboard leaves no room for the line and the form.
    private static let room = CGFloat(300)

    private var text: String?
    private var waiting = false
    private var said = false
    /// Where a notice that waits for nothing was first seen. It goes with that screen.
    private weak var first: UIViewController?
    private weak var host: UIViewController?
    private var view: UIView?
    private let label = UILabel()
    private var bottom: NSLayoutConstraint?
    private var scrolled: [(view: UIScrollView, added: CGFloat)] = []

    var isWanted: Bool { text != nil }

    func want(_ text: String, waiting: Bool) {
        if text != self.text { said = false }
        (self.text, self.waiting, first) = (text, waiting, nil)
    }

    func dismiss() {
        (text, first) = (nil, nil)
        remove()
    }

    func place(on top: UIViewController?) {
        guard let text else { return }
        if !waiting, let first, first.viewIfLoaded?.window == nil || first.isBeingDismissed { return dismiss() }
        // An alert or a page of the system is read first.
        guard let top, !top.isBeingDismissed, !Self.isSystem(top), !Self.isLow(top.view) else { return remove() }
        if host !== top {
            remove()
            attach(to: top)
        }
        label.text = text
        first = first ?? top
        settle(in: top.view)
        if !said {
            said = true
            var spoken = AttributedString(text)
            spoken.accessibilitySpeechAnnouncementPriority = .high
            AccessibilityNotification.Announcement(spoken).post()
        }
    }

    private static func isSystem(_ controller: UIViewController) -> Bool {
        controller is UIAlertController || controller is UIActivityViewController || controller is SFSafariViewController
            || controller.children.contains { isSystem($0) }
    }

    private static func isLow(_ view: UIView) -> Bool {
        let keyboard = view.keyboardLayoutGuide.layoutFrame
        return keyboard.height > view.safeAreaInsets.bottom + 1 && keyboard.minY < room
    }

    private func attach(to top: UIViewController) {
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.accessibilityIdentifier = "shortcut-notice"
        let close = UIButton(type: .system, primaryAction: UIAction(title: "Fechar") { [weak self] _ in self?.dismiss() })
        close.titleLabel?.adjustsFontForContentSizeCategory = true
        close.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        close.accessibilityIdentifier = "shortcut-notice-close"
        close.setContentCompressionResistancePriority(.required, for: .horizontal)
        close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let line = UIStackView(arrangedSubviews: [label, close])
        line.axis = top.traitCollection.preferredContentSizeCategory.isAccessibilityCategory ? .vertical : .horizontal
        line.alignment = .center
        line.spacing = 12
        line.isLayoutMarginsRelativeArrangement = true
        line.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        line.backgroundColor = .secondarySystemBackground
        line.layer.cornerRadius = 12
        line.translatesAutoresizingMaskIntoConstraints = false
        top.view.addSubview(line)
        let bottom = line.bottomAnchor.constraint(equalTo: top.view.keyboardLayoutGuide.topAnchor, constant: -8)
        let wide = line.widthAnchor.constraint(equalToConstant: 540)
        wide.priority = .defaultHigh
        NSLayoutConstraint.activate([
            bottom, wide,
            line.centerXAnchor.constraint(equalTo: top.view.safeAreaLayoutGuide.centerXAnchor),
            line.widthAnchor.constraint(lessThanOrEqualTo: top.view.safeAreaLayoutGuide.widthAnchor, constant: -16),
        ])
        (view, host, self.bottom) = (line, top, bottom)
    }

    /// Over the terminal it stays above the keys. A form or a list under it gets room to scroll past.
    private func settle(in root: UIView) {
        guard let view, let bottom else { return }
        let terminal = Self.find(TerminalCanvas.self, in: root).first
        let keyboard = root.keyboardLayoutGuide.layoutFrame.minY
        let below = terminal.map { $0.convert($0.bounds, to: root).maxY } ?? keyboard
        bottom.constant = min(0, below - keyboard) - 8
        root.bringSubviewToFront(view)
        root.layoutIfNeeded()
        guard scrolled.isEmpty else { return }
        for scroll in Self.find(UIScrollView.self, in: root) {
            let frame = scroll.convert(scroll.bounds, to: root)
            let covered = frame.maxY - scroll.adjustedContentInset.bottom - view.frame.minY
            guard covered > 0, frame.intersects(view.frame) else { continue }
            scroll.contentInset.bottom += covered
            scrolled.append((scroll, covered))
        }
    }

    private static func find<Kind: UIView>(_ kind: Kind.Type, in view: UIView) -> [Kind] {
        if let found = view as? Kind { return [found] }
        return view.subviews.flatMap { find(kind, in: $0) }
    }

    private func remove() {
        for (scroll, added) in scrolled { scroll.contentInset.bottom -= added }
        scrolled = []
        view?.removeFromSuperview()
        (view, host, bottom) = (nil, nil, nil)
    }
}
