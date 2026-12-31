import Access
import Drafts
import Editor
import FileBrowser
import FileListing
import Foundation
import Machines
import Observation
import SFTPTransfers
import Synchronization
import Transfers

/// All file surfaces borrow this slot. A departed connection never becomes a
/// fallback for an operation on the next one.
final class FilesChannels: Sendable {
    private struct Slot: Sendable {
        var channels: FileChannels?
        var end: VisitEnd = .dropped
    }

    private let slot = Mutex(Slot())

    var current: FileChannels? { slot.withLock { $0.channels } }
    var end: VisitEnd { slot.withLock { $0.end } }

    func install(_ channels: FileChannels) {
        slot.withLock { $0.channels = channels }
    }

    @discardableResult
    func retire(_ old: FileChannels, reason: VisitEnd) -> Bool {
        slot.withLock {
            guard $0.channels === old else { return false }
            $0.channels = nil
            $0.end = reason
            return true
        }
    }
}

@MainActor @Observable
final class FilesContent {
    let transfersStorage = TransferStorage.shared
    private(set) var transfer: TransferPresentation?
    private(set) var editor: EditorSession?
    private(set) var saveState: FilesSaveState?
    private(set) var preview: PreviewSession?
    private(set) var opening = false
    private(set) var linked = false
    private(set) var returnNotice: String?
    var expanded = false

    @ObservationIgnored var reconnect: Transfers.Reconnect?
    @ObservationIgnored var identityChanged: (() async -> Void)?
    @ObservationIgnored private var openingTask: Task<Void, Never>?
    @ObservationIgnored private var previewClosing: Task<Void, Never>?
    private let channels = FilesChannels()
    private let trust: TrustStore
    private let device: DeviceStorage
    private let scene: UUID
    private var identity: Identity?
    private var editorVisit: EditorVisit?
    private var finished = false
    private var invalidIdentity = false
    private var openingID: UUID?

    private struct Identity: Equatable {
        let machine: MachineID
        let epoch: MachineEpoch
        let key: HostKeyBlob

        init(_ link: AuthenticatedLink) {
            machine = link.machine
            epoch = link.epoch
            key = link.key
        }
    }

    init(trust: TrustStore, device: DeviceStorage, scene: UUID) {
        self.trust = trust
        self.device = device
        self.scene = scene
    }

    var hasForegroundFile: Bool { opening || editor != nil || transfer?.presented == true }

    private var adapter: SFTPTransfers { SFTPTransfers { [channels] in channels.current } }

    func install(_ next: FileChannels) async -> Bool {
        guard !finished, !invalidIdentity, !Task.isCancelled else { return false }
        let proposed = Identity(next.link)
        if let identity, identity != proposed {
            await invalidateIdentity()
            return false
        }
        let cache = await transfersStorage.cache
        guard !finished, !invalidIdentity, !Task.isCancelled, channels.current == nil else { return false }
        if transfer == nil {
            let visit = Transfers(cache: cache, reconnect: { [weak self] report in
                guard let reconnect = await self?.reconnect else { return .failure(.cancelled) }
                return await reconnect(report)
            }, identityChanged: { [weak self] in
                await self?.transferIdentityChanged()
            }, source: adapter.source)
            transfer = TransferPresentation(visit: visit)
        }
        identity = proposed
        channels.install(next)
        linked = true
        if let preview { Task { await preview.reconnect() } }
        return true
    }

    func ended(_ old: FileChannels, reason: VisitEnd) async {
        guard channels.retire(old, reason: reason) else { return }
        linked = false
        if reason == .identityMismatch || reason == .machineRemoved {
            await invalidateIdentity()
        } else {
            await transfer?.visit.send(.ended(reason))
        }
    }

    func invalidateIdentity() async {
        guard !invalidIdentity else { return }
        invalidIdentity = true
        if let old = channels.current { channels.retire(old, reason: .identityMismatch) }
        linked = false
        stopOpening()
        saveState?.decide(false)
        editorVisit?.identityChanged()
        if let editor, editor.filesPreviewVisible { editor.togglePreview() }
        editor?.endFilesVisit()
        closePreview()
        await transfer?.visit.send(.ended(.identityMismatch))
    }

