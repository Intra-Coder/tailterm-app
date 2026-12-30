public enum BackGesture: Sendable {
    case button, preview, cancelled, released(from: Route)
}

public enum BackDestination: Equatable, Sendable {
    case stay, system, screen, route(Route)
}

extension Workspace {
    /// Where "Ver máquinas" leads. Beside the list the Session that opened Files stays on the screen.
    /// In a stack the list is a page of its own. Open the sidebar after going there.
    public func list(_ sidebar: Placement.Sidebar) -> Route {
        if sidebar != .stack, case .files(_, .session(let id)) = route { return .session(id) }
        return .machines
    }

    /// A preview is read-only. Decide again on release, giving the current screen
    /// first refusal for a sheet, folder history or unsaved edits.
    public func back(_ gesture: BackGesture = .button, handledByScreen: Bool = false) -> BackDestination {
        switch gesture {
        case .cancelled: return .stay
        case .released(let start):
            guard route.sameScreen(as: start) else { return .stay }
            fallthrough
        case .preview:
            if case .remoteScreen = route { return .stay }
        case .button: break
        }
        if handledByScreen { return .screen }
        switch route {
        case .machines: return .system
        case .session: return .route(.machines)
        case .remoteScreen: return .route(remoteOrigin)
        case .files(_, let origin):
            switch origin {
            case .machines: return .route(.machines)
            case .session(let id): return .route(.session(id))
            }
        }
    }
}

private extension Route {
    // MainActivity uses one screen for all Sessions and a new one per visit.
    func sameScreen(as start: Route) -> Bool {
        switch (self, start) {
        case (.session, .session): true
        case (.files(let current, _), .files(let previous, _)): current == previous
        default: self == start
        }
    }
}
