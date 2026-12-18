import Foundation

private func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #file, line: UInt = #line) {
    if !condition() {
        fputs("FAIL (\(file):\(line)): \(message)\n", stderr)
        exit(1)
    }
}

private func approx(_ a: Double?, _ b: Double, eps: Double = 1e-6) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= eps
}

// MARK: - 1. Exact Reference Math (Task 1.4 Specification)

func testReferenceNetSavingsMath() {
    // 100-char target, two confirmed insertions (len 6 and len 4 incl. spaces),
    // 2nd immediately undone, 1 manual trigger, 1 candidate switch:
    // 5 + 3 - 3 - 1 - 1 = 3 saved actions = 30.0 per 1,000 chars.
    var ledger = V2NetSavingsLedger()
    ledger.recordShow()
    let saved1 = ledger.recordConfirmedInsertion(length: 6)
    check(saved1 == 5, "len 6 insertion should save 5 actions, got \(saved1)")

    ledger.recordShow()
    let saved2 = ledger.recordConfirmedInsertion(length: 4)
    check(saved2 == 3, "len 4 insertion should save 3 actions, got \(saved2)")

    ledger.recordRapidUndo(savedToReverse: saved2)
    ledger.recordManualTrigger()
    ledger.recordCandidateSwitch()

    check(ledger.confirmedInsertions == 2, "expected 2 confirmed insertions")
    check(ledger.rapidUndos == 1, "expected 1 rapid undo")
    check(ledger.manualTriggers == 1, "expected 1 manual trigger")
    check(ledger.candidateSwitches == 1, "expected 1 candidate switch")
    check(ledger.netSavings == 3, "expected netSavings == 3, got \(ledger.netSavings)")
    check(approx(ledger.netSavingsPer1000Chars(targetChars: 100), 30.0),
          "expected 30.0 per 1,000 chars, got \(String(describing: ledger.netSavingsPer1000Chars(targetChars: 100)))")
    check(approx(ledger.netSavingsPer100Shows, 150.0),
          "expected 150.0 per 100 shows, got \(String(describing: ledger.netSavingsPer100Shows))")
}

// MARK: - 2. Zero Denominators & Negative Net Savings

func testZeroDenominatorsAndNegativeNetSavings() {
    let empty = V2NetSavingsLedger()
    check(empty.netSavings == 0, "empty ledger netSavings should be 0")
    check(empty.netSavingsPer100Shows == nil, "0 shows should yield nil per-100-shows (no NaN/Inf)")
    check(empty.netSavingsPer1000Chars(targetChars: 0) == nil, "0 target chars should yield nil per-1000-chars")

    var negative = V2NetSavingsLedger()
    negative.recordShow()
    negative.recordShow()
    negative.recordManualTrigger()
    negative.recordManualTrigger()
    negative.recordCandidateSwitch()
    check(negative.netSavings == -3, "expected negative netSavings == -3, got \(negative.netSavings)")
    check(approx(negative.netSavingsPer1000Chars(targetChars: 100), -30.0),
          "expected -30.0 per 1,000 chars")
    check(approx(negative.netSavingsPer100Shows, -150.0),
          "expected -150.0 per 100 shows")

    let emptyStrat = V2StratifiedMetrics(group: "empty")
    check(emptyStrat.candidateAvailabilityPercent == nil, "0 positives -> nil candidate availability")
    check(emptyStrat.top1Percent == nil, "0 positives -> nil top1")
    check(emptyStrat.hit3Percent == nil, "0 positives -> nil hit3")
    check(emptyStrat.coveragePercent == nil, "0 positives -> nil coverage")
    check(emptyStrat.precisionAmongShownPercent == nil, "0 shown -> nil precision")
    check(emptyStrat.potentialSavedPerPosition == nil, "0 positives -> nil potentialSavedPerPosition")
    check(emptyStrat.simLookupP50MS == nil && emptyStrat.simLookupP95MS == nil && emptyStrat.simLookupP99MS == nil,
          "empty latencies -> nil percentiles")
    check(emptyStrat.lateRatePercent == nil && emptyStrat.cancelRatePercent == nil,
          "0 opportunities/requests -> nil late/cancel rates")
}

// MARK: - 3. Multi-Word Acceptance

func testMultiWordAcceptance() {
    // Full visible phrase acceptance: "обратную связь " -> len 15 -> 14 saved actions.
    let target = "Спасибо за обратную связь завтра"
    let startOffset = "Спасибо за ".count
    let phraseMatch = V2AcceptanceMatcher.match(suggestion: "обратную связь", in: target, at: startOffset, mode: .visiblePhrase)
    check(phraseMatch?.insertion == "обратную связь ", "expected full phrase + trailing space, got \(String(describing: phraseMatch))")
    check(phraseMatch?.savedActions == 14, "expected 14 saved actions, got \(String(describing: phraseMatch?.savedActions))")
    check(phraseMatch?.advanceChars == 15, "expected advance 15 chars")

    // Word-by-word acceptance: first word "обратную " (len 9 -> 8 saved), remainder "связь" -> "связь " (len 6 -> 5 saved), total 13.
    let word1 = V2AcceptanceMatcher.match(suggestion: "обратную связь", in: target, at: startOffset, mode: .word)
    check(word1?.insertion == "обратную ", "expected first word + space")
    check(word1?.savedActions == 8, "expected 8 saved for first word")
    check(word1?.remainder == "связь", "expected remainder 'связь'")
    let word2 = V2AcceptanceMatcher.match(suggestion: word1!.remainder, in: target, at: startOffset + word1!.advanceChars, mode: .word)
    check(word2?.insertion == "связь ", "expected second word + space")
    check(word2?.savedActions == 5, "expected 5 saved for second word")
    check((word1!.savedActions + word2!.savedActions) == 13, "word-by-word total should be 13")

    // Punctuation boundary: target ends with comma (no trailing space after word) -> only word chars saved minus 1.
    let punctTarget = "Спасибо за связь, коллеги"
    let punctMatch = V2AcceptanceMatcher.match(suggestion: "связь", in: punctTarget, at: "Спасибо за ".count, mode: .word)
    check(punctMatch?.insertion == "связь", "should not claim trailing space before comma")
    check(punctMatch?.savedActions == 4, "5 chars - 1 accept = 4 saved")
    check(punctMatch?.advanceChars == 5, "advance only 5 chars before comma")

    // Partial prefix must NEVER match a longer target word ("связ" vs "связь").
    let partial = V2AcceptanceMatcher.match(suggestion: "связ", in: punctTarget, at: "Спасибо за ".count, mode: .word)
    check(partial == nil, "partial prefix must never match a longer target word")
}

// MARK: - 4. Skipped-Span Non-Double-Counting

func testSkippedSpanNonDoubleCounting() {
    let target = "Приветствие всем коллегам."
    // Overlapping prefix positions covering the same target word "Приветствие":
    let positions: [V2Position] = [
        V2Position(id: "ov-0", familyID: "fam-ov", docID: "doc-ov", split: "dev", language: "ru", domain: "work",
                   task: .completion, abstainKind: nil, leftContext: "При", prefix: "При", expected: "ветствие",
                   acceptableAlternatives: [], phenomena: [], sequenceID: "seq-ov", stepIndex: 0,
                   caretOffset: 3, targetSpan: [3, 11], rightText: nil, fieldContext: nil),
        V2Position(id: "ov-1", familyID: "fam-ov", docID: "doc-ov", split: "dev", language: "ru", domain: "work",
                   task: .completion, abstainKind: nil, leftContext: "Прив", prefix: "Прив", expected: "етствие",
                   acceptableAlternatives: [], phenomena: [], sequenceID: "seq-ov", stepIndex: 1,
                   caretOffset: 4, targetSpan: [4, 11], rightText: nil, fieldContext: nil),
        V2Position(id: "ov-2", familyID: "fam-ov", docID: "doc-ov", split: "dev", language: "ru", domain: "work",
                   task: .completion, abstainKind: nil, leftContext: "Приве", prefix: "Приве", expected: "тствие",
                   acceptableAlternatives: [], phenomena: [], sequenceID: "seq-ov", stepIndex: 2,
                   caretOffset: 5, targetSpan: [5, 11], rightText: nil, fieldContext: nil),
    ]
    let passage = V2Passage(sequenceID: "seq-ov", docID: "doc-ov", familyID: "fam-ov", split: "dev",
                            language: "ru", domain: "work", fullTargetText: target,
                            positionIDs: ["ov-0", "ov-1", "ov-2"], replayEligible: true)

    // Stubbed predictor that always knows "Приветствие" for any prefix of it.
    let index = WordCompletionIndex(words: ["приветствие"], frequencies: ["приветствие": 1000])
    let next = NextWordIndex(one: [:], two: [:])
    let replay = V2SequentialReplay.replayPassage(passage, positions: positions, index: index, next: next, speed: .ideal)

    // Accepting "ветствие " at offset 3 (len 9 -> 8 saved) advances caret to 12,
    // so overlapping steps at caret 4 and caret 5 MUST be skipped (2 skipped spans, 1 accept, 8 saved).
    check(replay.accepted == 1, "expected exactly 1 accept for overlapping prefixes, got \(replay.accepted)")
    check(replay.skippedSpans == 2, "expected 2 skipped overlapping spans, got \(replay.skippedSpans)")
    check(replay.ledger.netSavings == 8, "expected 8 saved actions (len 9 incl. space - 1), got \(replay.ledger.netSavings)")
}

// MARK: - 5. Boundary Timing (<120ms, ==120ms, >120ms) & Typing Continuation

