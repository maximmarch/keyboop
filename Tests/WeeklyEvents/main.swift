import AppKit

private var failures = 0
func check(_ value: Bool, _ name: String) {
    print(value ? "PASS" : "FAIL", name)
    if !value { failures += 1 }
}
func waitFor(_ ready: () -> Bool) {
    let deadline = Date().addingTimeInterval(3)
    while !ready() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
    precondition(ready(), "fixture callback timed out")
}
let weekly = WeeklyActivity.shared
let undo = UndoLearner.shared
let original = "ghbdtn", converted = "привет"
var now = Date()
undo.nowProvider = { now }
func autoCorrect() { undo.noteConversion(original: original, converted: converted) }
func reverse() { undo.noteManualConvert(from: converted, to: original) }
autoCorrect()
reverse()
reverse()
check(weekly.events == [.reverted(1)], "one manual return of the original")
weekly.reset()
autoCorrect()
for value in ["приве", "при", "", "gh", "ghbd", original, original] { undo.observe(current: value) }
reverse()
check(weekly.events == [.reverted(1)], "one exact retyping, no second return")

func retypeAfterBoundary(tail: String, deleting characters: Int) {
    weekly.reset()
    undo.resetContext()
    let buffer = KeystrokeBuffer()
    let typo = "првиет"
    buffer.append(typo)
    buffer.boundary(tail)
    buffer.applyCompletedConversion(converted: converted)
    undo.noteConversion(original: typo, converted: converted)
    for _ in 0..<(tail.count + characters) {
        buffer.backspace()
        undo.observeBackspace(in: buffer)
    }
    for character in typo {
        buffer.append(String(character))
        undo.observe(current: buffer.currentWord)
    }
}
retypeAfterBoundary(tail: " ", deleting: converted.count)
check(weekly.events == [.reverted(1)], "delete the trailing space, erase the word and retype it")
retypeAfterBoundary(tail: " ", deleting: 0)
check(weekly.events.isEmpty, "deleting only the trailing space is not a reversion")
retypeAfterBoundary(tail: "  ", deleting: converted.count)
check(weekly.events == [.reverted(1)], "multiple separators before erasing the corrected word")
weekly.reset()
autoCorrect()
undo.observe(current: "")
undo.observe(current: "other")
autoCorrect()
now.addTimeInterval(5)
reverse()
autoCorrect()
undo.resetContext()
reverse()
UserDefaults.standard.set(false, forKey: "learnOnUndoEnabled")
autoCorrect()
UserDefaults.standard.set(true, forKey: "learnOnUndoEnabled")
reverse()
check(weekly.events.isEmpty, "unrelated, expired, lost focus and disabled learning")
undo._resetForTests()
var questions = 0
undo.onSuggestLearn = { _ in questions += 1 }
for _ in 0..<4 { autoCorrect(); reverse() }
check(questions == 1 && weekly.events == Array(repeating: .reverted(1), count: 4),
      "each actual return counts once, independently of the learning prompt")

weekly.reset()
undo._resetForTests()
undo.didApplyManualConversion(from: original, to: converted)
check(weekly.events == [.corrections(1)] && undo.isSessionProtected(converted),
      "ordinary manual conversion counts as a correction and protects the result")
weekly.reset()
autoCorrect()
undo.didApplyManualConversion(from: converted, to: original)
check(weekly.events == [.reverted(1)], "returning a layout change cannot create another correction")
weekly.reset()
undo.noteConversion(original: "tset", converted: "test")
undo.didApplyManualConversion(from: "test", to: "tset", restoringTextFix: true)
check(weekly.events == [.reverted(1)], "restoring a typo counts once with an active learning candidate")
weekly.reset()
UserDefaults.standard.set(false, forKey: "learnOnUndoEnabled")
undo.didApplyManualConversion(from: "Print", to: "pRINT", restoringTextFix: true)
check(weekly.events == [.reverted(1)] && undo._strikeCount("print") == 0,
      "explicit case restoration needs no extra learning")

