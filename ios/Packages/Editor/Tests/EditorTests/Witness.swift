@testable import Editor
import Foundation
@testable import Drafts

/// One thing that happens to a file being edited.
enum Step: String, CaseIterable, Sendable {
    // The person.
    case typing, typeBack, undo, retype, second
    case retry, reload, overwrite, discardRecovered, readAgain, leave, saveAndClose, closing, exit, preview
    case memory, stored, ask, askStored, confirm, confirmTwice, postpone, resume
    /// The same letters written with other bytes.
    case typeAlike
    // A question and its answer as separate events. Anything may come between.
    case askLeave, askDiscard, askAbandon, answer, answerOther, answerFirst, answerTwice, dismiss
    case closeRetrying, closeReloading, cancelReload, chooseRetrying, postponeRetrying
    // Sends, and what the person does while one is on its way.
    case send, sendLost, sendUndoLost, sendUndoLate, sendUndoConflict, settle, leaveSending, leaveRetyped
    /// The device locks while the send is on its way.
    case leaveBlind
    /// Save checks an older send and the editor hears nothing.
    case settleUnseen
    // The Machine and the network.
    case changed, matched, matchedRead, offline, online
    /// The file changes and nobody reads it.
    case thirdParty
    /// An answer on its way while the file changes and the person types the old text.
    case typeOldAnswer
    // The file changes, and the person takes the last words back before the answer comes.
    case undoReading, undoReadingExit, undoReadingClose, sendRetyped, closeRetyped, closeRetypedBlind
    // The device.
    case keyLost, keyBack, keyLostOnWrite, keysSwapOnWrite, indexLost, indexBack, locked
    case diskFails, deleteFails, deleteOnce, unconfirmed, deleteUnconfirmed, readFails, diskBack
    /// A copy left by an older visit comes within reach.
    case arrives
    case reopen, blindReopen

    var startsVisit: Bool { [.reopen, .blindReopen, .matched].contains(self) }
}

/// The table of Fechar in the contract, one case for each row, in its order.
enum LeavingRow: CaseIterable {
    case otherMachine, saving, nothing, kept, keepsCopies, unchecked, lost

    func fits(_ state: EditorState) -> Bool {
        let loses = state.leavingLosesText, keeps = state.leavingKeepsCopies
        let mismatch = state.identityMismatch && !state.durable
        let sending = state.status == .saving || !keeps && !state.pending.isEmpty
        return switch self {
        case .otherMachine: loses && mismatch
        case .saving: !loses && sending
        case .nothing: !loses && !sending && !keeps
        case .kept: !loses && !sending && keeps
        case .keepsCopies: loses && !mismatch && keeps
        case .unchecked: loses && !mismatch && !keeps && state.copiesUnchecked
        case .lost: loses && !mismatch && !keeps && !state.copiesUnchecked
        }
    }

    static func fitting(_ state: EditorState) -> [LeavingRow] { allCases.filter { $0.fits(state) } }
}

/// Bytes, never letters. Two spellings of one word are two texts.
struct Words: Hashable, CustomStringConvertible {
    let bytes: [UInt8]
    init(_ text: String) { bytes = Array(text.utf8) }
    var description: String { String(decoding: bytes, as: UTF8.self) }
}

/// A question that was on screen, with the texts it said would be lost. It
/// stays answerable for the whole visit: a tap can be late or come twice.
private struct Asked {
    let question: Question
    let gives: Set<Words>
    var answered = false
}

/// Everything the screen can show, plus the calls that left the device.
private struct Seen: Equatable {
    var text, memory: Words?
    var status: EditorState.Status
    var prompt: EditorState.Prompt?
    var choice: EditorState.ChoiceState?
    var outcome: EditorState.ChoiceOutcome?
    var readError: ReadFailure?
    var saveError: SaveFailure?
    var draftError, reloadError: DraftError?
    var copies: [DraftCopyRef]
    var pending: [UUID]
    var reading, closed, dirty, durable, recovered, previewing, verifying: Bool
    var reads, saves, unreadable: Int
}

