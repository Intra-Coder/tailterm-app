import Foundation
import Machines
import Observation
import Synchronization

/// What the device keeps typed for a Machine. nil, where one is expected, means that it cannot be read.
struct RemovalDrafts: Sendable {
    var texts = 0
    /// Saves that may have happened. The app has no way to verify them yet.
    var uncertain = 0
    /// Of this Machine.
    var unreadable = 0
    /// Of nobody knows which Machine. They stay.
    var unattributed = 0
    /// Which ones, so that a new text is never taken for one that was left.
    var marks: Set<Data> = []
    /// Erases exactly these. `TrustError.stale` says that they changed and nothing was erased.
    var erase: @Sendable () async throws -> Void = {}

    var verifiable: Bool { uncertain == 0 && unreadable == 0 }
}

struct RemovalFacts: Sendable {
    let removal: Removal
    let drafts: RemovalDrafts?
    let sessions: Int

    /// Whether what a person read about `shown` still says all that would be lost. As many texts as
    /// before may be other ones: each write changes the mark.
    func says(asMuchAs shown: RemovalFacts) -> Bool {
        removal.states(shown.removal) && drafts?.marks == shown.drafts?.marks
            && drafts?.unattributed == shown.drafts?.unattributed && sessions <= shown.sessions
    }

    /// For a removal that began: part of it is gone, and nothing else came.
    func isWhatIsLeft(of shown: RemovalFacts) -> Bool {
        removal.isWhatIsLeft(of: shown.removal) && isPart(of: shown)
    }

    /// Nothing that a person did not read in `shown`.
    func isPart(of shown: RemovalFacts) -> Bool {
        removal.isPart(of: shown.removal) && sessions <= shown.sessions
            && drafts?.marks.isSubset(of: shown.drafts?.marks ?? []) == true
    }

    /// Just the exit from the list is still to confirm.
    var isEmpty: Bool {
        !removal.isManual && !removal.hasOptions && !removal.hasIdentity && drafts?.marks.isEmpty == true && sessions == 0
    }
}

/// "Tirar da lista manual" and "Remover" of the Machine whose Options are open. It decides what is
/// offered, what each touch does and what is true to say afterwards. The view only draws it.
@Observable @MainActor
final class MachineRemoval {
    /// What happens to the row without the manual entry.
    enum Row: Equatable { case stays, leaves, notOffered }
    enum Unmarking: Equatable { case idle, failed, unconfirmed }
    enum Offer: Equatable { case no, remove, blocked }
    enum Step: Equatable {
        case question, seed
        /// `informed`: with an identity, and not just with a row.
        case appeared(erased: Bool, informed: Bool)
        /// Nothing was erased, for sure.
        case failed
        case unfinished
        case cachePending
        /// All was erased. Just the exit from the list waits for the disk.
        case unconfirmed
    }
    /// Why the sheet asks again. It is never a failure.
    enum Change: Equatable {
        /// Nothing was erased.
        case deciding
        /// Only the texts. What is there now came later.
        case afterTexts
        /// Maybe more than the texts, or just some of them. Nobody knows how much.
        case afterPart
    }
    /// What Options does when another window took the Machine out.
    enum AfterGone: Equatable { case leave, removed, ask }
    enum Outcome: Equatable { case unmarked(rowLeft: Bool), removed, gone }

    let machine: MachineID
    private let list: MachineList
    private let drafts: @Sendable (Removal) async -> RemovalDrafts?
    private let sessions: @MainActor () -> Int
    private var facts: RemovalFacts?
    private(set) var row = Row.stays
    /// What the last touch became. It stays in sight until the next one ends.
    private(set) var unmarking = Unmarking.idle
    private(set) var isUnmarking = false
    /// The mark that a write without confirmation took away. The next touch is still about it.
    private var leaving: Removal?
    /// What the open sheet states. nil while it is closed.
    private(set) var shown: RemovalFacts?
    private(set) var step = Step.question
    /// Reading again or erasing. The sheet keeps what it says and answers to nothing.
    private(set) var working = false
    /// "Algo mudou…"
    private(set) var changed: Change?
    /// The last touch to finish stopped at the same step again.
    private(set) var failedAgain = false
    /// Changes with whatever the sheet says, so that a touch meant for the text before does not count.
    private(set) var revision = 0
    private(set) var outcome: Outcome?
    /// Sticky, also after closing the sheet: a new attempt does not bring back what is gone.
    private var erased = Erased()
    private struct Erased {
        /// Something, or maybe something.
        var any = false
        /// All the texts that were shown.
        var texts = false
        /// It went past the texts, to the Options and the identity.
        var began = false
        var change: Change { !any ? .deciding : texts && !began ? .afterTexts : .afterPart }
    }
    /// What an interrupted removal left. nil when it could not be read, or when it has something that
    /// nobody agreed to lose, and then everything is asked again.
    private var left: RemovalFacts?
    /// Only the exit from the list waits for the disk, also with the sheet closed.
    private var unconfirmed: RemovalFacts?
    /// Counts the touches that ended.
    private var turn = 0