let completion = WordCompletion()
check(completion.panelHasImmediateTransitions(), "inline suggestions hide without a window fade")
func accept(_ suffix: String, infill: Bool = false) {
    weekly.reset()
    TextReplacer.left = infill ? "Hello " : "Sched"
    TextReplacer.right = infill ? "world" : ""
    completion.stageVisible(suffix, infill: infill)
    var done = false
    precondition(completion.accept(.word, scope: nil, isEligible: { _ in true }) { _ in done = true })
    waitFor { done }
}
func key(delete: Bool = false, elapsed: TimeInterval = 0) {
    completion.beginKeyDown()
    completion.observeUsageKey(keyCode: delete ? 51 : 6, characters: delete ? "" : "z",
                               flags: delete ? [] : .maskCommand, at: ProcessInfo.processInfo.systemUptime + elapsed)
    completion.endKeyDown()
    var done = false
    completion.finishUsageRead { done = true }
    waitFor { done }
}
TextReplacer.truncate = true
accept("ule")
check(weekly.events.isEmpty, "unconfirmed completion")
TextReplacer.truncate = false
accept("ule")
check(weekly.events == [.saved(3)], "confirmed completion uses prediction savings")
let acceptedAt = weekly.dates.first ?? .distantPast
TextReplacer.left = "Schedu"
key(delete: true)
check(weekly.events == [.saved(3)], "partial deletion keeps savings")
TextReplacer.left = "Sched"
key(delete: true)
key()
check(weekly.events == [.saved(3), .undoSavings(3, acceptedAt: acceptedAt)], "complete deletion reverses only original savings")
accept("kind", infill: true)
let infillAt = weekly.dates.first ?? .distantPast
TextReplacer.left = "Hello "
key()
check(weekly.events == [.saved(4), .undoSavings(4, acceptedAt: infillAt)], "infill and exact undo use the same acceptance instant")
accept("ule")
TextReplacer.left = "Sched"
TextReplacer.field = AXUIElementCreateApplication(12346)
key()
check(weekly.events == [.saved(3)], "another editor cannot undo the original")
accept("ule")
TextReplacer.left = "Sched"
key(elapsed: 3)
check(weekly.events == [.saved(3)], "late undo is not attributed")
var loaded = false
PredictionUsageStore.shared.load { result in
    let legacy = try? result.get().first?.en
    check(legacy?.accepted == 4 && legacy?.undone == 2 && legacy?.saved == 6,
          "legacy per-build totals remain independent")
    loaded = true
}
waitFor { loaded }
let preferences = AppSettings.shared
for manualOnly in [true, false] {
    preferences.predictionManualOnly = manualOnly
    preferences.predictionPaused = !manualOnly
    for trigger: WordCompletion.Trigger in [.completion(useContext: false), .nextWord, .infill] {
        completion.invalidate()
        completion.schedule(trigger, useLocalModel: false, useInfill: false) { _ in true }
        check(!completion.lookupActive, "no automatic lookup while \(manualOnly ? "manual" : "paused") — \(trigger)")
        completion.invalidate()
    }
}
preferences.predictionPaused = false
preferences.predictionAppStyleEnabled = true
completion.configurePersonalLearning(true)
waitFor { PersonalPredictionStore.shared.session != nil }
completion.teach("presentation")
check(PersonalPredictionStore.shared.localSnapshot()?.learnedWords.isEmpty == true,
      "app-only observations never enter the shared or exportable history")
completion.configurePersonalLearning(false)

