import CryptoKit
import Darwin
import Foundation

let fs = FileManager.default
let directory = fs.temporaryDirectory.appendingPathComponent("kb-history-tests-\(UUID())", isDirectory: true)
try fs.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? fs.removeItem(at: directory) }

let archiveURL = directory.appendingPathComponent("history.enc")
let key = SymmetricKey(size: .bits256)
let wrongKey = SymmetricKey(size: .bits256)
let date = Date(timeIntervalSince1970: 1_700_000_000)
let voice = HistoryEntry(date: date, text: "synthetic voice", audio: "shared")
let other = HistoryEntry(date: date.addingTimeInterval(1), text: "synthetic voice 2", audio: "shared")
let clipboard = HistoryEntry(date: date, text: "synthetic clipboard", kind: .clipboard)
let imported = HistoryEntry(date: date, text: "synthetic import", audio: "new", kind: .imported)
let initial = [voice, other, clipboard]
var archive = VoiceHistoryArchive()
var deleted: [String] = []
var checks = 0

func check(_ name: String, _ success: Bool) {
    precondition(success, name)
    checks += 1
    print("PASS \(name)")
}

let firstLoad = archive.load(from: archiveURL) { fatalError("missing archive requested a key") }
check("missing archive allows first save", firstLoad == nil && !archive.unavailable)
let first = archive.commit(initial, to: archiveURL, key: { key }, deleteClip: { _ in
    fatalError("first save attempted cleanup")
})
let original = try Data(contentsOf: archiveURL)
check("successful encrypted save", first == .saved && archive.entries == initial &&
      original.range(of: Data(voice.text.utf8)) == nil)
var reopened = VoiceHistoryArchive()
let restored = reopened.load(from: archiveURL) { [wrongKey, key] }
check("reopen selects authenticated key and retains clip references", restored != nil && reopened.entries == initial)

let failWrite: (Data, URL) throws -> Void = { _, _ in throw CocoaError(.fileWriteNoPermission) }
var noAudio = voice
noAudio.audio = nil
let cutoff = date.addingTimeInterval(10)
let retention = initial.filter { !HistoryPolicy.isExpired($0, before: cutoff) }
let failureCases: [(String, [HistoryEntry])] = [
    ("update", initial + [HistoryEntry(date: date, text: "next")]),
    ("import", initial + [imported]),
    ("remove", [other, clipboard]),
    ("retention", retention),
    ("clear voice", [clipboard]),
    ("clear all", []),
    ("forget audio", [noAudio, clipboard])
]
for (name, proposal) in failureCases {
    let result = archive.commit(proposal, to: archiveURL, key: { key }, write: failWrite) { clip in
        deleted.append(clip)
        return true
    }
    let bytes = try Data(contentsOf: archiveURL)
    check("failed \(name) preserves disk, memory and clips", result == .writeFailed &&
          archive.entries == initial && bytes == original && deleted.isEmpty)
}

let heldLock = open(archiveURL.appendingPathExtension("lock").path, O_WRONLY)
precondition(heldLock >= 0 && flock(heldLock, LOCK_EX | LOCK_NB) == 0)
let concurrent = archive.commit([clipboard], to: archiveURL, key: { key }) { _ in
    fatalError("busy archive attempted cleanup")
}
close(heldLock)
check("lock contention preserves the incumbent snapshot", concurrent == .writeFailed && archive.entries == initial)

let invalid = HistoryEntry(date: Date(timeIntervalSinceReferenceDate: .infinity), text: "invalid date")
let cryptoError = archive.commit([invalid], to: archiveURL, key: { key }) { _ in
    fatalError("encoding failure attempted cleanup")
}
let keyError = archive.commit([clipboard], to: archiveURL, key: { nil }) { _ in
    fatalError("key failure attempted cleanup")
}
check("serialization failure and unavailable key preserve the last commit",
      cryptoError == .encryptionFailed && keyError == .unavailable && archive.entries == initial)

