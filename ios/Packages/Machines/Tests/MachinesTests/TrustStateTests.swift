import Foundation
import Machines
import Synchronization
import Testing

struct TrustStateTests {
    @Test func validatedWireFormatAndFingerprint() async throws {
        #expect(a.display.fingerprint == "SHA256:RXm/ruZ0eTzRXKwi1AQEDynB0VgHQ2ac9KPSFdf/YnA")
        #expect(HostKeyBlob(a.bytes + [0]) == nil)
        #expect(HostKeyBlob(Array(a.bytes.dropLast())) == nil)
        #expect(HostKeyBlob([255, 255, 255, 255]) == nil)
        #expect(HostKeyBlob(openSSH: "ssh-rsa " + Data(a.bytes).base64EncodedString()) == nil)
        #expect(HostKeyBlob(openSSH: "ssh-ed25519 " + Data(a.bytes).base64EncodedString() + " comment") == a)
        let store = TrustStore(storage: TrustMemory())
        let fixture = try androidFixture()
        let source = MachineID("acorn")!
        let token = try await store.ticket(source)
        let candidate = try await DiscoveryCandidate(fixture, from: source, ticket: token)
        try await store.commit(candidate, ticket: token)
        let saved = try await store.snapshot()
        #expect(saved.machines.count == 6)
        #expect(saved.pins.values.filter { $0.count == 3 }.count == 5)
    }

    @Test func inaccessibleOrDamagedNeverPrompts() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        memory.orphan = true
        memory.fault = .locked
        #expect(await store.state() == .unavailableNow)
        #expect(memory.orphan)
        memory.fault = nil
        #expect(await store.state() == .absent)
        #expect(!memory.orphan)
        let attempt = try await store.open(first)
        _ = try await store.ticket()
        for fault in TrustMemory.Fault.allCases {
            memory.fault = fault
            let temporary = fault == .locked || fault == .read
            #expect(await store.state() == (temporary ? .unavailableNow : .corrupt))
            await #expect(throws: temporary ? TrustError.unavailableNow : .corrupt) {
                try await store.verifySeed(attempt, key: a) { _ in Issue.record("unexpected prompt"); return true }
            }
            if temporary {
                await #expect(throws: TrustError.unavailableNow) { try await store.requestReset(scene: UUID()) { _ in true } }
            }
        }
        memory.fault = nil
        #expect(try await store.snapshot().pins[first]?[a] != nil)
        await #expect(throws: TrustError.stale) { try await store.requestReset(scene: UUID()) { _ in true } }
        memory.fault = .missingRecord
        await #expect(throws: TrustError.declined) { try await store.requestReset(scene: UUID()) { _ in false } }
        let reset = try await store.requestReset(scene: UUID()) { _ in true }
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.reset(reset) }
        memory.failWrites = false
        await #expect(throws: TrustError.stale) { try await store.reset(reset) }
        #expect(await store.state() == .corrupt)
    }

    @Test func invalidLinesStillPinAndOmissionPreserves() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a]], bad: [desk, mac])
        try await store.publish([:])
        try await store.check(desk, a)
        for id in [mac, desk] {
            await #expect(throws: TrustError.mismatch(b.display)) {
                try await store.acceptIfUnpinned(b, for: store.open(id)) { _ in
                    Issue.record("invalid pin prompted"); return true
                }
            }
        }
    }

    @Test func seedAndListFailuresAreAtomic() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.ticket() }
        #expect(await store.state() == .absent)
        memory.failWrites = false
        await #expect(throws: TrustError.retryRequired) { try await store.ticket() }
        _ = try await store.verifySeed(store.open(first), key: a, retry: true) { _ in true }
        try await store.publish([desk: [a, b]])
        let before = try await store.snapshot()
        let ticket = try await store.ticket()
        let answer = try await DiscoveryCandidate(status([desk: [a, c], mac: [a]]), from: first, ticket: ticket)
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.commit(answer, ticket: ticket) }
        memory.failWrites = false
        await #expect(throws: TrustError.stale) { try await store.commit(answer, ticket: ticket) }
        #expect(try await store.snapshot().machines == before.machines)
        #expect(try await store.snapshot().pins == before.pins)
        #expect(try await store.snapshot().needsRefresh == [desk, mac])
        await #expect(throws: TrustError.blocked) { try await store.check(desk, b) }
        let restarted = TrustStore(storage: memory)
        #expect(try await restarted.snapshot() == before)
        try await restarted.check(desk, b)
        try await restarted.publish([desk: [a, c], mac: [a]])
        try await restarted.check(desk, c)
        await #expect(throws: TrustError.mismatch(b.display)) { try await restarted.check(desk, b) }
    }

    @Test func ticketMustMatchOneLiveQuery() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        // Shared public key: checking the blob alone must not authorize the other Seed.
        try await store.publish([other: [a]])
        for action in ["reuse", "wrong", "invalidate", "restart", "expiry", "anotherTicket", "remove"] {
            let ticket = try await store.ticket()
            let source = action == "wrong" ? other : first
            let answer = try await DiscoveryCandidate(emptyAnswer, from: source, ticket: ticket)
            var consumer = store
            switch action {
            case "reuse": try await store.commit(answer, ticket: ticket)
            case "invalidate": await store.invalidate(ticket)
            case "restart": consumer = TrustStore(storage: memory)
            case "expiry": memory.advance()
            case "anotherTicket":
                let copy = try await store.ticket()
                await #expect(throws: TrustError.stale) { try await store.commit(answer, ticket: copy) }
                await store.invalidate(ticket)
            case "remove": try await store.invalidateForRemoval(store.open(first))
            default: break
            }
            let before = memory.writes
            await #expect(throws: TrustError.stale) { try await consumer.commit(answer, ticket: ticket) }
            #expect(memory.writes == before)
        }
    }

    @Test func changedSeedIsSkippedAndReported() async throws {
        let stores = Stores()
        let list = stores.list { seed in
            if seed.name != defaultSeeds.last { throw TrustError.mismatch(b.display) }
            return macAnswer
        }
        await list.refresh()
        #expect(await list.state.changedSeeds == Array(defaultSeeds.prefix(2)))
        #expect(await list.state.source?.seed == defaultSeeds.last)
        let failed = stores.list { _ in throw TrustError.mismatch(b.display) }
        await failed.refresh()
        #expect(await failed.state.changedSeeds == defaultSeeds)
        #expect(await failed.state.source?.seed == defaultSeeds.last)
    }
}

