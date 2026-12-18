import Foundation

struct WordCompletionIndex {
    static let openingPunctuation = "(«“„[\"‘'"
    static let closingPunctuation = ",.!?;:)]»”\"’"

    enum Language: String, CaseIterable, Decodable {
        case en, ru

        init(word: String) { self = word.utf8.first.map { $0 < 128 } == true ? .en : .ru }
    }

    private struct Ranking {
        var best: Int?
        var count = 0
        var runnerUp = 0

        mutating func consider(_ weight: Int, at index: Int) {
            if weight > count {
                runnerUp = count
                best = index
                count = weight
            } else {
                runnerUp = max(runnerUp, weight)
            }
        }

        var hasLead: Bool { count > 0 && Double(count) >= Double(runnerUp) * 1.25 }
    }

    struct Weights {
        let counts: [String: Int]
        var corroborating: [String: Int] = [:]
        var ranked = false
    }

    private let words: [String]
    private let defaultWeights: Weights
    private let languageWeights: [Language: Weights]

    init(words: Set<String>, frequencies: [String: Int] = [:], languageWeights: [Language: Weights] = [:]) {
        self.words = Set(words.map(Self.key).filter(Self.isWord)).sorted()
        self.defaultWeights = Weights(counts: frequencies)
        self.languageWeights = languageWeights
    }

    func suffix(for prefix: String, preferredWord: String? = nil, requireShortConsensus: Bool = false) -> String? {
        let normalized = prefix.precomposedStringWithCanonicalMapping
        let key = Self.key(normalized)
        let prefixLength = key.count
        guard prefixLength >= 3, Self.isWord(key) else { return nil }
        let uppercase = normalized == normalized.uppercased()
        guard uppercase || normalized == key || normalized.dropFirst() == key.dropFirst() else { return nil }

        let lower = Self.lowerBound(of: key, in: words)
        let exact = lower < words.count && words[lower] == key
        if !exact, let preferredWord, Self.isWord(preferredWord), preferredWord.hasPrefix(key) {
            let suffix = preferredWord.dropFirst(prefixLength)
            if suffix.count >= 3 { return uppercase ? suffix.uppercased() : String(suffix) }
        }

        var unique: Substring?
        var eligibleCount = 0
        let weights = languageWeights[Language(word: key)] ?? defaultWeights
        var primary = Ranking()
        var corroborating = Ranking()
        for wordIndex in lower..<words.count {
            let word = words[wordIndex]
            guard word.hasPrefix(key) else { break }
            let suffix = word.dropFirst(prefixLength)
            if suffix.count >= 3 {
                eligibleCount += 1
                unique = suffix
            }
            if suffix.count >= 2 {
                primary.consider(weights.counts[word] ?? 0, at: wordIndex)
                corroborating.consider(weights.corroborating[word] ?? 0, at: wordIndex)
            }
        }

        if requireShortConsensus {
            guard !exact, primary.hasLead, corroborating.hasLead,
                  let best = primary.best, best == corroborating.best,
                  words[best].count == prefixLength + 2 else { return nil }
            let tail = words[best].dropFirst(prefixLength)
            return uppercase ? tail.uppercased() : String(tail)
        }
        var confident = primary.hasLead
        // A second corpus can break a close tie between inflected forms, or reveal that
        // each corpus favours a different word. Require coverage of competing forms.
        if let best = primary.best, let other = corroborating.best,
           primary.runnerUp > 0, corroborating.runnerUp > 0, corroborating.hasLead,
           weights.corroborating[words[best]] != nil, weights.counts[words[other]] != nil {
            guard best == other else { return nil }
            if words[best].count >= prefixLength + 3 { confident = true }
        }

        let candidate: Substring?
        if confident, let best = primary.best {
            if exact {
                let weight = weights.counts[key]
                let floor = weights.ranked ? primary.count : 1
                guard Double(primary.count) > 4 * Double(weight ?? floor) else { return nil }
            }
            candidate = words[best].dropFirst(prefixLength)
        } else {
            candidate = !exact && eligibleCount == 1 ? unique : nil
        }
        return candidate.map { uppercase ? $0.uppercased() : String($0) }
    }

