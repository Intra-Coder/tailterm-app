import Foundation
@testable import Machines
import Testing

@Suite struct NamesTests {
    @Test func aRepeatedNameHasAShortLabelThatTellsItApart() async throws {
        let rows = [("NAS.one.ts.net", nil, [a]), ("nas.two.ts.net", nil, [a]), ("solo.one.ts.net", nil, [a]), ("bad_x.one.ts.net", nil, [a])]
            as [(dns: String, node: String?, keys: [HostKeyBlob])]
        let list = Stores.full().list { _ in answer(rows, online: false) }
        await list.refresh()
        var names = await list.state.names()
        #expect(names.label(id("nas.one.ts.net")) == "nas · one" && names.label(id("nas.two.ts.net")) == "nas · two")
        #expect(names.label(id("solo.one.ts.net")) == "solo" && !names.isRepeated(id("solo.one.ts.net")))
        #expect(names.named("Nas") == [id("nas.one.ts.net"), id("nas.two.ts.net")])
        // Typed by hand, and one that is only in an open Session.
        try await list.addManual("nas")
        try await list.addManual("100.64.0.9")
        names = await list.state.names(sessions: [id("solo.gone.ts.net"), id("nas.one.ts.net")])
        #expect(names.label(id("nas")) == "nas · Manual" && names.label(id("100.64.0.9")) == "100.64.0.9")
        #expect(names.label(id("nas.one.ts.net")) == "nas · one")
        #expect(names.label(id("solo.one.ts.net")) == "solo · one" && names.label(id("solo.gone.ts.net")) == "solo · gone")
        #expect(await list.state.machines.allSatisfy { names.label($0).hasPrefix($0.name) })
        // Why a row does not connect.
        #expect(await list.state.machines.filter { $0.id == nil }.map(\.problem) == [.invalidName])
    }

    /// A search named it, and only the short name came. Nobody typed it.
    @Test func anInvalidRowIsNotManual() async throws {
        let list = Stores.full().list { _ in answer([("nas.one.ts.net", nil, [a]), ("nas", nil, [a])]) }
        await list.refresh()
        let state = await list.state, row = try #require(state.machines.first { $0.id == nil })
        #expect(row.name == "nas" && state.names().isRepeated(row) && state.names().label(row) == "nas")
    }

    @Test func withoutOneDifferentPartTheLabelIsTheWholeName() {
        let all = ["nas.a.x.ts.net", "nas.a.y.ts.net", "nas.b.x.ts.net", "nas.c.z.ts.net"].map(id)
        let names = MachineNames([], sessions: all)
        #expect(all.map { names.label($0) } == ["nas.a.x.ts.net", "nas · y", "nas · b", "nas · c"])
        // The part that tells one apart is in another place of the other: both would read the same.
        let crossed = ["nas.a.x.ts.net", "nas.b.a.ts.net", "nas.b.d.ts.net"].map(id)
        let labels = MachineNames([], sessions: crossed)
        #expect(crossed.map { labels.label($0) } == ["nas.a.x.ts.net", "nas.b.a.ts.net", "nas · d"])
        let typed = MachineNames([], sessions: ["nas", "nas.manual.ts.net"].map(id))
        #expect(typed.label(id("nas")) == "nas · Manual" && typed.label(id("nas.manual.ts.net")) == "nas.manual.ts.net")
    }
}
