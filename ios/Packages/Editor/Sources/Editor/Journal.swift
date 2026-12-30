import Drafts
import Foundation

extension TextEditor {
    /// Include attempts made through another path, even if this file has no draft.
    func inspect() async throws(DraftError) {
        var pending: [PendingRef] = []
        var unreadable: [UnreadableRef] = []
        for name in Set([path, destination]) {
            let inventory = try await visit.drafts.pending(visit.scope, destination: name)
            pending += inventory.pending.filter { !pending.contains($0) }
            unreadable += inventory.unreadable.filter { !unreadable.contains($0) }
            if !inventory.unattributed.isEmpty && visit.firstWarning() { view.warnUnknown = true }
        }
        view.pending = pending
        view.unreadable = unreadable
    }

    /// Read what is stored without taking over a copy of unknown origin. That
    /// one goes to the choice, unless the caller puts it on screen with show.
    @discardableResult
    func loadDraft() async -> DraftOpen? {
        held = nil
        view.copies = []
        view.choice = nil
        do {
            try await inspect()
            let opening = try await visit.drafts.load(visit.scope, path: path)
            view.draftError = nil
            return recognize(opening)
        } catch {
            view.draftError = error
            if error == .reconciliationRequired {
                do {
                    let copies = try await visit.drafts.copies(visit.scope, path: path)
                    present(copies)
                    if canCombine(copies), let first = copies.first {
                        let opening = try await reconcile(copies, selected: first.reference)
                        view.draftError = nil
                        return recognize(opening)
                    }
                } catch { view.draftError = error }
            }
            return nil
        }
    }

    private func recognize(_ opening: DraftOpen) -> DraftOpen {
        let known = origin.flatMap { edit in lineage.map { Written(origin: $0, edit: edit) } }
        view.copies = []
        view.choice = nil
        held = Possession(opening, written: [known, unconfirmed])
        if held == nil, let draft = opening.draft { present([draft]) }
        return opening
    }

    /// The stored copy becomes the text in the editor, in this same turn.
    func show(_ opening: DraftOpen) {
        guard let draft = opening.draft else { return }
        accept(opening)
        edit = draft.edit
        origin = draft.edit
        lineage = opening.origin
    }

    func tick(_ token: UUID) async {
        guard timer == token, !view.closed else { return }
        await inactive()
    }

    public func inactive() async {
        guard !view.closed else { return }
        timer = nil
        await enqueueWrite().value
    }

    /// Only the journal waits for earlier disk work. Keystrokes update the
    /// in-memory Edit immediately, including while a previous write is suspended.
    @discardableResult
    func enqueueWrite() -> Task<Void, Never> {
        enqueueLocal { editor in await editor.persist() }
    }

    /// Keep a local re-open and the corresponding write in one queue position.
    /// No operation in this queue may wait on the Machine.
    func enqueueLocal(_ operation: @escaping @Sendable (isolated TextEditor) async -> Void) -> Task<Void, Never> {
        let previous = queued
        let next = Task {
            await previous?.value
            await operation(self)
        }
        queued = next
        return next
    }

    // A verification for an alias can block a clean opening. It does not
    // turn the unedited Machine snapshot into local input.
    var hasLocalInput: Bool { origin != nil || edit != remote }

    /// The text on screen is exactly the stored one.
    var holdsText: Bool {
        guard let edit, let stored else { return false }
        return stored.text.utf8.elementsEqual(edit.text.utf8)
    }

    /// Pass current only right after reading the Machine. An older reading may
    /// match a draft whose text the Machine no longer has.
    func persist(current: Bool = false) async {
        guard !view.closed, view.copies.isEmpty,
              let held, let edit else { return }
        // After a send without an answer an attempt may exist that the inventory
        // did not show. Undone text is then still a later edit.
        if !view.dirty && view.status != .saving &&
            (!hasLocalInput || (view.pending.isEmpty && !view.needsDraftRetry && view.saveError != .unknown)) {
            if current || !holdsText { await forget() }
            return
        }
        guard stored != edit else { return }
        do {
            let publishing = view.status == .saving || view.saveError == .unknown ||
                !view.pending.isEmpty || view.needsDraftRetry
            let (written, record) = try await visit.drafts.writeJournal(edit, generation: held.generation,
                scope: visit.scope, path: path, continuing: publishing ? origin : nil)
            // Keystrokes during the write also descend from the settled base.
            if written.base != edit.base { self.edit = self.edit?.withBase(written.base) }
            lineage = record
            origin = written
            unconfirmed = nil
            self.held?.wrote(written)
            view.draftError = nil
        } catch {
            // Only a disk failure can leave the bytes behind without telling us.
            if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }
            view.draftError = error
        }
    }

    func forget() async {
        guard let held, let stored = held.edit, view.pending.isEmpty, view.copies.isEmpty else { return }
        do {
            try await visit.drafts.discard(held.origin, revision: stored.revision, generation: held.generation)
            origin = nil
            unconfirmed = nil
            await loadDraft()
        } catch {
            // The record may be gone with only the confirmation missing.
            // Never call the text durable without looking again.
            if error == .storage { await loadDraft() }
            view.draftError = error
        }
    }
}

private extension DraftStore {
    // Stay on the DraftStore actor from comparison through store. finishSave
    // either rebases our new revision afterwards or already rebased its parent.
    func writeJournal(_ edit: Edit, generation: DraftGeneration, scope: DraftScope,
                      path: Data, continuing origin: Edit?) throws(DraftError) -> (Edit, DraftOrigin) {
        var next = edit
        if let origin, origin.base == edit.base,
           let disk = try copies(scope, path: path).first?.edit,
           disk.base != origin.base, origin.withBase(disk.base) == disk {
            next = edit.withBase(disk.base)
        }
        return try (next, store(next, generation: generation))
    }
}
