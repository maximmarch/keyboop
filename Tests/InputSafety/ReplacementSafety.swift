import AppKit
import ApplicationServices

/// Real CoreGraphics pairs, with editor reads and event delivery confined to memory.
private final class TestField {
    let changes = Target.EditorChanges(pid: 1200)
    var text: String { didSet { changes.note(kAXValueChangedNotification) } }
    var field = AXUIElementCreateApplication(1200) { didSet { changes.note(kAXFocusedUIElementChangedNotification) } }
    var reads = 0
    var events = [CGEvent]()

    init(_ text: String) { self.text = text }

    func snapshot() -> Target.Snapshot {
        reads += 1
        return Target.Snapshot(receiver: 1200, field: field, window: nil, document: nil, windowTitle: "Chat",
                               selection: CFRange(location: text.utf16.count, length: 0), nearbyTextHash: text.hashValue)
    }

    func capture() -> Target {
        Target(readCaret: false, frontPID: 1200, frontmost: { 1200 }, readSnapshot: { _ in self.snapshot() },
               initialSnapshot: snapshot(), changes: changes)
    }

    func read(_ field: AXUIElement, _ span: CFRange) -> String? {
        reads += 1
        guard CFEqual(field, self.field), span.location >= 0, span.location + span.length <= text.utf16.count else { return nil }
        return (text as NSString).substring(with: NSRange(location: span.location, length: span.length))
    }

    func post(_ event: CGEvent) {
        events.append(event)
        if event.type != .keyDown { return }
        if event.getIntegerValueField(.keyboardEventKeycode) == 51 {
            if !text.isEmpty { text.removeLast() }
            return
        }
        var count = 0, units = [UniChar](repeating: 0, count: 16)
        event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &count, unicodeString: &units)
        text += String(utf16CodeUnits: units, count: count)
    }
}