    init(_ machine: MachineID, list: MachineList, drafts: @escaping @Sendable (Removal) async -> RemovalDrafts?,
         sessions: @escaping @MainActor () -> Int) {
        self.machine = machine
        self.list = list
        self.drafts = drafts
        self.sessions = sessions
    }

    // MARK: What Options offers

    /// Also after the mark has gone, while its notice is there.
    var offersUnmark: Bool {
        if unmarking == .unconfirmed { return true }
        guard let removal = facts?.removal else { return false }
        return removal.isManual && removal.presence != .neverReported
    }

    var offer: Offer {
        // The row and the mark may be gone already. The sheet is still the way to finish.
        if unconfirmed != nil && facts?.removal.presence != .reported { return .remove }
        guard let facts, facts.removal.isManual, [.neverReported, .omitted, .withoutIdentity].contains(facts.removal.presence) else { return .no }
        return facts.drafts?.verifiable == true ? .remove : .blocked
    }

    /// Whether "remova-a e adicione de novo" is true for it now. A Seed leaves the Seeds first.
    var canRemove: Bool { offer == .remove && facts?.removal.seed == nil }

    /// At every change of the list, and when Options comes into sight.
    func refresh() async {
        let before = turn
        let new = await read()
        let state = await list.state
        // A touch may have started, or even finished, while this was being read.
        guard !working, turn == before else { return }
        accept(new, in: state)
        if shown != nil { react(to: new) }
    }

    private func read() async -> RemovalFacts? {
        guard let removal = try? await list.removal(of: machine) else { return nil }
        return await RemovalFacts(removal: removal, drafts: drafts(removal), sessions: sessions())
    }

    private func accept(_ new: RemovalFacts?, in state: MachineListState) {
        facts = new
        // Another window added it again after that write, and its mark is not the one that was leaving.
        if unmarking == .unconfirmed && new?.removal.isManual == true { (unmarking, leaving) = (.idle, nil) }
        let reported = state.machines.contains { $0.id == machine && $0.status != .unknown }
        row = reported ? .stays : [.reported, .withoutIdentity].contains(new?.removal.presence) ? .notOffered : .leaves
    }

    // MARK: Tirar da lista manual

    func unmark() async {
        guard offersUnmark, !isUnmarking, let touched = leaving ?? facts?.removal else { return }
        isUnmarking = true
        // A write that may have happened is not undone by a later failure.
        let pending = unmarking == .unconfirmed
        do {
            try await list.removeManualMark(touched)
            await settle(.idle)
            outcome = .unmarked(rowLeft: row != .stays)
        } catch DurableFile.Failure.published {
            leaving = touched
            await settle(.unconfirmed)
        }
        // It stopped being possible. The text says what is possible now.
        catch TrustError.stale { await settle(.idle) }
        catch { await settle(pending ? .unconfirmed : .failed) }
    }

    private func settle(_ state: Unmarking) async {
        let new = await read(), rows = await list.state
        unmarking = state
        accept(new, in: rows)
        if unmarking != .unconfirmed { leaving = nil }
        isUnmarking = false
        turn += 1
    }

    // MARK: Remover

    func open() async {
        await refresh()
        guard shown == nil, offer == .remove else { return }
        // After "Continuar editando" the one before is over, and the next may be the same.
        outcome = nil
        if let unconfirmed {
            shown = unconfirmed
            show(.unconfirmed)
            return
        }
        guard let facts else { return }
        shown = facts
        show(facts.removal.seed == nil ? .question : .seed)
    }

    /// Fechar, Cancelar and Esc. Nothing goes on after it.
    func close() {
        guard !working else { return }
        shown = nil
        changed = nil
    }

    /// For Options after the sheet closed: what a removal that stopped erased is no longer there. What
    /// the person is editing stays.
    func reread(_ draft: OptionsDraft) async -> OptionsDraft {
        guard !draft.isDirty else { return draft }
        do { return try await list.editOptions(for: machine) }
        catch { return error == .removed ? draft.emptied : draft }
    }

    /// For `.gone`. Without the manual entry alone, what is being edited can still be saved.
    func afterGone(editing: Bool) async -> AfterGone {
        guard editing else { return .leave }
        do { _ = try await list.editOptions(for: machine) }
        catch { return error == .removed ? .removed : .ask }
        return .ask
    }

    private func show(_ next: Step, changed: Bool = false) {
        failedAgain = false
        self.changed = changed ? erased.change : nil
        step = next
        revision += 1
    }

