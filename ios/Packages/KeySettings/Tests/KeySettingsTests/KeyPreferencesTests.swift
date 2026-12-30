import Foundation
import KeySettings
import Machines
import Synchronization
import Testing

/// Holds the disk without sleeping. The system then cannot take the thread for a
/// blocked one and lend another, which would hide a store on the pool.
private final class SlowDisk: MachineStore {
    enum Step: CaseIterable { case load, save }

    let held = Atomic(0)
    let free = Atomic(false)
    let late = Atomic(false)
    private let slow: Step
    private let stored: Mutex<Data?>

    init(slow: Step, stored: Data? = nil) {
        self.slow = slow
        self.stored = Mutex(stored)
    }

    var bytes: Data? { stored.withLock { $0 } }

    private func hold(_ step: Step) {
        guard step == slow else { return }
        held.add(1, ordering: .relaxed)
        let end = ContinuousClock.now + .seconds(10)
        while !free.load(ordering: .relaxed), !late.load(ordering: .relaxed) {
            if ContinuousClock.now > end { return late.store(true, ordering: .relaxed) }
            sched_yield()
        }
    }

    func load() throws -> Data? { hold(.load); return bytes }
    func save(_ value: Data) throws { hold(.save); stored.withLock { $0 = value } }

    /// Waits until this many operations hold the disk, then lets them go. After the limit nobody holds it.
    func release(after count: Int) async {
        while held.load(ordering: .relaxed) < count, !late.load(ordering: .relaxed) { await Task.yield() }
        free.store(true, ordering: .relaxed)
    }
}

private func choice(_ action: KeyEditor.Action) -> String {
    var editor = KeyEditor()
    editor.edit(action)
    return editor.draft.encoded
}

@Suite(.serialized) struct KeyPreferencesTests {
    @Test(arguments: SlowDisk.Step.allCases)
    private func aSlowDiskLeavesTheRestOfTheAppRunning(_ step: SlowDisk.Step) async {
        let disk = SlowDisk(slow: step)
        let cores = ProcessInfo.processInfo.activeProcessorCount
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<cores {
                group.addTask {
                    let keys = KeyPreferences(store: disk)
                    if step == .load { _ = try? await keys.load() }
                    else { try? await keys.save(KeyLayout().encoded, physical: false) }
                }
            }
            // Every core has the keys in the middle of the disk, and this task still runs.
            await disk.release(after: cores)
        }
        #expect(disk.late.load(ordering: .relaxed) == false)
    }

    @MainActor
    @Test func theLastChoiceStaysWhenTheDiskIsSlow() async throws {
        let disk = SlowDisk(slow: .save)
        let keys = KeyPreferences(store: disk)
        let before = try await keys.load()
        let first = choice(.toggle(.alt)), last = choice(.move(.tilde, to: 0))
        // The owner chooses, opens the keys again and chooses once more, all before the disk answers.
        let saving = Task { try await keys.save(first, physical: true, replacing: before) }
        let again = Task {
            let seen = try await keys.load()
            try await keys.save(last, physical: false, replacing: seen)
            return seen
        }
        await disk.release(after: 1)
        try await saving.value
        let seen = try await again.value
        #expect(seen.editor.saved.encoded == first)
        #expect(seen.physical)
        // The first choice cannot come back over the last one.
        #expect(try await keys.changed(since: before))
        await #expect(throws: StorageFailure.self) { try await keys.save(first, physical: true, replacing: before) }
        let reopened = try await KeyPreferences(store: disk).load()
        #expect(reopened.editor.saved.encoded == last)
        #expect(!reopened.physical)
        #expect(disk.late.load(ordering: .relaxed) == false)
    }

    @Test func keysThatWereNotReadAreNeverReplaced() async throws {
        let stored = Data(#"{"layout":"+Tab,-Escape","physical":true}"#.utf8)
        let disk = SlowDisk(slow: .load, stored: stored)
        let keys = KeyPreferences(store: disk)
        let reading = Task { try await keys.load() }
        // What a window would write if it took the default for the answer.
        let early = Task { try await keys.save(KeyLayout().encoded, physical: false) }
        await disk.release(after: 1)
        let read = try await reading.value
        #expect(read.physical)
        #expect(read.editor.saved.shown == [.tab])
        await #expect(throws: StorageFailure.self) { try await early.value }
        #expect(disk.bytes == stored)
    }

    @Test func theStoredFormatDoesNotChange() async throws {
        let disk = SlowDisk(slow: .load)
        disk.free.store(true, ordering: .relaxed)
        let layout = choice(.toggle(.alt))
        try await KeyPreferences(store: disk).save(layout, physical: true)
        let object = try JSONSerialization.jsonObject(with: #require(disk.bytes)) as? [String: Any]
        #expect(object?.count == 2)
        #expect(object?["layout"] as? String == layout)
        #expect(object?["physical"] as? Bool == true)
    }
}
