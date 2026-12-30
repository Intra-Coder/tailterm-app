import Testing
import WorkspaceLayout

private let a = OpenTab(session: 1, machine: "alfa")
private let b = OpenTab(session: 2, machine: "beta")
private let c = OpenTab(session: 3, machine: "alfa")
private let d = OpenTab(session: 4, machine: "beta")

private func windows(_ routes: Route...) -> [Workspace] {
    routes.map { Workspace(route: $0) }
}

/// Where each window is, or goes back to from the Remote screen.
private func centers(_ windows: [Workspace]) -> [Route] {
    windows.map { window in
        if case .remoteScreen = window.route, case .route(let center) = window.back() { center } else { window.route }
    }
}

@Test(arguments: [(UInt64(1), UInt64(2)), (2, 3), (3, 2)])
func closedTabGivesWayToItsNeighbor(closed: UInt64, neighbor: UInt64) {
    // Same choice as onClose in MainActivity.kt: the next tab, or the previous one at the end.
    #expect([a, b, c].replacement(for: closed, after: .closed) == neighbor)
    for remote in [false, true] {
        var open = windows(.session(closed))
        if remote { open[0].route = .remoteScreen(visit: 7) }
        Workspace.tabRemoved(closed, .closed, tabs: [a, b, c], windows: &open)
        #expect(centers(open) == [.session(neighbor)])
        #expect((open[0].route == .remoteScreen(visit: 7)) == remote)
    }
}

@Test func lastTabIsOnlyForOneThatVanished() {
    #expect([a, b, c, d].replacement(for: 1, after: .vanished) == 4)
    #expect([a, b, c, d].replacement(for: 4, after: .vanished) == 3)
    #expect([a, b, c, d].replacement(for: 1, after: .closed) == 2)
    var open = windows(.session(1))
    Workspace.tabRemoved(1, .vanished, tabs: [a, b, c, d], windows: &open)
    #expect(open[0].route == .session(4))
}

@Test func noTabLeftToShow() {
    for removal in [TabRemoval.closed, .approvalCancelled, .vanished] {
        #expect([a].replacement(for: 1, after: removal) == nil)
        #expect([a, b].replacement(for: 1, after: removal, shownElsewhere: [2]) == nil)
        #expect([OpenTab]().replacement(for: 1, after: removal) == nil)
    }
}

@Test func filesTakeTheNeighborOfTheSameMachine() {
    let cases: [(UInt64, TabRemoval, Route.Origin)] = [
        (1, .closed, .session(3)), (3, .closed, .session(5)), (5, .closed, .session(3)),
        (1, .vanished, .session(5)), (2, .closed, .session(4)),
    ]
    let tabs = [a, b, c, d, OpenTab(session: 5, machine: "alfa")]
    for (closed, removal, origin) in cases {
        var open = windows(.files(visit: 17, origin: .session(closed)))
        Workspace.tabRemoved(closed, removal, tabs: tabs, windows: &open)
        #expect(open[0].route == .files(visit: 17, origin: origin))
    }
    var open = windows(.files(visit: 17, origin: .session(1)))
    Workspace.tabRemoved(1, .closed, tabs: [a, b, d], windows: &open)
    #expect(open[0].route == .files(visit: 17, origin: .machines))
}

@Test(arguments: [UInt64(1), 2, 3])
func cancelledApprovalReturnsToMachines(cancelled: UInt64) {
    #expect([a, b, c].replacement(for: cancelled, after: .approvalCancelled) == nil)
    for remote in [false, true] {
        var open = windows(.session(cancelled), .files(visit: 17, origin: .session(cancelled)))
        for index in open.indices {
            open[index].selection = cancelled
            open[index].focus = .terminal
            if remote { open[index].route = .remoteScreen(visit: 7) }
        }
        Workspace.tabRemoved(cancelled, .approvalCancelled, tabs: [a, b, c], windows: &open)
        #expect(centers(open) == [.machines, .files(visit: 17, origin: .machines)])
        for window in open {
            #expect(window.selection == nil)
            #expect(window.focus == nil)
        }
    }
}

