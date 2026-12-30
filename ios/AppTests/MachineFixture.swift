#if DEBUG
@testable import Machines

extension Machine {
    init(manual name: String) { self.init(manual: MachineID(name)!) }
}
#endif
