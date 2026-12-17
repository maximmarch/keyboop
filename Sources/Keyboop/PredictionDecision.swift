import Foundation

/// Local-only (non-synced) prediction policy selector.
/// Defaults to `.legacy` for 0.6.2 compatibility and instant rollback.
enum PredictionPolicyMode: String, Equatable, Hashable, CaseIterable {
    case legacy
    case weightedConfidence
}

/// Text-only routing shared by live predictions and evaluation. AX checks and network work stay with the caller.
enum PredictionDecision {
    static let debounceMS = 120
    static let modelBudgetMS = 650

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

        // Local-only keys (intentionally excluded from synced AppSettings).
        static let localModeDefaultsKey = "keyboop.local.predictionPolicyMode"
        static let localUncertaintyDefaultsKey = "keyboop.local.predictionUncertaintyAction"

        static func localCurrent(defaults: UserDefaults = .standard,
                                 environment: [String: String] = ProcessInfo.processInfo.environment) -> Policy {
            let modeRaw = environment["KEYBOOP_PREDICTION_POLICY_MODE"] ?? defaults.string(forKey: localModeDefaultsKey)
            guard let modeRaw, let mode = PredictionPolicyMode(rawValue: modeRaw), mode != .legacy else {
                return .legacy
            }
            let actionRaw = environment["KEYBOOP_PREDICTION_UNCERTAINTY_ACTION"] ?? defaults.string(forKey: localUncertaintyDefaultsKey)
            let action = actionRaw.flatMap(UncertaintyAction.init(rawValue:)) ?? .queryLocalModel
            return .weighted(uncertainty: action)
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

    /// Evaluates a precomputed post-accept next-word follow-up through the exact same policy rules.
    static func prepareNextWord(before rawBefore: String, startsAtFieldStart: Bool,
                                next: @autoclosure () -> NextWordIndex?,
                                personal: @autoclosure () -> PersonalPredictionHistory? = nil,
                                policy: Policy = .legacy) -> String? {
        let before = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        if policy.mode == .legacy {
            return next()?.predict(before: before, startsAtFieldStart: startsAtFieldStart)
        }
        let decision = evaluate(
            before: before, after: "", startsAtFieldStart: startsAtFieldStart,
            trigger: .nextWord, index: WordCompletionIndex(words: []), next: next(),
            personal: personal(), policy: policy,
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
                         policy: Policy = .legacy,
                         guards: GuardContext = .automatic) -> Decision {
        // 1. Hard-forbid environment & editor guards (never overridden, even on manual trigger).
        if guards.cancelled { return .forbid(.cancelled) }
        if guards.secureInput { return .forbid(.secureInput) }
        if guards.privateField { return .forbid(.privateField) }
        if guards.modeDisabled { return .forbid(.modeDisabled) }
        if guards.hasSelection { return .forbid(.selectionActive) }
        guard after.isEmpty || after.first?.isNewline == true else { return .forbid(.rightText) }

        let before = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        if policy.mode == .legacy {
            return evaluateLegacy(
                before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                endsAtFieldEnd: endsAtFieldEnd, trigger: trigger,
                index: index(), next: next(), references: references(),
                useFieldReferences: useFieldReferences, replySuffix: replySuffix,
                personal: personal(), preparedNextWord: preparedNextWord,
                dictionaryCompletion: dictionaryCompletion, guards: guards
            )
        }

        // Weighted confidence policy
        if PredictionReferenceIndex.isInsideCode(before) {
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
            if index().contains(prefix) {
                return .forbid(.completedWord)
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
            let query: ModelQuery? = (policy.uncertaintyAction == .queryLocalModel && guards.allowLocalModel)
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
            if policy.uncertaintyAction == .queryLocalModel && guards.allowLocalModel, let contextWord {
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
                        policy: Policy = .legacy,
                        guards: GuardContext = .automatic) -> Choice {
        evaluate(
            before: rawBefore, after: after, startsAtFieldStart: startsAtFieldStart,
            endsAtFieldEnd: endsAtFieldEnd, trigger: trigger,
            index: index(), next: next(), references: references(),
            useFieldReferences: useFieldReferences, replySuffix: replySuffix,
            personal: personal(), preparedNextWord: preparedNextWord,
            dictionaryCompletion: dictionaryCompletion,
            policy: policy, guards: guards
        ).choice
    }
}
