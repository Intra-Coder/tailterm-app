import Foundation
import Synchronization

/// Where a copy came from, fixed by Shell when the filter produced it. Opaque to the app.
public struct CopyOrigin: Sendable, Equatable {
    let session: SessionID
    let lease: Lease?
    let number: Int
    let moment: CopyWatch.Moment
}

/// What Shell reads at the very moment of a copy: whether the Session is on screen and in use, and how
/// often the clipboard had changed. It never reads the clipboard's content.
public final class CopyWatch: Sendable {
    struct Moment: Sendable, Equatable {
        /// One for each stretch of use without interruption. nil out of use.
        let period: UUID?
        let clipboard: Int
    }

    private let period = Mutex<UUID?>(nil)
    /// How many of the changes were copies of the Machine, which are not somebody else's.
    private let own = Mutex(0)
    private let clipboard: @Sendable () -> Int
    public init(clipboard: @escaping @Sendable () -> Int = { 0 }) { self.clipboard = clipboard }

    /// True only while the Session is visible in an active window. Leaving ends the period for good.
    public func setInUse(_ inUse: Bool) {
        period.withLock { $0 = inUse ? $0 ?? UUID() : nil }
    }

    /// Writes a copy of the Machine. One produced before this may still follow it.
    public func write(_ action: () -> Void) {
        own.withLock {
            let before = clipboard()
            action()
            $0 += clipboard() - before
        }
    }

    var now: Moment { Moment(period: period.withLock { $0 }, clipboard: own.withLock { clipboard() - $0 }) }
}

/// Which copies of the Machine go straight to the clipboard. All of this has to hold: the Lease of its
/// origin is still the current one; the Session has been in use without interruption since; and nobody
/// copied anything else meanwhile. Any other waits for a tap, only the latest, and only in memory.
public struct CopyRequests: Sendable, CustomStringConvertible, CustomReflectable {
    private let watch: CopyWatch
    private var latest = 0
    /// The latest text that waits for a tap.
    public private(set) var waiting: String?

    public init(_ watch: CopyWatch) { self.watch = watch }

    /// The text to write now, if any. `lease` is nil while this window may not write.
    public mutating func received(_ text: String, from origin: CopyOrigin?, lease: Lease?) -> String? {
        if let origin, let lease, origin.lease == lease, origin.moment.period != nil, origin.moment == watch.now {
            waiting = nil
            latest = origin.number
            return text
        }
        let number = origin?.number ?? latest
        if !text.isEmpty, number >= latest {
            waiting = text
            latest = number
        }
        return nil
    }

    public mutating func takeWaiting() -> String? {
        defer { waiting = nil }
        return waiting
    }

    public var description: String { "CopyRequests" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}