    struct Candidate: Equatable {
        let word: String
        let suffix: String
        let primaryWeight: Int
        let auxiliaryWeight: Int
        let hasPrimaryWeight: Bool
        let hasAuxiliaryWeight: Bool
        let isRankedScale: Bool
    }

    /// Multi-candidate completion lookup returning up to `limit` suffix-only forms
    /// with primary and auxiliary (corroborating) weights, preserving casing,
    /// exact-match, minimum-length, and suffix-only rules.
    func candidates(for prefix: String, limit: Int = 5) -> [Candidate] {
        guard limit > 0 else { return [] }
        let normalized = prefix.precomposedStringWithCanonicalMapping
        let key = Self.key(normalized)
        let length = key.count
        let uppercase = normalized == normalized.uppercased()
        guard length >= 3, Self.isWord(key),
              uppercase || normalized == key || normalized.dropFirst() == key.dropFirst() else { return [] }
        let start = Self.lowerBound(of: key, in: words)
        guard start < words.count, words[start] != key else { return [] }
        let weights = languageWeights[Language(word: key)] ?? defaultWeights
        var best: [Candidate] = []
        best.reserveCapacity(limit + 1)
        for word in words[start...] {
            guard word.hasPrefix(key) else { break }
            guard word.count >= length + 3 else { continue }
            let primary = weights.counts[word]
            let auxiliary = weights.corroborating[word]
            let score = primary ?? 0
            let secondary = auxiliary ?? 0
            let rank = best.firstIndex {
                score > $0.primaryWeight || (score == $0.primaryWeight && secondary > $0.auxiliaryWeight)
            } ?? best.endIndex
            guard rank < limit else { continue }
            let rawSuffix = word.dropFirst(length)
            let suffix = uppercase ? rawSuffix.uppercased() : String(rawSuffix)
            best.insert(
                Candidate(
                    word: word,
                    suffix: suffix,
                    primaryWeight: score,
                    auxiliaryWeight: secondary,
                    hasPrimaryWeight: primary != nil,
                    hasAuxiliaryWeight: auxiliary != nil,
                    isRankedScale: weights.ranked
                ),
                at: rank
            )
            if best.count > limit { best.removeLast() }
        }
        return best
    }

    /// On explicit request, close competitors may be useful even when none
    /// has the lead required for an unsolicited completion. Keep only the
    /// three strongest matches, in index order for identical weights.
    func rankedSuffixes(for prefix: String) -> [String] {
        candidates(for: prefix, limit: 3).map(\.suffix)
    }

    static func prefix(before: String, after: String, startsAtFieldStart: Bool) -> String? {
        // Keep dots, slashes, digits and sigils in the token so paths, addresses and code fail isWord.
        let separator = before.lastIndex(where: \.isWhitespace)
        guard separator != nil || startsAtFieldStart else { return nil }
        let start = separator.map { before.index(after: $0) } ?? before.startIndex
        let prefix = before[start...].drop(while: { openingPunctuation.contains($0) })
        let end = after.prefix(while: { !$0.isWhitespace })
        guard end.allSatisfy({ closingPunctuation.contains($0) }), isWord(key(String(prefix))) else { return nil }
        return String(prefix)
    }

    static func key(_ word: String) -> String {
        word.lowercased().precomposedStringWithCanonicalMapping
    }

    // A real stem may have only one or two letters left, too short for candidates(for:).
    func hasWordOrLongerForm(_ stem: String) -> Bool {
        let key = Self.key(stem)
        let position = Self.lowerBound(of: key, in: words)
        return position < words.count && words[position].hasPrefix(key)
    }

