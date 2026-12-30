import FileBrowser
import Foundation
import Synchronization
import Testing
import Transfers

@Test func viewers() async throws {
    let disk = try Disk()
    let visit = Transfers(cache: await disk.cache(), source: { _ in Source() })
    for suffix in ["PNG", "jpeg", "JPG", "gif", "webp"] {
        await visit.send(.open(try await intent("a." + suffix)))
        #expect(await visit.takeOpening()?.viewer == .image)
        #expect(await visit.takeOpening() == nil)
        #expect(await visit.state.phase == .viewing(.image))
        await visit.send(.dismiss)
        #expect(disk.files.isEmpty)
    }
    await visit.send(.open(try await intent("arquivo.zip")))
    #expect(await visit.state.phase == .idle)
    #expect(disk.files.isEmpty)
    await visit.send(.dismiss)
    #expect(await visit.state.phase == .idle)
}

@Test func selectiveDelivery() async throws {
    let disk = try Disk()
    let visit = Transfers(cache: await disk.cache(), source: { _ in Source() })
    let original = "Orçamento 2.pdf"
    await visit.send(.open(try await intent(original)))
    let opening = try #require(await visit.takeOpening())
    #expect(opening.viewer == .pdf)
    #expect(await visit.takeOpening() == nil)
    let delivery = try await visit.sharePDF(opening)
    #expect(delivery.suggestedName == original)
    #expect(delivery.url != opening.url)
    #expect(UUID(uuidString: delivery.url.deletingPathExtension().lastPathComponent) != nil)
    await visit.send(.dismiss)
    #expect(disk.files == [delivery.url.lastPathComponent])
    #expect(try Data(contentsOf: delivery.url) == Data([1, 2]))
    await visit.finish(delivery)
    #expect(disk.files.isEmpty)
    let hostile = "..\\\u{202e}" + String(repeating: "ú", count: 300) + ".PDF"
    await visit.send(.open(try await intent(hostile)))
    let newOpening = try #require(await visit.takeOpening())
    let other = try await visit.sharePDF(newOpening)
    #expect(!other.suggestedName.contains(".."))
    #expect(!other.suggestedName.contains("\\"))
    #expect(!other.suggestedName.contains("\u{202e}"))
    #expect(other.suggestedName.utf8.count <= 255)
    #expect(other.suggestedName.lowercased().hasSuffix(".pdf"))
    await visit.send(.close)
    await visit.finish(delivery)
    #expect(disk.files == [other.url.lastPathComponent])
    await visit.finish(other)
    #expect(disk.files.isEmpty)
}

@Test func waitsAndBack() async throws {
    let disk = try Disk()
    let file = try await intent()
    for wait: VisitWait in [.approval, .vpn] {
        for cancel in [true, false] {
            let gate = Gate()
            let attempts = Mutex<[FileIntent]>([])
            let visit = Transfers(cache: await disk.cache(), reconnect: { notify in
                await notify(wait)
                await gate.wait()
                await notify(nil)
                return .success(())
            }, source: { _ in
                let first = attempts.withLock { $0.append(file); return $0.count == 1 }
                return first ? Source(error: .ended(.dropped)) : Source()
            })
            await visit.send(.open(file))
            let retry = Task { await visit.send(.retry) }
            try await eventually { await visit.state.phase == .waiting(wait) }
            await visit.send(.ended(.dropped))
            #expect(await visit.state.phase == .waiting(wait))
            if cancel {
                defer { Task { await gate.release() } }
                let back = Task { await visit.send(.dismiss) }
                try await eventually { await visit.state.phase == .idle }
                await back.value
                #expect(await gate.count == 1)
                await gate.release()
            } else {
                await gate.release()
            }
            await retry.value
            #expect(await visit.state.phase == (cancel ? .idle : .ready))
            #expect(attempts.withLock { $0.count } == (cancel ? 1 : 2))
            await visit.send(.close)
        }
    }
}

@Test func unavailableAndStaleViewer() async throws {
    let disk = try Disk()
    let visit = Transfers(cache: await disk.cache(), source: { _ in Source() })
    let first = try await intent("um.pdf")
    let next = try await intent("dois.pdf")
    await visit.send(.open(first))
    let old = try #require(await visit.takeOpening())
    await visit.send(.open(next))
    let active = try #require(await visit.takeOpening())
    await #expect(throws: PDFShareFailure.cancelled) { try await visit.sharePDF(old) }
    await visit.send(.unavailable(old))
    #expect(await visit.state.phase == .viewing(.pdf))
    await visit.send(.unavailable(active))
    #expect(await visit.state.phase == .failed(.cannotOpen))
    #expect(await visit.state.name == "dois.pdf")
    #expect(await visit.state.canRetry)
    #expect(disk.files.isEmpty)
    await visit.send(.retry)
    #expect(await visit.state.phase == .ready)
    await visit.send(.dismiss)
    #expect(disk.files.isEmpty)
    await visit.send(.dismiss)
    #expect(await visit.state.phase == .idle)
}

@Test func cannotShareWhileLeaving() async throws {
    let disk = try Disk()
    let last = Gate(), closing = Gate()
    let visit = Transfers(cache: await disk.cache(), source: { target in
        target == path("/um.pdf") ? Source() : Source(last: last, closing: closing)
    })
    await visit.send(.open(try await intent("um.pdf")))
    let pdf = try #require(await visit.takeOpening())
    let preview = Task { try await visit.preview(path("/a.png")) }
    try await eventually { await last.count == 1 }
    let leave = Task { await visit.send(.close) }
    try await eventually { await closing.count == 1 }
    await #expect(throws: PDFShareFailure.cancelled) { try await visit.sharePDF(pdf) }
    try await eventually { await visit.state.phase == .closed }
    await closing.release()
    await #expect(throws: TransferFailure.cancelled) { try await preview.value }
    await leave.value
    #expect(disk.files.isEmpty)
}
