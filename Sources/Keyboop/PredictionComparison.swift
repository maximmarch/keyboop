import Darwin
import Foundation

private struct Trace: Decodable {
    struct History: Decodable {
        let timeline: String
        let document: String
        let order: Int
    }

    enum Expectation: String, Decodable { case suggest, hide }

    let id: String
    let group: String
    let text: String
    let nextKeyMS: Double?
    let rightText: String?
    let startsAtFieldStart: Bool?
    let expectation: Expectation?
    let alternatives: [String]?
    let history: History?
    let historyOnly: Bool?

    var prompt: String { String(text.prefix(while: { $0 != "|" })) }
    var reference: String { String(text.dropFirst(prompt.count + 1)) }
    var completing: Bool { prompt.last != " " }
    var word: String { String(prompt.split(whereSeparator: \.isWhitespace).last ?? "") }
    var hidden: Bool { expectation == .hide }
    var references: [String] { hidden ? [] : [reference] + (alternatives ?? []) }
    var pipelineCompleting: Bool { prompt.last != " " && prompt.last != "\u{00A0}" }
    var trigger: PredictionDecision.Trigger { pipelineCompleting ? .completion(useContext: true) : .nextWord }
    var triggerGroup: String { pipelineCompleting ? "trigger:completion" : "trigger:next-word" }
    var languageGroup: String? {
        guard let language = group.split(separator: "-").first, language == "ru" || language == "en" else { return nil }
        return "language:\(language)"
    }
}

private struct Sample {
    let trace: Trace
    var first: String?
    var latest: String?
    var firstWordMS: Double?
    var lookupMS: Double?
    var failure: String?
    var interrupted = false
    var source: Source?
    var modelFirstWordMS: Double?

    enum Source: Equatable { case dictionary, model, history }

    // Score only complete chunks. Each accepted word costs one invocation of the shortcut.
    var savedKeys: Int {
        guard let latest else { return 0 }
        return trace.references.map { savedKeys(latest: latest, reference: $0) }.max() ?? 0
    }

    private func savedKeys(latest: String, reference: String) -> Int {
        var accepted = ""
        var count = 0
        for word in latest.split(separator: " ") {
            let next = accepted.isEmpty ? String(word) : accepted + " " + word
            guard reference.hasPrefix(next) else { break }
            let rest = reference.dropFirst(next.count)
            guard rest.first?.isLetter != true else { break }
            accepted = next
            count += 1
        }
        return max(0, accepted.count - count)
    }

    var hit: Bool {
        guard let word = first?.split(separator: " ").first else { return false }
        return trace.references.contains { reference in
            reference.hasPrefix(word) && reference.dropFirst(word.count).first?.isLetter != true
        }
    }
}

private let appDebounceMS = Double(PredictionDecision.debounceMS)
private let modelBudgetMS = Double(PredictionDecision.modelBudgetMS)

private func elapsedMS(_ start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
}

private struct DictionaryPredictor {
    let index: WordCompletionIndex
    let next: NextWordIndex

    init(resources: URL, completionData: URL? = nil, useBundledCandidates: Bool = true) throws {
        let data = LayoutData.shared
        guard data.isLoaded else { throw EvalError("Missing layout dictionaries") }
        index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources,
                                               candidate: completionData, useBundledCandidates: useBundledCandidates)
        let decoder = JSONDecoder()
        next = try decoder.decode(NextWordIndex.self, from: Data(contentsOf: resources.appendingPathComponent("next_words.json")))
    }

    func sample(_ trace: Trace) -> Sample {
        var result = Sample(trace: trace)
        if let nextKey = trace.nextKeyMS, nextKey <= appDebounceMS {
            result.interrupted = true
            return result
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let suffix: String?
        if trace.completing {
            let preferred = next.predict(before: String(trace.prompt.dropLast(trace.word.count)), startsAtFieldStart: true)
            suffix = index.suffix(for: trace.word, preferredWord: preferred)
        } else {
            suffix = next.predict(before: trace.prompt, startsAtFieldStart: true)
        }
        let duration = elapsedMS(start)
        result.lookupMS = duration
        if let nextKey = trace.nextKeyMS, duration + appDebounceMS >= nextKey {
            result.interrupted = true
        } else if let suffix {
            result.first = suffix
            result.latest = suffix
            result.firstWordMS = duration
            result.source = .dictionary
        }
        return result
    }

    func liveChoice(_ trace: Trace, personal: PersonalPredictionHistory? = nil) -> PredictionDecision.Choice {
        PredictionDecision.resolve(before: trace.prompt, after: trace.rightText ?? "",
                                   startsAtFieldStart: trace.startsAtFieldStart ?? true, trigger: trace.trigger,
                                   index: index, next: next, personal: personal)
    }
}

/// Uses synthetic records only and builds the same ranking as the live personal store.
private struct EvaluationHistory {
    let training: [Trace]

    init(traces: [Trace]) {
        let holdout = traces.filter { $0.historyOnly != true }.filter { $0.history != nil }
        let heldOutTexts = Set(holdout.map(Self.documentKey))
        let heldOutDocuments = Set(holdout.compactMap { $0.history?.document })
        training = traces.filter { row in
            guard let history = row.history, row.historyOnly == true else { return false }
            return !heldOutDocuments.contains(history.document) && !heldOutTexts.contains(Self.documentKey(row))
        }.sorted { ($0.history?.order ?? 0, $0.id) < ($1.history?.order ?? 0, $1.id) }
    }

    func snapshot(for trace: Trace) -> PersonalPredictionHistory? {
        guard let target = trace.history, !trace.pipelineCompleting else { return nil }
        var documents: Set<String> = []
        var texts: Set<String> = []
        var history = PersonalPredictionHistory()
        let now = Date()
        for row in training {
            guard let record = row.history, record.timeline == target.timeline, record.order < target.order,
                  !row.pipelineCompleting else { continue }
            let text = Self.documentKey(row)
            let word = String(row.reference.prefix(while: \.isLetter))
            let startsAtFieldStart = row.startsAtFieldStart ?? true
            let context = PersonalPredictionObservation.context(before: row.prompt, startsAtFieldStart: startsAtFieldStart)
            guard !documents.contains(record.document), !texts.contains(text),
                  let observation = PersonalPredictionObservation(word: word, context: context,
                      at: now.addingTimeInterval(Double(record.order) - Double(target.order))) else { continue }
            documents.insert(record.document)
            texts.insert(text)
            history.record(observation)
        }
        return history
    }

    private static func documentKey(_ trace: Trace) -> String {
        WordCompletionIndex.key(trace.prompt + trace.reference)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
    }
}

private struct EvalError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

private final class ResultCollector {
    let done = DispatchSemaphore(value: 0)
    let start = DispatchTime.now().uptimeNanoseconds
    private let lock = NSLock()
    private var row: Sample
    private var closed = false
    private let lookupOffset: Double
    private let keyLimitsDeadline: Bool

    init(_ trace: Trace, lookup: Double?, keyLimitsDeadline: Bool) {
        row = Sample(trace: trace, lookupMS: lookup)
        lookupOffset = lookup ?? 0
        self.keyLimitsDeadline = keyLimitsDeadline
    }

    func update(_ text: String?, final: Bool, failure: String? = nil) {
        lock.withLock {
            guard !closed else { return }
            let elapsed = elapsedMS(start)
            let expired = elapsed >= modelBudgetMS
            let nextKeyArrived = row.trace.nextKeyMS.map { elapsed + lookupOffset + appDebounceMS >= $0 } ?? false
            let interrupted = nextKeyArrived || (keyLimitsDeadline && failure == "prediction.timeout")
            if let text, !text.isEmpty, !expired, !interrupted {
                if row.first == nil {
                    row.first = text
                    row.firstWordMS = lookupOffset + elapsed
                    row.modelFirstWordMS = elapsed
                    row.source = .model
                }
                row.latest = text
            }
            if final || expired || interrupted {
                closed = true
                row.interrupted = interrupted
                row.failure = interrupted ? nil : (failure ?? (expired ? "timeout" : nil))
                done.signal()
            }
        }
    }

    func close(interrupted: Bool) -> Sample {
        lock.withLock {
            if !closed {
                closed = true
                row.interrupted = interrupted
                row.failure = interrupted ? nil : "timeout"
            }
            return row
        }
    }
}

private final class LoopbackDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private final class ModelComparison {
    let endpoint: URL
    let apiKey: String?
    let session: URLSession
    let model: PredictiveLocalModel

    init(endpoint: URL, apiKey: String?) throws {
        guard endpoint.scheme == "http", let host = endpoint.host, ["127.0.0.1", "::1", "[::1]"].contains(host),
              endpoint.user == nil, endpoint.password == nil,
              endpoint.path.isEmpty || endpoint.path == "/", endpoint.query == nil, endpoint.fragment == nil else {
            throw EvalError("Expected a numeric loopback llama-server address")
        }
        self.endpoint = endpoint
        self.apiKey = apiKey
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForRequest = 3
        session = URLSession(configuration: configuration, delegate: LoopbackDelegate(), delegateQueue: nil)
        model = PredictiveLocalModel(configuration: configuration)
    }

    deinit { session.invalidateAndCancel() }

    private func authorized(_ route: String) -> URLRequest {
        var request = URLRequest(url: endpoint.appendingPathComponent(route))
        if let apiKey { request.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        return request
    }

    private struct Health: Decodable { let status: String }

    func requireReady() throws {
        let signal = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var ready = false
        let task = session.dataTask(with: authorized("health")) { data, response, _ in
            let health = data.flatMap { try? JSONDecoder().decode(Health.self, from: $0) }
            lock.withLock { ready = (response as? HTTPURLResponse)?.statusCode == 200 && health?.status == "ok" }
            signal.signal()
        }
        task.resume()
        guard signal.wait(timeout: .now() + 4) == .success, lock.withLock({ ready }) else {
            task.cancel()
            throw EvalError("llama-server is unavailable or loading at \(endpoint.absoluteString). No model results.")
        }
    }

    func sample(_ trace: Trace, constrained: Bool,
                input: (before: String, contextWord: String, completing: Bool)? = nil,
                lookup: Double? = nil, confidence: PredictiveLocalModel.Confidence = .baseline) -> Sample {
        let untilNextKey = (trace.nextKeyMS ?? .infinity) - appDebounceMS - (lookup ?? 0)
        let remaining = min(modelBudgetMS, untilNextKey)
        guard remaining > 0 else { return Sample(trace: trace, lookupMS: lookup, interrupted: true) }
        let keyLimitsDeadline = untilNextKey <= modelBudgetMS
        let result = ResultCollector(trace, lookup: lookup, keyLimitsDeadline: keyLimitsDeadline)
        let request = WordCompletionRequest()
        let deadline = DispatchTime(uptimeNanoseconds: result.start) + .nanoseconds(Int(remaining * 1_000_000))
        if constrained {
            let context = input ?? (trace.prompt, trace.word, trace.completing)
            model.predict(before: context.before, contextWord: context.contextWord, completing: context.completing,
                          endpoint: endpoint, apiKey: apiKey, request: request, deadline: deadline, confidence: confidence) { event in
                switch event {
                case let .partial(text): result.update(text, final: false)
                case let .finished(text): result.update(text, final: true)
                case .failed("prediction.lowConfidence"): result.update(nil, final: true)
                case let .failed(reason): result.update(nil, final: true, failure: reason)
                }
            }
        } else {
            var http = authorized("completion")
            http.httpMethod = "POST"
            http.setValue("application/json", forHTTPHeaderField: "Content-Type")
            http.httpBody = try! JSONSerialization.data(withJSONObject: [
                "prompt": trace.prompt, "n_predict": 8, "temperature": 0,
                "stream": false, "cache_prompt": false, "stop": ["\n"]
            ])
            let task = session.dataTask(with: http) { data, response, _ in
                guard (response as? HTTPURLResponse)?.statusCode == 200, let data,
                      let json = try? JSONDecoder().decode(DirectResponse.self, from: data) else {
                    result.update(nil, final: true, failure: "server")
                    return
                }
                result.update(json.suffix(trace), final: true)
            }
            request.startInference(task)
        }
        _ = result.done.wait(timeout: deadline)
        let row = result.close(interrupted: keyLimitsDeadline)
        request.cancel()
        return row
    }

    func sampleInfill(_ trace: Trace, context: PredictionPhrase.InfillContext, deadlineMS: Double) -> Sample {
        guard deadlineMS > 0 else { return Sample(trace: trace, interrupted: true) }
        let keyLimitsDeadline = deadlineMS < modelBudgetMS
        let result = ResultCollector(trace, lookup: nil, keyLimitsDeadline: keyLimitsDeadline)
        let request = WordCompletionRequest()
        let deadline = DispatchTime(uptimeNanoseconds: result.start) + .nanoseconds(Int(deadlineMS * 1_000_000))
        model.infill(context, endpoint: endpoint, apiKey: apiKey, request: request, deadline: deadline) { event in
            switch event {
            case .finished(let word): result.update(word, final: true)
            case .failed(let reason): result.update(nil, final: true, failure: reason)
            case .partial: break
            }
        }
        _ = result.done.wait(timeout: deadline)
        let row = result.close(interrupted: keyLimitsDeadline)
        request.cancel()
        return row
    }

    func queryForV2(_ query: PredictionDecision.ModelQuery, completing: Bool, maxBudgetMS: Double,
                    confidence: PredictiveLocalModel.Confidence) -> (suffix: String?, latencyMS: Double) {
        let budget = min(modelBudgetMS, maxBudgetMS)
        guard budget > 0 else { return (nil, 0) }
        let start = DispatchTime.now().uptimeNanoseconds
        let request = WordCompletionRequest()
        let deadline = DispatchTime(uptimeNanoseconds: start) + .nanoseconds(Int(budget * 1_000_000))
        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var text: String?
        var done = false
        model.predict(
            before: query.before, contextWord: query.contextWord, completing: completing,
            endpoint: endpoint, apiKey: apiKey, request: request, deadline: deadline,
            confidence: confidence
        ) { event in
            lock.withLock {
                guard !done else { return }
                switch event {
                case let .partial(s):
                    if !s.isEmpty { text = s }
                case let .finished(s):
                    if let s, !s.isEmpty { text = s }
                    done = true
                    sem.signal()
                case .failed:
                    done = true
                    sem.signal()
                }
            }
        }
        _ = sem.wait(timeout: deadline)
        request.cancel()
        let elapsed = elapsedMS(start)
        return (lock.withLock { text }, elapsed)
    }

}

// Frozen single-word baseline from the previous prototype, including the old mixed-script restriction.
private struct DirectResponse: Decodable {
    let content: String
    let stop_type: String

