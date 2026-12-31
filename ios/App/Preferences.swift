import Foundation
import KeySettings
import Machines

/// The order and the Login user of the Seeds, in one file and one write. Until a user is saved it is
/// only the list of names, as every earlier version wrote it.
private struct SeedFile: SeedSettingsStore {
    let files: PreferenceFiles

    private struct Saved: Codable {
        let names: [String]
        let user: String?
        let legacy: Bool?
    }

    static func decode(_ bytes: Data) throws -> SeedSettings {
        let saved: Saved
        if let names = try? JSONDecoder().decode([String].self, from: bytes) {
            saved = Saved(names: names, user: nil, legacy: nil)
        } else {
            saved = try JSONDecoder().decode(Saved.self, from: bytes)
        }
        if let user = saved.user {
            guard !user.isEmpty, !user.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
                throw StorageFailure.load
            }
        }
        return SeedSettings(names: try MachineArchive.seeds(saved.names).names, loginUser: saved.user,
                            retainsLegacyLogin: saved.legacy == true)
    }

    func loadSettings() throws -> SeedSettings? {
        guard let data = try files.read(.seeds) else { return nil }
        if PreferenceFiles.Damage.replaces(.seeds, data) { return SeedSettings(names: []) }
        return try Self.decode(data)
    }

    func save(_ settings: SeedSettings) throws {
        try PreferenceFiles.Damage.validate(.seeds) { try files.read(.seeds) }
        let current = try files.read(.seeds)
        if !PreferenceFiles.Damage.replacing, let current { _ = try Self.decode(current) }
        let data = settings.loginUser == nil && !settings.retainsLegacyLogin
            ? try JSONEncoder().encode(settings.names)
            : try JSONEncoder().encode(Saved(names: settings.names, user: settings.loginUser,
                                             legacy: settings.retainsLegacyLogin ? true : nil))
        try files.write(data, to: .seeds)
    }

    func load() throws -> [String]? { try loadSettings()?.names }

    func save(_ names: [String]) throws {
        let current = try loadSettings()
        try save(SeedSettings(names: names, loginUser: current?.loginUser,
                              retainsLegacyLogin: current?.retainsLegacyLogin == true))
    }
}

extension SeedDraft {
    /// Apply the pending name to a copy. Failed writes leave the text field untouched.
    mutating func prepareToSave() -> Bool {
        switch validation {
        case .empty: return true
        case .valid: add(); return true
        case .duplicate, .invalid, .numeric: return false
        }
    }
}

private struct Store<Value: Sendable>: MachineStore {
    let readValue: @Sendable () throws -> Value?
    let replace: @Sendable (Value) throws -> Void
    func load() throws -> Value? { try readValue() }
    func save(_ value: Value) throws { try replace(value) }
}

private struct Options: Codable {
    let user: String?
    let tmux: Bool
}

struct PreferenceFiles: Sendable {
    /// The manual Machines are not here: the device storage keeps them, encrypted.
    enum File: String { case seeds, options, recent, keys }
    let root: URL
    let device: DeviceStorage

    func read(_ file: File) throws -> Data? {
        do { return try Data(contentsOf: root.appendingPathComponent(file.rawValue)) }
        catch CocoaError.fileReadNoSuchFile { return nil }
        catch { throw StorageFailure.load }
    }

    // Keep the requested Foundation options observable even on simulators
    // that cannot enforce the device's data protection class.
    struct FileIO {
        var attributes: (URL, URLResourceValues) throws -> Void = { url, values in
            #if os(iOS)
            var target = url
            try target.setResourceValues(values)
            #endif
        }
        var create: (Data, URL, Data.WritingOptions) throws -> Void = { data, url, options in
            try data.write(to: url, options: options)
        }
    }

