import Foundation
import CryptoKit
import Security
import LocalAuthentication

/// Encrypted voice history with export-only legacy clipboard records.
final class VoiceHistory {
    static let shared = VoiceHistory(fileURL: supportDir().appendingPathComponent("history.enc"),
                                     readKeys: existingKeys, writeKey: key)
    private let settings = AppSettings.shared
    private let fileURL: URL
    private let queue = DispatchQueue(label: "ru.keyboop.voice-history", qos: .utility)
    private let clipQueue: DispatchQueue
    private let readKeys: () -> [SymmetricKey]
    private let writeKey: () -> SymmetricKey?
    private let now: () -> Date
    private var archive = VoiceHistoryArchive()
    private var loaded = false

    private func ensureLoaded() {
        guard !loaded || archive.unavailable else { return }
        var fresh = VoiceHistoryArchive()
        if let key = fresh.load(from: fileURL, keys: readKeys) {
            Self.keyLock.withLock { Self.cachedKey = key }
        }
        archive = fresh
        loaded = true
    }

    typealias Entry = HistoryEntry

    init(fileURL: URL, readKeys: @escaping () -> [SymmetricKey], writeKey: @escaping () -> SymmetricKey?,
         now: @escaping () -> Date = Date.init,
         clipQueue: DispatchQueue = DispatchQueue(label: "ru.keyboop.dictation-audio", qos: .utility)) {
        self.fileURL = fileURL
        self.readKeys = readKeys
        self.writeKey = writeKey
        self.now = now
        self.clipQueue = clipQueue
    }

    static var storageKey: SymmetricKey? { key() }

    func resumePendingCleanup() {
        queue.async { [self] in
            if settings.voiceAudioPurgePending, !settings.voiceSaveAudio {
                _ = purgeRequestedAudio()
                return
            }
            guard FileManager.default.fileExists(atPath: VoiceHistoryArchive.cleanupURL(for: fileURL).path) else { return }
            ensureLoaded()
            _ = commit(archive.entries)
        }
    }

    var archiveUnavailable: Bool {
        queue.sync { ensureLoaded(); return archive.unavailable }
    }

    struct DictationAudio {
        let samples: [Float]
        let permission: UInt64

        init?(samples: [Float], permission: UInt64?) {
            guard let permission, !samples.isEmpty else { return nil }
            self.samples = samples
            self.permission = permission
        }
    }

    /// Main-queue completion reports the committed text. Optional audio can arrive later.
    func add(_ text: String, recording: DictationAudio?,
             completion: ((VoiceHistorySaveResult) -> Void)? = nil) {
        let id = recording == nil ? nil : UUID().uuidString
        enqueue(Entry(date: now(), text: text, kind: .dictation, sessionID: id), recording: recording) { result in
            if let completion { completion(result) }
            else if result != .disabled { Self.reportFailure(result) }
        }
    }

    func addImported(_ text: String, fileName: String, clip: VoiceClips.Prepared?,
                     kind: HistoryKind = .imported, sessionID: String? = nil, recoveredSegments: [String]? = nil,
                     completion: @escaping (VoiceHistorySaveResult) -> Void) {
        enqueue(Entry(date: Date(), text: text, audio: clip.map { _ in UUID().uuidString }, wave: clip?.wave,
                      audioDuration: clip?.duration, kind: kind, app: fileName, sessionID: sessionID, recoveredSegments: recoveredSegments),
                clip: clip, completion: completion)
    }

