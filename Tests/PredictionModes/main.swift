import Foundation
import CoreGraphics

private var failures = 0
func check(_ value: Bool, _ name: String) {
    print(value ? "PASS" : "FAIL", name)
    if !value { failures += 1 }
}

let words = ["presentation": 50, "president": 49, "pressure": 32, "presume": 22,
             "present": 15, "presents": 1, "presenting": 1,
             "проверка": 80, "проведение": 45, "провал": 33]
let index = WordCompletionIndex(words: Set(words.keys), frequencies: words)
let next = NextWordIndex(one: ["the": "project", "при": "этой", "new": "new", "english": "тест"],
                         two: ["for the": "meeting", "что при": "этом", "of the": "project"])
func candidates(_ text: String, after: String = "", dictionary: ((String) -> String?)? = nil) -> [String] {
    let trigger: PredictionDecision.Trigger = text.last?.isWhitespace == true ? .nextWord : .completion(useContext: true)
    let choice = PredictionDecision.resolve(before: text, after: after, startsAtFieldStart: true, trigger: trigger,
                                            index: index, next: next, dictionaryCompletion: dictionary)
    return PredictionAlternatives.suffixes(for: choice, before: text, startsAtFieldStart: true, index: index, next: next)
}
check(candidates("Pres") == ["entation", "ident", "sure"], "manual alternatives rank ambiguous prefixes")
check(candidates("ПРО") == ["ВЕРКА", "ВЕДЕНИЕ", "ВАЛ"], "RU alternatives keep uppercase")
check(candidates("for the ") == ["meeting", "project"] && candidates("что при ") == ["этом", "этой"],
      "both independent context predictions, in order")
check(candidates("of the ") == ["project"] && candidates("new ").isEmpty && candidates("english ").isEmpty,
      "deduplication, script mismatch, previous word exclusion")
check(candidates("present").isEmpty && candidates("pr").isEmpty && candidates("pRes").isEmpty,
      "no exact, short or mixed-case fallback")
check(candidates("file/pres").isEmpty && candidates("a@pres").isEmpty && candidates("foo `literal pres").isEmpty
      && candidates("pres", after: "s").isEmpty && candidates("a:123 ").isEmpty, "context filters also apply to alternatives")
check(candidates("pres") { _ in "PressRelease" } == ["sRelease"]
      && candidates("pres") { _ in "Pres" }.isEmpty, "private terms have priority over all candidates")
check(PredictionAlternatives.suffixes(for: .skip(.spellcheck), before: "pres",
                                      startsAtFieldStart: true, index: index, next: next).isEmpty,
      "spellchecker veto is final")
let phrase = "a long sentence in an editor"
func limited(_ bundleID: String, enabled: Bool = true) -> String? {
    PredictionLength(bundleID: bundleID, adaptive: enabled).limit(phrase)
}
check(limited("com.apple.Terminal") == nil && limited("com.mitchellh.ghostty") == nil
      && limited("dev.warp.Warp-Stable") == nil, "adaptive mode suppresses terminal suggestions")
check(limited("com.apple.MobileSMS") == "a" && limited("ru.keepcoder.Telegram") == "a"
      && limited("com.apple.TextEdit") == phrase && limited("com.example.editor") == phrase, "chat and editor length")
check(limited("com.apple.Terminal", enabled: false) == phrase
      && limited("ru.keepcoder.Telegram", enabled: false) == phrase, "original lengths by default")
var style = PredictionStyle()
func teach(_ word: String, in app: String, session: UInt64 = 1) {
    for _ in 1...3 { style.record(PersonalPredictionObservation(word: word, context: ["send"])!, in: app, session: session) }
}
teach("presentation", in: "editor")
teach("pressure", in: "chat")
check(style.snapshot(in: "editor", session: 1)?.completion(for: "pres", after: []) == "entation"
      && style.snapshot(in: "chat", session: 1)?.nextWord(after: ["send"]) == "pressure"
      && style.snapshot(in: "other", session: 1) == nil, "app style is separate for each application")
check(style.snapshot(in: "chat", session: nil) == nil && style.snapshot(in: "chat", session: 2) == nil,
      "no style for disabled or reset personal learning")
style.reset()
check(style.snapshot(in: "editor", session: 1) == nil, "no app style after explicit reset")
teach("prior", in: "old")
for n in 1...20 { teach("latest", in: "app-\(n)") }
check(style.snapshot(in: "old", session: 1) == nil
      && style.snapshot(in: "app-20", session: 1) != nil, "bounded app count with least recently trained eviction")
func key(_ code: Int64, flags: CGEventFlags, request: CGEventFlags, visible: Bool = false,
         matches: Bool = true) -> PredictionShortcut? {
    PredictionShortcut.resolve(keyCode: code, flags: flags, canDismiss: visible,
                               matchesRequest: matches, requestModifiers: request.rawValue)
}
check(key(48, flags: [], request: []) == nil && key(48, flags: .maskShift, request: .maskShift) == nil
      && key(18, flags: .maskShift, request: .maskShift) == nil, "bare and shift-only requests never intercept text or Tab")
check(key(18, flags: .maskAlternate, request: .maskAlternate) == .request
      && key(18, flags: [.maskControl, .maskShift], request: [.maskControl, .maskShift]) == .request
      && key(18, flags: [.maskCommand, .maskShift], request: .maskCommand) == nil
      && key(18, flags: .maskCommand, request: .maskCommand, matches: false) == nil,
      "exact key and modifier match")
check(key(53, flags: [], request: [], visible: true) == .dismiss && key(53, flags: [], request: []) == nil
      && key(53, flags: .maskAlternate, request: [], visible: true) == nil,
      "Escape only dismisses a live preview, without modifiers")
runPolicyTests(check: check)
if failures > 0 { exit(1) }
