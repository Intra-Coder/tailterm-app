import FileBrowser
import FileListing
import Testing

func path(_ text: String) -> RemotePath { RemotePath(bytes: Array(text.utf8)) }
func folder(_ name: String) -> Entry { Entry(name: path(name).bytes, kind: .folder) }
func file(_ name: String, _ size: UInt64? = nil) -> Entry {
    Entry(name: path(name).bytes, kind: .file, size: size)
}
func link(_ name: String) -> Entry {
    Entry(name: path(name).bytes, kind: .link(target: nil, state: .unknown))
}

typealias Browser = FileBrowser<Int>

/// Holds even cancelled work so the test can deliver an obsolete success or failure.
actor Gate {
    private var blocked: CheckedContinuation<Void, Never>?
    private var released = false
    var entered: Bool { blocked != nil }

    func wait() async {
        if !released { await withCheckedContinuation { blocked = $0 } }
    }

    func release() {
        released = true
        blocked?.resume()
        blocked = nil
    }
}

func eventually(_ predicate: () async -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
    while !(await predicate()) {
        try #require(ContinuousClock.now < deadline)
        await Task.yield()
    }
}

enum Call: Hashable {
    case real(RemotePath), list(RemotePath), read(RemotePath), stat(RemotePath, follow: Bool)
}

actor MachineDouble: RemoteFiles {
    let home: RemotePath
    private(set) var calls: [Call] = []
    private(set) var closes = 0
    private var folders: [RemotePath: [Entry]]
    private var links: [RemotePath: RemotePath] = [:]
    private var errors: [Call: FileError] = [:]
    private var gates: [Call: Gate] = [:]
    private var reason: VisitEnd?
    private let ended = Gate()
    private var closeGate: Gate?
    private var delayReads = false
    private var activeReads = 0
    private(set) var peakReads = 0
    private(set) var closed = false

    func measureReads() { delayReads = true }

    func holdClose() -> Gate {
        let gate = Gate()
        closeGate = gate
        return gate
    }

    init(_ entries: [Entry] = [], home: String = "/h") {
        self.home = path(home)
        folders = [path("/"): [folder("h")]]
        folders[path(home)] = entries
    }

    func populate(_ directory: RemotePath, _ entries: [Entry]) { folders[directory] = entries }
    func point(_ name: String, to target: String) { links[path(name)] = path(target) }
    func fail(_ call: Call, _ error: FileError?) { errors[call] = error }
    func hold(_ call: Call) -> Gate {
        let gate = Gate()
        gates[call] = gate
        return gate
    }

    private func receive(_ call: Call) async throws(FileError) {
        calls.append(call)
        let error = errors[call]
        await gates.removeValue(forKey: call)?.wait()
        if let error { throw error }
    }

    func realpath(_ input: RemotePath) async throws(FileError) -> RemotePath {
        try await receive(.real(input))
        return home
    }

    func list(_ directory: RemotePath) async throws(FileError) -> [Entry] {
        try await receive(.list(directory))
        guard let entries = folders[directory] else { throw .missing }
        return entries
    }

    func readLink(_ input: RemotePath) async throws(FileError) -> RemotePath {
        activeReads += 1
        peakReads = max(peakReads, activeReads)
        defer { activeReads -= 1 }
        if delayReads { try? await Task.sleep(for: .milliseconds(30)) }
        try await receive(.read(input))
        guard let target = links[input] else { throw .missing }
        return target
    }

    func stat(_ input: RemotePath, follow: Bool) async throws(FileError) -> Entry {
        try await receive(.stat(input, follow: follow))
        if input == path("/") { return folder("/") }
        guard let slash = input.bytes.lastIndex(of: 47) else { throw .missing }
        let parent = RemotePath(bytes: Array(input.bytes.prefix(max(1, slash))))
        let name = input.bytes.suffix(from: slash + 1)
        guard let entry = folders[parent]?.first(where: { $0.name.elementsEqual(name) }) else {
            throw .missing
        }
        return entry
    }

    func finish(_ cause: VisitEnd) async {
        if reason == nil { reason = cause }
        await ended.release()
    }

    func end() async -> VisitEnd {
        await ended.wait()
        return reason!
    }

    func close() async {
        closes += 1
        await closeGate?.wait()
        closed = true
        await finish(.dropped)
    }

    nonisolated func browser() -> Browser {
        Browser(machine: 7) { machine, _ in
            #expect(machine == 7)
            return .success(self)
        }
    }
}
