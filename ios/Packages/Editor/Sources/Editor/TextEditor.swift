import Drafts
import Foundation

public actor TextEditor: PrivateValue {
    let visit: EditorVisit
    let claim: Claim
    let path: Data
    let destination: Data
    let id = UUID()
    private let markdown: Bool
    var view = EditorState() { didSet { wake() } }
    /// The Machine's last answer.
    var remote: Edit? { didSet { remotePrecedesEdit = false } }
    /// That answer was asked for before the last edit, or before a send
    /// landed. Equal text then proves nothing: the Machine may have changed since.
    var remotePrecedesEdit = false
    /// Every answer, and every dismissal, belongs to one turn.
    var turn: UInt64 = 0
    var edit: Edit?
    /// The only authority to replace or delete the stored copy.
    var held: Possession?
    /// A failed local read makes remembered copies insufficient evidence.
    var draftReadFailed = false
    var draftReadsInProgress = 0

    /// A write the disk refused. Its bytes may have landed anyway.
    var unconfirmed: Written?
    // The last local edit this buffer actually continues, even through a failed load.
    var origin: Edit?
    /// The copy this edition last wrote, read or chose. It may be on the device
    /// even when it cannot be seen now.
    var exchanged: Edit?
    /// Counts changes of the person, to tell what a reading already knew.
    var changes = 0
    /// Counts sends that ended other than by an answer to this editor, for the
    /// same reason.
    var landings = 0
    var lineage: DraftOrigin?
    var uncertainEdit: Edit?
    var verification: PendingRef?
    var retryingDraft = false
    var conflict = false
    var closeAfterSave = false
    var refreshing = false { didSet { wake() } }
    var reading: MachineReading?
    /// Leaving was requested. No new wait for the Machine may begin.
    var closing = false
    /// Exits waiting for a local step to finish.
    var settled: [CheckedContinuation<Void, Never>] = []
    /// A choice that is stored while other copies, or the last reading, are missing.
    var chosen: Chosen?
    /// A choice of this text whose result is unknown.
    var tried: ChosenCopy?
    var leaving = false
    var timer: UUID?
    var queued: Task<Void, Never>?

    init(visit: EditorVisit, claim: Claim, path: Data, destination: Data) {
        self.visit = visit
        self.claim = claim
        self.path = path
        self.destination = destination
        markdown = String(decoding: path.suffix(3), as: UTF8.self).lowercased() == ".md"
    }

    var stored: Edit? { held?.edit }
    var generation: DraftGeneration? { held?.generation }

    var copiesUnchecked: Bool {
        guard !view.closed else { return false }
        switch view.choiceOutcome {
        case .storedUnchecked, .unknown: return true
        default: return draftReadFailed || draftReadsInProgress > 0 || view.draftError == .unavailableNow
        }
    }

    var storedChoice: Edit? {
        guard case .stored = view.choiceOutcome else { return nil }
        return chosen?.copy.edit
    }
    public var state: EditorState {
        // One copy of the whole view, not one for each field read below.
        let view = view
        var result = view
        result.path = path
        result.text = view.choice == .deferred ? remote?.text : edit?.text
        result.memory = view.copies.isEmpty ? nil : edit
        result.refreshing = refreshing
        result.reading = reading != nil
        result.closingAfterSave = closeAfterSave && !view.closed
        result.durable = !copiesUnchecked && edit != nil && (stored == edit || storedChoice == edit)
        result.continued = continued(in: view.copies)?.reference
        if let chosen {
            if edit.map({ $0.text.utf8.elementsEqual(chosen.copy.edit.text.utf8) }) == true {
                result.chosen = view.copies.first { chosen.written.matches($0) }?.reference
            } else if case .stored = view.choiceOutcome {
                // Typing after the choice opens the ordinary question again.
                result.choiceOutcome = nil
                if view.choice == .failed { result.choice = .required }
            }
        }
        if visit.mismatch {
            result.identityMismatch = true
            result.readError = edit == nil ? .identityMismatch : nil
            result.saveError = view.saveError == .identityMismatch ? .identityMismatch : nil
            if result.prompt == .conflict { result.prompt = nil }
        }
        result.canEdit = canEdit
        result.canPreview = canPreview
        result.editor = id
        result.turn = turn
        result.changes = changes
        result.machine = remote?.base
        result.unsaved = unsavedText
        result.needsCopy = needsCopy
        result.leavingKeepsRecords = leavesRecords(durable: result.durable) || view.status == .saving || !view.pending.isEmpty
        result.leavingKeepsCopies = leavingKeepsCopies
        result.copiesUnchecked = copiesUnchecked
        result.conflictActions = result.actions
        return result
    }

    /// The first reading, after EditorVisit.begin.
    public func load() async {
        guard !view.closed, !refreshing, edit == nil, view.readError == nil else { return }
        await start()
    }

    func start() async {
        refreshing = true
        defer { refreshing = false }
        let landed = landings
        do {
            guard let machine = try await read(), !view.closed else { return }
            view.readError = nil
            view.copyOnly = []
            remote = machine
            remotePrecedesEdit = landings != landed
            edit = machine
            view.previewing = markdown
            let opening = await loadDraft()
            // retryRead has already exposed the Machine text. Never replace
            // input that arrived while Drafts was looking up the opening.
            if let current = edit, current.revision != machine.revision {
                if let opening, let found = opening.draft, found.edit.text.utf8.elementsEqual(current.text.utf8) {
                    show(opening)
                }
                updateStatus()
                if timer == nil { await enqueueWrite().value }
                return
            }
            guard let opening, let found = opening.draft?.edit else { return }
            show(opening)
            if !found.text.utf8.elementsEqual(machine.text.utf8) {
                view.recovered = true
                updateStatus()
            } else if remotePrecedesEdit || claim.besideASend {
                // The reading is older than a send of another opening, or that
                // send may still land. The copy waits for the next reading.
                updateStatus()
            } else if view.pending.isEmpty {
                // The same text is on the Machine and on screen.
                edit = machine
                await forget()
            }
        } catch {
            guard !view.closed else { return }
            view.readError = error
            if error == .missing {
                do {
                    try await inspect()
                    view.copyOnly = try await readCopies()
                    draftReadFailed = false
                    view.draftError = nil
                } catch { view.draftError = error }
            }
        }
    }

    public func retryRead() async {
        guard state.canReadAgain else { return }
        await start()
    }

    private var canPreview: Bool { !view.closed && markdown && edit != nil }
    private var canEdit: Bool {
        !view.closed && !leaving && !view.confirmingStoredCopy && view.choice != .deferred && !view.previewing
            && view.status != .reloading && edit != nil
    }

    public func togglePreview() {
        guard canPreview else { return }
        view.previewing.toggle()
    }

    /// The range is UTF-16 in the current text. Submit each insertion separately,
    /// rightmost first for a batch. Do not normalize the rest of the buffer.
    public func replace(_ range: Range<Int>, with inserted: String) {
        guard canEdit, let next = edit?.replacing(range, with: inserted) else { return }
        edit = next
        changes += 1
        // Whatever this reading brings, or if it brings nothing, it was asked before.
        if reading != nil { remotePrecedesEdit = true }
        if view.saveError != .unknown { view.saveError = nil }
        view.readError = nil
        view.reloadError = nil
        // These ask about the text that was on screen.
        if view.prompt == .discardRecovered || view.prompt == .leave { view.prompt = nil }
        updateStatus()
        if !view.dirty && view.status != .saving && view.pending.isEmpty {
            view.recovered = false
            timer = nil
            enqueueWrite()
        } else if timer == nil {
            let token = UUID()
            timer = token
            visit.clock.schedule(after: .seconds(1)) { [weak self] in await self?.tick(token) }
        }
    }

    func updateStatus(saved: Bool = false) {
        guard let edit, let remote else { return }
        view.dirty = !edit.text.utf8.elementsEqual(remote.text.utf8)
        if view.status != .saving {
            view.status = view.dirty ? .changed : (saved ? .saved : .clean)
        }
        // With the Machine's last text on screen there is nothing to send or lose.
        if !view.dirty && view.prompt == .conflict { view.prompt = nil }
    }

    public func requestDiscardRecovered() {
        guard state.canDiscardRecovered else { return }
        view.prompt = .discardRecovered
    }

    @discardableResult
    public func confirmDiscardRecovered(_ question: Question) async -> Answer {
        guard question.kind == .discardRecovered, question.covers(state.question) else { return .changed }
        guard state.canDiscardRecovered, let remote else { return .unavailable }
        turn += 1
        await restore(remote, landed: remotePrecedesEdit ? nil : landings, previousError: view.readError)
        return .accepted
    }

    /// Unavailable exactly while state.conflictActions gives an obstacle to reload.
    @discardableResult
    public func reload(_ question: Question) async -> Answer {
        guard question.kind == .conflict, question.covers(state.question) else { return .changed }
        guard let actions = state.conflictActions, actions.reload == nil else { return .unavailable }
        turn += 1
        // The text cannot change from here to the end.
        await reload()
        return .accepted
    }

    private func reload() async {
        view.prompt = nil
        view.reloadError = nil
        view.status = .reloading
        let landed = landings
        do {
            guard let machine = try await read() else {
                if !view.closed { view.status = .changed }
                return
            }
            guard !view.closed else { return }
            await restore(machine, landed: landed)
            // The question is gone and the text stayed. Never leave that unexplained.
            if view.status == .changed { view.reloadError = view.draftError ?? (view.copies.isEmpty ? .pending : .reconciliationRequired) }
        } catch {
            guard !view.closed else { return }
            view.readError = error
            view.status = .changed
        }
    }

    /// Stop waiting for the Machine and keep the text. The local exchange, once
    /// begun, is not interrupted. An interrupted check still has to be repeated.
    public func cancelReading() {
        guard state.canCancelReading else { return }
        interrupt()
    }

    /// Pass nil for landed when the reading was already older than some news.
    private func restore(_ machine: Edit, landed: Int?, previousError: ReadFailure? = nil) async {
        view.prompt = nil
        view.status = .reloading
        timer = nil
        await queued?.value
        await forgetOwn()
        guard view.draftError == nil, view.pending.isEmpty, view.copies.isEmpty, !view.closed else {
            // The text stays, but the Machine was read. Undoing to older content is still an edit.
            remote = machine
            remotePrecedesEdit = landings != landed
            view.status = .changed
            updateStatus()
            return
        }
        finishVerification()
        conflict = false
        exchanged = nil
        remote = machine
        remotePrecedesEdit = landings != landed
        edit = machine
        view.recovered = false
        view.readError = previousError
        view.saveError = nil
        view.reloadError = nil
        updateStatus()
    }

    /// The consent covers the text of this edition. The disk may hold a newer
    /// record, an older one, none, or a copy nobody has seen. Look before
    /// removing, but keep this opening if the disk cannot be read.
    private func forgetOwn() async {
        do { _ = try await readCopies() }
        catch { view.draftError = error; return }
        let opening = await loadDraft()
        // Another copy with exactly this text holds nothing else to decide.
        if held == nil, let opening, let copy = opening.draft, let edit,
           copy.edit.text.utf8.elementsEqual(edit.text.utf8) { show(opening) }
        await forget()
    }

    /// Copies whose fate only the person decides. Leaving keeps every record.
    var disputed: Bool { !view.copies.isEmpty || view.choiceOutcome != nil }

    /// Text that is neither on the Machine nor in a copy on this device.
    var unsavedText: Bool {
        guard let edit, needsCopy else { return false }
        let view = view
        guard !copiesUnchecked else { return true }
        let stored = view.copies.filter(outlivesItsSend).map(\.edit)
            + [held?.edit].compactMap { $0 }.filter(outlivesItsSend)
            + [storedChoice].compactMap { $0 }
        return !stored.contains { $0.text.utf8.elementsEqual(edit.text.utf8) }
    }

    /// The send that publishes a copy removes it when it ends. Equal words typed
    /// after that send left are newer than its answer, so that copy is not theirs.
    private func outlivesItsSend(_ copy: Draft) -> Bool {
        copy.pending?.publishing != true || edit == origin && continued(in: view.copies)?.reference == copy.reference
    }

    private func outlivesItsSend(_ stored: Edit) -> Bool {
        !isSent(stored) || stored.revision == edit?.revision
    }

    private func isSent(_ stored: Edit) -> Bool {
        uncertainEdit?.revision == stored.revision
            || view.pending.contains { $0.original == path && $0.revision == stored.revision }
    }

    /// Not a copy written again after the send took the first one. That one has
    /// the same revision over the version that was sent.
    private func isBeingSent(_ stored: Edit) -> Bool {
        uncertainEdit == stored
            || view.pending.contains { $0.original == path && $0.revision == stored.revision && $0.base == stored.base }
    }

    /// Always answers. It interrupts the Machine and waits only for local steps.
    public func requestClose() async {
        guard !view.closed else { return }
        let verifying = reading != nil && retryingDraft && (view.needsDraftRetry || !view.pending.isEmpty)
        await stopReading()
        guard !view.closed else { return }
        // The question must say what the device really holds.
        if sendOpen { await inactive() }
        guard !view.closed else { return }
        if disputed {
            if unsavedText { view.prompt = .leave } else { close() }
        } else if view.status == .saving || (view.dirty && !verifying) {
            view.prompt = .leave
        } else {
            await endVisit()
            if !view.closed { view.prompt = .leave }
        }
    }

    public func dismiss() {
        if view.prompt != nil { turn += 1 }
        view.prompt = nil
        closeAfterSave = false
    }

    @discardableResult
    public func discardAndClose(_ question: Question) async -> Answer {
        guard question.kind == .leave, question.covers(state.question) else { return .changed }
        if refreshing {
            await stopReading()
            // Keys and copies may have arrived during that wait.
            guard question.covers(state.question) else { return .changed }
        }
        turn += 1
        // Confirmed. A failing disk can keep an older record, never the person.
        leaving = true
        view.prompt = nil
        closeAfterSave = false
        if view.status == .saving || !view.pending.isEmpty {
            // Text in dispute has nowhere to go. Any other joins its attempt.
            await inactive()
            // The question said the text stays. If it could not be kept, ask again.
            if !question.loss.editorText, unsavedText {
                leaving = false
                view.prompt = .leave
                return .changed
            }
        } else if question.keepsCopies || leavesRecords(durable: state.durable) || leavesUnreadableCopy {
            // Only the text in memory goes. No record is touched.
        } else {
            view.status = .reloading
            timer = nil
            await queued?.value
            await forgetOwn()
        }
        view.remainder = await leftBehind()
        close()
        return .accepted
    }

    private func leavesRecords(durable: Bool) -> Bool { disputed || (view.needsDraftRetry && !view.dirty && !durable) }

    /// An unreadable record is outside the discard, even if a key returns.
    private var leavesUnreadableCopy: Bool {
        view.ownUnreadable && stored == nil && !claim.besideASend
    }

    private var leavingKeepsCopies: Bool {
        let view = view
        guard !view.closed, !copiesUnchecked else { return false }
        // Ending a send that is on its way removes the copy it publishes. Ask the
        // registry of the process only when the answer depends on it.
        var sending: Bool { view.status == .saving || claim.besideASend }
        if !view.copies.isEmpty {
            return view.copies.contains { !($0.pending != nil && sending) }
        }
        // The unreadable copy may be that one.
        if view.ownUnreadable && stored == nil { return leavesUnreadableCopy && !sending }
        if let outcome = view.choiceOutcome {
            if case .stored = outcome { return true }
            return false
        }
        guard stored != nil || !view.pending.isEmpty && view.draftError == nil else { return false }
        if stored.map(isBeingSent) ?? true, sending { return false }
        return (view.needsDraftRetry && !view.dirty && stored != edit) || view.status == .saving || !view.pending.isEmpty
    }

    /// Look at the device. A send may have consumed the copy meanwhile.
    private func leftBehind() async -> EditorState.Remainder {
        do {
            if try await !readCopies().isEmpty { return .stored }
            let inventory = try await readPending(at: path)
            return inventory.unreadable.isEmpty && inventory.unattributed.isEmpty ? .none : .unknown
        } catch { return .unknown }
    }

    /// An involuntary exit flushes first. Keep the claim on failure so the
    /// composition can still offer to copy the text or retry the write.
    public func endVisit() async {
        guard !view.closed else { return }
        // A check keeps running until the text is safe. Any other wait ends now.
        if busy && !retryingDraft { await stopReading() }
        await inactive()
        guard !view.closed else { return }
        guard !needsCopy || state.durable
                || (disputed && !unsavedText) else { return }
        let final = state
        if final.durable, final.dirty, let edit {
            // An unanswered publication can still consume the submitted copy.
            let publicationCanSettle = final.status == .saving || final.needsDraftRetry || claim.besideASend
            view.remainder = publicationCanSettle && isBeingSent(edit) ? .unknown : .stored
        }
        close()
    }

    func close() {
        view.closed = true
        interrupt()
        view.prompt = nil
        edit = nil
        view.copyOnly = []
        view.copies = []
        view.choice = nil
        remote = nil
        held = nil
        unconfirmed = nil
        chosen = nil
        tried = nil
        view.choiceOutcome = nil
        exchanged = nil
        origin = nil
        finishVerification()
        timer = nil
        claim.release()
    }
}
