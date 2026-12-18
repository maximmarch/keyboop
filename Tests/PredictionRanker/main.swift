import Foundation

var passedChecks = 0
var failedChecks = 0

func check(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if condition() {
        passedChecks += 1
    } else {
        failedChecks += 1
        fputs("FAIL [\(file):\(line)] \(message)\n", stderr)
    }
}

func checkEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if actual == expected {
        passedChecks += 1
    } else {
        failedChecks += 1
        fputs("FAIL [\(file):\(line)] \(message) — expected \(expected), got \(actual)\n", stderr)
    }
}

func checkApprox(_ actual: Double, _ expected: Double, tolerance: Double = 1e-9, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if abs(actual - expected) <= tolerance {
        passedChecks += 1
    } else {
        failedChecks += 1
        fputs("FAIL [\(file):\(line)] \(message) — expected \(expected) ± \(tolerance), got \(actual)\n", stderr)
    }
}

func assertSendable<T: Sendable>(_: T.Type) {}

// Helper to build a completion candidate quickly
func makeCompletion(
    prefix: String,
    fullForm: String,
    suffix: String? = nil,
    sources: [PredictionDecision.Origin] = [.frequencyDict],
    primaryWeight: Int? = nil,
    auxiliaryWeight: Int? = nil,
    contextSupport: PredictionRanker.ContextSupport? = nil,
    modelScore: PredictionRanker.ModelScore? = nil,
    historyScore: Double? = nil,
    isProtected: Bool? = nil
) -> PredictionRanker.RawCandidate {
    let resolvedSuffix: String
    if let suffix {
        resolvedSuffix = suffix
    } else if fullForm.count >= prefix.count {
        resolvedSuffix = String(fullForm.dropFirst(prefix.count))
    } else {
        resolvedSuffix = ""
    }
    let weights: PredictionRanker.CompletionWeights? = primaryWeight.map { p in
        PredictionRanker.CompletionWeights(
            primary: p,
            auxiliary: auxiliaryWeight ?? 0,
            hasPrimary: true,
            hasAuxiliary: auxiliaryWeight != nil,
            isRankedScale: false
        )
    }
    return PredictionRanker.RawCandidate(
        insertionSuffix: resolvedSuffix,
        fullForm: fullForm,
        task: .completion,
        sources: sources,
        contextSupport: contextSupport,
        completionWeights: weights,
        modelScore: modelScore,
        historyScore: historyScore,
        isProtected: isProtected
    )
}

func makeNextWord(
    word: String,
    sources: [PredictionDecision.Origin] = [.nextWordPhrases],
    contextOrder: Int = 2,
    corpusFrequency: Int? = 50,
    totalObserved: Int = 100,
    observedContinuations: Int = 3,
    publishedShare: Double? = 0.5,
    marginOverSecond: Int? = 20,
    relativeMargin: Double? = 0.2,
    isManual: Bool = false,
    isSinglePublishedObservation: Bool = false,
    bothOrdersAgree: Bool = false,
    modelScore: PredictionRanker.ModelScore? = nil,
    historyScore: Double? = nil,
    isProtected: Bool? = nil
) -> PredictionRanker.RawCandidate {
    let support: PredictionRanker.ContextSupport? = sources.contains(.nextWordPhrases)
        ? PredictionRanker.ContextSupport(
            contextOrder: contextOrder,
            corpusFrequency: corpusFrequency,
            totalObserved: totalObserved,
            observedContinuations: observedContinuations,
            publishedShare: publishedShare,
            marginOverSecond: marginOverSecond,
            relativeMargin: relativeMargin,
            isManual: isManual,
            isSinglePublishedObservation: isSinglePublishedObservation,
            bothOrdersAgree: bothOrdersAgree
        )
        : nil
    return PredictionRanker.RawCandidate(
        insertionSuffix: word,
        fullForm: word,
        task: .nextWord,
        sources: sources,
        contextSupport: support,
        completionWeights: nil,
        modelScore: modelScore,
        historyScore: historyScore,
        isProtected: isProtected
    )
}

let morph = RussianMorphology.loadDefault()
check(morph.isAvailable, "RussianMorphology default resource must load for Stage 4 tests")

// Verify Sendable conformance of all core Stage 4 API types
assertSendable(PredictionRanker.Task.self)
assertSendable(PredictionRanker.ContextSupport.self)
assertSendable(PredictionRanker.CompletionWeights.self)
assertSendable(PredictionRanker.ModelScore.self)
assertSendable(PredictionRanker.RawCandidate.self)
assertSendable(PredictionRanker.Candidate.self)
assertSendable(PredictionRanker.PoolConfiguration.self)
assertSendable(PredictionRanker.CandidatePool.self)
assertSendable(PredictionRanker.ScoringConfiguration.self)
assertSendable(PredictionRanker.ScoreBreakdown.self)
assertSendable(PredictionRanker.RankedCandidate.self)
assertSendable(PredictionRanker.UtilityPolicy.self)
assertSendable(PredictionRanker.UtilityEvaluation.self)
assertSendable(PredictionRanker.RankContext.self)
assertSendable(PredictionRanker.RankResult.self)
assertSendable(PredictionRanker.DisplayStabilizer.self)
assertSendable(PredictionRanker.DisplayStabilizer.ContextBinding.self)
assertSendable(PredictionRanker.DisplayStabilizer.VisibleSuggestion.self)
assertSendable(PredictionRanker.DisplayStabilizer.Transition.self)

// ============================================================================
// SECTION 1: TASK 4.1 — UNIFIED CANDIDATE POOL, FILTERING, DEDUP, CAPS & SLOTS
// ============================================================================

// 1.1 Zero candidates
do {
    let ctx = PredictionRanker.RankContext(before: "прив", prefix: "прив", task: .completion)
    let result = PredictionRanker.rank(candidates: [], context: ctx, morphology: morph)
    checkEqual(result.pool.candidates.count, 0, "0 candidates -> empty pool")
    checkEqual(result.ranked.count, 0, "0 candidates -> empty ranked list")
    check(result.decision.isAbstain, "0 candidates -> abstain")
    checkEqual(result.manualAlternatives(maxCount: 3).count, 0, "0 candidates -> 0 manual alternatives")
}

// 1.2 Single strong candidate
do {
    let ctx = PredictionRanker.RankContext(before: "прог", prefix: "прог", task: .completion)
    let c = makeCompletion(prefix: "прог", fullForm: "программа", primaryWeight: 5000, auxiliaryWeight: 3000)
    let result = PredictionRanker.rank(candidates: [c], context: ctx, morphology: morph)
    checkEqual(result.pool.candidates.count, 1, "1 candidate -> pool count 1")
    checkEqual(result.ranked.count, 1, "1 candidate -> ranked count 1")
    checkEqual(result.decision.shownCandidate?.candidate.fullForm, "программа", "1 strong candidate shown")
    checkEqual(result.manualAlternatives(maxCount: 3).first?.candidate.fullForm, "программа", "manual #1 matches auto #1")
}

// 1.3 Filtering invalid/forbidden candidates BEFORE dedup/scoring
do {
    let ctx = PredictionRanker.RankContext(before: "все", prefix: "все", task: .completion)
    let badCandidates: [PredictionRanker.RawCandidate] = [
        // Attempts to rewrite typed prefix 'е' -> 'ё'
        makeCompletion(prefix: "все", fullForm: "всё", suffix: "", sources: [.frequencyDict], primaryWeight: 9999),
        makeCompletion(prefix: "все", fullForm: "всётаки", suffix: "таки", sources: [.frequencyDict], primaryWeight: 9999),
        // Exact match (empty suffix)
        makeCompletion(prefix: "все", fullForm: "все", suffix: "", sources: [.frequencyDict], primaryWeight: 9999),
        // Suffix-only violation (fullForm doesn't match prefix + suffix)
        makeCompletion(prefix: "все", fullForm: "совсем", suffix: "м", sources: [.frequencyDict], primaryWeight: 9999),
        // Too-short ordinary suffix (< 3 chars)
        makeCompletion(prefix: "все", fullForm: "всего", suffix: "го", sources: [.frequencyDict], primaryWeight: 9999),
        // Valid ordinary candidate (suffix len 3: "гда")
        makeCompletion(prefix: "все", fullForm: "всегда", suffix: "гда", sources: [.frequencyDict], primaryWeight: 4000)
    ]
    let pool = PredictionRanker.CandidatePool.build(from: badCandidates, context: ctx, morphology: morph)
    checkEqual(pool.candidates.count, 1, "Only valid suffix-preserving candidate survives filtering")
    checkEqual(pool.candidates.first?.fullForm, "всегда", "Surviving candidate is 'всегда'")
    checkEqual(pool.filteredOutCount, 5, "5 invalid candidates filtered out")
}

// 1.4 Casing rules in filtering: ALL-CAPS prefix rejects lowercase ordinary suffix; mixed-case rejects ordinary corpus
do {
    let upperCtx = PredictionRanker.RankContext(before: "ПРОГ", prefix: "ПРОГ", task: .completion)
    let cLower = makeCompletion(prefix: "ПРОГ", fullForm: "ПРОГрамма", suffix: "рамма", primaryWeight: 5000)
    let cUpper = makeCompletion(prefix: "ПРОГ", fullForm: "ПРОГРАММА", suffix: "РАММА", primaryWeight: 5000)
    let poolUpper = PredictionRanker.CandidatePool.build(from: [cLower, cUpper], context: upperCtx, morphology: morph)
    checkEqual(poolUpper.candidates.count, 1, "ALL-CAPS prefix filters lowercase ordinary suffix")
    checkEqual(poolUpper.candidates.first?.insertionSuffix, "РАММА", "ALL-CAPS suffix preserved")

    let mixedCtx = PredictionRanker.RankContext(before: "iPh", prefix: "iPh", task: .completion)
    let cCorpus = makeCompletion(prefix: "iPh", fullForm: "iphone", suffix: "one", sources: [.frequencyDict], primaryWeight: 9000)
    let cPersonal = makeCompletion(prefix: "iPh", fullForm: "iPhone", suffix: "one", sources: [.personalTerm])
    let poolMixed = PredictionRanker.CandidatePool.build(from: [cCorpus, cPersonal], context: mixedCtx, morphology: morph)
    checkEqual(poolMixed.candidates.count, 1, "Mixed-case prefix keeps protected exact-case term")
    checkEqual(poolMixed.candidates.first?.fullForm, "iPhone", "Mixed-case protected term 'iPhone' preserved")
    check(poolMixed.candidates.first?.isProtected == true, "Personal term is marked protected")
}

