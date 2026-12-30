/// Only the engine runs in the long-lived reader and writer tasks. Keeping the
/// public owner there would prevent its deinit from cancelling the visit.
actor ScreenEngine {
    private let wire: Wire
    private let clock: any HandshakeClock
    private var remaining: Duration
    private var deadline: Duration?
    private var cancelAlarm: (@Sendable () -> Void)?
    private var started = false
    private var ended = false
    private var terminalPublished = false
    private var mismatchReported = false
    /// Recorded before this motor received the link. Nothing that the motor accepts came first.
    private var earlier: LinkLoss?
    private var events: [ScreenEvent] = []
    private var nextWaiter: UInt64 = 0
    private var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    private var challenge: [UInt8] = []
    private var answer: CheckedContinuation<AuthenticationResponse?, Never>?
    private var pendingResponse: AuthenticationResponse?
    private var dimensions: Dimensions?
    private var displayed: ScreenFrame?
    var pixels: [UInt32] = []

    private struct Admission {
        var remaining: ArraySlice<RemoteInput>
        let progress: InputProgress?
        let result: CheckedContinuation<Bool, Never>
    }

    private var admissions: [Admission] = []
    private var inputs = InputQueue()
    private var request: [UInt8]?
    private var writer: Task<Void, Never>?

    init(link: any RFBLink, clock: any HandshakeClock = MonotonicClock(),
         remaining: Duration = .seconds(30), until limit: Duration? = nil) {
        wire = Wire(link: link)
        self.clock = clock
        let capped = min(remaining, .seconds(30))
        self.remaining = capped
        deadline = limit ?? clock.now + capped
    }

    func begin(after loss: LinkLoss) { earlier = loss }

    /// The caller owns this task for the entire lifetime of the attempt.
    func start() async {
        guard !started, !ended else { return }
        started = true
        await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                if let loss = await wire.link.loss { throw loss.reason }
                guard !ended, let deadline, deadline > clock.now else { throw ScreenEnd.timeout }
                arm(deadline)
                try await authenticate()
                let size = try await wire.initialize()
                guard !ended, let limit = self.deadline, clock.now < limit else { throw ScreenEnd.timeout }
                disarm()
                dimensions = size
                pixels = Array(repeating: 0xff000000, count: size.width * size.height)
                publish(.connected(width: size.width, height: size.height))
                while !ended {
                    let frame = try await nextFrame(from: wire, size: size)
                    guard !ended else { return }
                    if case .frame = events.last { events.removeLast() }
                    publish(frame)
                    request = size.request(incremental: true)
                    wakeWriter()
                }
            } catch {
                await finish(Task.isCancelled ? .cancelled : (error as? ScreenEnd ?? .dropped))
            }
        } onCancel: {
            Task { await self.finish(.cancelled) }
        }
    }

    private func arm(_ limit: Duration) {
        deadline = limit
        cancelAlarm = clock.schedule(at: limit) { [weak self] in await self?.expire(limit) }
    }

    private func expire(_ limit: Duration) async {
        if deadline == limit && clock.now >= limit { await finish(.timeout) }
    }

    private func disarm() {
        deadline = nil
        cancelAlarm?()
        cancelAlarm = nil
    }

    private func authenticate() async throws {
        challenge = try await wire.negotiate()
        guard !ended, let deadline else { challenge.wipe(.challenge); throw ScreenEnd.dropped }
        remaining = deadline - clock.now
        guard remaining > .zero else { throw ScreenEnd.timeout }
        disarm()
        guard let response = await withCheckedContinuation({ continuation in
            answer = continuation
            publish(.passwordRequired)
        }) else { throw ScreenEnd.authenticationFailed }
        defer {
            response.wipe()
            pendingResponse = nil
        }
        guard !ended, let limit = self.deadline, clock.now < limit else { throw ScreenEnd.timeout }
        try await wire.link.writeResponse(response)
    }

    public func submit(_ password: consuming SecretBuffer) {
        guard !ended, let answer, !password.isEmpty else { return }
        self.answer = nil
        arm(clock.now + remaining)
        defer {
            challenge.wipe(.challenge)
            challenge = []
        }
        pendingResponse = try? AuthenticationResponse(password.response(to: challenge))
        answer.resume(returning: pendingResponse)
    }

    /// Cancellation only ends this wait. A wake-up does not transfer ownership of an event.
    public func next() async -> ScreenEvent? {
        while events.isEmpty && !terminalPublished && !Task.isCancelled {
            nextWaiter &+= 1
            let id = nextWaiter
            await withTaskCancellationHandler {
                await withCheckedContinuation { waiters[id] = $0 }
            } onCancel: {
                Task { await self.cancelWait(id) }
            }
        }
        guard !Task.isCancelled, !events.isEmpty else { return nil }
        let event = events.removeFirst()
        if case .frame(let snapshot) = event { displayed = snapshot }
        return event
    }

    private func cancelWait(_ id: UInt64) {
        waiters.removeValue(forKey: id)?.resume()
    }

    private func publish(_ event: ScreenEvent) {
        events.append(event)
        for waiter in waiters.values { waiter.resume() }
        waiters.removeAll()
    }

    public func send(_ input: RemoteInput) async {
        guard !ended, let dimensions else { return }
        do {
            try inputs.enqueue(input, within: dimensions)
            wakeWriter()
        } catch {
            await finish(.inputOverflow)
        }
    }

    /// Admit one event's batch in arrival order. Success is not a write receipt.
    /// Cancelling a suspended producer ends the attempt rather than leaving half a gesture.
    public func admit(_ batch: [RemoteInput], waitForSpace: Bool = true, progress: InputProgress? = nil) async -> Bool {
        guard !ended, let dimensions else { return false }
        if !waitForSpace {
            // A final release may not wait behind a stalled writer or overtake another batch.
            guard admissions.isEmpty else { return false }
            var candidate = inputs
            for input in batch {
                guard candidate.offer(input, within: dimensions) else { return false }
            }
            inputs = candidate
            wakeWriter()
            return true
        }
        guard !Task.isCancelled else {
            await finish(.cancelled)
            return false
        }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { result in
                admissions.append(Admission(remaining: batch[...], progress: progress, result: result))
                if admissions.count == 1 {
                    resumeAdmissions()
                    wakeWriter()
                }
            }
        } onCancel: {
            Task { await self.finish(.cancelled) }
        }
    }

    /// Fill the freed slot on this actor before yielding, so a later caller cannot take it.
    private func resumeAdmissions() {
        guard !ended, let dimensions else {
            for admission in admissions { admission.result.resume(returning: false) }
            admissions.removeAll()
            return
        }
        while !admissions.isEmpty {
            while let next = admissions[0].remaining.first {
                guard inputs.offer(next, within: dimensions, progress: admissions[0].progress) else { return }
                admissions[0].remaining.removeFirst()
            }
            admissions.removeFirst().result.resume(returning: true)
        }
    }

    private func wakeWriter() {
        if writer == nil { writer = Task { await drain() } }
    }

    private func drain() async {
        defer { writer = nil }
        do {
            while !ended {
                guard let packet = request.map({ (bytes: $0, progress: nil as InputProgress?) }) ?? inputs.pop() else { return }
                request = nil
                resumeAdmissions()
                try await wire.link.write(packet.bytes)
                packet.progress?.settled()
            }
        } catch {
            await finish(.dropped)
        }
    }

    func linkLost(_ cause: LinkLoss) async { await finish(cause.reason) }
    public func background() async { await finish(.background) }
    public func close() async { await finish(.closedByOwner) }
    public func cancel() async { await finish(.cancelled) }

    private func finish(_ reason: ScreenEnd) async {
        // A rekey warning can arrive while the first caller awaits a stale loss snapshot.
        if reason == .hostKeyMismatch && !terminalPublished { mismatchReported = true }
        guard !ended else { return }
        ended = true
        let reason = earlier?.reason ?? reason
        resumeAdmissions()
        disarm()
        writer?.cancel()
        inputs = InputQueue()
        request = nil
        dimensions = nil
        pixels = []
        displayed?.discard()
        displayed = nil
        events.removeAll()
        challenge.wipe(.challenge)
        pendingResponse?.wipe()
        pendingResponse = nil
        answer?.resume(returning: nil)
        answer = nil

        // The adapter records loss before unblocking I/O. Its callback may arrive
        // later, so resolve generic stream failures using the retained cause.
        let loss = await wire.link.loss
        let cause: ScreenEnd = switch loss {
        case _ where mismatchReported: .hostKeyMismatch
        case .hostKeyMismatch: .hostKeyMismatch
        case let retained? where reason == .dropped || reason == .unreachable: retained.reason
        default: reason
        }
        terminalPublished = true
        publish(.closed(cause))
        await wire.link.close()
    }
}