preferences.predictionManualOnly = true
preferences.predictionAppStyleEnabled = false
preferences.nextWordEnabled = true
preferences.predictionInfillEnabled = true
let sites = WebsiteContextProvider.shared
var labels: [String] = []
let previews = WordCompletion { labels.append($0); return true }
previews.seedLexicon()
func editor(_ left: String, right: String = "") {
    previews.invalidate()
    TextReplacer.left = left
    TextReplacer.right = right
    labels = []
}
func allowed(_ trigger: WordCompletion.Trigger) -> Bool {
    switch trigger {
    case .completion: return preferences.wordCompletionEnabled
    case .nextWord: return preferences.nextWordEnabled
    case .infill: return preferences.predictionInfillEnabled
    }
}
@discardableResult func ask(_ eligible: @escaping (WordCompletion.Trigger) -> Bool = allowed) -> Bool {
    previews.requestSuggestion(pid: TextReplacer.pid, bundleID: TextReplacer.bundle, useLocalModel: false, isEligible: eligible)
}
func settled() {
    waitFor { previews.resultSettled }
}
editor("pres")
check(ask(), "manual request is eligible")
check(previews.defersAutomaticProofreading, "pending prediction protects the editor while the model starts")
settled()
check(previews.defersAutomaticProofreading, "an offered prediction must survive the automatic spelling timer")
check(labels == ["entation  1/3"] && previews.currentSuffix == "entation" && TextReplacer.left == "pres",
      "explicit request displays ranked variants without inserting")
ask()
settled()
check(labels.last == "ident  2/3" && TextReplacer.left == "pres", "cycle changes only visible text")
ask()
settled()
check(labels.last == "sure  3/3", "third candidate")
ask()
settled()
check(labels.last == "entation  1/3", "circular order")
var confirmed = false
let consumed = previews.accept(.visiblePhrase, scope: nil, isEligible: allowed) { _ in confirmed = true }
if consumed { waitFor { confirmed } }
check(!previews.defersAutomaticProofreading, "settled acceptance releases the editor for automatic proofreading")
check(consumed && confirmed && TextReplacer.left == "presentation " && !previews.lookupActive,
      "acceptance omits numbering and manual mode does not start a following lookup")
editor("unused")
ask()
settled()
check(labels.isEmpty, "miss consumes only the explicit request")
previews.flushWorker()
loaded = false
PredictionUsageStore.shared.load { result in
    let usage = try? result.get().first?.en
    check(usage?.shown == 1 && usage?.requests == 2 && usage?.cycles == 3 && usage?.timed == 1,
          "one timed display, one command, one miss, three independent switches")
    loaded = true
}
waitFor { loaded }
editor("for the ")
ask()
settled()
ask()
settled()
check(labels == ["meeting  1/2", "project  2/2"], "next-word request uses both contexts")
editor("say hello ", right: "world")
ask()
settled()
check(labels.isEmpty, "gap pilot remains opt-in")
preferences.predictionGapPilotEnabled = true
ask()
settled()
check(labels == ["kind"], "manual gap uses the selected local algorithm")
editor("pres")
preferences.predictionPaused = true
check(!ask() && !previews.lookupActive, "pause refuses manual request")
preferences.predictionPaused = false
sites.allowed = false
check(!ask() && !previews.lookupActive, "unknown or private context cannot request")
sites.allowed = true
check(!ask { _ in false } && !previews.lookupActive, "all trigger permissions denied")
TextReplacer.secure = true
check(!ask() && !previews.lookupActive, "secure event input is never consumed")
TextReplacer.secure = false
TextReplacer.protectedField = true
ask()
settled()
check(labels.isEmpty, "secure role cannot display")
TextReplacer.protectedField = false
ask()
TextReplacer.Target.currentGeneration.focus += 1
settled()
check(labels.isEmpty, "focus changed before first asynchronous AX read")
ask()
settled()
sites.revision += 1
check(!previews.accept(.word, scope: nil, isEligible: allowed) { _ in } && TextReplacer.left == "pres",
      "even the same editor, text and PID cannot transfer a request across tabs")
