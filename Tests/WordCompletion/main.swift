import Foundation

precondition(WordCompletionRequest.acceptsFocus(owner: 1, foreground: 1, isBrowser: false) { fatalError() })
precondition(WordCompletionRequest.acceptsFocus(owner: 2, foreground: 1, isBrowser: true) { true })
precondition(!WordCompletionRequest.acceptsFocus(owner: 2, foreground: 1, isBrowser: true) { false })
precondition(!WordCompletionRequest.acceptsFocus(owner: 2, foreground: 1, isBrowser: false) { fatalError() })

let index = WordCompletionIndex(words: [
    "пожалуйста", "подтверждение", "schedule", "school", "отчётность", "отчет", "своими", "свойство"
])

let suffixCases: [(prefix: String, expected: String?)] = [
    ("пожалу", "йста"), ("Пожалу", "йста"), ("ПОЖАЛУ", "ЙСТА"), ("ПоЖалу", nil),
    ("подтвержд", "ение"), ("sched", "ule"), ("SCH", nil), ("schedu", nil), ("пoжалу", nil),
    ("по", nil), ("пожалуйста", nil), ("отчет", nil), ("отче\u{0308}т", "ность"),
    ("свой", "ство"), ("свои", nil)
]

let prefixCases: [(before: String, after: String, atStart: Bool, expected: String?)] = [
    ("пожалу", "", true, "пожалу"), ("скажи «пожалу", "», потом", false, "пожалу"),
    ("example.com/пожалу", "", true, nil), ("user@пожалу", "", true, nil),
    ("пожалу", ".com", true, nil), ("пожалу", ",", true, "пожалу"),
    ("подтве", "рждение", true, nil), ("value_pojalu", "", true, nil),
    ("some/fi", "", true, nil), ("пожалу", "", false, nil), ("пoжалу", "", true, nil)
]

for test in suffixCases {
    let actual = index.suffix(for: test.prefix)
    precondition(actual == test.expected, "suffix(for: \(test.prefix)) returned \(String(describing: actual))")
}
for test in prefixCases {
    let actual = WordCompletionIndex.prefix(before: test.before, after: test.after, startsAtFieldStart: test.atStart)
    precondition(actual == test.expected, "Unexpected prefix at \(test.before)|\(test.after)")
}
precondition(WordCompletionIndex(words: ["отправить", "отправляю"]).suffix(for: "отправ") == nil)
precondition(WordCompletionIndex(words: ["пожалу", "пожалуйста"]).suffix(for: "пожалу") == nil)

// Two frequency lists favour different forms in different domains. An independent
// ranking can confirm a close call only when it also covers at least one competitor.
let closeForms = ["северный": 100, "северная": 90, "северное": 70]
let clearForms = ["северный": 100, "северная": 55, "северное": 10]
func formsIndex(_ primary: [String: Int], reference: [String: Int]) -> WordCompletionIndex {
    WordCompletionIndex(words: Set(primary.keys), languageWeights: [.ru: .init(counts: primary, corroborating: reference)])
}
let agreement = formsIndex(closeForms, reference: clearForms)
let sparse = formsIndex(closeForms, reference: ["северный": 100])
let disagreement = formsIndex(clearForms, reference: ["северный": 10, "северная": 100])
let shortRivals = formsIndex(["света": 80, "светлый": 10], reference: ["света": 10, "светлый": 80])
let corpusChecks: [(index: WordCompletionIndex, prefix: String, preferred: String?, expected: String?)] = [
    (agreement, "СЕВЕ", nil, "РНЫЙ"), (sparse, "севе", nil, nil),
    (disagreement, "севе", nil, nil), (disagreement, "севе", "северное", "рное"),
    (shortRivals, "све", nil, nil)
]
for check in corpusChecks {
    precondition(check.index.suffix(for: check.prefix, preferredWord: check.preferred) == check.expected)
}

let mixedPrompt = "В README записано севе"
precondition(PredictionDecision.resolve(before: mixedPrompt, after: "", startsAtFieldStart: true,
                                         trigger: .completion(useContext: true), index: disagreement, next: nil) ==
             .model(before: mixedPrompt, prefix: "севе", contextWord: "севе"))

let layoutData = LayoutData.shared
precondition(layoutData.isLoaded, "Set KEYBOOP_DATA_DIR to Sources/Keyboop/Resources")
let bundled = WordCompletionIndex(words: layoutData.wordsRu.union(layoutData.wordsEn))
precondition(bundled.suffix(for: "пожалу") == "йста")
precondition(bundled.suffix(for: "подтвержд") == nil)
precondition(bundled.suffix(for: "reluctan") == "tly")

let tableURL = URL(fileURLWithPath: "Sources/Keyboop/Resources/next_words.json")
let next = try JSONDecoder().decode(NextWordIndex.self, from: Data(contentsOf: tableURL))
let fixture = NextWordIndex(one: ["заранее": "спасибо"], two: [
    "за обратную": "связь", "отправлю на": "согласование", "let me": "know", "на всякий": "случай"
])
let nextCases: [(before: String, atStart: Bool, expected: String?)] = [
    ("Спасибо за обратную ", true, "связь"), ("ОТПРАВЛЮ НА ", true, "согласование"),
    ("Let me ", true, "know"), ("заранее ", true, "спасибо"), ("заранее ", false, nil),
    ("на всякий ", false, nil), (" на всякий ", false, "случай"),
    ("за\nобратную ", true, nil), ("за обратную, ", true, nil),
    ("за обратную  ", true, nil), ("за обратную", true, nil), ("неизвестное сочетание ", true, nil),
    ("на всякий\t", true, nil), ("какое-то слово ", true, nil), ("https://example.com ", true, nil)
]
for test in nextCases {
    let actual = fixture.predict(before: test.before, startsAtFieldStart: test.atStart)
    precondition(actual == test.expected, "Unexpected continuation for \(test.before): \(String(describing: actual))")
}
let custom = NextWordIndex(one: ["обратную": "реакцию", "тест": "test"], two: ["за обратную": "связь"])
precondition(custom.predict(before: "за обратную ", startsAtFieldStart: true) == "связь")
precondition(custom.predict(before: "и обратную ", startsAtFieldStart: true) == "реакцию")
precondition(custom.predict(before: "тест ", startsAtFieldStart: true) == nil)
precondition(next.predict(before: "Спасибо за обратную ", startsAtFieldStart: true, expectedLastWord: "ратную") == nil)
let preferred = next.predict(before: "отправлю на ", startsAtFieldStart: true)
precondition(bundled.suffix(for: "согласова", preferredWord: preferred) == "ние")
precondition(bundled.suffix(for: "согласова", preferredWord: "schedule") == nil)

