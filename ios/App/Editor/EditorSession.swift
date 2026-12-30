import Drafts
import Editor
import Foundation
import Observation
import UIKit

/// A route owns this object for the whole opening, including layout changes.
@MainActor @Observable
final class EditorSession {
    struct File {
        let name: String
        let machine: String
        let path: Data
        let destination: Data
        let size: UInt64?
        let scene: UUID
    }

    struct Actions {
        var closed: (String?) -> Void
        var showScene: ((UUID) -> Void)?
        var openOther: ((Data) -> Void)?
        var settings: (() -> Void)?
        var identityDetails: (() -> Void)?
        var verify: ((PendingRef) async -> Verification)?
        var reservation: () -> Reservation? = { nil }
        var interrupted: () -> Bool = { false }
        var savingAvailable = true
    }

    enum Verification: Equatable {
        case sent, previous, different, failed(String)
    }

    enum Reservation {
        case waiting
        case held(folder: String, lock: String)
    }

    enum Response {
        case leave, saveAndClose, reload, overwrite, discardRecovered, choose, abandon
    }

    struct Confirmation: Identifiable {
        let id = UUID()
        let question: Question
        var leftovers = false
        var allLeftoversVisible = false
    }

    let file: File
    let actions: Actions
    let input: EditorInput?
    private let editor: Editor.TextEditor?
    private(set) var state: EditorState?
    private(set) var refused: ReadFailure?
    private(set) var otherScene: UUID?
    private(set) var reservation: Reservation?
    private(set) var verification: Verification?
    private(set) var verifying = false
    private(set) var choiceChanged: (Question.Change, Bool)?
    private(set) var leaveTextChanged = false
    private(set) var actionRefused = false
    private(set) var saveAndCloseRefused = false
    private(set) var typed = false
    private(set) var finished = false
    private var endingFilesVisit = false
    private var keptOnForcedExit = false
    private(set) var filesPreviewVisible = false
    let hasFilesPreview: Bool
    var previewPosition = 0
    var noticeCollapsed = false
    var choosing = false
    var conflictVisible = true
    var confirmation: Confirmation?

    @ObservationIgnored private var started = false
    @ObservationIgnored private var answering = false
    @ObservationIgnored private var answeringLeave = false
    @ObservationIgnored private var savingToClose = false
    @ObservationIgnored private var verifyTask: Task<Void, Never>?
    @ObservationIgnored private var verifyID: UUID?
    @ObservationIgnored private var flushTask: Task<Void, Never>?

    init(file: File, visit: EditorVisit, actions: Actions, startsInPreview: Bool = false) {
        self.file = file
        self.actions = actions
        hasFilesPreview = startsInPreview
        filesPreviewVisible = startsInPreview
        switch visit.begin(path: file.path, destination: file.destination, listedSize: file.size, scene: file.scene) {
        case .opened(let editor):
            self.editor = editor
            input = EditorInput(editor: editor)
        case .refused(let error):
            editor = nil
            input = nil
            refused = error
        case .focus(let scene):
            editor = nil
            input = nil
            otherScene = scene
        }
        input?.changed = { [weak self] state in
            guard let self else { return }
            if self.pending, !self.verifying { self.noticeCollapsed = true }
            self.leaveTextChanged = false
            self.typed = true
            self.actionRefused = false
            self.update(state, fromInput: true)
        }
        input?.save = { [weak self] in self?.save() }
        refresh()
    }

    var pending: Bool {
        guard let state else { return false }
        return !state.pending.isEmpty || state.needsDraftRetry || state.saveError == .unknown
    }

    var otherPath: Data? {
        guard let state, !state.pending.contains(where: { $0.original == file.path }) else { return nil }
        return state.pending.first?.original
    }

