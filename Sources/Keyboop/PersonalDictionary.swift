import Foundation
import Darwin

struct PersonalTerm: Codable, Identifiable, Equatable {
    var id = UUID()
    var heard = ""
    var spelling: String
    var dictation = true
    var suggestions = true
    var protection = true
    var bundleID = ""
    var project = ""

    // Local validation and merge conflict detection share the same scoped
    // uniqueness rules for spelling and spoken forms.
    struct Lookup: Hashable {
        let app: String, project: String, text: String
        let spoken: Bool
    }

    var lookups: [Lookup] {
        var result = [Lookup(app: bundleID, project: project, text: spelling.lowercased(), spoken: false)]
        if dictation {
            for word in Set([spelling.lowercased(), heard.lowercased()]) where !word.isEmpty {
                result.append(Lookup(app: bundleID, project: project, text: word, spoken: true))
            }
        }
        return result
    }

    fileprivate var specificity: Int {
        (bundleID.isEmpty ? 0 : 1) + (project.isEmpty ? 0 : 2)
    }

    fileprivate static func clean(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func normalized() throws -> Self {
        let fields = [heard, spelling, bundleID, project]
        guard dictation || suggestions || protection,
              fields.allSatisfy({ $0.count <= 128 && $0.rangeOfCharacter(from: .controlCharacters) == nil
                  && !$0.contains(where: \.isNewline) }),
              spelling.contains(where: { $0.isLetter || $0.isNumber }) else {
            throw PersonalDictionary.Failure.invalidTerm
        }
        var result = self
        result.heard = Self.clean(heard)
        result.spelling = Self.clean(spelling)
        result.bundleID = Self.clean(bundleID)
        result.project = Self.clean(project)
        return result
    }
}

// Tokens retain their original ranges. Never use indices from the case-folded string
// to slice the source, or feed a replacement back into the matcher.
private struct TermMatcher {
    private struct Node {
        var children = [String: Int]()
        var replacement: String?
    }
    private var nodes = [Node()]

    private static func tokenEnd(_ text: String, at start: String.Index) -> String.Index {
        func isWord(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" }
        var end = text.index(after: start)
        if isWord(text[start]) {
            while end < text.endIndex && isWord(text[end]) { text.formIndex(after: &end) }
        } else if text[start].isWhitespace && !text[start].isNewline {
            while end < text.endIndex && text[end].isWhitespace && !text[end].isNewline { text.formIndex(after: &end) }
        }
        return end
    }

    private static func key(_ token: Substring) -> String {
        if let first = token.first, first.isWhitespace && !first.isNewline { return " " }
        return token.lowercased()
    }

    mutating func add(_ pattern: String, replacement: String) {
        var i = pattern.startIndex
        var node = 0
        while i < pattern.endIndex {
            let end = Self.tokenEnd(pattern, at: i)
            let key = Self.key(pattern[i..<end])
            if let next = nodes[node].children[key] {
                node = next
            } else {
                let next = nodes.count
                nodes[node].children[key] = next
                nodes.append(Node())
                node = next
            }
            i = end
        }
        nodes[node].replacement = replacement
    }

    func matches(in text: String, firstOnly: Bool = false) -> [(Range<String.Index>, String)] {
        guard nodes.count > 1 else { return [] }
        var matches = [(Range<String.Index>, String)]()
        var start = text.startIndex
        while start < text.endIndex {
            let firstEnd = Self.tokenEnd(text, at: start)
            var next = firstEnd
            var i = start
            var node = 0
            var best: String?
            while i < text.endIndex && !nodes[node].children.isEmpty {
                let end = i == start ? firstEnd : Self.tokenEnd(text, at: i)
                guard let child = nodes[node].children[Self.key(text[i..<end])] else { break }
                node = child
                if let value = nodes[node].replacement { best = value; next = end }
                i = end
            }
            if let best {
                matches.append((start..<next, best))
                if firstOnly { break }
            }
            start = next
        }
        return matches
    }

    func transform(_ text: String, replaceMatches: Bool = false,
                   unmatched: (String, _ atEnd: Bool) -> String) -> String {
        let hits = matches(in: text)
        guard !hits.isEmpty else { return unmatched(text, true) }
        var result = ""
        var start = text.startIndex
        for (range, replacement) in hits {
            if start < range.lowerBound { result += unmatched(String(text[start..<range.lowerBound]), false) }
            result += replaceMatches ? replacement : String(text[range])
            start = range.upperBound
        }
        if start < text.endIndex { result += unmatched(String(text[start...]), true) }
        return result
    }
}

/// Immutable once built. Layout checks on the input path only query in-memory indexes.
struct PersonalVocabulary {
    static let empty = PersonalVocabulary(terms: [])
    private var voice = TermMatcher()
    private var protected = TermMatcher()
    private var punctuated = TermMatcher()
    private var keepers = Set<String>()
    private var words = Set<String>()
    private var sortedWords = [String]()
    private typealias Completion = (key: String, spelling: String)
    private var completions = Array(repeating: [Completion](), count: 4)