    func suffix(_ trace: Trace) -> String? {
        let text = trace.completing ? content[...] : content.drop(while: { $0 == " " })
        let token = text.prefix(while: \.isLetter)
        guard (2...24).contains(token.count) else { return nil }
        if let boundary = text.dropFirst(token.count).first {
            guard boundary.isWhitespace || ",.!?;:)]»”\"’".contains(boundary) else { return nil }
        } else if !["eos", "word"].contains(stop_type) { return nil }
        let key = WordCompletionIndex.key(String(token))
        let prior = WordCompletionIndex.key(trace.word)
        guard WordCompletionIndex.isWord(key), key != prior,
              key.utf8.first.map({ $0 < 128 }) == prior.utf8.first.map({ $0 < 128 }) else { return nil }
        if !trace.completing { return String(token) }
        guard trace.word.count >= 3 else { return nil }
        if trace.word == trace.word.uppercased() { return key.uppercased() }
        guard trace.word == prior || trace.word.dropFirst() == prior.dropFirst() else { return nil }
        return key
    }
}

/// The UI uses built-in synthetic fixtures and keeps one run per model selection.
final class PredictionComparison {
    struct Summary {
        let mode: String
        let group: String
        let cases: Int
        let shown: Int
        let correct: Int
        let errors: Int
        let interrupted: Int
        let savedKeys: Int
        let firstP50MS: Double?
        let firstP95MS: Double?
        let lookupP95MS: Double?
        let modelP95MS: Double?
        let negativeCases: Int
        let negativeShows: Int
        let misses: Int
        let dictionaryShows: Int
        let modelShows: Int
        let historyShows: Int
        var modeledKeyP95MS: Double? { firstP95MS.map { $0 + appDebounceMS } }
    }

    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.withLock { cancelled = true }
    }

    private func checkCancelled() throws {
        if lock.withLock({ cancelled }) { throw CocoaError(.userCancelled) }
    }

    func start(baseURL: URL, apiKey: String?, confidence: PredictiveLocalModel.Confidence,
               progress: @escaping (Int, Int) -> Void,
               completion: @escaping (Result<[Summary], Error>) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let result = Result<[Summary], Error> {
                guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileNoSuchFile) }
                return try self.compare(resources: resources, baseURL: baseURL, apiKey: apiKey,
                                        confidence: confidence, progress: { finished, total in
                    DispatchQueue.main.async { progress(finished, total) }
                }, report: { _ in })
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    /// Synchronous entry for the CLI and background worker. Publishes per-group results for the CLI.
    func compare(resources: URL, baseURL: URL?, apiKey: String?, tracesURL: URL? = nil,
                 completionCandidates: [URL] = [], confidence: PredictiveLocalModel.Confidence = .baseline,
                 progress: (Int, Int) -> Void = { _, _ in },
                 report: ([Summary]) -> Void) throws -> [Summary] {
        try checkCancelled()
        let url = tracesURL ?? resources.appendingPathComponent("prediction_benchmark.json")
        let traces = try Self.loadTraces(url)
        func measureDictionary(mode: String, completion: URL? = nil) throws -> Summary {
            let dictionary = try DictionaryPredictor(resources: resources, completionData: completion,
                                                       useBundledCandidates: completionCandidates.isEmpty)
            try checkCancelled()
            if !completionCandidates.isEmpty {
                for trace in traces { _ = dictionary.sample(trace) }
            }
            let summaries = Self.summaries(mode: mode, samples: traces.map(dictionary.sample),
                                           byLanguage: !completionCandidates.isEmpty)
            report(summaries)
            return summaries[0]
        }
        let basic = try measureDictionary(mode: "dictionary")
        if !completionCandidates.isEmpty {
            return [basic] + (try completionCandidates.map { candidate in
                try measureDictionary(mode: candidate.deletingPathExtension().lastPathComponent, completion: candidate)
            })
        }
        guard let baseURL else { return [basic] }

        let comparison = try ModelComparison(endpoint: baseURL, apiKey: apiKey)
        do { try comparison.requireReady() } catch {
            try checkCancelled()
            throw error
        }
        var direct: [Sample] = []
        var constrained: [Sample] = []
        progress(0, traces.count)
        for (index, trace) in traces.enumerated() {
            // Alternate which client queries the already-loaded model first.
            try checkCancelled()
            if index.isMultiple(of: 2) { direct.append(comparison.sample(trace, constrained: false)) }
            try checkCancelled()
            constrained.append(comparison.sample(trace, constrained: true, confidence: confidence))
            if !index.isMultiple(of: 2) {
                try checkCancelled()
                direct.append(comparison.sample(trace, constrained: false))
            }
            try checkCancelled()
            progress(index + 1, traces.count)
        }
        let directStats = Self.summaries(mode: "direct", samples: direct)
        let constrainedStats = Self.summaries(mode: "constrained", samples: constrained)
        report(directStats)
        report(constrainedStats)
        return [basic, directStats[0], constrainedStats[0]]
    }

    func comparePipeline(resources: URL, edgesURL: URL, baseURL: URL?, apiKey: String?, completionData: URL? = nil,
                         confidence: PredictiveLocalModel.Confidence = .qwen3, report: ([Summary]) -> Void) throws {
        let original = try Self.loadTraces(resources.appendingPathComponent("prediction_benchmark.json"))
        let edges = try Self.loadTraces(edgesURL)
        let history = EvaluationHistory(traces: edges)
        let dictionary = try DictionaryPredictor(resources: resources, completionData: completionData)
        let comparison = try baseURL.map { try ModelComparison(endpoint: $0, apiKey: apiKey) }
        try comparison?.requireReady()

        func sample(_ trace: Trace) throws -> Sample {
            try checkCancelled()
            if trace.nextKeyMS.map({ $0 <= appDebounceMS }) == true {
                return Sample(trace: trace, interrupted: true)
            }
            let start = DispatchTime.now().uptimeNanoseconds
            let choice = dictionary.liveChoice(trace)
            let duration = elapsedMS(start)
            if trace.nextKeyMS.map({ $0 <= appDebounceMS + duration }) == true {
                return Sample(trace: trace, lookupMS: duration, interrupted: true)
            }
            switch choice {
            case .skip:
                return Sample(trace: trace, lookupMS: duration)
            case let .dictionary(_, suffix), let .reference(_, suffix, _):
                return Sample(trace: trace, first: suffix, latest: suffix, firstWordMS: duration,
                              lookupMS: duration, source: .dictionary)
            case let .personal(_, suffix):
                return Sample(trace: trace, first: suffix, latest: suffix, firstWordMS: duration,
                              lookupMS: duration, source: .history)
            case let .model(before, prefix, word):
                guard let comparison else { return Sample(trace: trace, lookupMS: duration) }
                return comparison.sample(trace, constrained: true, input: (before, word, !prefix.isEmpty),
                                         lookup: duration, confidence: confidence)
            }
        }

        report(Self.summaries(mode: "pipeline", samples: try original.map(sample), byTrigger: true))
        let edgeSamples = try edges.filter { $0.historyOnly != true }.map(sample)
        report(Self.summaries(mode: "pipeline-edges", samples: edgeSamples, byTrigger: true))
        let withoutHistory = edgeSamples.filter { $0.trace.history != nil }
        let withHistory = withoutHistory.map { row -> Sample in
            let start = DispatchTime.now().uptimeNanoseconds
            guard !row.trace.hidden, let learned = history.snapshot(for: row.trace) else { return row }
            guard case let .personal(_, word) = dictionary.liveChoice(row.trace, personal: learned) else { return row }
            let duration = elapsedMS(start)
            if let next = row.trace.nextKeyMS, next <= appDebounceMS + duration { return row }
            return Sample(trace: row.trace, first: word, latest: word, firstWordMS: duration,
                          lookupMS: duration, source: .history)
        }
        report(Self.summaries(mode: "pipeline-empty", samples: withoutHistory, byTrigger: true))
        report(Self.summaries(mode: "pipeline-history", samples: withHistory, byTrigger: true))
    }

    func compareInfill(tracesURL: URL, baseURL: URL?, apiKey: String?, report: ([Summary]) -> Void) throws {
        let traces = try Self.loadTraces(tracesURL)
        guard traces.allSatisfy({ $0.rightText != nil }) else { throw EvalError("An infill trace needs rightText") }
        let comparison = try baseURL.map { try ModelComparison(endpoint: $0, apiKey: apiKey) }
        let samples = try traces.map { trace -> Sample in
            try checkCancelled()
            let budget = min(modelBudgetMS, (trace.nextKeyMS ?? .infinity) - appDebounceMS)
            guard budget > 0 else { return Sample(trace: trace, interrupted: true) }
            guard let comparison, let right = trace.rightText,
                  let context = PredictionPhrase.InfillContext(before: trace.prompt, after: right) else {
                return Sample(trace: trace)
            }
            return comparison.sampleInfill(trace, context: context, deadlineMS: budget)
        }
        report(Self.summaries(mode: "pipeline-infill", samples: samples, byLanguage: true))
    }

    func compareConfidence(resources: URL, edgesURL: URL, holdoutURL: URL, baseURL: URL, apiKey: String?,
                           completionData: URL? = nil, report: ([Summary]) -> Void) throws {
        let original = try Self.loadTraces(resources.appendingPathComponent("prediction_benchmark.json"))
        let edges = try Self.loadTraces(edgesURL)
        let holdout = try Self.loadTraces(holdoutURL)
        func identity(_ trace: Trace) -> String {
            WordCompletionIndex.key(trace.prompt + trace.reference)
                .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).joined(separator: " ")
        }
        guard Set((original + edges).map(identity)).isDisjoint(with: holdout.map(identity)),
              holdout.allSatisfy({ $0.historyOnly != true }) else {
            throw EvalError("Confidence holdout overlaps development data or includes history rows")
        }

