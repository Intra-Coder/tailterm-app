import Editor
import Foundation
import Testing
@testable import Drafts

// Sequences found by the independent check of the fourth round.

/// The only copy is the one the send will take, and the words on screen were
/// typed after it left. The question may not promise that they stay.
@Test(.timeLimit(.minutes(1)), arguments: ["write refused", "content key away", "index key away"])
func leavingDoesNotCountTheCopyTheSendWillTake(_ fault: String) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(gate: gate)
    let saving = Task {
        await editor.save()
        await gate.returned()
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    // Untouched since the send, the copy counts.
    await editor.requestClose()
    #expect(await editor.state.question?.loss.editorText == false)
    await editor.dismiss()
    await editor.type("mine, longer")
    await editor.type("mine")
    switch fault {
    case "write refused": lab.disk.fail.withLock { $0 = true }
    case "content key away": lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    default: lab.disk.rotateIndex(to: 2, key: 7)
    }
    await editor.requestClose()
    #expect(await editor.state.question?.loss.editorText == true)
    #expect(await !editor.state.durable)
    // With the fault over, the later words get a copy of their own.
    lab.disk.fail.withLock { $0 = false }
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    lab.disk.restoreIndexes()
    await editor.dismiss()
    await editor.requestClose()
    let question = try #require(await editor.state.question)
    #expect(!question.loss.editorText)
    #expect(await editor.discardAndClose(question) == .accepted)
    await gate.resume()
    await saving.value
    #expect(try await lab.draft()?.edit.text == "mine")
}

/// The same with a send of an earlier visit, which someone else may finish.
@Test func leavingDoesNotCountTheCopyOfAnEarlierSend() async throws {
    let lab = try await Lab()
    let first = try await lab.open()
    await first.type("mine")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    let editor = try await lab.open()
    try #require(await editor.state.text == "mine")
    await editor.requestClose()
    #expect(await editor.state.question?.loss.editorText == false)
    await editor.dismiss()
    await editor.type("mine, longer")
    await editor.type("mine")
    lab.disk.fail.withLock { $0 = true }
    await editor.requestClose()
    #expect(await editor.state.question?.loss.editorText == true)
}

/// The same promise while an older send disputes the copies.
@Test func disputeDoesNotCountTheCopyTheCheckWillTake() async throws {
    let lab = try await Lab()
    try await lab.seed("theirs")
    lab.disk.rotateIndex(to: 2, key: 7)
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(.unknown)
    await editor.save()
    lab.disk.restoreIndexes()
    await editor.retryDraft()
    try #require(await editor.state.copies.count == 2)
    await editor.requestClose()
    try #require(await editor.state.closed == true)

    let again = try await lab.open()
    try #require(await again.state.copies.contains { $0.pending?.publishing == true })
    await again.type("mine")
    let state = await again.state
    #expect(state.leavingLosesText)
    // Choosing that same copy puts the same words on screen.
    let sent = try #require(state.copies.first { $0.pending != nil })
    #expect(state.loss(choosing: .stored(sent.reference)).editorText == false)
}