    func write(_ data: Data, to file: File, using io: FileIO = FileIO()) throws {
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: root, withIntermediateDirectories: true)
            let destination = root.appendingPathComponent(file.rawValue)
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try io.attributes(root, attributes)
            // Prepare permissions and backup exclusion before the atomic rename.
            let temp = root.appendingPathComponent(UUID().uuidString)
            defer { try? manager.removeItem(at: temp) }
            try io.create(data, temp, [.withoutOverwriting, .completeFileProtection])
            try io.attributes(temp, attributes)
            guard rename(temp.path, destination.path) == 0 else { throw StorageFailure.save }
        } catch { throw StorageFailure.save }
    }

    private func options(_ bytes: Data) throws -> [MachineID: MachineOptions] {
        let values = try JSONDecoder().decode([String: Options].self, from: bytes)
        return try MachineArchive.options(values.mapValues { MachineOptions(loginUser: $0.user ?? "", autoTmux: $0.tmux) })
    }

    /// A damaged list of recents is only forgotten: the next Session replaces it.
    private var recentStore: Store<[MachineID]> {
        Store(readValue: {
            guard let data = try read(.recent) else { return nil }
            return try? MachineArchive.ids(JSONDecoder().decode([String].self, from: data))
        }, replace: { try write(JSONEncoder().encode($0.map(\.name)), to: .recent) })
    }

    func machines(trust: TrustStore) -> MachineStores {
        MachineStores(
            trust: trust, recent: recentStore,
            options: Store(readValue: {
                guard let data = try read(.options) else { return nil }
                if Damage.replaces(.options, data) { return [:] }
                return try options(data)
            }, replace: { choices in
                try Damage.validate(.options) { try read(.options) }
                let stored = Dictionary(uniqueKeysWithValues: choices.map {
                    ($0.key.name, Options(user: $0.value.loginUserOverride, tmux: $0.value.autoTmux))
                })
                try write(JSONEncoder().encode(stored), to: .options)
            }),
            seeds: SeedFile(files: self)
        )
    }

    // Only confirmed, reproducible decoding failures offer replacement. A locked
    // device, missing file or other I/O error cannot grant that permission.
    func damaged(_ file: File) throws -> Damage? {
        // KeyPreferences reads the keys and tells their damage itself.
        guard file != .keys else { return nil }
        guard let bytes = try read(file) else { return nil }
        do {
            switch file {
            case .seeds: _ = try SeedFile.decode(bytes)
            case .options: _ = try options(bytes)
            default: return nil
            }
            return nil
        } catch { return Damage(file: file, bytes: bytes) }
    }

    struct Damage: Sendable {
        fileprivate let file: File
        fileprivate let bytes: Data
        @TaskLocal fileprivate static var replacement: Damage?
        static var replacing: Bool { replacement != nil }

        /// Whether the owner agreed to start again over exactly these bytes.
        static func replaces(_ file: File, _ bytes: Data) -> Bool {
            replacement?.file == file && replacement?.bytes == bytes
        }

        /// That answer does not cover anything saved since the question.
        static func validate(_ file: File, read: () throws -> Data?) throws {
            if let damage = replacement, damage.file == file, try read() != damage.bytes { throw StorageFailure.save }
        }

        var emptySeeds: SeedDraft { get throws { try MachineArchive.seeds([]) } }

        func save(_ draft: SeedDraft, in list: MachineList) async throws {
            guard file == .seeds else { throw StorageFailure.save }
            try await Self.$replacement.withValue(self) { try await list.save(draft) }
        }

        func changed(in files: PreferenceFiles) throws -> Bool { try files.read(file) != bytes }

        func editOptions(_ id: MachineID, in list: MachineList) async throws -> OptionsDraft {
            guard file == .options else { throw StorageFailure.load }
            return try await Self.$replacement.withValue(self) { try await list.editOptions(for: id) }
        }

        func save(_ draft: OptionsDraft, in list: MachineList) async throws {
            guard file == .options else { throw StorageFailure.save }
            try await Self.$replacement.withValue(self) { try await list.save(draft) }
        }
    }

    struct SaveFeedback {
        /// What another window did first. Nothing of this edition was written.
        enum Change { case edited, removed }
        var failed = false
        var change: Change?
    }

    func saveFeedback(damage: Damage?, error: (any Error)? = nil) -> SaveFeedback {
        // Another window saved this, or another machine took the name.
        if error as? StorageFailure == .stale { return SaveFeedback(change: .edited) }
        if error as? StorageFailure == .removed { return SaveFeedback(change: .removed) }
        do {
            if let damage, try damage.changed(in: self) { return SaveFeedback(change: .edited) }
        } catch {
            // A read failure alone does not prove that another window saved.
        }
        return SaveFeedback(failed: true)
    }
}

extension KeyPreferences {
    init(files: PreferenceFiles) {
        self.init(store: Store(readValue: { try files.read(.keys) }, replace: { try files.write($0, to: .keys) }))
    }

    func saveFeedback(replacing selection: Selection) -> PreferenceFiles.SaveFeedback {
        // A read failure alone does not prove that another window saved.
        let edited = (try? changed(since: selection)) == true
        return PreferenceFiles.SaveFeedback(failed: !edited, change: edited ? .edited : nil)
    }
}
