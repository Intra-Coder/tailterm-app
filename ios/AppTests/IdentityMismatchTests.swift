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

    private struct Device {
        let trust: TrustStore
        let storage: Storage
        let manual: Memory<[String]>
        /// What the trust reads its preferences through.
        let stores: MachineStores

        /// As a row of the list shows it now.
        func row(_ name: String) throws -> Machine {
            var row = Machine(reported: name)
            row.mark = try stores.registrations.mark(of: MachineID(name)!)
            return row
        }
    }

    private func device() -> Device {
        let storage = Storage(), manual = Memory<[String]>()
        let trust = TrustStore(testing: storage, registrations: MachineRegistrations(store: Memory<Data>()), manual: manual)
        let stores = MachineStores(trust: trust, recent: Memory<[MachineID]>(), options: Memory<[MachineID: MachineOptions]>(),
                                   seeds: Memory(["pine.example.ts.net"]))
        return Device(trust: trust, storage: storage, manual: manual, stores: stores)
    }

    private func save(_ key: HostKeyBlob, of name: String, in trust: TrustStore) async throws {
        let attempt = try await trust.begin(for: XCTUnwrap(MachineID(name)), scene: UUID())
        try await trust.accept(key, for: attempt, unless: { false })
    }

    private func mismatch(_ machine: Machine) -> ConnectionWindow.Mismatch {
        .init(machine: machine, key: received, wasOpen: false)
    }

    func testTheSavedKeyIsTheOneTrustedForThatMachine() async throws {
        let device = device()
        try await save(saved, of: "acorn.example.ts.net", in: device.trust)
        try await save(other, of: "birch.example.ts.net", in: device.trust)
        let acorn = try device.row("acorn.example.ts.net")
        var facts = await IdentityMismatchSheet.facts(mismatch(acorn), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [saved.display])
        let birch = try device.row("birch.example.ts.net")
        facts = await IdentityMismatchSheet.facts(mismatch(birch), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [other.display])
        let cedar = try device.row("cedar.example.ts.net")
        facts = await IdentityMismatchSheet.facts(mismatch(cedar), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [])
        // What cannot be read is not shown.
        device.storage.damaged.withLock { $0 = true }
        facts = await IdentityMismatchSheet.facts(mismatch(acorn), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [])
    }

    /// Another window removes the Machine and adds it again with the sheet open.
    func testTheSheetNeverShowsTheKeyOfTheNextRegistration() async throws {
        let device = device(), name = "acorn.example.ts.net", id = try XCTUnwrap(MachineID(name))
        device.manual.save([name])
        try await save(saved, of: name, in: device.trust)
        let touched = try device.row(name)
        try await device.trust.remove(device.trust.removal(of: id)) { _, _ in }
        device.manual.save([name])
        try await save(other, of: name, in: device.trust)
        var facts = await IdentityMismatchSheet.facts(mismatch(touched), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [])
        facts = await IdentityMismatchSheet.facts(mismatch(try device.row(name)), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [other.display])
    }

    /// Nothing in the app yet shows a new identity to be checked, so only Remover has something to offer.
    func testOnlyAMachineThatCanBeRemovedHasAnOrientation() async throws {
        let device = device()
        for machine in [try device.row("acorn.example.ts.net"), Machine(manual: "acorn.example.ts.net")] {
            var facts = await IdentityMismatchSheet.facts(mismatch(machine), canRemove: false, trust: device.trust)
            XCTAssertNil(facts.reinstalled)
            facts = await IdentityMismatchSheet.facts(mismatch(machine), canRemove: true, trust: device.trust)
            XCTAssertEqual(facts.reinstalled, "Se você a reinstalou, remova-a e adicione de novo.")
        }
    }

    /// Saved keys of other types than the one received: each one says its own, to be told apart.
    func testEverySavedKeyKeepsItsType() async throws {
        let device = device(), name = "acorn.example.ts.net", id = try XCTUnwrap(MachineID(name))
        try await save(saved, of: name, in: device.trust)
        func field(_ bytes: [UInt8]) -> [UInt8] { [0, 0, 0, UInt8(bytes.count)] + bytes }
        let rsa = try XCTUnwrap(HostKeyBlob(field(Array("ssh-rsa".utf8)) + field([1, 0, 1]) + field([0x7f, 1, 2, 3])))
        let ecdsa = try XCTUnwrap(HostKeyBlob(field(Array("ecdsa-sha2-nistp256".utf8)) + field(Array("nistp256".utf8))
            + field([4] + Array(repeating: 7, count: 64))))
        var record = try await device.trust.read()
        record.pins[id] = [rsa: TrustOrigin(), ecdsa: TrustOrigin()]
        try await device.trust.save(record, changed: [id])
        let facts = await IdentityMismatchSheet.facts(mismatch(try device.row(name)), canRemove: false, trust: device.trust)
        XCTAssertEqual(facts.saved, [ecdsa.display, rsa.display])
        XCTAssertEqual(facts.saved.map(\.kind), ["ECDSA", "RSA"])
        XCTAssertFalse(facts.saved.contains { $0.algorithm == received.algorithm })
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
