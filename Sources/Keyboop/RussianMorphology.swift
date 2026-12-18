import Foundation

// MARK: - Morphological Grammar Types

public enum MorphPOS: UInt8, Equatable, Hashable, Sendable {
    case unknown = 0
    case noun = 1
    case adjFull = 2
    case adjShort = 3
    case verb = 4
    case infinitive = 5
    case participle = 6
    case participleShort = 7
    case gerund = 8
    case numeral = 9
    case adverb = 10
    case pronoun = 11
    case predicative = 12
    case preposition = 13
    case conjunction = 14
    case particle = 15
}

public struct MorphCase: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let nomn = MorphCase(rawValue: 1 << 0)
    public static let gent = MorphCase(rawValue: 1 << 1)
    public static let datv = MorphCase(rawValue: 1 << 2)
    public static let accs = MorphCase(rawValue: 1 << 3)
    public static let ablt = MorphCase(rawValue: 1 << 4)
    public static let loct = MorphCase(rawValue: 1 << 5)
    public static let all: MorphCase = [.nomn, .gent, .datv, .accs, .ablt, .loct]
}

public struct MorphNumber: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let sing = MorphNumber(rawValue: 1 << 0)
    public static let plur = MorphNumber(rawValue: 1 << 1)
    public static let both: MorphNumber = [.sing, .plur]
}

public struct MorphGender: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let masc = MorphGender(rawValue: 1 << 0)
    public static let femn = MorphGender(rawValue: 1 << 1)
    public static let neut = MorphGender(rawValue: 1 << 2)
    public static let all: MorphGender = [.masc, .femn, .neut]
}

public struct MorphAnimacy: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let anim = MorphAnimacy(rawValue: 1 << 0)
    public static let inan = MorphAnimacy(rawValue: 1 << 1)
    public static let both: MorphAnimacy = [.anim, .inan]
}

public enum MorphVerbTense: UInt8, Equatable, Hashable, Sendable {
    case none = 0
    case past = 1
    case pres = 2
    case futr = 3
}

public enum MorphVerbPerson: UInt8, Equatable, Hashable, Sendable {
    case none = 0
    case first = 1
    case second = 2
    case third = 3
}

public enum MorphVerbMood: UInt8, Equatable, Hashable, Sendable {
    case none = 0
    case indicative = 1
    case imperative = 2
}

public struct MorphParse: Equatable, Hashable, Sendable {
    public let lemma: String
    public let lemmaId: UInt32
    public let pos: MorphPOS
    public let cases: MorphCase
    public let number: MorphNumber
    public let gender: MorphGender
    public let animacy: MorphAnimacy
    public let verbTense: MorphVerbTense
    public let verbPerson: MorphVerbPerson
    public let verbMood: MorphVerbMood
    public let isPronominal: Bool
    public let isProper: Bool
    public let isGenitiveGovernor: Bool
    public let matchedViaYoFallback: Bool

    init(lemma: String, lemmaId: UInt32, packedTag: UInt32, matchedViaYoFallback: Bool) {
        self.lemma = lemma
        self.lemmaId = lemmaId
        self.pos = MorphPOS(rawValue: UInt8(packedTag & 0xF)) ?? .unknown
        self.cases = MorphCase(rawValue: UInt8((packedTag >> 4) & 0x3F))
        self.number = MorphNumber(rawValue: UInt8((packedTag >> 10) & 0x3))
        self.gender = MorphGender(rawValue: UInt8((packedTag >> 12) & 0x7))
        self.animacy = MorphAnimacy(rawValue: UInt8((packedTag >> 15) & 0x3))
        self.verbTense = MorphVerbTense(rawValue: UInt8((packedTag >> 17) & 0x3)) ?? .none
        self.verbPerson = MorphVerbPerson(rawValue: UInt8((packedTag >> 19) & 0x3)) ?? .none
        self.verbMood = MorphVerbMood(rawValue: UInt8((packedTag >> 21) & 0x3)) ?? .none
        let flags = UInt8((packedTag >> 23) & 0xF)
        self.isPronominal = (flags & 0x1) != 0
        self.isProper = (flags & 0x2) != 0
        self.isGenitiveGovernor = (flags & 0x4) != 0
        self.matchedViaYoFallback = matchedViaYoFallback
    }
}

// MARK: - Agreement Result Types

public enum MorphAgreementReason: String, Equatable, Hashable, Sendable {
    case unavailable
    case insufficientContext
    case punctuationBoundary
    case nonRussianCandidate
    case nonRussianContext
    case properNoun
    case unknownCandidate
    case unknownContext
    case prefixMismatch
    case neutralAmbiguous
    case adjNounAgreement
    case adjNounMismatch
    case prepAdjNounAgreement
    case prepAdjNounMismatch
    case prepNounAgreement
    case prepNounAmbiguousCompatible
    case prepNounMismatch
    case genitiveGovernorAgreement
    case genitiveGovernorMismatch
    case subjectVerbAgreement
    case subjectVerbMismatch
    case auxInfinitiveAgreement
    case auxInfinitiveMismatch
    case nounGenitiveChain
    case nounGenitiveMismatch
    case transferObjectAgreement
}

public struct MorphAgreementFeatures: OptionSet, Equatable, Hashable, Sendable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public static let adjNoun = MorphAgreementFeatures(rawValue: 1 << 0)
    public static let prepNoun = MorphAgreementFeatures(rawValue: 1 << 1)
    public static let prepDisambiguated = MorphAgreementFeatures(rawValue: 1 << 2)
    public static let multiCasePreposition = MorphAgreementFeatures(rawValue: 1 << 3)
    public static let genitiveGovernor = MorphAgreementFeatures(rawValue: 1 << 4)
    public static let subjectVerb = MorphAgreementFeatures(rawValue: 1 << 5)
    public static let candidateAmbiguous = MorphAgreementFeatures(rawValue: 1 << 6)
    public static let contextAmbiguous = MorphAgreementFeatures(rawValue: 1 << 7)
    public static let yoFallbackUsed = MorphAgreementFeatures(rawValue: 1 << 8)
    public static let prefixModificationBlocked = MorphAgreementFeatures(rawValue: 1 << 9)
    public static let auxInfinitive = MorphAgreementFeatures(rawValue: 1 << 10)
    public static let nounGenitiveChain = MorphAgreementFeatures(rawValue: 1 << 11)
    public static let transferObject = MorphAgreementFeatures(rawValue: 1 << 12)
}

public struct MorphAgreementResult: Equatable, Sendable {
    public let score: Double
    public let confidence: Double
    public let isAmbiguous: Bool
    public let reason: MorphAgreementReason
    public let features: MorphAgreementFeatures

    public static func neutral(
        _ reason: MorphAgreementReason,
        isAmbiguous: Bool = false,
        features: MorphAgreementFeatures = []
    ) -> MorphAgreementResult {
        MorphAgreementResult(score: 0.0, confidence: 0.0, isAmbiguous: isAmbiguous, reason: reason, features: features)
    }
}

