@testable import Editor
import Foundation
import Testing
@testable import Drafts

/// Several copies of one file, one for each index key.
func disputed(_ lab: Lab, _ texts: [String]) async throws -> TextEditor {
    for (index, text) in texts.enumerated() {
        if index > 0 { lab.disk.rotateIndex(to: UInt64(index + 1), key: UInt8(8 - index)) }
        let open = try await lab.store.load(lab.scope, path: path)
        try await lab.store.store(Edit(text: text, crlf: false, finalNewline: true, base: version("original\n"),
                                       revision: 3), generation: open.generation)
    }
    lab.disk.restoreIndexes()
    let editor = try await lab.open()
    try #require(await editor.state.copies.count == texts.count)
    return editor
}

func copy(_ text: String, in editor: TextEditor) async throws -> DraftCopyRef {
    try #require(await editor.state.copies.first { $0.edit.text == text }).reference
}

/// Text over a Machine that someone else changed.
func conflicted(_ lab: Lab) async throws -> TextEditor {
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    await editor.retryDraft()
    try #require(await editor.state.prompt == .conflict)
    return editor
}

/// Whether the request to leave was answered while the Machine still was not.
private func answered(_ editor: TextEditor) async -> Bool {
    let leaving = Task { await editor.requestClose() }
    for _ in 0..<300 {
        let state = await editor.state
        if state.closed || state.prompt == .leave { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    leaving.cancel()
    return false
}

// MARK: ED1 and ED2

@Test func conflictSaysWhyNeitherActionWorks() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.type("sent and more")
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    await editor.retryDraft()
    let state = await editor.state
    #expect(state.prompt == .conflict)
    #expect(state.conflictActions == .init(reload: .unconfirmedSave, overwrite: .unconfirmedSave))
    #expect(state.canVerify)
    await editor.reload()
    await editor.resolveConflict()
    #expect(await editor.state.text == "sent and more")
    #expect(await editor.state.prompt == .conflict)
    #expect(await lab.machine.saves.count == 1)
    let ref = try #require(state.pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .rejected))
    await editor.retryDraft()
    #expect(await editor.state.conflictActions == .init(reload: nil, overwrite: nil))
}

@Test func conflictNamesTheOtherPath() async throws {
    let lab = try await Lab()
    let first = try await lab.open(alias, target: path)
    await first.type("sent")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    let editor = try await conflicted(lab)
    #expect(await editor.state.conflictActions
            == .init(reload: .unconfirmedSaveElsewhere(alias), overwrite: .unconfirmedSaveElsewhere(alias)))
}

@Test func onlyReloadWorksWithoutACopy() async throws {
    let lab = try await Lab()
    let editor = try await conflicted(lab)
    #expect(await editor.state.conflictActions == .init(reload: nil, overwrite: nil))
    lab.disk.fail.withLock { $0 = true }
    await editor.type("mine again")
    await editor.inactive()
    #expect(await editor.state.conflictActions == .init(reload: nil, overwrite: .draft(.storage)))
    await editor.resolveConflict()
    #expect(await lab.machine.saves.isEmpty)
    lab.disk.fail.withLock { $0 = false }
    await editor.reload()
    #expect(await editor.state.text == "third")
    #expect(await editor.state.conflictActions == nil)
}

@Test func undoingAnswersTheConflict() async throws {
    let lab = try await Lab()
    let editor = try await conflicted(lab)
    await editor.type("third")
    #expect(await editor.state.prompt == nil)
    #expect(await editor.state.conflictActions == nil)
}

// MARK: ED3

