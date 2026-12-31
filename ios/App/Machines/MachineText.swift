import Foundation
import Machines

/// What a person reads to know which Machine this is. The view only draws it.
struct MachineText: Equatable {
    let name: String
    /// nil for a short name or an address typed by hand: nothing tells which Machine answers there.
    let fullName: String?
    /// Another Machine of the list or of an open Session has the same short name.
    let isRepeated: Bool
    /// Why the row neither connects nor has Options.
    let problem: String?
    private let label: String
    private let address: String?

    init(_ machine: Machine, among names: MachineNames?) {
        name = machine.name
        fullName = machine.magicDNSName
        address = machine.rowAddress
        isRepeated = names?.isRepeated(machine) ?? false
        problem = switch machine.problem {
        case nil: nil
        case .invalidName: "Nome inválido na rede. Corrija no Tailscale e atualize a lista."
        case .repeated: "A consulta informou esta máquina mais de uma vez. Atualize a lista."
        }
        label = names?.label(machine) ?? machine.name
    }

    init(_ id: MachineID, among names: MachineNames?) {
        name = id.label
        fullName = id.isFullName ? id.name : nil
        address = nil
        isRepeated = names?.isRepeated(id) ?? false
        problem = nil
        label = names?.label(id) ?? id.label
    }

    /// Below the title of Options and of the identity sheets, also when the name is the only one.
    var identity: String { fullName ?? "Conecta por \(name)" }

    /// The second line of the row, before the login user.
    var place: String? { isRepeated || fullName == nil ? identity : address }

    /// The question about an identity that this device does not have, the first time or once more.
    var unknownIdentity: String {
        "A identidade de \(spoken) não está salva neste aparelho. A impressão digital deve ser igual à que a própria máquina mostra."
    }

    /// For {máquina} in a sentence.
    var spoken: String { isRepeated ? fullName ?? name : name }

    /// What only Options says about an entry typed by hand.
    var separateEntry: String? {
        fullName == nil ? "Identidade, opções e rascunhos desta entrada são só dela." : nil
    }

    /// The last line of the list, about the Machines that have no row.
    static func nameless(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "1 máquina sem nome válido não aparece."
        default: "\(count) máquinas sem nome válido não aparecem."
        }
    }

    // MARK: VoiceOver and Voice Control

    /// `action` is "Conectar a" or "Opções de". With a repetition the names come first, and the
    /// action goes to the hint.
    /// `user` is nil when the saved one cannot be read, and `session` when there is none.
    func rowLabel(action: String, status: String, user: String?, session: String? = nil) -> String {
        let enters = user.map { "entra como \($0)" }
        let parts = isRepeated ? [name, place.map(Self.inSentence), session?.lowercased(), status, enters]
            : ["\(action) \(name)", session?.lowercased(), status, place.map(Self.inSentence), enters]
        return parts.compactMap { $0 }.joined(separator: ", ")
    }

    /// The second line on the screen, when it is a single one.
    func detail(user: String?) -> String? {
        let parts = [place.map(Self.breaking), user].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// For a row that only says why it does not connect.
    var problemLabel: String? {
        problem.map { "\(name), \(isRepeated ? Self.inSentence(identity) + ", " : "")indisponível, \($0)" }
    }

    func rowHint(action: String) -> String { isRepeated ? "\(action) \(name)" : "" }

    var optionsLabel: String { "Opções de \(name)" + (isRepeated ? ", " + Self.inSentence(identity) : "") }

    /// "nas" and, with a repetition, "nas tail1234".
    var voiceNames: [String] { isRepeated ? [name, label.replacing(" · ", with: " ")] : [name] }

    private static func inSentence(_ text: String) -> String {
        text.hasPrefix("Conecta") ? "conecta" + text.dropFirst("Conecta".count) : text
    }

    // MARK: Line breaks

    /// A name may break after a dot and, only in a part longer than the line, at any letter. The
    /// marks are invisible: never copy, speak or compare this text.
    static func breaking(_ name: String) -> String {
        name.replacing(".", with: ".\u{200B}").replacing("-", with: "-\u{2060}")
    }
}

extension MachineSource.Age {
    var text: String {
        switch self {
        case .now: "agora"
        case .minutes(let n): "há \(n) min"
        case .hours(let n): "há \(n) h"
        case .days(let n): n == 1 ? "há 1 dia" : "há \(n) dias"
        }
    }
}