func checkReplacementSafety() {
    typealias Batch = TextReplacer.CheckedReplacement
    Target.updateFrontPID(1200)
    defer { Target.updateFrontPID(nil) }
    let context = TypographyContext(mode: .typing, activeLayoutHint: "ru", bundleID: "com.apple.TextEdit",
                                    rules: [TypographyRule(id: .copyright, enabled: true)])
    let patch = TypographyEngine.analyzeTypingTail("(с)", context: context)!
    let field = TestField("X (с)")
    let scheduled = field.capture()
    field.field = AXUIElementCreateApplication(1201)
    check(Batch.prepare(suffix: patch.originalSuffix, text: patch.replacementSuffix, target: scheduled,
                        readText: field.read, remote: { _ in false }) == nil, "same text in another field is not the scheduled target")
    field.field = AXUIElementCreateApplication(1200)
    Target.invalidateFocus()
    check(Batch.prepare(suffix: patch.originalSuffix, text: patch.replacementSuffix, target: scheduled,
                        readText: field.read, remote: { _ in false }) == nil, "clicking away and back cancels the typography timer")

    guard CGEvent(keyboardEventSource: nil, virtualKey: 51, keyDown: true) != nil else {
        print("CoreGraphics pairs unavailable, skipping in-memory marker delivery")
        return
    }
    func deliver(_ marker: CGEvent, allowed: Bool = true, flags: CGEventFlags = []) {
        let reads = field.reads
        precondition(marker.getIntegerValueField(.eventSourceUserData) == kbPauseFixMarker)
        precondition(!Batch.handleMarker(timestamp: marker.timestamp &+ 1, allowed: allowed, flags: flags, post: field.post))
        precondition(Batch.handleMarker(timestamp: marker.timestamp, allowed: allowed, flags: flags, post: field.post))
        precondition(!Batch.handleMarker(timestamp: marker.timestamp, allowed: allowed, flags: flags, post: field.post))
        precondition(reads == field.reads, "no Accessibility or editor reads from inside the event tap")
    }
    func prepare(_ suffix: String, _ result: String) -> Batch? {
        Batch.prepare(suffix: suffix, text: result, target: field.capture(), readText: field.read, remote: { _ in false })
    }
    let typography = prepare(patch.originalSuffix, patch.replacementSuffix)!
    check(typography.sendMarker { deliver($0) } && field.text == "X ©", "typography still applies in its original field")
    let numeric = "1ю8"
    field.text += numeric
    func submit(_ word: String, _ confirmation: Target.BoundaryConfirmation?) -> Bool {
        let reads = field.reads
        Target.noteUserEdit() // EventTap records Return before calling Engine.
        let result = TextReplacer.replaceBeforeBoundary(suffix: word, with: NumericTypoRule.suggestion(for: word)!,
                                                         remote: false, confirmation: confirmation, post: field.post)
        precondition(field.reads == reads, "Return never waits for the editor")
        return result
    }
    let stale = "(с)" + numeric
    check(!submit(stale, field.capture().confirmBoundary(stale, readText: field.read)) && field.text == "X ©1ю8",
          "outdated keystrokes after a typography edit cannot erase the prefix")
    let receipt = field.capture().confirmBoundary(numeric, readText: field.read)!
    check(submit(numeric, receipt) && field.text == "X ©1.8", "complete verified correction precedes native Return")
    check(!submit(numeric, receipt) && field.text == "X ©1.8", "repeated Return cannot replay a correction")
    field.text = "X1ю"
    check(!submit(numeric, field.capture().confirmBoundary(numeric, readText: field.read)) && field.text == "X1ю",
          "field length limit cannot turn the correction into a deletion of X")
    field.text = "X1ю8"
    let preTruncation = field.capture().confirmBoundary(numeric, readText: field.read)
    field.text = "X1ю"
    check(!submit(numeric, preTruncation) && field.text == "X1ю", "programmatic truncation revokes a previous confirmation")
    field.text = "Personal: signature "
    let away = prepare("signature ", "full expansion ")!
    check(!away.sendMarker { marker in
        field.field = AXUIElementCreateApplication(1201)
        field.text = "Important data"
        deliver(marker)
    } && field.text == "Important data", "a programmatic focus change between preparation and delivery cancels the batch")
    field.field = AXUIElementCreateApplication(1200)
    field.text = "(с)"
    let gate = DispatchSemaphore(value: 0)
    let suspended = Target(readCaret: false, frontPID: 1200, frontmost: { 1200 }, readSnapshot: { _ in
        gate.wait()
        gate.signal()
        return field.snapshot()
    }, changes: field.changes)
    field.field = AXUIElementCreateApplication(1201)
    gate.signal()
    _ = suspended.validatedPID() // Join the delayed read before mutating the fixture again.
    check(Batch.prepare(suffix: patch.originalSuffix, text: patch.replacementSuffix, target: suspended,
                        readText: field.read, remote: { _ in false }) == nil,
          "an AX probe starting after a programmatic focus transfer must not adopt the second field")
    field.field = AXUIElementCreateApplication(1200)
    field.text = numeric
    var asynchronous: Target.BoundaryConfirmation?
    let early = field.capture()
    early.prepareForReturn(numeric, readText: field.read) { asynchronous = $0 }
    check(!submit(numeric, asynchronous) && field.text == numeric, "early Return passes without waiting or injecting changes")
    RunLoop.main.run(until: Date().addingTimeInterval(0.04))
    check(asynchronous == nil && field.text == numeric, "a late check cannot replay already delivered Return")
    for prefix in ["1", "1ю", numeric] {
        Target.noteUserEdit()
        field.text = prefix
        field.capture().prepareForReturn(prefix, readText: field.read) { asynchronous = $0 }
    }
    let deadline = Date().addingTimeInterval(1)
    while asynchronous == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    check(submit(numeric, asynchronous) && field.text == "1.8", "fast typing verifies only the most recent candidate")
    field.text = numeric
    let beforeSelection = field.capture().confirmBoundary(numeric, readText: field.read)
    field.changes.note(kAXSelectedTextChangedNotification)
    check(!submit(numeric, beforeSelection) && field.text == numeric, "programmatic caret movement revokes the correction")
    let unsupported = Target(readCaret: false, frontPID: 1200, frontmost: { 1200 },
                             readSnapshot: { _ in field.snapshot() }, initialSnapshot: field.snapshot())
    check(unsupported.confirmBoundary(numeric, readText: field.read) == nil
          && Batch.prepare(suffix: numeric, text: "1.8", target: unsupported, readText: field.read, remote: { _ in false }) == nil,
          "unavailable AX observation leaves unverified keyboard input alone")
    check(Target.EditorChanges.subscribe(pid: 1200, add: { $0 != kAXFocusedUIElementChangedNotification }) == nil,
          "missing focus events cannot authorize any delayed destination")
    for unavailable in [kAXSelectedTextChangedNotification, kAXValueChangedNotification] {
        let partial = Target.EditorChanges.subscribe(pid: 1200, add: { $0 != unavailable })!
        let focus = partial.stamp()
        let partialTarget = Target(readCaret: false, frontPID: 1200, frontmost: { 1200 },
                                   readSnapshot: { _ in field.snapshot() }, initialSnapshot: field.snapshot(), changes: partial)
        check(focus.afterKey() != nil && partialTarget.confirmBoundary(numeric, readText: field.read) == nil
              && Batch.prepare(suffix: numeric, text: "1.8", target: partialTarget,
                               readText: field.read, remote: { _ in false }) == nil,
              "focus-only observer remains available for dictation without authorizing keyboard edits")
        partial.note(kAXFocusedWindowChangedNotification)
        check(focus.afterKey() == nil, "focus-only observer invalidates a switched window")
    }
    let beforeClick = field.capture().confirmBoundary(numeric, readText: field.read)
    Target.invalidateFocus()
    check(!submit(numeric, beforeClick) && field.text == numeric, "focus transfer cancels the verified correction")
    let beforeAppChange = field.capture().confirmBoundary(numeric, readText: field.read)
    Target.updateFrontPID(2200)
    check(!submit(numeric, beforeAppChange) && field.text == numeric, "a different active application cannot inherit the correction")
    Target.updateFrontPID(1200)
    let afterClick = field.capture().confirmBoundary(numeric, readText: field.read)!
    Target.noteUserEdit()
    check(!afterClick.permits("1ю9") && !afterClick.permits(numeric, now: ProcessInfo.processInfo.systemUptime + 3),
          "unrelated and expired confirmations are unusable")

    let trigger = "signature ", body = "Best regards, A. "
    for invalidate in [Target.noteUserEdit, Target.invalidateFocus, { Target.updateFrontPID(2200) }] {
        field.text = "Hello " + trigger
        let edit = prepare(trigger, body)!
        check(!edit.sendMarker { marker in
            invalidate()
            field.text += "n"
            deliver(marker)
        } && field.text == "Hello signature n", "early physical input cancels every deletion and preserves the following key")
        Target.updateFrontPID(1200)
    }
    for result in [body, String(repeating: "строка🙂\n", count: 1000)] {
        field.text = "Hello " + trigger
        let edit = prepare(trigger, result)!
        let start = field.events.count
        check(edit.sendMarker { marker in
            deliver(marker)
            // WindowServer delivers pending physical input after the callback's complete batch.
            Target.noteUserEdit()
            field.text += "n"
        } && field.text == "Hello " + result + "n", "complete replacement precedes the next physical key")
        let pairs = field.events.dropFirst(start)
        check(pairs.count == 2 * (trigger.count + TextEventUnits.packets(result).count)
              && pairs.enumerated().allSatisfy { $0.element.type == ($0.offset.isMultiple(of: 2) ? .keyDown : .keyUp) },
              "every Backspace and Unicode packet is paired")
        check(!edit.sendMarker { _ in fatalError("duplicate marker") }, "consumed edits cannot be replayed")
    }
    field.text = trigger
    let denied = prepare(trigger, body)!
    check(!denied.sendMarker { deliver($0, allowed: false) } && field.text == trigger, "denied marker leaves the trigger intact")
    for flags: CGEventFlags in [.maskShift, .maskCommand, .maskControl, .maskAlternate] {
        let held = prepare(trigger, body)!
        check(!held.sendMarker { deliver($0, flags: flags) } && field.text == trigger, "held modifiers cannot affect Backspaces")
    }
    let lost = prepare(trigger, body)!
    var timestamp: UInt64 = 0
    check(!lost.sendMarker { timestamp = $0.timestamp }
          && !Batch.handleMarker(timestamp: timestamp, allowed: true, flags: [], post: field.post)
          && field.text == trigger, "expired or lost marker cannot apply a late edit")
    check(prepare(trigger, String(repeating: "a", count: 100_000)) == nil && field.text == trigger,
          "oversized packet is rejected before any deletion")
    print("PASS in-memory typing, typography, verified Return and single-use replacement delivery")
}