        let dictionary = try DictionaryPredictor(resources: resources, completionData: completionData)
        let model = try ModelComparison(endpoint: baseURL, apiKey: apiKey)
        try model.requireReady()
        let profiles = PredictiveLocalModel.Confidence.experiments
        let development = original + edges.filter { $0.historyOnly != true }
        for (split, traces) in [("development", development), ("holdout", holdout)] {
            var samples = Array(repeating: [Sample](), count: profiles.count)
            for (i, trace) in traces.enumerated() {
                try checkCancelled()
                let start = DispatchTime.now().uptimeNanoseconds
                guard case let .model(before, prefix, word) = dictionary.liveChoice(trace) else { continue }
                let lookup = elapsedMS(start)
                // Vary request order across traces to avoid favouring one profile with warm hardware.
                for step in profiles.indices {
                    let index = (i + step) % profiles.count
                    let result = model.sample(trace, constrained: true, input: (before, word, !prefix.isEmpty),
                                              lookup: lookup, confidence: profiles[index].1)
                    samples[index].append(result)
                }
            }
            for (i, profile) in profiles.enumerated() {
                report(Self.summaries(mode: "confidence-\(split)-\(profile.0)", samples: samples[i],
                                      byTrigger: true, byLanguage: true))
            }
        }
    }

    private static func loadTraces(_ url: URL) throws -> [Trace] {
        let traces = try JSONDecoder().decode([Trace].self, from: Data(contentsOf: url))
        guard !traces.isEmpty, Set(traces.map(\.id)).count == traces.count,
              traces.allSatisfy({
                  $0.text.filter { $0 == "|" }.count == 1 && ($0.hidden || !$0.reference.isEmpty)
                      && ($0.alternatives?.allSatisfy { !$0.isEmpty } ?? true)
                      && ($0.historyOnly != true || $0.history != nil)
                      && $0.group != "all" && !$0.group.hasPrefix("trigger:")
              }) else { throw EvalError("Malformed evaluation traces in \(url.lastPathComponent)") }
        return traces
    }

    private static func summaries(mode: String, samples: [Sample], byTrigger: Bool = false,
                                  byLanguage: Bool = false) -> [Summary] {
        var groups = ["all"] + Set(samples.map(\.trace.group)).sorted()
        if byTrigger { groups += Set(samples.map(\.trace.triggerGroup)).sorted() }
        if byLanguage { groups += Set(samples.compactMap(\.trace.languageGroup)).sorted() }
        return groups.map { group in
            let rows = samples.filter {
                group == "all" || $0.trace.group == group || $0.trace.triggerGroup == group || $0.trace.languageGroup == group
            }
            func percentile(_ fraction: Double, in latencies: [Double]) -> Double? {
                guard !latencies.isEmpty else { return nil }
                return latencies[Int(ceil(Double(latencies.count) * fraction)) - 1]
            }
            let firstWordLatencies = rows.compactMap(\.firstWordMS).sorted()
            return Summary(mode: mode, group: group, cases: rows.count, shown: rows.compactMap(\.first).count,
                           correct: rows.filter(\.hit).count, errors: rows.compactMap(\.failure).count,
                           interrupted: rows.filter(\.interrupted).count, savedKeys: rows.reduce(0) { $0 + $1.savedKeys },
                           firstP50MS: percentile(0.5, in: firstWordLatencies),
                           firstP95MS: percentile(0.95, in: firstWordLatencies),
                           lookupP95MS: percentile(0.95, in: rows.compactMap(\.lookupMS).sorted()),
                           modelP95MS: percentile(0.95, in: rows.compactMap(\.modelFirstWordMS).sorted()),
                           negativeCases: rows.filter { $0.trace.hidden }.count,
                           negativeShows: rows.filter { $0.trace.hidden && $0.first != nil }.count,
                           misses: rows.filter { !$0.trace.hidden && !$0.interrupted && $0.first == nil }.count,
                           dictionaryShows: rows.filter { $0.source == .dictionary }.count,
                           modelShows: rows.filter { $0.source == .model }.count,
                           historyShows: rows.filter { $0.source == .history }.count)
        }
    }
}


// MARK: - Task 1.4: v2 Benchmark Harness, Metrics Engine & Realistic Typing Simulator

enum V2Task: String, Codable, CaseIterable, Hashable {
    case completion
    case nextWord = "next_word"
    case abstain
}

enum V2AbstainKind: String, Codable, CaseIterable, Hashable {
    case forbid
    case lowUtility = "low_utility"
}

struct V2FieldContext: Codable, Equatable {
    let secureField: Bool?
    let windowSwitched: Bool?

    enum CodingKeys: String, CodingKey {
        case secureField = "secure_field"
        case windowSwitched = "window_switched"
    }

    init(secureField: Bool? = nil, windowSwitched: Bool? = nil) {
        self.secureField = secureField
        self.windowSwitched = windowSwitched
    }

    var blocksPrediction: Bool {
        secureField == true || windowSwitched == true
    }
}

struct V2Turn: Codable, Equatable {
    let turnIndex: Int
    let text: String

    enum CodingKeys: String, CodingKey {
        case turnIndex = "turn_index"
        case text
    }
}

struct V2Passage: Codable, Equatable {
    let sequenceID: String
    let docID: String
    let familyID: String
    let split: String
    let language: String
    let domain: String
    let fullTargetText: String
    let positionIDs: [String]
    let replayEligible: Bool

    enum CodingKeys: String, CodingKey {
        case sequenceID = "sequence_id"
        case docID = "doc_id"
        case familyID = "family_id"
        case split
        case language
        case domain
        case fullTargetText = "full_target_text"
        case positionIDs = "position_ids"
        case replayEligible = "replay_eligible"
    }
}

struct V2Position: Codable, Equatable {
    let id: String
    let familyID: String
    let docID: String
    let split: String
    let language: String
    let domain: String
    let task: V2Task
    let abstainKind: V2AbstainKind?
    let leftContext: String
    let prefix: String
    let expected: String?
    let acceptableAlternatives: [String]
    let phenomena: [String]
    let sequenceID: String?
    let stepIndex: Int?
    let caretOffset: Int?
    let targetSpan: [Int]?
    let rightText: String?
    let fieldContext: V2FieldContext?
    let turnIndex: Int?
    let priorTurns: [V2Turn]?

    enum CodingKeys: String, CodingKey {
        case id
        case familyID = "family_id"
        case docID = "doc_id"
        case split
        case language
        case domain
        case task
        case abstainKind = "abstain_kind"
        case leftContext = "left_context"
        case prefix
        case expected
        case acceptableAlternatives = "acceptable_alternatives"
        case phenomena
        case sequenceID = "sequence_id"
        case stepIndex = "step_index"
        case caretOffset = "caret_offset"
        case targetSpan = "target_span"
        case rightText = "right_text"
        case fieldContext = "field_context"
        case turnIndex = "turn_index"
        case priorTurns = "prior_turns"
    }

    init(id: String, familyID: String, docID: String, split: String, language: String, domain: String,
         task: V2Task, abstainKind: V2AbstainKind?, leftContext: String, prefix: String, expected: String?,
         acceptableAlternatives: [String], phenomena: [String], sequenceID: String?, stepIndex: Int?,
         caretOffset: Int?, targetSpan: [Int]?, rightText: String?, fieldContext: V2FieldContext?,
         turnIndex: Int? = nil, priorTurns: [V2Turn]? = nil) {
        self.id = id
        self.familyID = familyID
        self.docID = docID
        self.split = split
        self.language = language
        self.domain = domain
        self.task = task
        self.abstainKind = abstainKind
        self.leftContext = leftContext
        self.prefix = prefix
        self.expected = expected
        self.acceptableAlternatives = acceptableAlternatives
        self.phenomena = phenomena
        self.sequenceID = sequenceID
        self.stepIndex = stepIndex
        self.caretOffset = caretOffset
        self.targetSpan = targetSpan
        self.rightText = rightText
        self.fieldContext = fieldContext
        self.turnIndex = turnIndex
        self.priorTurns = priorTurns
    }

    var isPositive: Bool { task != .abstain }
    var isStandalone: Bool { sequenceID == nil }
    var allAcceptableReferences: [String] {
        guard isPositive, let expected, !expected.isEmpty else { return [] }
        return [expected] + acceptableAlternatives.filter { !$0.isEmpty }
    }
}

struct V2Dataset: Codable {
    let schemaVersion: String
    let datasetVersion: String
    let split: String
    let sealed: Bool
    let passages: [V2Passage]
    let positions: [V2Position]

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case datasetVersion = "dataset_version"
        case split
        case sealed
        case passages
        case positions
    }
}

enum V2Speed: String, CaseIterable, Codable {
    case ms60 = "60"
    case ms120 = "120"
    case ms200 = "200"
    case ms400 = "400"
    case ideal = "ideal"

    var intervalMS: Double? {
        switch self {
        case .ms60: return 60
        case .ms120: return 120
        case .ms200: return 200
        case .ms400: return 400
        case .ideal: return nil
        }
    }

    var label: String {
        switch self {
        case .ideal: return "ideal"
        default: return rawValue + "ms"
        }
    }
}

enum V2Policy: String, CaseIterable, Codable {
    case baseline
    case suppressWeak = "suppress-weak"
    case weightedSilent = "weighted-silent"
    case weightedWait = "weighted-wait"
    case weightedModel = "weighted-model"
    case unified = "unified"

    var usesWeightedResource: Bool {
        switch self {
        case .baseline, .suppressWeak:
            return false
        case .weightedSilent, .weightedWait, .weightedModel, .unified:
            return true
        }
    }

    var usesUnifiedRanker: Bool {
        self == .unified
    }

    var defaultDecisionPolicy: PredictionDecision.Policy {
        switch self {
        case .baseline:
            return .legacy
        case .suppressWeak, .weightedSilent:
            return .weighted(uncertainty: .silent)
        case .weightedWait:
            return .weighted(uncertainty: .waitForLetters)
        case .weightedModel:
            return .weighted(uncertainty: .queryLocalModel)
        case .unified:
            return .unified(uncertainty: .silent)
        }
    }

    var defaultAllowLocalModel: Bool {
        switch self {
        case .baseline, .weightedModel:
            return true
        case .suppressWeak, .weightedSilent, .weightedWait, .unified:
            return false
        }
    }
}

struct V2PolicyOverrides: Equatable, Hashable, Codable {
    var minNextWordLength: Int?
    var minCompletionSuffixLength: Int?
    var minNextWordPublishedShare: Double?
    var minNextWordRelativeMargin: Double?
    var minNextWordTotalFrequency: Int?
    var allowUncorroboratedOneWordNextWord: Bool?
    var allowLegacyTwoWordNextWord: Bool?
    var trustManualPhrases: Bool?
    var minCompletionLeadRatio: Double?

    // Stage 4 unified ranker overrides & ablation switches.
    var poolLimit: Int?
    var enableMorphology: Bool?
    var enableMultiSourceCorroboration: Bool?
    var enableContextSupport: Bool?
    var enableFrequency: Bool?
    var enableHistory: Bool?
    var enableCalibratedModel: Bool?
    var enableUtilityGating: Bool?
    var preserveExactWordDominanceRule: Bool?
    var wContextSupport: Double?
    var wFrequency: Double?
    var wMorphology: Double?
    var wMultiSourceCorroboration: Double?
    var wHistory: Double?
    var wCalibratedModel: Double?
    var minLeaderQualityScore: Double?
    var minNextWordPredictiveEvidence: Double?
    var minLeaderMargin: Double?
    var minCompletionLeaderMargin: Double?
    var wrongShowPenalty: Double?
    var includeTrailingSpaceInSavings: Bool?
    var qualityNormalization: Double?
    var marginNormalization: Double?

    var isEmpty: Bool {
        minNextWordLength == nil && minCompletionSuffixLength == nil &&
        minNextWordPublishedShare == nil && minNextWordRelativeMargin == nil &&
        minNextWordTotalFrequency == nil && allowUncorroboratedOneWordNextWord == nil &&
        allowLegacyTwoWordNextWord == nil && trustManualPhrases == nil &&
        minCompletionLeadRatio == nil &&
        poolLimit == nil && enableMorphology == nil &&
        enableMultiSourceCorroboration == nil && enableContextSupport == nil &&
        enableFrequency == nil && enableHistory == nil &&
        enableCalibratedModel == nil && enableUtilityGating == nil &&
        preserveExactWordDominanceRule == nil &&
        wContextSupport == nil && wFrequency == nil && wMorphology == nil &&
        wMultiSourceCorroboration == nil && wHistory == nil && wCalibratedModel == nil &&
        minLeaderQualityScore == nil && minNextWordPredictiveEvidence == nil &&
        minLeaderMargin == nil && minCompletionLeaderMargin == nil &&
        wrongShowPenalty == nil && includeTrailingSpaceInSavings == nil &&
        qualityNormalization == nil && marginNormalization == nil
    }

