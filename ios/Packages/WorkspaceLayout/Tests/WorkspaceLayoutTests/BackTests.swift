import Testing
import WorkspaceLayout

@Test func backRestoresOrigin() {
    let session = Route.session(42)
    let cases: [(Route, BackDestination)] = [
        (.files(visit: 1, origin: .machines), .route(.machines)),
        (.files(visit: 2, origin: .session(42)), .route(session)),
        (session, .route(.machines)),
        (.machines, .system),
        (.remoteScreen(visit: 5), .route(.machines)),
    ]
    for (route, destination) in cases {
        let window = Workspace(route: route)
        #expect(window.back() == destination)
    }
}

/// "Ver máquinas" always ends with the list in view. Only the stack has to leave the Session for that.
@Test func seeingTheListKeepsTheSessionBesideIt() {
    func metrics(_ width: Double, compact: Bool = false) -> WindowMetrics {
        WindowMetrics(width: width, height: 1000, cellAdvance: 7, sidebarWidth: 280, panelWidth: 360, compact: compact)
    }
    let session = Route.session(42), stack = metrics(400, compact: true), narrow = metrics(834), wide = metrics(1366)
    let fromSession = Route.files(visit: 1, origin: .session(42)), fromList = Route.files(visit: 1, origin: .machines)
    let cases: [(Route, WindowMetrics, Route, Placement.Sidebar)] = [
        (session, stack, .machines, .stack), (session, narrow, .machines, .overlay(open: true)), (session, wide, .machines, .fixed),
        (fromList, stack, .machines, .stack), (fromList, narrow, .machines, .overlay(open: true)), (fromList, wide, .machines, .fixed),
        (fromSession, stack, .machines, .stack), (fromSession, narrow, session, .overlay(open: true)), (fromSession, wide, session, .fixed),
    ]
    for (start, size, route, sidebar) in cases {
        var window = Workspace(route: start)
        window.closeSidebar()
        window.route = window.list(window.arrange(size).sidebar)
        window.closeSidebar()
        window.openSidebar()
        #expect(window.route == route)
        #expect(window.arrange(size).sidebar == sidebar)
    }
}

@Test func backRechecksAtRelease() {
    var window = Workspace(route: .files(visit: 1, origin: .session(42)))
    let start = window.route
    #expect(window.back() == .route(.session(42)))
    #expect(window.back(.cancelled) == .stay)
    #expect(window.route == start)
    #expect(window.back(.released(from: start), handledByScreen: true) == .screen)
    window.route = .files(visit: 2, origin: .session(42))
    #expect(window.back(.released(from: start)) == .stay)
    window.route = .machines
    #expect(window.back(.released(from: start)) == .stay)
    window.route = .remoteScreen(visit: 1)
    #expect(window.back(.released(from: window.route)) == .stay)
    window.route = .session(10)
    #expect(window.back(.released(from: .session(9))) == .route(.machines))
    #expect(window.back(handledByScreen: true) == .screen)
}

@Test func remoteScreenRestoresTheWholeRouteOnlyByButton() {
    for center in [Route.machines, .session(42), .files(visit: 17, origin: .session(42)),
                   .files(visit: 18, origin: .machines)] {
        var window = Workspace(route: center)
        window.route = .remoteScreen(visit: 7)
        #expect(window.back(.preview) == .stay)
        #expect(window.back(.preview, handledByScreen: true) == .stay)
        #expect(window.back(.released(from: window.route)) == .stay)
        #expect(window.back(.released(from: window.route), handledByScreen: true) == .stay)
        #expect(window.back(.button) == .route(center))
        window.route = .remoteScreen(visit: 8)
        #expect(window.back(.button) == .route(center))
    }
}

@Test func closedSessionIsReplacedOnlyWhenItsTabGoesAway() {
    let files = Route.files(visit: 17, origin: .session(42))
    for remote in [false, true] {
        for center in [Route.session(42), files] {
            var window = Workspace(route: center)
            if remote { window.route = .remoteScreen(visit: 7) }
            // An ended Session still offers Reconnect. Only closing its tab changes the route.
            window.sessionClosed(11, next: 99, nextOnSameMachine: 12)
            #expect((remote ? window.back() : .route(window.route)) == .route(center))

            window.sessionClosed(42, next: 99, nextOnSameMachine: 43)
            let replacement: Route = center == files
                ? .files(visit: 17, origin: .session(43)) : .session(99)
            if remote {
                #expect(window.route == .remoteScreen(visit: 7))
                #expect(window.back(.button) == .route(replacement))
            } else {
                #expect(window.route == replacement)
                #expect(window.back(.released(from: center)) == .route(center == files ? .session(43) : .machines))
            }
        }
    }
}

@Test func noRemainingTabForTheOrigin() {
    let files = Route.files(visit: 17, origin: .session(42))
    for remote in [false, true] {
        var window = Workspace(route: files)
        if remote { window.route = .remoteScreen(visit: 7) }
        window.sessionClosed(42, next: 99, nextOnSameMachine: nil)
        let fromMachines = Route.files(visit: 17, origin: .machines)
        if remote {
            #expect(window.back(.button) == .route(fromMachines))
        } else {
            #expect(window.route == fromMachines)
            #expect(window.back() == .route(.machines))
        }
        window.route = .session(99)
        if remote { window.route = .remoteScreen(visit: 8) }
        window.sessionClosed(99, next: nil, nextOnSameMachine: nil)
        #expect((remote ? window.back() : .route(window.route)) == .route(.machines))
    }
}
