import Darwin
import CryptoKit
import Foundation

final class PredictionSync {
    static func syncDomains(bundleID: String?) -> (release: String, dev: String, sharing: String) {
        // hostWriters persists an identifier even when the user has never enabled sync.
        if let id = bundleID, id == "ru.keyboop.app.stage46" { return (id, id, id) }
        return ("ru.keyboop.app", "ru.keyboop.app.dev", "ru.keyboop.prediction-sync.local")
    }

    static let shared: PredictionSync = {
        let domains = syncDomains(bundleID: Bundle.main.bundleIdentifier)
        let ids = hostWriters(releaseDomain: domains.release, devDomain: domains.dev)
        return PredictionSync(defaults: .standard, history: .shared, writer: ids.current, priorWriters: ids.prior,
                              sharingDefaults: domains.sharing == domains.release ? nil : UserDefaults(suiteName: domains.sharing),
                              libraries: LibrarySyncStores(dictionary: .shared, snippets: .shared, profiles: .shared))
    }()
    static let changed = Notification.Name("KeyboopPredictionSyncChanged")
    static let importedSettings = Notification.Name("KeyboopPredictionSyncImportedSettings")
    private static let ledgerSuffix = ".preferences.json"
    private static let historySuffix = ".personal.json"
    private let defaults: UserDefaults
    private let sharingDefaults: UserDefaults
    private let history: PersonalPredictionStore
    private let libraries: LibrarySync
    private var snippetObserver: NSObjectProtocol?
    private let writer: UUID
    private let priorWriters: Set<UUID>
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

    init(defaults: UserDefaults, history: PersonalPredictionStore, writer: UUID, priorWriters: Set<UUID> = [],
         sharingDefaults: UserDefaults? = nil, libraries: @autoclosure @escaping () -> LibrarySyncStores? = nil) {
        self.defaults = defaults
        self.sharingDefaults = sharingDefaults ?? defaults
        self.history = history
        self.writer = writer
        self.priorWriters = priorWriters.subtracting([writer])
        self.libraries = LibrarySync(defaults: defaults, shared: sharingDefaults ?? defaults, writer: writer,
                                     stores: libraries)
        snippetObserver = NotificationCenter.default.addObserver(forName: .keyboopSnippetSharingRestricted, object: nil,
                                                                 queue: .main) { [weak self] note in
            guard let self, self.shares(.snippets), let store = note.object as? SnippetStore,
                  self.libraries.stores?.snippets === store else { return }
            self.libraries.requestRemoval(.snippets)
            self.syncNow()
        }
    }

    deinit { if let snippetObserver { NotificationCenter.default.removeObserver(snippetObserver) } }

    // Both app variants use one personal history on this Mac. Retain their old writer IDs so
    // a disconnected folder or a delayed cloud copy can still withdraw its duplicate later.
    static func hostWriters(releaseDomain: String = "ru.keyboop.app", devDomain: String = "ru.keyboop.app.dev")
        -> (current: UUID, prior: Set<UUID>) {
        let key = "predictionSyncWriter" as CFString
        let previousKey = "predictionSyncPriorWriters" as CFString
        let user = kCFPreferencesCurrentUser, host = kCFPreferencesCurrentHost
        let release = releaseDomain as CFString
        func oldID(_ domain: CFString) -> UUID? {
            (CFPreferencesCopyValue(key, domain, user, host) as? String).flatMap(UUID.init(uuidString:))
        }
        let stable = oldID(release)
        let dev = oldID(devDomain as CFString)
        let current = stable ?? dev ?? UUID()
        let previous = CFPreferencesCopyValue(previousKey, release, user, host) as? [String] ?? []
        var prior = Set(previous.compactMap(UUID.init(uuidString:)))
        if let dev { prior.insert(dev) }
        prior.remove(current)
        let retired = prior.map(\.uuidString).sorted()
        if stable != current || previous != retired {
            CFPreferencesSetValue(key, current.uuidString as CFString, release, user, host)
            CFPreferencesSetValue(previousKey, retired as CFArray, release, user, host)
            CFPreferencesSynchronize(release, user, host)
        }
        return (current, prior)
    }

    private func withdrawPersonal(in folder: PredictionSyncFolder, writers: Set<UUID>, allowed: () -> Bool) throws {
        for id in writers { try folder.withdraw(Self.historySuffix, writer: id, allowed: allowed) }
    }

