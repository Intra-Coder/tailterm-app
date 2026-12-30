import Foundation
import Machines
import Testing

struct MachineArchiveTests {
    @Test func sharedShortNameSurvivesReopeningWithoutAnAnswer() async throws {
        let stores = Stores()
        let live = stores.list { _ in
            """
            {"Self":{"DNSName":"nas.exemplo.ts.net.","OS":"linux","TailscaleIPs":["100.70.0.1"]},
             "Peer":{"b":{"DNSName":"nas.outra.ts.net.","OS":"macOS","Online":true,
                          "TailscaleIPs":["100.70.0.2"],"sshHostKeys":["example"]}}}
            """
        }
        await live.refresh()
        let before = await live.state
        #expect(before.machines.map(\.name) == ["nas", "nas"])
        #expect(before.machines.map(\.magicDNSName) == ["nas.exemplo.ts.net", "nas.outra.ts.net"])
        #expect(before.machines.map(\.shownAddress) == ["100.70.0.1", "100.70.0.2"])
        let cached = try #require(try stores.cache.load())
        let bytes = try MachineArchive.encode(cached)
        let reopened = Stores()
        try reopened.cache.save(MachineArchive.decode(bytes))
        let offline = reopened.list()
        await offline.refresh()
        let after = await offline.state
        #expect(after.phase == .failed(.noAnswer(defaultSeeds), hasCache: true))
        #expect(after.machines == before.machines)
        #expect(after.source == before.source)

        // A second row claiming the very same full name is still corrupt.
        let row = try #require(cached.machines.first)
        #expect(throws: StorageFailure.save) {
            try MachineArchive.encode(MachineCache(machines: [row, row], source: cached.source))
        }
        let json = String(decoding: bytes, as: UTF8.self)
        for invalid in ["nas.exemplo.ts.net", "nas..ts.net", "-nas.outra.ts.net"] {
            let forged = json.replacingOccurrences(of: "nas.outra.ts.net", with: invalid)
            #expect(throws: StorageFailure.load) { try MachineArchive.decode(Data(forged.utf8)) }
        }
    }
}
