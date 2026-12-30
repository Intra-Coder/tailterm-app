import Testing
import WorkspaceLayout

private func metrics(
    _ width: Double?, advance: Double? = 7.2, sidebar: Double? = 280,
    panel: Double? = 360, height: Double? = 900, compact: Bool = false
) -> WindowMetrics {
    WindowMetrics(width: width, height: height, cellAdvance: advance,
                  sidebarWidth: sidebar, panelWidth: panel, compact: compact)
}

private let files = Route.files(visit: 17, origin: .session(42))

@Test func wholeColumnsDecidePlacement() {
    var window = Workspace(route: .session(42))
    #expect(window.arrange(metrics(871.9)).sidebar == .overlay(open: false))
    #expect(window.arrange(metrics(872)).sidebar == .fixed)
    window.route = files
    #expect(window.arrange(metrics(807.9)).files == .replacingTerminal)
    #expect(window.arrange(metrics(808)).files == .besideTerminal)
    #expect(window.arrange(metrics(1231.9)).sidebar == .overlay(open: false))
    #expect(window.arrange(metrics(1232)).sidebar == .fixed)
    #expect(window.arrange(metrics(1232, advance: 7.3)).sidebar == .overlay(open: false))
    #expect(window.arrange(metrics(808, advance: 7.3)).files == .replacingTerminal)
}

@Test func designWidths() {
    // Design §2.1, 8 pt on either edge. A replaced terminal has no visible grid.
    let rows: [(Double, Int, Int?, Placement.Sidebar)] = [
        (744, 101, nil, .overlay(open: false)),
        (834, 113, 63, .overlay(open: false)),
        (1133, 116, 105, .overlay(open: false)),
        (1194, 124, 113, .overlay(open: false)),
        (1366, 148, 98, .fixed),
    ]
    for (width, withoutFiles, withFiles, sidebar) in rows {
        var window = Workspace(route: .session(42))
        let terminal = window.arrange(metrics(width))
        #expect(terminal.terminalColumns == withoutFiles)
        #expect(terminal.files == .hidden)
        window.route = files
        let browser = window.arrange(metrics(width))
        #expect(browser.sidebar == sidebar)
        #expect(browser.files == (withFiles == nil ? .replacingTerminal : .besideTerminal))
        #expect(browser.terminalColumns == withFiles)
    }
}

@Test func compactWinsEvenWhenBothPanesFit() {
    for width in [320.0, 375, 500, 1366] {
        var window = Workspace(route: files)
        let layout = window.arrange(metrics(width, compact: true))
        #expect(layout.sidebar == .stack)
        #expect(layout.files == .replacingTerminal)
        #expect(layout.terminalColumns == nil)
    }
}

@Test func invalidMeasurements() {
    var window = Workspace(route: files)
    for value: Double? in [nil, 0, -1, .nan, .infinity, -.infinity] {
        for input in [
            metrics(value), metrics(1366, advance: value), metrics(1366, sidebar: value),
            metrics(1366, panel: value), metrics(1366, height: value),
        ] {
            let layout = window.arrange(input)
            #expect(layout.sidebar == .stack)
            #expect(layout.files == .replacingTerminal)
            #expect(layout.terminalColumns == nil)
        }
    }
    #expect(window.arrange(metrics(.greatestFiniteMagnitude)).sidebar == .stack)
    #expect(window.arrange(metrics(1366, advance: .leastNonzeroMagnitude)).sidebar == .stack)
}

@Test func explicitSidebarLastsUntilWindowResize() {
    var window = Workspace(route: .session(42))
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
    window.openSidebar()
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: true))
    window.route = files
    #expect(window.arrange(metrics(834, advance: 7, panel: 345)).sidebar == .overlay(open: true))
    #expect(window.arrange(metrics(834, height: 800)).sidebar == .overlay(open: false))
    window.openSidebar()
    #expect(window.arrange(metrics(835, height: 800)).sidebar == .overlay(open: false))
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
    #expect(window.arrange(metrics(1194)).sidebar == .overlay(open: false))
    window.openSidebar()
    #expect(window.arrange(metrics(1194, panel: 400)).sidebar == .overlay(open: true))
    #expect(window.arrange(metrics(1366)).sidebar == .fixed)
}

