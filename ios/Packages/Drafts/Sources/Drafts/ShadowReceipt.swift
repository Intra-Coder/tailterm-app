import Foundation

/// A choice may leave a shadow whose key is unavailable at completion.
/// Prepare a receipt while the shadow's index is readable. Until completion
/// it lives only inside the encrypted attempt. It contains no file identity.
struct ShadowReceipt: Codable, Equatable, Sendable, PrivateValue {
    let marker: UUID
    let record: UUID
    let fingerprint: Data
    let tag: Data

    private static func message(_ installation: UUID, _ marker: UUID, _ record: UUID, _ digest: Data) -> Data {
        // Fixed-size canonical UUIDs and a SHA-256 digest, in a separate MAC domain.
        Data(("draft-shadow-v1" + installation.uuidString + marker.uuidString + record.uuidString).utf8) + digest
    }

    init(_ entry: Entry, codec: Records) throws {
        guard let header = entry.header, let key = codec.keys.index[header.index] else { throw DraftError.storage }
        marker = UUID()
        record = entry.id
        fingerprint = entry.reference.fingerprint
        tag = try Platform.mac(Self.message(codec.installation, marker, record, fingerprint), key: key.read())
    }

    func apply(to entry: Entry, codec: Records) throws -> Entry {
        guard let header = entry.header, let key = codec.keys.index[header.index],
              var value = entry.payload, value.pending != nil,
              try Platform.verified(tag, data: Self.message(codec.installation, marker, record, fingerprint),
                                    key: key.read()) else { throw DraftError.damaged }
        value.pending = nil
        let reference = try DraftCopyRef(record: record, fingerprint: Platform.digest(fingerprint + tag))
        return Entry(reference: reference, header: header, payload: value, identity: entry.identity, failure: nil)
    }
}

extension Records {
    func inventory(_ files: [UUID: Data]) throws -> Inventory {
        var receipts = [UUID: ShadowReceipt]()
        var entries = [Entry]()
        for (id, bytes) in files {
            if bytes.first == 123, let receipt = try? JSONDecoder().decode(ShadowReceipt.self, from: bytes),
               receipt.marker == id {
                receipts[id] = receipt
            } else {
                entries.append(try inspect(id, bytes))
            }
        }
        let byRecord = Dictionary(grouping: receipts.values, by: \.record)
        for i in entries.indices where entries[i].payload != nil {
            let entry = entries[i]
            for receipt in byRecord[entry.id] ?? [] where receipt.fingerprint == entry.reference.fingerprint {
                do {
                    entries[i] = try receipt.apply(to: entry, codec: self)
                } catch DraftError.damaged {
                    // Quarantine only the marker. Never retire an attempt on bad evidence.
                    if let bytes = files[receipt.marker] {
                        entries.append(try inspect(receipt.marker, bytes))
                        receipts[receipt.marker] = nil
                    }
                }
            }
        }
        entries.sort { $0.id.uuidString < $1.id.uuidString }
        return Inventory(codec: self, entries: entries, receipts: receipts)
    }
}