func testBoundaryTimingAndTypingContinuation() {
    let index = WordCompletionIndex(words: ["предложение"], frequencies: ["предложение": 1000])
    let next = NextWordIndex(one: [:], two: [:])

    // Case A: 119ms (< 120ms wait threshold) -> debounce has NOT fired before key at 119ms.
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.5)
        sim.seedBuffer("пре")
        sim.typeCharacter("д", atMS: 0) // buffer "пред", debounce scheduled for 120ms
        sim.advanceClock(toMS: 119)
        check(sim.visibleSuggestion == nil, "at 119ms (< 120ms) suggestion must NOT be shown yet")
        // Next key 'л' arrives at 119ms -> burst continues, original 120ms deadline preserved!
        sim.typeCharacter("л", atMS: 119)
        check(sim.lateCount == 1, "key at 119ms before 120ms threshold should count as late for pre-key state")
        check(sim.lateCount <= sim.totalOpportunities, "lateCount must never exceed totalOpportunities")
        sim.advanceClock(toMS: 120.5)
        check(sim.visibleSuggestion == "ожение", "burst-preserved debounce should fire at 120ms on 'предл' -> 'ожение', got \(String(describing: sim.visibleSuggestion))")
    }

    // Case B: 120ms (== 120ms exact threshold) -> key at exact 120ms arrives before compute finishes (120 + 0.5 > 120).
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.5)
        sim.seedBuffer("пре")
        sim.typeCharacter("д", atMS: 0) // debounce at 120ms
        sim.typeCharacter("л", atMS: 120) // exact boundary 120ms!
        check(sim.visibleSuggestion == nil, "at exact 120ms with lookupMS=0.5, pre-key suggestion did not finish before keystroke")
        check(sim.lateCount == 1, "exact 120ms boundary should count as late for pre-key state")
        sim.advanceClock(toMS: 120.5)
        check(sim.visibleSuggestion == "ожение", "updated lookup should finish at 120.5ms -> 'ожение'")
    }

    // Case C: 121ms (> 120ms threshold, 120 + 0.5 = 120.5 < 121) -> SHOWN in time, then typing continuation!
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.5)
        sim.seedBuffer("пре")
        sim.typeCharacter("д", atMS: 0)
        sim.advanceClock(toMS: 121)
        check(sim.visibleSuggestion == "ложение", "at 121ms (> 120.5ms) suggestion 'ложение' MUST be visible, got \(String(describing: sim.visibleSuggestion))")
        check(sim.ledger.shown == 1, "expected 1 impression")

        // Typing continuation: user types 'л' and 'о' matching "ложение" -> NOT aborted, same impression!
        sim.typeCharacter("л", atMS: 121)
        check(sim.visibleSuggestion == "ожение", "matching keystroke 'л' must continue suggestion to 'ожение', got \(String(describing: sim.visibleSuggestion))")
        check(sim.ledger.shown == 1, "typing continuation must NOT create a second impression")

        sim.typeCharacter("о", atMS: 181)
        check(sim.visibleSuggestion == "жение", "matching keystroke 'о' must continue suggestion to 'жение'")
        check(sim.ledger.shown == 1, "still 1 impression after 2nd matched char")

        // Diverging keystroke clears suggestion and starts new 120ms debounce.
        sim.typeCharacter("х", atMS: 241)
        check(sim.visibleSuggestion == nil, "diverging keystroke 'х' must clear visible suggestion")
    }
}

// MARK: - 6. Realistic Editor Scenarios (Mid-word pause, Backspace/Undo, Fast space, Field switch, Secure field)

func testRealisticEditorScenarios() {
    let index = WordCompletionIndex(words: ["предложение", "связь"], frequencies: ["предложение": 1000, "связь": 1000])
    let next = NextWordIndex(one: ["обратную": "связь"], two: ["за обратную": "связь"])

    // Mid-word pause: 60ms fast burst, then 250ms pause triggers suggestion.
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.2)
        sim.typeCharacter("п", atMS: 0)
        sim.typeCharacter("р", atMS: 60)
        sim.typeCharacter("е", atMS: 120)
        sim.typeCharacter("д", atMS: 180)
        sim.advanceClock(toMS: 430) // 250ms mid-word pause
        check(sim.visibleSuggestion == "ложение", "mid-word pause after fast typing should show 'ложение', got \(String(describing: sim.visibleSuggestion))")
    }

    // Backspace cancels pending lookup and invalidates visible suggestion; rapid undo within 2000ms reverses savings.
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.2)
        sim.seedBuffer("пре")
        sim.typeCharacter("д", atMS: 0)
        sim.backspace(atMS: 50) // cancels pending request before 120ms
        check(sim.cancelledCount == 1, "backspace during pending lookup must increment cancelledCount")
        sim.advanceClock(toMS: 200)
        check(sim.visibleSuggestion == nil, "cancelled lookup must not show after debounce")

        // Accept then rapid undo within 2000ms:
        sim.typeCharacter("д", atMS: 200)
        sim.advanceClock(toMS: 350)
        check(sim.visibleSuggestion == "ложение", "should show 'ложение'")
        let accepted = sim.accept(mode: .word, atMS: 360)
        check(accepted == "ложение ", "expected accepted 'ложение '")
        check(sim.ledger.netSavings == 7, "expected 7 saved actions before undo")
        sim.rapidUndo(atMS: 1500) // 1140ms <= 2000ms undo window
        check(sim.ledger.rapidUndos == 1 && sim.ledger.netSavings == 0, "rapid undo within 2s must reverse saved actions")
    }

    // Undo AFTER 2000ms window must NOT reverse savings.
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.2)
        sim.seedBuffer("пре")
        sim.typeCharacter("д", atMS: 0)
        sim.advanceClock(toMS: 150)
        _ = sim.accept(mode: .word, atMS: 160)
        check(sim.ledger.netSavings == 7, "expected 7 saved")
        sim.rapidUndo(atMS: 2500) // 2340ms > 2000ms
        check(sim.ledger.rapidUndos == 0 && sim.ledger.netSavings == 7, "undo after 2000ms must not count as rapid undo")
    }

    // Fast space triggers next-word prediction.
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.2)
        sim.seedBuffer("за обратную")
        sim.typeCharacter(" ", atMS: 0)
        sim.advanceClock(toMS: 130)
        check(sim.visibleSuggestion == "связь", "fast space after 'за обратную' should suggest 'связь', got \(String(describing: sim.visibleSuggestion))")
    }

    // Field switch immediately invalidates both pending requests and visible overlays.
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.2)
        sim.seedBuffer("пре")
        sim.typeCharacter("д", atMS: 0)
        sim.advanceClock(toMS: 150)
        check(sim.visibleSuggestion == "ложение", "visible before switch")
        sim.switchField(atMS: 160)
        check(sim.visibleSuggestion == nil, "field switch must clear visible suggestion immediately")
    }

    // Secure field blocks both shows and model routing.
    do {
        var sim = TypingSessionSimulator(index: index, next: next, fixedLookupMS: 0.2)
        sim.setSecureField(true)
        sim.seedBuffer("пре")
        sim.typeCharacter("д", atMS: 0)
        sim.advanceClock(toMS: 200)
        check(sim.visibleSuggestion == nil, "secure field must never show a suggestion")
    }
}

// MARK: - 7. App Decision & Filtering Parity Test

func testAppParityOnSyntheticSequences() throws {
    let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    let data = LayoutData.shared
    check(data.isLoaded, "LayoutData must load")
    let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
    let next = try JSONDecoder().decode(NextWordIndex.self, from: Data(contentsOf: resources.appendingPathComponent("next_words.json")))

    let cases: [(before: String, after: String, task: V2Task, abstainKind: V2AbstainKind?, field: V2FieldContext?)] = [
        ("Спасибо за обратную ", "", .nextWord, nil, nil),
        ("Давайте обсудим предлож", "", .completion, nil, nil),
        ("https://example.org/docs", "", .abstain, .forbid, nil),
        ("Напиши пожалуста", "", .abstain, .forbid, nil),
        ("Привет мир", " справа", .abstain, .forbid, nil),
        ("Код доступа K9x", "", .abstain, .forbid, V2FieldContext(secureField: true, windowSwitched: nil)),
        ("Я перекл", "", .abstain, .forbid, V2FieldContext(secureField: nil, windowSwitched: true)),
        ("Please confirm the sched", "", .completion, nil, nil),
        ("Looking forward to ", "", .nextWord, nil, nil),
    ]

    for (i, c) in cases.enumerated() {
        let pos = V2Position(id: "par-\(i)", familyID: "fam-par", docID: "doc-par", split: "dev",
                             language: "ru", domain: "work", task: c.task, abstainKind: c.abstainKind,
                             leftContext: c.before, prefix: "", expected: c.task == .abstain ? nil : "dummy",
                             acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
                             caretOffset: nil, targetSpan: nil, rightText: c.after.isEmpty ? nil : c.after,
                             fieldContext: c.field)
        let eval = PredictionV2Harness.evaluatePosition(pos, index: index, next: next, policy: .baseline)

        if c.field?.secureField == true || c.field?.windowSwitched == true {
            check(eval.autoShown == nil && !eval.wouldQueryModel,
                  "case \(i): secure/switched field must suppress both auto show and model query")
            continue
        }
        let completing = c.before.last != " " && c.before.last != "\u{00A0}"
        let trigger: PredictionDecision.Trigger = completing ? .completion(useContext: true) : .nextWord
        let appChoice = PredictionDecision.resolve(before: c.before, after: c.after, startsAtFieldStart: true,
                                                   trigger: trigger, index: index, next: next)
        let appAlts = PredictionAlternatives.suffixes(for: appChoice, before: c.before, startsAtFieldStart: true,
                                                      index: index, next: next)
        let appShown: String?
        let appModel: Bool
        switch appChoice {
        case let .dictionary(_, suffix), let .reference(_, suffix, _), let .personal(_, suffix):
            appShown = suffix
            appModel = false
        case .model:
            appShown = nil
            appModel = true
        case .skip:
            appShown = nil
            appModel = false
        }
        check(eval.autoShown == appShown,
              "case \(i) parity mismatch on autoShown: harness=\(String(describing: eval.autoShown)) app=\(String(describing: appShown))")
        check(eval.top3Candidates == appAlts,
              "case \(i) parity mismatch on top3: harness=\(eval.top3Candidates) app=\(appAlts)")
        check(eval.wouldQueryModel == appModel,
              "case \(i) parity mismatch on wouldQueryModel: harness=\(eval.wouldQueryModel) app=\(appModel)")
    }
}

// MARK: - 8. Sealed Holdout Guard Test