let countsURL = tableURL.deletingLastPathComponent().appendingPathComponent("word_frequencies.json")
let counts = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: countsURL))
let ranked = WordCompletionIndex(words: layoutData.wordsRu.union(layoutData.wordsEn), frequencies: counts)
let rankedCases = [("спас", "ибо"), ("прив", "ет"), ("докум", "енты"), ("sched", "ule"),
                   ("СООБЩ", "ЕНИЕ"), ("пожалу", "йста")]
for (prefix, suffix) in rankedCases {
    precondition(ranked.suffix(for: prefix) == suffix, "Unexpected ranked completion for \(prefix)")
}
let corpusCases = [("Потому ", "что"), ("До сих ", "пор"), ("что делать ", "дальше"),
                   ("Как можно ", "скорее"), ("as soon ", "as"), ("in order ", "to"),
                   ("Спасибо за обратную ", "связь"), ("Let me ", "know")]
for (context, word) in corpusCases {
    let last = String(context.dropLast().split(separator: " ").last!).lowercased()
    precondition(next.predict(before: context, startsAtFieldStart: true, expectedLastWord: last) == word)
}
precondition(custom.predict(before: "за\nобратную ", startsAtFieldStart: true) == "реакцию")

func route(_ before: String, after: String = "", startsAtFieldStart: Bool = true,
           trigger: PredictionDecision.Trigger) -> PredictionDecision.Choice {
    PredictionDecision.resolve(before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                               trigger: trigger, index: ranked, next: next)
}
precondition(route("до сих ", trigger: .nextWord) == .dictionary(prefix: "", suffix: "пор"))
precondition(route("Прикрепляю изобра", trigger: .completion(useContext: false)) ==
             .dictionary(prefix: "изобра", suffix: "жение"))
precondition(route("Я согласова", after: " документ", trigger: .completion(useContext: true)) == .skip(.rightText))
precondition(route("example.test/sched", trigger: .completion(useContext: true)) == .skip(.noMatch))
precondition(route("abc", startsAtFieldStart: false, trigger: .completion(useContext: true)) == .skip(.noMatch))
precondition(route("Сегодня встреча в ", trigger: .nextWord) ==
             .model(before: "Сегодня встреча в ", prefix: "", contextWord: "в"))
precondition(route("До сих\u{00A0}", trigger: .nextWord) == .dictionary(prefix: "", suffix: "пор"))

func referenceRoute(_ before: String, after: String = "", glossary: String = "", useField: Bool = true,
                    startsAtFieldStart: Bool = true, endsAtFieldEnd: Bool = true) -> PredictionDecision.Choice {
    PredictionDecision.resolve(before: before, after: after, startsAtFieldStart: startsAtFieldStart,
                               endsAtFieldEnd: endsAtFieldEnd, trigger: .completion(useContext: false),
                               index: ranked, next: next, references: PredictionReferenceIndex(glossary: glossary),
                               useFieldReferences: useField)
}
let fieldCases: [(before: String, result: PredictionDecision.Choice)] = [
    ("Макет для Северстали готов. Севе", .reference(prefix: "Севе", suffix: "рстали", source: .field)),
    ("«Северстали», Северстали. Севе", .reference(prefix: "Севе", suffix: "рстали", source: .field)),
    ("Северстали Северодвинск Севе", route("Северстали Северодвинск Севе", trigger: .completion(useContext: false))),
    ("Кварцолит и кварц. кварц", .skip(.noMatch)),
    ("Кварцолит есть. кварц", .skip(.noMatch)),
    ("Северстали. СЕВЕ", .reference(prefix: "СЕВЕ", suffix: "РСТАЛИ", source: .field)),
    ("Жёлтокрылый и желтоклювый. жёлток", .reference(prefix: "жёлток", suffix: "рылый", source: .field)),
    ("Северстали. example.org/Севе", .skip(.noMatch)),
    ("Северстали. foo_Севе", .skip(.noMatch)),
    ("Северстали и `let Севе", .skip(.noMatch)),
    ("https://example.org/Северстали Севе", route("https://example.org/Северстали Севе", trigger: .completion(useContext: false))),
    ("`let Северстали = 1` Севе", route("`let Северстали = 1` Севе", trigger: .completion(useContext: false))),
    ("Севе", route("Севе", trigger: .completion(useContext: false)))
]
for (before, result) in fieldCases {
    precondition(referenceRoute(before) == result, "Unexpected field completion for \(before)")
}
precondition(referenceRoute("Северстали. Севе", useField: false) == route("Северстали. Севе", trigger: .completion(useContext: false)))
precondition(referenceRoute("Северстали. Севе", startsAtFieldStart: false) ==
             route("Северстали. Севе", startsAtFieldStart: false, trigger: .completion(useContext: false)))
precondition(referenceRoute(" Северстали. Севе", startsAtFieldStart: false) ==
             .reference(prefix: "Севе", suffix: "рстали", source: .field))
