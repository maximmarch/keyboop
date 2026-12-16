import Foundation

struct NextWordIndex: Decodable {
    static let weightedResourceName = "next_words_weighted.json"
    static let legacyResourceName = "next_words.json"
    static let supportedWeightedVersion = 1
    static let maxSupportedCandidates = 5

    enum LoadSource: Equatable {
        case weighted
        case legacyFallback
    }

    enum ContextOrder: Int, Equatable {
        case oneWord = 1
        case twoWord = 2
    }

    struct Candidate: Equatable {
        let word: String
        let contextOrder: ContextOrder
        let frequency: Int?
        let totalObservedFrequency: Int
        let observedContinuations: Int
        let marginOverSecond: Int?
        let isManual: Bool
        let isLegacyFallback: Bool

        /// Shares are only defined when at least two published combinations were observed.
        /// Never treat a single published row from a truncated n-gram table as 100% probability.
        var hasCompetingData: Bool {
            !isLegacyFallback && observedContinuations >= 2 && totalObservedFrequency > 0 && frequency != nil
        }

        var isSinglePublishedObservation: Bool {
            !isLegacyFallback && !isManual && observedContinuations == 1 && frequency != nil
        }

        /// Share among published combinations only (never corpus-wide probability).
        var publishedShare: Double? {
            guard hasCompetingData, let frequency else { return nil }
            return Double(frequency) / Double(totalObservedFrequency)
        }

        var relativeMarginOverSecond: Double? {
            guard let marginOverSecond, totalObservedFrequency > 0 else { return nil }
            return Double(marginOverSecond) / Double(totalObservedFrequency)
        }

        var isTie: Bool {
            marginOverSecond == 0 && observedContinuations >= 2
        }
    }

    struct ContextEntry: Equatable {
        let contextOrder: ContextOrder
        let totalObservedFrequency: Int
        let observedContinuations: Int
        let marginOverSecond: Int?
        let candidates: [Candidate]
    }

    struct Lookup: Equatable {
        static let empty = Lookup(twoWord: nil, oneWord: nil, candidates: [])

        let twoWord: ContextEntry?
        let oneWord: ContextEntry?
        let candidates: [Candidate]

        var hasContextConflict: Bool {
            guard let twoTop = twoWord?.candidates.first?.word,
                  let oneTop = oneWord?.candidates.first?.word else { return false }
            return twoTop != oneTop
        }

        var isEmpty: Bool { candidates.isEmpty }
    }

    private struct RawCandidate: Decodable {
        let word: String
        let freq: Int32?
        let manual: Bool?
    }

    private struct RawEntry: Decodable {
        let total: Int32
        let observed: Int32
        let margin: Int32?
        let candidates: [RawCandidate]
    }

    private struct WeightedPayload: Decodable {
        let version: Int
        let maxCandidates: Int
        let one: [String: RawEntry]
        let two: [String: RawEntry]
    }

    private enum CodingKeys: String, CodingKey {
        case one, two
    }

    let one: [String: String]
    let two: [String: String]
    let loadSource: LoadSource

    var isWeighted: Bool { loadSource == .weighted }

    private let weightedOne: [String: RawEntry]
    private let weightedTwo: [String: RawEntry]

    init(one: [String: String], two: [String: String]) {
        self.one = one
        self.two = two
        self.weightedOne = [:]
        self.weightedTwo = [:]
        self.loadSource = .legacyFallback
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.one = try container.decode([String: String].self, forKey: .one)
        self.two = try container.decode([String: String].self, forKey: .two)
        self.weightedOne = [:]
        self.weightedTwo = [:]
        self.loadSource = .legacyFallback
    }

    private init(weightedOne: [String: RawEntry], weightedTwo: [String: RawEntry]) {
        self.weightedOne = weightedOne
        self.weightedTwo = weightedTwo
        self.one = weightedOne.compactMapValues { $0.candidates.first?.word }
        self.two = weightedTwo.compactMapValues { $0.candidates.first?.word }
        self.loadSource = .weighted
    }

