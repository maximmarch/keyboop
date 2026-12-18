import AppKit
import Foundation

enum SystemWordFinding: String, Equatable {
    case complete, prefix, likelyTypo, unknown, unavailable
}

struct SystemWordQuery: Hashable {
    enum Mode: Hashable { case completion, previous }

    let word: String
    let mode: Mode
    private let languageCode: String

    init?(_ word: String, mode: Mode) {
        let key = WordCompletionIndex.key(word)
        guard (3...32).contains(key.count), WordCompletionIndex.isWord(key) else { return nil }
        self.word = word.precomposedStringWithCanonicalMapping
        self.mode = mode
        self.languageCode = key.utf8.first! < 128 ? "en" : "ru"
    }

    func language(in available: [String]) -> String? {
        available.first {
            let code = $0.lowercased().prefix { $0 != "_" && $0 != "-" }
            return code == languageCode
        }
    }

    func assess(spelled: Bool, completions: [String]?, guesses: [String]?) -> SystemWordFinding {
        if spelled { return .complete }
        let key = WordCompletionIndex.key(word)
        if mode == .completion {
            guard let completions else { return .unknown }
            if completions.contains(where: { WordCompletionIndex.key($0).hasPrefix(key) }) { return .prefix }
        }
        guard word == key, key.count >= 4, let guesses else { return .unknown }
        // Multi-word fused guess (e.g. "добрый день" for "добрыйдень", "see you soon" for "seeyousoon").
        let isASCII = key.utf8.first.map { $0 < 128 }
        for guess in guesses {
            let parts = guess.split(separator: " ").map { WordCompletionIndex.key(String($0)) }
            if parts.count >= 2,
               parts.allSatisfy({ WordCompletionIndex.isWord($0) && $0.utf8.first.map { $0 < 128 } == isASCII }),
               parts.joined() == key {
                return .likelyTypo
            }
        }
        let close = Set(guesses.lazy.map(WordCompletionIndex.key).filter {
            WordCompletionIndex.isWord($0) && $0.utf8.first.map { $0 < 128 } == isASCII &&
                !$0.hasPrefix(key) && SymmetricDeleteIndex.isOneEdit(key, $0)
        })
        return close.count == 1 ? .likelyTypo : .unknown
    }

    func gate(_ choice: PredictionDecision.Choice, finding: SystemWordFinding) -> PredictionDecision.Choice {
        switch choice {
        case .dictionary, .model:
            if finding == .likelyTypo || (mode == .completion && finding == .complete) {
                return .skip(.spellcheck)
            }
            return choice
        case .skip, .reference, .personal:
            return choice
        }
    }

    func gate(_ decision: PredictionDecision.Decision, finding: SystemWordFinding) -> PredictionDecision.Decision {
        switch decision {
        case .forbid, .protected:
            return decision
        case let .confident(item):
            guard item.source == .dictionary else { return decision }
            // macOS accepts some abbreviations as complete words. Only the
            // line-initial, non-exact consensus path can override that result.
            if mode == .completion, finding == .complete, item.prefix == word,
               item.shortEndingConfirmedByBothCorpora { return decision }
            if finding == .likelyTypo || (mode == .completion && finding == .complete) {
                return .forbid(.spellcheck)
            }
            return decision
        case .uncertain:
            if finding == .likelyTypo || (mode == .completion && finding == .complete) {
                return .forbid(.spellcheck)
            }
            return decision
        }
    }
}

extension PredictionDecision.Choice {
    func systemQuery(before: String, startsAtFieldStart: Bool) -> SystemWordQuery? {
        let prefix: String
        switch self {
        case let .dictionary(stem, _), let .model(_, stem, _): prefix = stem
        case .skip, .reference, .personal: return nil
        }
        if !prefix.isEmpty { return SystemWordQuery(prefix, mode: .completion) }
        let normalized = before.replacingOccurrences(of: "\u{00A0}", with: " ")
        guard normalized.last == " ",
              let word = WordCompletionIndex.prefix(before: String(normalized.dropLast()), after: "",
                                                    startsAtFieldStart: startsAtFieldStart) else { return nil }
        return SystemWordQuery(word, mode: .previous)
    }
}

