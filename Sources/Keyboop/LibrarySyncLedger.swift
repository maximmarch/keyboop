import CryptoKit
import Foundation

// Each writer publishes only its own edits. The local checkpoint holds hashes and
// per-item versions, never a backup of withdrawn text. Concurrent edits to the
// same item stay local until an explicit edit supersedes both observed versions.
struct LibrarySyncLedger: Codable, Equatable {
    static let fileLimit = 4 * 1024 * 1024
    static let maxWriters = PredictionSyncFolder.maxWriters
    static let maxRecords = 4096

    struct Clock: Codable, Equatable {
        var revisions: [String: Int] = [:]

        func covers(_ other: Clock) -> Bool {
            other.revisions.allSatisfy { revisions[$0.key, default: 0] >= $0.value }
        }

        mutating func observe(_ other: Clock) {
            revisions.merge(other.revisions, uniquingKeysWith: max)
        }

        var valid: Bool {
            !revisions.isEmpty && revisions.count <= maxWriters && revisions.allSatisfy {
                UUID(uuidString: $0.key)?.uuidString == $0.key && (1...1_000_000_000_000).contains($0.value)
            }
        }
    }

    struct Entry: Codable, Equatable {
        let clock: Clock
        let value: LibraryValue?  // nil is an explicit removal, never inferred from a missing peer file
    }

    struct Mark: Codable, Equatable {
        var clock: Clock
        let checksum: Data?
        let authored: Bool
        var conflict: Clock?
    }

    struct Checkpoint: Codable, Equatable {
        var marks: [String: Mark] = [:]

        func validate(_ category: LibraryCategory, writer: UUID) throws {
            guard marks.count <= maxRecords, marks.allSatisfy({ key, mark in
                LibraryValue.valid(key: key, value: nil, in: category) && mark.clock.valid
                    && (!mark.authored || mark.clock.revisions[writer.uuidString] != nil)
                    && (mark.checksum == nil || mark.checksum?.count == 32)
                    && (mark.conflict?.valid ?? true)
            }) else { throw CocoaError(.fileReadCorruptFile) }
        }
    }

    struct Merge {
        let values: [String: LibraryValue]
        let checkpoint: Checkpoint
        let publication: LibrarySyncLedger
        let conflict: Bool
    }

    let version: Int
    let category: LibraryCategory
    let writer: UUID
    var records: [String: Entry]

    private static func canonical<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    func encoded() throws -> Data {
        let data = try Self.canonical(self)
        guard data.count <= Self.fileLimit else { throw CocoaError(.fileWriteOutOfSpace) }
        return data
    }

    static func decode(_ data: Data, category: LibraryCategory, filename: String) throws -> Self {
        guard data.count <= fileLimit else { throw CocoaError(.fileReadTooLarge) }
        let item = try JSONDecoder().decode(Self.self, from: data)
        // Require the exact wire schema, including the absence of extra fields
        // such as clipboard access, an activation flag or an arbitrary prompt.
        guard item.version == 1, item.category == category, filename == item.writer.uuidString + category.suffix,
              item.records.count <= maxRecords, try item.encoded() == data,
              item.records.allSatisfy({ key, entry in
                  entry.clock.valid && entry.clock.revisions[item.writer.uuidString] != nil
                      && LibraryValue.valid(key: key, value: entry.value, in: category)
              }) else { throw CocoaError(.fileReadCorruptFile) }
        return item
    }

    private static func checksum(_ value: LibraryValue?) throws -> Data? {
        try value.map { Data(SHA256.hash(data: try canonical($0))) }
    }

    static func reconcile(_ category: LibraryCategory, previous: Checkpoint, local: LibrarySyncStores.Snapshot,
                          peers: [Self], writer: UUID) throws -> Merge {
        var result = previous
        var values = local.values
        let author = writer.uuidString

        // Record edits before looking at any remote version. An unseen concurrent
        // edit cannot be silently treated as an ancestor of a local change.
        for key in Set(values.keys).union(previous.marks.keys) {
            let prior = previous.marks[key]
            let hash = try checksum(values[key])
            guard hash != prior?.checksum else { continue }
            var clock = prior?.clock ?? Clock()
            if let conflict = prior?.conflict { clock.observe(conflict) }
            clock.revisions[author, default: 0] += 1
            result.marks[key] = Mark(clock: clock, checksum: hash, authored: true)
        }

        let localMarks = result.marks
        for peer in peers {
            for (key, incoming) in peer.records {
                guard !local.excluded.contains(key) else { continue }
                // No peer can claim knowledge of an unpublished local edit.
                guard incoming.clock.revisions[author, default: 0] <=
                      (previous.marks[key]?.clock.revisions[author] ?? 0) else { throw CocoaError(.fileReadCorruptFile) }
                if var current = result.marks[key] {
                    if current.clock.covers(incoming.clock) {
                        if current.clock == incoming.clock && incoming.value != values[key] {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        continue
                    }
                    if !incoming.clock.covers(current.clock) || !local.permits(incoming.value, for: key)
                        || current.conflict.map({ !incoming.clock.covers($0) }) == true {
                        if incoming.value == values[key] {
                            current.clock.observe(incoming.clock)
                            if let conflict = current.conflict, current.clock.covers(conflict) {
                                current.conflict = nil
                            }
                        } else {
                            var conflict = current.conflict ?? Clock()
                            conflict.observe(incoming.clock)
                            current.conflict = conflict
                        }
                        result.marks[key] = current
                        continue
                    }
                }
                values[key] = incoming.value
                result.marks[key] = Mark(clock: incoming.clock, checksum: try checksum(incoming.value), authored: false)
            }
        }

        var conflict = result.marks.values.contains { $0.conflict != nil }
        if category == .dictionary {
            // Two Macs may have independently assigned different IDs to the same
            // spelling. Preserve the local item without rejecting unrelated edits.
            var owners = [PersonalTerm.Lookup: String]()
            for term in local.terms {
                let key = term.id.uuidString
                if values[key] != nil || local.excluded.contains(key) {
                    for lookup in term.lookups { owners[lookup] = key }
                }
            }
            for key in values.keys.sorted() where values[key] != local.values[key] {
                guard case .term(let term) = values[key] else { continue }
                guard term.lookups.allSatisfy({ owners[$0] == nil || owners[$0] == key }) else {
                    values[key] = local.values[key]
                    result.marks[key] = localMarks[key]
                    conflict = true
                    continue
                }
                if case .term(let old) = local.values[key] {
                    for lookup in old.lookups { owners[lookup] = nil }
                }
                for lookup in term.lookups { owners[lookup] = key }
            }
        }
        try result.validate(category, writer: writer)
        var publication = Self(version: 1, category: category, writer: writer, records: [:])
        for (key, mark) in result.marks where mark.authored {
            publication.records[key] = Entry(clock: mark.clock, value: values[key])
        }
        return Merge(values: values, checkpoint: result, publication: publication, conflict: conflict)
    }
}