    var enabled: Bool { defaults.bool(forKey: "predictionSyncEnabled") }
    var folderPath: String? { defaults.string(forKey: "predictionSyncFolderPath") }
    var libraryReady: Bool { libraries.ready }
    var needsReselection: Bool { libraries.needsReselection }
    var libraryConflicts: Set<LibraryCategory> { libraries.conflicts }
    var waitingForSnippetEditor: Bool { enabled && libraries.waitingForSnippetEditor }
    var libraryWithdrawalPending: Bool { !libraries.pending.isEmpty }
    func shares(_ category: LibraryCategory) -> Bool { libraries.shares(category) }
    func setShares(_ category: LibraryCategory, _ value: Bool) {
        guard !value || (enabled && libraryReady) else { return }
        libraries.setShares(category, value)
        start()
    }
    // Consent follows the local history and destination across builds. A later launch of the
    // other variant must not republish a snapshot that the user just withdrew.
    private var consentKey: String? {
        guard let folderPath else { return nil }
        let root = URL(fileURLWithPath: folderPath, isDirectory: true).standardizedFileURL
        let directory = root.lastPathComponent == "Keyboop Sync" ? root : root.appendingPathComponent("Keyboop Sync")
        return "predictionSyncConsent." + PredictionSyncLedger.key(directory.path)
    }
    var sharesPersonal: Bool {
        if let consentKey, let shared = sharingDefaults.object(forKey: consentKey) as? Bool { return shared }
        return defaults.bool(forKey: "predictionSyncPersonal")
    }
    private var personalAllowed: Bool { sharesPersonal && defaults.bool(forKey: "personalPredictionEnabled") }
    private var pendingWithdrawals: [Data] {
        get {
            let key = "predictionSyncPendingWithdrawals"
            let existing = sharingDefaults.array(forKey: key) as? [Data] ?? []
            guard sharingDefaults !== defaults, let old = defaults.array(forKey: key) as? [Data] else { return existing }
            let merged = existing + old.filter { !existing.contains($0) }
            sharingDefaults.set(merged, forKey: key)
            defaults.removeObject(forKey: key)
            return merged
        }
        set { sharingDefaults.set(newValue, forKey: "predictionSyncPendingWithdrawals") }
    }

    private func requestWithdrawal() {
        guard let bookmark = defaults.data(forKey: "predictionSyncFolder"),
              !pendingWithdrawals.contains(bookmark) else { return }
        pendingWithdrawals.append(bookmark)
    }

