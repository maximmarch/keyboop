import CoreGraphics
import Foundation

enum InputEventPolicy {
    static func allowsSnippetBoundary(_ flags: CGEventFlags) -> Bool {
        flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn]).isEmpty
    }

    static func reachedTimeoutLimit(_ type: CGEventType, at now: TimeInterval, window: TimeInterval,
                                    limit: Int, timestamps: inout [TimeInterval]) -> Bool {
        timestamps.removeAll { now - $0 > window }
        guard type == .tapDisabledByTimeout else { return false }
        timestamps.append(now)
        return timestamps.count >= limit
    }
}
