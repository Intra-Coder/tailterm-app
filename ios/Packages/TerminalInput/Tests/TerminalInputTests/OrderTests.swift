import Foundation
import Testing
@testable import Shell
@testable import TerminalInput

private let six = "1\n2\n3\n4\n5\n6"

/// No key waits for anything in the test: each event comes right after the one before it.
@MainActor @Test func nothingOvertakesAPaste() async throws {
    let f = await Fixture()
    f.input.send(.text("a"))
    f.input.send(.paste(.menu, "b"))
    f.input.send(.key(.enter))
    f.input.send(.dictation("c"))
    f.input.send(.text("d"))
    #expect(await f.sent() == "ab\rcd")

    // The question holds what came after the paste, a second question included.
    f.input.send(.paste(.menu, six))
    f.input.send(.text("e"))
    f.input.send(.dictation(six))
    f.input.send(.key(.enter))
    #expect(await f.sent() == "")
    f.input.send(.answer(try #require(f.input.pending), true))
    #expect(await f.sent() == "1\r2\r3\r4\r5\r6e")
    f.input.send(.text("f"))
    f.input.send(.answer(try #require(f.input.pending), true))
    #expect(await f.sent() == "1\r2\r3\r4\r5\r6\rf")
}

/// The line that the owner had in mind had the paste in it. Without it, the Enter would run another.
@MainActor @Test func aRefusedPasteTakesWhatCameAfterIt() async throws {
    let f = await Fixture()
    f.input.send(.text("rm "))
    f.input.send(.paste(.menu, six))
    f.input.send(.key(.enter))
    await f.input.drain()
    f.input.send(.answer(try #require(f.input.pending), false))
    f.input.send(.text("x"))
    #expect(await f.sent() == "rm x")
}

@MainActor @Test func droppedTextKeepsItsPlaceAndItsWindow() async throws {
    let f = await Fixture()
    var lost: [Loss] = []
    f.input.lost = { lost.append($0) }
    f.input.toggle(.control)
    f.input.send(.text("a"))
    let place = try #require(f.input.expectText())
    f.input.send(.key(.enter))
    let second = try #require(f.input.expectText())
    f.input.send(.text("b"))
    // The second one is here first, and waits.
    second.arrive("dois")
    second.arrive("tarde")
    for _ in 0..<20 { await Task.yield() }
    #expect(await transmitted(f.session) == "\u{1}")
    place.arrive("solto")
    #expect(await f.sent() == "solto\rdoisb")
    #expect(lost.isEmpty)

    // Another window has the Session when the text arrives, and its keys do not wait for it.
    let late = try #require(f.input.expectText())
    f.input.send(.text("c"))
    f.input.setLease(await f.session.move(to: SceneID()))
    f.input.send(.text("d"))
    for _ in 0..<200 { await Task.yield() }
    #expect(await transmitted(f.session) == "d")
    late.arrive("perdido")
    #expect(await f.sent() == "")
    #expect(lost == [.drop(later: true)])
    f.input.setLease(nil)
    #expect(f.input.expectText() == nil)
}

/// The one rule: a place that nothing fills takes all that was typed after it, whatever it was for and
/// whatever took it, and the owner hears of it. What came before it goes out.
@MainActor @Test func aPlaceThatStaysEmptyTakesWhatCameAfterIt() async throws {
    typealias Case = (name: String, loss: Loss, alone: Loss?, reserve: @MainActor (TerminalInput) -> ExpectedText?,
                      end: @MainActor (TerminalInput, ExpectedText?) -> Void)
    let cases: [Case] = [
        ("load failed", .drop(later: true), .drop(later: false), { $0.expectText() }, { $1?.arrive(nil) }),
        ("empty", .drop(later: true), .drop(later: false), { $0.expectText() }, { $1?.arrive("") }),
        ("focus, drop", .drop(later: true), .drop(later: false), { $0.expectText() }, { input, _ in input.send(.lostFocus) }),
        ("focus, question", .paste(later: true), .paste(later: false), { $0.send(.paste(.menu, six)); return nil }, { input, _ in input.send(.lostFocus) }),
        ("focus, dictation", .paste(later: true), .paste(later: false), { $0.send(.dictation(six)); return nil }, { input, _ in input.send(.lostFocus) }),
        ("refused", .refusedPaste, nil, { $0.send(.text(six)); return nil }, { input, _ in if let one = input.pending { input.send(.answer(one, false)) } }),
        ("cancel", .paste(later: true), .paste(later: false), { $0.send(.paste(.view, six)); return nil }, { input, _ in input.send(.cancel) }),
    ]
    for one in cases {
        for typed in [true, false] {
            let f = await Fixture()
            var lost: [Loss] = []
            f.input.lost = { lost.append($0) }
            f.input.send(.text("rm -rf ~/"))
            let text = one.reserve(f.input)
            if typed {
                f.input.send(.key(.enter))
                _ = f.input.expectText()
                f.input.send(.key(.enter))
            }
            // Nothing drains past a drop that is on its way.
            for _ in 0..<50 { await Task.yield() }
            one.end(f.input, text)
            f.input.send(.text("x"))
            #expect(await f.sent() == "rm -rf ~/x", "\(one.name)")
            #expect(lost == (typed ? [one.loss] : one.alone.map { [$0] } ?? []), "\(one.name), \(typed)")
            text?.arrive("tarde")
            #expect(await f.sent() == "")
        }
    }
}

/// With no wait at all between the paste and the focus that goes.
@MainActor @Test func aPasteThatDidNotLeaveYetTakesTheEnterToo() async {
    let f = await Fixture()
    var lost: [Loss] = []
    f.input.lost = { lost.append($0) }
    f.input.send(.text("rm "))
    f.input.send(.paste(.menu, "um"))
    f.input.send(.key(.enter))
    f.input.send(.lostFocus)
    #expect(await f.sent() == "rm ")
    #expect(lost == [.paste(later: true)])
}

/// Typed, with no room to leave, and the window loses the Session: the Shell had it, and it is lost all the same.
@MainActor @Test func whatTheShellStillHadIsLostAndToldOnce() async throws {
    for stuck in [true, false] {
        let f = await Fixture()
        var lost: [Loss] = []
        f.input.lost = { lost.append($0) }
        f.input.send(.text("a"))
        f.input.send(.paste(.menu, "b"))
        await f.input.drain()
        if !stuck { #expect(await transmitted(f.session) == "ab") }
        f.input.setLease(nil)
        #expect(lost == (stuck ? [.typing] : []))
        #expect(await transmitted(f.session) == "")
        f.input.setLease(await f.session.move(to: SceneID()))
        #expect(lost == (stuck ? [.typing] : []))
    }
}

/// A second text while the question of the first is open waits behind it, with all that follows, and shares its luck.
@MainActor @Test func aTextUnderAQuestionWaitsForTheAnswer() async throws {
    let f = await Fixture()
    var lost: [Loss] = []
    f.input.lost = { lost.append($0) }
    for allow in [false, true] {
        f.input.send(.paste(.menu, six))
        await f.input.drain()
        f.input.send(.dictation("a"))
        f.input.send(.paste(.menu, "b"))
        try #require(f.input.expectText()).arrive("c")
        f.input.send(.key(.enter))
        f.input.send(.answer(try #require(f.input.pending), allow))
        #expect(await f.sent() == (allow ? "1\r2\r3\r4\r5\r6abc\r" : ""))
        #expect(lost == [.refusedPaste])
    }
    // The page of the end says that this one did not leave.
    _ = f.input.expectText()
    f.input.receive(.ended(.dropped))
    #expect(lost == [.refusedPaste, .drop(later: false)])
}

/// Provisional text goes before what is pasted or dropped after it, or its loss is told.
@MainActor @Test func aCompositionLeavesOrIsMissed() async throws {
    func composing(_ body: (Fixture) async throws -> Void) async throws -> (String, [Loss]) {
        let f = await Fixture()
        var lost: [Loss] = []
        f.input.lost = { lost.append($0) }
        f.input.send(.marked("ni"))
        try await body(f)
        #expect(f.input.markedText == nil)
        return (await f.sent(), lost)
    }
    #expect(try await composing { $0.input.send(.paste(.menu, "P")) } == ("niP", []))
    #expect(try await composing { try #require($0.input.expectText()).arrive("D") } == ("niD", []))
    #expect(try await composing { $0.input.send(.cancel) } == ("", []))
    #expect(try await composing { $0.input.send(.lostFocus) } == ("", [.typing]))
    #expect(try await composing { $0.input.setLease(nil) } == ("", [.typing]))
    #expect(try await composing { $0.input.receive(.ended(.dropped)) } == ("", [.typing]))
    #expect(try await composing { f in
        _ = f.input.expectText()
        f.input.send(.marked("ni"))
        f.input.send(.lostFocus)
    } == ("ni", [.drop(later: true)]))
}

/// The wheel has nothing that the owner would miss, also when the Shell has it.
@MainActor @Test func aTurnOfTheWheelIsNoLoss() async {
    let f = await Fixture()
    var lost: [Loss] = []
    f.input.lost = { lost.append($0) }
    f.program(e + "[?1000;1006h")
    f.input.scroll(rows: 6)
    #expect(await f.sent() != "")
    f.input.scroll(rows: 6)
    await f.input.drain()
    f.input.setLease(nil)
    #expect(lost.isEmpty)
    #expect(await f.sent() == "")
}

/// Two questions wait, one behind the other, and each has its own answer.
@MainActor @Test func eachQuestionHasItsTurn() async throws {
    let f = await Fixture()
    for _ in 1...2 { f.input.send(.paste(.menu, six)) }
    f.input.send(.key(.enter))
    await f.input.drain()
    let first = try #require(f.input.pending)
    f.input.send(.answer(first, true))
    await f.input.drain()
    let second = try #require(f.input.pending)
    #expect(second != first)
    f.input.send(.answer(first, true))
    #expect(f.input.pending == second)
    f.input.send(.answer(second, true))
    let one = "1\r2\r3\r4\r5\r6"
    #expect(await f.sent() == one + one + "\r")
}

/// The keyboard chooses a part of the provisional text, and Backspace takes that part.
@MainActor @Test func backspaceRespectsTheChoiceInAComposition() async {
    for (selected, rest, caret) in [(NSRange(location: 1, length: 1), "ac", 1), (NSRange(location: 1, length: 0), "bc", 0),
                                    (NSRange(location: 0, length: 0), "abc", 0), (NSRange(location: 9, length: 9), "ab", 2)] {
        let f = await Fixture()
        f.input.send(.marked("abc", selected: selected))
        f.input.send(.key(.backspace))
        #expect(f.input.markedText == rest)
        if rest != "abc" { #expect(f.input.markedSelection == NSRange(location: caret, length: 0)) }
        f.input.send(.unmark)
        #expect(await f.sent() == rest)
    }
    let f = await Fixture()
    f.input.send(.marked("a🇧🇷"))
    #expect(f.input.markedSelection == NSRange(location: 5, length: 0))
    f.input.send(.key(.backspace))
    #expect(f.input.markedText == "a")
    f.input.send(.key(.backspace))
    #expect(f.input.markedText == nil)
}

/// The Machine writes while the finger moves. The first end stays on its text.
@MainActor @Test func theSelectionStaysOnItsTextDuringADrag() async {
    for mode in [SelectionMode.word, .character] {
        let f = await Fixture()
        f.screen.lines = [Row("abcXYZdef"), Row("L2")]
        f.program("x")
        f.input.select(mode, at: Cell(0, 0))
        f.input.extendSelection(to: Cell(1, 0))
        #expect(f.input.selectedText()?.text == (mode == .word ? "abcXYZdef" : "ab"))
        f.screen.lines.append(Row("L3"))
        f.program("x")
        f.input.extendSelection(to: Cell(1, 1))
        #expect(f.input.selectedText()?.text == "abcXYZdef\nL2\nL3")
        f.input.clearSelection()
        f.input.extendSelection(to: Cell(0, 0))
        #expect(f.input.selection == nil)
    }
}

/// Ctrl is for the next key. The provisional text was typed before it, and `dir` must not become Ctrl-D.
@MainActor @Test func ctrlIsNotForTheTextBeforeIt() async throws {
    func composing(_ next: (Fixture) throws -> Void) async throws -> String {
        let f = await Fixture()
        f.input.send(.marked("dir"))
        f.input.toggle(.control)
        #expect(f.input.markedText == nil)
        #expect(f.input.latched == .control)
        try next(f)
        #expect(f.input.latched.isEmpty)
        return await f.sent()
    }
    #expect(try await composing { $0.input.send(.key(.left)) } == "dir" + e + "[1;5D")
    #expect(try await composing { $0.input.send(.text("c")) } == "dir\u{3}")
    #expect(try await composing { $0.input.send(.paste(.extraKey, "P")) } == "dirP")
    #expect(try await composing { try #require($0.input.expectText()).arrive("D") } == "dirD")
    // Ctrl before the composition is for its first letter.
    let f = await Fixture()
    f.input.toggle(.control)
    f.input.send(.marked("c"))
    f.input.toggle(.alt)
    #expect(f.input.markedText == "c")
    f.input.toggle(.alt)
    f.input.send(.unmark)
    #expect(await f.sent() == "\u{3}")
}

/// The provisional text was for the line that had the missing text, as any other key.
@MainActor @Test func aPlaceThatStaysEmptyTakesTheCompositionToo() async throws {
    let f = await Fixture()
    var lost: [Loss] = []
    f.input.lost = { lost.append($0) }
    f.input.send(.text("echo "))
    let place = try #require(f.input.expectText())
    f.input.send(.marked("rm x"))
    place.arrive(nil)
    f.input.send(.key(.enter))
    #expect(await f.sent() == "echo \r")
    #expect(lost == [.drop(later: true)])

    f.input.send(.paste(.menu, six))
    await f.input.drain()
    f.input.send(.marked("rm x"))
    f.input.send(.answer(try #require(f.input.pending), false))
    f.input.send(.key(.enter))
    #expect(await f.sent() == "\r")
    #expect(lost == [.drop(later: true), .refusedPaste])

    // Ctrl for a key of that line is not for the first one of the next.
    let other = try #require(f.input.expectText())
    f.input.toggle(.control)
    other.arrive(nil)
    f.input.send(.text("d"))
    #expect(await f.sent() == "d")
}

/// Dismissing the keyboard keeps Ctrl for the next key unless it belonged to input that was lost.
@MainActor @Test func dismissingTheKeyboardKeepsAnUnusedModifier() async throws {
    let f = await Fixture()
    f.input.toggle(.control)
    f.input.send(.keyboardDismissed)
    #expect(f.input.latched == .control)
    f.input.send(.text("c"))
    #expect(f.input.latched.isEmpty)
    #expect(await f.sent() == "\u{3}")

    f.input.toggle(.control)
    f.input.send(.marked("c"))
    f.input.send(.keyboardDismissed)
    #expect(f.input.markedText == nil)
    #expect(f.input.latched.isEmpty)

    let drop = try #require(f.input.expectText())
    f.input.toggle(.control)
    f.input.send(.keyboardDismissed)
    drop.arrive("late")
    f.input.send(.text("d"))
    #expect(await f.sent() == "d")
}

/// The next key takes Ctrl with it, also when it only moves the selection or erases the provisional text.
@MainActor @Test func aKeyThatStaysHereTakesCtrl() async {
    let f = await Fixture()
    f.input.receive(.output(Array("abc def".utf8)))
    f.input.select(.word, at: Cell(0, 0))
    f.input.toggle(.control)
    f.input.send(.key(.right))
    #expect(f.input.latched.isEmpty)
    f.input.clearSelection()
    for key in [KeyStroke.Key.backspace, .escape] {
        f.input.toggle(.control)
        f.input.send(.marked("c"))
        f.input.send(.key(key))
        #expect(f.input.latched.isEmpty)
    }
    f.input.send(.text("d"))
    #expect(await f.sent() == "d")
}

/// A keyboard may erase the composition by itself. Ctrl was for that letter, and the next one is not Ctrl-D.
@MainActor @Test func aCompositionErasedByTheKeyboardTakesCtrl() async {
    let f = await Fixture()
    for erased in [InputEvent.marked(""), .text("")] {
        f.input.toggle(.control)
        f.input.send(erased)
        #expect(f.input.latched == .control, "There was no composition")
        f.input.send(.marked("n"))
        f.input.send(erased)
        #expect(f.input.latched.isEmpty)
    }
    f.input.send(.text("d"))
    #expect(await f.sent() == "d")
}

/// The wheel was for the pager. At the prompt that comes after it, an arrow and an Enter would run an old command.
@MainActor @Test func theWheelOfAProgramThatEndedGoesNowhere() async throws {
    let f = await Fixture()
    f.screen.alternate = true
    f.program(e + "[?1049h")
    #expect(!f.input.scrollsLocally)
    let place = try #require(f.input.expectText())
    f.input.scroll(rows: 3)
    f.input.send(.key(.enter))
    f.screen.alternate = false
    f.program(e + "[?1049l")
    place.arrive("X")
    #expect(await f.sent() == "X\r")
}

/// Both Enter keys finish a selection.
@MainActor @Test func theEnterOfTheKeypadFinishesASelection() async {
    let f = await Fixture()
    f.input.receive(.output(Array("abc def".utf8)))
    for key in [KeyStroke.Key.enter, .pad(.enter)] {
        f.input.select(.word, at: Cell(0, 0))
        #expect(f.input.selectionTakes(key))
        f.input.send(.key(key))
        #expect(f.input.selection?.finished == true)
        f.input.clearSelection()
        #expect(!f.input.selectionTakes(key))
    }
    #expect(await f.sent() == "")
}

/// The Shell may already have the turn of the wheel, behind a write with no room. It goes with its program too.
@MainActor @Test func theWheelInTheShellGoesWithItsProgram() async {
    let f = await Fixture()
    f.screen.alternate = true
    f.program(e + "[?1049h")
    f.input.send(.text(":q"))
    f.input.send(.key(.enter))
    f.input.scroll(rows: 3)
    await f.input.drain()
    f.screen.alternate = false
    f.program(e + "[?1049l")
    f.input.send(.key(.enter))
    #expect(await f.sent() == ":q\r\r")
}

/// Another program that takes the wheel is not the one it was for, nor is the same one with other reports.
@MainActor @Test func theWheelIsNotForTheNextProgram() async {
    let mouse = e + "[?1049h" + e + "[?1000h" + e + "[?1006h"
    for (first, next) in [(mouse, e + "[?1006l" + e + "[?1000l" + e + "[?1049l$ less\r\n" + e + "[?1049h"),
                          (mouse, e + "[?1000l"), (mouse, e + "[?1006l"), (e + "[?1049h", e + "[?1000h"),
                          (e + "[?1049h", e + "[?1049l$ vim\r\n" + e + "[?1049h"), (e + "[?1049h", e + "c" + e + "[?1049h"), (mouse, e + "c")] {
        for inShell in [false, true] {
            let f = await Fixture()
            f.screen.alternate = true
            f.program(first)
            let place = inShell ? nil : f.input.expectText()
            f.input.scroll(rows: 6)
            if inShell { await f.input.drain() }
            f.program(next)
            place?.arrive("X")
            #expect(await f.sent() == (inShell ? "" : "X"), "\(next.debugDescription)")
            // What is turned now is for the program that is there.
            f.input.scroll(rows: 3)
            #expect(await f.sent() != "")
        }
    }
}
