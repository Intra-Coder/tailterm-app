import CoreFoundation
import Foundation

enum TailscaleStatus {
    private typealias Object = [String: Any]

    /// A missing Self invalidates the response. A valid status may still list no Machines.
    static func machines(in json: String) -> [Machine]? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? Object,
              let seed = root["Self"] as? Object else { return nil }

        var machines: [Machine] = []
        if let machine = machine(seed, online: true) {
            machines.append(machine)
        }
        let peers = root["Peer"] as? Object ?? [:]
        for case let peer as Object in peers.values {
            let online = flag(peer["Online"]) && !flag(peer["Expired"])
            if let machine = machine(peer, online: online), machine.hostKeyCount > 0 {
                machines.append(machine)
            }
        }
        return machines.sorted { lhs, rhs in
            lhs.online == rhs.online ? lhs.name < rhs.name : lhs.online
        }
    }

    private static func machine(_ entry: Object, online: Bool) -> Machine? {
        guard let rawOS = entry["OS"] as? String, let os = Machine.OS(rawValue: rawOS),
              var dns = entry["DNSName"] as? String else { return nil }
        if dns.hasSuffix(".") { dns.removeLast() }
        guard !dns.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let keys = strings(entry["sshHostKeys"]).filter {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return Machine(
            name: String(dns.prefix { $0 != "." }), magicDNSName: dns,
            tailnetAddresses: strings(entry["TailscaleIPs"]), os: os,
            online: online, hostKeyCount: keys.count
        )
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
