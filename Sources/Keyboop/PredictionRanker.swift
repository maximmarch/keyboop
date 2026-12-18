import Foundation

/// Stage 4 Unified Candidate Ranker, Russian Morphology Wiring, and Display Stability Engine.
///
/// Pure Swift + Foundation, `Sendable`, compatible with Apple Silicon (macOS 14+) and Intel (macOS 13+).
/// Shared by both the live application and offline evaluation without performing any I/O, AX reads,
/// or network calls.
enum PredictionRanker {

    /// Locked Stage 4.5 ranker version identifier (calibrated on v2/calibration.json before Holdout v3).
    static let version = "stage4.5-ranker-v2-locked"

    // MARK: - Core Data Types (Task 4.1)

    enum Task: String, Equatable, Hashable, Sendable, CaseIterable {
        case completion
        case nextWord
    }

    struct ContextSupport: Equatable, Hashable, Sendable {
        /// 0 = none, 1 = one-word (bigram), 2 = two-word (trigram).
        let contextOrder: Int
        let corpusFrequency: Int?
        let totalObserved: Int
        let observedContinuations: Int
        let publishedShare: Double?
        let marginOverSecond: Int?
        let relativeMargin: Double?
        let isManual: Bool
        let isSinglePublishedObservation: Bool
        let bothOrdersAgree: Bool

        init(
            contextOrder: Int,
            corpusFrequency: Int? = nil,
            totalObserved: Int = 0,
            observedContinuations: Int = 0,
            publishedShare: Double? = nil,
            marginOverSecond: Int? = nil,
            relativeMargin: Double? = nil,
            isManual: Bool = false,
            isSinglePublishedObservation: Bool = false,
            bothOrdersAgree: Bool = false
        ) {
            self.contextOrder = max(0, contextOrder)
            self.corpusFrequency = corpusFrequency
            self.totalObserved = max(0, totalObserved)
            self.observedContinuations = max(0, observedContinuations)
            self.publishedShare = publishedShare
            self.marginOverSecond = marginOverSecond
            self.relativeMargin = relativeMargin
            self.isManual = isManual
            self.isSinglePublishedObservation = isSinglePublishedObservation
            self.bothOrdersAgree = bothOrdersAgree
        }

        init(nextWordCandidate: NextWordIndex.Candidate, bothOrdersAgree: Bool = false) {
            self.contextOrder = nextWordCandidate.contextOrder.rawValue
            self.corpusFrequency = nextWordCandidate.frequency
            self.totalObserved = nextWordCandidate.totalObservedFrequency
            self.observedContinuations = nextWordCandidate.observedContinuations
            self.publishedShare = nextWordCandidate.publishedShare
            self.marginOverSecond = nextWordCandidate.marginOverSecond
            self.relativeMargin = nextWordCandidate.relativeMarginOverSecond
            self.isManual = nextWordCandidate.isManual
            self.isSinglePublishedObservation = nextWordCandidate.isSinglePublishedObservation
            self.bothOrdersAgree = bothOrdersAgree
        }
    }

    struct CompletionWeights: Equatable, Hashable, Sendable {
        let primary: Int
        let auxiliary: Int
        let hasPrimary: Bool
        let hasAuxiliary: Bool
        let isRankedScale: Bool

        init(
            primary: Int,
            auxiliary: Int = 0,
            hasPrimary: Bool = true,
            hasAuxiliary: Bool = false,
            isRankedScale: Bool = false
        ) {
            self.primary = max(0, primary)
            self.auxiliary = max(0, auxiliary)
            self.hasPrimary = hasPrimary
            self.hasAuxiliary = hasAuxiliary
            self.isRankedScale = isRankedScale
        }

        init(completionCandidate: WordCompletionIndex.Candidate) {
            self.primary = max(0, completionCandidate.primaryWeight)
            self.auxiliary = max(0, completionCandidate.auxiliaryWeight)
            self.hasPrimary = completionCandidate.hasPrimaryWeight
            self.hasAuxiliary = completionCandidate.hasAuxiliaryWeight
            self.isRankedScale = completionCandidate.isRankedScale
        }
    }

    struct ModelScore: Equatable, Hashable, Sendable {
        let calibratedProbability: Double?
        let logProbability: Double?
        let meanLogProb: Double?
        let lengthNormalizedProb: Double?
        let firstContentTokenProb: Double?
        let minTokenProb: Double?
        let tokenCount: Int?
        let marginOverSecond: Double?
        let latencyMS: Double?
        let profile: String?

        // A one-nat gap means the selected opening token is at least
        // e times as likely as the runner-up. Still require a grammatical
        // match for the entire word at both admission and scoring.
        var hasClearOpeningToken: Bool {
            guard profile == "calibrated-qwen3-0.6b-base",
                  let gap = marginOverSecond, gap.isFinite, gap >= 1,
                  let p = lengthNormalizedProb, p >= 0.16,
                  let weakest = minTokenProb, weakest >= 0.09 else { return false }
            return true
        }

        init(
            calibratedProbability: Double? = nil,
            logProbability: Double? = nil,
            meanLogProb: Double? = nil,
            lengthNormalizedProb: Double? = nil,
            firstContentTokenProb: Double? = nil,
            minTokenProb: Double? = nil,
            tokenCount: Int? = nil,
            marginOverSecond: Double? = nil,
            latencyMS: Double? = nil,
            profile: String? = nil
        ) {
            self.calibratedProbability = calibratedProbability
            self.logProbability = logProbability
            self.meanLogProb = meanLogProb ?? logProbability
            self.lengthNormalizedProb = lengthNormalizedProb
            self.firstContentTokenProb = firstContentTokenProb
            self.minTokenProb = minTokenProb
            self.tokenCount = tokenCount
            self.marginOverSecond = marginOverSecond
            self.latencyMS = latencyMS
            self.profile = profile
        }

        /// Shared model-aware calibration from real token logprobs.
        /// Never invents a fake probability when logprobs are missing or invalid.
        static func calibrated(
            meanLogProb: Double?,
            firstContentTokenProb: Double? = nil,
            minTokenProb: Double? = nil,
            tokenCount: Int? = nil,
            marginOverSecond: Double? = nil,
            modelID: String?,
            task: Task,
            confidenceThreshold: Double? = nil,
            latencyMS: Double? = nil,
            profile: String? = nil
        ) -> ModelScore {
            guard let meanLP = meanLogProb, meanLP.isFinite, meanLP <= 0 else {
                return ModelScore(
                    calibratedProbability: nil,
                    logProbability: nil,
                    meanLogProb: nil,
                    lengthNormalizedProb: nil,
                    firstContentTokenProb: nil,
                    minTokenProb: nil,
                    tokenCount: tokenCount,
                    marginOverSecond: nil,
                    latencyMS: latencyMS,
                    profile: profile
                )
            }
            if let tokenCount, tokenCount <= 0 {
                return ModelScore(
                    calibratedProbability: nil,
                    logProbability: nil,
                    meanLogProb: nil,
                    lengthNormalizedProb: nil,
                    firstContentTokenProb: nil,
                    minTokenProb: nil,
                    tokenCount: 0,
                    marginOverSecond: nil,
                    latencyMS: latencyMS,
                    profile: profile
                )
            }
            let lengthNorm = min(1.0, max(0.0, exp(min(0.0, meanLP))))
            let cleanFirst = firstContentTokenProb.flatMap { $0.isFinite ? min(1.0, max(0.0, $0)) : nil }
            let cleanMin = minTokenProb.flatMap { $0.isFinite ? min(1.0, max(0.0, $0)) : nil }
            let cleanMargin = marginOverSecond.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }

            let blended: Double
            switch (cleanFirst, cleanMin) {
            case let (f?, m?):
                blended = 0.70 * lengthNorm + 0.15 * f + 0.15 * m
            case let (f?, nil):
                blended = 0.80 * lengthNorm + 0.20 * f
            case let (nil, m?):
                blended = 0.80 * lengthNorm + 0.20 * m
            case (nil, nil):
                blended = lengthNorm
            }

            let threshold = min(0.98, max(0.05, confidenceThreshold ?? defaultThreshold(modelID: modelID, task: task)))
            // Smooth monotonic calibration anchored at `threshold` -> 0.50:
            // - Below threshold: compressed into [0.0, 0.50) so weak model outputs never displace strong dictionary candidates.
            // - Above threshold: rises smoothly into [0.50, 0.94] preserving strict ranking order across distinct logprobs.
            let baseCalibrated: Double
            if blended <= threshold {
                let ratio = blended / threshold
                baseCalibrated = 0.50 * pow(ratio, 1.35)
            } else {
                let above = (blended - threshold) / max(1e-6, 1.0 - threshold)
                baseCalibrated = 0.50 + 0.44 * pow(above, 0.85)
            }
            let marginBoost: Double
            if let cleanMargin {
                // Logprob gap of ~2.0+ nats (~7x odds over 2nd token) adds up to +0.04.
                marginBoost = 0.04 * min(1.0, cleanMargin / 2.0)
            } else {
                marginBoost = 0.0
            }
            let finalCalibrated = min(0.98, max(0.0, baseCalibrated + marginBoost))
            return ModelScore(
                calibratedProbability: finalCalibrated,
                logProbability: meanLP,
                meanLogProb: meanLP,
                lengthNormalizedProb: lengthNorm,
                firstContentTokenProb: cleanFirst,
                minTokenProb: cleanMin,
                tokenCount: tokenCount,
                marginOverSecond: cleanMargin,
                latencyMS: latencyMS,
                profile: profile
            )
        }

        fileprivate static func defaultThreshold(modelID: String?, task: Task) -> Double {
            switch modelID {
            case "qwen3-0.6b-base":
                return task == .completion ? 0.44 : 0.65
            case "qwen3-1.7b-base":
                return task == .completion ? 0.57 : 0.65
            case "qwen3.5-0.8b-base":
                return task == .completion ? 0.35 : 0.55
            case "gemma-4-e2b-it":
                return task == .completion ? 0.95 : 0.93
            default:
                return task == .completion ? 0.55 : 0.65
            }
        }

