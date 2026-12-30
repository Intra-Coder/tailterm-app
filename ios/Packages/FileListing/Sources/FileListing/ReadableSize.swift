/// The app supplies unit labels. For a refusal, round up so the displayed size exceeds the limit.
public enum ReadableSize: Equatable, Sendable {
    case bytes(String), kib(String), mib(String)

    public init(bytes: UInt64, aboveLimit: Bool = false) {
        let kib: UInt64 = 1024
        let mib = kib * kib
        guard bytes >= kib else {
            self = .bytes(String(bytes))
            return
        }
        let unit = bytes >= mib ? mib : kib
        let bias = aboveLimit ? unit - 1 : unit / 2
        let tenths = bytes / unit * 10 + ((bytes % unit) * 10 + bias) / unit
        let value = "\(tenths / 10),\(tenths % 10)"
        self = unit == mib ? .mib(value) : .kib(value)
    }
}