// MARK: - Russian Morphology Engine

public struct RussianMorphology: Sendable {
    public static let supportedVersion = 1
    public static let maxAdjustment: Double = 0.35
    public static let unavailable = RussianMorphology()

    public let isAvailable: Bool
    public let source: String
    public let openCorporaRevision: String
    public let wordCount: Int
    public let lemmaCount: Int
    public let parseCount: Int

    private let tagBits: UInt32
    private let tagMask: UInt32
    private let tags: [UInt32]
    private let lemmas: [String]
    private let packedParses: [UInt32]
    /// Maps lowercased NFC wordform -> (offset << 32) | count into `packedParses`.
    private let wordIndex: [String: UInt64]
    /// Maps е-folded spelling -> original ё-containing wordforms (only for words containing 'ё').
    private let yoIndex: [String: [String]]

    private struct PrepositionSpec: Sendable {
        let cases: MorphCase
        let isMultiCase: Bool
        let primaryCases: MorphCase

        init(cases: MorphCase, isMultiCase: Bool, primaryCases: MorphCase = []) {
            self.cases = cases
            self.isMultiCase = isMultiCase
            self.primaryCases = primaryCases
        }
    }

    /// Closed-class Russian auxiliaries & modals that take an infinitive (INFN) rather than a finite verb.
    private static let infinitiveModalLemmas: Set<String> = [
        "мочь", "хотеть", "нужно", "можно", "надо", "нельзя", "пора",
        "должный", "готовый", "обязанный", "способный",
    ]

    /// Russian preposition case government table. Multi-case prepositions are explicitly
    /// marked so bare prepositions are NEVER treated as single-case indicators.
    private static let prepositionTable: [String: PrepositionSpec] = [
        // Unambiguous single-case prepositions (Genitive)
        "без": .init(cases: .gent, isMultiCase: false),
        "безо": .init(cases: .gent, isMultiCase: false),
        "для": .init(cases: .gent, isMultiCase: false),
        "до": .init(cases: .gent, isMultiCase: false),
        "из": .init(cases: .gent, isMultiCase: false),
        "изо": .init(cases: .gent, isMultiCase: false),
        "кроме": .init(cases: .gent, isMultiCase: false),
        "от": .init(cases: .gent, isMultiCase: false),
        "ото": .init(cases: .gent, isMultiCase: false),
        "после": .init(cases: .gent, isMultiCase: false),
        "против": .init(cases: .gent, isMultiCase: false),
        "ради": .init(cases: .gent, isMultiCase: false),
        "среди": .init(cases: .gent, isMultiCase: false),
        "у": .init(cases: .gent, isMultiCase: false),
        "около": .init(cases: .gent, isMultiCase: false),
        "вокруг": .init(cases: .gent, isMultiCase: false),
        "возле": .init(cases: .gent, isMultiCase: false),
        "вместо": .init(cases: .gent, isMultiCase: false),
        "внутри": .init(cases: .gent, isMultiCase: false),
        "вне": .init(cases: .gent, isMultiCase: false),
        "вдоль": .init(cases: .gent, isMultiCase: false),
        "вблизи": .init(cases: .gent, isMultiCase: false),
        "мимо": .init(cases: .gent, isMultiCase: false),
        "напротив": .init(cases: .gent, isMultiCase: false),
        "поверх": .init(cases: .gent, isMultiCase: false),
        "помимо": .init(cases: .gent, isMultiCase: false),
        "поперёк": .init(cases: .gent, isMultiCase: false),
        "посреди": .init(cases: .gent, isMultiCase: false),
        "посредине": .init(cases: .gent, isMultiCase: false),
        "свыше": .init(cases: .gent, isMultiCase: false),
        "накануне": .init(cases: .gent, isMultiCase: false),
        "посредством": .init(cases: .gent, isMultiCase: false),
        "насчёт": .init(cases: .gent, isMultiCase: false),
        "ввиду": .init(cases: .gent, isMultiCase: false),
        "вследствие": .init(cases: .gent, isMultiCase: false),
        // Unambiguous single-case prepositions (Dative)
        "к": .init(cases: .datv, isMultiCase: false),
        "ко": .init(cases: .datv, isMultiCase: false),
        "благодаря": .init(cases: .datv, isMultiCase: false),
        "вопреки": .init(cases: .datv, isMultiCase: false),
        "согласно": .init(cases: .datv, isMultiCase: false),
        "навстречу": .init(cases: .datv, isMultiCase: false),
        "подобно": .init(cases: .datv, isMultiCase: false),
        // Unambiguous single-case prepositions (Accusative)
        "про": .init(cases: .accs, isMultiCase: false),
        "сквозь": .init(cases: .accs, isMultiCase: false),
        "через": .init(cases: .accs, isMultiCase: false),
        "спустя": .init(cases: .accs, isMultiCase: false),
        // Unambiguous single-case prepositions (Instrumental)
        "над": .init(cases: .ablt, isMultiCase: false),
        "надо": .init(cases: .ablt, isMultiCase: false),
        "перед": .init(cases: .ablt, isMultiCase: false),
        "передо": .init(cases: .ablt, isMultiCase: false),
        "пред": .init(cases: .ablt, isMultiCase: false),
        "предо": .init(cases: .ablt, isMultiCase: false),
        // Unambiguous single-case prepositions (Prepositional)
        "при": .init(cases: .loct, isMultiCase: false),
        // Multi-case prepositions (MUST NOT be treated as single-case!)
        "в": .init(cases: [.accs, .loct], isMultiCase: true),
        "во": .init(cases: [.accs, .loct], isMultiCase: true),
        "на": .init(cases: [.accs, .loct], isMultiCase: true),
        "о": .init(cases: [.accs, .loct], isMultiCase: true, primaryCases: .loct),
        "об": .init(cases: [.accs, .loct], isMultiCase: true, primaryCases: .loct),
        "обо": .init(cases: [.accs, .loct], isMultiCase: true, primaryCases: .loct),
        "с": .init(cases: [.gent, .accs, .ablt], isMultiCase: true),
        "со": .init(cases: [.gent, .accs, .ablt], isMultiCase: true),
        "за": .init(cases: [.accs, .ablt], isMultiCase: true),
        "под": .init(cases: [.accs, .ablt], isMultiCase: true),
        "подо": .init(cases: [.accs, .ablt], isMultiCase: true),
        "по": .init(cases: [.datv, .accs, .loct], isMultiCase: true, primaryCases: .datv),
        "между": .init(cases: [.gent, .ablt], isMultiCase: true),
        "меж": .init(cases: [.gent, .ablt], isMultiCase: true),
    ]

    private static let openingPunctuation = Set("(«“„[\"‘'")
    private static let boundaryPunctuation = Set(".,!?;:)]»”\"’—–/\n\r")

