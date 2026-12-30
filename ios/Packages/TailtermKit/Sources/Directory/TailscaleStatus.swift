import CoreFoundation
import Foundation

/// One whole answer of `tailscale status --json`, still untrusted. The list and the identities are
/// both read from here, so that neither can see a row that the other does not.
public struct StatusAnswer: Sendable {
    private typealias Object = [String: Any]

    public let machines: [Machine]
    /// Listed Machines whose name has nothing to show.
    public let nameless: Int
    /// Every full name in the answer, listed or not. A name is only absent when it is not here.
    public let reported: Set<CanonicalName>
    /// The ones that came with an SSH key, readable or not, and the ones that are listed and cannot
    /// connect. An answer that only names a Machine does not say who it is.
    public let informed: Set<CanonicalName>
    /// False when the daemon does not say that it is running, although it says something, or when a
    /// peer or its name cannot be read: what is missing then proves nothing.
    public let complete: Bool

    /// A missing Self invalidates the response. A valid status may still list no Machines.
    public init?(_ json: String) {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object,
              let seed = root["Self"] as? Object else { return nil }
        let listing = root["Peer"], all = listing as? Object
        let peers = (all ?? [:]).values.compactMap { $0 as? Object }

        // Count over everything, including what is not listed, and only after the canonical form.
        var names: [CanonicalName: Int] = [:]
        var informed: Set<CanonicalName> = []
        var nodes: [String: Int] = [:]
        for entry in [seed] + peers {
            if let name = Self.claimed(entry) {
                names[name, default: 0] += 1
                if Self.hasKey(entry) { informed.insert(name) }
            }
            if let node = Self.node(entry) { nodes[node, default: 0] += 1 }
        }

        var found: [Machine] = []
        var nameless = 0
        for (index, entry) in ([seed] + peers).enumerated() {
            guard let raw = entry["OS"] as? String, let os = Machine.OS(rawValue: raw) else { continue }
            let listed = (entry["sshHostKeys"] as? [Any])
            let lines = Self.strings(entry["sshHostKeys"]).filter { !Self.isBlank($0) }
            guard index == 0 || !lines.isEmpty else { continue }
            let name = Self.name(entry)
            // A name that is only wrong at its ends, such as with a space, shows as the right one: it
            // counts as a repetition of it, and alone it still is not that one.
            let claimed = Self.claimed(entry)
            let shown = claimed?.text ?? Self.legible(entry["DNSName"] as? String ?? "")
            guard !shown.isEmpty else { nameless += 1; continue }
            let label = claimed?.label ?? String(shown.prefix { $0 != "." })
            let problem: Machine.Problem? = claimed.map { names[$0]! > 1 } == true ? .repeated : name == nil ? .invalidName : nil
            if problem != nil, let claimed { informed.insert(claimed) }
            let node = Self.node(entry).flatMap { nodes[$0] == 1 ? $0 : nil }
            found.append(Machine(
                name: label.isEmpty ? shown : label, magicDNSName: shown,
                tailnetAddresses: Self.strings(entry["TailscaleIPs"]), os: os,
                online: index == 0 || Self.flag(entry["Online"]) && !Self.flag(entry["Expired"]),
                hostKeyCount: lines.count, problem: problem, isSelf: index == 0,
                node: problem == nil ? node : nil, hostKeyLines: problem == nil ? lines : [],
                hasUnreadableKeys: listed.map { $0.count != lines.count } ?? (entry["sshHostKeys"] != nil && !(entry["sshHostKeys"] is NSNull))
            ))
        }
        found.sort { lhs, rhs in
            if lhs.online != rhs.online { return lhs.online }
            return lhs.name == rhs.name ? lhs.magicDNSName < rhs.magicDNSName : lhs.name < rhs.name
        }
        // A name that cannot be told apart is one row, never two.
        var shown: Set<String> = []
        machines = found.filter { $0.problem == nil || shown.insert($0.magicDNSName).inserted }
        self.nameless = nameless
        reported = Set(names.keys)
        self.informed = informed
        // One without a name that can be read may be any of them. `Self` is the one that answered.
        let readable = (listing == nil || listing is NSNull || all?.count == peers.count)
            && peers.allSatisfy { !Self.legible($0["DNSName"] as? String ?? "").isEmpty }
        complete = readable && (root["BackendState"].map { $0 as? String == "Running" } ?? true)
    }

    private static func name(_ entry: Object) -> CanonicalName? {
        guard let raw = entry["DNSName"] as? String, let name = try? CanonicalName(raw), name.kind == .full
        else { return nil }
        return name
    }

    /// The full name that the entry shows, even when what came was not exactly it.
    private static func claimed(_ entry: Object) -> CanonicalName? {
        if let name = name(entry) { return name }
        guard let raw = entry["DNSName"] as? String, let name = try? CanonicalName(legible(raw)), name.kind == .full
        else { return nil }
        return name
    }

    /// Anything but nothing: what cannot be read may still be a key.
    private static func hasKey(_ entry: Object) -> Bool {
        guard let value = entry["sshHostKeys"], !(value is NSNull) else { return false }
        guard let lines = value as? [Any] else { return true }
        return lines.contains { ($0 as? String).map { !isBlank($0) } ?? true }
    }

    private static func node(_ entry: Object) -> String? {
        guard let id = entry["ID"] as? String, (1...64).contains(id.utf8.count),
              id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) })
        else { return nil }
        return id
    }

    /// Nothing that hides, reorders or breaks the text around it.
    private static func legible(_ raw: String) -> String {
        let kept = raw.unicodeScalars.filter {
            switch $0.properties.generalCategory {
            case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator: false
            default: true
            }
        }.prefix(253)
        let text = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespaces)
        return text.hasSuffix(".") ? String(text.dropLast()) : text
    }

    private static func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func strings(_ value: Any?) -> [String] {
        (value as? [Any] ?? []).compactMap { $0 as? String }
    }

    private static func flag(_ value: Any?) -> Bool {
        // Kotlin's booleanOrNull also accepts the text "true". NSNumber bridges 1 to Bool.
        if let text = value as? String { return text == "true" }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            return false
        }
        return number.boolValue
    }
}