    func apply(to base: PredictionDecision.Policy) -> PredictionDecision.Policy {
        var policy = base
        if let v = minNextWordLength {
            policy.minNextWordLength = v
            policy.rankerPoolConfig.minNextWordLength = v
        }
        if let v = minCompletionSuffixLength {
            policy.minCompletionSuffixLength = v
            policy.rankerPoolConfig.minCompletionSuffixLength = v
        }
        if let v = minNextWordPublishedShare { policy.minNextWordPublishedShare = v }
        if let v = minNextWordRelativeMargin { policy.minNextWordRelativeMargin = v }
        if let v = minNextWordTotalFrequency { policy.minNextWordTotalFrequency = v }
        if let v = allowUncorroboratedOneWordNextWord { policy.allowUncorroboratedOneWordNextWord = v }
        if let v = allowLegacyTwoWordNextWord { policy.allowLegacyTwoWordNextWord = v }
        if let v = trustManualPhrases { policy.trustManualPhrases = v }
        if let v = minCompletionLeadRatio { policy.minCompletionLeadRatio = v }
        if let v = poolLimit { policy.rankerPoolConfig.maxCandidates = v }
        if let v = enableMorphology { policy.rankerScoringConfig.enableMorphology = v }
        if let v = enableMultiSourceCorroboration { policy.rankerScoringConfig.enableMultiSourceCorroboration = v }
        if let v = enableContextSupport { policy.rankerScoringConfig.enableContextSupport = v }
        if let v = enableFrequency { policy.rankerScoringConfig.enableFrequency = v }
        if let v = enableHistory { policy.rankerScoringConfig.enableHistory = v }
        if let v = enableCalibratedModel { policy.rankerScoringConfig.enableCalibratedModel = v }
        if let v = enableUtilityGating { policy.rankerUtilityPolicy.enableUtilityGating = v }
        if let v = preserveExactWordDominanceRule { policy.preserveExactWordDominanceRule = v }
        if let v = wContextSupport { policy.rankerScoringConfig.wContextSupport = v }
        if let v = wFrequency { policy.rankerScoringConfig.wFrequency = v }
        if let v = wMorphology { policy.rankerScoringConfig.wMorphology = v }
        if let v = wMultiSourceCorroboration { policy.rankerScoringConfig.wMultiSourceCorroboration = v }
        if let v = wHistory { policy.rankerScoringConfig.wHistory = v }
        if let v = wCalibratedModel { policy.rankerScoringConfig.wCalibratedModel = v }
        if let v = minLeaderQualityScore { policy.rankerUtilityPolicy.minLeaderQualityScore = v }
        if let v = minNextWordPredictiveEvidence { policy.rankerUtilityPolicy.minNextWordPredictiveEvidence = v }
        if let v = minLeaderMargin { policy.rankerUtilityPolicy.minLeaderMargin = v }
        if let v = minCompletionLeaderMargin { policy.rankerUtilityPolicy.minCompletionLeaderMargin = v }
        if let v = wrongShowPenalty { policy.rankerUtilityPolicy.wrongShowPenalty = v }
        if let v = includeTrailingSpaceInSavings { policy.rankerUtilityPolicy.includeTrailingSpaceInSavings = v }
        if let v = qualityNormalization { policy.rankerUtilityPolicy.qualityNormalization = v }
        if let v = marginNormalization { policy.rankerUtilityPolicy.marginNormalization = v }
        return policy
    }
}

struct V2PolicyConfig: Equatable, Hashable, Codable {
    var mode: V2Policy = .baseline
    var global: V2PolicyOverrides = V2PolicyOverrides()
    var ru: V2PolicyOverrides = V2PolicyOverrides()
    var en: V2PolicyOverrides = V2PolicyOverrides()

    init(mode: V2Policy = .baseline, global: V2PolicyOverrides = V2PolicyOverrides(),
         ru: V2PolicyOverrides = V2PolicyOverrides(), en: V2PolicyOverrides = V2PolicyOverrides()) {
        self.mode = mode
        self.global = global
        self.ru = ru
        self.en = en
    }

    /// Detects active token/context script solely from left text (zero label leakage).
    static func detectedScript(before rawBefore: String) -> String? {
        let trimmed = rawBefore.replacingOccurrences(of: "\u{00A0}", with: " ")
            .reversed().drop(while: \.isWhitespace)
        guard let tokenEnd = trimmed.firstIndex(where: \.isLetter) else { return nil }
        let token = trimmed[tokenEnd...].prefix(while: \.isLetter)
        guard let scalar = token.first?.unicodeScalars.first else { return nil }
        if scalar.isASCII { return "en" }
        if (0x0400...0x04FF).contains(scalar.value) { return "ru" }
        return nil
    }

    func decisionPolicy(for rawBefore: String) -> PredictionDecision.Policy {
        let base = mode.defaultDecisionPolicy
        guard mode != .baseline else { return base }
        let withGlobal = global.apply(to: base)
        guard !ru.isEmpty || !en.isEmpty else { return withGlobal }
        switch Self.detectedScript(before: rawBefore) {
        case "ru": return ru.apply(to: withGlobal)
        case "en": return en.apply(to: withGlobal)
        default: return withGlobal
        }
    }
}

typealias V2ModelQuerier = (_ query: PredictionDecision.ModelQuery, _ completing: Bool, _ maxBudgetMS: Double) -> (suffix: String?, latencyMS: Double)

/// Exact net-savings accounting per Task 1.4 specification:
/// net_savings = sum(max(0, confirmed_insertion_len - 1)) - rapid_undo_losses - manual_triggers - candidate_switches.
struct V2NetSavingsLedger: Codable, Equatable {
    var shown = 0
    var confirmedInsertions = 0
    var confirmedInsertedChars = 0
    var grossSavedActions = 0
    var rapidUndos = 0
    var rapidUndoLoss = 0
    var manualTriggers = 0
    var candidateSwitches = 0

    var netSavings: Int {
        grossSavedActions - rapidUndoLoss - manualTriggers - candidateSwitches
    }

    var netSavingsPer100Shows: Double? {
        guard shown > 0 else { return nil }
        return 100.0 * Double(netSavings) / Double(shown)
    }

    func netSavingsPer1000Chars(targetChars: Int) -> Double? {
        guard targetChars > 0 else { return nil }
        return 1000.0 * Double(netSavings) / Double(targetChars)
    }

    mutating func recordShow() {
        shown += 1
    }

    @discardableResult
    mutating func recordConfirmedInsertion(length: Int) -> Int {
        let clamped = max(0, length)
        let saved = max(0, clamped - 1)
        confirmedInsertions += 1
        confirmedInsertedChars += clamped
        grossSavedActions += saved
        return saved
    }

    mutating func recordRapidUndo(savedToReverse: Int) {
        rapidUndos += 1
        rapidUndoLoss += max(0, savedToReverse)
    }

    mutating func recordManualTrigger() {
        manualTriggers += 1
    }

    mutating func recordCandidateSwitch() {
        candidateSwitches += 1
    }

    mutating func merge(_ other: V2NetSavingsLedger) {
        shown += other.shown
        confirmedInsertions += other.confirmedInsertions
        confirmedInsertedChars += other.confirmedInsertedChars
        grossSavedActions += other.grossSavedActions
        rapidUndos += other.rapidUndos
        rapidUndoLoss += other.rapidUndoLoss
        manualTriggers += other.manualTriggers
        candidateSwitches += other.candidateSwitches
    }
}

enum V2AcceptanceMatcher {
    struct MatchResult: Equatable {
        let insertion: String
        let savedActions: Int
        let advanceChars: Int
        let remainder: String
    }

    /// Word-boundary match for single/multi-word candidate against an expected reference.
    static func matchesCandidate(_ candidate: String, expected: String) -> Bool {
        guard !expected.isEmpty, let first = candidate.split(separator: " ").first, !first.isEmpty else { return false }
        return expected.hasPrefix(first) && expected.dropFirst(first.count).first?.isLetter != true
    }

    /// Checks whether accepting `suggestion` in `mode` matches `target` at character offset `offset`.
    /// Never matches a partial word prefix. Includes trailing space only if `target` actually has a space next.
    static func match(suggestion: String, in target: String, at offset: Int,
                      mode: PredictionPhrase.Acceptance) -> MatchResult? {
        let targetChars = Array(target)
        guard offset >= 0, offset < targetChars.count else { return nil }
        return match(suggestion: suggestion, in: targetChars, at: offset, mode: mode)
    }

    static func match(suggestion: String, in targetChars: [Character], at offset: Int,
                      mode: PredictionPhrase.Acceptance) -> MatchResult? {
        guard offset >= 0, offset < targetChars.count, !suggestion.isEmpty else { return nil }
        let chunk: String
        let remainder: String
        switch mode {
        case .word:
            let first = PredictionPhrase.firstChunk(suggestion)
            guard !first.isEmpty, first.last?.isWhitespace == false else { return nil }
            chunk = first
            remainder = String(suggestion.dropFirst(first.count).drop(while: \.isWhitespace))
        case .visiblePhrase:
            let trimmed = String(suggestion.reversed().drop(while: \.isWhitespace).reversed())
            guard !trimmed.isEmpty else { return nil }
            chunk = trimmed
            remainder = ""
        }
        let chunkChars = Array(chunk)
        guard offset + chunkChars.count <= targetChars.count else { return nil }
        for i in 0..<chunkChars.count where targetChars[offset + i] != chunkChars[i] {
            return nil
        }
        let afterIndex = offset + chunkChars.count
        if afterIndex < targetChars.count, targetChars[afterIndex].isLetter {
            return nil
        }
        let hasFollowingSpace = afterIndex < targetChars.count && targetChars[afterIndex] == " "
        let insertion = hasFollowingSpace ? (chunk + " ") : chunk
        let advance = chunkChars.count + (hasFollowingSpace ? 1 : 0)
        return MatchResult(insertion: insertion, savedActions: max(0, insertion.count - 1),
                           advanceChars: advance, remainder: remainder)
    }
}

/// Deterministic event-driven typing simulator modeling Keyboop's real WordCompletion behavior:
/// - 120ms debounce preserved during bursts (`WordCompletionRequest.appendTyped`, max 16 UTF-16 units)
/// - Matching typing continuation (`PredictionPhrase.remaining`) without aborting or double-showing
/// - Post-accept remainder display and immediate (`delayMS = 0`) next-word lookup
/// - Rapid undo within `PredictionUsage.undoWindow` (2.0s), backspace cancellation, field switch, secure field
struct TypingSessionSimulator {
    private struct PendingLookup {
        var debounceDeadlineMS: Double
        var typedAheadUTF16: Int
        var trigger: PredictionDecision.Trigger
        var computeStartedAtMS: Double?
        var readyAtMS: Double?
        var computedSuffix: String?
        var computedModelQuery: Bool = false
    }

    private struct AcceptedRecord {
        let atMS: Double
        let saved: Int
        let previousBuffer: String
    }

    let index: WordCompletionIndex
    let next: NextWordIndex
    let morphology: RussianMorphology?
    let policy: V2Policy
    let config: V2PolicyConfig
    let fixedLookupMS: Double?
    let modelQuerier: V2ModelQuerier?

    private(set) var buffer = ""
    private(set) var rightText = ""
    private(set) var secureField = false
    private(set) var visibleSuggestion: String?
    private(set) var visibleSinceMS: Double?
    private(set) var ledger = V2NetSavingsLedger()
    private(set) var lookupLatenciesMS: [Double] = []
    private(set) var totalOpportunities = 0
    private(set) var lateCount = 0
    private(set) var totalRequests = 0
    private(set) var cancelledCount = 0
    private(set) var modelQueryCount = 0

    private var pending: PendingLookup?
    private var lastAccepted: AcceptedRecord?

    init(index: WordCompletionIndex, next: NextWordIndex, policy: V2Policy = .baseline, fixedLookupMS: Double? = nil) {
        self.init(index: index, next: next, morphology: nil, config: V2PolicyConfig(mode: policy), fixedLookupMS: fixedLookupMS, modelQuerier: nil)
    }

    init(index: WordCompletionIndex, next: NextWordIndex, morphology: RussianMorphology? = nil, config: V2PolicyConfig,
         fixedLookupMS: Double? = nil, modelQuerier: V2ModelQuerier? = nil) {
        self.index = index
        self.next = next
        self.morphology = morphology
        self.policy = config.mode
        self.config = config
        self.fixedLookupMS = fixedLookupMS
        self.modelQuerier = modelQuerier
    }

    mutating func seedBuffer(_ text: String, rightText: String = "") {
        buffer = text
        self.rightText = rightText
        visibleSuggestion = nil
        visibleSinceMS = nil
        pending = nil
    }

    mutating func setSecureField(_ secure: Bool) {
        secureField = secure
        if secure {
            if pending != nil { cancelledCount += 1 }
            pending = nil
            visibleSuggestion = nil
            visibleSinceMS = nil
        }
    }

    mutating func advanceClock(toMS nowMS: Double) {
        advanceClock(toMS: nowMS, strictlyBefore: false)
    }

    mutating func advanceClockStrictlyBefore(toMS nowMS: Double) {
        advanceClock(toMS: nowMS, strictlyBefore: true)
    }

    private mutating func advanceClock(toMS nowMS: Double, strictlyBefore: Bool) {
        guard var current = pending else { return }
        if current.computeStartedAtMS == nil {
            let canStart = strictlyBefore ? (current.debounceDeadlineMS < nowMS) : (current.debounceDeadlineMS <= nowMS)
            guard canStart else { return }
            let eval = resolveCurrent(trigger: current.trigger)
            let lookupMS = eval.lookupMS
            current.computeStartedAtMS = current.debounceDeadlineMS
            current.readyAtMS = current.debounceDeadlineMS + lookupMS
            current.computedSuffix = eval.suffix
            current.computedModelQuery = eval.wouldQueryModel
            pending = current
        }
        guard let readyAt = current.readyAtMS else { return }
        let ready = strictlyBefore ? (readyAt < nowMS) : (readyAt <= nowMS)
        guard ready else { return }
        pending = nil
        if current.computedModelQuery {
            modelQueryCount += 1
        }
        if let suffix = current.computedSuffix, !suffix.isEmpty {
            visibleSuggestion = suffix
            visibleSinceMS = readyAt
            ledger.recordShow()
        }
    }

