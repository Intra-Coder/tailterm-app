#if DEBUG
import Access
import Foundation
@testable import Machines
import Synchronization
import XCTest
@testable import Tailterm

/// What the sheet of a changed identity reads about the Machine, and touches that come late or twice.
@MainActor
final class IdentityMismatchTests: XCTestCase {
    private final class Memory<Value: Sendable>: MachineStore {
        private let value: Mutex<Value?>
        init(_ value: Value? = nil) { self.value = Mutex(value) }
        func load() -> Value? { value.withLock { $0 } }
        func save(_ value: Value) { self.value.withLock { $0 = value } }
    }

    private final class Storage: TrustStorage, RegistrationProtection {
        private let record = Memory<Data>()
        let damaged = Mutex(false)
        func read() -> TrustContainer {
            let data = record.load()
            return TrustContainer(marker: data != nil,
                                  record: damaged.withLock { $0 } ? .damaged : data.map { .verified($0) } ?? .missing,
                                  integrityKey: data != nil, matchesInstallation: true, contentIdentity: Data())
        }
        func discardOrphan() {}
        func replace(_ value: Data) { record.save(value) }
        func sealRegistrations(_ bytes: Data) -> Data { bytes }
        func openRegistrations(_ bytes: Data) -> Data? { bytes }
    }

    private let saved = HostKeyBlob(openSSH: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f")!
    /// The same key with its last bit changed.
    private var other: HostKeyBlob { HostKeyBlob(saved.bytes.dropLast() + [saved.bytes[saved.bytes.count - 1] ^ 1])! }
    private let received = HostKey(algorithm: "ssh-ed25519", fingerprint: "SHA256:recebida")

    private let listed = "Se você a reinstalou, atualize a lista. O Tailterm vai mostrar a nova identidade para você conferir."
    private let manual = "Se você a reinstalou, remova-a e adicione de novo."
    private let oneOfMany = "Se você a reinstalou, atualize a lista por outra máquina de consulta. O Tailterm vai mostrar a nova identidade para você conferir."
    private let only = "Se você a reinstalou, configure uma segunda máquina de consulta. Sem outra, o Tailterm não tem como confirmar a identidade nova desta."

    private struct Device {
        let trust: TrustStore
        let storage: Storage
        let seeds: Memory<[String]>
        /// The settlement reads the Seeds through these.
        let stores: MachineStores
    }

    private func device(seeds names: [String]) -> Device {
        let storage = Storage(), seeds = Memory(names)
        let trust = TrustStore(testing: storage, registrations: MachineRegistrations(store: Memory<Data>()),
                               manual: Memory<[String]>())
        let stores = MachineStores(trust: trust, recent: Memory<[MachineID]>(), options: Memory<[MachineID: MachineOptions]>(),
                                   seeds: seeds)
        return Device(trust: trust, storage: storage, seeds: seeds, stores: stores)
    }

    private func save(_ key: HostKeyBlob, of name: String, in trust: TrustStore) async throws {
        let attempt = try await trust.begin(for: XCTUnwrap(MachineID(name)), scene: UUID())
        try await trust.accept(key, for: attempt, unless: { false })
    }

    private func mismatch(_ machine: Machine) -> ConnectionWindow.Mismatch {
        .init(machine: machine, key: received, wasOpen: false)
    }

    func testTheSavedKeyIsTheOneTrustedForThatMachine() async throws {
        let device = device(seeds: ["pine.example.ts.net"])
        try await save(saved, of: "acorn.example.ts.net", in: device.trust)
        try await save(other, of: "birch.example.ts.net", in: device.trust)
        let acorn = Machine(reported: "acorn.example.ts.net")
        var facts = await IdentityMismatchSheet.facts(mismatch(acorn), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [saved.display])
        let birch = Machine(reported: "birch.example.ts.net")
        facts = await IdentityMismatchSheet.facts(mismatch(birch), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [other.display])
        let cedar = Machine(reported: "cedar.example.ts.net")
        facts = await IdentityMismatchSheet.facts(mismatch(cedar), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [])
        // What cannot be read is not shown.
        device.storage.damaged.withLock { $0 = true }
        facts = await IdentityMismatchSheet.facts(mismatch(acorn), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [])
    }

    func testEachCaseHasItsOneOrientation() async throws {
        let device = device(seeds: ["pine.example.ts.net"])
        let acorn = Machine(reported: "acorn.example.ts.net")
        var facts = await IdentityMismatchSheet.facts(mismatch(acorn), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.reinstalled, listed)
        let typed = Machine(manual: "acorn.example.ts.net")
        facts = await IdentityMismatchSheet.facts(mismatch(typed), canRemove: true, trust: device.trust)
        XCTAssertEqual(facts.reinstalled, manual)

        device.seeds.save(["pine.example.ts.net", "acorn.example.ts.net"])
        facts = await IdentityMismatchSheet.facts(mismatch(acorn), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.reinstalled, oneOfMany)

        device.seeds.save(["acorn.example.ts.net"])
        facts = await IdentityMismatchSheet.facts(mismatch(acorn), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.reinstalled, only)
    }

    /// The first tap has not been answered when the second one comes.
    func testTwoTapsOnTryAgainLogInOnce() async throws {
        let access = TestAccess(), window = ConnectionWindow()
        access.failure = .unreachable
        let machine = Machine(manual: "acorn.example.ts.net")
        window.connect(machine, user: "demo", access: access)
        try await until("the first failure") { if case .ended = window.phase { true } else { false } }
        var asked = 0
        for _ in 0..<2 {
            window.retry(user: { _ in "demo" }, access: access) {
                asked += 1
                return .open($0)
            }
        }
        try await until("both taps reach the list") { asked == 2 }
        try await until("the login") { if case .ended = window.phase { access.calls.count > 1 } else { false } }
        XCTAssertEqual(access.calls.count, 2)
        window.leave()
    }

    private struct TimedOut: Error {}

    private func until(_ what: String, line: UInt = #line, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("Never: \(what)", line: line)
                throw TimedOut()
            }
            await Task.yield()
        }
    }
}
#endif
