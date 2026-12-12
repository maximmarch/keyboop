import Foundation

func checkPersonalTerms(in directory: URL) throws {
    let store = PersonalDictionary(file: directory.appendingPathComponent("terms.json"))
    let term = PersonalTerm(heard: "тайм прогресс", spelling: "TimeProgress", bundleID: "editor", project: "Work")
    try store.upsert(term)
    try store.upsert(PersonalTerm(spelling: "Project Atlas", dictation: false, protection: false))
    try store.upsert(PersonalTerm(spelling: "HiddenName", suggestions: false))
    let ordinary = WordCompletionIndex(words: ["tim", "time", "project"])
    let glossary = PredictionReferenceIndex(glossary: "Tim\nTimeProgressive\nProjector")
    func route(_ before: String, after: String = "", atStart: Bool = true,
               bundle: String = "editor", trigger: PredictionDecision.Trigger = .completion(useContext: false))
               -> PredictionDecision.Choice {
        let terms = store.snapshot(for: bundle)
        return PredictionDecision.resolve(before: before, after: after, startsAtFieldStart: atStart,
            trigger: trigger, index: ordinary, next: nil, references: glossary, useFieldReferences: true,
            dictionaryCompletion: terms.completion)
    }
    let completion = PredictionDecision.Choice.reference(prefix: "Tim", suffix: "eProgress", source: .personalDictionary)
    precondition(route("Tim") != completion)
    try store.selectProject("Work")
    precondition(route("Tim") == completion, "explicit term beats both a whole word and the old glossary")
    precondition(route("Timely Tim", after: "\n", trigger: .completion(useContext: true)) == completion)
    precondition(route("Tim", bundle: "other") != completion)
    precondition(route("Tim", after: " text") == .skip(.rightText))
    precondition(route("Tim", atStart: false) == .skip(.noMatch))
    for invalid in ["Ti", "web.test/Tim", "user@Tim", "let_value_Tim", "code `let Tim"] {
        precondition(route(invalid) == .skip(.noMatch), invalid)
    }
    precondition(route("TimeProgress") == .skip(.noMatch), "exact personal word suppresses longer completions")
    precondition(route("Hid") != .reference(prefix: "Hid", suffix: "denName", source: .personalDictionary))
    precondition(route("Pro") == .reference(prefix: "Pro", suffix: "ject Atlas", source: .personalDictionary))
    let accepted = PredictionPhrase.accept(.word, suffix: "ject Atlas", visible: "ject Atlas")
    precondition(accepted?.insertion == "ject " && accepted?.remainder == "Atlas")
    precondition(route("Tim", trigger: .nextWord) == .skip(.noMatch))
    precondition(route("Tim", trigger: .infill) == .skip(.noMatch))
    // A matching next-word overlay can remain visible while the user types.
    // Its ordinary tail loses priority as soon as three letters identify a term.
    let terms = store.snapshot(for: "editor")
    func continued(_ before: String) -> PredictionDecision.Choice? {
        PredictionDecision.completionStart(before: before, after: "", startsAtFieldStart: true,
                                           dictionaryCompletion: terms.completion)?.term
    }
    precondition(PredictionPhrase.remaining("Timeline", afterTyping: "Tim") == "eline")
    precondition(continued("Look Ti") == nil)
    precondition(continued("Look Tim") == completion)
    precondition(continued("Look TimeProgress") == .skip(.noMatch))
    precondition(continued("Look web.test/Tim") == nil)
    try store.selectProject("")
    precondition(route("Tim") != completion)

    // Keep every project's words, aliases and phrase components out of automatic
    // learning, including after switching away and in a queued observation's context.
    var history = PersonalPredictionHistory()
    for privateWord in ["timeprogress", "TimeProgress", "тайм", "прогресс", "HiddenName", "Project", "Atlas"] {
        let manual = PersonalPredictionObservation.manual(privateWord, in: privateWord + " ", startsAtFieldStart: true)!
        precondition(manual.excludingReservedWords(store.reservesForLearning) == nil)
    }
    let next = PersonalPredictionObservation.manual("Готово", in: "проект TimeProgress Готово ",
        startsAtFieldStart: true, confirmedContext: ["проект", "timeprogress"])!
    let safe = next.excludingReservedWords(store.reservesForLearning)!
    precondition(safe.context.isEmpty && safe.word == "Готово")
    history.record(safe)
    let ordinaryWord = PersonalPredictionObservation(word: "SampleName", context: ["готово"])!
    history.record(ordinaryWord.excludingReservedWords(store.reservesForLearning)!)
    history.record(ordinaryWord)
    let published = String(decoding: try JSONEncoder().encode(history), as: UTF8.self).lowercased()
    precondition(!published.contains("timeprogress") && published.contains("готово"))
    precondition(history.learnedWords == ["SampleName", "Готово"])
    print("PASS explicit terms, project and editor boundaries, private learning and learned spellings")
}