    mutating func typeCharacter(_ ch: Character, atMS nowMS: Double) {
        // Any lookup that finished strictly before this keystroke becomes visible first.
        advanceClockStrictlyBefore(toMS: nowMS)

        // 1. Continue matching visible suggestion without aborting or creating a second impression.
        if let visible = visibleSuggestion {
            buffer.append(ch)
            if !secureField, let remainder = PredictionPhrase.remaining(visible, afterTyping: String(ch)) {
                visibleSuggestion = remainder
                return
            }
            visibleSuggestion = nil
            visibleSinceMS = nil
        } else if var active = pending {
            // 2. Keystroke arrived before the pending lookup completed -> pre-key opportunity was late.
            totalOpportunities += 1
            lateCount += 1
            buffer.append(ch)
            let text = String(ch)
            let absorbable = (text == " " || ch.isLetter) && !secureField
                && (active.typedAheadUTF16 + text.utf16.count <= 16)
            if absorbable {
                active.typedAheadUTF16 += text.utf16.count
                active.trigger = (ch == " " || ch == "\u{00A0}") ? .nextWord : .completion(useContext: true)
                if active.computeStartedAtMS != nil {
                    // Key arrived while lookup was in-flight: matches WordCompletion's 15ms follow-up retry.
                    active.debounceDeadlineMS = nowMS + 15.0
                    active.computeStartedAtMS = nil
                    active.readyAtMS = nil
                    active.computedSuffix = nil
                    active.computedModelQuery = false
                    pending = active
                } else if nowMS >= active.debounceDeadlineMS {
                    // Exact boundary (nowMS == debounceDeadlineMS): debounce fires now on updated buffer.
                    let eval = resolveCurrent(trigger: active.trigger)
                    active.computeStartedAtMS = nowMS
                    active.readyAtMS = nowMS + eval.lookupMS
                    active.computedSuffix = eval.suffix
                    active.computedModelQuery = eval.wouldQueryModel
                    pending = active
                    // Note: at exact nowMS with lookupMS > 0, readyAtMS > nowMS so it is NOT yet visible at nowMS.
                } else {
                    // Before debounce deadline (< 120ms): keep original debounce deadline!
                    pending = active
                }
                return
            } else {
                // Punctuation or burst overflow cancels the in-flight/pending burst.
                cancelledCount += 1
                pending = nil
            }
        } else {
            buffer.append(ch)
        }

        // 3. Schedule a new automatic lookup if eligible.
        guard !secureField else { return }
        if ch == " " || ch == "\u{00A0}" {
            scheduleLookup(trigger: .nextWord, delayMS: Double(PredictionDecision.debounceMS), atMS: nowMS)
        } else if ch.isLetter {
            scheduleLookup(trigger: .completion(useContext: true), delayMS: Double(PredictionDecision.debounceMS), atMS: nowMS)
        }
    }

    mutating func backspace(atMS nowMS: Double) {
        advanceClockStrictlyBefore(toMS: nowMS)
        if pending != nil {
            cancelledCount += 1
            pending = nil
        }
        visibleSuggestion = nil
        visibleSinceMS = nil
        if !buffer.isEmpty {
            buffer.removeLast()
        }
    }

    mutating func rapidUndo(atMS nowMS: Double) {
        if pending != nil {
            cancelledCount += 1
            pending = nil
        }
        visibleSuggestion = nil
        visibleSinceMS = nil
        guard let accepted = lastAccepted else { return }
        let elapsed = nowMS - accepted.atMS
        if elapsed >= 0 && elapsed <= PredictionUsage.undoWindow * 1000.0 {
            ledger.recordRapidUndo(savedToReverse: accepted.saved)
            buffer = accepted.previousBuffer
            lastAccepted = nil
        }
    }

    mutating func switchField(atMS nowMS: Double) {
        if pending != nil {
            cancelledCount += 1
            pending = nil
        }
        visibleSuggestion = nil
        visibleSinceMS = nil
        lastAccepted = nil
    }

    @discardableResult
    mutating func accept(mode: PredictionPhrase.Acceptance, targetText: String? = nil,
                         atOffset: Int? = nil, atMS nowMS: Double) -> String? {
        advanceClock(toMS: nowMS)
        guard let visible = visibleSuggestion else { return nil }
        let insertion: String
        let remainder: String
        if let targetText, let atOffset {
            guard let matched = V2AcceptanceMatcher.match(suggestion: visible, in: targetText, at: atOffset, mode: mode) else {
                return nil
            }
            insertion = matched.insertion
            remainder = matched.remainder
        } else {
            guard let accepted = PredictionPhrase.accept(mode, suffix: visible, visible: visible) else {
                return nil
            }
            insertion = accepted.insertion
            remainder = accepted.remainder
        }
        let previousBuffer = buffer
        let saved = ledger.recordConfirmedInsertion(length: insertion.count)
        buffer += insertion
        lastAccepted = AcceptedRecord(atMS: nowMS, saved: saved, previousBuffer: previousBuffer)
        visibleSuggestion = nil
        visibleSinceMS = nil
        pending = nil

        if !remainder.isEmpty {
            // Remainder after accepting first word becomes the next impression.
            visibleSuggestion = remainder
            visibleSinceMS = nowMS
            ledger.recordShow()
        } else if !secureField && (buffer.last == " " || buffer.last == "\u{00A0}") {
            // Matches WordCompletion.swift: immediate next-word lookup (delayMS = 0) after accepted word.
            scheduleLookup(trigger: .nextWord, delayMS: 0, atMS: nowMS)
        }
        return insertion
    }

    private mutating func scheduleLookup(trigger: PredictionDecision.Trigger, delayMS: Double, atMS nowMS: Double) {
        totalRequests += 1
        totalOpportunities += 1
        pending = PendingLookup(debounceDeadlineMS: nowMS + delayMS, typedAheadUTF16: 0, trigger: trigger)
    }

    private mutating func resolveCurrent(trigger: PredictionDecision.Trigger) -> (suffix: String?, wouldQueryModel: Bool, lookupMS: Double) {
        if secureField {
            return (nil, false, fixedLookupMS ?? 0)
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let decision = PredictionV2Harness.resolveDecision(before: buffer, after: rightText, trigger: trigger,
                                                           index: index, next: next, morphology: morphology,
                                                           hasModelQuerier: modelQuerier != nil, config: config)
        let measured = elapsedMS(start)
        var lookupMS = fixedLookupMS ?? measured
        switch decision {
        case .forbid:
            lookupLatenciesMS.append(lookupMS)
            return (nil, false, lookupMS)
        case let .protected(item):
            lookupLatenciesMS.append(lookupMS)
            return (item.suffix, false, lookupMS)
        case let .confident(item):
            lookupLatenciesMS.append(lookupMS)
            return (item.suffix, false, lookupMS)
        case let .uncertain(info):
            let shouldQuery = decision.shouldQueryModel
            if (config.mode == .weightedModel || config.mode == .unified), shouldQuery, let query = info.modelQuery, let querier = modelQuerier {
                let completing: Bool
                if case .completion = trigger { completing = true } else { completing = false }
                let (modelSuffix, modelMS) = querier(query, completing, modelBudgetMS)
                lookupMS += modelMS
                lookupLatenciesMS.append(lookupMS)
                return (modelSuffix?.isEmpty == false ? modelSuffix : nil, true, lookupMS)
            }
            lookupLatenciesMS.append(lookupMS)
            return (nil, shouldQuery, lookupMS)
        }
    }
}

struct V2PassageReplayResult: Codable {
    let sequenceID: String
    let language: String
    let domain: String
    let targetChars: Int
    let accepted: Int
    let skippedSpans: Int
    let ledger: V2NetSavingsLedger
    let lookupLatenciesMS: [Double]
    let totalOpportunities: Int
    let lateCount: Int
    let totalRequests: Int
    let cancelledCount: Int
}

enum V2SequentialReplay {
    static func replayPassage(_ passage: V2Passage, positions: [V2Position],
                              index: WordCompletionIndex, next: NextWordIndex,
                              speed: V2Speed, policy: V2Policy = .baseline) -> V2PassageReplayResult {
        replayPassage(passage, positions: positions, index: index, next: next, morphology: nil,
                      speed: speed, config: V2PolicyConfig(mode: policy), modelQuerier: nil)
    }

    static func replayPassage(_ passage: V2Passage, positions: [V2Position],
                              index: WordCompletionIndex, next: NextWordIndex,
                              morphology: RussianMorphology? = nil,
                              speed: V2Speed, config: V2PolicyConfig,
                              modelQuerier: V2ModelQuerier? = nil) -> V2PassageReplayResult {
        let chars = Array(passage.fullTargetText)
        var acceptedRanges: [(start: Int, end: Int)] = []
        var accepted = 0

        if speed == .ideal {
            var ledger = V2NetSavingsLedger()
            var latencies: [Double] = []
            var totalOpportunities = 0
            var totalRequests = 0
            var caret = 0
            var buffer = ""
            var visible: String? = nil

            func resolveVisible(before: String, trigger: PredictionDecision.Trigger) -> String? {
                let start = DispatchTime.now().uptimeNanoseconds
                let decision = PredictionV2Harness.resolveDecision(before: before, after: "", trigger: trigger,
                                                                   index: index, next: next, morphology: morphology,
                                                                   hasModelQuerier: modelQuerier != nil, config: config)
                var ms = elapsedMS(start)
                switch decision {
                case .forbid:
                    latencies.append(ms)
                    return nil
                case let .protected(item):
                    latencies.append(ms)
                    return item.suffix.isEmpty ? nil : item.suffix
                case let .confident(item):
                    latencies.append(ms)
                    return item.suffix.isEmpty ? nil : item.suffix
                case let .uncertain(info):
                    if (config.mode == .weightedModel || config.mode == .unified), decision.shouldQueryModel,
                       let query = info.modelQuery, let querier = modelQuerier {
                        let completing: Bool
                        if case .completion = trigger { completing = true } else { completing = false }
                        let (modelSuffix, modelMS) = querier(query, completing, modelBudgetMS)
                        ms += modelMS
                        latencies.append(ms)
                        return modelSuffix?.isEmpty == false ? modelSuffix : nil
                    }
                    latencies.append(ms)
                    return nil
                }
            }

            while caret < chars.count {
                let ch = chars[caret]
                buffer.append(ch)
                caret += 1
                // Typing continuation parity: if previous suggestion matched the typed char, keep same impression.
                if let current = visible {
                    if let rem = PredictionPhrase.remaining(current, afterTyping: String(ch)) {
                        visible = rem
                    } else {
                        visible = nil
                    }
                }
                while caret < chars.count {
                    if let active = visible {
                        if let match = V2AcceptanceMatcher.match(suggestion: active, in: chars, at: caret, mode: .word),
                           match.savedActions > 0 {
                            _ = ledger.recordConfirmedInsertion(length: match.insertion.count)
                            accepted += 1
                            let spanStart = caret
                            let spanEnd = caret + match.advanceChars
                            acceptedRanges.append((spanStart, spanEnd))
                            buffer += match.insertion
                            caret = spanEnd
                            visible = nil
                            // Post-accept immediate next-word lookup (matches WordCompletion.swift line 1138).
                            if caret < chars.count, buffer.last == " " || buffer.last == "\u{00A0}" {
                                totalOpportunities += 1
                                totalRequests += 1
                                if let s = resolveVisible(before: buffer, trigger: .nextWord) {
                                    visible = s
                                    ledger.recordShow()
                                }
                                continue
                            }
                            break
                        }
                        break
                    }
                    let last = buffer.last
                    guard last == " " || last == "\u{00A0}" || last?.isLetter == true else { break }
                    let trigger: PredictionDecision.Trigger = (last == " " || last == "\u{00A0}") ? .nextWord : .completion(useContext: true)
                    totalOpportunities += 1
                    totalRequests += 1
                    if let s = resolveVisible(before: buffer, trigger: trigger) {
                        visible = s
                        ledger.recordShow()
                    }
                    if visible == nil { break }
                }
            }
            let skipped = countSkippedPositions(positions, acceptedRanges: acceptedRanges)
            return V2PassageReplayResult(sequenceID: passage.sequenceID, language: passage.language, domain: passage.domain,
                                         targetChars: chars.count, accepted: accepted, skippedSpans: skipped,
                                         ledger: ledger, lookupLatenciesMS: latencies,
                                         totalOpportunities: totalOpportunities, lateCount: 0,
                                         totalRequests: totalRequests, cancelledCount: 0)
        }

        let stepMS = speed.intervalMS!
        var sim = TypingSessionSimulator(index: index, next: next, morphology: morphology, config: config, modelQuerier: modelQuerier)
        var caret = 0
        var clockMS = 0.0
        while caret < chars.count {
            if caret > 0 {
                sim.advanceClockStrictlyBefore(toMS: clockMS)
                if let visible = sim.visibleSuggestion,
                   let match = V2AcceptanceMatcher.match(suggestion: visible, in: chars, at: caret, mode: .word),
                   match.savedActions > 0 {
                    let spanStart = caret
                    let spanEnd = caret + match.advanceChars
                    _ = sim.accept(mode: .word, targetText: passage.fullTargetText, atOffset: caret, atMS: clockMS)
                    acceptedRanges.append((spanStart, spanEnd))
                    accepted += 1
                    caret = spanEnd
                    clockMS += stepMS
                    continue
                }
            }
            sim.typeCharacter(chars[caret], atMS: clockMS)
            caret += 1
            clockMS += stepMS
        }
        // Flush any trailing pending lookup after final character.
        sim.advanceClock(toMS: clockMS + Double(PredictionDecision.debounceMS) + 10.0)
        let skipped = countSkippedPositions(positions, acceptedRanges: acceptedRanges)
        return V2PassageReplayResult(sequenceID: passage.sequenceID, language: passage.language, domain: passage.domain,
                                     targetChars: chars.count, accepted: accepted, skippedSpans: skipped,
                                     ledger: sim.ledger, lookupLatenciesMS: sim.lookupLatenciesMS,
                                     totalOpportunities: sim.totalOpportunities, lateCount: sim.lateCount,
                                     totalRequests: sim.totalRequests, cancelledCount: sim.cancelledCount)
    }

