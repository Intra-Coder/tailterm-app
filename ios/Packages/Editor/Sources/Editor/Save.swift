import Drafts
import Foundation

extension TextEditor {
    @discardableResult
    public func saveAndClose(_ question: Question) async -> Answer {
        guard question.kind == .leave, question.covers(state.question) else { return .changed }
        guard state.canSaveAndClose else { return .unavailable }
        turn += 1
        view.prompt = nil
        closeAfterSave = true
        if view.status != .saving { await save() }
        return .accepted
    }

    /// Overwrite. Unavailable exactly while state.conflictActions gives an obstacle.
    @discardableResult
    public func resolveConflict(_ question: Question) async -> Answer {
        guard question.kind == .conflict, question.covers(state.question) else { return .changed }
        guard let actions = state.conflictActions, actions.overwrite == nil, conflict, state.canSave else { return .unavailable }
        turn += 1
        await submit(.resolveConflict)
        return .accepted
    }

    public func save() async {
        guard state.canSave, !refreshing else { return }
        // An opening may have recovered a draft whose publication was
        // settled before this process existed. Check against this opening.
        if view.recovered && !conflict { checkConflict() }
        if conflict {
            view.prompt = .conflict
            closeAfterSave = false
            return
        }
        await submit(.save)
    }

    private func submit(_ intent: SaveRequest.Intent) async {
        repeat {
            view.status = .saving
            view.prompt = nil
            view.saveError = nil
            await inactive()
            do { try await inspect() }
            catch { view.draftError = error }
            guard !view.closed, state.canSaveAndClose, let generation, let sent = edit else {
                // Nothing was sent. The question comes back, now with the reason.
                if !view.closed { view.prompt = closeAfterSave ? .leave : intent == .resolveConflict ? .conflict : nil }
                stopSaving()
                return
            }
            let request = SaveRequest(intent: intent, path: path, destination: destination, edit: sent, generation: generation)
            uncertainEdit = sent
            let known = changes, landed = landings
            claim.beginSend()
            do {
                let version = try await visit.saver.save(request)
                await tellSuccessors()
                guard !view.closed else { return }
                if visit.mismatch {
                    // It landed all the same. The last reading is older than that.
                    remotePrecedesEdit = true
                    await failed(.identityMismatch)
                    return
                }
                conflict = false
                await saved(sent, version: version, known: known, landed: landed)
            } catch {
                await tellSuccessors()
                guard !view.closed else { return }
                if error != .unknown { uncertainEdit = nil }
                await failed(error)
                return
            }
            if visit.mismatch { closeAfterSave = false }
            guard closeAfterSave, !view.closed else { return }
            if !view.dirty, await finishClosing(known: known) { return }
        } while view.draftError == nil && state.canSave
        closeAfterSave = false
    }

    /// Nothing is left to send. Words that came back to the sent ones after the
    /// send may no longer be on the Machine, so a copy of them stays. False when
    /// the person typed something else meanwhile, which goes in another send.
    func finishClosing(known: Int) async -> Bool {
        if changes != known { remotePrecedesEdit = true }
        if needsCopy && !state.durable { await inactive() }
        guard closeAfterSave, !view.closed else { return true }
        if view.dirty { return false }
        closeAfterSave = false
        guard !needsCopy || state.durable else {
            view.prompt = .leave
            return true
        }
        guard view.draftError == nil else { return true }
        if needsCopy { view.remainder = .stored }
        close()
        return true
    }

    /// The file of this send may be open again, through this path or another.
    private func tellSuccessors() async {
        var told: [TextEditor] = []
        while case let next = claim.endSend(told: told), !next.isEmpty {
            for editor in next { await editor.sendLanded() }
            told += next
        }
    }

    /// The file may have changed, even if this device never showed that send.
    private func sendLanded() async {
        guard !view.closed else { return }
        remotePrecedesEdit = true
        landings += 1
        await inactive()
    }

    private func stopSaving() {
        closeAfterSave = false
        view.status = .clean
        updateStatus()
    }

    private func failed(_ failure: SaveFailure) async {
        guard !view.closed else { return }
        if failure == .identityMismatch { visit.identityChanged() }
        view.saveError = failure
        if failure == .conflict {
            conflict = true
            view.prompt = .conflict
        }
        stopSaving()
        // The journal must see the attempt, or it drops text undone during the upload.
        try? await inspect()
        await inactive()
        do { try await inspect() }
        catch { view.draftError = error }
    }

    private func saved(_ sent: Edit, version: Version, known: Int, landed: Int) async {
        finishVerification()
        timer = nil
        await enqueueLocal { editor in
            guard !editor.view.closed else { return }
            await editor.loadDraft()
            editor.origin = editor.stored
            editor.exchanged = editor.stored
            editor.lineage = editor.held?.origin
            // This answer proves nothing about a text typed after the send. If
            // another send ended meanwhile, not even about the text it sent,
            // which goes on as an edit over what was on the Machine.
            let news = editor.landings != landed
            editor.remote = Edit(text: sent.text, crlf: sent.crlf, finalNewline: sent.finalNewline,
                                 base: version, revision: news ? 0 : sent.revision)
            editor.remotePrecedesEdit = news || editor.changes != known
            editor.adopt(version)
            editor.view.recovered = false
            editor.view.status = .clean
            editor.updateStatus(saved: true)
            await editor.persist(current: true)
        }.value
    }
}
