import Foundation

var checked = 0
func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    checked += 1
    if !condition() { print("FAIL", message); exit(1) }
}

// Small invented tables separate lookup behaviour from the shipped corpus and evaluation fixtures.
let english = NextWordIndex(one: [:], two: ["please bring": "fresh", "bring fresh": "water"])
func predict(_ left: String, _ right: String, next: NextWordIndex = english,
             infill: [String: String] = [:], start: Bool = true, end: Bool = true) -> String? {
    guard let gap = PredictionPhrase.InfillContext(before: left, after: right, endsAtFieldEnd: end) else { return nil }
    return gap.dictionaryWord(in: infill)
        ?? GapPrediction.word(in: gap, next: next, infill: infill, startsAtFieldStart: start)
}

check(predict("Please bring ", "water.", infill: ["bring water": "cold"]) == "cold", "dictionary first")
check(predict("Please bring ", "water.") == "fresh", "missing two-sided English completion")
let russian = NextWordIndex(one: [:], two: ["пора купить": "свежий", "купить свежий": "хлеб"])
check(predict("Пора купить", " хлеб.", next: russian) == "свежий", "Russian completion with right space")
check(predict("Пора купить", "\u{a0}хлеб.", next: russian) == "свежий", "NBSP")
check(predict("Please bring ", "paper.") == nil, "wrong right anchor")
check(predict("Today bring ", "water.") == nil, "insufficient left evidence")
check(predict("Please bring ", "water.", start: false) == nil, "incomplete first word")
check(predict("Here please bring ", "water.", start: false) == "fresh", "whole words in clipped field")
check(predict("Please bring ", "water", end: false) == nil, "incomplete last word")
check(predict("Please bring ", "water now", end: false) == "fresh", "trim cut trailing word")
for right in ["water.org", "water/once", "water2", "water_", "water@home", ", water", "water?", "water!"] {
    check(predict("Please bring ", right) == (["water?", "water!"].contains(right) ? "fresh" : nil), "boundary \(right)")
}
for candidate in ["water", "bring", "fresh air", "свежий", "ice2", "a", String(repeating: "a", count: 33)] {
    let next = NextWordIndex(one: [:], two: ["please bring": candidate, "bring " + candidate: "water"])
    check(predict("Please bring ", "water", next: next) == nil, "invalid, duplicate or unhelpful word")
}
let mixed = NextWordIndex(one: [:], two: ["please bring": "fresh", "bring fresh": "воду"])
check(predict("Please bring ", "воду", next: mixed) == nil, "mixed scripts")
let tie = NextWordIndex(one: ["bring": "cold"], two: ["please bring": "fresh", "bring fresh": "water", "bring cold": "water"])
check(predict("Please bring ", "water", next: tie) == nil, "conflicting anchors")
let adjacent = NextWordIndex(one: ["bring": "water"], two: english.two)
check(predict("Please bring ", "water", next: adjacent) == nil, "adjacent words already fit")
let suffix = NextWordIndex(one: [:], two: ["please bring": "fresh", "fresh water": "today"])
check(predict("Please bring ", "water today", next: suffix) == "fresh", "matching second right word")
check(predict("Please bring ", "water later", next: suffix) == nil, "different second right word")
check(predict("Please bring ", "water today", next: suffix, infill: ["bring today": "water"]) == nil, "prefer no gap")
let shortOnly = NextWordIndex(one: ["bring": "fresh"], two: ["bring fresh": "water"])
check(predict("Please bring ", "water", next: shortOnly) == nil, "one left word and one right word are insufficient")
check(predict("Please bring ", "water today", next: shortOnly, infill: ["fresh today": "water"]) == nil,
      "a gap-table association is insufficient to infer a gap after only one left word")
let anchored = NextWordIndex(one: ["bring": "fresh"], two: ["fresh water": "today"])
check(predict("Please bring ", "water today", next: anchored) == "fresh", "two corroborating right words")
let contradictory = NextWordIndex(one: [:], two: ["please bring": "fresh", "bring fresh": "water", "fresh water": "today"])
check(predict("Please bring ", "water tomorrow", next: contradictory) == nil, "the candidate predicts a different suffix")
check(predict("Please bring ", "water. Tomorrow", next: contradictory) == "fresh", "do not cross a sentence")
check(predict("Please bring ", "water today", next: english, infill: ["please water": "bring"]) == nil,
      "the existing left context already explains the right context")
let genericSuffix = NextWordIndex(one: ["bring": "fresh", "water": "today"], two: anchored.two)
check(predict("Please bring ", "water today", next: genericSuffix) == nil,
      "a continuation already predicted by the right word is not evidence for a new word")
for negation in ["not", "не"] {
    let en = negation == "not"
    let before = en ? "We are" : "Мы были"
    let right = en ? "there" : "дома"
    let left = String(before.split(separator: " ").last!)
    let next = NextWordIndex(one: [:], two: [before.lowercased(): negation, left + " " + negation: right])
    check(predict(before, " " + right, next: next) == nil, "do not infer a negation")
}

// Exercise the production edit and confirmation path with a pilot result and a borrowed NBSP.
let before = "Пора купить"
let after = "\u{a0}хлеб."
let context = PredictionPhrase.InfillContext(before: before, after: after)!
let fill = predict(before, after, next: russian)!
let edit = context.edit(for: fill)!
check(edit.insertion == " свежий" && edit.borrowedSpace == "\u{a0}", "do not replace the right separator")
let updated = before + edit.insertion + edit.borrowedSpace
func verified(_ suffix: String) -> Bool {
    edit.verifies(before: before, after: after, position: before.utf16.count, newBefore: updated,
                  newAfter: suffix, newPosition: updated.utf16.count, advanced: true)
}
check(verified("хлеб."), "a confirmed insertion preserves the right side")
check(!verified("сок."), "a changed right side is stale")

// Ensure evaluation errors cannot masquerade as a gain by counting copies or feeding in labels.
let fixture = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("invalid.json")
func rejects(_ rows: [[String: String]]) throws -> Bool {
    try JSONEncoder().encode(rows).write(to: fixture)
    do {
        try GapEvaluation.report(traces: fixture, resources: URL(fileURLWithPath: "Sources/Keyboop/Resources"))
        return false
    } catch let error as CocoaError where error.code == .fileReadCorruptFile { return true }
}
let first = ["id": "one", "group": "en-test", "text": "Please bring |fresh", "rightText": "water"]
let repeated = ["id": "two", "group": "en-test", "text": "please  bring|cold", "rightText": " water"]
let hidden = first.merging(["expectation": "hide"]) { _, value in value }
let overlong = first.merging(["rightText": String(repeating: "x", count: 97)]) { _, value in value }
for invalid in [[first, repeated], [hidden], [overlong]] {
    let rejected = try rejects(invalid)
    check(rejected, "ambiguous duplicate, reference in negative case, or overlong trace")
}
print("Gap prediction passed \(checked) checks")
