import AppKit
import ApplicationServices

var assertions = 0
func check(_ condition: @autoclosure () -> Bool, _ reason: String) {
    guard condition() else { fatalError(reason) }
    assertions += 1
}

// Real parser and merge transaction, keeping all HID operations in memory.
let src = "HIDKeyboardModifierMappingSrc", dst = "HIDKeyboardModifierMappingDst"
let own: CapsRemap.Mapping = [src: NSNumber(value: UInt64(0x700000039)), dst: NSNumber(value: UInt64(0x700000090))]
let foreign: CapsRemap.Mapping = [src: 5, dst: 6]
var table: [CapsRemap.Mapping] = [foreign]
var owned = false, writes = 0
func reconcile(_ want: Bool, readable: Bool = true, writable: Bool = true) -> CapsRemap.Failure? {
    CapsRemap.reconcileTable(wanted: want, owned: owned, read: { readable ? table : nil }, write: {
        writes += 1
        if writable { table = $0 }
        return writable
    }, setOwned: { owned = $0 })
}
check(CapsRemap.parseTable("(null)\n")?.count == 0, "hidutil empty")
check(CapsRemap.parseTable("n/a") == nil, "unrecognized HID output")
let parsed = CapsRemap.parseTable("({HIDKeyboardModifierMappingSrc = 0x700000039; HIDKeyboardModifierMappingDst = 30064771216;})")
check((parsed?.first?[src] as? NSNumber)?.uint64Value == 0x700000039, "normalize OpenStep numeric HID usage")
check(reconcile(true, readable: false) == .hidutilFailed && writes == 0 && !owned, "unreadable table must remain untouched")
check(reconcile(true) == nil && table.count == 2 && owned, "append to foreign mappings")
check(reconcile(true) == nil && writes == 1, "reapply is idempotent")
table.append([src: 7, dst: 9])
check(reconcile(false, writable: false) == .hidutilFailed && owned && table.count == 3, "retain cleanup after failure")
check(reconcile(false) == nil && !owned && table.compactMap { $0[src] as? Int } == [5,7], "preserve third-party additions")
table = [own]
check(reconcile(true) == .foreignMapping && !owned, "never claim an identical preexisting rule")

let nfd = "e\u{301}", family = "👩‍👩‍👦‍👦", tooLong = "A" + String(repeating: "\u{301}", count: 32)
for glyph in [nfd, "😀", family, tooLong] {
    let field = "Z" + glyph
    let range = TextEventUnits.range(before: field.utf16.count, removing: 1, in: field)
    check(range.map { (field as NSString).replacingCharacters(in: $0, with: "X") } == "ZX", "delete one whole grapheme")
    let text = String(repeating: "n", count: 11) + glyph + "!"
    let packets = TextEventUnits.packets(text)
    check(packets.allSatisfy { $0.count <= 12 && Array(String(decoding: $0, as: UTF16.self).utf16) == $0 }, "all packets have whole scalars")
    check(Array(packets.joined()) == Array(text.utf16), "lossless packet reconstruction")
}
check(TextEventUnits.range(before: 1, removing: 0, in: "😀") == nil, "reject caret in surrogate pair")

// Build the actual pairs used by the event tap. The sink only reads their payload.
if let source = CGEventSource(stateID: .privateState),
   CGEvent(keyboardEventSource: source, virtualKey: 51, keyDown: true) != nil {
    let packed = "01234567890" + family + nfd + "😀"
    var events: [CGEvent] = []
    check(TextReplacer.replaceInline(deleteCount: 1, with: packed, post: { events.append($0) }), "build inline edit")
    check(events.first?.type == .keyDown && events.first?.getIntegerValueField(.keyboardEventKeycode) == 51,
          "initial backspace")
    var assembled: [UInt16] = []
    for i in stride(from: 0, to: events.count, by: 2) {
        let down = events[i], up = events[i+1]
        check(down.type == .keyDown && up.type == .keyUp &&
              down.getIntegerValueField(.keyboardEventKeycode) == up.getIntegerValueField(.keyboardEventKeycode), "paired edits")
        if i > 0 {
            var count = 0, chars = [UniChar](repeating: 0, count: 16)
            down.keyboardGetUnicodeString(maxStringLength: chars.count, actualStringLength: &count, unicodeString: &chars)
            assembled.append(contentsOf: chars.prefix(count))
        }
    }
    check(assembled == Array(packed.utf16), "CoreGraphics event payload preserves original UTF-16")

} else {
    print("WindowServer unavailable: skipped CGEvent allocation and payload inspection")
}

