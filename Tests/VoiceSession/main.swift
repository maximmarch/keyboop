import AppKit

private var failures = 0
func check(_ result: Bool, _ name: String) {
    print(result ? "PASS" : "FAIL", name)
    if !result { failures += 1 }
}
func waitFor(_ name: String, seconds: TimeInterval = 3, _ ready: () -> Bool) {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    while !ready() && ProcessInfo.processInfo.systemUptime < deadline {
        RunLoop.main.run(until: Date().addingTimeInterval(0.005))
    }
    if !ready() { print("Timed out", name); exit(2) }
}
func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

private let asrLock = NSLock()
private var onASR: (() -> Void)?
private var pendingASR: DispatchSemaphore?
private var onLoad: (() -> Void)?
@_cdecl("voice_test_loading") func voiceTestLoading() {
    let once = asrLock.withLock { defer { onLoad = nil }; return onLoad }
    once?()
}
@_cdecl("voice_test_recognizing") func voiceTestRecognizing() {
    if let waiting = asrLock.withLock({ pendingASR }) { precondition(waiting.wait(timeout: .now() + 3) == .success) }
    let once = asrLock.withLock { defer { onASR = nil }; return onASR }
    guard let once else { return }
    let done = DispatchSemaphore(value: 0)
    DispatchQueue.main.async { once(); done.signal() }
    precondition(done.wait(timeout: .now() + 3) == .success)
}

precondition(VoiceController.busyMarker.path.hasPrefix(scratch.path + "/"))
let model = VoiceController.modelsDir.appendingPathComponent("fixture")
try Data([1]).write(to: model)
let personalDictionary = PersonalDictionary(file: scratch.appendingPathComponent("terms.json"))
let voice = VoiceController(vocabularyForApp: personalDictionary.snapshot(for:))
let settings = AppSettings.shared
settings.voiceHistoryEnabled = false
settings.escSaveToHistory = false
settings.voiceStreaming = false
settings.voicePauseChunking = false
settings.voiceContextProfilesEnabled = false
settings.voiceTrailingSpace = false
settings.voiceModelIdleMinutes = 10
settings.voiceSoundEnabled = false
var insertions = 0
let observer = NotificationCenter.default.addObserver(forName: .keyboopVoiceInserted, object: nil, queue: nil) { _ in insertions += 1 }

func start(force: Bool = false) {
    voice.begin(forcePostProcess: force)
    waitFor("capture start") { voice.isRecording }
}
func finished() { waitFor("dictation delivery") { !voice.hasPendingDictationWork } }
func resetEditor() {
    WeeklyActivity.shared.counts = []
    TextReplacer.text = ""
    TextReplacer.limit = Int.max
    TextReplacer.caret = nil
    TextReplacer.selectionLength = 0
    TextReplacer.readable = true
    TextReplacer.providesRanges = true
    insertions = 0
    AppBanner.abandon?()
    AppBanner.recoveries = 0
    NSPasteboard.general.contents = "unchanged"
}

// GPU error evicts native handles. CPU reload fails once, then the file is usable again.
fail_next_gpu_and_cpu()
start(); voice.end(); finished()
check(native_loads() == 2 && insertions == 0, "GPU and CPU failure")
start(); voice.end(); finished()
check(native_loads() == 3 && insertions == 1 && TextReplacer.text == "testing", "same package retries after backend failure")
voice.unloadForTermination()

