import Foundation

typealias Usage = PredictionUsage
precondition(Usage.Language(suggestion: "25 ноября") == .ru)
precondition(Usage.Language(suggestion: "… Report") == .en)
precondition(Usage.Language(suggestion: "123") == nil)
precondition(Usage.Language.infer(from: "25.11", after: "Meeting. Встреча ") == .ru)
precondition(Usage.Language.infer(from: "25.11", after: "Встреча. Meeting ") == .en)
precondition(Usage.savedKeys(for: "ение ") == 4)
precondition(Usage.savedKeys(for: "e\u{301} ") == 1)
precondition(Usage.savedKeys(for: "") == 0)
precondition(UUID(uuidString: Usage.Build.current.id) != nil)
var counts = Usage.Counts()
precondition(counts.meanMS == nil && counts.acceptancePercent == nil)
for sample: Double? in [100, nil, 50, -1, .nan] { counts.record(.shown(latencyMS: sample)) }
counts.record(.accepted(saved: 5))
counts.record(.accepted(saved: 4))
counts.record(.undone(saved: 4))
precondition(counts.shown == 5 && counts.accepted == 2 && counts.undone == 1)
precondition(counts.saved == 5 && counts.acceptancePercent == 40 && counts.meanMS == 75 && counts.timed == 2)

// The same opportunity can incur a request, several cycles, acceptance and an undo.
var manual = Usage.Counts()
precondition(manual.netPerHundred == nil && manual.p95MS == nil && manual.undoPercent == nil)
manual.record(.requested)
manual.record(.shown(latencyMS: 120))
manual.record(.cycled)
manual.record(.accepted(saved: 5))
precondition(manual.netSaved == 3 && manual.netPerHundred == 300 && manual.undoPercent == 0)
manual.record(.undone(saved: 5))
precondition(manual.netSaved == -2 && manual.netPerHundred == -200 && manual.undoPercent == 100)
manual.record(.requested)
precondition(manual.netSaved == -3 && manual.shown == 1, "an empty request still costs a key")
let legacy = try JSONDecoder().decode(Usage.Counts.self,
    from: Data(#"{"shown":3,"accepted":2,"undone":1,"saved":7,"timed":3,"totalMS":333}"#.utf8))
precondition(legacy.netSaved == 7 && legacy.p95MS == nil && legacy.meanMS == 111)
func cohort(shows: Int = 500, saved: Int = 100, undos: Int = 2, ms: Double = 100) -> Usage.Counts {
    var result = Usage.Counts()
    for i in 0..<shows { result.record(.shown(latencyMS: i < 475 ? ms : 680)) }
    for _ in 0..<200 { result.record(.accepted(saved: 0)) }
    result.record(.accepted(saved: saved))
    for _ in 0..<undos { result.record(.undone(saved: 0)) }
    return result
}
let base = cohort()
precondition(base.p95MS == 100 && counts.p95MS == 100)
precondition(cohort(shows: 499).meetsPilotGoal(comparedTo: base) == nil)
precondition(base.meetsPilotGoal(comparedTo: legacy) == nil)
precondition(cohort(saved: 115, undos: 4, ms: 110).meetsPilotGoal(comparedTo: base) == true)
precondition(cohort(saved: 114).meetsPilotGoal(comparedTo: base) == false)
precondition(cohort(saved: 120, undos: 5).meetsPilotGoal(comparedTo: base) == false)
precondition(cohort(saved: 120, ms: 111).meetsPilotGoal(comparedTo: base) == false)
let roundtrip = try JSONDecoder().decode(Usage.Counts.self, from: JSONEncoder().encode(manual))
precondition(roundtrip == manual && roundtrip.p95MS == 120)

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: directory) }
let a = Usage.Build(id: "build-a", version: "0.6.1")
let b = Usage.Build(id: "build-b", version: "0.6.1")
let first = PredictionUsageStore(directory: directory, build: a)
let second = PredictionUsageStore(directory: directory, build: a)
let previous = PredictionUsageStore(directory: directory, build: b)
let report = directory.appendingPathComponent(PredictionUsageStore.filename)
let empty = try PredictionUsageStore.read(report)
precondition(empty.isEmpty)
for _ in 0..<20 {
    first.record(.shown(latencyMS: 60), language: .ru)
    second.record(.shown(latencyMS: nil), language: .ru)
}
first.record(.accepted(saved: 5), language: .ru)
first.record(.undone(saved: 5), language: .ru)
previous.record(.shown(latencyMS: 30), language: .en)
previous.record(.accepted(saved: 3), language: .en)
var finished = 0
for store in [first, second, previous] {
    store.load { result in
        guard case .success = result else { fatalError("Could not reload metrics") }
        finished += 1
    }
}
let deadline = Date().addingTimeInterval(10)
while finished != 3 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
precondition(finished == 3)
let rows = try PredictionUsageStore.read(report)
precondition(rows.count == 2)
let current = rows.first { $0.id == a.id }!
let baseline = rows.first { $0.id == b.id }!
precondition(current.ru.shown == 40 && current.ru.accepted == 1 && current.ru.undone == 1)
precondition(current.ru.timed == 20 && current.ru.meanMS == 60 && current.ru.saved == 0 && current.en == Usage.Counts())
precondition(baseline.en.accepted == 1 && baseline.en.saved == 3 && baseline.ru == Usage.Counts())
let json = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as! [[String: Any]]
precondition(json.allSatisfy { Set($0.keys) == ["id", "version", "ru", "en"] })
for row in json {
    for lang in ["ru", "en"] {
        var numeric = row[lang] as! [String: Any]
        if let bins = numeric.removeValue(forKey: "latencyBins") {
            guard let histogram = bins as? [String: Int] else { fatalError("Only numeric histogram bins") }
            precondition(histogram.keys.allSatisfy { Int($0) != nil } && histogram.values.reduce(0, +) == numeric["timed"] as? Int)
        }
        precondition(Set(numeric.keys) == ["shown","accepted","undone","saved","timed","totalMS"])
        precondition(numeric.values.allSatisfy { $0 is NSNumber })
    }
}
precondition(current.ru.p95MS == 60 && baseline.en.p95MS == 30)
// A user can measure two modes on one binary. Keep the first run and route
// undos to their own insertion even if a new run starts in the meantime.
func measure(_ store: PredictionUsageStore) -> Bool {
    var result: Bool?
    store.beginMeasurement { result = $0 }
    let limit = DispatchTime.now() + .seconds(5)
    while result == nil && DispatchTime.now() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return result!
}
first.record(.accepted(saved: 8), language: .ru)
precondition(measure(first))
precondition(!measure(second), "do not archive an empty measurement")
first.record(.undone(saved: 8), language: .ru)
second.record(.requested, language: .en)
second.record(.shown(latencyMS: 88), language: .en)
second.record(.cycled, language: .en)
precondition(measure(second))
precondition(!measure(first))
let restarted = PredictionUsageStore(directory: directory, build: a)
let multi = try PredictionUsageStore.read(report)
precondition(multi.count == 4 && restarted.active(in: multi).number == 3)
precondition(previous.active(in: multi).en == baseline.en)
precondition(multi.first { $0.id == a.id }?.ru.undone == 2)
precondition(multi.first { $0.id == a.id }?.ru.saved == 0)
let middle = multi.first { $0.number == 2 }!
precondition(middle.ru == Usage.Counts() && middle.en.shown == 1 && middle.en.netSaved == -2)
precondition(middle.en.p95MS == 88 && restarted.active(in: multi).en == Usage.Counts())
var bad = json
var invalid = bad[0]["ru"] as! [String: Any]
invalid["requests"] = Int.min
bad[0]["ru"] = invalid
let malformed = try JSONSerialization.data(withJSONObject: bad)
try malformed.write(to: report)
precondition(!measure(previous), "invalid counters must not be used for a comparison")
let rejected = try Data(contentsOf: report)
precondition(rejected == malformed)
print("PASS measurements on one build, undo across a boundary, reopen and invalid counters")
let corrupt = Data("broken".utf8)
try corrupt.write(to: report)
first.record(.shown(latencyMS: 1), language: .en)
var refused = false
first.load { if case .failure = $0 { refused = true } }
let until = Date().addingTimeInterval(3)
while !refused && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
let preserved = try Data(contentsOf: report)
precondition(refused && preserved == corrupt)
print("PASS: language, savings, latency, undo, persistence, concurrent writers and build comparison")