for (label, bytes, keys) in [
    ("wrong key", original, [wrongKey]),
    ("unavailable key", original, []),
    ("corrupt archive", Data([1, 2, 3]), [key]),
    ("invalid plaintext", try AES.GCM.seal(Data("invalid JSON".utf8), using: key).combined!, [key]),
] {
    let badURL = directory.appendingPathComponent(label)
    try bytes.write(to: badURL)
    var blocked = VoiceHistoryArchive()
    _ = blocked.load(from: badURL) { keys }
    let blockedResult = blocked.commit([clipboard], to: badURL, key: { fatalError("key rotation") }) { _ in
        fatalError("unverified archive attempted cleanup")
    }
    let after = try Data(contentsOf: badURL)
    check("\(label) blocks overwrites and cleanup", blockedResult == .unavailable && bytes == after)
}

let notAFile = directory.appendingPathComponent("directory")
try fs.createDirectory(at: notAFile, withIntermediateDirectories: false)
var unreadable = VoiceHistoryArchive()
_ = unreadable.load(from: notAFile) { [] }
check("filesystem read error is unavailable, not empty", unreadable.unavailable)

let retry = reopened.commit([other, clipboard, imported], to: archiveURL, key: { key }, deleteClip: { _ in
    fatalError("shared clip still referenced")
})
check("reopen and retry retain shared audio and legacy clipboard", retry == .saved &&
      reopened.entries == [other, clipboard, imported])
let clipFile = directory.appendingPathComponent("shared.enc")
try Data([0x42]).write(to: clipFile)
let pruned = reopened.commit([clipboard, imported], to: archiveURL, key: { key }) { clip in
    var onDisk = VoiceHistoryArchive()
    _ = onDisk.load(from: archiveURL) { [key] }
    precondition(!onDisk.entries.contains { $0.audio == clip })
    deleted.append(clip)
    return false
}
check("cleanup failure follows the committed archive and leaves the clip for retry",
      pruned == .saved && deleted == ["shared"] && fs.fileExists(atPath: clipFile.path))
let explicitPurge = archiveURL.deletingLastPathComponent().appendingPathComponent("explicit-purge.enc")
var explicitArchive = VoiceHistoryArchive()
precondition(explicitArchive.commit([voice], to: explicitPurge, key: { key }, deleteClip: { _ in true }) == .saved)
let purgeAwaitingUnlink = explicitArchive.commit([], to: explicitPurge, key: { key }, legacyOrphans: { _ in [] },
                                                  deleteClip: { _ in false })
check("explicit purge reports remaining files", purgeAwaitingUnlink == .audioCleanupPending &&
      fs.fileExists(atPath: VoiceHistoryArchive.cleanupURL(for: explicitPurge).path))
check("explicit purge succeeds after retry", explicitArchive.commit([], to: explicitPurge, key: { key }, legacyOrphans: { _ in [] },
                                                                     deleteClip: { _ in true }) == .saved)
// A fresh process must recover a failed deletion using only the persisted archive and journal.
var restarted = VoiceHistoryArchive()
_ = restarted.load(from: archiveURL) { [key] }
let clear = restarted.commit([clipboard], to: archiveURL, key: { key }) { clip in
    deleted.append(clip)
    if clip == "shared" { try! fs.removeItem(at: clipFile) }
    return true
}
check("voice clear retries failed cleanup and preserves legacy clipboard",
      clear == .saved && !fs.fileExists(atPath: clipFile.path) &&
      deleted.sorted() == ["new", "shared", "shared"] && restarted.entries == [clipboard])
let staleWrite = archive.commit([imported], to: archiveURL, key: { key }) { _ in
    fatalError("stale snapshot attempted cleanup")
}
check("external archive change blocks stale overwrite", staleWrite == .unavailable)

let collision = HistoryEntry(date: date, text: "first call", kind: .call, sessionID: "session")
let complete = HistoryEntry(date: date.addingTimeInterval(90), text: "full", audio: "new", kind: .call,
                            sessionID: "session")
let replay = HistoryPolicy.replayCall(complete, in: [collision], allowAudio: true)
check("retry attaches missing audio and preserves the original card date",
      replay?.count == 1 && replay?[0].date == date && replay?[0].text == "full" && replay?[0].audio == "new")
check("duplicate and disabled audio do not replace existing data",
      HistoryPolicy.replayCall(complete, in: replay!, allowAudio: true) == replay &&
      HistoryPolicy.replayCall(complete, in: [collision], allowAudio: false) == [collision])
let newFormat = try JSONEncoder().encode(complete)
let restoredCall = try JSONDecoder().decode(HistoryEntry.self, from: newFormat)
check("recorded call session ID survives restart", restoredCall.sessionID == complete.sessionID)
let partialCall = HistoryEntry(date: date, text: "[Missing 2]\n\nfirst and last", audio: "short", kind: .call,
                               app: "Call (partial)", sessionID: "session", recoveredSegments: ["1", "3"])
