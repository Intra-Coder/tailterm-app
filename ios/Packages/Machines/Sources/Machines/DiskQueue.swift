import Dispatch

/// Runs an actor whose turns read and write the disk or the key store. Those
/// calls hold their thread for as long as the device takes. Swift runs every
/// other task on about one thread per core and does not replace a held one, so
/// two slow stores would stop the whole app on two cores. Each store gets a
/// serial queue with a thread of its own, and still runs one turn at a time.
public final class DiskQueue: SerialExecutor {
    private let queue: DispatchQueue

    public init(_ label: String) { queue = DispatchQueue(label: label) }

    public func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        queue.async { job.runSynchronously(on: self.asUnownedSerialExecutor()) }
    }
}
