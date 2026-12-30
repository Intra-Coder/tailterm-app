/// Creates the folder of the protected storage at the first turn with the device
/// unlocked. A failure is tried again at the next one. The turns run in order on
/// a queue of their own, so whoever tells an event does not wait for the disk.
public actor ProtectedFolder {
    private let queue = DiskQueue("tailterm.folder")
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let create: @Sendable () throws -> Void
    private var ready = false

    public init(prepare: @escaping @Sendable () throws -> Void) { create = prepare }

    /// Whether the folder is ready. A locked device is left alone. A failure keeps its reason, such as no space.
    public func prepare(unlocked: Bool) throws -> Bool {
        if !ready, unlocked {
            try create()
            ready = true
        }
        return ready
    }
}
