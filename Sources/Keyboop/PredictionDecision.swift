import Foundation

/// Local-only (non-synced) prediction policy selector.
/// Defaults to `.legacy` for 0.6.2 compatibility and instant rollback.
enum PredictionPolicyMode: String, Equatable, Hashable, CaseIterable {
    case legacy
    case weightedConfidence
    case unifiedRanker
}

/// Text-only routing shared by live predictions and evaluation. AX checks and network work stay with the caller.
enum PredictionDecision {
    static let debounceMS = 120
    static let modelBudgetMS = 650

    static func shouldPrepareIndexes(completion: Bool, next: Bool, paused: Bool, manual: Bool) -> Bool {
        (completion || next) && !paused && !manual
    }

    enum UncertaintyAction: String, Equatable, Hashable, CaseIterable {
        case silent
        case waitForLetters
        case queryLocalModel
    }

    struct Policy: Equatable, Hashable {
        var mode: PredictionPolicyMode = .legacy
        var uncertaintyAction: UncertaintyAction = .queryLocalModel

        // General algorithmic thresholds (never word/phrase blacklists).
        var minNextWordLength: Int = 2
        var minCompletionSuffixLength: Int = 3
        var minNextWordPublishedShare: Double = 0.55
        var minNextWordRelativeMargin: Double = 0.20
        var minNextWordTotalFrequency: Int = 10
        var allowUncorroboratedOneWordNextWord: Bool = false
        var allowLegacyTwoWordNextWord: Bool = true
        var trustManualPhrases: Bool = true
        var minCompletionLeadRatio: Double = 1.25

        // Stage 4 unified ranker configuration (all independently toggleable for rollback/ablation).
        var rankerPoolConfig: PredictionRanker.PoolConfiguration = .full8
        var rankerScoringConfig: PredictionRanker.ScoringConfiguration = .default
        var rankerUtilityPolicy: PredictionRanker.UtilityPolicy = .default
        var preserveExactWordDominanceRule: Bool = true
        /// Launch alias `hybrid-s2comp-s4next`: completion uses Stage 2 weightedConfidence,
        /// next-word uses Stage 4 unifiedRanker (including precomputed follow-ups).
        var hybridS2CompS4Next: Bool = false

        /// Resolves the configured launch mode for a live trigger and input script.
        /// In the 4.6 pilot, experimental policies only run on Russian input; EN/mixed
        /// input keeps the original legacy route.
        func resolved(for trigger: Trigger, before rawBefore: String) -> Policy {
            guard mode != .legacy else { return self }
            guard Self.isRussianPilotInput(rawBefore) else { return .legacy }
            return resolvedRouting(for: trigger)
        }

        /// Applies trigger routing without consulting input script (used by evaluation entry points).
        func resolvedRouting(for trigger: Trigger) -> Policy {
            guard hybridS2CompS4Next, mode != .legacy else { return self }
            switch trigger {
            case .completion:
                return Policy.weighted(uncertainty: uncertaintyAction)
            case .nextWord:
                var policy = self
                policy.mode = .unifiedRanker
                policy.hybridS2CompS4Next = false
                return policy
            case .infill:
                return .legacy
            }
        }

        static let legacy = Policy(mode: .legacy, uncertaintyAction: .queryLocalModel)

        static func weighted(
            uncertainty: UncertaintyAction = .queryLocalModel,
            minNextWordLength: Int = 2,
            minCompletionSuffixLength: Int = 3,
            minNextWordPublishedShare: Double = 0.55,
            minNextWordRelativeMargin: Double = 0.20,
            minNextWordTotalFrequency: Int = 10,
            allowUncorroboratedOneWordNextWord: Bool = false,
            allowLegacyTwoWordNextWord: Bool = true,
            trustManualPhrases: Bool = true,
            minCompletionLeadRatio: Double = 1.25
        ) -> Policy {
            Policy(
                mode: .weightedConfidence,
                uncertaintyAction: uncertainty,
                minNextWordLength: minNextWordLength,
                minCompletionSuffixLength: minCompletionSuffixLength,
                minNextWordPublishedShare: minNextWordPublishedShare,
                minNextWordRelativeMargin: minNextWordRelativeMargin,
                minNextWordTotalFrequency: minNextWordTotalFrequency,
                allowUncorroboratedOneWordNextWord: allowUncorroboratedOneWordNextWord,
                allowLegacyTwoWordNextWord: allowLegacyTwoWordNextWord,
                trustManualPhrases: trustManualPhrases,
                minCompletionLeadRatio: minCompletionLeadRatio
            )
        }

        static func unified(
            uncertainty: UncertaintyAction = .queryLocalModel,
            poolConfig: PredictionRanker.PoolConfiguration = .calibrated,
            scoringConfig: PredictionRanker.ScoringConfiguration = .calibrated,
            utilityPolicy: PredictionRanker.UtilityPolicy = .calibrated,
            preserveExactWordDominanceRule: Bool = true
        ) -> Policy {
            var p = Policy(mode: .unifiedRanker, uncertaintyAction: uncertainty)
            p.minCompletionSuffixLength = poolConfig.minCompletionSuffixLength
            p.minNextWordLength = poolConfig.minNextWordLength
            p.rankerPoolConfig = poolConfig
            p.rankerScoringConfig = scoringConfig
            p.rankerUtilityPolicy = utilityPolicy
            p.preserveExactWordDominanceRule = preserveExactWordDominanceRule
            return p
        }

        // Local-only keys (intentionally excluded from synced AppSettings).
        static let localModeDefaultsKey = "keyboop.local.predictionPolicyMode"
        static let localUncertaintyDefaultsKey = "keyboop.local.predictionUncertaintyAction"
        static let localEnableMorphologyDefaultsKey = "keyboop.local.predictionEnableMorphology"
        static let localEnableUtilityDefaultsKey = "keyboop.local.predictionEnableUtility"
        static let localPoolLimitDefaultsKey = "keyboop.local.predictionPoolLimit"

        private static func parseLocalBool(_ raw: String?) -> Bool? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else { return nil }
            if ["1", "true", "yes", "on"].contains(raw) { return true }
            if ["0", "false", "no", "off"].contains(raw) { return false }
            return nil
        }

