import AppKit
import ApplicationServices

enum SecureInputPolicy {
    enum Verdict { case ordinary, secure }
    static var writable = true
    static func canWrite(_ label: String) -> Bool { writable }
    static func classify(subroleResult: AXError, subrole: String?, roleResult: AXError, role: String?) -> Verdict { .ordinary }
}

// Simulate the AX transport, not the contents of Target.Snapshot. This exercises
// the same selection, UTF-16 text-range reads and validation as a real editor.
func AXUIElementCreateSystemWide() -> AXUIElement { AXUIElementCreateApplication(12344) }
func AXUIElementGetPid(_ field: AXUIElement, _ pid: inout pid_t) -> AXError {
    pid = TextReplacer.receiver
    return .success
}
func AXUIElementCopyAttributeValue(_ field: AXUIElement, _ name: CFString, _ value: inout CFTypeRef?) -> AXError {
    switch name as String {
    case kAXFocusedUIElementAttribute: value = TextReplacer.field
    case kAXRoleAttribute: value = kAXTextAreaRole as CFString
    case kAXSelectedTextRangeAttribute:
        var selection = TextReplacer.selection
        value = AXValueCreate(.cfRange, &selection)
    case kAXValueAttribute where TextReplacer.readable: value = TextReplacer.text as NSString
    case kAXNumberOfCharactersAttribute where TextReplacer.readable && TextReplacer.providesRanges:
        value = NSNumber(value: TextReplacer.text.utf16.count)
    default: return .attributeUnsupported
    }
    return .success
}
func AXUIElementCopyParameterizedAttributeValue(_ field: AXUIElement, _ name: CFString,
                                              _ arg: AXValue, _ value: inout CFTypeRef?) -> AXError {
    var range = CFRange()
    guard TextReplacer.readable, TextReplacer.providesRanges,
          name as String == kAXStringForRangeParameterizedAttribute,
          AXValueGetValue(arg, .cfRange, &range),
          let text = TextReplacer.read(field, range) else { return .parameterizedAttributeUnsupported }
    value = text as NSString
    return .success
}

struct NSRunningApplication {
    var bundleIdentifier: String?
    init?(processIdentifier: pid_t) {
        bundleIdentifier = processIdentifier == 12345 ? Engine.bundleID : "org.example.overlay"
    }
}

enum TextReplacer {
    static var receiver: pid_t = 12345
    static let secureInputActive = false
    static var text = ""
    static var limit = Int.max
    static var field = AXUIElementCreateApplication(12345)
    static var caret: Int?
    static var selectionLength = 0
    static var observation: Target.EditorChanges? = Target.EditorChanges(pid: 12345)
    static var readable = true
    static var providesRanges = true
    static var returns = 0
    static var selection: CFRange {
        CFRange(location: caret ?? text.utf16.count, length: selectionLength)
    }
    static func read(_ element: AXUIElement, _ range: CFRange) -> String? {
        let s = text as NSString
        guard range.location <= s.length, range.length <= s.length - range.location else { return nil }
        return s.substring(with: NSRange(location: range.location, length: range.length))
    }
    static func insert(_ out: String, target: Target, thenReturn: Bool, returnMods: CGEventFlags,
                       completion: @escaping (Bool) -> Void) {
        guard target.validatedPID(requireCaret: true) != nil else {
            DispatchQueue.main.async { completion(false) }
            return
        }
        let range = selection
        let inserted = String(out.prefix(max(0, limit - text.count)))
        text = (text as NSString).replacingCharacters(in: NSRange(location: range.location, length: range.length),
                                                    with: inserted)
        caret = range.location + inserted.utf16.count
        selectionLength = 0
        let sent = !thenReturn || target.submitConfirmedInsertion(out) { _ in
            returns += 1
            return true
        }
        DispatchQueue.main.async { completion(sent) }
    }
}

extension TextReplacer.Target {
    static func capture(dictation: Bool) -> TextReplacer.Target {
        .init(readCaret: true, frontPID: 12345, frontmost: { 12345 },
              readSnapshot: { snapshot(readCaret: $0, dictation: dictation) },
              initialSnapshot: snapshot(readCaret: true, dictation: dictation),
              focusCheck: .dictation(TextReplacer.observation?.stamp()))
    }
}