    static func decodeWeighted(from data: Data) throws -> NextWordIndex {
        let payload = try JSONDecoder().decode(WeightedPayload.self, from: data)
        guard payload.version == supportedWeightedVersion,
              (1...maxSupportedCandidates).contains(payload.maxCandidates) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard validate(entries: payload.one, expectedWords: 1, maxCandidates: payload.maxCandidates),
              validate(entries: payload.two, expectedWords: 2, maxCandidates: payload.maxCandidates) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return NextWordIndex(weightedOne: payload.one, weightedTwo: payload.two)
    }

    /// Loads the weighted multi-candidate resource when valid, falling back cleanly
    /// to the legacy single-candidate resource on absence, corruption, or version mismatch.
    static func load(in resources: URL,
                     weightedFilename: String = weightedResourceName,
                     legacyFilename: String = legacyResourceName) throws -> NextWordIndex {
        try load(
            weightedURL: resources.appendingPathComponent(weightedFilename),
            legacyURL: resources.appendingPathComponent(legacyFilename)
        )
    }

    static func load(weightedURL: URL?, legacyURL: URL) throws -> NextWordIndex {
        if let weightedURL,
           let weightedData = try? Data(contentsOf: weightedURL),
           let weighted = try? decodeWeighted(from: weightedData) {
            return weighted
        }
        let legacyData = try Data(contentsOf: legacyURL)
        return try JSONDecoder().decode(NextWordIndex.self, from: legacyData)
    }

    /// Full multi-candidate lookup across two-word (trigram) and one-word (bigram) contexts.
    /// Reuses all normal token, language, boundary and repetition checks.
    func lookup(before: String, startsAtFieldStart: Bool, expectedLastWord: String? = nil) -> Lookup {
        guard let parsed = parseContext(before: before, startsAtFieldStart: startsAtFieldStart,
                                        expectedLastWord: expectedLastWord) else {
            return .empty
        }
        let twoEntry: ContextEntry?
        if let pairKey = parsed.pairKey {
            twoEntry = resolveEntry(for: pairKey, order: .twoWord, lastKey: parsed.lastKey)
        } else {
            twoEntry = nil
        }
        let oneEntry = resolveEntry(for: parsed.lastKey, order: .oneWord, lastKey: parsed.lastKey)

        var merged: [Candidate] = []
        var seen: Set<String> = []
        if let twoEntry {
            for candidate in twoEntry.candidates where seen.insert(candidate.word).inserted {
                merged.append(candidate)
            }
        }
        if let oneEntry {
            for candidate in oneEntry.candidates where seen.insert(candidate.word).inserted {
                merged.append(candidate)
            }
        }
        return Lookup(twoWord: twoEntry, oneWord: oneEntry, candidates: merged)
    }

    /// Independent predictions for a pair of words and for the last word alone.
    /// Reuse all normal token, language and repetition checks in both cases.
    func alternatives(before: String, startsAtFieldStart: Bool) -> [String] {
        lookup(before: before, startsAtFieldStart: startsAtFieldStart).candidates.map(\.word)
    }

    func predict(before: String, startsAtFieldStart: Bool, expectedLastWord: String? = nil) -> String? {
        lookup(before: before, startsAtFieldStart: startsAtFieldStart,
               expectedLastWord: expectedLastWord).candidates.first?.word
    }

    private struct ParsedContext {
        let lastKey: String
        let pairKey: String?
    }

    private func parseContext(before: String, startsAtFieldStart: Bool, expectedLastWord: String?) -> ParsedContext? {
        guard before.last == " " else { return nil }
        let context = before.dropLast()
        guard let lastCharacter = context.last, !lastCharacter.isWhitespace else { return nil }

        let reversed = context.reversed()
        let last = String(reversed.prefix(while: { !$0.isWhitespace }).reversed())
        let lastKey = WordCompletionIndex.key(last)
        if let expectedLastWord, lastKey != WordCompletionIndex.key(expectedLastWord) { return nil }
        guard WordCompletionIndex.isWord(lastKey) else { return nil }
        let remaining = context.dropLast(last.count)
        guard !remaining.isEmpty || startsAtFieldStart else { return nil }

        // A newline or punctuation terminates the two-word context.
        let previousText = remaining.reversed().drop(while: { $0 == " " || $0 == "\t" })
        let previous = String(previousText.prefix(while: { !$0.isWhitespace }).reversed())
        let previousKey = WordCompletionIndex.key(previous)
        let twoWordsKnown = previousText.count > previous.count || startsAtFieldStart
        let pairKey = twoWordsKnown && WordCompletionIndex.isWord(previousKey) ? previousKey + " " + lastKey : nil
        return ParsedContext(lastKey: lastKey, pairKey: pairKey)
    }

