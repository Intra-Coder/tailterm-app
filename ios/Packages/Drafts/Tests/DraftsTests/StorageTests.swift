import Synchronization
import Foundation
import Testing
@testable import Drafts

@Test func roundTripAndIsolation() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let generation = try await store.put(lab.x)
    let fresh = lab.restart()
    let opened = try await fresh.load(lab.x, path: path)
    #expect(opened.draft?.edit == edit())
    #expect(opened.generation != generation)
    #expect(try await fresh.load(lab.y, path: path).draft == nil)
    let otherScope = Lab.scope(lab.y.machine.name, epoch: lab.x.persistentID)
    #expect(try await fresh.load(otherScope, path: path).draft == nil)
    #expect(try await fresh.load(lab.x, path: path.dropLast() + [0xfe]).draft == nil)
    let next = try await Lab.scope(name)
    #expect(try await fresh.load(next, path: path).draft == nil)
    await #expect(throws: DraftError.stale) { try await fresh.store(edit(3), generation: generation) }
    try await fresh.store(edit(4, "", over: sent), generation: opened.generation)
    #expect(try await lab.restart().load(lab.x, path: path).draft?.edit == edit(4, "", over: sent))
    #expect(try lab.disk.snapshot().count == 1)
}

@Test func staleWritersAndDiscard() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let old = try await store.put(lab.x)
    let opened = try await store.load(lab.x, path: path)
    let current = opened.generation
    await #expect(throws: DraftError.stale) { try await store.store(edit(5), generation: old) }
    try await store.store(edit(3, "new"), generation: current)
    await #expect(throws: DraftError.stale) { try await store.store(edit(2), generation: current) }
    await #expect(throws: DraftError.stale) { try await store.store(edit(3), generation: current) }
    await #expect(throws: DraftError.stale) { try await store.discard(opened.origin, revision: 2, generation: current) }
    let unknown = DraftOrigin(record: UUID())
    await #expect(throws: DraftError.stale) { try await store.discard(unknown, revision: 3, generation: current) }
    try await store.discard(opened.origin, revision: 3, generation: current)
    await #expect(throws: DraftError.stale) { try await store.store(edit(3), generation: current) }
    #expect(try await lab.restart().load(lab.x, path: path).draft == nil)
}

@Test func interruptedReplacement() async throws {
    let lab = try await Lab()
    for stop in WriteStep.allCases {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = try DraftFolder(root)
        _ = try await lab.restart(folder).put(lab.x)
        let victim = lab.restart(try DraftFolder(root) { step in if step == stop { throw Leak() } })
        let generation = try await victim.load(lab.x, path: path).generation
        let changed = Edit(text: "other text", crlf: false, finalNewline: true, base: sent, revision: 2)
        await #expect(throws: DraftError.storage) { try await victim.store(changed, generation: generation) }
        let recovered = try await lab.restart(DraftFolder(root)).load(lab.x, path: path)
        #expect(recovered.draft?.edit == (stop.published ? changed : edit()))
        #expect(try folder.snapshot().count == 1)
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            #expect(UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil)
            try assertPrivate(Data(contentsOf: file))
        }
    }
}

func assertPrivate(_ bytes: Data) {
    for sentinel in [name, "SECRET_TEXT_891", "secret-file-612", "target-432"] {
        #expect(bytes.range(of: Data(sentinel.utf8)) == nil)
        #expect(bytes.range(of: Data(Data(sentinel.utf8).base64EncodedString().utf8)) == nil)
    }
}