// 1.5 Deduplication across 3 sources into 1 slot + casing preservation (Xcode vs xcode) regardless of arrival order
do {
    let ctx = PredictionRanker.RankContext(before: "Проверь сборку в Xco", prefix: "Xco", task: .completion)
    let fromCorpus = makeCompletion(prefix: "Xco", fullForm: "xcode", suffix: "de", sources: [.frequencyDict], primaryWeight: 8000)
    let fromPersonal = makeCompletion(prefix: "Xco", fullForm: "Xcode", suffix: "de", sources: [.personalTerm])
    let fromHistory = makeCompletion(prefix: "Xco", fullForm: "Xcode", suffix: "de", sources: [.learnedHistory], historyScore: 0.9)
    let fromModel = makeCompletion(
        prefix: "Xco", fullForm: "Xcode", suffix: "de",
        sources: [.localModel],
        modelScore: .init(calibratedProbability: 0.88, logProbability: -0.12)
    )
    // Allow 2-char suffix for this pool test so corpus variant also enters dedup
    let poolConfig = PredictionRanker.PoolConfiguration(maxCandidates: 8, minCompletionSuffixLength: 2)

    let orders: [[PredictionRanker.RawCandidate]] = [
        [fromCorpus, fromPersonal, fromHistory, fromModel],
        [fromModel, fromHistory, fromCorpus, fromPersonal],
        [fromPersonal, fromCorpus, fromModel, fromHistory],
        [fromHistory, fromModel, fromPersonal, fromCorpus]
    ]
    var reference: PredictionRanker.Candidate?
    for (idx, list) in orders.enumerated() {
        let pool = PredictionRanker.CandidatePool.build(from: list, context: ctx, config: poolConfig, morphology: morph)
        checkEqual(pool.candidates.count, 1, "Order \(idx): identical effective insertion across 4 sources occupies 1 slot")
        let item = pool.candidates[0]
        checkEqual(item.fullForm, "Xcode", "Order \(idx): proper casing 'Xcode' never overwritten by lowercase corpus")
        checkEqual(item.insertionSuffix, "de", "Order \(idx): suffix is 'de'")
        check(item.isProtected, "Order \(idx): protected flag preserved after merge")
        checkEqual(item.primaryOrigin, .personalTerm, "Order \(idx): primary origin follows precedence (.personalTerm)")
        checkEqual(Set(item.sources), Set([.personalTerm, .learnedHistory, .frequencyDict, .localModel]), "Order \(idx): all 4 contributing sources recorded")
        checkEqual(pool.mergedDuplicateCount, 3, "Order \(idx): 3 duplicates merged")
        if let ref = reference {
            checkEqual(item, ref, "Order \(idx): merged candidate is bit-for-bit identical across arrival orders")
        } else {
            reference = item
        }
    }
}

// 1.6 Deduplication preserves proper 'ё' spelling (пришел + пришёл -> пришёл) while NEVER merging distinct words (все/всё, узнаем/узнаём, surnames)
do {
    let ctxYo = PredictionRanker.RankContext(before: "Он уже приш", prefix: "приш", task: .completion)
    let poolCfg = PredictionRanker.PoolConfiguration(maxCandidates: 8, minCompletionSuffixLength: 2)
    let eVariant = makeCompletion(prefix: "приш", fullForm: "пришел", suffix: "ел", sources: [.frequencyDict], primaryWeight: 5000)
    let yoVariant = makeCompletion(prefix: "приш", fullForm: "пришёл", suffix: "ёл", sources: [.localModel], modelScore: .init(calibratedProbability: 0.8))

    let poolA = PredictionRanker.CandidatePool.build(from: [eVariant, yoVariant], context: ctxYo, config: poolCfg, morphology: morph)
    let poolB = PredictionRanker.CandidatePool.build(from: [yoVariant, eVariant], context: ctxYo, config: poolCfg, morphology: morph)
    checkEqual(poolA.candidates.count, 1, "пришел + пришёл merge into 1 candidate")
    checkEqual(poolA.candidates.first?.fullForm, "пришёл", "Proper 'ё' spelling preserved over corpus 'е' variant")
    checkEqual(Set(poolA.candidates.first?.sources ?? []), Set([.frequencyDict, .localModel]), "Merged 'ё' candidate keeps both sources")
    checkEqual(poolA.candidates, poolB.candidates, "ё-merge is order-invariant")

    // Distinct words 'все' vs 'всё' must NOT be merged
    let ctxVse = PredictionRanker.RankContext(before: "Сегодня ", prefix: "", task: .nextWord)
    let cVse = makeNextWord(word: "все", corpusFrequency: 100, totalObserved: 200, publishedShare: 0.5)
    let cVsyo = makeNextWord(word: "всё", corpusFrequency: 90, totalObserved: 200, publishedShare: 0.45)
    let poolVse = PredictionRanker.CandidatePool.build(from: [cVse, cVsyo], context: ctxVse, morphology: morph)
    checkEqual(poolVse.candidates.count, 2, "Distinct words 'все' and 'всё' MUST NOT merge")

    // Distinct words 'узнаем' vs 'узнаём' must NOT be merged
    let ctxUzn = PredictionRanker.RankContext(before: "Мы скоро узна", prefix: "узна", task: .completion)
    let cUznE = makeCompletion(prefix: "узна", fullForm: "узнаем", suffix: "ем", primaryWeight: 500)
    let cUznYo = makeCompletion(prefix: "узна", fullForm: "узнаём", suffix: "ём", primaryWeight: 500)
    let poolUzn = PredictionRanker.CandidatePool.build(from: [cUznE, cUznYo], context: ctxUzn, config: poolCfg, morphology: morph)
    checkEqual(poolUzn.candidates.count, 2, "Distinct verbs 'узнаем' and 'узнаём' MUST NOT merge")

    // Surnames with 'е' vs 'ё' must NOT be merged
    let ctxSurname = PredictionRanker.RankContext(before: "Уважаемый ", prefix: "", task: .nextWord)
    let cS1 = makeNextWord(word: "Селезнев", sources: [.personalTerm], isProtected: true)
    let cS2 = makeNextWord(word: "Селезнёв", sources: [.personalTerm], isProtected: true)
    let poolSurname = PredictionRanker.CandidatePool.build(from: [cS1, cS2], context: ctxSurname, morphology: morph)
    checkEqual(poolSurname.candidates.count, 2, "Surnames 'Селезнев' and 'Селезнёв' MUST NOT merge into one answer")
}

// 1.7 Deterministic tie-breaking: identical weights in ALL permutations produce exact same order
do {
    let ctx = PredictionRanker.RankContext(before: "прог", prefix: "прог", task: .completion)
    let items = [
        makeCompletion(prefix: "прог", fullForm: "программа", primaryWeight: 1000),
        makeCompletion(prefix: "прог", fullForm: "прогресс", primaryWeight: 1000),
        makeCompletion(prefix: "прог", fullForm: "прогулка", primaryWeight: 1000),
        makeCompletion(prefix: "прог", fullForm: "прогноз", primaryWeight: 1000)
    ]
    let baseline = PredictionRanker.rank(candidates: items, context: ctx, morphology: morph).ranked.map(\.candidate.fullForm)
    checkEqual(baseline.count, 4, "All 4 tied candidates ranked")
    // Test multiple permutations including reversed & rotated
    let permutations: [[PredictionRanker.RawCandidate]] = [
        Array(items.reversed()),
        [items[2], items[0], items[3], items[1]],
        [items[3], items[1], items[2], items[0]],
        [items[1], items[3], items[0], items[2]]
    ]
    for (i, perm) in permutations.enumerated() {
        let ranked = PredictionRanker.rank(candidates: perm, context: ctx, morphology: morph).ranked.map(\.candidate.fullForm)
        checkEqual(ranked, baseline, "Deterministic tie-break permutation \(i) matches baseline")
    }
}

// 1.8 Configurable pool cap K=3, K=5, K=8 with 9 candidates + slot reservation for model & history + recall-loss diagnostics
do {
    let ctx = PredictionRanker.RankContext(
        before: "прог",
        prefix: "прог",
        task: .completion,
        modelEnabled: true,
        historyAllowed: true
    )
    // 7 high-frequency dictionary candidates + 1 local model candidate + 1 history candidate = 9 candidates
    let nineCandidates: [PredictionRanker.RawCandidate] = [
        makeCompletion(prefix: "прог", fullForm: "программа", primaryWeight: 9000),
        makeCompletion(prefix: "прог", fullForm: "программы", primaryWeight: 8000),
        makeCompletion(prefix: "прог", fullForm: "программу", primaryWeight: 7000),
        makeCompletion(prefix: "прог", fullForm: "программе", primaryWeight: 6000),
        makeCompletion(prefix: "прог", fullForm: "программист", primaryWeight: 5000),
        makeCompletion(prefix: "прог", fullForm: "прогресс", primaryWeight: 4000),
        makeCompletion(prefix: "прог", fullForm: "прогноз", primaryWeight: 3000),
        // Low-prior model and history candidates that would be starved without reserved slots
        makeCompletion(prefix: "прог", fullForm: "прогонщик", sources: [.localModel], modelScore: .init(calibratedProbability: 0.35)),
        makeCompletion(prefix: "прог", fullForm: "прогулка", sources: [.learnedHistory], historyScore: 0.30)
    ]

    for cap in [3, 5, 8] {
        let cfg = PredictionRanker.PoolConfiguration(maxCandidates: cap, reserveModelSlot: true, reserveHistorySlot: true)
        let pool = PredictionRanker.CandidatePool.build(from: nineCandidates, context: ctx, config: cfg, morphology: morph)
        checkEqual(pool.candidates.count, cap, "Pool cap K=\(cap) retains exactly \(cap) candidates out of 9")
        checkEqual(pool.evictedCount, 9 - cap, "Pool cap K=\(cap) reports \(9 - cap) evicted candidates")
        checkEqual(pool.evictedCandidates.count, 9 - cap, "Pool cap K=\(cap) tracks evicted candidates for recall-loss measurement")
        check(pool.candidates.contains(where: { $0.fullForm == "прогонщик" }), "K=\(cap): reserved local model slot prevents starvation")
        check(pool.candidates.contains(where: { $0.fullForm == "прогулка" }), "K=\(cap): reserved personal history slot prevents starvation")
        check(pool.reservedModelSlotUsed || cap >= 8, "K=\(cap): model slot reservation tracked")
        if cap == 3 {
            check(pool.recallLost(expectedFullForm: "прогноз"), "K=3: recallLost detects evicted 'прогноз'")
            check(!pool.recallLost(expectedFullForm: "программа"), "K=3: recallLost false for retained 'программа'")
        }
    }

    // When modelEnabled == false or historyAllowed == false, slots are NOT reserved for disabled sources
    let disabledCtx = PredictionRanker.RankContext(
        before: "прог", prefix: "прог", task: .completion, modelEnabled: false, historyAllowed: false
    )
    let poolNoReserve = PredictionRanker.CandidatePool.build(
        from: nineCandidates,
        context: disabledCtx,
        config: .compact3,
        morphology: morph
    )
    checkEqual(poolNoReserve.candidates.count, 3, "K=3 without model/history keeps top 3 dictionary")
    check(!poolNoReserve.reservedModelSlotUsed, "Model slot not reserved when modelEnabled=false")
    check(!poolNoReserve.reservedHistorySlotUsed, "History slot not reserved when historyAllowed=false")
}