for mode in ["toggle", "hold"] {
    settings.voiceHoldMode = mode
    start()
    settings.voiceEnabled = false
    check(!voice.isRecording && !voice.isActive && !AudioRecorder.microphoneOpen, "disable closes active and warm mic \(mode)")
    if voice.isRecording { voice.abortHold() }
    settings.voiceEnabled = true
    let queuedStarts = AudioRecorder.starts
    VoiceGate.enqueue { voice.begin() }
    settings.voiceEnabled = false
    settings.voiceEnabled = true
    drain()
    check(AudioRecorder.starts == queuedStarts && !voice.hasPendingDictationWork, "cancel enqueued start \(mode)")
    if voice.isRecording { voice.abortHold() }
    let starts = AudioRecorder.starts
    AudioRecorder.waitForPermission = true
    voice.begin()
    waitFor("microphone prompt") { AudioRecorder.access != nil }
    settings.voiceEnabled = false
    settings.voiceEnabled = true
    AudioRecorder.waitForPermission = false
    AudioRecorder.access?.resume(returning: true)
    AudioRecorder.access = nil
    waitFor("prompt dismissed") { !voice.hasPendingDictationWork || voice.isRecording }
    check(!voice.isRecording && AudioRecorder.starts == starts && !voice.isActive, "disable during pending start \(mode)")
    if voice.isRecording { voice.abortHold() }
    start()
    check(AudioRecorder.starts > starts && voice.isRecording, "fresh start after re-enable \(mode)")
    voice.abortHold()
}

func postProcess(_ label: String, provider: VoicePostProcessProvider = .local, automatic: Bool = true,
                 forced: Bool = false, allowed: Bool = false, change: @escaping () -> Void) {
    resetEditor()
    settings.voicePostProcessProvider = provider
    settings.voicePostProcessBaseURL = "https://approved.invalid/v1"
    settings.voicePostProcessEnabled = automatic
    URLSession.lock.withLock { URLSession.hosts.removeAll() }
    asrLock.withLock { onASR = change }
    start(force: forced)
    voice.end()
    finished()
    let hosts = URLSession.lock.withLock { URLSession.hosts }
    check(hosts == (allowed ? ["approved.invalid"] : []) && TextReplacer.text == "testing", label)
}
postProcess("revoke while recognizing") { settings.voicePostProcessEnabled = false }
postProcess("revoke then re-enable") {
    settings.voicePostProcessEnabled = false
    settings.voicePostProcessEnabled = true
}
postProcess("replace endpoint") { settings.voicePostProcessBaseURL = "https://other.invalid/v1" }
postProcess("replace endpoint then restore") {
    settings.voicePostProcessBaseURL = "https://other.invalid/v1"
    settings.voicePostProcessBaseURL = "https://approved.invalid/v1"
}
postProcess("switch local inference to remote", provider: .builtIn) { settings.voicePostProcessProvider = .local }
postProcess("explicit shortcut also pins endpoint", automatic: false, forced: true) {
    settings.voicePostProcessBaseURL = "https://other.invalid/v1"
}
postProcess("explicit shortcut", automatic: false, forced: true, allowed: true) {}
postProcess("ordinary authorized processing", allowed: true) {}
postProcess("revoke during credential lookup") {
    PostProcessCredential.onRead = { settings.voicePostProcessEnabled = false }
}
PostProcessCredential.onRead = nil
settings.voicePostProcessEnabled = false
resetEditor()
start()
settings.voicePostProcessEnabled = true
URLSession.lock.withLock { URLSession.hosts.removeAll() }
voice.end(); finished()
check(URLSession.lock.withLock { URLSession.hosts.isEmpty }, "enable while recording applies only to future sessions")
settings.voicePostProcessEnabled = false

