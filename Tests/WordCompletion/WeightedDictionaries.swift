import Foundation

func checkWeightedDictionaries(in directory: URL) throws {
    let weightedDir = directory.appendingPathComponent("weighted-next-word")
    try FileManager.default.createDirectory(at: weightedDir, withIntermediateDirectories: true)

    let legacyJSON = """
    {
      "one": {
        "добрый": "день",
        "обратную": "реакцию",
        "качественные": "дороги"
      },
      "two": {
        "за обратную": "связь",
        "отправлю на": "согласование"
      }
    }
    """
    try Data(legacyJSON.utf8).write(to: weightedDir.appendingPathComponent("next_words.json"))

    // 1. Controlled weighted dataset covering:
    // - confident leader
    // - exact tie
    // - missing 2nd-place data (single published row -> NEVER 100% probability)
    // - truncation before top-5 (total > sum of stored candidates)
    // - conflict between 1-word and 2-word context
    // - unknown word
    // - manual phrase (manual-only & manual merged with corpus, NO fabricated frequency)
    let weightedJSON = """
    {
      "version": 1,
      "maxCandidates": 5,
      "sharesNote": "published_combinations_only",
      "one": {
        "добрый": {
          "total": 100,
          "observed": 3,
          "margin": 65,
          "candidates": [
            {"word": "день", "freq": 80, "manual": false},
            {"word": "вечер", "freq": 15, "manual": false},
            {"word": "путь", "freq": 5, "manual": false}
          ]
        },
        "выбрать": {
          "total": 100,
          "observed": 2,
          "margin": 0,
          "candidates": [
            {"word": "вариант", "freq": 50, "manual": false},
            {"word": "режим", "freq": 50, "manual": false}
          ]
        },
        "качественные": {
          "total": 40,
          "observed": 1,
          "candidates": [
            {"word": "дороги", "freq": 40, "manual": false}
          ]
        },
        "обратную": {
          "total": 100,
          "observed": 2,
          "margin": 20,
          "candidates": [
            {"word": "реакцию", "freq": 60, "manual": false},
            {"word": "сторону", "freq": 40, "manual": false}
          ]
        },
        "много": {
          "total": 200,
          "observed": 8,
          "margin": 20,
          "candidates": [
            {"word": "времени", "freq": 50, "manual": false},
            {"word": "людей", "freq": 30, "manual": false},
            {"word": "вопросов", "freq": 25, "manual": false},
            {"word": "работы", "freq": 25, "manual": false},
            {"word": "деталей", "freq": 20, "manual": false}
          ]
        }
      },
      "two": {
        "за обратную": {
          "total": 100,
          "observed": 2,
          "margin": 80,
          "candidates": [
            {"word": "связь", "freq": 90, "manual": true},
            {"word": "сторону", "freq": 10, "manual": false}
          ]
        },
        "отправлю на": {
          "total": 0,
          "observed": 0,
          "candidates": [
            {"word": "согласование", "manual": true}
          ]
        },
        "буду на": {
          "total": 75,
          "observed": 2,
          "margin": 15,
          "candidates": [
            {"word": "связи", "manual": true},
            {"word": "месте", "freq": 45, "manual": false},
            {"word": "работе", "freq": 30, "manual": false}
          ]
        },
        "по этому": {
          "total": 110,
          "observed": 3,
          "margin": 20,
          "candidates": [
            {"word": "вопросу", "freq": 10, "manual": true},
            {"word": "поводу", "freq": 60},
            {"word": "случаю", "freq": 40}
          ]
        }
      }
    }
    """
    let weightedURL = weightedDir.appendingPathComponent("next_words_weighted.json")
    try Data(weightedJSON.utf8).write(to: weightedURL)

    let weighted = try NextWordIndex.load(in: weightedDir)
    precondition(weighted.loadSource == .weighted, "Expected weighted resource to load")
    precondition(weighted.isWeighted)

    // 1a. Confident leader
    let leaderLookup = weighted.lookup(before: "добрый ", startsAtFieldStart: true)
    precondition(leaderLookup.twoWord == nil)
    precondition(!leaderLookup.hasContextConflict)
    let leaderEntry = leaderLookup.oneWord!
    precondition(leaderEntry.contextOrder == .oneWord)
    precondition(leaderEntry.totalObservedFrequency == 100)
    precondition(leaderEntry.observedContinuations == 3)
    precondition(leaderEntry.marginOverSecond == 65)
    precondition(leaderEntry.candidates.map(\.word) == ["день", "вечер", "путь"])
    let topLeader = leaderEntry.candidates[0]
    precondition(topLeader.contextOrder == .oneWord)
    precondition(topLeader.frequency == 80)
    precondition(topLeader.totalObservedFrequency == 100)
    precondition(topLeader.observedContinuations == 3)
    precondition(topLeader.marginOverSecond == 65)
    precondition(topLeader.hasCompetingData)
    precondition(!topLeader.isSinglePublishedObservation)
    precondition(!topLeader.isTie)
    precondition(!topLeader.isManual)
    precondition(!topLeader.isLegacyFallback)
    precondition(abs((topLeader.publishedShare ?? -1) - 0.8) < 1e-9)
    precondition(abs((topLeader.relativeMarginOverSecond ?? -1) - 0.65) < 1e-9)
    let runnerUp = leaderEntry.candidates[1]
    precondition(runnerUp.frequency == 15)
    precondition(runnerUp.marginOverSecond == nil)
    precondition(abs((runnerUp.publishedShare ?? -1) - 0.15) < 1e-9)
    precondition(weighted.predict(before: "добрый ", startsAtFieldStart: true) == "день")

    // 1b. Exact tie
    let tieLookup = weighted.lookup(before: "выбрать ", startsAtFieldStart: true)
    let tieCandidates = tieLookup.oneWord!.candidates
    precondition(tieCandidates.map(\.word) == ["вариант", "режим"])
    precondition(tieCandidates[0].marginOverSecond == 0)
    precondition(tieCandidates[0].isTie)
    precondition(tieCandidates[0].hasCompetingData)
    precondition(abs((tieCandidates[0].publishedShare ?? -1) - 0.5) < 1e-9)
    precondition(abs((tieCandidates[0].relativeMarginOverSecond ?? -1) - 0.0) < 1e-9)

    // 1c. Missing 2nd-place data: NEVER treat a single published row as 100% probability!
    let singleRowLookup = weighted.lookup(before: "более качественные ", startsAtFieldStart: true)
    precondition(singleRowLookup.twoWord == nil)
    let singleEntry = singleRowLookup.oneWord!
    precondition(singleEntry.totalObservedFrequency == 40)
    precondition(singleEntry.observedContinuations == 1)
    precondition(singleEntry.marginOverSecond == nil)
    let singleCandidate = singleEntry.candidates[0]
    precondition(singleCandidate.word == "дороги")
    precondition(singleCandidate.frequency == 40)
    precondition(singleCandidate.marginOverSecond == nil)
    precondition(singleCandidate.relativeMarginOverSecond == nil)
    precondition(singleCandidate.publishedShare == nil, "Single published row must never report 100% probability")
    precondition(!singleCandidate.hasCompetingData)
    precondition(singleCandidate.isSinglePublishedObservation)
    precondition(!singleCandidate.isTie)

    // 1d. Truncation to top 5 preserves total observed frequency before truncation
    let truncatedLookup = weighted.lookup(before: "много ", startsAtFieldStart: true)
    let truncated = truncatedLookup.oneWord!
    precondition(truncated.candidates.count == 5)
    precondition(truncated.totalObservedFrequency == 200)
    precondition(truncated.observedContinuations == 8)
    precondition(abs((truncated.candidates[0].publishedShare ?? -1) - 0.25) < 1e-9)
    precondition(abs((truncated.candidates[4].publishedShare ?? -1) - 0.10) < 1e-9)

    // 1e. Conflict between 1-word and 2-word context
    let conflictLookup = weighted.lookup(before: "Спасибо за обратную ", startsAtFieldStart: true)
    precondition(conflictLookup.hasContextConflict)
    precondition(conflictLookup.twoWord?.contextOrder == .twoWord)
    precondition(conflictLookup.twoWord?.candidates.map(\.word) == ["связь", "сторону"])
    precondition(conflictLookup.twoWord?.candidates[0].isManual == true)
    precondition(conflictLookup.twoWord?.candidates[0].frequency == 90)
    precondition(conflictLookup.oneWord?.contextOrder == .oneWord)
    precondition(conflictLookup.oneWord?.candidates.map(\.word) == ["реакцию", "сторону"])
    precondition(conflictLookup.candidates.map(\.word) == ["связь", "сторону", "реакцию"])
    precondition(conflictLookup.candidates[0].contextOrder == .twoWord)
    precondition(conflictLookup.candidates[2].contextOrder == .oneWord)
    precondition(weighted.predict(before: "Спасибо за обратную ", startsAtFieldStart: true) == "связь")

    // 1f. Unknown word
    let unknownLookup = weighted.lookup(before: "неизвестноеслово ", startsAtFieldStart: true)
    precondition(unknownLookup.twoWord == nil && unknownLookup.oneWord == nil && unknownLookup.candidates.isEmpty)
    precondition(!unknownLookup.hasContextConflict)
    precondition(weighted.predict(before: "неизвестноеслово ", startsAtFieldStart: true) == nil)

    // 1g. Manual-only phrase: NO fabricated frequency
    let manualOnlyLookup = weighted.lookup(before: "отправлю на ", startsAtFieldStart: true)
    let manualEntry = manualOnlyLookup.twoWord!
    precondition(manualEntry.totalObservedFrequency == 0)
    precondition(manualEntry.observedContinuations == 0)
    precondition(manualEntry.marginOverSecond == nil)
    let manualCandidate = manualEntry.candidates[0]
    precondition(manualCandidate.word == "согласование")
    precondition(manualCandidate.isManual)
    precondition(manualCandidate.frequency == nil, "Manual phrase must not receive fabricated frequency")
    precondition(manualCandidate.publishedShare == nil)
    precondition(manualCandidate.marginOverSecond == nil)
    precondition(!manualCandidate.hasCompetingData)
    precondition(!manualCandidate.isSinglePublishedObservation)

    // 1h. Manual phrase merged onto corpus key: manual has nil freq while corpus competitors stay intact
    let mergedManualLookup = weighted.lookup(before: "буду на ", startsAtFieldStart: true)
    let mergedCandidates = mergedManualLookup.twoWord!.candidates
    precondition(mergedCandidates.map(\.word) == ["связи", "месте", "работе"])
    precondition(mergedCandidates[0].isManual && mergedCandidates[0].frequency == nil && mergedCandidates[0].publishedShare == nil && mergedCandidates[0].marginOverSecond == nil)
    precondition(!mergedCandidates[1].isManual && mergedCandidates[1].frequency == 45 && mergedCandidates[1].marginOverSecond == 15)
    precondition(!mergedCandidates[2].isManual && mergedCandidates[2].frequency == 30 && mergedCandidates[2].marginOverSecond == nil)
    precondition(mergedCandidates[1].totalObservedFrequency == 75)

    // 1i. Manual phrase that was a lower-ranked corpus word keeps its real freq and does NOT steal corpus leader's margin
    let rankedManual = weighted.lookup(before: "по этому ", startsAtFieldStart: true).twoWord!.candidates
    precondition(rankedManual.map(\.word) == ["вопросу", "поводу", "случаю"])
    precondition(rankedManual[0].isManual && rankedManual[0].frequency == 10 && rankedManual[0].marginOverSecond == nil)
    precondition(!rankedManual[1].isManual && rankedManual[1].frequency == 60 && rankedManual[1].marginOverSecond == 20)
    precondition(!rankedManual[2].isManual && rankedManual[2].frequency == 40 && rankedManual[2].marginOverSecond == nil)

    // 2. Fallback behavior: missing, corrupted, unsupported version, schema-invalid
    let missingDir = directory.appendingPathComponent("fallback-missing")
    try FileManager.default.createDirectory(at: missingDir, withIntermediateDirectories: true)
    try Data(legacyJSON.utf8).write(to: missingDir.appendingPathComponent("next_words.json"))
    let fromMissing = try NextWordIndex.load(in: missingDir)
    precondition(fromMissing.loadSource == .legacyFallback && !fromMissing.isWeighted)
    precondition(fromMissing.predict(before: "Спасибо за обратную ", startsAtFieldStart: true) == "связь")
    let legacyLookup = fromMissing.lookup(before: "Спасибо за обратную ", startsAtFieldStart: true)
    precondition(legacyLookup.twoWord?.candidates.first?.isLegacyFallback == true)
    precondition(legacyLookup.twoWord?.candidates.first?.frequency == nil)
    precondition(legacyLookup.twoWord?.candidates.first?.publishedShare == nil)
    precondition(legacyLookup.hasContextConflict)

    func checkFallback(badWeightedJSON: String, label: String) throws {
        let dir = directory.appendingPathComponent("fallback-\(label)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(legacyJSON.utf8).write(to: dir.appendingPathComponent("next_words.json"))
        try Data(badWeightedJSON.utf8).write(to: dir.appendingPathComponent("next_words_weighted.json"))
        let loaded = try NextWordIndex.load(in: dir)
        precondition(loaded.loadSource == .legacyFallback, "Expected fallback for \(label)")
        precondition(loaded.predict(before: "добрый ", startsAtFieldStart: true) == "день", "Legacy predict failed for \(label)")
    }

    try checkFallback(badWeightedJSON: "{corrupted json", label: "corrupted")
    try checkFallback(badWeightedJSON: #"{"version": 99, "maxCandidates": 5, "one": {}, "two": {}}"#, label: "unsupported-version")
    try checkFallback(badWeightedJSON: #"{"version": 0, "maxCandidates": 5, "one": {}, "two": {}}"#, label: "zero-version")
    try checkFallback(badWeightedJSON: """
        {
          "version": 1,
          "maxCandidates": 5,
          "one": {
            "качественные": {
              "total": 40,
              "observed": 1,
              "margin": 40,
              "candidates": [{"word": "дороги", "freq": 40, "manual": false}]
            }
          },
          "two": {}
        }
        """, label: "fabricated-margin-single-row")
    try checkFallback(badWeightedJSON: """
        {
          "version": 1,
          "maxCandidates": 5,
          "one": {
            "добрый": {
              "total": 10,
              "observed": 1,
              "candidates": [{"word": "день", "manual": false}]
            }
          },
          "two": {}
        }
        """, label: "non-manual-missing-freq")
    try checkFallback(badWeightedJSON: """
        {
          "version": 1,
          "maxCandidates": 5,
          "one": {
            "много": {
              "total": 60,
              "observed": 6,
              "margin": 0,
              "candidates": [
                {"word": "один", "freq": 10, "manual": false},
                {"word": "два", "freq": 10, "manual": false},
                {"word": "три", "freq": 10, "manual": false},
                {"word": "четыре", "freq": 10, "manual": false},
                {"word": "пять", "freq": 10, "manual": false},
                {"word": "шесть", "freq": 10, "manual": false}
              ]
            }
          },
          "two": {}
        }
        """, label: "too-many-candidates")

    // 3. Multi-candidate weighted completion lookup in WordCompletionIndex
    let completionWords: Set<String> = [
        "предложение", "предложения", "предложений", "предложить", "предложил", "предложила", "предложили",
        "образ", "образец", "образование",
        "schedule", "scheduled", "scheduler", "scheduling",
        "отчет", "отчётность"
    ]
    let ruPrimary: [String: Int] = [
        "предложение": 1000,
        "предложения": 950,
        "предложений": 600,
        "предложить": 550,
        "предложил": 500,   // suffix "ил" has length 2 -> excluded by minimum suffix length (>= 3)
        "предложила": 300,  // suffix "ила" has length 3 -> #5
        "предложили": 200,  // suffix "или" has length 3 -> #6 (truncated by default limit 5)
        "образ": 40,
        "образец": 100,
        "образование": 1000
    ]
    let ruAuxiliary: [String: Int] = [
        "предложение": 800,
        "предложения": 900,
        "предложений": 500,
        "предложить": 400,
        "предложил": 350,
        "предложила": 250,
        "предложили": 150
    ]
    let enPrimary: [String: Int] = [
        "schedule": 500,
        "scheduled": 500,
        "scheduler": 200,
        "scheduling": 100
    ]
    let enAuxiliary: [String: Int] = [
        "schedule": 300,
        "scheduled": 700,
        "scheduler": 100
    ]
    let completionIndex = WordCompletionIndex(
        words: completionWords,
        languageWeights: [
            .ru: .init(counts: ruPrimary, corroborating: ruAuxiliary),
            .en: .init(counts: enPrimary, corroborating: enAuxiliary)
        ]
    )

    // Multi-candidate returns up to 5 forms with primary and auxiliary weights; 2-letter suffix excluded
    let ruCandidates = completionIndex.candidates(for: "предлож")
    precondition(ruCandidates.count == 5)
    precondition(ruCandidates.map(\.word) == ["предложение", "предложения", "предложений", "предложить", "предложила"])
    precondition(ruCandidates.map(\.suffix) == ["ение", "ения", "ений", "ить", "ила"])
    precondition(!ruCandidates.map(\.word).contains("предложил"))
    precondition(ruCandidates[0].primaryWeight == 1000 && ruCandidates[0].auxiliaryWeight == 800)
    precondition(ruCandidates[0].hasPrimaryWeight && ruCandidates[0].hasAuxiliaryWeight && !ruCandidates[0].isRankedScale)
    precondition(ruCandidates[1].primaryWeight == 950 && ruCandidates[1].auxiliaryWeight == 900)

    // Casing rules preserved (lower, Title, UPPER, mixed rejected)
    precondition(completionIndex.candidates(for: "Предлож").map(\.suffix) == ["ение", "ения", "ений", "ить", "ила"])
    precondition(completionIndex.candidates(for: "ПРЕДЛОЖ").map(\.suffix) == ["ЕНИЕ", "ЕНИЯ", "ЕНИЙ", "ИТЬ", "ИЛА"])
    precondition(completionIndex.candidates(for: "ПреДлож").isEmpty)

    // Auxiliary weight breaks primary weight tie (scheduled aux 700 > schedule aux 300)
    let enCandidates = completionIndex.candidates(for: "sched")
    precondition(enCandidates.map(\.word) == ["scheduled", "schedule", "scheduler", "scheduling"])
    precondition(enCandidates.map(\.suffix) == ["uled", "ule", "uler", "uling"])
    precondition(enCandidates[0].primaryWeight == 500 && enCandidates[0].auxiliaryWeight == 700)
    precondition(enCandidates[3].primaryWeight == 100 && !enCandidates[3].hasAuxiliaryWeight && enCandidates[3].auxiliaryWeight == 0)

    // Exact-match protection preserved
    precondition(completionIndex.candidates(for: "образ").isEmpty)
    precondition(completionIndex.candidates(for: "отчет").isEmpty)

    // Minimum prefix length (>= 3) and minimum suffix length (>= 3) preserved
    precondition(completionIndex.candidates(for: "пр").isEmpty)
    precondition(completionIndex.candidates(for: "schedu").map(\.word) == ["scheduled", "scheduler", "scheduling"])
    precondition(!completionIndex.candidates(for: "schedu").map(\.word).contains("schedule")) // suffix "le" < 3

    // Suffix-only and е/ё preservation (decomposed ё -> canonical NFC)
    let yoCandidates = completionIndex.candidates(for: "отче\u{0308}т")
    precondition(yoCandidates.count == 1 && yoCandidates[0].word == "отчётность" && yoCandidates[0].suffix == "ность")

    // Consistent with legacy rankedSuffixes(for:)
    precondition(completionIndex.rankedSuffixes(for: "предлож") == Array(ruCandidates.prefix(3).map(\.suffix)))
    precondition(completionIndex.rankedSuffixes(for: "sched") == Array(enCandidates.prefix(3).map(\.suffix)))

    // 4. End-to-end check on bundled resources
    let bundledResources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    let bundledNext = try NextWordIndex.load(in: bundledResources)
    precondition(bundledNext.predict(before: "Спасибо за обратную ", startsAtFieldStart: true) == "связь")
    let bundledVocabulary = try CompletionVocabulary.index(
        words: LayoutData.shared.wordsRu.union(LayoutData.shared.wordsEn),
        resources: bundledResources
    )
    let realPredlozh = bundledVocabulary.candidates(for: "предлож")
    precondition(realPredlozh.count == 5)
    precondition(realPredlozh.allSatisfy { $0.primaryWeight > 0 && $0.hasPrimaryWeight && $0.suffix.count >= 3 })
    precondition(realPredlozh.contains { $0.hasAuxiliaryWeight && $0.auxiliaryWeight > 0 })
    precondition(bundledVocabulary.rankedSuffixes(for: "предлож") == Array(realPredlozh.prefix(3).map(\.suffix)))

    print("PASS weighted next-word, fallback, and multi-candidate completion tests")
}