// Exercise AppKit editing and its Return command without creating or activating a window.
final class Editor: NSTextView {
    var returns = 0
    override func doCommand(by selector: Selector) {
        if selector == #selector(NSResponder.insertNewline(_:)) { returns += 1 }
        else { super.doCommand(by: selector) }
    }
}
let tv = Editor(frame: .zero)
tv.string = "Z" + nfd
tv.setSelectedRange(NSRange(location: tv.string.utf16.count, length: 0))
check(TextReplacer.applyReplacement(to: tv, deleteCount: 1, text: "X", thenReturn: true, stillFocused: { true }), "AppKit replacement")
check(tv.string == "ZX" && tv.returns == 1, "Return after accepted NFD replacement")
check(!TextReplacer.applyReplacement(to: tv, deleteCount: 1, text: "Y", thenReturn: true, stillFocused: { false }) && tv.returns == 1, "no Return after transfer of focus")

let textField = kAXTextFieldRole as String
check(SecureInputPolicy.classify(subroleResult: .cannotComplete, subrole: nil, roleResult: .success, role: textField) == .unknown, "AX failure cannot authorize typing")
check(SecureInputPolicy.classify(subroleResult: .noValue, subrole: nil, roleResult: .success, role: textField) == .ordinary, "ordinary text field")
check(SecureInputPolicy.classify(subroleResult: .attributeUnsupported, subrole: nil, roleResult: .success, role: kAXGroupRole as String) == .unknown, "unknown role")
check(SecureInputPolicy.classify(subroleResult: .success, subrole: kAXSecureTextFieldSubrole as String, roleResult: .cannotComplete, role: nil) == .secure, "password subrole")
_ = KeyboardLayoutCache.update(Data([0]), id: "US", keyboard: 40)
check(KeyboardLayoutCache.update(nil, id: "IME", keyboard: 40), "IME invalidates previous table")
var dead = KeyboardLayoutCache.DeadKeyState(value: 77, generation: 0)
check(KeyboardLayoutCache.characters(keyCode: 1, flags: [], deadState: &dead).isEmpty && dead.value == 0, "IME discards dead state")
check(!KeyboardLayoutCache.update(nil, id: "IME", keyboard: 40), "same input source")
check(KeyboardLayoutCache.update(Data([0]), id: "US", keyboard: 40), "US restores its table")

let binding = VoiceHoldBinding.current(ai: false)
check(!VoiceHoldBinding.shouldEnd(binding, tapAvailable: true), "healthy hold")
check(VoiceHoldBinding.shouldEnd(binding, tapAvailable: false), "lost release")
check(!VoiceHoldBinding.shouldEnd(nil, tapAvailable: false), "toggle survives interruption")
AppSettings.shared.voiceHotkeyKeyCode += 1
check(VoiceHoldBinding.shouldEnd(binding, tapAvailable: true), "rebound key ends its previous hold")

// The injected AX reads return inert element references. No AX message or keyboard event is sent.
typealias Target = TextReplacer.Target
let first = AXUIElementCreateApplication(1200), second = AXUIElementCreateApplication(1201)
func snapshot(field: AXUIElement, title: String = "Chat A", location: Int? = 3) -> Target.Snapshot {
    Target.Snapshot(receiver: 1200, field: field, window: nil, document: nil, windowTitle: title,
                    selection: location.map { CFRange(location: $0, length: 0) }, nearbyTextHash: 123)
}
var front: pid_t = 1200
var active = snapshot(field: first)
let target = Target(readCaret: true, frontPID: front, frontmost: { front }, readSnapshot: { _ in active })
check(target.validatedPID(requireCaret: true) == 1200, "confirmed original focus")
active = snapshot(field: second)
check(target.validatedPID() == nil, "field changed in one process before deletion")
active = snapshot(field: first, title: "Chat B")
check(target.validatedPID() == nil, "reused editor in another chat before Return")
active = snapshot(field: first, location: 4)
check(target.validatedPID(requireCaret: true) == nil, "caret moved during transcription")
active = snapshot(field: first, location: nil)
check(target.validatedPID(requireCaret: true) == nil, "unverifiable caret is not a match")
active = snapshot(field: first)
front += 1
check(target.validatedPID() == nil, "another application")
front -= 1
let replacement = Target(readCaret: false, frontPID: front, frontmost: { front }, readSnapshot: { _ in active })
check(replacement.validatedPID() == front, "delayed replacement armed")
Target.noteUserEdit()
check(target.validatedPID() == nil, "typing during voice delivery suppresses further events and Return")
check(replacement.validatedPID() == front, "typing alone preserves the ordinary replacement policy")
Target.invalidateFocus()
check(replacement.validatedPID() == nil, "moved away and back during settle")

print("Input safety: \(assertions) checks passed")