func testSealedHoldoutGuard() throws {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("keyboop-sealed-guard-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmp) }

    let minimalPayload: [String: Any] = [
        "schema_version": "2.0",
        "dataset_version": "2.0.0",
        "split": "holdout",
        "sealed": true,
        "passages": [],
        "positions": [],
    ]
    let unsealedPayload: [String: Any] = [
        "schema_version": "2.0",
        "dataset_version": "2.0.0",
        "split": "dev",
        "sealed": false,
        "passages": [],
        "positions": [],
    ]

    // 1. Named *holdout* with sealed: false -> MUST refuse unless allowSealedHoldout == true.
    let namedHoldout = tmp.appendingPathComponent("synthetic_holdout_test.json")
    try JSONSerialization.data(withJSONObject: unsealedPayload).write(to: namedHoldout)
    do {
        _ = try PredictionV2Harness.loadDataset(at: namedHoldout, allowSealedHoldout: false)
        check(false, "must refuse filename matching *holdout* without --allow-sealed-holdout")
    } catch {}

    // 2. Renamed file without "holdout" in name, but sealed: true -> MUST refuse unless allowSealedHoldout == true.
    let renamedSealed = tmp.appendingPathComponent("innocent_dev_copy.json")
    try JSONSerialization.data(withJSONObject: minimalPayload).write(to: renamedSealed)
    do {
        _ = try PredictionV2Harness.loadDataset(at: renamedSealed, allowSealedHoldout: false)
        check(false, "must refuse JSON with sealed: true without --allow-sealed-holdout")
    } catch {}

    // 3. Explicit override loads cleanly on synthetic temp file.
    let loaded1 = try PredictionV2Harness.loadDataset(at: namedHoldout, allowSealedHoldout: true)
    let loaded2 = try PredictionV2Harness.loadDataset(at: renamedSealed, allowSealedHoldout: true)
    check(loaded1.split == "dev" && loaded2.sealed == true, "allowSealedHoldout: true should allow explicit load")
}

// MARK: - 9. Stratification, Candidate Availability & Extra Shows Separation

func testStratificationAndCandidateAvailability() {
    // Word "согласование" is in index, "согласовать" has higher weight so it ranks #1,
    // making "согласование" available (candidateAvailable=true) and in Hit@3, while Top-1 misses!
    let index = WordCompletionIndex(
        words: ["согласовать", "согласование", "согласовано"],
        frequencies: ["согласовать": 1000, "согласование": 300, "согласовано": 100]
    )
    let next = NextWordIndex(one: ["привет": "друг"], two: [:])

    let positions: [V2Position] = [
        // Positive completion: Top-1 is "ть" (wrong), Hit@3 has "ние" (hit), Candidate available = true.
        V2Position(id: "st-1", familyID: "f1", docID: "d1", split: "dev", language: "ru", domain: "work",
                   task: .completion, abstainKind: nil, leftContext: "Нужно согласова", prefix: "согласова",
                   expected: "ние", acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
                   caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil),
        // Positive completion OOV: Candidate available = false, Top-1 miss, Hit@3 miss.
        V2Position(id: "st-2", familyID: "f2", docID: "d2", split: "dev", language: "ru", domain: "work",
                   task: .completion, abstainKind: nil, leftContext: "Нужно квант", prefix: "квант",
                   expected: "ование", acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
                   caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil),
        // Negative forbid: URL -> 0 shows, 0 model queries.
        V2Position(id: "st-3", familyID: "f3", docID: "d3", split: "dev", language: "ru", domain: "work",
                   task: .abstain, abstainKind: .forbid, leftContext: "https://example.org/test", prefix: "https://example.org/test",
                   expected: nil, acceptableAlternatives: [], phenomena: ["url"], sequenceID: nil, stepIndex: nil,
                   caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil),
        // Negative low_utility: open slot after "привет " -> next_word dict returns "друг" -> counts ONLY as low_utility extra show!
        V2Position(id: "st-4", familyID: "f4", docID: "d4", split: "dev", language: "ru", domain: "work",
                   task: .abstain, abstainKind: .lowUtility, leftContext: "привет ", prefix: "",
                   expected: nil, acceptableAlternatives: [], phenomena: ["open_slot"], sequenceID: nil, stepIndex: nil,
                   caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil),
    ]
    let dataset = V2Dataset(schemaVersion: "2.0", datasetVersion: "2.0.0", split: "dev", sealed: false,
                            passages: [], positions: positions)
    let report = PredictionV2Harness.evaluateDataset(dataset, index: index, next: next, speed: .ideal, policy: .baseline, readyTimeMS: 1.0)
    guard let all = report.stratified.first(where: { $0.group == "all" }) else {
        check(false, "missing 'all' summary")
        return
    }
    check(all.positives == 2, "expected 2 positives, got \(all.positives)")
    check(all.candidateAvailable == 1, "expected 1 candidate available (st-1), got \(all.candidateAvailable)")
    check(all.top1Exact == 0, "expected 0 top1Exact, got \(all.top1Exact)")
    check(all.hit3Exact == 1, "expected 1 hit3Exact, got \(all.hit3Exact)")
    check(all.extraShowsPositiveMismatch == 1, "expected 1 positive mismatch show (st-1), got \(all.extraShowsPositiveMismatch)")
    check(all.extraShowsForbid == 0, "expected 0 forbid extra shows, got \(all.extraShowsForbid)")
    check(all.extraShowsLowUtility == 1, "expected 1 low_utility extra show (st-4), got \(all.extraShowsLowUtility)")
    check(all.forbidModelQueries == 0, "expected 0 forbid model queries, got \(all.forbidModelQueries)")
}

// MARK: - 10. Stage 2 Policies, Weighted Dictionary, Mock Model & Rollback Tests

func testStage2PoliciesAndRollback() throws {
    let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    let data = LayoutData.shared
    check(data.isLoaded, "LayoutData must load")
    let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
    let legacyNext = try JSONDecoder().decode(
        NextWordIndex.self,
        from: Data(contentsOf: resources.appendingPathComponent("next_words.json"))
    )
    let weightedNext = try NextWordIndex.load(in: resources)
    check(legacyNext.loadSource == .legacyFallback, "legacy next_words.json must decode as legacyFallback")
    check(weightedNext.loadSource == .weighted, "bundled next_words_weighted.json must load as weighted")

    func makePos(id: String, lang: String = "ru", task: V2Task, abstainKind: V2AbstainKind? = nil,
                 left: String, prefix: String = "", expected: String? = nil,
                 rightText: String? = nil, field: V2FieldContext? = nil) -> V2Position {
        V2Position(
            id: id, familyID: "fam-\(id)", docID: "doc-\(id)", split: "dev",
            language: lang, domain: "work", task: task, abstainKind: abstainKind,
            leftContext: left, prefix: prefix, expected: expected,
            acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
            caretOffset: nil, targetSpan: nil, rightText: rightText, fieldContext: field
        )
    }

    let weakOneWord = makePos(id: "s2-weak1", task: .abstain, abstainKind: .lowUtility, left: "Хочу более качественные ")
    let weakTwoWordSingleObs = makePos(id: "s2-weak2", task: .abstain, abstainKind: .lowUtility, left: "Мне нужны новые ")
    let strongManual = makePos(id: "s2-manual", task: .nextWord, left: "Спасибо за обратную ", expected: "связь")
    let forbidURL = makePos(id: "s2-url", task: .abstain, abstainKind: .forbid, left: "https://example.org/docs", prefix: "https://example.org/docs")
    let forbidRight = makePos(id: "s2-right", task: .abstain, abstainKind: .forbid, left: "Спасибо за обратную ", rightText: "уже")
    let forbidCompleted = makePos(id: "s2-done", task: .abstain, abstainKind: .forbid, left: "Нужен проект", prefix: "проект")
    let forbidSecure = makePos(id: "s2-sec", task: .abstain, abstainKind: .forbid, left: "Спасибо за обратную ",
                               field: V2FieldContext(secureField: true, windowSwitched: nil))

    // 1. Baseline (legacy rollback): shows 'дороги', 'ботинки', and 'связь'
    let baseWeak1 = PredictionV2Harness.evaluatePosition(weakOneWord, index: index, next: legacyNext, policy: .baseline)
    let baseWeak2 = PredictionV2Harness.evaluatePosition(weakTwoWordSingleObs, index: index, next: legacyNext, policy: .baseline)
    let baseManual = PredictionV2Harness.evaluatePosition(strongManual, index: index, next: legacyNext, policy: .baseline)
    check(baseWeak1.autoShown == "дороги", "baseline rollback must preserve legacy 'дороги', got \(String(describing: baseWeak1.autoShown))")
    check(baseWeak2.autoShown == "ботинки", "baseline rollback must preserve legacy 'ботинки', got \(String(describing: baseWeak2.autoShown))")
    check(baseManual.autoShown == "связь", "baseline must show 'связь'")

    // 2. suppress-weak (legacy dict + suppress uncorroborated 1-word only): hides 'дороги', keeps legacy 2-word 'ботинки' and 'связь'
    let swWeak1 = PredictionV2Harness.evaluatePosition(weakOneWord, index: index, next: legacyNext, policy: .suppressWeak)
    let swWeak2 = PredictionV2Harness.evaluatePosition(weakTwoWordSingleObs, index: index, next: legacyNext, policy: .suppressWeak)
    let swManual = PredictionV2Harness.evaluatePosition(strongManual, index: index, next: legacyNext, policy: .suppressWeak)
    check(swWeak1.autoShown == nil && !swWeak1.wouldQueryModel, "suppress-weak must hide uncorroborated 1-word 'дороги'")
    check(swWeak2.autoShown == "ботинки", "suppress-weak on legacy dict keeps legacy 2-word 'ботинки' (isolates dict factor)")
    check(swManual.autoShown == "связь", "suppress-weak must keep 'связь'")

    // 3. weighted-silent (real weighted dict + weighted confidence policy, no model): hides BOTH 'дороги' AND single-obs 'ботинки', keeps 'связь'
    let wsWeak1 = PredictionV2Harness.evaluatePosition(weakOneWord, index: index, next: weightedNext, policy: .weightedSilent)
    let wsWeak2 = PredictionV2Harness.evaluatePosition(weakTwoWordSingleObs, index: index, next: weightedNext, policy: .weightedSilent)
    let wsManual = PredictionV2Harness.evaluatePosition(strongManual, index: index, next: weightedNext, policy: .weightedSilent)
    check(wsWeak1.autoShown == nil && !wsWeak1.wouldQueryModel, "weighted-silent must hide 'дороги'")
    check(wsWeak2.autoShown == nil && !wsWeak2.wouldQueryModel, "weighted-silent must hide single-observation 2-word 'ботинки'")
    check(!wsWeak2.top3Candidates.isEmpty, "weighted-silent uncertain position still surfaces manual alternatives")
    check(wsManual.autoShown == "связь" && !wsManual.wouldQueryModel, "weighted-silent must preserve 'связь'")

    // 4. weighted-wait (waitForLetters uncertainty mode, no model): hides weak next-words, 0 model queries, tags waitForLetters
    let wwWeak1 = PredictionV2Harness.evaluatePosition(weakOneWord, index: index, next: weightedNext, policy: .weightedWait)
    let wwManual = PredictionV2Harness.evaluatePosition(strongManual, index: index, next: weightedNext, policy: .weightedWait)
    check(wwWeak1.autoShown == nil && !wwWeak1.wouldQueryModel && wwWeak1.source.contains("waitForLetters"),
          "weighted-wait must stay silent with waitForLetters action, got source=\(wwWeak1.source)")
    check(wwManual.autoShown == "связь", "weighted-wait must preserve 'связь'")

    // 5. weighted-model with mock querier: queries ONLY uncertain non-forbidden positions, 0 forbid queries, never falls back to rejected weak candidate
    var queriedPrompts: [String] = []
    let strongMetrics = PredictiveLocalModel.TokenMetrics(
        meanLogProb: -0.15,
        lengthNormalizedProb: exp(-0.15),
        firstContentTokenProb: exp(-0.12),
        minTokenProb: exp(-0.20),
        tokenCount: 2,
        marginOverSecond: 2.0
    )
    let mockSuccess: V2ModelQuerier = { query, _, _ in
        queriedPrompts.append(query.before)
        return V2ModelQueryResponse(suffix: "решения", metrics: strongMetrics, latencyMS: 12.0, modelID: "qwen3-0.6b-base")
    }
    let wmWeak1 = PredictionV2Harness.evaluatePosition(weakOneWord, index: index, next: weightedNext,
                                                       config: V2PolicyConfig(mode: .weightedModel),
                                                       speed: .ideal, modelQuerier: mockSuccess)
    let wmManual = PredictionV2Harness.evaluatePosition(strongManual, index: index, next: weightedNext,
                                                        config: V2PolicyConfig(mode: .weightedModel),
                                                        speed: .ideal, modelQuerier: mockSuccess)
    check(wmWeak1.autoShown == "решения" && wmWeak1.source == "model" && wmWeak1.wouldQueryModel,
          "weighted-model must query mock model on uncertain position and surface model answer")
    check(wmManual.autoShown == "связь" && !wmManual.wouldQueryModel,
          "weighted-model must NOT query model when confident dictionary answer exists")
    check(queriedPrompts == ["Хочу более качественные "], "mock model should only be called once, got \(queriedPrompts)")

    // Mock timeout/nil must NEVER fall back to rejected weak candidate 'дороги'
    let mockTimeout: V2ModelQuerier = { _, _, _ in V2ModelQueryResponse(suffix: nil, metrics: nil, latencyMS: 650.0, modelID: "qwen3-0.6b-base") }
    let wmTimeout = PredictionV2Harness.evaluatePosition(weakOneWord, index: index, next: weightedNext,
                                                         config: V2PolicyConfig(mode: .weightedModel),
                                                         speed: .ideal, modelQuerier: mockTimeout)
    check(wmTimeout.autoShown == nil && wmTimeout.wouldQueryModel,
          "weighted-model timeout must stay silent and NEVER fall back to rejected 'дороги'")

    // 6. Zero negative-show / zero forbid-model-query regression across ALL Stage 2 policies
    let forbidPositions = [forbidURL, forbidRight, forbidCompleted, forbidSecure]
    let forbidDataset = V2Dataset(schemaVersion: "2.0", datasetVersion: "2.0.0", split: "dev", sealed: false,
                                  passages: [], positions: forbidPositions)
    for mode in [V2Policy.suppressWeak, .weightedSilent, .weightedWait, .weightedModel] {
        var forbidCalls = 0
        let guardQuerier: V2ModelQuerier = { _, _, _ in
            forbidCalls += 1
            return V2ModelQueryResponse(suffix: "bad", metrics: strongMetrics, latencyMS: 5.0, modelID: "qwen3-0.6b-base")
        }
        let rep = PredictionV2Harness.evaluateDataset(
            forbidDataset, index: index, next: mode.usesWeightedResource ? weightedNext : legacyNext,
            speed: .ideal, config: V2PolicyConfig(mode: mode), readyTimeMS: 1.0,
            modelQuerier: mode == .weightedModel ? guardQuerier : nil
        )
        let all = rep.stratified.first(where: { $0.group == "all" })!
        check(all.extraShowsForbid == 0, "\(mode.rawValue): expected 0 forbid shows, got \(all.extraShowsForbid)")
        check(all.forbidModelQueries == 0, "\(mode.rawValue): expected 0 forbid model queries, got \(all.forbidModelQueries)")
        check(forbidCalls == 0, "\(mode.rawValue): mock model must receive 0 calls on forbid positions")
        check(rep.positions.allSatisfy { $0.top3Candidates.isEmpty }, "\(mode.rawValue): forbid positions must return empty top3")
    }

    // 7. Threshold overrides & per-language RU/EN overrides without affecting baseline rollback
    var customCfg = V2PolicyConfig(mode: .weightedSilent)
    customCfg.ru.minCompletionSuffixLength = 6
    customCfg.en.minCompletionSuffixLength = 2
    let ruShortComp = makePos(id: "s2-ru-short", lang: "ru", task: .completion, left: "Нужно предлож", prefix: "предлож", expected: "ение")
    let enShortComp = makePos(id: "s2-en-short", lang: "en", task: .completion, left: "Please confirm sched", prefix: "sched", expected: "ule")
    let ruEval = PredictionV2Harness.evaluatePosition(ruShortComp, index: index, next: weightedNext, config: customCfg, speed: .ideal)
    let enEval = PredictionV2Harness.evaluatePosition(enShortComp, index: index, next: weightedNext, config: customCfg, speed: .ideal)
    check(ruEval.autoShown == nil, "RU override minCompletionSuffixLength=6 should suppress 4-char 'ение'")
    check(enEval.autoShown == "ule", "EN override minCompletionSuffixLength=2 should allow 3-char 'ule', got \(String(describing: enEval.autoShown))")

    // Baseline ignores overrides (exact rollback)
    var baseWithOverrides = V2PolicyConfig(mode: .baseline)
    baseWithOverrides.global.minCompletionSuffixLength = 99
    check(baseWithOverrides.decisionPolicy(for: "Нужно предлож") == .legacy, "baseline config must always resolve to .legacy")
}

// MARK: - 11. Stage 4 Unified Policy, Morphology, Pool Limit & Ablation Tests

func testStage4UnifiedPolicyAndAblations() throws {
    let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    let data = LayoutData.shared
    check(data.isLoaded, "LayoutData must load")
    let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
    let weightedNext = try NextWordIndex.load(in: resources)
    let morphology = RussianMorphology.load(from: resources.appendingPathComponent("morphology_ru_v1.json"))
    check(morphology.isAvailable, "morphology_ru_v1.json must load cleanly in HarnessTests")

    func makePos(id: String, lang: String, task: V2Task, abstainKind: V2AbstainKind? = nil,
                 left: String, prefix: String, expected: String? = nil, rightText: String? = nil,
                 priorTurns: [V2Turn]? = nil, turnIndex: Int? = nil) -> V2Position {
        V2Position(id: id, familyID: id, docID: id, split: "dev", language: lang, domain: "work",
                   task: task, abstainKind: abstainKind, leftContext: left, prefix: prefix,
                   expected: expected, acceptableAlternatives: [], phenomena: [], sequenceID: nil,
                   stepIndex: nil, caretOffset: nil, targetSpan: nil, rightText: rightText,
                   fieldContext: nil, turnIndex: turnIndex, priorTurns: priorTurns)
    }

    // 1. Unified policy with morphology ON disambiguates RU agreement and reduces rightLemmaWrongEnding vs OFF.
    let pluralPos = makePos(id: "s4-pl", lang: "ru", task: .completion,
                            left: "Нужны качественные предлож", prefix: "предлож", expected: "ения")
    let genPos = makePos(id: "s4-gen", lang: "ru", task: .completion,
                         left: "Нет новых предлож", prefix: "предлож", expected: "ений")
    var unifiedOn = V2PolicyConfig(mode: .unified)
    unifiedOn.global.enableUtilityGating = false // isolate pure ranking top-1
    var unifiedNoMorph = unifiedOn
    unifiedNoMorph.global.enableMorphology = false

    let plOn = PredictionV2Harness.evaluatePosition(pluralPos, index: index, next: weightedNext,
                                                    morphology: morphology, config: unifiedOn, speed: .ideal)
    let plOff = PredictionV2Harness.evaluatePosition(pluralPos, index: index, next: weightedNext,
                                                     morphology: morphology, config: unifiedNoMorph, speed: .ideal)
    let genOn = PredictionV2Harness.evaluatePosition(genPos, index: index, next: weightedNext,
                                                     morphology: morphology, config: unifiedOn, speed: .ideal)
    check(plOn.autoShown == "ения" && plOn.top1Exact && !plOn.rightLemmaWrongEnding,
          "unified + morphology ON should pick 'ения' for 'качественные предлож', got \(String(describing: plOn.autoShown))")
    check(genOn.autoShown == "ений" && genOn.top1Exact,
          "unified + morphology ON should pick 'ений' for 'Нет новых предлож', got \(String(describing: genOn.autoShown))")
    if !plOff.top1Exact {
        check(plOff.rightLemmaWrongEnding, "when morphology OFF picks wrong inflection of 'предложение', rightLemmaWrongEnding must be flagged")
    }

    // 2. Weak single-observation next-word ('более качественные ') stays suppressed under unified policy;
    //    strong manual phrase ('Спасибо за обратную ') stays fast and shown.
    let weakNW = makePos(id: "s4-weak-nw", lang: "ru", task: .abstain, abstainKind: .lowUtility,
                         left: "Хочу более качественные ", prefix: "")
    let strongNW = makePos(id: "s4-strong-nw", lang: "ru", task: .nextWord,
                           left: "Спасибо за обратную ", prefix: "", expected: "связь")
    let unifiedDefault = V2PolicyConfig(mode: .unified)
    let weakEval = PredictionV2Harness.evaluatePosition(weakNW, index: index, next: weightedNext,
                                                      morphology: morphology, config: unifiedDefault, speed: .ideal)
    let strongEval = PredictionV2Harness.evaluatePosition(strongNW, index: index, next: weightedNext,
                                                        morphology: morphology, config: unifiedDefault, speed: .ideal)
    check(weakEval.autoShown == nil, "unified policy must suppress weak 'более качественные дороги'")
    check(strongEval.autoShown == "связь" && strongEval.top1Exact,
          "unified policy must keep fast 'Спасибо за обратную связь', got \(String(describing: strongEval.autoShown))")

    // 3. Pool limit K=3 vs K=8 tracks poolRecallLost honestly.
    let customIndex = WordCompletionIndex(
        words: ["предложение", "предложения", "предложений", "предложить", "предложил", "предложено", "предложили", "предложению"],
        frequencies: [
            "предложение": 1000, "предложения": 900, "предложений": 800,
            "предложить": 700, "предложил": 600, "предложено": 500, "предложили": 400, "предложению": 300
        ]
    )
    let datPos = makePos(id: "s4-dat", lang: "ru", task: .completion,
                         left: "К новому предлож", prefix: "предлож", expected: "ению")
    var cfgK3 = V2PolicyConfig(mode: .unified)
    cfgK3.global.poolLimit = 3
    var cfgK8 = V2PolicyConfig(mode: .unified)
    cfgK8.global.poolLimit = 8
    let evalK3 = PredictionV2Harness.evaluatePosition(datPos, index: customIndex, next: weightedNext,
                                                    morphology: morphology, config: cfgK3, speed: .ideal)
    let evalK8 = PredictionV2Harness.evaluatePosition(datPos, index: customIndex, next: weightedNext,
                                                    morphology: morphology, config: cfgK8, speed: .ideal)
    check(evalK3.poolRecallLost && !evalK8.poolRecallLost,
          "K=3 must detect poolRecallLost for 8th-ranked candidate while K=8 retains it")

    // 4. Forbid positions yield 0 shows and 0 model calls under unified policy (even with mock model).
    let forbidURL = makePos(id: "s4-forbid-url", lang: "en", task: .abstain, abstainKind: .forbid,
                            left: "https://example.com/sched", prefix: "sched")
    let forbidRight = makePos(id: "s4-forbid-right", lang: "ru", task: .abstain, abstainKind: .forbid,
                              left: "Спасибо за обратную ", prefix: "", rightText: " связь")
    var forbidModelCalls = 0
    let strongMetrics = PredictiveLocalModel.TokenMetrics(
        meanLogProb: -0.15,
        lengthNormalizedProb: exp(-0.15),
        firstContentTokenProb: exp(-0.12),
        minTokenProb: exp(-0.20),
        tokenCount: 2,
        marginOverSecond: 2.0
    )
    let guardQuerier: V2ModelQuerier = { _, _, _ in
        forbidModelCalls += 1
        return V2ModelQueryResponse(suffix: "bad", metrics: strongMetrics, latencyMS: 5.0, modelID: "qwen3-0.6b-base")
    }
    let forbidDataset = V2Dataset(schemaVersion: "2.0", datasetVersion: "2.0.0", split: "dev", sealed: false,
                                  passages: [], positions: [forbidURL, forbidRight])
    let forbidRep = PredictionV2Harness.evaluateDataset(
        forbidDataset, index: index, next: weightedNext, morphology: morphology,
        speed: .ideal, config: unifiedDefault, readyTimeMS: 1.0, modelQuerier: guardQuerier
    )
    let forbidAll = forbidRep.stratified.first(where: { $0.group == "all" })!
    check(forbidAll.extraShowsForbid == 0 && forbidAll.forbidModelQueries == 0 && forbidModelCalls == 0,
          "unified policy must guarantee 0 forbid shows and 0 forbid model calls")

    // 5. Causal priorTurns history respected when history ON and disabled by --no-history.
    let histPos = makePos(id: "s4-hist", lang: "ru", task: .nextWord,
                          left: "Откроем наш ", prefix: "", expected: "дашборд",
                          priorTurns: [
                            V2Turn(turnIndex: 0, text: "Откроем наш дашборд утром"),
                            V2Turn(turnIndex: 1, text: "Откроем наш дашборд снова"),
                            V2Turn(turnIndex: 3, text: "Откроем наш секрет позже") // future turn MUST be ignored!
                          ],
                          turnIndex: 2)
    let histOn = PredictionV2Harness.causalHistory(for: histPos)
    check(histOn?.nextWord(after: ["откроем", "наш"]) == "дашборд",
          "causalHistory must learn from prior turns only and never leak future turns")
}

// MARK: - 12. Section 5: Real TokenMetrics Calibration & Differential App vs Harness Parity

func testDifferentialAppVsHarnessParityAndRealCalibration() throws {
    // Note on macOS-only API difference:
    // Live WordCompletion.swift optionally invokes AppKit's NSSpellChecker for OS-level spellcheck
    // when available; offline PredictionComparison relies on the deterministic algorithmic
    // `PredictionDecision.isLikelyTypoOrFusedWord` + `RussianMorphology` + `WordCompletionIndex`.
    // On identical context, candidates, TokenMetrics, and deterministic clock events,
    // the app pipeline (PredictionDecision + PredictionRanker + DisplayStabilizer) and
    // PredictionComparison harness MUST produce IDENTICAL decisions!
    let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    let data = LayoutData.shared
    check(data.isLoaded, "LayoutData must load")
    let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
    let weightedNext = try NextWordIndex.load(in: resources)
    let morphology = RussianMorphology.load(from: resources.appendingPathComponent("morphology_ru_v1.json"))

    let pos = V2Position(
        id: "diff-1", familyID: "diff", docID: "diff", split: "dev",
        language: "ru", domain: "work", task: .nextWord, abstainKind: nil,
        leftContext: "Сегодня встреча в ", prefix: "", expected: "офисе",
        acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
        caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil
    )

    // Case A: Weak model logprobs (below qwen3-0.6b-base threshold 0.65 -> calibrated < 0.50)
    // MUST abstain under unified ranker, NEVER get hardcoded 0.78!
    let weakMetrics = PredictiveLocalModel.TokenMetrics(
        meanLogProb: -1.40,
        lengthNormalizedProb: exp(-1.40),
        firstContentTokenProb: exp(-1.40),
        minTokenProb: exp(-1.60),
        tokenCount: 2,
        marginOverSecond: 0.05
    )
    let weakQuerier: V2ModelQuerier = { _, _, _ in
        V2ModelQueryResponse(suffix: "офисе", metrics: weakMetrics, latencyMS: 18.0, modelID: "qwen3-0.6b-base")
    }
    var cfg = V2PolicyConfig(mode: .unified)
    cfg.modelID = "qwen3-0.6b-base"

    let weakEval = PredictionV2Harness.evaluatePosition(
        pos, index: index, next: weightedNext, morphology: morphology,
        config: cfg, speed: .ideal, modelQuerier: weakQuerier
    )

    // Run exact app pipeline directly for differential comparison:
    func runAppPipeline(metrics: PredictiveLocalModel.TokenMetrics?, suffix: String?, latencyMS: Double) -> String? {
        var policy = cfg.decisionPolicy(for: pos.leftContext, completing: false)
        policy.uncertaintyAction = .queryLocalModel
        let guards = PredictionDecision.GuardContext(allowLocalModel: true)
        let eval = PredictionDecision.evaluateUnified(
            before: pos.leftContext, after: "", startsAtFieldStart: true,
            trigger: .nextWord, index: index, next: weightedNext,
            personal: nil, morphology: morphology, policy: policy, guards: guards
        )
        var stabilizer = PredictionRanker.DisplayStabilizer()
        let binding = PredictionRanker.DisplayStabilizer.ContextBinding(appID: "eval", fieldID: "f1", tabID: "t1", dictionaryScopeID: "default")
        let reqID: UInt64 = 1
        guard let fastResult = eval.rankResult, let baseCtx = eval.rankContext else { return nil }
        _ = stabilizer.beginFastEvaluation(
            requestID: reqID, nowMS: 1.0, deadlineMS: 1.0 + Double(PredictionDecision.modelBudgetMS),
            contextBinding: binding, prefix: baseCtx.prefix,
            rankResult: fastResult, allowDeferToModel: eval.decision.shouldQueryModel
        )
        if eval.decision.shouldQueryModel, let suffix, !suffix.isEmpty, let metrics {
            let activeProfile = PredictiveLocalModel.ConfidenceProfileResolver.resolve(
                modelID: "qwen3-0.6b-base", policyKind: .unifiedRanker, task: .nextWord, language: .ru
            )
            let modelScore = PredictionRanker.ModelScore.calibrated(
                meanLogProb: metrics.meanLogProb,
                firstContentTokenProb: metrics.firstContentTokenProb,
                minTokenProb: metrics.minTokenProb,
                tokenCount: metrics.tokenCount,
                marginOverSecond: metrics.marginOverSecond,
                modelID: "qwen3-0.6b-base",
                task: baseCtx.task,
                confidenceThreshold: activeProfile.activeThreshold,
                latencyMS: latencyMS,
                profile: activeProfile.profileID
            )
            guard modelScore.effectiveScore != nil else { return nil }
            let raw = PredictionRanker.RawCandidate(
                insertionSuffix: suffix, fullForm: baseCtx.prefix + suffix,
                task: baseCtx.task, sources: [.localModel], modelScore: modelScore
            )
            let reranked = PredictionRanker.rank(
                candidates: eval.rawFastCandidates + [raw], context: baseCtx,
                poolConfig: policy.rankerPoolConfig, scoringConfig: policy.rankerScoringConfig,
                utilityPolicy: policy.rankerUtilityPolicy, morphology: morphology
            )
            _ = stabilizer.receiveAsyncResponse(
                requestID: reqID, nowMS: 1.0 + latencyMS, contextBinding: binding, rankResult: reranked
            )
        }
        return stabilizer.visibleSuggestion?.fullSuffix
    }

    let appWeak = runAppPipeline(metrics: weakMetrics, suffix: "офисе", latencyMS: 18.0)
    check(weakEval.autoShown == appWeak && appWeak == nil,
          "weak model metrics must match app pipeline (abstain, no hardcoded 0.78): harness=\(String(describing: weakEval.autoShown)) app=\(String(describing: appWeak))")

    // Case B: Missing metrics (nil) must NEVER invent 0.78; must abstain identically to app.
    let nilMetricsQuerier: V2ModelQuerier = { _, _, _ in
        V2ModelQueryResponse(suffix: "офисе", metrics: nil, latencyMS: 15.0, modelID: "qwen3-0.6b-base")
    }
    let nilMetricsEval = PredictionV2Harness.evaluatePosition(
        pos, index: index, next: weightedNext, morphology: morphology,
        config: cfg, speed: .ideal, modelQuerier: nilMetricsQuerier
    )
    check(nilMetricsEval.autoShown == nil,
          "missing TokenMetrics must abstain under unified ranker, got \(String(describing: nilMetricsEval.autoShown))")

    // Case C: Strong model logprobs (above threshold) -> MUST match app pipeline AND show "офисе".
    let strongMetrics = PredictiveLocalModel.TokenMetrics(
        meanLogProb: -0.08,
        lengthNormalizedProb: exp(-0.08),
        firstContentTokenProb: exp(-0.06),
        minTokenProb: exp(-0.10),
        tokenCount: 2,
        marginOverSecond: 2.5
    )
    let strongQuerier: V2ModelQuerier = { _, _, _ in
        V2ModelQueryResponse(suffix: "офисе", metrics: strongMetrics, latencyMS: 18.0, modelID: "qwen3-0.6b-base")
    }
    let strongEval = PredictionV2Harness.evaluatePosition(
        pos, index: index, next: weightedNext, morphology: morphology,
        config: cfg, speed: .ideal, modelQuerier: strongQuerier
    )
    let appStrong = runAppPipeline(metrics: strongMetrics, suffix: "офисе", latencyMS: 18.0)
    check(strongEval.autoShown == appStrong && appStrong == "офисе",
          "strong model metrics must match app pipeline ('офисе'): harness=\(String(describing: strongEval.autoShown)) app=\(String(describing: appStrong))")

    // Case D: Sequential replay MUST ALSO route weak model through PredictionRanker + DisplayStabilizer (never bypass!).
    var simWeak = TypingSessionSimulator(
        index: index, next: weightedNext, morphology: morphology,
        config: cfg, fixedLookupMS: 1.0, modelQuerier: weakQuerier
    )
    simWeak.seedBuffer("Сегодня встреча в")
    simWeak.typeCharacter(" ", atMS: 0)
    simWeak.advanceClock(toMS: 200)
    check(simWeak.visibleSuggestion == nil,
          "sequential simulator MUST NOT bypass ranker with weak model suffix, got \(String(describing: simWeak.visibleSuggestion))")

    var simStrong = TypingSessionSimulator(
        index: index, next: weightedNext, morphology: morphology,
        config: cfg, fixedLookupMS: 1.0, modelQuerier: strongQuerier
    )
    simStrong.seedBuffer("Сегодня встреча в")
    simStrong.typeCharacter(" ", atMS: 0)
    simStrong.advanceClock(toMS: 200)
    check(simStrong.visibleSuggestion == "офисе",
          "sequential simulator with strong model metrics must show 'офисе', got \(String(describing: simStrong.visibleSuggestion))")
}

// MARK: - 13. Section 6: Hit@3 Invariant (Top-1 ⊆ Top-3), MRR & Reference Math

func testHit3InvariantAndMRRReferenceMath() throws {
    let index = WordCompletionIndex(
        words: ["согласовать", "согласование", "согласовано"],
        frequencies: ["согласовать": 1000, "согласование": 300, "согласовано": 100]
    )
    let next = NextWordIndex(one: [:], two: [:])

    // Position 1: Rank #1 exact -> MRR = 1.0, Top-1 = true, Hit@3 = true
    let p1 = V2Position(
        id: "mrr-1", familyID: "mrr", docID: "mrr", split: "dev", language: "ru", domain: "work",
        task: .completion, abstainKind: nil, leftContext: "Нужно согласов", prefix: "согласов",
        expected: "ать", acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
        caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil
    )
    // Position 2: Rank #2 exact -> MRR = 0.5, Top-1 = false, Hit@3 = true
    let p2 = V2Position(
        id: "mrr-2", familyID: "mrr", docID: "mrr", split: "dev", language: "ru", domain: "work",
        task: .completion, abstainKind: nil, leftContext: "Нужно согласов", prefix: "согласов",
        expected: "ание", acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
        caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil
    )
    // Position 3: Rank #3 exact -> MRR = 1/3, Top-1 = false, Hit@3 = true
    let p3 = V2Position(
        id: "mrr-3", familyID: "mrr", docID: "mrr", split: "dev", language: "ru", domain: "work",
        task: .completion, abstainKind: nil, leftContext: "Нужно согласов", prefix: "согласов",
        expected: "ано", acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
        caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil
    )
    // Position 4: Model-only next-word answer (NOT in dictionary initial top3!) ->
    // Post-merge finalTop3 MUST contain model answer so Top-1 ⊆ Top-3 holds 100%!
    let p4 = V2Position(
        id: "mrr-4", familyID: "mrr", docID: "mrr", split: "dev", language: "ru", domain: "work",
        task: .nextWord, abstainKind: nil, leftContext: "Сегодня встреча в ", prefix: "",
        expected: "офисе", acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
        caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil
    )

    let strongMetrics = PredictiveLocalModel.TokenMetrics(
        meanLogProb: -0.05,
        lengthNormalizedProb: exp(-0.05),
        firstContentTokenProb: exp(-0.05),
        minTokenProb: exp(-0.05),
        tokenCount: 2,
        marginOverSecond: 3.0
    )
    let modelQuerier: V2ModelQuerier = { _, completing, _ in
        if !completing {
            return V2ModelQueryResponse(suffix: "офисе", metrics: strongMetrics, latencyMS: 10.0, modelID: "qwen3-0.6b-base")
        }
        return V2ModelQueryResponse(suffix: nil, metrics: nil, latencyMS: 5.0, modelID: "qwen3-0.6b-base")
    }
    var cfg = V2PolicyConfig(mode: .unified)
    cfg.modelID = "qwen3-0.6b-base"

    let dataset = V2Dataset(
        schemaVersion: "2.0", datasetVersion: "2.0.0", split: "dev", sealed: false,
        passages: [], positions: [p1, p2, p3, p4]
    )
    let report = PredictionV2Harness.evaluateDataset(
        dataset, index: index, next: next, morphology: nil,
        speed: .ideal, config: cfg, readyTimeMS: 1.0, modelQuerier: modelQuerier
    )

    // Verify Top-1 ⊆ Top-3 invariant on EVERY position!
    for posEval in report.positions {
        if posEval.top1Exact {
            check(posEval.hit3Exact, "Top-1 ⊆ Top-3 violated on \(posEval.id): top1Exact=true but hit3Exact=false, top3=\(posEval.top3Candidates)")
        }
        if let shown = posEval.autoShown {
            check(posEval.top3Candidates.contains(shown),
                  "autoShown '\(shown)' must be present in final top3Candidates on \(posEval.id), got \(posEval.top3Candidates)")
        }
    }

    let p4Eval = report.positions.first(where: { $0.id == "mrr-4" })!
    check(p4Eval.initialTop3Candidates.isEmpty, "p4 pre-model initialTop3 should be empty")
    check(p4Eval.autoShown == "офисе" && p4Eval.top1Exact && p4Eval.hit3Exact,
          "p4 post-merge model answer must be in final top3 (Top-1 ⊆ Top-3)")
    check(approx(p4Eval.mrr, 1.0), "p4 final MRR must be 1.0, got \(p4Eval.mrr)")
    check(approx(p4Eval.initialMRR, 0.0), "p4 initial MRR must be 0.0, got \(p4Eval.initialMRR)")

    let all = report.stratified.first(where: { $0.group == "all" })!
    // Expected final MRR across [1.0, 0.5, 1/3, 1.0] = (1 + 0.5 + 1/3 + 1) / 4 = 17/24 = 0.708333...
    let expectedMRR = (1.0 + 0.5 + (1.0 / 3.0) + 1.0) / 4.0
    check(approx(all.mrr, expectedMRR, eps: 1e-4),
          "expected dataset MRR=\(expectedMRR), got \(String(describing: all.mrr))")
    check(all.hit3Exact == 4 && all.top1Exact <= all.hit3Exact,
          "expected hit3Exact=4 and top1Exact <= hit3Exact")
}

// MARK: - 14. Section 9: Hybrid & Legacy-Model Policies + Speed Cadences

func testHybridAndLegacyModelPoliciesAndCadences() throws {
    let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    let data = LayoutData.shared
    check(data.isLoaded, "LayoutData must load")
    let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
    let legacyNext = try JSONDecoder().decode(
        NextWordIndex.self,
        from: Data(contentsOf: resources.appendingPathComponent("next_words.json"))
    )
    let weightedNext = try NextWordIndex.load(in: resources)
    let morphology = RussianMorphology.load(from: resources.appendingPathComponent("morphology_ru_v1.json"))

    // Verify all required V2Policy cases exist:
    for raw in ["baseline", "legacy-model", "weighted-silent", "weighted-model", "unified",
                "hybrid-s2comp-s4next", "hybrid-s4comp-s2next"] {
        check(V2Policy(rawValue: raw) != nil, "missing V2Policy case '\(raw)'")
    }
    // Verify all required V2Speed cases exist:
    for raw in ["60", "80", "120", "180", "200", "250", "400", "ideal", "natural"] {
        check(V2Speed(rawValue: raw) != nil, "missing V2Speed case '\(raw)'")
    }

    // Verify hybrid routing:
    // hybrid-s2comp-s4next uses weightedConfidence for completion and unifiedRanker for next-word.
    let hS2S4 = V2PolicyConfig(mode: .hybridS2CompS4Next)
    check(hS2S4.decisionPolicy(for: "Нужно предлож", completing: true).mode == .weightedConfidence,
          "hybrid-s2comp-s4next must use weightedConfidence for completion")
    check(hS2S4.decisionPolicy(for: "Спасибо за обратную ", completing: false).mode == .unifiedRanker,
          "hybrid-s2comp-s4next must use unifiedRanker for next-word")

    // hybrid-s4comp-s2next uses unifiedRanker for completion and weightedConfidence for next-word.
    let hS4S2 = V2PolicyConfig(mode: .hybridS4CompS2Next)
    check(hS4S2.decisionPolicy(for: "Нужно предлож", completing: true).mode == .unifiedRanker,
          "hybrid-s4comp-s2next must use unifiedRanker for completion")
    check(hS4S2.decisionPolicy(for: "Спасибо за обратную ", completing: false).mode == .weightedConfidence,
          "hybrid-s4comp-s2next must use weightedConfidence for next-word")

    // legacy-model queries model on uncertain legacy positions using legacy routing.
    let strongMetrics = PredictiveLocalModel.TokenMetrics(
        meanLogProb: -0.1, lengthNormalizedProb: exp(-0.1),
        firstContentTokenProb: exp(-0.1), minTokenProb: exp(-0.1),
        tokenCount: 1, marginOverSecond: 2.0
    )
    let mockQuerier: V2ModelQuerier = { _, _, _ in
        V2ModelQueryResponse(suffix: "офисе", metrics: strongMetrics, latencyMS: 10.0, modelID: "qwen3-0.6b-base")
    }
    let posUncertain = V2Position(
        id: "leg-1", familyID: "leg", docID: "leg", split: "dev", language: "ru", domain: "work",
        task: .nextWord, abstainKind: nil, leftContext: "Сегодня встреча в ", prefix: "",
        expected: "офисе", acceptableAlternatives: [], phenomena: [], sequenceID: nil, stepIndex: nil,
        caretOffset: nil, targetSpan: nil, rightText: nil, fieldContext: nil
    )
    let legEval = PredictionV2Harness.evaluatePosition(
        posUncertain, index: index, next: legacyNext, morphology: nil,
        config: V2PolicyConfig(mode: .legacyModel), speed: .ideal, modelQuerier: mockQuerier
    )
    check(legEval.autoShown == "офисе" && legEval.hit3Exact,
          "legacy-model must surface model answer and keep Top-1 ⊆ Top-3, got \(String(describing: legEval.autoShown))")

    // Natural cadence sequential replay runs cleanly and produces valid non-negative metrics.
    let passage = V2Passage(
        sequenceID: "nat-1", docID: "nat-1", familyID: "nat", split: "dev",
        language: "ru", domain: "work", fullTargetText: "Спасибо за обратную связь, коллеги.",
        positionIDs: [], replayEligible: true
    )
    let natReplay = V2SequentialReplay.replayPassage(
        passage, positions: [], index: index, next: weightedNext, morphology: morphology,
        speed: .natural, config: V2PolicyConfig(mode: .unified), modelQuerier: nil
    )
    check(natReplay.targetChars == passage.fullTargetText.count, "natural replay must cover full passage")
    check(natReplay.visibleReplacements == 0, "natural replay must have 0 visible_replacements")
}

// MARK: - 15. Section 15: Stability Metrics & Strong Dict Never Delayed Waiting for Model

func testStabilityMetricsAndStrongDictImmediate() {
    let index = WordCompletionIndex(words: ["предложение"], frequencies: ["предложение": 1000])
    let next = NextWordIndex(one: ["обратную": "связь"], two: ["за обратную": "связь"])
    var slowModelCalls = 0
    let slowMetrics = PredictiveLocalModel.TokenMetrics(
        meanLogProb: -0.05, lengthNormalizedProb: exp(-0.05),
        firstContentTokenProb: exp(-0.05), minTokenProb: exp(-0.05),
        tokenCount: 1, marginOverSecond: 2.0
    )
    let slowModel: V2ModelQuerier = { _, _, _ in
        slowModelCalls += 1
        return V2ModelQueryResponse(suffix: "другое", metrics: slowMetrics, latencyMS: 450.0, modelID: "qwen3-0.6b-base")
    }

    var cfg = V2PolicyConfig(mode: .unified)
    cfg.modelID = "qwen3-0.6b-base"

    // 1. Strong dictionary suggestion MUST appear immediately at debounce + fastLookup (121ms),
    //    NEVER delayed 450ms waiting for the model, with 0 model calls and 0 visible_replacements!
    var sim = TypingSessionSimulator(
        index: index, next: next, morphology: nil,
        config: cfg, fixedLookupMS: 1.0, modelQuerier: slowModel
    )
    sim.seedBuffer("пре")
    sim.typeCharacter("д", atMS: 0)
    sim.advanceClock(toMS: 122.0)
    check(sim.visibleSuggestion == "ложение",
          "strong dict suggestion must appear at 122ms without waiting for 450ms model, got \(String(describing: sim.visibleSuggestion))")
    check(slowModelCalls == 0, "strong dict suggestion must trigger 0 model calls, got \(slowModelCalls)")
    check(sim.visibleReplacements == 0, "visibleReplacements must be 0, got \(sim.visibleReplacements)")

    // Hold visible for 80ms then accept -> avgStableDisplayMS should reflect ~80ms stable display!
    _ = sim.accept(mode: .word, atMS: 201.0)
    check(sim.avgStableDisplayMS != nil && (sim.avgStableDisplayMS ?? 0) >= 79.0,
          "avgStableDisplayMS should measure ~80ms stable display before accept, got \(String(describing: sim.avgStableDisplayMS))")
    check(sim.flickerReappearances == 0, "normal accept flow must have 0 flickerReappearances")
    check(sim.usableBeforeNextKeyCount >= 1, "usableBeforeNextKeyCount should record timely display")
}

// MARK: - 16. Stage 4.6: Simulated Timing & Model Deadline Accounting

func testSimulatedModelAttemptReportedAtStart() {
    let index = WordCompletionIndex(words: ["предложение"], frequencies: ["предложение": 1000])
    let next = NextWordIndex(one: [:], two: [:])
    var modelCalls = 0
    let model: V2ModelQuerier = { _, _, _ in
        modelCalls += 1
        return V2ModelQueryResponse(suffix: "ование", metrics: nil, latencyMS: 50.0, modelID: "qwen3-0.6b-base")
    }
    var sim = TypingSessionSimulator(
        index: index, next: next, config: V2PolicyConfig(mode: .legacyModel),
        fixedLookupMS: 1.0, modelQuerier: model
    )
    sim.seedBuffer("кван")
    sim.typeCharacter("т", atMS: 0) // debounce at 120ms; model query starts at 120ms, finishes at 171ms
    sim.advanceClock(toMS: 121.0)
    check(modelCalls == 1, "expected model query to start at debounce boundary, got \(modelCalls) calls")
    check(sim.visibleSuggestion == nil, "50ms model latency must not be visible at 121ms")
    check(sim.modelQueryCount == 1,
          "model attempt must be reported when started, not only when delivered, got \(sim.modelQueryCount)")
}

func testSimulatedTimingSeparatesDebounceAndModelDeadlines() {
    let index = WordCompletionIndex(words: ["предложение"], frequencies: ["предложение": 1000])
    let next = NextWordIndex(one: [:], two: [:])
    let stack = TypingSessionSimulator.LatencyStack(
        debounceMS: 120, contextPrepMS: 2, queueMS: 1,
        rankingOverheadMS: 2, stabilizationOverheadMS: 1, displayOverheadMS: 2
    )

    // 1. Dictionary-only path: key during debounce is a debounce miss, NEVER a model miss/attempt.
    do {
        var sim = TypingSessionSimulator(
            index: index, next: next, config: V2PolicyConfig(mode: .baseline),
            fixedLookupMS: 0.5, latencyStack: stack
        )
        sim.seedBuffer("пре")
        sim.typeCharacter("д", atMS: 0) // debounce 120 + pre 3 = compute starts at 123
        sim.advanceClock(toMS: 119)
        check(sim.visibleSuggestion == nil, "dictionary lookup must not be visible at 119ms")
        sim.typeCharacter("л", atMS: 119) // burst key during debounce; original 120ms deadline preserved
        check(sim.lateCount == 1, "burst key during debounce must still be counted in legacy lateCount")
        check(sim.debounceMissCount == 1, "key during debounce must count as a debounce miss, got \(sim.debounceMissCount)")
        check(sim.missedModelDeadlineCount == 0, "dictionary-only debounce miss must NOT count as missed model deadline")
        check(sim.modelAttemptCount == 0, "dictionary-only path must report 0 model attempts, got \(sim.modelAttemptCount)")
        check(sim.lookupLatenciesMS.isEmpty, "no lookup has executed yet")

        sim.advanceClock(toMS: 128.5) // compute 123 + lookup 0.5 + post 5
        check(sim.visibleSuggestion == "ожение", "expected 'ожение', got \(String(describing: sim.visibleSuggestion))")
        check(sim.lookupLatenciesMS.count == 1 && approx(sim.lookupLatenciesMS[0], 0.5),
              "lookup-only latency must exclude debounce/overhead, got \(sim.lookupLatenciesMS)")
        check(sim.keyToVisibleLatenciesMS.count == 1 && approx(sim.keyToVisibleLatenciesMS[0], 9.5),
              "key-to-visible must run from latest burst key (119ms) to visibility (128.5ms), got \(sim.keyToVisibleLatenciesMS)")
        check(sim.modelAttemptCount == 0 && sim.missedModelDeadlineCount == 0,
              "dictionary show must leave model counters at zero")
    }

    // 2. Controlled model latency: attempt starts at compute start; retry after in-flight typing counts
    //    in-flight model deadline miss and starts a new attempt when retry compute begins.
    do {
        var modelCalls = 0
        let model: V2ModelQuerier = { _, _, _ in
            modelCalls += 1
            return V2ModelQueryResponse(suffix: "ование", metrics: nil, latencyMS: 50.0, modelID: "qwen3-0.6b-base")
        }
        var sim = TypingSessionSimulator(
            index: index, next: next, config: V2PolicyConfig(mode: .legacyModel),
            fixedLookupMS: 1.0, latencyStack: stack, modelQuerier: model
        )
        sim.seedBuffer("кван")
        sim.typeCharacter("т", atMS: 0)
        sim.advanceClock(toMS: 123.0) // debounce 120 + pre 3 -> compute/model starts; ready at 179
        check(modelCalls == 1, "model must start at 123ms, got \(modelCalls) calls")
        check(sim.modelAttemptCount == 1, "attempt must be reported at start, got \(sim.modelAttemptCount)")
        check(sim.visibleSuggestion == nil, "50ms model response is not visible at 123ms")

        sim.typeCharacter("о", atMS: 150.0) // arrives while model is in-flight (123 + 51 > 150)
        check(sim.debounceMissCount == 0, "key after debounce fired must NOT be counted as debounce miss")
        check(sim.missedModelDeadlineCount == 1,
              "key during in-flight model query must count as missed model deadline, got \(sim.missedModelDeadlineCount)")
        check(sim.lateCount == 1, "legacy lateCount still counts all pre-visible keys")
        check(sim.modelAttemptCount == 1, "in-flight attempt remains counted before retry compute starts")

        sim.advanceClock(toMS: 167.9) // retry debounce deadline 165 + pre 3 = 168, not yet started
        check(sim.modelAttemptCount == 1, "retry model attempt must not be reported before compute starts")
        sim.advanceClock(toMS: 168.0)
        check(modelCalls == 2, "retry compute must issue a second model attempt, got \(modelCalls) calls")
        check(sim.modelAttemptCount == 2,
              "retry attempt must be reported when started, got \(sim.modelAttemptCount) (started attempts=\(modelCalls))")
        sim.advanceClock(toMS: 224.0) // 168 + (1 + 50) + 5
        check(sim.visibleSuggestion != nil, "retry result should become visible at 224ms")
        check(sim.keyToVisibleLatenciesMS.count == 1 && approx(sim.keyToVisibleLatenciesMS[0], 74.0),
              "key-to-visible after retry must run from typing change (150ms) to visibility (224ms), got \(sim.keyToVisibleLatenciesMS)")
    }

    // 3. Clean model show: key-to-visible includes debounce (120) + pre (3) + lookup (1+50) + post (5) = 179ms,
    //    while lookup-only latency stays 51ms.
    do {
        let model: V2ModelQuerier = { _, _, _ in
            V2ModelQueryResponse(suffix: "ование", metrics: nil, latencyMS: 50.0, modelID: "qwen3-0.6b-base")
        }
        var sim = TypingSessionSimulator(
            index: index, next: next, config: V2PolicyConfig(mode: .legacyModel),
            fixedLookupMS: 1.0, latencyStack: stack, modelQuerier: model
        )
        sim.seedBuffer("кван")
        sim.typeCharacter("т", atMS: 0)
        sim.advanceClock(toMS: 179.0)
        check(sim.visibleSuggestion == "ование", "expected model suffix at 179ms, got \(String(describing: sim.visibleSuggestion))")
        check(sim.modelAttemptCount == 1 && sim.missedModelDeadlineCount == 0 && sim.debounceMissCount == 0,
              "clean model show counters wrong: attempts=\(sim.modelAttemptCount) missed=\(sim.missedModelDeadlineCount) debounce=\(sim.debounceMissCount)")
        check(sim.lookupLatenciesMS.count == 1 && approx(sim.lookupLatenciesMS[0], 51.0),
              "lookup-only latency must stay 51ms without debounce/overhead, got \(sim.lookupLatenciesMS)")
        check(sim.keyToVisibleLatenciesMS.count == 1 && approx(sim.keyToVisibleLatenciesMS[0], 179.0),
              "key-to-visible must include debounce + overhead + model, got \(sim.keyToVisibleLatenciesMS)")
    }

    // 4. Model already finished, only display overhead remains -> late key is NOT a missed model deadline.
    do {
        let zeroLatencyModel: V2ModelQuerier = { _, _, _ in
            V2ModelQueryResponse(suffix: "ование", metrics: nil, latencyMS: 0.0, modelID: "qwen3-0.6b-base")
        }
        let postOnlyStack = TypingSessionSimulator.LatencyStack(
            debounceMS: 120, contextPrepMS: 0, queueMS: 0,
            rankingOverheadMS: 0, stabilizationOverheadMS: 0, displayOverheadMS: 10
        )
        var sim = TypingSessionSimulator(
            index: index, next: next, config: V2PolicyConfig(mode: .legacyModel),
            fixedLookupMS: 1.0, latencyStack: postOnlyStack, modelQuerier: zeroLatencyModel
        )
        sim.seedBuffer("кван")
        sim.typeCharacter("т", atMS: 0) // compute 120, model done 121, visible 131
        sim.advanceClock(toMS: 125.0)
        check(sim.visibleSuggestion == nil, "display overhead delays visibility until 131ms")
        sim.typeCharacter("о", atMS: 125.0) // model done at 121, typing arrives during display overhead
        check(sim.lateCount == 1, "key before visibility still counts in total lateCount")
        check(sim.debounceMissCount == 0, "compute already started at 120ms")
        check(sim.missedModelDeadlineCount == 0,
              "model completed at 121ms, so 125ms key must not count as missed model deadline, got \(sim.missedModelDeadlineCount)")
        check(sim.modelAttemptCount == 1, "one model query started at 120ms")
    }
}

func testSimulatedKeyToVisibleSummaryMetricsAndDecoding() throws {
    let index = WordCompletionIndex(words: ["предложение"], frequencies: ["предложение": 1000])
    let next = NextWordIndex(one: [:], two: [:])
    let basePassage = V2Passage(
        sequenceID: "timing-1", docID: "timing-1", familyID: "timing", split: "dev",
        language: "ru", domain: "work", fullTargetText: "предложение",
        positionIDs: [], replayEligible: true
    )
    let dictionaryDataset = V2Dataset(
        schemaVersion: "2.0", datasetVersion: "2.0.0", split: "dev", sealed: false,
        passages: [basePassage], positions: []
    )

    // 1. Dictionary-only simulated passage at 400ms cadence: key-to-visible includes 120ms debounce,
    //    lookup-only simCliP95MS remains small, and editorMeasuredP95MS stays nil.
    let dictReport = PredictionV2Harness.evaluateDataset(
        dictionaryDataset, index: index, next: next, morphology: nil,
        speed: .ms400, config: V2PolicyConfig(mode: .baseline), readyTimeMS: 1.0, modelQuerier: nil
    )
    let dictSummary = dictReport.passageSummaries.first(where: { $0.group == "all" })!
    check(dictSummary.editorMeasuredP95MS == nil, "editorMeasuredP95MS must remain nil for simulated CLI timing")
    check(dictSummary.simCliP95MS != nil && dictSummary.simCliP95MS! < 50,
          "lookup-only simCliP95MS must exclude debounce/overhead, got \(String(describing: dictSummary.simCliP95MS))")
    check(dictSummary.simKeyToVisibleP95MS != nil && dictSummary.simKeyToVisibleP95MS! >= 119.9 && dictSummary.simKeyToVisibleP95MS! < 300,
          "dictionary key-to-visible p95 must include debounce (~120ms), got \(String(describing: dictSummary.simKeyToVisibleP95MS))")
    check(dictSummary.modelAttempts == 0 && dictSummary.missedModelDeadlines == 0 && dictSummary.debounceMisses == 0,
          "dictionary passage must report zero model/debounce miss counters, got attempts=\(dictSummary.modelAttempts) missed=\(dictSummary.missedModelDeadlines) debounce=\(dictSummary.debounceMisses)")
    check(dictSummary.missedModelDeadlineRatePercent == nil, "zero model attempts -> nil model deadline miss rate")
    check(dictSummary.lateRatePercent != nil && dictSummary.debounceMissRatePercent != nil,
          "dictionary summary must keep lateRatePercent and report debounceMissRatePercent")

    // Ideal replay has no simulated wall-clock events -> key-to-visible nil, lookup-only retained.
    let idealReport = PredictionV2Harness.evaluateDataset(
        dictionaryDataset, index: index, next: next, morphology: nil,
        speed: .ideal, config: V2PolicyConfig(mode: .baseline), readyTimeMS: 1.0, modelQuerier: nil
    )
    let idealSummary = idealReport.passageSummaries.first(where: { $0.group == "all" })!
    check(idealSummary.simCliP95MS != nil, "ideal replay must preserve lookup-only simCliP95MS")
    check(idealSummary.simKeyToVisibleP95MS == nil, "ideal replay has no simulated visible timing events")
    check(idealSummary.editorMeasuredP95MS == nil, "ideal replay editorMeasuredP95MS must remain nil")

    // 2. Controlled model latency (80ms) at slow cadence: key-to-visible adds debounce + model latency to
    //    the lookup-only baseline; attempts are counted even if later unseen; no deadline misses when idle.
    let completionPassage = V2Passage(
        sequenceID: "timing-model", docID: "timing-model", familyID: "timing", split: "dev",
        language: "ru", domain: "work", fullTargetText: "квантование",
        positionIDs: [], replayEligible: true
    )
    let completionDataset = V2Dataset(
        schemaVersion: "2.0", datasetVersion: "2.0.0", split: "dev", sealed: false,
        passages: [completionPassage], positions: []
    )
    var modelCalls80 = 0
    let model80: V2ModelQuerier = { _, _, _ in
        modelCalls80 += 1
        return V2ModelQueryResponse(suffix: "тование", metrics: nil, latencyMS: 80.0, modelID: "qwen3-0.6b-base")
    }
    let modelReport = PredictionV2Harness.evaluateDataset(
        completionDataset, index: index, next: next, morphology: nil,
        speed: .ms400, config: V2PolicyConfig(mode: .legacyModel), readyTimeMS: 1.0, modelQuerier: model80
    )
    let modelSummary = modelReport.passageSummaries.first(where: { $0.group == "all" })!
    check(modelSummary.modelAttempts > 0 && modelSummary.modelAttempts <= modelCalls80,
          "summary modelAttempts must report started calls (simulated + ideal both invoke querier: \(modelCalls80)), got \(modelSummary.modelAttempts)")
    check(modelSummary.missedModelDeadlines == 0 && modelSummary.debounceMisses == 0,
          "slow 400ms cadence with 80ms model must have no deadline/debounce misses, got missed=\(modelSummary.missedModelDeadlines) debounce=\(modelSummary.debounceMisses)")
    check(modelSummary.missedModelDeadlineRatePercent != nil && approx(modelSummary.missedModelDeadlineRatePercent, 0.0),
          "zero missed deadlines with attempts should report 0% rate, got \(String(describing: modelSummary.missedModelDeadlineRatePercent))")
    check(modelSummary.simCliP95MS != nil && modelSummary.simCliP95MS! >= 79 && modelSummary.simCliP95MS! < 200,
          "lookup-only p95 should be ~80ms model latency, got \(String(describing: modelSummary.simCliP95MS))")
    check(modelSummary.simKeyToVisibleP95MS != nil && modelSummary.simKeyToVisibleP95MS! >= 199 && modelSummary.simKeyToVisibleP95MS! < 400,
          "key-to-visible p95 should include 120ms debounce + 80ms model, got \(String(describing: modelSummary.simKeyToVisibleP95MS))")
    check(modelSummary.editorMeasuredP95MS == nil, "editorMeasuredP95MS must remain nil")

    // 3. Slow model (450ms) at 200ms cadence: typing interrupts in-flight model -> separate missed model
    //    deadlines from debounce misses in the report summary.
    var modelCalls450 = 0
    let model450: V2ModelQuerier = { _, _, _ in
        modelCalls450 += 1
        return V2ModelQueryResponse(suffix: "тование", metrics: nil, latencyMS: 450.0, modelID: "qwen3-0.6b-base")
    }
    let slowReport = PredictionV2Harness.evaluateDataset(
        completionDataset, index: index, next: next, morphology: nil,
        speed: .ms200, config: V2PolicyConfig(mode: .legacyModel), readyTimeMS: 1.0, modelQuerier: model450
    )
    let slowSummary = slowReport.passageSummaries.first(where: { $0.group == "all" })!
    check(slowSummary.modelAttempts > 0 && slowSummary.modelAttempts <= modelCalls450,
          "slow model attempts must report started calls (simulated + ideal both invoke querier: \(modelCalls450)), got \(slowSummary.modelAttempts)")
    check(slowSummary.missedModelDeadlines > 0 && slowSummary.missedModelDeadlines <= slowSummary.modelAttempts,
          "slow model at 200ms cadence must report in-flight model misses, got \(slowSummary.missedModelDeadlines)/\(slowSummary.modelAttempts)")
    check(slowSummary.debounceMisses == 0,
          "200ms cadence must not be misclassified as debounce misses, got \(slowSummary.debounceMisses)")
    check(slowSummary.missedModelDeadlineRatePercent != nil && slowSummary.missedModelDeadlineRatePercent! > 0,
          "missed model deadline rate must be reported when misses occur")
    let missedRate = 100 * Double(slowSummary.missedModelDeadlines) / Double(slowSummary.modelAttempts)
    check(abs((slowSummary.missedModelDeadlineRatePercent ?? -1) - missedRate) < 0.0001,
          "missed model deadline rate must use model attempts as denominator, expected \(missedRate)")

    // 4. Backwards-compatible decoding of a pre-4.6 V2PassageSummary JSON (new keys absent).
    let legacyJSON = """
    {
      "group": "all",
      "speed": "200ms",
      "passages": 1,
      "targetChars": 100,
      "shown": 2,
      "accepted": 1,
      "skippedSpans": 0,
      "netSavings": 5,
      "netSavingsPer100Shows": 250.0,
      "simNetSavingsPer1000Chars": 50.0,
      "idealNetSavingsPer1000Chars": 75.0,
      "simCliP50MS": 1.0,
      "simCliP95MS": 2.0,
      "simCliP99MS": 3.0,
      "editorMeasuredP95MS": null,
      "lateRatePercent": 10.0,
      "cancelRatePercent": 5.0,
      "usableBeforeNextKeyRatePercent": 50.0,
      "visibleReplacements": 0,
      "avgStableDisplayMS": 40.0,
      "flickerReappearances": 0,
      "repeatShows": 0
    }
    """
    let decoded = try JSONDecoder().decode(V2PassageSummary.self, from: Data(legacyJSON.utf8))
    check(decoded.group == "all" && approx(decoded.simCliP95MS, 2.0) && approx(decoded.lateRatePercent, 10.0),
          "legacy summary fields must decode unchanged")
    check(decoded.modelAttempts == 0 && decoded.missedModelDeadlines == 0 && decoded.debounceMisses == 0,
          "missing timing counters must default to 0 for legacy reports")
    check(decoded.missedModelDeadlineRatePercent == nil && decoded.debounceMissRatePercent == nil,
          "missing timing rates must default to nil for legacy reports")
    check(decoded.simKeyToVisibleP50MS == nil && decoded.simKeyToVisibleP95MS == nil && decoded.simKeyToVisibleP99MS == nil,
          "missing key-to-visible percentiles must default to nil for legacy reports")
}

@main
enum HarnessTestsRunner {
    static func main() {
        do {
            testReferenceNetSavingsMath()
            testZeroDenominatorsAndNegativeNetSavings()
            testMultiWordAcceptance()
            testSkippedSpanNonDoubleCounting()
            testBoundaryTimingAndTypingContinuation()
            testRealisticEditorScenarios()
            try testAppParityOnSyntheticSequences()
            try testSealedHoldoutGuard()
            testStratificationAndCandidateAvailability()
            try testStage2PoliciesAndRollback()
            try testStage4UnifiedPolicyAndAblations()
            try testDifferentialAppVsHarnessParityAndRealCalibration()
            try testHit3InvariantAndMRRReferenceMath()
            try testHybridAndLegacyModelPoliciesAndCadences()
            testStabilityMetricsAndStrongDictImmediate()
            testSimulatedModelAttemptReportedAtStart()
            testSimulatedTimingSeparatesDebounceAndModelDeadlines()
            try testSimulatedKeyToVisibleSummaryMetricsAndDecoding()
            print("Task 1.4 + Stage 2 + Stage 4 + Stage 4.5 + Stage 4.6 harness TDD tests: all 18 suites passed")
        } catch {
            fputs("FAIL: \(error)\n", stderr)
            exit(1)
        }
    }
}
