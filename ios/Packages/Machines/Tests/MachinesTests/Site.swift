import Foundation
@testable import Machines

/// The disk of one installation. Each `store` over it is a new process.
struct Site: Sendable {
    let memory = TrustMemory()
    let ledger = Memory<Data>()
    let manual = Memory<[String]>()
    let recent = Memory<[RecentMachine]>()
    let options = Memory<[MachineID: MachineOptions]>()
    let seeds = Memory<[String]>()
    let cache = Memory<MachineCache>()

    func stores() -> MachineStores {
        let trust = TrustStore(testing: memory, registrations: MachineRegistrations(store: ledger), manual: manual, cache: cache)
        return MachineStores(trust: trust, recent: recent, options: options, seeds: seeds)
    }

    func store() -> TrustStore { stores().trust }

    /// A list whose searches ask `first`, through the real trust, for whatever `reply` says.
    func list(_ stores: MachineStores, reply: Memory<String>) -> MachineList {
        MachineList(stores: stores, clock: { Date(timeIntervalSince1970: 0) }) { _ in
            guard let json = try reply.load() else { return nil }
            try await stores.trust.commit(json)
            return json
        }
    }

    var node: NodeWitness? {
        get throws { try JSONDecoder().decode(Ledger.self, from: ledger.load() ?? Data("{}".utf8)).machines[desk.name]?.node }
    }
}