// ============================================================================
// Task 1.2: Per-source usage & outcome telemetry (no user text recorded)
// ============================================================================

typealias Telemetry = PredictionTelemetry

func waitSnapshot(_ store: PredictionUsageStore) -> PredictionUsageStore.Snapshot {
    var result: Result<PredictionUsageStore.Snapshot, Error>?
    store.loadSnapshot { result = $0 }
    let limit = DispatchTime.now() + .seconds(5)
    while result == nil && DispatchTime.now() < limit {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }
    return try! result!.get()
}

// 1. Language classification: RU, EN, mixed, other
precondition(Telemetry.Language.classify(prefix: "предлож", suffix: "ения", before: "Нужны качественные предлож") == .ru)
precondition(Telemetry.Language.classify(prefix: "pres", suffix: "entation", before: "Prepare pres") == .en)
precondition(Telemetry.Language.classify(prefix: "Xco", suffix: "de", before: "Проверь сборку в Xco") == .mixed)
precondition(Telemetry.Language.classify(prefix: "", suffix: "Orion", before: "Проект ") == .mixed)
precondition(Telemetry.Language.classify(prefix: "", suffix: "25.11", before: "Meeting. Встреча ") == .ru)
precondition(Telemetry.Language.classify(prefix: "", suffix: "25.11", before: "Встреча. Meeting ") == .en)
precondition(Telemetry.Language.classify(prefix: "", suffix: "456", before: "123 ") == .other)

// 2. Neutral model category: NEVER leaks imported filename or hash
precondition(Telemetry.ModelCategory.classify(modelID: nil, usesExternalServer: false, enabled: false) == .none)
precondition(Telemetry.ModelCategory.classify(modelID: "qwen3-0.6b-base", usesExternalServer: false, enabled: true) == .builtInQwen3_0_6B)
precondition(Telemetry.ModelCategory.classify(modelID: nil, usesExternalServer: true, enabled: true) == .externalServer)
let secretModelName = "gguf-deadbeef-my-secret-company-model.gguf"
let customCat = Telemetry.ModelCategory.classify(modelID: secretModelName, usesExternalServer: false, enabled: true)
precondition(customCat == .importedModel && !customCat.rawValue.contains("secret") && !customCat.rawValue.contains("gguf"))

// 3. Multi-source attribution: fixed precedence, single primary impression, separate agreement counter
let attr1 = Telemetry.Source.attribute([.localModel, .frequencyDict, .personalTerm])!
precondition(attr1.primary == .personalTerm && attr1.hasMultiSourceAgreement && attr1.agreeing.count == 3)
let attr2 = Telemetry.Source.attribute([.nextWordPhrases, .frequencyDict])!
precondition(attr2.primary == .frequencyDict && attr2.hasMultiSourceAgreement)
let attrSingle = Telemetry.Source.attribute([.glossary])!
precondition(attrSingle.primary == .glossary && !attrSingle.hasMultiSourceAgreement)
precondition(Telemetry.Source.attribute([]) == nil)

// 4. LatencyHistogram p50/p95/p99 and never inventing 0ms for unshown
var hist = Telemetry.LatencyHistogram()
precondition(hist.count == 0 && hist.meanMS == nil && hist.p50MS == nil && hist.p95MS == nil && hist.p99MS == nil)
hist.record(nil)
hist.record(-5)
hist.record(.nan)
precondition(hist.count == 0 && hist.p50MS == nil && hist.p95MS == nil && hist.p99MS == nil)
for i in 1...100 { hist.record(Double(i * 10)) } // 10, 20, ..., 1000
precondition(hist.count == 100 && hist.p50MS == 500 && hist.p95MS == 950 && hist.p99MS == 990)

// 5. Ephemeral correlation lifecycle tests with isolated store
let tDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: tDir) }
let tBuild = Usage.Build(id: "telemetry-build-1", version: "0.6.2")
let tStore = PredictionUsageStore(directory: tDir, build: tBuild)
let tracker = Telemetry.SessionTracker(store: tStore)

// 5a. One request with 3 stream updates + partial typing -> 1 impression
let sentinelText = "SENTINEL_SECRET_PHRASE_XYZ_98765"
let opp1 = tracker.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                    profile: .baseline062, model: .builtInQwen3_0_6B,
                                    keyUptime: 100.0, computeStartUptime: 100.120)
tracker.recordCandidateReady(correlationID: opp1, readyUptime: 100.200)
let modelAttr = Telemetry.Source.attribute([.localModel])!
// Stream update 1 (first real show)
precondition(tracker.recordShow(correlationID: opp1, language: .ru, task: .completion, trigger: .auto,
                                attribution: modelAttr, displayedSuffix: "ение",
                                shownUptime: 100.220, v1Language: .ru) == true)
// Stream update 2 (same request)
precondition(tracker.recordShow(correlationID: opp1, language: .ru, task: .completion, trigger: .auto,
                                attribution: modelAttr, displayedSuffix: "ение сегодня",
                                shownUptime: 100.260, v1Language: .ru) == false)
// Stream update 3 (same request)
precondition(tracker.recordShow(correlationID: opp1, language: .ru, task: .completion, trigger: .auto,
                                attribution: modelAttr, displayedSuffix: "ение сегодня утром",
                                shownUptime: 100.310, v1Language: .ru) == false)
// Partial typing matching the suggestion (same impression)
tracker.recordPartialTyped(correlationID: opp1, characters: "е", newRemainder: "ние сегодня утром", at: 100.400)
precondition(tracker.recordShow(correlationID: opp1, language: .ru, task: .completion, trigger: .auto,
                                attribution: modelAttr, displayedSuffix: "ние сегодня утром",
                                shownUptime: 100.420, v1Language: .ru) == false)
tracker.recordAcceptAttempt(correlationID: opp1)
let undoTok1 = tracker.recordAcceptConfirmed(correlationID: opp1, saved: 3, acceptedUptime: 100.500, v1Language: .ru)
precondition(undoTok1 != nil)

