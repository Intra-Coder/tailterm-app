import Foundation
import Machines
import Synchronization
import Testing

let first = MachineID("first.lab.ts.net")!
let other = MachineID("other.lab.ts.net")!
let desk = MachineID("desk.lab.ts.net")!
let mac = MachineID("mac.lab.ts.net")!

func ed(_ byte: UInt8) -> HostKeyBlob {
    HostKeyBlob([0, 0, 0, 11] + Array("ssh-ed25519".utf8) + [0, 0, 0, 32] + Array(repeating: byte, count: 32))!
}
let a = ed(1), b = ed(2), c = ed(3)

func status(_ rows: [MachineID: [HostKeyBlob]], bad: [MachineID] = []) -> String {
    var peers: [String: Any] = [:]
    for id in Set(rows.keys).union(bad) {
        let keys = (rows[id] ?? []).map { "\($0.algorithm) \(Data($0.bytes).base64EncodedString())" }
        peers[id.name] = ["DNSName": "\(id.name).", "OS": "linux",
                          "sshHostKeys": keys + (bad.contains(id) ? ["broken"] : [])]
    }
    return String(decoding: try! JSONSerialization.data(withJSONObject: ["Self": [:], "Peer": peers]), as: UTF8.self)
}

extension TrustStore {
    func open(_ id: MachineID, _ scene: UUID = UUID()) throws -> TrustAttempt {
        try begin(for: id, scene: scene)
    }

    func ticket(_ seed: MachineID = first, _ key: HostKeyBlob = a) async throws -> SeedTicket {
        try await verifySeed(open(seed), key: key) { _ in true }
    }

    func publish(_ rows: [MachineID: [HostKeyBlob]], from seed: MachineID = first,
                 key: HostKeyBlob = a, bad: [MachineID] = []) async throws {
        let token = try await ticket(seed, key)
        let answer = try await DiscoveryCandidate(status(rows, bad: bad), from: seed, ticket: token)
        try commit(answer, ticket: token)
    }

    func check(_ id: MachineID, _ key: HostKeyBlob) async throws {
        try await acceptIfUnpinned(key, for: open(id)) { _ in false }
    }

    func snapshot() throws -> TrustSnapshot {
        guard case .present(let value) = state() else { throw TrustError.corrupt }
        return value
    }
}

struct TrustTests {
    @Test func rotationReplacesTheEntireSetOnlyFromEstablishedSeed() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a, b]])
        try await store.publish([desk: [a, c]], from: other)
        try await store.check(desk, b)
        await #expect(throws: TrustError.mismatch(c.display)) { try await store.check(desk, c) }
        try await store.publish([desk: [a, c]])
        try await store.check(desk, a)
        try await store.check(desk, c)
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.check(desk, b) }
    }

    @Test func automaticCorrectionVersusTouchedIdentity() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        _ = try await store.ticket()
        try await store.publish([desk: [a, b], mac: [a]], from: other)
        let attempt = try await store.open(desk)
        #expect(try await store.origin(of: a, for: attempt)?.allowsRemoteScreen == false)
        let consent = try await store.requestIdentityConfirmation(attempt, key: a) { prompt in
            prompt.key == a.display && prompt.machine == desk
        }
        try await store.confirmIdentity(consent)
        await #expect(throws: TrustError.stale) { try await store.confirmIdentity(consent) }
        #expect(try await store.origin(of: a, for: attempt)?.allowsRemoteScreen == true)
        #expect(try await store.origin(of: b, for: attempt)?.allowsRemoteScreen == false)
        let restarted = TrustStore(storage: memory)
        try await restarted.publish([desk: [c], mac: [c]])
        let snapshot = try await restarted.snapshot()
        #expect(snapshot.alerts[mac] == .corrected(first))
        #expect(snapshot.alerts[desk] == .replacement(first))
        try await restarted.check(mac, c)
        await #expect(throws: TrustError.blocked) { try await restarted.check(desk, a) }
        let replace = try await restarted.requestReplacement(restarted.open(desk)) {
            $0.saved == [a.display, b.display] && $0.proposed == [c.display] && $0.seed == first
        }
        try await restarted.replaceIdentity(replace)
        await #expect(throws: TrustError.stale) { try await restarted.replaceIdentity(replace) }
        try await restarted.check(desk, c)
        await #expect(throws: TrustError.mismatch(a.display)) { try await restarted.check(desk, a) }
    }

    @Test func resetPreservesEpochButNotAttemptsOrTickets() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        let old = try await store.open(desk)
        let token = try await store.ticket()
        let answer = try await DiscoveryCandidate(emptyAnswer, from: first, ticket: token)
        memory.fault = .authentication
        let reset = try await store.requestReset(scene: UUID()) { _ in true }
        try await store.reset(reset)
        #expect(try await store.snapshot().machines.isEmpty)
        await #expect(throws: TrustError.stale) { try await store.commit(answer, ticket: token) }
        await #expect(throws: TrustError.stale) {
            try await store.acceptIfUnpinned(a, for: old) { _ in true }
        }
        let restarted = TrustStore(storage: memory)
        let current = try await restarted.open(desk)
        #expect(current.epoch == old.epoch)
        try await restarted.acceptIfUnpinned(b, for: current) { _ in true }
        try await restarted.invalidateForRemoval(current)
        #expect(try await restarted.open(desk).epoch != old.epoch)
    }
}