// 1.9 Protected path separation & manual consistency (#1 auto == initial manual cycle)
do {
    let ctx = PredictionRanker.RankContext(before: "Ваши предлож", prefix: "предлож", task: .completion)
    let candidates = [
        makeCompletion(prefix: "предлож", fullForm: "предложения", primaryWeight: 5000),
        makeCompletion(prefix: "предлож", fullForm: "предложение", primaryWeight: 8000),
        makeCompletion(prefix: "предлож", fullForm: "предложений", primaryWeight: 2000)
    ]
    let res = PredictionRanker.rank(candidates: candidates, context: ctx, morphology: morph)
    let autoWinner = res.decision.shownCandidate
    let manualList = res.manualAlternatives(maxCount: 3)
    check(autoWinner != nil, "Auto winner exists for 'Ваши предлож'")
    checkEqual(autoWinner?.candidate.fullForm, "предложения", "Auto winner is 'предложения'")
    checkEqual(manualList.first?.candidate.fullForm, autoWinner?.candidate.fullForm, "Manual cycling initial item MUST equal #1 automatic candidate")
    checkEqual(manualList.count, 3, "Manual alternatives returns up to 3 candidates")
}

// ============================================================================
// SECTION 2: TASK 4.2 — RUSSIAN MORPHOLOGY WIRING & ABLATION (ON vs OFF)
// ============================================================================

// 2.1 Spec canonical examples on identical prefix 'предлож' with higher corpus frequency on 'предложение'
do {
    let predlozhCandidates: [PredictionRanker.RawCandidate] = [
        makeCompletion(prefix: "предлож", fullForm: "предложение", primaryWeight: 8000),
        makeCompletion(prefix: "предлож", fullForm: "предложения", primaryWeight: 4500),
        makeCompletion(prefix: "предлож", fullForm: "предложений", primaryWeight: 2200),
        makeCompletion(prefix: "предлож", fullForm: "предложению", primaryWeight: 900)
    ]

    let cases: [(before: String, expectedOn: String)] = [
        ("Ваше предлож", "предложение"),
        ("Ваши предлож", "предложения"),
        ("Нет новых предлож", "предложений"),
        ("Нужны качественные предлож", "предложения")
    ]

    for item in cases {
        let ctx = PredictionRanker.RankContext(before: item.before, prefix: "предлож", task: .completion)
        let resOn = PredictionRanker.rank(
            candidates: predlozhCandidates,
            context: ctx,
            scoringConfig: .default,
            morphology: morph
        )
        checkEqual(resOn.ranked.first?.candidate.fullForm, item.expectedOn, "Morph ON: '\(item.before)…' -> '\(item.expectedOn)'")

        // Ablation: toggle enableMorphology = false -> corpus frequency leader 'предложение' wins everywhere
        var offCfg = PredictionRanker.ScoringConfiguration.default
        offCfg.enableMorphology = false
        let resOff = PredictionRanker.rank(
            candidates: predlozhCandidates,
            context: ctx,
            scoringConfig: offCfg,
            morphology: morph
        )
        checkEqual(resOff.ranked.first?.candidate.fullForm, "предложение", "Morph OFF: '\(item.before)…' falls back to corpus freq leader 'предложение'")
        checkApprox(resOff.ranked.first?.scoreBreakdown.morphology ?? 99, 0.0, "Morph OFF: morphology contribution is exactly 0.0")
    }
}

// 2.2 'к новому проект…' -> 'проекту' and 'о новом проект…' -> 'проекте' (both prefix 'прое' default & prefix 'проект' minLen=1)
do {
    // Realistic 3-letter suffix with prefix 'прое' under default PoolConfiguration
    let proeCandidates: [PredictionRanker.RawCandidate] = [
        makeCompletion(prefix: "прое", fullForm: "проекта", primaryWeight: 7000),
        makeCompletion(prefix: "прое", fullForm: "проекту", primaryWeight: 2500),
        makeCompletion(prefix: "прое", fullForm: "проекте", primaryWeight: 2400),
        makeCompletion(prefix: "прое", fullForm: "проекты", primaryWeight: 5000)
    ]
    let ctxDat = PredictionRanker.RankContext(before: "к новому прое", prefix: "прое", task: .completion)
    let resDat = PredictionRanker.rank(candidates: proeCandidates, context: ctxDat, morphology: morph)
    checkEqual(resDat.ranked.first?.candidate.fullForm, "проекту", "Morph ON: 'к новому прое…' -> 'проекту'")

    let ctxLoct = PredictionRanker.RankContext(before: "о новом прое", prefix: "прое", task: .completion)
    let resLoct = PredictionRanker.rank(candidates: proeCandidates, context: ctxLoct, morphology: morph)
    checkEqual(resLoct.ranked.first?.candidate.fullForm, "проекте", "Morph ON: 'о новом прое…' -> 'проекте'")

    // Exact prefix 'проект' with minCompletionSuffixLength: 1
    let proektCandidates: [PredictionRanker.RawCandidate] = [
        makeCompletion(prefix: "проект", fullForm: "проекта", suffix: "а", primaryWeight: 7000),
        makeCompletion(prefix: "проект", fullForm: "проекту", suffix: "у", primaryWeight: 2500),
        makeCompletion(prefix: "проект", fullForm: "проекте", suffix: "е", primaryWeight: 2400),
        makeCompletion(prefix: "проект", fullForm: "проекты", suffix: "ы", primaryWeight: 5000)
    ]
    let shortPool = PredictionRanker.PoolConfiguration(maxCandidates: 8, minCompletionSuffixLength: 1)
    let resDatShort = PredictionRanker.rank(
        candidates: proektCandidates,
        context: .init(before: "к новому проект", prefix: "проект", task: .completion),
        poolConfig: shortPool,
        morphology: morph
    )
    checkEqual(resDatShort.ranked.first?.candidate.fullForm, "проекту", "Morph ON: 'к новому проект…' -> 'проекту'")

    let resLoctShort = PredictionRanker.rank(
        candidates: proektCandidates,
        context: .init(before: "о новом проект", prefix: "проект", task: .completion),
        poolConfig: shortPool,
        morphology: morph
    )
    checkEqual(resLoctShort.ranked.first?.candidate.fullForm, "проекте", "Morph ON: 'о новом проект…' -> 'проекте'")
}

// 2.3 Non-spec lemmas & constructions: adj+noun, prep+noun, subject+verb
do {
    // Adj + noun (feminine singular vs plural): 'большая проб…' -> 'проблема' over 'проблемы'
    let probCandidates = [
        makeCompletion(prefix: "проб", fullForm: "проблемы", primaryWeight: 7000),
        makeCompletion(prefix: "проб", fullForm: "проблема", primaryWeight: 4000),
        makeCompletion(prefix: "проб", fullForm: "проблему", primaryWeight: 3500)
    ]
    let resAdj = PredictionRanker.rank(
        candidates: probCandidates,
        context: .init(before: "большая проб", prefix: "проб", task: .completion),
        morphology: morph
    )
    checkEqual(resAdj.ranked.first?.candidate.fullForm, "проблема", "Non-spec adj+noun: 'большая проб…' -> 'проблема'")

    // Prep + noun (unambiguous genitive 'после'): 'после встр…' -> 'встречи' over 'встреча'
    let vstrCandidates = [
        makeCompletion(prefix: "встр", fullForm: "встреча", primaryWeight: 6000),
        makeCompletion(prefix: "встр", fullForm: "встречи", primaryWeight: 3000),
        makeCompletion(prefix: "встр", fullForm: "встречу", primaryWeight: 3500)
    ]
    let resPrep = PredictionRanker.rank(
        candidates: vstrCandidates,
        context: .init(before: "после встр", prefix: "встр", task: .completion),
        morphology: morph
    )
    checkEqual(resPrep.ranked.first?.candidate.fullForm, "встречи", "Non-spec prep+noun: 'после встр…' -> 'встречи'")

    // Subject + verb: 'мы уже рабо…' -> 'работаем' over 'работает'
    let rabCandidates = [
        makeCompletion(prefix: "рабо", fullForm: "работает", primaryWeight: 9000),
        makeCompletion(prefix: "рабо", fullForm: "работаем", primaryWeight: 3000),
        makeCompletion(prefix: "рабо", fullForm: "работают", primaryWeight: 4000)
    ]
    let resSubjVerb = PredictionRanker.rank(
        candidates: rabCandidates,
        context: .init(before: "мы уже рабо", prefix: "рабо", task: .completion),
        morphology: morph
    )
    checkEqual(resSubjVerb.ranked.first?.candidate.fullForm, "работаем", "Non-spec subject+verb: 'мы уже рабо…' -> 'работаем'")
}

// 2.4 Homonymy ('стали'), proper names, Latin/tech terms, unknown words, unavailable morphology graceful degradation
do {
    // Homonymy 'стали' works both after plural subject 'они ' and after genitive prep 'из '
    let staliNext = makeNextWord(word: "стали", corpusFrequency: 100, totalObserved: 150, publishedShare: 0.67, marginOverSecond: 50, relativeMargin: 0.33)
    let resVerbStali = PredictionRanker.rank(
        candidates: [staliNext],
        context: .init(before: "они ", prefix: "", task: .nextWord),
        morphology: morph
    )
    check((resVerbStali.ranked.first?.scoreBreakdown.morphology ?? -1) > 0, "Homonym 'стали' agrees as verb after 'они'")

    let resNounStali = PredictionRanker.rank(
        candidates: [staliNext],
        context: .init(before: "из ", prefix: "", task: .nextWord),
        morphology: morph
    )
    check((resNounStali.ranked.first?.scoreBreakdown.morphology ?? -1) > 0, "Homonym 'стали' agrees as noun after 'из'")

    // Unknown word -> neutral morphology (0.0), ranking continues cleanly
    let unk = makeCompletion(prefix: "кваз", fullForm: "квазипротокол", primaryWeight: 200)
    let resUnk = PredictionRanker.rank(
        candidates: [unk],
        context: .init(before: "новый кваз", prefix: "кваз", task: .completion),
        morphology: morph
    )
    checkApprox(resUnk.ranked.first?.scoreBreakdown.morphology ?? 99, 0.0, "Unknown Russian word gets neutral 0.0 morphology score")

    // Latin/technical term -> neutral morphology (0.0)
    let lat = makeCompletion(prefix: "Xco", fullForm: "Xcode", suffix: "de", sources: [.frequencyDict], primaryWeight: 500)
    let resLat = PredictionRanker.rank(
        candidates: [lat],
        context: .init(before: "открой Xco", prefix: "Xco", task: .completion),
        poolConfig: .init(maxCandidates: 8, minCompletionSuffixLength: 2),
        morphology: morph
    )
    checkApprox(resLat.ranked.first?.scoreBreakdown.morphology ?? 99, 0.0, "Latin/tech term gets neutral 0.0 morphology score")

    // Proper name -> neutral morphology (0.0)
    let proper = makeCompletion(prefix: "Петр", fullForm: "Петрова", primaryWeight: 500)
    let resProper = PredictionRanker.rank(
        candidates: [proper],
        context: .init(before: "новый Петр", prefix: "Петр", task: .completion),
        morphology: morph
    )
    checkApprox(resProper.ranked.first?.scoreBreakdown.morphology ?? 99, 0.0, "Proper name gets neutral 0.0 morphology score")

    // Unavailable morphology resource -> ONLY morphology disables, ranking still works cleanly!
    let resUnavailable = PredictionRanker.rank(
        candidates: [
            makeCompletion(prefix: "предлож", fullForm: "предложение", primaryWeight: 8000),
            makeCompletion(prefix: "предлож", fullForm: "предложения", primaryWeight: 4000)
        ],
        context: .init(before: "Ваши предлож", prefix: "предлож", task: .completion),
        morphology: .unavailable
    )
    checkEqual(resUnavailable.ranked.first?.candidate.fullForm, "предложение", "Unavailable morphology falls back cleanly to remaining features")
    checkApprox(resUnavailable.ranked.first?.scoreBreakdown.morphology ?? 99, 0.0, "Unavailable morphology produces 0.0 morph contribution")
    checkEqual(resUnavailable.ranked.first?.scoreBreakdown.rawFeatures.morphology?.reason, .unavailable, "Diagnostic records .unavailable")
}