    // MARK: - Initialization & Loading

    private init() {
        self.isAvailable = false
        self.source = ""
        self.openCorporaRevision = ""
        self.wordCount = 0
        self.lemmaCount = 0
        self.parseCount = 0
        self.tagBits = 0
        self.tagMask = 0
        self.tags = []
        self.lemmas = []
        self.packedParses = []
        self.wordIndex = [:]
        self.yoIndex = [:]
    }

    private struct RawResource: Decodable {
        let version: Int
        let source: String
        let openCorporaRevision: String
        let tagBits: Int?
        let tags: [UInt32]
        let lemmas: String
        let entries: String
    }

    public static func loadDefault(resourceName: String = "morphology_ru_v1") -> RussianMorphology {
        if let dir = ProcessInfo.processInfo.environment["KEYBOOP_DATA_DIR"], !dir.isEmpty {
            let url = URL(fileURLWithPath: dir).appendingPathComponent("\(resourceName).json")
            if FileManager.default.fileExists(atPath: url.path) {
                return load(from: url)
            }
        }
        if let url = Bundle.main.url(forResource: resourceName, withExtension: "json") {
            return load(from: url)
        }
        return .unavailable
    }

    public static func load(from url: URL) -> RussianMorphology {
        guard let data = try? Data(contentsOf: url) else {
            return .unavailable
        }
        return load(data: data)
    }

    public static func load(data: Data) -> RussianMorphology {
        guard let raw = try? JSONDecoder().decode(RawResource.self, from: data) else {
            return .unavailable
        }
        guard raw.version == supportedVersion else {
            return .unavailable
        }
        let bits = UInt32(raw.tagBits ?? 9)
        guard bits >= 1 && bits <= 16, !raw.tags.isEmpty else {
            return .unavailable
        }
        let mask: UInt32 = (1 << bits) - 1
        let lemmaList: [String] = raw.lemmas.isEmpty ? [] : raw.lemmas.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !lemmaList.isEmpty else {
            return .unavailable
        }

        let estimatedWords = max(64, raw.entries.utf8.count / 24)
        var wordIndex: [String: UInt64] = [:]
        wordIndex.reserveCapacity(estimatedWords)
        var packedParses: [UInt32] = []
        packedParses.reserveCapacity(estimatedWords + estimatedWords / 3)
        var yoIndex: [String: [String]] = [:]

        let bytes = Array(raw.entries.utf8)
        let n = bytes.count
        var i = 0
        while i < n {
            let lineStart = i
            var tabPos = -1
            while i < n && bytes[i] != 0x0A { // '\n'
                if bytes[i] == 0x09 && tabPos == -1 { // '\t'
                    tabPos = i
                }
                i += 1
            }
            let lineEnd = i
            if i < n && bytes[i] == 0x0A { i += 1 }
            if lineStart == lineEnd { continue }
            guard tabPos > lineStart && tabPos + 1 < lineEnd else {
                return .unavailable
            }
            guard let word = String(bytes: bytes[lineStart..<tabPos], encoding: .utf8), !word.isEmpty else {
                return .unavailable
            }

            let parseOffset = UInt64(packedParses.count)
            var parseCount: UInt64 = 0
            var pos = tabPos + 1
            while pos < lineEnd {
                var value: UInt64 = 0
                var digits = 0
                while pos < lineEnd && bytes[pos] != 0x2C { // ','
                    let b = bytes[pos]
                    let digit: UInt64
                    if b >= 0x30 && b <= 0x39 {
                        digit = UInt64(b - 0x30)
                    } else if b >= 0x61 && b <= 0x7A {
                        digit = UInt64(b - 0x61 + 10)
                    } else {
                        return .unavailable
                    }
                    value = value &* 36 &+ digit
                    if value > UInt64(UInt32.max) {
                        return .unavailable
                    }
                    digits += 1
                    pos += 1
                }
                guard digits > 0 else { return .unavailable }
                let code = UInt32(value)
                let tagIdx = Int(code & mask)
                let lemmaId = Int(code >> bits)
                guard tagIdx < raw.tags.count, lemmaId >= 1, lemmaId <= lemmaList.count else {
                    return .unavailable
                }
                packedParses.append(code)
                parseCount += 1
                if pos < lineEnd && bytes[pos] == 0x2C { pos += 1 }
            }
            guard parseCount > 0 else { return .unavailable }

            wordIndex[word] = (parseOffset << 32) | parseCount
            if word.contains("ё") {
                let folded = word.replacingOccurrences(of: "ё", with: "е")
                yoIndex[folded, default: []].append(word)
            }
        }

        guard !wordIndex.isEmpty else {
            return .unavailable
        }

        return RussianMorphology(
            isAvailable: true,
            source: raw.source,
            openCorporaRevision: raw.openCorporaRevision,
            wordCount: wordIndex.count,
            lemmaCount: lemmaList.count,
            parseCount: packedParses.count,
            tagBits: bits,
            tagMask: mask,
            tags: raw.tags,
            lemmas: lemmaList,
            packedParses: packedParses,
            wordIndex: wordIndex,
            yoIndex: yoIndex
        )
    }

    private init(
        isAvailable: Bool,
        source: String,
        openCorporaRevision: String,
        wordCount: Int,
        lemmaCount: Int,
        parseCount: Int,
        tagBits: UInt32,
        tagMask: UInt32,
        tags: [UInt32],
        lemmas: [String],
        packedParses: [UInt32],
        wordIndex: [String: UInt64],
        yoIndex: [String: [String]]
    ) {
        self.isAvailable = isAvailable
        self.source = source
        self.openCorporaRevision = openCorporaRevision
        self.wordCount = wordCount
        self.lemmaCount = lemmaCount
        self.parseCount = parseCount
        self.tagBits = tagBits
        self.tagMask = tagMask
        self.tags = tags
        self.lemmas = lemmas
        self.packedParses = packedParses
        self.wordIndex = wordIndex
        self.yoIndex = yoIndex
    }

    // MARK: - Public API: Prefix Safety & Morphological Analysis

    /// Returns true iff `candidate` begins with `prefix` without modifying any already-typed letter
    /// (case-insensitive, NFC-normalized, strictly preserving 'е' vs 'ё' distinctions).
    public static func preservesTypedPrefix(prefix: String, candidate: String) -> Bool {
        if prefix.isEmpty { return true }
        let normPrefix = prefix.precomposedStringWithCanonicalMapping.lowercased()
        let normCandidate = candidate.precomposedStringWithCanonicalMapping.lowercased()
        return normCandidate.hasPrefix(normPrefix)
    }

