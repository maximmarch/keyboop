import Foundation
protocol PairListStore {}
func kbLog(_ message: String) {}

var checks = 0
func check(_ result: @autoclosure () throws -> Bool, _ label: String) rethrows {
    checks += 1
    if try !result() { print("FAIL \(label)"); exit(1) }
}
func fails(_ error: PersonalDictionary.Failure, _ block: () throws -> Void) {
    do { try block(); print("Expected \(error)"); exit(1) }
    catch let e as PersonalDictionary.Failure { check(e == error, "expected \(error), got \(e)") }
    catch { print("unexpected error \(error)"); exit(1) }
}

let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let path = dir.appendingPathComponent("terms/data.json")
let store = PersonalDictionary(file: path)
let empty = store.snapshot(for: "")
let time = PersonalTerm(heard: "тайм прогресс", spelling: "TimeProgress")
check(!empty.protects("time"), "new empty store")
try store.upsert(time)
let first = store.snapshot(for: "editor")
check(first.applyDictation("Тайм прогресс и кейбуп!", fallback: VoiceDictionary.shared.apply) == "TimeProgress и Keyboop!", "compose with existing dictionary")
check(first.applyDictation("ТАЙМ   прогресс, timeprogress.", fallback: { $0 }) == "TimeProgress, TimeProgress.", "spacing, case and boundary")
check(!first.hasDictationTerm(in: "тайм прогресса myTimeProgress my_timeprogress"), "whole words")
check(first.completion(for: "Tim") == "TimeProgress", "canonical term")
check(first.protects("timeprogress") && first.protects("TimePr", prefix: true) && !first.protects("TimePr"), "prefix only for live typing")
check(first.keepsCase("TimeProgress"), "preserve case")
check(first.allowsCorrection(from: "Я пишу TimeProgress", to: "Я пишу TimeProgress."), "punctuation OK")
check(!first.allowsCorrection(from: "Я пишу TimeProgress", to: "Я пишу Timeprogress"), "protect capitalization")
check(!first.allowsCorrection(from: "TimeProgress TimeProgress", to: "TimeProgress"), "no deletion")
check(store.reservesForLearning("тайм") && store.reservesForLearning("TimeProgress"), "reserve all components")
fails(.invalidTerm) { try store.upsert(PersonalTerm(spelling: "\t")) }
fails(.invalidTerm) { try store.upsert(PersonalTerm(spelling: "one\ntwo")) }
fails(.invalidTerm) { try store.upsert(PersonalTerm(spelling: String(repeating: "a", count: 129))) }
fails(.invalidTerm) { try store.upsert(PersonalTerm(spelling: "Disabled", dictation: false, suggestions: false, protection: false)) }
fails(.duplicate) { try store.upsert(PersonalTerm(spelling: " timeprogress ")) }
fails(.duplicate) { try store.upsert(PersonalTerm(heard: " Тайм  прогресс ", spelling: "Other")) }
fails(.duplicate) { try store.upsert(PersonalTerm(spelling: "тайм прогресс")) }
try store.upsert(PersonalTerm(heard: "тайм", spelling: "Time", suggestions: false))
try store.upsert(PersonalTerm(heard: "кейбуп", spelling: "AlwaysLocal", suggestions: false))
try store.upsert(PersonalTerm(heard: "AlwaysLocal", spelling: "NeverCascades", bundleID: "other"))
let more = store.snapshot(for: "")
check(more.applyDictation("тайм прогресс, кейбуп!", fallback: VoiceDictionary.shared.apply) == "TimeProgress, AlwaysLocal!", "longest, priority")
check(store.snapshot(for: "other").applyDictation("кейбуп", fallback: { $0 }) == "AlwaysLocal", "no cascading")
try store.upsert(PersonalTerm(heard: time.heard, spelling: "AppRule", bundleID: "editor"))
try store.upsert(PersonalTerm(heard: time.heard, spelling: "ProjectRule", project: "Work"))
let combined = PersonalTerm(heard: time.heard, spelling: "Combined", bundleID: "editor", project: "Work")
try store.upsert(combined)
func render(_ bid: String) -> String { store.snapshot(for: bid).applyDictation(time.heard, fallback: { $0 }) }
check(render("editor") == "AppRule" && render("else") == "TimeProgress", "app scope")
check(store.reservesForLearning("Combined"), "inactive scope also private")
try store.selectProject("Work")
check(render("editor") == "Combined" && render("else") == "ProjectRule", "scope precedence")
try store.remove(combined.id)
check(render("editor") == "ProjectRule", "project overrides app")
check(first.applyDictation(time.heard, fallback: { $0 }) == time.spelling, "immutable snapshot")
let restored = PersonalDictionary(file: path)
check(restored.activeProject == "Work" && restored.entries == store.entries, "restart")
var updated = time
updated.protection = false
updated.suggestions = false
try restored.upsert(updated)
try restored.selectProject("")
let voiceOnly = restored.snapshot(for: "")
check(voiceOnly.completion(for: "Tim") == nil && !voiceOnly.protects("TimeProgress") && voiceOnly.hasDictationTerm(in: time.heard), "voice only")
updated.dictation = false
updated.suggestions = true
try restored.upsert(updated)
let suggestOnly = restored.snapshot(for: "")
check(!suggestOnly.hasDictationTerm(in: updated.spelling) && suggestOnly.completion(for: "Tim") == time.spelling && !suggestOnly.protects("TimeProgress"), "completion only")
updated.suggestions = false
updated.protection = true
try restored.upsert(updated)
let protectOnly = restored.snapshot(for: "")
check(protectOnly.protects("TimeProgress") && protectOnly.completion(for: "Tim") == nil && !protectOnly.hasDictationTerm(in: updated.spelling), "protection only")
let rank = PersonalDictionary(file: dir.appendingPathComponent("rank.json"))
try rank.upsert(PersonalTerm(spelling: "TimApple"))
try rank.upsert(PersonalTerm(spelling: "TimeProgress", project: "Work"))
try rank.selectProject("Work")
check(rank.snapshot(for: "").completion(for: "Tim") == "TimeProgress", "project precedes alphabetical global continuation")
let stale = PersonalDictionary(file: path)
try restored.upsert(PersonalTerm(spelling: "WrittenLater"))
fails(.changed) { try stale.upsert(PersonalTerm(spelling: "StaleWrite")) }
check(PersonalDictionary(file: path).entries == restored.entries, "concurrent save preserved")
let bad = Data(#"{"version":99,"entries":[],"activeProject":""}"#.utf8)
try bad.write(to: path)
fails(.changed) { try restored.upsert(PersonalTerm(spelling: "NewFormatOverwritten")) }
let broken = PersonalDictionary(file: path)
fails(.unreadable) { try broken.upsert(time) }
try check(Data(contentsOf: path) == bad, "do not overwrite newer archive")
let failing = PersonalDictionary(file: dir.appendingPathComponent("blocked/data"))
try Data().write(to: dir.appendingPathComponent("blocked"))
fails(.write) { try failing.upsert(time) }
check(failing.entries.isEmpty && !failing.snapshot(for: "").protects(time.spelling), "disk failure leaves snapshot untouched")
check(!first.preservesDictationTerms(from: time.heard, to: "тайм процесс"), "preserve a spoken term before cleanup")
check(first.preservesDictationTerms(from: time.heard, to: "Это TimeProgress!"), "keep safe edits around the term")
check(PersonalCorrection("two\nlines") == nil && PersonalCorrection("    ") == nil, "no blank or multiline selection")
let target = PersonalCorrection(" тайм прогресс  ")!
check(target.heard == time.heard, "strip padding for rule")
var written: String?
check(!target.apply(time.spelling, permitted: { false }) { written = $0; return true } && written == nil, "recheck field access before change")
check(target.apply(time.spelling, permitted: { true }) { written = $0; return true } && written == " TimeProgress  ", "preserve source padding")
check(!target.apply(time.spelling, permitted: { true }) { _ in false }, "do not report rejected AX write as replaced")
print("Personal dictionary: \(checks) checks passed")