editor("pres")
ask()
settled()
TextReplacer.field = AXUIElementCreateApplication(12347)
ask()
settled()
check(labels.count == 1 && !previews.hasSuggestion && TextReplacer.left == "pres", "stale field stops cycle")
editor("pres")
ask()
settled()
previews.invalidate()
check(!previews.canDismiss && !previews.hasSuggestion, "dismiss returns normal keyboard behavior")
editor("pres")
preferences.wordCompletionEnabled = false
ask()
settled()
check(labels.isEmpty, "manual key cannot activate a disabled trigger")
preferences.wordCompletionEnabled = true
editor("pres")
TextReplacer.Target.observedEditor = .init()
ask()
TextReplacer.Target.observerRevision += 1
check(!previews.canDismiss, "pending request cannot capture Escape from a new field")
settled()
check(labels.isEmpty, "AX programmatic focus change before first read blocks the manual request")
TextReplacer.Target.observedEditor = .init()
ask()
settled()
TextReplacer.Target.observerRevision += 1
check(!previews.canDismiss, "old preview cannot capture Escape from a new field")
TextReplacer.Target.observedEditor = nil
editor("pres")
ask()
ask()
settled()
check(labels == ["entation  1/3", "ident  2/3"], "rapid command pair shares one lookup")
ask()
confirmed = false
let quick = previews.accept(.word, scope: nil, isEligible: allowed) { _ in confirmed = true }
ask()
if quick { waitFor { confirmed } }
check(quick && confirmed && TextReplacer.left == "pressure ", "a later request cannot change the word committed by Tab")
editor("pres")
preferences.predictionManualOnly = false
previews.schedule(.completion(useContext: true), useLocalModel: false, useInfill: false, isEligible: allowed)
settled()
check(labels.isEmpty, "automatic threshold remains conservative even when a shortcut is set")
editor("for the ")
previews.schedule(.nextWord, useLocalModel: false, useInfill: false, isEligible: allowed)
settled()
ask()
settled()
check(labels == ["meeting", "project  2/2"], "switch from an automatic suggestion without restarting inference")
preferences.predictionManualOnly = true
preferences.predictionAdaptiveLength = true
editor("inv")
TextReplacer.bundle = "ru.keepcoder.Telegram"
ask()
settled()
check(labels == ["oices"], "short preview in chat")
editor("inv")
TextReplacer.bundle = "com.apple.TextEdit"
ask()
settled()
check(labels == ["oices due"], "phrase in editor")
editor("inv")
TextReplacer.bundle = "com.apple.Terminal"
check(!ask() && !previews.lookupActive, "no manual terminal lookup")
preferences.predictionAdaptiveLength = false
TextReplacer.bundle = "fixture"
preferences.predictionAppStyleEnabled = true
previews.configurePersonalLearning(true)
waitFor { PersonalPredictionStore.shared.session != nil }
previews.teach("presentation")
previews.teach("pressure", in: "chat")
previews.teach("sensitive")
editor("pres")
ask()
settled()
check(labels == ["entation"], "editor style takes priority")
editor("pres")
TextReplacer.bundle = "chat"
ask()
settled()
check(labels == ["sure"], "switching applications switches learned styles")
editor("sen")
TextReplacer.bundle = "fixture"
ask()
settled()
check(labels.isEmpty && PersonalPredictionStore.shared.localSnapshot()?.learnedWords == [],
      "reserved words are never learned in a style or exported")
previews.resetPersonalStyle()
editor("pres")
ask()
settled()
check(labels == ["entation  1/3"], "learning reset clears app-specific ranking")
previews.teach("pressure")
preferences.predictionAppStyleEnabled = false
previews.configurePersonalLearning(true)
preferences.predictionAppStyleEnabled = true
previews.configurePersonalLearning(true)
editor("pres")
ask()
settled()
check(labels == ["entation  1/3"], "switching app-specific consent off clears local style")
previews.configurePersonalLearning(false)
func totals(_ language: PredictionUsage.Language = .en) -> PredictionUsage.Counts {
    previews.flushWorker()
    var answer: PredictionUsage.Counts?
    PredictionUsageStore.shared.load { result in answer = try! result.get().first![language] }
    waitFor { answer != nil }
    return answer!
}
editor("pres")
ask()
settled()
let previous = totals()
ask()
previews.invalidate()
let escaped = totals()
check(escaped.netSaved == previous.netSaved - 1 && escaped.shown == previous.shown,
      "an interrupted switch still costs one command")
