import AppKit
import ApplicationServices
import Carbon

// Only AX and the workspace boundary are simulated. No UI, actual focused
// application, clipboard, synthesized input, system settings or network.
let pid: pid_t = 8765
struct NSRunningApplication {
    let processIdentifier: pid_t
    var bundleIdentifier: String? { "org.example.editor" }
    var bundleURL: URL? { nil }
    init?(processIdentifier: pid_t) { self.processIdentifier = processIdentifier }
}
struct NSWorkspace {
    static let shared = Self()
    var frontmostApplication: NSRunningApplication? { .init(processIdentifier: editor.front) }
}
enum Engine { static func frontmostBundleID() -> String { "org.example.editor" } }
enum TextReplacer { static func postSuggestionRightArrow(to pid: pid_t) -> Bool { fatalError("unexpected input") } }

final class Editor {
    enum Write { case keepSelected, collapse, reject, discard, truncate }
    let system = AXUIElementCreateApplication(-330001)
    var field = AXUIElementCreateApplication(-330002)
    var window = AXUIElementCreateApplication(-330003)
    var owner = pid, front = pid
    var document = "A", title = "Tab One"
    var fieldDocument = "field-A"
    var contents = "foo mist!"
    var range = NSRange(location: 4, length: 4)
    var selected: String { (contents as NSString).substring(with: range) }
    var systemFocus = true, secure = false, secureInput = false
    var writable = true, markersOnly = false, offersRangeText = true
    var subroleStatus = AXError.success
    var onRangeRead: (() -> Void)?
    var onTextRead: (() -> Void)?
    var reportedRange: CFRange?
    var secureAfterWrite = false
    var write = Write.keepSelected
    var reads = 0, writes = 0, valueReads = 0, rangeTextReads = 0
}
var editor = Editor()
func IsSecureEventInputEnabled() -> Bool { editor.secureInput }
func AXUIElementCreateSystemWide() -> AXUIElement { editor.system }
func AXUIElementGetPid(_ element: AXUIElement, _ output: inout pid_t) -> AXError {
    output = editor.owner
    return .success
}
@discardableResult func AXUIElementSetMessagingTimeout(_ element: AXUIElement, _ seconds: Float) -> AXError { .success }
func AXUIElementCopyAttributeValue(_ element: AXUIElement, _ name: CFString, _ value: inout CFTypeRef?) -> AXError {
    switch name as String {
    case kAXFocusedUIElementAttribute:
        if element === editor.system && !editor.systemFocus { return .cannotComplete }
        value = editor.field
    case kAXRoleAttribute: value = kAXTextAreaRole as CFString
    case kAXSubroleAttribute:
        guard editor.subroleStatus == .success else { return editor.subroleStatus }
        value = (editor.secure ? kAXSecureTextFieldSubrole : "none") as CFString
    case kAXWindowAttribute: value = editor.window
    case kAXTitleAttribute: value = editor.title as CFString
    case kAXDocumentAttribute: value = (element === editor.window ? editor.document : editor.fieldDocument) as CFString
    case kAXSelectedTextAttribute:
        editor.reads += 1
        value = editor.selected as CFString
        editor.onTextRead?()
    case kAXNumberOfCharactersAttribute: value = NSNumber(value: editor.contents.utf16.count)
    case kAXValueAttribute:
        editor.valueReads += 1
        value = editor.contents as CFString
    case kAXSelectedTextRangeAttribute:
        if editor.markersOnly { return .attributeUnsupported }
        var span = editor.reportedRange ?? CFRange(location: editor.range.location, length: editor.range.length)
        value = AXValueCreate(.cfRange, &span)
        editor.onRangeRead?()
    case "AXSelectedTextMarkerRange" where editor.markersOnly:
        value = NSStringFromRange(editor.range) as CFString
    default: return .attributeUnsupported
    }
    return .success
}
func AXUIElementCopyParameterizedAttributeValue(_ element: AXUIElement, _ name: CFString, _ arg: AXValue,
                                              _ value: inout CFTypeRef?) -> AXError {
    var range = CFRange()
    editor.rangeTextReads += 1
    guard editor.offersRangeText, name as String == kAXStringForRangeParameterizedAttribute,
          AXValueGetValue(arg, .cfRange, &range), range.location >= 0, range.length >= 0,
          range.location + range.length <= editor.contents.utf16.count else { return .parameterizedAttributeUnsupported }
    value = (editor.contents as NSString).substring(with: NSRange(location: range.location, length: range.length)) as CFString
    return .success
}
func AXUIElementIsAttributeSettable(_ element: AXUIElement, _ name: CFString, _ writable: inout DarwinBoolean) -> AXError {
    writable = DarwinBoolean(editor.writable)
    return .success
}
func AXUIElementSetAttributeValue(_ element: AXUIElement, _ name: CFString, _ value: CFTypeRef) -> AXError {
    precondition(name as String == kAXSelectedTextAttribute)
    editor.writes += 1
    if editor.secureAfterWrite { editor.secure = true }
    if editor.write == .reject { return .cannotComplete }
    let replacement = value as! String
    let inserted = editor.write == .truncate ? String(replacement.prefix(2)) : replacement
    let start = editor.range.location
    if editor.write != .discard {
        editor.contents = (editor.contents as NSString).replacingCharacters(in: editor.range, with: inserted)
    }
    if editor.write == .keepSelected { editor.range.length = inserted.utf16.count }
    else { editor.range = NSRange(location: min(start + inserted.utf16.count, editor.contents.utf16.count), length: 0) }
    return .success
}