// 2.5 Wrong morphological hint NEVER overrides a protected explicit personal term!
do {
    // Context expects plural ('Ваши '), personal term is singular ('предложение') — protected path MUST win!
    let ctx = PredictionRanker.RankContext(before: "Ваши предлож", prefix: "предлож", task: .completion)
    let protectedSingular = makeCompletion(prefix: "предлож", fullForm: "предложение", sources: [.personalTerm])
    let morphAgreeingPlural = makeCompletion(prefix: "предлож", fullForm: "предложения", sources: [.frequencyDict], primaryWeight: 9000)

    let res = PredictionRanker.rank(
        candidates: [morphAgreeingPlural, protectedSingular],
        context: ctx,
        morphology: morph
    )
    checkEqual(res.ranked.first?.candidate.fullForm, "предложение", "Protected explicit personal term NEVER overturned by morphology")
    check(res.decision.isProtected, "Decision routes via protected path")
    checkApprox(res.ranked.first?.scoreBreakdown.morphology ?? 99, 0.0, "Protected candidate receives zero morphology penalty")
}

// ============================================================================
// SECTION 3: TASK 4.3 — EXPLAINABLE FEATURE ABLATION & UTILITY POLICY
// ============================================================================

// 3.1 Every single feature in ScoringConfiguration is individually toggleable for ablation
do {
    let ctx = PredictionRanker.RankContext(before: "Ваши предлож", prefix: "предлож", task: .completion)
    let richCandidate = PredictionRanker.RawCandidate(
        insertionSuffix: "ения",
        fullForm: "предложения",
        task: .completion,
        sources: [.frequencyDict, .nextWordPhrases, .learnedHistory, .localModel],
        contextSupport: .init(
            contextOrder: 2, corpusFrequency: 80, totalObserved: 100,
            observedContinuations: 3, publishedShare: 0.80,
            marginOverSecond: 60, relativeMargin: 0.60, isManual: false
        ),
        completionWeights: .init(primary: 5000, auxiliary: 2000, hasPrimary: true, hasAuxiliary: true, isRankedScale: false),
        modelScore: .init(calibratedProbability: 0.85, logProbability: -0.16),
        historyScore: 0.80,
        isProtected: false
    )

    let full = PredictionRanker.rank(candidates: [richCandidate], context: ctx, morphology: morph).ranked[0].scoreBreakdown
    check(full.contextSupport > 0, "All-ON: contextSupport > 0")
    check(full.frequency > 0, "All-ON: frequency > 0")
    check(full.morphology > 0, "All-ON: morphology > 0")
    check(full.multiSourceCorroboration > 0, "All-ON: multiSourceCorroboration > 0")
    check(full.history > 0, "All-ON: history > 0")
    check(full.calibratedModel > 0, "All-ON: calibratedModel > 0")
    checkApprox(
        full.totalQualityScore,
        full.contextSupport + full.frequency + full.morphology + full.multiSourceCorroboration + full.history + full.calibratedModel,
        "Total quality score equals exact sum of explainable contributions"
    )

    // Toggle off each feature one by one
    var c1 = PredictionRanker.ScoringConfiguration.default; c1.enableContextSupport = false
    let r1 = PredictionRanker.rank(candidates: [richCandidate], context: ctx, scoringConfig: c1, morphology: morph).ranked[0].scoreBreakdown
    checkApprox(r1.contextSupport, 0.0, "Disable contextSupport -> 0")
    check(r1.totalQualityScore < full.totalQualityScore, "Disable contextSupport lowers total score")

    var c2 = PredictionRanker.ScoringConfiguration.default; c2.enableFrequency = false
    let r2 = PredictionRanker.rank(candidates: [richCandidate], context: ctx, scoringConfig: c2, morphology: morph).ranked[0].scoreBreakdown
    checkApprox(r2.frequency, 0.0, "Disable frequency -> 0")

    var c3 = PredictionRanker.ScoringConfiguration.default; c3.enableMorphology = false
    let r3 = PredictionRanker.rank(candidates: [richCandidate], context: ctx, scoringConfig: c3, morphology: morph).ranked[0].scoreBreakdown
    checkApprox(r3.morphology, 0.0, "Disable morphology -> 0")

    var c4 = PredictionRanker.ScoringConfiguration.default; c4.enableMultiSourceCorroboration = false
    let r4 = PredictionRanker.rank(candidates: [richCandidate], context: ctx, scoringConfig: c4, morphology: morph).ranked[0].scoreBreakdown
    checkApprox(r4.multiSourceCorroboration, 0.0, "Disable multiSourceCorroboration -> 0")

    var c5 = PredictionRanker.ScoringConfiguration.default; c5.enableHistory = false
    let r5 = PredictionRanker.rank(candidates: [richCandidate], context: ctx, scoringConfig: c5, morphology: morph).ranked[0].scoreBreakdown
    checkApprox(r5.history, 0.0, "Disable history -> 0")

    var c6 = PredictionRanker.ScoringConfiguration.default; c6.enableCalibratedModel = false
    let r6 = PredictionRanker.rank(candidates: [richCandidate], context: ctx, scoringConfig: c6, morphology: morph).ranked[0].scoreBreakdown
    checkApprox(r6.calibratedModel, 0.0, "Disable calibratedModel -> 0")

    // Zeroing weights also disables features identically
    let zeroWeights = PredictionRanker.ScoringConfiguration(
        wContextSupport: 0, wFrequency: 0, wMorphology: 0,
        wMultiSourceCorroboration: 0, wHistory: 0, wCalibratedModel: 0
    )
    let rZero = PredictionRanker.rank(candidates: [richCandidate], context: ctx, scoringConfig: zeroWeights, morphology: morph).ranked[0].scoreBreakdown
    checkApprox(rZero.totalQualityScore, 0.0, "All-zero weights -> 0.0 total quality score")
}

// 3.2 UtilityPolicy: abstain option = 0, weak 1-word 'качественные дороги' abstains, strong 'за обратную связь' shows
do {
    // Weak 1-word association: "Хочу более качественные " -> "дороги"
    let weakDorogi = makeNextWord(
        word: "дороги",
        contextOrder: 1,
        corpusFrequency: 12,
        totalObserved: 80,
        observedContinuations: 5,
        publishedShare: 0.15,
        marginOverSecond: 2,
        relativeMargin: 0.025
    )
    let weakRes = PredictionRanker.rank(
        candidates: [weakDorogi],
        context: .init(before: "Хочу более качественные ", prefix: "", task: .nextWord),
        morphology: morph
    )
    check(weakRes.decision.isAbstain, "Weak 1-word 'качественные дороги' abstains (utility <= 0 / low quality)")
    checkEqual(weakRes.utility?.abstainUtility, 0.0, "Abstain option baseline is 0.0")

    // Strong 2-word phrase: "Спасибо за обратную " -> "связь"
    let strongSvyaz = makeNextWord(
        word: "связь",
        contextOrder: 2,
        corpusFrequency: 180,
        totalObserved: 200,
        observedContinuations: 3,
        publishedShare: 0.90,
        marginOverSecond: 165,
        relativeMargin: 0.825,
        bothOrdersAgree: true
    )
    let strongRes = PredictionRanker.rank(
        candidates: [strongSvyaz],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
        morphology: morph
    )
    checkEqual(strongRes.decision.shownCandidate?.candidate.fullForm, "связь", "Strong 'за обратную связь' shows")
    check(strongRes.isStrongImmediateAnswer, "Strong 'за обратную связь' marked immediate (never delayed for model)")
    check((strongRes.utility?.expectedUtility ?? 0) > 0.0, "Strong answer has positive expected utility")

    // Close tie / insufficient leader margin abstains in auto mode, but still offers manual alternatives
    let tied1 = makeCompletion(prefix: "прог", fullForm: "программа", primaryWeight: 5000)
    let tied2 = makeCompletion(prefix: "прог", fullForm: "программы", primaryWeight: 4950)
    let tiedRes = PredictionRanker.rank(
        candidates: [tied1, tied2],
        context: .init(before: "прог", prefix: "прог", task: .completion),
        morphology: morph
    )
    check(tiedRes.decision.isAbstain, "Close tie abstains in auto mode due to insufficient leader margin")
    checkEqual(tiedRes.utility?.abstainReason, .insufficientMargin, "Abstain reason is .insufficientMargin")
    checkEqual(tiedRes.manualAlternatives(maxCount: 3).count, 2, "Ambiguous tie still exposes manual alternatives")

    // High accept cost -> negative utility -> abstain
    var highCostPolicy = PredictionRanker.UtilityPolicy.default
    highCostPolicy.acceptActionCost = 6.0
    let highCostRes = PredictionRanker.rank(
        candidates: [strongSvyaz],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
        utilityPolicy: highCostPolicy,
        morphology: morph
    )
    check(highCostRes.decision.isAbstain, "When acceptActionCost exceeds visible suffix length -> utility <= 0 -> abstain")

    // Low timeliness probability (late response past deadline) -> abstain
    let lateP = PredictionRanker.UtilityPolicy.timelinessProbability(latencyMS: 700, interKeystrokeMS: 120, deadlineMS: 650)
    checkApprox(lateP, 0.0, "Latency > deadline -> timelinessProbability == 0.0")
    let lateRes = PredictionRanker.rank(
        candidates: [strongSvyaz],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord, timelinessProbability: lateP),
        morphology: morph
    )
    check(lateRes.decision.isAbstain, "Missed timeliness abstains")
    checkEqual(lateRes.utility?.abstainReason, .missedTimeliness, "Abstain reason is .missedTimeliness")
}

