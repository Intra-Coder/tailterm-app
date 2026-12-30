import Testing
@testable import RemoteScreen

typealias Bytes = [UInt8]
let version = Bytes("RFB 003.008\n".utf8)
let challenge = Bytes(0...15)
let greeting = version + [2, 1, 2] + challenge
let success = greeting + [0, 0, 0, 0]
let format = hex("2018000100ff00ff00ff100800000000")
let choice = version + [2]
let authenticated = choice + hex("b866924125c8eebb9debc1db61c538e2") + [1]

func u16(_ n: Int) -> Bytes { [UInt8(n >> 8), UInt8(truncatingIfNeeded: n)] }
func u32(_ n: Int) -> Bytes { u16((n >> 16) & 65535) + u16(n & 65535) }

func setup(_ width: Int = 4, _ height: Int = 3, name: Int = 0, pixels: Bytes = format) -> Bytes {
    u16(width) + u16(height) + pixels + u32(name)
}

func submit(_ screen: RemoteScreen, _ text: String = "password") async {
    var units = Array(text.utf16)
    let secret = SecretBuffer(&units)
    await screen.submit(secret)
    #expect(units.allSatisfy { $0 == 0 })
}

/// One in-memory Machine. A blocked read or write resumes on close, even during cancellation.
actor Peer: RFBLink {
    private var bytes: ArraySlice<UInt8>
    private let chunk: Int
    private var eof: Bool
    private var reader: CheckedContinuation<Void, Never>?
    private var writer: CheckedContinuation<Void, Never>?
    private var gated = false
    private var holdAfterSetup = false
    private var recordedLoss: LinkLoss?
    private var afterSnapshot: (@Sendable () async -> Void)?

    var loss: LinkLoss? {
        get async {
            let snapshot = recordedLoss
            let action = afterSnapshot
            afterSnapshot = nil
            await action?()
            return snapshot
        }
    }

    func afterNextLossSnapshot(_ action: @escaping @Sendable () async -> Void) {
        afterSnapshot = action
    }

    private(set) var reads = 0
    private var failure: ChannelFailure?

    struct ChannelFailure: Error {
        let detail: String
    }

    func fail(_ detail: String) {
        failure = ChannelFailure(detail: detail)
        feed([], eof: true)
    }

    func retainLoss(_ cause: LinkLoss) { recordedLoss = cause }

    func invalidate(_ cause: LinkLoss) {
        retainLoss(cause)
        feed([], eof: true)
    }

    func pauseAfterSetup() { holdAfterSetup = true }
    func acknowledgeSetup() {
        holdAfterSetup = false
        signal()
    }
    private var changed: [CheckedContinuation<Void, Never>] = []
    private(set) var writes: [Bytes] = []
    private(set) var closes = 0
    private var loseOnClose = false
    func dropRouteOnClose() { loseOnClose = true }
    var output: Bytes { writes.flatMap { $0 } }

    init(_ bytes: Bytes = [], eof: Bool = false, chunk: Int = 16_384) {
        self.bytes = bytes[...]
        self.eof = eof
        self.chunk = chunk
    }

    private func signal() {
        let pending = changed
        changed.removeAll()
        for waiter in pending { waiter.resume() }
    }

    func waitForRead() async {
        while reader == nil && closes == 0 { await withCheckedContinuation { changed.append($0) } }
    }

    func waitForClose() async {
        while closes == 0 { await withCheckedContinuation { changed.append($0) } }
    }

    func waitForWrite() async {
        while writer == nil && closes == 0 { await withCheckedContinuation { changed.append($0) } }
    }

    func waitForOutput(_ count: Int) async {
        while writes.count < count && closes == 0 { await withCheckedContinuation { changed.append($0) } }
    }

    func feed(_ more: Bytes, eof: Bool = false) {
        bytes.append(contentsOf: more)
        self.eof = eof
        reader?.resume()
        reader = nil
    }

    func gate(_ enabled: Bool) {
        gated = enabled
        if !enabled {
            writer?.resume()
            writer = nil
        }
    }

    private var finalRead: Bytes?
    func completeReadOnClose(_ bytes: Bytes) { finalRead = bytes }

    /// The transport has already received bytes (or EOF) when it records the loss.
    func completeRead(_ result: Bytes, retaining cause: LinkLoss?) {
        #expect(reader != nil)
        recordedLoss = cause
        finalRead = result
        feed([], eof: true)
    }

    func read(upTo limit: Int) async throws -> Bytes {
        reads += 1
        while holdAfterSetup && writes.count >= 5 && closes == 0 {
            await withCheckedContinuation { changed.append($0) }
        }
        while bytes.isEmpty && !eof && closes == 0 {
            await withCheckedContinuation { reader = $0; signal() }
        }
        if let finalRead {
            self.finalRead = nil
            #expect(finalRead.count <= limit)
            return finalRead
        }
        guard closes == 0, recordedLoss == nil else { throw ScreenEnd.dropped }
        if let failure { throw failure }
        let result = Bytes(bytes.prefix(min(chunk, limit)))
        bytes.removeFirst(result.count)
        return result
    }

    private func waitForCapacity() async throws {
        if gated && closes == 0 {
            #expect(writer == nil)
            await withCheckedContinuation { writer = $0; signal() }
        }
        guard closes == 0, recordedLoss == nil else { throw ScreenEnd.dropped }
    }

    func writeResponse(_ response: AuthenticationResponse) async throws {
        try await waitForCapacity()
        try response.withBytes { writes.append(Bytes($0)) }
        signal()
    }

    func write(_ message: Bytes) async throws {
        try await waitForCapacity()
        writes.append(message)
        signal()
    }

    private(set) var holdingClose = false
    func holdClose(_ hold: Bool) {
        holdingClose = hold
        signal()
    }

    func close() async {
        closes += 1
        signal()
        if loseOnClose { recordedLoss = .routeLost }
        while holdingClose { await withCheckedContinuation { changed.append($0) } }
        feed([], eof: true)
        gate(false)
        signal()
    }
}

func replay(_ bytes: Bytes, chunk: Int = 16_384, expectFrame: Bool = false) async -> ([ScreenEvent], Bytes) {
    let peer = Peer(bytes, eof: !expectFrame, chunk: chunk)
    await peer.pauseAfterSetup()
    let screen = RemoteScreen(link: peer)
    async let run: Void = screen.start()
    var events = [ScreenEvent]()
    while let event = await screen.next() {
        if event == .passwordRequired {
            await submit(screen)
        } else {
            if case .connected = event { await peer.acknowledgeSetup() }
            if case .frame(let snapshot) = event, let pixels = snapshot.pixels {
                events.append(.frame(ScreenFrame(width: snapshot.width, height: snapshot.height, pixels: pixels)))
                await peer.feed([], eof: true)
            } else {
                events.append(event)
            }
        }
    }
    await run
    #expect(await peer.closes == 1)
    return (events, await peer.output)
}