/// The send of a closed editor ends, and the device never showed it to this one.
@Test(.timeLimit(.minutes(1)), arguments: [false, true]) func undoneTextWaitsForASendItCouldNotSee(_ hidden: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(gate: gate)
    let saving = Task {
        await first.save()
        await gate.returned()
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    await first.endVisit()
    if hidden { lab.disk.keys.withLock { $0.content[1] = .unavailableNow } }
    let second = try await lab.open(alias, target: path)
    await second.type("other")
    await second.type("original")
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await gate.resume()
    await saving.value
    await lab.machine.reading(Data("third\n".utf8), tag: 7)
    await second.retryDraft()
    #expect(await second.state.text == "original")
    #expect(await second.state.prompt == .conflict)
}

/// The send of a closed editor is still on its way, and this one can no longer
/// see it. The words may leave the Machine at any moment, so a copy stays.
@Test(.timeLimit(.minutes(1)), arguments: ["content key", "index key", "never seen"])
func undoneTextOutlivesAHiddenSendStillOnItsWay(_ hidden: String) async throws {
    let lab = try await Lab(), gate = Gate()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(gate: gate)
    let saving = Task {
        await first.save()
        await gate.returned()
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    await first.endVisit()
    func hide() {
        if hidden == "index key" { return lab.disk.rotateIndex(to: 2, key: 7) }
        lab.disk.keys.withLock {
            $0.content[1] = .unavailableNow
            $0.content[2] = .available(Data(repeating: 10, count: 32))
            $0.activeContent = 2
        }
    }
    if hidden == "never seen" { hide() }
    let second = try await lab.open(alias, target: path)
    if hidden != "never seen" {
        try #require(await second.state.pending.count == 1)
        hide()
    }
    await second.retryDraft()
    try #require(await second.state.pending.isEmpty)
    await second.type("other")
    await second.type("original")
    // Another reading of the old file proves nothing either.
    await second.retryDraft()
    await second.requestClose()
    #expect(await second.state.closed)
    #expect(try await lab.draft(alias)?.edit.text == "original")
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    lab.disk.restoreIndexes()
    await gate.resume()
    await saving.value
    #expect(await lab.machine.text == "sent")
}

/// The send ends during a reading that was asked before it. That answer may not
/// take back the news.
@Test(.timeLimit(.minutes(1)), arguments: [false, true]) func newsOfASendOutlivesAnOlderReading(untouched: Bool) async throws {
    let lab = try await Lab(), sending = Gate(), answering = Gate()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(gate: sending)
    let saving = Task {
        await first.save()
        await sending.returned()
    }
    await sending.wait()
    try #require(await lab.machine.saves.count == 1)
    await first.endVisit()
    lab.disk.keys.withLock {
        $0.content[1] = .unavailableNow
        $0.content[2] = .available(Data(repeating: 10, count: 32))
        $0.activeContent = 2
    }
    let second = try await lab.open(alias, target: path)
    if !untouched {
        await second.type("other")
        await second.type("original")
    }
    await lab.machine.holdAnswer(answering)
    let checking = Task {
        await second.retryDraft()
        await answering.returned()
    }
    await answering.wait()
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await sending.resume()
    await saving.value
    await answering.resume()
    await checking.value
    await second.retryDraft()
    #expect(await second.state.text == (untouched ? "sent" : "original"))
    #expect(await second.state.prompt == (untouched ? nil : .conflict))
    #expect(try await lab.draft(alias)?.edit.text == (untouched ? nil : "original"))
    guard untouched else { return }
    // The send is over. Taking a word back is giving it up again.
    await second.type("again")
    await second.type("sent")
    await second.requestClose()
    #expect(await second.state.closed)
    #expect(try await lab.draft(alias) == nil)
}

/// The same when only the device tells that someone finished the send.
@Test(.timeLimit(.minutes(1))) func newsFromTheDeviceOutlivesAnOlderReading() async throws {
    let lab = try await Lab(), answering = Gate()
    let first = try await lab.open(alias, target: path)
    await first.type("mine")
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    let editor = try await lab.open()
    let attempt = try #require(await editor.state.pending.first)
    await editor.type("later")
    await editor.type("original")
    await lab.machine.holdAnswer(answering)
    let checking = Task {
        await editor.retryDraft()
        await answering.returned()
    }
    await answering.wait()
    try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .published(
        Version(size: 5, seconds: 2, sha256: attempt.sentHash))))
    await editor.inactive()
    await lab.machine.reading(Data("mine\n".utf8), tag: 2)
    await answering.resume()
    await checking.value
    await editor.retryDraft()
    #expect(await editor.state.text == "original")
    #expect(await editor.state.prompt == .conflict)
}

/// Typed while a reading was asked, and the reading brought nothing.
@Test(.timeLimit(.minutes(1)), arguments: ["cancelled", "dropped", "closed", "ended", "flushed"])
func undoneDuringAReadingThatBringsNothingKeepsACopy(_ end: String) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await lab.machine.reading(Data("third\n".utf8), tag: 3, error: end == "dropped" ? .dropped : nil, gate: gate)
    let checking = Task {
        await editor.retryDraft()
        await gate.returned()
    }
    await gate.wait()
    await editor.type("other")
    await editor.type("original")
    switch end {
    case "cancelled": await editor.cancelReading()
    case "closed": await editor.requestClose()
    case "ended": await editor.endVisit()
    case "flushed":
        await editor.inactive()
        await editor.endVisit()
    default: break
    }
    await gate.resume()
    await checking.value
    await lab.machine.finishedReading()
    #expect(try await lab.draft()?.edit.text == "original")
    guard ["cancelled", "dropped"].contains(end) else {
        #expect(await editor.state.closed)
        return
    }
    await lab.machine.dropping(false)
    await editor.retryDraft()
    #expect(await editor.state.text == "original")
    #expect(await editor.state.prompt == .conflict)
}

/// A check found the device locked. Once it is not, the copy counts again.
@Test func copyCountsAgainAfterALockedCheck() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await lab.machine.saving(.unknown)
    await editor.type("mine")
    await editor.save()
    lab.disk.locked.withLock { $0 = true }
    await editor.retryDraft()
    await editor.inactive()
    #expect(await editor.state.draftError == .unavailableNow)
    lab.disk.locked.withLock { $0 = false }
    await editor.inactive()
    let state = await editor.state
    #expect(state.durable && !state.leavingLosesText && state.draftError == nil)
    #expect(state.needsDraftRetry && !state.canSave)
    await editor.endVisit()
    #expect(await editor.state.closed)
    #expect(try await lab.draft()?.edit.text == "mine")
}

/// The send ended while the device could not be read. Later words continue it.
@Test func consumedCopyFoundAfterALockGivesItsBase() async throws {
    let lab = try await Lab()
    await lab.machine.compareActualBytes()
    let editor = try await lab.open()
    await lab.machine.landing(true)
    await lab.machine.saving(.unknown)
    await editor.type("mine")
    await editor.save()
    let attempt = try #require(await editor.state.pending.first)
    lab.disk.locked.withLock { $0 = true }
    await editor.retryDraft()
    await editor.type("mine, later")
    lab.disk.locked.withLock { $0 = false }
    try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: lab.machine.outcome(of: attempt)))
    await editor.inactive()
    #expect(try await lab.draft()?.edit.text == "mine, later")
    await editor.endVisit()
    try #require(await editor.state.closed)
    let again = try await lab.open()
    #expect(await again.state.text == "mine, later")
    await lab.machine.saving()
    await again.save()
    let state = await again.state
    #expect(state.prompt == nil && state.status == .saved)
}