// 3.3 Narrow-field visibility cap: utility evaluated on ACTUALLY VISIBLE remainder!
do {
    let longPhrase = PredictionRanker.RawCandidate(
        insertionSuffix: "связь на следующей неделе",
        fullForm: "связь на следующей неделе",
        task: .nextWord,
        sources: [.localModel],
        modelScore: .init(calibratedProbability: 0.90)
    )
    // Narrow field only shows 1 char -> utility must be evaluated on visibleLength=1 -> abstain!
    let tinyCtx = PredictionRanker.RankContext(
        before: "Спасибо за обратную ",
        prefix: "",
        task: .nextWord,
        lengthMode: .phrase,
        maxVisibleCharacters: 1
    )
    let tinyRes = PredictionRanker.rank(candidates: [longPhrase], context: tinyCtx, morphology: morph)
    checkEqual(tinyRes.ranked.first?.candidate.visibleLength, 1, "Narrow field caps visibleLength to 1")
    check(tinyRes.decision.isAbstain, "Narrow field with only 1 visible char abstains even though full phrase is 25 chars")

    // Medium narrow field (10 chars) -> fits complete words "связь на" (8 chars), NOT 25 chars
    let narrowCtx = PredictionRanker.RankContext(
        before: "Спасибо за обратную ",
        prefix: "",
        task: .nextWord,
        lengthMode: .phrase,
        maxVisibleCharacters: 10
    )
    let narrowRes = PredictionRanker.rank(candidates: [longPhrase], context: narrowCtx, morphology: morph)
    checkEqual(narrowRes.ranked.first?.candidate.visibleSuffix, "связь на", "Narrow field caps phrase at word boundary 'связь на'")
    checkEqual(narrowRes.ranked.first?.candidate.visibleLength, 8, "Visible length is 8 (not 25)")
    check(narrowRes.decision.shownCandidate != nil, "8 visible chars still has positive utility and shows")
    // Full field utility > narrow field utility because more chars are actually visible
    let wideRes = PredictionRanker.rank(
        candidates: [longPhrase],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord, lengthMode: .phrase, maxVisibleCharacters: nil),
        morphology: morph
    )
    check((wideRes.utility?.expectedUtility ?? 0) > (narrowRes.utility?.expectedUtility ?? 0), "Utility reflects actually visible length")
}

// 3.4 Hard-forbid context blocks BOTH auto-show AND manual alternatives
do {
    let strong = makeNextWord(word: "связь", contextOrder: 2, corpusFrequency: 200, totalObserved: 220, publishedShare: 0.91, marginOverSecond: 180, relativeMargin: 0.82)
    let forbiddenCtx = PredictionRanker.RankContext(
        before: "Спасибо за обратную ",
        prefix: "",
        task: .nextWord,
        isForbidden: true
    )
    let res = PredictionRanker.rank(candidates: [strong], context: forbiddenCtx, morphology: morph)
    check(res.isForbidden, "Forbidden context flagged")
    check(res.decision.isForbidden, "Forbidden decision returned")
    checkEqual(res.manualAlternatives(maxCount: 3).count, 0, "Forbidden context returns 0 manual alternatives")
}

// ============================================================================
// SECTION 4: TASK 4.3 — DISPLAY STABILIZER STATE MACHINE (ZERO FLICKER / ZERO RACES)
// ============================================================================

let bindingA = PredictionRanker.DisplayStabilizer.ContextBinding(
    appID: "com.apple.TextEdit", fieldID: "field-1", tabID: "tab-1", dictionaryScopeID: "ru-default"
)
let bindingB = PredictionRanker.DisplayStabilizer.ContextBinding(
    appID: "com.google.Chrome", fieldID: "field-2", tabID: "tab-2", dictionaryScopeID: "ru-default"
)

// 4.1 Strong dictionary answer is NEVER delayed waiting for local model
do {
    var stab = PredictionRanker.DisplayStabilizer()
    let strongSvyaz = makeNextWord(
        word: "связь", contextOrder: 2, corpusFrequency: 180, totalObserved: 200,
        observedContinuations: 3, publishedShare: 0.90, marginOverSecond: 165, relativeMargin: 0.825,
        bothOrdersAgree: true
    )
    let rankRes = PredictionRanker.rank(
        candidates: [strongSvyaz],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
        morphology: morph
    )
    let tr = stab.beginFastEvaluation(
        requestID: 1, nowMS: 100, deadlineMS: 750,
        contextBinding: bindingA, prefix: "",
        rankResult: rankRes, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: true, allowAsyncExtension: true
    )
    if case let .showedImmediately(vis) = tr {
        checkEqual(vis.visibleSuffix, "связь", "Strong dictionary answer shows immediately without waiting")
        checkEqual(vis.shownAtMS, 100, "Shown immediately at t=100ms (0ms model delay)")
    } else {
        check(false, "Expected .showedImmediately for strong dictionary answer, got \(tr)")
    }
}

// 4.2 Deferred decision: if deadline passes -> stale late answer MUST NOT appear
do {
    var stab = PredictionRanker.DisplayStabilizer()
    let emptyRes = PredictionRanker.rank(
        candidates: [],
        context: .init(before: "Хочу более качественные ", prefix: "", task: .nextWord),
        morphology: morph
    )
    let t1 = stab.beginFastEvaluation(
        requestID: 10, nowMS: 1000, deadlineMS: 1650,
        contextBinding: bindingA, prefix: "",
        rankResult: emptyRes, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: true
    )
    if case .deferredPendingAsync(let id, let dl) = t1 {
        checkEqual(id, 10, "Deferred request ID 10")
        checkEqual(dl, 1650, "Deadline 1650ms")
    } else {
        check(false, "Expected .deferredPendingAsync, got \(t1)")
    }

    // Late model arrives at t=1651ms (past 1650ms deadline!)
    let modelCand = makeNextWord(word: "варианты", sources: [.localModel], modelScore: .init(calibratedProbability: 0.92))
    let modelRes = PredictionRanker.rank(
        candidates: [modelCand],
        context: .init(before: "Хочу более качественные ", prefix: "", task: .nextWord),
        morphology: morph
    )
    let t2 = stab.receiveAsyncResponse(requestID: 10, nowMS: 1651, contextBinding: bindingA, rankResult: modelRes)
    checkEqual(t2, .ignoredStaleResponse(reason: .deadlinePassed), "Late async response past deadline MUST NOT appear")
    check(stab.visibleSuggestion == nil, "Nothing visible after deadline expiry")

    // Also test explicit advanceTime before late response arrives
    let t3 = stab.beginFastEvaluation(
        requestID: 11, nowMS: 2000, deadlineMS: 2650,
        contextBinding: bindingA, prefix: "",
        rankResult: emptyRes, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: true
    )
    check(t3 == .deferredPendingAsync(requestID: 11, deadlineMS: 2650), "Deferred req 11")
    let tExp = stab.advanceTime(nowMS: 2651)
    checkEqual(tExp, .cleared(.deadlineExpired), "advanceTime expires deferred request cleanly")
    let tLate = stab.receiveAsyncResponse(requestID: 11, nowMS: 2700, contextBinding: bindingA, rankResult: modelRes)
    checkEqual(tLate, .ignoredStaleResponse(reason: .requestInvalidated), "Response after advanceTime expiry ignored")
}

// 4.3 Visible suggestion: late model MAY extend same visible first word, NEVER replace already-visible first word!
do {
    var stab = PredictionRanker.DisplayStabilizer()
    let strongSvyaz = makeNextWord(
        word: "связь", contextOrder: 2, corpusFrequency: 180, totalObserved: 200,
        observedContinuations: 3, publishedShare: 0.90, marginOverSecond: 165, relativeMargin: 0.825,
        bothOrdersAgree: true
    )
    let fastRes = PredictionRanker.rank(
        candidates: [strongSvyaz],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
        morphology: morph
    )
    _ = stab.beginFastEvaluation(
        requestID: 20, nowMS: 100, deadlineMS: 750,
        contextBinding: bindingA, prefix: "",
        rankResult: fastRes, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: true, allowAsyncExtension: true
    )

    // Case A: Late model tries to REPLACE first word ("связь" -> "сторону") -> BLOCKED!
    let replacingCand = makeNextWord(word: "сторону вопроса", sources: [.localModel], modelScore: .init(calibratedProbability: 0.95))
    let replacingRes = PredictionRanker.rank(
        candidates: [replacingCand],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
        morphology: morph
    )
    let trBlock1 = stab.receiveAsyncResponse(requestID: 20, nowMS: 250, contextBinding: bindingA, rankResult: replacingRes)
    checkEqual(trBlock1, .ignoredStaleResponse(reason: .firstWordReplacementBlocked), "Late model CANNOT replace visible first word 'связь' with 'сторону'")
    checkEqual(stab.visibleSuggestion?.visibleSuffix, "связь", "Original visible suggestion remains stable without flicker")

    // Case B: Late model tries to mutate first word ("связь" -> "связи") -> BLOCKED!
    let mutatingCand = makeNextWord(word: "связи с этим", sources: [.localModel], modelScore: .init(calibratedProbability: 0.95))
    let mutatingRes = PredictionRanker.rank(
        candidates: [mutatingCand],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
        morphology: morph
    )
    let trBlock2 = stab.receiveAsyncResponse(requestID: 20, nowMS: 260, contextBinding: bindingA, rankResult: mutatingRes)
    checkEqual(trBlock2, .ignoredStaleResponse(reason: .firstWordReplacementBlocked), "Late model CANNOT mutate visible first word 'связь' into 'связи'")
    checkEqual(stab.visibleSuggestion?.visibleSuffix, "связь", "Original visible suggestion remains 'связь'")

    // Case C: Late model EXTENDS the exact same visible first word ("связь" -> "связь и помощь") -> ALLOWED!
    let extendingCand = makeNextWord(word: "связь и помощь", sources: [.localModel], modelScore: .init(calibratedProbability: 0.92))
    let extendingRes = PredictionRanker.rank(
        candidates: [extendingCand],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
        morphology: morph
    )
    let trExtend = stab.receiveAsyncResponse(requestID: 20, nowMS: 300, contextBinding: bindingA, rankResult: extendingRes)
    if case let .extendedVisible(vis) = trExtend {
        checkEqual(vis.visibleSuffix, "связь и помощь", "Prefix-consistent continuation extends visible phrase cleanly")
        checkEqual(vis.firstWord, "связь", "First word remains locked as 'связь'")
        check(vis.sources.contains(.localModel) && vis.sources.contains(.nextWordPhrases), "Sources combined on extension")
    } else {
        check(false, "Expected .extendedVisible, got \(trExtend)")
    }
}

