import Drafts

extension TextEditor {
    public enum Choice: Sendable, Equatable { case memory, stored(DraftCopyRef) }

    /// Copies in dispute belong to nobody until the person chooses.
    func present(_ copies: [Draft]) {
        held = nil
        view.copies = copies
        let publications = copies.compactMap(\.pending).filter(\.publishing)
        view.choice = Set(publications.map(\.id)).count > 1 ? .verifyPublication : .required
    }

    func canCombine(_ copies: [Draft]) -> Bool {
        guard copies.count > 1, let first = copies.first, view.pending.isEmpty,
              !view.dirty || edit?.text.utf8.elementsEqual(first.edit.text.utf8) == true else { return false }
        return copies.allSatisfy { $0.pending == nil && $0.edit.text.utf8.elementsEqual(first.edit.text.utf8) }
    }

    func reconcile(_ copies: [Draft], selected: DraftCopyRef,
                   continuation: String? = nil) async throws(DraftError) -> DraftOpen {
        try await visit.drafts.reconcile(visit.scope, path: path, seen: copies.map(\.reference),
                                         keeping: selected, continuation: continuation)
    }

    func accept(_ opening: DraftOpen) {
        held = Possession(shown: opening)
        exchanged = stored
        unconfirmed = nil
        view.copies = []
        view.choice = nil
        view.draftError = nil
    }

    public func deferChoice() {
        guard state.canDefer else { return }
        interrupt()
        view.choice = .deferred
    }

    public func resumeChoice() {
        guard state.canResume else { return }
        present(view.copies)
    }

    /// Inspection only reads state.copies and state.memory. This call confirms
    /// replacement, including deletion of the other displayed records.
    /// The question holds what the person saw: the copies, the text in the
    /// editor and what would be lost. Any other set or text answers changed.
    @discardableResult
    public func choose(_ question: Question) async -> Answer {
        guard case .choice(let choice) = question.kind else { return .unavailable }
        guard question.covers(state.question(choosing: choice)) else { return refuse(question) }
        if refreshing {
            await stopReading()
            // Keys and copies may have arrived during that wait.
            guard question.covers(state.question(choosing: choice)) else { return refuse(question) }
        }
        guard let current = edit else { return refuse(question) }
        turn += 1
        refreshing = true
        if case .stored = choice { view.confirmingStoredCopy = true }
        defer {
            view.confirmingStoredCopy = false
            refreshing = false
        }
        let shown = view.copies
        await enqueueLocal { editor in
            await editor.confirm(choice, shown: shown, current: current)
        }.value
        return view.choice == .changed ? .changed : .accepted
    }

    /// Nothing was touched. The next confirmation shows what there is now.
    private func refuse(_ question: Question) -> Answer {
        if question.editor == id, state.canChoose {
            view.choice = .changed
            if view.choiceOutcome == nil { view.choiceOutcome = .nothingStored }
        }
        return .changed
    }

    /// The displayed copy that the text in the editor continues, if any.
    func continued(in shown: [Draft]) -> Draft? {
        guard let origin, let lineage, let edit, edit.base == origin.base, edit.crlf == origin.crlf,
              edit.finalNewline == origin.finalNewline else { return nil }
        return shown.first { Written(origin: lineage, edit: origin).matches($0) }
    }

    private func confirm(_ choice: Choice, shown: [Draft], current: Edit) async {
        let earlier = chosen, before = view.choiceOutcome
        chosen = nil
        guard current == edit else {
            view.choice = .changed
            view.choiceOutcome = .nothingStored
            return
        }
        let seen = shown.map(\.reference)
        do throws(DraftError) {
            let result: DraftChoice = switch choice {
            case .stored(let selected):
                try await visit.drafts.choose(visit.scope, path: path, seen: seen, keeping: selected)
            case .memory:
                if let source = continued(in: shown) {
                    try await visit.drafts.choose(visit.scope, path: path, seen: seen,
                                                  keeping: source.reference, continuation: current.text)
                } else {
                    try await visit.drafts.choose(visit.scope, path: path, seen: seen, using: current)
                }
            }
            await finish(result, choice: choice, current: current)
        } catch {
            // Drafts throws only before the first write.
            view.draftError = error
            do {
                try await inspect()
                let copies = try await readCopies()
                draftReadFailed = false
                let hidden = await hiddenLeftovers(earlier, beside: copies)
                present(copies)
                // What an earlier attempt stored stays stored.
                if let earlier, earlier.copy.edit.text.utf8.elementsEqual(current.text.utf8) {
                    chosen = earlier
                    if restoreOutcome(hidden: hidden) { return }
                }
                if view.choice != .verifyPublication {
                    view.choice = error == .stale ? .changed : .failed
                }
            } catch {
                view.draftError = error
                view.choice = .failed
                // Nothing could be read, so nothing disproves the earlier result.
                if let earlier, let before, earlier.copy.edit.text.utf8.elementsEqual(current.text.utf8) {
                    chosen = earlier
                    view.choiceOutcome = before
                    return
                }
            }
            view.choiceOutcome = .nothingStored
        }
    }

    private func finish(_ result: DraftChoice, choice: Choice, current: Edit) async {
        view.reloadError = nil
        var failure: DraftError?
        if case .done = result { view.erasedEarlier = false } else { view.erasedEarlier = true }
        draftReadFailed = false
        switch result {
        case .done(let opening):
            guard let draft = opening.draft else { return assertionFailure("A finished choice has a copy") }
            bind(ChosenCopy(origin: opening.origin, edit: draft.edit, pending: draft.pending), choice, current)
            accept(opening)
            view.choiceOutcome = nil
        case .leftovers(let copy, let copies, let error):
            // The decision is on the disk. Repeating it must start from there.
            bind(copy, choice, current)
            present(copies)
            chosen = Chosen(copy: copy, others: Set(copies.map(\.reference)))
            view.choiceOutcome = .stored(remaining: copies.count - 1)
            if view.choice != .verifyPublication { view.choice = .failed }
            failure = error
        case .unread(let copy, let error):
            draftReadFailed = true
            bind(copy, choice, current)
            present([])
            view.choice = nil
            chosen = Chosen(copy: copy, others: [])
            view.choiceOutcome = .storedUnchecked
            failure = error
        case .unknown(let copy, let error):
            draftReadFailed = true
            if case .memory = choice {
                tried = copy
                exchanged = copy.edit
            }
            present([])
            view.choice = nil
            view.choiceOutcome = .unknown
            failure = error
        }
        view.draftError = failure
        updateStatus()
        checkConflict()
        do { try await inspect() }
        catch { view.draftError = error; if !disputed { view.choiceOutcome = .storedUnchecked } }
        if failure == nil { await persist() }
    }

    private func bind(_ copy: ChosenCopy, _ choice: Choice, _ current: Edit) {
        let chosen = copy.edit
        // A confirmed choice replaces the old binding, never the obligation to compare.
        verification = view.abandonedVerification ? nil : copy.pending
        uncertainEdit = nil
        lineage = copy.origin
        origin = chosen
        exchanged = chosen
        if edit == current {
            edit = chosen
            if case .stored = choice { view.recovered = true }
        } else if case .memory = choice, let latest = edit, let newer = latest.after(chosen) {
            edit = newer.withBase(chosen.base, format: chosen)
        }
    }
}

/// A stored choice and the copies that were still beside it.
struct Chosen {
    let copy: ChosenCopy
    let others: Set<DraftCopyRef>
    var written: Written { Written(origin: copy.origin, edit: copy.edit) }
}
