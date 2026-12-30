@testable import Access
import Foundation
@testable import Machines
import Synchronization
import XCTest
@testable import Tailterm

/// The connection drops with the question of the identity open. "A identidade não foi salva" is
/// said only when it is true.
@MainActor
final class QuestionDropTests: XCTestCase {
    private struct NoManual: MachineStore {
        func load() -> [String]? { nil }
        func save(_ value: [String]) {}
    }

    private final class Storage: TrustStorage, RegistrationProtection {
        enum Fault { case locked, damaged }
        private let record = Mutex<Data?>(nil), fault = Mutex<Fault?>(nil)
        func fail(_ new: Fault) { fault.withLock { $0 = new } }
        func read() throws -> TrustContainer {
            let fault = fault.withLock { $0 }
            if fault == .locked { throw StorageFailure.load }
            let record = record.withLock { $0 }
            return TrustContainer(marker: record != nil, record: fault == .damaged ? .damaged : record.map { .verified($0) } ?? .missing,
                                  integrityKey: record != nil, matchesInstallation: true, contentIdentity: Data())
        }
        func discardOrphan() {}
        func replace(_ value: Data) { record.withLock { $0 = value } }
        func sealRegistrations(_ bytes: Data) -> Data { bytes }
        func openRegistrations(_ bytes: Data) -> Data? { bytes }
    }

    /// Asks, or waits for the window that does, unless told not to, and ends as Access does: the question goes away before the cause comes.
    private final class Dropping: Access {
        private let state = Mutex((asks: true, dropped: false))
        let key: HostKey
        let elsewhere: UUID?
        init(_ key: HostKey, elsewhere: UUID? = nil) {
            self.key = key
            self.elsewhere = elsewhere
        }

        func drop(asking: Bool = true) { state.withLock { $0 = (asking, true) } }

        func connect(_ target: Target, purpose: LoginPurpose, ui: any AccessUI) async throws(AccessError) -> AuthenticatedLink {
            let question = Task { [key, elsewhere] in
                if let elsewhere { return ui.progress(.decidingElsewhere(scene: elsewhere), attempt: AttemptID()) }
                if state.withLock({ $0.asks }) { _ = await ui.confirm(key, for: target.machine, attempt: AttemptID()) }
            }
            while !state.withLock({ $0.dropped }) { await Task.yield() }
            question.cancel()
            await question.value
            throw .dropped
        }
        func status(_ seed: Seed, retry: Bool, ui: any AccessUI) async throws(AccessError) -> TrustSnapshot { throw .cancelled }
    }

    private let key = HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")!
    private let unsaved = ConnectionEnding.failed(.dropped, machine: "aurora", asking: .session)
    private let dropped = ConnectionEnding.failed(.dropped, machine: "aurora")

    private func makeTrust(_ storage: Storage = Storage()) throws -> TrustStore {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return TrustStore(adapter: storage, directory: folder, manual: NoManual(), hasDrafts: { false })
    }

    private func save(_ trust: TrustStore) async throws {
        let attempt = try await trust.begin(for: XCTUnwrap(MachineID("aurora")), scene: UUID())
        try await trust.accept(key, for: attempt, unless: { false })
    }

    private func start(_ window: ConnectionWindow, _ access: Dropping, _ trust: TrustStore?) {
        window.connect(Machine(manual: "aurora"), user: "demo", access: access, trust: trust)
    }

    private func question(of window: ConnectionWindow) async throws -> ConnectionWindow.Question {
        let limit = ContinuousClock.now + .seconds(10)
        while .now < limit {
            if case .question(let question) = window.sheet { return question }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw Late.never
    }
    private enum Late: Error { case never }

    private func ending(of window: ConnectionWindow) async throws -> ConnectionEnding {
        let limit = ContinuousClock.now + .seconds(10)
        while .now < limit {
            if case .ended(let ending) = window.phase { return ending }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw Late.never
    }

    func testWithoutATapTheIdentityWasNotSaved() async throws {
        let window = ConnectionWindow(), access = Dropping(key.display), trust = try makeTrust()
        start(window, access, trust)
        _ = try await question(of: window)
        access.drop()
        let first = try await ending(of: window)
        XCTAssertEqual(first, unsaved)
        XCTAssertNil(window.sheet)
        // The next connection of the window drops before it asks.
        access.drop(asking: false)
        start(window, access, trust)
        let second = try await ending(of: window)
        XCTAssertEqual(second, dropped)
    }

    /// The tap may have saved it.
    func testAfterATapItIsAnyOtherDrop() async throws {
        let window = ConnectionWindow(), access = Dropping(key.display)
        start(window, access, try makeTrust())
        window.trust(try await question(of: window))
        access.drop()
        let ending = try await ending(of: window)
        XCTAssertEqual(ending, dropped)
    }

    /// Another window, or the list, saved it while this one asked.
    func testAnIdentitySavedMeanwhileIsNotDenied() async throws {
        let window = ConnectionWindow(), access = Dropping(key.display), trust = try makeTrust()
        start(window, access, trust)
        _ = try await question(of: window)
        try await save(trust)
        access.drop()
        let ending = try await ending(of: window)
        XCTAssertEqual(ending, dropped)
    }

    /// Nobody answered in the other window either.
    func testAWindowThatWaitsForAnotherSaysTheSame() async throws {
        for saved in [false, true] {
            let scene = UUID(), window = ConnectionWindow(), access = Dropping(key.display, elsewhere: scene), trust = try makeTrust()
            start(window, access, trust)
            let limit = ContinuousClock.now + .seconds(10)
            while window.elsewhere != scene, .now < limit { try await Task.sleep(for: .milliseconds(1)) }
            XCTAssertEqual(window.elsewhere, scene)
            if saved { try await save(trust) }
            access.drop()
            let ending = try await ending(of: window)
            XCTAssertEqual(ending, saved ? dropped : unsaved)
        }
    }

    /// Locked or damaged, the record tells nothing.
    func testAnUnreadableRecordIsNotAnAbsence() async throws {
        for fault in [Storage.Fault.locked, .damaged] {
            let window = ConnectionWindow(), access = Dropping(key.display), storage = Storage()
            start(window, access, try makeTrust(storage))
            _ = try await question(of: window)
            storage.fail(fault)
            access.drop()
            let ending = try await ending(of: window)
            XCTAssertEqual(ending, dropped)
        }
    }

    /// Nothing can tell, so nothing is said.
    func testWithoutTheRecordNothingIsSaidAboutIt() async throws {
        let window = ConnectionWindow(), access = Dropping(key.display)
        start(window, access, nil)
        _ = try await question(of: window)
        access.drop()
        let ending = try await ending(of: window)
        XCTAssertEqual(ending, dropped)
    }
}