    /// The facts while the sheet is open. Returns whether what it says still holds. `refused`: the
    /// removal just found that it does not, even when it looks the same.
    @discardableResult private func react(to new: RemovalFacts?, refused: Bool = false) -> Bool {
        guard let shown else { return false }
        if case .appeared = step { return false }
        guard let new else { return fail() }
        if new.removal.presence == .reported { show(.appeared(erased: erased.any, informed: new.removal.isInformed)); return false }
        let began = [.unfinished, .cachePending, .unconfirmed].contains(step)
        if wentAway(new) { return false }
        if new.removal.seed != nil {
            self.shown = new
            if step != .seed { show(.seed, changed: true) }
            return false
        }
        guard new.removal.isAllowed, new.drafts?.verifiable == true else { return fail() }
        if refused {
            // Read again below, whatever it is.
        } else if began {
            if unconfirmed != nil && new.isEmpty { return true }
            if let left, new.isWhatIsLeft(of: left) { return true }
        } else if step != .seed && new.says(asMuchAs: shown) {
            // A newer answer that says the same, or a Session that ended.
            self.shown = new
            return true
        }
        self.shown = new
        // Back from the Seeds, or with something that nobody read yet.
        show(.question, changed: step != .seed)
        return false
    }

    /// Another window can take out the manual row without finishing this removal.
    @discardableResult private func wentAway(_ new: RemovalFacts?, interrupted: Bool = false) -> Bool {
        guard let new, !new.removal.isManual, new.removal.presence != .reported, unconfirmed == nil else { return false }
        if step == .cachePending {
            // The archive was handled before the other removal could end the epoch.
            guard left?.removal.epoch != nil, new.removal.epoch == nil else { return false }
        }
        if interrupted || erased.began || step == .unfinished {
            guard !new.removal.hasIdentity, !new.removal.hasOptions else { return false }
        }
        shown = nil
        outcome = .gone
        return true
    }

    private func fail() -> Bool {
        if step == .cachePending || step == .unconfirmed { return false }
        let honest: Step = erased.any ? .unfinished : .failed
        if step != honest { show(honest) }
        return false
    }

    /// Remover, Tentar de novo and Terminar remoção. It reads again before erasing. `seen` is the revision
    /// in sight at the touch: the task of a touch starts later, and the sheet may ask something else by then.
    func remove(_ seen: Int) async {
        guard seen == revision, shown != nil, !working, [.question, .failed, .unfinished, .cachePending, .unconfirmed].contains(step) else { return }
        let previous = step
        let finishing = [.unfinished, .cachePending, .unconfirmed].contains(previous)
        working = true
        defer {
            if finishing, shown != nil, step == previous {
                failedAgain = true
                // Each unsuccessful touch can return VoiceOver focus to the notice.
                if seen == revision { revision += 1 }
            }
            working = false
            turn += 1
        }
        let now = await read()
        guard react(to: now), let now else { return }
        let progress = Mutex(erased)
        do {
            try await list.remove(now.removal) { _, _ in
                guard let drafts = now.drafts else { throw TrustError.stale }
                let earlier = progress.withLock { value in defer { value.any = value.any || drafts.texts > 0 }; return value }
                do { try await drafts.erase() }
                catch TrustError.stale {
                    progress.withLock { $0 = earlier }
                    throw TrustError.stale
                }
                if drafts.texts > 0 { progress.withLock { $0.texts = true } }
            } beginning: { progress.withLock { ($0.any, $0.began) = (true, true) } }
            shown = nil
            unconfirmed = nil
            outcome = .removed
        } catch {
            erased = progress.withLock { $0 }
            let after = await read()
            accept(after, in: await list.state)
            // Another window may have saved something before this reading. It was not in the sheet.
            left = after.flatMap { $0.isPart(of: now) ? $0 : nil }
            if case DurableFile.Failure.published = error {
                unconfirmed = now
                show(.unconfirmed)
            }
            // The name left the list before. A later failure does not bring it back.
            else if unconfirmed != nil && after?.removal.isManual != true && after?.removal.presence != .reported { show(.unconfirmed) }
            else if case CacheRemovalFailure.invalidationPending = error { show(.cachePending) }
            else if wentAway(after, interrupted: erased.any && (error as? TrustError) != .stale) { return }
            // What was read changed, and nothing after that was erased. The question comes back.
            else if case TrustError.stale = error { react(to: after, refused: true) }
            else if erased.any, let after, after.removal.presence == .reported {
                show(.appeared(erased: true, informed: after.removal.isInformed))
            } else if erased.any { show(.unfinished) }
            // Nothing was erased. Either what was read changed, and the sheet says so, or it is a failure.
            else if react(to: after) { show(.failed) }
        }
    }
}
