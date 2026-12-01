import Darwin
import CryptoKit
import Foundation

final class PredictionSync {
    static let shared = PredictionSync(defaults: .standard, history: .shared, writer: hostWriter())
    static let changed = Notification.Name("KeyboopPredictionSyncChanged")
    static let importedSettings = Notification.Name("KeyboopPredictionSyncImportedSettings")
    private static let ledgerSuffix = ".preferences.json"
    private static let historySuffix = ".personal.json"
    private let defaults: UserDefaults
    private let history: PersonalPredictionStore
    private let writer: UUID
    private let worker = DispatchQueue(label: "ru.keyboop.prediction-sync", qos: .utility)
    private let lock = NSLock()
    private var generation = 0
    private var timer: Timer?
    private var running = false
    private var rerun = false
    private var importedDigest: Data?
    private var importedSession: UInt64?
    private struct Preferences: Equatable {
        var glossary: String
        var options: [String: Bool]
    }
    // Only the sync worker accesses these snapshots. Reconcile periodically even on
    // file providers which preserve local metadata across content changes.
    private struct Stamp: Equatable {
        let inode: ino_t
        let device: dev_t
        let size: off_t
        let modification: Int
        let modificationNanos: Int
        let change: Int
        let changeNanos: Int
    }
    private func stamps(_ urls: [URL]) throws -> [String: Stamp] {
        var result: [String: Stamp] = [:]
        for url in urls {
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else {
                throw CocoaError(.fileReadUnknown)
            }
            result[url.lastPathComponent] = Stamp(inode: info.st_ino, device: info.st_dev, size: info.st_size,
                modification: info.st_mtimespec.tv_sec, modificationNanos: info.st_mtimespec.tv_nsec,
                change: info.st_ctimespec.tv_sec, changeNanos: info.st_ctimespec.tv_nsec)
        }
        return result
    }
    private var lastPreferences: (generation: Int, local: Preferences, files: [String: Stamp], checked: TimeInterval)?
    private var lastPersonal: (generation: Int, version: UInt64, files: [String: Stamp], checked: TimeInterval, publishedDigest: Data)?
    private(set) var status = "sync.off"
    private(set) var lastSuccess: Date?

    init(defaults: UserDefaults, history: PersonalPredictionStore, writer: UUID) {
        self.defaults = defaults
        self.history = history
        self.writer = writer
    }

    // ByHost preferences keep restored copies of the same account from sharing a writer ID.
    private static func hostWriter() -> UUID {
        let key = "predictionSyncWriter" as CFString
        let domain = (Bundle.main.bundleIdentifier ?? "ru.keyboop.app") as CFString
        if let value = CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) as? String,
           let id = UUID(uuidString: value) { return id }
        let id = UUID()
        CFPreferencesSetValue(key, id.uuidString as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        return id
    }

    var enabled: Bool { defaults.bool(forKey: "predictionSyncEnabled") }
    var folderPath: String? { defaults.string(forKey: "predictionSyncFolderPath") }
    var sharesPersonal: Bool { defaults.bool(forKey: "predictionSyncPersonal") }
    private var personalAllowed: Bool { sharesPersonal && defaults.bool(forKey: "personalPredictionEnabled") }
    private var pendingWithdrawals: [Data] {
        get { defaults.array(forKey: "predictionSyncPendingWithdrawals") as? [Data] ?? [] }
        set { defaults.set(newValue, forKey: "predictionSyncPendingWithdrawals") }
    }

    private func requestWithdrawal() {
        guard let bookmark = defaults.data(forKey: "predictionSyncFolder"),
              !pendingWithdrawals.contains(bookmark) else { return }
        pendingWithdrawals.append(bookmark)
    }

    func choose(_ url: URL) throws {
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        if folderPath != url.path {
            requestWithdrawal()
            defaults.removeObject(forKey: "predictionSyncCheckpoint")
            defaults.set(false, forKey: "predictionSyncPersonal")
        }
        defaults.set(bookmark, forKey: "predictionSyncFolder")
        defaults.set(url.path, forKey: "predictionSyncFolderPath")
        setEnabled(true)
    }

    func setEnabled(_ value: Bool) {
        defaults.set(value, forKey: "predictionSyncEnabled")
        start()
    }

    func setSharesPersonal(_ value: Bool) {
        if !value { requestWithdrawal() }
        defaults.set(value, forKey: "predictionSyncPersonal")
        start()
    }