@Test func roundTripPreservesNavigation() {
    var window = Workspace(route: files)
    window.selection = 123
    window.focus = .files
    for width in [1366.0, 1194, 834, 744, 375, 744, 1194, 1366] {
        let layout = window.arrange(metrics(width, compact: width == 375))
        #expect(window.route == files)
        #expect(window.selection == 123)
        #expect(window.focus == .files)
        #expect(window.back() == .route(.session(42)))
        if width == 1366 { #expect(layout.terminalColumns == 98) }
    }
}

@Test func filesFromMachinesHaveNoTerminal() {
    var window = Workspace(route: .files(visit: 3, origin: .machines))
    let layout = window.arrange(metrics(1366))
    #expect(layout.files == .replacingTerminal)
    #expect(layout.terminalColumns == nil)
}

@Test func measuredPanelWidthsAndNavigation() {
    var window = Workspace()
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: true))
    window.route = .session(8)
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
    #expect(window.arrange(metrics(834, sidebar: 242)).sidebar == .fixed)
    window.route = files
    #expect(window.arrange(metrics(834, panel: 387)).files == .replacingTerminal)
    #expect(window.arrange(metrics(834, panel: 386)).terminalColumns == 60)
    #expect(window.arrange(metrics(1194, panel: 322)).terminalColumns == 80)
    window.route = .remoteScreen(visit: 9)
    #expect(window.arrange(metrics(1366)).sidebar == .overlay(open: false))
}

@Test func dismissAndReopenOverlay() {
    var window = Workspace(route: .session(42))
    let portrait = metrics(834)
    for destination in [Route.session(42), .session(43)] {
        window.openSidebar()
        #expect(window.arrange(portrait).sidebar == .overlay(open: true))
        window.route = destination
        window.closeSidebar()
        #expect(window.arrange(portrait).sidebar == .overlay(open: false))
        #expect(window.route == destination)
    }
    window.openSidebar()
    #expect(window.arrange(portrait).sidebar == .overlay(open: true))
    window.closeSidebar()
    #expect(window.arrange(portrait).sidebar == .overlay(open: false))
}

@Test func machinesRemembersDismissalUntilRouteOrSizeChanges() {
    var window = Workspace()
    let portrait = metrics(834)
    #expect(window.arrange(portrait).sidebar == .overlay(open: true))
    window.closeSidebar()
    window.route = .machines
    #expect(window.arrange(portrait).sidebar == .overlay(open: false))
    window.openSidebar()
    #expect(window.arrange(portrait).sidebar == .overlay(open: true))
    window.closeSidebar()
    window.route = .session(42)
    window.route = .machines
    #expect(window.arrange(portrait).sidebar == .overlay(open: true))
    window.closeSidebar()
    #expect(window.arrange(metrics(835)).sidebar == .overlay(open: true))
    #expect(window.arrange(metrics(1366)).sidebar == .fixed)
    window.closeSidebar()
    #expect(window.arrange(metrics(1366)).sidebar == .fixed)
}

@Test func invalidSampleCannotChangeOverlayChoice() {
    for open in [true, false] {
        var window = Workspace(route: open ? .session(42) : .machines)
        let portrait = metrics(834)
        _ = window.arrange(portrait)
        if open { window.openSidebar() } else { window.closeSidebar() }
        for bad in [metrics(nil), metrics(0), metrics(834, height: .nan),
                    metrics(1366, advance: nil), metrics(1366, sidebar: 0),
                    metrics(1366, panel: .infinity), metrics(.greatestFiniteMagnitude)] {
            #expect(window.arrange(bad).sidebar == .stack)
            #expect(window.arrange(portrait).sidebar == .overlay(open: open))
        }
    }
}

@Test func settingsSheetsLeaveTheCenterIntact() {
    // Both Seed and extra key settings are presented by the screen, outside Route.
    for size in [metrics(375, compact: true), metrics(834), metrics(1366)] {
        for route in [Route.machines, .session(42), files] {
            var window = Workspace(route: route)
            window.openSidebar()
            let before = window.arrange(size)
            #expect(window.back(handledByScreen: true) == .screen)
            #expect(window.back(.released(from: route), handledByScreen: true) == .screen)
            #expect(window.route == route)
            #expect(window.arrange(size) == before)
        }
    }
}