var fullNoAudio = complete
fullNoAudio.audio = nil
let withSoundOff = HistoryPolicy.replayCall(fullNoAudio, in: [partialCall], allowAudio: false)!
check("full text replaces partial with sound saving off", withSoundOff.count == 1 &&
      withSoundOff[0].text == "full" && withSoundOff[0].audio == nil && withSoundOff[0].callCoverage == nil)
check("failed requested audio leaves previous text and clip intact",
      HistoryPolicy.replayCall(fullNoAudio, in: [partialCall], allowAudio: true) == [partialCall])
let fullUpgrade = HistoryPolicy.replayCall(complete, in: [partialCall], allowAudio: true)!
check("complete retry replaces partial clip on the same card",
      fullUpgrade.count == 1 && fullUpgrade[0].audio == "new" && fullUpgrade[0].date == date && fullUpgrade[0].callCoverage == nil)
let subset = HistoryEntry(date: date, text: "shorter", kind: .call, sessionID: "session", recoveredSegments: ["1"])
check("a partial retry cannot downgrade a complete or more complete card",
      HistoryPolicy.replayCall(subset, in: fullUpgrade, allowAudio: true) == fullUpgrade &&
      HistoryPolicy.replayCall(subset, in: [partialCall], allowAudio: true) == [partialCall])
let silentCall = HistoryEntry(date: date, text: "", kind: .call, sessionID: "session")
let noticeOnly = HistoryEntry(date: date, text: "[Missing 2]", kind: .call, sessionID: "session", recoveredSegments: ["1"])
check("complete silent retry removes stale notice, retains any recognized speech",
      HistoryPolicy.replayCall(silentCall, in: [noticeOnly], allowAudio: false) == [] &&
      HistoryPolicy.replayCall(silentCall, in: [partialCall], allowAudio: false)?.first?.text == "first and last")
for legacyLabel in ["Zoom (неполная запись)", "Zoom (partial recording)", "new"] {
    let live = HistoryEntry(date: date, text: "live missing on disk", kind: .call, app: legacyLabel, sessionID: "session",
                            recoveredSegments: legacyLabel == "new" ? [] : nil)
    let salvage = HistoryPolicy.replayCall(partialCall, in: [live], allowAudio: true, earlierTextLabel: "Earlier")!
    let repaired = HistoryPolicy.replayCall(complete, in: salvage, allowAudio: true, earlierTextLabel: "Earlier")!
    check("legacy and new live speech survive disk recovery \(legacyLabel)", salvage.count == 1 &&
          salvage[0].text.contains("first and last") && repaired[0].text == "full\n\nEarlier\nlive missing on disk")
}
let confirmed = HistoryPolicy.visibleVoiceEntries(initial)
check("confirmed clear preserves legacy clipboard",
      HistoryPolicy.clearingVoice(in: initial, confirmed: confirmed) == [clipboard])
check("dialog cannot delete a dictation that arrived after confirmation",
      HistoryPolicy.clearingVoice(in: initial + [imported], confirmed: confirmed) == nil)
let cohort = (0..<21).flatMap { index in
    [HistoryEntry(date: date, text: "i" + String(index), kind: .imported),
     HistoryEntry(date: date, text: "c" + String(index), kind: .call)]
}
let reduced = HistoryPolicy.capped(cohort + [clipboard])
check("call and import limits are independent and preserve legacy clipboard",
      reduced.kept.count == 41 && reduced.dropped == Array(cohort.prefix(2)) && reduced.kept.contains(clipboard))
check("time retention applies only to dictation",
      HistoryPolicy.isExpired(voice, before: cutoff) &&
      ![clipboard, imported, complete].contains { HistoryPolicy.isExpired($0, before: cutoff) })
