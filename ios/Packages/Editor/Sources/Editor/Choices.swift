import Drafts

extension TextEditor {
    public enum Choice: Sendable { case memory, stored(DraftCopyRef) }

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
        unconfirmed = nil
        view.copies = []
        view.choice = nil
        view.draftError = nil
    }

    public func deferChoice() {
        guard !view.closed, !view.copies.isEmpty, !refreshing else { return }
        view.choice = .deferred
    }

    public func resumeChoice() {
        guard !view.closed, view.choice == .deferred else { return }
        present(view.copies)
    }

    /// Inspection only reads state.copies and state.memory. This call confirms
    /// replacement, including deletion of the other displayed records.
    public func choose(_ choice: Choice) async {
        guard !view.closed, !refreshing, !view.copies.isEmpty, view.choice != .deferred,
              view.choice != .verifyPublication, let current = edit else { return }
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
    }

    private func confirm(_ choice: Choice, shown: [Draft], current: Edit) async {
        guard current == edit else { view.choice = .changed; return }
        do throws(DraftError) {
            let opening: DraftOpen
            switch choice {
            case .stored(let selected):
                opening = try await reconcile(shown, selected: selected)
            case .memory:
                if let origin, let source = shown.first(where: {
                    $0.reference.origin == lineage && origin.withBase($0.edit.base) == $0.edit
                }), current.base == origin.base, current.crlf == origin.crlf,
                    current.finalNewline == origin.finalNewline {
                    opening = try await reconcile(shown, selected: source.reference, continuation: current.text)
                } else if let saved = shown.first(where: { $0.matchesIndependent(current) }) {
                    // A previous choice may have committed before unlink failed.
                    opening = try await reconcile(shown, selected: saved.reference)
                } else {
                    opening = try await visit.drafts.reconcile(visit.scope, path: path,
                        seen: shown.map(\.reference), using: current)
                }
            }
            guard let resolved = opening.draft else { throw DraftError.stale }
            let chosen = resolved.edit
            // A confirmed choice replaces the old binding, never the obligation to compare.
            verification = view.abandonedVerification ? nil : resolved.pending
            uncertainEdit = nil
            lineage = resolved.reference.origin
            accept(opening)
            origin = chosen
            view.reloadError = nil
            if edit == current {
                edit = chosen
                if case .stored = choice { view.recovered = true }
            } else if case .memory = choice, let latest = edit, let newer = latest.after(chosen) {
                edit = newer.withBase(chosen.base, format: chosen)
            }
            updateStatus()
            checkConflict()
            try await inspect()
            await persist()
        } catch {
            view.draftError = error
            do {
                try await inspect()
                let copies = try await visit.drafts.copies(visit.scope, path: path)
                present(copies)
                if view.choice != .verifyPublication {
                    view.choice = error == .stale ? .changed : .failed
                }
            } catch {
                view.draftError = error
                view.choice = .failed
            }
        }
    }
}

private extension Draft {
    func matchesIndependent(_ memory: Edit) -> Bool {
        pending?.continuesPublication != true && edit.revision > memory.revision &&
        edit.base == memory.base && edit.crlf == memory.crlf && edit.finalNewline == memory.finalNewline &&
        edit.text.utf8.elementsEqual(memory.text.utf8)
    }
}
