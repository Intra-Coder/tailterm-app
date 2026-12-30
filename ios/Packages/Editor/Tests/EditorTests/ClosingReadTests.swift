import Editor
import Foundation
import Testing
@testable import Drafts

private func expectUnchecked(_ state: EditorState) {
    #expect(state.copiesUnchecked)
    #expect(!state.durable)
    #expect(!state.leavingKeepsCopies)
}

private func saveDraft(_ text: String, in lab: Lab, at file: Data = path) async throws -> DraftGeneration {
    let opening = try await lab.store.load(lab.scope, path: file)
    let edit = Edit(text: text, crlf: false, finalNewline: true, base: version("original\n"), revision: 3)
    try await lab.store.store(edit, generation: opening.generation)
    return opening.generation
}

private func pendingAlias(in lab: Lab) async throws {
    let generation = try await saveDraft("sent", in: lab, at: alias)
    let edit = try #require(try await lab.draft(alias)?.edit)
    let attempt = try await lab.store.beginSave(edit, destination: path, host: key,
        sentHash: version("sent\n").sha256, generation: generation)
    try await lab.store.markPublishing(attempt, generation: generation)
}

@Test(arguments: [false, true])
func failedCopyCheckAfterLoadingDispute(hiddenLeftover: Bool) async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b", "c"])
    lab.disk.refuseDelete.withLock { $0 = true }
    await editor.answer(.stored(try await copy("b", in: editor)))
    try #require(await editor.state.durable)
    if hiddenLeftover { lab.disk.keys.withLock { $0.index[1] = .unavailableNow } }

    // Inventory, then load detects the dispute. Fail listing its copies or
    // checking the identity of the leftover absent from that list.
    lab.disk.readsBeforeFailure.withLock { $0 = hiddenLeftover ? 3 : 2 }
    await editor.retryDraft()
    expectUnchecked(await editor.state)
    await editor.requestClose()
    let asking = await editor.state
    #expect(asking.question?.loss.editorText == true)
    #expect(LeavingRow.fitting(asking) == [.unchecked])

    await editor.dismiss()
    lab.disk.restoreIndexes()
    await editor.retryDraft()
    #expect(await editor.state.durable)
    #expect(await editor.state.choiceOutcome == .stored(remaining: 2))
    await editor.requestClose()
    #expect(await editor.state.closed)
}

@Test func failedCheckWhileCombiningIdenticalCopies() async throws {
    let lab = try await Lab()
    _ = try await saveDraft("same", in: lab)
    lab.disk.rotateIndex(to: 2, key: 7)
    _ = try await saveDraft("same", in: lab)
    lab.disk.restoreIndexes()
    // Inventory, load, list of copies, then the read inside reconciliation.
    lab.disk.readsBeforeFailure.withLock { $0 = 3 }
    let editor = try await lab.open()
    let state = await editor.state
    #expect(state.draftError == .storage)
    #expect(state.copies.count == 2)
    expectUnchecked(state)
    #expect(try await lab.store.copies(lab.scope, path: path).count == 2)
}

@Test func failedAliasInventoryDoesNotPromiseTheLocalCopy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    try await pendingAlias(in: lab)
    await editor.retryDraft()
    let checked = await editor.state
    try #require(checked.durable && checked.pending.first?.original == alias)
    // The local copy is readable. Its existence cannot confirm the inventory
    // for the pending save through another path.
    lab.disk.readsBeforeFailure.withLock { $0 = 1 }
    await editor.requestClose()
    let asking = await editor.state
    expectUnchecked(asking)
    #expect(asking.question?.loss.editorText == true)
    #expect(LeavingRow.fitting(asking) == [.unchecked])
    #expect(asking.draftError == nil)
}

@Test func aliasPendingDoesNotPromiseACopyAfterFailedLocalWrite() async throws {
    let lab = try await Lab()
    try await pendingAlias(in: lab)
    let editor = try await lab.open()
    lab.disk.fail.withLock { $0 = true }

    await editor.type("memory")
    await editor.requestClose()
    let asking = await editor.state
    let question = try #require(asking.question)
    #expect(asking.pending.map(\.original) == [alias])
    #expect(asking.draftError == .storage && !asking.copiesUnchecked)
    #expect(question.loss.editorText && !question.keepsCopies)
    #expect(LeavingRow.fitting(asking) == [.lost])
    #expect(try await lab.draft() == nil)
    #expect(try await lab.draft(alias)?.edit.text == "sent")
}

