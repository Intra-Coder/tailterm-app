import Foundation
import Machines
import Testing

private let nas1: MachineID = id("nas.one.ts.net"), nas2: MachineID = id("nas.two.ts.net")

/// A listed answer. Each row has its name, node and keys.
func answer(_ rows: [(dns: String, node: String?, keys: [HostKeyBlob])], more: String = "", online: Bool = true) -> String {
    let peers = rows.enumerated().map { index, row in
        let keys = row.keys.map { "\"\($0.algorithm) \(Data($0.bytes).base64EncodedString())\"" }.joined(separator: ",")
        let node = row.node.map { "\"ID\":\"\($0)\"," } ?? ""
        return "\"\(index)\":{\(node)\"DNSName\":\"\(row.dns)\",\"OS\":\"linux\",\"Online\":\(online),\"sshHostKeys\":[\(keys)]}"
    }
    return "{\"Self\":{},\"Peer\":{\(peers.joined(separator: ","))}\(more)}"
}

extension MachineList {
    /// The touch on the row that the list shows now.
    func opened(_ id: MachineID) {
        if let row = state.machines.first(where: { $0.id == id }) { opened(row) }
    }
}

extension TrustStore {
    func commit(_ json: String, from seed: MachineID = first, key: HostKeyBlob = a) async throws {
        let token = try await ticket(seed, key)
        try commit(await DiscoveryCandidate(json, from: seed, ticket: token), ticket: token)
    }
}

struct IdentityTests {
    @Test(arguments: [true, false]) func homonymsShareNothing(together: Bool) async throws {
        let store = TrustStore(storage: TrustMemory())
        let one = (dns: nas1.name, node: String?.none, keys: [a]), two = (dns: nas2.name, node: String?.none, keys: [b])
        for rows in together ? [[one, two]] : [[one], [two]] { try await store.commit(answer(rows)) }
        try await store.check(nas1, a)
        try await store.check(nas2, b)
        await #expect(throws: TrustError.mismatch(b.display)) { try await store.check(nas1, b) }
        await #expect(throws: TrustError.mismatch(a.display)) { try await store.check(nas2, a) }
        #expect(try await store.open(nas1).epoch != store.open(nas2).epoch)

        let stores = Stores()
        let current = Memory<String>()
        let list = stores.list { _ in try current.load() }
        for rows in [[one, two], [two, one]] {
            try current.save(answer(rows))
            await list.refresh()
            #expect(await list.state.machines.map(\.id) == [nas1, nas2])
        }
        var draft = try await list.editOptions(for: nas2)
        draft.loginUser = "second"
        try await list.save(draft)
        await list.opened(nas2)
        let state = await stores.list().state
        #expect(state.machines.map(\.loginUser) == [defaultUser, "second"])
        #expect(state.recent.map(\.id) == [nas2])
        // When it leaves the list, its place never passes to the other.
        try current.save(answer([one]))
        await list.refresh()
        #expect(await list.state.recent.isEmpty)
        #expect(await list.state.machines.map(\.loginUser) == [defaultUser])
    }

    /// Options kept under the short name have no known owner among the homonyms.
    @Test func optionsOfAShortNameReachNoHomonym() async throws {
        let stores = Stores(), short = id("nas"), old = MachineOptions(loginUser: "old", autoTmux: true)
        try stores.options.save([short: old])
        let list = stores.list { _ in answer([(nas1.name, nil, [a]), (nas2.name, nil, [b])]) }
        await list.refresh()
        #expect(await list.state.machines.map(\.loginUser) == [defaultUser, defaultUser])
        #expect(await list.state.machines.allSatisfy { !$0.autoTmux })
        var draft = try await list.editOptions(for: nas1)
        #expect(draft.loginUser == "")
        draft.loginUser = "first"
        try await list.save(draft)
        #expect(try stores.options.load() == [short: old, nas1: MachineOptions(loginUser: "first")])
        // Only the entry typed by its short name has them.
        try await list.addManual("nas")
        let users = await stores.list().state.machines.map { [$0.id?.name, $0.loginUser] }
        #expect(Set(users) == [["nas", "old"], [nas1.name, "first"], [nas2.name, defaultUser]])
    }