extension TrustStateTests {
    @Test func refusalDoesNotAskNextSeed() async throws {
        let calls = Memory<[String]>()
        let list = Stores().list { seed in
            try calls.save((calls.load() ?? []) + [seed.name])
            throw TrustError.declined
        }
        await list.refresh()
        #expect(try calls.load() == [defaultSeeds[0]])
        #expect(await list.state.phase == .failed(.trust(.declined), hasCache: false))
    }

    @Test func hostileSelfAndAmbiguousPeerCannotEstablishSeed() async throws {
        let store = TrustStore(storage: TrustMemory())
        _ = try await store.ticket()
        let ticket = try await store.ticket(other)
        let line = "ssh-ed25519 " + Data(b.bytes).base64EncodedString()
        let row = #"{"DNSName":"desk.lab.ts.net.","OS":"linux","sshHostKeys":["\#(line)"]}"#
        let json = #"{"Self":\#(row)}"#
        let answer = try await DiscoveryCandidate(json, from: other, ticket: ticket)
        try await store.commit(answer, ticket: ticket)
        #expect(try await store.snapshot().pins[desk] == nil)
        let duplicate = #"{"Self":{},"Peer":{"1":\#(row),"2":\#(row)}}"#
        await #expect(throws: TrustError.invalidAnswer) {
            try await DiscoveryCandidate(duplicate, from: first, ticket: store.ticket())
        }
    }

    @Test func automaticConflictOnOnlySeedHasIndependentRecovery() async throws {
        let store = TrustStore(storage: TrustMemory())
        _ = try await store.ticket()
        try await store.publish([first: [b]], from: other)
        await #expect(throws: TrustError.blocked) { try await store.ticket() }
        await #expect(throws: TrustError.stale) {
            try await store.requestSeedConfirmation(store.open(first), key: b) { _ in true }
        }
        let consent = try await store.requestSeedConfirmation(store.open(first), key: a) { _ in true }
        try await store.confirmSeed(consent)
        _ = try await store.ticket()
    }
}

extension TrustStateTests {
    @Test func closedSceneCannotStartOrResumeAnOpening() async throws {
        let store = TrustStore(storage: TrustMemory())
        let scene = UUID()
        let attempt = try await store.open(first, scene)
        await store.close(scene: scene)
        await #expect(throws: TrustError.stale) { try await store.open(first, scene) }
        await #expect(throws: TrustError.stale) { try await store.verifySeed(attempt, key: a) { _ in true } }
    }

    @Test func unlistedPeerCannotSupplyKeysForSelf() async throws {
        let store = TrustStore(storage: TrustMemory())
        let ticket = try await store.ticket()
        let line = "ssh-ed25519 " + Data(b.bytes).base64EncodedString()
        let json = """
            {"Self":{"DNSName":"desk.lab.ts.net.","OS":"linux"},
             "Peer":{"1":{"DNSName":"desk.lab.ts.net.","OS":"windows","sshHostKeys":["\(line)"]}}}
            """
        let candidate = try await DiscoveryCandidate(json, from: first, ticket: ticket)
        try await store.commit(candidate, ticket: ticket)
        #expect(try await store.snapshot().pins[desk] == nil)
    }

    @Test func failedUpdateBlocksUntilValidRefresh() async throws {
        let memory = TrustMemory()
        let store = TrustStore(storage: memory)
        try await store.publish([desk: [a, b]])
        memory.failWrites = true
        await #expect(throws: TrustError.writeFailed) { try await store.publish([desk: [a, c]]) }
        memory.failWrites = false
        try await store.publish([mac: [a]])
        await #expect(throws: TrustError.blocked) { try await store.check(desk, a) }
        try await store.publish([desk: [a, c]])
        try await store.check(desk, c)
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.check(desk, b) }
    }
}
