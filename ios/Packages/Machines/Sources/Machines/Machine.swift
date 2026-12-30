import Directory
import Foundation

public typealias Seed = Directory.Seed

/// A list row. A manual Machine has no reported OS or known online status.
public struct Machine: Sendable, Equatable {
    public enum Status: Sendable { case online, offline, unknown }
    public enum Destination: Sendable, Equatable {
        case files(Machine), newSession(Machine), remoteScreen(Machine), options(Machine)
    }

    public let name: String
    public let os: Directory.Machine.OS?
    public let magicDNSName: String?
    public let tailnetAddresses: [String]
    public let status: Status
    public let defaultLoginUser: String
    var options = MachineOptions()

    public var loginUser: String { options.loginUserOverride ?? defaultLoginUser }
    public var autoTmux: Bool { options.autoTmux }
    public var shownAddress: String { tailnetAddresses.first ?? name }
    public var rowAddress: String? { shownAddress == name ? nil : shownAddress }
    public var destinations: [Destination] { [.files(self), .newSession(self), .remoteScreen(self), .options(self)] }

    init(_ reported: Directory.Machine) {
        name = reported.name
        os = reported.os
        magicDNSName = reported.magicDNSName
        tailnetAddresses = reported.tailnetAddresses
        status = reported.online ? .online : .offline
        defaultLoginUser = reported.loginUser
    }

    init(manual name: String) {
        self.name = name
        os = nil
        magicDNSName = nil
        tailnetAddresses = []
        status = .unknown
        defaultLoginUser = "alex"
    }

    func isKnown(as entry: String) -> Bool {
        name == entry || magicDNSName == entry || tailnetAddresses.contains(entry)
    }
}

public struct MachineSource: Sendable, Equatable {
    public enum Age: Sendable, Equatable { case now, minutes(Int), hours(Int), days(Int) }

    public let seed: String
    public let answeredAt: Date

    func age(at now: Date) -> Age {
        let minutes = Int(max(0, now.timeIntervalSince(answeredAt)) / 60)
        switch minutes {
        case 0: return .now
        case 1..<60: return .minutes(minutes)
        case 60..<1440: return .hours(minutes / 60)
        default: return .days(minutes / 1440)
        }
    }

    func untilNextMinute(at now: Date) -> TimeInterval {
        60 - max(0, now.timeIntervalSince(answeredAt)).truncatingRemainder(dividingBy: 60)
    }
}

/// One atomic cache entry, independent of manual Machines, recents and per-name options.
public struct MachineCache: Sendable {
    public let machines: [Machine]
    public let source: MachineSource?

    public init(machines: [Machine], source: MachineSource?) {
        self.machines = machines
        self.source = source
    }
}
