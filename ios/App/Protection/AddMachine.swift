import Foundation
import Machines
import Observation

/// What the sheet that adds a Machine knows. The typed text stays there whatever the answer is.
@Observable @MainActor
final class AddMachine {
    enum Answer { case added, listed, homonyms, declined, failed }
    var entry = "" {
        didSet {
            guard entry != oldValue else { return }
            refusal = nil
            homonyms = nil
            accepted = []
        }
    }
    private var refusal: AddFailure?
    /// "Falta concluir a gravação" ends with the write, whichever window finished it.
    var failure: AddFailure? {
        if case .pending(let name) = refusal, !unfinished.contains(name) { nil } else { refusal }
    }
    /// Keep a confirmation in the same place as the pending warning while this name is still typed.
    var completedMessage: String? {
        guard case .pending(let name) = refusal, !unfinished.contains(name),
              saved?.contains(name) == true else { return nil }
        return "\(name) já está na lista."
    }

    /// "Já existe uma máquina chamada…", until the person chooses one or adds the name anyway.
    var homonyms: HomonymQuestion?
    private var accepted: [MachineID] = []
    /// Counts the failures, so that the same one again takes the focus again.
    private(set) var failures = 0
    /// Names whose write did not finish, in any window. They may be in the list, so nobody may say that they were not saved.
    private var unfinished: Set<String> = []
    /// Added names, as the list knows them. nil while it cannot be read.
    private var saved: Set<String>?
    var losesText: Bool { !entry.isEmpty && !unfinished.contains(name) && saved?.contains(name) != true }
    /// "Substituir a lista ilegível?"
    let question = Confirmation<String>()
    var name: String { (try? ManualAddress(entry).name) ?? entry }

    /// The answer holds for these Machines and this name. Another homonym asks again.
    func acceptHomonyms() {
        accepted = homonyms?.machines ?? accepted
        homonyms = nil
    }

    /// Another window can start, finish or replace such a write while this sheet is open.
    func follow(_ list: MachineList) async {
        for await state in await list.states() { know(state) }
    }

    func know(_ state: MachineListState) {
        unfinished = state.unfinished
        saved = state.manualCondition == .intact ? Set(state.added.compactMap(\.id?.name)) : nil
    }

    /// `agreed` runs between the yes and the replacement. Only an example of a test has something to do there.
    func save(in list: MachineList, agreed: @escaping @MainActor () async -> Void = {}) async -> Answer {
        refusal = nil
        let name = name
        do {
            let state = await list.state
            guard state.unfinished.contains(name) || !state.isListed(name) else { return .listed }
            // Without the added names, the list cannot say which homonyms need a question.
            guard state.manualCondition != .unavailableNow else { throw StorageFailure.load }
            homonyms = HomonymQuestion(adding: name, to: state, accepted: accepted)
            guard homonyms == nil else { return .homonyms }
            let question = question
            try await list.addManual(name, requireReplacement: state.manualCondition == .damaged) { first in
                guard await question.ask(first) else { return false }
                await agreed()
                return true
            }
            return .added
        } catch {
            var result = AddFailure(error, adding: name)
            know(await list.state)
            if case .unchanged = result, unfinished.contains(name) { result = .pending(name) }
            guard let result else { return .declined }
            refusal = result
            failures += 1
            return .failed
        }
    }
}