@Test func choiceTellsFourResultsApart() async throws {
    enum Failure: CaseIterable { case write, first, second, reading, blindWrite }
    for stored in [true, false] {
        for failure in Failure.allCases {
            let lab = try await Lab()
            let texts = stored ? ["a", "b", "c", "d"] : ["a", "b", "c"]
            let editor = try await disputed(lab, texts)
            await editor.type("memory")
            let before = lab.disk.snapshot()
            switch failure {
            case .write: lab.disk.fail.withLock { $0 = true }
            case .first: lab.disk.deletesLeft.withLock { $0 = 0 }
            case .second: lab.disk.deletesLeft.withLock { $0 = 1 }
            case .reading: lab.disk.failReadAtCount.withLock { $0 = 1 }
            case .blindWrite:
                lab.disk.failAfterWrite.withLock { $0 = true }
                lab.disk.failReadAtCount.withLock { $0 = 4 }
            }
            await editor.answer(stored ? .stored(try await copy("b", in: editor)) : .memory)
            let state = await editor.state
            let expected: EditorState.ChoiceOutcome = switch failure {
            case .write: .nothingStored
            case .first: .stored(remaining: 3)
            case .second: .stored(remaining: 2)
            case .reading: .storedUnchecked
            case .blindWrite: .unknown
            }
            #expect(state.choiceOutcome == expected)
            #expect(state.draftError != nil && !state.canSave)
            #expect((lab.disk.snapshot() == before) == (failure == .write))
            let decided = failure != .write && failure != .blindWrite
            #expect(state.text == (decided && stored ? "b" : "memory"))
            #expect(state.durable == (failure == .first || failure == .second))
            #expect((state.chosen != nil) == (failure == .first || failure == .second))
            // Everything works again. The person can always finish.
            lab.disk.fail.withLock { $0 = false }
            lab.disk.failAfterWrite.withLock { $0 = false }
            lab.disk.deletesLeft.withLock { $0 = nil }
            lab.disk.failReadAtCount.withLock { $0 = nil }
            lab.disk.failRead.withLock { $0 = false }
            if state.copies.isEmpty { await editor.retryDraft() }
            if await !editor.state.copies.isEmpty { await editor.answer(.memory) }
            #expect(await editor.state.choiceOutcome == nil)
            let end = await editor.state
            #expect(end.durable && end.canSave)
            #expect(lab.disk.snapshot().count == 1)
        }
    }
}

@Test func failedReadingAfterLeftoversKeepsTheDecision() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b", "c"])
    lab.disk.deletesLeft.withLock { $0 = 0 }
    await editor.answer(.stored(try await copy("b", in: editor)))
    lab.disk.failRead.withLock { $0 = true }
    await editor.retryDraft()
    #expect(await editor.state.choiceOutcome == .storedUnchecked)
    #expect(await editor.state.copies.isEmpty)
    lab.disk.failRead.withLock { $0 = false }
    await editor.retryDraft()
    #expect(await editor.state.choiceOutcome == .stored(remaining: 2))
    #expect(await editor.state.chosen != nil)
}

// MARK: ED4 and the numbers of ED9

@Test func deletingLeftoversUsesFreshReferences() async throws {
    for arrives in [false, true] {
        let lab = try await Lab()
        let editor = try await disputed(lab, ["a", "b", "c"])
        lab.disk.deletesLeft.withLock { $0 = 0 }
        await editor.answer(.stored(try await copy("b", in: editor)))
        lab.disk.deletesLeft.withLock { $0 = nil }
        #expect(await editor.state.chosen == (try await copy("b", in: editor)))
        #expect(await editor.state.loss(choosing: .memory) == .init(copies: 2, editorText: false))
        // Nothing is deleted before the person confirms.
        #expect(lab.disk.snapshot().count == 3)
        if arrives {
            lab.disk.rotateIndex(to: 5, key: 4)
            let open = try await lab.store.load(lab.scope, path: path)
            try await lab.store.store(Edit(text: "late", crlf: false, finalNewline: true,
                base: version("original\n"), revision: 1), generation: open.generation)
            lab.disk.restoreIndexes()
        }
        let before = lab.disk.snapshot()
        await editor.answer(.memory)
        if arrives {
            #expect(await editor.state.choice == .changed)
            #expect(await editor.state.choiceOutcome == .nothingStored)
            #expect(await editor.state.copies.count == 4)
            #expect(await editor.state.chosen == nil)
            #expect(lab.disk.snapshot() == before)
        } else {
            #expect(await editor.state.durable)
            #expect(try await lab.draft()?.edit.text == "b")
            #expect(lab.disk.snapshot().count == 1)
        }
    }
}

@Test func newCopyIsNeverPartOfAnOldDecision() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b"])
    lab.disk.deletesLeft.withLock { $0 = 0 }
    await editor.answer(.stored(try await copy("b", in: editor)))
    await editor.retryDraft()
    #expect(await editor.state.choiceOutcome == .stored(remaining: 1))
    lab.disk.rotateIndex(to: 5, key: 4)
    let open = try await lab.store.load(lab.scope, path: path)
    try await lab.store.store(Edit(text: "late", crlf: false, finalNewline: true, base: version("original\n"),
                                   revision: 1), generation: open.generation)
    lab.disk.restoreIndexes()
    await editor.retryDraft()
    let state = await editor.state
    #expect(state.copies.count == 3 && state.choice == .required)
    #expect(state.chosen == nil && state.choiceOutcome == nil)
}