// 5b. Remainder after accepting first word -> NEXT impression (impression #2)
let oppRemainder = tracker.beginRemainderOpportunity(after: opp1, task: .nextWord, language: .ru,
                                                     profile: .baseline062, model: .builtInQwen3_0_6B,
                                                     source: .localModel, keyUptime: 100.500)
precondition(oppRemainder != opp1)
precondition(tracker.recordShow(correlationID: oppRemainder, language: .ru, task: .nextWord, trigger: .auto,
                                attribution: modelAttr, displayedSuffix: "сегодня утром",
                                shownUptime: 100.540, v1Language: .ru) == true)
tracker.recordDismissEsc(correlationID: oppRemainder)

var snap = waitSnapshot(tStore)
guard case let .available(bd1) = snap.breakdown(for: tBuild.id) else {
    fatalError("Expected available breakdown after stream + remainder")
}
let completionModelSlice = bd1.slices.first { $0.key.task == .completion && $0.key.source == .localModel }!
precondition(completionModelSlice.metrics.shown == 1, "3 stream updates + partial typing must equal 1 impression")
precondition(completionModelSlice.metrics.accepted == 1 && completionModelSlice.metrics.saved == 3)
precondition(completionModelSlice.metrics.keyToFirstShow.count == 1 && completionModelSlice.metrics.keyToFirstShow.p50MS == 220)
precondition(completionModelSlice.metrics.computeToReady.count == 1 && completionModelSlice.metrics.computeToReady.p50MS == 80)
precondition(completionModelSlice.metrics.timeToNextKey.count == 1 && completionModelSlice.metrics.timeToNextKey.p50MS == 400)

let nextWordModelSlice = bd1.slices.first { $0.key.task == .nextWord && $0.key.source == .localModel }!
precondition(nextWordModelSlice.metrics.shown == 1, "remainder after accepting first word must create next impression")
precondition(nextWordModelSlice.metrics.outcome(.dismissedEsc) == 1)

// 5c. Switching candidate does NOT create a second primary impression.
//     Accepting a candidate from a second source tracks primary shown source and accepted source separately.
let oppSwitch = tracker.beginOpportunity(task: .completion, trigger: .manual, language: .en,
                                         profile: .baseline062, model: .builtInQwen3_0_6B,
                                         keyUptime: 200.0, computeStartUptime: 200.010)
tracker.recordManualRequest(correlationID: oppSwitch, language: .en, v1Language: .en)
let multiAttr = Telemetry.Source.attribute([.localModel, .learnedHistory])! // primary = .learnedHistory, agreement = true
precondition(multiAttr.primary == .learnedHistory)
precondition(tracker.recordShow(correlationID: oppSwitch, language: .en, task: .completion, trigger: .manual,
                                attribution: multiAttr, displayedSuffix: "cription",
                                shownUptime: 200.080, v1Language: .en) == true)
// Switch to candidate from a second source (.frequencyDict)
tracker.recordCandidateSwitch(correlationID: oppSwitch, newSource: .frequencyDict,
                              newDisplayedSuffix: "entation", v1Language: .en)
tracker.recordAcceptAttempt(correlationID: oppSwitch)
let switchUndo = tracker.recordAcceptConfirmed(correlationID: oppSwitch, saved: 7, acceptedUptime: 200.200, v1Language: .en)!

snap = waitSnapshot(tStore)
guard case let .available(bd2) = snap.breakdown(for: tBuild.id) else { fatalError("Expected available breakdown") }
let primarySlice = bd2.slices.first { $0.key.source == .learnedHistory && $0.key.trigger == .manual }!
let acceptedSlice = bd2.slices.first { $0.key.source == .frequencyDict && $0.key.trigger == .manual }!
precondition(primarySlice.metrics.shown == 1, "switching candidate must NOT create a second primary impression")
precondition(primarySlice.metrics.multiSourceAgreed == 1, "multi-source agreement counted without double-counting impression")
precondition(primarySlice.metrics.cycles == 1 && primarySlice.metrics.requests == 1)
precondition(primarySlice.metrics.acceptedAsPrimary == 0 && primarySlice.metrics.switchedAwayAccepted == 1)
precondition(acceptedSlice.metrics.shown == 0, "alternate accepted source does NOT get a primary impression")
precondition(acceptedSlice.metrics.acceptedAsAlternate == 1 && acceptedSlice.metrics.accepted == 1 && acceptedSlice.metrics.saved == 7)
precondition(bd2.crossSourceAccepts.first { $0.primary == .learnedHistory && $0.accepted == .frequencyDict }?.count == 1)

// 5d. Undo within 2 seconds reduces net savings of the SAME source and measurement period,
//     INCLUDING across a period boundary!
precondition(measure(tStore)) // Starts period #2 ("telemetry-build-1#2")
// Undo arrives 1.5s after acceptance (within 2s window), AFTER period #2 started!
precondition(tracker.recordUndo(token: switchUndo, undoUptime: 201.700) == true)
// A late undo (>2s) must NOT apply
precondition(tracker.recordUndo(token: undoTok1!, undoUptime: 103.000) == false)

snap = waitSnapshot(tStore)
guard case let .available(bdPeriod1) = snap.breakdown(for: tBuild.id),
      case let .available(bdPeriod2) = snap.breakdown(for: "\(tBuild.id)#2") else {
    fatalError("Expected both period 1 and period 2 breakdowns")
}
let p1Freq = bdPeriod1.slices.first { $0.key.source == .frequencyDict && $0.key.trigger == .manual }!
precondition(p1Freq.metrics.undone == 1 && p1Freq.metrics.saved == 0, "undo across period boundary reduces same source in original period")
precondition(bdPeriod2.totals().undone == 0 && bdPeriod2.totals().saved == 0, "new period must not receive previous period's undo")
// Verify v1 also reflects the exact same undo in period 1
let v1Period1 = snap.builds.first { $0.id == tBuild.id }!
precondition(v1Period1.en.undone == 1 && v1Period1.en.saved == 0)

// 6. All 11 outcomes + silence is unknown (never error) + never invent 0ms for unshown
// Use sentinelText as typed text to also verify privacy invariant!
let oppNoCand = tracker.beginOpportunity(task: .completion, trigger: .auto, language: .en,
                                         profile: .baseline062, model: .none, keyUptime: 300.0)
tracker.recordUnshownOutcome(.noCandidate, correlationID: oppNoCand, isLate: false)

let oppLowConf = tracker.beginOpportunity(task: .nextWord, trigger: .auto, language: .ru,
                                          profile: .baseline062, model: .builtInQwen3_0_6B, keyUptime: 301.0)
tracker.recordUnshownOutcome(.lowConfidence, correlationID: oppLowConf, isLate: false)

let oppTimeout = tracker.beginOpportunity(task: .nextWord, trigger: .auto, language: .ru,
                                          profile: .baseline062, model: .builtInQwen3_0_6B, keyUptime: 302.0)
tracker.recordUnshownOutcome(.timedOut, correlationID: oppTimeout, isLate: true)

let oppNotReady = tracker.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                           profile: .baseline062, model: .importedModel, keyUptime: 303.0)
tracker.recordUnshownOutcome(.modelNotReady, correlationID: oppNotReady, isLate: false)

let oppTypingCancel = tracker.beginOpportunity(task: .completion, trigger: .auto, language: .en,
                                               profile: .baseline062, model: .none, keyUptime: 304.0)
