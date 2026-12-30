import Foundation
@testable import Drafts
@testable import Machines

// Saving belongs to another slice. Here the visited Machine is always the one the draft is from.
extension DraftStore {
    func beginSave(_ edit: Edit, destination: Data, host key: HostKeyBlob, sentHash: Data,
                   generation: DraftGeneration) throws(DraftError) -> PendingRef {
        try beginSave(edit, destination: destination, host: key, sentHash: sentHash,
                      to: MachineStanding(generation.scope, key), generation: generation)
    }

    func markPublishing(_ ref: PendingRef, generation: DraftGeneration) throws(DraftError) {
        try markPublishing(ref, to: MachineStanding(generation.scope, ref.host), generation: generation)
    }
}

private extension MachineStanding {
    init(_ scope: DraftScope, _ key: HostKeyBlob) {
        self.init(machine: scope.machine, epoch: scope.epoch, node: nil, keys: [key])
    }
}