for auto in [false, true] {
    settings.voiceAutoEnter = auto
    resetEditor()
    TextReplacer.limit = 3
    start(); voice.end(); finished()
    check(TextReplacer.text == "tes" && insertions == 0 && AppBanner.recoveries == 1 && TextReplacer.returns == 0,
          "truncation offers recovery, auto-Enter \(auto)")
    check(WeeklyActivity.shared.counts.isEmpty, "no weekly words for a truncated insertion, auto-Enter \(auto)")
    resetEditor()
    start(); voice.end(); finished()
    check(TextReplacer.text == "testing" && insertions == 1 && AppBanner.recoveries == 0 &&
          TextReplacer.returns == (auto ? 1 : 0), "acknowledged insertion, auto-Enter \(auto)")
    check(WeeklyActivity.shared.counts == [1], "weekly words once after acknowledgement, auto-Enter \(auto)")
}
settings.voiceAutoEnter = false
resetEditor()
settings.voiceHistoryEnabled = true
settings.escSaveToHistory = true
start(); voice.cancel(); finished()
check(insertions == 0 && WeeklyActivity.shared.counts.isEmpty, "history-only cancellation adds no weekly words")
settings.escSaveToHistory = false
SecureInputPolicy.writable = false
start(); voice.end(); finished()
check(insertions == 0 && WeeklyActivity.shared.counts.isEmpty, "blocked insertion adds no weekly words")
SecureInputPolicy.writable = true
settings.voiceHistoryEnabled = false

func queueTwoPhrases() {
    AudioRecorder.next.samples[0] = 0.25
    start(); voice.end()
    AudioRecorder.next.samples[0] = 0.75
    start(); voice.end(); finished()
    AudioRecorder.next = .init()
}
resetEditor()
queueTwoPhrases()
check(insertions == 2 && TextReplacer.text == "firstsecond" && AppBanner.recoveries == 0,
      "two queued dictations share verified receipts")
check(WeeklyActivity.shared.counts == [1, 1], "one weekly increment per queued phrase")
resetEditor()
TextReplacer.limit = 3
queueTwoPhrases()
check(insertions == 0 && TextReplacer.text == "fir" && AppBanner.recoveries == 2 &&
      NSPasteboard.general.contents == "unchanged",
      "unconfirmed first write does not advance the next destination")
AppBanner.recover?()
check(NSPasteboard.general.contents == "first\nsecond", "explicit recovery returns both full phrases in order")
check(WeeklyActivity.shared.counts.isEmpty, "undelivered phrases and recovery do not count as dictation")

// A click on the nonactivating indicator invalidates focus in the tap before mouse-up.
private var timestamp: UInt64 = 1_000_000_000
func downEvent() -> CGEvent {
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown,
                       mouseCursorPosition: .zero, mouseButton: .left)!
    timestamp += 10_000_000
    down.timestamp = timestamp
    down.setIntegerValueField(.mouseEventNumber, value: 72)
    return down
}
func click(_ name: String, expected: String? = nil, matchingDown: Bool = true, text: String = "prefix",
           caret: Int? = nil, selection: Int = 0, readable: Bool = true, ranges: Bool = true, extra: () -> Void = {}) {
    resetEditor()
    TextReplacer.text = text
    TextReplacer.caret = caret
    TextReplacer.selectionLength = selection
    TextReplacer.readable = readable
    TextReplacer.providesRanges = ranges
    start()
    let down = downEvent()
    TextReplacer.Target.invalidateForMouseDown(down)
    let local = NSEvent(cgEvent: matchingDown ? down : downEvent())!
    let confirmation = TextReplacer.Target.claimIndicatorClick(local)
    precondition((confirmation != nil) == matchingDown && TextReplacer.Target.claimIndicatorClick(local) == nil, name)
    extra()
    let before = TextReplacer.text
    voice.endFromIndicator(session: VoiceIndicator.session!, click: confirmation)
    finished()
    check(expected != nil ? (insertions == 1 && TextReplacer.text == expected)
                          : (insertions == 0 && AppBanner.recoveries == 1 && TextReplacer.text == before), name)
}
click("indicator confirmation in original editor", expected: "prefixtesting")
click("unchanged empty field", expected: "testing", text: "")
click("replace original selection", expected: "prefix testing!", text: "prefix OLD!", caret: 7, selection: 3)
click("unchanged AXValue-only editor", expected: "pretestingfix", caret: 3, ranges: false)
click("selection at start replaced", text: "ABCD", caret: 0, selection: 4) { TextReplacer.text = "WXYZ" }
click("selection with stable prefix replaced", text: "prefix OLD", caret: 7, selection: 3) {
    TextReplacer.text = "prefix NEW"
}
click("empty field received draft", text: "", caret: 0) { TextReplacer.text = "DRAFT" }
click("changed text after caret", text: "prefix OLD", caret: 6) { TextReplacer.text = "prefix NEW" }
click("length changed beyond caret context", text: String(repeating: "x", count: 128), caret: 5) {
    TextReplacer.text += "DRAFT"
}
click("unreadable text at zero caret", text: "", caret: 0, readable: false)
click("lost AX access after capture", text: "", caret: 0) { TextReplacer.readable = false }
click("unmatched button event", matchingDown: false)
click("unrelated second click") { TextReplacer.Target.invalidateForMouseDown(downEvent()) }
click("edit since recording began") { TextReplacer.Target.noteUserEdit() }
click("frontmost application changed") { TextReplacer.Target.updateFrontPID(12347) }
click("caret moved") { TextReplacer.caret = 2 }
click("text changed without moving caret") { TextReplacer.text = "suffix" }
click("different editor") { TextReplacer.field = AXUIElementCreateApplication(12346) }

