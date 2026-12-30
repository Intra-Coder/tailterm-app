import FileListing
import Foundation

/// A path walk can be copied at the physical parent shared by all rows.
/// The link budget includes any aliases on the way to that parent.
private struct Walk {
    var path = RemotePath.root
    var folder = true
    var hops = 0
    var firstTarget: RemotePath?
    var attempted = false

    mutating func trace(_ input: RemotePath, on files: any RemoteFiles,
                        watching link: RemotePath? = nil) async throws(FileError) {
        var stack = Array(input.components.reversed())
        while let part = stack.popLast() {
            guard !Task.isCancelled else { throw .failed }
            guard folder else { throw .missing }
            if part == [46] { continue }
            if part == [46, 46] {
                path = path.parent
                continue
            }
            guard RemotePath.validName(part) else { throw .failed }
            let candidate = path.child(part)
            let entry = try await files.stat(candidate, follow: false)
            switch entry.kind {
            case .folder, .file:
                path = candidate
                folder = entry.kind == .folder
            case .link:
                hops += 1
                guard hops <= 40, !Task.isCancelled else { throw .failed }
                let record = candidate == link && !attempted
                if record { attempted = true }
                let target = try await files.readLink(candidate)
                if record { firstTarget = target }
                guard !target.bytes.isEmpty, !target.bytes.contains(0) else { throw .failed }
                if target.bytes.first == 47 { path = .root }
                // A trailing slash, like another component, requires a directory.
                if target.bytes.last == 47 { stack.append([46]) }
                stack.append(contentsOf: target.components.reversed())
            }
        }
    }

    mutating func resolve(_ input: RemotePath, on files: any RemoteFiles,
                          watching link: RemotePath? = nil) async throws(FileError) -> Entry {
        try await trace(input, on: files, watching: link)
        guard !Task.isCancelled else { throw .failed }
        return try await files.stat(path, follow: true)
    }

    mutating func row(_ raw: Entry, in unresolvedParent: RemotePath?,
                      on files: any RemoteFiles) async throws(FileError) -> Entry {
        let candidate = (unresolvedParent ?? path).child(raw.name)
        let input = unresolvedParent == nil ? RemotePath(bytes: raw.name) : candidate
        let state: Entry.LinkState
        var attributes = raw
        do {
            attributes = try await resolve(input, on: files, watching: candidate)
            state = attributes.kind == .folder ? .folder : .file(path)
        } catch {
            switch error {
            case .ended: throw error
            case .missing: state = .missing
            case .permission: state = .inaccessible
            case .failed: state = hops > 40 ? .cyclic : .unknown
            }
            if !attempted && !Task.isCancelled {
                do { firstTarget = try await files.readLink(candidate) }
                catch { if case .ended = error { throw error } }
            }
        }
        return Entry(name: raw.name, kind: .link(target: firstTarget, state: state),
                     size: attributes.size, modifiedAt: attributes.modifiedAt)
    }
}

extension RemoteFiles {
    func destination(_ input: RemotePath) async throws(FileError) -> (RemotePath, Entry) {
        guard !input.bytes.contains(0) else { throw .failed }
        var walk = Walk()
        let entry = try await walk.resolve(input, on: self)
        return (walk.path, entry)
    }

    func listing(_ directory: RemotePath, hidden: Bool) async throws(FileError)
        -> (entries: [Entry], omitted: Bool) {
        let raw = try await list(directory)
        guard !Task.isCancelled else { throw .failed }
        var entries: [Entry] = []
        var links: [Int] = []
        var omitted = false
        for entry in raw where RemotePath.validName(entry.name) {
            if !hidden && entry.name.first == 46 {
                omitted = true
                continue
            }
            if case .link = entry.kind { links.append(entries.count) }
            entries.append(entry)
        }
        guard !links.isEmpty else { return (entries, omitted) }

        var parent = Walk()
        let unresolved: RemotePath?
        do {
            try await parent.trace(directory, on: self)
            unresolved = nil
        } catch {
            if case .ended = error { throw error }
            // READDIR succeeded. A refused prefix affects only link classification.
            // Walk each such row from root, exactly as on tap.
            parent = Walk()
            unresolved = directory
        }

        // Refill one slot at a time. Children return indexed rows, never partial lists.
        typealias Row = Result<(Int, Entry), FileError>
        let result: Result<[Entry], FileError> = await withTaskGroup(of: Row.self) { group in
            var remaining = links.makeIterator()
            func enqueue() {
                guard let index = remaining.next() else { return }
                let raw = entries[index]
                _ = group.addTaskUnlessCancelled { [parent] in
                    var walk = parent
                    do throws(FileError) {
                        let entry = try await walk.row(raw, in: unresolved, on: self)
                        return .success((index, entry))
                    } catch { return .failure(error) }
                }
            }
            for _ in 0..<min(16, links.count) { enqueue() }
            while let row = await group.next() {
                switch row {
                case .success(let (index, entry)):
                    entries[index] = entry
                    enqueue()
                case .failure(let error):
                    group.cancelAll()
                    return .failure(error)
                }
            }
            return Task.isCancelled ? .failure(.failed) : .success(entries)
        }
        return (try result.get(), omitted)
    }
}

extension FileIntent {
    init(entry: RemotePath, destination: RemotePath, metadata: Entry) throws(FileError) {
        // FileListing owns classification. Never infer the type from an alias or
        // trust a different name returned with STAT.
        guard let name = destination.components.last, metadata.kind == .file else { throw .failed }
        let file = Entry(name: name, kind: .file, size: metadata.size)
        let listing = FileListing([file], showHidden: true, zone: .gmt)
        guard let row = listing.rows.first else { throw .failed }
        self.init(entry: entry, destination: destination, action: row.action, size: metadata.size)
    }
}
