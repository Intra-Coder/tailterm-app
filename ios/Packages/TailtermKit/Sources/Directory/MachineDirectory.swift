import Foundation

public struct Seed: Sendable {
    public let name: String
    public var loginUser: String { Machine.OS.linux.loginUser }
}

public struct Machine: Sendable, Equatable {
    public enum OS: String, Sendable {
        case linux, macOS

        var loginUser: String { self == .macOS ? "macuser" : "alex" }
    }

    public let name: String
    public let magicDNSName: String
    public let tailnetAddresses: [String]
    public let os: OS
    public let online: Bool
    public let hostKeyCount: Int
    public var address: String { name }
    public var loginUser: String { os.loginUser }
}

public struct Discovery: Sendable {
    public struct Source: Sendable, Equatable {
        public let seed: String
        public let answeredAt: Date
    }

    public let seedsTried: [String]
    public let refreshed: Bool
    /// The last valid answer and its origin survive an unsuccessful refresh.
    public let machines: [Machine]
    public let source: Source?
}

public actor MachineDirectory {
    public typealias SeedQuery = @Sendable (Seed) async throws -> String?

    private let clock: @Sendable () -> Date
    private let query: SeedQuery
    private var lastAnswer: Discovery?

    public init(clock: @escaping @Sendable () -> Date = Date.init, query: @escaping SeedQuery) {
        self.clock = clock
        self.query = query
    }

    public func discover(seeds: [String] = ["acorn", "pine", "elm"]) async throws -> Discovery {
        var tried: [String] = []
        for name in seeds {
            try Task.checkCancellation()
            tried.append(name)
            let answer: String?
            do {
                answer = try await query(Seed(name: name))
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch {
                continue
            }
            try Task.checkCancellation()
            guard let answer, let machines = TailscaleStatus.machines(in: answer) else { continue }

            let result = Discovery(
                seedsTried: tried, refreshed: true, machines: machines,
                source: .init(seed: name, answeredAt: clock())
            )
            lastAnswer = result
            return result
        }
        try Task.checkCancellation()
        return Discovery(
            seedsTried: tried, refreshed: false,
            machines: lastAnswer?.machines ?? [], source: lastAnswer?.source
        )
    }
}
