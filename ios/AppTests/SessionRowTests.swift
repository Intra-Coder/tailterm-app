#if TAILTERMTEST && targetEnvironment(simulator)
@testable import Machines
import Shell
import TerminalInput
import UIKit
import XCTest
@testable import Tailterm

/// Two Machines of the tailnet with the same short name never share a Session.
@MainActor
final class SessionRowTests: XCTestCase {
    private func reported(_ full: String, _ addresses: [String] = []) -> Machines.Machine {
        marked(Machines.Machine(reported: full, addresses))
    }

    private func marked(_ machine: Machine) -> Machine {
        var row = machine
        row.mark = IdentityMark(epoch: nil, all: 0, own: 0)
        return row
    }

    func testEachRowHasItsOwnSession() {
        let first = reported("aurora.exemplo.ts.net"), second = reported("aurora.outro.ts.net")
        let one = LiveSession(first, ScriptedTerminal()), two = LiveSession(second, ScriptedTerminal())
        Sessions.shared.add(one)
        XCTAssertNil(Sessions.shared[second], "The row shows the Session of another Machine")
        Sessions.shared.add(two)
        XCTAssertTrue(Sessions.shared[first] === one)
        XCTAssertTrue(Sessions.shared[second] === two)
        Sessions.shared.remove(one)
        XCTAssertNil(Sessions.shared[first])
        XCTAssertTrue(Sessions.shared[second] === two)
        Sessions.shared.remove(two)
        for live in [one, two] { live.disconnect() }
    }

    /// Opened by the short name, before the tailnet reported two Machines with it. It is neither of them for
    /// sure, so it stands on its own and goes on.
    func testAShortNameNeverBecomesOneOfTwoMachines() {
        let short = marked(Machines.Machine(manual: "aurora"))
        let rows = [reported("aurora.exemplo.ts.net"), reported("aurora.outro.ts.net")]
        let live = LiveSession(short, ScriptedTerminal())
        Sessions.shared.add(live)
        for row in rows { XCTAssertNil(Sessions.shared[row], "The row shows the Session of another Machine") }
        XCTAssertTrue(Sessions.shared[short] === live)
        XCTAssertEqual(Sessions.shared.outside(rows), [live], "Nobody can go back to it")
        XCTAssertEqual(Sessions.shared.outside(rows + [short]), [])
        let other = LiveSession(rows[0], ScriptedTerminal())
        Sessions.shared.add(other)
        XCTAssertTrue(Sessions.shared[short] === live, "Another Machine took its place")
        XCTAssertNil(Sessions.shared[rows[1]])
        for live in [live, other] { Sessions.shared.remove(live); live.disconnect() }
    }

    func testAnAddressNeverAdoptsAFullName() throws {
        let address = marked(Machine(manual: "100.64.0.1"))
        let first = reported("aurora.exemplo.ts.net", ["100.64.0.1"]), second = reported("brisa.exemplo.ts.net", ["100.64.0.1"])
        let live = LiveSession(address, ScriptedTerminal())
        let a = ConnectionWindow(), b = ConnectionWindow()
        Sessions.shared.add(live)
        defer { a.leave(); b.leave(); Sessions.shared.remove(live); live.disconnect() }
        XCTAssertTrue(a.goBack(to: live))
        live.suspend()
        live.resume()
        for rows in [[first, second], [first], [second], [second, first]] {
            Sessions.shared.follow(rows)
            XCTAssertNil(Sessions.shared[first])
            XCTAssertNil(Sessions.shared[second])
            XCTAssertEqual(Sessions.shared.outside(rows), [live])
            XCTAssertTrue(Sessions.shared[address] === live)
            XCTAssertEqual(live.identity, address)
            b.connect(rows[0], user: "demo", access: nil)
            XCTAssertNil(b.session)
            XCTAssertEqual(live.holder, a.id)
        }
    }

    func testFullNameSurvivesReorderingAndAddressChanges() {
        let original = reported("aurora.exemplo.ts.net", ["100.64.0.1"])
        let moved = reported("aurora.exemplo.ts.net", ["100.64.0.2"])
        let other = reported("brisa.exemplo.ts.net", ["100.64.0.1"])
        let live = LiveSession(original, ScriptedTerminal())
        Sessions.shared.add(live)
        defer { Sessions.shared.remove(live); live.disconnect() }
        for rows in [[original, other], [other, moved], [moved, other]] {
            Sessions.shared.follow(rows)
            XCTAssertTrue(Sessions.shared[moved] === live)
            XCTAssertNil(Sessions.shared[other])
            XCTAssertEqual(Sessions.shared.outside(rows), [])
        }
        XCTAssertEqual(live.identity.tailnetAddresses, moved.tailnetAddresses)
    }

