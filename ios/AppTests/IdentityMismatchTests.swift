#if DEBUG
import Access
import Foundation
@testable import Machines
import SwiftUI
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
        // Remover takes the name again, which says nothing about the Machine that was touched.
        var facts = await IdentityMismatchSheet.facts(mismatch(touched), canRemove: true, trust: device.trust)
        XCTAssertEqual(facts.saved, [])
        XCTAssertNil(facts.reinstalled)
        facts = await IdentityMismatchSheet.facts(mismatch(try device.row(name)), canRemove: true, trust: device.trust)
        XCTAssertEqual(facts.saved, [other.display])
        XCTAssertNotNil(facts.reinstalled)
    }

    /// The sheet stays open while another window removes the Machine and adds it again.
    func testAnOpenSheetDropsWhatWasAboutTheRemovedMachine() async throws {
        let device = device(), name = "acorn.example.ts.net", id = try XCTUnwrap(MachineID(name))
        let list = MachineList(stores: device.stores, clock: Date.init, query: { _ in nil })
        try await list.addManual(name)
        try await save(saved, of: name, in: device.trust)
        let state = await list.state
        let touched = try XCTUnwrap(state.added.first { $0.id == id })
        let open = Open(state)
        let window = try host(Sheet(open: open, mismatch: mismatch(touched), trust: { device.trust }, removable: {
            let removal = MachineRemoval(id, list: list, drafts: { _ in RemovalDrafts() }, sessions: { 0 })
            await removal.refresh()
            return removal.canRemove
        }))
        defer { close(window) }
        let orientation = IdentityMismatchSheet.Part.reinstalled("Se você a reinstalou, remova-a e adicione de novo.")
        try await until("the first read") { open.shown == [orientation, .saved(saved.display), .received(received)] }
        let otherList = MachineList(stores: device.stores, clock: Date.init, query: { _ in nil })
        let otherWindow = try host(Color.clear.task { @MainActor in
            do {
                try await otherList.remove(otherList.removal(of: id)) { _, _ in }
                try await otherList.addManual(name)
                try await save(other, of: name, in: device.trust)
                // Deliver only the final list, when Remover accepts the name again.
                open.list = await list.state
            } catch {
                XCTFail("Could not replace the registration: \(error)")
            }
        })
        defer { close(otherWindow) }
        try await until("the sheet reads again") { open.shown == [.received(received)] }
        XCTAssertFalse(open.seen.joined().contains(.saved(other.display)))
    }

    /// A read that takes long leaves the received key on screen, and what it brings goes under it.
    func testALateReadGoesUnderWhatIsOnScreen() async throws {
        let device = device(), name = "acorn.example.ts.net"
        try await save(saved, of: name, in: device.trust)
        let (gate, release) = AsyncStream<Void>.makeStream()
        let open = Open(nil)
        let window = try host(Sheet(open: open, mismatch: mismatch(try device.row(name)), patience: {}, trust: {
            for await _ in gate {}
            return device.trust
        }))
        defer { close(window) }
        try await until("the received key alone") { open.shown == [.received(received)] }
        release.finish()
        try await until("the saved key") { open.shown == [.received(received), .saved(saved.display)] }
    }

    /// A read that fails leaves the warning and the received key.
    func testAFailedReadStillShowsTheReceivedKey() async throws {
        let device = device(), name = "acorn.example.ts.net"
        try await save(saved, of: name, in: device.trust)
        let row = try device.row(name)
        device.storage.damaged.withLock { $0 = true }
        let open = Open(nil)
        let window = try host(Sheet(open: open, mismatch: mismatch(row), trust: { device.trust }))
        defer { close(window) }
        try await until("the received key alone") { open.shown == [.received(received)] }
    }

    func testNothingOnScreenIsPushedDown() {
        let key = saved.display
        let facts = IdentityMismatchSheet.Facts(saved: [key], reinstalled: "orientação")
        XCTAssertEqual(IdentityMismatchSheet.place(facts, key: received, under: []),
                       [.reinstalled("orientação"), .saved(key), .received(received)])
        XCTAssertEqual(IdentityMismatchSheet.place(facts, key: received, under: [.received(received)]),
                       [.received(received), .reinstalled("orientação"), .saved(key)])
        XCTAssertEqual(IdentityMismatchSheet.place(.init(), key: received, under: [.saved(key), .received(received)]),
                       [.received(received)])
    }

    @Observable @MainActor
    private final class Open {
        var list: MachineListState?
        /// Each thing that the sheet had on screen.
        var seen: [[IdentityMismatchSheet.Part]] = []
        var shown: [IdentityMismatchSheet.Part] { seen.last ?? [] }
        init(_ list: MachineListState?) { self.list = list }
    }

    /// The sheet as the window shows it, with the list that changes under it. Remover takes the name.
    private struct Sheet: View {
        let open: Open
        let mismatch: ConnectionWindow.Mismatch
        /// Tests release the deadline explicitly when they need it to beat the read.
        var patience: @Sendable () async -> Void = {
            let (waiting, end) = AsyncStream<Void>.makeStream()
            defer { end.finish() }
            for await _ in waiting {}
        }
        let trust: @Sendable () async -> TrustStore
        var removable: () async -> Bool = { true }

        var body: some View {
            IdentityMismatchSheet(mismatch: mismatch, list: open.list, removable: removable, patience: patience,
                                  trust: trust, shows: { open.seen.append($0) }, close: {})
        }
    }

    private func host(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: view)
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private func close(_ window: UIWindow) {
        window.isHidden = true
        window.rootViewController = nil
    }

    /// Nothing in the app yet shows a new identity to be checked, so only Remover has something to offer.
    func testOnlyAMachineThatCanBeRemovedHasAnOrientation() async throws {
        let device = device()
        let row = try device.row("acorn.example.ts.net")
        var facts = await IdentityMismatchSheet.facts(mismatch(row), canRemove: false, trust: device.trust)
        XCTAssertNil(facts.reinstalled)
        facts = await IdentityMismatchSheet.facts(mismatch(row), canRemove: true, trust: device.trust)
        XCTAssertEqual(facts.reinstalled, "Se você a reinstalou, remova-a e adicione de novo.")
        // A row with no mark cannot tell which Machine of that name it was.
        facts = await IdentityMismatchSheet.facts(mismatch(Machine(manual: "acorn.example.ts.net")), canRemove: true,
                                                  trust: device.trust)
        XCTAssertNil(facts.reinstalled)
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
        XCTAssertEqual(facts.saved.map(\.kind), ["ECDSA P-256", "RSA"])
        XCTAssertFalse(facts.saved.contains { $0.algorithm == received.algorithm })
        let curves = ["ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521"]
        XCTAssertEqual(curves.map { HostKey(algorithm: $0, fingerprint: "SHA256:curva").kind },
                       ["ECDSA P-256", "ECDSA P-384", "ECDSA P-521"])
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
