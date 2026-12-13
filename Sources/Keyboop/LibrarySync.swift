import Foundation

/// Optional libraries use separate per-writer files. Old builds continue to
/// exchange the existing glossary and learning files, with no implicit opt-in.
final class LibrarySync {
    struct Withdrawal: Codable, Equatable {
        let root: Data
        let identity: String
        let category: LibraryCategory
        let writer: UUID
    }

    private let defaults: UserDefaults
    private let shared: UserDefaults
    private let writer: UUID
    private let makeStores: () -> LibrarySyncStores?
    private(set) lazy var stores = makeStores()
    private(set) var conflicts = Set<LibraryCategory>()
    private(set) var waitingForSnippetEditor = false

    init(defaults: UserDefaults, shared: UserDefaults, writer: UUID, stores: @escaping () -> LibrarySyncStores?) {
        self.defaults = defaults
        self.shared = shared
        self.writer = writer
        makeStores = stores
    }

    private var destination: String? {
        get { defaults.string(forKey: "librarySyncDestination") }
        set { defaults.set(newValue, forKey: "librarySyncDestination") }
    }
    var needsReselection: Bool { defaults.bool(forKey: "librarySyncNeedsReselection") }
    var ready: Bool { destination != nil && !needsReselection }

    // A revocation in the other build invalidates this build's old opt-in. A
    // later opt-in there must not publish this build's different preferences.
    private func consent(_ category: LibraryCategory, _ identity: String) -> String {
        "librarySyncConsent." + writer.uuidString + "." + identity + "." + category.rawValue
    }

    func shares(_ category: LibraryCategory) -> Bool {
        guard let identity = destination, !needsReselection else { return false }
        let key = consent(category, identity)
        guard let token = defaults.string(forKey: key), UUID(uuidString: token) != nil else { return false }
        return shared.string(forKey: key) == token
    }

    func setShares(_ category: LibraryCategory, _ value: Bool) {
        guard let identity = destination, shares(category) != value else { return }
        let key = consent(category, identity)
        if value {
            let token = UUID().uuidString
            defaults.set(token, forKey: key)
            shared.set(token, forKey: key)
        } else {
            requestRemoval(category)
            if category == .snippets { waitingForSnippetEditor = false }
            shared.set("withdrawn", forKey: key)
            if shared !== defaults { defaults.removeObject(forKey: key) }
            conflicts.remove(category)
        }
    }

    func forgetDestination(replaced: Bool = false) {
        for category in LibraryCategory.allCases { setShares(category, false) }
        destination = nil
        conflicts.removeAll()
        defaults.set(replaced, forKey: "librarySyncNeedsReselection")
    }

    func bind(_ folder: PredictionSyncFolder) -> Bool {
        guard !needsReselection else { return false }
        if let destination { return destination == folder.identity }
        destination = folder.identity
        return true
    }

    private let removalKey = "librarySyncPendingRemovals"
    var pending: [Withdrawal] {
        get {
            guard let data = shared.data(forKey: removalKey) else { return [] }
            return (try? JSONDecoder().decode([Withdrawal].self, from: data)) ?? []
        }
        set { if let data = try? JSONEncoder().encode(newValue) { shared.set(data, forKey: removalKey) } }
    }

    func requestRemoval(_ category: LibraryCategory) {
        guard let root = defaults.data(forKey: "predictionSyncFolder"), let identity = destination else { return }
        let ticket = Withdrawal(root: root, identity: identity, category: category, writer: writer)
        if !pending.contains(ticket) { pending.append(ticket) }
    }

    func isWithdrawn(_ category: LibraryCategory, in folder: PredictionSyncFolder) -> Bool {
        shared.string(forKey: consent(category, folder.identity)) == "withdrawn"
    }