tracker.recordUnshownOutcome(.typingCancelled, correlationID: oppTypingCancel, isLate: true)

let oppNoRoom = tracker.beginOpportunity(task: .completion, trigger: .auto, language: .en,
                                         profile: .baseline062, model: .none, keyUptime: 305.0)
tracker.recordUnshownOutcome(.noRoom, correlationID: oppNoRoom, isLate: false)

// Manual typed match up to word boundary (same field, allowed events)
let oppMatch = tracker.beginOpportunity(task: .completion, trigger: .auto, language: .en,
                                        profile: .baseline062, model: .none, keyUptime: 306.0)
_ = tracker.recordShow(correlationID: oppMatch, language: .en, task: .completion, trigger: .auto,
                       attribution: Telemetry.Source.attribute([.frequencyDict])!,
                       displayedSuffix: sentinelText, shownUptime: 306.100, v1Language: .en)
for ch in sentinelText {
    tracker.observeAllowedCharacter(String(ch), at: 306.200)
}
tracker.observeAllowedCharacter(" ", at: 306.250) // word boundary -> manualTypedMatch!

// Diverged when user types a different character in same field
let oppDiv = tracker.beginOpportunity(task: .completion, trigger: .auto, language: .en,
                                      profile: .baseline062, model: .none, keyUptime: 307.0)
_ = tracker.recordShow(correlationID: oppDiv, language: .en, task: .completion, trigger: .auto,
                       attribution: Telemetry.Source.attribute([.glossary])!,
                       displayedSuffix: "hello", shownUptime: 307.050, v1Language: .en)
tracker.observeAllowedCharacter("x", at: 307.100) // diverges immediately!

// User silence / focus loss -> unknown (never diverged / never error!)
let oppSilence = tracker.beginOpportunity(task: .nextWord, trigger: .auto, language: .ru,
                                          profile: .baseline062, model: .none, keyUptime: 308.0)
_ = tracker.recordShow(correlationID: oppSilence, language: .ru, task: .nextWord, trigger: .auto,
                       attribution: Telemetry.Source.attribute([.nextWordPhrases])!,
                       displayedSuffix: "связь", shownUptime: 308.060, v1Language: .ru)
tracker.recordFocusLossOrSilence()

snap = waitSnapshot(tStore)
guard case let .available(bdP2) = snap.breakdown(for: "\(tBuild.id)#2") else { fatalError("Expected period 2 available") }
let p2Totals = bdP2.totals()
precondition(p2Totals.outcome(.noCandidate) == 1)
precondition(p2Totals.outcome(.lowConfidence) == 1)
precondition(p2Totals.outcome(.timedOut) == 1)
precondition(p2Totals.outcome(.modelNotReady) == 1)
precondition(p2Totals.outcome(.typingCancelled) == 1)
precondition(p2Totals.outcome(.noRoom) == 1)
precondition(p2Totals.outcome(.shown) == 3)
precondition(p2Totals.outcome(.manualTypedMatch) == 1)
precondition(p2Totals.outcome(.diverged) == 1)
precondition(p2Totals.outcome(.unknown) == 1)
precondition(p2Totals.late == 2 && p2Totals.timingOpportunities == 5) // 3 shown + 1 timedOut + 1 typingCancelled
// Unshown outcomes MUST NEVER invent 0ms in keyToFirstShow!
let noCandSlice = bdP2.slices.first { $0.key.source == .none && $0.key.task == .completion && $0.key.language == .en }!
precondition(noCandSlice.metrics.keyToFirstShow.count == 0 && noCandSlice.metrics.keyToFirstShow.p50MS == nil)

// 7. Privacy invariant: sentinel test string and custom model filename NEVER appear in ANY saved file!
let savedFiles = try FileManager.default.contentsOfDirectory(at: tDir, includingPropertiesForKeys: nil)
for file in savedFiles where file.pathExtension == "json" {
    let raw = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    precondition(!raw.contains(sentinelText), "PRIVACY VIOLATION: sentinel text leaked into \(file.lastPathComponent)")
    precondition(!raw.contains("secret"), "PRIVACY VIOLATION: secret model name leaked into \(file.lastPathComponent)")
    precondition(!raw.contains("связь"), "PRIVACY VIOLATION: Cyrillic suggestion text leaked into \(file.lastPathComponent)")
    precondition(!raw.contains("hello"), "PRIVACY VIOLATION: Latin suggestion text leaked into \(file.lastPathComponent)")
}

// 8. Rollback compatibility: prediction-usage-v1.json remains 100% readable by 0.6.2 schema
let tV1URL = tDir.appendingPathComponent(PredictionUsageStore.filename)
let tV1JSON = try JSONSerialization.jsonObject(with: Data(contentsOf: tV1URL)) as! [[String: Any]]
precondition(tV1JSON.allSatisfy { Set($0.keys) == ["id", "version", "ru", "en"] })
let allowedV1CountKeys: Set<String> = ["shown", "accepted", "undone", "saved", "timed", "totalMS", "requests", "cycles", "latencyBins"]
for row in tV1JSON {
    for lang in ["ru", "en"] {
        let dict = row[lang] as! [String: Any]
        precondition(Set(dict.keys).isSubset(of: allowedV1CountKeys), "v1 schema must remain 0.6.2-compatible")
    }
}

// 9. Storage edge cases:
// 9a. Empty store
let emptyDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: emptyDir) }
let emptyStore = PredictionUsageStore(directory: emptyDir, build: Usage.Build(id: "empty-build", version: "0.6.2"))
let emptySnap = waitSnapshot(emptyStore)
precondition(emptySnap.builds.isEmpty && emptySnap.breakdown(for: "empty-build") == .unavailable)

// 9b. Legacy v1 format without p95 (and without any telemetry file)
let legacyDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: legacyDir) }
try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
let legacyJSON = #"[{"id":"old-061","version":"0.6.1","ru":{"shown":12,"accepted":3,"undone":0,"saved":14,"timed":12,"totalMS":960},"en":{"shown":0,"accepted":0,"undone":0,"saved":0,"timed":0,"totalMS":0}}]"#
try Data(legacyJSON.utf8).write(to: legacyDir.appendingPathComponent(PredictionUsageStore.filename))
let legacyStore = PredictionUsageStore(directory: legacyDir, build: Usage.Build(id: "new-062", version: "0.6.2"))
let legacySnap = waitSnapshot(legacyStore)
precondition(legacySnap.builds.count == 1 && legacySnap.builds[0].ru.p95MS == nil && legacySnap.builds[0].ru.meanMS == 80)
precondition(legacySnap.breakdown(for: "old-061") == .unavailable, "legacy period must report unavailable breakdown")

