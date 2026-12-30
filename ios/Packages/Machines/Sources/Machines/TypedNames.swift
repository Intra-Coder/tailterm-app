import Synchronization

/// The Machines added by hand. The list adds, the trust removes and a damaged list is replaced, each
/// from its own actor: one whole change at a time, or one would write over what another just wrote.
/// Reading needs no turn.
final class TypedNames: Sendable {
    let store: any MachineStore<[String]>
    struct Turn {
        /// Added, but the disk did not confirm it yet.
        var unfinished: Set<String> = []
        /// How many times each name was added. One that left and came back is not the one shown before.
        var additions: [String: Int] = [:]
    }
    private let turn = Mutex(Turn())

    init(_ store: any MachineStore<[String]>) { self.store = store }

    func change<Result: Sendable>(_ body: (inout Turn) throws -> Result) throws -> Result {
        try turn.withLock { turn in try body(&turn) }
    }

    var unfinished: Set<String> { turn.withLock { $0.unfinished } }

    /// Inside a turn. A name that already left may have left by a write that the disk did not
    /// confirm: it is out only when it does.
    func drop(_ id: MachineID, _ turn: inout Turn) throws {
        guard let names = try store.read(), names.contains(id.name) else {
            do { try (store as? any RecoverableNames)?.synchronizeManual() }
            catch { throw DurableFile.Failure.published }
            turn.unfinished = []
            return
        }
        do { try store.save(names.filter { $0 != id.name }) }
        catch DurableFile.Failure.published { throw DurableFile.Failure.published }
        catch { throw StorageFailure.save }
        turn.unfinished = []
    }
}