    /// The completion lexicon excludes some standalone inflections which both
    /// frequency sources still attest. Avoid extending them with a rarer form.
    /// Also abstain on long OOV stems supported by only one or two unweighted
    /// dictionary derivatives. Explicit terms and document references run first.
    func weakPilotContinuation(_ stem: String) -> Bool {
        let key = Self.key(stem)
        guard key.count >= 3, Language(word: key) == .ru, let weights = languageWeights[.ru],
              !weights.ranked, !weights.corroborating.isEmpty else { return false }
        let count = weights.counts[key] ?? 0
        let attested = count > 0 && (weights.corroborating[key] ?? 0) > 0
        let sparse = key.count >= 7 && count == 0 && weights.corroborating[key] == nil
        guard attested || sparse else { return false }
        let start = Self.lowerBound(of: key, in: words)
        var forms = 0
        for i in start..<words.count {
            let form = words[i]
            guard form.hasPrefix(key) else { break }
            if form == key { return false }
            forms += 1
            if sparse {
                if forms > 2 || weights.counts[form] != nil || weights.corroborating[form] != nil { return false }
            } else if form.count >= key.count + 2, (weights.counts[form] ?? 0) > count {
                return false
            }
        }
        return attested || forms > 0
    }

    func contains(_ word: String) -> Bool {
        let key = Self.key(word)
        let position = Self.lowerBound(of: key, in: words)
        return position < words.count && words[position] == key
    }

    static func lowerBound(of key: String, in words: [String]) -> Int {
        var lower = 0
        var upper = words.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if words[middle] < key { lower = middle + 1 } else { upper = middle }
        }
        return lower
    }

    static func isWord(_ word: String) -> Bool {
        guard let first = word.unicodeScalars.first else { return false }
        if (97...122).contains(first.value) {
            return word.unicodeScalars.allSatisfy { (97...122).contains($0.value) }
        }
        return word.unicodeScalars.allSatisfy { (1072...1103).contains($0.value) || $0.value == 1105 }
    }
}


/// Source files only extend the completion index. Layout and spelling continue reading LayoutData.
enum CompletionVocabulary {
    private struct Candidate: Decodable {
        let language: WordCompletionIndex.Language?
        let words: Set<String>
        let frequencies: [String: Int]?
        let ranks: [String: Int]?

        init(at url: URL, expectedLanguage: WordCompletionIndex.Language? = nil) throws {
            self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
            func valid(_ word: String) -> Bool {
                WordCompletionIndex.isWord(word) && (language == nil || language == .init(word: word))
            }
            guard (expectedLanguage == nil || language == expectedLanguage),
                  words.allSatisfy(valid),
                  frequencies?.allSatisfy({ valid($0.key) && (1...1_000_000_000).contains($0.value) }) != false,
                  ranks == nil || (language != nil && frequencies == nil &&
                      ranks?.allSatisfy({ valid($0.key) && (1...1_000_000).contains($0.value) }) == true) else {
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSURLErrorKey: url])
            }
        }
    }

    static func index(words: Set<String>, resources: URL, candidate: URL? = nil,
                      useBundledCandidates: Bool = true) throws -> WordCompletionIndex {
        let base = resources.appendingPathComponent("word_frequencies.json")
        var frequencies = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: base))
        var allWords = words
        var languageWeights: [WordCompletionIndex.Language: WordCompletionIndex.Weights] = [:]
        func apply(_ data: Candidate) {
            allWords.formUnion(data.words)
            if let counts = data.frequencies {
                if let language = data.language {
                    let reference = language == .ru ? frequencies : [:]
                    languageWeights[language] = .init(counts: counts, corroborating: reference)
                } else {
                    frequencies = counts
                }
            } else if let language = data.language, let ranks = data.ranks {
                // Compare inverse ranks only within their own language and source.
                languageWeights[language] = .init(counts: ranks.mapValues { 1_000_000_000 / $0 }, ranked: true)
            }
        }
        if let candidate {
            try apply(Candidate(at: candidate))
        } else if useBundledCandidates {
            for language in WordCompletionIndex.Language.allCases {
                let name = "completion_dictionary_\(language.rawValue).json"
                let url = resources.appendingPathComponent(name)
                if let data = try? Candidate(at: url, expectedLanguage: language) { apply(data) }
            }
        }
        return WordCompletionIndex(words: allWords, frequencies: frequencies, languageWeights: languageWeights)
    }
}
