import AppKit
import ApplicationServices

extension TextReplacer {
    /// Captured when the user initiates a write. The event tap never waits for an AX reply.
    final class Target {
        struct InputGeneration: Equatable {
            let focus: UInt64
            let edit: UInt64

            func permitsInlineEdit(wordFocus: UInt64?, scheduled: Self? = nil) -> Bool {
                focus == wordFocus && (scheduled == nil || scheduled == self)
            }
        }
        private static let lock = NSLock()
        private static var focusGeneration: UInt64 = 0
        private static var editGeneration: UInt64 = 0
        private static var cachedFrontPID: pid_t?
        private static let probes = DispatchQueue(label: "ru.keyboop.text-target", qos: .userInitiated, attributes: .concurrent)

        struct Snapshot {
            let receiver: pid_t
            let field: AXUIElement
            let window: AXUIElement?
            let document: String?
            let windowTitle: String?
            let selection: CFRange?
            let nearbyTextHash: Int?

            func matches(_ other: Snapshot, requireCaret: Bool) -> Bool {
                guard receiver == other.receiver, CFEqual(field, other.field),
                      document == other.document, windowTitle == other.windowTitle else { return false }
                switch (window, other.window) {
                case (.none, .none): break
                case let (a?, b?) where CFEqual(a, b): break
                default: return false
                }
                return !requireCaret || (selection != nil && selection?.location == other.selection?.location
                    && selection?.length == other.selection?.length && nearbyTextHash == other.nearbyTextHash)
            }
        }

        private let frontPID: pid_t?
        let requiresCaret: Bool
        private let generation: UInt64
        private let editGeneration: UInt64
        private let ready = DispatchGroup()
        private var initial: Snapshot?

        private let frontmost: () -> pid_t?
        private let readSnapshot: (Bool) -> Snapshot?

        init(readCaret: Bool, frontPID: pid_t?, frontmost: @escaping () -> pid_t?,
             readSnapshot: @escaping (Bool) -> Snapshot?, initialSnapshot: Snapshot? = nil) {
            requiresCaret = readCaret
            (generation, editGeneration) = Self.lock.withLock { (Self.focusGeneration, Self.editGeneration) }
            self.frontPID = frontPID
            self.frontmost = frontmost
            self.readSnapshot = readSnapshot
            if let initialSnapshot { initial = initialSnapshot; return }
            ready.enter()
            Self.probes.async { [self] in
                if generationIsCurrent { initial = readSnapshot(readCaret) }
                ready.leave()
            }
        }

        static func updateFrontPID(_ pid: pid_t?) { lock.withLock { cachedFrontPID = pid } }

        static func capture(readCaret: Bool = true, matching original: Snapshot? = nil) -> Target {
            let frontmost = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
            return Target(readCaret: readCaret, frontPID: lock.withLock { cachedFrontPID },
                          frontmost: frontmost, readSnapshot: snapshot, initialSnapshot: original)
        }

        static func noteUserEdit() { lock.withLock { editGeneration &+= 1 } }

        static func invalidateFocus() { lock.withLock { focusGeneration &+= 1 } }

        static var currentGeneration: InputGeneration {
            lock.withLock { InputGeneration(focus: focusGeneration, edit: editGeneration) }
        }

        var generationIsCurrent: Bool {
            Self.lock.withLock { generation == Self.focusGeneration && editGeneration == Self.editGeneration }
        }

        /// Reprobe long writes for focus changes initiated by the receiving application itself.
        func canContinue(at index: Int, pid: pid_t) -> Bool {
            if index > 0 && index.isMultiple(of: 16) { return validatedPID() == pid }
            return generationIsCurrent
        }

        /// Called from the synthesis queue. Reading the AX owner also handles Spotlight and
        /// nonactivating overlay panels whose receiver differs from Workspace's front PID.
        func validatedPID(requireCaret: Bool = false) -> pid_t? {
            ready.wait()
            guard generationIsCurrent, let frontPID, let initial,
                  frontmost() == frontPID,
                  let current = readSnapshot(requireCaret),
                  initial.matches(current, requireCaret: requireCaret),
                  generationIsCurrent else { return nil }
            return initial.receiver
        }

        /// A replacement initiated by the event tap can precede the application's handling
        /// of that key. Check the actual suffix after the settle interval, on the synthesis queue.
        func replacementSite(_ suffix: String, alternate: String?,
                             readText: (AXUIElement, CFRange) -> String? = Target.readSuffix) -> (pid: pid_t, selected: Bool)? {
            guard let site = replacementSnapshot(suffix, alternate: alternate, readText: readText) else { return nil }
            return (site.receiver, (site.selection?.length ?? 0) > 0)
        }

        func replacementSnapshot(_ suffix: String, alternate: String? = nil,
                                 readText: (AXUIElement, CFRange) -> String? = Target.readSuffix) -> Snapshot? {
            ready.wait()
            guard generationIsCurrent, let frontPID, frontmost() == frontPID, let initial,
                  let current = readSnapshot(true), initial.matches(current, requireCaret: requiresCaret),
                  let range = current.selection, range.location >= 0, !suffix.isEmpty,
                  range.length == 0 || (!requiresCaret && SpotlightWatch.ownsSelection(in: current.receiver)) else { return nil }
            let count = suffix.utf16.count
            guard range.location >= count else { return nil }
            let span = CFRange(location: range.location - count, length: count)
            guard let found = readText(current.field, span),
                  found == suffix || found == alternate, generationIsCurrent else { return nil }
            return current
        }