    func start() {
        lock.withLock { generation += 1 }
        timer?.invalidate()
        timer = nil
        importedDigest = nil
        history.setPeerHistory(nil)
        lastSuccess = nil
        status = enabled ? "sync.waiting" : "sync.off"
        notify()
        syncNow()
    }

    func syncNow() {
        if sharesPersonal && !personalAllowed { requestWithdrawal() }
        let withdrawals = pendingWithdrawals
        let bookmark = enabled ? defaults.data(forKey: "predictionSyncFolder") : nil
        guard bookmark != nil || !withdrawals.isEmpty else { return }
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.syncNow() }
            timer?.tolerance = 2
        }
        guard !running else { rerun = true; return }
        running = true
        status = "sync.working"
        notify()
        let token = lock.withLock { generation }
        let personal = personalAllowed
        if personal && enabled { history.setEnabled(true) }
        else { importedDigest = nil; history.setPeerHistory(nil) }
        worker.async {
            // Each old folder retries independently, even when preference sync is paused.
            for withdrawal in withdrawals {
                guard self.active(token) else { break }
                do {
                    var stale = false
                    let root = try Self.resolve(withdrawal, stale: &stale)
                    let folder = try PredictionSyncFolder(root: root, writer: self.writer)
                    try folder.withdraw(Self.historySuffix) { self.active(token) }
                    DispatchQueue.main.sync {
                        if self.active(token) { self.pendingWithdrawals.removeAll { $0 == withdrawal } }
                    }
                } catch { continue }
            }
            guard let bookmark, self.active(token) else {
                self.finish(token, success: true, root: nil, stale: false)
                return
            }
            do {
                var stale = false
                let root = try Self.resolve(bookmark, stale: &stale)
                let folder = try PredictionSyncFolder(root: root, writer: self.writer)
                if !personal && !withdrawals.contains(bookmark) {
                    do { try folder.withdraw(Self.historySuffix) { self.active(token) && !self.personalAllowed } }
                    catch {
                        DispatchQueue.main.sync {
                            if self.active(token) && !self.personalAllowed { self.requestWithdrawal() }
                        }
                    }
                }
                try self.exchangePreferences(folder, token: token)
                if personal && self.active(token) { try self.exchangePersonal(folder, token: token) }
                self.finish(token, success: true, root: root, stale: stale)
            } catch { self.finish(token, success: false, root: nil, stale: false) }
        }
    }

    private func active(_ token: Int) -> Bool { lock.withLock { generation == token } }

    private static func resolve(_ bookmark: Data, stale: inout Bool) throws -> URL {
        try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &stale)
    }

    private func preferences() -> Preferences {
        Preferences(glossary: defaults.string(forKey: "predictionGlossary") ?? "",
                    options: Dictionary(uniqueKeysWithValues: PredictionSyncLedger.optionKeys.map { ($0, defaults.bool(forKey: $0)) }))
    }

    private func exchangePreferences(_ folder: PredictionSyncFolder, token: Int) throws {
        let own = folder.own(Self.ledgerSuffix)
        let urls = try folder.files(suffix: Self.ledgerSuffix)
        let local = DispatchQueue.main.sync { preferences() }
        let cache = lastPreferences
        let files = try stamps(urls)
        let now = ProcessInfo.processInfo.systemUptime
        if let cache, cache.generation == token, cache.local == local,
           cache.files == files, now - cache.checked < 300 { return }

        var peers: [PredictionSyncLedger] = []
        var published: PredictionSyncLedger?
        for url in urls {
            guard active(token) else { return }
            let data = try folder.read(url, limit: 32_000_000)
            let peer = try JSONDecoder().decode(PredictionSyncLedger.self, from: data)
            try peer.validate()
            peers.append(peer)
            if url.lastPathComponent == own.lastPathComponent { published = peer }
        }
        let previous = try defaults.data(forKey: "predictionSyncCheckpoint").map {
            try JSONDecoder().decode(PredictionSyncLedger.self, from: $0)
        }
        try previous?.validate()
        let words = PredictionSyncLedger.terms(local.glossary)
        let ledger = PredictionSyncLedger.reconcile(previous: previous, peers: peers, glossary: words,
                                                    preferences: local.options, writer: writer)
        let merged = ledger.activeWords
        let updated = Preferences(glossary: words == merged ? local.glossary : merged.values.sorted().joined(separator: "\n"),
                                  options: Dictionary(uniqueKeysWithValues: PredictionSyncLedger.optionKeys.map { ($0, ledger.options[$0]?.value ?? false) }))
        let checkpointChanged = previous != ledger
        let needsPublication = published != ledger
        let data = checkpointChanged || needsPublication ? try JSONEncoder().encode(ledger) : nil
        if let data, data.count > 32_000_000 { throw CocoaError(.fileWriteOutOfSpace) }

        // A user can edit the glossary while a large ledger is being validated or reconciled.
        // Apply only to the local revision we examined. Retry promptly against any newer edits.
        let committed = DispatchQueue.main.sync {
            guard active(token) else { return false }
            guard preferences() == local else { rerun = true; return false }
            if updated.glossary != local.glossary { defaults.set(updated.glossary, forKey: "predictionGlossary") }
            for (key, value) in updated.options where local.options[key] != value { defaults.set(value, forKey: key) }
            if checkpointChanged, let data { defaults.set(data, forKey: "predictionSyncCheckpoint") }
            if local != updated { NotificationCenter.default.post(name: Self.importedSettings, object: self) }
            return true
        }
        guard committed else { return }
        if needsPublication, let data {
            try folder.write(data, to: own) { self.active(token) }
        }
        lastPreferences = (token, updated, files, now)
    }

    private func exchangePersonal(_ folder: PredictionSyncFolder, token: Int) throws {
        let own = folder.own(Self.historySuffix)
        let allowed = { self.active(token) && self.personalAllowed }
        guard allowed() else { return }
        let urls = try folder.files(suffix: Self.historySuffix)
        let files = try stamps(urls)
        let now = ProcessInfo.processInfo.systemUptime
        let local = history.versionedLocalSnapshot()
        if let local, let cache = lastPersonal, cache.generation == token,
           cache.version == local.version, files == cache.files, now - cache.checked < 300,
           DispatchQueue.main.sync(execute: { importedDigest != nil && importedSession == history.session }) {
            return
        }
        var source: Data?
        var snapshots: [Data] = []
        var digest = SHA256()
        for url in urls {
            guard allowed() else { return }
            let data = try folder.read(url, limit: 16_000_000)
            if url.lastPathComponent == own.lastPathComponent { source = data }
            else {
                digest.update(data: Data(SHA256.hash(data: data)))
                snapshots.append(data)
            }
        }
        let fingerprint = Data(digest.finalize())
        let needsMerge = DispatchQueue.main.sync { importedDigest != fingerprint || importedSession != history.session }
        if needsMerge {
            let histories = try snapshots.map { data in
                let value = try JSONDecoder().decode(PersonalPredictionHistory.self, from: data)
                guard value.isValid else { throw CocoaError(.fileReadCorruptFile) }
                return value
            }
            let peers = histories.isEmpty ? nil : PersonalPredictionHistory.combined(histories)
            DispatchQueue.main.sync {
                if allowed() {
                    history.setPeerHistory(peers)
                    importedSession = history.session
                    importedDigest = fingerprint
                }
            }
        }
        // Never republish words learned on another Mac.
        if allowed(), let local {
            if let cache = lastPersonal, cache.generation == token, cache.version == local.version,
               let source, Data(SHA256.hash(data: source)) == cache.publishedDigest {
                lastPersonal = (token, local.version, files, now, cache.publishedDigest)
                return
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(local.history)
            guard data.count <= 16_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
            if data != source { try folder.write(data, to: own, allowed: allowed) }
            lastPersonal = (token, local.version, files, now, Data(SHA256.hash(data: data)))
        }
    }

    private func finish(_ token: Int, success: Bool, root: URL?, stale: Bool) {
        DispatchQueue.main.async {
            self.running = false
            if self.active(token) {
                if success, let root {
                    self.lastSuccess = Date()
                    if stale, let data = try? root.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil) {
                        self.defaults.set(data, forKey: "predictionSyncFolder")
                        self.defaults.set(root.path, forKey: "predictionSyncFolderPath")
                    }
                }
                if !self.pendingWithdrawals.isEmpty { self.status = "sync.withdrawalPending" }
                else if !self.enabled {
                    self.timer?.invalidate()
                    self.timer = nil
                    self.status = "sync.off"
                } else { self.status = success ? "sync.done" : "sync.retry" }
                self.notify()
            }
            if self.rerun { self.rerun = false; self.syncNow() }
        }
    }

    private func notify() { NotificationCenter.default.post(name: Self.changed, object: self) }
}