/// The key goes away between the offer and the answer. Nothing can be sent, and
/// the question comes back with the reason.
@Test func anActionThatCouldNotSendAsksAgain() async throws {
    func hideKey(_ lab: Lab) {
        lab.disk.keys.withLock {
            $0.content[1] = .unavailableNow
            $0.content[2] = .available(Data(repeating: 10, count: 32))
            $0.activeContent = 2
        }
    }
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    await lab.machine.reading(Data("third\n".utf8), tag: 3)
    await editor.retryDraft()
    let conflict = try #require(await editor.state.question)
    try #require(await editor.state.conflictActions?.overwrite == nil)
    hideKey(lab)
    #expect(await editor.resolveConflict(conflict) == .accepted)
    #expect(await lab.machine.saves.isEmpty)
    #expect(await editor.state.prompt == .conflict)
    #expect(await editor.state.conflictActions?.overwrite == .unreadableCopies)

    let next = try await Lab()
    let closing = try await next.open()
    await closing.type("mine")
    await closing.inactive()
    await closing.requestClose()
    let leave = try #require(await closing.state.question)
    hideKey(next)
    #expect(await closing.saveAndClose(leave) == .accepted)
    #expect(await next.machine.saves.isEmpty)
    let state = await closing.state
    #expect(!state.closed && state.prompt == .leave && !state.canSaveAndClose)
}

/// What the screen reads to explain a Save and close that could not send.
@Test(arguments: ["pending", "unreadable", "draftError"])
func refusedSaveAndCloseSaysWhy(_ reason: String) async throws {
    let lab = try await Lab()
    if reason == "pending" {
        let first = try await lab.open(alias, target: path)
        await first.type("theirs")
        await lab.machine.saving(.unknown)
        await first.save()
        await first.endVisit()
        lab.disk.rotateIndex(to: 2, key: 7)
    }
    let sent = await lab.machine.saves.count
    let editor = try await lab.open()
    await editor.type("mine")
    if reason != "draftError" { await editor.inactive() }
    await editor.requestClose()
    let question = try #require(await editor.state.question)
    try #require(await editor.state.canSaveAndClose)
    switch reason {
    case "pending": lab.disk.restoreIndexes()
    case "unreadable":
        lab.disk.keys.withLock {
            $0.content[1] = .unavailableNow
            $0.content[2] = .available(Data(repeating: 10, count: 32))
            $0.activeContent = 2
        }
    default: lab.disk.fail.withLock { $0 = true }
    }
    #expect(await editor.saveAndClose(question) == .accepted)
    #expect(await lab.machine.saves.count == sent)
    let state = await editor.state
    #expect(!state.closed && state.dirty && state.prompt == .leave && !state.canSaveAndClose)
    #expect(state.pending.contains { $0.original == alias } == (reason == "pending"))
    #expect(state.unreadable.isEmpty == (reason != "unreadable"))
    #expect((state.draftError == .storage) == (reason == "draftError"))
    #expect(state.question?.loss.editorText == (reason != "pending"))
    #expect(state.question?.keepsCopies == (reason == "pending"))
}

/// The visit no longer belongs to this Machine, and the answer says so.
@Test func changedIdentityIsAChange() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    await lab.machine.reading(Data("third\n".utf8), tag: 3)
    await editor.retryDraft()
    let question = try #require(await editor.state.question)
    #expect(await question.change(in: editor.state) == nil)
    lab.visit.identityChanged()
    #expect(await editor.reload(question) == .changed)
    #expect(await question.change(in: editor.state) == .other)
}

/// Copies that changed are said first, whatever else changed.
@Test func changedCopiesComeBeforeTheIdentity() async throws {
    let lab = try await Lab()
    try await lab.seed("first")
    lab.disk.rotateIndex(to: 2, key: 7)
    try await lab.seed("second")
    lab.disk.restoreIndexes()
    let editor = try await lab.open()
    let question = try #require(await editor.state.question(choosing: .memory))
    lab.disk.keys.withLock { $0.index[2] = .unavailableNow }
    await editor.retryDraft()
    lab.visit.identityChanged()
    #expect(await question.change(in: editor.state) == .copies)
}

// MARK: Older protections that the new ones would hide

