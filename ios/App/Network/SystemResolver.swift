import Access
import Darwin
import Foundation
import Synchronization

/// Answers in system order. Access decides which addresses may be dialled.
struct SystemResolver: AddressResolver {
    enum Failure: Error, Equatable {
        case invalidName
        case unsupportedLiteral
        case temporary
        case permanent
        case system
        case memory
        case unexpected
    }

    typealias Lookup = @Sendable (
        String, UnsafePointer<addrinfo>, UnsafeMutablePointer<UnsafeMutablePointer<addrinfo>?>
    ) -> Int32

    // All instances share the limit, including calls whose waiters already left.
    private static let workers: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "tailterm.resolver"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 4
        return queue
    }()

    private let lookup: Lookup

    init(lookup: @escaping Lookup = { getaddrinfo($0, nil, $1, $2) }) {
        self.lookup = lookup
    }

    func addresses(for name: String) async throws -> [IPAddress] {
        try Task.checkCancellation()
        guard !name.utf8.contains(0) else { throw Failure.invalidName }
        // Darwin's inet_pton can accept an IPv6 zone, which IPAddress cannot retain.
        if !name.unicodeScalars.contains("%"), let literal = IPAddress(literal: name) { return [literal] }

        let request = Request()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard request.install(continuation, for: name) else { return }
                Self.workers.addOperation {
                    guard let name = request.nameToResolve else { return }
                    request.finish(Result { try resolve(name, request: request) })
                }
            }
        } onCancel: {
            request.finish(.failure(CancellationError()))
        }
        try Task.checkCancellation()
        return try result.get()
    }

    private func resolve(_ name: String, request: Request) throws -> [IPAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        try Self.rejectUnsupportedLiteral(name, hints: hints)
        guard request.nameToResolve != nil else { throw CancellationError() }

        // Keep the system defaults for the name lookup.
        var head: UnsafeMutablePointer<addrinfo>?
        let status = lookup(name, &hints, &head)
        if status == EAI_NONAME || status == EAI_NODATA { return [] }
        guard status == 0 else { throw Self.failure(for: status) }
        guard let head else { return [] }
        defer { freeaddrinfo(head) }

        var answers: [IPAddress] = []
        var next: UnsafeMutablePointer<addrinfo>? = head
        while let entry = next {
            let item = entry.pointee
            next = item.ai_next
            if let address = Self.address(item) { answers.append(address) }
        }
        return answers
    }

    private static func rejectUnsupportedLiteral(_ name: String, hints: addrinfo) throws {
        var numeric = hints
        numeric.ai_flags = AI_NUMERICHOST
        var head: UnsafeMutablePointer<addrinfo>?
        // Use the system's numeric parser with name resolution disabled.
        switch getaddrinfo(name, nil, &numeric, &head) {
        case 0:
            if let head { freeaddrinfo(head) }
            throw Failure.unsupportedLiteral
        case EAI_NONAME, EAI_NODATA:
            return
        case let status:
            throw failure(for: status)
        }
    }

    private static func failure(for status: Int32) -> Failure {
        switch status {
        case EAI_AGAIN: .temporary
        case EAI_FAIL: .permanent
        case EAI_SYSTEM: .system
        case EAI_MEMORY: .memory
        default: .unexpected
        }
    }

    private static func address(_ item: addrinfo) -> IPAddress? {
        guard let address = item.ai_addr else { return nil }
        switch item.ai_family {
        case AF_INET where item.ai_addrlen >= MemoryLayout<sockaddr_in>.size:
            let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            return withUnsafeBytes(of: value) { IPAddress(bytes: Array($0)) }
        case AF_INET6 where item.ai_addrlen >= MemoryLayout<sockaddr_in6>.size:
            let value = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
            return withUnsafeBytes(of: value) { IPAddress(bytes: Array($0)) }
        default:
            return nil
        }
    }

    /// The caller can leave before the lookup starts or while libc still owns the worker.
    private final class Request: Sendable {
        typealias Continuation = CheckedContinuation<Result<[IPAddress], any Error>, Never>

        private enum State {
            case pending
            case waiting(String, Continuation)
            case finished
        }

        private let state = Mutex(State.pending)

        func install(_ continuation: Continuation, for name: String) -> Bool {
            let waiting = state.withLock { state in
                guard case .pending = state else { return false }
                state = .waiting(name, continuation)
                return true
            }
            if !waiting { continuation.resume(returning: .failure(CancellationError())) }
            return waiting
        }

        var nameToResolve: String? {
            state.withLock {
                if case .waiting(let name, _) = $0 { return name }
                return nil
            }
        }

        func finish(_ result: Result<[IPAddress], any Error>) {
            let continuation = state.withLock { state -> Continuation? in
                defer { state = .finished }
                if case .waiting(_, let continuation) = state { return continuation }
                return nil
            }
            continuation?.resume(returning: result)
        }
    }
}
