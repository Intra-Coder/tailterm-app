#if TAILTERMTEST && targetEnvironment(simulator)
import KeySettings
@testable import Machines
import SwiftUI
import TransportBridge
import WorkspaceLayout
import XCTest
@testable import Tailterm

/// Draws the list with Sessions that none of its Machines stands for. The test server always reports the
/// same Machines, so the interface tests cannot get there.
@MainActor
final class ListGalleryTests: XCTestCase {
    private func reported(_ full: String) -> Machines.Machine {
        var row = Machines.Machine(reported: full, ["100.64.0.1"])
        row.mark = IdentityMark(epoch: nil, all: 0, own: 0)
        return row
    }

    func testSessionsOutsideTheListAreInSight() async throws {
        let twins = [reported("aurora.exemplo.ts.net"), reported("aurora.outro.ts.net")]
        try await draw("homonyms", twins, [Machines.Machine(manual: "aurora")])
        try await draw("homonyms-dark", twins, [Machines.Machine(manual: "aurora")], dark: true)
        try await draw("ended", [reported("brisa.exemplo.ts.net")], [reported("gaivota.exemplo.ts.net")], ended: true)
        try await draw("empty", [], [reported("gaivota.exemplo.ts.net")])
        // The notice hides the row of an open Session, so it is reached here. What was added by hand keeps its row.
        try await draw("notice", [reported("brisa.exemplo.ts.net")], [reported("brisa.exemplo.ts.net")],
                       added: [Machines.Machine(manual: "aurora")], blocked: true)
        try await draw("large", twins, [reported("gaivota.exemplo.ts.net")], size: .accessibility5)
    }

    private func draw(_ name: String, _ rows: [Machines.Machine], _ outside: [Machines.Machine], added: [Machines.Machine] = [],
                      blocked: Bool = false, ended: Bool = false, dark: Bool = false,
                      size: DynamicTypeSize = .large) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let composition = DeviceComposition(arguments: [], support: folder, service: "test.tailterm." + UUID().uuidString)
        defer {
            try? composition.files.device.vault.remove()
            try? FileManager.default.removeItem(at: folder)
        }
        // Not composition.trust(), which is one for the whole process and would keep this folder after it is gone.
        let files = composition.files
        let trust = TrustStore(adapter: files.device, directory: files.device.root, manual: DeviceStorage.Names(storage: files.device),
                               unlocked: files.device.unlocked, hasDrafts: files.device.hasDrafts)
        let list = MachineList(stores: files.machines(trust: trust), clock: Date.init, query: { _ in nil })
        let model = MachinesWindow()
        model.services = MachineServices(list: list, files: files, trust: trust, keys: KeyPreferences(files: files), sample: false,
                                         fictional: true, workspaceExample: false, dialer: TransportDialer(), access: nil)
        model.state = MachineListState(phase: rows.isEmpty ? .empty : .ready, seedIssues: [], source: MachineSource(seed: "oficina", answeredAt: .now),
                                       age: .now, machines: rows, added: blocked ? added : [], recent: [], nameless: 0, manualCondition: .intact, unfinished: [])
        var lives: [LiveSession] = []
        for machine in outside {
            let terminal = ScriptedTerminal(), live = LiveSession(machine, terminal)
            Sessions.shared.add(live)
            lives.append(live)
            if ended { terminal.end(.remoteExit(7)) }
            for _ in 0..<500 where live.hasEnded != ended { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(live.hasEnded, ended)
        }
        defer { for live in lives { Sessions.shared.remove(live); live.disconnect() } }
        XCTAssertEqual(Sessions.shared.outside(blocked ? added : rows), lives)
        let events = DeviceEvents(available: { true }, composition: composition, trust: trust) { throw CocoaError(.fileWriteOutOfSpace) }
        if blocked { await events.start() }
        XCTAssertEqual(ProtectionNotice(events.preparation, events.problem, added: .intact) != nil, blocked)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.overrideUserInterfaceStyle = dark ? .dark : .light
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        let view = NavigationStack {
            MachinesView(window: model, selected: nil, connected: nil, shown: lives.first, inDoubt: false, open: { _ in }, connect: { _ in }, files: { _ in }, goBack: { _ in }, events: events)
        }
        // On the iPad, as wide as the sidebar.
        window.rootViewController = UIHostingController(rootView: view.frame(maxWidth: pad ? Page.sidebar : .infinity)
            .frame(maxWidth: .infinity, alignment: .leading).background(Color("Surface")).environment(\.dynamicTypeSize, size)
            .tint((dark ? WorkspacePalette.dark : .light).color(.primary)))
        window.isHidden = false
        try await Task.sleep(for: .milliseconds(400))
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            XCTAssertTrue(window.drawHierarchy(in: window.bounds, afterScreenUpdates: true), name)
        }
        window.isHidden = true
        window.rootViewController = nil
        let item = XCTAttachment(image: image)
        item.name = "TTExample-list-outside-" + name
        item.lifetime = .keepAlways
        add(item)
    }
}
#endif