// 4.4 Typing ahead trims matching suffix cleanly without flicker; diverging input clears cleanly
do {
    var stab = PredictionRanker.DisplayStabilizer()
    let cand = makeNextWord(word: "связь и помощь", sources: [.localModel], modelScore: .init(calibratedProbability: 0.92))
    let res = PredictionRanker.rank(
        candidates: [cand],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
        morphology: morph
    )
    _ = stab.beginFastEvaluation(
        requestID: 30, nowMS: 100, deadlineMS: 750,
        contextBinding: bindingA, prefix: "",
        rankResult: res, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: false
    )
    // User types "св" matching visible "связь и помощь"
    let tTrim1 = stab.handleTypedText("св", nowMS: 180)
    if case let .trimmedOnTypeAhead(vis) = tTrim1 {
        checkEqual(vis.visibleSuffix, "язь и помощь", "Matching type-ahead trims suffix to 'язь и помощь'")
        checkEqual(vis.prefix, "св", "Prefix advances to 'св'")
    } else {
        check(false, "Expected .trimmedOnTypeAhead, got \(tTrim1)")
    }
    // User types "я" -> still matches
    let tTrim2 = stab.handleTypedText("я", nowMS: 240)
    if case let .trimmedOnTypeAhead(vis) = tTrim2 {
        checkEqual(vis.visibleSuffix, "зь и помощь", "Second matching type-ahead trims cleanly to 'зь и помощь'")
    } else {
        check(false, "Expected second .trimmedOnTypeAhead, got \(tTrim2)")
    }
    // User types "x" (diverges!) -> clears cleanly
    let tDiv = stab.handleTypedText("x", nowMS: 300)
    checkEqual(tDiv, .cleared(.divergentTyping), "Diverging input clears cleanly")
    check(stab.visibleSuggestion == nil, "State is idle after divergent typing")
}

// 4.5 ALL context invalidation events ALWAYS win over any in-flight/late async response!
do {
    let emptyRes = PredictionRanker.rank(candidates: [], context: .init(before: "Тест ", prefix: "", task: .nextWord), morphology: morph)
    let modelCand = makeNextWord(word: "ответа", sources: [.localModel], modelScore: .init(calibratedProbability: 0.93))
    let modelRes = PredictionRanker.rank(candidates: [modelCand], context: .init(before: "Тест ", prefix: "", task: .nextWord), morphology: morph)

    let invalidations: [PredictionRanker.DisplayStabilizer.InvalidationReason] = [
        .tabOrWindowSwitch,
        .rightOfCaretEdit,
        .newSelection,
        .escapeDismissed,
        .manualCycleCommand,
        .delayedTabAccepted
    ]

    for (idx, reason) in invalidations.enumerated() {
        var stab = PredictionRanker.DisplayStabilizer()
        let reqID = UInt64(100 + idx)
        _ = stab.beginFastEvaluation(
            requestID: reqID, nowMS: 100, deadlineMS: 750,
            contextBinding: bindingA, prefix: "",
            rankResult: emptyRes, lengthMode: .phrase,
            maxVisibleCharacters: nil, allowDeferToModel: true
        )
        let invTr = stab.invalidate(reason)
        checkEqual(invTr, .cleared(reason), "Invalidation '\(reason.rawValue)' clears in-flight request")
        let lateTr = stab.receiveAsyncResponse(requestID: reqID, nowMS: 200, contextBinding: bindingA, rankResult: modelRes)
        checkEqual(lateTr, .ignoredStaleResponse(reason: .requestInvalidated), "Late async response loses to '\(reason.rawValue)'")
        check(stab.visibleSuggestion == nil, "No suggestion leaks after '\(reason.rawValue)'")
    }

    // Also verify contextBinding mismatch (tab switch without explicit invalidate call) blocks late async response
    var stabMismatch = PredictionRanker.DisplayStabilizer()
    _ = stabMismatch.beginFastEvaluation(
        requestID: 200, nowMS: 100, deadlineMS: 750,
        contextBinding: bindingA, prefix: "",
        rankResult: emptyRes, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: true
    )
    let trMismatch = stabMismatch.receiveAsyncResponse(requestID: 200, nowMS: 200, contextBinding: bindingB, rankResult: modelRes)
    checkEqual(trMismatch, .ignoredStaleResponse(reason: .contextBindingMismatch), "Binding mismatch blocks late async response")
}

// 4.6 Manual cycle command wins over in-flight async extension AND starts from #1 auto candidate
do {
    var stab = PredictionRanker.DisplayStabilizer()
    let candidates = [
        makeCompletion(prefix: "предлож", fullForm: "предложения", primaryWeight: 5000),
        makeCompletion(prefix: "предлож", fullForm: "предложение", primaryWeight: 8000),
        makeCompletion(prefix: "предлож", fullForm: "предложений", primaryWeight: 2000)
    ]
    let res = PredictionRanker.rank(
        candidates: candidates,
        context: .init(before: "Ваши предлож", prefix: "предлож", task: .completion),
        morphology: morph
    )
    _ = stab.beginFastEvaluation(
        requestID: 300, nowMS: 100, deadlineMS: 750,
        contextBinding: bindingA, prefix: "предлож",
        rankResult: res, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: true, allowAsyncExtension: true
    )
    checkEqual(stab.visibleSuggestion?.visibleSuffix, "ения", "Initial visible suffix is #1 ('ения')")
    checkEqual(stab.visibleSuggestion?.alternatives.first, "ения", "Alternatives[0] == #1 automatic candidate")

    // User triggers manual cycle -> moves to #2 and locks out pending async
    let cyc = stab.handleManualCycle()
    if case let .cycled(vis) = cyc {
        checkEqual(vis.alternativeIndex, 1, "Manual cycle advances to index 1")
        check(vis.isManual, "Cycled suggestion marked manual")
    } else {
        check(false, "Expected .cycled, got \(cyc)")
    }
    let lateModel = makeCompletion(prefix: "предлож", fullForm: "предложения на завтра", suffix: "ения на завтра", sources: [.localModel], modelScore: .init(calibratedProbability: 0.95))
    let lateRes = PredictionRanker.rank(candidates: [lateModel], context: .init(before: "Ваши предлож", prefix: "предлож", task: .completion), morphology: morph)
    let lateAfterCycle = stab.receiveAsyncResponse(requestID: 300, nowMS: 250, contextBinding: bindingA, rankResult: lateRes)
    check(
        lateAfterCycle == .ignoredStaleResponse(reason: .manualSelectionLocked) ||
        lateAfterCycle == .ignoredStaleResponse(reason: .requestInvalidated),
        "Late async response cannot overwrite manual cycle selection"
    )
}

// 4.7 Delayed Tab acceptance + Single-space word acceptance invariant + Narrow-field acceptance
do {
    var stab = PredictionRanker.DisplayStabilizer()
    let phraseCand = makeNextWord(word: "связь на следующей неделе", sources: [.localModel], modelScore: .init(calibratedProbability: 0.92))
    let res = PredictionRanker.rank(
        candidates: [phraseCand],
        context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord, lengthMode: .phrase, maxVisibleCharacters: 10),
        morphology: morph
    )
    _ = stab.beginFastEvaluation(
        requestID: 400, nowMS: 100, deadlineMS: 750,
        contextBinding: bindingA, prefix: "",
        rankResult: res, lengthMode: .phrase,
        maxVisibleCharacters: 10, allowDeferToModel: false
    )
    checkEqual(stab.visibleSuggestion?.visibleSuffix, "связь на", "Narrow field shows 'связь на'")

    // Delayed Tab with WRONG contextBinding (switched tab/window) -> rejected, 0 insertion!
    let badAccept = stab.accept(.word, contextBinding: bindingB)
    checkEqual(badAccept, .cleared(.contextMismatch), "Delayed Tab with changed context binding MUST NOT insert")
    check(stab.visibleSuggestion == nil, "Cleared after mismatched Tab binding")

    // Re-show and accept word with CORRECT contextBinding -> single-space invariant!
    _ = stab.beginFastEvaluation(
        requestID: 401, nowMS: 200, deadlineMS: 850,
        contextBinding: bindingA, prefix: "",
        rankResult: res, lengthMode: .phrase,
        maxVisibleCharacters: 10, allowDeferToModel: true, allowAsyncExtension: true
    )
    let wordAccept = stab.accept(.word, contextBinding: bindingA)
    if case let .accepted(insertion, remainder, nextVisible) = wordAccept {
        checkEqual(insertion, "связь ", "Word acceptance inserts 'связь ' with EXACTLY ONE space")
        check(!insertion.hasSuffix("  "), "Single-space invariant: never double trailing space")
        checkEqual(remainder, "на следующей неделе", "Remainder keeps unaccepted words cleanly without leading space")
        checkEqual(nextVisible?.visibleSuffix, "на", "Next visible remainder respects narrow field cap (10 chars -> 'на', since 'на следующей' is 12)")
    } else {
        check(false, "Expected .accepted, got \(wordAccept)")
    }

    // Late async response for req 401 after Tab acceptance MUST be ignored
    let lateAfterAccept = stab.receiveAsyncResponse(requestID: 401, nowMS: 300, contextBinding: bindingA, rankResult: res)
    checkEqual(lateAfterAccept, .ignoredStaleResponse(reason: .requestInvalidated), "Delayed Tab acceptance wins over late async response")

    // Visible phrase acceptance also preserves single-space invariant
    let phraseAccept = stab.accept(.visiblePhrase, contextBinding: bindingA)
    if case let .accepted(insertion, remainder, nextVisible) = phraseAccept {
        checkEqual(insertion, "на ", "Visible phrase acceptance inserts 'на ' with EXACTLY ONE space")
        check(!insertion.hasSuffix("  "), "Visible phrase single-space invariant")
        checkEqual(remainder, "", "Visible phrase acceptance leaves empty remainder")
        check(nextVisible == nil, "State returns to idle after phrase acceptance")
    } else {
        check(false, "Expected phrase .accepted, got \(phraseAccept)")
    }
}

