import Foundation

func runPolicyTests(check: (Bool, String) -> Void) {
    // 1. Controlled weighted NextWordIndex fixture covering:
    // - weak 1-word-only single published observation ("качественные" -> "дороги", observed: 1 -> NEVER 100%!)
    // - generic synthetic 1-word-only weak associations (proves algorithmic policy, ZERO hardcoded words)
    // - strong 1-word competing leader ("добрый" -> "день", 80/100, margin 65)
    // - tie 1-word ("выбрать" -> "вариант"/"режим", 50/50, margin 0)
    // - strong 2-word manual phrase ("за обратную" -> "связь")
    // - manual-only phrase with no fabricated frequency ("отправлю на" -> "согласование")
    // - strong 2-word corpus leader ("на следующей" -> "неделе", 85/100, margin 75)
    // - weak 2-word single published observation ("проверить новый" -> "модуль", observed: 1)
    // - corroborated 2-word + 1-word agreement ("до сих" -> "пор" + "сих" -> "пор")
    let weightedJSON = """
    {
      "version": 1,
      "maxCandidates": 5,
      "one": {
        "качественные": {
          "total": 40,
          "observed": 1,
          "candidates": [
            {"word": "дороги", "freq": 40, "manual": false}
          ]
        },
        "обычные": {
          "total": 45,
          "observed": 1,
          "candidates": [
            {"word": "предметы", "freq": 45, "manual": false}
          ]
        },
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
        "обратную": {
          "total": 100,
          "observed": 2,
          "margin": 20,
          "candidates": [
            {"word": "сторону", "freq": 60, "manual": false},
            {"word": "реакцию", "freq": 40, "manual": false}
          ]
        },
        "сих": {
          "total": 50,
          "observed": 1,
          "candidates": [
            {"word": "пор", "freq": 50, "manual": false}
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
        "на следующей": {
          "total": 100,
          "observed": 2,
          "margin": 70,
          "candidates": [
            {"word": "неделе", "freq": 85, "manual": false},
            {"word": "встрече", "freq": 15, "manual": false}
          ]
        },
        "проверить новый": {
          "total": 20,
          "observed": 1,
          "candidates": [
            {"word": "модуль", "freq": 20, "manual": false}
          ]
        },
        "до сих": {
          "total": 50,
          "observed": 1,
          "candidates": [
            {"word": "пор", "freq": 50, "manual": false}
          ]
        }
      }
    }
    """
    let weightedNext = try! NextWordIndex.decodeWeighted(from: Data(weightedJSON.utf8))
    let legacyNext = NextWordIndex(
        one: ["качественные": "дороги", "обычные": "предметы", "обратную": "сторону"],
        two: ["за обратную": "связь"]
    )
    let bundledLegacyNextURL = URL(fileURLWithPath: "Sources/Keyboop/Resources/next_words.json")
    let bundledLegacyNext = (try? Data(contentsOf: bundledLegacyNextURL))
        .flatMap { try? JSONDecoder().decode(NextWordIndex.self, from: $0) }

    let ruPrimary: [String: Int] = [
        "предложение": 1000, "предложения": 950, "предложений": 600, "предложить": 550,
        "пожалуйста": 500, "макет": 300, "макетирование": 10, "образ": 40, "образование": 1000
    ]
    let ruAux: [String: Int] = [
        "предложение": 800, "предложения": 900, "предложений": 500, "предложить": 400,
        "пожалуйста": 500
    ]
    let enPrimary: [String: Int] = [
        "presentation": 50, "president": 49, "pressure": 32, "present": 15, "schedule": 200
    ]
    let completionIndex = WordCompletionIndex(
        words: Set(ruPrimary.keys).union(enPrimary.keys),
        languageWeights: [
            .ru: .init(counts: ruPrimary, corroborating: ruAux),
            .en: .init(counts: enPrimary)
        ]
    )

    let weightedSilent = PredictionDecision.Policy.weighted(uncertainty: .silent)
    let weightedWait = PredictionDecision.Policy.weighted(uncertainty: .waitForLetters)
    let weightedModel = PredictionDecision.Policy.weighted(uncertainty: .queryLocalModel)

    // An independently supported short ending should survive the length filter.
    let greeting = WordCompletionIndex(words: ["привет","приводит","привести","спаси","спасибо"],
        languageWeights: [.ru: .init(counts: ["привет": 200, "приводит": 90, "привести": 60, "спасибо": 200],
                                     corroborating: ["привет": 180, "приводит": 10, "привести": 8])])
    for input in ["прив", "Прив", "ПРИВ"] {
        let result = PredictionDecision.evaluate(before: input, after: "", startsAtFieldStart: true,
            trigger: .completion(useContext: true), index: greeting, next: nil, policy: weightedModel)
        let wanted = input == "ПРИВ" ? "ЕТ" : "ет"
        if case let .confident(item) = result {
            check(item.suffix == wanted && !result.shouldQueryModel, "two-letter consensus completion " + input)
            let query = result.systemQuery(before: input, startsAtFieldStart: true)!
            check(query.gate(result, finding: .complete) == result,
                  "both corpora confirm a short ending despite macOS accepting " + input)
            check(query.gate(result, finding: .likelyTypo) == .forbid(.spellcheck),
                  "short ending never overrides typo protection")
            let ordinary = PredictionDecision.Decision.confident(.init(prefix: input, suffix: wanted,
                source: .dictionary, corroborated: true))
            check(query.gate(ordinary, finding: .complete) == .forbid(.spellcheck),
                  "context alone cannot override a completed word")
        } else { check(false, "two-letter consensus completion " + input) }
    }
    let closedWord = PredictionDecision.evaluate(before: "спаси", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: greeting, next: nil, policy: weightedModel)
    check(closedWord == .forbid(.completedWord), "preserve genuine short completed words")
    let conflict = WordCompletionIndex(words: ["привет","приводит"], languageWeights: [
        .ru: .init(counts: ["привет": 200,"приводит": 90], corroborating: ["привет": 2,"приводит": 80])])
    let uncertain = PredictionDecision.evaluate(before: "прив", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: conflict, next: nil, policy: weightedModel)
    check(uncertain.shouldQueryModel, "a conflicting short completion cannot bypass uncertainty")

    let inPhrase = PredictionDecision.evaluate(before: "Это прив", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: greeting, next: nil, policy: weightedModel)
    check(inPhrase.shouldQueryModel, "context may require a different ending than the standalone greeting")
    let inflections = WordCompletionIndex(words: ["подготовка","подготовки"], languageWeights: [
        .ru: .init(counts: ["подготовка": 200,"подготовки": 115], corroborating: ["подготовка": 100,"подготовки": 90])])
    let inContext = PredictionDecision.evaluate(before: "План подгот", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: inflections, next: nil, policy: weightedModel)
    check(inContext.shouldQueryModel, "defer competing Russian inflections to the contextual model")
    // --- Test 1: Weak 1-word-only association NOT auto-shown under weighted policy (weighted & legacy table) ---
    let weakWeighted = PredictionDecision.evaluate(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedSilent
    )
    if case let .uncertain(info) = weakWeighted {
        check(info.rejectedCandidate == "дороги" && !weakWeighted.shouldQueryModel,
              "weighted policy rejects weak 1-word single-observation 'более качественные '")
    } else {
        check(false, "expected .uncertain for 'более качественные ', got \(weakWeighted)")
    }
    check(weakWeighted.choice == .skip(.noMatch), "silent uncertainty never emits dictionary choice")

    let weakGeneric = PredictionDecision.evaluate(
        before: "Нужны обычные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedSilent
    )
    if case let .uncertain(info) = weakGeneric {
        check(info.rejectedCandidate == "предметы",
              "generic algorithmic rejection applies to any uncorroborated single-row 1-word entry")
    } else {
        check(false, "expected .uncertain for generic 1-word single-row, got \(weakGeneric)")
    }

    let weakCompetingOneWord = PredictionDecision.evaluate(
        before: "Привет добрый ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedSilent
    )
    if case let .uncertain(info) = weakCompetingOneWord {
        check(info.reason == .weakOneWordAssociation && info.rejectedCandidate == "день",
              "uncorroborated 1-word-only corpus next-word is weak by default")
    } else {
        check(false, "expected .uncertain for uncorroborated 1-word corpus entry, got \(weakCompetingOneWord)")
    }

    var allowStrongOneWord = weightedSilent
    allowStrongOneWord.allowUncorroboratedOneWordNextWord = true
    let strongOneWordAllowed = PredictionDecision.evaluate(
        before: "Привет добрый ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: allowStrongOneWord
    )
    check(strongOneWordAllowed.choice == .dictionary(prefix: "", suffix: "день"),
          "tunable threshold allows strong competing 1-word leader when enabled")

    let tieEvenWhenOneWordAllowed = PredictionDecision.evaluate(
        before: "Надо выбрать ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: allowStrongOneWord
    )
    check(tieEvenWhenOneWordAllowed.choice == .skip(.noMatch),
          "tie (margin 0) stays uncertain even when 1-word auto-show is enabled")

    let singleRowTwoWord = PredictionDecision.evaluate(
        before: "Нужно проверить новый ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedSilent
    )
    if case let .uncertain(info) = singleRowTwoWord {
        check(info.reason == .singlePublishedObservation && info.rejectedCandidate == "модуль",
              "uncorroborated single published 2-word row is never treated as 100%")
    } else {
        check(false, "expected .uncertain for uncorroborated single-row 2-word, got \(singleRowTwoWord)")
    }

    let corroboratedSingleRow = PredictionDecision.evaluate(
        before: "До сих ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedSilent
    )
    if case let .confident(suggestion) = corroboratedSingleRow {
        check(suggestion.suffix == "пор" && suggestion.corroborated,
              "2-word + 1-word agreement corroborates continuation")
    } else {
        check(false, "expected corroborated .confident for 'До сих ', got \(corroboratedSingleRow)")
    }

    // Legacy fallback table (next_words.json) under weighted policy vs legacy policy
    let weakOnLegacyTable = PredictionDecision.evaluate(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: legacyNext,
        policy: weightedSilent
    )
    check(weakOnLegacyTable.choice == .skip(.noMatch),
          "weighted policy rejects unweighted 1-word-only entry from legacy table")

    if let bundledLegacyNext {
        let realWeak = PredictionDecision.evaluate(
            before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
            trigger: .nextWord, index: completionIndex, next: bundledLegacyNext,
            policy: weightedSilent
        )
        let realStrong = PredictionDecision.evaluate(
            before: "Спасибо за обратную ", after: "", startsAtFieldStart: true,
            trigger: .nextWord, index: completionIndex, next: bundledLegacyNext,
            policy: weightedSilent
        )
        let realLegacyRollback = PredictionDecision.resolve(
            before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
            trigger: .nextWord, index: completionIndex, next: bundledLegacyNext,
            policy: .legacy
        )
        check(realWeak.choice == .skip(.noMatch) && realStrong.choice == .dictionary(prefix: "", suffix: "связь")
              && realLegacyRollback == .dictionary(prefix: "", suffix: "дороги"),
              "bundled next_words.json: weighted hides 'дороги', keeps 'связь', legacy rollback keeps 0.6.2")
    }

    // --- Test 2: Strong 2-word / manual phrase preserved fast with 0 model calls ---
    var modelCalls = 0
    let strongManual = PredictionDecision.runPipeline(
        before: "Спасибо за обратную ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedModel, guards: .automatic,
        spellCheck: { _ in .complete },
        queryModel: { _ in modelCalls += 1; return "реакцию" }
    )
    check(strongManual.suffix == "связь" && modelCalls == 0,
          "'Спасибо за обратную ' keeps fast confident 'связь' with 0 model calls")

    let manualOnlyNoFreq = PredictionDecision.runPipeline(
        before: "Сегодня отправлю на ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedModel, guards: .automatic,
        spellCheck: { _ in .complete },
        queryModel: { _ in modelCalls += 1; return "проверку" }
    )
    check(manualOnlyNoFreq.suffix == "согласование" && modelCalls == 0,
          "manual-only phrase with nil freq stays confident with 0 model calls")

    let strongTwoWordCorpus = PredictionDecision.runPipeline(
        before: "Созвон на следующей ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedModel, guards: .automatic,
        spellCheck: { _ in .complete },
        queryModel: { _ in modelCalls += 1; return "паре" }
    )
    check(strongTwoWordCorpus.suffix == "неделе" && modelCalls == 0,
          "strong 2-word corpus leader stays confident with 0 model calls")

    // --- Test 3: Precomputed post-accept follow-up goes through EXACT SAME policy rules ---
    let prepWeakWeighted = PredictionDecision.prepareNextWord(
        before: "Хочу более качественные ", startsAtFieldStart: true,
        next: weightedNext, policy: weightedModel
    )
    let prepWeakLegacy = PredictionDecision.prepareNextWord(
        before: "Хочу более качественные ", startsAtFieldStart: true,
        next: weightedNext, policy: .legacy
    )
    let prepStrongWeighted = PredictionDecision.prepareNextWord(
        before: "Спасибо за обратную ", startsAtFieldStart: true,
        next: weightedNext, policy: weightedModel
    )
    check(prepWeakWeighted == nil && prepWeakLegacy == "дороги" && prepStrongWeighted == "связь",
          "precomputed post-accept follow-up applies exact same policy rules")

    // Even if a raw preparedNextWord is supplied directly to evaluate(), weighted policy still enforces confidence!
    let forcedWeakPrepared = PredictionDecision.evaluate(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        preparedNextWord: "дороги", policy: weightedSilent
    )
    let forcedStrongPrepared = PredictionDecision.evaluate(
        before: "Спасибо за обратную ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        preparedNextWord: "связь", policy: weightedSilent
    )
    check(forcedWeakPrepared.choice == .skip(.noMatch) && forcedStrongPrepared.choice == .dictionary(prefix: "", suffix: "связь"),
          "direct preparedNextWord cannot bypass weighted policy")

    // --- Test 4: Protected priority keeps priority and makes 0 model calls ---
    modelCalls = 0
    let personalTerm = PredictionDecision.runPipeline(
        before: "Проверь сборку в Xco", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        dictionaryCompletion: { $0 == "Xco" ? "Xcode" : nil },
        policy: weightedModel, guards: .automatic,
        spellCheck: { _ in .likelyTypo }, // protected priority is immune to spellcheck & never calls model
        queryModel: { _ in modelCalls += 1; return "deproj" }
    )
    check(personalTerm.suffix == "de" && modelCalls == 0,
          "explicit personal term retains protected priority with 0 model calls")

    let glossaryTerm = PredictionDecision.runPipeline(
        before: "Открыл Keyb", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        references: PredictionReferenceIndex(glossary: "Keyboop"),
        policy: weightedModel, guards: .automatic,
        spellCheck: { _ in .likelyTypo },
        queryModel: { _ in modelCalls += 1; return "oard" }
    )
    check(glossaryTerm.suffix == "oop" && modelCalls == 0,
          "glossary retains protected priority with 0 model calls")

    let replyChoice = PredictionDecision.runPipeline(
        before: "Пришлю ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        replySuffix: { _, _ in "отчёт" },
        policy: weightedModel, guards: .automatic,
        spellCheck: { _ in .likelyTypo },
        queryModel: { _ in modelCalls += 1; return "завтра" }
    )
    check(replyChoice.suffix == "отчёт" && modelCalls == 0,
          "incoming reply retains protected priority with 0 model calls")

    // --- Test 5: Hard-forbid cases -> 0 model calls AND 0 suggestions (auto AND manual!) ---
    func assertHardForbid(_ label: String, before: String, after: String = "",
                          trigger: PredictionDecision.Trigger,
                          guards: PredictionDecision.GuardContext = .automatic,
                          spellCheck: ((SystemWordQuery) -> SystemWordFinding)? = nil) {
        var calls = 0
        let autoRes = PredictionDecision.runPipeline(
            before: before, after: after, startsAtFieldStart: true,
            trigger: trigger, index: completionIndex, next: weightedNext,
            policy: weightedModel, guards: guards,
            spellCheck: spellCheck,
            queryModel: { _ in calls += 1; return "shouldNeverRun" }
        )
        var manualGuards = guards
        manualGuards.requested = true
        let manualRes = PredictionDecision.runPipeline(
            before: before, after: after, startsAtFieldStart: true,
            trigger: trigger, index: completionIndex, next: weightedNext,
            policy: weightedModel, guards: manualGuards,
            spellCheck: spellCheck,
            queryModel: { _ in calls += 1; return "shouldNeverRun" }
        )
        check(calls == 0 && autoRes.decision.isForbidden && autoRes.suffix == nil
              && manualRes.decision.isForbidden && manualRes.suffix == nil && manualRes.alternatives.isEmpty,
              "hard forbid (\(label)): 0 model calls and 0 suggestions even on manual trigger")
    }

    assertHardForbid("completed word in index", before: "present", trigger: .completion(useContext: true))
    assertHardForbid("completed word RU in index", before: "образ", trigger: .completion(useContext: true))
    assertHardForbid("system spelling complete BEFORE model", before: "unknw", trigger: .completion(useContext: true),
                     spellCheck: { _ in .complete })
    assertHardForbid("system spelling likelyTypo completion BEFORE model", before: "makte", trigger: .completion(useContext: true),
                     spellCheck: { _ in .likelyTypo })
    assertHardForbid("system spelling likelyTypo nextWord BEFORE model", before: "Отправил makte ", trigger: .nextWord,
                     spellCheck: { _ in .likelyTypo })
    assertHardForbid("Secure Input", before: "Спасибо за обратную ", trigger: .nextWord,
                     guards: PredictionDecision.GuardContext(secureInput: true))
    assertHardForbid("private field", before: "Спасибо за обратную ", trigger: .nextWord,
                     guards: PredictionDecision.GuardContext(privateField: true))
    assertHardForbid("mode disabled", before: "Спасибо за обратную ", trigger: .nextWord,
                     guards: PredictionDecision.GuardContext(modeDisabled: true))
    assertHardForbid("active selection", before: "Спасибо за обратную ", trigger: .nextWord,
                     guards: PredictionDecision.GuardContext(hasSelection: true))
    assertHardForbid("right text", before: "Спасибо за обратную ", after: " связь", trigger: .nextWord)
    assertHardForbid("URL completion", before: "https://example.com/sched", trigger: .completion(useContext: true))
    assertHardForbid("path completion", before: "/usr/local/sched", trigger: .completion(useContext: true))
    assertHardForbid("URL next-word", before: "https://example.com ", trigger: .nextWord)
    assertHardForbid("path next-word", before: "/usr/local/bin ", trigger: .nextWord)
    assertHardForbid("inside code", before: "test `let pres", trigger: .completion(useContext: true))
    assertHardForbid("cancelled request", before: "Спасибо за обратную ", trigger: .nextWord,
                     guards: PredictionDecision.GuardContext(cancelled: true))

    // --- Test 6: Uncertainty actions comparison & NEVER fall back to weak candidate on timeout/disabled ---
    var silentCalls = 0
    let silentRes = PredictionDecision.runPipeline(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedSilent, guards: .automatic,
        queryModel: { _ in silentCalls += 1; return "решения" }
    )
    check(silentCalls == 0 && silentRes.suffix == nil,
          "uncertainty .silent makes 0 model calls and stays silent")

    var waitCalls = 0
    let waitRes = PredictionDecision.runPipeline(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedWait, guards: .automatic,
        queryModel: { _ in waitCalls += 1; return "решения" }
    )
    check(waitCalls == 0 && waitRes.suffix == nil,
          "uncertainty .waitForLetters makes 0 model calls and waits for letters")

    var enabledModelCalls = 0
    let modelSuccess = PredictionDecision.runPipeline(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedModel, guards: .automatic,
        queryModel: { _ in enabledModelCalls += 1; return "решения" }
    )
    check(enabledModelCalls == 1 && modelSuccess.suffix == "решения",
          "uncertainty .queryLocalModel queries enabled model and shows model answer")

    var timeoutCalls = 0
    let modelTimeout = PredictionDecision.runPipeline(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedModel, guards: .automatic,
        queryModel: { _ in timeoutCalls += 1; return nil }
    )
    check(timeoutCalls == 1 && modelTimeout.suffix == nil,
          "model timeout/unavailable NEVER falls back to rejected weak candidate")

    var disabledCalls = 0
    let modelDisabled = PredictionDecision.runPipeline(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedModel, guards: PredictionDecision.GuardContext(allowLocalModel: false),
        queryModel: { _ in disabledCalls += 1; return "решения" }
    )
    check(disabledCalls == 0 && modelDisabled.suffix == nil,
          "disabled model makes 0 calls and NEVER falls back to rejected weak candidate")

    // --- Test 7: Manual trigger surfaces close non-forbidden alternatives ---
    let autoAmbiguous = PredictionDecision.runPipeline(
        before: "Нужны качественные предлож", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        policy: weightedSilent, guards: .automatic
    )
    let manualAmbiguous = PredictionDecision.runPipeline(
        before: "Нужны качественные предлож", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        policy: weightedSilent, guards: .manual
    )
    check(autoAmbiguous.suffix == nil && manualAmbiguous.suffix == "ение"
          && manualAmbiguous.alternatives == ["ение", "ения", "ений"],
          "manual trigger surfaces close non-forbidden completion alternatives while auto stays silent")

    let manualTieNext = PredictionDecision.runPipeline(
        before: "Надо выбрать ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedSilent, guards: .manual
    )
    check(manualTieNext.suffix == "вариант" && manualTieNext.alternatives == ["вариант", "режим"],
          "manual trigger surfaces close non-forbidden next-word alternatives")

    // --- Test 8: Candidate cycling preserves policy guarantees & never resurrects forbidden ---
    let cycled1 = PredictionAlternatives.cycle(alternatives: manualAmbiguous.alternatives,
                                               currentIndex: 0, decision: manualAmbiguous.decision)
    let cycled2 = PredictionAlternatives.cycle(alternatives: manualAmbiguous.alternatives,
                                               currentIndex: cycled1?.index, decision: manualAmbiguous.decision)
    let cycled3 = PredictionAlternatives.cycle(alternatives: manualAmbiguous.alternatives,
                                               currentIndex: cycled2?.index, decision: manualAmbiguous.decision)
    check(cycled1?.suffix == "ения" && cycled2?.suffix == "ений" && cycled3?.suffix == "ение",
          "candidate cycling advances and wraps cleanly across non-forbidden alternatives")

    let forbiddenDecision = PredictionDecision.Decision.forbid(.spellcheck)
    check(PredictionAlternatives.suffixes(for: forbiddenDecision, before: "Pres", startsAtFieldStart: true,
                                          index: completionIndex, next: weightedNext).isEmpty
          && PredictionAlternatives.cycle(alternatives: ["entation", "ident"], currentIndex: 0,
                                          decision: forbiddenDecision) == nil,
          "candidate cycling never resurrects forbidden candidates")

    let protectedDecision = PredictionDecision.Decision.protected(.init(prefix: "Xco", suffix: "de", source: .personalDictionary))
    check(PredictionAlternatives.suffixes(for: protectedDecision, before: "Xco", startsAtFieldStart: true,
                                          index: completionIndex, next: weightedNext) == ["de"],
          "protected priority alternatives never mix in weaker dictionary candidates")

    // --- Test 9: Local-only policy defaults & .legacy rollback ---
    let testSuite = UserDefaults(suiteName: "ru.keyboop.test.policy.\(UUID().uuidString)")!
    check(PredictionDecision.Policy.localCurrent(defaults: testSuite, environment: [:]).mode == .legacy,
          "local policy defaults to .legacy for 0.6.2 compatibility/rollback")
    let envWeighted = PredictionDecision.Policy.localCurrent(
        defaults: testSuite,
        environment: [
            "KEYBOOP_PREDICTION_POLICY_MODE": "weightedConfidence",
            "KEYBOOP_PREDICTION_UNCERTAINTY_ACTION": "waitForLetters"
        ]
    )
    check(envWeighted.mode == .weightedConfidence && envWeighted.uncertaintyAction == .waitForLetters,
          "local-only policy switches cleanly via environment/defaults")

    // --- Test 10: Stage 4 Unified Ranker Integration & Rollback Switches ---
    let envUnified = PredictionDecision.Policy.localCurrent(
        defaults: testSuite,
        environment: [
            "KEYBOOP_PREDICTION_POLICY_MODE": "unifiedRanker",
            "KEYBOOP_PREDICTION_UNCERTAINTY_ACTION": "silent",
            "KEYBOOP_PREDICTION_ENABLE_MORPHOLOGY": "0",
            "KEYBOOP_PREDICTION_ENABLE_UTILITY": "false",
            "KEYBOOP_PREDICTION_POOL_LIMIT": "5"
        ]
    )
    check(envUnified.mode == .unifiedRanker && envUnified.uncertaintyAction == .silent
          && !envUnified.rankerScoringConfig.enableMorphology
          && !envUnified.rankerUtilityPolicy.enableUtilityGating
          && envUnified.rankerPoolConfig.maxCandidates == 5,
          "local-only unifiedRanker switches morphology, utility, and pool limit independently")

    let envUnifiedAlias = PredictionDecision.Policy.localCurrent(
        defaults: testSuite,
        environment: [
            "KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker",
            "KEYBOOP_PREDICTION_UNCERTAINTY_ACTION": "silent",
            "KEYBOOP_PREDICTION_ENABLE_MORPHOLOGY": "0",
            "KEYBOOP_PREDICTION_ENABLE_UTILITY": "false",
            "KEYBOOP_PREDICTION_POOL_LIMIT": "5"
        ]
    )
    check(envUnifiedAlias == envUnified,
          "unified-ranker launch alias matches the camelCase unifiedRanker policy")
    let envWeightedAlias = PredictionDecision.Policy.localCurrent(
        defaults: testSuite,
        environment: [
            "KEYBOOP_PREDICTION_POLICY_MODE": "weighted-confidence",
            "KEYBOOP_PREDICTION_UNCERTAINTY_ACTION": "waitForLetters"
        ]
    )
    check(envWeightedAlias == envWeighted,
          "hyphenated weighted-confidence launch alias matches camelCase weightedConfidence")
    let unknownPolicy = PredictionDecision.Policy.localCurrent(
        defaults: testSuite,
        environment: ["KEYBOOP_PREDICTION_POLICY_MODE": "unknown-experimental-mode"]
    )
    check(unknownPolicy == .legacy, "unknown launch mode safely falls back to legacy")
    let envHybrid = PredictionDecision.Policy.localCurrent(
        defaults: testSuite,
        environment: [
            "KEYBOOP_PREDICTION_POLICY_MODE": "hybrid-s2comp-s4next",
            "KEYBOOP_PREDICTION_UNCERTAINTY_ACTION": "silent"
        ]
    )
    check(envHybrid != .legacy, "hybrid-s2comp-s4next launch mode is recognized")
    let envHybridCamel = PredictionDecision.Policy.localCurrent(
        defaults: testSuite,
        environment: [
            "KEYBOOP_PREDICTION_POLICY_MODE": "hybridS2CompS4Next",
            "KEYBOOP_PREDICTION_UNCERTAINTY_ACTION": "silent"
        ]
    )
    check(envHybridCamel == envHybrid, "camelCase hybrid launch alias matches hyphenated form")

    let ruCompletionBefore = "Нужны качественные предлож"
    let ruNextBefore = "Спасибо за обратную "
    let hybridCompletion = envHybrid.resolved(for: .completion(useContext: true), before: ruCompletionBefore)
    let hybridNext = envHybrid.resolved(for: .nextWord, before: ruNextBefore)
    let expectedWeighted = PredictionDecision.Policy.weighted(uncertainty: .silent)
    let expectedUnified = PredictionDecision.Policy.unified(uncertainty: .silent)
    check(hybridCompletion == expectedWeighted,
          "hybrid completion resolves to Stage 2 weightedConfidence")
    check(hybridNext == expectedUnified,
          "hybrid next-word resolves to Stage 4 unifiedRanker")
    let envHybridWithToggles = PredictionDecision.Policy.localCurrent(
        defaults: testSuite,
        environment: [
            "KEYBOOP_PREDICTION_POLICY_MODE": "hybrid-s2comp-s4next",
            "KEYBOOP_PREDICTION_UNCERTAINTY_ACTION": "silent",
            "KEYBOOP_PREDICTION_ENABLE_MORPHOLOGY": "0",
            "KEYBOOP_PREDICTION_ENABLE_UTILITY": "false",
            "KEYBOOP_PREDICTION_POOL_LIMIT": "5"
        ]
    )
    check(envHybridWithToggles.resolved(for: .nextWord, before: ruNextBefore) == envUnified
          && envHybridWithToggles.resolved(for: .completion(useContext: true), before: ruCompletionBefore) == expectedWeighted,
          "hybrid applies Stage 4 toggles only to next-word and keeps Stage 2 weighted completion parity")
    check(envHybrid.resolved(for: .infill, before: ruNextBefore) == .legacy,
          "hybrid leaves infill unchanged on the legacy route")
    check(envUnified.resolved(for: .infill, before: ruNextBefore) == envUnified
          && envWeighted.resolved(for: .infill, before: ruNextBefore) == envWeighted,
          "existing weighted/unified infill policy stays unchanged for RU input")

    // In the experimental pilot only Russian input uses new policies; EN/mixed keep legacy.
    let englishBefore = "Hello world "
    let mixedBefore = "Привет hello "
    let mixedReverseBefore = "hello Привет "
    let letterlessBefore = "123 "
    for policy in [envWeighted, envUnified, envHybrid] {
        check(policy.resolved(for: .completion(useContext: true), before: englishBefore) == .legacy
              && policy.resolved(for: .nextWord, before: englishBefore) == .legacy
              && policy.resolved(for: .completion(useContext: true), before: mixedBefore) == .legacy
              && policy.resolved(for: .nextWord, before: mixedReverseBefore) == .legacy
              && policy.resolved(for: .completion(useContext: true), before: letterlessBefore) == .legacy,
              "pilot language gate keeps EN/mixed/letterless input on legacy (\(policy.mode) \(policy.hybridS2CompS4Next))")
        check(policy.resolved(for: .completion(useContext: true), before: "Hello. Привет ") != .legacy,
              "pilot language gate follows the current clause for Russian input")
    }
    check(PredictionDecision.Policy.legacy.resolved(for: .nextWord, before: ruNextBefore) == .legacy,
          "legacy policy resolution is always legacy")

    let morphURL = URL(fileURLWithPath: "Sources/Keyboop/Resources/morphology_ru_v1.json")
    let morphology = RussianMorphology.load(from: morphURL)
    check(morphology.isAvailable, "bundled morphology_ru_v1.json loads cleanly for Stage 4 integration")

    let unifiedPolicy = PredictionDecision.Policy.unified(uncertainty: .silent)

    // Russian morphological agreement disambiguates identical prefix 'предлож' by left context!
    let pluralEval = PredictionDecision.evaluateUnified(
        before: "Нужны качественные предлож", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        morphology: morphology, policy: unifiedPolicy, guards: .automatic
    )
    let neutSingEval = PredictionDecision.evaluateUnified(
        before: "Рассмотрим ваше предлож", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        morphology: morphology, policy: unifiedPolicy, guards: .automatic
    )
    let genPlurEval = PredictionDecision.evaluateUnified(
        before: "Нет новых предлож", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        morphology: morphology, policy: unifiedPolicy, guards: .automatic
    )
    check(pluralEval.rankResult?.ranked.first?.candidate.insertionSuffix == "ения"
          && neutSingEval.rankResult?.ranked.first?.candidate.insertionSuffix == "ение"
          && genPlurEval.rankResult?.ranked.first?.candidate.insertionSuffix == "ений",
          "unified ranker + RussianMorphology disambiguates 'качественные/ваше/нет новых предлож'")

    // Graceful degradation when morphology is .unavailable (zero crash, only morphology disables).
    let unavailEval = PredictionDecision.evaluateUnified(
        before: "Нет новых предлож", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        morphology: .unavailable, policy: unifiedPolicy, guards: .automatic
    )
    check(unavailEval.rankResult?.ranked.first?.candidate.insertionSuffix != "ений"
          && unavailEval.rankResult?.ranked.first?.scoreBreakdown.morphology == 0.0,
          "unavailable morphology degrades gracefully without crash and falls back to frequency order")

    // Exact-word >4x dominance rule preserved in unifiedRanker:
    // 'образ' (weight 40) vs 'образование' (weight 1000 -> 25x > 4x) is allowed;
    // 'макет' (weight 300) vs 'макетирование' (weight 10 -> not >4x) is Hard Forbid!
    let dominantExact = PredictionDecision.evaluateUnified(
        before: "Получил образ", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        morphology: morphology, policy: unifiedPolicy, guards: .automatic
    )
    let completedExact = PredictionDecision.evaluateUnified(
        before: "Собрал макет", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        morphology: morphology, policy: unifiedPolicy, guards: .automatic
    )
    check(!dominantExact.decision.isForbidden && dominantExact.rankResult?.ranked.first?.candidate.insertionSuffix == "ование"
          && completedExact.decision.isForbidden,
          "unified ranker preserves 0.6.2 >4x exact-word dominance while hard-forbidding completed words")

    // Next-word weak single-observation ('более качественные ') stays suppressed even with morphology ON;
    // strong manual phrase ('Спасибо за обратную ') stays fast and strong!
    let unifiedWeakNW = PredictionDecision.evaluateUnified(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        morphology: morphology, policy: unifiedPolicy, guards: .automatic
    )
    let unifiedStrongNW = PredictionDecision.evaluateUnified(
        before: "Спасибо за обратную ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        morphology: morphology, policy: unifiedPolicy, guards: .automatic
    )
    check(unifiedWeakNW.decision.choice == .skip(.noMatch)
          && unifiedStrongNW.decision.choice == .dictionary(prefix: "", suffix: "связь"),
          "unified ranker suppresses 'более качественные дороги' while keeping fast 'Спасибо за обратную связь'")

    // Protected personal term retains priority and is never overturned by morphology.
    let unifiedProtected = PredictionDecision.evaluateUnified(
        before: "Проверь сборку в Xco", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        dictionaryCompletion: { $0 == "Xco" ? "Xcode" : nil },
        morphology: morphology, policy: unifiedPolicy, guards: .automatic
    )
    check(unifiedProtected.decision.choice == .reference(prefix: "Xco", suffix: "de", source: .personalDictionary)
          && unifiedProtected.isStrongImmediateAnswer,
          "unified ranker keeps explicit personal term on protected fast path")

    // Auto #1 == manual[0] invariant in unified ranker.
    if case let .confident(shown) = pluralEval.decision {
        let manual = PredictionDecision.applyManualTrigger(
            to: pluralEval.decision, before: "Нужны качественные предлож", startsAtFieldStart: true,
            index: completionIndex, next: weightedNext
        )
        check(manual.alternatives.first == shown.suffix && pluralEval.manualAlternatives.first == shown.suffix,
              "unified ranker enforces #1 auto == manual[0]")
    }

    // Disabled nextWord (useContext: false) never secretly pulls next-word context support.
    let ctxWordIndex = WordCompletionIndex(
        words: ["согласование", "согласовать"],
        frequencies: ["согласование": 500, "согласовать": 500]
    )
    let noCtxEval = PredictionDecision.evaluateUnified(
        before: "Сегодня отправлю на согласо", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: false), index: ctxWordIndex, next: weightedNext,
        morphology: .unavailable, policy: unifiedPolicy, guards: .automatic
    )
    let withCtxEval = PredictionDecision.evaluateUnified(
        before: "Сегодня отправлю на согласо", after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: ctxWordIndex, next: weightedNext,
        morphology: .unavailable, policy: unifiedPolicy, guards: .automatic
    )
    let noCtxHasNW = noCtxEval.rankResult?.ranked.contains(where: { $0.candidate.sources.contains(.nextWordPhrases) }) ?? false
    let withCtxHasNW = withCtxEval.rankResult?.ranked.contains(where: { $0.candidate.sources.contains(.nextWordPhrases) }) ?? false
    check(!noCtxHasNW && withCtxHasNW,
          "completion(useContext: false) respects disabled next-word toggle while useContext: true corroborates")

    // --- Test 11: Stage 4.5 Section 4 — Custom Server Privacy Boundary & 11-Case 0-Query Forbid Gate ---
    // Custom external server MUST strictly retain legacy 0.6.2 request boundaries (ZERO expanded model queries!).
    let externalGuards = PredictionDecision.GuardContext(
        allowLocalModel: true,
        isManagedBuiltInLocalServer: false,
        usesExternalServer: true
    )
    let managedGuards = PredictionDecision.GuardContext(
        allowLocalModel: true,
        isManagedBuiltInLocalServer: true,
        usesExternalServer: false
    )
    let weightedModelPolicy = PredictionDecision.Policy.weighted(uncertainty: .queryLocalModel)
    let unifiedModelPolicy = PredictionDecision.Policy.unified(uncertainty: .queryLocalModel)

    // On 'более качественные ', legacy 0.6.2 returns dictionary 'дороги' (0 model queries);
    // experimental modes with managed built-in local server defer to local model;
    // experimental modes with external custom server MUST retain legacy 0.6.2 boundaries (0 expanded model queries!).
    let managedWeightedNW = PredictionDecision.evaluate(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedModelPolicy, guards: managedGuards
    )
    let externalWeightedNW = PredictionDecision.evaluate(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        policy: weightedModelPolicy, guards: externalGuards
    )
    let externalUnifiedNW = PredictionDecision.evaluateUnified(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: weightedNext,
        morphology: morphology, policy: unifiedModelPolicy, guards: externalGuards
    )
    check(managedWeightedNW.shouldQueryModel, "managed built-in local server allows expanded experimental routing")
    check(!externalWeightedNW.shouldQueryModel, "external custom server must NEVER receive expanded weightedConfidence model queries")
    check(!externalUnifiedNW.decision.shouldQueryModel, "external custom server must NEVER receive expanded unifiedRanker model queries")

    // ALL 11 forbid OOV/typo/fused-word cases: 0 shows AND 0 model queries in both completion and nextWord modes!
    let ruWordsURL = URL(fileURLWithPath: "Sources/Keyboop/Resources/words_ru.json")
    let enWordsURL = URL(fileURLWithPath: "Sources/Keyboop/Resources/words_en.json")
    if let ruData = try? Data(contentsOf: ruWordsURL),
       let enData = try? Data(contentsOf: enWordsURL),
       let ruWords = try? JSONDecoder().decode([String].self, from: ruData),
       let enWords = try? JSONDecoder().decode([String].self, from: enData) {
        let fullDictIndex = WordCompletionIndex(words: Set(ruWords).union(enWords))
        let elevenForbidCases = [
            "соотвественно", "добрыйдень", "докуммент", "переведитекст",
            "инфрмацию", "подпишидокумент", "лампочкку", "вынестимусор",
            "конфигуратция", "occured", "seeyousoon"
        ]
        var totalModelQueries = 0
        var totalShows = 0
        for badWord in elevenForbidCases {
            for activePol in [weightedModelPolicy, unifiedModelPolicy] {
                // Completion mode (auto + manual)
                for isManual in [false, true] {
                    let g = PredictionDecision.GuardContext(
                        allowLocalModel: true, requested: isManual,
                        isManagedBuiltInLocalServer: true, usesExternalServer: false
                    )
                    let res = PredictionDecision.runPipeline(
                        before: badWord, after: "", startsAtFieldStart: true,
                        trigger: .completion(useContext: true),
                        index: fullDictIndex, next: weightedNext,
                        policy: activePol, guards: g,
                        spellCheck: { _ in .unavailable },
                        queryModel: { _ in totalModelQueries += 1; return "mock" }
                    )
                    if res.suffix != nil { totalShows += 1 }
                    check(res.decision.isForbidden && !res.queriedModel && res.suffix == nil,
                          "0-query forbid completion (\(activePol.mode), manual=\(isManual)): \(badWord)")
                }
                // Next-word mode (after trailing space, auto + manual)
                for isManual in [false, true] {
                    let g = PredictionDecision.GuardContext(
                        allowLocalModel: true, requested: isManual,
                        isManagedBuiltInLocalServer: true, usesExternalServer: false
                    )
                    let res = PredictionDecision.runPipeline(
                        before: badWord + " ", after: "", startsAtFieldStart: true,
                        trigger: .nextWord,
                        index: fullDictIndex, next: weightedNext,
                        policy: activePol, guards: g,
                        spellCheck: { _ in .unavailable },
                        queryModel: { _ in totalModelQueries += 1; return "mock" }
                    )
                    if res.suffix != nil { totalShows += 1 }
                    check(res.decision.isForbidden && !res.queriedModel && res.suffix == nil,
                          "0-query forbid nextWord (\(activePol.mode), manual=\(isManual)): \(badWord)")
                }
            }
        }
        check(totalModelQueries == 0 && totalShows == 0,
              "ALL 11 forbid OOV/typo/fused-word cases produced 0 shows and 0 model queries")
    } else {
        check(false, "bundled words_ru.json / words_en.json should be readable for 11-case forbid test")
    }

    // --- Test 12: Live hybrid routing, prepared follow-up, manual/auto and external legacy ---
    let rawHybridCompletion = PredictionDecision.evaluate(
        before: ruCompletionBefore, after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        policy: envHybrid, guards: .automatic
    )
    let explicitWeightedCompletion = PredictionDecision.evaluate(
        before: ruCompletionBefore, after: "", startsAtFieldStart: true,
        trigger: .completion(useContext: true), index: completionIndex, next: weightedNext,
        policy: expectedWeighted, guards: .automatic
    )
    check(rawHybridCompletion == explicitWeightedCompletion,
          "raw hybrid completion is routed through Stage 2 weightedConfidence")

    let hybridManualCompletion = PredictionDecision.applyManualTrigger(
        to: rawHybridCompletion, before: ruCompletionBefore, startsAtFieldStart: true,
        index: completionIndex, next: weightedNext
    )
    let weightedManualCompletion = PredictionDecision.applyManualTrigger(
        to: explicitWeightedCompletion, before: ruCompletionBefore, startsAtFieldStart: true,
        index: completionIndex, next: weightedNext
    )
    check(hybridManualCompletion.decision == weightedManualCompletion.decision
          && hybridManualCompletion.alternatives == weightedManualCompletion.alternatives,
          "hybrid manual completion matches auto policy and alternatives")

    let hybridCompletionForPrecompute = PredictionDecision.prepareNextWord(
        before: ruNextBefore, startsAtFieldStart: true,
        next: weightedNext, morphology: morphology, policy: envHybrid
    )
    let unifiedCompletionForPrecompute = PredictionDecision.prepareNextWord(
        before: ruNextBefore, startsAtFieldStart: true,
        next: weightedNext, morphology: morphology, policy: expectedUnified
    )
    let hybridWeakForPrecompute = PredictionDecision.prepareNextWord(
        before: "Хочу более качественные ", startsAtFieldStart: true,
        next: weightedNext, morphology: morphology, policy: envHybrid
    )
    check(hybridCompletionForPrecompute == unifiedCompletionForPrecompute
          && hybridCompletionForPrecompute == "связь" && hybridWeakForPrecompute == nil,
          "hybrid precomputed post-accept follow-up uses Stage 4 unified next-word policy")

    let externalHybridNext = PredictionDecision.evaluate(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: legacyNext,
        policy: hybridNext, guards: externalGuards
    )
    let externalNoModelHybridNext = PredictionDecision.evaluate(
        before: "Хочу более качественные ", after: "", startsAtFieldStart: true,
        trigger: .nextWord, index: completionIndex, next: legacyNext,
        policy: hybridNext,
        guards: PredictionDecision.GuardContext(
            allowLocalModel: false,
            isManagedBuiltInLocalServer: false,
            usesExternalServer: true
        )
    )
    check(externalHybridNext.choice == .dictionary(prefix: "", suffix: "дороги")
          && externalNoModelHybridNext.choice == .dictionary(prefix: "", suffix: "дороги"),
          "true external servers retain legacy 0.6.2 routing even under resolved hybrid policy")
}