// 9c. Two concurrent writers to telemetry + v1
let concDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: concDir) }
let concBuild = Usage.Build(id: "conc-build", version: "0.6.2")
let writer1 = PredictionUsageStore(directory: concDir, build: concBuild)
let writer2 = PredictionUsageStore(directory: concDir, build: concBuild)
let tr1 = Telemetry.SessionTracker(store: writer1)
let tr2 = Telemetry.SessionTracker(store: writer2)
for i in 0..<25 {
    let o1 = tr1.beginOpportunity(task: .completion, trigger: .auto, language: .ru, profile: .baseline062, model: .none, keyUptime: Double(i))
    _ = tr1.recordShow(correlationID: o1, language: .ru, task: .completion, trigger: .auto,
                       attribution: Telemetry.Source.attribute([.frequencyDict])!, displayedSuffix: "абв",
                       shownUptime: Double(i) + 0.05, v1Language: .ru)
    let o2 = tr2.beginOpportunity(task: .nextWord, trigger: .auto, language: .en, profile: .baseline062, model: .none, keyUptime: Double(i))
    _ = tr2.recordShow(correlationID: o2, language: .en, task: .nextWord, trigger: .auto,
                       attribution: Telemetry.Source.attribute([.nextWordPhrases])!, displayedSuffix: "xyz",
                       shownUptime: Double(i) + 0.04, v1Language: .en)
}
_ = waitSnapshot(writer1)
let concSnap = waitSnapshot(writer2)
guard case let .available(concBD) = concSnap.breakdown(for: concBuild.id) else {
    fatalError("Concurrent writers must produce a consistent available breakdown")
}
precondition(concBD.totals().shown == 50)
precondition(concSnap.builds[0].ru.shown == 25 && concSnap.builds[0].en.shown == 25)

// 9d. Crash between writes: marks breakdown INCOMPLETE without guessing!
let crashDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: crashDir) }
let crashBuild = Usage.Build(id: "crash-build", version: "0.6.2")
let crashStore = PredictionUsageStore(directory: crashDir, build: crashBuild)
let crashTracker = Telemetry.SessionTracker(store: crashStore)
let c1 = crashTracker.beginOpportunity(task: .completion, trigger: .auto, language: .ru, profile: .baseline062, model: .none, keyUptime: 1.0)
_ = crashTracker.recordShow(correlationID: c1, language: .ru, task: .completion, trigger: .auto,
                            attribution: Telemetry.Source.attribute([.personalTerm])!, displayedSuffix: "ест",
                            shownUptime: 1.03, v1Language: .ru)
_ = waitSnapshot(crashStore)
// Simulate crash right after v1 write, before telemetry write!
crashStore.simulateCrashBeforeTelemetryWrite = true
let c2 = crashTracker.beginOpportunity(task: .completion, trigger: .auto, language: .ru, profile: .baseline062, model: .none, keyUptime: 2.0)
_ = crashTracker.recordShow(correlationID: c2, language: .ru, task: .completion, trigger: .auto,
                            attribution: Telemetry.Source.attribute([.personalTerm])!, displayedSuffix: "ест",
                            shownUptime: 2.04, v1Language: .ru)
let crashedSnap = waitSnapshot(crashStore)
precondition(crashedSnap.builds[0].ru.shown == 2, "v1 must still contain both shows")
guard case let .incomplete(crashedBD) = crashedSnap.breakdown(for: crashBuild.id) else {
    fatalError("Crash between writes MUST mark breakdown as incomplete")
}
precondition(crashedBD.totals().shown == 1, "must NOT guess or fabricate the missing show")

// 9e. Invalid values in telemetry file -> rejected without corrupting v1
let invalidTelDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: invalidTelDir) }
let invStore = PredictionUsageStore(directory: invalidTelDir, build: Usage.Build(id: "inv-b", version: "0.6.2"))
invStore.record(.shown(latencyMS: 42), language: .ru)
_ = waitSnapshot(invStore)
let invTelURL = invalidTelDir.appendingPathComponent(PredictionUsageStore.breakdownFilename)
let badTelemetry = Data(#"{"schemaVersion":1,"periods":[{"periodID":"inv-b","version":"0.6.2","incomplete":false,"v1RU":{"shown":-5,"accepted":0,"undone":0,"saved":0,"requests":0,"cycles":0},"v1EN":{"shown":0,"accepted":0,"undone":0,"saved":0,"requests":0,"cycles":0},"slices":[],"crossSourceAccepts":[]}]}"#.utf8)
try badTelemetry.write(to: invTelURL)
let invSnap = waitSnapshot(invStore)
precondition(invSnap.builds.count == 1 && invSnap.builds[0].ru.shown == 1, "v1 stays readable when telemetry has invalid values")
precondition(invSnap.breakdown(for: "inv-b") == .corrupted)
let preservedBad = try Data(contentsOf: invTelURL)
precondition(preservedBad == badTelemetry, "invalid telemetry file must be preserved untouched")

// 9f. Corrupted telemetry file -> v1 remains usable & typing/recording never disrupted
try Data("{broken json".utf8).write(to: invTelURL)
invStore.record(.shown(latencyMS: 55), language: .ru)
let corruptSnap = waitSnapshot(invStore)
precondition(corruptSnap.builds[0].ru.shown == 2, "v1 updates continue cleanly even when telemetry file is corrupted")
precondition(corruptSnap.breakdown(for: "inv-b") == .corrupted)

// 10. discardActive() drops an opportunity cleanly (e.g. Keyboop's own preview box) without emitting v1 or telemetry events
let discardDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: discardDir) }
let discardStore = PredictionUsageStore(directory: discardDir, build: Usage.Build(id: "discard-build", version: "0.6.2"))
let discardTracker = Telemetry.SessionTracker(store: discardStore)
let dOpp = discardTracker.beginOpportunity(task: .completion, trigger: .manual, language: .ru,
                                           profile: .baseline062, model: .none, keyUptime: 1.0)
discardTracker.recordManualRequest(correlationID: dOpp, language: .ru, v1Language: .ru)
discardTracker.discardActive()
discardTracker.recordDismissEsc(correlationID: dOpp)
discardTracker.recordUnshownOutcome(.typingCancelled, correlationID: dOpp, isLate: true)
let discardSnap = waitSnapshot(discardStore)
precondition(discardSnap.builds.isEmpty && discardSnap.breakdown(for: "discard-build") == .unavailable,
             "discardActive() must prevent any v1 or telemetry writes")

// 11. Non-blocking keystroke-path overhead benchmark (zero synchronous I/O on caller thread)
let benchDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: benchDir) }
let benchStore = PredictionUsageStore(directory: benchDir, build: Usage.Build(id: "bench-build", version: "0.6.2"))
let benchTracker = Telemetry.SessionTracker(store: benchStore)
let benchStart = ProcessInfo.processInfo.systemUptime
for i in 0..<200 {
    let cid = benchTracker.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                            profile: .baseline062, model: .none, keyUptime: Double(i))
    _ = benchTracker.recordShow(correlationID: cid, language: .ru, task: .completion, trigger: .auto,
                                attribution: Telemetry.Source.attribute([.frequencyDict])!,
                                displayedSuffix: "ение", shownUptime: Double(i) + 0.02, v1Language: .ru)
    benchTracker.recordFocusLossOrSilence()
}
let benchElapsedMS = (ProcessInfo.processInfo.systemUptime - benchStart) * 1000
precondition(benchElapsedMS < 100, "200 telemetry cycles must enqueue non-blockingly on input thread (\(benchElapsedMS) ms)")
_ = waitSnapshot(benchStore)
print(String(format: "PASS: Task 1.2 telemetry lifecycle, multi-source, cross-period undo, storage edge cases, privacy (200 ops queued in %.2f ms)", benchElapsedMS))