    @Test func digitsAreAFullIdentity() async throws {
        let year = try #require(MachineID("2024.lab.ts.net"))
        let store = TrustStore(storage: TrustMemory())
        try await store.commit(answer([(year.name, nil, [b])]))
        try await store.check(year, b)
        let stores = Stores()
        let list = stores.list { _ in answer([(year.name, nil, [b])]) }
        await list.refresh()
        await list.opened(year)
        #expect(await stores.list().state.recent.map(\.id) == [year])
        #expect(try MachineArchive.ids(["2024.lab.ts.net"]) == [year])
        await #expect(throws: ManualAddress.Failure.numericName) { try await list.addManual("2024") }
        try await list.addManual("2024.lab.ts.net")
        #expect(await list.state.machines.map(\.id) == [year])
        #expect(MachineID("2024") == nil)
    }

    @Test func threeOriginsOneIdentity() async throws {
        let stores = Stores()
        let list = stores.list { _ in answer([("DESK.Lab.ts.net.", nil, [a])]) }
        await list.refresh()
        try await list.addManual("Desk.LAB.ts.net.")
        #expect(await list.state.machines.map(\.id) == [desk])
        var seeds = try await list.editSeeds()
        seeds.input = "DESK.lab.ts.net"
        seeds.add()
        #expect(seeds.names.last.flatMap(MachineID.init) == desk)
        #expect(try MachineArchive.seeds(["desk.lab.ts.net"]).names == [desk.name])
        for input in ["DESK.lab.ts.net.", "desk.lab.ts.net."] {
            seeds.input = input
            #expect(seeds.validation == .duplicate)
        }
        // The Kelvin sign is not the letter k, here or in any other origin.
        for input in ["des\u{212A}", "des\u{212A}.lab.ts.net"] {
            seeds.input = input
            #expect(seeds.validation == .invalid && MachineID(input) == nil)
        }
        #expect(MachineID("desk") != desk)
        for name in ["DESK.lab.ts.net", "desk.lab.ts.net."] {
            #expect(throws: StorageFailure.load) { try MachineArchive.ids([name]) }
            #expect(throws: StorageFailure.load) { try MachineArchive.options([name: MachineOptions()]) }
        }
    }

    @Test func repeatedOrInvalidNamesTouchNothingSaved() async throws {
        let store = TrustStore(storage: TrustMemory())
        try await store.publish([desk: [a]])
        let json = answer([("desk.lab.ts.net", nil, [a, c]), ("DESK.lab.ts.net.", nil, [b]),
                           ("bad_name.lab.ts.net", nil, [b]), (mac.name, nil, [b])])
        try await store.commit(json)
        #expect(try await store.snapshot().pins[desk]?.keys.map(\.self) == [a])
        #expect(try await store.snapshot().machines.map(\.id) == [mac])
        try await store.check(mac, b)

        let stores = Stores()
        try stores.options.save([desk: MachineOptions(loginUser: "owner")])
        let hidden = "\\u200b"
        let shown = json.replacingOccurrences(of: "\"Peer\":{", with: """
            "Peer":{"x":{"OS":"linux","DNSName":"\(hidden)","sshHostKeys":["k"]},
            """)
        let list = stores.list { _ in shown }
        try await list.addManual(desk.name)
        await list.refresh()
        let state = await list.state
        #expect(state.machines.map(\.problem) == [nil, .invalidName, .repeated])
        #expect(state.nameless == 1)
        for row in state.machines.dropFirst() {
            #expect(row.id == nil && row.destinations.isEmpty && row.loginUser == defaultUser)
        }
        #expect(Set(state.machines.map(\.rowID)).count == 3)
        let cached = try #require(try stores.cache.load())
        let bytes = try MachineArchive.encode(cached)
        let restored = try MachineArchive.decode(bytes)
        #expect(restored.machines == cached.machines && restored.nameless == 1)
        // The disk cannot turn a row without identity into one that connects.
        let text = String(decoding: bytes, as: UTF8.self)
        for problem in ["repeated", "invalidName"] {
            let forged = text.replacingOccurrences(of: ",\"problem\":\"\(problem)\"", with: "")
                .replacingOccurrences(of: "\"problem\":\"\(problem)\",", with: "")
            #expect(forged != text)
            if problem == "invalidName" {
                #expect(throws: StorageFailure.load) { try MachineArchive.decode(Data(forged.utf8)) }
            }
        }
    }
}