        /// Pilot language gate: only Russian input uses experimental policies. English,
        /// mixed-script, and letterless clauses keep the original legacy route.
        static func isRussianPilotInput(_ rawBefore: String) -> Bool {
            let text = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
            let clause: Substring
            if let boundary = text.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" || $0.isNewline }) {
                clause = text[text.index(after: boundary)...]
            } else {
                clause = text[...]
            }
            var hasRu = false
            var hasEn = false
            for scalar in clause.unicodeScalars {
                switch scalar.value {
                case 0x410...0x44F, 0x401, 0x451:
                    hasRu = true
                case 65...90, 97...122:
                    hasEn = true
                default:
                    continue
                }
                if hasRu && hasEn { return false }
            }
            return hasRu
        }

        private static func applyUnifiedToggles(to policy: inout Policy,
                                                defaults: Foundation.UserDefaults,
                                                environment: [String: String]) {
            if let morphFlag = parseLocalBool(environment["KEYBOOP_PREDICTION_ENABLE_MORPHOLOGY"])
                ?? (defaults.object(forKey: localEnableMorphologyDefaultsKey) as? Bool) {
                policy.rankerScoringConfig.enableMorphology = morphFlag
            }
            if let utilFlag = parseLocalBool(environment["KEYBOOP_PREDICTION_ENABLE_UTILITY"])
                ?? (defaults.object(forKey: localEnableUtilityDefaultsKey) as? Bool) {
                policy.rankerUtilityPolicy.enableUtilityGating = utilFlag
            }
            if let limitStr = environment["KEYBOOP_PREDICTION_POOL_LIMIT"], let limit = Int(limitStr), (1...16).contains(limit) {
                policy.rankerPoolConfig.maxCandidates = limit
            } else if let limit = defaults.object(forKey: localPoolLimitDefaultsKey) as? Int, (1...16).contains(limit) {
                policy.rankerPoolConfig.maxCandidates = limit
            }
        }

        static func localCurrent(defaults: Foundation.UserDefaults = .standard,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> Policy {
            let modeRaw = environment["KEYBOOP_PREDICTION_POLICY_MODE"] ?? defaults.string(forKey: localModeDefaultsKey)
            guard let modeRaw else { return .legacy }
            let actionRaw = environment["KEYBOOP_PREDICTION_UNCERTAINTY_ACTION"] ?? defaults.string(forKey: localUncertaintyDefaultsKey)
            let action = actionRaw.flatMap(UncertaintyAction.init(rawValue:)) ?? .queryLocalModel
            switch modeRaw.trimmingCharacters(in: .whitespacesAndNewlines) {
            case "legacy":
                return .legacy
            case "weightedConfidence", "weighted-confidence":
                return .weighted(uncertainty: action)
            case "unifiedRanker", "unified-ranker":
                var policy = Policy.unified(uncertainty: action)
                applyUnifiedToggles(to: &policy, defaults: defaults, environment: environment)
                return policy
            case "hybrid-s2comp-s4next", "hybridS2CompS4Next":
                var policy = Policy.unified(uncertainty: action)
                applyUnifiedToggles(to: &policy, defaults: defaults, environment: environment)
                policy.hybridS2CompS4Next = true
                return policy
            default:
                return .legacy
            }
        }
    }

    struct GuardContext: Equatable, Hashable {
        var secureInput: Bool = false
        var privateField: Bool = false
        var modeDisabled: Bool = false
        var hasSelection: Bool = false
        var cancelled: Bool = false
        var allowLocalModel: Bool = true
        var requested: Bool = false
        /// True only when local model dispatch targets Keyboop's own supervised built-in llama-server.
        /// External/custom servers (even on 127.0.0.1) MUST set this to false and `usesExternalServer = true`.
        var isManagedBuiltInLocalServer: Bool = true
        var usesExternalServer: Bool = false
        var pilotSafety: Bool = PredictionBuild.current.hasSafetyFilters

        /// Experimental expanded model routing is allowed ONLY for the managed built-in local server.
        var allowsExpandedModelRouting: Bool {
            allowLocalModel && isManagedBuiltInLocalServer && !usesExternalServer
        }

        static let automatic = GuardContext()
        static let manual = GuardContext(requested: true)
    }

    enum ForbidReason: String, Equatable, Hashable {
        case rightText = "prediction.rightText"
        case completedWord = "prediction.completedWord"
        case spellcheck = "prediction.spellcheck"
        case insideCode = "prediction.insideCode"
        case urlOrPath = "prediction.urlOrPath"
        case secureInput = "prediction.secureInput"
        case privateField = "prediction.privateField"
        case modeDisabled = "prediction.modeDisabled"
        case selectionActive = "prediction.selectionActive"
        case cancelled = "prediction.cancelled"
        case ineligible = "prediction.ineligible"
    }

    enum UncertaintyReason: String, Equatable, Hashable {
        case noCandidate = "prediction.noMatch"
        case weakOneWordAssociation = "prediction.weakOneWord"
        case singlePublishedObservation = "prediction.singleObservation"
        case lowMarginOrShare = "prediction.lowMargin"
        case lowSupport = "prediction.lowSupport"
        case shortSuffix = "prediction.shortSuffix"
        case ambiguousCompletion = "prediction.ambiguous"
        case legacyUnweightedOneWord = "prediction.unweightedOneWord"
        case contextConflict = "prediction.contextConflict"
        case modelDisabled = "prediction.modelDisabled"
    }

    struct ProtectedSuggestion: Equatable, Hashable {
        let prefix: String
        let suffix: String
        let source: PredictionReferenceIndex.Source
    }

    struct ConfidentSuggestion: Equatable, Hashable {
        enum Source: Equatable, Hashable {
            case personal
            case dictionary
        }
        let prefix: String
        let suffix: String
        let source: Source
        let corroborated: Bool
        let shortEndingConfirmedByBothCorpora: Bool
        let manualAlternatives: [String]

        init(prefix: String, suffix: String, source: Source, corroborated: Bool,
             shortEndingConfirmedByBothCorpora: Bool = false, manualAlternatives: [String] = []) {
            self.prefix = prefix
            self.suffix = suffix
            self.source = source
            self.corroborated = corroborated
            self.shortEndingConfirmedByBothCorpora = shortEndingConfirmedByBothCorpora
            self.manualAlternatives = manualAlternatives
        }
    }

    struct UnifiedEvaluation: Equatable {
        let decision: Decision
        let rankResult: PredictionRanker.RankResult?
        let rawFastCandidates: [PredictionRanker.RawCandidate]
        let rankContext: PredictionRanker.RankContext?
        let isStrongImmediateAnswer: Bool
        let manualAlternatives: [String]
    }

    struct ModelQuery: Equatable, Hashable {
        let before: String
        let prefix: String
        let contextWord: String
    }

    struct UncertainOutcome: Equatable, Hashable {
        let reason: UncertaintyReason
        let action: UncertaintyAction
        let prefix: String
        let modelQuery: ModelQuery?
        let manualAlternatives: [String]
        /// Weak dictionary candidate rejected by policy.
        /// Diagnostic only: never auto-shown while waiting for a model or on model timeout/unavailable/disabled.
        let rejectedCandidate: String?
    }

    /// Four explicit routing outcomes:
    /// 1) `forbid`: hard veto -> zero model calls and zero suggestions (even on manual trigger).
    /// 2) `protected`: explicit personal term, glossary, allowed field or incoming reply -> retains priority, zero model calls.
    /// 3) `confident`: personal history or confident dictionary answer -> fast auto-show, zero model calls.
    /// 4) `uncertain`: not forbidden, not confident -> `.silent`, `.waitForLetters`, or `.queryLocalModel` (only if enabled).
    enum Decision: Equatable, Hashable {
        case forbid(ForbidReason)
        case protected(ProtectedSuggestion)
        case confident(ConfidentSuggestion)
        case uncertain(UncertainOutcome)

        var isForbidden: Bool {
            if case .forbid = self { return true }
            return false
        }

        var shouldQueryModel: Bool {
            if case let .uncertain(info) = self {
                return info.action == .queryLocalModel && info.modelQuery != nil
            }
            return false
        }

        var diagnosticReason: String {
            switch self {
            case let .forbid(reason): return reason.rawValue
            case let .protected(item): return item.source.rawValue
            case let .confident(item):
                return item.source == .personal ? "prediction.personal" : "prediction.dictionary"
            case let .uncertain(info): return info.reason.rawValue
            }
        }

        var choice: Choice {
            switch self {
            case let .forbid(reason):
                switch reason {
                case .rightText: return .skip(.rightText)
                case .spellcheck: return .skip(.spellcheck)
                case .completedWord, .insideCode, .urlOrPath, .secureInput,
                     .privateField, .modeDisabled, .selectionActive, .cancelled, .ineligible:
                    return .skip(.noMatch)
                }
            case let .protected(item):
                return .reference(prefix: item.prefix, suffix: item.suffix, source: item.source)
            case let .confident(item):
                switch item.source {
                case .personal: return .personal(prefix: item.prefix, suffix: item.suffix)
                case .dictionary: return .dictionary(prefix: item.prefix, suffix: item.suffix)
                }
            case let .uncertain(info):
                if info.action == .queryLocalModel, let query = info.modelQuery {
                    return .model(before: query.before, prefix: query.prefix, contextWord: query.contextWord)
                }
                return .skip(.noMatch)
            }
        }
    }

    enum Trigger {
        case completion(useContext: Bool)
        case nextWord
        case infill

        var automaticDelayMS: Int {
            if case .nextWord = self { return 65 }
            return PredictionDecision.debounceMS
        }

        // A final letter often arrives while the user is pressing the space
        // that starts a new lookup. Only settle that short automatic preview.
        func settlingDelayMS(suffix: String, manual: Bool) -> Int {
            guard !manual, case .completion = self, suffix.count == 1,
                  suffix.first?.isLetter == true else { return 0 }
            return 95
        }

        var isInfill: Bool {
            if case .infill = self { return true }
            return false
        }
    }

    enum Suppression: String {
        case rightText = "prediction.rightText"
        case noMatch = "prediction.noMatch"
        case spellcheck = "prediction.spellcheck"
    }

    enum Origin: String, CaseIterable, Hashable {
        case personalTerm
        case glossary
        case fieldContext
        case incomingReply
        case learnedHistory
        case frequencyDict
        case nextWordPhrases
        case localModel

        static let precedence: [Origin] = [
            .personalTerm, .glossary, .fieldContext, .incomingReply,
            .learnedHistory, .frequencyDict, .nextWordPhrases, .localModel
        ]
    }

    struct SourceAttribution: Equatable, Hashable {
        let primary: Origin
        let agreeing: Set<Origin>

        var hasMultiSourceAgreement: Bool { agreeing.count > 1 }
    }

    enum Choice: Equatable {
        case skip(Suppression)
        case dictionary(prefix: String, suffix: String)
        case reference(prefix: String, suffix: String, source: PredictionReferenceIndex.Source)
        case personal(prefix: String, suffix: String)
        case model(before: String, prefix: String, contextWord: String)

        func origin(for trigger: Trigger) -> Origin? {
            switch self {
            case .skip: return nil
            case .dictionary:
                if case .nextWord = trigger { return .nextWordPhrases }
                return .frequencyDict
            case let .reference(_, _, source):
                switch source {
                case .personalDictionary: return .personalTerm
                case .glossary: return .glossary
                case .field: return .fieldContext
                case .reply: return .incomingReply
                }
            case .personal: return .learnedHistory
            case .model: return .localModel
            }
        }
    }

    /// Assigns one primary source by fixed precedence and detects agreeing fast sources
    /// without altering routing or double-counting impressions.
    static func attribute(_ choice: Choice, trigger: Trigger, before rawBefore: String, after: String,
                          startsAtFieldStart: Bool, endsAtFieldEnd: Bool = true,
                          index: @autoclosure () -> WordCompletionIndex,
                          next: @autoclosure () -> NextWordIndex?,
                          references: @autoclosure () -> PredictionReferenceIndex? = nil,
                          useFieldReferences: Bool = false,
                          personal: @autoclosure () -> PersonalPredictionHistory? = nil,
                          preparedNextWord: String? = nil,
                          resolvedSuffix: String? = nil) -> SourceAttribution? {
        guard let initialOrigin = choice.origin(for: trigger) else { return nil }
        let prefix: String
        let suffix: String
        switch choice {
        case .skip: return nil
        case let .dictionary(p, s), let .reference(p, s, _), let .personal(p, s):
            prefix = p
            suffix = s
        case let .model(_, p, _):
            guard let resolvedSuffix, !resolvedSuffix.isEmpty else {
                return SourceAttribution(primary: initialOrigin, agreeing: [initialOrigin])
            }
            prefix = p
            suffix = resolvedSuffix
        }

        var agreeing: Set<Origin> = [initialOrigin]
        let before = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        let targetKey = WordCompletionIndex.key(prefix + suffix)

        switch trigger {
        case let .completion(useContext):
            let preceding = prefix.isEmpty ? before : String(before.dropLast(prefix.count))
            let preferred = useContext ? next()?.predict(before: preceding, startsAtFieldStart: startsAtFieldStart) : nil
            if let preferred, WordCompletionIndex.key(preferred) == targetKey {
                agreeing.insert(.nextWordPhrases)
            }
            if initialOrigin != .frequencyDict,
               let dictSuffix = index().suffix(for: prefix, preferredWord: preferred),
               WordCompletionIndex.key(prefix + dictSuffix) == targetKey {
                agreeing.insert(.frequencyDict)
            }
            if initialOrigin != .learnedHistory, let personal = personal(), !PredictionReferenceIndex.isInsideCode(before) {
                let context = useContext ? PersonalPredictionObservation.context(before: preceding,
                                                                                 startsAtFieldStart: startsAtFieldStart) : []
                if let histSuffix = personal.completion(for: prefix, after: context),
                   WordCompletionIndex.key(prefix + histSuffix) == targetKey {
                    agreeing.insert(.learnedHistory)
                }
            }
            if initialOrigin != .glossary && initialOrigin != .fieldContext,
               let references = references(), useFieldReferences || !references.isEmpty,
               !PredictionReferenceIndex.isInsideCode(before) {
                if case let .suggestion(refSuffix, refSource) = references.lookup(prefix: prefix, before: before, after: after,
                                                                                  startsAtFieldStart: startsAtFieldStart,
                                                                                  endsAtFieldEnd: endsAtFieldEnd,
                                                                                  useField: useFieldReferences),
                   WordCompletionIndex.key(prefix + refSuffix) == targetKey {
                    agreeing.insert(refSource == .glossary ? .glossary : .fieldContext)
                }
            }
        case .nextWord:
            if initialOrigin != .nextWordPhrases,
               let nextWord = preparedNextWord ?? next()?.predict(before: before, startsAtFieldStart: startsAtFieldStart),
               WordCompletionIndex.key(nextWord) == targetKey {
                agreeing.insert(.nextWordPhrases)
            }
            if initialOrigin != .learnedHistory, before.last == " ", before.dropLast().last?.isWhitespace == false,
               let personal = personal(), !PredictionReferenceIndex.isInsideCode(before) {
                let context = PersonalPredictionObservation.context(before: before, startsAtFieldStart: startsAtFieldStart)
                if let histWord = personal.nextWord(after: context),
                   WordCompletionIndex.key(histWord) == targetKey {
                    agreeing.insert(.learnedHistory)
                }
            }
        case .infill:
            break
        }

        let primary = Origin.precedence.first(where: { agreeing.contains($0) }) ?? initialOrigin
        return SourceAttribution(primary: primary, agreeing: agreeing)
    }

    /// A matching typed burst can turn a next-word suggestion into a personal
    /// completion. Apply exactly the same editor checks as for a fresh lookup.
    static func completionStart(before: String, after: String, startsAtFieldStart: Bool,
                                dictionaryCompletion: ((String) -> String?)?) -> (prefix: String, term: Choice?)? {
        guard after.isEmpty || after.first?.isNewline == true,
              let prefix = WordCompletionIndex.prefix(before: before, after: after, startsAtFieldStart: startsAtFieldStart),
              prefix.count >= 3 else { return nil }
        guard let spelling = dictionaryCompletion?(prefix) else { return (prefix, nil) }
        guard !PredictionReferenceIndex.isInsideCode(before),
              WordCompletionIndex.key(spelling).hasPrefix(WordCompletionIndex.key(prefix)),
              spelling.count > prefix.count else { return (prefix, .skip(.noMatch)) }
        // Only append to the user's own prefix, even if it is itself a known word.
        let suffix = String(spelling.dropFirst(prefix.count))
        return (prefix, .reference(prefix: prefix, suffix: suffix, source: .personalDictionary))
    }

    /// Detects URL, email, or filesystem path patterns in the active (completion) or immediately preceding (next-word) token.
    static func isURLOrPath(before rawBefore: String, completing: Bool) -> Bool {
        let normalized = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        let rawToken: Substring
        if completing {
            if let sep = normalized.lastIndex(where: \.isWhitespace) {
                rawToken = normalized[normalized.index(after: sep)...]
            } else {
                rawToken = normalized[...]
            }
        } else {
            guard normalized.last == " " else { return false }
            let trimmed = normalized.dropLast()
            guard let lastChar = trimmed.last, !lastChar.isWhitespace else { return false }
            if let sep = trimmed.lastIndex(where: \.isWhitespace) {
                rawToken = trimmed[trimmed.index(after: sep)...]
            } else {
                rawToken = trimmed
            }
        }
        var token = rawToken.drop(while: { WordCompletionIndex.openingPunctuation.contains($0) })
        if !completing {
            while let last = token.last, WordCompletionIndex.closingPunctuation.contains(last) {
                token = token.dropLast()
            }
        }
        guard !token.isEmpty else { return false }
        let lower = token.lowercased()
        if lower.contains("://") || lower.contains("/") || lower.contains("\\") || lower.contains("@") {
            return true
        }
        if lower.hasPrefix("www.") || lower.hasPrefix("~") {
            return true
        }
        // Internal dot (e.g. "example.com", "file.swift") without trailing-sentence punctuation.
        if let dot = lower.firstIndex(of: "."), dot > lower.startIndex, lower.index(after: dot) < lower.endIndex {
            return true
        }
        return false
    }

    /// Restrict unsupported long stems only after checking explicit terms and references.
    /// Ordinary short stems and words with one or two letters remaining stay eligible.
    static func unsupportedStem(_ word: String, in index: WordCompletionIndex,
                                morphology: RussianMorphology?) -> Bool {
        guard word.count >= 7, !index.hasWordOrLongerForm(word) else { return false }
        return morphology?.morphologicalAnalysis(for: WordCompletionIndex.key(word)).isEmpty ?? true
    }

    static func isQueryFragment(_ before: String) -> Bool {
        let clause = before.suffix(256).split(omittingEmptySubsequences: false,
                                              whereSeparator: { $0.isNewline || $0 == ";" }).last ?? ""
        let parts = clause.lowercased().split(whereSeparator: { !$0.isLetter })
        guard let start = parts.lastIndex(of: "select") else { return false }
        return parts[start...].contains("from")
    }

    /// General algorithmic OOV typo & fused-word detector (zero word/phrase blacklists).
    /// Runs only when `word` is lowercase, not in the dictionary, and NOT a prefix of any dictionary word.
    static func isLikelyTypoOrFusedWord(_ word: String, in index: WordCompletionIndex,
                                        morphology: RussianMorphology? = nil) -> Bool {
        let normalized = word.precomposedStringWithCanonicalMapping
        let key = WordCompletionIndex.key(normalized)
        guard key.count >= 6, normalized == key, WordCompletionIndex.isWord(key) else { return false }
        guard !index.contains(key), index.candidates(for: key, limit: 1).isEmpty else { return false }
        if let morphology, morphology.isAvailable,
           !morphology.morphologicalAnalysis(for: key, includeYoVariants: false).isEmpty {
            return false
        }
        func isKnown(_ candidate: String) -> Bool {
            if index.contains(candidate) { return true }
            if let morphology, morphology.isAvailable,
               !morphology.morphologicalAnalysis(for: candidate, includeYoVariants: false).isEmpty {
                return true
            }
            return false
        }

        let chars = Array(key)
        let n = chars.count

        // 1. Fused 2-word compound (e.g. "добрыйдень" = "добрый" + "день", "переведитекст" = "переведи" + "текст").
        if n >= 6 {
            for split in 3...(n - 3) {
                let left = String(chars[0..<split])
                let right = String(chars[split..<n])
                if isKnown(left) && isKnown(right) { return true }
            }
        }

        // 2. Fused 3-word compound (e.g. "seeyousoon" = "see" + "you" + "soon").
        if n >= 9 {
            for s1 in 3...(n - 6) {
                let first = String(chars[0..<s1])
                guard isKnown(first) else { continue }
                for s2 in (s1 + 3)...(n - 3) {
                    let second = String(chars[s1..<s2])
                    guard isKnown(second) else { continue }
                    let third = String(chars[s2..<n])
                    if isKnown(third) { return true }
                }
            }
        }

        // 3. Single extra character / doubled letter typo (e.g. "докуммент" -> "документ",
        //    "конфигуратция" -> "конфигурация", "лампочкку" -> "лампочку" -> stem "лампочк").
        for i in 0..<n {
            var edited = chars
            edited.remove(at: i)
            let candidate = String(edited)
            if isKnown(candidate) { return true }
            if i + 1 < n, chars[i] == chars[i + 1], candidate.count >= 7 {
                let stem = String(candidate.dropLast())
                let endings = (key.utf8.first.map { $0 < 128 } ?? false)
                    ? ["s", "d", "e", "y"]
                    : ["а", "я", "о", "е", "ы", "и", "у", "ю"]
                if endings.contains(where: { isKnown(stem + $0) }) {
                    return true
                }
            }
        }

        // 4. Single adjacent transposition typo.
        for i in 0..<(n - 1) where chars[i] != chars[i + 1] {
            var edited = chars
            edited.swapAt(i, i + 1)
            if isKnown(String(edited)) { return true }
        }

        // 5. Single missing interior character typo (e.g. "соотвественно" -> "соответственно",
        //    "инфрмацию" -> "информацию", "occured" -> "occurred").
        // Never inserts at the end `n`, because appending at the end is a prefix, not a typo.
        if n >= 7 {
            let isASCII = key.utf8.first.map { $0 < 128 } ?? false
            let alphabet: [Character] = isASCII
                ? Array("abcdefghijklmnopqrstuvwxyz")
                : Array("абвгдеёжзийклмнопрстуфхцчшщъыьэюя")
            for i in 0..<n {
                for ch in alphabet {
                    var edited = chars
                    edited.insert(ch, at: i)
                    if isKnown(String(edited)) { return true }
                }
            }
        }

        return false
    }

    /// Evaluates a precomputed post-accept next-word follow-up through the exact same policy rules.
    static func prepareNextWord(before rawBefore: String, startsAtFieldStart: Bool,
                                next: @autoclosure () -> NextWordIndex?,
                                personal: @autoclosure () -> PersonalPredictionHistory? = nil,
                                morphology: RussianMorphology? = nil,
                                policy: Policy = .legacy) -> String? {
        let before = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        if policy.mode == .legacy {
            return next()?.predict(before: before, startsAtFieldStart: startsAtFieldStart)
        }
        let decision = evaluate(
            before: before, after: "", startsAtFieldStart: startsAtFieldStart,
            trigger: .nextWord, index: WordCompletionIndex(words: []), next: next(),
            personal: personal(), morphology: morphology, policy: policy,
            guards: GuardContext(allowLocalModel: false)
        )
        if case let .confident(suggestion) = decision {
            return suggestion.suffix
        }
        return nil
    }

    /// Manual trigger may surface close non-forbidden alternatives, but NEVER overrides hard forbid.
    static func applyManualTrigger(to decision: Decision, before rawBefore: String, startsAtFieldStart: Bool,
                                   index: @autoclosure () -> WordCompletionIndex,
                                   next: @autoclosure () -> NextWordIndex?) -> (decision: Decision, alternatives: [String]) {
        guard !decision.isForbidden else { return (decision, []) }
        let before = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        switch decision {
        case .forbid:
            return (decision, [])
        case let .protected(item):
            return (decision, [item.suffix])
        case let .confident(item):
            if !item.manualAlternatives.isEmpty {
                return (decision, Array(item.manualAlternatives.prefix(3)))
            }
            if item.source == .personal { return (decision, [item.suffix]) }
            let alts = rankedAlternatives(primarySuffix: item.suffix, prefix: item.prefix,
                                          before: before, startsAtFieldStart: startsAtFieldStart,
                                          index: index(), next: next())
            return (decision, alts)
        case let .uncertain(info):
            guard !PredictionReferenceIndex.isInsideCode(before),
                  !isURLOrPath(before: before, completing: !info.prefix.isEmpty) else {
                return (.forbid(PredictionReferenceIndex.isInsideCode(before) ? .insideCode : .urlOrPath), [])
            }
            let alts: [String]
            if !info.manualAlternatives.isEmpty {
                alts = Array(info.manualAlternatives.prefix(3))
            } else {
                alts = rankedAlternatives(primarySuffix: nil, prefix: info.prefix,
                                          before: before, startsAtFieldStart: startsAtFieldStart,
                                          index: index(), next: next())
            }
            if let first = alts.first {
                return (.confident(ConfidentSuggestion(prefix: info.prefix, suffix: first,
                                                       source: .dictionary, corroborated: false)), alts)
            }
            return (decision, [])
        }
    }

    static func rankedAlternatives(primarySuffix: String?, prefix: String, before: String,
                                   startsAtFieldStart: Bool,
                                   index: @autoclosure () -> WordCompletionIndex,
                                   next: @autoclosure () -> NextWordIndex?) -> [String] {
        var results: [String] = []
        if let primarySuffix { results.append(primarySuffix) }
        let more: [String]
        if prefix.isEmpty {
            more = next()?.alternatives(before: before.replacingOccurrences(of: "\u{00A0}", with: " "),
                                        startsAtFieldStart: startsAtFieldStart) ?? []
        } else {
            more = index().rankedSuffixes(for: prefix)
        }
        for suffix in more where results.count < 3 && !results.contains(suffix) {
            results.append(suffix)
        }
        return results
    }

    /// Evaluates text and guard state into one of four explicit outcomes:
    /// Hard Forbid, Protected Priority, Confident Auto-Show, or Uncertain.
    static func evaluate(before rawBefore: String, after: String, startsAtFieldStart: Bool,
                         endsAtFieldEnd: Bool = true, trigger: Trigger,
                         index: @autoclosure () -> WordCompletionIndex,
                         next: @autoclosure () -> NextWordIndex?,
                         references: @autoclosure () -> PredictionReferenceIndex? = nil,
                         useFieldReferences: Bool = false,
                         replySuffix: ((_ before: String, _ prefix: String) -> String?)? = nil,
                         personal: @autoclosure () -> PersonalPredictionHistory? = nil,
                         preparedNextWord: String? = nil,
                         dictionaryCompletion: ((String) -> String?)? = nil,
                         morphology: RussianMorphology? = nil,
                         policy: Policy = .legacy,
                         guards: GuardContext = .automatic) -> Decision {
        // 1. Hard-forbid environment & editor guards (never overridden, even on manual trigger).
        if guards.cancelled { return .forbid(.cancelled) }
        if guards.secureInput { return .forbid(.secureInput) }
        if guards.privateField { return .forbid(.privateField) }
        if guards.modeDisabled { return .forbid(.modeDisabled) }
        if guards.hasSelection { return .forbid(.selectionActive) }
        guard after.isEmpty || after.first?.isNewline == true else { return .forbid(.rightText) }

        if policy.hybridS2CompS4Next, policy.mode != .legacy {
            return evaluate(
                before: rawBefore, after: after, startsAtFieldStart: startsAtFieldStart,
                endsAtFieldEnd: endsAtFieldEnd, trigger: trigger,
                index: index(), next: next(), references: references(),
                useFieldReferences: useFieldReferences, replySuffix: replySuffix,
                personal: personal(), preparedNextWord: preparedNextWord,
                dictionaryCompletion: dictionaryCompletion, morphology: morphology,
                policy: policy.resolvedRouting(for: trigger), guards: guards
            )
        }

        let before = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        // Custom/external user servers MUST strictly retain legacy 0.6.2 request boundaries
        // and context limits (zero expanded experimental model routing).
        if policy.mode == .legacy || guards.usesExternalServer {
            return evaluateLegacy(
                before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                endsAtFieldEnd: endsAtFieldEnd, trigger: trigger,
                index: index(), next: next(), references: references(),
                useFieldReferences: useFieldReferences, replySuffix: replySuffix,
                personal: personal(), preparedNextWord: preparedNextWord,
                dictionaryCompletion: dictionaryCompletion, guards: guards
            )
        }
        if policy.mode == .unifiedRanker {
            return evaluateUnified(
                before: rawBefore, after: after, startsAtFieldStart: startsAtFieldStart,
                endsAtFieldEnd: endsAtFieldEnd, trigger: trigger,
                index: index(), next: next(), references: references(),
                useFieldReferences: useFieldReferences, replySuffix: replySuffix,
                personal: personal(), preparedNextWord: preparedNextWord,
                dictionaryCompletion: dictionaryCompletion, morphology: morphology,
                policy: policy, guards: guards
            ).decision
        }

        // Weighted confidence policy
        if PredictionReferenceIndex.isInsideCode(before) || isQueryFragment(before) {
            return .forbid(.insideCode)
        }

        switch trigger {
        case let .completion(useContext):
            if isURLOrPath(before: before, completing: true) {
                return .forbid(.urlOrPath)
            }
            guard let (prefix, term) = completionStart(before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                                                       dictionaryCompletion: dictionaryCompletion) else {
                return .forbid(.ineligible)
            }
            if let term {
                switch term {
                case let .reference(stem, suffix, source):
                    return .protected(ProtectedSuggestion(prefix: stem, suffix: suffix, source: source))
                case .skip:
                    return .forbid(.completedWord)
                default:
                    return .forbid(.ineligible)
                }
            }
            if let references = references(), useFieldReferences || !references.isEmpty {
                switch references.lookup(prefix: prefix, before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                                         endsAtFieldEnd: endsAtFieldEnd, useField: useFieldReferences) {
                case .finishedWord:
                    return .forbid(.completedWord)
                case let .suggestion(suffix, source):
                    guard !index().contains(prefix) else { return .forbid(.completedWord) }
                    return .protected(ProtectedSuggestion(prefix: prefix, suffix: suffix, source: source))
                case .noMatch:
                    break
                }
            }
            if let replySuffix, let suffix = replySuffix(before, prefix) {
                return .protected(ProtectedSuggestion(prefix: prefix, suffix: suffix, source: .reply))
            }
            // Completed word in frequency dictionary -> Hard Forbid (0 model calls, 0 suggestions).
            if index().contains(prefix) || (guards.pilotSafety && index().weakPilotContinuation(prefix)) {
                return .forbid(.completedWord)
            }
            if unsupportedStem(prefix, in: index(), morphology: morphology) ||
                isLikelyTypoOrFusedWord(prefix, in: index(), morphology: morphology) {
                return .forbid(.spellcheck)
            }
            let preceding = String(before.dropLast(prefix.count))
            if let personal = personal() {
                let context = useContext ? PersonalPredictionObservation.context(before: preceding,
                                                                                 startsAtFieldStart: startsAtFieldStart) : []
                if let suffix = personal.completion(for: prefix, after: context) {
                    return .confident(ConfidentSuggestion(prefix: prefix, suffix: suffix, source: .personal, corroborated: false))
                }
            }
            return assessCompletion(
                before: before, preceding: preceding, prefix: prefix,
                startsAtFieldStart: startsAtFieldStart, useContext: useContext,
                index: index(), next: next(), policy: policy, guards: guards
            )

        case .infill:
            return .forbid(.ineligible)

        case .nextWord:
            if isURLOrPath(before: before, completing: false) {
                return .forbid(.urlOrPath)
            }
            if before.last == " ",
               let prevWord = WordCompletionIndex.prefix(before: String(before.dropLast()), after: "",
                                                         startsAtFieldStart: startsAtFieldStart),
               isLikelyTypoOrFusedWord(prevWord, in: index(), morphology: morphology) {
                return .forbid(.spellcheck)
            }
            if let replySuffix, before.last == " ", before.dropLast().last?.isWhitespace == false,
               let word = replySuffix(before, "") {
                return .protected(ProtectedSuggestion(prefix: "", suffix: word, source: .reply))
            }
            let personalMatch: String?
            if before.last == " ", before.dropLast().last?.isWhitespace == false,
               let personal = personal() {
                let context = PersonalPredictionObservation.context(before: before, startsAtFieldStart: startsAtFieldStart)
                personalMatch = personal.nextWord(after: context)
            } else {
                personalMatch = nil
            }
            if let word = personalMatch {
                let nextLookup = next()?.lookup(before: before, startsAtFieldStart: startsAtFieldStart)
                let corroborated = nextLookup?.candidates.first?.word == word
                return .confident(ConfidentSuggestion(prefix: "", suffix: word, source: .personal, corroborated: corroborated))
            }
            // Next-word lookup (also validates any precomputed preparedNextWord through the exact same policy).
            let lookup = next()?.lookup(before: before, startsAtFieldStart: startsAtFieldStart) ?? .empty
            let evaluated = assessNextWord(
                lookup: lookup, before: before, startsAtFieldStart: startsAtFieldStart,
                policy: policy, guards: guards
            )
            if let prepared = preparedNextWord {
                if case let .confident(suggestion) = evaluated, suggestion.suffix == prepared {
                    return evaluated
                }
                // A weak or unverified preparedNextWord must NEVER bypass the policy!
                if case .forbid = evaluated { return evaluated }
                if case let .uncertain(info) = evaluated {
                    return .uncertain(UncertainOutcome(
                        reason: info.reason,
                        action: info.action,
                        prefix: info.prefix,
                        modelQuery: info.modelQuery,
                        manualAlternatives: info.manualAlternatives,
                        rejectedCandidate: info.rejectedCandidate ?? prepared
                    ))
                }
            }
            return evaluated
        }
    }

    private static func evaluateLegacy(before: String, after: String, startsAtFieldStart: Bool,
                                       endsAtFieldEnd: Bool, trigger: Trigger,
                                       index: WordCompletionIndex, next: NextWordIndex?,
                                       references: PredictionReferenceIndex?, useFieldReferences: Bool,
                                       replySuffix: ((_ before: String, _ prefix: String) -> String?)?,
                                       personal: PersonalPredictionHistory?,
                                       preparedNextWord: String?,
                                       dictionaryCompletion: ((String) -> String?)?,
                                       guards: GuardContext) -> Decision {
        if guards.pilotSafety {
            if PredictionReferenceIndex.isInsideCode(before) || isQueryFragment(before) {
                return .forbid(.insideCode)
            }
            if case .completion = trigger, isURLOrPath(before: before, completing: true) {
                return .forbid(.urlOrPath)
            }
        }
        switch trigger {
        case let .completion(useContext):
            guard let (prefix, term) = completionStart(before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                                                       dictionaryCompletion: dictionaryCompletion) else {
                return .forbid(.ineligible)
            }
            if let term {
                switch term {
                case let .reference(stem, suffix, source):
                    return .protected(ProtectedSuggestion(prefix: stem, suffix: suffix, source: source))
                default:
                    return .forbid(.completedWord)
                }
            }
            if let references, useFieldReferences || !references.isEmpty {
                if PredictionReferenceIndex.isInsideCode(before) { return .forbid(.insideCode) }
                switch references.lookup(prefix: prefix, before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                                         endsAtFieldEnd: endsAtFieldEnd, useField: useFieldReferences) {
                case .finishedWord:
                    return .forbid(.completedWord)
                case let .suggestion(suffix, source):
                    guard !index.contains(prefix) else { return .forbid(.completedWord) }
                    return .protected(ProtectedSuggestion(prefix: prefix, suffix: suffix, source: source))
                case .noMatch:
                    break
                }
            }
            if let replySuffix, !PredictionReferenceIndex.isInsideCode(before), let suffix = replySuffix(before, prefix) {
                return .protected(ProtectedSuggestion(prefix: prefix, suffix: suffix, source: .reply))
            }
            if guards.pilotSafety {
                if index.contains(prefix) || index.weakPilotContinuation(prefix) { return .forbid(.completedWord) }
                if unsupportedStem(prefix, in: index, morphology: nil) ||
                    isLikelyTypoOrFusedWord(prefix, in: index) { return .forbid(.spellcheck) }
            }
            let preceding = String(before.dropLast(prefix.count))
            if let personal, !PredictionReferenceIndex.isInsideCode(before) {
                let context = useContext ? PersonalPredictionObservation.context(before: preceding,
                                                                                 startsAtFieldStart: startsAtFieldStart) : []
                if let suffix = personal.completion(for: prefix, after: context), !index.contains(prefix) {
                    return .confident(ConfidentSuggestion(prefix: prefix, suffix: suffix, source: .personal, corroborated: false))
                }
            }
            let preferred = useContext ? next?.predict(before: preceding, startsAtFieldStart: startsAtFieldStart) : nil
            if let suffix = index.suffix(for: prefix, preferredWord: preferred) {
                return .confident(ConfidentSuggestion(prefix: prefix, suffix: suffix, source: .dictionary, corroborated: false))
            }
            let query = guards.allowLocalModel ? ModelQuery(before: before, prefix: prefix, contextWord: prefix) : nil
            return .uncertain(UncertainOutcome(
                reason: guards.allowLocalModel ? .noCandidate : .modelDisabled,
                action: .queryLocalModel,
                prefix: prefix,
                modelQuery: query,
                manualAlternatives: index.rankedSuffixes(for: prefix),
                rejectedCandidate: nil
            ))

        case .infill:
            return .forbid(.ineligible)

        case .nextWord:
            if guards.pilotSafety {
                if isURLOrPath(before: before, completing: false) { return .forbid(.urlOrPath) }
                if before.last == " ",
                   let word = WordCompletionIndex.prefix(before: String(before.dropLast()), after: "",
                                                         startsAtFieldStart: startsAtFieldStart),
                   isLikelyTypoOrFusedWord(word, in: index) { return .forbid(.spellcheck) }
            }
            if let replySuffix, before.last == " ", before.dropLast().last?.isWhitespace == false,
               !PredictionReferenceIndex.isInsideCode(before), let word = replySuffix(before, "") {
                return .protected(ProtectedSuggestion(prefix: "", suffix: word, source: .reply))
            }
            if before.last == " ", before.dropLast().last?.isWhitespace == false,
               let personal, !PredictionReferenceIndex.isInsideCode(before) {
                let context = PersonalPredictionObservation.context(before: before, startsAtFieldStart: startsAtFieldStart)
                if let word = personal.nextWord(after: context) {
                    return .confident(ConfidentSuggestion(prefix: "", suffix: word, source: .personal, corroborated: false))
                }
            }
            if let suffix = preparedNextWord ?? next?.predict(before: before, startsAtFieldStart: startsAtFieldStart) {
                return .confident(ConfidentSuggestion(prefix: "", suffix: suffix, source: .dictionary, corroborated: false))
            }
            guard before.last == " ",
                  let word = WordCompletionIndex.prefix(before: String(before.dropLast()), after: "",
                                                        startsAtFieldStart: startsAtFieldStart) else {
                return .forbid(.ineligible)
            }
            let query = guards.allowLocalModel ? ModelQuery(before: before, prefix: "", contextWord: word) : nil
            return .uncertain(UncertainOutcome(
                reason: guards.allowLocalModel ? .noCandidate : .modelDisabled,
                action: .queryLocalModel,
                prefix: "",
                modelQuery: query,
                manualAlternatives: next?.alternatives(before: before, startsAtFieldStart: startsAtFieldStart) ?? [],
                rejectedCandidate: nil
            ))
        }
    }

    private static func assessCompletion(before: String, preceding: String, prefix: String,
                                         startsAtFieldStart: Bool, useContext: Bool,
                                         index: WordCompletionIndex, next: NextWordIndex?,
                                         policy: Policy, guards: GuardContext) -> Decision {
        let nextLookup = useContext ? next?.lookup(before: preceding, startsAtFieldStart: startsAtFieldStart) : nil
        let confidentPreferred: String?
        if let nextLookup,
           case let .confident(nextSuggestion) = assessNextWord(
               lookup: nextLookup, before: preceding, startsAtFieldStart: startsAtFieldStart,
               policy: policy, guards: GuardContext(allowLocalModel: false)
           ) {
            confidentPreferred = nextSuggestion.suffix
        } else {
            confidentPreferred = nil
        }

        let candidates = index.candidates(for: prefix, limit: 5)
        let manualAlts = Array(candidates.prefix(3).map(\.suffix))
        func makeUncertain(reason: UncertaintyReason, rejected: String?) -> Decision {
            let allowQuery = policy.uncertaintyAction == .queryLocalModel
                && guards.allowsExpandedModelRouting
            let query: ModelQuery? = allowQuery
                ? ModelQuery(before: before, prefix: prefix, contextWord: prefix)
                : nil
            return .uncertain(UncertainOutcome(
                reason: reason,
                action: policy.uncertaintyAction,
                prefix: prefix,
                modelQuery: query,
                manualAlternatives: manualAlts,
                rejectedCandidate: rejected
            ))
        }

        guard let suffix = index.suffix(for: prefix, preferredWord: confidentPreferred) else {
            return makeUncertain(reason: candidates.isEmpty ? .noCandidate : .ambiguousCompletion,
                                 rejected: candidates.first?.suffix)
        }
        guard suffix.count >= policy.minCompletionSuffixLength else {
            // With preceding words the model can resolve case and number.
            // At a fresh line accept a short tail only if both corpora agree.
            if policy.minCompletionSuffixLength == 3, suffix.count == 2, prefix.count >= 4,
               (preceding.isEmpty && startsAtFieldStart || preceding.last?.isNewline == true),
               WordCompletionIndex.Language(word: prefix) == .ru,
               index.suffix(for: prefix, requireShortConsensus: true) == suffix {
                return .confident(ConfidentSuggestion(prefix: prefix, suffix: suffix,
                                                      source: .dictionary, corroborated: true,
                                                      shortEndingConfirmedByBothCorpora: true))
            }
            return makeUncertain(reason: .shortSuffix, rejected: suffix)
        }
        if let confidentPreferred,
           WordCompletionIndex.key(prefix + suffix) == WordCompletionIndex.key(confidentPreferred) {
            let corroborated = candidates.first?.word == WordCompletionIndex.key(confidentPreferred)
            return .confident(ConfidentSuggestion(prefix: prefix, suffix: suffix, source: .dictionary, corroborated: corroborated))
        }
        if candidates.count >= 2 {
            let first = candidates[0]
            let second = candidates[1]
            let auxCorroborates = first.hasAuxiliaryWeight && second.hasAuxiliaryWeight
                && first.auxiliaryWeight > second.auxiliaryWeight
            let contextCorroborates = nextLookup?.candidates.contains(where: { $0.word == first.word }) == true
            let leadOK = first.primaryWeight > 0 && (
                second.primaryWeight == 0 || Double(first.primaryWeight) >= Double(second.primaryWeight) * policy.minCompletionLeadRatio
            )
            // A frequent inflection alone is poor evidence for the case required
            // by a sentence. Defer near siblings only on managed Russian input.
            if useContext, preceding.contains(where: { $0.isLetter }), !contextCorroborates,
               policy.uncertaintyAction == .queryLocalModel, guards.allowsExpandedModelRouting,
               WordCompletionIndex.Language(word: prefix) == .ru,
               first.word.commonPrefix(with: second.word).count >= first.word.count - 2,
               Double(first.primaryWeight) < 4 * Double(second.primaryWeight) {
                return makeUncertain(reason: .ambiguousCompletion, rejected: suffix)
            }
            if leadOK || (first.primaryWeight > 0 && (auxCorroborates || contextCorroborates)) {
                return .confident(ConfidentSuggestion(
                    prefix: prefix, suffix: suffix, source: .dictionary,
                    corroborated: auxCorroborates || contextCorroborates
                ))
            }
            return makeUncertain(reason: .ambiguousCompletion, rejected: suffix)
        }
        return .confident(ConfidentSuggestion(prefix: prefix, suffix: suffix, source: .dictionary, corroborated: false))
    }

    private static func assessNextWord(lookup: NextWordIndex.Lookup, before: String,
                                       startsAtFieldStart: Bool, policy: Policy,
                                       guards: GuardContext) -> Decision {
        let contextWord: String?
        if before.last == " " {
            contextWord = WordCompletionIndex.prefix(before: String(before.dropLast()), after: "",
                                                     startsAtFieldStart: startsAtFieldStart)
        } else {
            contextWord = nil
        }

        if lookup.isEmpty && contextWord == nil {
            return .forbid(.ineligible)
        }

        let manualAlts = Array(lookup.candidates.map(\.word).prefix(3))
        func makeUncertain(reason: UncertaintyReason, rejected: String?) -> Decision {
            let query: ModelQuery?
            if policy.uncertaintyAction == .queryLocalModel && guards.allowsExpandedModelRouting, let contextWord {
                query = ModelQuery(before: before, prefix: "", contextWord: contextWord)
            } else {
                query = nil
            }
            return .uncertain(UncertainOutcome(
                reason: reason,
                action: policy.uncertaintyAction,
                prefix: "",
                modelQuery: query,
                manualAlternatives: manualAlts,
                rejectedCandidate: rejected
            ))
        }

        guard let top = lookup.candidates.first else {
            return makeUncertain(reason: .noCandidate, rejected: nil)
        }
        guard top.word.count >= policy.minNextWordLength else {
            return makeUncertain(reason: .shortSuffix, rejected: top.word)
        }

        let bothOrdersAgree = (lookup.twoWord?.candidates.first?.word == top.word)
            && (lookup.oneWord?.candidates.first?.word == top.word)

        if top.isManual && policy.trustManualPhrases {
            return .confident(ConfidentSuggestion(
                prefix: "", suffix: top.word, source: .dictionary,
                corroborated: bothOrdersAgree || top.frequency != nil
            ))
        }

        switch top.contextOrder {
        case .twoWord:
            if top.isLegacyFallback {
                if policy.allowLegacyTwoWordNextWord {
                    return .confident(ConfidentSuggestion(
                        prefix: "", suffix: top.word, source: .dictionary,
                        corroborated: bothOrdersAgree
                    ))
                }
                return makeUncertain(reason: .lowSupport, rejected: top.word)
            }
            if top.isSinglePublishedObservation {
                // Never treat a single published row from a truncated n-gram table as 100% probability.
                if bothOrdersAgree {
                    return .confident(ConfidentSuggestion(
                        prefix: "", suffix: top.word, source: .dictionary,
                        corroborated: true
                    ))
                }
                return makeUncertain(reason: .singlePublishedObservation, rejected: top.word)
            }
            guard top.hasCompetingData else {
                return makeUncertain(reason: .lowSupport, rejected: top.word)
            }
            guard top.totalObservedFrequency >= policy.minNextWordTotalFrequency else {
                return makeUncertain(reason: .lowSupport, rejected: top.word)
            }
            guard !top.isTie, let share = top.publishedShare, let relMargin = top.relativeMarginOverSecond else {
                return makeUncertain(reason: .lowMarginOrShare, rejected: top.word)
            }
            let effectiveShare = bothOrdersAgree ? policy.minNextWordPublishedShare * 0.75 : policy.minNextWordPublishedShare
            let effectiveMargin = bothOrdersAgree ? policy.minNextWordRelativeMargin * 0.5 : policy.minNextWordRelativeMargin
            if share >= effectiveShare && relMargin >= effectiveMargin {
                return .confident(ConfidentSuggestion(
                    prefix: "", suffix: top.word, source: .dictionary,
                    corroborated: bothOrdersAgree
                ))
            }
            return makeUncertain(reason: .lowMarginOrShare, rejected: top.word)

        case .oneWord:
            if top.isLegacyFallback {
                return makeUncertain(reason: .legacyUnweightedOneWord, rejected: top.word)
            }
            if top.isSinglePublishedObservation {
                return makeUncertain(reason: .singlePublishedObservation, rejected: top.word)
            }
            guard policy.allowUncorroboratedOneWordNextWord else {
                return makeUncertain(reason: .weakOneWordAssociation, rejected: top.word)
            }
            guard top.hasCompetingData else {
                return makeUncertain(reason: .lowSupport, rejected: top.word)
            }
            guard top.totalObservedFrequency >= policy.minNextWordTotalFrequency else {
                return makeUncertain(reason: .lowSupport, rejected: top.word)
            }
            guard !top.isTie, let share = top.publishedShare, let relMargin = top.relativeMarginOverSecond else {
                return makeUncertain(reason: .lowMarginOrShare, rejected: top.word)
            }
            if share >= policy.minNextWordPublishedShare && relMargin >= policy.minNextWordRelativeMargin {
                return .confident(ConfidentSuggestion(
                    prefix: "", suffix: top.word, source: .dictionary,
                    corroborated: false
                ))
            }
            return makeUncertain(reason: .lowMarginOrShare, rejected: top.word)
        }
    }

    /// Stage 4 unified pipeline evaluation combining multi-candidate frequency completions,
    /// weighted multi-candidate next-word lookup, allowed personal history, optional local model,
    /// Russian morphological agreement, and utility-based show/abstain gating.
    static func evaluateUnified(
        before rawBefore: String, after: String, startsAtFieldStart: Bool,
        endsAtFieldEnd: Bool = true, trigger: Trigger,
        index: @autoclosure () -> WordCompletionIndex,
        next: @autoclosure () -> NextWordIndex?,
        references: @autoclosure () -> PredictionReferenceIndex? = nil,
        useFieldReferences: Bool = false,
        replySuffix: ((_ before: String, _ prefix: String) -> String?)? = nil,
        personal: @autoclosure () -> PersonalPredictionHistory? = nil,
        preparedNextWord: String? = nil,
        dictionaryCompletion: ((String) -> String?)? = nil,
        morphology: RussianMorphology? = nil,
        lengthMode: PredictionLength = .phrase,
        maxVisibleCharacters: Int? = nil,
        timelinessProbability: Double = 1.0,
        modelCandidate: (suffix: String, score: PredictionRanker.ModelScore)? = nil,
        policy: Policy = .unified(),
        guards: GuardContext = .automatic
    ) -> UnifiedEvaluation {
        func forbid(_ reason: ForbidReason) -> UnifiedEvaluation {
            UnifiedEvaluation(
                decision: .forbid(reason),
                rankResult: nil,
                rawFastCandidates: [],
                rankContext: nil,
                isStrongImmediateAnswer: false,
                manualAlternatives: []
            )
        }
        func protect(_ suggestion: ProtectedSuggestion) -> UnifiedEvaluation {
            UnifiedEvaluation(
                decision: .protected(suggestion),
                rankResult: nil,
                rawFastCandidates: [],
                rankContext: nil,
                isStrongImmediateAnswer: true,
                manualAlternatives: [suggestion.suffix]
            )
        }

        // 1. Hard-forbid environment & editor guards.
        if guards.cancelled { return forbid(.cancelled) }
        if guards.secureInput { return forbid(.secureInput) }
        if guards.privateField { return forbid(.privateField) }
        if guards.modeDisabled { return forbid(.modeDisabled) }
        if guards.hasSelection { return forbid(.selectionActive) }
        guard after.isEmpty || after.first?.isNewline == true else { return forbid(.rightText) }

        let before = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        if PredictionReferenceIndex.isInsideCode(before) || isQueryFragment(before) {
            return forbid(.insideCode)
        }

        let effMorphology: RussianMorphology? = policy.rankerScoringConfig.enableMorphology ? morphology : nil
        // Fetch up to 16 raw dictionary candidates so CandidatePool can accurately track K=3/5/8 evictions.
        let poolLimit = max(16, policy.rankerPoolConfig.maxCandidates)

        switch trigger {
        case let .completion(useContext):
            if isURLOrPath(before: before, completing: true) {
                return forbid(.urlOrPath)
            }
            guard let (prefix, term) = completionStart(before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                                                       dictionaryCompletion: dictionaryCompletion) else {
                return forbid(.ineligible)
            }
            // Protected priority: explicit personal term, glossary/field, incoming reply.
            if let term {
                switch term {
                case let .reference(stem, suffix, source):
                    return protect(ProtectedSuggestion(prefix: stem, suffix: suffix, source: source))
                case .skip:
                    return forbid(.completedWord)
                default:
                    return forbid(.ineligible)
                }
            }
            let wordIndex = index()
            if let references = references(), useFieldReferences || !references.isEmpty {
                switch references.lookup(prefix: prefix, before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                                         endsAtFieldEnd: endsAtFieldEnd, useField: useFieldReferences) {
                case .finishedWord:
                    return forbid(.completedWord)
                case let .suggestion(suffix, source):
                    guard !wordIndex.contains(prefix) else { return forbid(.completedWord) }
                    return protect(ProtectedSuggestion(prefix: prefix, suffix: suffix, source: source))
                case .noMatch:
                    break
                }
            }
            if let replySuffix, let suffix = replySuffix(before, prefix) {
                return protect(ProtectedSuggestion(prefix: prefix, suffix: suffix, source: .reply))
            }

            // Preserve 0.6.2's >4x exact-word dominance rule:
            // - Truly completed words (where no longer form dominates by >4x) remain Hard Forbid (0 model calls, 0 shows).
            // - Prefixes that happen to be rare/short dictionary words while a longer word dominates >4x enter the pool.
            let prefixIsExact = wordIndex.contains(prefix)
            if guards.pilotSafety && wordIndex.weakPilotContinuation(prefix) { return forbid(.completedWord) }
            let legacyBestSuffix = wordIndex.suffix(for: prefix, preferredWord: nil)
            if prefixIsExact && (!policy.preserveExactWordDominanceRule || legacyBestSuffix == nil) {
                return forbid(.completedWord)
            }
            if !prefixIsExact && (unsupportedStem(prefix, in: wordIndex, morphology: effMorphology) ||
                isLikelyTypoOrFusedWord(prefix, in: wordIndex, morphology: effMorphology)) {
                return forbid(.spellcheck)
            }
            // Also catch inflected Russian finished words missing from words_ru.json when OpenCorpora
            // confirms `prefix` is an exact valid wordform that grammatically agrees with left context
            // (e.g. "без шаблонных фраз" -> "фраз" is already a complete agreeing genitive plural).
            if !prefixIsExact, let effMorphology, effMorphology.isAvailable,
               !effMorphology.morphologicalAnalysis(for: prefix, includeYoVariants: false).isEmpty {
                let precedingWords = String(before.dropLast(prefix.count))
                    .split(whereSeparator: \.isWhitespace).map(String.init)
                if effMorphology.agreementScore(leftContextWords: precedingWords, candidateWord: prefix, prefix: "").score > 0 {
                    return forbid(.completedWord)
                }
            }

            let preceding = String(before.dropLast(prefix.count))
            let normalizedPrefix = prefix.precomposedStringWithCanonicalMapping
            let prefixKey = WordCompletionIndex.key(normalizedPrefix)
            let isAllUpper = normalizedPrefix == normalizedPrefix.uppercased() && normalizedPrefix != prefixKey

            var rawFast: [PredictionRanker.RawCandidate] = []
            var seenLowerSuffixes: Set<String> = []

            if !prefixIsExact {
                let dictCandidates = wordIndex.candidates(for: prefix, limit: poolLimit)
                let topPrimary = dictCandidates.first?.primaryWeight ?? 0
                let isRanked = dictCandidates.first?.isRankedScale ?? false
                for cand in dictCandidates {
                    seenLowerSuffixes.insert(cand.suffix.precomposedStringWithCanonicalMapping.lowercased())
                    rawFast.append(PredictionRanker.RawCandidate(
                        insertionSuffix: cand.suffix,
                        fullForm: prefix + cand.suffix,
                        task: .completion,
                        sources: [.frequencyDict],
                        completionWeights: PredictionRanker.CompletionWeights(completionCandidate: cand)
                    ))
                }
                // Capture 2-char frequency-dominant suffixes or unique 3+-char forms returned by index.suffix(for:).
                if let legacyBestSuffix {
                    let key = legacyBestSuffix.precomposedStringWithCanonicalMapping.lowercased()
                    if !seenLowerSuffixes.contains(key) {
                        seenLowerSuffixes.insert(key)
                        let syntheticPrimary = topPrimary > 0 ? max(topPrimary * 5 / 4, topPrimary + 1) : 1000
                        rawFast.append(PredictionRanker.RawCandidate(
                            insertionSuffix: legacyBestSuffix,
                            fullForm: prefix + legacyBestSuffix,
                            task: .completion,
                            sources: [.frequencyDict],
                            completionWeights: PredictionRanker.CompletionWeights(
                                primary: syntheticPrimary,
                                auxiliary: 0,
                                hasPrimary: true,
                                hasAuxiliary: false,
                                isRankedScale: isRanked
                            )
                        ))
                    }
                }
            } else if let dominantSuffix = legacyBestSuffix {
                // Prefix is in dictionary, but a longer word strictly dominates by >4x.
                seenLowerSuffixes.insert(dominantSuffix.precomposedStringWithCanonicalMapping.lowercased())
                rawFast.append(PredictionRanker.RawCandidate(
                    insertionSuffix: dominantSuffix,
                    fullForm: prefix + dominantSuffix,
                    task: .completion,
                    sources: [.frequencyDict],
                    completionWeights: PredictionRanker.CompletionWeights(
                        primary: 4000,
                        auxiliary: 0,
                        hasPrimary: true,
                        hasAuxiliary: false,
                        isRankedScale: false
                    )
                ))
            }

            // Context support from next-word table ONLY when useContext is enabled (respects disabled next-word toggle).
            if useContext, let nextLookup = next()?.lookup(before: preceding, startsAtFieldStart: startsAtFieldStart) {
                let twoWords = Set(nextLookup.twoWord?.candidates.map(\.word) ?? [])
                let oneWords = Set(nextLookup.oneWord?.candidates.map(\.word) ?? [])
                for nw in nextLookup.candidates where nw.word.hasPrefix(prefixKey) && nw.word.count > prefixKey.count {
                    let rawTail = String(nw.word.dropFirst(prefixKey.count))
                    let casedTail = isAllUpper ? rawTail.uppercased() : rawTail
                    // On exact-word prefixes, only allow context corroboration matching the >4x dominant form.
                    if prefixIsExact && !seenLowerSuffixes.contains(casedTail.precomposedStringWithCanonicalMapping.lowercased()) {
                        continue
                    }
                    let bothAgree = twoWords.contains(nw.word) && oneWords.contains(nw.word)
                    rawFast.append(PredictionRanker.RawCandidate(
                        insertionSuffix: casedTail,
                        fullForm: prefix + casedTail,
                        task: .completion,
                        sources: [.nextWordPhrases],
                        contextSupport: PredictionRanker.ContextSupport(nextWordCandidate: nw, bothOrdersAgree: bothAgree)
                    ))
                }
            }

            // Allowed personal learned history (competes via wHistory + reserved history slot).
            let personalHistory = personal()
            if let personalHistory {
                let context = useContext ? PersonalPredictionObservation.context(before: preceding,
                                                                                 startsAtFieldStart: startsAtFieldStart) : []
                if let histSuffix = personalHistory.completion(for: prefix, after: context) {
                    if !prefixIsExact || seenLowerSuffixes.contains(histSuffix.precomposedStringWithCanonicalMapping.lowercased()) {
                        rawFast.append(PredictionRanker.RawCandidate(
                            insertionSuffix: histSuffix,
                            fullForm: prefix + histSuffix,
                            task: .completion,
                            sources: [.learnedHistory],
                            historyScore: 0.85
                        ))
                    }
                }
            }

            var allCandidates = rawFast
            if let modelCandidate, !modelCandidate.suffix.isEmpty, !prefixIsExact {
                allCandidates.append(PredictionRanker.RawCandidate(
                    insertionSuffix: modelCandidate.suffix,
                    fullForm: prefix + modelCandidate.suffix,
                    task: .completion,
                    sources: [.localModel],
                    modelScore: modelCandidate.score
                ))
            }

            let rankContext = PredictionRanker.RankContext(
                before: before,
                prefix: prefix,
                task: .completion,
                lengthMode: lengthMode,
                maxVisibleCharacters: maxVisibleCharacters,
                modelEnabled: guards.allowLocalModel,
                historyAllowed: personalHistory != nil,
                prefixIsCompletedWord: prefixIsExact,
                isForbidden: false,
                timelinessProbability: timelinessProbability
            )
            let rankResult = PredictionRanker.rank(
                candidates: allCandidates,
                context: rankContext,
                poolConfig: policy.rankerPoolConfig,
                scoringConfig: policy.rankerScoringConfig,
                utilityPolicy: policy.rankerUtilityPolicy,
                morphology: effMorphology
            )
            return wrapUnifiedResult(
                rankResult: rankResult,
                rawFastCandidates: rawFast,
                rankContext: rankContext,
                before: before,
                prefix: prefix,
                contextWord: prefix,
                allowModelQuery: !prefixIsExact,
                preparedFallback: nil,
                policy: policy,
                guards: guards
            )

        case .infill:
            return forbid(.ineligible)

        case .nextWord:
            if isURLOrPath(before: before, completing: false) {
                return forbid(.urlOrPath)
            }
            if let replySuffix, before.last == " ", before.dropLast().last?.isWhitespace == false,
               let word = replySuffix(before, "") {
                return protect(ProtectedSuggestion(prefix: "", suffix: word, source: .reply))
            }

            let contextWord: String?
            if before.last == " " {
                contextWord = WordCompletionIndex.prefix(before: String(before.dropLast()), after: "",
                                                         startsAtFieldStart: startsAtFieldStart)
            } else {
                contextWord = nil
            }
            if let contextWord, isLikelyTypoOrFusedWord(contextWord, in: index(), morphology: effMorphology) {
                return forbid(.spellcheck)
            }

            let lookup = next()?.lookup(before: before, startsAtFieldStart: startsAtFieldStart) ?? .empty
            let personalHistory = personal()
            let personalContext: [String]
            if before.last == " ", before.dropLast().last?.isWhitespace == false, personalHistory != nil {
                personalContext = PersonalPredictionObservation.context(before: before, startsAtFieldStart: startsAtFieldStart)
            } else {
                personalContext = []
            }
            let personalMatch = personalHistory?.nextWord(after: personalContext)

            if lookup.isEmpty && personalMatch == nil && modelCandidate == nil && contextWord == nil {
                return forbid(.ineligible)
            }

            var rawFast: [PredictionRanker.RawCandidate] = []
            let twoWords = Set(lookup.twoWord?.candidates.map(\.word) ?? [])
            let oneWords = Set(lookup.oneWord?.candidates.map(\.word) ?? [])
            for cand in lookup.candidates {
                let bothAgree = twoWords.contains(cand.word) && oneWords.contains(cand.word)
                rawFast.append(PredictionRanker.RawCandidate(
                    insertionSuffix: cand.word,
                    fullForm: cand.word,
                    task: .nextWord,
                    sources: [.nextWordPhrases],
                    contextSupport: PredictionRanker.ContextSupport(nextWordCandidate: cand, bothOrdersAgree: bothAgree)
                ))
            }
            if let personalMatch {
                rawFast.append(PredictionRanker.RawCandidate(
                    insertionSuffix: personalMatch,
                    fullForm: personalMatch,
                    task: .nextWord,
                    sources: [.learnedHistory],
                    // Only a repeated, unambiguous pair can reach the
                    // calibrated history-only evidence floor (1 × 0.40).
                    historyScore: personalContext.count == 2 ? 1.0 : 0.85
                ))
            }

            var allCandidates = rawFast
            if let modelCandidate, !modelCandidate.suffix.isEmpty {
                allCandidates.append(PredictionRanker.RawCandidate(
                    insertionSuffix: modelCandidate.suffix,
                    fullForm: modelCandidate.suffix,
                    task: .nextWord,
                    sources: [.localModel],
                    modelScore: modelCandidate.score
                ))
            }

            let rankContext = PredictionRanker.RankContext(
                before: before,
                prefix: "",
                task: .nextWord,
                lengthMode: lengthMode,
                maxVisibleCharacters: maxVisibleCharacters,
                modelEnabled: guards.allowLocalModel,
                historyAllowed: personalHistory != nil,
                prefixIsCompletedWord: false,
                isForbidden: false,
                timelinessProbability: timelinessProbability
            )
            let rankResult = PredictionRanker.rank(
                candidates: allCandidates,
                context: rankContext,
                poolConfig: policy.rankerPoolConfig,
                scoringConfig: policy.rankerScoringConfig,
                utilityPolicy: policy.rankerUtilityPolicy,
                morphology: effMorphology
            )
            return wrapUnifiedResult(
                rankResult: rankResult,
                rawFastCandidates: rawFast,
                rankContext: rankContext,
                before: before,
                prefix: "",
                contextWord: contextWord,
                allowModelQuery: contextWord != nil,
                preparedFallback: preparedNextWord,
                policy: policy,
                guards: guards
            )
        }
    }

    private static func wrapUnifiedResult(
        rankResult: PredictionRanker.RankResult,
        rawFastCandidates: [PredictionRanker.RawCandidate],
        rankContext: PredictionRanker.RankContext,
        before: String,
        prefix: String,
        contextWord: String?,
        allowModelQuery: Bool,
        preparedFallback: String?,
        policy: Policy,
        guards: GuardContext
    ) -> UnifiedEvaluation {
        let manualAlts = rankResult.manualAlternatives(maxCount: 3).map(\.candidate.insertionSuffix)
        switch rankResult.decision {
        case .forbid:
            return UnifiedEvaluation(
                decision: .forbid(.ineligible),
                rankResult: rankResult,
                rawFastCandidates: rawFastCandidates,
                rankContext: rankContext,
                isStrongImmediateAnswer: false,
                manualAlternatives: []
            )
        case let .protected(winner):
            let refSource: PredictionReferenceIndex.Source
            switch winner.candidate.primaryOrigin {
            case .personalTerm: refSource = .personalDictionary
            case .glossary: refSource = .glossary
            case .incomingReply: refSource = .reply
            default: refSource = .field
            }
            return UnifiedEvaluation(
                decision: .protected(ProtectedSuggestion(prefix: prefix, suffix: winner.candidate.insertionSuffix, source: refSource)),
                rankResult: rankResult,
                rawFastCandidates: rawFastCandidates,
                rankContext: rankContext,
                isStrongImmediateAnswer: true,
                manualAlternatives: [winner.candidate.insertionSuffix]
            )
        case let .show(winner):
            let source: ConfidentSuggestion.Source = winner.candidate.primaryOrigin == .learnedHistory ? .personal : .dictionary
            let suggestion = ConfidentSuggestion(
                prefix: prefix,
                suffix: winner.candidate.insertionSuffix,
                source: source,
                corroborated: winner.candidate.hasMultiSourceCorroboration,
                manualAlternatives: manualAlts
            )
            return UnifiedEvaluation(
                decision: .confident(suggestion),
                rankResult: rankResult,
                rawFastCandidates: rawFastCandidates,
                rankContext: rankContext,
                isStrongImmediateAnswer: rankResult.isStrongImmediateAnswer,
                manualAlternatives: manualAlts
            )
        case let .abstain(reason):
            let mappedReason: UncertaintyReason
            switch reason {
            case .noCandidates: mappedReason = .noCandidate
            case .forbidden: mappedReason = .noCandidate
            case .insufficientVisibleLength: mappedReason = .shortSuffix
            case .insufficientMargin: mappedReason = .lowMarginOrShare
            case .lowQuality, .nonPositiveUtility, .missedTimeliness: mappedReason = .lowSupport
            }
            let query: ModelQuery?
            if allowModelQuery, policy.uncertaintyAction == .queryLocalModel, guards.allowsExpandedModelRouting, let contextWord {
                query = ModelQuery(before: before, prefix: prefix, contextWord: contextWord)
            } else {
                query = nil
            }
            let outcome = UncertainOutcome(
                reason: mappedReason,
                action: policy.uncertaintyAction,
                prefix: prefix,
                modelQuery: query,
                manualAlternatives: manualAlts,
                rejectedCandidate: rankResult.ranked.first?.candidate.insertionSuffix ?? preparedFallback
            )
            return UnifiedEvaluation(
                decision: .uncertain(outcome),
                rankResult: rankResult,
                rawFastCandidates: rawFastCandidates,
                rankContext: rankContext,
                isStrongImmediateAnswer: false,
                manualAlternatives: manualAlts
            )
        }
    }

    static func resolve(before rawBefore: String, after: String, startsAtFieldStart: Bool,
                        endsAtFieldEnd: Bool = true, trigger: Trigger,
                        index: @autoclosure () -> WordCompletionIndex,
                        next: @autoclosure () -> NextWordIndex?,
                        references: @autoclosure () -> PredictionReferenceIndex? = nil,
                        useFieldReferences: Bool = false,
                        replySuffix: ((_ before: String, _ prefix: String) -> String?)? = nil,
                        personal: @autoclosure () -> PersonalPredictionHistory? = nil,
                        preparedNextWord: String? = nil,
                        dictionaryCompletion: ((String) -> String?)? = nil,
                        morphology: RussianMorphology? = nil,
                        policy: Policy = .legacy,
                        guards: GuardContext = .automatic) -> Choice {
        evaluate(
            before: rawBefore, after: after, startsAtFieldStart: startsAtFieldStart,
            endsAtFieldEnd: endsAtFieldEnd, trigger: trigger,
            index: index(), next: next(), references: references(),
            useFieldReferences: useFieldReferences, replySuffix: replySuffix,
            personal: personal(), preparedNextWord: preparedNextWord,
            dictionaryCompletion: dictionaryCompletion, morphology: morphology,
            policy: policy, guards: guards
        ).choice
    }
}