    // The serial sync queue owns file IO and merging. Only the local source
    // snapshot and compare-and-install run on the main thread with the editors.
    func exchange(_ category: LibraryCategory, in folder: PredictionSyncFolder, active: () -> Bool,
                  retry: () -> Void, imported: () -> Void) throws {
        typealias Ledger = LibrarySyncLedger
        func allowed() -> Bool { active() && destination == folder.identity && shares(category) }
        guard allowed() else { return }
        let checkpointKey = "librarySyncV1." + writer.uuidString + "." + folder.identity + "." + category.rawValue
        let previous: Ledger.Checkpoint
        if defaults.object(forKey: checkpointKey) == nil { previous = Ledger.Checkpoint() }
        else {
            guard let data = defaults.data(forKey: checkpointKey) else { throw CocoaError(.fileReadCorruptFile) }
            previous = try JSONDecoder().decode(Ledger.Checkpoint.self, from: data)
            try previous.validate(category, writer: writer)
        }
        let (stores, source) = try DispatchQueue.main.sync { () -> (LibrarySyncStores, LibrarySyncStores.Snapshot) in
            guard allowed(), let stores = self.stores else { throw CocoaError(.fileReadUnknown) }
            return (stores, try stores.snapshot(category, defaults: defaults))
        }
        let local = source.checked()

        // A malformed or unavailable peer must never hold a previously public
        // snippet online after its owner marks it private.
        if previous.marks.contains(where: { key, mark in
            mark.authored && mark.checksum != nil && local.values[key] == nil
        }) {
            try folder.withdraw(category.suffix, allowed: allowed)
        }

        let urls = try folder.files(suffix: category.suffix)
        guard urls.count <= Ledger.maxWriters else { throw CocoaError(.fileReadTooLarge) }
        var remaining = 4 * Ledger.fileLimit
        var own: Ledger?
        var peers = [Ledger]()
        for url in urls {
            guard allowed() else { return }
            let data = try folder.read(url, limit: min(remaining, Ledger.fileLimit))
            remaining -= data.count
            let file = try Ledger.decode(data, category: category, filename: url.lastPathComponent)
            if file.writer == writer { own = file }
            else { peers.append(file) }
        }
        let merge = try Ledger.reconcile(category, previous: previous, local: local, peers: peers, writer: writer)
        let checkpoint = try JSONEncoder().encode(merge.checkpoint)
        let publish = !merge.publication.records.isEmpty && own != merge.publication
        let data = publish ? try merge.publication.encoded() : nil
        guard allowed(), folder.isCurrent else { throw CocoaError(.fileReadUnknown) }
        let committed = try DispatchQueue.main.sync { () -> LibrarySyncStores.Snapshot? in
            guard allowed() else { return nil }
            guard try stores.snapshot(category, defaults: defaults) == source else { retry(); return nil }
            if category == .snippets {
                waitingForSnippetEditor = stores.snippets.hasSnippetDraft
                // Wait for the next regular sync. Immediate retries would spin
                // for as long as a draft is open.
                guard !waitingForSnippetEditor else { return nil }
            }
            try stores.install(merge.values, in: category, expected: local, defaults: defaults)
            if previous != merge.checkpoint { defaults.set(checkpoint, forKey: checkpointKey) }
            if merge.conflict { conflicts.insert(category) } else { conflicts.remove(category) }
            if category == .settings, local.values != merge.values { imported() }
            return try local.values == merge.values ? source : stores.snapshot(category, defaults: defaults)
        }
        guard let committed, allowed() else { return }
        if let data {
            guard local.values == merge.values || committed.checked().values == merge.values else {
                DispatchQueue.main.sync { retry() }
                return
            }
            try folder.write(data, to: folder.own(category.suffix)) {
                guard allowed() else { return false }
                return DispatchQueue.main.sync {
                    guard allowed() else { return false }
                    guard (try? stores.snapshot(category, defaults: defaults)) == committed else {
                        retry()
                        return false
                    }
                    return true
                }
            }
        } else if own != nil && merge.publication.records.isEmpty {
            try folder.withdraw(category.suffix, allowed: allowed)
        }
    }
}
