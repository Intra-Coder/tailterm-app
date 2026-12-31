import Foundation

public struct Seed: Sendable {
    public let name: String
    public let loginUser: String

    public init(name: String, loginUser: String) {
        self.name = name
        self.loginUser = loginUser
    }
}

public struct Machine: Sendable, Equatable {
    public enum OS: String, Sendable {
        case linux, macOS

        public var loginUser: String { self == .macOS ? "macuser" : "alex" }
    }

    /// Reported, but not connectable and tied to nothing that was saved.
    public enum Problem: String, Sendable { case invalidName, repeated }

    /// The first label, to show. Different Machines may share it.
    public let name: String
    /// Canonical, unless `problem` says that the name is invalid: then it is only text to show.
    public let magicDNSName: String
    public let tailnetAddresses: [String]
    public let os: OS
    public let online: Bool
    public let hostKeyCount: Int
    public let problem: Problem?
    /// The entry of the Seed that answered.
    public let isSelf: Bool
    /// The node's stable identifier, when this answer gives it to one Machine only.
    public let node: String?
    public let hostKeyLines: [String]
    public let hasUnreadableKeys: Bool
    public var address: String { magicDNSName }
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
    /// Machines of that answer whose name has nothing to show.
    public let nameless: Int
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

    /// Without Seeds there is nobody to ask. The caller says which account the queries log in as.
    public func discover(seeds: [String] = [], loginUser: String = Machine.OS.linux.loginUser) async throws -> Discovery {
        var tried: [String] = []
        for name in seeds {
            try Task.checkCancellation()
            tried.append(name)
            let answer: String?
            do {
                answer = try await query(Seed(name: name, loginUser: loginUser))
            } catch let cancellation as CancellationError {
                throw cancellation
            } catch {
                continue
            }
            try Task.checkCancellation()
            guard let answer, let status = StatusAnswer(answer) else { continue }

            let result = Discovery(
                seedsTried: tried, refreshed: true, machines: status.machines,
                source: .init(seed: name, answeredAt: clock()), nameless: status.nameless
            )
            lastAnswer = result
            return result
        }
        try Task.checkCancellation()
        return Discovery(
            seedsTried: tried, refreshed: false,
            machines: lastAnswer?.machines ?? [], source: lastAnswer?.source,
            nameless: lastAnswer?.nameless ?? 0
        )
    }
}
