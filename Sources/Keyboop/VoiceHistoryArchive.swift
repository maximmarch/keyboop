import CryptoKit
import Darwin
import Foundation

enum VoiceHistorySaveResult: Equatable {
    case saved, disabled, unavailable, encryptionFailed, writeFailed, changed, partialCallRetained, audioCleanupPending

    var messageKey: String {
        switch self {
        case .disabled: return "hist.saveDisabled"
        case .unavailable: return "hist.saveUnavailable"
        case .changed: return "hist.clearChanged"
        case .partialCallRetained: return "call.partialKept"
        case .audioCleanupPending: return "hist.audioCleanupPending"
        case .encryptionFailed, .writeFailed: return "hist.saveFailed"
        case .saved: return "hist.saveDone"
        }
    }
}

/// Holds the last verified snapshot. A failed write leaves both the snapshot and
/// cleanup eligibility unchanged.
struct VoiceHistoryArchive {
    private(set) var entries: [HistoryEntry] = []
    private(set) var unavailable = false
    private var ciphertext: Data?

    static func cleanupURL(for archive: URL) -> URL { archive.appendingPathExtension("cleanup") }
    private static let cleanupContext = Data("Keyboop.clip-cleanup.v1".utf8)

    private static func read(_ url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    mutating func load(from url: URL, keys: () -> [SymmetricKey]) -> SymmetricKey? {
        do {
            guard let data = try Self.read(url) else { return nil }
            let box = try AES.GCM.SealedBox(combined: data)
            for key in keys() {
                guard let plaintext = try? AES.GCM.open(box, using: key) else { continue }
                let decoded = try JSONDecoder().decode([HistoryEntry].self, from: plaintext)
                entries = decoded
                ciphertext = data
                return key
            }
        } catch {
            // An unreadable or malformed archive is never treated as an empty one.
        }
        unavailable = true
        return nil
    }

    mutating func commit(_ proposed: [HistoryEntry], to url: URL, key: () -> SymmetricKey?,
                         newClip: (id: String, write: () throws -> Void)? = nil,
                         legacyOrphans: ((Set<String>) throws -> Set<String>)? = nil,
                         write: (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) },
                         deleteClip: (String) -> Bool) -> VoiceHistorySaveResult {
        guard !unavailable else { return .unavailable }
        // Independent running instances must not pass the snapshot check at
        // the same time. A busy lock fails promptly and leaves the archive intact.
        let lockPath = url.appendingPathExtension("lock").path
        let lock = open(lockPath, O_WRONLY | O_CREAT | O_NOFOLLOW, 0o600)
        guard lock >= 0 else { return .writeFailed }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { return .writeFailed }
        do {
            guard try Self.read(url) == ciphertext else {
                unavailable = true
                return .unavailable
            }
        } catch { return .writeFailed }

        let journal = Self.cleanupURL(for: url)
        let referenced = Set(proposed.compactMap(\.audio))
        var cleanupCandidates = Set(entries.compactMap(\.audio)).subtracting(referenced)
        if let newClip {
            guard referenced.contains(newClip.id), !entries.contains(where: { $0.audio == newClip.id }) else {
                return .writeFailed
            }
            // A crash between writing the clip and its archive reference leaves it eligible for cleanup.
            cleanupCandidates.insert(newClip.id)
        }
        var pending = Set<String>()
        do {
            if let blob = try Self.read(journal) {
                // Keep an orphaned/damaged journal for recovery. Only deletions verified
                // with the current archive key may affect files or become part of a new journal.
                var verified: Set<String>?
                if ciphertext != nil {
                    guard let k = key() else { return .unavailable }
                    if let box = try? AES.GCM.SealedBox(combined: blob),
                       let clear = try? AES.GCM.open(box, using: k, authenticating: Self.cleanupContext) {
                        verified = try? JSONDecoder().decode(Set<String>.self, from: clear)
                    }
                }
                if let verified { pending = verified }
                else { try FileManager.default.moveItem(at: journal, to: journal.appendingPathExtension(UUID().uuidString)) }
            }
            if let legacyOrphans {
                cleanupCandidates.formUnion(try legacyOrphans(Set(entries.compactMap(\.audio))).subtracting(referenced))
            }
            if !cleanupCandidates.isSubset(of: pending) {
                guard let k = key() else { return .unavailable }
                // The very first entry may already carry an attachment. Establish the
                // encrypted base snapshot before journaling so restart can authenticate it.
                if ciphertext == nil {
                    let empty = try JSONEncoder().encode(entries)
                    guard let initial = try AES.GCM.seal(empty, using: k).combined else { return .encryptionFailed }
                    try write(initial, url)
                    ciphertext = initial
                }
                pending.formUnion(cleanupCandidates)
                let clear = try JSONEncoder().encode(pending)
                let box = try AES.GCM.seal(clear, using: k, authenticating: Self.cleanupContext)
                guard let blob = box.combined else { return .encryptionFailed }
                // Write ahead. If the archive replacement fails, the old archive still references
                // these clips and the next retry will keep them.
                try blob.write(to: journal, options: .atomic)
            }
        } catch { return .writeFailed }

        if proposed != entries {
            guard let key = key() else { return .unavailable }
            let sealed: Data
            do {
                let clear = try JSONEncoder().encode(proposed)
                guard let combined = try AES.GCM.seal(clear, using: key).combined else { return .encryptionFailed }
                sealed = combined
            } catch { return .encryptionFailed }
            do {
                try newClip?.write()
                try write(sealed, url)
            } catch {
                if let newClip { _ = deleteClip(newClip.id) }
                return .writeFailed
            }

            entries = proposed
            ciphertext = sealed
        }

        if !pending.isEmpty {
            let stillPending = pending.subtracting(referenced).filter { !deleteClip($0) }
            // Missing files count as removed. Keeping the full journal after a partial failure
            // makes retries idempotent, including crashes between unlink and journal removal.
            if stillPending.isEmpty { try? FileManager.default.removeItem(at: journal) }
            else if legacyOrphans != nil { return .audioCleanupPending }
        }
        return .saved
    }
}