    private func enqueue(_ entry: Entry, recording: DictationAudio? = nil, clip: VoiceClips.Prepared? = nil,
                         completion: @escaping (VoiceHistorySaveResult) -> Void) {
        queue.async { [self] in
            ensureLoaded()
            if settings.voiceAudioPurgePending, !settings.voiceSaveAudio { _ = purgeRequestedAudio() }
            // A replay may keep an older attachment. Only materialize this one
            // if its own UUID survives merging, retention and current preferences.
            func publish(_ entries: [Entry]) -> VoiceHistorySaveResult {
                if let clip, let id = entry.audio, entries.contains(where: { $0.audio == id }) {
                    return commit(entries, newClip: (id, { try VoiceClips.write(clip, id: id) }))
                }
                return commit(entries)
            }
            let result: VoiceHistorySaveResult
            if let replay = HistoryPolicy.replayCall(entry, in: archive.entries,
                                                     allowAudio: settings.voiceHistoryEnabled && settings.voiceSaveAudio,
                                                     earlierTextLabel: L10n.t("call.earlierText")) {
                if !settings.voiceHistoryEnabled { result = .disabled }
                else if entry.recoveredSegments != nil, entry.audio != nil,
                        !replay.contains(where: { $0.kind == .call && $0.sessionID == entry.sessionID && $0.audio != nil }) {
                    result = .partialCallRetained
                }
                else if let retained = replay.first(where: { $0.kind == .call && $0.sessionID == entry.sessionID })?.callCoverage,
                        entry.callCoverage.map({ !Set($0).isSubset(of: Set(retained)) }) ?? true {
                    result = .partialCallRetained
                }
                else { result = publish(replay) }
            } else if settings.voiceHistoryEnabled {
                var proposed = archive.entries
                var entry = entry
                if !settings.voiceSaveAudio { entry.audio = nil; entry.wave = nil; entry.audioDuration = nil }
                // A verified silent full call needs no empty card. A prior partial card was
                // reconciled above. Commit still verifies the on-disk snapshot before cleanup.
                if entry.kind != .call || !entry.text.isEmpty || entry.audio != nil { proposed.append(entry) }
                result = publish(HistoryPolicy.capped(retained(proposed)).kept)
            } else {
                result = .disabled
            }

            DispatchQueue.main.async { completion(result) }
            if result == .saved, let recording, let id = entry.sessionID {
                attachAudio(recording, to: id)
            }
        }
    }

    private func attachAudio(_ recording: DictationAudio, to id: String) {
        let permission = recording.permission
        clipQueue.async { [self] in
            guard queue.sync(execute: { acceptsAudio(id: id, permission: permission) }),
                  let clip = VoiceClips.prepare(samples: recording.samples) else { return }
            queue.async { [self] in
                guard settings.dictationAudioPermission == permission, !archive.unavailable else { return }
                var entries = retained(archive.entries)
                guard let index = entries.firstIndex(where: { $0.kind == .dictation && $0.sessionID == id && $0.audio == nil }) else { return }
                entries[index].audio = id
                entries[index].wave = clip.wave
                entries[index].audioDuration = clip.duration
                let result = commit(entries, newClip: (id: id, write: { try VoiceClips.write(clip, id: id) }))
                if result != .saved { kbLog("voice history: dictation text saved without its audio attachment") }
            }
        }
    }

    private func acceptsAudio(id: String, permission: UInt64) -> Bool {
        guard !archive.unavailable, settings.dictationAudioPermission == permission else {
            return false
        }
        return archive.entries.contains { $0.kind == .dictation && $0.sessionID == id && $0.audio == nil }
    }

    private func retained(_ entries: [Entry], minutes: Int? = nil) -> [Entry] {
        let minutes = minutes ?? settings.voiceHistoryMinutes
        guard minutes > 0 else { return entries }
        let cutoff = now().addingTimeInterval(-Double(minutes) * 60)
        return entries.filter { !HistoryPolicy.isExpired($0, before: cutoff) }
    }

    private func commit(_ proposed: [Entry], newClip: (id: String, write: () throws -> Void)? = nil,
                        discoverLegacyAudio: Bool = false) -> VoiceHistorySaveResult {
        let changed = proposed != archive.entries
        let result = archive.commit(proposed, to: fileURL, key: writeKey, newClip: newClip,
                                    legacyOrphans: discoverLegacyAudio ? { try VoiceClips.legacyOrphans(excluding: $0, keys: self.readKeys) } : nil,
                                    write: { data, url in
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }, deleteClip: VoiceClips.removeUnreferenced)
        if changed && (result == .saved || result == .audioCleanupPending) { notifyChanged() }
        return result
    }