    func choose(_ url: URL) throws {
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        if folderPath != url.path || needsReselection {
            libraries.forgetDestination()
            requestWithdrawal()
            if let consentKey { sharingDefaults.set(false, forKey: consentKey) }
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
        if let consentKey { sharingDefaults.set(value, forKey: consentKey) }
        defaults.set(value, forKey: "predictionSyncPersonal")
        start()
    }

    func start() {
        if let consentKey, sharingDefaults.object(forKey: consentKey) == nil,
           defaults.bool(forKey: "predictionSyncPersonal") {
            sharingDefaults.set(true, forKey: consentKey)
        }
        lock.withLock { generation += 1 }
        timer?.invalidate()
        timer = nil
        importedDigest = nil
        history.clearPeerHistory()
        lastSuccess = nil
        status = enabled ? "sync.waiting" : "sync.off"
        notify()
        syncNow()
    }

    func syncNow() {
        if sharesPersonal && !personalAllowed { requestWithdrawal() }
        let withdrawals = pendingWithdrawals
        let removals = libraries.pending
        let bookmark = enabled && !needsReselection ? defaults.data(forKey: "predictionSyncFolder") : nil
        guard bookmark != nil || !withdrawals.isEmpty || !removals.isEmpty else { return }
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
        else { importedDigest = nil; history.clearPeerHistory() }
        worker.async {
            // Each old folder retries independently, even when preference sync is paused.
            for ticket in removals {
                guard self.active(token) else { break }
                do {
                    var stale = false
                    let root = try Self.resolve(ticket.root, stale: &stale)
                    let folder = try PredictionSyncFolder(root: root, writer: ticket.writer, createIfNeeded: false)
                    guard folder.identity == ticket.identity else { continue }
                    try folder.withdraw(ticket.category.suffix) { self.active(token) }
                    DispatchQueue.main.sync {
                        if self.active(token) { self.libraries.pending.removeAll { $0 == ticket } }
                    }
                } catch { continue }
            }
            for withdrawal in withdrawals {
                guard self.active(token) else { break }
                do {
                    var stale = false
                    let root = try Self.resolve(withdrawal, stale: &stale)
                    let folder = try PredictionSyncFolder(root: root, writer: self.writer)
                    try self.withdrawPersonal(in: folder, writers: self.priorWriters.union([self.writer])) { self.active(token) }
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
                let selected = DispatchQueue.main.sync {
                    guard self.active(token) else { return false }
                    guard self.libraries.bind(folder) else {
                        self.libraries.forgetDestination(replaced: true)
                        if let key = self.consentKey { self.sharingDefaults.set(false, forKey: key) }
                        self.defaults.set(false, forKey: "predictionSyncPersonal")
                        self.history.clearPeerHistory()
                        return false
                    }
                    return true
                }
                guard selected else { throw CocoaError(.fileReadUnknown) }
                var success = true
                for category in LibraryCategory.allCases {
                    guard self.active(token) else { break }
                    do {
                        if self.libraries.isWithdrawn(category, in: folder) {
                            try folder.withdraw(category.suffix) {
                                self.active(token) && self.libraries.isWithdrawn(category, in: folder)
                            }
                        } else {
                            try self.libraries.exchange(category, in: folder, active: { self.active(token) },
                                retry: { self.rerun = true },
                                imported: { NotificationCenter.default.post(name: Self.importedSettings, object: self) })
                        }
                    } catch { success = false }
                }
                if !personal && !withdrawals.contains(bookmark) {
                    do {
                        try self.withdrawPersonal(in: folder, writers: self.priorWriters.union([self.writer])) {
                            self.active(token) && !self.personalAllowed
                        }
                    }
                    catch {
                        DispatchQueue.main.sync {
                            if self.active(token) && !self.personalAllowed { self.requestWithdrawal() }
                        }
                    }
                }
                try self.exchangePreferences(folder, token: token)
                if personal && self.active(token), try self.exchangePersonal(folder, token: token) {
                    try self.withdrawPersonal(in: folder, writers: self.priorWriters) {
                        self.active(token) && self.personalAllowed
                    }
                }
                self.finish(token, success: success, root: root, stale: stale)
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
        var remaining = 64_000_000
        for url in urls {
            guard active(token) else { return }
            let data = try folder.read(url, limit: min(remaining, 32_000_000))
            remaining -= data.count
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

    private func exchangePersonal(_ folder: PredictionSyncFolder, token: Int) throws -> Bool {
        let own = folder.own(Self.historySuffix)
        let allowed = { self.active(token) && self.personalAllowed }
        guard allowed() else { return false }
        let urls = try folder.files(suffix: Self.historySuffix, excluding: priorWriters)
        let files = try stamps(urls)
        let now = ProcessInfo.processInfo.systemUptime
        if let local = history.versionedLocalSnapshot(), let cache = lastPersonal, cache.generation == token,
           cache.version == local.version, files == cache.files, now - cache.checked < 300,
           DispatchQueue.main.sync(execute: { importedDigest != nil && importedSession == history.session }) {
            return true
        }
        var source: Data?
        var snapshots: [Data] = []
        var digest = SHA256()
        var remaining = 64_000_000
        for url in urls {
            guard allowed() else { return false }
            let data = try folder.read(url, limit: min(remaining, 16_000_000))
            remaining -= data.count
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
            let update = history.preparePeerHistory(peers)
            let committed = DispatchQueue.main.sync {
                guard allowed() else { return false }
                guard history.installPeerHistory(update) else {
                    // A local edit won the race. Take a fresh snapshot on the next pass.
                    if history.session != nil { rerun = true }
                    return false
                }
                importedSession = history.session
                importedDigest = fingerprint
                return true
            }
            guard committed else { return false }
        }
        // Peer reads and merges can take longer than a local edit. Export a
        // fresh local-only snapshot, and never republish another Mac's examples.
        if let local = history.versionedLocalSnapshot() {
            let canPublish = {
                guard allowed(), let latest = self.history.versionedLocalSnapshot() else { return false }
                return latest.session == local.session && latest.version == local.version
            }
            defer {
                if !canPublish(), allowed(), history.session != nil {
                    DispatchQueue.main.sync { if active(token) { rerun = true } }
                }
            }
            guard canPublish() else { return false }
            if let cache = lastPersonal, cache.generation == token, cache.version == local.version,
               let source, Data(SHA256.hash(data: source)) == cache.publishedDigest {
                lastPersonal = (token, local.version, files, now, cache.publishedDigest)
                return true
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(local.history)
            guard data.count <= 16_000_000 else { throw CocoaError(.fileWriteOutOfSpace) }
            if data != source { try folder.write(data, to: own, allowed: canPublish) }
            guard canPublish() else { return false }
            lastPersonal = (token, local.version, files, now, Data(SHA256.hash(data: data)))
            return true
        }
        return false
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
                if !self.pendingWithdrawals.isEmpty || self.libraryWithdrawalPending { self.status = "sync.withdrawalPending" }
                else if self.needsReselection { self.status = "sync.retry" }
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