@Test func typingAfterLeftoversAsksAgain() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b"])
    lab.disk.deletesLeft.withLock { $0 = 0 }
    await editor.answer(.stored(try await copy("a", in: editor)))
    await editor.type("a and more")
    let state = await editor.state
    #expect(state.chosen == nil && state.choiceOutcome == nil && state.choice == .required)
    #expect(!state.durable && !state.canSave)
    let other = try await copy("b", in: editor)
    #expect(state.loss(choosing: .stored(other)) == .init(copies: 1, editorText: true))
}

@Test func lossCountsWhatIsErased() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b", "c"])
    let first = try await copy("a", in: editor)
    #expect(await editor.state.loss(choosing: .stored(first)) == .init(copies: 2, editorText: false))
    await editor.type("memory")
    #expect(await editor.state.loss(choosing: .stored(first)) == .init(copies: 2, editorText: true))
    #expect(await editor.state.loss(choosing: .memory) == .init(copies: 3, editorText: false))
    await editor.type("b")
    #expect(await editor.state.loss(choosing: .stored(first)) == .init(copies: 2, editorText: false))
}

// MARK: ED5 and ED6

@Test func closingInterruptsTheFirstReading() async throws {
    for again in [false, true] {
        let lab = try await Lab()
        let gate = Gate()
        guard case .opened(let editor) = lab.visit.begin(path: path, destination: path, listedSize: nil,
                                                               scene: UUID()) else { throw DraftError.stale }
        if again {
            await lab.machine.reading(Data(), error: .dropped)
            await editor.load()
            try #require(await editor.state.canReadAgain)
        }
        await lab.machine.reading(Data("late\n".utf8), tag: 5, gate: gate)
        let opening = Task { if again { await editor.retryRead() } else { await editor.load() } }
        await gate.wait()
        #expect(await editor.state.reading)
        #expect(await answered(editor))
        #expect(await editor.state.closed)
        await lab.machine.reading(Data("fresh\n".utf8), tag: 6)
        let next = try await lab.open()
        await next.type("typed")
        await next.inactive()
        let before = lab.disk.snapshot()
        await gate.resume()
        await opening.value
        try await Task.sleep(for: .milliseconds(20))
        let gone = await editor.state
        #expect(gone.text == nil && gone.closed)
        #expect(await next.state.text == "typed")
        #expect(lab.disk.snapshot() == before)
    }
}

@Test func closingInterruptsVerification() async throws {
    for safe in [true, false] {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("sent")
        await lab.machine.saving(.unknown)
        await editor.save()
        let gate = Gate()
        await lab.machine.hold(gate)
        let checking = Task { await editor.retryDraft() }
        await gate.wait()
        if !safe {
            lab.disk.fail.withLock { $0 = true }
            await editor.type("not kept")
        }
        #expect(await answered(editor))
        #expect(await editor.state.closed == safe)
        #expect(await editor.state.prompt == (safe ? nil : .leave))
        #expect(await editor.state.text == (safe ? nil : "not kept"))
        await gate.resume()
        await checking.value
        lab.disk.fail.withLock { $0 = false }
        #expect(try await lab.visit.inventory().pending.count == 1)
        #expect(try await lab.draft()?.edit.text == "sent")
    }
}

