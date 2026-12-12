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
if failures > 0 { exit(1) }