    fileprivate init(terms: [PersonalTerm]) {
        for term in terms {
            if term.dictation {
                if !term.heard.isEmpty { voice.add(term.heard, replacement: term.spelling) }
                voice.add(term.spelling, replacement: term.spelling)
            }
            if term.suggestions {
                completions[term.specificity].append((term.spelling.lowercased(), term.spelling))
            }
            if term.protection {
                protected.add(term.spelling, replacement: term.spelling)
                words.insert(term.spelling.lowercased())
            }
            if term.protection || term.dictation {
                if term.spelling.contains(where: { ".—–".contains($0) }) {
                    punctuated.add(term.spelling, replacement: term.spelling)
                }
                for token in term.spelling.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                    keepers.insert(String(token))
                    if term.protection { words.insert(token.lowercased()) }
                }
            }
        }
        sortedWords = words.sorted()
        for i in completions.indices { completions[i].sort { $0.key < $1.key } }
    }

    private func firstPrefix<T>(_ prefix: String, in list: [T], key: (T) -> String) -> T? {
        var lo = 0
        var hi = list.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if key(list[mid]) < prefix { lo = mid + 1 } else { hi = mid }
        }
        return lo < list.count && key(list[lo]).hasPrefix(prefix) ? list[lo] : nil
    }

    func completion(for prefix: String) -> String? {
        guard !prefix.isEmpty else { return nil }
        let key = prefix.lowercased()
        for group in completions.reversed() where !group.isEmpty {
            if let match = firstPrefix(key, in: group, key: { $0.key }) { return match.spelling }
        }
        return nil
    }

    func protects(_ word: String, prefix: Bool = false) -> Bool {
        guard !words.isEmpty, !word.isEmpty else { return false }
        let key = word.lowercased()
        return prefix ? firstPrefix(key, in: sortedWords, key: { $0 }) != nil : words.contains(key)
    }

    func keepsCase(_ word: String) -> Bool { keepers.contains(word) }
    func hasDictationTerm(in text: String) -> Bool { !voice.matches(in: text, firstOnly: true).isEmpty }

    func preservesDictationTerms(from source: String, to candidate: String) -> Bool {
        voice.matches(in: source).map(\.1) == voice.matches(in: candidate).map(\.1)
    }

    func allowsCorrection(from source: String, to candidate: String) -> Bool {
        guard !words.isEmpty else { return true }
        func signature(_ text: String) -> [Substring] {
            protected.matches(in: text).map { text[$0.0] }
        }
        return signature(source) == signature(candidate)
    }

    func applyDictation(_ text: String, fallback: (String) -> String) -> String {
        voice.transform(text, replaceMatches: true) { gap, _ in
            protected.transform(gap) { plain, _ in fallback(plain) }
        }
    }

    func formatPunctuation(_ text: String, change: (String, _ atEnd: Bool) -> String) -> String {
        punctuated.transform(text, unmatched: change)
    }
}