// MARK: - Stage 4.5 Section 14: Real ExperimentProfile, per-1k-char denominator, stability metrics & A/B isolation
do {
    let suiteName = "KeyboopTelemetryProfileTests." + UUID().uuidString
    let testDefaults = UserDefaults(suiteName: suiteName)!
    defer { testDefaults.removePersistentDomain(forName: suiteName) }

    // 1. ExperimentProfile.resolve MUST reflect actual active policy mode (never hardcoded baseline062).
    precondition(Telemetry.ExperimentProfile.resolve(defaults: testDefaults, environment: [:]) == .baseline062)
    precondition(Telemetry.ExperimentProfile.resolve(defaults: testDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "weightedConfidence"
    ]) == .weightedConfidence)
    precondition(Telemetry.ExperimentProfile.resolve(defaults: testDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unifiedRanker"
    ]) == .unifiedRanker)
    precondition(Telemetry.ExperimentProfile.resolve(defaults: testDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unifiedRanker",
        "KEYBOOP_PREDICTION_ENABLE_MORPHOLOGY": "0"
    ]) == .unifiedNoMorph)
    precondition(Telemetry.ExperimentProfile.resolve(defaults: testDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unifiedRanker",
        "KEYBOOP_PREDICTION_ENABLE_UTILITY": "false"
    ]) == .unifiedNoUtility)

    let cfg = Telemetry.ExperimentConfigSnapshot.resolve(
        defaults: testDefaults,
        environment: [
            "KEYBOOP_PREDICTION_POLICY_MODE": "unifiedRanker",
            "KEYBOOP_PREDICTION_EXPERIMENT_ID": "ab-exp-45"
        ]
    )
    precondition(cfg.policyMode == "unified-ranker" && cfg.experimentID == "ab-exp-45" && cfg.algorithmVersion == "stage4.6")

    // 2. Application Support isolation: dev & custom experimental bundle IDs NEVER touch production "Keyboop".
    precondition(PredictionUsageStore.appSupportFolderName(bundleID: "ru.keyboop.app", environment: [:]) == "Keyboop")
    precondition(PredictionUsageStore.appSupportFolderName(bundleID: "ru.keyboop.app.dev", environment: [:]) == "Keyboop-Dev")
    precondition(PredictionUsageStore.appSupportFolderName(bundleID: "ru.keyboop.app.stage46",
        environment: ["KEYBOOP_DATA_DIR_NAME": "Keyboop"]) == "Keyboop-ru.keyboop.app.stage46")
    precondition(PredictionUsageStore.appSupportFolderName(bundleID: "ru.keyboop.app.exp1", environment: [:]) == "Keyboop-ru.keyboop.app.exp1")

    // 3. Per-1,000-char denominator (typed + accepted - undone) and stability metrics (replacements, staleIgnored, cancels)
    //    while keeping prediction-usage-v1.json 100% backward compatible!
    let isoDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: isoDir) }
    let isoStore = PredictionUsageStore(directory: isoDir, build: Usage.Build(id: "sec14-build", version: "0.6.2"))
    let isoTracker = Telemetry.SessionTracker(store: isoStore)

    // Record 995 physical typed RU chars + 1 accepted 6-char suggestion (saved=5, inserted=6 -> effective=1001? Wait: let's test undo subtraction too!)
    isoTracker.recordTypedCharacters(count: 994, language: .ru)
    let c1 = isoTracker.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                         profile: .unifiedRanker, model: .builtInQwen3_0_6B, keyUptime: 10.0)
    _ = isoTracker.recordShow(correlationID: c1, language: .ru, task: .completion, trigger: .auto,
                              attribution: Telemetry.Source.attribute([.frequencyDict])!,
                              displayedSuffix: "ение", shownUptime: 10.05, v1Language: .ru)
    let tok1 = isoTracker.recordAcceptConfirmed(correlationID: c1, saved: 5, acceptedUptime: 10.2, v1Language: .ru)
    precondition(tok1 != nil)

    // Record a second accept that gets undone immediately (its chars must be excluded from denominator!).
    let c2 = isoTracker.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                         profile: .unifiedRanker, model: .builtInQwen3_0_6B, keyUptime: 11.0)
    _ = isoTracker.recordShow(correlationID: c2, language: .ru, task: .completion, trigger: .auto,
                              attribution: Telemetry.Source.attribute([.localModel])!,
                              displayedSuffix: "связь", shownUptime: 11.08, v1Language: .ru)
    let tok2 = isoTracker.recordAcceptConfirmed(correlationID: c2, saved: 4, acceptedUptime: 11.2, v1Language: .ru)!
    _ = isoTracker.recordUndo(token: tok2, undoUptime: 11.5)

    // Record stability metrics (1 replacement, 2 staleIgnored, 3 cancels).
    let stabKey = Telemetry.SliceKey(language: .ru, task: .completion, trigger: .auto,
                                     source: .localModel, profile: .unifiedRanker, model: .builtInQwen3_0_6B)
    isoTracker.recordStability(key: stabKey, replacements: 1, staleIgnored: 2, cancels: 3)

    let snap = waitSnapshot(isoStore)
    guard case let .available(period) = snap.breakdown(for: "sec14-build") else {
        preconditionFailure("Expected available breakdown for sec14-build")
    }
    // Denominator: 994 typed + 6 accepted (saved 5 + 1) + 5 accepted (saved 4 + 1) - 5 undone = 1000 effective chars!
    precondition(period.effectiveChars(for: .ru) == 1000, "Expected 1000 effective RU chars, got \(period.effectiveChars(for: .ru))")
    precondition(abs((period.showsPer1kChars(for: .ru) ?? -1) - 2.0) < 1e-6, "Expected 2.0 shows/1k chars")
    let localSlice = period.slices.first(where: { $0.key == stabKey })?.metrics
    precondition(localSlice?.replacements == 1 && localSlice?.staleIgnored == 2 && localSlice?.cancels == 3,
                 "Stability metrics should persist cleanly")
    // Verify prediction-usage-v1.json still decodes cleanly via legacy PredictionUsageStore.read!
    let v1Rows = try PredictionUsageStore.read(isoDir.appendingPathComponent(PredictionUsageStore.filename))
    precondition(v1Rows.count == 1 && v1Rows[0].ru.shown == 2 && v1Rows[0].ru.accepted == 2 && v1Rows[0].ru.undone == 1)
    print("PASS: Stage 4.5 Section 14 telemetry profile, per-1k-char denominator, stability metrics & A/B isolation")
}

