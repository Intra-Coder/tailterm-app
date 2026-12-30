import UIKit
import XCTest

/// The simulator runs the same visit as the app. Only the SSH server and its
/// DNS, route, trust store and Approval page are local test fixtures.
final class FilesUITests: XCTestCase {
    @MainActor private lazy var app = XCUIApplication()
    @MainActor private var pad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    override func tearDown() async throws {
        // The log is all that is left of a failure on the Mac.
        guard (testRun?.totalFailureCount ?? 0) > 0 else { return }
        await MainActor.run { print(XCUIApplication().debugDescription) }
    }

    @MainActor private func tap(_ id: String, line: UInt = #line) {
        let button = id == "browse-files"
            ? app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", id, "Arquivos")).firstMatch
            : app.buttons[id].firstMatch
        XCTAssertTrue(button.exists || button.waitForExistence(timeout: 8), "Missing control", line: line)
        button.tap()
    }

    @MainActor private func open(_ machine: String = "aurora", flags: [String] = [], width: Int? = nil) {
        continueAfterFailure = false
        XCTAssertFalse(TestSignal.ports.isEmpty)
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-reset-sample", "-sample-connections"] + flags
        app.launchEnvironment = ["TAILTERM_THEME": flags.contains("-sample-files-panel") ? "dark" : "light", "TAILTERM_TEST_PORTS": TestSignal.ports]
        app.launchEnvironment["TAILTERM_WIDTH"] = width.map(String.init)
        app.launch()
        let actions = app.buttons["actions-" + machine].firstMatch
        if flags.contains("-large-sample") {
            XCTAssertTrue(app.buttons["actions-aurora"].firstMatch.waitForExistence(timeout: 10))
            // Rows below the screen do not exist yet, and the search bar floats over the last ones.
            for _ in 0..<12 where !actions.exists || actions.frame.midY > app.frame.height * 0.75 {
                app.collectionViews.firstMatch.swipeUp(velocity: .slow)
            }
        }
        tap("actions-" + machine)
        tap("browse-files")
        XCTAssertTrue(app.buttons["identity-trust"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1)
        tap("identity-trust")
    }

    @MainActor private func shot(_ name: String) {
        let item = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        item.name = "TTExample-files-" + name
        item.lifetime = .keepAlways
        add(item)
    }

    @MainActor private func row(_ name: String, line: UInt = #line) -> XCUIElement {
        let label = NSPredicate(format: "label BEGINSWITH %@", name + ",")
        let item = app.buttons.matching(label).firstMatch
        XCTAssertTrue(item.exists || item.waitForExistence(timeout: 10), "Missing row", line: line)
        return item
    }

    /// On the iPad in this position the list stays beside the page.
    @MainActor private func turnToLandscape() {
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let deadline = Date().addingTimeInterval(8)
        while window.frame.width < window.frame.height && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
    }

    /// Asks for the list again, as the owner does.
    @MainActor private func pullList(until element: XCUIElement, line: UInt = #line) {
        let list = app.collectionViews.firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 8), "The list is not beside the page", line: line)
        for _ in 0..<4 where !element.exists {
            let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            top.press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
            _ = element.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(element.exists, "The list did not change", line: line)
    }

    /// The rows that the list shows as the current one, also to VoiceOver.
    @MainActor private var current: [String] {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'row-'"))
            .allElementsBoundByIndex.filter(\.isSelected).map(\.identifier)
    }