@Test func deliberateOpeningSurvivesNavigationAndFocusChanges() {
    var window = Workspace(route: .session(42))
    window.openSidebar()
    window.focus = .machines
    window.selection = 43
    window.route = .session(43)
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: true))
    window.closeSidebar()
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
}

@Test func iconsFollowTheSystemBarSurface() {
    let cases: [(Route, WindowMetrics, Bool)] = [
        (.machines, metrics(834), false),
        (.machines, metrics(1366), false),
        (.session(42), metrics(375, compact: true), true),
        (.session(42), metrics(834), true),
        (.session(42), metrics(nil), true),
        (.session(42), metrics(1366), false),
        (files, metrics(744), false),
        (files, metrics(834), false),
        (files, metrics(1366), false),
        (.remoteScreen(visit: 21), metrics(1366), false),
    ]
    for (route, size, lightIcons) in cases {
        var window = Workspace(route: route)
        for open in [false, true] {
            if open { window.openSidebar() }
            let sidebar = window.arrange(size).sidebar
            for theme in [WorkspacePalette.light, .dark] {
                let expected = theme == .dark || lightIcons
                #expect(theme.lightSystemIcons(on: route, sidebar: sidebar, fullScreenImage: false) == expected)
                #expect(theme.lightSystemIcons(on: route, sidebar: sidebar, fullScreenImage: true))
            }
        }
    }
}

@Test func filesLoseOnlyTheirTerminalWhenTheLastMatchingTabCloses() {
    var window = Workspace(route: files)
    let wide = metrics(1366)
    #expect(window.arrange(wide).files == .besideTerminal)
    window.sessionClosed(42, next: 99, nextOnSameMachine: nil)
    #expect(window.route == .files(visit: 17, origin: .machines))
    #expect(window.arrange(wide).files == .replacingTerminal)
    #expect(window.arrange(wide).terminalColumns == nil)
}

@Test func remoteScreenIgnoresTheSidebarOpening() {
    for size in [metrics(834), metrics(375, compact: true)] {
        for center in [Route.machines, .session(42), files] {
            for openBefore in [false, true] {
                var window = Workspace(route: center)
                _ = window.arrange(size)
                if openBefore { window.openSidebar() }
                window.route = .remoteScreen(visit: 7)
                var untouched = window
                let before = window.arrange(size)
                window.openSidebar()
                #expect(window.arrange(size) == before)
                #expect(window.route == .remoteScreen(visit: 7))
                for step in [Route.remoteScreen(visit: 8), center, .session(43)] {
                    window.route = step
                    untouched.route = step
                    #expect(window.arrange(metrics(834)) == untouched.arrange(metrics(834)))
                }
            }
        }
    }
    var window = Workspace(route: .session(42))
    _ = window.arrange(metrics(834))
    window.route = .remoteScreen(visit: 7)
    window.openSidebar()
    window.route = .session(42)
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
}

@Test func remoteScreenKeepsAnEarlierOpening() {
    for center in [Route.session(42), files] {
        var window = Workspace(route: center)
        _ = window.arrange(metrics(834))
        window.openSidebar()
        window.route = .remoteScreen(visit: 7)
        #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
        window.route = .remoteScreen(visit: 8)
        window.route = center
        #expect(window.arrange(metrics(834)).sidebar == .overlay(open: true))
    }
}

@Test func compactResizeEndsAnExplicitOpening() {
    var window = Workspace(route: .session(42))
    _ = window.arrange(metrics(834))
    window.openSidebar()
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: true))
    #expect(window.arrange(metrics(375, compact: true)).sidebar == .stack)
    #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
}

@Test func resizeUnderTheRemoteScreenEndsAnExplicitOpening() {
    for narrow in [metrics(700), metrics(375, compact: true)] {
        var window = Workspace(route: .session(42))
        _ = window.arrange(metrics(834))
        window.openSidebar()
        window.route = .remoteScreen(visit: 7)
        #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
        _ = window.arrange(narrow)
        _ = window.arrange(metrics(834))
        window.route = .session(42)
        #expect(window.arrange(metrics(834)).sidebar == .overlay(open: false))
    }
}