@Test func windowsNeverMeetInOneSession() {
    // What the other window holds: on screen, beside Files, or behind the Remote screen.
    for other in [Route.session(2), .files(visit: 17, origin: .session(2))] {
        for remote in [false, true] {
            for removal in [TabRemoval.closed, .vanished] {
                var open = windows(.session(1), other)
                open[1].selection = 2
                open[1].focus = .files
                if remote { open[1].route = .remoteScreen(visit: 7) }
                Workspace.tabRemoved(1, removal, tabs: [a, b, c], windows: &open)
                #expect(centers(open) == [.session(3), other])
                Workspace.tabRemoved(3, removal, tabs: [b, c], windows: &open)
                #expect(centers(open) == [.machines, other])
                #expect(open[1].selection == 2)
                #expect(open[1].focus == .files)
            }
        }
    }
}

@Test func windowsThatLoseTheSameTabPartWays() {
    for removal in [TabRemoval.closed, .vanished] {
        // Files comes first in the list, yet the window that showed the tab chooses first.
        var open = windows(.files(visit: 17, origin: .session(1)), .session(1))
        Workspace.tabRemoved(1, removal, tabs: [a, c], windows: &open)
        #expect(open.map(\.route) == [.files(visit: 17, origin: .machines), .session(3)])

        open = windows(.session(1), .session(1), .session(1))
        Workspace.tabRemoved(1, removal, tabs: [a, b, c], windows: &open)
        #expect(Set(open.map(\.route).map { "\($0)" }).count == 3)
        #expect(open[2].route == .machines)
    }
}

@Test func closingWithoutReplacementForgetsSelectionAndFocus() {
    for remote in [false, true] {
        for focus in [Workspace.Focus.machines, .terminal, .files] {
            for selection in [UInt64(1), 123] {
                var window = Workspace(route: .session(1))
                window.selection = selection
                window.focus = focus
                if remote { window.route = .remoteScreen(visit: 7) }
                var open = [window]
                window.sessionClosed(1, next: nil, nextOnSameMachine: nil)
                Workspace.tabRemoved(1, .closed, tabs: [a], windows: &open)
                for closed in [window, open[0]] {
                    #expect(centers([closed]) == [.machines])
                    #expect(closed.selection == nil)
                    #expect(closed.focus == nil)
                }
            }
        }
    }
}

@Test func windowElsewhereForgetsOnlyTheClosedSelection() {
    for selection in [UInt64(1), 2] {
        for route in [Route.machines, .session(3), .remoteScreen(visit: 7)] {
            var open = windows(route)
            open[0].selection = selection
            open[0].focus = .machines
            Workspace.tabRemoved(1, .closed, tabs: [a, b, c], windows: &open)
            #expect(open[0].route == route)
            #expect(open[0].selection == (selection == 1 ? nil : 2))
            #expect(open[0].focus == .machines)
        }
    }
}

@Test func replacementMovesTheSelectionAndKeepsTheFocus() {
    for (route, next) in [(Route.session(1), UInt64(2)), (.files(visit: 17, origin: .session(1)), 3)] {
        var window = Workspace(route: route)
        window.selection = 1
        window.focus = .terminal
        var open = [window]
        Workspace.tabRemoved(1, .closed, tabs: [a, b, c], windows: &open)
        #expect(open[0].selection == next)
        #expect(open[0].focus == .terminal)
    }
}

@Test func replacementLeavesAnotherSelectionAlone() {
    for route in [Route.session(1), .files(visit: 17, origin: .session(1))] {
        for selection in [UInt64?.none, 4] {
            var window = Workspace(route: route)
            window.selection = selection
            var open = [window]
            Workspace.tabRemoved(1, .closed, tabs: [a, b, c, d], windows: &open)
            #expect(open[0].route != route)
            #expect(open[0].selection == selection)
        }
    }
}

@Test func filesKeepTheirFocusWhenTheTerminalGoesAway() {
    for (before, after) in [(Workspace.Focus.files, Workspace.Focus?.some(.files)), (.terminal, nil)] {
        var window = Workspace(route: .files(visit: 17, origin: .session(1)))
        window.selection = 1
        window.focus = before
        var open = [window]
        Workspace.tabRemoved(1, .closed, tabs: [a, b], windows: &open)
        #expect(open[0].route == .files(visit: 17, origin: .machines))
        #expect(open[0].selection == nil)
        #expect(open[0].focus == after)
    }
}

@Test func successfulExitReturnsOnlyItsWindowToMachines() {
    var open = windows(.session(1), .session(2))
    Workspace.tabRemoved(1, .exited, tabs: [a, b, c], windows: &open)
    #expect(centers(open) == [.machines, .session(2)])
}