/// Whoever saves finished the send of another path. No editor was there to tell.
@Test func undoneTextOutlivesASendSomeoneElseSettled() async throws {
    let lab = try await Lab()
    let first = try await lab.open(alias, target: path)
    await first.type("mine")
    await lab.machine.landing(true)
    await lab.machine.saving(.unknown)
    await first.save()
    await first.endVisit()
    await lab.machine.reading(Data("original\n".utf8))
    let editor = try await lab.open()
    let attempt = try #require(await editor.state.pending.first)
    await editor.type("later")
    await editor.type("original")
    await lab.machine.reading(Data("mine\n".utf8), tag: 2)
    try await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: .published(
        Version(size: 5, seconds: 2, sha256: attempt.sentHash))))
    await editor.requestClose()
    #expect(await editor.state.closed)
    #expect(try await lab.draft()?.edit.text == "original")
}

/// The remembered copy is later than the send, and a write without an answer
/// went over it before the key was gone.
@Test(arguments: [false, true]) func unansweredWriteMayHaveReplacedALaterCopy(indexUnavailable: Bool) async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.type("second")
    await editor.inactive()
    lab.disk.failAfterWrite.withLock { $0 = true }
    await editor.type("later")
    await editor.inactive()
    lab.disk.failAfterWrite.withLock { $0 = false }
    await editor.type("second")
    let keys = lab.disk.keys.withLock { ring in
        let available = ring
        if indexUnavailable { ring.index[1] = .unavailableNow }
        else { ring.content[1] = .unavailableNow }
        return available
    }
    if indexUnavailable {
        // With no index key this lookup succeeds but cannot identify the record.
        #expect(try await lab.store.copies(lab.scope, path: path).isEmpty)
    }
    await editor.requestClose()
    let asking = await editor.state
    let question = try #require(asking.question)
    #expect(question.loss.editorText && !question.keepsCopies)
    #expect(LeavingRow.fitting(asking) == [.unchecked])
    if !indexUnavailable { #expect(asking.draftError == .unavailableNow) }
    lab.disk.keys.withLock { $0 = keys }
    #expect(try await lab.draft()?.edit.text == "later")
}

// MARK: What the screen needs before it exists