var checks = 0, failures = 0
func check(_ condition: Bool, _ label: String) {
    checks += 1
    if !condition { failures += 1; print("FAIL", label) }
}
func blocked(_ label: String, noRead: Bool = false, change: () -> Void) {
    editor = Editor()
    guard let target = SelectionText.correctionTarget(in: pid) else { check(false, "capture " + label); return }
    editor.reads = 0
    change()
    check(!target.replace(with: "fixed") && editor.writes == 0 && (!noRead || editor.reads == 0), label)
}
blocked("window changed", noRead: true) { editor.window = AXUIElementCreateApplication(-330004) }
blocked("same editor backing another document", noRead: true) { editor.document = "B" }
blocked("field's own document changed", noRead: true) { editor.fieldDocument = "field-B" }
blocked("same editor and different tab", noRead: true) { editor.title = "Tab Two" }
blocked("failed system focus cannot fall back to stale application focus", noRead: true) { editor.systemFocus = false }
blocked("changed element before requesting its text", noRead: true) { editor.field = AXUIElementCreateApplication(-330005) }
blocked("wrong pid", noRead: true) { editor.owner += 1 }
blocked("different app", noRead: true) { editor.front += 1 }
blocked("password", noRead: true) { editor.secure = true }
blocked("unknown subrole", noRead: true) { editor.subroleStatus = .cannotComplete }
blocked("secure input", noRead: true) { editor.secureInput = true }
blocked("text changed") { editor.contents = "foo diff!" }
blocked("selection moved") { editor.contents = "foo mist mist"; editor.range.location = 9 }
blocked("new text during range read") { editor.onRangeRead = { editor.contents = "foo diff!" } }
blocked("secure input during range read") { editor.onRangeRead = { editor.secureInput = true } }
blocked("focus lost during selected text read") { editor.onTextRead = { editor.systemFocus = false } }
blocked("secure input during selected text read") { editor.onTextRead = { editor.secureInput = true } }
blocked("permission withdrawn") { editor.writable = false }
for mode in [Editor.Write.keepSelected, .collapse, .reject, .discard, .truncate] {
    editor = Editor()
    editor.write = mode
    let target = SelectionText.correctionTarget(in: pid)!
    check(target.isCurrent(), "unchanged editor")
    let accepted = target.replace(with: "fixed")
    let expected = mode == .keepSelected || mode == .collapse
    check(accepted == expected && editor.writes == 1 && (!expected || editor.contents == "foo fixed!") && editor.valueReads == 0,
          "verify selected text write \(mode)")
}
editor = Editor()
editor.write = .collapse
editor.offersRangeText = false
check(SelectionText.correctionTarget(in: pid)?.replace(with: "A🌱") == true && editor.contents == "foo A🌱!",
      "small AXValue-only editor uses UTF-16 ranges")
editor = Editor()
editor.markersOnly = true
check(SelectionText.correctionTarget(in: pid)?.replace(with: "fixed") == true && editor.contents == "foo fixed!",
      "SAGE editor exposing marker ranges")
editor = Editor()
editor.systemFocus = false
check(SelectionText.correctionTarget(in: pid) == nil && editor.reads == 0, "capture with unknown system focus")
editor = Editor()
editor.secure = true
check(SelectionText.correctionTarget(in: pid) == nil && editor.reads == 0, "capture password")
for range in [CFRange(location: -1, length: 4), CFRange(location: 4, length: 0),
              CFRange(location: Int.max, length: 4), CFRange(location: 4, length: 2)] {
    editor = Editor()
    editor.reportedRange = range
    check(SelectionText.correctionTarget(in: pid) == nil, "invalid or inconsistent AX range")
}
editor = Editor()
let permitted = SelectionText.correctionTarget(in: pid)!
var allowed = true
editor.onRangeRead = { allowed = false }
check(!permitted.replace(with: "fixed", permitted: { allowed }) && editor.writes == 0, "privacy revoked during AX check")
editor = Editor()
editor.write = .collapse
editor.secureAfterWrite = true
check(SelectionText.correctionTarget(in: pid)?.replace(with: "fixed") == false && editor.rangeTextReads == 0,
      "secure after submission prevents confirmation reads")
editor = Editor()
editor.write = .collapse
editor.offersRangeText = false
editor.contents += String(repeating: "x", count: 20_000)
check(SelectionText.correctionTarget(in: pid)?.replace(with: "fixed") == false && editor.valueReads == 0,
      "no unbounded AXValue read to confirm a write")
if failures > 0 { print("Selection failures", failures); exit(1) }
print("Dictionary and SAGE selection checks passed:", checks)