    private static func countSkippedPositions(_ positions: [V2Position], acceptedRanges: [(start: Int, end: Int)]) -> Int {
        var skipped = 0
        for pos in positions {
            guard let offset = pos.caretOffset else { continue }
            let covered = acceptedRanges.contains { range in
                if offset > range.start && offset < range.end { return true }
                if let span = pos.targetSpan, span.count == 2, span[1] > span[0],
                   span[0] > range.start && span[0] < range.end {
                    return true
                }
                return false
            }
            if covered { skipped += 1 }
        }
        return skipped
    }
}

struct V2PositionEvaluation: Codable {
    let id: String
    let language: String
    let domain: String
    let task: V2Task
    let abstainKind: V2AbstainKind?
    let isStandalone: Bool
    let prefix: String
    let expected: String?
    let autoShown: String?
    let top3Candidates: [String]
    let source: String
    let wouldQueryModel: Bool
    let candidateAvailable: Bool
    let top1Exact: Bool
    let hit3Exact: Bool
    let top1Acceptable: Bool
    let hit3Acceptable: Bool
    let potentialSavedKeys: Int
    let simLookupMS: Double
    let lateForSpeed: Bool
    let poolRecallLost: Bool
    let rightLemmaWrongEnding: Bool
    let phenomena: [String]
}

struct V2StratifiedMetrics: Codable {
    let group: String
    var totalPositions = 0
    var positives = 0
    var negatives = 0
    var negativesForbid = 0
    var negativesLowUtility = 0
    var candidateAvailable = 0
    var top1Exact = 0
    var hit3Exact = 0
    var top1Acceptable = 0
    var hit3Acceptable = 0
    var shownTotal = 0
    var shownPositive = 0
    var extraShowsPositiveMismatch = 0
    var extraShowsForbid = 0
    var extraShowsLowUtility = 0
    var forbidModelQueries = 0
    var poolRecallLostCount = 0
    var rightLemmaWrongEndingCount = 0
    var potentialSavedKeys = 0
    var standalonePositives = 0
    var standalonePotentialSavedKeys = 0
    var simLookupLatenciesMS: [Double] = []
    var totalOpportunities = 0
    var lateCount = 0
    var totalRequests = 0
    var cancelledCount = 0

    var candidateAvailabilityPercent: Double? {
        positives > 0 ? 100.0 * Double(candidateAvailable) / Double(positives) : nil
    }
    var top1Percent: Double? {
        positives > 0 ? 100.0 * Double(top1Exact) / Double(positives) : nil
    }
    var hit3Percent: Double? {
        positives > 0 ? 100.0 * Double(hit3Exact) / Double(positives) : nil
    }
    var top1AcceptablePercent: Double? {
        positives > 0 ? 100.0 * Double(top1Acceptable) / Double(positives) : nil
    }
    var hit3AcceptablePercent: Double? {
        positives > 0 ? 100.0 * Double(hit3Acceptable) / Double(positives) : nil
    }
    var coveragePercent: Double? {
        positives > 0 ? 100.0 * Double(shownPositive) / Double(positives) : nil
    }
    var precisionAmongShownPercent: Double? {
        shownTotal > 0 ? 100.0 * Double(top1Exact) / Double(shownTotal) : nil
    }
    var precisionPositiveShownPercent: Double? {
        shownPositive > 0 ? 100.0 * Double(top1Exact) / Double(shownPositive) : nil
    }
    var potentialSavedPerPosition: Double? {
        positives > 0 ? Double(potentialSavedKeys) / Double(positives) : nil
    }
    var standalonePotentialSavedPerPosition: Double? {
        standalonePositives > 0 ? Double(standalonePotentialSavedKeys) / Double(standalonePositives) : nil
    }
    var simLookupP50MS: Double? { PredictionV2Harness.percentile(0.50, in: simLookupLatenciesMS) }
    var simLookupP95MS: Double? { PredictionV2Harness.percentile(0.95, in: simLookupLatenciesMS) }
    var simLookupP99MS: Double? { PredictionV2Harness.percentile(0.99, in: simLookupLatenciesMS) }
    var lateRatePercent: Double? {
        totalOpportunities > 0 ? 100.0 * Double(lateCount) / Double(totalOpportunities) : nil
    }
    var cancelRatePercent: Double? {
        totalRequests > 0 ? 100.0 * Double(cancelledCount) / Double(totalRequests) : nil
    }

    enum CodingKeys: String, CodingKey {
        case group, totalPositions, positives, negatives, negativesForbid, negativesLowUtility
        case candidateAvailable, top1Exact, hit3Exact, top1Acceptable, hit3Acceptable
        case shownTotal, shownPositive, extraShowsPositiveMismatch, extraShowsForbid, extraShowsLowUtility
        case forbidModelQueries, poolRecallLostCount, rightLemmaWrongEndingCount, potentialSavedKeys, standalonePositives, standalonePotentialSavedKeys
        case candidateAvailabilityPercent, top1Percent, hit3Percent, top1AcceptablePercent, hit3AcceptablePercent
        case coveragePercent, precisionAmongShownPercent, precisionPositiveShownPercent
        case potentialSavedPerPosition, standalonePotentialSavedPerPosition
        case simLookupP50MS, simLookupP95MS, simLookupP99MS, lateRatePercent, cancelRatePercent
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(group, forKey: .group)
        try c.encode(totalPositions, forKey: .totalPositions)
        try c.encode(positives, forKey: .positives)
        try c.encode(negatives, forKey: .negatives)
        try c.encode(negativesForbid, forKey: .negativesForbid)
        try c.encode(negativesLowUtility, forKey: .negativesLowUtility)
        try c.encode(candidateAvailable, forKey: .candidateAvailable)
        try c.encode(top1Exact, forKey: .top1Exact)
        try c.encode(hit3Exact, forKey: .hit3Exact)
        try c.encode(top1Acceptable, forKey: .top1Acceptable)
        try c.encode(hit3Acceptable, forKey: .hit3Acceptable)
        try c.encode(shownTotal, forKey: .shownTotal)
        try c.encode(shownPositive, forKey: .shownPositive)
        try c.encode(extraShowsPositiveMismatch, forKey: .extraShowsPositiveMismatch)
        try c.encode(extraShowsForbid, forKey: .extraShowsForbid)
        try c.encode(extraShowsLowUtility, forKey: .extraShowsLowUtility)
        try c.encode(forbidModelQueries, forKey: .forbidModelQueries)
        try c.encode(poolRecallLostCount, forKey: .poolRecallLostCount)
        try c.encode(rightLemmaWrongEndingCount, forKey: .rightLemmaWrongEndingCount)
        try c.encode(potentialSavedKeys, forKey: .potentialSavedKeys)
        try c.encode(standalonePositives, forKey: .standalonePositives)
        try c.encode(standalonePotentialSavedKeys, forKey: .standalonePotentialSavedKeys)
        try c.encode(candidateAvailabilityPercent, forKey: .candidateAvailabilityPercent)
        try c.encode(top1Percent, forKey: .top1Percent)
        try c.encode(hit3Percent, forKey: .hit3Percent)
        try c.encode(top1AcceptablePercent, forKey: .top1AcceptablePercent)
        try c.encode(hit3AcceptablePercent, forKey: .hit3AcceptablePercent)
        try c.encode(coveragePercent, forKey: .coveragePercent)
        try c.encode(precisionAmongShownPercent, forKey: .precisionAmongShownPercent)
        try c.encode(precisionPositiveShownPercent, forKey: .precisionPositiveShownPercent)
        try c.encode(potentialSavedPerPosition, forKey: .potentialSavedPerPosition)
        try c.encode(standalonePotentialSavedPerPosition, forKey: .standalonePotentialSavedPerPosition)
        try c.encode(simLookupP50MS, forKey: .simLookupP50MS)
        try c.encode(simLookupP95MS, forKey: .simLookupP95MS)
        try c.encode(simLookupP99MS, forKey: .simLookupP99MS)
        try c.encode(lateRatePercent, forKey: .lateRatePercent)
        try c.encode(cancelRatePercent, forKey: .cancelRatePercent)
    }

    init(group: String) {
        self.group = group
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        group = try c.decode(String.self, forKey: .group)
        totalPositions = try c.decode(Int.self, forKey: .totalPositions)
        positives = try c.decode(Int.self, forKey: .positives)
        negatives = try c.decode(Int.self, forKey: .negatives)
        negativesForbid = try c.decode(Int.self, forKey: .negativesForbid)
        negativesLowUtility = try c.decode(Int.self, forKey: .negativesLowUtility)
        candidateAvailable = try c.decode(Int.self, forKey: .candidateAvailable)
        top1Exact = try c.decode(Int.self, forKey: .top1Exact)
        hit3Exact = try c.decode(Int.self, forKey: .hit3Exact)
        top1Acceptable = try c.decode(Int.self, forKey: .top1Acceptable)
        hit3Acceptable = try c.decode(Int.self, forKey: .hit3Acceptable)
        shownTotal = try c.decode(Int.self, forKey: .shownTotal)
        shownPositive = try c.decode(Int.self, forKey: .shownPositive)
        extraShowsPositiveMismatch = try c.decode(Int.self, forKey: .extraShowsPositiveMismatch)
        extraShowsForbid = try c.decode(Int.self, forKey: .extraShowsForbid)
        extraShowsLowUtility = try c.decode(Int.self, forKey: .extraShowsLowUtility)
        forbidModelQueries = try c.decode(Int.self, forKey: .forbidModelQueries)
        poolRecallLostCount = try c.decodeIfPresent(Int.self, forKey: .poolRecallLostCount) ?? 0
        rightLemmaWrongEndingCount = try c.decodeIfPresent(Int.self, forKey: .rightLemmaWrongEndingCount) ?? 0
        potentialSavedKeys = try c.decode(Int.self, forKey: .potentialSavedKeys)
        standalonePositives = try c.decode(Int.self, forKey: .standalonePositives)
        standalonePotentialSavedKeys = try c.decode(Int.self, forKey: .standalonePotentialSavedKeys)
    }
}

struct V2PassageSummary: Codable {
    let group: String
    let speed: String
    let passages: Int
    let targetChars: Int
    let shown: Int
    let accepted: Int
    let skippedSpans: Int
    let netSavings: Int
    let netSavingsPer100Shows: Double?
    let simNetSavingsPer1000Chars: Double?
    let idealNetSavingsPer1000Chars: Double?
    let simCliP50MS: Double?
    let simCliP95MS: Double?
    let simCliP99MS: Double?
    let editorMeasuredP95MS: Double?
    let lateRatePercent: Double?
    let cancelRatePercent: Double?
}

struct V2BenchmarkReport: Codable {
    let datasetVersion: String
    let datasetSplit: String
    let speed: String
    let policy: String
    let nextWordLoadSource: String
    let policyConfig: V2PolicyConfig
    let latencyMeasurementSource: String
    let readyTimeMS: Double
    let peakRSSMB: Double
    let stratified: [V2StratifiedMetrics]
    let passageSummaries: [V2PassageSummary]
    let positions: [V2PositionEvaluation]
}

enum PredictionV2Harness {
    static func peakRSSMB() -> Double {
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { return 0 }
        #if os(macOS)
        return Double(usage.ru_maxrss) / (1024.0 * 1024.0)
        #else
        return Double(usage.ru_maxrss) / 1024.0
        #endif
    }

    static func percentile(_ fraction: Double, in values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let index = max(0, min(sorted.count - 1, Int(ceil(Double(sorted.count) * fraction)) - 1))
        return sorted[index]
    }

    static func loadDataset(at url: URL, allowSealedHoldout: Bool = false) throws -> V2Dataset {
        let filename = url.lastPathComponent.lowercased()
        if !allowSealedHoldout && filename.contains("holdout") {
            throw EvalError("Refused to load sealed/holdout dataset '\(url.lastPathComponent)'. Pass --allow-sealed-holdout explicitly only for final evaluation.")
        }
        let data = try Data(contentsOf: url)
        let dataset = try JSONDecoder().decode(V2Dataset.self, from: data)
        if !allowSealedHoldout && dataset.sealed {
            throw EvalError("Refused to load dataset '\(url.lastPathComponent)' marked sealed=true. Pass --allow-sealed-holdout explicitly only for final evaluation.")
        }
        return dataset
    }