@Test func closingInterruptsReload() async throws {
    for cancel in [false, true] {
        let lab = try await Lab()
        let editor = try await conflicted(lab)
        await editor.inactive()
        let before = lab.disk.snapshot()
        let gate = Gate()
        await lab.machine.hold(gate)
        let reloading = Task { await editor.reload() }
        await gate.wait()
        #expect(await editor.state.canCancelReading)
        if cancel { await editor.cancelReading() } else { #expect(await answered(editor)) }
        if cancel { await reloading.value }
        #expect(await editor.state.prompt == (cancel ? nil : .leave))
        await gate.resume()
        await reloading.value
        try await Task.sleep(for: .milliseconds(20))
        #expect(await editor.state.text == "mine")
        #expect(await editor.state.status == .changed)
        #expect(lab.disk.snapshot() == before)
    }
}

extension DelayedDiskTests {
    @Test func closingWaitsForTheLocalExchange() async throws {
        let lab = try await Lab()
        let editor = try await conflicted(lab)
        await editor.inactive()
        let inside = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        lab.disk.onRead.withLock { hook in
            hook = {
                inside.continuation.yield()
                if release.wait(timeout: .now() + 5) != .success { Issue.record("Exchange did not resume") }
            }
        }
        let reloading = Task { await editor.reload() }
        for await _ in inside.stream { break }
        let leaving = Task { await editor.requestClose() }
        try await Task.sleep(for: .milliseconds(20))
        #expect(await !editor.state.closed)
        #expect(await editor.state.prompt == nil)
        release.signal()
        await reloading.value
        await leaving.value
        // The text was given up by the reload, and nothing else is at stake.
        #expect(await editor.state.closed)
        #expect(lab.disk.snapshot().isEmpty)
    }
}

// MARK: ED7 and ED8

@Test func untouchedCopiesCloseWithoutQuestion() async throws {
    for texts in [["a", "b"], ["a", "b", "c"]] {
        let lab = try await Lab()
        let editor = try await disputed(lab, texts)
        // The same words as a stored copy are not at risk either.
        if texts.count == 3 { await editor.type("b") }
        let before = lab.disk.snapshot()
        await editor.requestClose()
        #expect(await editor.state.closed)
        #expect(lab.disk.snapshot() == before)
        let next = try await lab.open()
        #expect(Set(await next.state.copies.map(\.edit.text)) == Set(texts))
    }
}

@Test func textBesideCopiesAsksBeforeLeaving() async throws {
    for deferred in [false, true] {
        let lab = try await Lab()
        let editor = try await disputed(lab, ["a", "b"])
        await editor.type("memory")
        if deferred { await editor.deferChoice() }
        let before = lab.disk.snapshot()
        await editor.requestClose()
        #expect(await editor.state.prompt == .leave)
        #expect(await editor.state.leavingKeepsCopies)
        await editor.discardAndClose()
        #expect(await editor.state.closed)
        #expect(await editor.state.remainder == .stored)
        #expect(lab.disk.snapshot() == before)
        let next = try await lab.open()
        #expect(await next.state.copies.count == 2)
    }
}

@Test func leavingKeepsAStoredChoice() async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b"])
    lab.disk.failReadAtCount.withLock { $0 = 1 }
    await editor.answer(.stored(try await copy("b", in: editor)))
    try #require(await editor.state.choiceOutcome == .storedUnchecked)
    lab.disk.failReadAtCount.withLock { $0 = nil }
    lab.disk.failRead.withLock { $0 = false }
    await editor.type("b and more")
    await editor.requestClose()
    #expect(await editor.state.prompt == .leave)
    // This gives up the new words, never the copy the person chose.
    await editor.discardAndClose()
    #expect(await editor.state.closed)
    #expect(try await lab.draft()?.edit.text == "b")
}

// MARK: ED10 and ED11

private struct Ending: Equatable {
    let text: String?
    let base: Version?
    let pending: Bool
    let continues: Bool
    let conflict: Bool
    let canSave: Bool
}

/// A save without an answer, a later edit, the choice of the memory with some
/// failed deletions, and then the verification.
private func chooseAfterFailures(_ failures: Int, independent: Bool, third: Bool) async throws -> [Ending] {
    let lab = try await Lab()
    if !independent {
        try await lab.seed("old")
        lab.disk.rotateIndex(to: 2, key: 7)
    }
    var editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    if independent {
        await editor.endVisit()
        lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
        editor = try await lab.open()
        await editor.type("sent, then edited")
        lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    } else {
        await editor.type("sent, then edited")
        lab.disk.restoreIndexes()
    }
    await lab.machine.reading(third ? Data("third\n".utf8) : Data("sent\n".utf8), tag: third ? 7 : 2)
    await editor.retryDraft()
    try #require(await editor.state.copies.count == (independent ? 1 : 2))
    lab.disk.refuseDelete.withLock { $0 = true }
    for _ in 0..<failures {
        await editor.answer(.memory)
        #expect(await editor.state.choiceOutcome == .stored(remaining: 1))
        #expect(await editor.state.prompt != .conflict)
    }
    lab.disk.refuseDelete.withLock { $0 = false }
    await editor.answer(.memory)
    func ending() async throws -> Ending {
        let state = await editor.state
        let draft = try await lab.draft()
        return Ending(text: draft?.edit.text, base: draft?.edit.base, pending: state.pending.count == 1,
                      continues: draft?.pending?.continuesPublication == true,
                      conflict: state.prompt == .conflict, canSave: state.canSave)
    }
    #expect(lab.disk.snapshot().count == 1)
    var result = [try await ending()]
    await editor.retryDraft()
    result.append(try await ending())
    let ref = try #require(await editor.state.pending.first)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(version("sent\n", 2))))
    await editor.retryDraft()
    result.append(try await ending())
    return result
}