let expiryURL = directory.appendingPathComponent("expiry.enc")
var closedHistory = VoiceHistoryArchive()
let beforeExpiry = [voice, clipboard, imported, complete]
_ = closedHistory.commit(beforeExpiry, to: expiryURL, key: { key }) { _ in true }
let beforeExpiryBytes = try Data(contentsOf: expiryURL)
var atNextLaunch = VoiceHistoryArchive()
_ = atNextLaunch.load(from: expiryURL) { [key] }
let unexpired = atNextLaunch.entries.filter { !HistoryPolicy.isExpired($0, before: cutoff) }
let atLaunchBytes = try Data(contentsOf: expiryURL)
check("expired dictation is hidden on next launch while closed history retains its bytes",
      HistoryPolicy.lastDictation(unexpired) == nil && beforeExpiryBytes == atLaunchBytes)
var expiredClips: [String] = []
let onAccess = atNextLaunch.commit(unexpired, to: expiryURL, key: { key }) { expiredClips.append($0); return true }
check("next history access prunes expired dictation and its clip, preserving other categories",
      onAccess == .saved && atNextLaunch.entries == [clipboard, imported, complete] && expiredClips == ["shared"])

// A crash after writing the deletion intent but before replacing history must preserve the live clip.
let rollback = directory.appendingPathComponent("rollback.enc")
var beforeFailure = VoiceHistoryArchive()
_ = beforeFailure.commit([voice], to: rollback, key: { key }, deleteClip: { _ in true })
_ = beforeFailure.commit([], to: rollback, key: { key }, write: failWrite, deleteClip: { _ in false })
var afterFailure = VoiceHistoryArchive()
_ = afterFailure.load(from: rollback) { [key] }
let recovered = afterFailure.commit([voice], to: rollback, key: { key }, deleteClip: { _ in
    fatalError("retry removed audio that the committed entry still uses")
})
check("rollback journal retry preserves live clip", recovered == .saved && afterFailure.entries == [voice])
let journal = VoiceHistoryArchive.cleanupURL(for: rollback)
let damaged = Data([9, 8, 7])
try damaged.write(to: journal)
let saved = afterFailure.commit([voice, clipboard], to: rollback, key: { key }) { _ in
    fatalError("unverified deletion intent affected an audio file")
}
let archives = try fs.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
let preserved = archives.filter { $0.lastPathComponent.hasPrefix(journal.lastPathComponent + ".") }
let originalJournal = try preserved.first.map { try Data(contentsOf: $0) }
check("damaged deletion journal is preserved and new history can be saved",
      saved == .saved && afterFailure.entries == [voice, clipboard] && originalJournal == damaged)

let emptyURL = directory.appendingPathComponent("orphan.enc")
try damaged.write(to: VoiceHistoryArchive.cleanupURL(for: emptyURL))
var fresh = VoiceHistoryArchive()
let orphaned = fresh.commit([voice], to: emptyURL, key: { key }) { _ in
    fatalError("journal without its source archive affected an audio file")
}
check("an orphaned journal cannot remove audio or prevent a fresh archive",
      orphaned == .saved && fresh.entries == [voice])
// Simulate losing the archive write after publishing an encrypted attachment, followed by
// an unavailable unlink. A new process must discard the clip and preserve the dictation.
let attachmentURL = directory.appendingPathComponent("attach.enc")
let attachmentFile = directory.appendingPathComponent("pending-clip")
let plain = HistoryEntry(date: date, text: "saved text", kind: .dictation, sessionID: "fixture")
var withAudio = plain
withAudio.audio = "fixture"
var attachmentArchive = VoiceHistoryArchive()
precondition(attachmentArchive.commit([plain], to: attachmentURL, key: { key }, deleteClip: { _ in true }) == .saved)
let failure = attachmentArchive.commit([withAudio], to: attachmentURL, key: { key },
    newClip: ("fixture", { try Data([1]).write(to: attachmentFile) }), write: failWrite, deleteClip: { _ in false })
check("attachment failure preserves durable text and records cleanup",
      failure == .writeFailed && attachmentArchive.entries == [plain] && fs.fileExists(atPath: attachmentFile.path))
var afterAttachmentFailure = VoiceHistoryArchive()
_ = afterAttachmentFailure.load(from: attachmentURL) { [key] }
let cleaned = afterAttachmentFailure.commit(afterAttachmentFailure.entries, to: attachmentURL, key: { key }) { id in
    precondition(id == "fixture")
    try! fs.removeItem(at: attachmentFile)
    return true
}
check("restart removes unpublished attachment and keeps its text", cleaned == .saved &&
      afterAttachmentFailure.entries == [plain] && !fs.fileExists(atPath: attachmentFile.path))