    private func resolveEntry(for key: String, order: ContextOrder, lastKey: String) -> ContextEntry? {
        if isWeighted {
            let table = order == .twoWord ? weightedTwo : weightedOne
            guard let raw = table[key] else { return nil }
            var corpusLeaderIndex: Int?
            var bestCorpusFreq: Int32 = -1
            for (index, item) in raw.candidates.enumerated() {
                if let freq = item.freq, freq > bestCorpusFreq {
                    bestCorpusFreq = freq
                    corpusLeaderIndex = index
                }
            }
            var candidates: [Candidate] = []
            candidates.reserveCapacity(raw.candidates.count)
            for (index, item) in raw.candidates.enumerated() {
                guard Self.isValidContinuation(item.word, after: lastKey) else { continue }
                let isCorpusLeader = item.freq != nil && index == corpusLeaderIndex
                candidates.append(
                    Candidate(
                        word: item.word,
                        contextOrder: order,
                        frequency: item.freq.map(Int.init),
                        totalObservedFrequency: Int(raw.total),
                        observedContinuations: Int(raw.observed),
                        marginOverSecond: isCorpusLeader ? raw.margin.map(Int.init) : nil,
                        isManual: item.manual ?? false,
                        isLegacyFallback: false
                    )
                )
            }
            guard !candidates.isEmpty else { return nil }
            return ContextEntry(
                contextOrder: order,
                totalObservedFrequency: Int(raw.total),
                observedContinuations: Int(raw.observed),
                marginOverSecond: raw.margin.map(Int.init),
                candidates: candidates
            )
        } else {
            let table = order == .twoWord ? two : one
            guard let word = table[key], Self.isValidContinuation(word, after: lastKey) else { return nil }
            let candidate = Candidate(
                word: word,
                contextOrder: order,
                frequency: nil,
                totalObservedFrequency: 0,
                observedContinuations: 0,
                marginOverSecond: nil,
                isManual: false,
                isLegacyFallback: true
            )
            return ContextEntry(
                contextOrder: order,
                totalObservedFrequency: 0,
                observedContinuations: 0,
                marginOverSecond: nil,
                candidates: [candidate]
            )
        }
    }

    private static func isValidContinuation(_ candidate: String, after lastKey: String) -> Bool {
        guard candidate.count >= 2,
              WordCompletionIndex.isWord(candidate),
              let first = lastKey.unicodeScalars.first,
              let predicted = candidate.unicodeScalars.first,
              first.isASCII == predicted.isASCII,
              candidate != lastKey else { return false }
        return true
    }

    private static func validate(entries: [String: RawEntry], expectedWords: Int, maxCandidates: Int) -> Bool {
        for (contextKey, entry) in entries {
            let parts = contextKey.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == expectedWords,
                  parts.allSatisfy({ WordCompletionIndex.isWord(String($0)) }) else { return false }
            guard !entry.candidates.isEmpty,
                  entry.candidates.count <= maxCandidates,
                  entry.total >= 0,
                  entry.observed >= 0 else { return false }
            if entry.observed == 0 {
                guard entry.total == 0, entry.margin == nil else { return false }
            } else {
                guard entry.total >= entry.observed else { return false }
                if entry.observed == 1 {
                    guard entry.margin == nil else { return false }
                }
            }
            if let margin = entry.margin {
                guard entry.observed >= 2, abs(Int64(margin)) <= Int64(entry.total) else { return false }
            }
            var seen: Set<String> = []
            var freqSum: Int64 = 0
            for candidate in entry.candidates {
                guard candidate.word.count >= 2,
                      WordCompletionIndex.isWord(candidate.word),
                      seen.insert(candidate.word).inserted else { return false }
                if let freq = candidate.freq {
                    guard freq > 0, freq <= entry.total, entry.observed >= 1 else { return false }
                    freqSum += Int64(freq)
                } else {
                    guard candidate.manual == true else { return false }
                }
            }
            guard freqSum <= Int64(entry.total) else { return false }
        }
        return true
    }
}
