import FileListing

extension RemotePath {
    static let root = RemotePath(bytes: [47])
    static let dot = RemotePath(bytes: [46])
    static let tilde = RemotePath(bytes: [126])
    var components: [[UInt8]] { bytes.split(separator: 47).map(Array.init) }

    func child(_ name: [UInt8]) -> RemotePath {
        RemotePath(bytes: bytes + (self == .root ? [] : [47]) + name)
    }

    var parent: RemotePath {
        RemotePath(bytes: Array(bytes.prefix(max(1, bytes.lastIndex(of: 47) ?? 0))))
    }

    static func validName(_ name: [UInt8]) -> Bool {
        !name.isEmpty && name != [46] && name != [46, 46] && !name.contains(47) && !name.contains(0)
    }

    /// Typed paths normalize lexically. A READLINK target instead needs a physical walk.
    func jump(from current: RemotePath?, home: RemotePath?) throws(FileError) -> RemotePath? {
        // Count only valid whitespace at the edges. Interior bytes may be invalid UTF-8.
        let text = String(decoding: bytes, as: UTF8.self)
        guard let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        let leading = text[..<first].utf8.count
        let trailing = text[text.index(after: last)...].utf8.count
        var input = bytes.dropFirst(leading).dropLast(trailing)
        var start = input.first == 47 ? Self.root : current ?? home
        // Both ~x and ~/x start at this Login user's home. Never look up an account.
        if input.first == 126 {
            start = home
            input = input.dropFirst()
        }
        guard var base = start else { throw .failed }
        for part in input.split(separator: 47) {
            switch Array(part) {
            case [46]: break
            case [46, 46]: base = base.parent
            case let name: base = base.child(name)
            }
        }
        return base
    }
}