/// A preset can only be requested when packaging a local development build.
struct PredictionBuild {
    static let current = PredictionBuild(
        bundleID: Bundle.main.bundleIdentifier,
        hybridQwen: Bundle.main.object(forInfoDictionaryKey: "KeyboopHybridQwen") as? Bool == true
    )
    let bundleID: String?
    let hybridQwen: Bool
    private var isLocal: Bool { bundleID == "ru.keyboop.app.dev" }
    private var isolated: Bool { bundleID == "ru.keyboop.app.stage46" }
    var showsPolicy: Bool { isolated || isLocal }
    var hasSafetyFilters: Bool { isolated || (isLocal && hybridQwen) }

    // Only switch an already enabled, managed model. Never enable an external
    // endpoint or change a user's choice on subsequent application launches.
    func configureOnce(_ defaults: UserDefaults = .standard) {
        let applied = "keyboop.local.didConfigureHybridQwen065"
        guard isLocal, hybridQwen, !defaults.bool(forKey: applied),
              defaults.bool(forKey: "predictiveLocalModelEnabled"),
              defaults.object(forKey: "predictionExternalServer") as? Bool == false else { return }
        defaults.set("hybrid-s2comp-s4next", forKey: PredictionDecision.Policy.localModeDefaultsKey)
        defaults.set("qwen3-0.6b-base", forKey: "predictionModelID")
        defaults.set(true, forKey: applied)
    }
}
