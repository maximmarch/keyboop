import Foundation

/// Text-only routing shared by live predictions and evaluation. AX checks and network work stay with the caller.
enum PredictionDecision {
    static let debounceMS = 120
    static let modelBudgetMS = 650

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

    static func resolve(before rawBefore: String, after: String, startsAtFieldStart: Bool,
                        endsAtFieldEnd: Bool = true, trigger: Trigger,
                        index: @autoclosure () -> WordCompletionIndex,
                        next: @autoclosure () -> NextWordIndex?,
                        references: @autoclosure () -> PredictionReferenceIndex? = nil,
                        useFieldReferences: Bool = false,
                        replySuffix: ((_ before: String, _ prefix: String) -> String?)? = nil,
                        personal: @autoclosure () -> PersonalPredictionHistory? = nil,
                        preparedNextWord: String? = nil,
                        dictionaryCompletion: ((String) -> String?)? = nil) -> Choice {
        guard after.isEmpty || after.first?.isNewline == true else { return .skip(.rightText) }
        let before = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
        switch trigger {
        case let .completion(useContext):
            guard let (prefix, term) = completionStart(before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                                                      dictionaryCompletion: dictionaryCompletion) else { return .skip(.noMatch) }
            if let term { return term }
            if let references = references(), useFieldReferences || !references.isEmpty {
                if PredictionReferenceIndex.isInsideCode(before) { return .skip(.noMatch) }
                switch references.lookup(prefix: prefix, before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                                         endsAtFieldEnd: endsAtFieldEnd, useField: useFieldReferences) {
                case .finishedWord:
                    return .skip(.noMatch)
                case let .suggestion(suffix, source):
                    guard !index().contains(prefix) else { return .skip(.noMatch) }
                    return .reference(prefix: prefix, suffix: suffix, source: source)
                case .noMatch:
                    break
                }
            }
            if let replySuffix, !PredictionReferenceIndex.isInsideCode(before), let suffix = replySuffix(before, prefix) {
                return .reference(prefix: prefix, suffix: suffix, source: .reply)
            }
            let preceding = String(before.dropLast(prefix.count))
            if let personal = personal(), !PredictionReferenceIndex.isInsideCode(before) {
                let context = useContext ? PersonalPredictionObservation.context(before: preceding,
                                                                                 startsAtFieldStart: startsAtFieldStart) : []
                if let suffix = personal.completion(for: prefix, after: context), !index().contains(prefix) {
                    return .personal(prefix: prefix, suffix: suffix)
                }
            }
            let preferred = useContext ? next()?.predict(before: preceding,
                                                         startsAtFieldStart: startsAtFieldStart) : nil
            if let suffix = index().suffix(for: prefix, preferredWord: preferred) {
                return .dictionary(prefix: prefix, suffix: suffix)
            }
            return .model(before: before, prefix: prefix, contextWord: prefix)
        case .infill:
            // Middle-of-sentence requests use a verified, wider AX snapshot in WordCompletion.
            return .skip(.noMatch)
        case .nextWord:
            if let replySuffix, before.last == " ", before.dropLast().last?.isWhitespace == false,
               !PredictionReferenceIndex.isInsideCode(before), let word = replySuffix(before, "") {
                return .reference(prefix: "", suffix: word, source: .reply)
            }
            if before.last == " ", before.dropLast().last?.isWhitespace == false,
               let personal = personal(), !PredictionReferenceIndex.isInsideCode(before) {
                let context = PersonalPredictionObservation.context(before: before, startsAtFieldStart: startsAtFieldStart)
                if let word = personal.nextWord(after: context) { return .personal(prefix: "", suffix: word) }
            }
            if let suffix = preparedNextWord ?? next()?.predict(before: before, startsAtFieldStart: startsAtFieldStart) {
                return .dictionary(prefix: "", suffix: suffix)
            }
            guard before.last == " ",
                  let word = WordCompletionIndex.prefix(before: String(before.dropLast()), after: "",
                                                        startsAtFieldStart: startsAtFieldStart) else { return .skip(.noMatch) }
            return .model(before: before, prefix: "", contextWord: word)
        }
    }
}