// An import can be the first entry in a new archive. Interrupt publishing
// between the encrypted attachment and the archive entry, then reopen it.
let firstImportURL = directory.appendingPathComponent("first-import.enc")
let firstClipFile = directory.appendingPathComponent("first-import-audio")
let firstClipID = UUID().uuidString
let newImport = HistoryEntry(date: date, text: "first file", audio: firstClipID, kind: .imported)
var firstImport = VoiceHistoryArchive()
var writeCount = 0
let interrupted = firstImport.commit([newImport], to: firstImportURL, key: { key },
    newClip: (firstClipID, { try Data([9]).write(to: firstClipFile) }), write: { bytes, url in
        writeCount += 1
        if writeCount == 2 { throw CocoaError(.fileWriteNoPermission) }
        try bytes.write(to: url, options: .atomic)
    }, deleteClip: { _ in false })
check("first imported attachment interrupted before archive link",
      interrupted == .writeFailed && fs.fileExists(atPath: firstClipFile.path))
var restart = VoiceHistoryArchive()
_ = restart.load(from: firstImportURL) { [key] }
let resumed = restart.commit(restart.entries, to: firstImportURL, key: { key }) { orphanID in
    precondition(orphanID == firstClipID)
    try! fs.removeItem(at: firstClipFile)
    return true
}
check("first imported attachment has recoverable cleanup on restart",
      resumed == .saved && restart.entries.isEmpty && !fs.fileExists(atPath: firstClipFile.path))

// A temporary key failure must not become a permanent verdict for the process.
let lockedURL = directory.appendingPathComponent("temporarily-locked.enc")
try original.write(to: lockedURL)
var unlocked = false
let retryStore = VoiceHistory(fileURL: lockedURL, readKeys: { unlocked ? [key] : [] }, writeKey: { key })
check("key unavailable blocks reads and writes", retryStore.archiveUnavailable && retryStore.all().isEmpty &&
      retryStore.applyRetention(minutes: 1) == .unavailable)
var lockedPurge: VoiceHistorySaveResult?
retryStore.forgetAudio {
    precondition(Thread.isMainThread)
    lockedPurge = $0
}
let purgeDeadline = ProcessInfo.processInfo.systemUptime + 5
while lockedPurge == nil && ProcessInfo.processInfo.systemUptime < purgeDeadline {
    RunLoop.current.run(until: Date().addingTimeInterval(0.005))
}
let afterPurgeAttempt = try Data(contentsOf: lockedURL)
check("purging a locked archive reports the failure on main and preserves it", lockedPurge == .unavailable && afterPurgeAttempt == original)
unlocked = true
AppSettings.shared.voiceHistoryMinutes = 0
let recoveredEntries = retryStore.all()
check("unlock restores access without restarting or rewriting",
      !retryStore.archiveUnavailable && !recoveredEntries.isEmpty && recoveredEntries.contains(voice))
let afterUnlock = try Data(contentsOf: lockedURL)
check("old archive bytes unchanged on unlock", afterUnlock == original)
// The settings switch stays off when cleanup must wait for a key.
AppSettings.shared.voiceSaveAudio = false
AppSettings.shared.voiceAudioPurgePending = true
VoiceClips.root = directory.appendingPathComponent("unwritten-fixture-clips")
unlocked = false
let pendingStore = VoiceHistory(fileURL: lockedURL, readKeys: { unlocked ? [key] : [] }, writeKey: { key })
pendingStore.resumePendingCleanup()
check("locked purge keeps the user's capture choice", pendingStore.archiveUnavailable && AppSettings.shared.dictationAudioPermission == nil)
unlocked = true
pendingStore.resumePendingCleanup()
check("reopened archive finishes the pending purge", pendingStore.all().allSatisfy { $0.audio == nil } && !AppSettings.shared.voiceAudioPurgePending)
pendingStore.add("after cleanup", recording: .init(samples: [0.2], permission: AppSettings.shared.dictationAudioPermission))
let nextDictation = pendingStore.lastVisible()
check("dictation after key recovery saves only text", nextDictation?.text == "after cleanup" && nextDictation?.audio == nil)
AppSettings.shared.voiceSaveAudio = true

checkClipDurationReads()
try checkDeferredDictation(in: directory, key: key)
try checkRecoveredCallStore(in: directory, key: key)
print("\(checks) voice-history checks passed")
