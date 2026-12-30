import Foundation
import KeySettings
import Machines

extension SeedDraft {
    /// Apply the pending name to a copy. Failed writes leave the text field untouched.
    mutating func prepareToSave() -> Bool {
        switch validation {
        case .empty: return true
        case .valid: add(); return true
        case .duplicate, .invalid: return false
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
    enum File: String { case seeds, manual, options, recent, keys }
    let root: URL
    let device: DeviceStorage

    func read(_ file: File) throws -> Data? {
        if file == .manual { return try device.sealedNames() }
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
        guard file != .manual else { throw StorageFailure.save }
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

    static func names(_ bytes: Data, for file: File) throws -> [String] {
        let values = try JSONDecoder().decode([String].self, from: bytes)
        if file == .seeds { return try MachineArchive.seeds(values).names }
        guard Set(values).count == values.count,
              values.allSatisfy({ (try? ManualAddress($0).name) == $0 }) else { throw StorageFailure.load }
        return values
    }

    private func options(_ bytes: Data) throws -> [String: MachineOptions] {
        let values = try JSONDecoder().decode([String: Options].self, from: bytes)
        guard values.keys.allSatisfy(MachineArchive.acceptsOptionKey) else { throw StorageFailure.load }
        return values.mapValues { MachineOptions(loginUser: $0.user ?? "", autoTmux: $0.tmux) }
    }

    private func namesStore(_ file: File) -> Store<[String]> {
        Store(readValue: {
            guard let data = try read(file) else { return nil }
            if file == .recent { return try? Self.names(data, for: file) }
            return try Self.names(data, for: file)
        }, replace: { values in
            try Damage.validate(file) { try read(file) }
            if file == .seeds {
                let current = try read(file)
                if Damage.replacement == nil, let current {
                    _ = try Self.names(current, for: file)
                }
            }
            try write(JSONEncoder().encode(values), to: file)
        })
    }

    func machines(trust: TrustStore) -> MachineStores {
        MachineStores(
            trust: trust, recent: namesStore(.recent),
            options: Store(readValue: {
                guard let data = try read(.options) else { return nil }
                if Damage.replaces(.options, data) { return [:] }
                return try options(data)
            }, replace: { choices in
                guard choices.keys.allSatisfy(MachineArchive.acceptsOptionKey) else { throw StorageFailure.save }
                try Damage.validate(.options) { try read(.options) }
                let stored = choices.mapValues { Options(user: $0.loginUserOverride, tmux: $0.autoTmux) }
                try write(JSONEncoder().encode(stored), to: .options)
            }),
            seeds: namesStore(.seeds)
        )
    }

    // Only confirmed, reproducible decoding failures offer replacement. A locked
    // device, missing file or other I/O error cannot grant that permission.
    func damaged(_ file: File) throws -> Damage? {
        guard let bytes = try read(file) else { return nil }
        if file == .manual { return try device.openNames(bytes) == nil ? Damage(file: file, bytes: bytes) : nil }
        do {
            switch file {
            case .seeds: _ = try Self.names(bytes, for: file)
            case .options: _ = try options(bytes)
            default: return nil
            }
            return nil
        } catch { return Damage(file: file, bytes: bytes) }
    }

    /// Offer to add the Machines again only when saving can work. The trust or the
    /// registrations being unreadable, or a locked device, refuses every new name.
    func canReplaceManual(trust: TrustStore) async -> Bool {
        guard (try? damaged(.manual)) != nil else { return false }
        return await trust.recoveryStatus().problem == nil
    }

    struct Damage: Sendable {
        fileprivate let file: File
        fileprivate let bytes: Data
        @TaskLocal fileprivate static var replacement: Damage?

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

        func add(_ name: String, in list: MachineList) async throws {
            guard file == .manual else { throw StorageFailure.save }
            try await Self.$replacement.withValue(self) { try await list.addManual(name) }
        }

        func editOptions(_ name: String, in list: MachineList) async throws -> OptionsDraft {
            guard file == .options else { throw StorageFailure.load }
            return try await Self.$replacement.withValue(self) { try await list.editOptions(for: name) }
        }

        func save(_ draft: OptionsDraft, in list: MachineList) async throws {
            guard file == .options else { throw StorageFailure.save }
            try await Self.$replacement.withValue(self) { try await list.save(draft) }
        }
    }

    struct SaveFeedback {
        var failed = false
        var conflict = false
    }

    func saveFeedback(for file: File, damage: Damage?, keyRevision: Data?) -> SaveFeedback {
        do {
            if let damage, try damage.changed(in: self) { return SaveFeedback(conflict: true) }
            if file == .keys, try read(.keys) != keyRevision { return SaveFeedback(conflict: true) }
        } catch {
            // A read failure alone does not prove that another window saved.
        }
        return SaveFeedback(failed: true)
    }
}

actor KeyPreferences {
    private struct Stored: Codable {
        let layout: String
        let physical: Bool
    }

    struct Selection: Sendable {
        var editor = KeyEditor()
        var physical = false
        var damaged = false
        var revision: Data?
    }

    private let files: PreferenceFiles
    init(files: PreferenceFiles) { self.files = files }

    func load() throws -> Selection {
        guard let data = try files.read(.keys) else { return Selection() }
        guard let value = try? JSONDecoder().decode(Stored.self, from: data) else {
            return Selection(damaged: true, revision: data)
        }
        let layout = KeyLayout(stored: value.layout)
        return Selection(editor: KeyEditor(saved: layout), physical: value.physical,
                         damaged: layout.encoded != value.layout, revision: data)
    }

    func save(_ layout: String, physical: Bool, replacing selection: Selection = Selection()) throws {
        guard try files.read(.keys) == selection.revision else { throw StorageFailure.save }
        try files.write(JSONEncoder().encode(Stored(layout: layout, physical: physical)), to: .keys)
    }
}
