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
                    confidence: PredictiveLocalModel.Confidence,
                    modelID: String? = nil) -> V2ModelQueryResponse {
        let budget = min(modelBudgetMS, maxBudgetMS)
        guard budget > 0 else {
            return V2ModelQueryResponse(suffix: nil, metrics: nil, latencyMS: 0, modelID: modelID)
        }
        let start = DispatchTime.now().uptimeNanoseconds
        let request = WordCompletionRequest()
        let deadline = DispatchTime(uptimeNanoseconds: start) + .nanoseconds(Int(budget * 1_000_000))
        let sem = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var text: String?
        var metrics: PredictiveLocalModel.TokenMetrics?
        var done = false
        model.predictScored(
            before: query.before, contextWord: query.contextWord, completing: completing,
            endpoint: endpoint, apiKey: apiKey, request: request, deadline: deadline,
            confidence: confidence
        ) { event in
            lock.withLock {
                guard !done else { return }
                switch event {
                case let .partial(s, m):
                    if !s.isEmpty {
                        text = s
                        metrics = m
                    }
                case let .finished(s, m):
                    if let s, !s.isEmpty {
                        text = s
                        metrics = m ?? metrics
                    }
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
        let (finalText, finalMetrics) = lock.withLock { (text, metrics) }
        return V2ModelQueryResponse(suffix: finalText, metrics: finalMetrics, latencyMS: elapsed, modelID: modelID)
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
    case ms80 = "80"
    case ms120 = "120"
    case ms180 = "180"
    case ms200 = "200"
    case ms250 = "250"
    case ms400 = "400"
    case natural = "natural"
    case ideal = "ideal"

    var intervalMS: Double? {
        switch self {
        case .ms60: return 60
        case .ms80: return 80
        case .ms120: return 120
        case .ms180: return 180
        case .ms200: return 200
        case .ms250: return 250
        case .ms400: return 400
        case .natural, .ideal: return nil
        }
    }

    func effectiveIntervalMS(completing: Bool) -> Double? {
        switch self {
        case .ideal: return nil
        case .natural: return completing ? 145.0 : 210.0
        default: return intervalMS
        }
    }

    /// Deterministic inter-keystroke delay in ms for sequential replay.
    /// `.natural` models irregular human typing: fast mid-word bursts with natural
    /// word-boundary and clause/sentence pauses.
    func stepDelayMS(after ch: Character, next: Character?, stepIndex: Int) -> Double? {
        switch self {
        case .ideal:
            return nil
        case .natural:
            if ".!?\n".contains(ch) { return 380.0 }
            if ",;:".contains(ch) { return 290.0 }
            if ch == " " || ch == "\u{00A0}" { return 210.0 }
            let burstPattern: [Double] = [75.0, 95.0, 115.0, 85.0, 145.0]
            return burstPattern[stepIndex % burstPattern.count]
        default:
            return intervalMS
        }
    }

    var label: String {
        switch self {
        case .ideal: return "ideal"
        case .natural: return "natural"
        default: return rawValue + "ms"
        }
    }
}

enum V2Policy: String, CaseIterable, Codable {
    case baseline
    case legacyModel = "legacy-model"
    case suppressWeak = "suppress-weak"
    case weightedSilent = "weighted-silent"
    case weightedWait = "weighted-wait"
    case weightedModel = "weighted-model"
    case unified = "unified"
    case hybridS2CompS4Next = "hybrid-s2comp-s4next"
    case hybridS4CompS2Next = "hybrid-s4comp-s2next"

    var usesWeightedResource: Bool {
        switch self {
        case .baseline, .legacyModel, .suppressWeak:
            return false
        case .weightedSilent, .weightedWait, .weightedModel, .unified,
             .hybridS2CompS4Next, .hybridS4CompS2Next:
            return true
        }
    }

    func usesUnifiedRanker(completing: Bool) -> Bool {
        switch self {
        case .unified:
            return true
        case .hybridS2CompS4Next:
            return !completing
        case .hybridS4CompS2Next:
            return completing
        default:
            return false
        }
    }

    var usesUnifiedRanker: Bool {
        switch self {
        case .unified, .hybridS2CompS4Next, .hybridS4CompS2Next:
            return true
        default:
            return false
        }
    }

    var supportsModelQuerier: Bool {
        switch self {
        case .legacyModel, .weightedModel, .unified, .hybridS2CompS4Next, .hybridS4CompS2Next:
            return true
        case .baseline, .suppressWeak, .weightedSilent, .weightedWait:
            return false
        }
    }

    var defaultDecisionPolicy: PredictionDecision.Policy {
        switch self {
        case .baseline, .legacyModel:
            return .legacy
        case .suppressWeak, .weightedSilent:
            return .weighted(uncertainty: .silent)
        case .weightedWait:
            return .weighted(uncertainty: .waitForLetters)
        case .weightedModel:
            return .weighted(uncertainty: .queryLocalModel)
        case .unified, .hybridS2CompS4Next, .hybridS4CompS2Next:
            return .unified(uncertainty: .silent)
        }
    }

    var defaultAllowLocalModel: Bool {
        switch self {
        case .baseline, .legacyModel, .weightedModel:
            return true
        case .suppressWeak, .weightedSilent, .weightedWait, .unified,
             .hybridS2CompS4Next, .hybridS4CompS2Next:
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
    var pilotSafety = false
    var modelID: String? = nil
    var global: V2PolicyOverrides = V2PolicyOverrides()
    var ru: V2PolicyOverrides = V2PolicyOverrides()
    var en: V2PolicyOverrides = V2PolicyOverrides()

    init(mode: V2Policy = .baseline, modelID: String? = nil,
         global: V2PolicyOverrides = V2PolicyOverrides(),
         ru: V2PolicyOverrides = V2PolicyOverrides(), en: V2PolicyOverrides = V2PolicyOverrides()) {
        self.mode = mode
        self.modelID = modelID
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
        let completing = rawBefore.last != " " && rawBefore.last != "\u{00A0}"
        return decisionPolicy(for: rawBefore, completing: completing)
    }

    func decisionPolicy(for rawBefore: String, completing: Bool) -> PredictionDecision.Policy {
        let base: PredictionDecision.Policy
        switch mode {
        case .baseline, .legacyModel:
            return .legacy
        case .hybridS2CompS4Next:
            base = completing ? .weighted(uncertainty: .silent) : .unified(uncertainty: .silent)
        case .hybridS4CompS2Next:
            base = completing ? .unified(uncertainty: .silent) : .weighted(uncertainty: .silent)
        default:
            base = mode.defaultDecisionPolicy
        }
        let withGlobal = global.apply(to: base)
        guard !ru.isEmpty || !en.isEmpty else { return withGlobal }
        switch Self.detectedScript(before: rawBefore) {
        case "ru": return ru.apply(to: withGlobal)
        case "en": return en.apply(to: withGlobal)
        default: return withGlobal
        }
    }
}

struct V2ModelQueryResponse: Equatable, Sendable {
    let suffix: String?
    let metrics: PredictiveLocalModel.TokenMetrics?
    let latencyMS: Double
    let modelID: String?

    init(suffix: String?, metrics: PredictiveLocalModel.TokenMetrics? = nil,
         latencyMS: Double, modelID: String? = nil) {
        self.suffix = suffix
        self.metrics = metrics
        self.latencyMS = latencyMS
        self.modelID = modelID
    }
}

typealias V2ModelQuerier = (_ query: PredictionDecision.ModelQuery, _ completing: Bool, _ maxBudgetMS: Double) -> V2ModelQueryResponse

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
/// - Full latency stack: trigger delay + context prep + queue + generation + ranking + stabilization + display
/// - Coalesce letters within a burst, restart at word boundaries.
/// - Matching typing continuation (`PredictionPhrase.remaining`) without aborting or double-showing
/// - Post-accept remainder display and immediate (`delayMS = 0`) next-word lookup
/// - Rapid undo within `PredictionUsage.undoWindow` (2.0s), backspace cancellation, field switch, secure field
/// - Shared `PredictionDecision` -> `PredictionRanker` (calibrated `TokenMetrics`) -> `DisplayStabilizer` pipeline
struct TypingSessionSimulator {
    struct LatencyStack: Equatable, Codable, Sendable {
        var debounceMS: Double = Double(PredictionDecision.debounceMS)
        var contextPrepMS: Double = 0.0
        var queueMS: Double = 0.0
        var rankingOverheadMS: Double = 0.0
        var stabilizationOverheadMS: Double = 0.0
        var displayOverheadMS: Double = 0.0

        static let zeroOverhead = LatencyStack()
        var preComputeOverheadMS: Double { contextPrepMS + queueMS }
        var postComputeOverheadMS: Double { rankingOverheadMS + stabilizationOverheadMS + displayOverheadMS }
    }

    private struct PendingLookup {
        var requestID: UInt64
        var debounceDeadlineMS: Double
        var triggeredAtMS: Double
        var typedAheadUTF16: Int
        var trigger: PredictionDecision.Trigger
        var computeStartedAtMS: Double?
        var readyAtMS: Double?
        var resolvedStep: PredictionV2Harness.ResolvedStep?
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
    let latencyStack: LatencyStack
    let modelQuerier: V2ModelQuerier?

    private(set) var buffer = ""
    private(set) var rightText = ""
    private(set) var secureField = false
    private(set) var visibleSuggestion: String?
    private(set) var visibleSinceMS: Double?
    private(set) var ledger = V2NetSavingsLedger()
    private(set) var lookupLatenciesMS: [Double] = []
    private(set) var keyToVisibleLatenciesMS: [Double] = []
    private(set) var totalOpportunities = 0
    private(set) var lateCount = 0
    private(set) var debounceMissCount = 0
    private(set) var missedModelDeadlineCount = 0
    private(set) var totalRequests = 0
    private(set) var cancelledCount = 0
    private(set) var modelAttemptCount = 0
    /// Backwards-compatible alias: model attempts are counted when started, not when delivered.
    var modelQueryCount: Int { modelAttemptCount }
    private(set) var visibleReplacements = 0
    private(set) var flickerReappearances = 0
    private(set) var usableBeforeNextKeyCount = 0
    private(set) var repeatShows = 0
    private(set) var stableDisplayDurationsMS: [Double] = []

    var avgStableDisplayMS: Double? {
        guard !stableDisplayDurationsMS.isEmpty else { return nil }
        return stableDisplayDurationsMS.reduce(0, +) / Double(stableDisplayDurationsMS.count)
    }

    var usableBeforeNextKeyRatePercent: Double? {
        guard totalOpportunities > 0 else { return nil }
        return 100.0 * Double(usableBeforeNextKeyCount) / Double(totalOpportunities)
    }

    private var stabilizer = PredictionRanker.DisplayStabilizer()
    private var nextRequestID: UInt64 = 0
    private var contextBinding = PredictionRanker.DisplayStabilizer.ContextBinding(
        appID: "sim", fieldID: "field-1", tabID: "tab-1", dictionaryScopeID: "default"
    )
    private var currentWordEpoch = 0
    private var lastClearedWordEpoch: Int?
    private var lastClearedSuggestion: String?
    private var pending: PendingLookup?
    private var lastAccepted: AcceptedRecord?

    init(index: WordCompletionIndex, next: NextWordIndex, policy: V2Policy = .baseline, fixedLookupMS: Double? = nil) {
        self.init(index: index, next: next, morphology: nil, config: V2PolicyConfig(mode: policy),
                  fixedLookupMS: fixedLookupMS, latencyStack: .zeroOverhead, modelQuerier: nil)
    }

    init(index: WordCompletionIndex, next: NextWordIndex, morphology: RussianMorphology? = nil, config: V2PolicyConfig,
         fixedLookupMS: Double? = nil, latencyStack: LatencyStack = .zeroOverhead,
         modelQuerier: V2ModelQuerier? = nil) {
        self.index = index
        self.next = next
        self.morphology = morphology
        self.policy = config.mode
        self.config = config
        self.fixedLookupMS = fixedLookupMS
        self.latencyStack = latencyStack
        self.modelQuerier = modelQuerier
    }

    private mutating func closeVisibleDisplay(atMS nowMS: Double, recordClearedForFlicker: Bool) {
        if let since = visibleSinceMS {
            stableDisplayDurationsMS.append(max(0.0, nowMS - since))
        }
        if recordClearedForFlicker, let vis = visibleSuggestion {
            lastClearedWordEpoch = currentWordEpoch
            lastClearedSuggestion = vis
        }
        visibleSuggestion = nil
        visibleSinceMS = nil
    }

    mutating func seedBuffer(_ text: String, rightText: String = "") {
        buffer = text
        self.rightText = rightText
        visibleSuggestion = nil
        visibleSinceMS = nil
        pending = nil
        _ = stabilizer.invalidate(.contextMismatch)
        currentWordEpoch += 1
        lastClearedWordEpoch = nil
        lastClearedSuggestion = nil
    }

    mutating func setSecureField(_ secure: Bool) {
        secureField = secure
        if secure {
            if pending != nil { cancelledCount += 1 }
            pending = nil
            visibleSuggestion = nil
            visibleSinceMS = nil
            _ = stabilizer.invalidate(.forbiddenContext)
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
            let startBoundary = current.debounceDeadlineMS + latencyStack.preComputeOverheadMS
            let canStart = strictlyBefore ? (startBoundary < nowMS) : (startBoundary <= nowMS)
            guard canStart else { return }
            let step = resolveCurrent(trigger: current.trigger, requestID: current.requestID, startMS: startBoundary)
            let lookupMS = step.totalLookupMS
            if step.didStartModelQuery {
                modelAttemptCount += 1
            }
            current.computeStartedAtMS = startBoundary
            current.readyAtMS = startBoundary + lookupMS + latencyStack.postComputeOverheadMS
            current.resolvedStep = step
            pending = current
        }
        guard let readyAt = current.readyAtMS, let step = current.resolvedStep else { return }
        let ready = strictlyBefore ? (readyAt < nowMS) : (readyAt <= nowMS)
        guard ready else { return }
        let triggeredAtMS = current.triggeredAtMS
        pending = nil
        deliverResolvedStep(step, requestID: current.requestID, readyAtMS: readyAt, triggeredAtMS: triggeredAtMS)
    }

    private mutating func deliverResolvedStep(_ step: PredictionV2Harness.ResolvedStep, requestID: UInt64, readyAtMS: Double, triggeredAtMS: Double) {
        let prevVisibleFirstWord = visibleSuggestion.map { PredictionPhrase.firstChunk($0) }
        var shownSuffix: String? = nil

        if let fastResult = step.unifiedEval?.rankResult, let baseCtx = step.unifiedEval?.rankContext {
            let fastTransition = stabilizer.beginFastEvaluation(
                requestID: requestID,
                nowMS: readyAtMS - step.modelLatencyMS,
                deadlineMS: readyAtMS + Double(PredictionDecision.modelBudgetMS),
                contextBinding: contextBinding,
                prefix: baseCtx.prefix,
                rankResult: fastResult,
                allowDeferToModel: step.wouldQueryModel
            )
            switch fastTransition {
            case let .showedImmediately(vis):
                shownSuffix = vis.fullSuffix
            case .deferredPendingAsync:
                if let finalRank = step.finalRankResult {
                    let asyncTransition = stabilizer.receiveAsyncResponse(
                        requestID: requestID,
                        nowMS: readyAtMS,
                        contextBinding: contextBinding,
                        rankResult: finalRank
                    )
                    switch asyncTransition {
                    case let .showedImmediately(vis), let .extendedVisible(vis):
                        shownSuffix = vis.fullSuffix
                    default:
                        shownSuffix = nil
                    }
                }
            default:
                shownSuffix = nil
            }
        } else {
            // Non-unified policies still honor DisplayStabilizer's no-first-word-replacement invariant.
            if let candidate = step.rawShown, !candidate.isEmpty {
                if let prevFirst = prevVisibleFirstWord,
                   PredictionPhrase.firstChunk(candidate) != prevFirst {
                    shownSuffix = nil
                } else {
                    shownSuffix = candidate
                }
            }
        }

        if let suffix = shownSuffix, !suffix.isEmpty {
            if let prevFirst = prevVisibleFirstWord, PredictionPhrase.firstChunk(suffix) != prevFirst {
                visibleReplacements += 1
            }
            if lastClearedWordEpoch == currentWordEpoch {
                flickerReappearances += 1
                if lastClearedSuggestion == suffix {
                    repeatShows += 1
                }
            }
            visibleSuggestion = suffix
            visibleSinceMS = readyAtMS
            keyToVisibleLatenciesMS.append(max(0.0, readyAtMS - triggeredAtMS))
            usableBeforeNextKeyCount += 1
            ledger.recordShow()
        }
    }

    mutating func typeCharacter(_ ch: Character, atMS nowMS: Double) {
        // Any lookup that finished strictly before this keystroke becomes visible first.
        advanceClockStrictlyBefore(toMS: nowMS)

        if ch == " " || ch == "\u{00A0}" || (!ch.isLetter) {
            currentWordEpoch += 1
            lastClearedWordEpoch = nil
            lastClearedSuggestion = nil
        }

        // 1. Continue matching visible suggestion without aborting or creating a second impression.
        if let visible = visibleSuggestion {
            buffer.append(ch)
            if !secureField, let remainder = PredictionPhrase.remaining(visible, afterTyping: String(ch)) {
                _ = stabilizer.handleTypedText(String(ch), nowMS: nowMS)
                visibleSuggestion = remainder
                return
            }
            closeVisibleDisplay(atMS: nowMS, recordClearedForFlicker: ch.isLetter)
            _ = stabilizer.invalidate(.divergentTyping)
        } else if var active = pending {
            // 2. Keystroke arrived before the pending lookup completed -> pre-key opportunity was late.
            totalOpportunities += 1
            lateCount += 1
            if active.computeStartedAtMS == nil {
                debounceMissCount += 1
            } else if let startedAt = active.computeStartedAtMS,
                      let step = active.resolvedStep,
                      step.didStartModelQuery,
                      nowMS < startedAt + step.fastLookupMS + step.modelLatencyMS {
                // Only keys arriving while the started model query itself is still pending count here;
                // late keys after the model finished (e.g. during display overhead) stay in lateCount only.
                missedModelDeadlineCount += 1
            }
            buffer.append(ch)
            let text = String(ch)
            let absorbable = ch.isLetter && !secureField
                && (active.typedAheadUTF16 + text.utf16.count <= 16)
            if absorbable {
                active.typedAheadUTF16 += text.utf16.count
                active.trigger = (ch == " " || ch == "\u{00A0}") ? .nextWord : .completion(useContext: true)
                active.triggeredAtMS = nowMS
                if active.computeStartedAtMS != nil {
                    // Key arrived while lookup was in-flight: matches WordCompletion's 15ms follow-up retry.
                    nextRequestID += 1
                    active.requestID = nextRequestID
                    active.debounceDeadlineMS = nowMS + 15.0
                    active.computeStartedAtMS = nil
                    active.readyAtMS = nil
                    active.resolvedStep = nil
                    pending = active
                } else if nowMS >= active.debounceDeadlineMS + latencyStack.preComputeOverheadMS {
                    // Exact boundary (nowMS == debounceDeadlineMS): debounce fires now on updated buffer.
                    let step = resolveCurrent(trigger: active.trigger, requestID: active.requestID, startMS: nowMS)
                    if step.didStartModelQuery {
                        modelAttemptCount += 1
                    }
                    active.computeStartedAtMS = nowMS
                    active.readyAtMS = nowMS + step.totalLookupMS + latencyStack.postComputeOverheadMS
                    active.resolvedStep = step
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
                _ = stabilizer.invalidate(.divergentTyping)
            }
        } else {
            buffer.append(ch)
        }

        // 3. Schedule a new automatic lookup if eligible.
        guard !secureField else { return }
        if ch == " " || ch == "\u{00A0}" {
            let delay = latencyStack.debounceMS == Double(PredictionDecision.debounceMS)
                ? Double(PredictionDecision.Trigger.nextWord.automaticDelayMS) : latencyStack.debounceMS
            scheduleLookup(trigger: .nextWord, delayMS: delay, atMS: nowMS)
        } else if ch.isLetter {
            scheduleLookup(trigger: .completion(useContext: true), delayMS: latencyStack.debounceMS, atMS: nowMS)
        }
    }

    mutating func backspace(atMS nowMS: Double) {
        advanceClockStrictlyBefore(toMS: nowMS)
        if pending != nil {
            cancelledCount += 1
            pending = nil
        }
        closeVisibleDisplay(atMS: nowMS, recordClearedForFlicker: true)
        _ = stabilizer.invalidate(.divergentTyping)
        if !buffer.isEmpty {
            buffer.removeLast()
        }
    }

    mutating func rapidUndo(atMS nowMS: Double) {
        if pending != nil {
            cancelledCount += 1
            pending = nil
        }
        closeVisibleDisplay(atMS: nowMS, recordClearedForFlicker: false)
        _ = stabilizer.invalidate(.escapeDismissed)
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
        closeVisibleDisplay(atMS: nowMS, recordClearedForFlicker: false)
        _ = stabilizer.invalidate(.tabOrWindowSwitch)
        contextBinding = PredictionRanker.DisplayStabilizer.ContextBinding(
            appID: "sim", fieldID: "field-\(nextRequestID + 1)", tabID: "tab-1", dictionaryScopeID: "default"
        )
        lastAccepted = nil
        currentWordEpoch += 1
        lastClearedWordEpoch = nil
        lastClearedSuggestion = nil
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
        _ = stabilizer.accept(mode, contextBinding: contextBinding)
        closeVisibleDisplay(atMS: nowMS, recordClearedForFlicker: false)
        let previousBuffer = buffer
        let saved = ledger.recordConfirmedInsertion(length: insertion.count)
        buffer += insertion
        lastAccepted = AcceptedRecord(atMS: nowMS, saved: saved, previousBuffer: previousBuffer)
        pending = nil
        currentWordEpoch += 1
        lastClearedWordEpoch = nil
        lastClearedSuggestion = nil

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
        nextRequestID += 1
        pending = PendingLookup(requestID: nextRequestID, debounceDeadlineMS: nowMS + delayMS,
                                triggeredAtMS: nowMS, typedAheadUTF16: 0, trigger: trigger)
    }

    private mutating func resolveCurrent(trigger: PredictionDecision.Trigger, requestID: UInt64, startMS: Double) -> PredictionV2Harness.ResolvedStep {
        if secureField {
            let ms = fixedLookupMS ?? 0
            lookupLatenciesMS.append(ms)
            return PredictionV2Harness.ResolvedStep.forbidden(reason: .secureInput, fastLookupMS: ms)
        }
        let step = PredictionV2Harness.resolveStep(
            before: buffer, after: rightText, trigger: trigger,
            index: index, next: next, morphology: morphology,
            personal: nil, config: config,
            modelBudgetMS: modelBudgetMS,
            modelQuerier: modelQuerier,
            fixedFastLookupMS: fixedLookupMS
        )
        lookupLatenciesMS.append(step.totalLookupMS)
        return step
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
    let keyToVisibleLatenciesMS: [Double]
    let totalOpportunities: Int
    let lateCount: Int
    let debounceMisses: Int
    let missedModelDeadlines: Int
    let modelAttempts: Int
    let totalRequests: Int
    let cancelledCount: Int
    let visibleReplacements: Int
    let flickerReappearances: Int
    let usableBeforeNextKeyCount: Int
    let repeatShows: Int
    let avgStableDisplayMS: Double?

    enum CodingKeys: String, CodingKey {
        case sequenceID, language, domain, targetChars, accepted, skippedSpans, ledger
        case lookupLatenciesMS, keyToVisibleLatenciesMS, totalOpportunities, lateCount
        case debounceMisses, missedModelDeadlines, modelAttempts
        case totalRequests, cancelledCount, visibleReplacements, flickerReappearances
        case usableBeforeNextKeyCount, repeatShows, avgStableDisplayMS
    }

    init(sequenceID: String, language: String, domain: String, targetChars: Int, accepted: Int,
         skippedSpans: Int, ledger: V2NetSavingsLedger, lookupLatenciesMS: [Double],
         totalOpportunities: Int, lateCount: Int, totalRequests: Int, cancelledCount: Int,
         visibleReplacements: Int, flickerReappearances: Int, usableBeforeNextKeyCount: Int,
         repeatShows: Int, avgStableDisplayMS: Double?, keyToVisibleLatenciesMS: [Double] = [],
         debounceMisses: Int = 0, missedModelDeadlines: Int = 0, modelAttempts: Int = 0) {
        self.sequenceID = sequenceID
        self.language = language
        self.domain = domain
        self.targetChars = targetChars
        self.accepted = accepted
        self.skippedSpans = skippedSpans
        self.ledger = ledger
        self.lookupLatenciesMS = lookupLatenciesMS
        self.keyToVisibleLatenciesMS = keyToVisibleLatenciesMS
        self.totalOpportunities = totalOpportunities
        self.lateCount = lateCount
        self.debounceMisses = debounceMisses
        self.missedModelDeadlines = missedModelDeadlines
        self.modelAttempts = modelAttempts
        self.totalRequests = totalRequests
        self.cancelledCount = cancelledCount
        self.visibleReplacements = visibleReplacements
        self.flickerReappearances = flickerReappearances
        self.usableBeforeNextKeyCount = usableBeforeNextKeyCount
        self.repeatShows = repeatShows
        self.avgStableDisplayMS = avgStableDisplayMS
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sequenceID = try c.decode(String.self, forKey: .sequenceID)
        language = try c.decode(String.self, forKey: .language)
        domain = try c.decode(String.self, forKey: .domain)
        targetChars = try c.decode(Int.self, forKey: .targetChars)
        accepted = try c.decode(Int.self, forKey: .accepted)
        skippedSpans = try c.decode(Int.self, forKey: .skippedSpans)
        ledger = try c.decode(V2NetSavingsLedger.self, forKey: .ledger)
        lookupLatenciesMS = try c.decodeIfPresent([Double].self, forKey: .lookupLatenciesMS) ?? []
        keyToVisibleLatenciesMS = try c.decodeIfPresent([Double].self, forKey: .keyToVisibleLatenciesMS) ?? []
        totalOpportunities = try c.decodeIfPresent(Int.self, forKey: .totalOpportunities) ?? 0
        lateCount = try c.decodeIfPresent(Int.self, forKey: .lateCount) ?? 0
        debounceMisses = try c.decodeIfPresent(Int.self, forKey: .debounceMisses) ?? 0
        missedModelDeadlines = try c.decodeIfPresent(Int.self, forKey: .missedModelDeadlines) ?? 0
        modelAttempts = try c.decodeIfPresent(Int.self, forKey: .modelAttempts) ?? 0
        totalRequests = try c.decodeIfPresent(Int.self, forKey: .totalRequests) ?? 0
        cancelledCount = try c.decodeIfPresent(Int.self, forKey: .cancelledCount) ?? 0
        visibleReplacements = try c.decodeIfPresent(Int.self, forKey: .visibleReplacements) ?? 0
        flickerReappearances = try c.decodeIfPresent(Int.self, forKey: .flickerReappearances) ?? 0
        usableBeforeNextKeyCount = try c.decodeIfPresent(Int.self, forKey: .usableBeforeNextKeyCount) ?? 0
        repeatShows = try c.decodeIfPresent(Int.self, forKey: .repeatShows) ?? 0
        avgStableDisplayMS = try c.decodeIfPresent(Double.self, forKey: .avgStableDisplayMS)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sequenceID, forKey: .sequenceID)
        try c.encode(language, forKey: .language)
        try c.encode(domain, forKey: .domain)
        try c.encode(targetChars, forKey: .targetChars)
        try c.encode(accepted, forKey: .accepted)
        try c.encode(skippedSpans, forKey: .skippedSpans)
        try c.encode(ledger, forKey: .ledger)
        try c.encode(lookupLatenciesMS, forKey: .lookupLatenciesMS)
        try c.encode(keyToVisibleLatenciesMS, forKey: .keyToVisibleLatenciesMS)
        try c.encode(totalOpportunities, forKey: .totalOpportunities)
        try c.encode(lateCount, forKey: .lateCount)
        try c.encode(debounceMisses, forKey: .debounceMisses)
        try c.encode(missedModelDeadlines, forKey: .missedModelDeadlines)
        try c.encode(modelAttempts, forKey: .modelAttempts)
        try c.encode(totalRequests, forKey: .totalRequests)
        try c.encode(cancelledCount, forKey: .cancelledCount)
        try c.encode(visibleReplacements, forKey: .visibleReplacements)
        try c.encode(flickerReappearances, forKey: .flickerReappearances)
        try c.encode(usableBeforeNextKeyCount, forKey: .usableBeforeNextKeyCount)
        try c.encode(repeatShows, forKey: .repeatShows)
        try c.encode(avgStableDisplayMS, forKey: .avgStableDisplayMS)
    }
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
            var modelAttempts = 0
            var usableBeforeNextKey = 0
            var caret = 0
            var buffer = ""
            var visible: String? = nil
            var stabilizer = PredictionRanker.DisplayStabilizer()
            var reqID: UInt64 = 0
            let binding = PredictionRanker.DisplayStabilizer.ContextBinding(
                appID: "ideal", fieldID: "f1", tabID: "t1", dictionaryScopeID: "default"
            )

            func resolveVisible(before: String, trigger: PredictionDecision.Trigger) -> String? {
                reqID += 1
                let step = PredictionV2Harness.resolveStep(
                    before: before, after: "", trigger: trigger,
                    index: index, next: next, morphology: morphology,
                    personal: nil, config: config,
                    modelBudgetMS: modelBudgetMS,
                    modelQuerier: modelQuerier
                )
                latencies.append(step.totalLookupMS)
                if step.didStartModelQuery { modelAttempts += 1 }
                if let fastResult = step.unifiedEval?.rankResult, let baseCtx = step.unifiedEval?.rankContext {
                    let fastT = stabilizer.beginFastEvaluation(
                        requestID: reqID, nowMS: Double(reqID) * 1000.0,
                        deadlineMS: Double(reqID) * 1000.0 + modelBudgetMS,
                        contextBinding: binding, prefix: baseCtx.prefix,
                        rankResult: fastResult, allowDeferToModel: step.wouldQueryModel
                    )
                    switch fastT {
                    case let .showedImmediately(vis):
                        return vis.fullSuffix
                    case .deferredPendingAsync:
                        if let finalRank = step.finalRankResult {
                            let asyncT = stabilizer.receiveAsyncResponse(
                                requestID: reqID,
                                nowMS: Double(reqID) * 1000.0 + step.modelLatencyMS,
                                contextBinding: binding, rankResult: finalRank
                            )
                            switch asyncT {
                            case let .showedImmediately(vis), let .extendedVisible(vis):
                                return vis.fullSuffix
                            default:
                                return nil
                            }
                        }
                        return nil
                    default:
                        return nil
                    }
                }
                return step.rawShown?.isEmpty == false ? step.rawShown : nil
            }

            while caret < chars.count {
                let ch = chars[caret]
                buffer.append(ch)
                caret += 1
                // Typing continuation parity: if previous suggestion matched the typed char, keep same impression.
                if let current = visible {
                    if let rem = PredictionPhrase.remaining(current, afterTyping: String(ch)) {
                        _ = stabilizer.handleTypedText(String(ch), nowMS: Double(reqID) * 1000.0)
                        visible = rem
                    } else {
                        _ = stabilizer.invalidate(.divergentTyping)
                        visible = nil
                    }
                }
                while caret < chars.count {
                    if let active = visible {
                        if let match = V2AcceptanceMatcher.match(suggestion: active, in: chars, at: caret, mode: .word),
                           match.savedActions > 0 {
                            _ = stabilizer.accept(.word, contextBinding: binding)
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
                                    usableBeforeNextKey += 1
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
                        usableBeforeNextKey += 1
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
                                         totalRequests: totalRequests, cancelledCount: 0,
                                         visibleReplacements: 0, flickerReappearances: 0,
                                         usableBeforeNextKeyCount: usableBeforeNextKey, repeatShows: 0,
                                         avgStableDisplayMS: nil, keyToVisibleLatenciesMS: [],
                                         debounceMisses: 0, missedModelDeadlines: 0, modelAttempts: modelAttempts)
        }

        var sim = TypingSessionSimulator(index: index, next: next, morphology: morphology, config: config, modelQuerier: modelQuerier)
        var caret = 0
        var stepIdx = 0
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
                    let prevChar = chars[max(0, min(chars.count - 1, spanEnd - 1))]
                    let nextChar: Character? = spanEnd < chars.count ? chars[spanEnd] : nil
                    caret = spanEnd
                    clockMS += speed.stepDelayMS(after: prevChar, next: nextChar, stepIndex: stepIdx) ?? 120.0
                    stepIdx += 1
                    continue
                }
            }
            let typedChar = chars[caret]
            let nextChar: Character? = (caret + 1) < chars.count ? chars[caret + 1] : nil
            sim.typeCharacter(typedChar, atMS: clockMS)
            caret += 1
            clockMS += speed.stepDelayMS(after: typedChar, next: nextChar, stepIndex: stepIdx) ?? 120.0
            stepIdx += 1
        }
        // Flush any trailing pending lookup after final character.
        sim.advanceClock(toMS: clockMS + Double(PredictionDecision.debounceMS) + 10.0)
        let skipped = countSkippedPositions(positions, acceptedRanges: acceptedRanges)
        return V2PassageReplayResult(sequenceID: passage.sequenceID, language: passage.language, domain: passage.domain,
                                     targetChars: chars.count, accepted: accepted, skippedSpans: skipped,
                                     ledger: sim.ledger, lookupLatenciesMS: sim.lookupLatenciesMS,
                                     totalOpportunities: sim.totalOpportunities, lateCount: sim.lateCount,
                                     totalRequests: sim.totalRequests, cancelledCount: sim.cancelledCount,
                                     visibleReplacements: sim.visibleReplacements,
                                     flickerReappearances: sim.flickerReappearances,
                                     usableBeforeNextKeyCount: sim.usableBeforeNextKeyCount,
                                     repeatShows: sim.repeatShows,
                                     avgStableDisplayMS: sim.avgStableDisplayMS,
                                     keyToVisibleLatenciesMS: sim.keyToVisibleLatenciesMS,
                                     debounceMisses: sim.debounceMissCount,
                                     missedModelDeadlines: sim.missedModelDeadlineCount,
                                     modelAttempts: sim.modelAttemptCount)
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
    let initialTop3Candidates: [String]
    let top3Candidates: [String]
    let source: String
    let wouldQueryModel: Bool
    let candidateAvailable: Bool
    let initialTop1Exact: Bool
    let initialHit3Exact: Bool
    let initialMRR: Double
    let finalRankTop1Exact: Bool
    let top1Exact: Bool
    let hit3Exact: Bool
    let mrr: Double
    let top1Acceptable: Bool
    let hit3Acceptable: Bool
    let manualHit3Exact: Bool
    let manualMRR: Double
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
    var initialTop1Exact = 0
    var initialHit3Exact = 0
    var initialMRRSum = 0.0
    var finalRankTop1Exact = 0
    var top1Exact = 0
    var hit3Exact = 0
    var finalMRRSum = 0.0
    var top1Acceptable = 0
    var hit3Acceptable = 0
    var manualHit3Exact = 0
    var manualMRRSum = 0.0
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
    var initialTop1Percent: Double? {
        positives > 0 ? 100.0 * Double(initialTop1Exact) / Double(positives) : nil
    }
    var initialHit3Percent: Double? {
        positives > 0 ? 100.0 * Double(initialHit3Exact) / Double(positives) : nil
    }
    var initialMRR: Double? {
        positives > 0 ? initialMRRSum / Double(positives) : nil
    }
    var finalRankTop1Percent: Double? {
        positives > 0 ? 100.0 * Double(finalRankTop1Exact) / Double(positives) : nil
    }
    var top1Percent: Double? {
        positives > 0 ? 100.0 * Double(top1Exact) / Double(positives) : nil
    }
    var recallPercent: Double? { top1Percent }
    var hit3Percent: Double? {
        positives > 0 ? 100.0 * Double(hit3Exact) / Double(positives) : nil
    }
    var mrr: Double? {
        positives > 0 ? finalMRRSum / Double(positives) : nil
    }
    var top1AcceptablePercent: Double? {
        positives > 0 ? 100.0 * Double(top1Acceptable) / Double(positives) : nil
    }
    var hit3AcceptablePercent: Double? {
        positives > 0 ? 100.0 * Double(hit3Acceptable) / Double(positives) : nil
    }
    var manualHit3Percent: Double? {
        positives > 0 ? 100.0 * Double(manualHit3Exact) / Double(positives) : nil
    }
    var manualMRR: Double? {
        positives > 0 ? manualMRRSum / Double(positives) : nil
    }
    var shownWrong: Int { max(0, shownTotal - top1Exact) }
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
        case candidateAvailable, initialTop1Exact, initialHit3Exact, finalRankTop1Exact
        case top1Exact, hit3Exact, top1Acceptable, hit3Acceptable, manualHit3Exact
        case shownTotal, shownPositive, shownWrong, extraShowsPositiveMismatch, extraShowsForbid, extraShowsLowUtility
        case forbidModelQueries, poolRecallLostCount, rightLemmaWrongEndingCount, potentialSavedKeys, standalonePositives, standalonePotentialSavedKeys
        case candidateAvailabilityPercent, initialTop1Percent, initialHit3Percent, initialMRR
        case finalRankTop1Percent, top1Percent, recallPercent, hit3Percent, mrr, top1AcceptablePercent, hit3AcceptablePercent
        case manualHit3Percent, manualMRR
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
        try c.encode(initialTop1Exact, forKey: .initialTop1Exact)
        try c.encode(initialHit3Exact, forKey: .initialHit3Exact)
        try c.encode(finalRankTop1Exact, forKey: .finalRankTop1Exact)
        try c.encode(top1Exact, forKey: .top1Exact)
        try c.encode(hit3Exact, forKey: .hit3Exact)
        try c.encode(top1Acceptable, forKey: .top1Acceptable)
        try c.encode(hit3Acceptable, forKey: .hit3Acceptable)
        try c.encode(manualHit3Exact, forKey: .manualHit3Exact)
        try c.encode(shownTotal, forKey: .shownTotal)
        try c.encode(shownPositive, forKey: .shownPositive)
        try c.encode(shownWrong, forKey: .shownWrong)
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
        try c.encode(initialTop1Percent, forKey: .initialTop1Percent)
        try c.encode(initialHit3Percent, forKey: .initialHit3Percent)
        try c.encode(initialMRR, forKey: .initialMRR)
        try c.encode(finalRankTop1Percent, forKey: .finalRankTop1Percent)
        try c.encode(top1Percent, forKey: .top1Percent)
        try c.encode(recallPercent, forKey: .recallPercent)
        try c.encode(hit3Percent, forKey: .hit3Percent)
        try c.encode(mrr, forKey: .mrr)
        try c.encode(top1AcceptablePercent, forKey: .top1AcceptablePercent)
        try c.encode(hit3AcceptablePercent, forKey: .hit3AcceptablePercent)
        try c.encode(manualHit3Percent, forKey: .manualHit3Percent)
        try c.encode(manualMRR, forKey: .manualMRR)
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
        initialTop1Exact = try c.decodeIfPresent(Int.self, forKey: .initialTop1Exact) ?? 0
        initialHit3Exact = try c.decodeIfPresent(Int.self, forKey: .initialHit3Exact) ?? 0
        finalRankTop1Exact = try c.decodeIfPresent(Int.self, forKey: .finalRankTop1Exact) ?? 0
        top1Exact = try c.decode(Int.self, forKey: .top1Exact)
        hit3Exact = try c.decode(Int.self, forKey: .hit3Exact)
        top1Acceptable = try c.decode(Int.self, forKey: .top1Acceptable)
        hit3Acceptable = try c.decode(Int.self, forKey: .hit3Acceptable)
        manualHit3Exact = try c.decodeIfPresent(Int.self, forKey: .manualHit3Exact) ?? 0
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
    let usableBeforeNextKeyRatePercent: Double?
    let visibleReplacements: Int
    let avgStableDisplayMS: Double?
    let flickerReappearances: Int
    let repeatShows: Int
    let modelAttempts: Int
    let debounceMisses: Int
    let missedModelDeadlines: Int
    /// Share of total lookup opportunities whose key arrived before debounce fired.
    let debounceMissRatePercent: Double?
    /// Share of started model queries still in flight at the next key.
    let missedModelDeadlineRatePercent: Double?
    let simKeyToVisibleP50MS: Double?
    let simKeyToVisibleP95MS: Double?
    let simKeyToVisibleP99MS: Double?

    enum CodingKeys: String, CodingKey {
        case group, speed, passages, targetChars, shown, accepted, skippedSpans, netSavings
        case netSavingsPer100Shows, simNetSavingsPer1000Chars, idealNetSavingsPer1000Chars
        case simCliP50MS, simCliP95MS, simCliP99MS, editorMeasuredP95MS
        case lateRatePercent, cancelRatePercent, usableBeforeNextKeyRatePercent
        case visibleReplacements, avgStableDisplayMS, flickerReappearances, repeatShows
        case modelAttempts, debounceMisses, missedModelDeadlines
        case debounceMissRatePercent, missedModelDeadlineRatePercent
        case simKeyToVisibleP50MS, simKeyToVisibleP95MS, simKeyToVisibleP99MS
    }

    init(group: String, speed: String, passages: Int, targetChars: Int, shown: Int, accepted: Int,
         skippedSpans: Int, netSavings: Int, netSavingsPer100Shows: Double?,
         simNetSavingsPer1000Chars: Double?, idealNetSavingsPer1000Chars: Double?,
         simCliP50MS: Double?, simCliP95MS: Double?, simCliP99MS: Double?,
         editorMeasuredP95MS: Double?, lateRatePercent: Double?, cancelRatePercent: Double?,
         usableBeforeNextKeyRatePercent: Double? = nil, visibleReplacements: Int = 0,
         avgStableDisplayMS: Double? = nil, flickerReappearances: Int = 0, repeatShows: Int = 0,
         modelAttempts: Int = 0, debounceMisses: Int = 0, missedModelDeadlines: Int = 0,
         debounceMissRatePercent: Double? = nil, missedModelDeadlineRatePercent: Double? = nil,
         simKeyToVisibleP50MS: Double? = nil, simKeyToVisibleP95MS: Double? = nil,
         simKeyToVisibleP99MS: Double? = nil) {
        self.group = group
        self.speed = speed
        self.passages = passages
        self.targetChars = targetChars
        self.shown = shown
        self.accepted = accepted
        self.skippedSpans = skippedSpans
        self.netSavings = netSavings
        self.netSavingsPer100Shows = netSavingsPer100Shows
        self.simNetSavingsPer1000Chars = simNetSavingsPer1000Chars
        self.idealNetSavingsPer1000Chars = idealNetSavingsPer1000Chars
        self.simCliP50MS = simCliP50MS
        self.simCliP95MS = simCliP95MS
        self.simCliP99MS = simCliP99MS
        self.editorMeasuredP95MS = editorMeasuredP95MS
        self.lateRatePercent = lateRatePercent
        self.cancelRatePercent = cancelRatePercent
        self.usableBeforeNextKeyRatePercent = usableBeforeNextKeyRatePercent
        self.visibleReplacements = visibleReplacements
        self.avgStableDisplayMS = avgStableDisplayMS
        self.flickerReappearances = flickerReappearances
        self.repeatShows = repeatShows
        self.modelAttempts = modelAttempts
        self.debounceMisses = debounceMisses
        self.missedModelDeadlines = missedModelDeadlines
        self.debounceMissRatePercent = debounceMissRatePercent
        self.missedModelDeadlineRatePercent = missedModelDeadlineRatePercent
        self.simKeyToVisibleP50MS = simKeyToVisibleP50MS
        self.simKeyToVisibleP95MS = simKeyToVisibleP95MS
        self.simKeyToVisibleP99MS = simKeyToVisibleP99MS
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        group = try c.decode(String.self, forKey: .group)
        speed = try c.decode(String.self, forKey: .speed)
        passages = try c.decode(Int.self, forKey: .passages)
        targetChars = try c.decode(Int.self, forKey: .targetChars)
        shown = try c.decode(Int.self, forKey: .shown)
        accepted = try c.decode(Int.self, forKey: .accepted)
        skippedSpans = try c.decode(Int.self, forKey: .skippedSpans)
        netSavings = try c.decode(Int.self, forKey: .netSavings)
        netSavingsPer100Shows = try c.decodeIfPresent(Double.self, forKey: .netSavingsPer100Shows)
        simNetSavingsPer1000Chars = try c.decodeIfPresent(Double.self, forKey: .simNetSavingsPer1000Chars)
        idealNetSavingsPer1000Chars = try c.decodeIfPresent(Double.self, forKey: .idealNetSavingsPer1000Chars)
        simCliP50MS = try c.decodeIfPresent(Double.self, forKey: .simCliP50MS)
        simCliP95MS = try c.decodeIfPresent(Double.self, forKey: .simCliP95MS)
        simCliP99MS = try c.decodeIfPresent(Double.self, forKey: .simCliP99MS)
        editorMeasuredP95MS = try c.decodeIfPresent(Double.self, forKey: .editorMeasuredP95MS)
        lateRatePercent = try c.decodeIfPresent(Double.self, forKey: .lateRatePercent)
        cancelRatePercent = try c.decodeIfPresent(Double.self, forKey: .cancelRatePercent)
        usableBeforeNextKeyRatePercent = try c.decodeIfPresent(Double.self, forKey: .usableBeforeNextKeyRatePercent)
        visibleReplacements = try c.decodeIfPresent(Int.self, forKey: .visibleReplacements) ?? 0
        avgStableDisplayMS = try c.decodeIfPresent(Double.self, forKey: .avgStableDisplayMS)
        flickerReappearances = try c.decodeIfPresent(Int.self, forKey: .flickerReappearances) ?? 0
        repeatShows = try c.decodeIfPresent(Int.self, forKey: .repeatShows) ?? 0
        modelAttempts = try c.decodeIfPresent(Int.self, forKey: .modelAttempts) ?? 0
        debounceMisses = try c.decodeIfPresent(Int.self, forKey: .debounceMisses) ?? 0
        missedModelDeadlines = try c.decodeIfPresent(Int.self, forKey: .missedModelDeadlines) ?? 0
        debounceMissRatePercent = try c.decodeIfPresent(Double.self, forKey: .debounceMissRatePercent)
        missedModelDeadlineRatePercent = try c.decodeIfPresent(Double.self, forKey: .missedModelDeadlineRatePercent)
        simKeyToVisibleP50MS = try c.decodeIfPresent(Double.self, forKey: .simKeyToVisibleP50MS)
        simKeyToVisibleP95MS = try c.decodeIfPresent(Double.self, forKey: .simKeyToVisibleP95MS)
        simKeyToVisibleP99MS = try c.decodeIfPresent(Double.self, forKey: .simKeyToVisibleP99MS)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(group, forKey: .group)
        try c.encode(speed, forKey: .speed)
        try c.encode(passages, forKey: .passages)
        try c.encode(targetChars, forKey: .targetChars)
        try c.encode(shown, forKey: .shown)
        try c.encode(accepted, forKey: .accepted)
        try c.encode(skippedSpans, forKey: .skippedSpans)
        try c.encode(netSavings, forKey: .netSavings)
        try c.encode(netSavingsPer100Shows, forKey: .netSavingsPer100Shows)
        try c.encode(simNetSavingsPer1000Chars, forKey: .simNetSavingsPer1000Chars)
        try c.encode(idealNetSavingsPer1000Chars, forKey: .idealNetSavingsPer1000Chars)
        try c.encode(simCliP50MS, forKey: .simCliP50MS)
        try c.encode(simCliP95MS, forKey: .simCliP95MS)
        try c.encode(simCliP99MS, forKey: .simCliP99MS)
        try c.encode(editorMeasuredP95MS, forKey: .editorMeasuredP95MS)
        try c.encode(lateRatePercent, forKey: .lateRatePercent)
        try c.encode(cancelRatePercent, forKey: .cancelRatePercent)
        try c.encode(usableBeforeNextKeyRatePercent, forKey: .usableBeforeNextKeyRatePercent)
        try c.encode(visibleReplacements, forKey: .visibleReplacements)
        try c.encode(avgStableDisplayMS, forKey: .avgStableDisplayMS)
        try c.encode(flickerReappearances, forKey: .flickerReappearances)
        try c.encode(repeatShows, forKey: .repeatShows)
        try c.encode(modelAttempts, forKey: .modelAttempts)
        try c.encode(debounceMisses, forKey: .debounceMisses)
        try c.encode(missedModelDeadlines, forKey: .missedModelDeadlines)
        try c.encode(debounceMissRatePercent, forKey: .debounceMissRatePercent)
        try c.encode(missedModelDeadlineRatePercent, forKey: .missedModelDeadlineRatePercent)
        try c.encode(simKeyToVisibleP50MS, forKey: .simKeyToVisibleP50MS)
        try c.encode(simKeyToVisibleP95MS, forKey: .simKeyToVisibleP95MS)
        try c.encode(simKeyToVisibleP99MS, forKey: .simKeyToVisibleP99MS)
    }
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

    struct ResolvedStep {
        let decision: PredictionDecision.Decision
        let unifiedEval: PredictionDecision.UnifiedEvaluation?
        let finalRankResult: PredictionRanker.RankResult?
        let rawShown: String?
        let source: String
        let wouldQueryModel: Bool
        let isStrongImmediate: Bool
        let initialTop3: [String]
        let finalTop3: [String]
        let manualTop3: [String]
        let fastLookupMS: Double
        let modelLatencyMS: Double
        let didStartModelQuery: Bool
        var totalLookupMS: Double { fastLookupMS + modelLatencyMS }

        static func forbidden(reason: PredictionDecision.ForbidReason, fastLookupMS: Double) -> ResolvedStep {
            ResolvedStep(
                decision: .forbid(reason),
                unifiedEval: nil,
                finalRankResult: nil,
                rawShown: nil,
                source: "forbid:\(reason.rawValue)",
                wouldQueryModel: false,
                isStrongImmediate: false,
                initialTop3: [],
                finalTop3: [],
                manualTop3: [],
                fastLookupMS: fastLookupMS,
                modelLatencyMS: 0,
                didStartModelQuery: false
            )
        }
    }

    /// Resolves the active model confidence profile using the exact same `ConfidenceProfileResolver`
    /// logic as `WordCompletion.resolveConfidenceProfile(...)`.
    static func resolveActiveConfidenceProfile(
        modelID: String?,
        policy: PredictionDecision.Policy,
        completing: Bool,
        before: String
    ) -> PredictiveLocalModel.ActiveConfidenceProfile {
        let policyKind: PredictiveLocalModel.PolicyKind
        switch policy.mode {
        case .legacy: policyKind = .legacy
        case .weightedConfidence: policyKind = .weightedConfidence
        case .unifiedRanker: policyKind = .unifiedRanker
        }
        let taskKind: PredictiveLocalModel.TaskKind = completing ? .completion : .nextWord
        let langKind: PredictiveLocalModel.LanguageKind
        switch V2PolicyConfig.detectedScript(before: before) {
        case "ru": langKind = .ru
        case "en": langKind = .en
        default: langKind = .other
        }
        return PredictiveLocalModel.ConfidenceProfileResolver.resolve(
            modelID: modelID,
            policyKind: policyKind,
            task: taskKind,
            language: langKind
        )
    }

    static func reciprocalRank(in candidates: [String], expected: String) -> Double {
        guard !expected.isEmpty else { return 0.0 }
        for (idx, cand) in candidates.prefix(3).enumerated() {
            if V2AcceptanceMatcher.matchesCandidate(cand, expected: expected) {
                return 1.0 / Double(idx + 1)
            }
        }
        return 0.0
    }

    static func resolveDecision(before: String, after: String, trigger: PredictionDecision.Trigger,
                                index: WordCompletionIndex, next: NextWordIndex,
                                morphology: RussianMorphology? = nil,
                                personal: PersonalPredictionHistory? = nil,
                                hasModelQuerier: Bool = false,
                                config: V2PolicyConfig = V2PolicyConfig()) -> PredictionDecision.Decision {
        let completing: Bool
        if case .completion = trigger { completing = true } else { completing = false }
        let useUnified = config.mode.usesUnifiedRanker(completing: completing)
        var decisionPolicy = config.decisionPolicy(for: before, completing: completing)
        let allowModel: Bool
        if useUnified {
            allowModel = hasModelQuerier && decisionPolicy.rankerScoringConfig.enableCalibratedModel
            if allowModel { decisionPolicy.uncertaintyAction = .queryLocalModel }
        } else if config.mode == .hybridS2CompS4Next || config.mode == .hybridS4CompS2Next {
            allowModel = hasModelQuerier
            if allowModel { decisionPolicy.uncertaintyAction = .queryLocalModel }
        } else {
            allowModel = config.mode.defaultAllowLocalModel
        }
        let guards = PredictionDecision.GuardContext(allowLocalModel: allowModel, pilotSafety: config.pilotSafety)
        let activePersonal = (useUnified && !decisionPolicy.rankerScoringConfig.enableHistory) ? nil : personal
        return PredictionDecision.evaluate(
            before: before, after: after, startsAtFieldStart: true,
            trigger: trigger, index: index, next: next,
            personal: activePersonal,
            morphology: useUnified ? morphology : nil,
            policy: decisionPolicy, guards: guards
        )
    }

    /// Single shared app-equivalent resolution pipeline used by BOTH single-position evaluation
    /// and sequential replay (`TypingSessionSimulator` + `V2SequentialReplay`).
    /// Never uses hardcoded probabilities and never bypasses `PredictionRanker`.
    static func resolveStep(
        before: String,
        after: String,
        trigger: PredictionDecision.Trigger,
        index: WordCompletionIndex,
        next: NextWordIndex,
        morphology: RussianMorphology? = nil,
        personal: PersonalPredictionHistory? = nil,
        config: V2PolicyConfig = V2PolicyConfig(),
        modelBudgetMS: Double = modelBudgetMS,
        modelQuerier: V2ModelQuerier? = nil,
        fixedFastLookupMS: Double? = nil
    ) -> ResolvedStep {
        let completing: Bool
        if case .completion = trigger { completing = true } else { completing = false }
        let useUnified = config.mode.usesUnifiedRanker(completing: completing)

        let start = DispatchTime.now().uptimeNanoseconds
        let unifiedEval: PredictionDecision.UnifiedEvaluation?
        let decision: PredictionDecision.Decision
        var decisionPolicy = config.decisionPolicy(for: before, completing: completing)

        if useUnified {
            let allowModel = (modelQuerier != nil) && decisionPolicy.rankerScoringConfig.enableCalibratedModel
            if allowModel { decisionPolicy.uncertaintyAction = .queryLocalModel }
            let activePersonal = decisionPolicy.rankerScoringConfig.enableHistory ? personal : nil
            let guards = PredictionDecision.GuardContext(allowLocalModel: allowModel, pilotSafety: config.pilotSafety)
            let evaluated = PredictionDecision.evaluateUnified(
                before: before, after: after, startsAtFieldStart: true,
                trigger: trigger, index: index, next: next,
                personal: activePersonal,
                morphology: decisionPolicy.rankerScoringConfig.enableMorphology ? morphology : nil,
                policy: decisionPolicy, guards: guards
            )
            unifiedEval = evaluated
            decision = evaluated.decision
        } else {
            unifiedEval = nil
            decision = resolveDecision(
                before: before, after: after, trigger: trigger,
                index: index, next: next, morphology: nil,
                personal: personal, hasModelQuerier: modelQuerier != nil, config: config
            )
        }
        let fastLookupMS = fixedFastLookupMS ?? elapsedMS(start)

        let initialTop3: [String]
        if let unifiedEval {
            initialTop3 = Array(unifiedEval.manualAlternatives.prefix(3))
        } else if config.mode == .baseline || config.mode == .legacyModel {
            initialTop3 = Array(PredictionAlternatives.suffixes(for: decision.choice, before: before, startsAtFieldStart: true,
                                                                index: index, next: next).prefix(3))
        } else {
            initialTop3 = Array(PredictionAlternatives.suffixes(for: decision, before: before, startsAtFieldStart: true,
                                                                index: index, next: next).prefix(3))
        }

        var finalRankResult: PredictionRanker.RankResult? = unifiedEval?.rankResult
        var finalTop3 = initialTop3
        var rawShown: String? = nil
        var source = "skip"
        var wouldQueryModel = false
        var isStrongImmediate = false
        var modelLatencyMS = 0.0
        var didStartModelQuery = false

        func mergeTop3(leading: String, existing: [String]) -> [String] {
            var out = [leading]
            for item in existing where out.count < 3 && item != leading {
                out.append(item)
            }
            return out
        }

        if config.mode == .baseline || config.mode == .legacyModel {
            switch decision.choice {
            case .skip:
                rawShown = nil
                source = "skip"
            case let .dictionary(_, suffix):
                rawShown = suffix
                source = completing ? "frequencyDict" : "nextWordPhrases"
                isStrongImmediate = true
                finalTop3 = mergeTop3(leading: suffix, existing: initialTop3)
            case let .reference(_, suffix, refSource):
                rawShown = suffix
                source = "reference:\(refSource)"
                isStrongImmediate = true
                finalTop3 = mergeTop3(leading: suffix, existing: initialTop3)
            case let .personal(_, suffix):
                rawShown = suffix
                source = "learnedHistory"
                isStrongImmediate = true
                finalTop3 = mergeTop3(leading: suffix, existing: initialTop3)
            case let .model(qBefore, qPrefix, qContextWord):
                wouldQueryModel = true
                if config.mode == .legacyModel, let querier = modelQuerier, modelBudgetMS > 0 {
                    let query = PredictionDecision.ModelQuery(before: qBefore, prefix: qPrefix, contextWord: qContextWord)
                    didStartModelQuery = true
                    let resp = querier(query, completing, modelBudgetMS)
                    modelLatencyMS = resp.latencyMS
                    if let modelSuffix = resp.suffix, !modelSuffix.isEmpty {
                        rawShown = modelSuffix
                        source = "model"
                        finalTop3 = mergeTop3(leading: modelSuffix, existing: initialTop3)
                    } else {
                        rawShown = nil
                        source = "uncertain:modelNoAnswer:legacy"
                    }
                } else {
                    rawShown = nil
                    source = "model"
                }
            }
        } else {
            switch decision {
            case let .forbid(reason):
                rawShown = nil
                source = "forbid:\(reason.rawValue)"
                finalTop3 = []
            case let .protected(item):
                rawShown = item.suffix
                source = "reference:\(item.source.rawValue)"
                isStrongImmediate = true
                finalTop3 = mergeTop3(leading: item.suffix, existing: initialTop3)
            case let .confident(item):
                rawShown = item.suffix
                source = item.source == .personal ? "learnedHistory" : (completing ? "frequencyDict" : "nextWordPhrases")
                isStrongImmediate = true
                finalTop3 = mergeTop3(leading: item.suffix, existing: initialTop3)
            case let .uncertain(info):
                wouldQueryModel = decision.shouldQueryModel
                if config.mode.supportsModelQuerier, decision.shouldQueryModel,
                   let query = info.modelQuery, let querier = modelQuerier {
                    if modelBudgetMS > 0 {
                        didStartModelQuery = true
                        let resp = querier(query, completing, modelBudgetMS)
                        modelLatencyMS = resp.latencyMS
                        if let modelSuffix = resp.suffix, !modelSuffix.isEmpty {
                            if useUnified, let unifiedEval, let baseCtx = unifiedEval.rankContext {
                                let effectiveModelID = resp.modelID ?? config.modelID
                                let activeProfile = resolveActiveConfidenceProfile(
                                    modelID: effectiveModelID,
                                    policy: decisionPolicy,
                                    completing: completing,
                                    before: before
                                )
                                let modelScore: PredictionRanker.ModelScore
                                if let m = resp.metrics {
                                    modelScore = PredictionRanker.ModelScore.calibrated(
                                        meanLogProb: m.meanLogProb,
                                        firstContentTokenProb: m.firstContentTokenProb,
                                        minTokenProb: m.minTokenProb,
                                        tokenCount: m.tokenCount,
                                        marginOverSecond: m.marginOverSecond,
                                        modelID: effectiveModelID,
                                        task: baseCtx.task,
                                        confidenceThreshold: activeProfile.activeThreshold,
                                        latencyMS: resp.latencyMS,
                                        profile: activeProfile.profileID
                                    )
                                } else {
                                    // Missing TokenMetrics: never invent a hardcoded probability!
                                    modelScore = PredictionRanker.ModelScore(calibratedProbability: nil, latencyMS: resp.latencyMS, profile: activeProfile.profileID)
                                }

                                if modelScore.effectiveScore != nil {
                                    let modelRaw = PredictionRanker.RawCandidate(
                                        insertionSuffix: modelSuffix,
                                        fullForm: baseCtx.prefix + modelSuffix,
                                        task: baseCtx.task,
                                        sources: [.localModel],
                                        modelScore: modelScore
                                    )
                                    let reranked = PredictionRanker.rank(
                                        candidates: unifiedEval.rawFastCandidates + [modelRaw],
                                        context: baseCtx,
                                        poolConfig: decisionPolicy.rankerPoolConfig,
                                        scoringConfig: decisionPolicy.rankerScoringConfig,
                                        utilityPolicy: decisionPolicy.rankerUtilityPolicy,
                                        morphology: decisionPolicy.rankerScoringConfig.enableMorphology ? morphology : nil
                                    )
                                    finalRankResult = reranked
                                    let postMergeTop3 = Array(reranked.manualAlternatives(maxCount: 3).map(\.candidate.insertionSuffix))
                                    if let winner = reranked.decision.shownCandidate {
                                        rawShown = winner.candidate.insertionSuffix
                                        source = "unified:model"
                                        finalTop3 = mergeTop3(leading: winner.candidate.insertionSuffix, existing: postMergeTop3)
                                    } else {
                                        rawShown = nil
                                        source = "uncertain:unifiedModelAbstain:\(info.reason.rawValue)"
                                        finalTop3 = postMergeTop3
                                    }
                                } else {
                                    rawShown = nil
                                    source = "uncertain:unifiedModelNoMetrics:\(info.reason.rawValue)"
                                }
                            } else {
                                rawShown = modelSuffix
                                source = "model"
                                finalTop3 = mergeTop3(leading: modelSuffix, existing: initialTop3)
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

        let manualTop3 = decision.isForbidden ? [] : finalTop3
        return ResolvedStep(
            decision: decision,
            unifiedEval: unifiedEval,
            finalRankResult: finalRankResult,
            rawShown: rawShown,
            source: source,
            wouldQueryModel: wouldQueryModel,
            isStrongImmediate: isStrongImmediate,
            initialTop3: initialTop3,
            finalTop3: finalTop3,
            manualTop3: manualTop3,
            fastLookupMS: fastLookupMS,
            modelLatencyMS: modelLatencyMS,
            didStartModelQuery: didStartModelQuery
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
                expected: position.expected, autoShown: nil, initialTop3Candidates: [], top3Candidates: [], source: "blocked",
                wouldQueryModel: false, candidateAvailable: false,
                initialTop1Exact: false, initialHit3Exact: false, initialMRR: 0.0,
                finalRankTop1Exact: false, top1Exact: false, hit3Exact: false, mrr: 0.0,
                top1Acceptable: false, hit3Acceptable: false,
                manualHit3Exact: false, manualMRR: 0.0,
                potentialSavedKeys: 0, simLookupMS: 0, lateForSpeed: false,
                poolRecallLost: false, rightLemmaWrongEnding: false,
                phenomena: position.phenomena
            )
        }

        let before = position.leftContext
        let after = position.rightText ?? ""
        // Derive trigger solely from left context (same as live app) to avoid any label leakage.
        let completing = before.last != " " && before.last != "\u{00A0}"
        let trigger: PredictionDecision.Trigger = completing ? .completion(useContext: true) : .nextWord
        let useUnified = config.mode.usesUnifiedRanker(completing: completing)
        let personal = useUnified ? causalHistory(for: position) : nil

        let speedInterval = speed.effectiveIntervalMS(completing: completing)
        let remainingBudget = (speedInterval ?? .infinity) - Double(trigger.automaticDelayMS)
        let stepBudget = min(modelBudgetMS, remainingBudget)
        let step = resolveStep(
            before: before, after: after, trigger: trigger,
            index: index, next: next, morphology: morphology,
            personal: personal, config: config,
            modelBudgetMS: stepBudget,
            modelQuerier: modelQuerier
        )

        let lookupMS = step.totalLookupMS
        let initialTop3 = step.initialTop3
        let top3 = step.finalTop3
        let manualTop3 = step.manualTop3

        // Single-position speed check: compares debounce + lookup against next-key interval.
        let lateForSpeed: Bool
        if let interval = speedInterval {
            lateForSpeed = (Double(trigger.automaticDelayMS) + lookupMS) >= interval
        } else {
            lateForSpeed = false
        }
        let autoShown = lateForSpeed ? nil : step.rawShown

        let expected = position.expected ?? ""
        let acceptable = position.allAcceptableReferences
        let available = isCandidateAvailable(position: position, index: index, next: next, top3: top3, autoShown: step.rawShown)

        let initialTop1Exact = position.isPositive && (initialTop3.first.map { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) } == true)
        let initialHit3Exact = position.isPositive && initialTop3.contains { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) }
        let initialMRR = position.isPositive ? reciprocalRank(in: initialTop3, expected: expected) : 0.0

        let finalRankTop1Exact = position.isPositive && (top3.first.map { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) } == true)
        let top1Exact = position.isPositive && autoShown.map { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) } == true
        let top1Acceptable = position.isPositive && autoShown.map { shown in
            acceptable.contains { V2AcceptanceMatcher.matchesCandidate(shown, expected: $0) }
        } == true
        let hit3Exact = position.isPositive && top3.contains { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) }
        let hit3Acceptable = position.isPositive && top3.contains { cand in
            acceptable.contains { V2AcceptanceMatcher.matchesCandidate(cand, expected: $0) }
        }
        let finalMRR = position.isPositive ? reciprocalRank(in: top3, expected: expected) : 0.0

        let manualHit3Exact = position.isPositive && manualTop3.contains { V2AcceptanceMatcher.matchesCandidate($0, expected: expected) }
        let manualMRR = position.isPositive ? reciprocalRank(in: manualTop3, expected: expected) : 0.0

        let poolRecallLost: Bool
        if position.isPositive, let pool = (step.finalRankResult ?? step.unifiedEval?.rankResult)?.pool, !expected.isEmpty {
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
            expected: position.expected, autoShown: autoShown,
            initialTop3Candidates: initialTop3, top3Candidates: top3, source: step.source,
            wouldQueryModel: step.wouldQueryModel, candidateAvailable: available,
            initialTop1Exact: initialTop1Exact, initialHit3Exact: initialHit3Exact, initialMRR: initialMRR,
            finalRankTop1Exact: finalRankTop1Exact,
            top1Exact: top1Exact, hit3Exact: hit3Exact, mrr: finalMRR,
            top1Acceptable: top1Acceptable, hit3Acceptable: hit3Acceptable,
            manualHit3Exact: manualHit3Exact, manualMRR: manualMRR,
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
                    if row.initialTop1Exact { m.initialTop1Exact += 1 }
                    if row.initialHit3Exact { m.initialHit3Exact += 1 }
                    m.initialMRRSum += row.initialMRR
                    if row.finalRankTop1Exact { m.finalRankTop1Exact += 1 }
                    if row.top1Exact { m.top1Exact += 1 }
                    if row.hit3Exact { m.hit3Exact += 1 }
                    m.finalMRRSum += row.mrr
                    if row.top1Acceptable { m.top1Acceptable += 1 }
                    if row.hit3Acceptable { m.hit3Acceptable += 1 }
                    if row.manualHit3Exact { m.manualHit3Exact += 1 }
                    m.manualMRRSum += row.manualMRR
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
            var keyToVisibleLatencies: [Double] = []
            var opps = 0
            var lates = 0
            var debounceMisses = 0
            var missedModelDeadlines = 0
            var modelAttempts = 0
            var reqs = 0
            var cancels = 0
            var usableBeforeNext = 0
            var visReplacements = 0
            var flickers = 0
            var repeats = 0
            var stableDisplaySamples: [Double] = []
            for r in simRows {
                mergedLedger.merge(r.ledger)
                targetChars += r.targetChars
                accepted += r.accepted
                skipped += r.skippedSpans
                latencies.append(contentsOf: r.lookupLatenciesMS)
                keyToVisibleLatencies.append(contentsOf: r.keyToVisibleLatenciesMS)
                opps += r.totalOpportunities
                lates += r.lateCount
                debounceMisses += r.debounceMisses
                missedModelDeadlines += r.missedModelDeadlines
                modelAttempts += r.modelAttempts
                reqs += r.totalRequests
                cancels += r.cancelledCount
                usableBeforeNext += r.usableBeforeNextKeyCount
                visReplacements += r.visibleReplacements
                flickers += r.flickerReappearances
                repeats += r.repeatShows
                if let avgStable = r.avgStableDisplayMS {
                    stableDisplaySamples.append(avgStable)
                }
            }
            for r in idealRows {
                idealLedger.merge(r.ledger)
            }
            let avgStable: Double? = stableDisplaySamples.isEmpty
                ? nil
                : (stableDisplaySamples.reduce(0, +) / Double(stableDisplaySamples.count))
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
                cancelRatePercent: reqs > 0 ? 100.0 * Double(cancels) / Double(reqs) : nil,
                usableBeforeNextKeyRatePercent: opps > 0 ? 100.0 * Double(usableBeforeNext) / Double(opps) : nil,
                visibleReplacements: visReplacements,
                avgStableDisplayMS: avgStable,
                flickerReappearances: flickers,
                repeatShows: repeats,
                modelAttempts: modelAttempts,
                debounceMisses: debounceMisses,
                missedModelDeadlines: missedModelDeadlines,
                debounceMissRatePercent: opps > 0 ? 100.0 * Double(debounceMisses) / Double(opps) : nil,
                missedModelDeadlineRatePercent: (speed != .ideal && modelAttempts > 0)
                    ? 100.0 * Double(missedModelDeadlines) / Double(modelAttempts) : nil,
                simKeyToVisibleP50MS: percentile(0.50, in: keyToVisibleLatencies),
                simKeyToVisibleP95MS: percentile(0.95, in: keyToVisibleLatencies),
                simKeyToVisibleP99MS: percentile(0.99, in: keyToVisibleLatencies)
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
                    confidence: PredictiveLocalModel.Confidence? = nil,
                    allowSealedHoldout: Bool = false) throws -> V2BenchmarkReport {
        // Enforce sealed/holdout guard BEFORE loading heavy resources.
        let dataset = try loadDataset(at: datasetURL, allowSealedHoldout: allowSealedHoldout)
        let readyStart = DispatchTime.now().uptimeNanoseconds
        let data = LayoutData.shared
        guard data.isLoaded else { throw EvalError("Missing layout dictionaries") }
        let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
        let next: NextWordIndex
        // The live app loads one index at startup, including for the pilot's
        // legacy fallback. Preserve historical baseline resources outside the pilot.
        if config.pilotSafety || config.mode.usesWeightedResource {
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
        if config.mode.supportsModelQuerier, let baseURL {
            let cmp = try ModelComparison(endpoint: baseURL, apiKey: apiKey)
            try cmp.requireReady()
            modelComparison = cmp
            let configuredModelID = config.modelID
            querier = { query, completing, budget in
                let decisionPolicy = config.decisionPolicy(for: query.before, completing: completing)
                let resolvedConfidence: PredictiveLocalModel.Confidence
                if let explicit = confidence {
                    resolvedConfidence = explicit
                } else {
                    resolvedConfidence = resolveActiveConfidenceProfile(
                        modelID: configuredModelID,
                        policy: decisionPolicy,
                        completing: completing,
                        before: query.before
                    ).candidateConfidence
                }
                return cmp.queryForV2(
                    query, completing: completing, maxBudgetMS: budget,
                    confidence: resolvedConfidence, modelID: configuredModelID
                )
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
