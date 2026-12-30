import Access
import Darwin
import Foundation
import Synchronization

/// Answers in system order. Access decides which addresses may be dialled.
struct SystemResolver: AddressResolver {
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
        guard !name.utf8.contains(0) else { return [] }
        if let literal = IPAddress(literal: name) { return [literal] }

        let request = Request()
        let addresses = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard request.install(continuation, for: name) else { return }
                Self.workers.addOperation {
                    guard let name = request.nameToResolve else { return }
                    request.finish(.success(resolve(name)))
                }
            }
        } onCancel: {
            request.finish(.failure(CancellationError()))
        }
        try Task.checkCancellation()
        return addresses
    }

    private func resolve(_ name: String) -> [IPAddress] {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        // Zero flags: no mapped IPv4 and no request for a canonical name.
        var head: UnsafeMutablePointer<addrinfo>?
        guard lookup(name, &hints, &head) == 0, let head else { return [] }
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
        private enum State {
            case pending
            case waiting(String, CheckedContinuation<[IPAddress], any Error>)
            case finished
        }

        private let state = Mutex(State.pending)

        func install(_ continuation: CheckedContinuation<[IPAddress], any Error>, for name: String) -> Bool {
            let waiting = state.withLock { state in
                guard case .pending = state else { return false }
                state = .waiting(name, continuation)
                return true
            }
            if !waiting { continuation.resume(throwing: CancellationError()) }
            return waiting
        }

        var nameToResolve: String? {
            state.withLock {
                if case .waiting(let name, _) = $0 { return name }
                return nil
            }
        }

        func finish(_ result: Result<[IPAddress], any Error>) {
            let continuation = state.withLock { state -> CheckedContinuation<[IPAddress], any Error>? in
                defer { state = .finished }
                if case .waiting(_, let continuation) = state { return continuation }
                return nil
            }
            continuation?.resume(with: result)
        }
    }
}
