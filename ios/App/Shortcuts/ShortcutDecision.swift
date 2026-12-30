import Foundation
import Machines
import Observation

/// The type of the shortcuts that the app puts on its icon, and the key of the Machine in each one.
enum ShortcutItemFormat {
    static let type = "tech.intrador.tailterm.open-machine"
    static let machine = "machine"
}

/// One shortcut of the icon. It carries the name of the Machine only, which is the address of one added by
/// its address, and never a Login user.
struct ShortcutEntry: Equatable {
    static let limit = 4

    /// The name by which the list knows the Machine.
    let name: String
    /// The short name.
    let title: String
    let subtitle: String

    /// The shortcuts that the list calls for, or nil while it cannot tell, and then the icon keeps what
    /// it has. A short name that two listed Machines share is told apart by the whole name.
    static func all(_ state: MachineListState) -> [ShortcutEntry]? {
        guard state.manualCondition != .unavailableNow else { return nil }
        return state.lastOpened.compactMap { machine in
            guard let name = machine.id?.name else { return nil }
            let shared = state.machines.filter { $0.name == machine.name }.count > 1
            return ShortcutEntry(name: name, title: machine.name, subtitle: "Abrir sessão em \(shared ? name : machine.name)")
        }.prefix(limit).map { $0 }
    }
}

/// What a tap on a shortcut asks for.
struct ShortcutRequest: Equatable {
    static let longestName = 253

    let name: String
    /// The short name that the shortcut showed, for what is said about it.
    let label: String

    /// nil for a shortcut of another type, or without a name that a Machine can have.
    init?(type: String, name: String?, title: String) {
        guard type == ShortcutItemFormat.type, let name, Self.fits(name) else { return nil }
        self.name = name
        label = Self.fits(title) ? title : name
    }

    private static func fits(_ name: String) -> Bool {
        name.count <= longestName && !name.allSatisfy(\.isWhitespace)
    }
}

/// What one window does with the shortcut that reached it. It keeps at most one, the last one tapped,
/// and each is carried out once.
struct ShortcutDecision: Equatable {
    enum Step: Equatable {
        case none
        case open(Machine)
        case missing(String)
        /// Another screen is open. It closes nothing and waits for the owner to leave.
        case wait(String)

        var notice: String? {
            switch self {
            case .none, .open: nil
            case .missing(let name): "\(name) não está mais na lista de máquinas."
            case .wait(let name): "A sessão em \(name) abre quando você fechar esta tela."
            }
        }
    }

    private(set) var pending: ShortcutRequest?
    /// Grows with each tap, so the same shortcut tapped again is news.
    private(set) var arrival = 0
    private var saidToWait = false

    mutating func receive(_ request: ShortcutRequest) {
        pending = request
        arrival += 1
        saidToWait = false
    }

    /// The Machine is looked for in the list as the device has it, and again each time this is asked.
    /// Without a list, or while the added Machines cannot be read, a name that is not there may still be.
    mutating func next(_ state: MachineListState?, covered: Bool) -> Step {
        guard let request = pending, let state else { return .none }
        guard let machine = state.machines.first(where: { $0.id?.name == request.name }) else {
            guard state.manualCondition != .unavailableNow else { return .none }
            pending = nil
            return .missing(request.label)
        }
        if covered {
            guard !saidToWait else { return .none }
            saidToWait = true
            return .wait(request.label)
        }
        pending = nil
        return .open(machine)
    }
}

/// Where the system leaves each tap: with the one window that it gave it to.
@MainActor @Observable
final class ShortcutInbox {
    static let shared = ShortcutInbox()

    private var windows: [String: ShortcutDecision] = [:]

    func receive(_ request: ShortcutRequest, in window: String) {
        windows[window, default: ShortcutDecision()].receive(request)
    }

    func arrival(in window: String?) -> Int { window.flatMap { windows[$0]?.arrival } ?? 0 }

    func isPending(in window: String) -> Bool { windows[window]?.pending != nil }

    func next(in window: String, _ state: MachineListState?, covered: Bool) -> ShortcutDecision.Step {
        guard var decision = windows[window] else { return .none }
        let step = decision.next(state, covered: covered)
        if decision != windows[window] { windows[window] = decision }
        return step
    }
}
