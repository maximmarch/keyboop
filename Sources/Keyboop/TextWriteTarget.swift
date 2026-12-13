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
        private static let returnChecks = DispatchQueue(label: "ru.keyboop.return-check", qos: .userInitiated)
        private static let observerQueue = DispatchQueue(label: "ru.keyboop.editor-watch", qos: .userInitiated)
        private static var observation: (observer: AXObserver, changes: EditorChanges)?

        /// A field can change without mouse or keyboard input. Capture the focus
        /// version *before* starting the first asynchronous AX read. The expected
        /// character may still be in transit, so bind the content version only
        /// when starting the final suffix check.
        final class EditorChanges {
            let pid: pid_t
            let observesContent: Bool
            private let lock = NSLock()
            private var focus: UInt64 = 0
            private var content: UInt64 = 0

            init(pid: pid_t, observesContent: Bool = true) {
                self.pid = pid
                self.observesContent = observesContent
            }

            /// Dictation rereads the full edit site before delivery. It can
            /// still bind focus in editors that lack value notifications.
            static func subscribe(pid: pid_t, add: (String) -> Bool) -> EditorChanges? {
                guard add(kAXFocusedUIElementChangedNotification), add(kAXFocusedWindowChangedNotification) else { return nil }
                let content = add(kAXSelectedTextChangedNotification) && add(kAXValueChangedNotification)
                return EditorChanges(pid: pid, observesContent: content)
            }

            struct Stamp {
                fileprivate let owner: EditorChanges
                fileprivate let focus: UInt64
                fileprivate let content: UInt64
                var pid: pid_t { owner.pid }
                var unchanged: Bool {
                    owner.lock.withLock { owner.focus == focus && owner.content == content }
                }
                func afterKey() -> Stamp? {
                    let latest = owner.stamp()
                    return latest.focus == focus ? latest : nil
                }
            }

            func stamp() -> Stamp {
                lock.withLock { Stamp(owner: self, focus: focus, content: content) }
            }

            func note(_ notification: String) {
                lock.withLock {
                    if notification == kAXValueChangedNotification || notification == kAXSelectedTextChangedNotification {
                        content &+= 1
                    } else {
                        focus &+= 1
                    }
                }
            }
        }

        /// Keep only one application observer. Registration can block, so it
        /// never runs on the tap. The callback sees no text and performs no IPC.
        /// No observer (including unsupported notifications) means no destructive
        /// keyboard batch. The original physical key still passes normally.
        static func observeEditor() {
            observerQueue.async {
                let old = lock.withLock { () -> AXObserver? in
                    observation?.changes.note(kAXApplicationDeactivatedNotification)
                    defer { observation = nil }
                    return observation?.observer
                }
                if let old {
                    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(old), .commonModes)
                }
                guard let front = lock.withLock({ cachedFrontPID }) else { return }
                // Spotlight and nonactivating overlays can own the focused field.
                let pid = snapshot(readCaret: false)?.receiver ?? front
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.05)
                var created: AXObserver?
                guard AXObserverCreate(pid, { observer, _, name, _ in
                    Target.lock.withLock {
                        guard let active = Target.observation, active.observer === observer else { return }
                        active.changes.note(name as String)
                    }
                }, &created) == .success, let observer = created else { return }
                guard let changes = EditorChanges.subscribe(pid: pid, add: { name in
                    AXObserverAddNotification(observer, app, name as CFString, nil) == .success
                }) else { return }
                guard lock.withLock({
                    guard cachedFrontPID == front else { return false }
                    observation = (observer, changes)
                    return true
                }) else { return }
                CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            }
        }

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
        private let observed: EditorChanges.Stamp?
        /// A missing or stale observer cannot establish which app owned the
        /// original field during the asynchronous read. Other input paths have
        /// separate validation rules and do not need a dictation stamp.
        enum FocusCheck {
            case standard
            case dictation(EditorChanges.Stamp?)

            func accepts(_ snapshot: Snapshot? = nil) -> Bool {
                guard case .dictation(let expected) = self else { return true }
                guard let expected, expected.afterKey() != nil else { return false }
                return snapshot == nil || snapshot?.receiver == expected.pid
            }
        }
        /// The observed receiver can be a nonactivating panel above the front app.
        var dictationReceiverPID: pid_t? {
            guard case let .dictation(stamp) = focusCheck else { return nil }
            return stamp?.pid
        }
        private let focusCheck: FocusCheck
        private let ready = DispatchGroup()
        private var initial: Snapshot?

        private let frontmost: () -> pid_t?
        private let readSnapshot: (Bool) -> Snapshot?

        init(readCaret: Bool, frontPID: pid_t?, frontmost: @escaping () -> pid_t?,
             readSnapshot: @escaping (Bool) -> Snapshot?, initialSnapshot: Snapshot? = nil,
             changes: EditorChanges? = nil, focusCheck: FocusCheck = .standard) {
            observed = changes?.stamp()
            self.focusCheck = focusCheck
            requiresCaret = readCaret
            (generation, editGeneration) = Self.lock.withLock { (Self.focusGeneration, Self.editGeneration) }
            self.frontPID = frontPID
            self.frontmost = frontmost
            self.readSnapshot = readSnapshot
            guard focusCheck.accepts(initialSnapshot) else { return }
            if let initialSnapshot { initial = initialSnapshot; return }
            ready.enter()
            Self.probes.async { [self] in
                if generationIsCurrent, let captured = readSnapshot(readCaret), focusCheck.accepts(captured) {
                    initial = captured
                }
                ready.leave()
            }
        }

        static func updateFrontPID(_ pid: pid_t?) {
            lock.withLock {
                if cachedFrontPID != pid { focusGeneration &+= 1 }
                cachedFrontPID = pid
            }
        }

        static func capture(readCaret: Bool = true, matching original: Snapshot? = nil, dictation: Bool = false) -> Target {
            let frontmost = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
            let (pid, changes, focus) = lock.withLock {
                (cachedFrontPID, observation?.changes, dictation ? observation?.changes.stamp() : nil)
            }
            return Target(readCaret: readCaret, frontPID: pid, frontmost: frontmost,
                          readSnapshot: { snapshot(readCaret: $0, dictation: dictation) },
                          initialSnapshot: original, changes: changes, focusCheck: dictation ? .dictation(focus) : .standard)
        }

        static func noteUserEdit() { lock.withLock { editGeneration &+= 1 } }

        static func invalidateFocus() { lock.withLock { focusGeneration &+= 1 } }

        static var currentGeneration: InputGeneration {
            lock.withLock { InputGeneration(focus: focusGeneration, edit: editGeneration) }
        }

        static var observedReceiver: pid_t? { lock.withLock { observation?.changes.pid } }
        /// Snapshot the existing notification counters without starting an AX
        /// probe. Same lock order as capture() and the AX observer callback.
        static var observedEditor: EditorChanges.Stamp? { lock.withLock { observation?.changes.stamp() } }

        var generationIsCurrent: Bool {
            focusCheck.accepts() &&
                Self.lock.withLock { generation == Self.focusGeneration && editGeneration == Self.editGeneration }
        }

        /// The tap counts the physical Return before calling Engine. Only that
        /// very next key may consume a recent check of the exact preceding word.
        struct BoundaryConfirmation {
            fileprivate let word: String
            fileprivate let before: InputGeneration
            fileprivate let checkedAt: TimeInterval
            fileprivate let stamp: EditorChanges.Stamp

            func permits(_ suffix: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
                let current = Target.currentGeneration
                return current.focus == before.focus && current.edit == before.edit &+ 1
                    && suffix == word && now >= checkedAt && now - checkedAt <= 0.25 && stamp.unchanged
            }
        }

        var editorBeforeValidation: EditorChanges.Stamp? {
            guard let observed, observed.owner.observesContent else { return nil }
            return observed.afterKey()
        }

        /// Coalesce rapid typing and keep all AX work off the keyboard callback.
        /// A late result cannot delay, consume or replay an actual Return.
        func prepareForReturn(_ word: String,
                              readText: @escaping (AXUIElement, CFRange) -> String? = Target.readSuffix,
                              completion: @escaping (BoundaryConfirmation) -> Void) {
            Self.returnChecks.asyncAfter(deadline: .now() + 0.015) { [self] in
                guard generationIsCurrent,
                      let receipt = confirmBoundary(word, readText: readText) else { return }
                DispatchQueue.main.async {
                    if self.generationIsCurrent && receipt.stamp.unchanged { completion(receipt) }
                }
            }
        }

        func confirmBoundary(_ word: String,
                             readText: (AXUIElement, CFRange) -> String? = Target.readSuffix) -> BoundaryConfirmation? {
            guard let stamp = editorBeforeValidation,
                  let site = replacementSnapshot(word, readText: readText),
                  stamp.pid == site.receiver, site.selection?.length == 0, stamp.unchanged else { return nil }
            return BoundaryConfirmation(word: word, before: InputGeneration(focus: generation, edit: editGeneration),
                                        checkedAt: ProcessInfo.processInfo.systemUptime, stamp: stamp)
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

        static func readSuffix(field: AXUIElement, range: CFRange) -> String? {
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

        /// Hash the whole selection and both sides of the insertion point, including
        /// the total UTF-16 length. At offset zero an empty field still has a definite
        /// fingerprint. Unreadable text is never treated as proof of an empty field.
        private static func dictationTextHash(_ field: AXUIElement, selection: CFRange) -> Int? {
            let count: Int
            let value: NSString?
            if let length = attribute(field, kAXNumberOfCharactersAttribute) as? NSNumber {
                count = length.intValue
                value = nil
            } else if let full = attribute(field, kAXValueAttribute) as? NSString {
                count = full.length
                value = full
            } else { return nil }
            guard selection.location >= 0, selection.length >= 0, selection.location <= count,
                  selection.length <= count - selection.location else { return nil }
            let start = max(0, selection.location - 48)
            let end = selection.location + selection.length
            let length = end + min(48, count - end) - start
            var fingerprint = Hasher()
            fingerprint.combine(count)
            if length > 0 {
                guard let text = value?.substring(with: NSRange(location: start, length: length))
                        ?? readSuffix(field: field, range: CFRange(location: start, length: length)),
                      text.utf16.count == length else { return nil }
                for unit in text.utf16 { fingerprint.combine(unit) }
            }
            return fingerprint.finalize()
        }

        static func snapshot(readCaret: Bool, dictation: Bool = false) -> Snapshot? {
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
                    if dictation {
                        guard let hash = dictationTextHash(field, selection: range) else { return nil }
                        nearbyTextHash = hash
                    } else if n > 0, let arg = AXValueCreate(.cfRange, &tail) {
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
        rebased(through: receipts, accepts: { $0.generationIsCurrent })
    }

    private func rebased(through receipts: [DictationReceipt],
                         accepts: (TextReplacer.Target) -> Bool) -> TextReplacer.Target {
        var current = self
        for receipt in receipts {
            current.ready.wait()
            receipt.before.ready.wait()
            guard accepts(current), accepts(receipt.before), accepts(receipt.after),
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
                                       readSnapshot: readSnapshot, initialSnapshot: current, focusCheck: focusCheck)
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

extension TextReplacer.Target {
    /// Every mouse down still invalidates every target, including pending writes.
    /// Only the indicator's own nonactivating button may claim its exact down event.
    struct IndicatorClick {
        fileprivate let generation: InputGeneration
    }
    private static var lastLeftDown: (timestamp: CGEventTimestamp, number: Int64, generation: InputGeneration)?

    static func invalidateForMouseDown(_ event: CGEvent) {
        let stamp = event.timestamp
        let number = event.getIntegerValueField(.mouseEventNumber)
        let left = event.type == .leftMouseDown
        lock.withLock {
            focusGeneration &+= 1
            let input = InputGeneration(focus: focusGeneration, edit: editGeneration)
            lastLeftDown = left && stamp > 0 ? (stamp, number, input) : nil
        }
    }

    static func claimIndicatorClick(_ down: NSEvent) -> IndicatorClick? {
        guard down.type == .leftMouseDown, let cg = down.cgEvent else { return nil }
        let stamp = cg.timestamp
        let number = cg.getIntegerValueField(.mouseEventNumber)
        return lock.withLock {
            guard let click = lastLeftDown, click.timestamp == stamp, click.number == number,
                  click.generation == InputGeneration(focus: focusGeneration, edit: editGeneration) else { return nil }
            lastLeftDown = nil
            return IndicatorClick(generation: click.generation)
        }
    }

    /// Recheck the original AX snapshot off-main. Permit exactly this one focus
    /// increment, preserving any acknowledged prior dictations in the same editor.
    func revalidated(after click: IndicatorClick, through receipts: [DictationReceipt],
                     matching recording: TextReplacer.Target? = nil) -> TextReplacer.Target? {
        let input = click.generation
        func immediatelyBefore(_ target: TextReplacer.Target) -> Bool {
            target.generation &+ 1 == input.focus && target.editGeneration == input.edit && target.focusCheck.accepts()
        }
        func validReceipt(_ target: TextReplacer.Target) -> Bool {
            // A preceding dictation may have been acknowledged after this same click.
            immediatelyBefore(target) || (target.generation == input.focus &&
                target.editGeneration == input.edit && target.focusCheck.accepts())
        }
        guard input == Self.currentGeneration, immediatelyBefore(self) else { return nil }
        let original = rebased(through: receipts, accepts: validReceipt)
        original.ready.wait()
        guard original.requiresCaret, let snapshot = original.initial, snapshot.selection != nil,
              snapshot.nearbyTextHash != nil, validReceipt(original) else { return nil }
        if let recording, recording !== self {
            // Pending phrases only share the click in the exact same editor.
            guard immediatelyBefore(recording) else { return nil }
            let latest = recording.rebased(through: receipts, accepts: validReceipt)
            latest.ready.wait()
            guard validReceipt(latest), latest.frontPID == original.frontPID, let captured = latest.initial,
                  snapshot.matches(captured, requireCaret: true) else { return nil }
        }
        let renewed = TextReplacer.Target(readCaret: true, frontPID: original.frontPID, frontmost: original.frontmost,
                                         readSnapshot: original.readSnapshot, initialSnapshot: snapshot,
                                         focusCheck: original.focusCheck)
        guard renewed.generation == input.focus, renewed.editGeneration == input.edit,
              renewed.validatedPID(requireCaret: true) != nil else { return nil }
        return renewed
    }
}