    func observe() async {
        if editor != nil, !started {
            started = true
            run { await $0.load() }
        }
        // The package exposes snapshots. Sample them while the route is visible
        // for state changes from the remote operation and the local journal.
        while !Task.isCancelled, !finished {
            refresh()
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return }
        }
    }

    func refresh() {
        if let snapshot = snapshot() { update(snapshot) }
    }

    func lastReadText() -> String? {
        editor?.assumeIsolated { $0.lastReadText }
    }

    private func snapshot() -> EditorState? {
        editor?.assumeIsolated { $0.state }
    }

    private func update(_ next: EditorState, fromInput: Bool = false) {
        if next.closed {
            complete(next)
            return
        }
        if next.choice == .required, state?.choice == nil, !typed { choosing = true }
        if next.saveError != state?.saveError, next.saveError != nil {
            noticeCollapsed = false
            if next.saveError == .conflict { conflictVisible = true }
        }
        if next.choice == nil || next.choice == .deferred { choosing = false }
        if hasFilesPreview, let before = state?.text, let after = next.text,
           !before.utf8.elementsEqual(after.utf8), let change = EditorInputChange.difference(from: before, to: after) {
            if previewPosition >= change.range.upperBound {
                previewPosition += change.text.utf16.count - change.range.count
            } else if previewPosition >= change.range.lowerBound {
                previewPosition = change.range.lowerBound
            }
        }
        state = next
        reservation = actions.reservation()
        if !fromInput { input?.display(next) }
        if endingFilesVisit { input?.view.isEditable = false }
        if savingToClose, !answering, !answeringLeave, !next.closingAfterSave {
            savingToClose = false
            if next.prompt == nil && next.saveError == nil && !next.identityMismatch { close() }
        }
    }

    private func complete(_ final: EditorState? = nil) {
        guard !finished else { return }
        finished = true
        state = nil
        confirmation = nil
        input?.view.isEditable = false
        input?.view.resignFirstResponder()
        input?.view.text = ""
        input?.view.undoManager?.removeAllActions()
        let notice: String?
        switch final?.remainder {
        case .stored?:
            notice = savingToClose
                ? "\(file.name) foi salvo\nUma cópia do seu texto ficou neste aparelho. Ela será conferida quando você abrir o arquivo de novo."
                : "Uma cópia de \(file.name) ficou neste aparelho."
        case .unknown?: notice = "Pode ter ficado uma cópia de \(file.name) neste aparelho."
        case .none?, nil: notice = keptOnForcedExit ? "Uma cópia de \(file.name) ficou neste aparelho." : nil
        }
        actions.closed(notice)
    }

    private func run(_ operation: @escaping @Sendable (Editor.TextEditor) async -> Void) {
        guard let editor else { return }
        Task { [weak self] in
            await operation(editor)
            self?.refresh()
        }
    }

    func close() {
        input?.deliverPendingInput()
        guard editor != nil else { complete(); return }
        stopVerifying(cancelRead: false)
        confirmation = nil
        choosing = false
        leaveTextChanged = false
        saveAndCloseRefused = false
        run { await $0.requestClose() }
    }

    func dismiss() {
        savingToClose = false
        leaveTextChanged = false
        saveAndCloseRefused = false
        run { await $0.dismiss() }
    }

    func flush(background: Bool) {
        input?.deliverPendingInput()
        guard let editor, !finished else { return }
        let lease = background ? EditorBackgroundWrite() : nil
        let previous = flushTask
        flushTask = Task { [weak self] in
            defer { lease?.end() }
            await previous?.value
            await editor.inactive()
            self?.refresh()
        }
    }

    func save(retry: Bool = false) {
        input?.deliverPendingInput()
        refresh()
        guard actions.savingAvailable, (state?.canSave == true || retry), !verifying else {
            if state?.dirty == true { actionRefused = true }
            return
        }
        actionRefused = false
        conflictVisible = true
        guard let editor else { return }
        Task { [weak self] in
            if retry { await editor.retryDraft() }
            let previous = await editor.state
            await editor.save()
            guard let self, let now = self.snapshot() else { return }
            self.clearVerificationAfterSave(from: previous, to: now)
            self.update(now)
        }
    }

    private func clearVerificationAfterSave(from previous: EditorState?, to now: EditorState) {
        guard now.saveError == nil, !now.identityMismatch, let previous else { return }
        if now.lastReadVersion != previous.lastReadVersion || (now.status == .saved && previous.status != .saved) {
            verification = nil
        }
    }

    func retryRead() { run { await $0.retryRead() } }
    func retryDraft() {
        noticeCollapsed = false
        run { await $0.retryDraft() }
    }
    func cancelReading() { run { await $0.cancelReading() } }
    func discardRecovered() { run { await $0.requestDiscardRecovered() } }
    func togglePreview() {
        if hasFilesPreview {
            if !filesPreviewVisible { input?.view.resignFirstResponder() }
            filesPreviewVisible.toggle()
        } else {
            run { await $0.togglePreview() }
        }
    }

    func endFilesVisit() {
        guard !finished, !endingFilesVisit, let editor else { return }
        endingFilesVisit = true
        input?.view.isEditable = false
        input?.view.resignFirstResponder()
        // Keep this buffer alive while its protected journal is being flushed.
        Task { [self] in
            await editor.inactive()
            keptOnForcedExit = editor.assumeIsolated { $0.state.durable && $0.state.dirty }
            await editor.endVisit()
            refresh()
        }
    }

    func showChoices() {
        choiceChanged = nil
        noticeCollapsed = false
        guard let state else { return }
        if state.canResume {
            run { await $0.resumeChoice() }
        } else if state.copies.isEmpty {
            retryDraft()
        }
        choosing = true
    }

    func deferChoice() {
        input?.deliverPendingInput()
        choosing = false
        confirmation = nil
        run { await $0.deferChoice() }
    }

    func ask(_ choice: Editor.TextEditor.Choice, from shown: EditorState, leftovers: Bool = false) {
        guard let question = shown.question(choosing: choice) else { return }
        if question.loss.copies == 0 && !question.loss.editorText {
            answer(.choose, Confirmation(question: question))
        } else {
            let allVisible = shown.choiceOutcome == .stored(remaining: question.loss.copies)
            confirmation = Confirmation(question: question, leftovers: leftovers, allLeftoversVisible: allVisible)
        }
    }

    func answer(_ response: Response, _ shown: Confirmation) {
        guard !finished, !answeringLeave, let editor else { return }
        if response == .leave {
            // Discard can answer a newer question while a send is still suspended.
            answeringLeave = true
            savingToClose = false
        } else {
            guard !answering else { return }
            answering = true
        }
        input?.deliverPendingInput()
        actionRefused = false
        confirmation = nil
        let question = shown.question
        if response == .saveAndClose { savingToClose = true }
        Task {
            let previous = snapshot()
            let result: Answer
            switch response {
            case .leave: result = await editor.discardAndClose(question)
            case .saveAndClose: result = await editor.saveAndClose(question)
            case .reload: result = await editor.reload(question)
            case .overwrite: result = await editor.resolveConflict(question)
            case .discardRecovered: result = await editor.confirmDiscardRecovered(question)
            case .choose: result = await editor.choose(question)
            case .abandon: result = await editor.abandonVerification(question)
            }
            if response == .leave { answeringLeave = false } else { answering = false }
            guard !finished, let now = snapshot() else { return }
            if response == .saveAndClose || response == .overwrite {
                clearVerificationAfterSave(from: previous, to: now)
            }
            if answeringLeave { return }
            if response == .saveAndClose, savingToClose {
                saveAndCloseRefused = result == .accepted && !now.closed && now.prompt == .leave && now.dirty && !now.canSaveAndClose
            }
            if result != .accepted && response == .saveAndClose { savingToClose = false }
            actionRefused = result == .unavailable
            if result == .changed {
                if response == .choose, let change = question.change(in: now) {
                    choosing = false
                    choiceChanged = (change, shown.leftovers || now.erasedEarlier)
                } else if (response == .leave || response == .saveAndClose), !now.closed {
                    leaveTextChanged = question.change(in: now) == .text
                    if now.prompt == nil { await editor.requestClose() }
                } else if response != .choose, question.change(in: now) != nil {
                    actionRefused = true
                }
            }
            if response == .choose, result == .accepted {
                choosing = false
                if shown.leftovers, shown.allLeftoversVisible, now.choiceOutcome == nil, !now.copiesUnchecked {
                    UIAccessibility.post(notification: .announcement,
                                         argument: question.loss.copies == 1 ? "Cópia apagada" : "Cópias apagadas")
                }
            }
            refresh()
        }
    }

    func verify(_ reference: PendingRef?) {
        guard !verifying, let editor, state?.canVerify == true else { return }
        conflictVisible = false
        noticeCollapsed = false
        verifying = true
        verification = nil
        let id = UUID()
        verifyID = id
        verifyTask = Task {
            let previous = snapshot()?.lastReadVersion
            let wasPending = pending
            var result: Verification?
            if let reference, let verify = actions.verify {
                // Capture the package's reference before the external action can
                // settle it. A later retry compares against a new Machine read.
                await editor.retryDraft()
                guard verifyID == id else { return }
                result = await verify(reference)
            }
            guard verifyID == id else { return }
            if case .failed = result {
                // Keep the verifier's cause available for a retry.
            } else {
                await editor.retryDraft()
            }
            guard verifyID == id else { return }
            let now = snapshot()
            if reference == nil, result == nil, wasPending, let now,
               now.readError == nil, now.saveError == nil, !now.needsDraftRetry, now.pending.isEmpty,
               let previous, now.lastReadVersion == previous {
                result = .previous
            }
            verification = presentation(result, reference: reference)
            verifying = false
            verifyID = nil
            verifyTask = nil
            refresh()
        }
    }

    private func presentation(_ result: Verification?, reference: PendingRef?) -> Verification? {
        guard let reference, let version = snapshot()?.lastReadVersion else { return result }
        switch result {
        case .sent, .previous, .different:
            if version.sha256 == reference.sentHash { return .sent }
            if version.sha256 == reference.base.sha256 && version.size == reference.base.size { return .previous }
            return .different
        case .failed, nil:
            return result
        }
    }

    func stopVerifying(cancelRead: Bool = true) {
        guard verifying else { return }
        verifyID = nil
        verifyTask?.cancel()
        verifyTask = nil
        verifying = false
        if cancelRead { cancelReading() }
    }
}

@MainActor
private final class EditorBackgroundWrite {
    private var id = UIBackgroundTaskIdentifier.invalid

    init() {
        id = UIApplication.shared.beginBackgroundTask(withName: "Editor") { [weak self] in
            // UIKit invokes the expiration handler synchronously on the main thread.
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        let ending = id
        id = .invalid
        UIApplication.shared.endBackgroundTask(ending)
    }
}
