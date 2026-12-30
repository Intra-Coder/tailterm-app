import Drafts

extension TextEditor {
    /// Refresh local authority first. A remote read must never hold the journal.
    /// Abandoning verification is a distinct action, not evidence of publication.
    public func retryDraft(abandoningVerification: Bool = false) async {
        guard !view.closed, !refreshing, view.status != .saving, view.status != .reloading,
              edit != nil, !visit.mismatch else { return }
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
        do {
            let machine = try await read()
            await enqueueLocal { editor in
                guard !editor.view.closed else { return }
                editor.refreshRemote(machine)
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
            } else if !view.dirty || current.text.utf8.elementsEqual(local.text.utf8) {
                show(opening)
                view.recovered = true
            }
        } else if generation != nil, let known = verification, known.continuesPublication, view.pending.isEmpty,
                  let sent = origin, sent.revision == known.revision, sent.base == known.base {
            // Only a published, unedited single record is consumed by finishSave.
            // A rejection keeps the record. Use the exact sent revision for size,
            // never a later buffer. This provisional base cannot unblock a save.
            adopt(Version(size: UInt64(sent.fileBytes.count), seconds: nil, sha256: known.sentHash))
        } else if generation != nil, verification == nil, view.pending.isEmpty,
                  let sent = uncertainEdit, origin == sent, let version = sent.contentVersion {
            // The key hid the reference. The submitted snapshot, unlike the
            // latest buffer, still identifies the consumed revision exactly.
            adopt(version)
        }
        updateStatus()
        await persist()
    }

    private func refreshRemote(_ machine: Edit) {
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
        let mayReplace = !hasLocalInput || (!followsPublication && view.pending.isEmpty)
        // A stored draft that matched the previous reading may not match this one.
        let keepsDraft = !view.dirty && holdsText && edit?.text.utf8.elementsEqual(machine.text.utf8) == false
        if keepsDraft { view.recovered = true }
        if mayReplace && !view.dirty && view.copies.isEmpty && !keepsDraft {
            edit = machine
        }
        remote = machine
        updateStatus()
        // The Machine can already hold our current text even if the earlier
        // publication was abandoned or someone else made the same edit.
        let settled = !view.needsDraftRetry && view.pending.isEmpty && view.copies.isEmpty
        if settled, view.dirty, edit?.fileBytes == machine.fileBytes {
            // A terminal empty line may have become the file's final newline.
            edit = machine
            updateStatus()
        }
        let reconciledClean = !view.needsDraftRetry && !view.dirty
            && view.copies.isEmpty && view.pending.isEmpty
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