func deferredSnapshot(_ notification: String, button: Bool) -> Bool {
    resetEditor()
    let observed = TextReplacer.Target.EditorChanges(pid: 12345)
    let firstRead = DispatchSemaphore(value: 0)
    var initializing = true
    let target = TextReplacer.Target(readCaret: true, frontPID: 12345, frontmost: { 12345 },
                                     readSnapshot: { readCaret in
        if initializing {
            initializing = false
            observed.note(notification)
            firstRead.signal()
        }
        return TextReplacer.Target.snapshot(readCaret: readCaret, dictation: true)
    }, changes: observed, focusCheck: .dictation(observed.stamp()))
    precondition(firstRead.wait(timeout: .now() + 2) == .success)
    if !button { return target.validatedPID(requireCaret: true) != nil }
    let down = downEvent()
    TextReplacer.Target.invalidateForMouseDown(down)
    let stamp = TextReplacer.Target.claimIndicatorClick(NSEvent(cgEvent: down)!)!
    return target.revalidated(after: stamp, through: []) != nil
}
for button in [true, false] {
    check(!deferredSnapshot(kAXFocusedUIElementChangedNotification, button: button),
          "same PID focus changed before first snapshot, button \(button)")
    check(deferredSnapshot(kAXValueChangedNotification, button: button),
          "same field value notification before first snapshot, button \(button)")
}
for observedPID: pid_t? in [nil, 888] {
    TextReplacer.observation = observedPID.map { TextReplacer.Target.EditorChanges(pid: $0) }
    let name = observedPID == nil ? "missing observation" : "different observed PID"
    click("button blocks " + name)
    resetEditor()
    start(); voice.end(); finished()
    check(TextReplacer.text.isEmpty && AppBanner.recoveries == 1, "ordinary delivery blocks " + name)
}
TextReplacer.observation = TextReplacer.Target.EditorChanges.subscribe(pid: 12345) {
    $0 == kAXFocusedUIElementChangedNotification || $0 == kAXFocusedWindowChangedNotification
}
click("focus-only observation accepts unchanged field", expected: "prefixtesting")

resetEditor()
start()
voice.endFromIndicator(session: VoiceIndicator.session! - 1, click: nil)
check(voice.isRecording, "stale click cannot stop a new recording")
TextReplacer.Target.invalidateForMouseDown(downEvent())
voice.end(); finished()
check(insertions == 0 && AppBanner.recoveries == 1, "outside click still blocks ordinary delivery")

resetEditor()
start(); voice.end(); start()
waitFor("previous phrase") { insertions == 1 }
let confirmationDown = downEvent()
TextReplacer.Target.invalidateForMouseDown(confirmationDown)
voice.endFromIndicator(session: VoiceIndicator.session!,
                       click: TextReplacer.Target.claimIndicatorClick(NSEvent(cgEvent: confirmationDown)!))