    /// Returns all retained morphological parses for `word`.
    /// Lookup is exact first; if no exact entry exists and `word` has no explicit 'ё',
    /// performs 'е -> ё' lookup without modifying the input string (never folds 'ё -> е').
    /// Pass `includeYoVariants: true` to also append 'ё' variants when an exact entry exists.
    public func morphologicalAnalysis(for word: String, includeYoVariants: Bool = false) -> [MorphParse] {
        guard isAvailable else { return [] }
        let key = word.precomposedStringWithCanonicalMapping.lowercased()
        guard Self.isRussianLowercaseWord(key) else { return [] }

        var results = decodeExact(key, matchedViaYoFallback: false)
        // Never fold explicit 'ё' down to 'е'.
        if !key.contains("ё"), (results.isEmpty || includeYoVariants), let variants = yoIndex[key] {
            for variant in variants where variant != key {
                results.append(contentsOf: decodeExact(variant, matchedViaYoFallback: true))
            }
        }
        return results
    }

    private func decodeExact(_ key: String, matchedViaYoFallback: Bool) -> [MorphParse] {
        guard let packedRange = wordIndex[key] else { return [] }
        let offset = Int(packedRange >> 32)
        let count = Int(packedRange & 0xFFFF_FFFF)
        var out: [MorphParse] = []
        out.reserveCapacity(count)
        for idx in offset..<(offset + count) {
            let code = packedParses[idx]
            let tag = tags[Int(code & tagMask)]
            let lemmaId = code >> tagBits
            let lemma = lemmas[Int(lemmaId - 1)]
            out.append(MorphParse(lemma: lemma, lemmaId: lemmaId, packedTag: tag, matchedViaYoFallback: matchedViaYoFallback))
        }
        return out
    }

    // MARK: - Public API: Contextual Agreement Scoring

