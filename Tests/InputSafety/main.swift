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
check(replacement.validatedPID() == nil && !replacement.canContinue(at: 0, pid: front),
      "even in the same field a newer physical edit invalidates delayed Backspaces")
Target.invalidateFocus()
check(replacement.validatedPID() == nil, "moved away and back during settle")

tv.string = "...X"
tv.setSelectedRange(NSRange(location: 4, length: 0))
check(!TextReplacer.applyReplacement(to: tv, deleteCount: 3, expected: "...", text: "…", thenReturn: false, stillFocused: { true }),
      "delayed ellipsis leaves a newly typed suffix intact")
check(tv.string == "...X", "no characters lost")
let originalSnippet = snapshot(field: first)
active = snapshot(field: second)
let restoredSnippet = Target(readCaret: true, frontPID: front, frontmost: { front }, readSnapshot: { _ in active },
                             initialSnapshot: originalSnippet)
check(restoredSnippet.validatedPID(requireCaret: true) == nil, "template cannot resume in a different field of the same application")
active = snapshot(field: first, location: 4)
check(restoredSnippet.validatedPID(requireCaret: true) == nil, "template cannot resume at a different caret")
active = originalSnippet
check(restoredSnippet.validatedPID(requireCaret: true) == front, "template can resume at original field and selection")

// Exercise the same suffix gate the synthesis queue uses, with an in-memory editor.
func replacementTarget(text: String, selection: Int = 0, strict: Bool = false) -> Target {
    let site = Target.Snapshot(receiver: front, field: first, window: nil, document: nil, windowTitle: nil,
                               selection: CFRange(location: text.utf16.count, length: selection), nearbyTextHash: 1)
    return Target(readCaret: strict, frontPID: front, frontmost: { front }, readSnapshot: { _ in site }, initialSnapshot: site)
}
func suffixReader(_ text: String) -> (AXUIElement, CFRange) -> String? {
    { _, range in (text as NSString).substring(with: NSRange(location: range.location, length: range.length)) }
}
let groupText = "ghbdtn vbh"
let readyGroup = replacementTarget(text: groupText)
check(readyGroup.replacementSite(groupText, alternate: nil, readText: suffixReader(groupText))?.pid == front,
      "group conversion verifies the complete unchanged group")
Target.noteUserEdit()
check(!readyGroup.canContinue(at: 3, pid: front), "ordinary input interrupts a long deletion before the next Backspace")
let spaced = "адр "
let pendingSnippet = replacementTarget(text: spaced)
check(pendingSnippet.replacementSite(spaced, alternate: nil, readText: suffixReader(spaced))?.pid == front,
      "a delivered physical Space can be verified with the trigger")
Target.noteUserEdit()
let fastTyping = spaced + "X"
check(pendingSnippet.replacementSite(spaced, alternate: nil, readText: suffixReader(fastTyping)) == nil,
      "the next key cancels expansion and the editor retains both Space and X")
check(replacementTarget(text: "...X").replacementSite("...", alternate: nil, readText: suffixReader("...X")) == nil,
      "a programmatic edit without a physical event invalidates the expected suffix")
check(replacementTarget(text: "word. ").replacementSite("word  ", alternate: "word. ", readText: suffixReader("word. ")) != nil,
      "native double-space punctuation accepts the explicit screen form")
check(replacementTarget(text: "message", selection: 2).replacementSite("message", alternate: nil,
      readText: suffixReader("message")) == nil, "a selected range in an ordinary editor is never deleted")
tv.string = "ghbdtn vbh"
tv.setSelectedRange(NSRange(location: 6, length: 4))
check(!TextReplacer.applyReplacement(to: tv, deleteCount: 6, expected: "ghbdtn", text: "привет",
                                     thenReturn: false, stillFocused: { true }) && tv.string == groupText,
      "an explicit selection in the app's own editor survives")
tv.setSelectedRange(NSRange(location: groupText.utf16.count, length: 0))
check(TextReplacer.applyReplacement(to: tv, deleteCount: groupText.count, expected: groupText, text: "привет мир",
                                    thenReturn: false, stillFocused: { true }) && tv.string == "привет мир",
      "ordinary grouped replacement still works in Keyboop's own window")

