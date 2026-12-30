#if DEBUG
import Machines

/// A question ready for the local example of the app, with no connection behind it. Not in Release.
public enum SeedExample {
    public static func question(machine: MachineID, key: HostKey) -> (prompt: SeedPrompt, attempt: AttemptID) {
        (.example(machine: machine, key: key), AttemptID())
    }
}
#endif
