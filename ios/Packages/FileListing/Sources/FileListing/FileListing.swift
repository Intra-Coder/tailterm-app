import Foundation

/// A path in the Machine's namespace. Never reconstruct it from a label.
public struct RemotePath: Hashable, Sendable {
    public let bytes: [UInt8]
    public init(bytes: [UInt8]) { self.bytes = bytes }
}

public struct Entry: Equatable, Sendable {
    public enum LinkState: Equatable, Sendable {
        case folder, file(RemotePath), missing, cyclic, inaccessible, unknown
    }

    public enum Kind: Equatable, Sendable {
        case folder, file
        /// First hop as written and the result of resolving the chain.
        case link(target: RemotePath?, state: LinkState)
    }

    public let name: [UInt8]
    public let kind: Kind
    public let size: UInt64?
    public let modifiedAt: Date?

    public init(name: [UInt8], kind: Kind, size: UInt64? = nil, modifiedAt: Date? = nil) {
        self.name = name
        self.kind = kind
        self.size = size
        self.modifiedAt = modifiedAt
    }
}

public struct FileRow: Equatable, Sendable {
    public enum Action: Sendable {
        case openFolder, editText, viewImage, openPDF, unsupported, brokenLink, unresolvedLink
    }

    public enum Detail: Equatable, Sendable {
        case folder(String), file(ReadableSize, String), link(FileLabel?), brokenLink
    }

    public let entry: Entry
    public let name: FileLabel
    public let action: Action
    public let detail: Detail
}

public struct FileListing: Sendable {
    public enum Content: Equatable, Sendable {
        case unread, empty, onlyHidden, visible
    }

    public let rows: [FileRow]
    public let content: Content
    public var isKnownEmpty: Bool { content == .empty }

    /// nil means that no listing has completed. A browser that already filtered
    /// the entries supplies its evidence of hidden names in omittedHidden.
    public init(_ entries: [Entry]?, showHidden: Bool = false, omittedHidden: Bool = false, zone: TimeZone) {
        guard let entries else {
            rows = []
            content = .unread
            return
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "dd/MM/yyyy HH:mm"

        let dot = UInt8(ascii: ".")
        let children = entries.filter { $0.name != [dot] && $0.name != [dot, dot] }
        let visible = showHidden ? children : children.filter { $0.name.first != dot }
        rows = visible.map { entry in
            let row = FileRow(entry, formatter: formatter)
            return (row, ListingKey(row))
        }.sorted { $0.1 < $1.1 }.map(\.0)
        if !rows.isEmpty { content = .visible }
        else if omittedHidden || !children.isEmpty { content = .onlyHidden }
        else { content = .empty }
    }
}

extension FileRow {
    init(_ entry: Entry, formatter: DateFormatter) {
        self.entry = entry
        name = FileLabel(entry.name)
        func modified() -> String { entry.modifiedAt.map(formatter.string(from:)) ?? "—" }
        switch entry.kind {
        case .folder:
            action = .openFolder
            detail = .folder(modified())
        case .file:
            action = Self.action(for: name.fullText)
            detail = .file(ReadableSize(bytes: entry.size ?? 0), modified())
        case .link(let target, let state):
            switch state {
            case .folder: action = .openFolder
            case .file(let path):
                let component = path.bytes.split(separator: UInt8(ascii: "/")).last
                action = Self.action(for: component.map { String(decoding: $0, as: UTF8.self) } ?? name.fullText)
            case .missing, .cyclic: action = .brokenLink
            case .inaccessible, .unknown: action = .unresolvedLink
            }
            detail = action == .brokenLink ? .brokenLink : .link(target.map { FileLabel($0.bytes) })
        }
    }

    public static func action(for name: String) -> Action {
        guard let dot = name.extensionDot else { return .unsupported }
        switch name[name.index(after: dot)...].lowercased() {
        case "md", "txt": return .editText
        case "png", "jpg", "jpeg", "gif", "webp": return .viewImage
        case "pdf": return .openPDF
        default: return .unsupported
        }
    }
}