final class PersonalDictionary {
    static let shared = PersonalDictionary(file: Foundation.FileManager.default.urls(
        for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Keyboop/personal-dictionary/terms.json"))
    static let didChange = Notification.Name("KeyboopPersonalDictionaryChanged")
    enum Failure: Error { case invalidTerm, duplicate, unreadable, changed, write }
    private struct Archive: Codable {
        var version = 1
        var entries = [PersonalTerm]()
        var activeProject = ""

        func validate() throws {
            guard version == 1, activeProject.isEmpty || entries.contains(where: { $0.project == activeProject })
            else { throw Failure.unreadable }
            var ids = Set<UUID>()
            var used = Set<PersonalTerm.Lookup>()
            for term in entries {
                guard try term.normalized() == term, ids.insert(term.id).inserted else { throw Failure.invalidTerm }
                guard term.lookups.allSatisfy({ used.insert($0).inserted }) else { throw Failure.duplicate }
            }
        }

        var reserved: Set<String> {
            var result = Set<String>()
            for term in entries {
                for text in [term.heard, term.spelling] where !text.isEmpty {
                    result.insert(text.lowercased())
                    for token in text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                        result.insert(token.lowercased())
                    }
                }
            }
            return result
        }

        func vocabulary(for bid: String) -> PersonalVocabulary {
            // A narrower entry for the same spelling replaces all flags. When only
            // pronunciations collide, override just that spoken form in the matcher.
            var layers = [[], [], [], []] as [[PersonalTerm]]
            for term in entries where (term.bundleID.isEmpty || term.bundleID == bid)
                && (term.project.isEmpty || term.project == activeProject) {
                layers[term.specificity].append(term)
            }
            var seen = Set<String>()
            let ordered = layers.joined().reversed().filter { seen.insert($0.spelling.lowercased()).inserted }
            return PersonalVocabulary(terms: ordered.reversed())
        }
    }

    private let file: URL
    private var lastSaved: Data?
    private let lock = NSLock()
    private var archive = Archive()
    private var reserved = Set<String>()
    private var cached = [String: PersonalVocabulary]()
    private var scopedApps = Set<String>()
    private var generation: UInt64 = 0
    private(set) var unreadable = false

    init(file: URL) {
        self.file = file
        do {
            guard let data = try readArchive() else { return }
            let saved = try JSONDecoder().decode(Archive.self, from: data)
            try saved.validate()
            lastSaved = data
            publish(saved)
        } catch { unreadable = true }
    }

    private func readArchive() throws -> Data? {
        do { return try Data(contentsOf: file) }
        catch CocoaError.fileReadNoSuchFile { return nil }
    }

    var revision: UInt64 { lock.withLock { generation } }
    var entries: [PersonalTerm] { lock.withLock { archive.entries } }
    var activeProject: String { lock.withLock { archive.activeProject } }

    /// A stale editor or an unreadable archive must not be interpreted as deletions.
    func syncEntries() throws -> [PersonalTerm] {
        precondition(Thread.isMainThread)
        guard !unreadable, try readArchive() == lastSaved else { throw Failure.changed }
        return entries
    }

    func replaceSyncedEntries(_ updated: [PersonalTerm]) throws {
        var next = lock.withLock { archive }
        next.entries = updated
        try save(next)
    }

    func reservesForLearning(_ word: String) -> Bool {
        lock.withLock { reserved.contains(word.lowercased()) }
    }

    func snapshot(for bundleID: String) -> PersonalVocabulary {
        lock.lock()
        let key = scopedApps.contains(bundleID) ? bundleID : ""
        if let result = cached[key] { lock.unlock(); return result }
        let current = archive
        let revision = generation
        lock.unlock()
        let result = current.vocabulary(for: key)
        lock.withLock {
            if generation == revision {
                if cached.count >= 8 { cached.removeAll(keepingCapacity: true) }
                cached[key] = result
            }
        }
        return result
    }

    private func publish(_ next: Archive) {
        let words = next.reserved
        let apps = Set(next.entries.map(\.bundleID))
        lock.withLock {
            archive = next
            reserved = words
            scopedApps = apps
            cached.removeAll(keepingCapacity: true)
            generation &+= 1
        }
    }

    // Only the main-thread editor mutates the archive. Predictions can still read
    // the previous snapshot while validation and the atomic file replacement run.
    private func save(_ next: Archive) throws {
        precondition(Thread.isMainThread)
        guard !unreadable else { throw Failure.unreadable }
        var next = next
        if !next.entries.contains(where: { $0.project == next.activeProject }) { next.activeProject = "" }
        try next.validate()
        do {
            try Foundation.FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // Lock a stable sibling, because an atomic replacement changes the file's inode.
            // Reject stale edits from another copy of Keyboop, including a newer schema.
            let descriptor = open(file.appendingPathExtension("lock").path,
                                  O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard descriptor >= 0 else { throw Failure.write }
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw Failure.write }
            guard try readArchive() == lastSaved else { throw Failure.changed }
            let data = try JSONEncoder().encode(next)
            try data.write(to: file, options: .atomic)
            lastSaved = data
        } catch let failure as Failure { throw failure }
        catch { throw Failure.write }
        publish(next)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func upsert(_ term: PersonalTerm) throws {
        let term = try term.normalized()
        var next = lock.withLock { archive }
        if let index = next.entries.firstIndex(where: { $0.id == term.id }) { next.entries[index] = term }
        else { next.entries.append(term) }
        try save(next)
    }

    func remove(_ id: UUID) throws {
        var next = lock.withLock { archive }
        next.entries.removeAll { $0.id == id }
        try save(next)
    }

    func selectProject(_ name: String) throws {
        var next = lock.withLock { archive }
        guard name.isEmpty || next.entries.contains(where: { $0.project == name }) else { throw Failure.invalidTerm }
        next.activeProject = name
        try save(next)
    }
}

/// The editor may include the space after a double-clicked word in its selection.
struct PersonalCorrection {
    let heard: String
    private let left: String
    private let right: String

    init?(_ text: String) {
        guard text.utf8.count <= 1024, !text.contains(where: \.isNewline),
              let first = text.firstIndex(where: { !$0.isWhitespace }),
              let last = text.lastIndex(where: { !$0.isWhitespace }) else { return nil }
        heard = String(text[first...last])
        guard heard.count <= 128, heard.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        left = String(text[..<first])
        right = String(text[text.index(after: last)...])
    }

    func apply(_ spelling: String, permitted: () -> Bool, replace: (String) -> Bool) -> Bool {
        permitted() && replace(left + spelling + right)
    }
}