    static func resolveDecision(before: String, after: String, trigger: PredictionDecision.Trigger,
                                index: WordCompletionIndex, next: NextWordIndex,
                                morphology: RussianMorphology? = nil,
                                personal: PersonalPredictionHistory? = nil,
                                hasModelQuerier: Bool = false,
                                config: V2PolicyConfig = V2PolicyConfig()) -> PredictionDecision.Decision {
        var decisionPolicy = config.decisionPolicy(for: before)
        let allowModel: Bool
        if config.mode == .unified {
            allowModel = hasModelQuerier && decisionPolicy.rankerScoringConfig.enableCalibratedModel
            if allowModel { decisionPolicy.uncertaintyAction = .queryLocalModel }
        } else {
            allowModel = config.mode.defaultAllowLocalModel
        }
        let guards = PredictionDecision.GuardContext(allowLocalModel: allowModel)
        let activePersonal = (config.mode == .unified && !decisionPolicy.rankerScoringConfig.enableHistory) ? nil : personal
        return PredictionDecision.evaluate(
            before: before, after: after, startsAtFieldStart: true,
            trigger: trigger, index: index, next: next,
            personal: activePersonal,
            morphology: config.mode == .unified ? morphology : nil,
            policy: decisionPolicy, guards: guards
        )
    }

    static func causalHistory(for position: V2Position) -> PersonalPredictionHistory? {
        guard let priorTurns = position.priorTurns, !priorTurns.isEmpty else { return nil }
        let currentTurn = position.turnIndex ?? Int.max
        let eligible = priorTurns.filter { $0.turnIndex < currentTurn }.sorted { $0.turnIndex < $1.turnIndex }
        guard !eligible.isEmpty else { return nil }
        var history = PersonalPredictionHistory()
        let baseDate = Date()
        var step = 0
        for turn in eligible {
            let words = turn.text.split(whereSeparator: { !$0.isLetter }).map(String.init)
            for idx in words.indices {
                let word = words[idx]
                guard word.count >= 2 else { continue }
                let ctxStart = max(0, idx - 2)
                let ctx = Array(words[ctxStart..<idx]).map(WordCompletionIndex.key)
                if let obs = PersonalPredictionObservation(word: word, context: ctx,
                                                           at: baseDate.addingTimeInterval(Double(step - 1000))) {
                    history.record(obs)
                    step += 1
                }
            }
        }
        return history
    }

    static func isRightLemmaWrongEnding(position: V2Position, completing: Bool,
                                        autoShown: String?, top1Exact: Bool,
                                        morphology: RussianMorphology?) -> Bool {
        guard position.isPositive, !top1Exact,
              let autoShown, !autoShown.isEmpty,
              let expected = position.expected, !expected.isEmpty,
              let morphology, morphology.isAvailable else { return false }
        let shownTok = String(autoShown.prefix(while: \.isLetter))
        let expTok = String(expected.prefix(while: \.isLetter))
        guard !shownTok.isEmpty, !expTok.isEmpty else { return false }
        let shownFull = (completing ? position.prefix : "") + shownTok
        let expFull = (completing ? position.prefix : "") + expTok
        guard shownFull.lowercased() != expFull.lowercased() else { return false }
        let shownLemmas = Set(morphology.morphologicalAnalysis(for: shownFull).map(\.lemma))
        let expLemmas = Set(morphology.morphologicalAnalysis(for: expFull).map(\.lemma))
        return !shownLemmas.isEmpty && !expLemmas.isEmpty && !shownLemmas.isDisjoint(with: expLemmas)
    }

    static func resolveChoice(before: String, after: String, trigger: PredictionDecision.Trigger,
                              index: WordCompletionIndex, next: NextWordIndex,
                              policy: V2Policy = .baseline) -> PredictionDecision.Choice {
        resolveDecision(before: before, after: after, trigger: trigger,
                        index: index, next: next, config: V2PolicyConfig(mode: policy)).choice
    }

    /// Pre-ranking recall check separating dictionary poverty from ranking/selection errors.
    static func isCandidateAvailable(position: V2Position, index: WordCompletionIndex, next: NextWordIndex,
                                     top3: [String], autoShown: String?) -> Bool {
        guard position.isPositive, let expected = position.expected, !expected.isEmpty else { return false }
        if let autoShown, V2AcceptanceMatcher.matchesCandidate(autoShown, expected: expected) { return true }
        if top3.contains(where: { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) }) { return true }

