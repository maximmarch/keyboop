import CoreGraphics
import Foundation

enum InputEventPolicy {
    struct InteractiveSnippetBoundary {
        let trigger: String
        let whitespace: String

        // A native Space remains in the field if opening the form fails or is cancelled.
        // Tab and Return activate the form without navigating or submitting the editor.
        var consumesKey: Bool { whitespace != " " }
        var editorSuffix: String { consumesKey ? trigger : trigger + whitespace }
    }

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
