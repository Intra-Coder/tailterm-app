import Foundation
@testable import Machines
import Synchronization
import Testing

/// Holds every read without sleeping. The system then cannot take the thread
/// for a blocked one and lend another, which would hide a store on the pool.
private final class SlowDisk: MachineStore, TrustStorage {
    let reading = Atomic(0)
    let free = Atomic(false)
    let late = Atomic(false)

    func hold() {
        reading.add(1, ordering: .relaxed)
        let end = ContinuousClock.now + .seconds(10)
        while !free.load(ordering: .relaxed) {
            if ContinuousClock.now > end { return late.store(true, ordering: .relaxed) }
            sched_yield()
        }
    }

    func load() throws -> [String]? { hold(); return nil }
    func save(_ value: [String]) throws {}

    func read() throws -> TrustContainer { hold(); throw StorageFailure.load }
    func replace(_ value: Data) throws {}
    func discardOrphan() throws {}

    /// Starts one operation per core and waits until all of them hold a read.
    func holds(_ operation: @escaping @Sendable () async -> Void) async -> Bool {
        let cores = ProcessInfo.processInfo.activeProcessorCount
        let allReading = await withTaskGroup(of: Void.self) { group in
            for _ in 0..<cores { group.addTask { await operation() } }
            // Every core has a store in the middle of a read, and this task still runs.
            let end = ContinuousClock.now + .seconds(10)
            while reading.load(ordering: .relaxed) < cores && ContinuousClock.now < end {
                await Task.yield()
            }
            let allReading = reading.load(ordering: .relaxed) == cores
            free.store(true, ordering: .relaxed)
            return allReading
        }
        return allReading && !late.load(ordering: .relaxed)
    }
}

private struct SlowCache: MachineCacheStorage {
    let disk: SlowDisk
    func load() throws -> MachineCache? { disk.hold(); return nil }
    func save(_ value: MachineCache) throws {}
    func remove() throws {}
}

@Suite(.serialized) struct SlowDiskTests {
    @Test func aSlowTrustRecordLeavesTheRestOfTheAppRunning() async {
        let disk = SlowDisk()
        #expect(await disk.holds {
            let trust = TrustStore(testing: disk, registrations: MachineRegistrations(store: Memory<Data>()),
                                   manual: Memory<[String]>())
            _ = await trust.recoveryStatus()
        })
    }

    @Test func aSlowMachineListLeavesTheRestOfTheAppRunning() async {
        let disk = SlowDisk()
        #expect(await disk.holds {
            let trust = TrustStore(testing: TrustMemory(), registrations: MachineRegistrations(store: Memory<Data>()),
                                   manual: disk)
            let stores = MachineStores(trust: trust, recent: Memory<[RecentMachine]>(),
                                       options: Memory<[MachineID: MachineOptions]>(), seeds: Memory<[String]>())
            let list = MachineList(stores: stores, clock: Date.init, query: { _ in nil })
            _ = await list.state
        })
    }

    @Test func aSlowCacheWhenTheListOpensLeavesTheRestOfTheAppRunning() async {
        let disk = SlowDisk()
        #expect(await disk.holds {
            let trust = TrustStore(testing: TrustMemory(), registrations: MachineRegistrations(store: Memory<Data>()),
                                   manual: Memory<[String]>(), cache: SlowCache(disk: disk))
            let stores = MachineStores(trust: trust, recent: Memory<[RecentMachine]>(),
                                       options: Memory<[MachineID: MachineOptions]>(), seeds: Memory<[String]>())
            _ = await MachineList(stores: stores, clock: Date.init, query: { _ in nil }).state
        })
    }

    @Test func aSlowProtectedFolderLeavesTheRestOfTheAppRunning() async {
        let disk = SlowDisk()
        #expect(await disk.holds {
            _ = try? await ProtectedFolder(prepare: { disk.hold() }).prepare(unlocked: true)
        })
    }

    @Test func theProtectedFolderIsTriedUntilItIsReadyAndNeverWhileLocked() async throws {
        let tries = Atomic(0)
        let folder = ProtectedFolder {
            if tries.add(1, ordering: .relaxed).newValue == 1 { throw CocoaError(.fileWriteOutOfSpace) }
        }
        #expect(try await !folder.prepare(unlocked: false))
        #expect(tries.load(ordering: .relaxed) == 0)
        // The reason arrives as it is: the screen tells the lack of space from the rest.
        await #expect { try await folder.prepare(unlocked: true) } throws: { ($0 as? CocoaError)?.code == .fileWriteOutOfSpace }
        #expect(try await folder.prepare(unlocked: true))
        #expect(try await folder.prepare(unlocked: true))
        // Locking later does not undo it.
        #expect(try await folder.prepare(unlocked: false))
        #expect(tries.load(ordering: .relaxed) == 2)
    }
}
