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