// 4.8 Additional edge cases: е/ё prefix protection, 8 vs 9 exact cap, Task 2.1 bridge inits, protected lock & deferred Tab
do {
    // е/ё prefix integrity: typing "узнаё" rejects "узнаем"; typing "узнае" rejects "узнаём"
    let shortPool = PredictionRanker.PoolConfiguration(maxCandidates: 8, minCompletionSuffixLength: 1)
    let yoPrefixPool = PredictionRanker.CandidatePool.build(
        from: [
            makeCompletion(prefix: "узнаё", fullForm: "узнаем", suffix: "м", primaryWeight: 5000),
            makeCompletion(prefix: "узнаё", fullForm: "узнаём", suffix: "м", primaryWeight: 3000)
        ],
        context: .init(before: "Мы узнаё", prefix: "узнаё", task: .completion),
        config: shortPool,
        morphology: morph
    )
    checkEqual(yoPrefixPool.candidates.count, 1, "Typed 'узнаё' strictly rejects 'узнаем' (never modifies typed 'ё')")
    checkEqual(yoPrefixPool.candidates.first?.fullForm, "узнаём", "Typed 'узнаё' keeps 'узнаём'")

    let ePrefixPool = PredictionRanker.CandidatePool.build(
        from: [
            makeCompletion(prefix: "узнае", fullForm: "узнаем", suffix: "м", primaryWeight: 3000),
            makeCompletion(prefix: "узнае", fullForm: "узнаём", suffix: "м", primaryWeight: 5000)
        ],
        context: .init(before: "Мы узнае", prefix: "узнае", task: .completion),
        config: shortPool,
        morphology: morph
    )
    checkEqual(ePrefixPool.candidates.count, 1, "Typed 'узнае' strictly rejects 'узнаём' (never modifies typed 'е')")
    checkEqual(ePrefixPool.candidates.first?.fullForm, "узнаем", "Typed 'узнае' keeps 'узнаем'")

    // "Все участник…" plural agreement
    let uchRes = PredictionRanker.rank(
        candidates: [
            makeCompletion(prefix: "участн", fullForm: "участник", suffix: "ик", primaryWeight: 7000),
            makeCompletion(prefix: "участн", fullForm: "участники", suffix: "ики", primaryWeight: 4000)
        ],
        context: .init(before: "Все участн", prefix: "участн", task: .completion),
        poolConfig: .init(maxCandidates: 8, minCompletionSuffixLength: 2),
        morphology: morph
    )
    checkEqual(uchRes.ranked.first?.candidate.fullForm, "участники", "'Все участн…' prefers plural 'участники'")

    // Exact 8 candidates under full8 -> 0 evicted; 9 candidates -> 1 evicted
    let eightItems = (1...8).map { i in
        makeCompletion(prefix: "тест", fullForm: "тестирование\(String(repeating: "а", count: i))", primaryWeight: 1000 * (10 - i))
    }
    let pool8 = PredictionRanker.CandidatePool.build(
        from: eightItems,
        context: .init(before: "тест", prefix: "тест", task: .completion),
        config: .full8,
        morphology: morph
    )
    checkEqual(pool8.candidates.count, 8, "8 candidates under K=8 keeps all 8")
    checkEqual(pool8.evictedCount, 0, "8 candidates under K=8 evicts 0")

    // Bridge initializers from NextWordIndex.Candidate and WordCompletionIndex.Candidate
    let nwCand = NextWordIndex.Candidate(
        word: "связь", contextOrder: .twoWord, frequency: 120,
        totalObservedFrequency: 150, observedContinuations: 3,
        marginOverSecond: 95, isManual: false, isLegacyFallback: false
    )
    let csFromNW = PredictionRanker.ContextSupport(nextWordCandidate: nwCand, bothOrdersAgree: true)
    checkEqual(csFromNW.contextOrder, 2, "ContextSupport bridge preserves contextOrder")
    checkEqual(csFromNW.corpusFrequency, 120, "ContextSupport bridge preserves frequency")
    check(csFromNW.bothOrdersAgree, "ContextSupport bridge preserves bothOrdersAgree")

    let wcCand = WordCompletionIndex.Candidate(
        word: "предложение", suffix: "ение", primaryWeight: 5000,
        auxiliaryWeight: 2000, hasPrimaryWeight: true, hasAuxiliaryWeight: true, isRankedScale: false
    )
    let cwFromWC = PredictionRanker.CompletionWeights(completionCandidate: wcCand)
    checkEqual(cwFromWC.primary, 5000, "CompletionWeights bridge preserves primaryWeight")
    checkEqual(cwFromWC.auxiliary, 2000, "CompletionWeights bridge preserves auxiliaryWeight")

    // DisplayStabilizer: protected suggestion cannot be replaced or extended by late async
    var stabProt = PredictionRanker.DisplayStabilizer()
    let protCand = makeCompletion(prefix: "Xco", fullForm: "Xcode", suffix: "de", sources: [.personalTerm])
    let protRes = PredictionRanker.rank(
        candidates: [protCand],
        context: .init(before: "Проверь в Xco", prefix: "Xco", task: .completion),
        morphology: morph
    )
    _ = stabProt.beginFastEvaluation(
        requestID: 500, nowMS: 100, deadlineMS: 750,
        contextBinding: bindingA, prefix: "Xco",
        rankResult: protRes, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: true, allowAsyncExtension: true
    )
    let modelExt = makeCompletion(prefix: "Xco", fullForm: "Xcode build", suffix: "de build", sources: [.localModel], modelScore: .init(calibratedProbability: 0.95))
    let modelExtRes = PredictionRanker.rank(
        candidates: [modelExt],
        context: .init(before: "Проверь в Xco", prefix: "Xco", task: .completion),
        poolConfig: .init(maxCandidates: 8, minCompletionSuffixLength: 2),
        morphology: morph
    )
    let protLate = stabProt.receiveAsyncResponse(requestID: 500, nowMS: 200, contextBinding: bindingA, rankResult: modelExtRes)
    checkEqual(protLate, .ignoredStaleResponse(reason: .protectedCannotBeReplaced), "Protected suggestion is never replaced or mutated by late async")

    // DisplayStabilizer: delayed Tab while deferred (nothing visible) NEVER inserts hidden suggestion & invalidates in-flight async
    var stabDefTab = PredictionRanker.DisplayStabilizer()
    let emptyRes = PredictionRanker.rank(candidates: [], context: .init(before: "Тест ", prefix: "", task: .nextWord), morphology: morph)
    _ = stabDefTab.beginFastEvaluation(
        requestID: 600, nowMS: 100, deadlineMS: 750,
        contextBinding: bindingA, prefix: "",
        rankResult: emptyRes, lengthMode: .phrase,
        maxVisibleCharacters: nil, allowDeferToModel: true
    )
    let tabDuringDeferred = stabDefTab.accept(.word, contextBinding: bindingA)
    checkEqual(tabDuringDeferred, .cleared(.delayedTabAccepted), "Tab while deferred never inserts unseen suggestion")
    let lateAfterDefTab = stabDefTab.receiveAsyncResponse(requestID: 600, nowMS: 200, contextBinding: bindingA, rankResult: modelExtRes)
    checkEqual(lateAfterDefTab, .ignoredStaleResponse(reason: .requestInvalidated), "Late async ignored after deferred Tab")

    // MARK: - Stage 4.5 Section 3: Real logprob ModelScore calibration (no fake 0.78)
    do {
        // 1. Missing/invalid logprobs must abstain (nil effectiveScore) — never invent a probability.
        let nilScore = PredictionRanker.ModelScore.calibrated(
            meanLogProb: nil, modelID: "qwen3-0.6b-base", task: .completion, confidenceThreshold: 0.44
        )
        check(nilScore.calibratedProbability == nil && nilScore.effectiveScore == nil, "Missing logprob yields nil effectiveScore")

        let positiveScore = PredictionRanker.ModelScore.calibrated(
            meanLogProb: 0.25, modelID: "qwen3-0.6b-base", task: .completion, confidenceThreshold: 0.44
        )
        check(positiveScore.calibratedProbability == nil && positiveScore.effectiveScore == nil, "Positive invalid logprob yields nil effectiveScore")

        let nanScore = PredictionRanker.ModelScore.calibrated(
            meanLogProb: .nan, modelID: "qwen3-0.6b-base", task: .completion, confidenceThreshold: 0.44
        )
        check(nanScore.calibratedProbability == nil && nanScore.effectiveScore == nil, "NaN logprob yields nil effectiveScore")

        let zeroTokScore = PredictionRanker.ModelScore.calibrated(
            meanLogProb: log(0.8), tokenCount: 0, modelID: "qwen3-0.6b-base", task: .completion, confidenceThreshold: 0.44
        )
        check(zeroTokScore.calibratedProbability == nil && zeroTokScore.effectiveScore == nil, "Zero tokenCount yields nil effectiveScore")

        // 2. Two model outputs with different real logprobs get different calibrated scores & ranks.
        let strongScore = PredictionRanker.ModelScore.calibrated(
            meanLogProb: log(0.88),
            firstContentTokenProb: 0.90,
            minTokenProb: 0.85,
            tokenCount: 2,
            marginOverSecond: 1.4,
            modelID: "qwen3-0.6b-base",
            task: .nextWord,
            confidenceThreshold: 0.65,
            latencyMS: 80,
            profile: "calibrated-qwen3-0.6b-base"
        )
        let weakScore = PredictionRanker.ModelScore.calibrated(
            meanLogProb: log(0.30),
            firstContentTokenProb: 0.30,
            minTokenProb: 0.25,
            tokenCount: 2,
            marginOverSecond: 0.05,
            modelID: "qwen3-0.6b-base",
            task: .nextWord,
            confidenceThreshold: 0.65,
            latencyMS: 80,
            profile: "calibrated-qwen3-0.6b-base"
        )
        check(strongScore.effectiveScore != nil && weakScore.effectiveScore != nil, "Valid logprobs produce finite scores")
        check((strongScore.effectiveScore ?? 0) > (weakScore.effectiveScore ?? 1), "Strong logprob scores strictly higher than weak logprob")
        check(strongScore.tokenCount == 2 && abs((strongScore.lengthNormalizedProb ?? 0) - 0.88) < 1e-6, "ModelScore retains real raw token stats")
        check(strongScore.calibratedProbability != 0.78 && weakScore.calibratedProbability != 0.78, "No hardcoded 0.78 probability")

        let candStrong = PredictionRanker.RawCandidate(
            insertionSuffix: "связь", fullForm: "связь", task: .nextWord,
            sources: [.localModel], modelScore: strongScore
        )
        let candWeak = PredictionRanker.RawCandidate(
            insertionSuffix: "дорогу", fullForm: "дорогу", task: .nextWord,
            sources: [.localModel], modelScore: weakScore
        )
        let rankTwoModels = PredictionRanker.rank(
            candidates: [candWeak, candStrong],
            context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
            poolConfig: .calibrated, scoringConfig: .calibrated, utilityPolicy: .calibrated, morphology: morph
        )
        checkEqual(rankTwoModels.ranked.first?.candidate.insertionSuffix, "связь", "Higher real logprob model output outranks weak model output")

        // 3. Weak-logprob model output NEVER displaces a strong dictionary candidate!
        let strongDict = PredictionRanker.RawCandidate(
            insertionSuffix: "связь", fullForm: "связь", task: .nextWord,
            sources: [.nextWordPhrases],
            contextSupport: PredictionRanker.ContextSupport(
                contextOrder: 2, corpusFrequency: 120, totalObserved: 150,
                observedContinuations: 3, publishedShare: 0.80,
                marginOverSecond: 100, relativeMargin: 0.67,
                isManual: false, isSinglePublishedObservation: false, bothOrdersAgree: true
            )
        )
        let weakModelRival = PredictionRanker.RawCandidate(
            insertionSuffix: "сторону", fullForm: "сторону", task: .nextWord,
            sources: [.localModel], modelScore: weakScore
        )
        let dictVsWeakModel = PredictionRanker.rank(
            candidates: [weakModelRival, strongDict],
            context: .init(before: "Спасибо за обратную ", prefix: "", task: .nextWord),
            poolConfig: .calibrated, scoringConfig: .calibrated, utilityPolicy: .calibrated, morphology: morph
        )
        checkEqual(dictVsWeakModel.decision.shownCandidate?.candidate.insertionSuffix, "связь", "Weak-logprob model output must NEVER displace strong dictionary candidate")

        // 4. Length normalization: 1-token vs 4-token completion with identical per-token logprob get identical lengthNormalizedProb.
        let oneTok = PredictionRanker.ModelScore.calibrated(
            meanLogProb: log(0.75), firstContentTokenProb: 0.75, minTokenProb: 0.75, tokenCount: 1,
            modelID: "qwen3-0.6b-base", task: .completion, confidenceThreshold: 0.44
        )
        let fourTok = PredictionRanker.ModelScore.calibrated(
            meanLogProb: log(0.75), firstContentTokenProb: 0.75, minTokenProb: 0.75, tokenCount: 4,
            modelID: "qwen3-0.6b-base", task: .completion, confidenceThreshold: 0.44
        )
        check(abs((oneTok.calibratedProbability ?? -1) - (fourTok.calibratedProbability ?? -2)) < 1e-9,
              "Length normalization avoids artificial bias between 1-token and multi-token completions")
    }
}

