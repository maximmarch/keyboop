import Foundation

/// Offline comparison. Only the two sides of the gap reach the predictor.
enum GapEvaluation {
    private struct Trace: Decodable {
        let id, group, text, rightText: String
        let expectation: String?
        let alternatives: [String]?
    }

    private struct Input: Hashable {
        let left, right: String

        var normalized: Self {
            func key(_ text: String) -> String {
                text.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            return Self(left: key(left), right: key(right))
        }
    }

    private struct Example {
        let input: Input
        let group: String
        let answers: [String]
    }

    private static func examples(_ url: URL) throws -> [Example] {
        let traces = try JSONDecoder().decode([Trace].self, from: Data(contentsOf: url))
        var ids = Set<String>()
        var inputs = Set<Input>()
        var result: [Example] = []
        var controls: [Example] = []
        guard (1...512).contains(traces.count) else { throw CocoaError(.fileReadCorruptFile) }
        for trace in traces {
            let parts = trace.text.components(separatedBy: "|")
            guard let lang = trace.group.split(separator: "-").first.map(String.init), ["ru", "en"].contains(lang),
                  !trace.id.isEmpty, ids.insert(trace.id).inserted, parts.count == 2,
                  (1...128).contains(parts[0].utf16.count), (1...96).contains(trace.rightText.utf16.count),
                  trace.expectation == nil || trace.expectation == "hide" || trace.expectation == "suggest",
                  (trace.expectation == "hide") == parts[1].isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            let input = Input(left: parts[0], right: trace.rightText)
            let answers = (parts[1].isEmpty ? [] : [parts[1]]) + (trace.alternatives ?? [])
            guard inputs.insert(input.normalized).inserted, answers.isEmpty == parts[1].isEmpty,
                  answers.allSatisfy({ $0.count <= 32 && WordCompletionIndex.isWord(WordCompletionIndex.key($0)) }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            result.append(Example(input: input, group: "language:" + lang, answers: answers))
            // Put the missing word back to test an ordinary caret move inside an intact sentence.
            if let answer = answers.first {
                let leading = input.left.last?.isWhitespace == true ? "" : " "
                let trailing = input.right.first?.isLetter == true ? " " : ""
                let filled = Input(left: input.left, right: leading + answer + trailing + input.right)
                if filled.right.utf16.count <= 96 {
                    controls.append(Example(input: filled, group: "adjacent:" + lang, answers: []))
                }
            }
        }
        return result + controls.filter { inputs.insert($0.input.normalized).inserted }
    }

    static func report(traces: URL, resources: URL) throws {
        let cases = try examples(traces)
        let decoder = JSONDecoder()
        let start = DispatchTime.now().uptimeNanoseconds
        let words = try decoder.decode([String: String].self,
            from: Data(contentsOf: resources.appendingPathComponent("infill_words.json")))
        let directLoad = DispatchTime.now().uptimeNanoseconds - start
        let next = try decoder.decode(NextWordIndex.self,
            from: Data(contentsOf: resources.appendingPathComponent("next_words.json")))
        let bothLoaded = DispatchTime.now().uptimeNanoseconds - start
        // Check how much of the lift depends on the hand-authored overrides merged by the importer.
        // Keep the original direct dictionary identical in every arm and ablate only the fallback.
        let manual = try decoder.decode([String: [String: String]].self,
            from: Data(contentsOf: URL(fileURLWithPath: "tools/next-word-phrases.json")))
        let automatic = NextWordIndex(one: next.one.filter { manual["one"]?[$0.key] == nil },
                                      two: next.two.filter { manual["two"]?[$0.key] == nil })
        let automaticWords = words.filter { manual["infill"]?[$0.key] == nil }

        enum Mode: String, CaseIterable { case dictionary, hybrid, automatic }
        func lookup(_ input: Input, mode: Mode) -> String? {
            guard let gap = PredictionPhrase.InfillContext(before: input.left, after: input.right) else { return nil }
            if let word = gap.dictionaryWord(in: words) { return word }
            guard mode != .dictionary else { return nil }
            return GapPrediction.word(in: gap, next: mode == .hybrid ? next : automatic,
                                      infill: mode == .hybrid ? words : automaticWords, startsAtFieldStart: true)
        }

        print("mode\tgroup\tcases\tnegative_cases\tshown\tcorrect\twrong_shows\tnegative_shows\tpotential_saved_keys\tlookup_p50_ms\tlookup_p95_ms\ttable_load_ms")
        let groups = Dictionary(grouping: cases, by: \.group)
        for group in groups.keys.sorted() {
            guard let rows = groups[group] else { continue }
            for mode in Mode.allCases {
                var shown = 0, correct = 0, negativeShows = 0, saved = 0
                var times: [UInt64] = []
                let expected = rows.map { lookup($0.input, mode: mode) }
                for (row, output) in zip(rows, expected) {
                    guard let output else { continue }
                    shown += 1
                    if row.answers.contains(output) {
                        correct += 1
                        saved += max(0, output.count - 1)
                    }
                    if row.answers.isEmpty { negativeShows += 1 }
                }
                for _ in 0..<30 {
                    for (row, answer) in zip(rows, expected) {
                        let start = DispatchTime.now().uptimeNanoseconds
                        let word = lookup(row.input, mode: mode)
                        times.append(DispatchTime.now().uptimeNanoseconds - start)
                        precondition(word == answer, "Nondeterministic gap decision")
                    }
                }
                times.sort()
                func ms(_ percentile: Int) -> String {
                    let ns = times[(times.count * percentile - 1) / 100]
                    return String(format: "%.3f", Double(ns) / 1_000_000)
                }
                let counts = [rows.count, rows.filter { $0.answers.isEmpty }.count, shown, correct,
                              shown - correct, negativeShows, saved]
                let load = mode == .dictionary ? directLoad : bothLoaded
                let loadMS = String(format: "%.3f", Double(load) / 1_000_000)
                let fields = ["gap-" + mode.rawValue, group] + counts.map(String.init) + [ms(50), ms(95), loadMS]
                print(fields.joined(separator: "\t"))
            }
        }
    }
}