precondition(referenceRoute("Севе", after: "\nСеверстали", endsAtFieldEnd: true) ==
             .reference(prefix: "Севе", suffix: "рстали", source: .field))
precondition(referenceRoute("Севе", after: "\nСеверстали", endsAtFieldEnd: false) ==
             route("Севе", after: "\nСеверстали", trigger: .completion(useContext: false)))
precondition(referenceRoute("Севе", after: " текст", glossary: "Северстали") == .skip(.rightText))
precondition(referenceRoute("Северстали. Севе", glossary: "Северодвинск\nСеверодвинск\n") ==
             .reference(prefix: "Севе", suffix: "родвинск", source: .glossary))
precondition(referenceRoute("Севе", glossary: "Северодвинск\nСеверстали") ==
             route("Севе", trigger: .completion(useContext: false)))
precondition(referenceRoute("Северстали. Севе", glossary: "Северодвинск\nСеверстали") ==
             .reference(prefix: "Севе", suffix: "рстали", source: .field))
precondition(referenceRoute("ZetaEng", glossary: " ZetaEngineCore \nalpha beta\n", useField: false) ==
             .reference(prefix: "ZetaEng", suffix: "ineCore", source: .glossary))
precondition(referenceRoute("ZETAENG", glossary: "ZetaEngineCore") ==
             .reference(prefix: "ZETAENG", suffix: "INECORE", source: .glossary))
precondition(referenceRoute("ZetAeng", glossary: "ZetaEngineCore") ==
             route("ZetAeng", trigger: .completion(useContext: false)))
precondition(referenceRoute("альфабе", glossary: "альфабета\nальфабетика") ==
             route("альфабе", trigger: .completion(useContext: false)))
precondition(referenceRoute("ZetaEng", glossary: "ZetaEngineCore Extra\nZetaEngine_v2\n", useField: false) ==
             route("ZetaEng", trigger: .completion(useContext: false)))
precondition(PredictionDecision.resolve(before: "До сих ", after: "", startsAtFieldStart: true,
                                        trigger: .nextWord, index: ranked, next: next,
                                        references: PredictionReferenceIndex(glossary: "документ"),
                                        useFieldReferences: true) == .dictionary(prefix: "", suffix: "пор"))

var personal = PersonalPredictionHistory()
for _ in 0..<3 {
    personal.record(PersonalPredictionObservation(word: "ZetaEngineCore", context: ["завтра", "пришлю"])!)
}
precondition(PredictionDecision.resolve(before: "ZetaEng", after: "", startsAtFieldStart: true,
                                        trigger: .completion(useContext: false), index: ranked, next: next,
                                        personal: personal) == .personal(prefix: "ZetaEng", suffix: "ineCore"))
precondition(PredictionDecision.resolve(before: "Завтра пришлю ", after: "", startsAtFieldStart: true,
                                        trigger: .nextWord, index: ranked, next: next,
                                        personal: personal) == .personal(prefix: "", suffix: "ZetaEngineCore"))
precondition(PredictionDecision.resolve(before: "Завтра пришлю  ", after: "", startsAtFieldStart: true,
                                        trigger: .nextWord, index: ranked, next: next,
                                        personal: personal) == route("Завтра пришлю  ", trigger: .nextWord))
precondition(PredictionDecision.resolve(before: "ZetaEng", after: "", startsAtFieldStart: true,
                                        trigger: .completion(useContext: false), index: ranked, next: next,
                                        references: PredictionReferenceIndex(glossary: "ZetaEngineering"),
                                        personal: personal) == .reference(prefix: "ZetaEng", suffix: "ineering", source: .glossary))

