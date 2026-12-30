import Drafts
import Foundation

public actor TextEditor: PrivateValue {
    let visit: EditorVisit
    let claim: Claim
    let path: Data
    let destination: Data
    private let markdown: Bool
    var view = EditorState()
    var remote: Edit?
    var edit: Edit?
    /// The only authority to replace or delete the stored copy.
    var held: Possession?
    /// A write the disk refused. Its bytes may have landed anyway.
    var unconfirmed: Written?
    // The last local edit this buffer actually continues, even through a failed load.
    var origin: Edit?
    var lineage: DraftOrigin?
    var uncertainEdit: Edit?
    var verification: PendingRef?
    var retryingDraft = false
    var conflict = false
    var closeAfterSave = false
    var refreshing = false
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

    public var state: EditorState {
        var result = view
        result.text = view.choice == .deferred ? remote?.text : edit?.text
        result.memory = view.copies.isEmpty ? nil : edit
        result.refreshing = refreshing
        result.durable = edit != nil && stored == edit
        if visit.mismatch {
            result.identityMismatch = true
            result.readError = edit == nil ? .identityMismatch : nil
            result.saveError = view.saveError == .identityMismatch ? .identityMismatch : nil
            if result.prompt == .conflict { result.prompt = nil }
        }
        return result
    }

    func read() async throws(ReadFailure) -> Edit {
        guard !visit.mismatch else { throw .identityMismatch }
        var buffer = TextBuffer()
        do throws(ReadFailure) {
            let version = try await visit.reader.read(path, into: &buffer)
            guard !visit.mismatch else { throw ReadFailure.identityMismatch }
            return try buffer.finish(version: version)
        } catch {
            if error == .identityMismatch { visit.identityChanged() }
            throw error
        }
    }

    func start() async {
        refreshing = true
        defer { refreshing = false }
        do {
            let machine = try await read()
            guard !view.closed else { return }
            view.readError = nil
            view.copyOnly = []
            remote = machine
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
            } else if view.pending.isEmpty {
                // The same text is on the Machine and on screen.
                edit = machine
                await forget()
            }
        } catch {
            view.readError = error
            if error == .missing {
                do {
                    try await inspect()
                    view.copyOnly = try await visit.drafts.copies(visit.scope, path: path)
                    view.draftError = nil
                } catch { view.draftError = error }
            }
        }
    }

    public func retryRead() async {
        guard !view.closed, !refreshing, edit == nil, !visit.mismatch,
              let error = view.readError, [.missing, .dropped, .failed].contains(error) else { return }
        await start()
    }

    public func togglePreview() {
        guard !view.closed, markdown, edit != nil else { return }
        view.previewing.toggle()
    }

    /// The range is UTF-16 in the current text. Submit each insertion separately,
    /// rightmost first for a batch. Do not normalize the rest of the buffer.
    public func replace(_ range: Range<Int>, with inserted: String) {
        guard !view.closed, !leaving, !view.confirmingStoredCopy, view.choice != .deferred, !view.previewing, view.status != .reloading,
              let next = edit?.replacing(range, with: inserted) else { return }
        edit = next
        if view.saveError != .unknown { view.saveError = nil }
        view.readError = nil
        view.reloadError = nil
        if view.prompt == .discardRecovered { view.prompt = nil }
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
    }

    public func requestDiscardRecovered() {
        guard !view.closed, view.recovered, view.status == .changed, view.pending.isEmpty else { return }
        view.prompt = .discardRecovered
    }

    public func confirmDiscardRecovered() async {
        guard !refreshing, view.prompt == .discardRecovered, view.recovered, let remote else { return }
        await restore(remote, previousError: view.readError)
    }

    public func reload() async {
        guard !refreshing, view.prompt == .conflict, !visit.mismatch, !view.closed, view.pending.isEmpty,
              view.status == .changed, view.copies.isEmpty else { return }
        view.prompt = nil
        view.reloadError = nil
        view.status = .reloading
        do {
            let machine = try await read()
            await restore(machine)
            // The question is gone and the text stayed. Never leave that unexplained.
            if view.status == .changed { view.reloadError = view.draftError ?? (view.copies.isEmpty ? .pending : .reconciliationRequired) }
        } catch {
            view.readError = error
            view.status = .changed
        }
    }

    private func restore(_ machine: Edit, previousError: ReadFailure? = nil) async {
        view.prompt = nil
        view.status = .reloading
        timer = nil
        await queued?.value
        await forgetOwn()
        guard view.draftError == nil, view.pending.isEmpty, view.copies.isEmpty, !view.closed else { view.status = .changed; return }
        finishVerification()
        conflict = false
        remote = machine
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
        do { _ = try await visit.drafts.copies(visit.scope, path: path) }
        catch { view.draftError = error; return }
        await loadDraft()
        await forget()
    }

    public func requestClose() async {
        guard !view.closed, !refreshing, view.status != .reloading else { return }
        if view.dirty || view.status == .saving || !view.copies.isEmpty {
            view.prompt = .leave
        } else {
            await endVisit()
            if !view.closed { view.prompt = .leave }
        }
    }

    public func dismiss() {
        view.prompt = nil
        closeAfterSave = false
    }

    public func discardAndClose() async {
        guard view.prompt == .leave, !view.closed else { return }
        view.prompt = nil
        closeAfterSave = false
        if !view.copies.isEmpty || (view.needsDraftRetry && !view.dirty && !state.durable) {
            // Explicitly discard the volatile buffer only. Leave all records and attempts intact.
            close()
            return
        }
        // Confirmed. A failing disk can keep an older record, never the person.
        leaving = true
        if view.status == .saving || !view.pending.isEmpty {
            await inactive()
        } else {
            view.status = .reloading
            timer = nil
            await queued?.value
            await forgetOwn()
        }
        close()
    }

    /// An involuntary exit flushes first. Keep the claim on failure so the
    /// composition can still offer to copy the text or retry the write.
    public func endVisit() async {
        guard !view.closed, !refreshing || retryingDraft, view.status != .reloading else { return }
        await inactive()
        guard (!view.dirty && (!view.needsDraftRetry || !hasLocalInput)) || state.durable else { return }
        close()
    }

    func close() {
        view.closed = true
        view.prompt = nil
        edit = nil
        view.copyOnly = []
        view.copies = []
        view.choice = nil
        remote = nil
        held = nil
        unconfirmed = nil
        origin = nil
        finishVerification()
        timer = nil
        claim.release()
    }
}