    func forgetAudio(completion: @escaping (VoiceHistorySaveResult) -> Void) {
        queue.async { [self] in
            let result = purgeRequestedAudio()
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func purgeRequestedAudio() -> VoiceHistorySaveResult {
        ensureLoaded()
        let result = commit(archive.entries.map {
            guard !$0.isClipboard else { return $0 }
            var entry = $0
            entry.audio = nil
            entry.wave = nil
            entry.audioDuration = nil
            entry.partialAudioSegments = nil
            return entry
        }, discoverLegacyAudio: true)
        if result == .saved { settings.voiceAudioPurgePending = false }
        return result
    }

    func countOlder(thanMinutes mins: Int) -> Int {
        queue.sync {
            ensureLoaded()
            return archive.entries.count - retained(archive.entries, minutes: mins).count
        }
    }

    func applyRetention(minutes: Int) -> VoiceHistorySaveResult {
        queue.sync {
            ensureLoaded()
            // The menu only filters expired items. A longer lifetime must apply
            // to survivors of the current policy, never revive hidden clips.
            let current = settings.voiceHistoryMinutes
            let limit = current <= 0 ? minutes : (minutes <= 0 ? current : min(current, minutes))
            return commit(retained(archive.entries, minutes: limit))
        }
    }

    func all() -> [Entry] {
        queue.sync {
            ensureLoaded()
            let visible = retained(archive.entries)
            if visible != archive.entries { _ = commit(visible) }
            return archive.unavailable ? [] : HistoryPolicy.visibleVoiceEntries(visible)
        }
    }

    func lastVisible() -> Entry? {
        queue.sync {
            ensureLoaded()
            guard settings.voiceHistoryEnabled, !archive.unavailable else { return nil }
            return HistoryPolicy.lastDictation(retained(archive.entries))
        }
    }

    var hasAnyDictation: Bool {
        queue.sync { ensureLoaded(); return HistoryPolicy.lastDictation(archive.entries) != nil }
    }

    func remove(date: Date, text: String) -> VoiceHistorySaveResult {
        queue.sync {
            ensureLoaded()
            return commit(archive.entries.filter { $0.isClipboard || $0.date != date || $0.text != text })
        }
    }

    func resetAfterForgottenPassword() -> VoiceHistorySaveResult {
        queue.sync {
            ensureLoaded()
            return commit([])
        }
    }

    func snapshotForClear() -> [Entry]? {
        queue.sync {
            ensureLoaded()
            return archive.unavailable ? nil : HistoryPolicy.visibleVoiceEntries(archive.entries)
        }
    }

    func clearConfirmed(_ snapshot: [Entry]) -> VoiceHistorySaveResult {
        queue.sync {
            ensureLoaded()
            guard let kept = HistoryPolicy.clearingVoice(in: archive.entries, confirmed: snapshot) else { return .changed }
            return commit(kept)
        }
    }

    static func reportFailure(_ result: VoiceHistorySaveResult) {
        guard result != .saved else { return }
        VoiceIndicator.shared.showToast(L10n.t(result.messageKey))
    }

    /// Открытое окно истории слушает это и перестраивается мгновенно (не ждёт поллинга).
    private func notifyChanged() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: .keyboopVoiceHistoryChanged, object: nil) }
    }

    enum ExportError: Error { case missingArchive, keyUnavailable, damagedArchive, invalidArchive }

    /// Read-only migration path. Do not initialize the singleton, resolve a new
    /// key, prune history, or run the orphan-audio cleanup.
    static func clipboardExport() throws -> ClipboardTransfer.Payload {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keyboop", isDirectory: true)
        let data: Data
        do { data = try Data(contentsOf: directory.appendingPathComponent("history.enc")) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { throw ExportError.missingArchive }
        catch { throw ExportError.damagedArchive }
        guard let box = try? AES.GCM.SealedBox(combined: data) else { throw ExportError.damagedArchive }
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = keychainBase
        query[kSecUseAuthenticationContext as String] = context
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        let keys = [keyLock.withLock { cachedKey },
                    (status == errSecSuccess ? item as? Data : nil).flatMap { $0.count == 32 ? SymmetricKey(data: $0) : nil },
                    (try? Data(contentsOf: directory.appendingPathComponent(".histkey"))).flatMap {
                        $0.count == 32 ? SymmetricKey(data: $0) : nil
                    }].compactMap { $0 }
        guard !keys.isEmpty else { throw ExportError.keyUnavailable }
        guard let clear = keys.lazy.compactMap({ try? AES.GCM.open(box, using: $0) }).first else {
            throw ExportError.damagedArchive
        }
        let entries: [ClipboardTransfer.Entry]
        do { entries = try ClipboardTransfer.exportEntries(from: clear) }
        catch { throw ExportError.invalidArchive }
        return .init(schemaVersion: 1, exportedAt: Date(), sourceApplication: "Keyboop",
                     sourceVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.5.4",
                     entries: entries)
    }

    // MARK: - Шифрование

    private static func existingKeys() -> [SymmetricKey] {
        let file = try? Data(contentsOf: supportDir().appendingPathComponent(".histkey"))
        let keychain = devBuild && file?.count == 32 ? nil : keychainRead()
        let candidates = devBuild ? [file, keychain] : [keychain, file]
        return candidates.compactMap { data in
            guard let data, data.count == 32 else { return nil }
            return SymmetricKey(data: data)
        }
    }

    // Read existing keys without rotating them. New archives use Keychain in production,
    // with the existing private file fallback. Development archives prefer the file.
    private static let keychainService = (Bundle.main.bundleIdentifier ?? "ru.keyboop.app") + ".voicehistory"
    private static let keychainAccount = "history-aes-key"
    private static let keyLock = NSLock()
    private static var cachedKey: SymmetricKey?
    private static let devBuild = (Bundle.main.bundleIdentifier ?? "").hasSuffix(".dev")

    private static func key() -> SymmetricKey? {
        keyLock.withLock { resolveStorageKey() }
    }

    private static func resolveStorageKey() -> SymmetricKey? {
        if let k = cachedKey { return k }
        let archive = supportDir().appendingPathComponent("history.enc")
        do {
            let blob = try Data(contentsOf: archive)
            guard let box = try? AES.GCM.SealedBox(combined: blob),
                  let k = existingKeys().first(where: { (try? AES.GCM.open(box, using: $0)) != nil })
            else { return nil }
            cachedKey = k
            return k
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            let k = resolveKey(); cachedKey = k; return k
        } catch { return nil }
    }

    /// Called only for a missing archive. Preserve any existing key, including the legacy file.
    private static func resolveKey() -> SymmetricKey? {
        if let existing = existingKeys().first { return existing }
        let keyURL = supportDir().appendingPathComponent(".histkey")
        let key = SymmetricKey(size: .bits256)
        let data = key.withUnsafeBytes { Data($0) }
        if !devBuild, keychainWrite(data) { return key }
        guard !FileManager.default.fileExists(atPath: keyURL.path) else { return nil }
        writeKeyFile(data, to: keyURL)
        guard (try? Data(contentsOf: keyURL)) == data else { return nil }
        return key
    }

    private static func writeKeyFile(_ data: Data, to url: URL) {
        try? data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private static func supportDir() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keyboop", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var keychainBase: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: keychainService,
         kSecAttrAccount as String: keychainAccount]
    }

    /// Разрешение на диалог ограничено этим запросом и не влияет на другие операции со Связкой.
    private static func keychainRead() -> Data? {
        let context = LAContext()
        context.interactionNotAllowed = true
        var q = keychainBase
        q[kSecUseAuthenticationContext as String] = context
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecInteractionNotAllowed {
            kbLog("voice history key: связка требует диалог (identity сменилась)")
            return nil
        }
        guard st == errSecSuccess, let d = out as? Data else { return nil }
        return d
    }

    @discardableResult
    private static func keychainWrite(_ data: Data) -> Bool {
        var add = keychainBase
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