finished()
check(TextReplacer.text == "testingtesting" && insertions == 2, "button preserves prior insertion receipt")

func withHeldRecognition(_ operation: () throws -> Void) rethrows {
    let gate = DispatchSemaphore(value: 0)
    asrLock.withLock { pendingASR = gate }
    defer {
        asrLock.withLock { pendingASR = nil }
        gate.signal()
        finished()
    }
    try operation()
}

func clickWithPendingPhrase(change: () -> Void = {}) {
    resetEditor()
    withHeldRecognition {
        AudioRecorder.next.samples[0] = 0.25
        start(); voice.end()
        change()
        AudioRecorder.next.samples[0] = 0.75
        start()
        let down = downEvent()
        TextReplacer.Target.invalidateForMouseDown(down)
        voice.endFromIndicator(session: VoiceIndicator.session!,
                               click: TextReplacer.Target.claimIndicatorClick(NSEvent(cgEvent: down)!))
    }
    AudioRecorder.next = .init()
}
clickWithPendingPhrase()
check(TextReplacer.text == "firstsecond" && insertions == 2 && AppBanner.recoveries == 0,
      "button before either insertion authorizes both original snapshots in order")
clickWithPendingPhrase { TextReplacer.text = "DRAFT" }
check(TextReplacer.text == "DRAFTsecond" && insertions == 1 && AppBanner.recoveries == 1,
      "button skips earlier stale text")
clickWithPendingPhrase { TextReplacer.Target.invalidateForMouseDown(downEvent()) }
check(TextReplacer.text == "second" && insertions == 1 && AppBanner.recoveries == 1,
      "button cannot bless earlier click")

try checkPersonalDictation(in: personalDictionary)

// Fast-forward the actual timer rather than waiting minutes or mocking the engine.
func timer() -> DispatchWorkItem? {
    Mirror(reflecting: voice).children.first { $0.label == "modelIdleRelease" }?.value as? DispatchWorkItem
}
drain()
voice.unloadForTermination()
let loading = DispatchSemaphore(value: 0)
let resume = DispatchSemaphore(value: 0)
asrLock.withLock {
    onLoad = {
        loading.signal()
        precondition(resume.wait(timeout: .now() + 3) == .success)
    }
}
start()
precondition(loading.wait(timeout: .now() + 3) == .success)
voice.abortHold()
resume.signal()
waitFor("idle timer after interrupted cold load") { timer() != nil }
check(timer()?.isCancelled == false, "cancel while model is still loading")
for exitKind in ["cancel", "abort", "silence", "short"] {
    voice.unloadForTermination()
    let previous = native_loads()
    start()
    waitFor("model loaded") { native_loads() > previous }
    drain()
    switch exitKind {
    case "cancel": voice.cancel()
    case "abort": voice.abortHold()
    case "silence": AudioRecorder.next = .init(hasSignal: false); voice.end()
    default: AudioRecorder.next = .init(samples: [0.5]); voice.end()
    }
    AudioRecorder.next = .init()
    drain()
    let work = timer()
    let before = native_frees()
    work?.perform()
    drain()
    check(work?.isCancelled == false && native_frees() == before + 1, "idle timer after \(exitKind)")
}
settings.voiceModelIdleMinutes = 0
voice.unloadForTermination()
start(); drain()
let before = native_frees()
voice.cancel(); drain()
check(timer() == nil && native_frees() == before, "zero timeout keeps model resident")
settings.voiceUnloadAfterDictation = true
start(); drain(); voice.abortHold(); drain()
check(timer() == nil && native_frees() == before + 1, "immediate release")
voice.unloadForTermination()
NotificationCenter.default.removeObserver(observer)
if failures > 0 { print("Voice session failures", failures); exit(1) }
print("Voice session checks passed.")