check(InputEventPolicy.allowsSnippetBoundary([]), "plain Enter/Tab can expand")
check(!InputEventPolicy.allowsSnippetBoundary(.maskCommand), "command Return preserves sending")
check(!InputEventPolicy.allowsSnippetBoundary(.maskShift), "shift Tab preserves reverse navigation")
for flags: CGEventFlags in [.maskAlternate, .maskControl, .maskSecondaryFn, [.maskShift, .maskCommand]] {
    check(!InputEventPolicy.allowsSnippetBoundary(flags), "modified delimiters pass to their owner")
}
check(InputEventPolicy.allowsSnippetBoundary(.maskAlphaShift), "Caps Lock leaves plain boundaries usable")
var timeouts: [TimeInterval] = []
for (i, event) in [CGEventType.tapDisabledByUserInput, .tapDisabledByUserInput, .tapDisabledByTimeout,
                   .tapDisabledByTimeout, .tapDisabledByTimeout].enumerated() {
    check(InputEventPolicy.reachedTimeoutLimit(event, at: Double(i), window: 60, limit: 3,
                                              timestamps: &timeouts) == (i == 4), "only actual timeouts can suspend input")
}
check(!InputEventPolicy.reachedTimeoutLimit(.tapDisabledByTimeout, at: 66, window: 60, limit: 3,
                                           timestamps: &timeouts), "expired timeouts are forgotten")



// A finished write authorizes one exact selection transition in the original editor.
do {
    var caret = snapshot(field: first)
    func origin() -> Target {
        Target(readCaret: true, frontPID: front, frontmost: { front }, readSnapshot: { _ in caret },
               initialSnapshot: caret)
    }
    let a = origin(), b = origin(), c = origin()
    caret = snapshot(field: first, location: 5)
    precondition(a.confirmedInsertion("ab", readText: { _, _ in "zz" }) == nil)
    let ab = a.confirmedInsertion("ab", readText: { _, range in
        precondition(range.location == 3 && range.length == 2)
        return "ab"
    })!
    let next = b.rebased(through: [ab])
    precondition(next.validatedPID(requireCaret: true) == front)
    caret = snapshot(field: first, location: 6)
    let add = next.confirmedInsertion("!", readText: { _, _ in "!" })!
    precondition(c.rebased(through: [ab, add]).validatedPID(requireCaret: true) == front)
    caret = snapshot(field: second, location: 6)
    precondition(c.rebased(through: [ab, add]).validatedPID(requireCaret: true) == nil)
    caret = snapshot(field: first, location: 6)
    Target.noteUserEdit()
    precondition(c.rebased(through: [ab, add]).validatedPID(requireCaret: true) == nil)
    print("PASS two confirmed dictation transitions, caret movement, and physical edits")
}

// A read-only editor, a maxlength truncation and a rejected replacement have the
// same owner as a successful insertion. Only the complete payload authorizes Return.
do {
    var editor = "draft"
    var caret = snapshot(field: first, location: 5)
    let target = Target(readCaret: true, frontPID: front, frontmost: { front }, readSnapshot: { _ in caret },
                        initialSnapshot: caret)
    var sent = 0
    func submit() -> Bool {
        target.submitConfirmedInsertion("abc", readText: suffixReader(editor)) { _ in sent += 1; return true }
    }
    check(!submit() && sent == 0, "unchanged draft cannot be submitted")
    editor += "a"
    caret = snapshot(field: first, location: 6)
    check(!submit() && sent == 0, "partial insertion cannot be submitted")
    editor += "zz"
    caret = snapshot(field: first, location: 8)
    check(!submit() && sent == 0, "same length with different contents cannot be submitted")
    editor = "draftabc"
    caret = snapshot(field: second, location: 8)
    check(!submit() && sent == 0, "a different editor cannot submit the dictation")
    caret = snapshot(field: first, location: 8)
    check(submit() && sent == 1, "the exact accepted insertion submits once")
}