    public func agreementScore(
        leftContextWords: [String],
        candidateWord: String,
        prefix: String
    ) -> MorphAgreementResult {
        guard isAvailable else {
            return .neutral(.unavailable)
        }

        let normCand = candidateWord.precomposedStringWithCanonicalMapping
        let normPrefix = prefix.precomposedStringWithCanonicalMapping

        // 1. Prefix integrity guard: NEVER modify already-typed letters (including е vs ё).
        if !normPrefix.isEmpty && !Self.preservesTypedPrefix(prefix: normPrefix, candidate: normCand) {
            return .neutral(.prefixMismatch, features: [.prefixModificationBlocked])
        }

        // 2. Candidate language & proper-noun guards.
        let candKey = normCand.lowercased()
        guard Self.isRussianLowercaseWord(candKey) else {
            return .neutral(.nonRussianCandidate)
        }

        // Clean trailing blank entries (e.g. truncated/whitespace tokens).
        let trimmedContext = leftContextWords
            .map { $0.precomposedStringWithCanonicalMapping.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !trimmedContext.isEmpty else {
            return .neutral(.insufficientContext)
        }

        // Mid-sentence TitleCase candidate (e.g. "для Петрова", "в Москве", "Уважаемый Александр") -> proper noun -> neutral.
        if Self.isTitleCaseCyrillic(normCand) {
            return .neutral(.properNoun)
        }

        let candParses = morphologicalAnalysis(for: candKey)
        guard !candParses.isEmpty else {
            return .neutral(.unknownCandidate)
        }
        if candParses.allSatisfy(\.isProper) {
            return .neutral(.properNoun)
        }

        // 3. Parse immediate left context (w1) and optional second-left token (w2) within clause boundary.
        let rawW1 = trimmedContext[trimmedContext.count - 1]
        guard let w1 = extractContextToken(rawW1, isSentenceInitial: trimmedContext.count == 1) else {
            return classifyContextRejection(rawW1, isSentenceInitial: trimmedContext.count == 1)
        }

        var w2: ContextToken? = nil
        if trimmedContext.count >= 2 && !w1.hadOpeningBoundary {
            let rawW2 = trimmedContext[trimmedContext.count - 2]
            w2 = extractContextToken(rawW2, isSentenceInitial: trimmedContext.count == 2)
        }

        var features: MorphAgreementFeatures = []
        if candParses.contains(where: \.matchedViaYoFallback) || w1.parses.contains(where: \.matchedViaYoFallback) || (w2?.parses.contains(where: \.matchedViaYoFallback) == true) {
            features.insert(.yoFallbackUsed)
        }

        let candIsHomonymous = Self.isCrossPOSAmbiguous(candParses)
        if candIsHomonymous {
            features.insert(.candidateAmbiguous)
        }
        let w1IsHomonymous = Self.isCrossPOSAmbiguous(w1.parses)
        if w1IsHomonymous {
            features.insert(.contextAmbiguous)
        }

        // 4. Priority 1: Immediate Adjective / Pronominal / Participle + Noun Agreement (with optional w2 PREP or genitive governor).
        let w1AdjParses = w1.parses.filter { $0.pos == .adjFull || $0.pos == .participle }
        let candNounParses = candParses.filter { $0.pos == .noun }
        if !w1AdjParses.isEmpty && !candNounParses.isEmpty && !w1.parses.contains(where: { $0.pos == .preposition }) {
            return evaluateAdjNoun(
                w1Key: w1.key,
                w1AdjParses: w1AdjParses,
                w2: w2,
                candNounParses: candNounParses,
                candIsHomonymous: candIsHomonymous,
                w1IsHomonymous: w1IsHomonymous,
                baseFeatures: features
            )
        }

        // 4b. Priority 1b: Immediate Pronominal Determiner (Apro: какой, этот, мой, ...) + Adjective Agreement.
        let w1AproParses = w1AdjParses.filter(\.isPronominal)
        let candAdjParses = candParses.filter { $0.pos == .adjFull || $0.pos == .participle }
        if !w1AproParses.isEmpty && !candAdjParses.isEmpty && !w1.parses.contains(where: { $0.pos == .preposition }) {
            return evaluateAdjNoun(
                w1Key: w1.key,
                w1AdjParses: w1AproParses,
                w2: w2,
                candNounParses: candAdjParses,
                candIsHomonymous: candIsHomonymous,
                w1IsHomonymous: w1IsHomonymous,
                baseFeatures: features
            )
        }

        // 5. Priority 2: Immediate Preposition + Noun / Adjective / Pronoun.
        if let prepSpec = Self.prepositionTable[w1.key] {
            let candNominal = candParses.filter {
                $0.pos == .noun || $0.pos == .adjFull || $0.pos == .participle || $0.pos == .pronoun || $0.pos == .numeral
            }
            if !candNominal.isEmpty {
                return evaluatePrepNominal(
                    prepSpec: prepSpec,
                    candNominal: candNominal,
                    candIsHomonymous: candIsHomonymous,
                    baseFeatures: features
                )
            }
        }

        // 6. Priority 2b: Immediate Genitive Governor (нет, много, мало, несколько, большинство, ...).
        if w1.parses.contains(where: \.isGenitiveGovernor) {
            let candNominal = candParses.filter {
                $0.pos == .noun || $0.pos == .adjFull || $0.pos == .participle || $0.pos == .pronoun
            }
            if !candNominal.isEmpty {
                return evaluateGenitiveGovernor(
                    candNominal: candNominal,
                    candIsHomonymous: candIsHomonymous,
                    baseFeatures: features
                )
            }
        }

        if prefix.isEmpty, let w2, !candNounParses.isEmpty,
           Self.isTransfer(verb: w2.parses, recipient: w1.parses, object: candNounParses) {
            return MorphAgreementResult(score: 0.12, confidence: 0.8, isAmbiguous: candIsHomonymous,
                reason: .transferObjectAgreement, features: features.union(.transferObject))
        }

        // 6b. Priority 2c: Auxiliary / Modal + Infinitive vs Finite Verb (e.g. "будешь проходить", "хотел бы уточнить", "нужно проверить").
        let candHasInfn = candParses.contains { $0.pos == .infinitive }
        let candFiniteVerbs = candParses.filter { $0.pos == .verb && $0.verbMood != .imperative }
        if candHasInfn || !candFiniteVerbs.isEmpty {
            let auxToken: ContextToken?
            if Self.isInfinitiveGovernor(w1.parses) {
                auxToken = w1
            } else if let w2,
                      w1.parses.allSatisfy({ $0.pos == .adverb || $0.pos == .particle }),
                      Self.isInfinitiveGovernor(w2.parses) {
                auxToken = w2
            } else if prefix.isEmpty, let w2, !w2.hadOpeningBoundary, trimmedContext.count >= 3,
                      w2.key == "бы", ["вы", "ты"].contains(w1.key),
                      let modal = extractContextToken(trimmedContext[trimmedContext.count - 3],
                                                      isSentenceInitial: trimmedContext.count == 3),
                      modal.parses.contains(where: { $0.pos == .verb && $0.lemma == "мочь" }) {
                // In an inverted request the modal still governs the verb.
                // A second finite verb must not get the usual subject bonus.
                auxToken = modal
            } else {
                auxToken = nil
            }
            if auxToken != nil {
                var auxFeatures = features
                auxFeatures.insert(.auxInfinitive)
                if candHasInfn {
                    let damp = candIsHomonymous ? 0.85 : 1.0
                    return MorphAgreementResult(
                        score: clamp(0.20 * damp),
                        confidence: candIsHomonymous ? 0.72 : 0.88,
                        isAmbiguous: candIsHomonymous,
                        reason: .auxInfinitiveAgreement,
                        features: auxFeatures
                    )
                } else {
                    // Finite verb directly after auxiliary/modal ("будешь проходит", "можешь посмотрит") is ungrammatical.
                    let damp = candIsHomonymous ? 0.75 : 1.0
                    return MorphAgreementResult(
                        score: clamp(-0.18 * damp),
                        confidence: candIsHomonymous ? 0.68 : 0.84,
                        isAmbiguous: candIsHomonymous,
                        reason: .auxInfinitiveMismatch,
                        features: auxFeatures
                    )
                }
            }
        }

        // 7. Priority 3: Subject + Finite Verb Agreement in simple constructions.
        if !candFiniteVerbs.isEmpty {
            // Allow subject directly at w1, or at w2 across an intervening adverb/particle (e.g. "мы уже работаем").
            let subjectToken: ContextToken?
            if Self.hasNominativeSubject(w1.parses) && !w1.parses.contains(where: { $0.pos == .verb || $0.pos == .preposition }) {
                subjectToken = w1
            } else if let w2,
                      w1.parses.allSatisfy({ $0.pos == .adverb || $0.pos == .particle }),
                      Self.hasNominativeSubject(w2.parses),
                      !w2.parses.contains(where: { $0.pos == .verb || $0.pos == .preposition }) {
                subjectToken = w2
            } else {
                subjectToken = nil
            }

            if let subjectToken {
                return evaluateSubjectVerb(
                    subjectParses: subjectToken.parses,
                    candFiniteVerbs: candFiniteVerbs,
                    candIsHomonymous: candIsHomonymous,
                    baseFeatures: features
                )
            }
        }

        // 7b. Priority 4: Unambiguous Noun + Unambiguous Noun Genitive Chain (e.g. "корректность работы", "порядке оформления").
        // Exclude pure dative indirect objects ("назначил коту ...", "отправил клиенту ...") which take accusative objects,
        // and keep the boost mild (+0.08) so it breaks noun-ending ties without overriding higher-frequency verbs.
        if w1.parses.allSatisfy({ $0.pos == .noun }),
           !w1.parses.allSatisfy({ $0.cases == .datv }),
           candParses.allSatisfy({ $0.pos == .noun }) {
            var chainFeatures = features
            chainFeatures.insert(.nounGenitiveChain)
            if candParses.contains(where: { $0.cases.contains(.gent) }) {
                return MorphAgreementResult(
                    score: clamp(0.08),
                    confidence: 0.60,
                    isAmbiguous: true,
                    reason: .nounGenitiveChain,
                    features: chainFeatures
                )
            }
            if candParses.contains(where: { $0.cases.contains(.datv) || $0.cases.contains(.ablt) }) {
                return .neutral(.neutralAmbiguous, isAmbiguous: true, features: chainFeatures)
            }
            return MorphAgreementResult(
                score: clamp(-0.06),
                confidence: 0.55,
                isAmbiguous: true,
                reason: .nounGenitiveMismatch,
                features: chainFeatures
            )
        }

        // 8. Neutral fallback when no clear local grammatical constraint applies.
        return .neutral(.neutralAmbiguous, isAmbiguous: candIsHomonymous || w1IsHomonymous, features: features)
    }

    // MARK: - Rule Evaluators

    private func evaluateAdjNoun(
        w1Key: String,
        w1AdjParses: [MorphParse],
        w2: ContextToken?,
        candNounParses: [MorphParse],
        candIsHomonymous: Bool,
        w1IsHomonymous: Bool,
        baseFeatures: MorphAgreementFeatures
    ) -> MorphAgreementResult {
        var features = baseFeatures
        features.insert(.adjNoun)

        // Check if w2 is a preposition refining w1's case.
        if let w2, let prepSpec = Self.prepositionTable[w2.key] {
            features.insert(.prepNoun)
            if prepSpec.isMultiCase {
                features.insert(.multiCasePreposition)
            }
            var refinedAdj = w1AdjParses.filter { !$0.cases.intersection(prepSpec.cases).isEmpty }
            // If exact w1 has zero overlap with w2's governed cases (e.g. "о всем" where "всем" is ablt/datv
            // while "всём" is loct), check е->ё variants of w1 without modifying typed text.
            if refinedAdj.isEmpty && !w1Key.contains("ё") {
                let yoParses = morphologicalAnalysis(for: w1Key, includeYoVariants: true)
                    .filter { ($0.pos == .adjFull || $0.pos == .participle) && !$0.cases.intersection(prepSpec.cases).isEmpty }
                if !yoParses.isEmpty {
                    refinedAdj = yoParses
                    features.insert(.yoFallbackUsed)
                }
            }
            if !refinedAdj.isEmpty {
                features.insert(.prepDisambiguated)
                let agrees = refinedAdj.contains { adj in
                    let allowedCases = adj.cases.intersection(prepSpec.cases)
                    return candNounParses.contains { noun in
                        Self.adjAgreesWithNoun(adj: adj, noun: noun, restrictedCases: allowedCases)
                    }
                }
                let rawScore: Double
                let reason: MorphAgreementReason
                if agrees {
                    rawScore = prepSpec.isMultiCase ? 0.28 : 0.32
                    reason = .prepAdjNounAgreement
                } else {
                    rawScore = -0.22
                    reason = .prepAdjNounMismatch
                }
                let damp = candIsHomonymous ? 0.85 : 1.0
                return MorphAgreementResult(
                    score: clamp(rawScore * damp),
                    confidence: candIsHomonymous ? 0.78 : 0.94,
                    isAmbiguous: candIsHomonymous,
                    reason: reason,
                    features: features
                )
            }
        }

        // Check if w2 is a genitive governor refining w1 (e.g. "нет новых предлож...", "нет нового предлож...").
        if let w2, w2.parses.contains(where: \.isGenitiveGovernor) {
            features.insert(.genitiveGovernor)
            let genAdj = w1AdjParses.filter { $0.cases.contains(.gent) }
            if !genAdj.isEmpty {
                let agrees = genAdj.contains { adj in
                    candNounParses.contains { noun in
                        Self.adjAgreesWithNoun(adj: adj, noun: noun, restrictedCases: .gent)
                    }
                }
                let rawScore = agrees ? 0.30 : -0.22
                let damp = candIsHomonymous ? 0.85 : 1.0
                return MorphAgreementResult(
                    score: clamp(rawScore * damp),
                    confidence: candIsHomonymous ? 0.78 : 0.92,
                    isAmbiguous: candIsHomonymous,
                    reason: agrees ? .adjNounAgreement : .adjNounMismatch,
                    features: features
                )
            }
        }

        // Direct w1 ADJF/PRTF + candidate NOUN agreement.
        let agrees = w1AdjParses.contains { adj in
            candNounParses.contains { noun in
                Self.adjAgreesWithNoun(adj: adj, noun: noun, restrictedCases: nil)
            }
        }

        let ambiguous = candIsHomonymous || w1IsHomonymous
        let damp = ambiguous ? 0.85 : 1.0
        let rawScore = agrees ? 0.24 : -0.18
        return MorphAgreementResult(
            score: clamp(rawScore * damp),
            confidence: ambiguous ? 0.72 : 0.88,
            isAmbiguous: ambiguous,
            reason: agrees ? .adjNounAgreement : .adjNounMismatch,
            features: features
        )
    }

    private func evaluatePrepNominal(
        prepSpec: PrepositionSpec,
        candNominal: [MorphParse],
        candIsHomonymous: Bool,
        baseFeatures: MorphAgreementFeatures
    ) -> MorphAgreementResult {
        var features = baseFeatures
        features.insert(.prepNoun)
        if prepSpec.isMultiCase {
            features.insert(.multiCasePreposition)
        }

        let matching = candNominal.filter { !$0.cases.intersection(prepSpec.cases).isEmpty }
        if !matching.isEmpty {
            if prepSpec.isMultiCase {
                // Multi-case preposition: keep all governed cases non-negative & ambiguous.
                // When a preposition has an overwhelming primary case (e.g. 'о' -> loct, 'по' -> datv),
                // give a gentle preference to the primary case while keeping rare valid cases >= 0.
                let scoreValue: Double
                if !prepSpec.primaryCases.isEmpty {
                    let matchesPrimary = matching.contains { !$0.cases.intersection(prepSpec.primaryCases).isEmpty }
                    scoreValue = matchesPrimary ? 0.14 : 0.04
                } else {
                    scoreValue = 0.08
                }
                return MorphAgreementResult(
                    score: clamp(scoreValue),
                    confidence: 0.45,
                    isAmbiguous: true,
                    reason: .prepNounAmbiguousCompatible,
                    features: features
                )
            } else {
                let damp = candIsHomonymous ? 0.85 : 1.0
                return MorphAgreementResult(
                    score: clamp(0.20 * damp),
                    confidence: candIsHomonymous ? 0.72 : 0.86,
                    isAmbiguous: candIsHomonymous,
                    reason: .prepNounAgreement,
                    features: features
                )
            }
        } else {
            let basePenalty = prepSpec.isMultiCase ? -0.14 : -0.18
            let damp = candIsHomonymous ? 0.75 : 1.0
            return MorphAgreementResult(
                score: clamp(basePenalty * damp),
                confidence: prepSpec.isMultiCase ? 0.65 : 0.82,
                isAmbiguous: prepSpec.isMultiCase || candIsHomonymous,
                reason: .prepNounMismatch,
                features: features
            )
        }
    }

    private func evaluateGenitiveGovernor(
        candNominal: [MorphParse],
        candIsHomonymous: Bool,
        baseFeatures: MorphAgreementFeatures
    ) -> MorphAgreementResult {
        var features = baseFeatures
        features.insert(.genitiveGovernor)

        let genParses = candNominal.filter { $0.cases.contains(.gent) }
        if !genParses.isEmpty {
            // Unambiguous plural genitive (e.g. "нет предложений", "много вопросов") scores above
            // syncretic/ambiguous singular genitive (e.g. "предложения" = sing gent | plur nomn/accs),
            // while both remain positive and non-genitive forms receive a soft penalty.
            let hasPlurGent = genParses.contains { $0.number.contains(.plur) }
            let unambiguousGen = genParses.count == candNominal.count
            var score = 0.12
            if hasPlurGent { score += 0.08 }
            if unambiguousGen { score += 0.04 }
            let ambiguous = candIsHomonymous || !unambiguousGen
            return MorphAgreementResult(
                score: clamp(score),
                confidence: ambiguous ? 0.70 : 0.88,
                isAmbiguous: ambiguous,
                reason: .genitiveGovernorAgreement,
                features: features
            )
        } else {
            let damp = candIsHomonymous ? 0.75 : 1.0
            return MorphAgreementResult(
                score: clamp(-0.18 * damp),
                confidence: candIsHomonymous ? 0.68 : 0.82,
                isAmbiguous: candIsHomonymous,
                reason: .genitiveGovernorMismatch,
                features: features
            )
        }
    }

    private func evaluateSubjectVerb(
        subjectParses: [MorphParse],
        candFiniteVerbs: [MorphParse],
        candIsHomonymous: Bool,
        baseFeatures: MorphAgreementFeatures
    ) -> MorphAgreementResult {
        var features = baseFeatures
        features.insert(.subjectVerb)

        let nomSubjects = subjectParses.filter {
            ($0.pos == .pronoun || $0.pos == .noun) && $0.cases.contains(.nomn)
        }
        guard !nomSubjects.isEmpty else {
            return .neutral(.neutralAmbiguous, isAmbiguous: true, features: features)
        }

        let agrees = nomSubjects.contains { subj in
            candFiniteVerbs.contains { verb in
                Self.subjectAgreesWithVerb(subject: subj, verb: verb)
            }
        }

        let subjIsPureNom = subjectParses.allSatisfy {
            ($0.pos == .pronoun || $0.pos == .noun) && $0.cases.contains(.nomn)
        }
        let ambiguous = candIsHomonymous || !subjIsPureNom

        if agrees {
            let damp = ambiguous ? 0.85 : 1.0
            return MorphAgreementResult(
                score: clamp(0.18 * damp),
                confidence: ambiguous ? 0.70 : 0.85,
                isAmbiguous: ambiguous,
                reason: .subjectVerbAgreement,
                features: features
            )
        } else {
            // If candidate also has a non-verb parse (e.g. noun) and subject isn't purely nominative,
            // stay conservative and avoid over-penalizing.
            if candIsHomonymous && !subjIsPureNom {
                return .neutral(.neutralAmbiguous, isAmbiguous: true, features: features)
            }
            let damp = ambiguous ? 0.75 : 1.0
            return MorphAgreementResult(
                score: clamp(-0.16 * damp),
                confidence: ambiguous ? 0.65 : 0.80,
                isAmbiguous: ambiguous,
                reason: .subjectVerbMismatch,
                features: features
            )
        }
    }

    // MARK: - Grammatical Compatibility Predicates

    private static func adjAgreesWithNoun(adj: MorphParse, noun: MorphParse, restrictedCases: MorphCase?) -> Bool {
        let sharedNum = adj.number.intersection(noun.number)
        guard !sharedNum.isEmpty else { return false }

        let adjCases = restrictedCases.map { adj.cases.intersection($0) } ?? adj.cases
        let sharedCases = adjCases.intersection(noun.cases)
        guard !sharedCases.isEmpty else { return false }

        if sharedNum.contains(.plur) {
            // Plural gender is neutralized in Russian; check animacy only if accs is the sole shared case.
            if sharedCases == .accs, !adj.animacy.isEmpty, !noun.animacy.isEmpty {
                return !adj.animacy.intersection(noun.animacy).isEmpty
            }
            return true
        }

        // Singular requires gender agreement (when both specify gender).
        if !adj.gender.isEmpty && !noun.gender.isEmpty {
            guard !adj.gender.intersection(noun.gender).isEmpty else { return false }
        }
        if sharedCases == .accs && noun.gender.contains(.masc), !adj.animacy.isEmpty, !noun.animacy.isEmpty {
            return !adj.animacy.intersection(noun.animacy).isEmpty
        }
        return true
    }

    private static func subjectAgreesWithVerb(subject: MorphParse, verb: MorphParse) -> Bool {
        let sharedNum = subject.number.intersection(verb.number)
        guard !sharedNum.isEmpty else { return false }

        if verb.verbTense == .past {
            if sharedNum.contains(.plur) {
                return true
            }
            // Singular past verb agrees in gender with singular subject.
            if !subject.gender.isEmpty && !verb.gender.isEmpty {
                return !subject.gender.intersection(verb.gender).isEmpty
            }
            return true
        }

        // Non-past finite verb agrees in number + person.
        if verb.verbPerson != .none {
            let subjectPerson: MorphVerbPerson = (subject.pos == .pronoun && subject.verbPerson != .none)
                ? subject.verbPerson
                : .third
            return subjectPerson == verb.verbPerson
        }
        return true
    }

    private static func hasNominativeSubject(_ parses: [MorphParse]) -> Bool {
        parses.contains { ($0.pos == .pronoun || $0.pos == .noun) && $0.cases.contains(.nomn) }
    }

    // These classes constrain a model's choice. They never generate a suggestion.
    private static let requestActions: Set<String> = [
        "узнать", "уточнить", "обсудить", "спросить", "предложить", "попросить",
        "помочь", "подсказать", "объяснить", "рассказать", "проверить", "подтвердить",
        "получить", "отправить", "прислать", "согласовать", "перенести", "заказать",
    ]
    private static let transferVerbs: Set<String> = [
        "отправить", "отправлять", "прислать", "присылать", "передать", "передавать",
        "направить", "направлять", "переслать", "пересылать", "выслать", "высылать",
    ]
    private static let transferObjects: Set<String> = [
        "письмо", "сообщение", "документ", "ссылка", "файл", "фотография", "отчёт",
        "ответ", "материал", "счёт", "договор", "копия", "приглашение", "заявка", "информация",
    ]

    func supportsCorrespondenceWord(_ word: String, before text: String) -> Bool {
        guard isAvailable, Self.isRussianLowercaseWord(word), text.last == " " else { return false }
        let line = String(text.suffix(160).reversed().prefix { !$0.isNewline }.reversed())
        let tail = line.split(whereSeparator: \.isWhitespace).suffix(3).map { $0.lowercased() }
        guard tail.count >= 2 else { return false }
        let last = tail[tail.count - 1], previous = tail[tail.count - 2]
        func hasVerb(_ form: String, lemma: String) -> Bool {
            morphologicalAnalysis(for: form).contains { $0.pos == .verb && $0.lemma == lemma }
        }
        if Self.requestActions.contains(word) {
            guard morphologicalAnalysis(for: word).contains(where: { $0.pos == .infinitive }) else { return false }
            if last == "бы" { return hasVerb(previous, lemma: "хотеть") }
            return tail.count == 3 && previous == "бы" && ["вы", "ты"].contains(last)
                && hasVerb(tail[0], lemma: "мочь")
        }
        if ["о", "об"].contains(last), hasVerb(previous, lemma: "договориться") {
            return morphologicalAnalysis(for: word).contains {
                $0.pos == .noun && $0.cases.contains(.loct)
                    && ["встреча", "перенос", "срок", "цена", "сотрудничество", "дата", "время"].contains($0.lemma)
            }
        }
        return Self.isTransfer(verb: morphologicalAnalysis(for: previous), recipient: morphologicalAnalysis(for: last),
                               object: morphologicalAnalysis(for: word))
    }

    private static func isTransfer(verb: [MorphParse], recipient: [MorphParse], object: [MorphParse]) -> Bool {
        recipient.contains { $0.pos == .pronoun && $0.cases.contains(.datv) }
            && verb.contains { ($0.pos == .verb || $0.pos == .infinitive) && transferVerbs.contains($0.lemma) }
            && object.contains { $0.pos == .noun && $0.cases.contains(.accs) && transferObjects.contains($0.lemma) }
    }

    private static func isInfinitiveGovernor(_ parses: [MorphParse]) -> Bool {
        parses.contains { parse in
            if parse.lemma == "быть" && parse.pos == .verb && parse.verbTense == .futr && parse.verbMood == .indicative {
                return true
            }
            if Self.infinitiveModalLemmas.contains(parse.lemma) &&
                (parse.pos == .verb || parse.pos == .predicative || parse.pos == .adjShort) {
                return true
            }
            return false
        }
    }

    private static func isCrossPOSAmbiguous(_ parses: [MorphParse]) -> Bool {
        guard parses.count >= 2 else { return false }
        let firstPos = parses[0].pos
        return parses.contains { $0.pos != firstPos }
    }

    private func clamp(_ value: Double) -> Double {
        max(-Self.maxAdjustment, min(Self.maxAdjustment, value))
    }

    // MARK: - Context Token Extraction & Character Classifiers

    private struct ContextToken {
        let key: String
        let parses: [MorphParse]
        let hadOpeningBoundary: Bool
    }

    private func extractContextToken(_ raw: String, isSentenceInitial: Bool) -> ContextToken? {
        guard let lastChar = raw.last, !Self.boundaryPunctuation.contains(lastChar) else {
            return nil
        }
        let strippedLeft = raw.drop(while: { Self.openingPunctuation.contains($0) })
        let hadOpening = strippedLeft.count < raw.count
        let token = String(strippedLeft)
        guard !token.isEmpty else { return nil }

        // Mid-sentence TitleCase token (e.g. "Петрову", "Иванова") -> proper noun boundary.
        if !isSentenceInitial && Self.isTitleCaseCyrillic(token) {
            return nil
        }

        let key = token.lowercased()
        guard Self.isRussianLowercaseWord(key) else { return nil }
        let dictParses = morphologicalAnalysis(for: key)
        if !dictParses.isEmpty {
            guard !dictParses.allSatisfy(\.isProper) else { return nil }
            return ContextToken(key: key, parses: dictParses, hadOpeningBoundary: hadOpening)
        }
        // Conservative OOV fallback for unambiguous Russian derived adjective/participle forms in context
        // (e.g. "отсканированную", "плетёной", "асинхронного") without ever matching arbitrary neologisms.
        let inferred = Self.inferOOVContextAdjectiveParses(for: key)
        guard !inferred.isEmpty else { return nil }
        return ContextToken(key: key, parses: inferred, hadOpeningBoundary: hadOpening)
    }

    private static func inferOOVContextAdjectiveParses(for key: String) -> [MorphParse] {
        guard key.count >= 7 else { return [] }
        // Match only unambiguous productive Russian adjectival/participle stems + case endings.
        // Avoid bare "-ой/-ую/-ые" on arbitrary stems so nouns/verbs/neologisms never false-trigger.
        let hardEndings: [(String, UInt32)] = [
            ("ую", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase.accs.rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender.femn.rawValue) << 12)),
            ("ой", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase([.gent, .datv, .ablt, .loct]).rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender.femn.rawValue) << 12)),
            ("ая", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase.nomn.rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender.femn.rawValue) << 12)),
            ("ое", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase([.nomn, .accs]).rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender.neut.rawValue) << 12)),
            ("ые", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase([.nomn, .accs]).rawValue) << 4) | (UInt32(MorphNumber.plur.rawValue) << 10)),
            ("ие", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase([.nomn, .accs]).rawValue) << 4) | (UInt32(MorphNumber.plur.rawValue) << 10)),
            ("ый", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase([.nomn, .accs]).rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender.masc.rawValue) << 12)),
            ("ий", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase([.nomn, .accs]).rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender.masc.rawValue) << 12)),
            ("ого", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase.gent.rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender([.masc, .neut]).rawValue) << 12)),
            ("ому", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase.datv.rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender([.masc, .neut]).rawValue) << 12)),
            ("ом", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase.loct.rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender([.masc, .neut]).rawValue) << 12)),
            ("ым", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase.ablt.rawValue) << 4) | (UInt32(MorphNumber.sing.rawValue) << 10) | (UInt32(MorphGender([.masc, .neut]).rawValue) << 12)),
            ("ых", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase([.gent, .loct]).rawValue) << 4) | (UInt32(MorphNumber.plur.rawValue) << 10)),
            ("их", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase([.gent, .loct]).rawValue) << 4) | (UInt32(MorphNumber.plur.rawValue) << 10)),
            ("ыми", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase.ablt.rawValue) << 4) | (UInt32(MorphNumber.plur.rawValue) << 10)),
            ("ими", (UInt32(MorphPOS.adjFull.rawValue)) | (UInt32(MorphCase.ablt.rawValue) << 4) | (UInt32(MorphNumber.plur.rawValue) << 10)),
        ]
        let adjStemSuffixes = ["анн", "енн", "ённ", "ск", "чн", "тн", "ён"]
        for (ending, packed) in hardEndings {
            if key.hasSuffix(ending) {
                let stem = key.dropLast(ending.count)
                if stem.count >= 4 && adjStemSuffixes.contains(where: { stem.hasSuffix($0) }) {
                    return [MorphParse(lemma: key, lemmaId: 0, packedTag: packed, matchedViaYoFallback: false)]
                }
            }
        }
        return []
    }

    private func classifyContextRejection(_ raw: String, isSentenceInitial: Bool) -> MorphAgreementResult {
        guard let lastChar = raw.last else {
            return .neutral(.insufficientContext)
        }
        if Self.boundaryPunctuation.contains(lastChar) {
            return .neutral(.punctuationBoundary)
        }
        let token = String(raw.drop(while: { Self.openingPunctuation.contains($0) }))
        if token.isEmpty {
            return .neutral(.punctuationBoundary)
        }
        if !isSentenceInitial && Self.isTitleCaseCyrillic(token) {
            return .neutral(.properNoun)
        }
        let key = token.lowercased()
        if !Self.isRussianLowercaseWord(key) {
            return .neutral(.nonRussianContext)
        }
        let parses = morphologicalAnalysis(for: key)
        if parses.isEmpty {
            return .neutral(.unknownContext)
        }
        return .neutral(.properNoun)
    }

    private static func isRussianLowercaseWord(_ word: String) -> Bool {
        guard !word.isEmpty else { return false }
        return word.unicodeScalars.allSatisfy { scalar in
            (0x0430...0x044F).contains(scalar.value) || scalar.value == 0x0451 // а..я or ё
        }
    }

    private static func isTitleCaseCyrillic(_ word: String) -> Bool {
        let scalars = Array(word.unicodeScalars)
        guard scalars.count >= 2 else { return false }
        let first = scalars[0].value
        let isFirstUpper = (0x0410...0x042F).contains(first) || first == 0x0401 // А..Я or Ё
        guard isFirstUpper else { return false }
        let hasLowerAfter = scalars.dropFirst().contains { (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 }
        return hasLowerAfter
    }
}