@Test func privateDiagnosticsAndInventoryErrors() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    let ref = try await store.reserve(g)
    let opened = try await store.load(lab.x, path: path)
    let bytes = try lab.disk.snapshot()
    assertPrivate(try #require(bytes.values.first))
    lab.disk.broken.withLock { $0 = true }
    await #expect(throws: DraftError.storage) { try await store.pending(lab.x) }
    await #expect(throws: DraftError.storage) { try await store.unreadableCopies() }
    do {
        _ = try await store.load(lab.x, path: path)
        Issue.record("Read succeeded")
    } catch { assertPrivate(Data(String(reflecting: error).utf8)) }
    lab.disk.broken.withLock { $0 = false }
    lab.disk.flip(try #require(bytes.keys.first))
    let inventory = try await store.pending(lab.x)
    let consent = try await store.requestDiscard { _ in true }
    for value: Any in [g, ref, opened, opened.draft!, edit(), inventory, inventory.unreadable, consent, lab.x] {
        assertPrivate(Data(String(describing: value).utf8))
        assertPrivate(Data(String(reflecting: value).utf8))
        var dumpText = ""
        dump(value, to: &dumpText)
        assertPrivate(Data(dumpText.utf8))
    }
    try await store.discardUnreadable(consent)
    #expect(try lab.disk.snapshot().isEmpty)
}

#if os(Linux)
import Glibc

// Run the same SwiftPM test executable in a fresh process. SIGKILL bypasses
// FileHandle.close, defer blocks, cancellation handlers and actor cleanup.
@Test func abruptDeath() async throws {
    let lab = try await Lab()
    let env = ProcessInfo.processInfo.environment
    if let folder = env["DRAFT_TEST_ROOT"] {
        let root = URL(fileURLWithPath: folder)
        let installation = try #require(UUID(uuidString: env["DRAFT_INSTALLATION"] ?? ""))
        let epoch = try #require(UUID(uuidString: env["DRAFT_EPOCH"] ?? ""))
        let scope = Lab.scope(name, epoch: epoch)
        let disk = try DraftFolder(root) { phase in
            if String(describing: phase) == env["DRAFT_STOP"] { _ = kill(getpid(), SIGKILL) }
        }
        let store = lab.restart(disk, installation: installation)
        let opened = try await store.load(scope, path: path)
        try await store.store(edit(2, "committed", over: sent), generation: opened.generation)
        Issue.record("Missed interruption")
        return
    }

    for phase in WriteStep.allCases {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try await lab.restart(DraftFolder(root)).put(lab.x)
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = ["--testing-library", "swift-testing", "--filter", "abruptDeath"]
        child.environment = ["DRAFT_TEST_ROOT": root.path, "DRAFT_EPOCH": lab.x.persistentID.uuidString,
                             "DRAFT_INSTALLATION": lab.installation.uuidString, "DRAFT_STOP": String(describing: phase),
                             "LD_LIBRARY_PATH": env["LD_LIBRARY_PATH"] ?? "",
                             "TMPDIR": FileManager.default.temporaryDirectory.path]
        let output = Pipe()
        child.standardOutput = output
        child.standardError = output
        try child.run()
        let log = output.fileHandleForReading.readDataToEndOfFile()
        child.waitUntilExit()
        assertPrivate(log)
        #expect(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL)
        let fresh = try await lab.restart(DraftFolder(root)).load(lab.x, path: path)
        #expect(fresh.draft?.edit == (phase.published ? edit(2, "committed", over: sent) : edit()))
        for file in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            try assertPrivate(Data(contentsOf: file))
        }
    }
}
#endif

@Test func discardedQuarantineCannotReturnFromDelayedWrite() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let g = try await store.put(lab.x)
    lab.disk.flip(try #require(try lab.disk.snapshot().keys.first))
    let grant = try await store.requestDiscard { _ in true }
    try await store.discardUnreadable(grant)
    await #expect(throws: DraftError.stale) { try await store.store(edit(2), generation: g) }
    #expect(try lab.disk.snapshot().isEmpty)
}

