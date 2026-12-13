import Foundation
import CoreGraphics

enum PredictionShortcut {
    case request, dismiss

    /// Avoid reading shortcut preferences at all on the ordinary typing path.
    static func resolve(keyCode: Int64, flags: CGEventFlags, canDismiss: @autoclosure () -> Bool,
                        matchesRequest: @autoclosure () -> Bool, requestModifiers: @autoclosure () -> UInt64) -> Self? {
        let modifiers = flags.intersection([.maskControl, .maskAlternate, .maskCommand, .maskShift])
        if keyCode == 53, modifiers.isEmpty, !flags.contains(.maskSecondaryFn), canDismiss() { return .dismiss }
        guard !modifiers.intersection([.maskControl, .maskAlternate, .maskCommand]).isEmpty,
              matchesRequest(), modifiers.rawValue == requestModifiers() else { return nil }
        return .request
    }
}

enum PredictionAlternatives {
    /// Called only after normal routing. A veto, explicit term or reply is
    /// authoritative. Never turn a blocked request into another source.
    static func suffixes(for choice: PredictionDecision.Choice, before: String, startsAtFieldStart: Bool,
                         index: @autoclosure () -> WordCompletionIndex, next: @autoclosure () -> NextWordIndex?) -> [String] {
        guard !PredictionReferenceIndex.isInsideCode(before) else { return [] }
        let prefix: String
        var results: [String] = []
        switch choice {
        case .skip: return []
        case let .reference(_, suffix, _), let .personal(_, suffix): return [suffix]
        case let .dictionary(stem, suffix):
            prefix = stem
            results.append(suffix)
        case let .model(_, stem, _): prefix = stem
        }
        let more: [String]
        if prefix.isEmpty {
            more = next()?.alternatives(before: before.replacingOccurrences(of: "\u{00a0}", with: " "),
                                        startsAtFieldStart: startsAtFieldStart) ?? []
        } else {
            more = index().rankedSuffixes(for: prefix)
        }
        for suffix in more where results.count < 3 && !results.contains(suffix) {
            results.append(suffix)
        }
        return results
    }
}