        private static func readSuffix(field: AXUIElement, range: CFRange) -> String? {
            guard range.location >= 0, range.length >= 0 else { return nil }
            var span = range
            guard let arg = AXValueCreate(.cfRange, &span) else { return nil }
            var value: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                         arg, &value) == .success, let text = value as? String {
                return text
            }
            guard let text = attribute(field, kAXValueAttribute) as? NSString,
                  span.location <= text.length, span.length <= text.length - span.location else { return nil }
            return text.substring(with: NSRange(location: span.location, length: span.length))
        }

        private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }

        private static func element(_ value: CFTypeRef?) -> AXUIElement? {
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(value as AnyObject, to: AXUIElement.self)
        }

        static func snapshot(readCaret: Bool) -> Snapshot? {
            let sys = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(sys, 0.05)
            guard let field = element(attribute(sys, kAXFocusedUIElementAttribute)) else { return nil }
            AXUIElementSetMessagingTimeout(field, 0.05)
            var receiver: pid_t = 0
            guard AXUIElementGetPid(field, &receiver) == .success, receiver > 0,
                  let role = attribute(field, kAXRoleAttribute) as? String,
                  role != kAXSecureTextFieldSubrole as String,
                  role != kAXApplicationRole as String, role != kAXWindowRole as String else { return nil }
            var subrole: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(field, kAXSubroleAttribute as CFString, &subrole)
            let verdict = SecureInputPolicy.classify(subroleResult: result, subrole: subrole as? String,
                                                    roleResult: .success, role: role)
            guard verdict != .secure, !TextReplacer.secureInputActive || verdict == .ordinary else { return nil }
            let window = element(attribute(field, kAXWindowAttribute))
            if let window { AXUIElementSetMessagingTimeout(window, 0.05) }
            var selection: CFRange?
            var nearbyTextHash: Int?
            if readCaret, let v = attribute(field, kAXSelectedTextRangeAttribute), CFGetTypeID(v) == AXValueGetTypeID() {
                var range = CFRange()
                if AXValueGetValue(unsafeDowncast(v as AnyObject, to: AXValue.self), .cfRange, &range), range.location >= 0 {
                    selection = range
                    let n = min(48, range.location)
                    var tail = CFRange(location: range.location - n, length: n)
                    if n > 0, let arg = AXValueCreate(.cfRange, &tail) {
                        var text: CFTypeRef?
                        if AXUIElementCopyParameterizedAttributeValue(field, kAXStringForRangeParameterizedAttribute as CFString,
                                                                       arg, &text) == .success {
                            nearbyTextHash = (text as? String)?.hashValue
                        }
                    }
                }
            }
            return Snapshot(receiver: receiver, field: field, window: window,
                            document: window.flatMap { attribute($0, kAXDocumentAttribute) as? String },
                            windowTitle: window.flatMap { attribute($0, kAXTitleAttribute) as? String },
                            selection: selection, nearbyTextHash: nearbyTextHash)
        }
    }
}

extension TextReplacer.Target {
    /// An edit receipt is produced only when the receiving field acknowledges the exact
    /// text and selection. Posting a keyboard event alone is not an acknowledgement.
    struct DictationReceipt {
        let before: TextReplacer.Target
        let after: TextReplacer.Target
    }

    func rebased(through receipts: [DictationReceipt]) -> TextReplacer.Target {
        var current = self
        for receipt in receipts {
            current.ready.wait()
            receipt.before.ready.wait()
            guard current.generationIsCurrent, receipt.before.generationIsCurrent,
                  current.frontPID == receipt.before.frontPID,
                  let captured = current.initial, let origin = receipt.before.initial,
                  captured.matches(origin, requireCaret: true) else { continue }
            current = receipt.after
        }
        return current
    }

    /// Called away from the main queue after the posted input has had time to reach the editor.
    func confirmedInsertion(_ text: String,
                            readText: (AXUIElement, CFRange) -> String? = TextReplacer.Target.readSuffix) -> DictationReceipt? {
        ready.wait()
        guard generationIsCurrent, let frontPID, frontmost() == frontPID,
              let initial, let start = initial.selection?.location,
              !text.isEmpty, let current = readSnapshot(true),
              initial.matches(current, requireCaret: false),
              let end = current.selection, end.length == 0,
              end.location >= start, end.location - start == text.utf16.count,
              readText(current.field, CFRange(location: start, length: end.location - start)) == text,
              generationIsCurrent else { return nil }
        let next = TextReplacer.Target(readCaret: true, frontPID: frontPID, frontmost: frontmost,
                                       readSnapshot: readSnapshot, initialSnapshot: current)
        guard generation == next.generation, editGeneration == next.editGeneration else { return nil }
        return DictationReceipt(before: self, after: next)
    }

    /// Editors can accept, truncate or reject posted keystrokes. Wait briefly for
    /// the original editor to expose the exact insertion before submitting it.
    func submitConfirmedInsertion(_ text: String,
                                 readText: (AXUIElement, CFRange) -> String? = TextReplacer.Target.readSuffix,
                                 postReturn: (pid_t) -> Bool) -> Bool {
        for attempt in 0..<4 {
            guard generationIsCurrent else { return false }
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.015) }
            if let receipt = confirmedInsertion(text, readText: readText),
               let pid = receipt.after.validatedPID(requireCaret: true) {
                return postReturn(pid)
            }
        }
        return false
    }

}
