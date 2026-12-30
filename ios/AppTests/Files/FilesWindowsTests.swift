#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import FileBrowser
import Foundation
@testable import Machines
import Synchronization
import Testing
import UIKit
@testable import Tailterm

private final class FileWindowStore<Value: Sendable>: MachineStore {
    private let value = Mutex<Value?>(nil)
    func load() -> Value? { value.withLock { $0 } }
    func save(_ newValue: Value) { value.withLock { $0 = newValue } }
}

private struct FileWindowResolver: AddressResolver {
    func addresses(for name: String) async throws -> [IPAddress] { [IPAddress(literal: "100.64.0.1")!] }
}

@Suite struct FilesWindowsTests {
    /// Closing a scene must withdraw its question even when SwiftUI still holds the model.
    @MainActor @Test func closingFilesHandsTheQuestionToTheWaitingVisit() async throws {
        let trust = TrustStore(testing: TestTrustStorage(), registrations: MachineRegistrations(store: FileWindowStore<Data>()),
                               manual: FileWindowStore<[String]>())
        let transport = FakeTransport()
        transport.script.files = FakeFiles(home: "/demo")
        let access = SSHAccess(trust: trust, resolver: FileWindowResolver(), dialer: transport,
                               networks: { [ObservedNetwork(vpn: true, routes: [IPRoute("100.64.0.0", prefix: 10)!])] })
        var machine = Machine(manual: "aurora")
        machine.mark = try await trust.registrations.mark(of: machine.id!)
        let target = Target(machine: machine.id!, loginUser: "demo", mark: machine.mark)
        let row = machine
        func visit() -> (FilesLogin, FilesModel) {
            let login = FilesLogin(machine: row, access: access)
            let model = FilesModel(target: target) { _, report in await login.open(report: report) }
            return (login, model)
        }
        let (first, original) = visit()
        let (second, waiting) = visit()
        defer { original.close(); waiting.close() }
        let deadline = ContinuousClock.now + .seconds(5)
        original.send(.start)
        while first.window.sheet == nil, ContinuousClock.now < deadline { await Task.yield() }
        guard case .question = first.window.sheet else { Issue.record("Missing first question"); return }
        waiting.send(.start)
        while second.window.elsewhere == nil, ContinuousClock.now < deadline { await Task.yield() }
        try #require(second.window.elsewhere == first.window.scene)
        #expect(second.window.sheet == nil)
        #if canImport(UIKit)
        let scenes = ConnectionScenes()
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        scenes.keep(scene, for: first.window, files: original)
        scenes.closed(ObjectIdentifier(scene))
        #else
        original.close()
        first.window.leave()
        #endif
        while second.window.sheet == nil, ContinuousClock.now < deadline { await Task.yield() }
        guard case .question(let question) = second.window.sheet else { Issue.record("Question not handed on"); return }
        #expect(second.window.elsewhere == nil)
        #expect(first.window.sheet == nil)
        second.window.trust(question)
        while waiting.state.folder == nil, ContinuousClock.now < deadline { await Task.yield() }
        #expect(waiting.state.phase == .ready)
        #expect(waiting.state.folder != nil)
    }
}
#endif
