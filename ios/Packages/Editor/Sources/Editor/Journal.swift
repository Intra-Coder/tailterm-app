import Drafts
import Foundation

extension TextEditor {
    /// Record every local read, including optional probes. Callers restore
    /// confidence once they have enough information to account for the copies.
    private func readDrafts<Value>(_ read: (isolated TextEditor) async throws(DraftError) -> Value) async throws(DraftError) -> Value {
        draftReadsInProgress += 1
        defer { draftReadsInProgress -= 1 }
        do { return try await read(self) }
        catch {
            draftReadFailed = true
            throw error
        }
    }

    func readCopies() async throws(DraftError) -> [Draft] {
        try await readDrafts { editor throws(DraftError) in
            try await editor.visit.drafts.copies(editor.visit.scope, path: editor.path)
        }
    }

    func readPending(at path: Data) async throws(DraftError) -> PendingInventory {
        try await readDrafts { editor throws(DraftError) in
            try await editor.visit.drafts.pending(editor.visit.scope, destination: path)
        }
    }

    private func holds(_ origin: DraftOrigin) async throws(DraftError) -> Bool {
        try await readDrafts { editor throws(DraftError) in
            try await editor.visit.drafts.holds(origin)
        }
    }

    /// Include attempts made through another path, even if this file has no draft.
    func inspect() async throws(DraftError) {
        var pending: [PendingRef] = []
        var unreadable: [UnreadableRef] = []
        var own = false
        for name in Set([path, destination]) {
            let inventory = try await readPending(at: name)
            pending += inventory.pending.filter { !pending.contains($0) }
            if name == path { own = !inventory.own.isEmpty }
            unreadable += inventory.unreadable.filter { !unreadable.contains($0) }
            if !inventory.unattributed.isEmpty && visit.firstWarning() { view.warnUnknown = true }
        }
        // A settled send may have changed the file since the last reading.
        if view.pending.contains(where: { old in !pending.contains { $0.id == old.id } }) {
            remotePrecedesEdit = true
            landings += 1
        }
        view.pending = pending
        view.unreadable = unreadable
        view.ownUnreadable = own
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
            let opening = try await readDrafts { editor throws(DraftError) in
                try await editor.visit.drafts.load(editor.visit.scope, path: editor.path)
            }
            draftReadFailed = false
            view.draftError = nil
            return recognize(opening)
        } catch {
            view.draftError = error
            if error == .reconciliationRequired {
                do {
                    let copies = try await readCopies()
                    draftReadFailed = false
                    let hidden = await hiddenLeftovers(chosen, beside: copies)
                    landed(copies)
                    present(copies)
                    restoreOutcome(hidden: hidden)
                    if canCombine(copies), let first = copies.first {
                        let opening = try await readDrafts { editor throws(DraftError) in
                            try await editor.reconcile(copies, selected: first.reference)
                        }
                        draftReadFailed = false
                        view.draftError = nil
                        return recognize(opening)
                    }
                } catch { view.draftError = error }
            }
            // Keep the choice for retry without treating it as checked.
            if view.copies.isEmpty, chosen != nil { view.choiceOutcome = .storedUnchecked }
            return nil
        }
    }

    /// Leftovers of the choice that a missing key hides. Keep the earlier
    /// count for any leftover whose presence could not be checked.
    func hiddenLeftovers(_ chosen: Chosen?, beside copies: [Draft]) async -> Int {
        var hidden = 0
        for other in chosen?.others ?? [] where !copies.contains(where: { $0.reference.origin == other.origin }) {
            if (try? await holds(other.origin)) != false { hidden += 1 }
        }
        return hidden
    }

    /// The choice is still incomplete only if no copy appeared since.
    @discardableResult
    func restoreOutcome(hidden: Int) -> Bool {
        guard let chosen, view.copies.contains(where: { chosen.written.matches($0) }),
              view.copies.allSatisfy({ chosen.written.matches($0) || chosen.others.contains($0.reference) }) else {
            self.chosen = nil
            view.choiceOutcome = nil
            return false
        }
        view.choiceOutcome = .stored(remaining: view.copies.count - 1 + hidden)
        view.choice = .failed
        return true
    }

    /// A choice with an unknown result is on the disk after all. Continue from it.
    func landed(_ copies: [Draft]) {
        defer { tried = nil }
        guard let tried else { return }
        let written = Written(origin: tried.origin, edit: tried.edit)
        guard let copy = copies.first(where: { written.matches($0) }) else { return }
        origin = tried.edit
        lineage = tried.origin
        exchanged = tried.edit
        verification = view.abandonedVerification ? nil : copy.pending
        uncertainEdit = nil
    }

    private func recognize(_ opening: DraftOpen) -> DraftOpen {
        landed(opening.draft.map { [$0] } ?? [])
        chosen = nil
        view.choiceOutcome = nil
        let known = origin.flatMap { edit in lineage.map { Written(origin: $0, edit: edit) } }
        view.copies = []
        view.choice = nil
        held = Possession(opening, written: [known, unconfirmed])
        if let stored { exchanged = stored }
        if held == nil, let draft = opening.draft { present([draft]) } else { view.erasedEarlier = false }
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

    /// The text on screen may be a copy on the device, even one hidden by a
    /// missing key. The editor never moves the screen away from it by itself, so
    /// any other text there was put by the person.
    var mayBeStored: Bool {
        guard let edit else { return false }
        return [stored, exchanged, unconfirmed?.edit].contains { $0.map { same($0, edit) } == true }
    }

    /// An empty last line can be the final newline of the same file.
    private func same(_ one: Edit, _ other: Edit) -> Bool {
        one.text.utf8.elementsEqual(other.text.utf8) || one.fileBytes == other.fileBytes
    }

    /// Without a copy, closing would lose something. After a send without an
    /// answer even undone text is a later edit, because the Machine may no
    /// longer have it and the inventory may not show the attempt. The same goes
    /// for text that equals an answer older than itself or than a settled send,
    /// and while another opening still waits for its own.
    var needsCopy: Bool {
        guard edit != nil else { return false }
        let view = view
        return view.dirty || view.status == .saving
            || (hasLocalInput && (remotePrecedesEdit || !view.pending.isEmpty || view.needsDraftRetry || view.saveError == .unknown || claim.besideASend))
    }

    /// Pass current only right after reading the Machine. An older reading may
    /// match a draft whose text the Machine no longer has.
    func persist(current: Bool = false) async {
        await noticeConsumed()
        guard !view.closed, view.copies.isEmpty,
              let held, let edit else { return }
        if !needsCopy {
            // Redundant only against a reading made just now. A different copy
            // was replaced by the person, as mayBeStored guarantees.
            if current || stored.map({ !same($0, edit) }) == true { await forget() }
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
            exchanged = written
            draftReadFailed = false
            view.draftError = nil
        } catch let failure {
            let error = failure.draftError
            if case .read = failure { draftReadFailed = true }
            // Only a disk failure can leave the bytes behind without telling us.
            if error == .storage { unconfirmed = Written(origin: held.origin, edit: edit) }
            view.draftError = error
        }
    }

    /// A send on its way, without an answer or refused. Settling it changes the device.
    var sendOpen: Bool {
        view.status == .saving || view.saveError != nil || !view.pending.isEmpty || view.needsDraftRetry
    }

    /// Settling a send removes the record it published. Only Drafts knows, so
    /// while a send is open what this edition remembers proves nothing.
    private func noticeConsumed() async {
        guard !view.closed else { return }
        let wasUnchecked = draftReadFailed
        do throws(DraftError) {
            if !view.copies.isEmpty {
                // The check of an older send can also take a copy in dispute.
                guard view.copies.contains(where: { $0.pending?.publishing == true }) else { return }
                for copy in view.copies {
                    if try await holds(copy.reference.origin) { continue }
                    await loadDraft()
                    return
                }
                // Visible copies alone cannot settle a failed check of a hidden leftover.
                if let chosen, chosen.others.contains(where: { other in
                    !view.copies.contains { $0.reference.origin == other.origin }
                }) { return }
            } else if sendOpen, let held, let stored = held.edit {
                let ours = Written(origin: held.origin, edit: stored)
                let copies = try? await readCopies()
                if copies?.contains(where: ours.matches) != true {
                    let replaced = copies?.contains { $0.reference.origin == held.origin } == true
                    let kept = try await holds(held.origin)
                    if replaced || !kept {
                        let attempt = verification
                            ?? (uncertainEdit == nil ? view.pending.first { $0.original == path && $0.publishing } : nil)
                        if await loadDraft()?.draft == nil { adoptConsumed(attempt) }
                        return
                    }
                    // Hidden by a missing key. A write without an answer may have changed it.
                    if unconfirmed != nil { throw DraftError.unavailableNow }
                }
                // Its own send needs a comparison, so the reference must stay. A send
                // through another path only holds Save until it ends.
                if !view.pending.isEmpty, !view.pending.contains(where: { $0.original == path }) {
                    // This inventory refresh is advisory for Save.
                    do { try await inspect() } catch { return }
                }
                // Finding a record by identity cannot confirm the bytes after
                // a failed attempt to read its copy.
                guard copies != nil else { return }
            } else if sendOpen, held == nil {
                // An earlier look failed. Find the copy again, or what became of it.
                let attempt = verification
                if let opening = await loadDraft(), opening.draft == nil { adoptConsumed(attempt) }
                return
            } else if sendOpen {
                // No copy of its own, but maybe a send through another path.
                try await inspect()
            } else { return }
            draftReadFailed = false
            if wasUnchecked { view.draftError = nil }
        } catch {
            draftReadFailed = true
            view.draftError = error
        }
    }

    /// The record of the sent revision is gone. Its text is the base of what follows.
    func adoptConsumed(_ attempt: PendingRef?) {
        guard generation != nil, view.pending.isEmpty, let sent = origin else { return }
        if let attempt {
            // Only a published, unedited single record is consumed by finishSave.
            // A rejection keeps the record. Use the exact sent revision for size,
            // never a later buffer. This provisional base cannot unblock a save.
            guard attempt.continuesPublication, sent.revision == attempt.revision, sent.base == attempt.base else { return }
            adopt(Version(size: UInt64(sent.fileBytes.count), seconds: nil, sha256: attempt.sentHash))
        } else if uncertainEdit == sent, let version = sent.contentVersion {
            // The key hid the reference. The submitted snapshot, unlike the
            // latest buffer, still identifies the consumed revision exactly.
            adopt(version)
        }
    }

    func forget() async {
        guard let held, let stored = held.edit, view.pending.isEmpty, view.copies.isEmpty else { return }
        do {
            try await visit.drafts.discard(held.origin, revision: stored.revision, generation: held.generation)
            origin = nil
            exchanged = nil
            unconfirmed = nil
            await loadDraft()
            // Nothing recovered is left on screen or on the device.
            if !view.dirty, self.stored == nil, generation != nil { view.recovered = false }
        } catch {
            // The record may be gone with only the confirmation missing.
            // Never call the text durable without looking again.
            if error == .storage { await loadDraft() }
            view.draftError = error
        }
    }
}

private enum JournalFailure: Error {
    case read(DraftError), write(DraftError)

    var draftError: DraftError {
        switch self {
        case .read(let error), .write(let error): error
        }
    }
}

private extension DraftStore {
    // Stay on the DraftStore actor from comparison through store. finishSave
    // either rebases our new revision afterwards or already rebased its parent.
    func writeJournal(_ edit: Edit, generation: DraftGeneration, scope: DraftScope,
                      path: Data, continuing origin: Edit?) throws(JournalFailure) -> (Edit, DraftOrigin) {
        var next = edit
        if let origin, origin.base == edit.base {
            do {
                if let disk = try copies(scope, path: path).first?.edit,
                   disk.base != origin.base, origin.withBase(disk.base) == disk {
                    next = edit.withBase(disk.base)
                }
            } catch { throw .read(error) }
        }
        do { return try (next, store(next, generation: generation)) }
        catch { throw .write(error) }
    }
}
