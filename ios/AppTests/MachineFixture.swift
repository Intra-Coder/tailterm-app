#if DEBUG
@testable import Directory
@testable import Machines

extension Machines.Machine {
    init(manual name: String) { self.init(manual: MachineID(name)!) }

    /// As an answer of the tailnet has it.
    init(reported full: String, _ addresses: [String] = [], problem: Problem? = nil) {
        self.init(Directory.Machine(name: String(full.prefix { $0 != "." }), magicDNSName: full, tailnetAddresses: addresses, os: .linux,
                                    online: true, hostKeyCount: 1, problem: problem, isSelf: false, node: nil, hostKeyLines: [],
                                    hasUnreadableKeys: false))
    }
}
#endif
