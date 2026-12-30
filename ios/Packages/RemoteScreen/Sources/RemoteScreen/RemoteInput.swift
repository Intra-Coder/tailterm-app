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

struct InputQueue {
    private struct Entry {
        let input: RemoteInput
        let motion: Bool
    }

    private var entries: [Entry] = []
    private var mask: UInt8 = 0

    mutating func enqueue(_ input: RemoteInput, within size: Dimensions) throws {
        if case let .pointer(x, y, buttons) = input {
            guard size.contains(x: x, y: y) else { return }
            if mask == buttons {
                // A transition is never a motion, even if the next mask matches.
                if entries.last?.motion == true { entries.removeLast() }
                if entries.count < 256 { entries.append(Entry(input: input, motion: true)) }
                return
            }
            mask = buttons
        }
        if entries.count == 256 {
            guard let index = entries.firstIndex(where: { $0.motion }) else { throw ScreenEnd.inputOverflow }
            entries.remove(at: index)
        }
        entries.append(Entry(input: input, motion: false))
    }

    /// A failed admission must leave a pointer transition retryable. enqueue
    /// updates the mask before checking whether a transition fits.
    mutating func offer(_ input: RemoteInput, within size: Dimensions) -> Bool {
        let previous = mask
        do {
            try enqueue(input, within: size)
            return true
        } catch {
            mask = previous
            return false
        }
    }

    mutating func pop() -> [UInt8]? {
        entries.isEmpty ? nil : entries.removeFirst().input.bytes
    }
}