// The calibrated probability at the trained cutoff is 0.50. Do not
// accidentally demand 0.40 / 0.55 again from a model that passed it.
do {
    func ranked(_ probability: Double, context: String = "Встретимся завтра ", corroborated: Bool = false,
                model: String = "qwen3-0.6b-base") -> PredictionRanker.RankResult {
        let score = PredictionRanker.ModelScore.calibrated(meanLogProb: log(probability), tokenCount: 1,
            modelID: model, task: .nextWord, confidenceThreshold: 0.65, profile: "calibrated-" + model)
        var rows = [makeNextWord(word: "утром", sources: [.localModel], modelScore: score)]
        if corroborated { rows.append(makeNextWord(word: "утром")) }
        return PredictionRanker.rank(candidates: rows,
            context: .init(before: context, prefix: "", task: .nextWord),
            poolConfig: .calibrated, scoringConfig: .calibrated, utilityPolicy: .calibrated)
    }
    check(ranked(0.69).decision.shownCandidate != nil, "RU Qwen 0.6B should not face an unintended second threshold")
    check(ranked(0.40).decision.shownCandidate == nil, "weak uncorroborated output must abstain")
    check(ranked(0.40, corroborated: true).decision.shownCandidate != nil, "rank agreement between phrase and model")
    check(ranked(0.69, model: "qwen3-1.7b-base").decision.shownCandidate == nil, "other models keep their own calibration")
}

do {
    var history = PersonalPredictionHistory()
    for _ in 0..<3 {
        history.record(PersonalPredictionObservation(word: "макет", context: ["завтра", "пришлю"])!)
    }
    func learned(_ before: String) -> String? {
        let result = PredictionDecision.evaluateUnified(before: before, after: "", startsAtFieldStart: true,
            trigger: .nextWord, index: WordCompletionIndex(words: ["пришлю"]), next: nil, personal: history)
        return result.rankResult?.decision.shownCandidate?.candidate.firstWord
    }
    check(learned("Завтра пришлю ") == "макет", "repeated exact pair should pass Hybrid without a corpus entry")
    check(learned("Сегодня пришлю ") == nil, "one-word rollup cannot override a longer context")

    func offered(_ before: String, _ word: String, _ probability: Double, first: Double? = nil,
                 model: String = "qwen3-0.6b-base", useMorph: Bool = true) -> Bool {
        let score = PredictionRanker.ModelScore.calibrated(meanLogProb: log(probability),
            firstContentTokenProb: first ?? probability, minTokenProb: first ?? probability,
            tokenCount: first == nil ? 1 : 3, modelID: model, task: .nextWord,
            confidenceThreshold: 0.65, profile: "calibrated-" + model)
        let row = makeNextWord(word: word, sources: [.localModel], modelScore: score)
        return PredictionRanker.rank(candidates: [row],
            context: .init(before: before, prefix: "", task: .nextWord),
            poolConfig: .calibrated, scoringConfig: .calibrated, utilityPolicy: .calibrated,
            morphology: useMorph ? morph : nil).decision.shownCandidate != nil
    }
    check(offered("Я хотел бы ", "узнать", 0.46), "wish + infinitive")
    check(offered("Мы хотели бы ", "обсудить", 0.51), "plural wish + another verb")
    check(offered("Не могли бы вы ", "помочь", 0.64, first: 0.27), "request across subject")
    check(offered("Не могли бы вы ", "помочь", 0.66, first: 0.27), "higher probability keeps supported word")
    check(!offered("Я хотел\nбы ", "узнать", 0.54), "no cross-line support")
    check(!offered("Я хотел бы ", "узнать больше", 0.54), "no support for unchecked extension")
    check(offered("Отправляю вам ", "письмо", 0.49, first: 0.08), "transferred object")
    check(offered("Я передам ему ", "документы", 0.54), "different recipient and verb")
    check(!offered("Я хотел бы ", "вы", 0.55), "pronoun instead of infinitive")
    check(!offered("Я хотел бы ", "узнать", 0.27), "weak token")
    check(!offered("Я хотел бы ", "узнать", 0.54, first: 0.01), "implausible first token")
    check(!offered("Я хотел бы ", "узнать", 0.54, useMorph: false), "missing morphology")
    check(!offered("Я хотел бы ", "узнать", 0.54, model: "qwen3-1.7b-base"), "other model")
    check(!offered("Я хотел. Бы ", "узнать", 0.54), "clause boundary")
    check(!offered("Мы сказали бы ", "сделать", 0.54), "unrelated governor")
    check(!offered("Отправляю вам ", "письма́", 0.49), "unknown form")
    check(!offered("Отправляю вам ", "погоду", 0.49), "unrelated object")
    check(!offered("Верю вам ", "письмо", 0.49), "unrelated verb")
}

// Exercise the shipped competing candidates, including high-frequency
// finite verbs after a pronoun and function words after a recipient.
do {
    let resources = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYBOOP_DATA_DIR"]
        ?? "Sources/Keyboop/Resources")
    let next = try NextWordIndex.load(in: resources)
    for (text, word, probability, first, tokens) in [
        ("Я хотел бы ", "узнать", 0.458, 0.458, 1),
        ("Не могли бы вы ", "помочь", 0.644, 0.273, 3),
        ("Отправляю вам ", "письмо", 0.50, 0.081, 4),
    ] {
        let score = PredictionRanker.ModelScore.calibrated(meanLogProb: log(probability),
            firstContentTokenProb: first, minTokenProb: first, tokenCount: tokens,
            modelID: "qwen3-0.6b-base", task: .nextWord, confidenceThreshold: 0.65,
            profile: "calibrated-qwen3-0.6b-base")
        let index = WordCompletionIndex(words: Set(text.lowercased().split(separator: " ").map(String.init)))
        let result = PredictionDecision.evaluateUnified(before: text, after: "", startsAtFieldStart: true,
            trigger: .nextWord, index: index, next: next, morphology: morph, modelCandidate: (word, score))
        check(result.rankResult?.decision.shownCandidate?.candidate.firstWord == word,
              "contextually supported word with bundled competitors: " + word)
    }
}

// A low-probability first token can only confirm a real corpus entry.
do {
    let resources = URL(fileURLWithPath: ProcessInfo.processInfo.environment["KEYBOOP_DATA_DIR"]
        ?? "Sources/Keyboop/Resources")
    let next = try NextWordIndex.load(in: resources)
    func matched(_ text: String, _ word: String, _ p: Double, dictionary: Bool = true,
                 model: String = "qwen3-0.6b-base", gap: Double? = nil) -> String? {
        let score = PredictionRanker.ModelScore.calibrated(meanLogProb: log(p),
            firstContentTokenProb: p, minTokenProb: p, tokenCount: 1, marginOverSecond: gap, modelID: model,
            task: .nextWord, confidenceThreshold: 0.65, profile: "calibrated-" + model)
        let index = WordCompletionIndex(words: Set(text.lowercased().split(separator: " ").map(String.init)))
        let result = PredictionDecision.evaluateUnified(before: text, after: "", startsAtFieldStart: true,
            trigger: .nextWord, index: index, next: dictionary ? next : nil, morphology: morph,
            modelCandidate: (word, score))
        return result.rankResult?.decision.shownCandidate?.candidate.firstWord
    }
    check(matched("Мы хотели бы ", "узнать", 0.182, gap: 1.11) == "узнать", "decisive infinitive")
    check(matched("Мы хотели бы ", "узнать", 0.182, gap: 0.2) == nil, "close alternative")
    check(matched("Мы хотели бы ", "узнать", 0.182) == nil, "missing margin")
    check(matched("Мы хотели бы ", "узнать", 0.182, model: "qwen3.5-0.8b-base", gap: 1.1) == nil, "profile boundary")
    check(matched("Мы сказали бы ", "узнать", 0.182, gap: 1.1) == nil, "different verb")
    check(matched("Мы хотели\nбы ", "узнать", 0.182, gap: 1.1) == nil, "different paragraph")
    check(matched("Можете прислать мне ", "ссылку", 0.277, gap: 1.07) == "ссылку", "transfer request")
    check(matched("Можете прислать мне ", "ссылка", 0.277, gap: 1.07) == nil, "wrong object case")
    check(matched("Вчера мы договорились о ", "встрече", 0.434, gap: 1.38) == "встрече", "prepositional object")
    check(matched("Вчера мы договорились о ", "встречу", 0.434, gap: 1.38) == nil, "wrong prepositional case")
    check(matched("Вчера мы договорились о ", "погоде", 0.434, gap: 1.38) == nil, "unrelated object")
    check(matched("У меня возник ", "вопрос", 0.081) == "вопрос", "noun supported by corpus and model")
    check(matched("Расскажите немного о ", "себе", 0.181) == "себе", "pronoun supported by pair")
    check(matched("У меня возник ", "вопрос", 0.081, dictionary: false) == nil, "weak solo")
    check(matched("У меня возник ", "вопрос", 0.03) == nil, "below evidence floor")
    check(matched("Расскажите немного о ", "себе", 0.181, model: "qwen3-1.7b-base") == nil,
          "other profiles cannot use weak model agreement")
    check(matched("У меня возник ", "проект", 0.15) == nil, "unlisted continuation")
}

print("PredictionRanker TDD suite: \(passedChecks) passed, \(failedChecks) failed")
if failedChecks > 0 {
    exit(1)
}