// MARK: - Stage 4.6: Effective experiment config, aliases, model resolution & per-period isolation
do {
    let suiteName = "KeyboopStage46ConfigTests." + UUID().uuidString
    let cfgDefaults = UserDefaults(suiteName: suiteName)!
    defer { cfgDefaults.removePersistentDomain(forName: suiteName) }

    // Old and new launch-parameter spellings resolve to the same profile and canonical policy.
    precondition(Telemetry.ExperimentProfile.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker"
    ]) == .unifiedRanker)
    precondition(Telemetry.ExperimentProfile.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unifiedRanker"
    ]) == .unifiedRanker)
    precondition(Telemetry.ExperimentProfile.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "weighted-confidence"
    ]) == .weightedConfidence)
    precondition(Telemetry.ExperimentProfile.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "hybrid-s2comp-s4next"
    ]).rawValue == "hybrid-s2comp-s4next")
    precondition(Telemetry.ExperimentProfile.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unknown-mode"
    ]) == .baseline062)

    let oldSpelling = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unifiedRanker",
        "KEYBOOP_PREDICTION_EXPERIMENT_ID": "ab-exp-46"
    ])
    let newSpelling = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker",
        "KEYBOOP_PREDICTION_EXPERIMENT_ID": "ab-exp-46"
    ])
    precondition(oldSpelling == newSpelling && newSpelling.policyMode == "unified-ranker")
    let hybridCfg = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "hybrid-s2comp-s4next"
    ])
    precondition(hybridCfg.policyMode == "hybrid-s2comp-s4next")
    let guarded = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [:],
        bundleID: "ru.keyboop.app.stage46")
    precondition(guarded.algorithmVersion == "stage4.6-pilot" && guarded.policyMode == "legacy")
    precondition(Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "hybridS2CompS4Next"
    ]) == hybridCfg)
    precondition(Telemetry.ExperimentProfile.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker-nomorph"
    ]) == .baseline062)
    let unknownCfg = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "future-unknown-mode"
    ])
    precondition(unknownCfg.policyMode == "legacy"
                 && unknownCfg.confidenceProfileID == "legacy-qwen3-0.6b-base")

    // Effective default model is qwen3-0.6b-base; qwen3-1.7b-base and its verified GGUF hash are recognized.
    let defaultModelCfg = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker"
    ])
    precondition(defaultModelCfg.confidenceProfileID == "calibrated-qwen3-0.6b-base")
    cfgDefaults.set(true, forKey: "predictiveLocalModelEnabled")
    let defaultEnabledCfg = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker"
    ])
    precondition(defaultEnabledCfg.modelCategory == .builtInQwen3_0_6B)

    cfgDefaults.set("qwen3-1.7b-base", forKey: "predictionModelID")
    let qwen17Cfg = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker"
    ])
    precondition(qwen17Cfg.confidenceProfileID == "calibrated-qwen3-1.7b-base"
                 && qwen17Cfg.modelCategory.rawValue == "qwen3-1.7b-base")

    let qwen17Hash = "gguf-97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9"
    cfgDefaults.set(qwen17Hash, forKey: "predictionModelID")
    let qwen17HashCfg = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker"
    ])
    precondition(qwen17HashCfg.confidenceProfileID == "calibrated-qwen3-1.7b-base"
                 && qwen17HashCfg.modelCategory.rawValue == "qwen3-1.7b-base")
    let qwen17HashData = try JSONEncoder().encode(qwen17HashCfg)
    precondition(!String(decoding: qwen17HashData, as: UTF8.self).contains("97a4219d"),
                 "recognized model hash must not be persisted verbatim")

    // External server enabled forces legacy profile/policy regardless of requested experiment mode.
    cfgDefaults.set(true, forKey: "predictionExternalServer")
    precondition(Telemetry.ExperimentProfile.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "unifiedRanker"
    ]) == .baseline062)
    let externalCfg = Telemetry.ExperimentConfigSnapshot.resolve(defaults: cfgDefaults, environment: [
        "KEYBOOP_PREDICTION_POLICY_MODE": "hybrid-s2comp-s4next"
    ])
    precondition(externalCfg.policyMode == "legacy"
                 && externalCfg.confidenceProfileID == "legacy-baseline"
                 && externalCfg.modelCategory == .externalServer)
    print("PASS: Stage 4.6 profile aliases, unknown/external fallback and model recognition")
}