    func testTwoSessionsOfOneRowAreBothWithinReach() async throws {
        let row = reported("aurora.exemplo.ts.net", ["100.64.0.1"])
        let named = LiveSession(reported("aurora.exemplo.ts.net"), ScriptedTerminal()), terminal = ScriptedTerminal()
        let numbered = LiveSession(Machines.Machine(manual: "100.64.0.1"), terminal)
        for live in [named, numbered] { Sessions.shared.add(live) }
        XCTAssertTrue(Sessions.shared[row] === named)
        XCTAssertEqual(Sessions.shared.outside([row]), [numbered], "Nobody can go back to it")
        // A new one never takes the place of one that is still open, only of one that ended.
        let next = LiveSession(Machines.Machine(manual: "100.64.0.1"), ScriptedTerminal())
        Sessions.shared.add(next)
        XCTAssertTrue(Sessions.shared.has(numbered))
        terminal.end(.dropped)
        try await until("the end") { numbered.hasEnded }
        Sessions.shared.add(next)
        XCTAssertFalse(Sessions.shared.has(numbered))
        for live in [named, numbered, next] { Sessions.shared.remove(live); live.disconnect() }
    }

    /// While the list loads for the first time, no row is missing from it.
    func testNothingIsOutsideAListThatHasNotCome() {
        let live = LiveSession(Machines.Machine(manual: "aurora"), ScriptedTerminal())
        Sessions.shared.add(live)
        func list(_ phase: MachineListState.Phase, _ machines: [Machines.Machine] = [],
                  added: [Machines.Machine] = []) -> MachineListState {
            MachineListState(phase: phase, seedIssues: [], source: nil, age: nil, machines: machines, added: added, recent: [], nameless: 0, manualCondition: .intact, unfinished: [])
        }
        XCTAssertEqual(Sessions.shared.outside(list(.loading)), [])
        XCTAssertEqual(Sessions.shared.outside(list(.empty)), [live])
        XCTAssertEqual(Sessions.shared.outside(list(.loading, [reported("brisa.exemplo.ts.net")])), [live])
        // A protection notice hides every row but the ones that the owner added.
        let row = marked(Machines.Machine(manual: "aurora"))
        XCTAssertEqual(Sessions.shared.outside(list(.ready, [row]), noticed: false), [])
        XCTAssertEqual(Sessions.shared.outside(list(.ready, [row]), noticed: true), [live])
        XCTAssertEqual(Sessions.shared.outside(list(.loading), noticed: true), [live])
        XCTAssertEqual(Sessions.shared.outside(nil, noticed: true), [live])
        XCTAssertEqual(Sessions.shared.outside(list(.ready, [row], added: [row]), noticed: true), [])
        Sessions.shared.remove(live)
        live.disconnect()
    }

