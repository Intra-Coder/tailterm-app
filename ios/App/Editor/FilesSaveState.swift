import Drafts
import Foundation
import Observation

/// An overwrite question belongs to one open editor and one captured edit.
@MainActor @Observable
final class FilesSaveState {
    private(set) var asksToReplace = false
    private(set) var problem: String?
    private(set) var reservation: EditorSession.Reservation?
    @ObservationIgnored var stillShows: ((String) -> Bool)?
    @ObservationIgnored private var answer: AsyncStream<Bool>.Continuation?
    @ObservationIgnored private var askedText: String?

    func resetProblem() {
        problem = nil
        reservation = nil
    }

    func reservationFailed(_ error: DraftError) {
        switch error {
        case .unavailableNow: problem = "Desbloqueie o aparelho para guardar uma cópia antes de salvar."
        case .pending: problem = "Verifique o salvamento anterior antes de salvar de novo."
        case .reconciliationRequired: problem = "Escolha uma cópia do texto antes de salvar."
        default: problem = "Não foi possível guardar a tentativa de salvamento neste aparelho."
        }
    }

    func waitingForLock() { reservation = .waiting }

    func finishedWithLock(_ destination: Data?) {
        guard let destination else {
            reservation = nil
            return
        }
        let lock = FilesPublicationCommand.lockPath(for: destination)
        let folder = destination.prefix(upTo: destination.lastIndex(of: 47)!)
        reservation = .held(folder: folder.isEmpty ? "/" : String(decoding: folder, as: UTF8.self),
                            lock: String(decoding: lock, as: UTF8.self))
    }

    func askToReplace(_ text: String) async -> Bool {
        guard !Task.isCancelled, answer == nil, stillShows?(text) == true else { return false }
        let (votes, reply) = AsyncStream<Bool>.makeStream()
        answer = reply
        askedText = text
        asksToReplace = true
        defer {
            asksToReplace = false
            askedText = nil
            answer = nil
            reply.finish()
        }
        var votesIterator = votes.makeAsyncIterator()
        return await votesIterator.next() == true && !Task.isCancelled
    }

    func decide(_ allowed: Bool) {
        let sameEdit = askedText.map { stillShows?($0) == true } == true
        answer?.yield(allowed && sameEdit)
        answer?.finish()
        asksToReplace = false
    }
}