preferences.predictionManualOnly = false
preferences.predictionAppStyleEnabled = false
editor("pres")
previews.schedule(.completion(useContext: true), useLocalModel: true, useInfill: false, isEligible: allowed)
waitFor { PreviewProtocol.current != nil }
let firstStream = previews.liveRequest!
check(previews.requestSuggestion(pid: TextReplacer.pid, bundleID: TextReplacer.bundle,
                                 useLocalModel: true, isEligible: allowed)
      && !firstStream.isCancelled, "manual request adopts the live stream before its first token")
if !firstStream.isCancelled {
    PreviewProtocol.current!.send("prescription ")
    settled()
    check(labels == ["cription  1/3"], "numbering on a streaming preview")
    ask()
    settled()
    PreviewProtocol.current!.send("today", last: true)
    var done = false
    previews.finishUsageRead { done = true }
    waitFor { done }
    let afterStream = totals()
    check(labels == ["cription  1/3", "entation  2/3"] && !firstStream.isCancelled && PreviewProtocol.started == 1,
          "late streaming tokens neither overwrite the chosen variant nor start another request")
    check(afterStream.shown == escaped.shown + 1 && afterStream.netSaved == escaped.netSaved - 2,
          "stream command and switch are billed once each, with one display")
}
previews.invalidate()
preferences.predictionReplyContextEnabled = true
preferences.predictionReferencePreferences.replyContext = true
TextReplacer.bundle = "reply"
let russianBefore = totals(.ru)
editor("25 ")
ask()
settled()
let russianDate = totals(.ru)
check(labels == ["ноября"] && russianDate.shown == russianBefore.shown + 1
      && russianDate.netSaved == russianBefore.netSaved - 1, "numeric prompt charges the displayed RU suggestion")
let englishBefore = totals()
editor("Проект ")
ask()
settled()
let englishName = totals()
check(labels == ["Orion"] && englishName.shown == englishBefore.shown + 1
      && englishName.netSaved == englishBefore.netSaved - 1 && totals(.ru) == russianDate,
      "a mixed-language reply charges the same language as its display")

// The next word passes the ranker on its own. Its lower-confidence
// continuation should not withdraw that already visible first word.
preferences.predictionReplyContextEnabled = false
preferences.predictionReferencePreferences.replyContext = false
preferences.predictionManualOnly = false
preferences.predictiveLocalModelEnabled = true
preferences.modelID = "qwen3-0.6b-base"
TextReplacer.bundle = "fixture"
let hybrid = WordCompletion(renderPreview: { labels.append($0); return true }, policyProvider: {
    .localCurrent(environment: ["KEYBOOP_PREDICTION_POLICY_MODE": "hybrid-s2comp-s4next"])
})
hybrid.seedLexicon()
func beginRussianStream() -> PreviewProtocol {
    hybrid.invalidate()
    editor("Если у вас остались ")
    PreviewProtocol.current = nil
    hybrid.schedule(.nextWord, useLocalModel: true, useInfill: false, isEligible: allowed)
    waitFor { PreviewProtocol.current != nil }
    let stream = PreviewProtocol.current!
    stream.send(" вопросы", logprob: log(0.84))
    stream.send(" по", logprob: log(0.28))
    waitFor { hybrid.resultSettled }
    check(hybrid.currentSuffix == "вопросы", "the confident first word is visible")
    return stream
}
let protectedStream = beginRussianStream()
TextReplacer.secure = true
protectedStream.send("", last: true)
waitFor { !hybrid.lookupActive }
check(!hybrid.hasSuggestion, "a secure editor cannot keep a previously visible word")
TextReplacer.secure = false
let stream = beginRussianStream()
stream.send("", last: true)
RunLoop.main.run(until: Date().addingTimeInterval(0.2))
hybrid.flushWorker()
check(hybrid.currentSuffix == "вопросы", "rejecting a weak extension retains the visible first word")
var inserted = false
let handled = hybrid.accept(.word, scope: nil, isEligible: allowed) { _ in inserted = true }
if handled { waitFor { inserted } }
check(handled && TextReplacer.left == "Если у вас остались вопросы ", "Tab still accepts the verified word alone")
if failures > 0 { exit(1) }