/// The copy on the device is the one the send publishes, and ending it removes
/// that copy. Leaving may not say that a copy stays.
@Test(.timeLimit(.minutes(1)), arguments: [false, true]) func keepsCopiesIsNotTheCopyBeingSent(reopened: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let first = try await lab.open()
    await first.type("mine")
    await lab.machine.saving(gate: gate)
    let saving = Task {
        await first.save()
        await gate.returned()
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    if reopened { await first.endVisit() }
    let editor = reopened ? try await lab.open() : first
    try #require(await editor.state.text == "mine")
    await editor.requestClose()
    let question = try #require(await editor.state.question)
    #expect(!question.keepsCopies && !question.loss.editorText)
    await editor.dismiss()
    // A later text has a copy of its own, which the send leaves alone.
    await editor.type("mine, later")
    await editor.requestClose()
    let later = try #require(await editor.state.question)
    #expect(later.keepsCopies && !later.loss.editorText)
    #expect(await editor.discardAndClose(later) == .accepted)
    await gate.resume()
    await saving.value
    #expect(try await lab.draft()?.edit.text == "mine, later")
}

/// The same with the sent copy in a dispute.
@Test(.timeLimit(.minutes(1))) func keepsCopiesDoesNotCountTheSentOneInADispute() async throws {
    let lab = try await Lab(), gate = Gate()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(gate: gate)
    let saving = Task {
        await first.save()
        await gate.returned()
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    await first.endVisit()
    let keys = lab.disk.keys.withLock { $0 }
    lab.disk.keys.withLock { $0.index[1] = .unavailableNow }
    let editor = try await lab.open()
    lab.disk.keys.withLock { $0 = keys }
    await editor.type("mine")
    await editor.retryDraft()
    try #require(await editor.state.copies.count == 1)
    #expect(await !editor.state.leavingKeepsCopies)
    #expect(await editor.state.leavingLosesText)
    await gate.resume()
    await saving.value
}

/// Refused because the choice was put off, which is not an answer already given.
@Test func postponedChoiceIsAChange() async throws {
    let lab = try await Lab()
    try await lab.seed("first")
    lab.disk.rotateIndex(to: 2, key: 7)
    try await lab.seed("second")
    let editor = try await lab.open()
    await editor.type("memory")
    lab.disk.restoreIndexes()
    await editor.retryDraft()
    let question = try #require(await editor.state.question(choosing: .memory))
    #expect(await question.change(in: editor.state) == nil)
    await editor.deferChoice()
    #expect(await editor.choose(question) == .changed)
    #expect(await question.change(in: editor.state) == .other)
    // Another question came and went meanwhile. The choice is still put off.
    await editor.requestClose()
    try #require(await editor.state.prompt == .leave)
    await editor.dismiss()
    #expect(await editor.choose(question) == .changed)
    #expect(await question.change(in: editor.state) == .other)
}

/// The send worked, but something kept the visit open and no question says so.
/// Asking to close once more ends it, or asks about what is newer.
@Test(.timeLimit(.minutes(1)), arguments: ["nothing newer", "newer, locked", "newer, full"])
func closingOnceMoreAfterSaveAndClose(_ left: String) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.requestClose()
    let question = try #require(await editor.state.question)
    await lab.machine.saving(response: gate)
    let saving = Task {
        let answer = await editor.saveAndClose(question)
        await gate.returned()
        return answer
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    if left != "nothing newer" { await editor.type("newer") }
    if left == "newer, full" { lab.disk.fail.withLock { $0 = true } } else { lab.disk.locked.withLock { $0 = true } }
    await gate.resume()
    #expect(await saving.value == .accepted)
    var state = await editor.state
    try #require(!state.closed && state.prompt == nil && state.saveError == nil && !state.closingAfterSave)
    await editor.requestClose()
    state = await editor.state
    #expect(state.closed == (left == "nothing newer"))
    if left != "nothing newer" {
        #expect(state.prompt == .leave && state.text == "newer")
        #expect(state.question?.loss.editorText == true)
        #expect(LeavingRow.fitting(state) == [left == "newer, full" ? .lost : .unchecked])
    }
}

// MARK: News of a send that reaches an editor nobody has typed in

/// The answer that arrives after the news was asked before it. Words typed and
/// taken back from then on still may not be what the Machine has.
@Test(.timeLimit(.minutes(1)), arguments: ["first reading", "check", "reload", "refused reload"])
func newsBeforeTheFirstWordOutlivesAnOlderReading(_ reading: String) async throws {
    let lab = try await Lab(), sending = Gate(), answering = Gate()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(gate: sending)
    let saving = Task {
        await first.save()
        await sending.returned()
    }
    await sending.wait()
    try #require(await lab.machine.saves.count == 1)
    await first.endVisit()
    lab.disk.keys.withLock {
        $0.content[1] = .unavailableNow
        $0.content[2] = .available(Data(repeating: 10, count: 32))
        $0.activeContent = 2
    }
    let second: TextEditor
    let waiting: Task<Void, Never>
    if reading == "first reading" {
        guard case .opened(let editor) = lab.visit.begin(path: alias, destination: path, listedSize: nil, scene: UUID()) else {
            Issue.record("Not opened")
            return
        }
        second = editor
        await lab.machine.holdAnswer(answering)
        waiting = Task {
            await editor.load()
            await answering.returned()
        }
    } else {
        let editor = try await lab.open(alias, target: path)
        second = editor
        if reading.hasSuffix("reload") {
            await editor.type("other")
            await lab.machine.reading(Data("original\n".utf8), tag: 4)
            await editor.retryDraft()
            try #require(await editor.state.prompt == .conflict)
            let question = try #require(await editor.state.question)
            await lab.machine.holdAnswer(answering)
            waiting = Task {
                _ = await editor.reload(question)
                await answering.returned()
            }
        } else {
            await lab.machine.holdAnswer(answering)
            waiting = Task {
                await editor.retryDraft()
                await answering.returned()
            }
        }
    }
    await answering.wait()
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await sending.resume()
    await saving.value
    // The device refuses the exchange and the text stays.
    let refused = reading == "refused reload"
    if refused { lab.disk.locked.withLock { $0 = true } }
    await answering.resume()
    await waiting.value
    lab.disk.locked.withLock { $0 = false }
    try #require(await second.state.text == (refused ? "other" : "original"))
    try #require(await lab.machine.text == "sent")
    await second.type("again")
    await second.type("original")
    await second.requestClose()
    let kept = try await lab.draft(alias)?.edit.text == "original"
    let asked = await second.state.question?.loss.editorText == true
    #expect(kept || asked)
}

/// The send changed the file and left the device. Its answer is still to come.
private func answerStillToCome(_ lab: Lab, _ gate: Gate, opening file: Data = path) async throws -> Task<Void, Never> {
    let first = try await lab.open(file, target: path)
    await first.type("sent")
    await lab.machine.saving(response: gate)
    let saving = Task {
        await first.save()
        await gate.returned()
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    await first.endVisit()
    return saving
}

/// With the device locked no copy is written on the news. The older answer may
/// not turn undone text into the Machine's.
@Test(.timeLimit(.minutes(1))) func newsDuringALockOutlivesAnOlderReading() async throws {
    let lab = try await Lab(), sending = Gate(), answering = Gate()
    let saving = try await answerStillToCome(lab, sending)
    // As if the file changed only later, just before the answer.
    await lab.machine.reading(Data("original\n".utf8), tag: 1)
    let second = try await lab.open(alias, target: path)
    lab.disk.locked.withLock { $0 = true }
    await second.type("other")
    await second.type("original")
    await lab.machine.holdAnswer(answering)
    let checking = Task {
        await second.retryDraft()
        await answering.returned()
    }
    await answering.wait()
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    await sending.resume()
    await saving.value
    await answering.resume()
    await checking.value
    await second.retryDraft()
    #expect(await second.state.text == "original")
    lab.disk.locked.withLock { $0 = false }
}

/// Nobody typed here. The editor shows what it read, without a question.
@Test(.timeLimit(.minutes(1))) func untouchedTextFollowsAReadingOlderThanTheNews() async throws {
    let lab = try await Lab(), sending = Gate(), answering = Gate()
    let saving = try await answerStillToCome(lab, sending)
    // As if the file changed only later, just before the answer.
    await lab.machine.reading(Data("original\n".utf8), tag: 1)
    let second = try await lab.open(alias, target: path)
    await lab.machine.reading(Data("third\n".utf8), tag: 5)
    await lab.machine.holdAnswer(answering)
    let checking = Task {
        await second.retryDraft()
        await answering.returned()
    }
    await answering.wait()
    await sending.resume()
    await saving.value
    await answering.resume()
    await checking.value
    #expect(await second.state.text == "third")
    #expect(await second.state.prompt == nil)
    #expect(await !second.state.dirty)
}

/// Two sends of the same file at once. The older one changes the file last,
/// before the newer one is answered, and what the person sees is not there.
@Test(.timeLimit(.minutes(1)), arguments: [false, true]) func newsDuringItsOwnSendOutlivesTheAnswer(locked: Bool) async throws {
    let lab = try await Lab(), older = Gate(), newer = Gate()
    let saving = try await answerStillToCome(lab, older)
    let second = try await lab.open()
    await second.type("newer")
    await lab.machine.saving(response: newer, publishAs: 3)
    let again = Task {
        await second.save()
        await newer.returned()
    }
    await newer.wait()
    try #require(await lab.machine.saves.count == 2)
    await lab.machine.reading(Data("sent\n".utf8), tag: 2)
    if locked { lab.disk.locked.withLock { $0 = true } }
    await older.resume()
    await saving.value
    await newer.resume()
    await again.value
    #expect(await second.state.text == "newer")
    await second.requestClose()
    #expect(await second.state.closed == !locked)
    if locked {
        #expect(await second.state.question?.loss.editorText == true)
        lab.disk.locked.withLock { $0 = false }
    } else {
        #expect(try await lab.draft()?.edit.text == "newer")
    }
}

/// Its own send is not news. Nothing stays behind after it.
@Test(.timeLimit(.minutes(1))) func ownSendIsNotNews() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: gate)
    let saving = Task {
        await editor.save()
        await gate.returned()
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    await editor.requestClose()
    await editor.dismiss()
    await gate.resume()
    await saving.value
    await editor.requestClose()
    #expect(await editor.state.closed)
    #expect(try await lab.draft() == nil)
}

/// Dropping the recovered text shows a reading older than the news.
@Test(.timeLimit(.minutes(1))) func droppingTheRecoveredTextKeepsTheNews() async throws {
    let lab = try await Lab(), sending = Gate()
    let before = try await lab.open(alias, target: path)
    await before.type("recovered")
    await before.endVisit()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(gate: sending)
    let saving = Task {
        await first.save()
        await sending.returned()
    }
    await sending.wait()
    try #require(await lab.machine.saves.count == 1)
    await first.endVisit()
    let second = try await lab.open(alias, target: path)
    try #require(await second.state.text == "recovered")
    await sending.resume()
    await saving.value
    await second.requestDiscardRecovered()
    let question = try #require(await second.state.question)
    #expect(await second.confirmDiscardRecovered(question) == .accepted)
    try #require(await second.state.text == "original")
    await second.type("again")
    await second.type("original")
    await second.requestClose()
    #expect(try await lab.draft(alias)?.edit.text == "original")
}

/// No copy can be written, and a reading of the old file arrives while the send
/// of the other opening is on its way. Leaving asks.
@Test func undoneTextThatCannotBeKeptWaitsForAnotherSend() async throws {
    let lab = try await Lab(), sending = Gate()
    let saving = try await answerStillToCome(lab, sending)
    await lab.machine.reading(Data("original\n".utf8), tag: 1)
    let second = try await lab.open(alias, target: path)
    lab.disk.locked.withLock { $0 = true }
    await second.type("other")
    await second.type("original")
    await second.retryDraft()
    await second.requestClose()
    #expect(await !second.state.closed)
    #expect(await second.state.question?.loss.editorText == true)
    lab.disk.locked.withLock { $0 = false }
    await sending.resume()
    await saving.value
}

/// A text typed after the send has its own copy. When nobody can look at the
/// device during the send, leaving does not promise it.
@Test(.timeLimit(.minutes(1)), arguments: [false, true]) func laterCopyNobodyCanSeeIsNotPromised(locked: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: gate)
    let saving = Task {
        await editor.save()
        await gate.returned()
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    await editor.type("later")
    await editor.inactive()
    try #require(await editor.state.durable)
    if locked { lab.disk.locked.withLock { $0 = true } } else { lab.disk.failRead.withLock { $0 = true } }
    await editor.requestClose()
    let asked = try #require(await editor.state.question)
    #expect(asked.loss.editorText && !asked.keepsCopies)
    #expect(await !editor.state.durable)
    await editor.dismiss()
    lab.disk.locked.withLock { $0 = false }
    lab.disk.failRead.withLock { $0 = false }
    await editor.requestClose()
    let seen = try #require(await editor.state.question)
    #expect(!seen.loss.editorText && seen.keepsCopies)
    await gate.resume()
    await saving.value
}

/// A copy of undone text waits for the send of the opening that left. The first
/// reading of the next opening was asked before that send ended, or while it is
/// still hidden on its way, and equal words in it do not erase the copy.
@Test(.timeLimit(.minutes(1)), arguments: ["same path", "alias", "read again", "hidden"])
func copyOutlivesAFirstReadingOlderThanTheSend(_ way: String) async throws {
    let lab = try await Lab(), sending = Gate(), answering = Gate()
    let first = try await lab.open()
    await first.type("sent")
    await lab.machine.saving(gate: sending)
    let saving = Task {
        await first.save()
        await sending.returned()
    }
    await sending.wait()
    try #require(await lab.machine.saves.count == 1)
    let away = way == "alias" || way == "hidden", file = away ? alias : path
    if away {
        await first.endVisit()
        if way == "hidden" {
            lab.disk.keys.withLock {
                $0.content[1] = .unavailableNow
                $0.content[2] = .available(Data(repeating: 10, count: 32))
                $0.activeContent = 2
            }
        }
        let other = try await lab.open(alias, target: path)
        await other.type("other")
        await other.type("original")
        await other.endVisit()
    } else {
        await first.type("original")
        await first.endVisit()
    }
    try #require(try await lab.store.copies(lab.scope, path: file).contains { $0.edit.text == "original" })
    if way == "read again" { await lab.machine.reading(Data("original\n".utf8), error: .failed) }
    guard case .opened(let next) = lab.visit.begin(path: file, destination: path, listedSize: nil, scene: UUID()) else {
        Issue.record("Not opened")
        return
    }
    if way == "read again" {
        await next.load()
        await lab.machine.reading(Data("original\n".utf8))
    }
    await lab.machine.holdAnswer(answering)
    let opening = Task {
        if way == "read again" { await next.retryRead() } else { await next.load() }
        await answering.returned()
    }
    await answering.wait()
    if way != "hidden" {
        await sending.resume()
        await saving.value
        try #require(await lab.machine.text == "sent")
    }
    await answering.resume()
    await opening.value
    #expect(await next.state.text == "original")
    await next.requestClose()
    #expect(await next.state.closed)
    if way == "hidden" {
        lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
        await sending.resume()
        await saving.value
    }
    #expect(try await lab.store.copies(lab.scope, path: file).contains { $0.edit.text == "original" })
    // With no send left, a reading of the same words is enough to drop it.
    await lab.machine.reading(Data("original\n".utf8), tag: 1)
    let last = try await lab.open(file, target: path)
    #expect(await last.state.text == "original")
    #expect(try await lab.store.copies(lab.scope, path: file).isEmpty)
}

/// The send of the other opening ends while no reading is on its way and the
/// device is locked. Only the news protects what was typed and taken back.
@Test(.timeLimit(.minutes(1))) func newsWithoutAReadingKeepsUndoneText() async throws {
    let lab = try await Lab(), sending = Gate()
    let saving = try await answerStillToCome(lab, sending)
    await lab.machine.reading(Data("original\n".utf8), tag: 1)
    let second = try await lab.open(alias, target: path)
    lab.disk.locked.withLock { $0 = true }
    await second.type("other")
    await second.type("original")
    await sending.resume()
    await saving.value
    lab.disk.locked.withLock { $0 = false }
    await second.requestClose()
    #expect(await second.state.closed)
    #expect(try await lab.draft(alias)?.edit.text == "original")
}

/// Both questions warn that the copies could not be checked because the content
/// read failed before the editor could count the copy, regardless of the send.
@Test(.timeLimit(.minutes(1)), arguments: [false, true])
func unreadableCopyBeingSentIsNotPromised(sending: Bool) async throws {
    let lab = try await Lab(), gate = Gate()
    let first = try await lab.open()
    await first.type("sent")
    var saving: Task<Void, Never>?
    if sending {
        await lab.machine.saving(gate: gate)
        saving = Task {
            await first.save()
            await gate.returned()
        }
        await gate.wait()
        try #require(await lab.machine.saves.count == 1)
    }
    await first.endVisit()
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    let second = try await lab.open()
    await second.type("other")
    await second.requestClose()
    let question = try #require(await second.state.question)
    #expect(question.loss.editorText)
    #expect(!question.keepsCopies)
    #expect(LeavingRow.fitting(await second.state) == [.unchecked])
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    await gate.resume()
    await saving?.value
    #expect(await lab.machine.saves.count == (sending ? 1 : 0))
    if !sending { #expect(try await lab.store.copies(lab.scope, path: path).count == 1) }
}

/// The later editor had no local copy at opening. Its inventory sees a
/// record with unreadable content while the earlier send still awaits an answer.
@Test(.timeLimit(.minutes(1))) func inventoryDoesNotPromiseUnreadableCopyDuringSend() async throws {
    let lab = try await Lab(), response = Gate()
    let saving = try await answerStillToCome(lab, response, opening: alias)
    let editor = try await lab.open()
    let newContentKey = Data(repeating: 10, count: 32)
    lab.disk.keys.withLock {
        $0.content[2] = .available(newContentKey)
        $0.activeContent = 2
    }
    let opening = try await lab.store.load(lab.scope, path: path)
    let hidden = Edit(text: "hidden", crlf: false, finalNewline: true, base: version("sent\n"), revision: 3)
    try await lab.store.store(hidden, generation: opening.generation)
    lab.disk.keys.withLock { $0.content[2] = .unavailableNow }

    await editor.type("memory")
    await editor.save()
    await editor.requestClose()
    let asking = await editor.state
    #expect(asking.unreadable.map(\.reason) == [.unavailableNow])
    #expect(!asking.copiesUnchecked)
    #expect(asking.question?.loss.editorText == true)
    #expect(asking.question?.keepsCopies == false)
    #expect(LeavingRow.fitting(asking) == [.lost])
    #expect(await lab.machine.saves.count == 1)

    lab.disk.keys.withLock { $0.content[2] = .available(newContentKey) }
    await response.resume()
    await saving.value
    #expect(try await lab.draft()?.edit.text == "hidden")
}

/// The Machine gains the line break that the person typed and loses it again,
/// while the send of another opening is on its way and no copy can be written.
@Test(.timeLimit(.minutes(1))) func finalLineBreakWaitsForAnotherSend() async throws {
    let lab = try await Lab(), sending = Gate()
    await lab.machine.reading(Data("original".utf8), tag: 1)
    let saving = try await answerStillToCome(lab, sending)
    await lab.machine.reading(Data("original".utf8), tag: 1)
    lab.disk.locked.withLock { $0 = true }
    let second = try await lab.open(alias, target: path)
    await second.type("original\n")
    await lab.machine.reading(Data("original\n".utf8), tag: 5)
    await second.retryDraft()
    await lab.machine.reading(Data("original".utf8), tag: 1)
    await second.retryDraft()
    await second.requestClose()
    #expect(await second.state.text == "original\n")
    #expect(await second.state.question?.loss.editorText == true)
    lab.disk.locked.withLock { $0 = false }
    await sending.resume()
    await saving.value
}

/// The opened file had a final line break and someone else removed it. While the
/// send of another opening is on its way, checking changes no byte of the draft.
@Test(.timeLimit(.minutes(1))) func readFormatWaitsForAnotherSend() async throws {
    let lab = try await Lab(), sending = Gate()
    await lab.machine.reading(Data("original\n".utf8), tag: 1)
    let saving = try await answerStillToCome(lab, sending)
    await lab.machine.reading(Data("original\n".utf8), tag: 1)
    let second = try await lab.open(alias, target: path)
    await second.type("other")
    await second.type("original")
    await lab.machine.reading(Data("original".utf8), tag: 5)
    await second.retryDraft()
    try #require(await second.state.text == "original")
    #expect(try await lab.draft(alias)?.edit.fileBytes == Data("original\n".utf8))
    await sending.resume()
    await saving.value
    // With the send over, the format of the next reading applies.
    await lab.machine.reading(Data("original".utf8), tag: 5)
    await second.retryDraft()
    await second.type("mine")
    await second.save()
    #expect(await lab.machine.saves.last?.edit.fileBytes == Data("mine".utf8))
}

/// A Save was already on its way, so the answer comes back at once. The request
/// lasts until the second send ends, and only then may the screen ask again.
@Test(.timeLimit(.minutes(1)), arguments: ["closes", "stays"])
func requestToCloseOutlivesTheFirstOfTwoSends(_ end: String) async throws {
    let lab = try await Lab(), one = Gate(), two = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await lab.machine.saving(response: one)
    let saving = Task {
        await editor.save()
        await one.returned()
        await two.returned()
    }
    await one.wait()
    try #require(await lab.machine.saves.count == 1)
    #expect(await !editor.state.closingAfterSave)
    await editor.type("newer")
    await editor.requestClose()
    let question = try #require(await editor.state.question)
    #expect(await editor.saveAndClose(question) == .accepted)
    #expect(await editor.state.closingAfterSave)
    await lab.machine.saving(response: two, publishAs: 3)
    await one.resume()
    await two.wait()
    try #require(await lab.machine.saves.count == 2)
    #expect(await editor.state.closingAfterSave)
    if end == "stays" { lab.disk.locked.withLock { $0 = true } }
    await two.resume()
    await saving.value
    let state = await editor.state
    #expect(!state.closingAfterSave && state.closed == (end == "closes"))
    #expect(state.prompt == nil && state.saveError == nil)
    lab.disk.locked.withLock { $0 = false }
}

/// The visit is no longer of this Machine. The request ends with that send.
@Test(.timeLimit(.minutes(1))) func requestToCloseEndsWithTheIdentity() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.requestClose()
    let question = try #require(await editor.state.question)
    await lab.machine.saving(response: gate)
    let saving = Task {
        let answer = await editor.saveAndClose(question)
        await gate.returned()
        return answer
    }
    await gate.wait()
    try #require(await lab.machine.saves.count == 1)
    // After the answer, while the device settles.
    let visit = lab.visit
    lab.disk.onRead.withLock { $0 = { visit.identityChanged() } }
    await gate.resume()
    #expect(await saving.value == .accepted)
    #expect(await editor.state.identityMismatch)
    #expect(await !editor.state.closed)
    #expect(await !editor.state.closingAfterSave)
}