/// Keeps its own account of every text of the person. It asks the editor only
/// what the screen shows, never why the editor did something.
///
/// A text is owed from the moment it is typed or found stored. It must then be
/// on screen, on the device or on the Machine until the person types over it,
/// answers a question that names it, or someone else changes the Machine.
actor Person {
    let lab: Lab
    var editor: TextEditor?
    private var count = 0
    private var owed: Set<Words> = []
    private var trace: [Step] = []
    private(set) var faults: [String] = []
    /// Every question shown in this visit. Only the editor closes one.
    private var asked: [Asked] = []
    /// The prompt on screen. Its words are those of the instant it opened.
    private var showing: EditorState.Prompt?
    /// A choice of this dispute removed a copy and has not finished.
    private var erased = false
    /// The same bytes always hold the same texts, whatever keys are missing.
    private var opened: (records: [UUID: Data], texts: Set<Words>)?
    /// How often each offered action was really used.
    private(set) var used: [String: Int] = [:]

    init(seed: Bool) async throws {
        lab = try await Lab()
        await lab.machine.compareActualBytes()
        if seed {
            try await lab.seed("seeded")
            owed = [Words("seeded")]
        }
    }

    private func fault(_ kind: String) {
        faults.append("\(kind): \(trace.map(\.rawValue).joined(separator: " "))")
    }

    // MARK: Where a text is

    private func stored() async throws -> Set<Words> {
        let records = lab.disk.records.withLock { $0 }
        if let opened, opened.records == records { return opened.texts }
        let texts = try await clearly { Set(try await $0.store.copies($0.scope, path: path).map { Words($0.edit.text) }) }
        opened = (records, texts)
        return texts
    }

    /// The screen shows a send that Save has already settled. Until the editor
    /// looks again, what it says about the copy describes its last look.
    private func waitsForNews(_ state: EditorState) async throws -> Bool {
        let open = try await clearly { try await $0.store.pending($0.scope).pending.map(\.id) }
        return state.pending.contains { !open.contains($0.id) }
    }

    /// Look at the device with every key and a healthy disk.
    private func clearly<T: Sendable>(_ look: (Lab) async throws -> T) async throws -> T {
        let disk = lab.disk
        let keys = disk.keys.withLock { ring in
            defer { ring.content[1] = .available(contentKey) }
            return ring
        }
        let broken = disk.failRead.withLock { value in defer { value = false }; return value }
        let locked = disk.locked.withLock { value in defer { value = false }; return value }
        disk.restoreIndexes()
        defer {
            disk.keys.withLock { $0 = keys }
            disk.failRead.withLock { $0 = broken }
            disk.locked.withLock { $0 = locked }
        }
        return try await look(lab)
    }

    private func look() async -> Seen? {
        guard let state = await editor?.state else { return nil }
        return await seen(state)
    }

    /// Asking for the state is most of the work of a sequence. One moment asks once.
    private func seen(_ state: EditorState) async -> Seen {
        await Seen(text: state.text.map(Words.init), memory: (state.memory?.text).map(Words.init), status: state.status, prompt: state.prompt,
                    choice: state.choice, outcome: state.choiceOutcome, readError: state.readError,
                    saveError: state.saveError, draftError: state.draftError, reloadError: state.reloadError,
                    copies: state.copies.map(\.reference), pending: state.pending.map(\.id), reading: state.reading, closed: state.closed,
                    dirty: state.dirty, durable: state.durable, recovered: state.recovered,
                    previewing: state.previewing, verifying: state.needsDraftRetry,
                    reads: lab.machine.reads.count, saves: lab.machine.saves.count,
                    unreadable: state.unreadable.count)
    }

    /// Someone else, or a confirmed send, replaces the file.
    private func machineLeaves(_ old: Words, onDisk: Set<Words>) async {
        let state = await editor?.state
        let screen = screenText(state), shown = state?.dirty == true && screen.contains(old)
        if !onDisk.contains(old), !shown { owed.remove(old) }
    }

    @discardableResult
    private func check(_ once: Set<Words>, _ known: EditorState? = nil) async throws -> EditorState? {
        let disk = try await stored(), machine = Words(await lab.machine.text)
        var state = known
        if state == nil { state = await editor?.state }
        // While the choice waits, the field shows the Machine's text and memory keeps the person's.
        let screen = screenText(state)
        // A consent covers one answer. What survived it is still owed.
        owed.formUnion(once.filter { disk.contains($0) || state?.dirty == true && screen.contains($0) })
        for text in screen where disk.contains(text) || state?.dirty == true { owed.insert(text) }
        for copy in state?.copies ?? [] where disk.contains(Words(copy.edit.text)) { owed.insert(Words(copy.edit.text)) }
        for text in owed where !disk.contains(text) && !screen.contains(text) && machine != text {
            fault("lost \(text)")
            owed.remove(text)
        }
        if let state { screenFollows(state) }
        return state
    }

    /// What the screen does with the state, by the rules of the contract.
    private func screenFollows(_ state: EditorState) {
        if state.closingAfterSave, state.status != .saving { fault("the request to close never ended") }
        guard state.prompt == .leave else { return }
        let rows = LeavingRow.fitting(state)
        if rows.count != 1 { fault("\(rows.count) rows for the question to leave") }
        for row in rows { used["row \(row)", default: 0] += 1 }
        // Nothing else sends in these sequences.
        if rows == [.saving], state.status != .saving { fault("says it is saving") }
        if rows == [.nothing], state.dirty || !state.copies.isEmpty || !state.unreadable.isEmpty { fault("says nothing is lost") }
    }

    private func arrive() async throws {
        let keys = lab.disk.keys.withLock { $0 }
        let number = (keys.index.keys.max() ?? 1) + 1
        guard number < 9 else { return }
        count += 1
        lab.disk.rotateIndex(to: number, key: UInt8(9 - number))
        // Another store, so the opening of the editor stays valid.
        let older = lab.restart().store
        if let opening = try? await older.load(lab.scope, path: path), opening.draft == nil,
           (try? await older.store(Edit(text: "older\(count)", crlf: false, finalNewline: true, base: version("original\n"),
                                        revision: 1), generation: opening.generation)) != nil {
            owed.insert(Words("older\(count)"))
        }
        let new = lab.disk.keys.withLock { $0.index[number] }
        lab.disk.keys.withLock {
            $0 = keys
            $0.index[number] = new
        }
    }

    // MARK: What the person does

    private func write(_ text: String) async {
        guard let editor, let before = await look() else { return }
        let words = Words(text)
        if before.text != words { await use("edit", offered: { $0.canEdit }) { await editor.type(text) } }
        // Undoing writes at once. Let that finish before looking again.
        await editor.queued?.value
        guard await editor.state.text.map(Words.init) == words, before.text != words else { return }
        if let old = before.text { owed.remove(old) }
        // Back to what the Machine answered there is nothing of the person's,
        // unless our own upload replaced that since. An answer on its way was
        // asked before these words, so it does not take them either.
        let served = await lab.machine.served.map(Words.init), landed = await lab.machine.landed
        if words != served || landed || before.reading || !before.pending.isEmpty { owed.insert(words) }
    }

    /// An offered action answers. One that is not offered does nothing.
    private func use(_ name: String, offered: (EditorState) -> Bool, _ action: () async throws -> Void) async rethrows {
        guard let state = await editor?.state else { return }
        let before = await seen(state), available = offered(state)
        if available { used[name, default: 0] += 1 }
        try await action()
        guard let after = await look() else { return }
        if available, !kept(name, before, after) { fault("\(name) did nothing") }
        if !available, after != before { fault("\(name) worked without being offered") }
    }

    /// Closing the question is not enough. The action did what its name says,
    /// or the screen shows why it could not.
    private func kept(_ name: String, _ before: Seen, _ after: Seen) -> Bool {
        let why = after.draftError != nil || !after.copies.isEmpty || !after.pending.isEmpty || after.unreadable > 0
        return switch name {
        // Undone meanwhile, there is nothing left to ask or to send.
        case "save": after.saves > before.saves || after.prompt == .conflict || !after.dirty || why
        case "overwrite": after.saves > before.saves || why
        // Closing alone is not saving.
        case "save and close": after.saves > before.saves || after.prompt == .conflict || why
        case "reload", "verify", "abandon": after.reads > before.reads || why
        case "choose": after != before || after.outcome != nil || after.choice == .changed
        case "discard": after != before || after.draftError != nil || after.reloadError != nil
        case "leave": after.closed || after.prompt == .leave
        case "defer": after.choice == .deferred
        default: after != before
        }
    }

    private func screenText(_ state: EditorState?) -> Set<Words> {
        guard let state else { return [] }
        return Set([state.memory?.text ?? state.text].compactMap { $0 }.map(Words.init))
    }

    // MARK: Questions

    /// Write down a question as the screen shows it. The texts it gives away are
    /// those on screen, and only if it says that they will be lost.
    private func note(_ question: Question?, _ state: EditorState) {
        guard let question else { return }
        let copies = state.copies
        var gives: Set<Words> = question.loss.editorText ? screenText(state) : []
        if case .choice(let choice) = question.kind {
            var others = copies
            if case .stored(let selected) = choice { others.removeAll { $0.reference == selected } }
            gives.formUnion(others.map { Words($0.edit.text) })
            if case .stored(let selected) = choice {
                if question.loss.copies != others.count { fault("wrong number") }
                gives.subtract(copies.filter { $0.reference == selected }.map { Words($0.edit.text) })
            } else {
                // One copy may be the stored version of the text on screen.
                if question.loss.copies < others.count - 1 { fault("wrong number") }
                gives.subtract(screenText(state))
            }
        }
        asked.append(Asked(question: question, gives: gives))
    }

    private func ask(stored wanted: Bool) async {
        guard let state = await editor?.state else { return }
        if wanted, let copy = state.copies.first {
            note(state.question(choosing: .stored(copy.reference)), state)
        } else {
            note(state.question(choosing: .memory), state)
        }
    }

    /// Give one answer to a question shown at any time. The person agreed to
    /// lose what it named, once, and only if the editor takes the answer.
    private func respond(_ index: Int?, other: Bool = false) async throws -> Set<Words> {
        guard let editor, let index, asked.indices.contains(index) else { return [] }
        let question = asked[index].question, before = await look()
        let machine = Words(await lab.machine.text), onDisk = try await stored()
        let records = Set(lab.disk.records.withLock { $0.keys })
        let answer: Answer
        switch question.kind {
        case .leave: answer = other ? await editor.saveAndClose(question) : await editor.discardAndClose(question)
        case .conflict: answer = other ? await editor.resolveConflict(question) : await editor.reload(question)
        case .discardRecovered: answer = await editor.confirmDiscardRecovered(question)
        case .abandonVerification: answer = await editor.abandonVerification(question)
        case .choice: answer = await editor.choose(question)
        }
        let after = await look(), state = await editor.state
        if case .choice = question.kind {
            if !records.isSubset(of: lab.disk.records.withLock { $0.keys }) { erased = true }
            if state.copies.isEmpty, state.choiceOutcome == nil { erased = false }
        }
        if Words(await lab.machine.text) != machine { await machineLeaves(machine, onDisk: onDisk) }
        guard answer == .accepted else {
            if after?.saves != before?.saves { fault("sent by a refused answer") }
            return []
        }
        if asked[index].answered { fault("one answer counted twice") }
        asked[index].answered = true
        // Saving gives nothing away, whatever the question said about leaving.
        let sends = other && [.leave, .conflict].contains(question.kind)
        let given = sends ? [] : asked[index].gives
        owed.subtract(given)
        if question.kind == .leave, !other, !state.closed { fault("could not leave") }
        return given
    }

    /// Answer what is on screen right now.
    private func respond(to kind: Question.Kind, _ name: String, other: Bool = false,
                         offered: (EditorState) -> Bool) async throws -> Set<Words> {
        guard let state = await editor?.state else { return [] }
        note(state.question, state)
        guard asked.last?.question.kind == kind, state.question?.kind == kind else { return [] }
        var given: Set<Words> = []
        try await use(name, offered: offered) { given = try await respond(asked.count - 1, other: other) }
        return given
    }

    private func choose() async throws -> Set<Words> {
        guard let editor, let last = asked.last, case .choice = last.question.kind else { return [] }
        var given: Set<Words> = []
        if await editor.state.canChoose {
            try await use("choose", offered: { _ in true }) { given = try await respond(asked.count - 1) }
        } else { given = try await respond(asked.count - 1) }
        return given
    }

    private func send(_ failure: SaveFailure? = nil, landing: Bool = false, undo: Bool = false, late: Bool = false) async throws {
        guard let editor else { return }
        let offered = await editor.state.canSave, old = Words(await lab.machine.text), disk = try await stored()
        let gate = Gate()
        await lab.machine.landing(landing)
        await lab.machine.saving(failure, gate: undo && !late ? gate : nil, response: undo && late ? gate : nil,
                                 publishAs: UInt8(count % 200 + 3))
        await use("save", offered: { $0.canSave }) {
            guard undo, offered else { return await editor.save() }
            let work = Task {
                await editor.save()
                await gate.returned()
            }
            await gate.wait()
            if let served = await lab.machine.served { await write(served) }
            await gate.resume()
            await work.value
        }
        await lab.machine.landing(false)
        await lab.machine.saving()
        if Words(await lab.machine.text) != old { await machineLeaves(old, onDisk: disk) }
    }

    /// The Machine answers only after the person got an answer.
    private func during(_ operation: @escaping @Sendable () async -> Void, _ act: () async throws -> Void) async throws {
        let gate = Gate()
        await lab.machine.hold(gate)
        let work = Task {
            await operation()
            await gate.returned()
        }
        await gate.wait()
        try await act()
        await gate.resume()
        await work.value
        await lab.machine.hold(nil)
        await lab.machine.finishedReading()
        await editor?.dismiss()
    }

    private func requestClose() async {
        guard let editor else { return }
        await editor.requestClose()
        let state = await editor.state
        if !state.closed, state.prompt != .leave { fault("no answer to close") }
    }

    private func external(_ text: String) async throws {
        let old = await lab.machine.text
        guard old != text else { return }
        await machineLeaves(Words(old), onDisk: try await stored())
        let failing = await lab.machine.readError
        await lab.machine.reading(Data("\(text)\n".utf8), tag: UInt8(count % 200 + 4), error: failing)
    }

    private func key(_ available: Bool) {
        lab.disk.keys.withLock { $0.content[1] = available ? .available(contentKey) : .unavailableNow }
    }

    private func heal() {
        let disk = lab.disk
        for flag in [0, 1, 2, 3, 4, 5] {
            switch flag {
            case 0: disk.fail.withLock { $0 = false }
            case 1: disk.refuseDelete.withLock { $0 = false }
            case 2: disk.failAfterWrite.withLock { $0 = false }
            case 3: disk.failAfterDelete.withLock { $0 = false }
            case 4: disk.failRead.withLock { $0 = false }
            default: disk.locked.withLock { $0 = false }
            }
        }
        disk.deletesLeft.withLock { $0 = nil }
        disk.onWrite.withLock { $0 = nil }
    }

    /// The process ends. Text that was only in memory goes with it.
    private func endVisit() async throws {
        guard let editor else { return }
        await editor.endVisit()
        let state = await editor.state
        if !state.closed {
            owed.subtract(screenText(state).subtracting(try await stored()))
            await editor.close()
        }
        self.editor = nil
        asked = []
        showing = nil
        erased = false
    }

    /// The state is the one at the end of the step, when it was asked for.
    private func perform(_ step: Step) async throws -> (given: Set<Words>, state: EditorState?) {
        let disk = lab.disk
        switch step {
        case .keyLost: key(false)
        case .keyBack: key(true)
        case .keyLostOnWrite:
            disk.onWrite.withLock { $0 = { disk.keys.withLock { $0.index[1] = .unavailableNow } } }
        case .keysSwapOnWrite:
            disk.onWrite.withLock { $0 = { disk.keys.withLock { ring in
                for number in ring.index.keys where number > 1 {
                    ring.index[number] = .available(Data(repeating: UInt8(9 - number), count: 32))
                }
                ring.index[1] = .unavailableNow
            } } }
        case .indexLost: disk.rotateIndex(to: 2, key: 7)
        case .indexBack: disk.restoreIndexes()
        case .locked: disk.locked.withLock { $0 = true }
        case .diskFails: disk.fail.withLock { $0 = true }
        case .deleteFails: disk.refuseDelete.withLock { $0 = true }
        case .deleteOnce: disk.deletesLeft.withLock { $0 = 1 }
        case .unconfirmed: disk.failAfterWrite.withLock { $0 = true }
        case .deleteUnconfirmed: disk.failAfterDelete.withLock { $0 = true }
        case .readFails: disk.failRead.withLock { $0 = true }
        case .diskBack: heal()
        case .arrives: try await arrive()
        case .offline: await lab.machine.dropping(true)
        case .online: await lab.machine.dropping(false)
        case .matched, .matchedRead: try await external("seeded")
        case .changed, .thirdParty:
            count += 1
            try await external("machine\(count)")
        case .reopen, .blindReopen:
            // The visit ends under the old conditions, then the key changes.
            try await endVisit()
            key(step == .reopen)
        default: break
        }
        guard let editor else {
            if step != .matched { self.editor = try await lab.open() }
            return ([], nil)
        }
        var given: Set<Words> = []
        switch step {
        case .typing:
            count += 1
            await write("typed\(count)\u{e9}")
        case .typeAlike:
            guard let text = await editor.state.text else { break }
            let single = "\u{e9}", pair = "e\u{301}"
            await write(text.unicodeScalars.contains("\u{e9}") ? text.replacingOccurrences(of: single, with: pair, options: .literal)
                : text.replacingOccurrences(of: pair, with: single, options: .literal))
        case .typeBack:
            guard let text = await editor.state.text else { break }
            await write("\(text)+")
            await write(text)
        case .undo: if let served = await lab.machine.served { await write(served) }
        case .retype: if let copy = await editor.state.copies.last { await write(copy.edit.text) }
        case .second: await lab.clock.advance(1000)
        case .retry, .changed, .matchedRead:
            await use("verify", offered: { $0.canVerify }) { await editor.retryDraft() }
        case .readAgain: await use("read again", offered: { $0.canReadAgain }) { await editor.retryRead() }
        case .preview: await use("preview", offered: { $0.canPreview }) { await editor.togglePreview() }
        case .reload:
            given = try await respond(to: .conflict, "reload") { $0.conflictActions.map { $0.reload == nil } ?? false }
        case .overwrite:
            given = try await respond(to: .conflict, "overwrite", other: true) { $0.conflictActions.map { $0.overwrite == nil } ?? false }
        case .askDiscard, .discardRecovered:
            await use("ask discard", offered: { $0.canDiscardRecovered && $0.prompt != .discardRecovered }) {
                await editor.requestDiscardRecovered()
            }
            guard step == .discardRecovered else { break }
            given = try await respond(to: .discardRecovered, "discard") { $0.canDiscardRecovered }
        case .askLeave: await requestClose()
        case .leave:
            await requestClose()
            given = try await respond(to: .leave, "leave") { _ in true }
        case .saveAndClose:
            await requestClose()
            given = try await respond(to: .leave, "save and close", other: true) { $0.canSaveAndClose }
            await editor.dismiss()
        case .askAbandon:
            let state = await editor.state
            note(state.abandonQuestion, state)
        case .answer: given = try await respond(asked.indices.last)
        case .answerOther: given = try await respond(asked.indices.last, other: true)
        case .answerFirst: given = try await respond(asked.firstIndex { !$0.answered })
        case .answerTwice:
            let last = asked.indices.last
            try await check(try await respond(last))
            given = try await respond(last)
        case .dismiss: await editor.dismiss()
        case .typeOldAnswer:
            guard await editor.state.canVerify, await lab.machine.readError == nil else { break }
            let old = await lab.machine.text, gate = Gate()
            await lab.machine.holdAnswer(gate)
            let work = Task {
                await editor.retryDraft()
                await gate.returned()
            }
            await gate.wait()
            count += 1
            try await external("machine\(count)")
            let typed = screenText(await editor.state) != [Words(old)]
            await write(old)
            await gate.resume()
            await work.value
            // Text already there is confirmed by this answer. The file changed after it.
            if !typed { await machineLeaves(Words(old), onDisk: try await stored()) }
            await lab.machine.holdAnswer(nil)
        case .undoReading, .undoReadingExit, .undoReadingClose:
            guard await editor.state.canVerify, await lab.machine.readError == nil,
                  let text = await editor.state.text else { break }
            let gate = Gate()
            await lab.machine.hold(gate)
            let work = Task {
                await editor.retryDraft()
                await gate.returned()
            }
            await gate.wait()
            count += 1
            try await external("machine\(count)")
            await write("\(text)+")
            await write(text)
            if step == .undoReadingExit { await editor.endVisit() }
            if step == .undoReadingClose { await requestClose() }
            await gate.resume()
            await work.value
            await lab.machine.hold(nil)
        case .sendRetyped, .closeRetyped, .closeRetypedBlind:
            guard await editor.state.canSave else { break }
            let closing = step != .sendRetyped
            if closing {
                await requestClose()
                let state = await editor.state
                note(state.question, state)
                guard asked.last?.question.kind == .leave else { break }
            }
            let gate = Gate(), index = asked.count - 1
            let old = Words(await lab.machine.text), onDisk = try await stored()
            await lab.machine.saving(response: gate, publishAs: UInt8(count % 200 + 3))
            let work = Task {
                if closing { _ = try await respond(index, other: true) } else { await editor.save() }
                await gate.returned()
            }
            await gate.wait()
            if Words(await lab.machine.text) != old {
                await machineLeaves(old, onDisk: onDisk)
                if let text = await editor.state.text {
                    count += 1
                    try await external("machine\(count)")
                    await write("\(text)+")
                    await write(text)
                }
            }
            if step == .closeRetypedBlind { disk.locked.withLock { $0 = true } }
            await gate.resume()
            try await work.value
            await lab.machine.saving()
        case .leaveSending, .leaveRetyped, .leaveBlind:
            guard await editor.state.canSave else { break }
            let gate = Gate()
            let old = Words(await lab.machine.text), onDisk = try await stored()
            await lab.machine.saving(response: gate, publishAs: UInt8(count % 200 + 3))
            let work = Task {
                await editor.save()
                await gate.returned()
            }
            await gate.wait()
            if Words(await lab.machine.text) != old { await machineLeaves(old, onDisk: onDisk) }
            if step != .leaveSending, let text = await editor.state.text {
                await write("\(text)+")
                await write(text)
                count += 1
                try await external("machine\(count)")
            }
            if step == .leaveBlind { disk.locked.withLock { $0 = true } }
            await requestClose()
            given = try await respond(to: .leave, "leave") { _ in true }
            await gate.resume()
            await work.value
            await lab.machine.saving()
        case .exit: await editor.endVisit()
        case .closing:
            await requestClose()
            await editor.dismiss()
        case .closeRetrying: try await during({ await editor.retryDraft() }) { await requestClose() }
        case .closeReloading:
            try await during({ await editor.reload() }) { await requestClose() }
        case .cancelReload:
            try await during({ await editor.reload() }) {
                await use("cancel", offered: { $0.canCancelReading }) { await editor.cancelReading() }
            }
        case .chooseRetrying:
            await ask(stored: true)
            try await during({ await editor.retryDraft() }) {
                await ask(stored: true)
                given = try await choose()
            }
        case .postponeRetrying:
            try await during({ await editor.retryDraft() }) {
                await use("defer", offered: { $0.canDefer }) { await editor.deferChoice() }
            }
        case .memory, .stored:
            await ask(stored: step == .stored)
            given = try await choose()
        case .ask: await ask(stored: false)
        case .askStored: await ask(stored: true)
        case .confirm, .confirmTwice:
            given = try await choose()
            // The same answer again must not cover copies that came since.
            if step == .confirmTwice {
                try await check(given)
                given = try await choose()
            }
        case .postpone: await use("defer", offered: { $0.canDefer }) { await editor.deferChoice() }
        case .resume: await use("resume", offered: { $0.canResume }) { await editor.resumeChoice() }
        case .send: try await send()
        case .sendLost: try await send(.unknown, landing: true)
        case .sendUndoLost: try await send(.unknown, landing: true, undo: true, late: true)
        case .sendUndoLate: try await send(undo: true)
        case .sendUndoConflict: try await send(.conflict, undo: true)
        case .settle, .settleUnseen:
            guard let attempt = await editor.state.pending.first else { break }
            let result = await lab.machine.outcome(of: attempt)
            try? await lab.store.finishSave(attempt, evidence: SaveEvidence(attempt: attempt, result: result))
            if step == .settleUnseen { break }
            await use("verify", offered: { $0.canVerify }) { await editor.retryDraft() }
        default: break
        }
        let state = await editor.state
        if let left = state.remainder {
            let texts = try await stored()
            if left == .stored, texts.isEmpty { fault("says a copy stayed") }
            if left == .none, !texts.isEmpty { fault("says no copy stayed") }
        }
        if state.durable, state.status != .saving, let text = state.memory?.text ?? state.text,
           try await !stored().contains(Words(text)), try await !waitsForNews(state) { fault("says it is stored") }
        if erased, state.choiceOutcome == .nothingStored, !state.erasedEarlier { fault("says nothing was erased") }
        if state.closed {
            self.editor = nil
            asked = []
            showing = nil
            erased = false
        }
        if state.prompt != showing { note(state.question, state) }
        showing = state.prompt
        return (given, state.closed ? nil : state)
    }

    func take(_ step: Step) async throws {
        trace.append(step)
        if editor == nil, !step.startsVisit { editor = try await lab.open() }
        let end = try await perform(step)
        if let state = try await check(end.given, end.state), (state.prompt == .conflict) != (state.conflictActions != nil) {
            fault("conflict without actions")
        }
    }

    /// Whatever is stored must come back once key and disk are healthy.
    func finish() async throws {
        heal()
        await lab.machine.dropping(false)
        try await endVisit()
        key(true)
        lab.disk.restoreIndexes()
        let next = try await lab.open()
        editor = next
        let state = await next.state
        let visible = Set((state.copies.map(\.edit.text) + [state.text].compactMap { $0 }).map(Words.init))
        for text in owed where !visible.contains(text) {
            if try await stored().contains(text) { fault("hidden \(text)") }
        }
        try await check([])
        await next.close()
        editor = nil
    }
}