extension PredictionDecision.Decision {
    func systemQuery(before: String, startsAtFieldStart: Bool) -> SystemWordQuery? {
        let prefix: String
        switch self {
        case .forbid, .protected:
            return nil
        case let .confident(item):
            guard item.source == .dictionary else { return nil }
            prefix = item.prefix
        case let .uncertain(info):
            prefix = info.prefix
        }
        if !prefix.isEmpty { return SystemWordQuery(prefix, mode: .completion) }
        let normalized = before.replacingOccurrences(of: "\u{00A0}", with: " ")
        guard normalized.last == " ",
              let word = WordCompletionIndex.prefix(before: String(normalized.dropLast()), after: "",
                                                    startsAtFieldStart: startsAtFieldStart) else { return nil }
        return SystemWordQuery(word, mode: .previous)
    }
}

extension PredictionDecision {
    struct PipelineResult: Equatable {
        let decision: Decision
        let suffix: String?
        let alternatives: [String]
        let queriedModel: Bool
    }

    /// Synchronous end-to-end policy orchestrator enforcing exact stage ordering:
    /// 1) Hard-forbid & protected/confident/uncertain evaluation
    /// 2) System spelling gate BEFORE manual trigger and BEFORE any model call
    /// 3) Manual trigger alternative promotion (never overriding hard forbid)
    /// 4) Model query ONLY when uncertain + `.queryLocalModel` + enabled, with ZERO fallback to rejected weak candidates.
    static func runPipeline(before rawBefore: String, after: String, startsAtFieldStart: Bool,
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
                            guards: GuardContext = .automatic,
                            spellCheck: ((SystemWordQuery) -> SystemWordFinding)? = nil,
                            queryModel: ((ModelQuery) -> String?)? = nil) -> PipelineResult {
        var decision = evaluate(
            before: rawBefore, after: after, startsAtFieldStart: startsAtFieldStart,
            endsAtFieldEnd: endsAtFieldEnd, trigger: trigger,
            index: index(), next: next(), references: references(),
            useFieldReferences: useFieldReferences, replySuffix: replySuffix,
            personal: personal(), preparedNextWord: preparedNextWord,
            dictionaryCompletion: dictionaryCompletion,
            policy: policy, guards: guards
        )
        if decision.isForbidden {
            return PipelineResult(decision: decision, suffix: nil, alternatives: [], queriedModel: false)
        }

        // System spelling gate runs BEFORE manual trigger promotion and BEFORE any model call.
        let needsSpellingGate: Bool
        switch decision {
        case .confident(let item):
            needsSpellingGate = item.source == .dictionary
        case .uncertain:
            needsSpellingGate = guards.requested || decision.shouldQueryModel
        case .forbid, .protected:
            needsSpellingGate = false
        }
        if needsSpellingGate, let spellCheck,
           let query = decision.systemQuery(before: rawBefore, startsAtFieldStart: startsAtFieldStart),
           query.mode != .previous || !index().contains(query.word) {
            decision = query.gate(decision, finding: spellCheck(query))
            if decision.isForbidden {
                return PipelineResult(decision: decision, suffix: nil, alternatives: [], queriedModel: false)
            }
        }

        var alternatives: [String] = []
        if guards.requested {
            let manual = applyManualTrigger(
                to: decision, before: rawBefore, startsAtFieldStart: startsAtFieldStart,
                index: index(), next: next()
            )
            decision = manual.decision
            alternatives = manual.alternatives
            if decision.isForbidden {
                return PipelineResult(decision: decision, suffix: nil, alternatives: [], queriedModel: false)
            }
        }

        switch decision {
        case .forbid:
            return PipelineResult(decision: decision, suffix: nil, alternatives: [], queriedModel: false)
        case let .protected(item):
            return PipelineResult(decision: decision, suffix: item.suffix, alternatives: [item.suffix], queriedModel: false)
        case let .confident(item):
            let alts = alternatives.isEmpty
                ? (item.source == .personal ? [item.suffix] : rankedAlternatives(
                    primarySuffix: item.suffix, prefix: item.prefix, before: rawBefore,
                    startsAtFieldStart: startsAtFieldStart, index: index(), next: next()
                ))
                : alternatives
            return PipelineResult(decision: decision, suffix: item.suffix, alternatives: alts, queriedModel: false)
        case let .uncertain(info):
            if info.action == .queryLocalModel, guards.allowLocalModel,
               let modelQuery = info.modelQuery, let queryModel {
                let modelText = queryModel(modelQuery)
                // NEVER fall back to info.rejectedCandidate on timeout, unavailable, or nil answer.
                return PipelineResult(
                    decision: decision,
                    suffix: modelText,
                    alternatives: modelText.map { [$0] } ?? [],
                    queriedModel: true
                )
            }
            return PipelineResult(decision: decision, suffix: nil, alternatives: [], queriedModel: false)
        }
    }
}