@Test func failedInventoryDoesNotPromiseAnUnreadableCopy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    _ = try await saveDraft("hidden", in: lab)
    lab.disk.keys.withLock {
        $0.content[2] = .available(Data(repeating: 10, count: 32))
        $0.activeContent = 2
    }
    try await pendingAlias(in: lab)
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    await editor.type("memory")
    await editor.save()
    let checked = await editor.state
    try #require(!checked.unreadable.isEmpty && checked.pending.first?.original == alias)
    try #require(checked.leavingKeepsCopies)
    lab.disk.readsBeforeFailure.withLock { $0 = 0 }
    await editor.requestClose()
    let asking = await editor.state
    #expect(!asking.unreadable.isEmpty)
    expectUnchecked(asking)
    #expect(LeavingRow.fitting(asking) == [.unchecked])
}

@Test func inventoryOnlyUnreadableCopyStaysWhenLeavingWithoutSend() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    _ = try await saveDraft("hidden", in: lab)
    lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
    await editor.type("memory")
    await editor.save()

    await editor.requestClose()
    let asking = await editor.state
    let question = try #require(asking.question)
    #expect(asking.unreadable.map(\.reason) == [.unavailableNow])
    #expect(asking.pending.isEmpty && !asking.copiesUnchecked)
    #expect(question.loss.editorText && question.keepsCopies)
    #expect(LeavingRow.fitting(asking) == [.keepsCopies])
    #expect(await lab.machine.saves.isEmpty)

    // Even if the key returns before the answer, the record is outside the discard.
    lab.disk.keys.withLock { $0.content[1] = .available(contentKey) }
    #expect(await editor.discardAndClose(question) == .accepted)
    #expect(await editor.state.closed)
    #expect(try await lab.draft()?.edit.text == "hidden")
}

extension DelayedDiskTests {
    @Test(.timeLimit(.minutes(1))) func inventoryOnlyUnreadableCopyIsNotPromisedDuringOwnSave() async throws {
        let lab = try await Lab()
        let editor = try await lab.open()
        _ = try await saveDraft("hidden", in: lab.restart())
        lab.disk.keys.withLock { $0.content[1] = .unavailableNow }
        await editor.type("memory")

        let writing = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        // The first scan supplies the inventory. Pause the journal's next scan
        // on the disk executor, before Save can reject sending.
        let holdWrite: @Sendable () -> Void = {
            writing.continuation.yield()
            if release.wait(timeout: .now() + 5) != .success {
                Issue.record("Journal did not resume")
            }
        }
        lab.disk.onRead.withLock { hook in
            hook = { lab.disk.onRead.withLock { $0 = holdWrite } }
        }
        let saving = Task {
            await editor.save()
            writing.continuation.finish()
        }
        var paused = false
        for await _ in writing.stream {
            paused = true
            break
        }
        let state = await editor.state
        #expect(paused)
        #expect(state.status == .saving)
        #expect(state.unreadable.map(\.reason) == [.unavailableNow])
        #expect(!state.copiesUnchecked)
        #expect(!state.leavingKeepsCopies)
        release.signal()
        await saving.value
        #expect(await lab.machine.saves.isEmpty)
    }
}

@Test func failedJournalReadDoesNotPromiseTheOlderCopy() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown)
    await editor.save()
    await editor.type("later")
    // The send's copy is still there. Fail the read of its base before writing.
    lab.disk.readsBeforeFailure.withLock { $0 = 1 }
    await editor.inactive()
    let state = await editor.state
    #expect(state.draftError == .storage && state.leavingLosesText)
    expectUnchecked(state)
    #expect(try await lab.draft()?.edit.text == "sent")
}

