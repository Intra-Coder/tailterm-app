#if TAILTERMTEST && targetEnvironment(simulator)
import Access
import Darwin
@testable import Directory
import Foundation
@testable import Machines
import Synchronization
import TransportBridge
import XCTest
@testable import Tailterm

final class SystemResolverTests: XCTestCase {
    func testLiteralsNeverEnterNameLookup() async throws {
        let resolver = SystemResolver { _, _, _ in
            XCTFail("A literal reached the name lookup")
            return EAI_NONAME
        }
        for literal in ["127.0.0.1", "::1"] {
            let answers = try await resolver.addresses(for: literal)
            XCTAssertEqual(answers, [try XCTUnwrap(IPAddress(literal: literal))])
        }
    }

    func testSystemNumericAliasesAreRejectedBeforeNameLookup() async throws {
        let value: UInt32 = 0x64400007
        let aliases: [(name: String, address: String, scope: UInt32?)] = [
            ("0x64400007", "100.64.0.7", nil),
            (String(value), "100.64.0.7", nil),
            ("0" + String(value, radix: 8), "100.64.0.7", nil),
            ("100.4194311", "100.64.0.7", nil),
            ("100.64.000.007", "100.64.0.7", nil),
            ("fe80::1%1", "fe80::1", 1),
        ]
        // Establish what libc returns with the same hints as an unguarded lookup.
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                for alias in aliases {
                    Self.assertUnprotectedAddress(alias.address, scope: alias.scope, for: alias.name)
                }
                done.resume()
            }
        }

        let resolver = SystemResolver { _, _, _ in
            XCTFail("An address alias reached the name lookup")
            return EAI_NONAME
        }
        for alias in aliases {
            do {
                _ = try await resolver.addresses(for: alias.name)
                XCTFail("Accepted address alias: \(alias.name)")
            } catch let failure as SystemResolver.Failure {
                XCTAssertEqual(failure, .unsupportedLiteral, alias.name)
            }
        }
    }

    func testNumericLookingNameReachesNameLookup() async throws {
        let calls = Mutex<[String]>([])
        let resolver = SystemResolver { name, hints, result in
            calls.withLock { $0.append(name) }
            XCTAssertEqual(hints.pointee.ai_flags, 0)
            var numeric = hints.pointee
            numeric.ai_flags = AI_NUMERICHOST
            return getaddrinfo("127.0.0.1", nil, &numeric, result)
        }
        let name = "0x64400007-lab"
        let answers = try await resolver.addresses(for: name)
        XCTAssertEqual(answers, [try XCTUnwrap(IPAddress(literal: "127.0.0.1"))])
        XCTAssertEqual(calls.withLock { $0 }, [name])
    }

    func testEmbeddedNULIsRejectedBeforeNameLookup() async throws {
        let resolver = SystemResolver { _, _, _ in
            XCTFail("A name containing NUL reached the name lookup")
            return EAI_NONAME
        }
        do {
            _ = try await resolver.addresses(for: "::1\0brisa")
            XCTFail("Accepted an input that libc would truncate")
        } catch let failure as SystemResolver.Failure {
            XCTAssertEqual(failure, .invalidName)
        }
    }

    func testLookupWithoutAddressesReturnsAnEmptyList() async throws {
        for status in [EAI_NONAME, EAI_NODATA, 0] {
            let resolver = SystemResolver { _, _, _ in status }
            let answers = try await resolver.addresses(for: "brisa")
            XCTAssertEqual(answers, [], "getaddrinfo status: \(status)")
        }
    }

    func testLookupFailuresReportClosedReasons() async throws {
        let failures: [(Int32, SystemResolver.Failure)] = [
            (EAI_AGAIN, .temporary), (EAI_FAIL, .permanent), (EAI_SYSTEM, .system), (EAI_MEMORY, .memory),
            (EAI_ADDRFAMILY, .unexpected), (EAI_BADFLAGS, .unexpected), (EAI_FAMILY, .unexpected),
            (EAI_SERVICE, .unexpected), (EAI_SOCKTYPE, .unexpected), (EAI_BADHINTS, .unexpected),
            (EAI_PROTOCOL, .unexpected), (EAI_OVERFLOW, .unexpected), (Int32.max, .unexpected),
        ]
        for (status, expected) in failures {
            let resolver = SystemResolver { _, _, _ in status }
            do {
                _ = try await resolver.addresses(for: "brisa")
                XCTFail("Returned addresses instead of throwing for getaddrinfo status \(status)")
            } catch let failure as SystemResolver.Failure {
                XCTAssertEqual(failure, expected, "getaddrinfo status: \(status)")
            }
        }
    }

    func testLocalhostReturnsLoopbackInSystemOrder() async throws {
        let order = Mutex<[IPAddress]>([])
        let resolver = SystemResolver { name, hints, result in
            let status = getaddrinfo(name, nil, hints, result)
            guard status == 0 else { return status }
            var next = result.pointee
            while let entry = next {
                let item = entry.pointee
                next = item.ai_next
                var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let code = getnameinfo(item.ai_addr, item.ai_addrlen, &text, socklen_t(text.count),
                                       nil, 0, NI_NUMERICHOST)
                XCTAssertEqual(code, 0)
                let literal = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
                if let address = IPAddress(literal: literal) { order.withLock { $0.append(address) } }
            }
            return status
        }
        let answers = try await resolver.addresses(for: "localhost")
        let loopback = Set(["127.0.0.1", "::1"].compactMap(IPAddress.init(literal:)))
        XCTAssertFalse(answers.isEmpty)
        XCTAssertTrue(Set(answers).isSubset(of: loopback))
        XCTAssertEqual(answers, order.withLock { $0 })
    }

    func testInvalidNameReturnsNoAddresses() async throws {
        let answers = try await SystemResolver().addresses(for: "brisa.invalid.")
        XCTAssertTrue(answers.isEmpty)
    }

    func testIPv4AnswerStaysIPv4() async throws {
        let resolver = SystemResolver { _, hints, result in
            XCTAssertEqual(hints.pointee.ai_family, AF_UNSPEC)
            XCTAssertEqual(hints.pointee.ai_flags, 0)
            var numeric = hints.pointee
            numeric.ai_flags |= AI_NUMERICHOST
            return getaddrinfo("127.0.0.1", nil, &numeric, result)
        }
        let answers = try await resolver.addresses(for: "brisa")
        XCTAssertEqual(answers, [try XCTUnwrap(IPAddress(literal: "127.0.0.1"))])
    }

    func testResolvedLoopbackIsRejectedBeforeDialling() async throws {
        let (trust, registrations) = Self.memoryTrust()
        let dialer = RefusingDialer()
        let access = SSHAccess(trust: trust, resolver: SystemResolver(), dialer: dialer, networks: { nil })
        let machine = try XCTUnwrap(MachineID("localhost"))
        let target = Target(machine: machine, loginUser: "demo", mark: try registrations.mark(of: machine))

        do {
            let link = try await access.connect(target, purpose: .session, ui: Window())
            await link.close()
            XCTFail("A loopback answer passed the tailnet filter")
        } catch {
            XCTAssertEqual(error, .outsideTailnet)
        }
        XCTAssertEqual(dialer.calls.withLock { $0 }, 0)
    }

    func testCancellationLeavesTheWorkersBoundedAndDiscardsLateAnswers() async {
        let count = 16
        let capacity = 4
        let entered = expectation(description: "The workers are occupied")
        entered.expectedFulfillmentCount = capacity
        let returned = expectation(description: "Every cancelled caller returned")
        returned.expectedFulfillmentCount = count
        let drained = expectation(description: "The late answers and queued operations finished")
        let gate = DispatchSemaphore(value: 0)
        let calls = Mutex(0)
        let workers = Mutex<OperationQueue?>(nil)
        let lookup: SystemResolver.Lookup = { _, hints, result in
            XCTAssertFalse(Thread.isMainThread)
            XCTAssertTrue(withUnsafeCurrentTask { $0 == nil })
            let queue = OperationQueue.current
            XCTAssertEqual(queue?.maxConcurrentOperationCount, capacity)
            workers.withLock { $0 = queue }
            calls.withLock { $0 += 1 }
            entered.fulfill()
            guard gate.wait(timeout: .now() + .seconds(30)) == .success else {
                XCTFail("The test did not release a worker")
                return EAI_FAIL
            }
            var numeric = hints.pointee
            numeric.ai_flags |= AI_NUMERICHOST
            return getaddrinfo("127.0.0.1", nil, &numeric, result)
        }

        let attempts = (0..<count).map { _ in
            // Instances share the limit even when each caller creates its own resolver.
            Task {
                defer { returned.fulfill() }
                return try await SystemResolver(lookup: lookup).addresses(for: "brisa")
            }
        }
        defer {
            for attempt in attempts { attempt.cancel() }
            for _ in attempts { gate.signal() }
        }

        let started = await XCTWaiter.fulfillment(of: [entered], timeout: 10)
        XCTAssertEqual(started, .completed)
        guard started == .completed else { return }

        // Both the main actor and an unrelated Swift task can progress with all workers occupied.
        let responsive = expectation(description: "Unrelated tasks progressed")
        let check = Task { @MainActor in
            let answer = await Task.detached {
                try? await SystemResolver().addresses(for: "::1")
            }.value
            XCTAssertEqual(answer, [IPAddress(literal: "::1")!])
            responsive.fulfill()
        }
        defer { check.cancel() }
        await fulfillment(of: [responsive], timeout: 10)

        for attempt in attempts { attempt.cancel() }
        let cancelled = await XCTWaiter.fulfillment(of: [returned], timeout: 10)
        XCTAssertEqual(cancelled, .completed)
        guard cancelled == .completed else { return }
        for attempt in attempts {
            switch await attempt.result {
            case .success: XCTFail("A cancelled wait returned addresses")
            case .failure(let error): XCTAssertTrue(error is CancellationError)
            }
        }

        guard let queue = workers.withLock({ $0 }) else { return XCTFail("The workers have no queue") }
        queue.addBarrierBlock { drained.fulfill() }
        for _ in 0..<capacity { gate.signal() }
        await fulfillment(of: [drained], timeout: 10)
        XCTAssertEqual(calls.withLock { $0 }, capacity)
    }

    func testAnAlreadyCancelledTaskSkipsTheLookup() async {
        let lookup = SystemResolver { _, _, _ in
            XCTFail("A cancelled caller started a name lookup")
            return EAI_NONAME
        }
        let attempt = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await lookup.addresses(for: "brisa")
        }
        switch await attempt.result {
        case .success: XCTFail("A cancelled call succeeded")
        case .failure(let error): XCTAssertTrue(error is CancellationError)
        }
    }

    func testFailedLookupDoesNotLogTheNameToTheConsole() async throws {
        let name = "brisa.invalid."
        let output = try await Self.console {
            _ = try? await SystemResolver().addresses(for: name)
            let resolver = SystemResolver { _, _, _ in EAI_SYSTEM }
            _ = try? await resolver.addresses(for: name)
        }
        XCTAssertFalse(output.contains(name))
    }

    func testNoArgumentsAndDisabledLoginNeverResolveOrDial() async throws {
        let resolutions = Mutex(0)
        let resolver = SystemResolver { _, _, _ in
            resolutions.withLock { $0 += 1 }
            return EAI_NONAME
        }
        let dialer = RefusingDialer()
        for arguments in [[], ["-product-network", "-login-off"], ["-sample-release", "-product-network"]] {
            let composition = DeviceComposition(arguments: arguments, support: .temporaryDirectory)
            let (trust, _) = Self.memoryTrust()
            let reach = await MachineServices.reach(composition, trust: trust, resolver: resolver, dialer: dialer)
            XCTAssertNil(reach.access)
            let stores = MachineStores(trust: trust, recent: Memory<[MachineID]>(),
                                      options: Memory<[MachineID: MachineOptions]>(), seeds: Memory<[String]>())
            let list = MachineList(stores: stores, clock: Date.init, query: reach.query)
            await list.refresh()
            var seeds = try await list.editSeeds()
            seeds.input = "birch"
            seeds.add()
            try await list.save(seeds)
            await list.refresh()
            let events = await DeviceEvents(available: { true }, composition: composition, trust: trust, prepare: {})
            await events.start()
            await events.attach(list)
            _ = await events.changed(locking: true)
            await events.changed()?.value
            XCTAssertEqual(resolutions.withLock { $0 }, 0)
            XCTAssertEqual(dialer.calls.withLock { $0 }, 0)
        }
    }

    /// A new install names no Seed. The product network, with the test server behind it, is not
    /// touched until the person saves one.
    func testANewInstallNeverResolvesOrDialsUntilASeedIsSaved() async throws {
        let resolver = CountingResolver()
        let dialer = CountingDialer()
        let composition = DeviceComposition(arguments: ["-product-network"], support: .temporaryDirectory)
        let (trust, _) = Self.memoryTrust()
        let reach = await MachineServices.reach(composition, trust: trust, resolver: resolver, dialer: dialer)
        let access = try XCTUnwrap(reach.access as? SSHAccess)
        let stores = MachineStores(trust: trust, recent: Memory<[MachineID]>(),
                                   options: Memory<[MachineID: MachineOptions]>(), seeds: SettingsMemory())
        let window = Window()
        let list = MachineList(stores: stores, clock: Date.init, window: { window }, query: access.listQuery())
        await list.refresh()
        guard case .failed(.noSeeds, _) = await list.state.phase else { return XCTFail("No notice") }
        XCTAssertEqual(resolver.names.withLock { $0 }, [])
        XCTAssertEqual(dialer.calls.withLock { $0 }, 0)

        var seeds = try await list.editSeeds()
        seeds.input = "birch"
        seeds.add()
        seeds.loginUser = "demo"
        try await list.save(seeds)
        let saved = try await list.editSeeds()
        XCTAssertEqual(saved.loginUser, "demo")
        // The save starts the search, which waits for a window before it asks. A refresh made
        // meanwhile returns at once: only the search of the save is there to wait for.
        await list.finishSearching()
        XCTAssertEqual(Set(resolver.names.withLock { $0 }), ["birch"])
        XCTAssertGreaterThan(dialer.calls.withLock { $0 }, 0)
    }

    func testProductCompositionHasNoLoginOrSeedQuery() async {
        let composition = DeviceComposition(arguments: ["-login-off"], support: URL(fileURLWithPath: "/", isDirectory: true))
        let (trust, _) = Self.memoryTrust()
        let reach = await MachineServices.reach(composition, trust: trust)
        XCTAssertFalse(reach.sample)
        XCTAssertNil(reach.access)
        do {
            let context = SearchContext(id: UUID(), origin: .automatic, scene: nil, seeds: ["brisa"], initial: nil)
            _ = try await reach.query(SeedRequest(seed: Seed(name: "brisa", loginUser: "alex"), context: context, window: nil,
                                                  progress: SearchProgress {}))
            XCTFail("The product Seed query should be unavailable")
        } catch {
            XCTAssertEqual(String(describing: error), "transport")
        }
    }

    private static func assertUnprotectedAddress(_ address: String, scope: UInt32?, for name: String) {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var head: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(name, nil, &hints, &head)
        XCTAssertEqual(status, 0, name)
        guard let head else { return XCTFail("No unprotected answer for \(name)") }
        defer { freeaddrinfo(head) }
        let item = head.pointee
        var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        let code = getnameinfo(item.ai_addr, item.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST)
        XCTAssertEqual(code, 0, name)
        let host = String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        XCTAssertEqual(host.split(separator: "%").first.map(String.init), address, name)
        if let scope {
            guard item.ai_family == AF_INET6, let socket = item.ai_addr else {
                return XCTFail("Expected a scoped IPv6 answer for \(name)")
            }
            let scopeID = socket.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_scope_id }
            XCTAssertEqual(scopeID, scope, name)
        } else {
            XCTAssertEqual(item.ai_family, AF_INET, name)
        }
    }

    /// The hosted tests run serially. Capture both console streams in a pipe, with a reader
    /// outside the cooperative pool so that a full pipe cannot hold up the lookup.
    private static func console(while work: () async -> Void) async throws -> String {
        let pipe = Pipe()
        let streams = [STDOUT_FILENO, STDERR_FILENO]
        let writer = pipe.fileHandleForWriting
        let redirect = DispatchQueue(label: "tailterm.test.console")
        let saved: [Int32] = try await withCheckedThrowingContinuation { continuation in
            redirect.async {
                fflush(nil)
                let saved = streams.map { dup($0) }
                guard saved.allSatisfy({ $0 >= 0 }) else {
                    for fd in saved where fd >= 0 { close(fd) }
                    continuation.resume(throwing: POSIXError(.EIO))
                    return
                }
                let redirected = streams.allSatisfy { dup2(writer.fileDescriptor, $0) >= 0 }
                if redirected { continuation.resume(returning: saved) }
                else {
                    for (stream, fd) in zip(streams, saved) {
                        dup2(fd, stream)
                        close(fd)
                    }
                    continuation.resume(throwing: POSIXError(.EIO))
                }
            }
        }

        let reader = pipe.fileHandleForReading
        async let output: Data = withCheckedContinuation { continuation in
            DispatchQueue(label: "tailterm.test.console.reader").async {
                continuation.resume(returning: reader.readDataToEndOfFile())
            }
        }
        await work()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            redirect.async {
                fflush(nil)
                for (stream, fd) in zip(streams, saved) {
                    dup2(fd, stream)
                    close(fd)
                }
                writer.closeFile()
                continuation.resume()
            }
        }
        return await String(decoding: output, as: UTF8.self)
    }

    private static func memoryTrust() -> (TrustStore, MachineRegistrations) {
        let registrations = MachineRegistrations(store: Memory<Data>())
        return (TrustStore(testing: TestTrustStorage(), registrations: registrations, manual: Memory<[String]>()),
                registrations)
    }

    private final class Memory<Value: Sendable>: MachineStore {
        private let value = Mutex<Value?>(nil)
        func load() -> Value? { value.withLock { $0 } }
        func save(_ newValue: Value) { value.withLock { $0 = newValue } }
    }

    /// Keeps the user with the names, like the store of the product.
    private final class SettingsMemory: SeedSettingsStore {
        private let value = Mutex<SeedSettings?>(nil)
        func loadSettings() -> SeedSettings? { value.withLock { $0 } }
        func save(_ settings: SeedSettings) { value.withLock { $0 = settings } }
        func load() -> [String]? { loadSettings()?.names }
        func save(_ names: [String]) {
            value.withLock { $0 = SeedSettings(names: names, loginUser: $0?.loginUser) }
        }
    }

    private struct Window: AccessUI {
        let scene = UUID()
        func confirm(_ key: HostKey, for machine: MachineID, attempt: AttemptID) async -> Bool { false }
        func confirmSeed(_ prompt: SeedPrompt, attempt: AttemptID) async -> Bool { false }
        func approval(_ url: ApprovalURL, attempt: AttemptID) {}
        func progress(_ stage: AccessStage, attempt: AttemptID) {}
    }

    private final class CountingResolver: AddressResolver {
        let names = Mutex<[String]>([])
        func addresses(for name: String) async throws -> [IPAddress] {
            names.withLock { $0.append(name) }
            return [IPAddress(literal: "100.64.0.1")!]
        }
    }

    /// The only way to the test server, so no connection reaches it without being counted.
    private final class CountingDialer: SSHDialer {
        let calls = Mutex(0)
        private let server = TestDialer(ports: TestServer.ports["shell"].map { ["100.64.0.1": $0] } ?? [:])
        func connection(to literal: String, forwardPort: UInt16) throws(SSHCode) -> any SSHConnection {
            calls.withLock { $0 += 1 }
            return try server.connection(to: literal, forwardPort: forwardPort)
        }
    }

    private final class RefusingDialer: SSHDialer {
        let calls = Mutex(0)
        func connection(to literal: String, forwardPort: UInt16) throws(SSHCode) -> any SSHConnection {
            calls.withLock { $0 += 1 }
            throw .unreachable
        }
    }
}
#endif
