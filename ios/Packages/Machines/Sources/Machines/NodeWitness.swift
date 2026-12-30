import Foundation

/// Which node the tailnet said this Machine is, as an established Seed saw it. The control plane
/// says it and nobody proves it, so it only ever refuses: it opens no connection, answers no
/// question and is no key.
public struct NodeWitness: Sendable, Hashable, Codable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let id: String

    init?(_ id: String) {
        guard (1...64).contains(id.utf8.count) else { return nil }
        self.id = id
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let value = NodeWitness(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "")
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(id)
    }

    public var description: String { "<private>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
