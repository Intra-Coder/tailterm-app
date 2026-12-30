import Drafts
import Foundation

/// What a question showed. An answer carries it back, and it counts only if the
/// editor would ask the very same thing at the instant of the effect.
///
/// Take it from the state on screen when the question opens and hand over that
/// same value. Never build a newer one to answer an older alert.
public struct Question: Sendable, PrivateValue {
    public enum Kind: Sendable, Equatable {
        case leave, discardRecovered, conflict, abandonVerification
        case choice(TextEditor.Choice)
    }
    public let kind: Kind
    /// What is gone for good after the answer that erases.
    public let loss: EditorState.Loss
    /// Leaving erases no copy, and at least one stays on the device.
    public let keepsCopies: Bool
    /// One editor, from its opening to its end. Opening the file again makes another.
    let editor: UUID
    /// Answering or dismissing any question starts a new turn.
    let turn: UInt64
    /// Counts every change of the text, even back to the same words.
    let changes: Int
    let text: String?
    let copies: [DraftCopyRef]
    let machine: Version?
    let attempts: [PendingRef]
    /// The visit was already refused as another Machine's.
    let mismatch: Bool

    /// The same question of the same editor, in the same turn, that now erases no more than it said.
    func covers(_ now: Question?) -> Bool {
        guard let now else { return false }
        return editor == now.editor && turn == now.turn && sameContent(now)
    }

    func sameContent(_ now: Question) -> Bool {
        kind == now.kind && changes == now.changes && copies == now.copies && machine == now.machine
            && attempts == now.attempts && (text == nil) == (now.text == nil)
            && (text ?? "").utf8.elementsEqual((now.text ?? "").utf8)
            && now.loss.copies == loss.copies && (loss.editorText || !now.loss.editorText)
            && (now.keepsCopies || !keepsCopies)
    }
}

extension Question {
    /// What is no longer as a question showed it.
    public enum Change: Sendable, Equatable {
        /// Only the text in the editor. Typing back to the same words counts.
        case text
        /// The copies on the device, whatever else changed.
        case copies
        case other
    }

    /// Why this question was answered with changed. nil means that there is nothing
    /// to say: it still stands as it showed, it had been answered before, or the
    /// visit ended. A choice that was put off is a change.
    public func change(in state: EditorState) -> Change? {
        guard editor == state.editor else { return .other }
        guard !state.closed else { return nil }
        let loses = switch kind {
        case .leave: state.leavingLosesText
        case .choice(let choice): state.loss(choosing: choice).editorText
        default: loss.editorText
        }
        let now = state.ask(kind, loss: EditorState.Loss(copies: loss.copies, editorText: loses))
        if copies != now.copies { return .copies }
        if mismatch != now.mismatch { return .other }
        let said = now.machine == machine && now.attempts == attempts && (now.keepsCopies || !keepsCopies)
        if changes != now.changes { return said ? .text : .other }
        guard said, loss.editorText || !loses else { return .other }
        if case .choice = kind, state.choice == .deferred { return .other }
        return nil
    }
}

/// What became of an answer.
public enum Answer: Sendable, Equatable {
    /// It was taken. The state tells the result.
    case accepted
    /// What the question showed is no longer true, or it was already answered.
    /// Nothing was erased, stored or sent.
    case changed
    /// The question still stands, but this action does not work now. The state says why.
    case unavailable
}

extension EditorState {
    /// The open question, as this state shows it. nil without a prompt.
    public var question: Question? {
        switch prompt {
        case nil: nil
        case .leave: ask(.leave, loss: Loss(copies: 0, editorText: leavingLosesText))
        case .discardRecovered: ask(.discardRecovered, loss: Loss(copies: 0, editorText: true))
        case .conflict: ask(.conflict, loss: Loss(copies: 0, editorText: true))
        }
    }

    /// The confirmation of a choice among the displayed copies. A choice that
    /// loses nothing needs no alert: answer at once.
    public func question(choosing choice: TextEditor.Choice) -> Question? {
        guard canChoose else { return nil }
        if case .stored(let selected) = choice, !copies.contains(where: { $0.reference == selected }) { return nil }
        return ask(.choice(choice), loss: loss(choosing: choice))
    }

    /// The confirmation to stop comparing with an unconfirmed save.
    public var abandonQuestion: Question? {
        guard canVerify, !abandonedVerification, !pending.isEmpty || needsDraftRetry || saveError == .unknown else { return nil }
        return ask(.abandonVerification, loss: Loss(copies: 0, editorText: false))
    }

    /// Whether leaving without saving loses the text in the editor.
    public var leavingLosesText: Bool { leavingKeepsRecords ? unsaved : needsCopy }

    fileprivate func ask(_ kind: Question.Kind, loss: Loss) -> Question {
        Question(kind: kind, loss: loss, keepsCopies: leavingKeepsCopies, editor: editor, turn: turn, changes: changes,
                 text: memory?.text ?? text, copies: copies.map(\.reference), machine: machine, attempts: pending,
                 mismatch: identityMismatch)
    }
}

