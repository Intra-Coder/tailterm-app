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

    /// The path field shows invalid UTF-8 as �. The beginning of this folder that the person kept
    /// returns to its own bytes, whether a piece was added after it or taken from its end.
    func restoring(_ typed: ArraySlice<UInt8>) -> [UInt8] {
        var parts = typed.split(separator: 47, omittingEmptySubsequences: false).map(Array.init)
        for (index, name) in bytes.split(separator: 47, omittingEmptySubsequences: false).enumerated() where index < parts.count {
            func shown(_ bytes: ArraySlice<UInt8>) -> [UInt8] { Array(String(decoding: bytes, as: UTF8.self).utf8) }
            let whole = shown(name)
            // The longest beginning that is still there, never cut inside a character.
            guard let kept = (name.startIndex...name.endIndex).last(where: {
                let start = shown(name[..<$0])
                return parts[index].starts(with: start) && start + shown(name[$0...]) == whole
            }) else { break }
            let added = parts[index].dropFirst(shown(name[..<kept]).count)
            parts[index] = Array(name[..<kept] + added)
            if kept < name.endIndex || !added.isEmpty { break }
        }
        return Array(parts.joined(separator: [47]))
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
        if input.first == 47, let current { input = current.restoring(input)[...] }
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