    /// The connection drops, and by then the list no longer tells which Machine this is.
    @MainActor private func reachTheChoice(over name: String = "Documentos") {
        _ = row(name)
        tap("edit-path")
        let field = app.textFields["files-path"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("/interromper\n")
        tap("files-reconnect")
        XCTAssertTrue(app.buttons["files-machines"].waitForExistence(timeout: 10))
    }

    @MainActor private func edge(_ fraction: CGFloat) {
        let window = app.windows.firstMatch
        let from = window.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.55))
        from.press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.55)))
    }

    @MainActor func testVisitAndBack() throws {
        open()
        let folder = row("Documentos")
        shot("home")
        try ClipRecording.mark("files-start")
        folder.tap()
        row("Projetos").tap()
        row("Notas.txt").tap()
        XCTAssertTrue(app.staticTexts["file-size"].waitForExistence(timeout: 5))
        shot("details")
        tap("dismiss-details")
        if pad { tap("folder-back") } else { edge(0.75) }
        _ = row("Projetos")
        tap("close-files")
        XCTAssertTrue(app.buttons["actions-aurora"].waitForExistence(timeout: 5))
        try ClipRecording.mark("files-stop")
    }

    @MainActor func testJumpHiddenLinksFailuresAndReconnect() throws {
        open()
        _ = row("Documentos")
        tap("toggle-hidden")
        let hidden = row(".rascunho")
        tap("toggle-hidden")
        XCTAssertTrue(hidden.waitForNonExistence(timeout: 4))
        row("Links").tap()
        XCTAssertTrue(row("Ausente").label.contains("link quebrado"))
        XCTAssertTrue(row("Circular").label.contains("link quebrado"))
        shot("links")
        row("Ausente").tap()
        let failure = app.descendants(matching: .any)["files-error"].firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.label.contains("não existe"))
        row("Circular").tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertTrue(failure.label.contains("Circular"))
        row("Notas").tap()
        XCTAssertTrue(app.staticTexts["file-size"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any)["/demo/Documentos/Projetos/Notas.txt"].firstMatch.exists)
        tap("dismiss-details")
        row("Atalho").tap()
        _ = row("Projetos")
        tap("folder-back")
        _ = row("Ausente")
        tap("folder-back")
        row("Reservada").tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        XCTAssertEqual(failure.label, "Sem permissão para ler\nPasta «/demo/Reservada»")
        shot("permission")
        tap("files-retry")
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        tap("edit-path")
        let field = app.textFields["files-path"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(field.frame.height, 52, "Both selection handles need room")
        XCTAssertLessThanOrEqual(field.frame.height, 60, "The single-line editor must leave the listing visible")
        field.typeText("/falta")
        XCTAssertTrue(field.value as? String == "/falta", "Typing must replace the selected path")
        tap("jump")
        XCTAssertTrue(app.staticTexts["path-error"].waitForExistence(timeout: 5))
        shot("jump-error")
        tap("dismiss-path")
        tap("edit-path")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(field.value as? String == "/demo", "Reopening must restore the current folder")
        field.typeText("~")
        XCTAssertTrue(field.value as? String == "~", "The tilde must replace the entire folder")
        field.typeText("/Documentos")
        XCTAssertTrue(field.value as? String == "~/Documentos", "Typing must replace the selected path after reopening")
        // The recorder gives up at 25 seconds. The error above has its own capture.
        try ClipRecording.mark("files-retry-start")
        field.typeText("\n")
        _ = row("Projetos")
        tap("current-folder")
        _ = row("Projetos")
        app.buttons.matching(identifier: "ancestor").matching(NSPredicate(format: "label == 'demo'")).firstMatch.tap()
        _ = row("Documentos")
        tap("folder-back")
        _ = row("Projetos")
        tap("folder-back")
        row("Interrompida").tap()
        XCTAssertTrue(app.buttons["files-reconnect"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Parcial.txt,'")).firstMatch.exists)
        _ = row("Documentos")
        shot("dropped")
        tap("files-reconnect")
        _ = row("Completo.txt")
        // SSH stays up and only SFTP ends. Leaving the field gives up that jump, so this returns to the open folder.
        tap("edit-path")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("/interromper\n")
        XCTAssertTrue(failure.waitForExistence(timeout: 10))
        XCTAssertTrue(failure.label.hasPrefix("O acesso aos arquivos de aurora caiu"))
        Thread.sleep(forTimeInterval: 1.5)
        tap("folder-back")
        XCTAssertTrue(app.buttons["current-folder"].waitForExistence(timeout: 5))
        tap("files-reconnect")
        XCTAssertTrue(failure.waitForNonExistence(timeout: 10))
        _ = row("Completo.txt")
        // The compressed video keeps the end only if it lasts.
        Thread.sleep(forTimeInterval: 1.5)
        try ClipRecording.mark("files-retry-stop")
        tap("close-files")
    }

    /// The list has the same name in another tailnet by the time of the second try.
    @MainActor func testChoosingTheMachineIsLeftToTheOwner() {
        open(flags: ["-sample-homonym"])
        reachTheChoice()
        let notice = app.descendants(matching: .any)["files-error"].firstMatch
        XCTAssertEqual(notice.label, "Escolha a máquina na lista\nO Tailterm não conseguiu confirmar qual delas é aurora.exemplo.ts.net e não se conectou.")
        for id in ["files-reconnect", "files-retry", "files-end-close"] { XCTAssertFalse(app.buttons[id].exists, id) }
        XCTAssertTrue(row("Documentos").exists, "The folder left the screen")
        shot("choose")
        tap("files-machines")
        XCTAssertTrue(app.buttons["actions-aurora"].waitForExistence(timeout: 5))
        XCTAssertTrue(notice.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["identity-trust"].exists)
    }

    /// Beside the Session, the sidebar is where the Machine is chosen, and the Session stays.
    @MainActor func testChoosingFromTheSidebarKeepsTheSession() throws {
        try XCTSkipUnless(pad)
        open(flags: ["-sample-files-panel", "-sample-homonym"])
        reachTheChoice()
        tap("files-machines")
        XCTAssertTrue(app.buttons["actions-aurora"].waitForExistence(timeout: 5))
        // The open sidebar hides from VoiceOver what is under it.
        if app.buttons["close-sidebar"].exists { tap("close-sidebar") }
        XCTAssertTrue(app.staticTexts["prompt"].waitForExistence(timeout: 5), "The Session closed")
        XCTAssertFalse(app.buttons["close-files"].exists)
    }

    @MainActor func testSwitchingToSessionKeepsTheOpenFolder() throws {
        try XCTSkipUnless(pad)
        open()
        row("Documentos").tap()
        XCTAssertTrue(row("Projetos").exists)
        turnToLandscape()
        tap("row-aurora")
        let terminal = app.descendants(matching: .any)["session-terminal"].firstMatch
        XCTAssertTrue(terminal.waitForExistence(timeout: 10))
        if !app.buttons["actions-aurora"].firstMatch.isHittable { tap("show-machines") }
        tap("actions-aurora")
        tap("browse-files")
        XCTAssertTrue(row("Projetos").exists)
        XCTAssertTrue(terminal.exists, "Arquivos fechou a Sessão")
        tap("close-files")
        XCTAssertTrue(terminal.waitForExistence(timeout: 5))
    }

    /// Beside the notice, the list has the Machine that was open and its homonym. Marking either would
    /// say what the notice says that nobody knows.
    @MainActor func testNoRowIsTheCurrentOneWhileInDoubt() throws {
        try XCTSkipUnless(pad)
        open(flags: ["-sample-homonym", "-sample-homonym-returns"])
        reachTheChoice()
        turnToLandscape()
        let opened = app.buttons["row-" + "aurora.exemplo.ts.net"].firstMatch, other = app.buttons["row-" + "aurora.outra.ts.net"].firstMatch
        XCTAssertTrue(other.waitForExistence(timeout: 8))
        XCTAssertEqual(current, [])
        pullList(until: opened)
        // The longer list has a search field, and is drawn again with it.
        XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["files-machines"].exists && other.exists)
        XCTAssertEqual(current, [])
        shot("doubt")
        // The owner says which one, and from then on the list marks it.
        tap("actions-" + "aurora.exemplo.ts.net")
        tap("browse-files")
        _ = row("Documentos")
        XCTAssertTrue(app.buttons["files-machines"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(Set(current), ["row-" + "aurora.exemplo.ts.net"])
    }

    /// The identities stop being readable with a folder open. The notice takes the place of the list,
    /// and the folder beside it goes on working.
    @MainActor func testProtectionNoticeBesideAnOpenFolder() throws {
        try XCTSkipUnless(pad)
        open(flags: ["-sample-late-damage"])
        _ = row("Documentos")
        turnToLandscape()
        let retry = app.buttons["retry-storage"].firstMatch
        XCTAssertFalse(retry.exists)
        pullList(until: retry)
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: app.buttons["reset-trust"].firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
        let title = app.staticTexts["Não foi possível verificar as identidades salvas"].firstMatch
        XCTAssertTrue(title.isHittable && retry.isHittable && app.buttons["reset-trust"].firstMatch.isHittable)
        XCTAssertFalse(app.buttons["row-aurora"].exists, "The list that was not verified is still there")
        let folder = row("Documentos")
        XCTAssertTrue(folder.isHittable)
        XCTAssertLessThanOrEqual(title.frame.maxX, folder.frame.minX)
        shot("protection")
        folder.tap()
        XCTAssertTrue(row("Projetos").isHittable)
        XCTAssertTrue(title.exists)
    }

    /// Nothing opens below the notice, and the rest of the folder can still be read.
    @MainActor func testTheFolderBelowTheNoticeScrolls() {
        open(flags: ["-sample-homonym"])
        row("Documentos").tap()
        reachTheChoice(over: "Projetos")
        let first = row("Projetos")
        XCTAssertFalse(first.isEnabled, "A row opens without a Machine")
        let top = first.frame.minY
        let current = app.buttons["current-folder"].firstMatch
        XCTAssertTrue(current.exists)
        XCTAssertFalse(current.isEnabled)
        let list = app.scrollViews["folder-entries"].firstMatch
        list.swipeUp()
        XCTAssertTrue(!first.exists || first.frame.minY < top - 40, "The folder did not move")
        XCTAssertTrue(app.buttons["files-machines"].isHittable)
        shot("choose-scrolled")
        for _ in 0..<3 where !first.exists || first.frame.minY < top - 1 { list.swipeDown() }
        XCTAssertGreaterThanOrEqual(row("Projetos").frame.minY, top - 1)
    }

    @MainActor func testRotationAndEmptyFolders() {
        open()
        row("Vazia").tap()
        XCTAssertTrue(app.staticTexts["Pasta vazia."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Só há arquivos ocultos aqui."].exists)
        XCTAssertFalse(app.buttons["show-only-hidden"].exists)
        shot("empty")
        tap("folder-back")
        row("Ocultos").tap()
        XCTAssertTrue(app.staticTexts["Só há arquivos ocultos aqui."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Pasta vazia."].exists)
        shot("hidden")
        tap("show-only-hidden")
        _ = row(".segredo")
        XCTAssertFalse(app.staticTexts["Só há arquivos ocultos aqui."].exists)
        tap("toggle-hidden")
        XCTAssertTrue(app.buttons["show-only-hidden"].waitForExistence(timeout: 5))
        tap("folder-back")
        row("Documentos").tap()
        _ = row("Projetos")
        if !pad { edge(0.08); _ = row("Projetos") }
        let list = app.scrollViews["folder-entries"].firstMatch
        list.swipeDown()
        let first = row("Projetos")
        list.swipeUp()
        XCTAssertFalse(first.exists && first.isHittable)
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        let deadline = Date().addingTimeInterval(8)
        while window.frame.width < window.frame.height && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
        XCTAssertGreaterThan(window.frame.width, window.frame.height)
        XCTAssertTrue(app.buttons["current-folder"].label.contains("Documentos"))
        XCTAssertFalse(first.exists && first.isHittable)
        shot("landscape")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertFalse(first.exists && first.isHittable)
        tap("folder-back")
        row("Documentos").tap()
        XCTAssertTrue(app.buttons["current-folder"].label.contains("Documentos"))
        XCTAssertFalse(first.exists && first.isHittable)
        tap("close-files")
    }

    /// A tap on a page that is still coming in is lost, so this one waits for it to stop and sees it go.
    @MainActor private func closeApprovalPage(line: UInt = #line) {
        let close = app.buttons["approval-page-close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 8), "Missing page", line: line)
        let deadline = Date().addingTimeInterval(8)
        var place = CGRect.null
        while place != close.frame && Date() < deadline {
            place = close.frame
            Thread.sleep(forTimeInterval: 0.2)
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "The page stayed open", line: line)
    }

    @MainActor func testApprovalResumesAndCancellationLeaves() throws {
        open("eco")
        closeApprovalPage()
        XCTAssertTrue(app.buttons["files-cancel"].waitForExistence(timeout: 5))
        // The visit has no listing until Approval. Neither empty state applies.
        XCTAssertFalse(app.staticTexts["Pasta vazia."].exists)
        XCTAssertFalse(app.staticTexts["Só há arquivos ocultos aqui."].exists)
        XCTAssertFalse(app.buttons["show-only-hidden"].exists)
        shot("approval")
        try TestSignal.send("grant")
        _ = row("Documentos")
        tap("close-files")
        tap("actions-eco")
        tap("browse-files")
        closeApprovalPage()
        tap("files-cancel")
        XCTAssertTrue(app.buttons["actions-eco"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["close-files"].exists)
    }

    /// Only the text scrolls, above two buttons that stay. It says that there is more until its end.
    @MainActor func testLargestApprovalShowsThatTheTextContinues() {
        open("eco", flags: ["-large-sample"])
        closeApprovalPage()
        let page = app.buttons["approval-open"]
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        let more = app.scrollViews["text-continues"], end = app.scrollViews["text-end"]
        if pad {
            // Everything fits: nothing scrolls and nothing fades.
            XCTAssertFalse(more.exists || end.exists)
        } else {
            XCTAssertTrue(more.waitForExistence(timeout: 5))
            XCTAssertTrue(page.isHittable && app.buttons["files-cancel"].isHittable)
            XCTAssertLessThanOrEqual(more.frame.maxY, page.frame.minY)
            let place = page.frame
            shot("large-approval")
            for _ in 0..<8 where !end.exists { more.swipeUp(velocity: .slow) }
            XCTAssertTrue(end.waitForExistence(timeout: 5))
            XCTAssertEqual(page.frame, place)
            XCTAssertTrue(page.isHittable && app.buttons["files-cancel"].isHittable)
            Thread.sleep(forTimeInterval: 0.5)
            shot("large-approval-end")
            end.swipeDown()
            XCTAssertTrue(more.waitForExistence(timeout: 5))
        }
        tap("files-cancel")
        XCTAssertTrue(app.buttons["approval-open"].waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.buttons["close-files"].exists)
    }

    /// The server only ends SFTP after receiving both READLINK requests.
    /// The old listing stays visible. Neither reader may strand the visit.
    @MainActor func testSiblingReadsWakeThroughRealBridge() {
        open()
        _ = row("Documentos")
        tap("edit-path")
        let field = app.textFields["files-path"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("/interromper\n")
        let warning = app.descendants(matching: .any)["files-error"].firstMatch
        XCTAssertTrue(warning.waitForExistence(timeout: 10))
        // SFTP had opened: this is a loss, not a Machine without SFTP.
        XCTAssertEqual(warning.label, "O acesso aos arquivos de aurora caiu\nCaminho «/interromper»\nReconecte para continuar.")
        XCTAssertFalse(app.buttons["files-end-close"].exists)
        XCTAssertTrue(app.buttons["files-reconnect"].isHittable)
        shot("sftp")
        // Leaving the field gives up that jump. Reconnecting then returns to the open folder.
        tap("folder-back")
        XCTAssertTrue(app.buttons["current-folder"].waitForExistence(timeout: 5))
        XCTAssertTrue(warning.label.contains("Pasta «/demo»"))
        tap("files-reconnect")
        XCTAssertTrue(warning.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["current-folder"].label.contains("demo"))
        XCTAssertTrue(row("Documentos").isEnabled)
        tap("close-files")
        XCTAssertTrue(app.buttons["actions-aurora"].waitForExistence(timeout: 5))
    }

    @MainActor func testFilesWidths() throws {
        try XCTSkipUnless(pad)
        open(flags: ["-sample-files-panel"])
        _ = row("Documentos")
        XCTAssertTrue(app.staticTexts["prompt"].waitForExistence(timeout: 5))
        let width = row("Documentos").frame.width
        XCTAssertTrue((320...480).contains(width))
        shot("beside")
        tap("close-files")
        open(width: 430)
        _ = row("Documentos")
        shot("narrow")
    }
}
