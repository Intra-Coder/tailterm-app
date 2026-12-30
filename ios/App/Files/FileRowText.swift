import FileListing

extension FileRow {
    private var kind: String {
        switch entry.kind {
        case .folder: "pasta"
        case .file: "arquivo"
        case .link: action == .brokenLink ? "link quebrado" : "link"
        }
    }

    /// VoiceOver hears the same marks that the row draws for characters nobody could notice.
    var spokenLabel: String {
        let label = name.oneLine + ", " + kind
        return action == .brokenLink ? label : label + ", " + detailText(expanded: false)
    }

    func detailText(expanded: Bool) -> String {
        switch detail {
        case .folder(let date): return date
        case .file(let size, let date): return (entry.size == nil ? "—" : size.display) + (expanded ? "\n" : " · ") + date
        case .link(let target): return target.map { "→ " + $0.oneLine } ?? "Link"
        case .brokenLink: return "link quebrado"
        }
    }
}

extension ReadableSize {
    var display: String {
        switch self {
        case .bytes(let n): n + (n == "1" ? " byte" : " bytes")
        case .kib(let n): n + " KiB"
        case .mib(let n): n + " MiB"
        }
    }
}