    /// VoiceOver scrolls the page of a window on its way out. A program that takes the wheel gets nothing of it.
    func testOnlyTheWindowWithTheSessionScrolls() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal)
        let old = SceneID(), new = SceneID()
        live.take(old)
        live.take(new)
        terminal.say("\u{1b}[?1000h\u{1b}[?1006h")
        try await until("the Lease") { live.status.canWrite && !live.input.scrollsLocally }
        XCTAssertFalse(live.scroll(rows: 9, in: old))
        XCTAssertTrue(live.scroll(rows: 3, in: new))
        try await until("the wheel") { !terminal.sent.isEmpty }
        XCTAssertEqual(terminal.sent, "\u{1b}[<64;1;1M")
        live.disconnect()
    }

    /// The write that another window left has no room. This one says so, and never ends the Session by itself.
    func testTheWaitForTheSessionShows() async throws {
        let terminal = ScriptedTerminal()
        let live = LiveSession(Machines.Machine(manual: "aurora"), terminal, comingLimit: .milliseconds(700))
        var said: [String] = []
        live.speak = { text, _ in said.append(text) }
        live.take(SceneID())
        try await until("the Lease") { live.status.canWrite }
        XCTAssertNil(live.coming)
        terminal.state.withLock { $0.isFull = true }
        live.send(.text("presa"))
        try await until("the write") { terminal.state.withLock { $0.waiting.count } == 1 }
        let window = SceneID()
        live.take(window)
        XCTAssertNil(live.coming)
        live.send(.text("cedo"), in: window)
        XCTAssertEqual(live.coming, .soon, "The first key shows the wait")
        try await until("the longer notice") { live.coming == .stuck }
        XCTAssertFalse(live.hasEnded)
        XCTAssertEqual(said, ["Trazendo a sessão para esta janela…", "aurora ainda não recebeu o que a outra janela enviou. Você pode esperar ou desconectar."])
        terminal.makeRoom()
        try await until("the Lease") { live.status.canWrite }
        XCTAssertNil(live.coming)
        live.send(.text("!"), in: window)
        try await until("the key") { terminal.sent == "presa!" }
        // Out of there with nothing but Desconectar.
        terminal.state.withLock { $0.isFull = true }
        live.send(.text("presa"), in: window)
        live.take(SceneID())
        live.disconnect()
        try await until("the end") { live.isClosed }
        XCTAssertNil(live.coming)
    }

    /// Four changes of window in a row. The Lease of the first ones is revoked by the time it comes, so this
    /// window still waits, and says so.
    func testAWindowThatComesAndGoesStillSaysItWaits() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal)
        let one = SceneID(), other = SceneID()
        live.take(one)
        try await until("the Lease") { live.status.canWrite }
        try await until("the first size") { terminal.state.withLock { $0.grids.count } == 1 }
        terminal.state.withLock { $0.isFull = true }
        live.send(.text("1"), in: one)
        try await until("the write") { terminal.state.withLock { $0.waiting.count } == 1 }
        for window in [other, one, other, one] { live.take(window) }
        // The write goes out, and then the connection is stuck again, with a size.
        terminal.state.withLock { $0.holdsSize = true }
        terminal.makeRoom()
        try await until("the size") { terminal.state.withLock { $0.waiting.count } == 1 }
        let window = live.status.canWrite
        live.send(.text("2"), in: one)
        XCTAssertTrue(window || live.coming == .soon, "The key went nowhere, and nothing says why")
        terminal.state.withLock { $0.holdsSize = false }
        terminal.makeRoom()
        try await until("the Lease") { live.status.canWrite && live.coming == nil }
        live.setVisible(true)
        live.send(.text("3"), in: one)
        try await until("the key") { terminal.sent.hasSuffix("3") }
        XCTAssertTrue(terminal.sent == "123" || live.notice != nil, "A key is gone in silence: \(terminal.sent)")
    }

    /// The result of a dictation, or the text of a paste, for the window that had the Session. Another one took it.
    func testATextThatComesToTheWindowThatLostTheSessionIsTold() async throws {
        for late in [InputEvent.dictation("ditado"), .paste(.extraKey, "colado")] {
            let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal)
            let before = SceneID(), now = SceneID()
            live.take(before)
            try await until("the Lease") { live.status.canWrite }
            live.take(now)
            live.setVisible(true)
            live.send(late, in: before)
            try await until("the other Lease") { live.status.canWrite }
            XCTAssertEqual(live.notice, "O que você digitou ou colou por último pode não ter chegado a aurora.")
            live.send(.text("x"), in: now)
            try await until("the key") { terminal.sent == "x" }
        }
    }

    /// What was discarded with the app away is told at the return, for longer than a copy.
    func testALossWaitsForTheReturn() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal)
        let window = SceneID()
        live.take(window)
        live.setVisible(true)
        try await until("the Lease") { live.status.canWrite }
        live.paste("1\n2\n3\n4\n5\n6", from: .menu, in: window)
        try await until("the question") { live.status.question != nil }
        live.suspend()
        XCTAssertNil(live.notice)
        live.resume()
        live.setVisible(true)
        try await until("the notice") { live.notice == "A colagem foi cancelada." }
        try await Task.sleep(for: .milliseconds(2500))
        XCTAssertNotNil(live.notice, "It is gone before anybody reads it")
        try await until("the notice goes") { live.notice == nil }
        live.disconnect()
    }

    /// What was lost first does not hide what was typed during the check after it.
    func testALaterLossIsToldWithTheFirst() async throws {
        for (first, told) in [("solto", "O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado."),
                              ("colado", "A colagem foi cancelada. O que você digitou depois também foi descartado.")] {
            let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
            live.take(window)
            live.setVisible(true)
            try await until("the Lease") { live.status.canWrite }
            if first == "solto" { XCTAssertNotNil(live.drop(in: window)) } else {
                live.paste("1\n2\n3\n4\n5\n6", from: .menu, in: window)
                try await until("the question") { live.status.question != nil }
            }
            terminal.state.withLock { $0.holdsProbe = true }
            live.suspend()
            live.resume()
            live.setVisible(true)
            try await until("the check") { terminal.state.withLock { $0.probed } == 1 }
            live.press(.text("ls"), in: window)
            live.send(.key(.enter), in: window)
            terminal.answer(0)
            try await until("the notice") { live.notice != nil }
            XCTAssertEqual(live.notice, told)
            XCTAssertEqual(terminal.sent, "")
            live.disconnect()
        }
    }

    /// Nobody reads a page that is out of sight. The loss waits, and one that still showed comes back.
    func testALossIsToldInSight() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
        var said: [String] = []
        live.speak = { text, _ in said.append(text) }
        live.take(window)
        live.setVisible(true)
        try await until("the Lease") { live.status.canWrite }
        let told = "O texto arrastado não chegou. Nada foi colado."
        let text = live.drop(in: window)
        live.setVisible(false)
        text?.arrive(nil)
        XCTAssertNil(live.notice)
        XCTAssertEqual(said, [])
        for count in 1...2 {
            live.setVisible(true)
            live.setVisible(true)
            XCTAssertEqual(live.notice, told)
            XCTAssertEqual(said, Array(repeating: told, count: count))
            live.setVisible(false)
            XCTAssertNil(live.notice)
        }
        // The panel of the end says what nobody read.
        terminal.end(.dropped)
        try await until("the end") { live.hasEnded }
        guard case .ended(let ending) = live.state else { return XCTFail("No panel") }
        XCTAssertTrue(ending.text.hasSuffix(SessionEnding.unsent))
    }

    /// A second loss takes the place of the first notice, and still says that what was typed is gone.
    func testASecondLossSaysAllOfIt() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
        live.take(window)
        live.setVisible(true)
        try await until("the Lease") { live.status.canWrite }
        let first = live.drop(in: window), second = live.drop(in: window)
        live.send(.text("rm x"), in: window)
        live.send(.key(.enter), in: window)
        second?.arrive(nil)
        let told = "O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado."
        XCTAssertEqual(live.notice, told)
        first?.arrive(nil)
        XCTAssertEqual(live.notice, told)
        live.disconnect()
        XCTAssertEqual(terminal.sent, "")
    }

    /// A question or a sheet is over the notice. It waits, and one that still showed comes back.
    func testALossWaitsBehindAQuestionAndASheet() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
        live.take(window)
        live.setVisible(true)
        try await until("the Lease") { live.status.canWrite }
        let told = "O texto arrastado não chegou. Nada foi colado."
        live.drop(in: window)?.arrive(nil)
        XCTAssertEqual(live.notice, told)
        live.isCovered = true
        XCTAssertNil(live.notice)
        live.drop(in: window)?.arrive(nil)
        XCTAssertNil(live.notice, "It is told under the sheet")
        live.isCovered = false
        let both = "O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado."
        XCTAssertEqual(live.notice, both)
        live.paste("1\n2\n3\n4\n5\n6", from: .menu, in: window)
        let text = live.drop(in: window)
        live.send(.key(.enter), in: window)
        try await until("the question") { live.status.question != nil }
        live.isCovered = true // The page does this when its alert opens, and not before.
        XCTAssertNil(live.notice)
        text?.arrive(nil)
        XCTAssertNil(live.notice)
        live.send(.answer(try XCTUnwrap(live.status.question), true), in: window)
        live.isCovered = false
        XCTAssertEqual(live.notice, both)
        live.disconnect()
    }

    /// The alert of a second question waits for the first one to close. Until then the terminal takes keys, so a
    /// loss is told before the next one.
    func testALossBetweenTwoQuestionsIsToldAtOnce() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
        live.take(window)
        live.setVisible(true)
        try await until("the Lease") { live.status.canWrite }
        for _ in 0..<2 { live.paste("1\n2\n3\n4\n5\n6", from: .menu, in: window) }
        let text = live.drop(in: window)
        try await until("the first question") { live.status.question != nil }
        let first = try XCTUnwrap(live.status.question)
        live.isCovered = true
        live.send(.answer(first, true), in: window)
        live.isCovered = false
        try await until("the second question") { live.status.question != nil && live.status.question != first }
        live.send(.text("rm "), in: window)
        text?.arrive(nil)
        XCTAssertEqual(live.notice, "O texto arrastado não chegou. Nada foi colado, e o que você digitou depois foi descartado.")
        live.disconnect()
    }

    /// A key that stays down repeats only what it was pressed for.
    func testAHeldKeyStopsWithWhatItWasFor() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
        live.take(window)
        live.setVisible(true)
        try await until("the Lease") { live.status.canWrite }
        terminal.say("ola")
        try await until("the text") { live.input.copyScreen().text != nil }
        let up = InputEvent.key(.up), escape = InputEvent.key(.escape), enter = InputEvent.key(.enter)
        // On the Machine, for as long as it stays down.
        var purpose = live.purpose(of: up)
        live.send(up, in: window)
        XCTAssertEqual(live.purpose(of: up), purpose)
        // On the selection, until it goes.
        live.input.select(.word)
        XCTAssertNotEqual(live.purpose(of: up), purpose, "It would move a selection made meanwhile")
        purpose = live.purpose(of: up)
        live.send(up, in: window)
        XCTAssertEqual(live.purpose(of: up), purpose)
        purpose = live.purpose(of: escape)
        live.send(escape, in: window)
        XCTAssertNotEqual(live.purpose(of: escape), purpose, "Esc would go on to the Machine")
        // An Enter for a line that lost its text.
        let text = live.drop(in: window)
        purpose = live.purpose(of: enter)
        live.send(enter, in: window)
        XCTAssertEqual(live.purpose(of: enter), purpose)
        text?.arrive(nil)
        XCTAssertNotEqual(live.purpose(of: enter), purpose, "It would run the line without the text")
        // And one that began while nothing could go out.
        live.suspend()
        purpose = live.purpose(of: enter)
        live.send(enter, in: window)
        XCTAssertNotEqual(live.purpose(of: enter), purpose, "It would go out after the return")
        live.disconnect()
    }

    /// It works on what is here, so nothing was lost.
    func testAKeyOfTheSelectionDuringACheckIsNoLoss() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
        live.take(window)
        live.setVisible(true)
        try await until("the Lease") { live.status.canWrite }
        terminal.say("ola")
        try await until("the text") { live.input.copyScreen().text != nil }
        live.input.select(.word)
        terminal.state.withLock { $0.holdsProbe = true }
        live.suspend()
        live.resume()
        live.setVisible(true)
        live.press(.key(.right), in: window)
        XCTAssertFalse(live.showsCheck)
        try await until("the check") { terminal.state.withLock { $0.probed } == 1 }
        terminal.answer(0)
        try await until("the return") { live.status.canWrite }
        XCTAssertNil(live.notice)
        live.disconnect()
    }

    /// A key of the row that works on the selection leaves the composition alone.
    func testAKeyOfTheSelectionSendsNoComposition() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
        live.take(window)
        try await until("the Lease") { live.status.canWrite }
        terminal.say("ola")
        try await until("the text") { live.input.copyScreen().text != nil }
        live.send(.marked("ni"), in: window)
        live.input.select(.word, at: Cell(0, 0))
        live.press(.key(.left), in: window)
        XCTAssertNotNil(live.input.selection)
        live.press(.key(.escape), in: window)
        XCTAssertNil(live.input.selection)
        live.press(.key(.enter), in: window)
        try await until("the keys") { terminal.sent == "ni\r" }
        live.disconnect()
    }

    /// A copy right after a loss. Both are on the page, and the panel of the end still says the loss.
    func testACopyDoesNotHideALoss() async throws {
        let terminal = ScriptedTerminal(), live = LiveSession(Machines.Machine(manual: "aurora"), terminal), window = SceneID()
        live.take(window)
        live.setVisible(true)
        try await until("the Lease") { live.status.canWrite }
        terminal.say("ola")
        try await until("the text") { live.input.copyScreen().text != nil }
        live.drop(in: window)?.arrive(nil)
        live.copyVisible()
        XCTAssertEqual(live.notice, "O texto arrastado não chegou. Nada foi colado.\nTela copiada")
        try await until("the copy goes") { live.notice == "O texto arrastado não chegou. Nada foi colado." }
        terminal.end(.dropped)
        try await until("the end") { live.hasEnded }
        guard case .ended(let ending) = live.state else { return XCTFail("No panel") }
        XCTAssertTrue(ending.text.hasSuffix(SessionEnding.unsent))
    }

    /// The login ended while the app was out. Nothing goes out on the return before the connection answers.
    func testASessionThatOpensWhileOutIsCheckedToo() async throws {
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        let terminal = ScriptedTerminal(), window = ConnectionWindow()
        terminal.state.withLock { $0.holdsProbe = true }
        let live = LiveSession(Machine(manual: "noturna"), terminal)
        Sessions.shared.add(live)
        defer { window.leave(); Sessions.shared.remove(live); live.disconnect() }
        XCTAssertTrue(window.goBack(to: live))
        live.setVisible(true)
        // A dictation may end when the app is already out. It is lost, and that is told after the return.
        live.send(.dictation("ditado"), in: window.id)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        live.send(.text("x"), in: window.id)
        try await until("the check") { terminal.state.withLock { $0.probed } == 1 }
        XCTAssertTrue(live.showsCheck)
        XCTAssertEqual(terminal.sent, "")
        terminal.answer(0)
        try await until("the answer") { live.status.canWrite }
        XCTAssertEqual(live.notice, "O que você digitou ou colou por último pode não ter chegado a noturna.")
        live.send(.text("y"), in: window.id)
        try await until("the key") { terminal.sent == "y" }
    }

    /// The row of a Session that no Machine of the list stands for goes back to it, open or ended. It never
    /// connects, and it goes when the tab closes.
    func testASessionOutsideTheListStaysWithinReachUntilItCloses() async throws {
        let first = LiveSession(Machines.Machine(manual: "aurora"), ScriptedTerminal())
        let terminal = ScriptedTerminal(), second = LiveSession(reported("aurora.outro.ts.net"), terminal)
        for live in [first, second] { Sessions.shared.add(live) }
        defer { for live in [first, second] { Sessions.shared.remove(live); live.disconnect() } }
        let window = ConnectionWindow()
        XCTAssertTrue(window.goBack(to: first))
        XCTAssertTrue(window.session === first && first.holder == window.id)
        XCTAssertTrue(window.goBack(to: second))
        XCTAssertNil(first.holder)
        XCTAssertEqual(window.machine, second.machine)
        // The same one again takes nothing from the page.
        XCTAssertTrue(window.goBack(to: second))
        XCTAssertEqual(second.holder, window.id)
        window.leave()

        terminal.end(.remoteExit(7))
        try await until("the end") { second.hasEnded }
        XCTAssertEqual(Sessions.shared.outside([]), [first, second], "Its output is out of reach")
        XCTAssertTrue(window.goBack(to: second))
        XCTAssertTrue(window.session === second)
        window.leave()
        Sessions.shared.remove(second)
        XCTAssertEqual(Sessions.shared.outside([]), [first])
        // The tap came when the row was already on its way out.
        XCTAssertFalse(window.goBack(to: second))
        XCTAssertEqual(window.phase, .connecting)
        XCTAssertNil(window.machine)
    }

    private func until(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        for _ in 0..<5000 where !condition() { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(condition(), "Never: " + what, line: line)
    }

    /// What a window that had a Machine may do, by the same rule. The user and the options are of its own row.
    func testReconnectingFollowsTheIdentity() {
        func list(_ machines: [Machines.Machine], answered: Bool = true) -> MachineListState {
            MachineListState(phase: answered ? .ready : .loading, seedIssues: [],
                             source: answered ? MachineSource(seed: "aurora", answeredAt: .now) : nil, age: nil,
                             machines: machines, added: [], recent: [], nameless: 0, manualCondition: .intact, unfinished: [])
        }
        let short = marked(Machines.Machine(manual: "aurora"))
        let one = reported("aurora.exemplo.ts.net"), other = reported("aurora.outro.ts.net")
        XCTAssertEqual(MachineList.reopening(one, in: list([other, one]), trusted: true, options: nil), .open(one))
        XCTAssertEqual(MachineList.reopening(one, in: list([other]), trusted: true, options: nil), .choose)
        XCTAssertEqual(MachineList.reopening(short, in: list([one, other]), trusted: true, options: nil), .choose)
        XCTAssertEqual(MachineList.reopening(short, in: list([one]), trusted: true, options: nil), .choose)
        XCTAssertEqual(MachineList.reopening(short, in: list([short]), trusted: true, options: nil), .open(short))
        XCTAssertEqual(MachineList.reopening(short, in: list([Machines.Machine(manual: "brisa")]), trusted: true, options: nil), .removed)
        XCTAssertEqual(MachineList.reopening(short, in: list([], answered: false), trusted: true, options: nil), .open(short))
        XCTAssertEqual(MachineList.reopening(marked(Machines.Machine(manual: "aurora.exemplo.ts.net")), in: list([other, one]), trusted: true, options: nil), .open(one))
        let address = reported("aurora.exemplo.ts.net", ["100.64.0.1"])
        XCTAssertEqual(MachineList.reopening(Machines.Machine(manual: "100.64.0.1"), in: list([other, address]), trusted: true, options: nil), .choose)
        // Reported twice: nothing tells which of the two is it, and neither row connects.
        let twice = Machines.Machine(reported: "aurora.exemplo.ts.net", problem: .repeated)
        XCTAssertEqual(MachineList.reopening(one, in: list([twice, twice]), trusted: true, options: nil), .choose)
    }

    /// The row of a Machine reported twice has no button. The Session that it had stays within reach.
    func testARowWithAProblemHidesNoSession() {
        let live = LiveSession(reported("aurora.exemplo.ts.net"), ScriptedTerminal())
        Sessions.shared.add(live)
        let row = reported("aurora.exemplo.ts.net")
        XCTAssertEqual(Sessions.shared.outside([row]), [])
        var unmarked = row
        unmarked.mark = nil
        XCTAssertEqual(Sessions.shared.outside([unmarked]), [live])
        XCTAssertEqual(Sessions.shared.outside([Machines.Machine(reported: "aurora.exemplo.ts.net", problem: .repeated)]), [live])
        Sessions.shared.remove(live)
        live.disconnect()
    }

    func testOnlyRemovalOfTheAddressEndsItsSession() async throws {
        let machine = Machine(manual: "100.64.0.1")
        let first = reported("aurora.exemplo.ts.net", ["100.64.0.1"])
        let later = reported("brisa.exemplo.ts.net", ["100.64.0.1"])
        let terminal = ScriptedTerminal(), live = LiveSession(machine, terminal)
        Sessions.shared.add(live)
        defer { Sessions.shared.remove(live); live.disconnect() }

        live.follow([first])
        XCTAssertFalse(live.isOf(first))
        XCTAssertFalse(live.isOf(later))
        let firstID = try XCTUnwrap(first.id), laterID = try XCTUnwrap(later.id)
        let addressID = try XCTUnwrap(machine.id)
        XCTAssertEqual(Sessions.shared.open(on: addressID), 1)
        XCTAssertEqual(Sessions.shared.open(on: firstID), 0)
        XCTAssertEqual(Sessions.shared.open(on: laterID), 0)
        live.removed(laterID)
        XCTAssertFalse(live.hasEnded)
        live.removed(firstID)
        XCTAssertFalse(live.hasEnded)
        live.removed(addressID)
        XCTAssertEqual(Sessions.shared.open(on: addressID), 0)
        guard case .ended(let ending) = live.state else { return XCTFail("No removal ending") }
        XCTAssertEqual(ending.text, "Você removeu 100.64.0.1 da lista.")
        XCTAssertFalse(ending.reconnects)
        XCTAssertEqual(Sessions.shared.open(on: firstID), 0)
    }

    /// Remover says how many Sessions it ends: those that are open on this very Machine, also with no window.
    func testRemoverCountsTheOpenSessionsOfTheMachine() async throws {
        let machine = reported("aurora.exemplo.ts.net"), terminal = ScriptedTerminal(), live = LiveSession(machine, terminal)
        let id = try XCTUnwrap(machine.id), short = try XCTUnwrap(MachineID("aurora"))
        Sessions.shared.add(live)
        XCTAssertNil(live.holder)
        XCTAssertEqual(Sessions.shared.open(on: id), 1)
        XCTAssertEqual(Sessions.shared.open(on: short), 0)
        XCTAssertEqual(Sessions.shared.machines, [id])
        terminal.end(.remoteExit(7))
        try await until("the end") { live.hasEnded }
        XCTAssertEqual(Sessions.shared.open(on: id), 0)
        XCTAssertEqual(Sessions.shared.machines, [])
        Sessions.shared.remove(live)
    }
}
#endif