    // Transfers may detect a changed key before the FileBrowser observer does.
    // Ask the owner to end the link outside the event that the transfer awaits.
    private func transferIdentityChanged() {
        let tell = !invalidIdentity
        Task { [weak self] in
            guard let self else { return }
            await invalidateIdentity()
            if tell { await identityChanged?() }
        }
    }

    func open(_ intent: FileIntent, machine: String) {
        guard !finished, !invalidIdentity, !hasForegroundFile else { return }
        returnNotice = nil
        guard intent.action == .editText else {
            transfer?.open(intent)
            return
        }
        guard let link = channels.current?.link else { return }
        let request = UUID()
        openingID = request
        opening = true
        openingTask = Task { [weak self] in
            await self?.openEditor(intent, machine: machine, link: link, request: request)
        }
    }

    private func openEditor(_ intent: FileIntent, machine: String, link: AuthenticatedLink, request: UUID) async {
        defer {
            if openingID == request { stopOpening() }
        }
        let drafts: DraftStore
        let scope: DraftScope
        let attempt: TrustAttempt
        do {
            attempt = try await trust.begin(for: link.machine, scene: scene)
            let standing = try await trust.standing(of: attempt)
            guard standing.epoch == link.epoch, standing.keys.contains(link.key) else {
                await invalidateIdentity()
                await identityChanged?()
                return
            }
            scope = DraftScope(attempt)
            drafts = try await EditorDrafts.open(on: device)
        } catch {
            if openingID == request { returnNotice = "Não foi possível acessar as cópias deste aparelho." }
            return
        }
        await previewClosing?.value
        guard openingID == request, !Task.isCancelled, !finished, !invalidIdentity,
              channels.current?.link === link else { return }

        let file = EditorSession.File(name: intent.entry.component, machine: machine, path: Data(intent.entry.bytes),
                                      destination: Data(intent.destination.bytes), size: intent.size, scene: scene)
        let saveState = FilesSaveState()
        let remote = FilesEditorTransport(channels: channels, destination: file.destination, drafts: drafts,
                                          trust: trust, attempt: attempt, saveState: saveState)
        let visit = EditorVisit(scope: scope, drafts: drafts, reader: remote, saver: remote)
        let markdown = String(decoding: intent.destination.bytes.suffix(3), as: UTF8.self).lowercased() == ".md"
        if markdown, let transfer {
            preview = PreviewSession(path: intent.destination, machineName: machine,
                                     downloads: adapter.previews(for: transfer.visit))
        }
        editorVisit = visit
        let session = EditorSession(file: file, visit: visit, actions: .init(closed: { [weak self] notice in
            self?.editorClosed(notice)
        }, verify: { reference in
            await remote.verify(reference, path: file.path)
        }, reservation: { saveState.reservation }), startsInPreview: preview != nil)
        saveState.stillShows = { [weak session] text in
            guard let session, !session.finished, let state = session.state,
                  !state.identityMismatch, let current = state.text else { return false }
            return current.utf8.elementsEqual(text.utf8)
        }
        self.saveState = saveState
        editor = session
    }

    @discardableResult
    func back() -> Bool {
        if opening {
            stopOpening()
            return true
        }
        if let editor {
            editor.close()
            return true
        }
        return transfer?.back() == true
    }

    func close() {
        guard !finished else { return }
        finished = true
        if let old = channels.current { channels.retire(old, reason: .cancelled) }
        linked = false
        stopOpening()
        saveState?.decide(false)
        editor?.endFilesVisit()
        closePreview()
        if let visit = transfer?.visit { Task { await visit.send(.close) } }
    }

    private func stopOpening() {
        openingID = nil
        opening = false
        openingTask?.cancel()
        openingTask = nil
    }

    private func editorClosed(_ notice: String?) {
        saveState?.decide(false)
        saveState = nil
        editor = nil
        editorVisit = nil
        returnNotice = notice
        expanded = false
        closePreview()
    }

    private func closePreview() {
        guard let preview else { return }
        self.preview = nil
        previewClosing = Task { [weak self] in
            if await preview.close(), self?.returnNotice == nil {
                self?.returnNotice = "Uma cópia temporária ficou neste aparelho."
            }
        }
    }
}
