import Directory
import Foundation
import Testing

private actor FakeSeeds {
    let answers: [String: String]
    private(set) var asked: [Seed] = []

    init(_ answers: [String: String]) {
        self.answers = answers
    }

    func status(_ seed: Seed) async -> String? {
        asked.append(seed)
        return answers[seed.name]
    }
}

private let order = ["acorn", "pine", "elm"]

struct DirectoryTests {
    private let status: String
    private let answeredAt = Date(timeIntervalSince1970: 1)

    init() throws {
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let fixture = here.appendingPathComponent("../../../../../core/src/test/resources/tailscale-status.json")
        status = try String(contentsOf: fixture, encoding: .utf8)
    }

    @Test func testDiscoveryThroughSeeds() async throws {
        let seeds = FakeSeeds(["acorn": status, "pine": status])
        let directory = MachineDirectory(clock: { [answeredAt] in answeredAt }, query: seeds.status)
        let result = try await directory.discover(seeds: order)

        #expect(await seeds.asked.map(\.name) == ["acorn"])
        #expect(result.refreshed)
        #expect(result.source?.seed == "acorn")
        #expect(result.source?.answeredAt == answeredAt)
        let online = [
            "acorn", "cedar", "pine", "spruce",
        ]
        let offline = ["frost", "willow"]
        #expect(result.machines.map(\.name) == online + offline)
        let macs = ["cedar", "willow"]
        for machine in result.machines {
            let mac = macs.contains(machine.name)
            #expect(machine.os == (mac ? .macOS : .linux))
            #expect(machine.loginUser == (mac ? "macuser" : "alex"))
            #expect(machine.online == online.contains(machine.name))
            #expect(machine.address == machine.magicDNSName)
            #expect(machine.magicDNSName == "\(machine.name).example.ts.net")
            #expect(machine.hostKeyCount == (machine.name == "acorn" ? 0 : 3))
        }
        let first = try #require(result.machines.first)
        #expect(first.tailnetAddresses == ["100.65.0.1", "fd7a:115c:a1e0::101"])
        let mini = try #require(result.machines.first { $0.name == "willow" })
        #expect(mini.tailnetAddresses.first?.hasPrefix("100.") == true)
    }

    @Test func fallsBackInDefaultOrder() async throws {
        let seeds = FakeSeeds(["pine": "tailscale: command not found", "elm": status])
        let result = try await MachineDirectory(query: seeds.status).discover(seeds: order, loginUser: "tester")
        let asked = await seeds.asked
        #expect(asked.map(\.name) == ["acorn", "pine", "elm"])
        #expect(asked.allSatisfy { $0.loginUser == "tester" })
        #expect(result.seedsTried == asked.map(\.name))
        #expect(result.source?.seed == "elm")
        #expect(result.refreshed)
        #expect(result.machines.count == 6)
    }

    @Test func editedSeedsAndFailedRefresh() async throws {
        let seeds = FakeSeeds(["acorn": status])
        let directory = MachineDirectory(query: seeds.status)
        let found = try await directory.discover(seeds: ["elm", "acorn", "pine"])
        #expect(found.source?.seed == "acorn")
        #expect(found.seedsTried == ["elm", "acorn"])
        let failed = try await directory.discover(seeds: ["pine", "elm"])
        #expect(await seeds.asked.map(\.name) == ["elm", "acorn", "pine", "elm"])
        #expect(!failed.refreshed)
        #expect(failed.seedsTried == ["pine", "elm"])
        #expect(failed.machines == found.machines)
        #expect(failed.source == found.source)
    }

    @Test func noSeeds() async throws {
        let seeds = FakeSeeds(["acorn": status])
        let unconfigured = try await MachineDirectory(query: seeds.status).discover()
        #expect(unconfigured.seedsTried.isEmpty && unconfigured.machines.isEmpty)
        let result = try await MachineDirectory(query: seeds.status).discover(seeds: [])
        #expect(await seeds.asked.isEmpty)
        #expect(result.seedsTried.isEmpty)
        #expect(!result.refreshed)
        #expect(result.source == nil)
        #expect(result.machines.isEmpty)
    }

    @Test func noUsableAnswer() async throws {
        let seeds = FakeSeeds(["pine": "{}", "elm": ""])
        let result = try await MachineDirectory(query: seeds.status).discover(seeds: order)
        #expect(result.seedsTried == ["acorn", "pine", "elm"])
        #expect(!result.refreshed)
        #expect(result.source == nil)
        #expect(result.machines.isEmpty)
    }

    @Test(arguments: ["[]", #"{"Peer":{}}"#, #"{"Self":null}"#, #"{"Self":[]}"#])
    func requiresSelfObject(_ invalid: String) async throws {
        let seeds = FakeSeeds(["invalid": invalid, "valid": status])
        let result = try await MachineDirectory(query: seeds.status).discover(seeds: ["invalid", "valid"])
        #expect(result.source?.seed == "valid")
        #expect(await seeds.asked.map(\.name) == ["invalid", "valid"])
    }

    @Test func validEmptyAnswerReplacesCache() async throws {
        let seeds = FakeSeeds(["first": status, "empty": #"{"Self":{},"Peer":[]}"#])
        let directory = MachineDirectory(query: seeds.status)
        let first = try await directory.discover(seeds: ["first"])
        #expect(first.machines.count == 6)
        let empty = try await directory.discover(seeds: ["empty", "first"])
        #expect(empty.refreshed)
        #expect(empty.source?.seed == "empty")
        #expect(empty.machines.isEmpty)
        let failed = try await directory.discover(seeds: [])
        #expect(failed.source == empty.source)
        #expect(failed.machines.isEmpty)
    }

    @Test func filtersPeersAndHonorsExpiry() async throws {
        let json = #"""
        {
          "Self":{"OS":"linux","DNSName":"seed.","Online":false},
          "Peer":{
            "a":{"OS":"macOS","DNSName":"mac.example.","Online":true,"Expired":true,"sshHostKeys":[" a "]},
            "b":{"OS":"linux","DNSName":"no-keys","sshHostKeys":[false,42,"  ",null]},
            "c":{"OS":"linux","DNSName":"  ","sshHostKeys":["c"]},
            "d":{"OS":"windows","DNSName":"win","sshHostKeys":["d"]},
            "e":{"OS":"linux","DNSName":"other","Online":1,"sshHostKeys":[1," e ",""],"TailscaleIPs":[null,"100.1"]},
            "f":false
          }
        }
        """#
        let result = try await MachineDirectory { _ in json }.discover(seeds: ["seed"])
        #expect(result.machines.map(\.name) == ["seed", "mac", "other"])
        #expect(result.machines.map(\.online) == [true, false, false])
        #expect(result.machines.map(\.hostKeyCount) == [0, 1, 1])
        #expect(result.machines.last?.tailnetAddresses == ["100.1"])
    }

    @Test func skipsQueryErrors() async throws {
        struct Unavailable: Error {}
        let directory = MachineDirectory { [status] seed in
            if seed.name == "broken" { throw Unavailable() }
            return status
        }
        let result = try await directory.discover(seeds: ["broken", "working"])
        #expect(result.source?.seed == "working")
        #expect(result.seedsTried == ["broken", "working"])
    }

    @Test func cancellationStopsDiscovery() async throws {
        let directory = MachineDirectory { [status] seed in
            if seed.name == "cancel" { throw CancellationError() }
            return status
        }
        await #expect(throws: CancellationError.self) {
            try await directory.discover(seeds: ["cancel", "working"])
        }
    }
}