        /// Clamped [0, 1] effective score, safe against NaN / Infinity.
        var effectiveScore: Double? {
            if let p = calibratedProbability, p.isFinite {
                return min(1.0, max(0.0, p))
            }
            if let lp = meanLogProb ?? logProbability, lp.isFinite, lp <= 0 {
                return min(1.0, max(0.0, exp(min(0.0, lp))))
            }
            return nil
        }
    }

    /// Unfiltered input candidate arriving from any source (dictionary, next-word phrases,
    /// learned history, protected references, or local model).
    struct RawCandidate: Equatable, Hashable, Sendable {
        let insertionSuffix: String
        let fullForm: String
        let task: Task
        let sources: [PredictionDecision.Origin]
        let contextSupport: ContextSupport?
        let completionWeights: CompletionWeights?
        let modelScore: ModelScore?
        let historyScore: Double?
        let isProtected: Bool?

        init(
            insertionSuffix: String,
            fullForm: String,
            task: Task,
            sources: [PredictionDecision.Origin],
            contextSupport: ContextSupport? = nil,
            completionWeights: CompletionWeights? = nil,
            modelScore: ModelScore? = nil,
            historyScore: Double? = nil,
            isProtected: Bool? = nil
        ) {
            self.insertionSuffix = insertionSuffix
            self.fullForm = fullForm
            self.task = task
            self.sources = sources
            self.contextSupport = contextSupport
            self.completionWeights = completionWeights
            self.modelScore = modelScore
            self.historyScore = historyScore
            self.isProtected = isProtected
        }
    }

    /// Normalized, validated, deduplicated candidate held in memory for ranking & utility scoring.
    struct Candidate: Equatable, Hashable, Sendable {
        let insertionSuffix: String
        let fullForm: String
        let task: Task
        /// Ordered deduplicated list of contributing origins, canonically sorted by `PredictionDecision.Origin.precedence`.
        let sources: [PredictionDecision.Origin]
        let contextSupport: ContextSupport?
        let completionWeights: CompletionWeights?
        let modelScore: ModelScore?
        let historyScore: Double?
        let visibleSuffix: String
        let visibleLength: Int
        let isProtected: Bool

        var primaryOrigin: PredictionDecision.Origin {
            sources.first ?? .frequencyDict
        }

        var hasMultiSourceCorroboration: Bool {
            sources.count >= 2
        }

        var firstWord: String {
            PredictionPhrase.firstChunk(fullForm).trimmingCharacters(in: .whitespaces)
        }
    }

    // MARK: - Pool Configuration & Candidate Pool (Task 4.1)

    enum FilterReason: String, Equatable, Hashable, Sendable {
        case emptySuffix
        case invalidCharacters
        case taskMismatch
        case shortPrefix
        case prefixRewriteViolation
        case exactMatch
        case completedWord
        case casingMismatch
        case shortSuffix
        case repeatedContextWord
        case lengthDisabled
        case zeroVisibleLength
    }

    struct PoolConfiguration: Equatable, Hashable, Sendable {
        var maxCandidates: Int = 8
        var reserveModelSlot: Bool = true
        var reserveHistorySlot: Bool = true
        var minPrefixLength: Int = 3
        var minCompletionSuffixLength: Int = 3
        var minProtectedSuffixLength: Int = 2
        var minNextWordLength: Int = 2
        var rejectWhenPrefixIsCompletedWord: Bool = false

        static let compact3 = PoolConfiguration(maxCandidates: 3)
        static let balanced5 = PoolConfiguration(maxCandidates: 5)
        static let full8 = PoolConfiguration(maxCandidates: 8)
        /// Locked Stage 4 calibrated pool configuration (Task 4.1 & 4.3).
        static let calibrated = PoolConfiguration(
            maxCandidates: 8,
            reserveModelSlot: true,
            reserveHistorySlot: true,
            minPrefixLength: 3,
            minCompletionSuffixLength: 2,
            minProtectedSuffixLength: 2,
            minNextWordLength: 2,
            rejectWhenPrefixIsCompletedWord: false
        )
    }

    struct RankContext: Equatable, Hashable, Sendable {
        let before: String
        let prefix: String
        let task: Task
        let leftContextWordsOverride: [String]?
        let lengthMode: PredictionLength
        let maxVisibleCharacters: Int?
        let modelEnabled: Bool
        let historyAllowed: Bool
        let prefixIsCompletedWord: Bool
        let isForbidden: Bool
        let timelinessProbability: Double

        init(
            before: String,
            prefix: String,
            task: Task,
            leftContextWords: [String]? = nil,
            lengthMode: PredictionLength = .phrase,
            maxVisibleCharacters: Int? = nil,
            modelEnabled: Bool = true,
            historyAllowed: Bool = true,
            prefixIsCompletedWord: Bool = false,
            isForbidden: Bool = false,
            timelinessProbability: Double = 1.0
        ) {
            self.before = before
            self.prefix = prefix
            self.task = task
            self.leftContextWordsOverride = leftContextWords
            self.lengthMode = lengthMode
            self.maxVisibleCharacters = maxVisibleCharacters
            self.modelEnabled = modelEnabled
            self.historyAllowed = historyAllowed
            self.prefixIsCompletedWord = prefixIsCompletedWord
            self.isForbidden = isForbidden
            self.timelinessProbability = timelinessProbability
        }

        /// Extracts left context tokens preceding the current word/caret for morphological analysis,
        /// preserving punctuation attached to tokens so `RussianMorphology` respects clause boundaries.
        var leftContextWords: [String] {
            if let override = leftContextWordsOverride {
                return override
            }
            let normalized = before.replacingOccurrences(of: "\u{00A0}", with: " ")
            let preceding: Substring
            switch task {
            case .completion:
                let normPrefix = prefix.precomposedStringWithCanonicalMapping
                let normBefore = normalized.precomposedStringWithCanonicalMapping
                if !normPrefix.isEmpty && normBefore.count >= normPrefix.count {
                    preceding = normBefore.dropLast(normPrefix.count)
                } else {
                    preceding = normBefore[...]
                }
            case .nextWord:
                preceding = normalized[...]
            }
            return preceding.split(whereSeparator: \.isWhitespace).map(String.init)
        }
    }

    struct CandidatePool: Equatable, Sendable {
        let candidates: [Candidate]
        let rawInputCount: Int
        let filteredOutCount: Int
        let filteredReasons: [FilterReason: Int]
        let mergedDuplicateCount: Int
        let evictedCount: Int
        let evictedCandidates: [Candidate]
        let reservedModelSlotUsed: Bool
        let reservedHistorySlotUsed: Bool

        /// Measures recall loss across pool caps (e.g., K = 3, 5, 8) without persisting text.
        func recallLost(expectedFullForm: String) -> Bool {
            let expectedKey = expectedFullForm.precomposedStringWithCanonicalMapping.lowercased()
            let retained = candidates.contains {
                $0.fullForm.precomposedStringWithCanonicalMapping.lowercased() == expectedKey
            }
            if retained { return false }
            return evictedCandidates.contains {
                $0.fullForm.precomposedStringWithCanonicalMapping.lowercased() == expectedKey
            }
        }

        /// Builds the candidate pool strictly in order:
        /// 1) Filter invalid/forbidden candidates (never rewrite typed prefix, suffix-only, casing/min-length).
        /// 2) Deduplicate identical effective insertions without losing proper casing or 'ё' spelling.
        /// 3) Apply deterministic cap (3/5/8) with reserved slots for enabled model & allowed history.
        static func build(
            from rawCandidates: [RawCandidate],
            context: RankContext,
            config: PoolConfiguration = .full8,
            morphology: RussianMorphology? = nil,
            scoringConfig: ScoringConfiguration = .default
        ) -> CandidatePool {
            if context.isForbidden {
                return CandidatePool(
                    candidates: [],
                    rawInputCount: rawCandidates.count,
                    filteredOutCount: rawCandidates.count,
                    filteredReasons: [:],
                    mergedDuplicateCount: 0,
                    evictedCount: 0,
                    evictedCandidates: [],
                    reservedModelSlotUsed: false,
                    reservedHistorySlotUsed: false
                )
            }

            // Step 1: Filter invalid/forbidden candidates first.
            var valid: [Candidate] = []
            valid.reserveCapacity(rawCandidates.count)
            var filteredReasons: [FilterReason: Int] = [:]
            var filteredOut = 0

            let lastContextWordKey: String? = {
                guard context.task == .nextWord, let last = context.leftContextWords.last else { return nil }
                let trimmed = last.trimmingCharacters(in: CharacterSet(charactersIn: WordCompletionIndex.openingPunctuation + WordCompletionIndex.closingPunctuation))
                guard !trimmed.isEmpty else { return nil }
                return WordCompletionIndex.key(trimmed)
            }()

            for raw in rawCandidates {
                switch validateAndNormalize(raw, context: context, config: config, lastContextWordKey: lastContextWordKey) {
                case let .success(candidate):
                    valid.append(candidate)
                case let .failure(reason):
                    filteredOut += 1
                    filteredReasons[reason, default: 0] += 1
                }
            }

            // Step 2a: Exact NFC-lowercased deduplication (preserves casing e.g. Xcode vs xcode; order-invariant).
            var mergedCount = 0
            var byExactKey: [String: Candidate] = [:]
            byExactKey.reserveCapacity(valid.count)
            for candidate in valid {
                let key = "\(candidate.task.rawValue)|\(candidate.fullForm.precomposedStringWithCanonicalMapping.lowercased())"
                if let existing = byExactKey[key] {
                    byExactKey[key] = merge(existing, candidate)
                    mergedCount += 1
                } else {
                    byExactKey[key] = candidate
                }
            }

            var deduped = Array(byExactKey.values)

            // Step 2b: Safe 'ё'-preservation deduplication when morphology confirms the 'е'-only form is NOT
            // a distinct Russian wordform (e.g. "пришел" + "пришёл" -> "пришёл"), while NEVER merging
            // minimal pairs ("все"/"всё", "узнаем"/"узнаём") or proper names/surnames ("Селезнев"/"Селезнёв").
            if let morphology, morphology.isAvailable, deduped.count >= 2 {
                let (yoMerged, extraMerged) = deduplicateYoVariants(deduped, prefix: context.prefix, morphology: morphology)
                deduped = yoMerged
                mergedCount += extraMerged
            }

            // Step 3: Deterministic pre-cap ordering + slot reservation for model and history.
            let cap = max(0, config.maxCandidates)
            let preOrdered = sortDeterministically(deduped, scoringConfig: scoringConfig)

            if cap == 0 {
                return CandidatePool(
                    candidates: [],
                    rawInputCount: rawCandidates.count,
                    filteredOutCount: filteredOut,
                    filteredReasons: filteredReasons,
                    mergedDuplicateCount: mergedCount,
                    evictedCount: preOrdered.count,
                    evictedCandidates: preOrdered,
                    reservedModelSlotUsed: false,
                    reservedHistorySlotUsed: false
                )
            }

            if preOrdered.count <= cap {
                return CandidatePool(
                    candidates: preOrdered,
                    rawInputCount: rawCandidates.count,
                    filteredOutCount: filteredOut,
                    filteredReasons: filteredReasons,
                    mergedDuplicateCount: mergedCount,
                    evictedCount: 0,
                    evictedCandidates: [],
                    reservedModelSlotUsed: false,
                    reservedHistorySlotUsed: false
                )
            }

            var selected = Array(preOrdered.prefix(cap))
            var selectedKeys = Set(selected.map(canonicalIdentity))
            var reservedKeys: Set<String> = []
            var modelSlotUsed = false
            var historySlotUsed = false

            if config.reserveModelSlot && context.modelEnabled {
                if let bestModel = preOrdered.first(where: { $0.sources.contains(.localModel) }) {
                    let key = canonicalIdentity(bestModel)
                    if selectedKeys.contains(key) {
                        reservedKeys.insert(key)
                    } else if let evictIndex = evictableIndex(in: selected, excluding: reservedKeys) {
                        selectedKeys.remove(canonicalIdentity(selected[evictIndex]))
                        selected[evictIndex] = bestModel
                        selectedKeys.insert(key)
                        reservedKeys.insert(key)
                        modelSlotUsed = true
                    }
                }
            }

            if config.reserveHistorySlot && context.historyAllowed {
                if let bestHistory = preOrdered.first(where: { $0.sources.contains(.learnedHistory) }) {
                    let key = canonicalIdentity(bestHistory)
                    if selectedKeys.contains(key) {
                        reservedKeys.insert(key)
                    } else if let evictIndex = evictableIndex(in: selected, excluding: reservedKeys) {
                        selectedKeys.remove(canonicalIdentity(selected[evictIndex]))
                        selected[evictIndex] = bestHistory
                        selectedKeys.insert(key)
                        reservedKeys.insert(key)
                        historySlotUsed = true
                    }
                }
            }

            let finalSelected = sortDeterministically(selected, scoringConfig: scoringConfig)
            let finalKeys = Set(finalSelected.map(canonicalIdentity))
            let evicted = preOrdered.filter { !finalKeys.contains(canonicalIdentity($0)) }

            return CandidatePool(
                candidates: finalSelected,
                rawInputCount: rawCandidates.count,
                filteredOutCount: filteredOut,
                filteredReasons: filteredReasons,
                mergedDuplicateCount: mergedCount,
                evictedCount: evicted.count,
                evictedCandidates: evicted,
                reservedModelSlotUsed: modelSlotUsed,
                reservedHistorySlotUsed: historySlotUsed
            )
        }

        // MARK: - Pool Internals

        private enum ValidationResult {
            case success(Candidate)
            case failure(FilterReason)
        }

        private static func validateAndNormalize(
            _ raw: RawCandidate,
            context: RankContext,
            config: PoolConfiguration,
            lastContextWordKey: String?
        ) -> ValidationResult {
            guard raw.task == context.task else {
                return .failure(.taskMismatch)
            }

            let normSuffix = raw.insertionSuffix.precomposedStringWithCanonicalMapping
            let normFull = raw.fullForm.precomposedStringWithCanonicalMapping
            guard !normSuffix.isEmpty,
                  !normSuffix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .failure(.emptySuffix)
            }
            guard !containsForbiddenChars(normSuffix), !containsForbiddenChars(normFull) else {
                return .failure(.invalidCharacters)
            }

            let sortedSources = canonicalSources(raw.sources)
            let isProtected = (raw.isProtected == true) || sortedSources.contains(where: isProtectedOrigin)

            switch context.task {
            case .completion:
                let normPrefix = context.prefix.precomposedStringWithCanonicalMapping
                guard !normPrefix.isEmpty, normPrefix.count >= config.minPrefixLength else {
                    return .failure(.shortPrefix)
                }
                if context.prefixIsCompletedWord && config.rejectWhenPrefixIsCompletedWord && !isProtected {
                    return .failure(.completedWord)
                }
                // Never rewrite already-typed prefix letters (strict 'е' vs 'ё' preservation).
                let firstWordFull = PredictionPhrase.firstChunk(normFull).trimmingCharacters(in: .whitespaces)
                guard RussianMorphology.preservesTypedPrefix(prefix: normPrefix, candidate: firstWordFull) else {
                    return .failure(.prefixRewriteViolation)
                }
                // Suffix-only rule: fullForm must be strictly longer than prefix and its remainder must match insertionSuffix.
                guard normFull.count > normPrefix.count else {
                    return .failure(.exactMatch)
                }
                let expectedRemainder = String(normFull.dropFirst(normPrefix.count))
                guard expectedRemainder.lowercased() == normSuffix.lowercased() else {
                    return .failure(.prefixRewriteViolation)
                }
                // Also ensure no silent е/ё mismatch between remainder and suffix.
                guard expectedRemainder.lowercased() == normSuffix.lowercased() &&
                      expectedRemainder.count == normSuffix.count else {
                    return .failure(.prefixRewriteViolation)
                }
                // Casing rules for non-protected dictionary candidates.
                let prefixKey = normPrefix.lowercased()
                let isAllUpper = normPrefix == normPrefix.uppercased() && normPrefix != prefixKey
                let isAllLower = normPrefix == prefixKey
                let isTitleCase = !isAllUpper && !isAllLower && normPrefix.dropFirst() == prefixKey.dropFirst()

                if !isProtected {
                    if isAllUpper {
                        let firstChunkSuffix = PredictionPhrase.firstChunk(normSuffix)
                        guard firstChunkSuffix == firstChunkSuffix.uppercased() else {
                            return .failure(.casingMismatch)
                        }
                    } else if !isAllLower && !isTitleCase {
                        // Mixed-case prefix (e.g. "iPh"): non-protected candidate must match exact typed case.
                        guard normFull.hasPrefix(normPrefix) else {
                            return .failure(.casingMismatch)
                        }
                    }
                }

                // Minimum suffix length check.
                let minLen: Int
                if isProtected {
                    minLen = sortedSources.contains(.personalTerm) ? 1 : config.minProtectedSuffixLength
                } else {
                    minLen = config.minCompletionSuffixLength
                }
                guard normSuffix.count >= minLen else {
                    return .failure(.shortSuffix)
                }

            case .nextWord:
                let firstWord = PredictionPhrase.firstChunk(normFull).trimmingCharacters(in: .whitespaces)
                let minLen = isProtected ? 1 : config.minNextWordLength
                guard firstWord.count >= minLen else {
                    return .failure(.shortSuffix)
                }
                if !isProtected, let lastContextWordKey,
                   WordCompletionIndex.key(firstWord) == lastContextWordKey {
                    return .failure(.repeatedContextWord)
                }
            }

            if context.lengthMode == .disabled {
                return .failure(.lengthDisabled)
            }

            let visible = PredictionRanker.visibleSuffix(
                for: normSuffix,
                lengthMode: context.lengthMode,
                maxVisibleCharacters: context.maxVisibleCharacters
            )
            guard !visible.isEmpty else {
                return .failure(.zeroVisibleLength)
            }

            let cleanHistory = raw.historyScore.flatMap { $0.isFinite ? min(1.0, max(0.0, $0)) : nil }
            return .success(Candidate(
                insertionSuffix: normSuffix,
                fullForm: normFull,
                task: raw.task,
                sources: sortedSources,
                contextSupport: raw.contextSupport,
                completionWeights: raw.completionWeights,
                modelScore: raw.modelScore,
                historyScore: cleanHistory,
                visibleSuffix: visible,
                visibleLength: visible.count,
                isProtected: isProtected
            ))
        }

        private static func containsForbiddenChars(_ text: String) -> Bool {
            if text.contains("`") || text.contains("\u{fffd}") || text.contains("\u{fffc}") {
                return true
            }
            if text.contains("  ") {
                return true
            }
            for scalar in text.unicodeScalars {
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    return true
                }
            }
            return false
        }

        private static func deduplicateYoVariants(
            _ candidates: [Candidate],
            prefix: String,
            morphology: RussianMorphology
        ) -> ([Candidate], Int) {
            // Group by (task, yo-folded lowercased fullForm)
            var groups: [String: [Candidate]] = [:]
            for c in candidates {
                let folded = c.fullForm.precomposedStringWithCanonicalMapping.lowercased()
                    .replacingOccurrences(of: "ё", with: "е")
                let key = "\(c.task.rawValue)|\(folded)"
                groups[key, default: []].append(c)
            }

            var output: [Candidate] = []
            output.reserveCapacity(candidates.count)
            var extraMerged = 0

            for (_, group) in groups {
                guard group.count >= 2 else {
                    output.append(contentsOf: group)
                    continue
                }
                // Partition into candidates containing explicit 'ё' vs 'е'-only
                let yoCandidates = group.filter { hasExplicitYo($0.fullForm) }
                let eCandidates = group.filter { !hasExplicitYo($0.fullForm) }

                guard !yoCandidates.isEmpty, !eCandidates.isEmpty else {
                    output.append(contentsOf: group)
                    continue
                }

                // Never merge TitleCase / proper names (e.g. surnames "Селезнев" vs "Селезнёв").
                if group.contains(where: { isTitleCaseCyrillicWord($0.firstWord) }) {
                    output.append(contentsOf: group)
                    continue
                }

                // Check whether the 'е'-only first word is a genuine exact Russian wordform (e.g. "все", "узнаем")
                // vs merely an 'ё'-omitted spelling (e.g. "пришел", "елка", "еще").
                let sampleEWord = eCandidates[0].firstWord.precomposedStringWithCanonicalMapping.lowercased()
                let sampleYoWord = yoCandidates[0].firstWord.precomposedStringWithCanonicalMapping.lowercased()

                let eParses = morphology.morphologicalAnalysis(for: sampleEWord, includeYoVariants: false)
                let eIsDistinctWord = eParses.contains(where: { !$0.matchedViaYoFallback })
                let yoParses = morphology.morphologicalAnalysis(for: sampleYoWord, includeYoVariants: false)
                let yoIsExactWord = yoParses.contains(where: { !$0.matchedViaYoFallback })
                let anyProper = eParses.allSatisfy(\.isProper) && !eParses.isEmpty
                    || yoParses.allSatisfy(\.isProper) && !yoParses.isEmpty

                // Also ensure merging does not conflict with typed prefix (both already passed prefix validation).
                if !eIsDistinctWord && yoIsExactWord && !anyProper {
                    // Safe to merge all variants in this group, preserving the proper 'ё' spelling!
                    let sortedGroup = group.sorted(by: spellingPrecedes)
                    var combined = sortedGroup[0]
                    for next in sortedGroup.dropFirst() {
                        combined = merge(combined, next)
                        extraMerged += 1
                    }
                    output.append(combined)
                } else {
                    output.append(contentsOf: group)
                }
            }
            return (output, extraMerged)
        }

        private static func merge(_ a: Candidate, _ b: Candidate) -> Candidate {
            let preferredSpelling = spellingPrecedes(a, b) ? a : b
            let mergedSources = canonicalSources(a.sources + b.sources)
            let mergedProtected = a.isProtected || b.isProtected
            let mergedContext = mergeContextSupport(a.contextSupport, b.contextSupport)
            let mergedWeights = mergeCompletionWeights(a.completionWeights, b.completionWeights)
            let mergedModel = mergeModelScore(a.modelScore, b.modelScore)
            let mergedHistory: Double?
            switch (a.historyScore, b.historyScore) {
            case let (x?, y?): mergedHistory = max(x, y)
            case let (x?, nil): mergedHistory = x
            case let (nil, y?): mergedHistory = y
            case (nil, nil): mergedHistory = nil
            }
            return Candidate(
                insertionSuffix: preferredSpelling.insertionSuffix,
                fullForm: preferredSpelling.fullForm,
                task: preferredSpelling.task,
                sources: mergedSources,
                contextSupport: mergedContext,
                completionWeights: mergedWeights,
                modelScore: mergedModel,
                historyScore: mergedHistory,
                visibleSuffix: preferredSpelling.visibleSuffix,
                visibleLength: preferredSpelling.visibleLength,
                isProtected: mergedProtected
            )
        }

        /// Strict total order for choosing the winning spelling when merging duplicates.
        /// Commutative & associative -> 100% invariant to input arrival order.
        private static func spellingPrecedes(_ a: Candidate, _ b: Candidate) -> Bool {
            let aProtRank = protectedRank(a)
            let bProtRank = protectedRank(b)
            if aProtRank != bProtRank { return aProtRank < bProtRank }

            let aYo = hasExplicitYo(a.fullForm)
            let bYo = hasExplicitYo(b.fullForm)
            if aYo != bYo { return aYo }

            let aExplicitCase = hasExplicitCasing(a.fullForm)
            let bExplicitCase = hasExplicitCasing(b.fullForm)
            if aExplicitCase != bExplicitCase { return aExplicitCase }

            let aOrigRank = originPrecedenceIndex(a.primaryOrigin)
            let bOrigRank = originPrecedenceIndex(b.primaryOrigin)
            if aOrigRank != bOrigRank { return aOrigRank < bOrigRank }

            if a.fullForm != b.fullForm { return a.fullForm < b.fullForm }
            return a.insertionSuffix < b.insertionSuffix
        }

        private static func protectedRank(_ c: Candidate) -> Int {
            if let idx = c.sources.compactMap({ origin -> Int? in
                guard isProtectedOrigin(origin) else { return nil }
                return originPrecedenceIndex(origin)
            }).min() {
                return idx
            }
            return c.isProtected ? 4 : 99
        }

        private static func mergeContextSupport(_ a: ContextSupport?, _ b: ContextSupport?) -> ContextSupport? {
            guard let a else { return b }
            guard let b else { return a }
            let bothAgree = a.bothOrdersAgree || b.bothOrdersAgree
                || (a.contextOrder == 2 && b.contextOrder == 1)
                || (a.contextOrder == 1 && b.contextOrder == 2)
            let primary = contextSupportPrecedes(a, b) ? a : b
            return ContextSupport(
                contextOrder: max(a.contextOrder, b.contextOrder),
                corpusFrequency: primary.corpusFrequency ?? (primary == a ? b.corpusFrequency : a.corpusFrequency),
                totalObserved: max(a.totalObserved, b.totalObserved),
                observedContinuations: max(a.observedContinuations, b.observedContinuations),
                publishedShare: primary.publishedShare ?? (primary == a ? b.publishedShare : a.publishedShare),
                marginOverSecond: primary.marginOverSecond ?? (primary == a ? b.marginOverSecond : a.marginOverSecond),
                relativeMargin: primary.relativeMargin ?? (primary == a ? b.relativeMargin : a.relativeMargin),
                isManual: a.isManual || b.isManual,
                isSinglePublishedObservation: a.isSinglePublishedObservation && b.isSinglePublishedObservation,
                bothOrdersAgree: bothAgree
            )
        }

        private static func contextSupportPrecedes(_ a: ContextSupport, _ b: ContextSupport) -> Bool {
            if a.isManual != b.isManual { return a.isManual }
            if a.contextOrder != b.contextOrder { return a.contextOrder > b.contextOrder }
            let aFreq = a.corpusFrequency ?? -1
            let bFreq = b.corpusFrequency ?? -1
            if aFreq != bFreq { return aFreq > bFreq }
            if a.totalObserved != b.totalObserved { return a.totalObserved > b.totalObserved }
            let aShare = a.publishedShare ?? -1
            let bShare = b.publishedShare ?? -1
            if aShare != bShare { return aShare > bShare }
            return a.bothOrdersAgree && !b.bothOrdersAgree
        }

        private static func mergeCompletionWeights(_ a: CompletionWeights?, _ b: CompletionWeights?) -> CompletionWeights? {
            guard let a else { return b }
            guard let b else { return a }
            return CompletionWeights(
                primary: max(a.primary, b.primary),
                auxiliary: max(a.auxiliary, b.auxiliary),
                hasPrimary: a.hasPrimary || b.hasPrimary,
                hasAuxiliary: a.hasAuxiliary || b.hasAuxiliary,
                isRankedScale: a.isRankedScale && b.isRankedScale
            )
        }

        private static func mergeModelScore(_ a: ModelScore?, _ b: ModelScore?) -> ModelScore? {
            guard let a else { return b }
            guard let b else { return a }
            let aEff = a.effectiveScore ?? -Double.infinity
            let bEff = b.effectiveScore ?? -Double.infinity
            if aEff != bEff { return aEff > bEff ? a : b }
            let aLat = a.latencyMS ?? Double.infinity
            let bLat = b.latencyMS ?? Double.infinity
            if aLat != bLat { return aLat < bLat ? a : b }
            return (a.profile ?? "") <= (b.profile ?? "") ? a : b
        }

        private static func evictableIndex(in selected: [Candidate], excluding reservedKeys: Set<String>) -> Int? {
            // Walk from lowest-priority to highest-priority, never evicting protected or reserved candidates.
            for idx in selected.indices.reversed() {
                let candidate = selected[idx]
                if candidate.isProtected { continue }
                if reservedKeys.contains(canonicalIdentity(candidate)) { continue }
                return idx
            }
            return nil
        }

        private static func canonicalIdentity(_ c: Candidate) -> String {
            "\(c.task.rawValue)|\(c.fullForm.precomposedStringWithCanonicalMapping)"
        }

        private static func sortDeterministically(_ candidates: [Candidate], scoringConfig: ScoringConfiguration = .default) -> [Candidate] {
            let maxPrimary = candidates.compactMap { $0.completionWeights?.hasPrimary == true ? $0.completionWeights?.primary : nil }.max() ?? 0
            let maxAux = candidates.compactMap { $0.completionWeights?.hasAuxiliary == true ? $0.completionWeights?.auxiliary : nil }.max() ?? 0
            return candidates.sorted { lhs, rhs in
                if lhs.isProtected != rhs.isProtected { return lhs.isProtected }
                if lhs.isProtected && rhs.isProtected {
                    let lr = protectedRank(lhs)
                    let rr = protectedRank(rhs)
                    if lr != rr { return lr < rr }
                }
                let ls = preCapStrength(lhs, maxPrimary: maxPrimary, maxAux: maxAux, cfg: scoringConfig)
                let rs = preCapStrength(rhs, maxPrimary: maxPrimary, maxAux: maxAux, cfg: scoringConfig)
                if abs(ls - rs) > 1e-12 { return ls > rs }
                return deterministicTieBreak(lhs, rhs)
            }
        }

        private static func preCapStrength(_ c: Candidate, maxPrimary: Int, maxAux: Int, cfg: ScoringConfiguration) -> Double {
            let ctxFeat = cfg.enableContextSupport ? cfg.wContextSupport * PredictionRanker.contextSupportFeature(c.contextSupport) : 0.0
            let freqFeat = cfg.enableFrequency ? cfg.wFrequency * PredictionRanker.frequencyFeature(c, poolMaxPrimary: maxPrimary, poolMaxAux: maxAux) : 0.0
            let corrFeat = cfg.enableMultiSourceCorroboration ? cfg.wMultiSourceCorroboration * PredictionRanker.corroborationFeature(c.sources) : 0.0
            let histFeat = cfg.enableHistory ? cfg.wHistory * PredictionRanker.historyFeature(c) : 0.0
            let modFeat = cfg.modelContribution(c, raw: PredictionRanker.calibratedModelFeature(c.modelScore))
            return ctxFeat + freqFeat + corrFeat + histFeat + modFeat
        }
    }

    // MARK: - Scoring Configuration & Breakdown (Tasks 4.2 & 4.3)

    struct ScoringConfiguration: Equatable, Hashable, Sendable {
        var wContextSupport: Double = 0.45
        var wFrequency: Double = 0.35
        var wMorphology: Double = 1.00
        var wMultiSourceCorroboration: Double = 0.20
        var wHistory: Double = 0.40
        var wCalibratedModel: Double = 0.55

        // Explicit per-feature toggles for Task 4.2 / 4.3 ablation studies.
        var enableContextSupport: Bool = true
        var enableFrequency: Bool = true
        var enableMorphology: Bool = true
        var enableMultiSourceCorroboration: Bool = true
        var enableHistory: Bool = true
        var enableCalibratedModel: Bool = true

        func modelContribution(_ candidate: Candidate, raw: Double,
                               correspondenceSupport: @autoclosure () -> Bool = false) -> Double {
            guard enableCalibratedModel else { return 0 }
            guard candidate.task == .nextWord,
                  let model = candidate.modelScore, model.profile == "calibrated-qwen3-0.6b-base",
                  WordCompletionIndex.Language(word: candidate.firstWord) == .ru else {
                return wCalibratedModel * raw
            }
            let weight = wCalibratedModel == Self.calibrated.wCalibratedModel ? 0.80 : wCalibratedModel
            if !candidate.hasMultiSourceCorroboration {
                let cutoff = ModelScore.defaultThreshold(modelID: "qwen3-0.6b-base", task: .nextWord)
                guard let p = model.lengthNormalizedProb else { return 0 }
                // Use the blended score too. Cyrillic words can have a weak
                // first subtoken even when their geometric mean clears cutoff.
                // Context can lift one word only to the evidence floor.
                let supportedProbability = p >= 0.43 && raw >= 0.22 && (model.minTokenProb ?? 0) >= 0.07
                if enableMorphology, supportedProbability || model.hasClearOpeningToken,
                   candidate.fullForm == candidate.firstWord, correspondenceSupport() {
                    // With both signals, a specific noun can outrank generic
                    // preposition continuations without relaxing the margin.
                    let floor = supportedProbability && model.hasClearOpeningToken ? 0.60 : 0.50
                    return weight * max(raw, floor)
                }
                guard p >= cutoff else { return 0 }
            }
            return weight * raw
        }

        static let `default` = ScoringConfiguration()
        /// Locked Stage 4 calibrated scoring weights (Task 4.3 on calibration.json).
        static let calibrated = ScoringConfiguration(
            wContextSupport: 0.45,
            wFrequency: 0.65,
            wMorphology: 1.00,
            wMultiSourceCorroboration: 0.20,
            wHistory: 0.40,
            wCalibratedModel: 0.55,
            enableContextSupport: true,
            enableFrequency: true,
            enableMorphology: true,
            enableMultiSourceCorroboration: true,
            enableHistory: true,
            enableCalibratedModel: true
        )
    }

    struct RawFeatures: Equatable, Sendable {
        let contextSupport: Double
        let frequency: Double
        let morphology: MorphAgreementResult?
        let multiSourceCorroboration: Double
        let history: Double
        let calibratedModel: Double
    }

    struct ScoreBreakdown: Equatable, Sendable {
        let contextSupport: Double
        let frequency: Double
        let morphology: Double
        let multiSourceCorroboration: Double
        let history: Double
        let calibratedModel: Double
        let rawFeatures: RawFeatures
        let totalQualityScore: Double
    }

    struct RankedCandidate: Equatable, Sendable {
        let candidate: Candidate
        let scoreBreakdown: ScoreBreakdown
    }

    // MARK: - Utility Policy & Decision (Task 4.3)

    enum AbstainReason: String, Equatable, Hashable, Sendable {
        case noCandidates
        case forbidden
        case missedTimeliness
        case lowQuality
        case insufficientVisibleLength
        case insufficientMargin
        case nonPositiveUtility
    }

    struct UtilityPolicy: Equatable, Hashable, Sendable {
        var enableUtilityGating: Bool = true
        var acceptActionCost: Double = 1.0
        var wrongShowPenalty: Double = 1.6
        var minLeaderQualityScore: Double = 0.25
        /// Next-word predictions (zero typed prefix letters) require non-morphological predictive
        /// evidence so grammatical agreement alone cannot auto-show a weak 1-word association
        /// (e.g. "качественные дороги").
        var minNextWordPredictiveEvidence: Double = 0.22
        var minLeaderMargin: Double = 0.08
        /// Optional completion-specific margin override (nil falls back to `minLeaderMargin`).
        var minCompletionLeaderMargin: Double? = nil
        var minVisibleCharacters: Int = 2
        var minTimelinessProbability: Double = 0.15
        /// Explicit abstain option value = 0.0; only strictly positive utility auto-shows.
        var abstainThreshold: Double = 0.0
        /// Whether expected savings accounts for the automatic trailing space on word acceptance.
        var includeTrailingSpaceInSavings: Bool = false
        var qualityNormalization: Double = 0.85
        var marginNormalization: Double = 0.30
        var strongDictionaryQualityThreshold: Double = 0.50
        var strongDictionaryMarginThreshold: Double = 0.15

        static let `default` = UtilityPolicy()
        /// Locked Stage 4 calibrated utility policy (Task 4.3 on calibration.json).
        static let calibrated = UtilityPolicy(
            enableUtilityGating: true,
            acceptActionCost: 1.0,
            wrongShowPenalty: 1.00,
            minLeaderQualityScore: 0.25,
            minNextWordPredictiveEvidence: 0.40,
            minLeaderMargin: 0.10,
            minCompletionLeaderMargin: 0.05,
            minVisibleCharacters: 2,
            minTimelinessProbability: 0.15,
            abstainThreshold: 0.0,
            includeTrailingSpaceInSavings: true,
            qualityNormalization: 0.75,
            marginNormalization: 0.30,
            strongDictionaryQualityThreshold: 0.50,
            strongDictionaryMarginThreshold: 0.15
        )

        /// Probability of a suggestion arriving before the user's next keystroke / deadline.
        static func timelinessProbability(
            latencyMS: Double,
            interKeystrokeMS: Double,
            deadlineMS: Double = Double(PredictionDecision.modelBudgetMS)
        ) -> Double {
            guard latencyMS.isFinite, interKeystrokeMS.isFinite, deadlineMS.isFinite else { return 0.0 }
            if latencyMS > deadlineMS { return 0.0 }
            if latencyMS <= 0.0 { return 1.0 }
            let rate = max(1.0, interKeystrokeMS)
            return min(1.0, max(0.0, exp(-latencyMS / rate)))
        }

        func evaluate(
            leader: RankedCandidate,
            runnerUp: RankedCandidate?,
            timelinessProbability: Double
        ) -> UtilityEvaluation {
            let clampedTimeliness = timelinessProbability.isFinite ? min(1.0, max(0.0, timelinessProbability)) : 0.0
            let leaderScore = leader.scoreBreakdown.totalQualityScore
            let margin = runnerUp.map { leaderScore - $0.scoreBreakdown.totalQualityScore } ?? leaderScore
            let visibleChars = leader.candidate.visibleLength

            if leader.candidate.isProtected {
                if clampedTimeliness < minTimelinessProbability {
                    return UtilityEvaluation(
                        shouldShow: false,
                        expectedUtility: -wrongShowPenalty,
                        abstainUtility: abstainThreshold,
                        marginOverRunnerUp: margin,
                        visibleCharacters: visibleChars,
                        timelinessProbability: clampedTimeliness,
                        estimatedHelpfulProbability: 1.0,
                        abstainReason: .missedTimeliness
                    )
                }
                if visibleChars <= 0 {
                    return UtilityEvaluation(
                        shouldShow: false,
                        expectedUtility: -acceptActionCost,
                        abstainUtility: abstainThreshold,
                        marginOverRunnerUp: margin,
                        visibleCharacters: visibleChars,
                        timelinessProbability: clampedTimeliness,
                        estimatedHelpfulProbability: 1.0,
                        abstainReason: .insufficientVisibleLength
                    )
                }
                let benefit = clampedTimeliness * Double(max(1, visibleChars))
                return UtilityEvaluation(
                    shouldShow: true,
                    expectedUtility: max(0.5, benefit),
                    abstainUtility: abstainThreshold,
                    marginOverRunnerUp: margin,
                    visibleCharacters: visibleChars,
                    timelinessProbability: clampedTimeliness,
                    estimatedHelpfulProbability: 0.98,
                    abstainReason: nil
                )
            }

            let qNorm = max(1e-6, qualityNormalization)
            let mNorm = max(1e-6, marginNormalization)
            let qualityFactor = min(1.0, max(0.0, leaderScore / qNorm))
            let marginFactor = runnerUp == nil ? 1.0 : min(1.0, max(0.0, margin / mNorm))
            let pHelpful = min(0.98, max(0.0, 0.65 * qualityFactor + 0.35 * marginFactor))
            let effectiveChars = Double(visibleChars + (includeTrailingSpaceInSavings ? 1 : 0))
            let netSavings = max(0.0, effectiveChars - acceptActionCost)
            let expectedBenefit = pHelpful * clampedTimeliness * netSavings
            let expectedCost = (1.0 - pHelpful) * wrongShowPenalty + (1.0 - clampedTimeliness) * 0.25
            let expectedUtility = expectedBenefit - expectedCost

            let nonMorphEvidence = leaderScore - max(0.0, leader.scoreBreakdown.morphology)
            let effectiveMinMargin = leader.candidate.task == .completion
                ? (minCompletionLeaderMargin ?? minLeaderMargin)
                : minLeaderMargin
            let reason: AbstainReason?
            if clampedTimeliness < minTimelinessProbability {
                reason = .missedTimeliness
            } else if visibleChars <= 0 {
                reason = .insufficientVisibleLength
            } else if !enableUtilityGating {
                reason = nil
            } else if visibleChars < minVisibleCharacters {
                reason = .insufficientVisibleLength
            } else if leaderScore < minLeaderQualityScore {
                reason = .lowQuality
            } else if leader.candidate.task == .nextWord && nonMorphEvidence < minNextWordPredictiveEvidence {
                reason = .lowQuality
            } else if runnerUp != nil && margin < effectiveMinMargin {
                reason = .insufficientMargin
            } else if expectedUtility <= abstainThreshold {
                reason = .nonPositiveUtility
            } else {
                reason = nil
            }

            return UtilityEvaluation(
                shouldShow: reason == nil,
                expectedUtility: expectedUtility,
                abstainUtility: abstainThreshold,
                marginOverRunnerUp: margin,
                visibleCharacters: visibleChars,
                timelinessProbability: clampedTimeliness,
                estimatedHelpfulProbability: pHelpful,
                abstainReason: reason
            )
        }
    }

    struct UtilityEvaluation: Equatable, Sendable {
        let shouldShow: Bool
        let expectedUtility: Double
        let abstainUtility: Double
        let marginOverRunnerUp: Double
        let visibleCharacters: Int
        let timelinessProbability: Double
        let estimatedHelpfulProbability: Double
        let abstainReason: AbstainReason?
    }

    enum Decision: Equatable, Sendable {
        case forbid
        case protected(RankedCandidate)
        case show(RankedCandidate)
        case abstain(AbstainReason)

        var isForbidden: Bool {
            if case .forbid = self { return true }
            return false
        }

        var isProtected: Bool {
            if case .protected = self { return true }
            return false
        }

        var isAbstain: Bool {
            if case .abstain = self { return true }
            return false
        }

        var shownCandidate: RankedCandidate? {
            switch self {
            case let .protected(c), let .show(c): return c
            case .forbid, .abstain: return nil
            }
        }
    }

    struct RankResult: Equatable, Sendable {
        let pool: CandidatePool
        let ranked: [RankedCandidate]
        let decision: Decision
        let utility: UtilityEvaluation?
        let isForbidden: Bool
        let isStrongImmediateAnswer: Bool

        /// Returns up to `maxCount` (default 3) candidates for manual cycling.
        /// Invariants:
        /// 1) Hard-forbid ALWAYS returns empty.
        /// 2) When an automatic/protected suggestion is shown, index 0 MUST equal that exact candidate.
        func manualAlternatives(maxCount: Int = 3) -> [RankedCandidate] {
            guard !isForbidden, maxCount > 0 else { return [] }
            var out: [RankedCandidate] = []
            out.reserveCapacity(min(maxCount, ranked.count))
            if let shown = decision.shownCandidate {
                out.append(shown)
                for item in ranked where out.count < maxCount {
                    if item.candidate.insertionSuffix != shown.candidate.insertionSuffix {
                        out.append(item)
                    }
                }
            } else {
                for item in ranked where out.count < maxCount {
                    if !out.contains(where: { $0.candidate.insertionSuffix == item.candidate.insertionSuffix }) {
                        out.append(item)
                    }
                }
            }
            return out
        }
    }

    // MARK: - Unified Ranking Entry Point

    // A weak first token requires independent corpus or grammatical evidence.
    // Check this before merging sources so that a rejected vote cannot give
    // a history entry or an unrelated dictionary row a corroboration bonus.
    private static func supportedVotes(_ rows: [RawCandidate], context: RankContext,
                                       config: ScoringConfiguration, morphology: RussianMorphology?) -> [RawCandidate] {
        guard context.task == .nextWord, rows.contains(where: { $0.modelScore != nil }) else { return rows }
        return rows.filter { row in
            guard row.sources == [.localModel], let model = row.modelScore,
                  model.profile?.hasPrefix("calibrated-") == true,
                  let probability = model.lengthNormalizedProb, probability < 0.22 else { return true }
            guard config.enableCalibratedModel, config.enableMultiSourceCorroboration,
                  config.enableContextSupport, model.profile == "calibrated-qwen3-0.6b-base",
                  probability >= 0.075, let minimum = model.minTokenProb, minimum >= 0.035,
                  row.fullForm.count >= 4, WordCompletionIndex.isWord(row.fullForm),
                  WordCompletionIndex.Language(word: row.fullForm) == .ru,
                  context.leftContextWords.count >= 2 else { return false }
            if config.enableMorphology, model.hasClearOpeningToken,
               morphology?.supportsCorrespondenceWord(row.fullForm, before: context.before) == true {
                return true
            }
            return rows.contains { other in
                other.sources == [.nextWordPhrases] && other.fullForm == row.fullForm
                    && (other.contextSupport?.corpusFrequency ?? 0) >= 50
            }
        }
    }

    static func rank(
        candidates rawCandidates: [RawCandidate],
        context: RankContext,
        poolConfig: PoolConfiguration = .full8,
        scoringConfig: ScoringConfiguration = .default,
        utilityPolicy: UtilityPolicy = .default,
        morphology: RussianMorphology? = nil
    ) -> RankResult {
        if context.isForbidden {
            let emptyPool = CandidatePool.build(from: rawCandidates, context: context, config: poolConfig, morphology: morphology)
            return RankResult(
                pool: emptyPool,
                ranked: [],
                decision: .forbid,
                utility: nil,
                isForbidden: true,
                isStrongImmediateAnswer: false
            )
        }

        let votes = supportedVotes(rawCandidates, context: context, config: scoringConfig, morphology: morphology)
        let pool = CandidatePool.build(from: votes, context: context, config: poolConfig, morphology: morphology, scoringConfig: scoringConfig)
        guard !pool.candidates.isEmpty else {
            return RankResult(
                pool: pool,
                ranked: [],
                decision: .abstain(.noCandidates),
                utility: nil,
                isForbidden: false,
                isStrongImmediateAnswer: false
            )
        }

        let maxPrimary = pool.candidates.compactMap { $0.completionWeights?.hasPrimary == true ? $0.completionWeights?.primary : nil }.max() ?? 0
        let maxAux = pool.candidates.compactMap { $0.completionWeights?.hasAuxiliary == true ? $0.completionWeights?.auxiliary : nil }.max() ?? 0
        let leftWords = context.leftContextWords

        var scored: [RankedCandidate] = []
        scored.reserveCapacity(pool.candidates.count)

        for candidate in pool.candidates {
            let rawCtx = contextSupportFeature(candidate.contextSupport)
            let rawFreq = frequencyFeature(candidate, poolMaxPrimary: maxPrimary, poolMaxAux: maxAux)
            // Give full agreement credit when the exact single word also
            // has substantial counts in the bundled phrase corpus.
            let confirmed = context.task == .nextWord && scoringConfig.enableCalibratedModel
                && scoringConfig.enableContextSupport && candidate.sources.contains(.nextWordPhrases)
                && candidate.sources.contains(.localModel) && candidate.fullForm == candidate.firstWord
                && candidate.modelScore?.profile == "calibrated-qwen3-0.6b-base"
                && (candidate.modelScore?.lengthNormalizedProb ?? 0) >= 0.075
                && (candidate.contextSupport?.corpusFrequency ?? 0) >= 50
                && candidate.fullForm.count >= 4 && leftWords.count >= 2
                && WordCompletionIndex.Language(word: candidate.firstWord) == .ru
            let rawCorr = confirmed ? 1.0 : corroborationFeature(candidate.sources)
            let rawHist = historyFeature(candidate)
            let rawModel = calibratedModelFeature(candidate.modelScore)

            // Task 4.2: Russian morphology evaluation (gracefully degrades to neutral if disabled or unavailable).
            let morphResult: MorphAgreementResult?
            let morphContribution: Double
            if !scoringConfig.enableMorphology {
                morphResult = nil
                morphContribution = 0.0
            } else if let morphology, morphology.isAvailable {
                let evaluated = morphology.agreementScore(
                    leftContextWords: leftWords,
                    candidateWord: candidate.firstWord,
                    prefix: context.task == .completion ? context.prefix : ""
                )
                morphResult = evaluated
                // Protected explicit terms are NEVER penalized or overturned by morphology.
                morphContribution = candidate.isProtected ? 0.0 : (scoringConfig.wMorphology * evaluated.score)
            } else {
                morphResult = .neutral(.unavailable)
                morphContribution = 0.0
            }

            let wCtx = scoringConfig.enableContextSupport ? scoringConfig.wContextSupport * rawCtx : 0.0
            let wFreq = scoringConfig.enableFrequency ? scoringConfig.wFrequency * rawFreq : 0.0
            let wCorr = scoringConfig.enableMultiSourceCorroboration ? scoringConfig.wMultiSourceCorroboration * rawCorr : 0.0
            let wHist = scoringConfig.enableHistory ? scoringConfig.wHistory * rawHist : 0.0
            let wMod = scoringConfig.modelContribution(candidate, raw: rawModel,
                correspondenceSupport: morphology?.supportsCorrespondenceWord(
                    candidate.firstWord, before: context.before
                ) == true)
            let total = wCtx + wFreq + morphContribution + wCorr + wHist + wMod

            let breakdown = ScoreBreakdown(
                contextSupport: wCtx,
                frequency: wFreq,
                morphology: morphContribution,
                multiSourceCorroboration: wCorr,
                history: wHist,
                calibratedModel: wMod,
                rawFeatures: RawFeatures(
                    contextSupport: rawCtx,
                    frequency: rawFreq,
                    morphology: morphResult,
                    multiSourceCorroboration: rawCorr,
                    history: rawHist,
                    calibratedModel: rawModel
                ),
                totalQualityScore: total
            )
            scored.append(RankedCandidate(candidate: candidate, scoreBreakdown: breakdown))
        }

        // Protected candidates stay on the protected path ahead of ordinary candidates;
        // within each group, order by score descending with 100% deterministic tie-breaking.
        let ordered = scored.sorted { lhs, rhs in
            if lhs.candidate.isProtected != rhs.candidate.isProtected {
                return lhs.candidate.isProtected
            }
            if lhs.candidate.isProtected && rhs.candidate.isProtected {
                let lr = originPrecedenceIndex(lhs.candidate.primaryOrigin)
                let rr = originPrecedenceIndex(rhs.candidate.primaryOrigin)
                if lr != rr { return lr < rr }
            }
            let diff = lhs.scoreBreakdown.totalQualityScore - rhs.scoreBreakdown.totalQualityScore
            if abs(diff) > 1e-12 {
                return diff > 0
            }
            return deterministicTieBreak(lhs.candidate, rhs.candidate)
        }

        let leader = ordered[0]
        let runnerUp = ordered.count >= 2 ? ordered[1] : nil
        let util = utilityPolicy.evaluate(
            leader: leader,
            runnerUp: runnerUp,
            timelinessProbability: context.timelinessProbability
        )

        let decision: Decision
        let isStrongImmediate: Bool
        if leader.candidate.isProtected {
            if util.shouldShow {
                decision = .protected(leader)
                isStrongImmediate = true
            } else {
                decision = .abstain(util.abstainReason ?? .nonPositiveUtility)
                isStrongImmediate = false
            }
        } else if util.shouldShow {
            decision = .show(leader)
            let hasFastSource = leader.candidate.sources.contains { $0 != .localModel }
            isStrongImmediate = hasFastSource
                && leader.scoreBreakdown.totalQualityScore >= utilityPolicy.strongDictionaryQualityThreshold
                && util.marginOverRunnerUp >= utilityPolicy.strongDictionaryMarginThreshold
        } else {
            decision = .abstain(util.abstainReason ?? .nonPositiveUtility)
            isStrongImmediate = false
        }

        return RankResult(
            pool: pool,
            ranked: ordered,
            decision: decision,
            utility: util,
            isForbidden: false,
            isStrongImmediateAnswer: isStrongImmediate
        )
    }

    // MARK: - Visibility Cap Helper (Narrow-Field & Length Mode)

    /// Computes the actually visible suffix under `lengthMode` and optional `maxVisibleCharacters`.
    /// Invariants:
    /// - `visible.count <= maxVisibleCharacters` (when capped).
    /// - `suffix.hasPrefix(visible)` (when non-empty).
    /// - Never ends with a trailing space (preserving single-space acceptance invariant).
    static func visibleSuffix(
        for suffix: String,
        lengthMode: PredictionLength,
        maxVisibleCharacters: Int?
    ) -> String {
        guard let limited = lengthMode.limit(suffix), !limited.isEmpty else {
            return ""
        }
        guard let maxChars = maxVisibleCharacters else {
            return trimTrailingSpaces(limited)
        }
        guard maxChars > 0 else {
            return ""
        }
        if limited.count <= maxChars {
            return trimTrailingSpaces(limited)
        }

        // For multi-word phrases, clip cleanly on word boundary when at least the first word fits.
        let first = PredictionPhrase.firstChunk(limited)
        if first.count <= maxChars {
            var bestEnd = limited.index(limited.startIndex, offsetBy: first.count)
            var scan = bestEnd
            while scan < limited.endIndex {
                // Skip whitespace before next word
                var nextWordStart = scan
                while nextWordStart < limited.endIndex && limited[nextWordStart].isWhitespace {
                    nextWordStart = limited.index(after: nextWordStart)
                }
                guard nextWordStart < limited.endIndex else { break }
                var nextWordEnd = nextWordStart
                while nextWordEnd < limited.endIndex && !limited[nextWordEnd].isWhitespace {
                    nextWordEnd = limited.index(after: nextWordEnd)
                }
                let candidateCount = limited.distance(from: limited.startIndex, to: nextWordEnd)
                if candidateCount <= maxChars {
                    bestEnd = nextWordEnd
                    scan = nextWordEnd
                } else {
                    break
                }
            }
            return trimTrailingSpaces(String(limited[..<bestEnd]))
        }

        // Even the first word exceeds the narrow field width: cap strictly at `maxChars`.
        return trimTrailingSpaces(String(limited.prefix(maxChars)))
    }

    // MARK: - Display Stability State Machine (Task 4.3)

    /// Pure deterministic state machine enforcing zero flicker and zero stale/race bugs across
    /// fast dictionary answers, deferred local-model responses, type-ahead, manual cycling,
    /// context invalidation events, narrow-field visibility caps, and single-space acceptance.
    struct DisplayStabilizer: Equatable, Sendable {

        struct ContextBinding: Equatable, Hashable, Sendable {
            let appID: String
            let fieldID: String
            let tabID: String
            let dictionaryScopeID: String

            init(
                appID: String,
                fieldID: String,
                tabID: String,
                dictionaryScopeID: String
            ) {
                self.appID = appID
                self.fieldID = fieldID
                self.tabID = tabID
                self.dictionaryScopeID = dictionaryScopeID
            }
        }

        enum InvalidationReason: String, Equatable, Hashable, Sendable {
            case tabOrWindowSwitch
            case rightOfCaretEdit
            case newSelection
            case escapeDismissed
            case manualCycleCommand
            case delayedTabAccepted
            case contextMismatch
            case divergentTyping
            case deadlineExpired
            case forbiddenContext
        }

        enum StaleReason: String, Equatable, Hashable, Sendable {
            case requestInvalidated
            case requestIDMismatch
            case contextBindingMismatch
            case deadlinePassed
            case firstWordReplacementBlocked
            case utilityAbstained
            case noActiveRequest
            case protectedCannotBeReplaced
            case manualSelectionLocked
        }

        struct VisibleSuggestion: Equatable, Hashable, Sendable {
            let requestID: UInt64
            var prefix: String
            var fullSuffix: String
            var visibleSuffix: String
            var firstWord: String
            let primaryOrigin: PredictionDecision.Origin
            var sources: [PredictionDecision.Origin]
            let isProtected: Bool
            var isManual: Bool
            var alternativeIndex: Int
            var alternatives: [String]
            let contextBinding: ContextBinding
            let shownAtMS: Double
        }

        enum State: Equatable, Sendable {
            case idle
            case deferred(
                requestID: UInt64,
                startedAtMS: Double,
                deadlineMS: Double,
                contextBinding: ContextBinding,
                prefix: String,
                lengthMode: PredictionLength,
                maxVisibleCharacters: Int?
            )
            case visible(
                VisibleSuggestion,
                lengthMode: PredictionLength,
                maxVisibleCharacters: Int?,
                awaitingExtensionRequestID: UInt64?,
                deadlineMS: Double?
            )
        }

        enum Transition: Equatable, Sendable {
            case noChange
            case showedImmediately(VisibleSuggestion)
            case deferredPendingAsync(requestID: UInt64, deadlineMS: Double)
            case extendedVisible(VisibleSuggestion)
            case trimmedOnTypeAhead(VisibleSuggestion)
            case accepted(insertion: String, remainder: String, nextVisible: VisibleSuggestion?)
            case cycled(VisibleSuggestion)
            case cleared(InvalidationReason)
            case ignoredStaleResponse(reason: StaleReason)
        }

        private(set) var state: State = .idle
        private var minValidRequestID: UInt64 = 0

        init() {}

        var visibleSuggestion: VisibleSuggestion? {
            if case let .visible(suggestion, _, _, _, _) = state {
                return suggestion
            }
            return nil
        }

        var isDeferred: Bool {
            if case .deferred = state { return true }
            return false
        }

        /// Processes the synchronous fast-path rank result.
        /// - Protected and strong dictionary answers show IMMEDIATELY (never delayed waiting for model).
        /// - Uncertain/abstaining results defer cleanly to async model when `allowDeferToModel == true`.
        mutating func beginFastEvaluation(
            requestID: UInt64,
            nowMS: Double,
            deadlineMS: Double,
            contextBinding: ContextBinding,
            prefix: String,
            rankResult: RankResult,
            lengthMode: PredictionLength = .phrase,
            maxVisibleCharacters: Int? = nil,
            allowDeferToModel: Bool = true,
            allowAsyncExtension: Bool = false
        ) -> Transition {
            if requestID <= minValidRequestID {
                return .ignoredStaleResponse(reason: .requestInvalidated)
            }

            if rankResult.isForbidden {
                minValidRequestID = max(minValidRequestID, requestID)
                state = .idle
                return .cleared(.forbiddenContext)
            }

            if let winner = rankResult.decision.shownCandidate {
                let vis = PredictionRanker.visibleSuffix(
                    for: winner.candidate.insertionSuffix,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisibleCharacters
                )
                guard !vis.isEmpty else {
                    state = .idle
                    return .noChange
                }
                let manualAlts = rankResult.manualAlternatives(maxCount: 3).map(\.candidate.insertionSuffix)
                let alts = manualAlts.isEmpty ? [winner.candidate.insertionSuffix] : manualAlts
                let suggestion = VisibleSuggestion(
                    requestID: requestID,
                    prefix: prefix,
                    fullSuffix: winner.candidate.insertionSuffix,
                    visibleSuffix: vis,
                    firstWord: PredictionPhrase.firstChunk(vis),
                    primaryOrigin: winner.candidate.primaryOrigin,
                    sources: winner.candidate.sources,
                    isProtected: winner.candidate.isProtected,
                    isManual: false,
                    alternativeIndex: 0,
                    alternatives: alts,
                    contextBinding: contextBinding,
                    shownAtMS: nowMS
                )
                let canExtend = allowAsyncExtension && !winner.candidate.isProtected && lengthMode == .phrase
                state = .visible(
                    suggestion,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisibleCharacters,
                    awaitingExtensionRequestID: canExtend ? requestID : nil,
                    deadlineMS: canExtend ? deadlineMS : nil
                )
                return .showedImmediately(suggestion)
            }

            if allowDeferToModel && lengthMode != .disabled {
                state = .deferred(
                    requestID: requestID,
                    startedAtMS: nowMS,
                    deadlineMS: deadlineMS,
                    contextBinding: contextBinding,
                    prefix: prefix,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisibleCharacters
                )
                return .deferredPendingAsync(requestID: requestID, deadlineMS: deadlineMS)
            }

            state = .idle
            return .noChange
        }

        /// Delivers a late/asynchronous local-model ranking result.
        /// Enforces:
        /// - Invalidation watermark ALWAYS wins.
        /// - Context binding mismatch ALWAYS rejects.
        /// - Deadline expiry ALWAYS rejects.
        /// - Already-visible first word is NEVER replaced (only prefix-consistent phrase extension allowed).
        mutating func receiveAsyncResponse(
            requestID: UInt64,
            nowMS: Double,
            contextBinding: ContextBinding,
            rankResult: RankResult
        ) -> Transition {
            if requestID <= minValidRequestID {
                return .ignoredStaleResponse(reason: .requestInvalidated)
            }

            switch state {
            case .idle:
                return .ignoredStaleResponse(reason: .noActiveRequest)

            case let .deferred(activeID, _, deadlineMS, boundContext, prefix, lengthMode, maxVisible):
                guard requestID == activeID else {
                    return .ignoredStaleResponse(reason: .requestIDMismatch)
                }
                guard contextBinding == boundContext else {
                    return .ignoredStaleResponse(reason: .contextBindingMismatch)
                }
                if nowMS > deadlineMS {
                    minValidRequestID = max(minValidRequestID, activeID)
                    state = .idle
                    return .ignoredStaleResponse(reason: .deadlinePassed)
                }
                if rankResult.isForbidden {
                    minValidRequestID = max(minValidRequestID, activeID)
                    state = .idle
                    return .cleared(.forbiddenContext)
                }
                guard let winner = rankResult.decision.shownCandidate else {
                    state = .idle
                    return .ignoredStaleResponse(reason: .utilityAbstained)
                }
                let vis = PredictionRanker.visibleSuffix(
                    for: winner.candidate.insertionSuffix,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisible
                )
                guard !vis.isEmpty else {
                    state = .idle
                    return .ignoredStaleResponse(reason: .utilityAbstained)
                }
                let manualAlts = rankResult.manualAlternatives(maxCount: 3).map(\.candidate.insertionSuffix)
                let alts = manualAlts.isEmpty ? [winner.candidate.insertionSuffix] : manualAlts
                let suggestion = VisibleSuggestion(
                    requestID: requestID,
                    prefix: prefix,
                    fullSuffix: winner.candidate.insertionSuffix,
                    visibleSuffix: vis,
                    firstWord: PredictionPhrase.firstChunk(vis),
                    primaryOrigin: winner.candidate.primaryOrigin,
                    sources: winner.candidate.sources,
                    isProtected: winner.candidate.isProtected,
                    isManual: false,
                    alternativeIndex: 0,
                    alternatives: alts,
                    contextBinding: boundContext,
                    shownAtMS: nowMS
                )
                state = .visible(
                    suggestion,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisible,
                    awaitingExtensionRequestID: nil,
                    deadlineMS: nil
                )
                return .showedImmediately(suggestion)

            case let .visible(current, lengthMode, maxVisible, awaitingID, deadlineMS):
                if current.isProtected {
                    return .ignoredStaleResponse(reason: .protectedCannotBeReplaced)
                }
                if current.isManual {
                    return .ignoredStaleResponse(reason: .manualSelectionLocked)
                }
                guard awaitingID == requestID else {
                    return .ignoredStaleResponse(reason: .requestIDMismatch)
                }
                guard contextBinding == current.contextBinding else {
                    return .ignoredStaleResponse(reason: .contextBindingMismatch)
                }
                if let deadlineMS, nowMS > deadlineMS {
                    // Do NOT clear the already-visible suggestion on late extension timeout (zero flicker).
                    state = .visible(
                        current,
                        lengthMode: lengthMode,
                        maxVisibleCharacters: maxVisible,
                        awaitingExtensionRequestID: nil,
                        deadlineMS: nil
                    )
                    return .ignoredStaleResponse(reason: .deadlinePassed)
                }
                guard !rankResult.isForbidden, let winner = rankResult.decision.shownCandidate else {
                    return .ignoredStaleResponse(reason: .utilityAbstained)
                }

                let newFull = winner.candidate.insertionSuffix
                let newVisible = PredictionRanker.visibleSuffix(
                    for: newFull,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisible
                )
                guard !newVisible.isEmpty else {
                    return .ignoredStaleResponse(reason: .utilityAbstained)
                }

                // STRICT INVARIANT: Never replace or mutate the already-visible first word!
                // Only a prefix-consistent continuation preserving the exact visible first word is permitted.
                let newFirstWord = PredictionPhrase.firstChunk(newVisible)
                guard newFirstWord == current.firstWord,
                      newFull.hasPrefix(current.fullSuffix),
                      newVisible.hasPrefix(current.visibleSuffix) else {
                    return .ignoredStaleResponse(reason: .firstWordReplacementBlocked)
                }

                if newVisible.count <= current.visibleSuffix.count && newFull.count <= current.fullSuffix.count {
                    return .noChange
                }

                var extended = current
                extended.fullSuffix = newFull
                extended.visibleSuffix = newVisible
                extended.sources = canonicalSources(current.sources + winner.candidate.sources)
                if !extended.alternatives.isEmpty {
                    extended.alternatives[0] = newFull
                } else {
                    extended.alternatives = [newFull]
                }
                state = .visible(
                    extended,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisible,
                    awaitingExtensionRequestID: nil,
                    deadlineMS: nil
                )
                return .extendedVisible(extended)
            }
        }

        /// Advances monotonic clock to expire any deferred async wait cleanly.
        mutating func advanceTime(nowMS: Double) -> Transition {
            if case let .deferred(reqID, _, deadlineMS, _, _, _, _) = state, nowMS > deadlineMS {
                minValidRequestID = max(minValidRequestID, reqID)
                state = .idle
                return .cleared(.deadlineExpired)
            }
            return .noChange
        }

        /// Handles user typing ahead while a suggestion is visible or deferred.
        /// Matching characters trim the remaining suffix cleanly without flicker; diverging input clears.
        mutating func handleTypedText(_ typed: String, nowMS: Double) -> Transition {
            guard !typed.isEmpty else { return .noChange }

            switch state {
            case .idle:
                return .noChange

            case let .deferred(reqID, _, _, _, _, _, _):
                minValidRequestID = max(minValidRequestID, reqID)
                state = .idle
                return .cleared(.divergentTyping)

            case let .visible(current, lengthMode, maxVisible, awaitingID, deadlineMS):
                guard let remaining = PredictionPhrase.remaining(current.fullSuffix, afterTyping: typed) else {
                    minValidRequestID = max(minValidRequestID, max(current.requestID, awaitingID ?? 0))
                    state = .idle
                    return .cleared(.divergentTyping)
                }
                let newVisible = PredictionRanker.visibleSuffix(
                    for: remaining,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisible
                )
                guard !newVisible.isEmpty else {
                    minValidRequestID = max(minValidRequestID, max(current.requestID, awaitingID ?? 0))
                    state = .idle
                    return .cleared(.divergentTyping)
                }
                var updated = current
                updated.prefix += typed
                updated.fullSuffix = remaining
                updated.visibleSuffix = newVisible
                updated.firstWord = PredictionPhrase.firstChunk(newVisible)
                var trimmedAlts: [String] = [remaining]
                for alt in current.alternatives {
                    if let altRem = PredictionPhrase.remaining(alt, afterTyping: typed),
                       !trimmedAlts.contains(altRem) {
                        trimmedAlts.append(altRem)
                    }
                }
                updated.alternatives = trimmedAlts
                updated.alternativeIndex = 0
                let validDeadline = deadlineMS.map { nowMS <= $0 } ?? false
                state = .visible(
                    updated,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisible,
                    awaitingExtensionRequestID: validDeadline ? awaitingID : nil,
                    deadlineMS: validDeadline ? deadlineMS : nil
                )
                return .trimmedOnTypeAhead(updated)
            }
        }

        /// Handles any context invalidation event (tab/window switch, edit to the right of caret,
        /// new selection, Esc, manual cycle command, delayed Tab acceptance).
        /// Always wins over any in-flight or late async response.
        mutating func invalidate(_ reason: InvalidationReason) -> Transition {
            switch state {
            case .idle:
                return .noChange
            case let .deferred(reqID, _, _, _, _, _, _):
                minValidRequestID = max(minValidRequestID, reqID)
                state = .idle
                return .cleared(reason)
            case let .visible(current, _, _, awaitingID, _):
                minValidRequestID = max(minValidRequestID, max(current.requestID, awaitingID ?? 0))
                state = .idle
                return .cleared(reason)
            }
        }

        /// Handles manual alternative cycling. Locks out any in-flight async response so
        /// the user's explicit cycle command always wins.
        mutating func handleManualCycle(alternatives overrideAlternatives: [String]? = nil) -> Transition {
            switch state {
            case .idle:
                return .noChange

            case let .deferred(reqID, _, _, _, _, _, _):
                minValidRequestID = max(minValidRequestID, reqID)
                state = .idle
                return .cleared(.manualCycleCommand)

            case let .visible(current, lengthMode, maxVisible, awaitingID, _):
                if let awaitingID {
                    minValidRequestID = max(minValidRequestID, awaitingID)
                }
                let pool = overrideAlternatives ?? current.alternatives
                guard pool.count > 1 else {
                    var locked = current
                    locked.isManual = true
                    state = .visible(
                        locked,
                        lengthMode: lengthMode,
                        maxVisibleCharacters: maxVisible,
                        awaitingExtensionRequestID: nil,
                        deadlineMS: nil
                    )
                    return .noChange
                }
                let nextIndex = (current.alternativeIndex + 1) % pool.count
                let nextFull = pool[nextIndex]
                let nextVis = PredictionRanker.visibleSuffix(
                    for: nextFull,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisible
                )
                guard !nextVis.isEmpty else {
                    return .noChange
                }
                var updated = current
                updated.alternativeIndex = nextIndex
                updated.fullSuffix = nextFull
                updated.visibleSuffix = nextVis
                updated.firstWord = PredictionPhrase.firstChunk(nextVis)
                updated.isManual = true
                updated.alternatives = pool
                state = .visible(
                    updated,
                    lengthMode: lengthMode,
                    maxVisibleCharacters: maxVisible,
                    awaitingExtensionRequestID: nil,
                    deadlineMS: nil
                )
                return .cycled(updated)
            }
        }

        /// Accepts the visible suggestion (word or visible phrase), verifying context binding
        /// (including for delayed Tab acceptance) and enforcing the single-space invariant.
        mutating func accept(
            _ mode: PredictionPhrase.Acceptance,
            contextBinding: ContextBinding
        ) -> Transition {
            switch state {
            case .idle:
                return .noChange

            case let .deferred(reqID, _, _, _, _, _, _):
                // Never intercept Tab when nothing is visible; invalidate pending async.
                minValidRequestID = max(minValidRequestID, reqID)
                state = .idle
                return .cleared(.delayedTabAccepted)

            case let .visible(current, lengthMode, maxVisible, awaitingID, _):
                minValidRequestID = max(minValidRequestID, max(current.requestID, awaitingID ?? 0))
                guard contextBinding == current.contextBinding else {
                    state = .idle
                    return .cleared(.contextMismatch)
                }
                guard let accepted = PredictionPhrase.accept(
                    mode,
                    suffix: current.fullSuffix,
                    visible: current.visibleSuffix
                ) else {
                    state = .idle
                    return .cleared(.delayedTabAccepted)
                }

                // Single-space invariant: ensure insertion ends with exactly one trailing space.
                let cleanInsertion = enforceSingleTrailingSpace(accepted.insertion)
                let remainder = accepted.remainder

                if !remainder.isEmpty {
                    let nextVisStr = PredictionRanker.visibleSuffix(
                        for: remainder,
                        lengthMode: lengthMode,
                        maxVisibleCharacters: maxVisible
                    )
                    if !nextVisStr.isEmpty {
                        let nextVisible = VisibleSuggestion(
                            requestID: current.requestID,
                            prefix: "",
                            fullSuffix: remainder,
                            visibleSuffix: nextVisStr,
                            firstWord: PredictionPhrase.firstChunk(nextVisStr),
                            primaryOrigin: current.primaryOrigin,
                            sources: current.sources,
                            isProtected: current.isProtected,
                            isManual: current.isManual,
                            alternativeIndex: 0,
                            alternatives: [remainder],
                            contextBinding: current.contextBinding,
                            shownAtMS: current.shownAtMS
                        )
                        state = .visible(
                            nextVisible,
                            lengthMode: lengthMode,
                            maxVisibleCharacters: maxVisible,
                            awaitingExtensionRequestID: nil,
                            deadlineMS: nil
                        )
                        return .accepted(insertion: cleanInsertion, remainder: remainder, nextVisible: nextVisible)
                    }
                }

                state = .idle
                return .accepted(insertion: cleanInsertion, remainder: remainder, nextVisible: nil)
            }
        }

        private func enforceSingleTrailingSpace(_ insertion: String) -> String {
            var trimmed = insertion
            while trimmed.last == " " {
                trimmed.removeLast()
            }
            return trimmed + " "
        }
    }

    // MARK: - Feature Functions & Shared Helpers

    private static func contextSupportFeature(_ support: ContextSupport?) -> Double {
        guard let cs = support else { return 0.0 }
        if cs.isManual {
            return (cs.bothOrdersAgree || cs.corpusFrequency != nil) ? 0.95 : 0.90
        }
        if cs.isSinglePublishedObservation {
            // Never treat a single published row from a truncated n-gram table as 100% probability.
            if cs.bothOrdersAgree { return 0.55 }
            return cs.contextOrder >= 2 ? 0.25 : 0.08
        }
        let share = cs.publishedShare.flatMap { $0.isFinite ? min(1.0, max(0.0, $0)) : nil } ?? 0.0
        let margin = cs.relativeMargin.flatMap { $0.isFinite ? min(1.0, max(0.0, $0)) : nil } ?? 0.0
        let supportSat = min(1.0, log1p(Double(cs.totalObserved)) / log1p(100.0))
        let orderScale: Double = cs.contextOrder >= 2 ? 1.0 : (cs.contextOrder == 1 ? 0.45 : 0.20)
        let bothBonus: Double = cs.bothOrdersAgree ? 0.10 : 0.0
        let raw = orderScale * (0.55 * share + 0.30 * margin + 0.15 * supportSat) + bothBonus
        return min(1.0, max(0.0, raw))
    }

    private static func frequencyFeature(_ candidate: Candidate, poolMaxPrimary: Int, poolMaxAux: Int) -> Double {
        if let cw = candidate.completionWeights {
            if cw.hasPrimary, cw.primary > 0 {
                let absPrimary = min(1.0, log1p(Double(cw.primary)) / log1p(10_000.0))
                let denomP = max(1e-9, log1p(Double(max(cw.primary, poolMaxPrimary))))
                let relPrimary = poolMaxPrimary > 0 ? (log1p(Double(cw.primary)) / denomP) : absPrimary
                let primaryComp = 0.70 * relPrimary + 0.30 * absPrimary

                if poolMaxAux > 0 {
                    if cw.hasAuxiliary, cw.auxiliary > 0 {
                        let absAux = min(1.0, log1p(Double(cw.auxiliary)) / log1p(10_000.0))
                        let denomA = max(1e-9, log1p(Double(max(cw.auxiliary, poolMaxAux))))
                        let relAux = log1p(Double(cw.auxiliary)) / denomA
                        let auxComp = 0.70 * relAux + 0.30 * absAux
                        return min(1.0, max(0.0, 0.55 * primaryComp + 0.45 * auxComp))
                    }
                    return min(1.0, max(0.0, 0.55 * primaryComp))
                }
                return min(1.0, max(0.0, primaryComp))
            }
            // Dictionary-verified candidate with no frequency entry in the pool (e.g. unique technical/rare word).
            // When unique (runnerUp == nil), passes utility cleanly; when tied with another unweighted word, margin == 0 abstains.
            if !cw.hasPrimary && poolMaxPrimary == 0 {
                return 0.55
            }
        }
        if let freq = candidate.contextSupport?.corpusFrequency, freq > 0 {
            return min(1.0, log1p(Double(freq)) / log1p(10_000.0)) * 0.50
        }
        return 0.0
    }

    private static func corroborationFeature(_ sources: [PredictionDecision.Origin]) -> Double {
        switch sources.count {
        case 0, 1: return 0.0
        case 2: return 0.65
        default: return 1.0
        }
    }

    private static func historyFeature(_ candidate: Candidate) -> Double {
        if let score = candidate.historyScore, score.isFinite, score > 0 {
            return min(1.0, max(0.0, score))
        }
        if candidate.sources.contains(.learnedHistory) {
            return 0.75
        }
        return 0.0
    }

    private static func calibratedModelFeature(_ modelScore: ModelScore?) -> Double {
        modelScore?.effectiveScore ?? 0.0
    }

    private static func deterministicTieBreak(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.sources.count != rhs.sources.count {
            return lhs.sources.count > rhs.sources.count
        }
        let lo = originPrecedenceIndex(lhs.primaryOrigin)
        let ro = originPrecedenceIndex(rhs.primaryOrigin)
        if lo != ro { return lo < ro }

        let lOrder = lhs.contextSupport?.contextOrder ?? 0
        let rOrder = rhs.contextSupport?.contextOrder ?? 0
        if lOrder != rOrder { return lOrder > rOrder }

        let lFreq = lhs.contextSupport?.corpusFrequency ?? 0
        let rFreq = rhs.contextSupport?.corpusFrequency ?? 0
        if lFreq != rFreq { return lFreq > rFreq }

        let lPrim = lhs.completionWeights?.primary ?? 0
        let rPrim = rhs.completionWeights?.primary ?? 0
        if lPrim != rPrim { return lPrim > rPrim }

        if lhs.visibleLength != rhs.visibleLength {
            return lhs.visibleLength > rhs.visibleLength
        }

        let lf = lhs.fullForm.precomposedStringWithCanonicalMapping
        let rf = rhs.fullForm.precomposedStringWithCanonicalMapping
        if lf != rf { return lf < rf }
        return lhs.insertionSuffix.precomposedStringWithCanonicalMapping < rhs.insertionSuffix.precomposedStringWithCanonicalMapping
    }

    private static func canonicalSources(_ sources: [PredictionDecision.Origin]) -> [PredictionDecision.Origin] {
        let unique = Set(sources.isEmpty ? [.frequencyDict] : sources)
        return PredictionDecision.Origin.precedence.filter { unique.contains($0) }
    }

    private static func originPrecedenceIndex(_ origin: PredictionDecision.Origin) -> Int {
        PredictionDecision.Origin.precedence.firstIndex(of: origin) ?? PredictionDecision.Origin.precedence.count
    }

    private static func isProtectedOrigin(_ origin: PredictionDecision.Origin) -> Bool {
        switch origin {
        case .personalTerm, .glossary, .fieldContext, .incomingReply:
            return true
        case .learnedHistory, .frequencyDict, .nextWordPhrases, .localModel:
            return false
        }
    }

    private static func hasExplicitYo(_ text: String) -> Bool {
        text.contains("ё") || text.contains("Ё")
    }

    private static func hasExplicitCasing(_ text: String) -> Bool {
        text != text.lowercased()
    }

    private static func isTitleCaseCyrillicWord(_ word: String) -> Bool {
        let scalars = Array(word.precomposedStringWithCanonicalMapping.unicodeScalars)
        guard scalars.count >= 2 else { return false }
        let first = scalars[0].value
        let firstUpper = (0x0410...0x042F).contains(first) || first == 0x0401
        guard firstUpper else { return false }
        return scalars.dropFirst().contains { (0x0430...0x044F).contains($0.value) || $0.value == 0x0451 }
    }

    private static func trimTrailingSpaces(_ text: String) -> String {
        var result = text
        while result.last == " " {
            result.removeLast()
        }
        return result
    }
}
