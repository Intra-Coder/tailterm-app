/// Which machine had a name when something was read for it, and whether the name changed hands since.
/// What was read or chosen for one machine never serves the next one. It lives in one process only.
public struct IdentityMark: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    let epoch: MachineEpoch?
    let all: Int
    let own: Int

    /// The first registration of a name is the same machine as before it had one.
    func holds(now: IdentityMark) -> Bool {
        all == now.all && own == now.own && (epoch == nil || epoch == now.epoch)
    }

    public var description: String { "<private>" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
