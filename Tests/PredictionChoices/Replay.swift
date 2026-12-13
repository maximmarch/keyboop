import Foundation

struct ChoiceScore {
    var cases = 0, shown = 0, correctFirst = 0, correctThree = 0
    var potential = 0, negatives = 0, unwanted = 0
    var wrongFirst: Int { shown - correctFirst }
    var manualNet: Int { potential - cases }

    mutating func add(candidates: [String], expected: String) {
        precondition(candidates.count <= 3 && Set(candidates).count == candidates.count)
        cases += 1
        if expected.isEmpty { negatives += 1 }
        guard !candidates.isEmpty else { return }
        shown += 1
        if expected.isEmpty { unwanted += 1; return }
        guard let position = candidates.firstIndex(where: { candidate in
            !candidate.isEmpty && expected.hasPrefix(candidate)
                && expected.dropFirst(candidate.count).first?.isLetter != true
        }) else { return }
        if position == 0 { correctFirst += 1 }
        correctThree += 1
        potential += max(0, PredictionUsage.savedKeys(for: candidates[position]) - position)
    }
}

private struct Example: Decodable {
    let id, group, text: String
    let expectation: String?
}

func replayChoices() throws {
    let file = URL(fileURLWithPath: "Tests/PredictionEval/completion_holdout.json")
    let traces = try JSONDecoder().decode([Example].self, from: Data(contentsOf: file))
    let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    let data = LayoutData.shared
    precondition(data.isLoaded && traces.count == 60 && Set(traces.map(\.id)).count == 60)
    let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
    let next = try JSONDecoder().decode(NextWordIndex.self, from: Data(contentsOf: resources.appendingPathComponent("next_words.json")))
    for lang in ["ru", "en"] {
        var auto = ChoiceScore(), manual = ChoiceScore()
        var times: [UInt64] = []
        for row in traces where row.group.hasPrefix(lang + "-") {
            let parts = row.text.components(separatedBy: "|")
            precondition(parts.count == 2 && !parts[0].isEmpty && (row.expectation == "hide") == parts[1].isEmpty)
            let before = parts[0]
            let started = DispatchTime.now().uptimeNanoseconds
            let choice = PredictionDecision.resolve(before: before, after: "", startsAtFieldStart: true,
                                                    trigger: .completion(useContext: true), index: index, next: next)
            let options = PredictionAlternatives.suffixes(for: choice, before: before, startsAtFieldStart: true,
                                                          index: index, next: next)
            times.append(DispatchTime.now().uptimeNanoseconds - started)
            var automatic: [String] = []
            if case let .dictionary(_, suffix) = choice {
                automatic = [suffix]
                precondition(options.first == suffix, "cycling must preserve the initial dictionary choice")
            }
            auto.add(candidates: automatic, expected: parts[1])
            manual.add(candidates: options, expected: parts[1])
        }
        precondition(auto.cases == 30 && auto.negatives == 6)
        let p95 = Double(times.sorted()[times.count - times.count / 20 - 1]) / 1e6
        print(lang, "cases", auto.cases, "auto_shown", auto.shown, "auto_correct", auto.correctFirst,
              "auto_keys", auto.potential, "requested_shown", manual.shown, "top1", manual.correctFirst,
              "top3", manual.correctThree, "negative_shows", auto.unwanted, manual.unwanted,
              "keys_after_cycles", manual.potential, "keys_if_always_requested", manual.manualNet,
              "lookup_p95_ms", String(format: "%.3f", p95))
        precondition(manual.unwanted <= auto.unwanted && manual.correctThree >= auto.correctFirst)
    }
}
