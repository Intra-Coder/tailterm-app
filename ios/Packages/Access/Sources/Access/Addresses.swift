import Foundation
import Machines

/// An IP address by its bytes. A literal is never looked up.
public struct IPAddress: Sendable, Hashable, Redacted {
    public let bytes: [UInt8]

    /// 4 or 16 bytes, as a resolver returns them.
    public init?(bytes: [UInt8]) {
        guard bytes.count == 4 || bytes.count == 16 else { return nil }
        self.bytes = bytes
    }

    /// A dotted IPv4 without leading zeros, or an IPv6 without a zone.
    public init?(literal: String) {
        if literal.contains(":") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, literal, &address) == 1 else { return nil }
            bytes = withUnsafeBytes(of: address) { Array($0) }
        } else {
            let parts = literal.split(separator: ".", omittingEmptySubsequences: false)
            let octets = parts.compactMap { UInt8($0) }
            guard parts.count == 4, octets.map(String.init) == parts.map(String.init) else { return nil }
            bytes = octets
        }
    }

    public var literal: String {
        if bytes.count == 4 { return bytes.map(String.init).joined(separator: ".") }
        var text = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        _ = bytes.withUnsafeBytes { inet_ntop(AF_INET6, $0.baseAddress, &text, socklen_t(text.count)) }
        return String(decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
    }

    /// 100.64.0.0/10 or fd7a:115c:a1e0::/48.
    public var inTailnet: Bool { IPRoute.tailnet.contains { $0.contains(self) } }
}

/// The Machine at its tailnet addresses, in the resolver's order. The only thing ever dialled.
public struct TailnetPeer: Sendable, Redacted {
    let machine: MachineID
    let epoch: MachineEpoch
    let addresses: [IPAddress]

    /// nil when none of the answers is in the tailnet.
    package init?(_ answers: [IPAddress], machine: MachineID, epoch: MachineEpoch) {
        var seen: Set<IPAddress> = []
        addresses = answers.filter { $0.inTailnet && seen.insert($0).inserted }
        guard !addresses.isEmpty else { return nil }
        self.machine = machine
        self.epoch = epoch
    }
}

/// Asked once per attempt, for names only. Bytes as the network gave them, without
/// synthesizing anything.
public protocol AddressResolver: Sendable {
    func addresses(for name: String) async throws -> [IPAddress]
}

/// Route evidence, not the VPN provider's identity nor proof that a Machine can be reached.
public enum VPNRoute: Sendable { case present, absent, unknown }

/// One network as the platform reports it. nil is what it did not report.
public struct ObservedNetwork: Sendable {
    public let vpn: Bool?
    public let routes: [IPRoute]?
    public init(vpn: Bool?, routes: [IPRoute]?) {
        self.vpn = vpn
        self.routes = routes
    }
}

public struct IPRoute: Sendable {
    let destination: IPAddress
    let prefix: Int

    static let tailnet = [IPRoute("100.64.0.0", prefix: 10)!, IPRoute("fd7a:115c:a1e0::", prefix: 48)!]

    public init?(_ destination: String, prefix: Int) {
        guard let address = IPAddress(literal: destination), (0...address.bytes.count * 8).contains(prefix) else { return nil }
        self.destination = address
        self.prefix = prefix
    }

    func contains(_ address: IPAddress) -> Bool {
        guard address.bytes.count == destination.bytes.count else { return false }
        return (0..<prefix).allSatisfy { bit in
            let mask = UInt8(0x80) >> (bit % 8)
            return address.bytes[bit / 8] & mask == destination.bytes[bit / 8] & mask
        }
    }

    func overlaps(_ other: Self) -> Bool {
        prefix <= other.prefix ? contains(other.destination) : other.contains(destination)
    }
}

/// Whether a VPN carries a route to one of these tailnet addresses or, without any, to the
/// tailnet ranges. A default route and a carrier's own 100.64.0.0/10 are not evidence. Absent only
/// when every network was observed.
public func tailnetRoute(to addresses: [IPAddress], networks: [ObservedNetwork]?) -> VPNRoute {
    let wanted = addresses.filter(\.inTailnet)
    guard addresses.isEmpty || !wanted.isEmpty, let networks else { return .unknown }
    func carries(_ route: IPRoute) -> Bool {
        route.prefix > 0 && (wanted.isEmpty ? IPRoute.tailnet.contains { $0.overlaps(route) }
                                            : wanted.contains { route.contains($0) })
    }
    if networks.contains(where: { $0.vpn == true && ($0.routes ?? []).contains(where: carries) }) { return .present }
    return networks.contains { $0.vpn == nil || $0.vpn == true && $0.routes == nil } ? .unknown : .absent
}
