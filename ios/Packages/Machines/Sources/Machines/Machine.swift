import Directory
import Foundation

public typealias Seed = Directory.Seed

/// A list row. A manual Machine has no reported OS or known online status.
public struct Machine: Sendable, Equatable {
    public enum Status: Sendable { case online, offline, unknown }
    public enum Destination: Sendable, Equatable {
        case files(Machine), newSession(Machine), remoteScreen(Machine), options(Machine)
    }

    public typealias Problem = Directory.Machine.Problem

    /// nil when the row can neither connect nor be tied to anything saved: see `problem`.
    public let id: MachineID?
    public let problem: Problem?
    /// What a person reads first. Other rows may have the same one.
    public let name: String
    public let os: Directory.Machine.OS?
    public let magicDNSName: String?
    public let tailnetAddresses: [String]
    public let status: Status
    /// The account that its system had before there was a shared user.
    public let defaultLoginUser: String
    var options = MachineOptions()
    /// The list replaces it with what is saved. A row that never went through the list opens nothing.
    var login = LoginDefaults(legacy: true)
    /// False when the saved ones cannot be read: an account of its own may be among them.
    public internal(set) var knowsOptions = true
    /// The machine that those options were chosen for. nil in a row that never went through the
    /// list, or when it cannot be told now. Such a row opens nothing.
    public internal(set) var mark: IdentityMark?

    /// Empty when nobody said which account to use.
    public var loginUser: String {
        if let own = options.loginUserOverride { return own }
        // The shared user never stands in for one that cannot be read.
        if login.sharedUser != nil && !knowsOptions { return "" }
        return login.user(else: defaultLoginUser)
    }
    public var autoTmux: Bool { options.autoTmux }
    public var shownAddress: String { tailnetAddresses.first ?? magicDNSName ?? name }
    public var rowAddress: String? { shownAddress == name ? nil : shownAddress }
    public var destinations: [Destination] {
        id == nil ? [] : [.files(self), .newSession(self), .remoteScreen(self), .options(self)]
    }
    /// Stable between searches, and never the key of anything saved.
    public var rowID: String { id?.name ?? "?" + (magicDNSName ?? name) }

    init(_ reported: Directory.Machine) {
        id = reported.problem == nil ? MachineID(reported.magicDNSName) : nil
        problem = reported.problem
        name = reported.name
        os = reported.os
        magicDNSName = reported.magicDNSName
        tailnetAddresses = reported.tailnetAddresses
        status = reported.online ? .online : .offline
        defaultLoginUser = reported.loginUser
    }

    init(manual id: MachineID) {
        self.id = id
        problem = nil
        name = id.label
        os = nil
        magicDNSName = id.isFullName ? id.name : nil
        tailnetAddresses = []
        status = .unknown
        defaultLoginUser = "alex"
    }

    /// Offline last, and after it what cannot connect. Then by name and, between equal names, by the
    /// full one, so that two searches never swap them.
    static func precedes(_ lhs: Machine, _ rhs: Machine) -> Bool {
        func key(_ row: Machine) -> (Int, String, String) {
            (row.problem != nil ? 2 : row.status == .offline ? 1 : 0, row.name, row.magicDNSName ?? "")
        }
        return key(lhs) < key(rhs)
    }
}

public struct MachineSource: Sendable, Equatable {
    public enum Age: Sendable, Equatable { case now, minutes(Int), hours(Int), days(Int) }

    public let seed: String
    public let answeredAt: Date

    public func age(at now: Date) -> Age {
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

/// One atomic cache entry, independent of manual Machines, recents and options.
public struct MachineCache: Sendable {
    public let machines: [Machine]
    public let source: MachineSource?
    /// Machines of that answer whose name has nothing to show.
    public let nameless: Int

    public init(machines: [Machine], source: MachineSource?, nameless: Int = 0) {
        self.machines = machines
        self.source = source
        self.nameless = nameless
    }
}
