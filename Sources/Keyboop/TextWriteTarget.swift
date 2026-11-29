import AppKit
import ApplicationServices

extension TextReplacer {
    /// Captured when the user initiates a write. The event tap never waits for an AX reply.
    final class Target {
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
             readSnapshot: @escaping (Bool) -> Snapshot?) {
            requiresCaret = readCaret
            (generation, editGeneration) = Self.lock.withLock { (Self.focusGeneration, Self.editGeneration) }
            self.frontPID = frontPID
            self.frontmost = frontmost
            self.readSnapshot = readSnapshot
            ready.enter()
            Self.probes.async { [self] in
                if generationIsCurrent { initial = readSnapshot(readCaret) }
                ready.leave()
            }
        }

        static func updateFrontPID(_ pid: pid_t?) { lock.withLock { cachedFrontPID = pid } }

        static func capture(readCaret: Bool = true) -> Target {
            let frontmost = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
            return Target(readCaret: readCaret, frontPID: lock.withLock { cachedFrontPID },
                          frontmost: frontmost, readSnapshot: snapshot)
        }

        static func noteUserEdit() { lock.withLock { editGeneration &+= 1 } }

        static func invalidateFocus() { lock.withLock { focusGeneration &+= 1 } }

        var generationIsCurrent: Bool {
            Self.lock.withLock { generation == Self.focusGeneration && (!requiresCaret || editGeneration == Self.editGeneration) }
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

        private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
            return value
        }

        private static func element(_ value: CFTypeRef?) -> AXUIElement? {
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(value as AnyObject, to: AXUIElement.self)
        }

        private static func snapshot(readCaret: Bool) -> Snapshot? {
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