struct Survey {
    var sequences = 0
    var faults: [String] = []
    var used: [String: Int] = [:]
    var summary: String {
        let kinds = Dictionary(grouping: faults) { String($0.prefix { $0 != ":" }.filter { !$0.isNumber }) }
        let shortest = kinds.map { kind, all in "\(all.count) \(kind) — \(all.min { $0.count < $1.count } ?? "")" }
        return "\(sequences) sequences\n" + shortest.sorted().joined(separator: "\n")
    }
}

/// Independent sequences share nothing, so a few run at the same time.
func survey(_ sequences: [[Step]], seed: Bool = true) async throws -> Survey {
    try await withThrowingTaskGroup(of: Survey.self) { group in
        for lane in 0..<4 {
            group.addTask {
                var found = Survey()
                for index in stride(from: lane, to: sequences.count, by: 4) {
                    let person = try await Person(seed: seed)
                    for step in sequences[index] { try await person.take(step) }
                    try await person.finish()
                    found.sequences += 1
                    found.faults += await person.faults
                    found.used.merge(await person.used) { $0 + $1 }
                }
                return found
            }
        }
        return try await group.reduce(into: Survey()) { all, part in
            all.sequences += part.sequences
            all.faults += part.faults
            all.used.merge(part.used) { $0 + $1 }
        }
    }
}