// Persist effective ExperimentConfigSnapshot per period and split same-binary periods on
// experiment id / model / policy switches while keeping undo routing and aggregate privacy.
do {
    let suiteName = "KeyboopStage46PeriodTests." + UUID().uuidString
    let periodDefaults = UserDefaults(suiteName: suiteName)!
    defer { periodDefaults.removePersistentDomain(forName: suiteName) }

    let sepDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: sepDir) }
    let sepBuild = Usage.Build(id: "stage46-build", version: "0.6.2")
    let sentinel = "SENTINEL_STAGE46_SECRET_TEXT_42"
    let qwen17Hash = "gguf-97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9"
    let emptyEnv: [String: String] = [:]

    func configure(experiment: String, model: String, policy: String) {
        periodDefaults.set(experiment, forKey: "keyboop.local.predictionExperimentID")
        periodDefaults.set(model, forKey: "predictionModelID")
        periodDefaults.set(policy, forKey: "keyboop.local.predictionPolicyMode")
        periodDefaults.set(true, forKey: "predictiveLocalModelEnabled")
    }

    // Period A: exp-A, default model, unified ranker.
    configure(experiment: "exp-A", model: "qwen3-0.6b-base", policy: "unified-ranker")
    let cfgA = Telemetry.ExperimentConfigSnapshot.resolve(defaults: periodDefaults, environment: emptyEnv)
    let storeA = PredictionUsageStore(directory: sepDir, build: sepBuild,
                                      defaults: periodDefaults, environment: emptyEnv)
    let trackerA = Telemetry.SessionTracker(store: storeA)
    let oppA = trackerA.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                         profile: .unifiedRanker, model: .builtInQwen3_0_6B, keyUptime: 10.0)
    precondition(trackerA.recordShow(correlationID: oppA, language: .ru, task: .completion, trigger: .auto,
                                     attribution: Telemetry.Source.attribute([.frequencyDict])!,
                                     displayedSuffix: sentinel, shownUptime: 10.05, v1Language: .ru))
    let tokenA = trackerA.recordAcceptConfirmed(correlationID: oppA, saved: 4,
                                                acceptedUptime: 10.2, v1Language: .ru)
    precondition(tokenA != nil)

    // Period B: reopens the SAME binary with a different experiment id and model (verified GGUF hash alias).
    configure(experiment: "exp-B", model: qwen17Hash, policy: "unified-ranker")
    let cfgB = Telemetry.ExperimentConfigSnapshot.resolve(defaults: periodDefaults, environment: emptyEnv)
    let storeB = PredictionUsageStore(directory: sepDir, build: sepBuild,
                                      defaults: periodDefaults, environment: emptyEnv)
    let trackerB = Telemetry.SessionTracker(store: storeB)
    let oppB = trackerB.beginOpportunity(task: .nextWord, trigger: .auto, language: .en,
                                         profile: .unifiedRanker, model: .builtInQwen3_1_7B, keyUptime: 20.0)
    precondition(trackerB.recordShow(correlationID: oppB, language: .en, task: .nextWord, trigger: .auto,
                                     attribution: Telemetry.Source.attribute([.nextWordPhrases])!,
                                     displayedSuffix: "answer", shownUptime: 20.05, v1Language: .en))

    // Undo from period A arrives after period B started: it must amend period A, not period B.
    precondition(trackerA.recordUndo(token: tokenA!, undoUptime: 10.5))
    _ = waitSnapshot(storeA)
    _ = waitSnapshot(storeB)
    var sepSnap = waitSnapshot(storeB)
    precondition(sepSnap.builds.count == 2)
    precondition(sepSnap.builds[0].id == "stage46-build#2" && sepSnap.builds[1].id == sepBuild.id)
    precondition(sepSnap.builds[0].ru == Usage.Counts() && sepSnap.builds[0].en.shown == 1)
    precondition(sepSnap.builds[1].ru.shown == 1 && sepSnap.builds[1].ru.accepted == 1
                 && sepSnap.builds[1].ru.undone == 1 && sepSnap.builds[1].ru.saved == 0)
    guard case let .available(periodA) = sepSnap.breakdown(for: sepBuild.id),
          case let .available(periodB) = sepSnap.breakdown(for: "\(sepBuild.id)#2") else {
        fatalError("Both switched experiment periods must be available")
    }
    precondition(periodA.experimentConfig == cfgA && cfgA.experimentID == "exp-A"
                 && cfgA.policyMode == "unified-ranker"
                 && cfgA.confidenceProfileID == "calibrated-qwen3-0.6b-base")
    precondition(periodB.experimentConfig == cfgB && cfgB.experimentID == "exp-B"
                 && cfgB.policyMode == "unified-ranker"
                 && cfgB.confidenceProfileID == "calibrated-qwen3-1.7b-base"
                 && cfgB.modelCategory == .builtInQwen3_1_7B)
    precondition(periodA.totals().shown == 1 && periodA.totals().accepted == 1
                 && periodA.totals().undone == 1 && periodA.totals().saved == 0)
    precondition(periodB.totals().shown == 1 && periodB.totals().accepted == 0)
    precondition(periodB.slices.first(where: { $0.metrics.shown == 1 })?.key.profile == .baseline062,
                 "English fallback should report its actual policy in the shown slice")

    // Period C: same experiment id and model, policy switch only -> third distinct period.
    configure(experiment: "exp-B", model: qwen17Hash, policy: "hybrid-s2comp-s4next")
    let cfgC = Telemetry.ExperimentConfigSnapshot.resolve(defaults: periodDefaults, environment: emptyEnv)
    precondition(cfgC.policyMode == "hybrid-s2comp-s4next" && cfgC.experimentID == "exp-B")
    let storeC = PredictionUsageStore(directory: sepDir, build: sepBuild,
                                      defaults: periodDefaults, environment: emptyEnv)
    let trackerC = Telemetry.SessionTracker(store: storeC)
    let oppC = trackerC.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                         profile: .hybridS2CompS4Next, model: .builtInQwen3_1_7B, keyUptime: 30.0)
    precondition(trackerC.recordShow(correlationID: oppC, language: .ru, task: .completion, trigger: .auto,
                                     attribution: Telemetry.Source.attribute([.localModel])!,
                                     displayedSuffix: sentinel, shownUptime: 30.05, v1Language: .ru))
    sepSnap = waitSnapshot(storeC)
    precondition(sepSnap.builds.count == 3)
    precondition(sepSnap.builds[0].id == "stage46-build#3" && sepSnap.builds[0].ru.shown == 1)
    guard case let .available(periodC) = sepSnap.breakdown(for: "stage46-build#3") else {
        fatalError("Policy-switch period must be available")
    }
    precondition(periodC.experimentConfig == cfgC && periodC.totals().shown == 1)
    guard case let .available(periodBAfter) = sepSnap.breakdown(for: "stage46-build#2") else {
        fatalError("Earlier experiment period must stay unchanged")
    }
    precondition(periodBAfter.experimentConfig == cfgB && periodBAfter.totals().shown == 1
                 && periodBAfter.v1EN.shown == 1)

    // Reopening the same binary with the same effective config resumes period C; no fourth period.
    let storeC2 = PredictionUsageStore(directory: sepDir, build: sepBuild,
                                       defaults: periodDefaults, environment: emptyEnv)
    let trackerC2 = Telemetry.SessionTracker(store: storeC2)
    let oppC2 = trackerC2.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                           profile: .hybridS2CompS4Next, model: .builtInQwen3_1_7B, keyUptime: 31.0)
    precondition(trackerC2.recordShow(correlationID: oppC2, language: .ru, task: .completion, trigger: .auto,
                                      attribution: Telemetry.Source.attribute([.localModel])!,
                                      displayedSuffix: sentinel, shownUptime: 31.05, v1Language: .ru))
    sepSnap = waitSnapshot(storeC2)
    precondition(sepSnap.builds.count == 3 && sepSnap.builds[0].id == "stage46-build#3"
                 && sepSnap.builds[0].ru.shown == 2)
    guard case let .available(periodCResumed) = sepSnap.breakdown(for: "stage46-build#3") else {
        fatalError("Resumed period must be available")
    }
    precondition(periodCResumed.experimentConfig == cfgC && periodCResumed.totals().shown == 2)
    let mixed = trackerC2.beginOpportunity(task: .nextWord, trigger: .auto, language: .other,
        profile: .hybridS2CompS4Next, model: .none, keyUptime: 32.0)
    trackerC2.recordUnshownOutcome(.noCandidate, correlationID: mixed, isLate: false, language: .mixed)
    guard case let .available(updatedC) = waitSnapshot(storeC2).breakdown(for: "stage46-build#3") else {
        fatalError("Lost hybrid period")
    }
    precondition(updatedC.slices.contains { $0.key.language == .mixed && $0.key.profile == .baseline062 },
                 "Unshown mixed input must use the legacy fallback")
    precondition(updatedC.slices.contains { $0.key.task == .completion && $0.key.profile == .weightedConfidence },
                 "Hybrid completion must identify Stage 2 in its slice")

    // Aggregate privacy: no raw suggestion text, and the recognized model hash never appears verbatim.
    let savedFiles = try FileManager.default.contentsOfDirectory(at: sepDir, includingPropertiesForKeys: nil)
    for file in savedFiles where file.pathExtension == "json" {
        let raw = String(decoding: try Data(contentsOf: file), as: UTF8.self)
        precondition(!raw.contains(sentinel), "PRIVACY VIOLATION: raw text leaked into \(file.lastPathComponent)")
        precondition(!raw.contains("97a4219d"), "PRIVACY VIOLATION: model hash leaked into \(file.lastPathComponent)")
    }
    let v1JSON = try JSONSerialization.jsonObject(
        with: Data(contentsOf: sepDir.appendingPathComponent(PredictionUsageStore.filename))) as! [[String: Any]]
    precondition(v1JSON.allSatisfy { Set($0.keys) == ["id", "version", "ru", "en"] })

    // Old telemetry format without experimentConfig stays readable.
    let oldTelemetry = Data(#"{"schemaVersion":1,"periods":[{"periodID":"old-format","version":"0.6.1","incomplete":false,"v1RU":{"shown":1,"accepted":0,"undone":0,"saved":0,"requests":0,"cycles":0},"v1EN":{"shown":0,"accepted":0,"undone":0,"saved":0,"requests":0,"cycles":0},"slices":[],"crossSourceAccepts":[]}]}"#.utf8)
    let oldURL = sepDir.appendingPathComponent("old-telemetry.json")
    try oldTelemetry.write(to: oldURL)
    let oldArchive = try PredictionUsageStore.readTelemetry(oldURL)
    precondition(oldArchive.periods.count == 1 && oldArchive.periods[0].experimentConfig == nil)
    print("PASS: Stage 4.6 per-period config persistence, A/B/C separation, undo routing and privacy")
}
