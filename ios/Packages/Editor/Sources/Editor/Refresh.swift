import Drafts

extension TextEditor {
    /// Refresh local authority first. A remote read must never hold the journal.
    /// Abandoning verification is a distinct action, not evidence of publication.
    public func retryDraft() async { await retryDraft(abandoningVerification: false) }

    @discardableResult
    public func abandonVerification(_ question: Question) async -> Answer {
        guard question.kind == .abandonVerification, question.covers(state.abandonQuestion) else { return .changed }
        turn += 1
        await retryDraft(abandoningVerification: true)
        return .accepted
    }

    func retryDraft(abandoningVerification: Bool) async {
        guard state.canVerify else { return }
        refreshing = true
        retryingDraft = true
        view.reloadError = nil
        defer {
            refreshing = false
            retryingDraft = false
        }
        if abandoningVerification {
            // Retain the comparison obligation without retaining the sent hash.
            view.needsDraftRetry = true
            view.abandonedVerification = true
            uncertainEdit = nil
            verification = nil
        } else if !view.needsDraftRetry,
                  let known = view.pending.first(where: { $0.original == path && $0.publishing }) {
            view.needsDraftRetry = true
            verification = known
        } else if uncertainEdit != nil {
            // The content key may have hidden the attempt before the first inventory.
            view.needsDraftRetry = true
        }
        await enqueueLocal { editor in await editor.refreshLocal() }.value
        guard !view.closed else { return }
        let known = changes, landed = landings
        do {
            guard let machine = try await read() else {
                await enqueueWrite().value
                return
            }
            await enqueueLocal { editor in
                guard !editor.view.closed else { return }
                editor.refreshRemote(machine, late: editor.changes != known, news: editor.landings != landed)
                await editor.persist(current: true)
            }.value
        } catch {
            guard !view.closed else { return }
            view.readError = error
            await enqueueWrite().value
        }
    }

    private func refreshLocal() async {
        guard !view.closed else { return }
        let opening = await loadDraft()
        guard let current = edit else { return }
        if let opening, let local = opening.draft?.edit {
            if held != nil {
                // finishSave can update just the base, leaving the revision intact.
                let previous = origin
                origin = local
                lineage = opening.origin
                // Undoing without the key can also restart the revision behind the journal.
                if previous?.base != local.base || current.revision <= local.revision { adopt(local.base) }
            } else if !needsCopy || current.text.utf8.elementsEqual(local.text.utf8) {
                show(opening)
                view.recovered = true
            }
        } else { adoptConsumed(verification) }
        updateStatus()
        await persist()
    }

    private func refreshRemote(_ machine: Edit, late typed: Bool, news: Bool) {
        // Text nobody typed in follows the Machine, whatever the order.
        let late = typed || news && hasLocalInput
        view.readError = nil
        // A later edit may match the old Machine text. It still belongs
        // over the publication we are verifying, even when dirty is false.
        let followsPublication = view.needsDraftRetry
        var published = false
        if let known = verification, generation != nil, view.copies.isEmpty, !view.pending.contains(where: { $0.id == known.id }) {
            published = known.continuesPublication && known.sentHash == machine.base.sha256
            finishVerification()
        } else if verification == nil, generation != nil, view.pending.isEmpty, view.copies.isEmpty {
            // With no visible reference we can still compare the exact submitted
            // bytes. Abandoning and changing lineage both clear this snapshot.
            published = uncertainEdit?.contentVersion?.sha256 == machine.base.sha256
            finishVerification()
        }
        if view.pending.isEmpty && !view.needsDraftRetry { view.saveError = nil }
        // An untouched snapshot has no local lineage to protect, even if an
        // alias still has a pending publication or the previous read failed.
        let mayReplace = !hasLocalInput || (!followsPublication && view.pending.isEmpty && !claim.besideASend)
        // The Machine consumed the copy. Nothing else of ours can come back.
        if published && stored == nil { exchanged = nil }
        // A stored draft that matched the previous reading may not match this one.
        // Neither may text that no reading asked after it has confirmed.
        let keepsDraft = !view.dirty && (mayBeStored || hasLocalInput && remotePrecedesEdit) && edit?.text.utf8.elementsEqual(machine.text.utf8) == false
        if keepsDraft { view.recovered = true }
        // This answer was asked for before a text typed during the reading, or
        // before a send of another opening ended. A different version may not
        // replace it, and an equal one keeps its edit, or nothing would tell it
        // from the Machine's.
        if mayReplace && !late && !view.dirty && view.copies.isEmpty && !keepsDraft {
            edit = machine
        }
        remote = machine
        // Words typed from here on are still newer than what this answer knew.
        remotePrecedesEdit = late || news
        updateStatus()
        // The Machine can already hold our current text even if the earlier
        // publication was abandoned or someone else made the same edit.
        let settled = !view.needsDraftRetry && view.pending.isEmpty && view.copies.isEmpty
        if settled, view.dirty, !late, edit?.fileBytes == machine.fileBytes, !claim.besideASend {
            // A terminal empty line may have become the file's final newline.
            // With a send of another opening on its way, the file may change again.
            edit = machine
            updateStatus()
        }
        // With a send of another opening on its way, even a difference of
        // format alone waits: the draft keeps every byte.
        let reconciledClean = !view.needsDraftRetry && !view.dirty
            && view.copies.isEmpty && view.pending.isEmpty && !claim.besideASend
        if settled, !published, view.dirty, let base = edit?.base, base != machine.base,
           base.size == machine.base.size && base.sha256 == machine.base.sha256 {
            adopt(machine.base)
        }
        if published || reconciledClean {
            // Equal editor text can hide a different line separator or final newline.
            adopt(machine.base, format: reconciledClean ? machine : nil)
        }
        checkConflict()
    }

    func finishVerification() {
        verification = nil
        uncertainEdit = nil
        view.abandonedVerification = false
        view.needsDraftRetry = false
    }

    func checkConflict() {
        guard let edit, let remote else { return }
        conflict = view.dirty && (edit.base.size != remote.base.size || edit.base.sha256 != remote.base.sha256)
        let ownUpload = view.pending.contains {
            $0.original == path && $0.publishing && $0.sentHash == remote.base.sha256
        }
        if conflict && view.copies.isEmpty && !ownUpload {
            view.prompt = .conflict
        } else if view.prompt == .conflict {
            view.prompt = nil
        }
    }

    /// Use the same rule for a direct success and for a verified publication.
    func adopt(_ version: Version, format: Edit? = nil) {
        guard let latest = edit else { return }
        let updated = latest.withBase(version, format: format)
        if let stored, stored != updated {
            guard let next = updated.after(stored) else { view.draftError = .invalid; return }
            edit = next
        } else {
            edit = updated
        }
    }
}

extension Edit {
    func withBase(_ version: Version, format: Edit? = nil) -> Edit {
        Edit(text: text, crlf: format?.crlf ?? crlf, finalNewline: format?.finalNewline ?? finalNewline,
             base: version, revision: revision)
    }

    func after(_ other: Edit) -> Edit? {
        let highest = max(revision, other.revision)
        guard highest < .max else { return nil }
        return Edit(text: text, crlf: crlf, finalNewline: finalNewline, base: base, revision: highest + 1)
    }
}