// The keyboard tap and timer share the focus and edit generations. Navigation
// preserves optional manual word history while revoking destructive inline edits.
do {
    let scheduled = Target.currentGeneration
    let firstField = "GHBDTN"
    var secondField = "untouched"
    let mayEdit = { Target.currentGeneration.permitsInlineEdit(wordFocus: scheduled.focus, scheduled: scheduled) }
    check(mayEdit(), "pause timer can arm in the original field")
    Target.invalidateFocus() // mouse-down after the marker was posted
    if mayEdit() { secondField = String(secondField.dropLast(firstField.count)) + "ПРИВЕТ" }
    check(!mayEdit() && firstField == "GHBDTN" && secondField == "untouched", "a stale marker leaves both fields intact")
    let buffer = KeystrokeBuffer()
    buffer.append("1ю8")
    let wordStart = Target.currentGeneration
    buffer.invalidateGroupHistory() // arrowsCancel disabled, keep the single-word candidate
    Target.invalidateFocus()
    tv.string = "X1ю8"
    tv.setSelectedRange(NSRange(location: 3, length: 0)) // Left
    if let fixed = NumericTypoRule.suggestion(for: buffer.currentWord),
       Target.currentGeneration.permitsInlineEdit(wordFocus: wordStart.focus) {
        _ = TextReplacer.applyReplacement(to: tv, deleteCount: buffer.currentWord.count, text: fixed,
                                          thenReturn: false, stillFocused: { true })
    }
    check(tv.string == "X1ю8" && buffer.wordForConversion()?.word == "1ю8",
          "preserving the manual candidate never authorizes Enter deletion after a move")
    let sameField = Target.currentGeneration
    Target.noteUserEdit()
    check(!Target.currentGeneration.permitsInlineEdit(wordFocus: sameField.focus, scheduled: sameField),
          "a new physical key cancels an older pause timer even before its marker is posted")
}

do {
    DynamicKeymap.remoteKeys = ["а": (3, false), "Б": (43, true)]
    let keys = TextReplacer.replacementKeys(deleteCount: 2, text: "аБ", remote: true)!
    check(keys.map(\.code) == [51, 51, 3, 43] && keys.allSatisfy { $0.unicode == nil }
          && keys[2].flags.isEmpty && keys[3].flags == .maskShift, "RDP receives physical key codes and Shift before native Enter")
    check(TextReplacer.replacementKeys(deleteCount: 2, text: "а🙂", remote: true) == nil,
          "unmapped remote characters cancel the whole batch including deletion")
    check(TextReplacer.replacementKeys(deleteCount: 1, text: "🙂", remote: false)?.last?.unicode == Array("🙂".utf16),
          "local editors retain Unicode transport")
}

do {
    let boundary = InputEventPolicy.InteractiveSnippetBoundary(trigger: "адр", whitespace: " ")
    let original = "адр"
    let delivered = boundary.consumesKey ? original : original + boundary.whitespace
    let activation = replacementTarget(text: delivered)
    check(!boundary.consumesKey && activation.replacementSnapshot(boundary.editorSuffix, readText: suffixReader(delivered)) != nil,
          "interactive form opens only after the physical Space is present")
    Target.noteUserEdit()
    check(activation.replacementSnapshot(boundary.editorSuffix, readText: suffixReader(delivered + "я")) == nil
          && delivered + "я" == "адр я", "cancelled form leaves both the original Space and the next key")
    let noRange = snapshot(field: first, location: nil)
    let unsupported = Target(readCaret: false, frontPID: front, frontmost: { front }, readSnapshot: { _ in noRange }, initialSnapshot: noRange)
    check(unsupported.replacementSnapshot(boundary.editorSuffix, readText: suffixReader(delivered)) == nil && delivered == "адр ",
          "unreadable AX range leaves the trigger and physical Space intact")
    for key in ["\t", "\n"] {
        let delimiter = InputEventPolicy.InteractiveSnippetBoundary(trigger: original, whitespace: key)
        check(delimiter.consumesKey && delimiter.editorSuffix == original, "form navigation keys never submit the editor")
    }
}
print("Input safety: \(assertions) checks passed")
