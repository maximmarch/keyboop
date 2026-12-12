import AppKit
import Carbon

// The mock implements the AXValue fallback, including cursor and focused identity.
enum TextReplacer {
    static let pid: pid_t = 12345
    static var field = AXUIElementCreateApplication(pid)
    static var left = ""
    static var right = ""
    static var truncate = false
    static func postSuggestion(_ text: String, to pid: pid_t) -> Bool {
        precondition(pid == self.pid)
        left += truncate ? String(text.prefix(1)) : text
        return true
    }
    static func postSuggestionRightArrow(to pid: pid_t) -> Bool { fatalError() }
}
struct NSRunningApplication {
    let processIdentifier: pid_t
    let bundleIdentifier: String? = "fixture"
    init?(processIdentifier: pid_t) { self.processIdentifier = processIdentifier }
}
struct NSWorkspace {
    static let shared = NSWorkspace()
    let frontmostApplication = NSRunningApplication(processIdentifier: TextReplacer.pid)
}
func IsSecureEventInputEnabled() -> Bool { false }
func AXUIElementCreateSystemWide() -> AXUIElement { AXUIElementCreateApplication(12344) }
func AXUIElementGetPid(_ field: AXUIElement, _ pid: inout pid_t) -> AXError {
    pid = TextReplacer.pid
    return .success
}
func AXUIElementCopyAttributeValue(_ field: AXUIElement, _ name: CFString, _ value: inout CFTypeRef?) -> AXError {
    switch name as String {
    case kAXFocusedUIElementAttribute: value = TextReplacer.field
    case "AXIsEditable": value = kCFBooleanTrue
    case kAXSelectedTextRangeAttribute:
        var selection = CFRange(location: TextReplacer.left.utf16.count, length: 0)
        value = AXValueCreate(.cfRange, &selection)
    case kAXValueAttribute: value = (TextReplacer.left + TextReplacer.right) as NSString
    default: return .attributeUnsupported
    }
    return .success
}
enum CaretLocator {
    enum Source: String { case selectedRange }
    struct Geometry {
        let rect = CGRect.zero, source = Source.selectedRange
        let font: NSFont? = nil
    }
    static func inlineGeometry(in element: AXUIElement, at position: Int, before: String, after: String,
                               viewport: CGRect?, selectedMarker: CFTypeRef? = nil) -> Geometry? { Geometry() }
    static func flipToCocoa(_ rect: CGRect) -> CGRect { fatalError() }
    static func inlineFrame(caret: CGRect, label: NSTextField) -> CGRect { fatalError() }
}
