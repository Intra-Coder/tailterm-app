import Synchronization

public enum RemoteInput: Sendable, Equatable {
    case pointer(x: Int, y: Int, buttons: UInt8)
    case key(keysym: UInt32, pressed: Bool)

    fileprivate var bytes: [UInt8] {
        switch self {
        case let .pointer(x, y, mask):
            [5, mask, UInt8(x >> 8), UInt8(truncatingIfNeeded: x),
             UInt8(y >> 8), UInt8(truncatingIfNeeded: y)]
        case let .key(keysym, pressed):
            [4, pressed ? 1 : 0, 0, 0, UInt8(keysym >> 24), UInt8(truncatingIfNeeded: keysym >> 16),
             UInt8(truncatingIfNeeded: keysym >> 8), UInt8(truncatingIfNeeded: keysym)]
        }
    }
}

/// One counter per control attempt. Motion can be coalesced, transitions cannot.
@_spi(Control)
public final class InputProgress: Sendable {
    private let outstanding = Atomic<Int>(0)
    private let onSettled: @Sendable () -> Void

    public init(onSettled: @escaping @Sendable () -> Void = {}) { self.onSettled = onSettled }

    public func expectInputs(_ count: Int) {
        outstanding.wrappingAdd(count, ordering: .relaxed)
    }

    func settled() {
        let change = outstanding.wrappingSubtract(1, ordering: .relaxed)
        if change.newValue == 0 { onSettled() }
    }

    public var remaining: Int { outstanding.load(ordering: .relaxed) }
    public var hasUnwrittenTransitions: Bool { remaining != 0 }
}

struct InputQueue {
    private struct Entry {
        let input: RemoteInput
        let motion: Bool
        let progress: InputProgress?
    }

    private var entries: [Entry] = []
    private var mask: UInt8 = 0

    mutating func enqueue(_ input: RemoteInput, within size: Dimensions, progress: InputProgress? = nil) throws {
        if case let .pointer(x, y, buttons) = input {
            guard size.contains(x: x, y: y) else { progress?.settled(); return }
            if mask == buttons {
                progress?.settled()
                // A transition is never a motion, even if the next mask matches.
                if entries.last?.motion == true { entries.removeLast() }
                if entries.count < 256 { entries.append(Entry(input: input, motion: true, progress: nil)) }
                return
            }
            mask = buttons
        }
        if entries.count == 256 {
            guard let index = entries.firstIndex(where: { $0.motion }) else { throw ScreenEnd.inputOverflow }
            entries.remove(at: index)
        }
        entries.append(Entry(input: input, motion: false, progress: progress))
    }

    /// A failed admission must leave a pointer transition retryable. enqueue
    /// updates the mask before checking whether a transition fits.
    mutating func offer(_ input: RemoteInput, within size: Dimensions, progress: InputProgress? = nil) -> Bool {
        let previous = mask
        do {
            try enqueue(input, within: size, progress: progress)
            return true
        } catch {
            mask = previous
            return false
        }
    }

    mutating func pop() -> (bytes: [UInt8], progress: InputProgress?)? {
        guard !entries.isEmpty else { return nil }
        let entry = entries.removeFirst()
        return (entry.input.bytes, entry.progress)
    }
}
