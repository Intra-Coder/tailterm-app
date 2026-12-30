import Directory
import Foundation
import Testing

/// The answer that the test server of the app gives to `tailscale status --json`, with two invented
/// keys where the server puts its own.
struct TestServerSampleTests {
    @Test func theReaderAcceptsTheAnswerOfTheTestServer() throws {
        let home = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
        let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIReinstalledKeyReinstalledKeyReinstalledKe"
        let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let sample = here.appendingPathComponent("../../../../Transport/testserver/status.json")
        let answer = try String(contentsOf: sample, encoding: .utf8)
            .replacingOccurrences(of: "@HOME@", with: home)
            .replacingOccurrences(of: "@OTHER@", with: other)

        let status = try #require(StatusAnswer(answer))

        let names = ["acorn", "birch", "cedar", "elm", "maple", "pine", "willow"]
        #expect(status.machines.map(\.name) == names)
        #expect(status.complete)
        #expect(status.nameless == 0)
        for machine in status.machines {
            #expect(machine.magicDNSName == "\(machine.name).example.ts.net")
            #expect(machine.problem == nil)
            #expect(machine.online)
            #expect(!machine.hasUnreadableKeys)
            #expect(machine.hostKeyLines == [machine.name == "pine" ? other : home])
            #expect(machine.isSelf == (machine.name == "acorn"))
        }
    }
}