@Test(arguments: [false, true])
func failedInventoryAfterChoosingDoesNotConfirmTheChoice(leftovers: Bool) async throws {
    let lab = try await Lab()
    let editor = try await disputed(lab, ["a", "b"])
    let selected = try await copy("b", in: editor)
    lab.disk.refuseDelete.withLock { $0 = leftovers }
    // Read the originals and either the selected copy or the remaining copies
    // and their record IDs. Fail the Editor's follow-up inventory.
    lab.disk.readsBeforeFailure.withLock { $0 = 2 }
    await editor.answer(.stored(selected))
    let state = await editor.state
    #expect(state.draftError == .storage)
    expectUnchecked(state)
    await editor.requestClose()
    #expect(LeavingRow.fitting(await editor.state) == [.unchecked])
}

@Test func failedInventoryBeforeSendingWarnsWhenLeaving() async throws {
    let lab = try await Lab()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    await editor.requestClose()
    let leave = try #require(await editor.state.question)
    // Find the local copy, then fail the inventory that precedes the send.
    lab.disk.readsBeforeFailure.withLock { $0 = 1 }
    #expect(await editor.saveAndClose(leave) == .accepted)
    let asking = await editor.state
    #expect(asking.draftError == .storage && asking.prompt == .leave)
    expectUnchecked(asking)
    #expect(LeavingRow.fitting(asking) == [.unchecked])
    #expect(await lab.machine.saves.isEmpty)
}

@Test func failedFinalInventoryAfterUnansweredSaveMakesCopyUnchecked() async throws {
    let lab = try await Lab(), response = Gate()
    let editor = try await lab.open()
    await editor.type("sent")
    await lab.machine.saving(.unknown, response: response)
    let saving = Task {
        await editor.save()
        await response.returned()
    }
    await response.wait()
    // Inventory sees the attempt, and the journal sees the copy. Only the
    // second inventory fails.
    lab.disk.readsBeforeFailure.withLock { $0 = 2 }
    await response.resume()
    await saving.value
    let state = await editor.state
    #expect(state.draftError == .storage && state.pending.count == 1)
    expectUnchecked(state)
    #expect(state.leavingLosesText)
}

@Test(arguments: [0, 1])
func failedCopyLookupForMissingFileStillAllowsClosing(readsBeforeFailure: Int) async throws {
    let lab = try await Lab()
    await lab.machine.reading(Data(), error: .missing)
    lab.disk.readsBeforeFailure.withLock { $0 = readsBeforeFailure }
    let editor = try await lab.open()
    let state = await editor.state
    #expect(state.readError == .missing && state.draftError == .storage)
    #expect(state.text == nil && state.copyOnly.isEmpty)
    expectUnchecked(state)
    await editor.requestClose()
    #expect(await editor.state.closed)
}

@Test(arguments: [false, true])
func failedReadBeforeReplacingTextKeepsItUnchecked(reload: Bool) async throws {
    let lab = try await Lab()
    try await lab.seed("mine")
    let editor = try await lab.open()
    if reload {
        await lab.machine.reading(Data("third\n".utf8), tag: 3)
        await editor.retryDraft()
    } else {
        await editor.requestDiscardRecovered()
    }
    let question = try #require(await editor.state.question)
    try #require(await editor.state.durable)
    lab.disk.readsBeforeFailure.withLock { $0 = 0 }
    if reload {
        #expect(await editor.reload(question) == .accepted)
    } else {
        #expect(await editor.confirmDiscardRecovered(question) == .accepted)
    }
    let state = await editor.state
    #expect(state.text == "mine" && state.draftError == .storage)
    expectUnchecked(state)
    await editor.requestClose()
    #expect(LeavingRow.fitting(await editor.state) == [.unchecked])
    #expect(try await lab.draft()?.edit.text == "mine")
}

@Test func failedOptionalCopyReadDoesNotBlockSending() async throws {
    let lab = try await Lab(), gate = Gate()
    let editor = try await lab.open()
    await editor.type("mine")
    await editor.inactive()
    await lab.machine.saving(gate: gate)
    // The failed copy read is advisory. The following identity and inventory
    // reads still permit the send without promising that the text is on disk.
    lab.disk.readsBeforeFailure.withLock { $0 = 0 }
    let saving = Task {
        await editor.save()
        await gate.returned()
    }
    await gate.wait()
    #expect(await lab.machine.saves.count == 1)
    expectUnchecked(await editor.state)
    await gate.resume()
    await saving.value
    #expect(await editor.state.status == .saved)
}