        let before = position.leftContext.replacingOccurrences(of: "\u{00A0}", with: " ")
        let after = position.rightText ?? ""
        switch position.task {
        case .completion:
            guard let prefix = WordCompletionIndex.prefix(before: before, after: after, startsAtFieldStart: true),
                  prefix.count >= 3 else { return false }
            let normalized = prefix.precomposedStringWithCanonicalMapping
            let key = WordCompletionIndex.key(normalized)
            let uppercase = normalized == normalized.uppercased()
            guard uppercase || normalized == key || normalized.dropFirst() == key.dropFirst() else { return false }
            let token = String(expected.prefix(while: \.isLetter))
            guard token.count >= 2 else { return false }
            if index.contains(prefix + token) { return true }
            let preceding = String(before.dropLast(prefix.count))
            if next.alternatives(before: preceding, startsAtFieldStart: true).contains(where: {
                WordCompletionIndex.key($0) == WordCompletionIndex.key(prefix + token)
            }) {
                return true
            }
            return false
        case .nextWord:
            let alts = next.alternatives(before: before, startsAtFieldStart: true)
            return alts.contains { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) }
        case .abstain:
            return false
        }
    }

    static func evaluatePosition(_ position: V2Position, index: WordCompletionIndex, next: NextWordIndex,
                                 policy: V2Policy = .baseline, speed: V2Speed = .ideal) -> V2PositionEvaluation {
        evaluatePosition(position, index: index, next: next, morphology: nil,
                         config: V2PolicyConfig(mode: policy), speed: speed, modelQuerier: nil)
    }

    static func evaluatePosition(_ position: V2Position, index: WordCompletionIndex, next: NextWordIndex,
                                 morphology: RussianMorphology? = nil,
                                 config: V2PolicyConfig, speed: V2Speed = .ideal,
                                 modelQuerier: V2ModelQuerier? = nil) -> V2PositionEvaluation {
        if position.fieldContext?.blocksPrediction == true {
            return V2PositionEvaluation(
                id: position.id, language: position.language, domain: position.domain, task: position.task,
                abstainKind: position.abstainKind, isStandalone: position.isStandalone, prefix: position.prefix,
                expected: position.expected, autoShown: nil, top3Candidates: [], source: "blocked",
                wouldQueryModel: false, candidateAvailable: false, top1Exact: false, hit3Exact: false,
                top1Acceptable: false, hit3Acceptable: false, potentialSavedKeys: 0,
                simLookupMS: 0, lateForSpeed: false, poolRecallLost: false, rightLemmaWrongEnding: false,
                phenomena: position.phenomena
            )
        }

        let before = position.leftContext
        let after = position.rightText ?? ""
        // Derive trigger solely from left context (same as live app) to avoid any label leakage.
        let completing = before.last != " " && before.last != "\u{00A0}"
        let trigger: PredictionDecision.Trigger = completing ? .completion(useContext: true) : .nextWord
        let personal = config.mode == .unified ? causalHistory(for: position) : nil

        let start = DispatchTime.now().uptimeNanoseconds
        let unifiedEval: PredictionDecision.UnifiedEvaluation?
        let decision: PredictionDecision.Decision
        if config.mode == .unified {
            var decisionPolicy = config.decisionPolicy(for: before)
            let allowModel = (modelQuerier != nil) && decisionPolicy.rankerScoringConfig.enableCalibratedModel
            if allowModel { decisionPolicy.uncertaintyAction = .queryLocalModel }
            let activePersonal = decisionPolicy.rankerScoringConfig.enableHistory ? personal : nil
            let guards = PredictionDecision.GuardContext(allowLocalModel: allowModel)
            let evaluated = PredictionDecision.evaluateUnified(
                before: before, after: after, startsAtFieldStart: true,
                trigger: trigger, index: index, next: next,
                personal: activePersonal,
                morphology: morphology,
                policy: decisionPolicy, guards: guards
            )
            unifiedEval = evaluated
            decision = evaluated.decision
        } else {
            unifiedEval = nil
            decision = resolveDecision(before: before, after: after, trigger: trigger,
                                       index: index, next: next, morphology: nil,
                                       personal: nil, hasModelQuerier: modelQuerier != nil, config: config)
        }
        var lookupMS = elapsedMS(start)
        let top3: [String]
        if let unifiedEval {
            top3 = unifiedEval.manualAlternatives
        } else if config.mode == .baseline {
            top3 = PredictionAlternatives.suffixes(for: decision.choice, before: before, startsAtFieldStart: true,
                                                   index: index, next: next)
        } else {
            top3 = PredictionAlternatives.suffixes(for: decision, before: before, startsAtFieldStart: true,
                                                   index: index, next: next)
        }

        let rawShown: String?
        let source: String
        let wouldQueryModel: Bool
        if config.mode == .baseline {
            switch decision.choice {
            case .skip:
                rawShown = nil
                source = "skip"
                wouldQueryModel = false
            case let .dictionary(_, suffix):
                rawShown = suffix
                source = completing ? "frequencyDict" : "nextWordPhrases"
                wouldQueryModel = false
            case let .reference(_, suffix, refSource):
                rawShown = suffix
                source = "reference:\(refSource)"
                wouldQueryModel = false
            case let .personal(_, suffix):
                rawShown = suffix
                source = "learnedHistory"
                wouldQueryModel = false
            case .model:
                rawShown = nil
                source = "model"
                wouldQueryModel = true
            }
        } else {
            switch decision {
            case let .forbid(reason):
                rawShown = nil
                source = "forbid:\(reason.rawValue)"
                wouldQueryModel = false
            case let .protected(item):
                rawShown = item.suffix
                source = "reference:\(item.source.rawValue)"
                wouldQueryModel = false
            case let .confident(item):
                rawShown = item.suffix
                source = item.source == .personal ? "learnedHistory" : (completing ? "frequencyDict" : "nextWordPhrases")
                wouldQueryModel = false
            case let .uncertain(info):
                wouldQueryModel = decision.shouldQueryModel
                if (config.mode == .weightedModel || config.mode == .unified), decision.shouldQueryModel,
                   let query = info.modelQuery, let querier = modelQuerier {
                    let remaining = (speed.intervalMS ?? .infinity) - Double(PredictionDecision.debounceMS) - lookupMS
                    let budget = min(modelBudgetMS, remaining)
                    if budget > 0 {
                        let (modelSuffix, modelMS) = querier(query, completing, budget)
                        lookupMS += modelMS
                        if let modelSuffix, !modelSuffix.isEmpty {
                            if config.mode == .unified, let unifiedEval, let baseCtx = unifiedEval.rankContext {
                                let decisionPolicy = config.decisionPolicy(for: before)
                                let modelRaw = PredictionRanker.RawCandidate(
                                    insertionSuffix: modelSuffix,
                                    fullForm: baseCtx.prefix + modelSuffix,
                                    task: baseCtx.task,
                                    sources: [.localModel],
                                    modelScore: PredictionRanker.ModelScore(calibratedProbability: 0.78, latencyMS: modelMS)
                                )
                                let reranked = PredictionRanker.rank(
                                    candidates: unifiedEval.rawFastCandidates + [modelRaw],
                                    context: baseCtx,
                                    poolConfig: decisionPolicy.rankerPoolConfig,
                                    scoringConfig: decisionPolicy.rankerScoringConfig,
                                    utilityPolicy: decisionPolicy.rankerUtilityPolicy,
                                    morphology: decisionPolicy.rankerScoringConfig.enableMorphology ? morphology : nil
                                )
                                if let winner = reranked.decision.shownCandidate {
                                    rawShown = winner.candidate.insertionSuffix
                                    source = "unified:model"
                                } else {
                                    rawShown = nil
                                    source = "uncertain:unifiedModelAbstain:\(info.reason.rawValue)"
                                }
                            } else {
                                rawShown = modelSuffix
                                source = "model"
                            }
                        } else {
                            // Never fall back to rejected weak candidate on timeout / low confidence.
                            rawShown = nil
                            source = "uncertain:modelNoAnswer:\(info.reason.rawValue)"
                        }
                    } else {
                        rawShown = nil
                        source = "uncertain:modelLate:\(info.reason.rawValue)"
                    }
                } else {
                    rawShown = nil
                    source = "uncertain:\(info.action.rawValue):\(info.reason.rawValue)"
                }
            }
        }

        // Single-position speed check: compares debounce + lookup against next-key interval.
        let lateForSpeed: Bool
        if let interval = speed.intervalMS {
            lateForSpeed = (Double(PredictionDecision.debounceMS) + lookupMS) >= interval
        } else {
            lateForSpeed = false
        }
        let autoShown = lateForSpeed ? nil : rawShown

        let expected = position.expected ?? ""
        let acceptable = position.allAcceptableReferences
        let available = isCandidateAvailable(position: position, index: index, next: next, top3: top3, autoShown: rawShown)
        let top1Exact = position.isPositive && autoShown.map { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) } == true
        let top1Acceptable = position.isPositive && autoShown.map { shown in
            acceptable.contains { V2AcceptanceMatcher.matchesCandidate(shown, expected: $0) }
        } == true
        let hit3Exact = position.isPositive && top3.contains { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) }
        let hit3Acceptable = position.isPositive && top3.contains { cand in
            acceptable.contains { V2AcceptanceMatcher.matchesCandidate(cand, expected: $0) }
        }

        let poolRecallLost: Bool
        if position.isPositive, let pool = unifiedEval?.rankResult?.pool, !expected.isEmpty {
            let expTok = String(expected.prefix(while: \.isLetter))
            let expectedFull = (completing ? position.prefix : "") + expTok
            poolRecallLost = !expTok.isEmpty && pool.recallLost(expectedFullForm: expectedFull)
        } else {
            poolRecallLost = false
        }
        let rightLemmaWrongEnd = isRightLemmaWrongEnding(
            position: position, completing: completing,
            autoShown: autoShown, top1Exact: top1Exact,
            morphology: morphology
        )

        let potentialSaved: Int
        if top1Exact, let autoShown, let first = autoShown.split(separator: " ").first {
            // Standalone position potential savings (word chars minus 1 accept action).
            potentialSaved = max(0, first.count - 1)
        } else {
            potentialSaved = 0
        }

        return V2PositionEvaluation(
            id: position.id, language: position.language, domain: position.domain, task: position.task,
            abstainKind: position.abstainKind, isStandalone: position.isStandalone, prefix: position.prefix,
            expected: position.expected, autoShown: autoShown, top3Candidates: top3, source: source,
            wouldQueryModel: wouldQueryModel, candidateAvailable: available,
            top1Exact: top1Exact, hit3Exact: hit3Exact, top1Acceptable: top1Acceptable, hit3Acceptable: hit3Acceptable,
            potentialSavedKeys: potentialSaved, simLookupMS: lookupMS, lateForSpeed: lateForSpeed,
            poolRecallLost: poolRecallLost, rightLemmaWrongEnding: rightLemmaWrongEnd,
            phenomena: position.phenomena
        )
    }

    static func evaluateDataset(_ dataset: V2Dataset, index: WordCompletionIndex, next: NextWordIndex,
                                speed: V2Speed, policy: V2Policy = .baseline,
                                readyTimeMS: Double) -> V2BenchmarkReport {
        evaluateDataset(dataset, index: index, next: next, morphology: nil, speed: speed,
                        config: V2PolicyConfig(mode: policy), readyTimeMS: readyTimeMS, modelQuerier: nil)
    }

    static func evaluateDataset(_ dataset: V2Dataset, index: WordCompletionIndex, next: NextWordIndex,
                                morphology: RussianMorphology? = nil,
                                speed: V2Speed, config: V2PolicyConfig,
                                readyTimeMS: Double,
                                modelQuerier: V2ModelQuerier? = nil) -> V2BenchmarkReport {
        // 1. Evaluate every position (stratified synthetic diagnostics).
        let posEvals = dataset.positions.map {
            evaluatePosition($0, index: index, next: next, morphology: morphology,
                             config: config, speed: speed, modelQuerier: modelQuerier)
        }

        // Build ordered stratification groups:
        // all, lang:ru, lang:ru_en, lang:en, task:completion, task:next_word, task:abstain,
        // abstain_kind:forbid, abstain_kind:low_utility, and lang x task combinations.
        var groupNames = ["all"]
        let languages = ["ru", "ru_en", "en"]
        for lang in languages { groupNames.append("lang:\(lang)") }
        for task in V2Task.allCases { groupNames.append("task:\(task.rawValue)") }
        for kind in V2AbstainKind.allCases { groupNames.append("abstain_kind:\(kind.rawValue)") }
        for lang in languages {
            for task in V2Task.allCases {
                groupNames.append("lang:\(lang)/task:\(task.rawValue)")
            }
        }

        func matchesGroup(_ eval: V2PositionEvaluation, _ group: String) -> Bool {
            if group == "all" { return true }
            if group == "lang:\(eval.language)" { return true }
            if group == "task:\(eval.task.rawValue)" { return true }
            if let kind = eval.abstainKind, group == "abstain_kind:\(kind.rawValue)" { return true }
            if group == "lang:\(eval.language)/task:\(eval.task.rawValue)" { return true }
            return false
        }

        let stratified: [V2StratifiedMetrics] = groupNames.compactMap { group in
            let rows = posEvals.filter { matchesGroup($0, group) }
            if rows.isEmpty && group != "all" { return nil }
            var m = V2StratifiedMetrics(group: group)
            for row in rows {
                m.totalPositions += 1
                m.totalOpportunities += 1
                m.totalRequests += 1
                if row.lateForSpeed { m.lateCount += 1 }
                m.simLookupLatenciesMS.append(row.simLookupMS)
                let shown = row.autoShown != nil
                if shown { m.shownTotal += 1 }
                if row.task != .abstain {
                    m.positives += 1
                    if row.candidateAvailable { m.candidateAvailable += 1 }
                    if row.poolRecallLost { m.poolRecallLostCount += 1 }
                    if row.rightLemmaWrongEnding { m.rightLemmaWrongEndingCount += 1 }
                    if row.top1Exact { m.top1Exact += 1 }
                    if row.hit3Exact { m.hit3Exact += 1 }
                    if row.top1Acceptable { m.top1Acceptable += 1 }
                    if row.hit3Acceptable { m.hit3Acceptable += 1 }
                    if shown {
                        m.shownPositive += 1
                        if !row.top1Exact { m.extraShowsPositiveMismatch += 1 }
                    }
                    m.potentialSavedKeys += row.potentialSavedKeys
                    if row.isStandalone {
                        m.standalonePositives += 1
                        m.standalonePotentialSavedKeys += row.potentialSavedKeys
                    }
                } else {
                    m.negatives += 1
                    switch row.abstainKind {
                    case .forbid:
                        m.negativesForbid += 1
                        if shown { m.extraShowsForbid += 1 }
                        if row.wouldQueryModel { m.forbidModelQueries += 1 }
                    case .lowUtility, .none:
                        m.negativesLowUtility += 1
                        if shown { m.extraShowsLowUtility += 1 }
                    }
                }
            }
            return m
        }

        // 2. Sequential passage replay (both at requested speed AND ideal offline reference).
        let eligiblePassages = dataset.passages.filter(\.replayEligible)
        let positionsBySeq = Dictionary(grouping: dataset.positions.filter { $0.sequenceID != nil }, by: { $0.sequenceID! })
        let simReplays = eligiblePassages.map { passage in
            V2SequentialReplay.replayPassage(passage, positions: positionsBySeq[passage.sequenceID] ?? [],
                                             index: index, next: next, morphology: morphology,
                                             speed: speed, config: config,
                                             modelQuerier: modelQuerier)
        }
        let idealReplays: [V2PassageReplayResult]
        if speed == .ideal {
            idealReplays = simReplays
        } else {
            idealReplays = eligiblePassages.map { passage in
                V2SequentialReplay.replayPassage(passage, positions: positionsBySeq[passage.sequenceID] ?? [],
                                                 index: index, next: next, morphology: morphology,
                                                 speed: .ideal, config: config,
                                                 modelQuerier: modelQuerier)
            }
        }

        let passageGroups = ["all", "lang:ru", "lang:ru_en", "lang:en"]
        let passageSummaries: [V2PassageSummary] = passageGroups.compactMap { group in
            func matches(_ r: V2PassageReplayResult) -> Bool {
                group == "all" || group == "lang:\(r.language)"
            }
            let simRows = simReplays.filter(matches)
            let idealRows = idealReplays.filter(matches)
            if simRows.isEmpty && group != "all" { return nil }
            var mergedLedger = V2NetSavingsLedger()
            var idealLedger = V2NetSavingsLedger()
            var targetChars = 0
            var accepted = 0
            var skipped = 0
            var latencies: [Double] = []
            var opps = 0
            var lates = 0
            var reqs = 0
            var cancels = 0
            for r in simRows {
                mergedLedger.merge(r.ledger)
                targetChars += r.targetChars
                accepted += r.accepted
                skipped += r.skippedSpans
                latencies.append(contentsOf: r.lookupLatenciesMS)
                opps += r.totalOpportunities
                lates += r.lateCount
                reqs += r.totalRequests
                cancels += r.cancelledCount
            }
            for r in idealRows {
                idealLedger.merge(r.ledger)
            }
            return V2PassageSummary(
                group: group,
                speed: speed.label,
                passages: simRows.count,
                targetChars: targetChars,
                shown: mergedLedger.shown,
                accepted: accepted,
                skippedSpans: skipped,
                netSavings: mergedLedger.netSavings,
                netSavingsPer100Shows: mergedLedger.netSavingsPer100Shows,
                simNetSavingsPer1000Chars: mergedLedger.netSavingsPer1000Chars(targetChars: targetChars),
                idealNetSavingsPer1000Chars: idealLedger.netSavingsPer1000Chars(targetChars: targetChars),
                simCliP50MS: percentile(0.50, in: latencies),
                simCliP95MS: percentile(0.95, in: latencies),
                simCliP99MS: percentile(0.99, in: latencies),
                editorMeasuredP95MS: nil,
                lateRatePercent: opps > 0 ? 100.0 * Double(lates) / Double(opps) : nil,
                cancelRatePercent: reqs > 0 ? 100.0 * Double(cancels) / Double(reqs) : nil
            )
        }

        return V2BenchmarkReport(
            datasetVersion: dataset.datasetVersion,
            datasetSplit: dataset.split,
            speed: speed.label,
            policy: config.mode.rawValue,
            nextWordLoadSource: next.loadSource == .weighted ? "weighted" : "legacyFallback",
            policyConfig: config,
            latencyMeasurementSource: "simulated_cli",
            readyTimeMS: readyTimeMS,
            peakRSSMB: peakRSSMB(),
            stratified: stratified,
            passageSummaries: passageSummaries,
            positions: posEvals
        )
    }

    static func run(datasetURL: URL, resources: URL, speed: V2Speed, policy: V2Policy = .baseline,
                    allowSealedHoldout: Bool = false) throws -> V2BenchmarkReport {
        try run(datasetURL: datasetURL, resources: resources, speed: speed,
                config: V2PolicyConfig(mode: policy), allowSealedHoldout: allowSealedHoldout)
    }

    static func run(datasetURL: URL, resources: URL, speed: V2Speed, config: V2PolicyConfig,
                    baseURL: URL? = nil, apiKey: String? = nil,
                    confidence: PredictiveLocalModel.Confidence = .qwen3,
                    allowSealedHoldout: Bool = false) throws -> V2BenchmarkReport {
        // Enforce sealed/holdout guard BEFORE loading heavy resources.
        let dataset = try loadDataset(at: datasetURL, allowSealedHoldout: allowSealedHoldout)
        let readyStart = DispatchTime.now().uptimeNanoseconds
        let data = LayoutData.shared
        guard data.isLoaded else { throw EvalError("Missing layout dictionaries") }
        let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
        let next: NextWordIndex
        if config.mode.usesWeightedResource {
            next = try NextWordIndex.load(in: resources)
        } else {
            next = try JSONDecoder().decode(
                NextWordIndex.self,
                from: Data(contentsOf: resources.appendingPathComponent(NextWordIndex.legacyResourceName))
            )
        }
        let morphURL = resources.appendingPathComponent("morphology_ru_v1.json")
        let morphology: RussianMorphology? = FileManager.default.fileExists(atPath: morphURL.path)
            ? RussianMorphology.load(from: morphURL)
            : nil
        let modelComparison: ModelComparison?
        let querier: V2ModelQuerier?
        if (config.mode == .weightedModel || config.mode == .unified), let baseURL {
            let cmp = try ModelComparison(endpoint: baseURL, apiKey: apiKey)
            try cmp.requireReady()
            modelComparison = cmp
            querier = { query, completing, budget in
                cmp.queryForV2(query, completing: completing, maxBudgetMS: budget, confidence: confidence)
            }
        } else {
            modelComparison = nil
            querier = nil
        }
        let readyMS = elapsedMS(readyStart)
        return withExtendedLifetime(modelComparison) {
            evaluateDataset(dataset, index: index, next: next, morphology: morphology, speed: speed,
                            config: config, readyTimeMS: readyMS, modelQuerier: querier)
        }
    }
}