/// Repeatable numbers for the drawn sequences.
struct Draw {
    var state: UInt64
    mutating func next(_ limit: Int) -> Int {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return Int(state % UInt64(limit))
    }
}

extension Step {
    static let aboutKeys: [Step] = [.typing, .typeBack, .undo, .second, .retry, .keyLost, .keyBack, .matchedRead,
                                    .changed, .offline, .online, .deleteFails, .diskBack]
    static let aboutOffers: [Step] = [.typing, .second, .retry, .changed, .reload, .overwrite, .discardRecovered, .send,
                                      .sendUndoConflict, .saveAndClose, .offline, .online, .readAgain, .reopen, .cancelReload,
                                      .arrives, .memory, .stored, .postpone, .resume, .keyLost, .keyBack, .diskFails, .diskBack]
    static let aboutSends: [Step] = [.typing, .undo, .second, .retry, .sendLost, .sendUndoLost, .sendUndoLate,
                                     .sendUndoConflict, .settle, .overwrite, .reload, .changed, .diskFails, .locked,
                                     .readFails, .diskBack, .closing, .exit, .leave, .keyLost,
                                     .send, .thirdParty, .deleteUnconfirmed, .leaveRetyped, .leaveBlind,
                                     .settleUnseen, .retype, .arrives]
    static let aboutChoices: [Step] = [.typing, .typeBack, .retype, .second, .retry, .ask, .askStored, .confirm,
                                       .confirmTwice, .memory, .stored, .arrives, .indexLost, .indexBack, .keyLostOnWrite,
                                       .keyBack, .deleteOnce, .readFails, .diskBack, .postpone, .resume, .chooseRetrying,
                                       .closing, .leave, .sendLost, .keysSwapOnWrite, .answerFirst]
    static let aboutQuestions: [Step] = [.typing, .typing, .typeAlike, .typeBack, .undo, .second, .retry, .askLeave, .askDiscard,
                                         .askAbandon, .ask, .askStored, .answer, .answer, .answerOther, .answerFirst,
                                         .answerTwice, .dismiss, .arrives, .changed, .typeOldAnswer, .send, .sendLost,
                                         .leaveSending, .leaveRetyped, .leaveBlind, .thirdParty, .settle, .settleUnseen, .deleteOnce, .readFails, .diskFails, .diskBack, .keyLost, .keyBack]
    /// Answers that come after the text went and came back.
    static let aboutAnswers: [Step] = [.typing, .typeBack, .undo, .second, .retry, .undoReading, .undoReading, .sendRetyped,
                                       .closeRetyped, .closeRetypedBlind, .saveAndClose, .askLeave, .answer, .answerOther,
                                       .dismiss, .changed, .thirdParty, .typeOldAnswer, .settleUnseen, .sendLost, .sendUndoLate,
                                       .locked, .diskFails, .diskBack, .keyLost, .keyBack, .closing, .exit]
}

/// Each sequence repeats a few kinds of step, so long chains of related events
/// are common. Drawing from every kind at once almost never builds one.
func drawn(_ number: Int, seed: UInt64, kinds: Int, length: Int, from steps: [Step] = Step.allCases,
           after starts: [[Step]] = [[.reopen], [.blindReopen]]) -> [[Step]] {
    var draw = Draw(state: seed)
    return (0..<number).map { _ in
        let few = (0..<kinds).map { _ in steps[draw.next(steps.count)] }
        return starts[draw.next(starts.count)] + (0..<length).map { _ in few[draw.next(kinds)] }
    }
}
