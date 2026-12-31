#if DEBUG && targetEnvironment(simulator)
import Foundation
import Machines
import SwiftUI

private struct UnusedPreference<Value: Sendable>: MachineStore {
    func load() throws -> Value? { nil }
    func save(_ value: Value) throws { throw StorageFailure.save }
}

/// Only a synthetic UUID owned by the UI test may select the probe.
struct SimulatorProbe: View {
    let id: UUID
    let step: DeviceCheckpoint
    let reopen: Bool
    @State private var result = "starting"

    var body: some View {
        Text("Test").accessibilityIdentifier("protection-" + result)
            .task { result = await run() }
    }

    private func run() async -> String {
        let root = URL.applicationSupportDirectory.appendingPathComponent("probe-" + id.uuidString)
        let service = "test.tailterm.fixture." + id.uuidString
        let sent = Data([91, 28, 12])
        if reopen {
            let adapter = DeviceStorage(root: root, service: service, unlocked: { true })
            defer {
                try? adapter.vault.remove()
                try? FileManager.default.removeItem(at: root)
            }
            do {
                let record = try adapter.read().record
                let committed = step == .published || step == .written
                guard record == (committed ? .verified(sent) : .missing) else { return "failed" }
                guard try adapter.vault.read("orphan") == nil else { return "failed" }
                if step != .installed {
                    let bytes = try Data(contentsOf: adapter.url("registrations/epochs"))
                    guard bytes.range(of: Data("manual-test".utf8)) == nil,
                          let decoded = try adapter.openRegistrations(bytes) else { return "failed" }
                    let ledger = try JSONSerialization.jsonObject(with: decoded) as? [String: Any]
                    guard (ledger?["machines"] as? [String: Any])?["manual-test"] != nil else { return "failed" }
                }
                return "verified"
            } catch { return "failed" }
        }
        let stopped = AsyncStream<Bool>.makeStream()
        let boundary = step
        let adapter = DeviceStorage(root: root, service: service, unlocked: { true }, checkpoint: { current in
            if current == boundary {
                stopped.continuation.yield(true)
                // No cleanup until XCTest terminates this disposable process.
                _ = DispatchSemaphore(value: 0).wait(timeout: .now() + 30)
            }
        })
        Task.detached {
            defer { stopped.continuation.finish() }
            do {
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                _ = try adapter.vault.create("orphan")
                let stores = MachineStores(trust: adapter.owner(), recent: UnusedPreference<[RecentMachine]>(),
                                           options: UnusedPreference<[MachineID: MachineOptions]>(),
                                           seeds: UnusedPreference<[String]>())
                let list = await MachineList.shared(stores: stores) { _ in nil }
                try await list.addManual("manual-test")
                guard try adapter.read().record == .missing else { throw StorageFailure.load }
                try adapter.replace(sent)
            } catch { stopped.continuation.yield(false) }
        }
        for await reached in stopped.stream { return reached ? "waiting" : "failed" }
        return "failed"
    }
}
#endif
