import Access
import Foundation
import Synchronization

/// The mark of these doubles. `ios/Scripts/check.sh` refuses a Release app that has this name, which
/// comes with the folder or with this file. The compiler keeps the name of a public type even when nothing uses it.
public enum TailtermAccessDoubles {}

/// The folders and files of a fake Machine. The parents of a path exist without being declared.
public final class FakeFiles: Sendable {
    public enum Node: Sendable, Equatable { case folder, file([UInt8]), link([UInt8]) }
    private struct State {
        var nodes: [[UInt8]: Node] = [:]
        var failures: [[UInt8]: SSHCode] = [:]
    }
    public let home: [UInt8]
    private let state = Mutex(State())

    public init(home: String = "/home/alex") {
        self.home = Array(home.utf8)
        self["/"] = .folder
        self[home] = .folder
    }

    /// Absolute paths.
    public subscript(_ path: String) -> Node? {
        get { self[Array(path.utf8)] }
        set { self[Array(path.utf8)] = newValue }
    }
    public subscript(_ path: [UInt8]) -> Node? {
        get {
            state.withLock { state in
                state.nodes[path] ?? (state.nodes.keys.contains { $0.starts(with: path + [47]) } ? .folder : nil)
            }
        }
        set { state.withLock { $0.nodes[path] = newValue } }
    }
    /// Any request about this path fails so. A connection code needs `FakeConnection.end` too.
    public func fail(_ path: String, _ code: SSHCode?) { state.withLock { $0.failures[Array(path.utf8)] = code } }

    func visit(_ connection: FakeConnection) -> any SSHFiles { Visit(tree: self, connection: connection) }

    fileprivate func check(_ path: [UInt8]) throws(SSHCode) {
        if let code = state.withLock({ $0.failures[path] }) { throw code }
    }

    fileprivate func children(of path: [UInt8]) -> [([UInt8], Node)] {
        let prefix = path == [47] ? path : path + [47]
        return state.withLock { state in
            state.nodes.compactMap { path, node in
                guard path.starts(with: prefix), path.count > prefix.count,
                      !path.dropFirst(prefix.count).contains(47) else { return nil }
                return (Array(path.dropFirst(prefix.count)), node)
            }
        }.sorted { $0.0.lexicographicallyPrecedes($1.0) }
    }
}

private func described(_ node: FakeFiles.Node) -> RemoteAttributes {
    switch node {
    case .folder: RemoteAttributes(kind: .folder, mode: 0o755)
    case .file(let bytes): RemoteAttributes(kind: .file, mode: 0o644, size: Int64(bytes.count), group: 100, modified: 0)
    case .link: RemoteAttributes(kind: .link, mode: 0o777)
    }
}

private final class Visit: SSHFiles {
    let tree: FakeFiles
    let connection: FakeConnection

    init(tree: FakeFiles, connection: FakeConnection) {
        self.tree = tree
        self.connection = connection
    }

    private func node(_ path: [UInt8]) throws(SSHCode) -> FakeFiles.Node {
        if let ended = connection.ended { throw ended }
        try tree.check(path)
        guard let node = tree[path] else { throw .missing }
        return node
    }

    func realPath(_ name: [UInt8]) throws(SSHCode) -> [UInt8] {
        if let ended = connection.ended { throw ended }
        try tree.check(name)
        if name == Array(".".utf8) { return tree.home }
        return name.first == 47 ? name : tree.home + [47] + name
    }

    func resolve(_ name: [UInt8]) throws(SSHCode) -> [UInt8] {
        var left = name.split(separator: 47).map(Array.init)
        var path: [UInt8] = []
        var links = 0
        while !left.isEmpty {
            let part = left.removeFirst()
            if part == Array("..".utf8) {
                path = Array(path[..<(path.lastIndex(of: 47) ?? 0)])
                continue
            }
            if part == Array(".".utf8) { continue }
            let next = path + [47] + part
            if case .link(let target) = try node(next) {
                links += 1
                if links > 40 { throw .tooManyLinks }
                if target.first == 47 { path = [] }
                left = target.split(separator: 47).map(Array.init) + left
            } else {
                path = next
            }
        }
        return path.isEmpty ? [47] : path
    }

    func readLink(_ name: [UInt8]) throws(SSHCode) -> [UInt8] {
        guard case .link(let target) = try node(name) else { throw .fileFailed }
        return target
    }

    func list(_ name: [UInt8]) throws(SSHCode) -> [RemoteEntry] {
        let folder = try resolve(name)
        guard try node(folder) == .folder else { throw .fileFailed }
        return tree.children(of: folder).map { RemoteEntry(name: $0.0, attributes: described($0.1)) }
    }

    func stat(_ name: [UInt8]) throws(SSHCode) -> RemoteAttributes { described(try node(try resolve(name))) }
    func lstat(_ name: [UInt8]) throws(SSHCode) -> RemoteAttributes { described(try node(name)) }

    func openDownload(_ name: [UInt8]) throws(SSHCode) -> any SSHDownload {
        guard case .file(let bytes) = try node(try resolve(name)) else { throw .notFile }
        return FakeDownload(bytes, connection)
    }

    func checkWritable(_ name: [UInt8]) throws(SSHCode) {
        guard case .file = try node(name) else { throw .notFile }
    }

    func createStaging(_ name: [UInt8]) throws(SSHCode) -> any SSHStaging {
        if let ended = connection.ended { throw ended }
        try tree.check(name)
        guard tree[name] == nil else { throw .fileFailed }
        tree[name] = .file([])
        return FakeStaging(tree, name, connection)
    }

    func remove(_ name: [UInt8]) throws(SSHCode) {
        if try node(name) == .folder { throw .notFile }
        tree[name] = nil
    }

    func close() {}
}

private final class FakeDownload: SSHDownload {
    let attributes: RemoteAttributes
    private let connection: FakeConnection
    private let rest: Mutex<[UInt8]?>

    init(_ bytes: [UInt8], _ connection: FakeConnection) {
        attributes = described(.file(bytes))
        self.connection = connection
        rest = Mutex(bytes)
    }

    func next() throws(SSHCode) -> (bytes: [UInt8], last: Bool) {
        if let ended = connection.ended { throw ended }
        let piece = rest.withLock { rest -> [UInt8]? in
            guard let bytes = rest else { return nil }
            rest = Array(bytes.dropFirst(32 << 10))
            return Array(bytes.prefix(32 << 10))
        }
        guard let piece else { throw .closed }
        return (piece, piece.count < 32 << 10)
    }

    func close() { rest.withLock { $0 = nil } }
}

private final class FakeStaging: SSHStaging {
    let tree: FakeFiles
    let name: [UInt8]
    let connection: FakeConnection

    init(_ tree: FakeFiles, _ name: [UInt8], _ connection: FakeConnection) {
        self.tree = tree
        self.name = name
        self.connection = connection
    }

    func finish(_ content: [UInt8], group: Int64, mode: Int32) throws(SSHCode) -> RemoteAttributes {
        if let ended = connection.ended { throw ended }
        tree[name] = .file(content)
        return RemoteAttributes(kind: .file, mode: mode, size: Int64(content.count), group: group, modified: 0)
    }
    func close() {}
}
