import Foundation

// Previously opened v3 is a regression fixture. No holdout quality claim is made.
let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
let data = LayoutData.shared
precondition(data.isLoaded)
let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
let next = try NextWordIndex.load(in: resources)
let morph = RussianMorphology.load(from: resources.appendingPathComponent("morphology_ru_v1.json"))
let fixture = URL(fileURLWithPath: "Tests/PredictionEval/datasets/v3_holdout/holdout_v3_sealed.json")
let rows = try JSONDecoder().decode(V2Dataset.self, from: Data(contentsOf: fixture)).positions
let devFile = URL(fileURLWithPath: "Tests/PredictionEval/datasets/v2/dev.json")
let dev = try JSONDecoder().decode(V2Dataset.self, from: Data(contentsOf: devFile)).positions
let negatives = rows.filter { $0.abstainKind == .forbid } +
    dev.filter { $0.language == "ru" && $0.abstainKind == .forbid }
precondition(negatives.count == 64 + 44 && morph.isAvailable)
var failures = 0
for mode in [V2Policy.weightedModel, .unified, .hybridS2CompS4Next] {
    var calls = 0, shown = 0
    let query: V2ModelQuerier = { _, _, _ in
        calls += 1
        return V2ModelQueryResponse(suffix: "ответ", metrics: nil, latencyMS: 2, modelID: "qwen3-0.6b-base")
    }
    var config = V2PolicyConfig(mode: mode)
    config.pilotSafety = true
    func run(_ pos: V2Position) -> V2PositionEvaluation {
        PredictionV2Harness.evaluatePosition(pos, index: index, next: next, morphology: morph, config: config, modelQuerier: query)
    }
    for row in negatives {
        let r = run(row)
        if r.autoShown != nil { shown += 1 }
        if r.wouldQueryModel || r.autoShown != nil {
            print("Unexpected route", mode.rawValue, row.id, r.source)
            failures += 1
        }
    }
    print(mode.rawValue, "forbidden requests", calls, "shows", shown)
    failures += calls + shown
    // If the model is silently disabled the negative half alone would still pass.
    calls = 0
    for row in rows.filter({ $0.language == "ru" && $0.isPositive }).prefix(60) { _ = run(row) }
    if calls == 0 { print("No positive requests"); failures += 1 }
}
for name in ["legacy", "unified-ranker", "hybrid-s2comp-s4next"] {
    let configured = PredictionDecision.Policy.localCurrent(environment: ["KEYBOOP_PREDICTION_POLICY_MODE": name])
    var blockedFailures = 0
    for row in negatives where row.fieldContext?.blocksPrediction != true {
        let before = row.leftContext
        let trigger: PredictionDecision.Trigger = before.last == " " ? .nextWord : .completion(useContext: true)
        let policy = configured.resolved(for: trigger, before: before)
        let decision = PredictionDecision.evaluate(before: before, after: row.rightText ?? "",
            startsAtFieldStart: true, trigger: trigger, index: index, next: next,
            morphology: policy.mode == .unifiedRanker ? morph : nil, policy: policy,
            guards: .init(allowLocalModel: true, pilotSafety: true))
        if !decision.isForbidden { blockedFailures += 1 }
    }
    print("live", name, "unblocked", blockedFailures)
    failures += blockedFailures
}
exit(failures == 0 ? 0 : 1)
