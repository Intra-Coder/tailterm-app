import Foundation
import Machines

/// A read-only recovery item. No opening or usable generation is exposed.
public struct SavedDraft: Sendable, PrivateValue {
    public enum Phase: Sendable { case local, reserved, uncertain }
    public let reference: DraftCopyRef
    public let machine: MachineID
    public let path: Data
    public let text: String?
    public let phase: Phase
    public let destination: Data?
    public let temporary: Data?
    /// nil when there is no pair of saved and sent bytes to compare.
    public let differsFromSent: Bool?
    let attempt: Attempt?
}

extension Entry {
    /// Of an identity that ended, or of a Machine that the list no longer shows.
    func saved(outside roster: MachineRoster) -> SavedDraft? {
        guard let identity, let machine = MachineID(identity.machine), let payload else { return nil }
        let isCurrent = roster.standings[machine]?.epoch.persistentID == identity.epoch
        guard !isCurrent || roster.listed?.contains(machine) == false else { return nil }
        let attempt = payload.pending
        let differs = payload.edit.flatMap { edit in
            attempt.map { (try? Platform.digest(edit.fileBytes)) != $0.sentHash }
        }
        return SavedDraft(reference: reference, machine: machine, path: identity.path, text: payload.edit?.text,
                          phase: attempt.map { $0.publishing ? .uncertain : .reserved } ?? .local,
                          destination: attempt?.destination, temporary: attempt?.temporary,
                          differsFromSent: differs, attempt: attempt)
    }
}

/// Only RemoteSave may supply these two pieces of evidence, after an authenticated visit to
/// `visitor`, whose file the person saw, and after their choice has reached disk.
struct PreviousVerification: Equatable, Sendable, PrivateValue {
    enum Outcome: Sendable { case verified, abandonedAfterFailedCheck }
    let copy: DraftCopyRef
    let visitor: MachineStanding
    let path: Data
    let destination: Data
    let attempt: UUID
    let outcome: Outcome
}

struct RecordedChoice: Sendable, PrivateValue {
    let verification: PreviousVerification
}