// A single-language resource changes completion only for that language.
let dictionaryFixture = FileManager.default.temporaryDirectory.appendingPathComponent("keyboop-vocabulary-\(UUID())")
try FileManager.default.createDirectory(at: dictionaryFixture, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dictionaryFixture) }
try checkPersonalTerms(in: dictionaryFixture)
try checkWeightedDictionaries(in: dictionaryFixture)
func writeVocabulary(_ json: String, named filename: String) throws {
    try Data(json.utf8).write(to: dictionaryFixture.appendingPathComponent(filename))
}
let vocabularyFixture: Set<String> = ["образ", "образец", "sample", "sampler", "sampling"]
try writeVocabulary(#"{"образ":800,"образец":100,"sampler":90,"sampling":150}"#, named: "word_frequencies.json")
try writeVocabulary(#"{"language":"ru","words":["образование"],"frequencies":{"образ":40,"образование":1000}}"#,
                    named: "completion_dictionary_ru.json")
try writeVocabulary(#"{"language":"ru","words":["сквозняк"]}"#, named: "completion_dictionary_en.json")
let expanded = try CompletionVocabulary.index(words: vocabularyFixture, resources: dictionaryFixture)
let legacy = try CompletionVocabulary.index(words: vocabularyFixture, resources: dictionaryFixture, useBundledCandidates: false)
precondition(expanded.suffix(for: "образ") == "ование" && legacy.suffix(for: "образ") == nil)
precondition(expanded.suffix(for: "sampl") == legacy.suffix(for: "sampl"))
precondition(expanded.contains("образование") && !legacy.contains("образование") && !expanded.contains("сквозняк"))
try writeVocabulary(#"{"language":"ru","words":["образование"],"ranks":{"образование":10,"образец":20}}"#,
                    named: "ranks.json")
let rankCandidate = try CompletionVocabulary.index(words: vocabularyFixture, resources: dictionaryFixture,
                                                    candidate: dictionaryFixture.appendingPathComponent("ranks.json"))
precondition(rankCandidate.suffix(for: "обра") == "зование")
precondition(rankCandidate.suffix(for: "образ") == nil) // An unranked complete word is protected.
precondition(rankCandidate.suffix(for: "sampl") == legacy.suffix(for: "sampl"))

let baselineConfidence = PredictiveLocalModel.Confidence.forModel(nil)
let qwen3Confidence = PredictiveLocalModel.Confidence.forModel("qwen3-0.6b-base")
precondition(baselineConfidence.accepts(log(0.12), completing: true, firstWord: true))
precondition(!qwen3Confidence.accepts(log(0.12), completing: true, firstWord: true))
precondition(qwen3Confidence.accepts(log(0.16), completing: false, firstWord: true))
precondition(!qwen3Confidence.accepts(log(0.20), completing: false, firstWord: false))
precondition(PredictiveLocalModel.Confidence.forModel("qwen3.5-0.8b-base").completion == baselineConfidence.completion)

let competingIndex = WordCompletionIndex(words: ["zetaengine"], frequencies: ["zetaengine": 100])
func chooseCompletion(before: String, references: String, history: PersonalPredictionHistory?) -> PredictionDecision.Choice {
    PredictionDecision.resolve(before: before, after: "", startsAtFieldStart: true,
                               trigger: .completion(useContext: false), index: competingIndex, next: nil,
                               references: PredictionReferenceIndex(glossary: references), useFieldReferences: true,
                               personal: history)
}
precondition(chooseCompletion(before: "ZetaEngineering. ZetaEng", references: "", history: personal) ==
             .reference(prefix: "ZetaEng", suffix: "ineering", source: .field))
precondition(chooseCompletion(before: "ZetaEng", references: "", history: personal) ==
             .personal(prefix: "ZetaEng", suffix: "ineCore"))
precondition(chooseCompletion(before: "zetaeng", references: "", history: nil) ==
             .dictionary(prefix: "zetaeng", suffix: "ine"))

// Fast typing keeps only the untyped suffix, including a word boundary.
precondition(PredictionDecision.Trigger.nextWord.automaticDelayMS < PredictionDecision.debounceMS)
precondition(PredictionDecision.Trigger.completion(useContext: true).automaticDelayMS == PredictionDecision.debounceMS)
precondition(PredictionDecision.Trigger.infill.automaticDelayMS == PredictionDecision.debounceMS)
precondition(PredictionDecision.shouldPrepareIndexes(completion: true, next: false, paused: false, manual: false))
precondition(PredictionDecision.shouldPrepareIndexes(completion: false, next: true, paused: false, manual: false))
precondition(!PredictionDecision.shouldPrepareIndexes(completion: false, next: false, paused: false, manual: false))
precondition(!PredictionDecision.shouldPrepareIndexes(completion: true, next: true, paused: true, manual: false))
precondition(!PredictionDecision.shouldPrepareIndexes(completion: true, next: true, paused: false, manual: true))
let letterTrigger = PredictionDecision.Trigger.completion(useContext: true)
precondition(letterTrigger.settlingDelayMS(suffix: "й", manual: false) >= 75, "one-letter automatic ghost should wait for a pause")
precondition(letterTrigger.settlingDelayMS(suffix: "ет", manual: false) == 0)
precondition(letterTrigger.settlingDelayMS(suffix: "й", manual: true) == 0)
precondition(PredictionDecision.Trigger.nextWord.settlingDelayMS(suffix: "я", manual: false) == 0)
precondition(PredictionDecision.Trigger.infill.settlingDelayMS(suffix: "я", manual: false) == 0)
do {
    let request = WordCompletionRequest()
    var count = 0
    let result: Int? = request.readForWatch { report in
        count += 1
        if count == 1 { report("prediction.caret"); return nil }
        return 42
    }
    precondition(result == 42 && count == 2, "a transient caret read must not drop a live suggestion")
    count = 0
    let missing: Int? = request.readForWatch { _ in count += 1; return nil }
    precondition(missing == nil && count == 1, "no retry on loss of focus, secure input or selection")
    count = 0
    let invalid: Int? = request.readForWatch { report in count += 1; report("prediction.field"); return nil }
    precondition(invalid == nil && count == 2, "bounded retry")
    count = 0
    let cancelled: Int? = request.readForWatch { report in
        count += 1
        report("prediction.caret")
        request.cancel()
        return nil
    }
    precondition(cancelled == nil && count == 1)
}
let pendingCompletion = WordCompletionRequest()
precondition(!pendingCompletion.appendWithinWord(" "), "a boundary must also restart a debouncing lookup")
pendingCompletion.markComputeStarted()
precondition(!pendingCompletion.appendWithinWord(" "), "a word boundary must supersede stale in-flight work")
precondition(pendingCompletion.typedAhead.isEmpty)
precondition(pendingCompletion.appendWithinWord("т"), "within-word bursts stay coalesced")
let evidenceProfile = PredictiveLocalModel.ConfidenceProfileResolver.resolve(
    modelID: "qwen3-0.6b-base", policyKind: .unifiedRanker, task: .nextWord, language: .ru)
precondition(evidenceProfile.candidateConfidence.accepts(log(0.081), completing: false, firstWord: true),
             "allow weak first word into the guarded ranker")
precondition(!evidenceProfile.candidateConfidence.accepts(log(0.03), completing: false, firstWord: true))
precondition(!evidenceProfile.candidateConfidence.accepts(log(0.081), completing: false, firstWord: false))
precondition(!evidenceProfile.confidence.accepts(log(0.081), completing: false, firstWord: true))

let burst = WordCompletionRequest()
for character in "жу в" { precondition(burst.appendTyped(String(character))) }
precondition(burst.typedAhead == "жу в")
precondition(PredictionPhrase.remaining("жу вечером", afterTyping: burst.typedAhead) == "ечером")
precondition(PredictionPhrase.remaining("жу вечером", afterTyping: "жу у") == nil)
precondition(PredictionPhrase.remaining("жу вечером", afterTyping: "жу вечером") == nil)
precondition(!burst.appendTyped(".") && !burst.appendTyped("аб"))
burst.cancel()
precondition(!burst.appendTyped("а"))
let longBurst = WordCompletionRequest()
for _ in 0..<16 { precondition(longBurst.appendTyped("x")) }
precondition(!longBurst.appendTyped("y"))

func preparedRoute(_ after: String = "", reply: ((String, String) -> String?)? = nil,
                   history: PersonalPredictionHistory? = nil) -> PredictionDecision.Choice {
    PredictionDecision.resolve(before: "Завтра пришлю ", after: after, startsAtFieldStart: true,
                               trigger: .nextWord, index: ranked, next: nil, replySuffix: reply,
                               personal: history, preparedNextWord: "отчёт")
}
precondition(preparedRoute() == .dictionary(prefix: "", suffix: "отчёт"))
precondition(preparedRoute("more") == .skip(.rightText))
precondition(preparedRoute(reply: { _, _ in "Проект" }) == .reference(prefix: "", suffix: "Проект", source: .reply))
precondition(preparedRoute(history: personal) == .personal(prefix: "", suffix: "ZetaEngineCore"))

let stale = WordCompletionRequest()
precondition(stale.insert(readTarget: { stale.cancel(); return 1 }, write: { _ in
    preconditionFailure("A request cancelled during AX validation must never write")
}, verify: { false }) == .skipped)
let failed = WordCompletionRequest()
var writes = 0
precondition(failed.insert(readTarget: { 1 }, write: { _ in writes += 1; return false }, verify: {
    preconditionFailure("A failed write must not trigger verification or retry")
}) == .unconfirmed && writes == 1)
let changedAfterWrite = WordCompletionRequest()
precondition(changedAfterWrite.insert(readTarget: { 1 }, write: { _ in
    changedAfterWrite.cancel()
    return true
}, verify: { preconditionFailure("A cancelled verification must not read the field") }) == .unconfirmed)
let success = WordCompletionRequest()
precondition(success.insert(readTarget: { 1 }, write: { $0 == 1 }, verify: { true }) == .confirmed)
// Native llama.cpp SSE fixtures. Split within event names, JSON and UTF-8 code points.
final class LocalModelProtocol: URLProtocol {
    static var body: Data?
    static var status = 200
    static var expectedCache = false
    static var expectedInfill: (before: String, after: String)?
    static var cancellation: DispatchSemaphore?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let route = Self.expectedInfill == nil ? "completion" : "infill"
        precondition(request.url?.absoluteString == "http://127.0.0.1:19217/\(route)")
        precondition(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        var payload = request.httpBody ?? Data()
        if payload.isEmpty, let input = request.httpBodyStream {
            input.open()
            defer { input.close() }
            var buffer = [UInt8](repeating: 0, count: 512)
            while true {
                let count = input.read(&buffer, maxLength: buffer.count)
                precondition(count >= 0)
                if count == 0 { break }
                payload.append(contentsOf: buffer.prefix(count))
            }
        }
        let body = try! JSONSerialization.jsonObject(with: payload) as! [String: Any]
        precondition(body["cache_prompt"] as? Bool == Self.expectedCache)
        if let expected = Self.expectedInfill {
            precondition(body["input_prefix"] as? String == expected.before && body["input_suffix"] as? String == expected.after)
            precondition(body["n_predict"] as? Int == 12 && body["prompt"] == nil)
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status,
                                       httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        guard let body = Self.body else { return } // leave the connection open for cancellation/timeout tests
        for start in stride(from: 0, to: body.count, by: 7) {
            client?.urlProtocol(self, didLoad: body.subdata(in: start..<min(start + 7, body.count)))
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { Self.cancellation?.signal() }
}

let configuration = URLSessionConfiguration.ephemeral
configuration.protocolClasses = [LocalModelProtocol.self]
let model = PredictiveLocalModel(configuration: configuration)
let loopback = URL(string: "http://127.0.0.1:19217")!
typealias ModelEvent = PredictiveLocalModel.Event
var modelChecks = 0

func checkStream(_ before: String, _ context: String, _ completing: Bool,
                 pieces: [(String, Double)] = [], stop: String = "eos", expected: [ModelEvent],
                 status: Int = 200, malformed: Bool = false, stall: Bool = false,
                 cancelAfter: DispatchTimeInterval? = nil, endpoint: URL = loopback,
                 cacheScope: UUID? = nil, expectCache: Bool = false, infill: PredictionPhrase.InfillContext? = nil) {
    var wire = Data(": keep-alive\r\n\r\n".utf8)
    func appendEvent(_ event: [String: Any]) {
        wire.append(contentsOf: "data: ".utf8)
        wire.append(try! JSONSerialization.data(withJSONObject: event))
        wire.append(contentsOf: "\r\n\r\n".utf8)
    }
    for (text, probability) in pieces {
        appendEvent(["stop": false, "content": text, "completion_probabilities": [["logprob": log(probability)]]])
    }
    if malformed {
        wire.append(contentsOf: "data: oops\n\n".utf8)
    } else {
        appendEvent(["stop": true, "stop_type": stop, "content": ""])
    }
    LocalModelProtocol.body = stall ? nil : wire
    LocalModelProtocol.status = status
    LocalModelProtocol.expectedCache = expectCache
    LocalModelProtocol.expectedInfill = infill.map { ($0.before, $0.after) }
    let transportCancelled = cancelAfter.map { _ in DispatchSemaphore(value: 0) }
    LocalModelProtocol.cancellation = transportCancelled
    let request = WordCompletionRequest()
    let done = DispatchSemaphore(value: 0)
    var events: [ModelEvent] = []
    let deadline = DispatchTime.now() + .milliseconds(stall && cancelAfter == nil ? 40 : 1500)
    func receive(_ event: ModelEvent) {
        events.append(event)
        switch event {
        case .partial: break
        case .finished, .failed: done.signal()
        }
    }
    if let infill {
        model.infill(infill, endpoint: endpoint, apiKey: "fixture", cacheScope: cacheScope,
                    request: request, deadline: deadline, receive: receive)
    } else {
        model.predict(before: before, contextWord: context, completing: completing,
                      endpoint: endpoint, apiKey: "fixture", cacheScope: cacheScope,
                      request: request, deadline: deadline, receive: receive)
    }
    if let cancelAfter { DispatchQueue.global().asyncAfter(deadline: .now() + cancelAfter) { request.cancel() } }
    precondition(done.wait(timeout: .now() + .seconds(2)) == .success, "Missing end-of-stream event")
    precondition(events == expected, "Expected \(expected), got \(events)")
    if let transportCancelled {
        precondition(transportCancelled.wait(timeout: .now() + .seconds(1)) == .success)
    }
    LocalModelProtocol.cancellation = nil
    modelChecks += 1
}

// A new field is cold until the server has processed a prompt from it.
let editor = UUID()
let secondEditor = UUID()
checkStream("мы ", "мы", false, pieces: [(" дома", 0.9)], expected: [.finished("дома")], cacheScope: editor)
checkStream("мы ", "мы", false, pieces: [(" дома", 0.9)], expected: [.finished("дома")], cacheScope: editor, expectCache: true)
checkStream("мы ", "мы", false, expected: [.finished(nil)], stall: true, cancelAfter: .milliseconds(50), cacheScope: secondEditor)
checkStream("мы ", "мы", false, pieces: [(" дома", 0.9)], expected: [.finished("дома")], cacheScope: secondEditor)
checkStream("мы ", "мы", false, pieces: [(" дома", 0.9)], expected: [.finished("дома")], cacheScope: secondEditor, expectCache: true)
checkStream("мы ", "мы", false, pieces: [(" дома", 0.9)], expected: [.finished("дома")])
checkStream("мы ", "мы", false, pieces: [(" дома", 0.9)], expected: [.finished("дома")], cacheScope: secondEditor)
let largePrefix = String(repeating: "д", count: 138)
let stable1 = PredictiveLocalModel.stableContext(String(largePrefix.suffix(128)), caretPosition: 138)
let stable2 = PredictiveLocalModel.stableContext(String((largePrefix + "о").suffix(128)), caretPosition: 139)
precondition(stable2 == stable1 + "о" && stable1.utf16.count <= 128)
let composedPrefix = String(repeating: "🙂", count: 65)
precondition(PredictiveLocalModel.stableContext(composedPrefix, caretPosition: 130).allSatisfy { $0 == "🙂" })

let healed = PredictiveLocalModel.Input(before: "после согласова", contextWord: "согласова", completing: true)!
do {
    func input(_ before: String, _ word: String, model: String = "qwen3-0.6b-base",
               policy: PredictiveLocalModel.PolicyKind = .unifiedRanker, completing: Bool = false,
               language: PredictiveLocalModel.LanguageKind = .ru) -> PredictiveLocalModel.Input {
        let profile = PredictiveLocalModel.ConfidenceProfileResolver.resolve(
            modelID: model, policyKind: policy, task: completing ? .completion : .nextWord, language: language)
        return PredictiveLocalModel.Input(before: before, contextWord: word, completing: completing,
                                          confidence: profile.candidateConfidence)!
    }
    let brief = input("До скорой ", "скорой")
    precondition(brief.prompt == "Здравствуйте! До скорой" && brief.replay == " ")
    precondition(input("Хорошего ", "Хорошего").prompt == "Здравствуйте! Хорошего")
    precondition(input("До скорой ", "скорой", policy: .legacy).prompt == "До скорой")
    precondition(input("До скорой ", "скорой", model: "gemma-4-e2b-it").prompt == "До скорой")
    precondition(input("До скорой ", "скорой", language: .mixed).prompt == "До скорой")
    precondition(input("После релиза мы хотим обсудить все детали ", "детали").prompt == "После релиза мы хотим обсудить все детали")
    precondition(input("По PR нужно ", "нужно").prompt == "По PR нужно")
    precondition(input("Привет! Как ", "Как").prompt == "Привет! Как")
    precondition(input("До скор", "скор", completing: true).prompt == "До")
    modelChecks += 9
}
precondition(healed.prompt == "после" && healed.replay == " согласова" && healed.grammar.contains("\" согласова\""))
precondition(PredictiveLocalModel.Input(before: "согла", contextWord: "другая", completing: true) == nil)
precondition(PredictiveLocalModel.Input(before: "соГла", contextWord: "соГла", completing: true) == nil)
modelChecks += 3

checkStream("после согласова", "согласова", true,
            pieces: [(" согла", 0.001), ("сован", 0.9), ("ия", 0.8), (" сразу", 0.8)],
            expected: [.partial("ния"), .finished("ния сразу")])
checkStream("отправлю ", "отправлю", false, pieces: [(" PR", 0.8), (" сегодня", 0.6)],
            expected: [.partial("PR"), .finished("PR сегодня")])
checkStream("use ", "use", false, pieces: [(" обычный", 0.8), (" текст", 0.8)],
            expected: [.partial("обычный"), .finished("обычный текст")])
checkStream("нажм", "нажм", true, pieces: [("нажм", 0.8), ("ём", 0.10)], expected: [.finished("ём")])
checkStream("кто ", "кто", false, pieces: [(" там", 0.10)], expected: [.failed("prediction.lowConfidence")])
checkStream("нажм", "нажм", true, pieces: [("нажм", 0.1), ("its", 0.99)], expected: [.failed("prediction.lowConfidence")])
checkStream("сохрани ", "сохрани", false, pieces: [(" файл", 0.99), (" сейчас", 0.07), (" или", 0.8)],
            expected: [.partial("файл"), .finished("файл")])
checkStream("зав", "зав", true, pieces: [("завер", 0.8)], stop: "limit", expected: [.failed("prediction.lowConfidence")])
checkStream("зав", "зав", true, pieces: [("совсем", 0.99)], expected: [.failed("prediction.invalidResponse")])
checkStream("куда ", "куда", false, expected: [.failed("prediction.invalidResponse")], malformed: true)
checkStream("куда ", "куда", false, expected: [.failed("prediction.unavailable")], status: 503)
checkStream("куда ", "куда", false, expected: [.failed("prediction.timeout")], stall: true)
checkStream("куда ", "куда", false, expected: [.finished(nil)], stall: true, cancelAfter: .milliseconds(30))
checkStream("куда ", "куда", false, expected: [.failed("prediction.unavailable")], endpoint: URL(string: "https://example.com")!)
let seam = PredictionPhrase.InfillContext(before: "Другой абзац\nДавайте обсудим ", after: " завтра.\nЗаметка")!
let fullPhrase = "до конца недели"
let whole = PredictionPhrase.accept(.visiblePhrase, suffix: fullPhrase, visible: fullPhrase)
precondition(whole?.insertion == "до конца недели " && whole?.remainder == "")
let clipped = PredictionPhrase.accept(.visiblePhrase, suffix: fullPhrase, visible: "до")
precondition(clipped?.insertion == "до " && clipped?.remainder == "")
let first = PredictionPhrase.accept(.word, suffix: fullPhrase, visible: "до")
precondition(first?.insertion == "до " && first?.remainder == "конца недели")
precondition(PredictionPhrase.accept(.visiblePhrase, suffix: " конца недели", visible: " конца недели")?.insertion == " конца недели ")
precondition(PredictionPhrase.accept(.visiblePhrase, suffix: fullPhrase, visible: "") == nil)
precondition(PredictionPhrase.accept(.visiblePhrase, suffix: fullPhrase, visible: "завтра") == nil)

let infillURL = tableURL.deletingLastPathComponent().appendingPathComponent("infill_words.json")
let infillWords = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: infillURL))
for (left, right) in [("Перенеси встречу ", "завтра"), ("Перенеси встречу", " завтра")] {
    let context = PredictionPhrase.InfillContext(before: left, after: right)!
    let word = context.dictionaryWord(in: infillWords)
    precondition(word == "на")
    let edit = context.edit(for: word!)!
    precondition(left + edit.insertion + right == "Перенеси встречу на завтра")
    let caret = left.utf16.count + edit.insertion.utf16.count + edit.borrowedSpace.utf16.count
    precondition(caret == "Перенеси встречу на ".utf16.count)
    precondition(edit.verifies(before: left, after: right, position: left.utf16.count,
                               newBefore: "Перенеси встречу на ", newAfter: "завтра", newPosition: caret, advanced: true))
}
for (left, right, expected) in [("I want ", "go home.", "to"), ("They are out ", "order.", "of"),
                                ("Спасибо за ", "связь!", "обратную"), ("Обсудим ", "завтра", nil),
                                ("Перенеси встречу ", "завтра.example", nil), ("I want ", "go_back", nil)] {
    precondition(PredictionPhrase.InfillContext(before: left, after: right)?.dictionaryWord(in: infillWords) == expected)
}
print("Visible phrase acceptance and offline RU/EN infill passed")
precondition(seam.before == "Давайте обсудим " && seam.after == " завтра.")
let edit = seam.edit(for: "детали")!
precondition(edit.insertion == "детали" && edit.borrowedSpace == " ")
precondition(seam.edit(for: "ЗАВТРА") == nil && seam.edit(for: "обсудим") == nil)
precondition(seam.edit(for: "другие детали") == nil && seam.edit(for: "more") == nil)
precondition(PredictionPhrase.InfillContext(before: "обсу", after: "дим завтра") == nil)
precondition(PredictionPhrase.InfillContext(before: "сайт", after: ".com") == nil)
precondition(PredictionPhrase.InfillContext(before: "Давайте обсудим ", after: "\nзавтра") == nil)
precondition(PredictionPhrase.InfillContext(before: "Давайте обсудим ", after: "завтра")!.edit(for: "детали")!.insertion == "детали ")
precondition(PredictionPhrase.InfillContext(before: "Я купил ", after: ", молоко")!.edit(for: "хлеб")!.insertion == "хлеб")
precondition(PredictionPhrase.InfillContext(before: "I want", after: "\u{00a0}go home")!.edit(for: "to")!.insertion == " to")
precondition(PredictionPhrase.InfillContext(before: "I want ", after: "go ho", endsAtFieldEnd: false)?.after == "go")
let beforeInfill = "Давайте обсудим "
let afterInfill = " завтра."
let insertEnd = beforeInfill.utf16.count + edit.insertion.utf16.count
precondition(edit.verifies(before: beforeInfill, after: afterInfill, position: beforeInfill.utf16.count,
                          newBefore: beforeInfill + edit.insertion + " ", newAfter: "завтра.",
                          newPosition: insertEnd + 1, advanced: true))
precondition(!edit.verifies(before: beforeInfill, after: afterInfill, position: beforeInfill.utf16.count,
                           newBefore: beforeInfill + edit.insertion + " ", newAfter: "сегодня.",
                           newPosition: insertEnd + 1, advanced: true))
precondition(!edit.verifies(before: beforeInfill, after: afterInfill, position: beforeInfill.utf16.count,
                           newBefore: beforeInfill + edit.insertion, newAfter: " завтра.",
                           newPosition: insertEnd, advanced: true))
modelChecks += 14

let sharedScope = UUID()
checkStream("мы ", "мы", false, pieces: [(" дома", 0.9)], expected: [.finished("дома")], cacheScope: sharedScope)
checkStream("", "", false, pieces: [(" де", 0.75), ("тали", 0.81)], expected: [.finished("детали")],
            cacheScope: sharedScope, infill: seam)
checkStream("", "", false, pieces: [(" завтра", 0.99)], expected: [.finished(nil)],
            cacheScope: sharedScope, expectCache: true, infill: seam)
checkStream("мы ", "мы", false, pieces: [(" дома", 0.9)], expected: [.finished("дома")], cacheScope: sharedScope)
checkStream("", "", false, pieces: [(" детали", 0.90)], stop: "limit", expected: [.finished(nil)], infill: seam)
checkStream("", "", false, pieces: [(" детали", 0.06)], expected: [.finished(nil)], infill: seam)
checkStream("", "", false, pieces: [(" детали завтра", 0.9)], expected: [.finished(nil)], infill: seam)
checkStream("", "", false, expected: [.failed("prediction.unavailable")], status: 400, infill: seam)
checkStream("", "", false, expected: [.failed("prediction.timeout")], stall: true, infill: seam)
checkStream("", "", false, expected: [.finished(nil)], stall: true, cancelAfter: .milliseconds(30), infill: seam)
print("Word suggestions: \(suffixCases.count + prefixCases.count + nextCases.count + rankedCases.count + corpusCases.count + corpusChecks.count + modelChecks + fieldCases.count + 57) checks passed")

// Same routing as the live opt-in source. Only a current, unambiguous message may win.
let replyBody = "Встреча 25 ноября. Проект «Кассиопея» ведёт Кожемякина."
let draft = "Кож\n\n21 ноября, в 10:00, Анна написал(а):\n\n" + replyBody +
    "\nOn Friday, Boris wrote:\nСтарый проект «Орион»."
precondition(ReplyMessageText.mailQuote(in: draft, caret: 3) == replyBody)
precondition(ReplyMessageText.mailQuote(in: draft, caret: draft.utf16.count) == nil)
precondition(ReplyMessageText.mailQuote(in: "📬 Koz\r\n\r\nOn Friday, Anna wrote:\r\n> Project Cassiopeia\r\n>> Old thread", caret: 6) == "Project Cassiopeia")
precondition(ReplyMessageText.mailQuote(in: "Ответ\n> первый\n> второй\nмой текст", caret: 5) == "первый\nвторой")
precondition(ReplyMessageText.mailQuote(in: "Ответ\nМоя подпись", caret: 5) == nil)
precondition(ReplyMessageText.mailQuote(in: "Мой ответ\n> старое\nследующий", caret: 19) == nil)

func replyChoice(_ before: String, message: String?, after: String = "", glossary: String = "") -> PredictionDecision.Choice {
    PredictionDecision.resolve(before: before, after: after, startsAtFieldStart: true,
        trigger: before.last == " " ? .nextWord : .completion(useContext: false),
        index: ranked, next: next, references: PredictionReferenceIndex(glossary: glossary),
        replySuffix: { before, prefix in message.flatMap { ReplyMessageText.suffix(in: $0, before: before, prefix: prefix) } })
}
let replyCases = [("Кож", "Кож", "емякина"), ("Касс", "Касс", "иопея"), ("Встреча ", "", "25 ноября"),
                  ("Договорились, 25 ", "", "ноября"), ("Проект ", "", "Кассиопея")]
for (input, prefix, suffix) in replyCases {
    let eligible = PredictionDecision.Choice.reference(prefix: prefix, suffix: suffix, source: .reply)
    precondition(replyChoice(input, message: replyBody) == eligible, input)
    precondition(replyChoice(input, message: nil) != eligible, input)
    precondition(replyChoice(input, message: "Проект Орион. Встреча 18 декабря.") != eligible, input)
}
precondition(replyChoice("Проект ", message: "Проект Орион.") == .reference(prefix: "", suffix: "Орион", source: .reply))
precondition(replyChoice("Кож", message: "Кожемякина и Кожевников") == replyChoice("Кож", message: nil))
precondition(replyChoice("Проект ", message: "Проект Орион. Проект Кассиопея.") == replyChoice("Проект ", message: nil))
precondition(replyChoice("Кож", message: replyBody, after: " слово") == .skip(.rightText))
precondition(replyChoice("foo/Кож", message: replyBody) == .skip(.noMatch))
precondition(replyChoice("test `let Кож", message: replyBody) == replyChoice("test `let Кож", message: nil))
precondition(replyChoice("Касс", message: "`private\nКассиопея`") == replyChoice("Касс", message: nil))
precondition(replyChoice("Кожем", message: replyBody, glossary: "Кожемякинский") == .reference(prefix: "Кожем", suffix: "якинский", source: .glossary))
precondition(replyChoice("Project ", message: "Project Northwind ships Friday.") == .reference(prefix: "", suffix: "Northwind", source: .reply))
precondition(replyChoice("Nort", message: "Project Northwind ships Friday.") == .reference(prefix: "Nort", suffix: "hwind", source: .reply))
precondition(replyChoice("Deadline ", message: "Deadline 25.11.2026.") == .reference(prefix: "", suffix: "25.11.2026", source: .reply))
precondition(replyChoice("Встреча в ", message: "Встреча в четверг. Обед в пятницу.") == .reference(prefix: "", suffix: "четверг", source: .reply))
precondition(replyChoice("в ", message: "Встреча в четверг.") == replyChoice("в ", message: nil))
precondition(replyChoice("Meeting ", message: "Meeting November 25.") == .reference(prefix: "", suffix: "November 25", source: .reply))
print("Reply routing, ambiguity, mail boundaries and conversation changes passed")
