import Drafts
import Foundation

extension TextEditor {
    public func saveAndClose() async {
        guard view.prompt == .leave, state.canSaveAndClose else { return }
        view.prompt = nil
        closeAfterSave = true
        if view.status != .saving { await save() }
    }

    public func resolveConflict() async {
        guard view.prompt == .conflict, conflict, state.canSave, !refreshing else { return }
        await submit(.resolveConflict)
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
                stopSaving()
                return
            }
            let request = SaveRequest(intent: intent, path: path, destination: destination, edit: sent, generation: generation)
            do {
                let version = try await visit.saver.save(request)
                guard !view.closed else { return }
                if visit.mismatch {
                    await failed(.identityMismatch)
                    return
                }
                conflict = false
                await saved(sent, version: version)
            } catch {
                if error == .unknown { uncertainEdit = sent }
                await failed(error)
                return
            }
            guard closeAfterSave, !view.closed, !visit.mismatch, view.draftError == nil else { return }
            if !view.dirty {
                close()
                return
            }
        } while state.canSave
        closeAfterSave = false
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

    private func saved(_ sent: Edit, version: Version) async {
        finishVerification()
        timer = nil
        await enqueueLocal { editor in
            guard !editor.view.closed else { return }
            await editor.loadDraft()
            editor.origin = editor.stored
            editor.lineage = editor.held?.origin
            editor.remote = Edit(text: sent.text, crlf: sent.crlf, finalNewline: sent.finalNewline,
                                 base: version, revision: sent.revision)
            editor.adopt(version)
            editor.view.recovered = false
            editor.view.status = .clean
            editor.updateStatus(saved: true)
            await editor.persist(current: true)
        }.value
    }
}