/// Keeps the synchronous AppKit probe on the main queue and lets the prediction worker fail open.
final class SystemWordRecognizer {
    static let shared = SystemWordRecognizer(probe: appleProbe)

    private let probeQueue: DispatchQueue
    private let minInterval: UInt64
    private let budgetMS: Int
    private let probe: (SystemWordQuery) -> SystemWordFinding
    private let lock = NSLock()
    private var cache: [SystemWordQuery: (finding: SystemWordFinding, time: UInt64)] = [:]
    private var lastProbe: UInt64?
    private var inFlight = false

    init(probeQueue: DispatchQueue = .main, minIntervalMS: Int = 400, budgetMS: Int = 45,
         probe: @escaping (SystemWordQuery) -> SystemWordFinding) {
        self.probeQueue = probeQueue
        self.minInterval = UInt64(minIntervalMS) * 1_000_000
        self.budgetMS = budgetMS
        self.probe = probe
    }

    func recognize(_ query: SystemWordQuery, replyOn queue: DispatchQueue,
                   isCancelled: @escaping () -> Bool,
                   completion: @escaping (SystemWordFinding) -> Void) {
        let decision: ProbeDecision = lock.withLock {
            let now = DispatchTime.now()
            guard !isCancelled() else { return .answer(.unavailable) }
            if let entry = cache[query], now.uptimeNanoseconds - entry.time < 120_000_000_000 {
                return .answer(entry.finding)
            }
            guard !inFlight, lastProbe.map({ now.uptimeNanoseconds - $0 >= minInterval }) ?? true else {
                return .answer(.unavailable)
            }
            inFlight = true
            lastProbe = now.uptimeNanoseconds
            return .read(until: now + .milliseconds(budgetMS))
        }
        guard case let .read(deadline) = decision else {
            if case let .answer(finding) = decision {
                queue.async { completion(isCancelled() ? .unavailable : finding) }
            }
            return
        }
        let result = RecognitionResult()
        queue.asyncAfter(deadline: deadline) {
            result.finish(.unavailable, completion: completion)
        }
        probeQueue.async { [self] in
            let finding = DispatchTime.now() < deadline && !isCancelled() ? probe(query) : .unavailable
            let end = DispatchTime.now()
            let timely = end < deadline && !isCancelled()
            lock.withLock {
                inFlight = false
                if timely, finding != .unavailable {
                    if cache.count >= 256 { cache.removeAll(keepingCapacity: true) }
                    cache[query] = (finding, end.uptimeNanoseconds)
                }
            }
            queue.async {
                result.finish(timely && !isCancelled() ? finding : .unavailable, completion: completion)
            }
        }
    }

    private enum ProbeDecision {
        case answer(SystemWordFinding)
        case read(until: DispatchTime)
    }

    private final class RecognitionResult {
        private let lock = NSLock()
        private var finished = false
        func finish(_ finding: SystemWordFinding, completion: (SystemWordFinding) -> Void) {
            let deliver = lock.withLock {
                guard !finished else { return false }
                finished = true
                return true
            }
            if deliver { completion(finding) }
        }
    }

    static func appleProbe(_ query: SystemWordQuery) -> SystemWordFinding {
        let checker = NSSpellChecker.shared
        guard let language = query.language(in: checker.availableLanguages) else { return .unavailable }
        var wordCount = 0
        let misspelling = checker.checkSpelling(of: query.word, startingAt: 0, language: language, wrap: false,
                                               inSpellDocumentWithTag: 0, wordCount: &wordCount)
        guard wordCount > 0 else { return .unavailable }
        if misspelling.location == NSNotFound { return .complete }
        let range = NSRange(location: 0, length: query.word.utf16.count)
        let completions = query.mode == .completion
            ? (checker.completions(forPartialWordRange: range, in: query.word, language: language, inSpellDocumentWithTag: 0) ?? [])
            : nil
        let assessment = query.assess(spelled: false, completions: completions, guesses: nil)
        guard assessment == .unknown, query.word.count >= 4,
              query.word == WordCompletionIndex.key(query.word) else { return assessment }
        let guesses = checker.guesses(forWordRange: range, in: query.word, language: language, inSpellDocumentWithTag: 0)
        return query.assess(spelled: false, completions: completions, guesses: guesses)
    }
}