@Test func repeatedChoiceNeverConflictsWithItsOwnUpload() async throws {
    let expected = try await chooseAfterFailures(0, independent: false, third: false)
    #expect(expected.map(\.conflict) == [false, false, false])
    #expect(expected.map(\.pending) == [true, true, false])
    #expect(expected.last?.base == version("sent\n", 2))
    #expect(expected.last?.canSave == true)
    for failures in [1, 3] {
        #expect(try await chooseAfterFailures(failures, independent: false, third: false) == expected)
    }
}

@Test func realConflictSurvivesRepeatedChoice() async throws {
    for (independent, third) in [(true, false), (false, true), (true, true)] {
        let expected = try await chooseAfterFailures(0, independent: independent, third: third)
        #expect(expected.last?.conflict == true)
        for failures in [1, 3] {
            #expect(try await chooseAfterFailures(failures, independent: independent, third: third) == expected)
        }
    }
}

@Test func unknownChoiceKeepsItsOrigin() async throws {
    let lab = try await Lab()
    try await lab.seed("old")
    lab.disk.rotateIndex(to: 2, key: 7)
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.type("sent, then edited")
    lab.disk.restoreIndexes()
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await editor.retryDraft()
    try #require(await editor.state.copies.count == 2)
    lab.disk.deletesLeft.withLock { $0 = 0 }
    lab.disk.failReadAtCount.withLock { $0 = 2 }
    await editor.answer(.memory)
    #expect(await editor.state.choiceOutcome == .unknown)
    lab.disk.deletesLeft.withLock { $0 = nil }
    lab.disk.failReadAtCount.withLock { $0 = nil }
    lab.disk.failRead.withLock { $0 = false }
    await editor.retryDraft()
    await editor.answer(.memory)
    let ref = try #require(await editor.state.pending.first)
    #expect(try await lab.draft()?.pending?.continuesPublication == true)
    try await lab.store.finishSave(ref, evidence: SaveEvidence(attempt: ref, result: .published(version("sent\n", 2))))
    await editor.retryDraft()
    #expect(await editor.state.prompt == nil)
    #expect(await editor.state.canSave)
}

// MARK: Notes 6 and 7 of the previous review

@Test func leavingSaysWhatStayed() async throws {
    enum Case: CaseIterable { case nothing, refused, blind }
    for item in Case.allCases {
        let lab = try await Lab()
        let editor = try await lab.open()
        await editor.type("mine")
        await editor.inactive()
        if item == .refused { lab.disk.refuseDelete.withLock { $0 = true } }
        if item == .blind { lab.disk.failRead.withLock { $0 = true } }
        await editor.requestClose()
        #expect(await editor.state.remainder == nil)
        await editor.discardAndClose()
        let state = await editor.state
        #expect(state.closed)
        #expect((state.remainder == EditorState.Remainder.none) == (item == .nothing))
        if item == .refused { #expect(state.remainder == .stored) }
        if item == .blind { #expect([.stored, .unknown].contains(state.remainder)) }
        #expect(lab.disk.snapshot().isEmpty == (item == .nothing))
    }
}

@Test func identicalUnseenCopyNeedsNoChoice() async throws {
    let lab = try await Lab()
    try await lab.seed("mine")
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    let editor = try await conflicted(lab)
    try #require(await editor.state.copies.isEmpty)
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    try await editor.inspect()
    await editor.reload()
    #expect(await editor.state.text == "third")
    #expect(await editor.state.copies.isEmpty)
    #expect(await editor.state.reloadError == nil)
    #expect(lab.disk.snapshot().isEmpty)
}