@Test func noEmptySaveAfterWriteFailure() async throws {
    let lab = try await Lab()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = lab.restart(try DraftFolder(root) { if $0 == .synchronized { throw Leak() } })
    let g = try await store.load(lab.x, path: path).generation
    await #expect(throws: DraftError.storage) { try await store.reserve(g) }
    #expect(try await store.pending(lab.x).pending.isEmpty)
    let good = lab.restart(try DraftFolder(root))
    _ = try await good.reserve(good.load(lab.x, path: path).generation)
    let fresh = try await store.load(lab.x, path: path)
    let ref = try #require(fresh.draft?.pending)
    await #expect(throws: DraftError.storage) { try await store.markPublishing(ref, generation: fresh.generation) }
    try await good.finishNotSent(ref)
    #expect(try await good.load(lab.x, path: path).draft?.edit == edit())
}

@Test func durableOrderAndFailures() async throws {
    for stopping in [SyncTarget.file, .directory, nil] {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let trace = Mutex<[String]>([])
        let disk = try DraftFolder(root, sync: { fd, target in
            trace.withLock { $0.append(String(describing: target)) }
            if target == stopping { throw Leak() }
            try DraftFolder.synchronize(fd, target)
        }) { step in trace.withLock { $0.append(String(describing: step)) } }
        let id = UUID()
        let bytes = Data([1,2,3])
        if stopping == nil { try disk.write(bytes, id: id, new: true) }
        else { #expect(throws: Leak.self) { try disk.write(bytes, id: id, new: true) } }
        let order = ["created", "partial", "written", "file", "synchronized", "committed", "directory", "durable"]
        let count = stopping == .file ? 4 : stopping == .directory ? 7 : 8
        #expect(trace.withLock { $0 } == Array(order.prefix(count)))
        #expect(try disk.snapshot()[id] == (stopping == .file ? nil : bytes))
        if stopping == .directory {
            #expect(throws: Leak.self) { try disk.remove(id) }
            #expect(try disk.snapshot().isEmpty)
        }
    }
}

@Test func registrationDefinesScope() async throws {
    let lab = try await Lab()
    #expect(lab.x.persistentID == lab.x.epoch.persistentID)
    let another = try await Lab()
    #expect(lab.x.persistentID != another.x.persistentID)
    let same = Lab.scope(name, epoch: lab.x.epoch.persistentID)
    #expect(same == lab.x)
}

@Test func privateDirectoryAndAbandonedStage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let manager = FileManager.default
    defer { try? manager.removeItem(at: root) }
    _ = try DraftFolder(root)
    let attributes = try manager.attributesOfItem(atPath: root.path)
    #expect(attributes[.posixPermissions] as? Int == 0o700)
    let stage = root.appendingPathComponent(UUID().uuidString + ".staging")
    try Data([1]).write(to: stage)
    _ = try DraftFolder(root)
    #expect(!manager.fileExists(atPath: stage.path))
    for target in [SyncTarget.file, .directory] {
        #expect(throws: DraftError.storage) { try DraftFolder.synchronize(-1, target) }
    }
}

@Test func existingDirectoryIsPrivate() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let manager = FileManager.default
    defer { try? manager.removeItem(at: root) }
    try manager.createDirectory(at: root, withIntermediateDirectories: false)
    try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    _ = try DraftFolder(root)
    let attributes = try manager.attributesOfItem(atPath: root.path)
    #expect(attributes[.posixPermissions] as? Int == 0o700)
}

// A lost confirmation leaves a record the writer must still be able to name.
@Test func firstWriteUsesAnnouncedRecord() async throws {
    let lab = try await Lab()
    let store = lab.restart()
    let opened = try await store.load(lab.x, path: path)
    #expect(opened.draft == nil)
    #expect(try await store.store(edit(), generation: opened.generation) == opened.origin)
    let found = try await store.load(lab.x, path: path)
    #expect(found.origin == opened.origin && found.draft?.reference.origin == opened.origin)
    let next = try await store.load(lab.y, path: path)
    #expect(next.origin != opened.origin)
    #expect(try await store.reserve(next.generation).record == next.origin.record)
}
