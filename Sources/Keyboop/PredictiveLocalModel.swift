import Foundation

/// Streams short, word-aligned completions from a loopback llama.cpp server.
final class PredictiveLocalModel {
    static let qwen17SHA256 = "97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9"

    // Older installations imported this pinned artifact before it was in the managed catalog.
    static func canonicalModelID(_ id: String?) -> String? {
        id == "gguf-" + qwen17SHA256 ? "qwen3-1.7b-base" : id
    }

    enum Event: Equatable {
        case partial(String)
        case finished(String?)
        case failed(String)
    }

    struct TokenMetrics: Equatable, Hashable, Sendable {
        let meanLogProb: Double
        let lengthNormalizedProb: Double
        let firstContentTokenProb: Double
        let minTokenProb: Double
        let tokenCount: Int
        let marginOverSecond: Double?
    }

    enum ScoredEvent: Equatable {
        case partial(String, TokenMetrics)
        case finished(String?, TokenMetrics?)
        case failed(String)
    }

    enum PolicyKind: String, Equatable, Hashable, Sendable, CaseIterable {
        case legacy
        case weightedConfidence
        case unifiedRanker
    }

    enum TaskKind: String, Equatable, Hashable, Sendable, CaseIterable {
        case completion
        case nextWord
        case infill
    }

    enum LanguageKind: String, Equatable, Hashable, Sendable, CaseIterable {
        case ru, en, mixed, other
    }

    struct Confidence: Equatable, Hashable, Sendable {
        let completion: Double
        let nextWord: Double
        var primeShortRussianContext = false

        static let baseline = Self(completion: 0.08, nextWord: 0.15)
        static let qwen3 = Self(completion: 0.16, nextWord: 0.15)
        /// Safe conservative fallback for unknown/custom/imported models in experimental modes.
        /// Never silently applies another model's thresholds or loose legacy baseline.
        static let conservativeFallback = Self(completion: 0.55, nextWord: 0.65)
        static func forModel(_ modelID: String?) -> Self {
            modelID == "qwen3-0.6b-base" ? .qwen3 : .baseline
        }
        /// Opt-in Stage 3.4 task-calibrated profiles fitted on `calibration.json`
        /// (never compares raw softmax probabilities across different tokenizers).
        /// Existing `forModel(_:)` defaults remain unchanged for 0.6.2 compatibility.
        static func calibrated(forModel modelID: String?) -> Self {
            switch canonicalModelID(modelID) {
            case "qwen3-0.6b-base":
                return Self(completion: 0.44, nextWord: 0.65)
            case "qwen3-1.7b-base":
                return Self(completion: 0.57, nextWord: 0.65)
            case "qwen3.5-0.8b-base":
                return Self(completion: 0.35, nextWord: 0.55)
            case "gemma-4-e2b-it":
                return Self(completion: 0.95, nextWord: 0.93)
            default:
                return .baseline
            }
        }
        static let experiments = [
            ("low", Self(completion: 0.04, nextWord: 0.075)),
            ("baseline", baseline),
            ("high", Self(completion: 0.16, nextWord: 0.30))
        ]

        func accepts(_ meanLogProbability: Double, completing: Bool, firstWord: Bool) -> Bool {
            let minimum = firstWord ? (completing ? completion : nextWord) : 0.22
            return meanLogProbability >= log(minimum)
        }
    }

    /// Telemetry-safe description of the resolved confidence profile (contains zero user text).
    struct ActiveConfidenceProfile: Equatable, Hashable, Sendable {
        // Keep corroborating evidence for the RU next-word ranker. Its final
        // score still uses activeThreshold, including for model-only candidates.
        var candidateConfidence: Confidence {
            guard policyKind == .unifiedRanker, task == .nextWord, language == .ru,
                  modelID == "qwen3-0.6b-base" else { return confidence }
            // Below 0.22 the ranker requires external corroboration from
            // bundled phrase counts or a verified grammatical construction.
            return Confidence(completion: confidence.completion, nextWord: 0.075, primeShortRussianContext: true)
        }
        let profileID: String
        let modelID: String?
        let policyKind: PolicyKind
        let task: TaskKind
        let language: LanguageKind
        let confidence: Confidence
        let activeThreshold: Double
        let isCalibrated: Bool
        let isConservativeFallback: Bool
    }

    /// Single unified confidence profile resolver shared across all live prediction paths.
    enum ConfidenceProfileResolver {
        static func resolve(
            modelID: String?,
            policyKind: PolicyKind,
            task: TaskKind,
            language: LanguageKind = .other
        ) -> ActiveConfidenceProfile {
            let modelID = canonicalModelID(modelID)
            if policyKind == .legacy {
                let conf = Confidence.forModel(modelID)
                let id = modelID == "qwen3-0.6b-base" ? "legacy-qwen3-0.6b-base" : "legacy-baseline"
                let threshold = task == .completion ? conf.completion : conf.nextWord
                return ActiveConfidenceProfile(
                    profileID: id,
                    modelID: sanitizeModelID(modelID),
                    policyKind: policyKind,
                    task: task,
                    language: language,
                    confidence: conf,
                    activeThreshold: threshold,
                    isCalibrated: false,
                    isConservativeFallback: false
                )
            }

            let conf: Confidence
            let id: String
            let fallback: Bool
            switch modelID {
            case "qwen3-0.6b-base", "qwen3-1.7b-base", "qwen3.5-0.8b-base", "gemma-4-e2b-it":
                conf = Confidence.calibrated(forModel: modelID)
                id = "calibrated-" + (modelID ?? "")
                fallback = false
            default:
                conf = .conservativeFallback
                id = "calibrated-conservative-fallback"
                fallback = true
            }
            let threshold = task == .completion ? conf.completion : conf.nextWord
            return ActiveConfidenceProfile(
                profileID: id,
                modelID: sanitizeModelID(modelID),
                policyKind: policyKind,
                task: task,
                language: language,
                confidence: conf,
                activeThreshold: threshold,
                isCalibrated: true,
                isConservativeFallback: fallback
            )
        }

        static func resolve(
            modelID: String?,
            policyRawValue: String,
            task: TaskKind,
            language: LanguageKind = .other
        ) -> ActiveConfidenceProfile {
            resolve(
                modelID: modelID,
                policyKind: PolicyKind(rawValue: policyRawValue) ?? .legacy,
                task: task,
                language: language
            )
        }

        private static func sanitizeModelID(_ modelID: String?) -> String? {
            guard let modelID, !modelID.isEmpty else { return nil }
            switch modelID {
            case "qwen3-0.6b-base", "qwen3-1.7b-base", "qwen3.5-0.8b-base",
                 "gemma-4-e2b-it", "qwen2.5-1.5b-instruct", "qwen2.5-0.5b-instruct":
                return modelID
            default:
                return "custom"
            }
        }
    }

    private let delegate = StreamDelegate()
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpShouldSetCookies = false
        configuration.connectionProxyDictionary = [:]
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        let queue = OperationQueue()
        queue.name = "ru.keyboop.prediction-stream"
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
    }

    deinit { session.invalidateAndCancel() }

    func predict(before: String, contextWord: String, completing: Bool, endpoint: URL, apiKey: String?, cacheScope: UUID? = nil,
                 request: WordCompletionRequest, deadline: DispatchTime, confidence: Confidence = .baseline,
                 receive: @escaping (Event) -> Void) {
        predictScored(before: before, contextWord: contextWord, completing: completing, endpoint: endpoint,
                      apiKey: apiKey, cacheScope: cacheScope, request: request, deadline: deadline,
                      confidence: confidence) { event in
            switch event {
            case let .partial(text, _): receive(.partial(text))
            case let .finished(text, _): receive(.finished(text))
            case let .failed(reason): receive(.failed(reason))
            }
        }
    }

    func predictScored(before: String, contextWord: String, completing: Bool, endpoint: URL, apiKey: String?, cacheScope: UUID? = nil,
                       request: WordCompletionRequest, deadline: DispatchTime, confidence: Confidence = .baseline,
                       receive: @escaping (ScoredEvent) -> Void) {
        guard let input = Input(before: before, contextWord: contextWord, completing: completing,
                                confidence: confidence) else {
            receive(.finished(nil, nil))
            return
        }
        stream(.completion(input), endpoint: endpoint, apiKey: apiKey, cacheScope: cacheScope,
               request: request, deadline: deadline, confidence: confidence, receive: receive)
    }

    func infill(_ context: PredictionPhrase.InfillContext, endpoint: URL, apiKey: String?, cacheScope: UUID? = nil,
                request: WordCompletionRequest, deadline: DispatchTime, confidence: Confidence = .baseline,
                receive: @escaping (Event) -> Void) {
        stream(.infill(context), endpoint: endpoint, apiKey: apiKey, cacheScope: cacheScope,
               request: request, deadline: deadline, confidence: confidence) { event in
            switch event {
            case let .partial(text, _): receive(.partial(text))
            case let .finished(text, _): receive(.finished(text))
            case let .failed(reason): receive(.failed(reason))
            }
        }
    }

    private enum Prompt {
        case completion(Input)
        case infill(PredictionPhrase.InfillContext)

        var route: String {
            switch self {
            case .completion: return "completion"
            case .infill: return "infill"
            }
        }

        var parameters: [String: Any] {
            switch self {
            case let .completion(input):
                return ["prompt": input.prompt, "grammar": input.grammar, "n_predict": 32]
            case let .infill(context):
                return ["input_prefix": context.before, "input_suffix": context.after,
                        "grammar": context.grammar, "n_predict": 12]
            }
        }
    }

    private func stream(_ prompt: Prompt, endpoint: URL, apiKey: String?, cacheScope: UUID?,
                        request: WordCompletionRequest, deadline: DispatchTime, confidence: Confidence,
                        receive: @escaping (ScoredEvent) -> Void) {
        guard !request.isCancelled else { receive(.finished(nil, nil)); return }
        guard DispatchTime.now() < deadline else { receive(.failed("prediction.timeout")); return }
        guard endpoint.scheme == "http", ["127.0.0.1", "::1", "[::1]"].contains(endpoint.host ?? ""),
              endpoint.user == nil, endpoint.password == nil, endpoint.query == nil, endpoint.fragment == nil else {
            receive(.failed("prediction.unavailable"))
            return
        }
        var outgoing = URLRequest(url: endpoint.appendingPathComponent(prompt.route))
        outgoing.httpMethod = "POST"
        outgoing.setValue("application/json", forHTTPHeaderField: "Content-Type")
        outgoing.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let apiKey { outgoing.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        let key = apiKey.flatMap { token in
            cacheScope.map { CacheKey(endpoint: endpoint, apiKey: token, scope: $0, route: prompt.route) }
        }
        let cache = delegate.begin(key)
        // Pre-sampling probabilities keep the confidence score meaningful even under a grammar.
        var body = prompt.parameters
        body["stream"] = true
        body["temperature"] = 0
        body["n_probs"] = 2
        body["post_sampling_probs"] = false
        body["cache_prompt"] = cache.reuse
        if key != nil { body["id_slot"] = 0 }
        outgoing.httpBody = try? JSONSerialization.data(withJSONObject: body)
        let task = session.dataTask(with: outgoing)
        let stream = Stream(prompt: prompt, request: request, deadline: deadline, cache: cache,
                            confidence: confidence, receive: receive)
        delegate.register(stream, for: task)
        request.startInference(task)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: deadline) { [weak task] in task?.cancel() }
    }

    /// A rolling 128-unit suffix shifts its start after every keystroke. Advance it in
    /// 32-unit steps instead, keeping 96–127 units and preserving grapheme boundaries.
    static func stableContext(_ before: String, caretPosition: Int) -> String {
        let limit = 96 + max(caretPosition, 0) % 32
        var start = before.endIndex
        var count = 0
        while start > before.startIndex {
            let previous = before.index(before: start)
            let width = before[previous..<start].utf16.count
            guard count + width <= limit else { break }
            count += width
            start = previous
        }
        return String(before[start...])
    }

    private struct CacheKey: Equatable {
        let endpoint: URL
        let apiKey: String
        let scope: UUID
        let route: String
    }

    private struct CacheAccess {
        let key: CacheKey?
        let generation: UInt64
        let reuse: Bool
    }

    struct Input {
        let prompt: String
        let replay: String
        let grammar: String
        let contextWord: String
        let completing: Bool

        init?(before: String, contextWord: String, completing: Bool, confidence: Confidence = .baseline) {
            let key = WordCompletionIndex.key(contextWord)
            guard WordCompletionIndex.isWord(key) else { return nil }
            var left = before[...]
            var required = ""
            if completing {
                guard (3...32).contains(contextWord.count), before.hasSuffix(contextWord),
                      contextWord == key || contextWord == contextWord.uppercased()
                      || contextWord.dropFirst() == key.dropFirst() else { return nil }
                left = left.dropLast(contextWord.count)
                required = contextWord
            } else {
                guard left.last == " " else { return nil }
            }
            // Replay the preceding space too. BPE often encodes it and the following stem as one token.
            if left.last == " " {
                left = left.dropLast()
                required = " " + required
            }
            let alphabet = key.unicodeScalars.first!.isASCII ? "[A-Za-z]" : "[А-Яа-яЁё]"
            let first = completing ? "\(alphabet){0,24}" : "word"
            // Only RU/EN letters, optionally one space, can reach the quoted literal.
            grammar = "root ::= \"\(required)\" \(first) (\" \" word){0,2}\nword ::= [A-Za-zА-Яа-яЁё]{1,32}"
            // The base model can switch language or register on a short fragment.
            // Prime only the prompt, never the grammar, replay or editor text.
            if confidence.primeShortRussianContext, !completing, !left.isEmpty, left.utf8.count <= 160,
               left.split(separator: " ").count <= 6,
               left.allSatisfy({ $0 == " " || ("А"..."я").contains($0) || $0 == "Ё" || $0 == "ё" }) {
                prompt = "Здравствуйте! " + left
            } else {
                prompt = left.isEmpty ? "\n" : String(left)
            }
            replay = required
            self.contextWord = contextWord
            self.completing = completing
        }
    }

    /// All mutation after registration runs on the serial session delegate queue.
    private final class Stream {
        struct Chunk: Decodable {
            struct Probability: Decodable {
                struct TopLogProb: Decodable { let logprob: Double }
                let logprob: Double
                let top_logprobs: [TopLogProb]?
            }
            let content: String
            let stop: Bool
            let stop_type: String?
            let completion_probabilities: [Probability]?
        }

        struct TokenScore {
            let bytes: Range<Int>
            let logprob: Double
            let marginOverSecond: Double?
        }

        let prompt: Prompt
        let request: WordCompletionRequest
        let deadline: DispatchTime
        let cache: CacheAccess
        let confidence: Confidence
        let receive: (ScoredEvent) -> Void
        var pending = Data()
        var generated = ""
        var scores: [TokenScore] = []
        var visible: String?
        var visibleMetrics: TokenMetrics?
        var terminal = false
        var confirmedPrompt = false

        init(prompt: Prompt, request: WordCompletionRequest, deadline: DispatchTime, cache: CacheAccess,
             confidence: Confidence, receive: @escaping (ScoredEvent) -> Void) {
            self.prompt = prompt
            self.request = request
            self.deadline = deadline
            self.cache = cache
            self.confidence = confidence
            self.receive = receive
        }

        func finish(_ event: ScoredEvent) {
            guard !terminal else { return }
            terminal = true
            receive(event)
        }

        func consume(_ chunk: Chunk) {
            let start = generated.utf8.count
            if !chunk.content.isEmpty {
                guard start + chunk.content.utf8.count <= 512,
                      let firstProb = chunk.completion_probabilities?.first,
                      firstProb.logprob.isFinite, firstProb.logprob <= 0 else { finish(.failed("prediction.invalidResponse")); return }
                let margin: Double?
                if let top = firstProb.top_logprobs, top.count >= 2,
                   top[0].logprob.isFinite, top[1].logprob.isFinite,
                   top[0].logprob <= 0, top[1].logprob <= 0 {
                    margin = max(0.0, top[0].logprob - top[1].logprob)
                } else {
                    margin = nil
                }
                generated += chunk.content
                scores.append(TokenScore(bytes: start..<generated.utf8.count, logprob: firstProb.logprob, marginOverSecond: margin))
            }
            let complete = chunk.stop && ["eos", "word"].contains(chunk.stop_type)
            switch prompt {
            case let .infill(context):
                if chunk.stop { finishInfill(context, complete: complete) }
            case let .completion(input):
                consumeCompletion(input, complete: complete, stopped: chunk.stop)
            }
        }

        private static func computeMetrics(from relevant: [TokenScore]) -> TokenMetrics? {
            guard !relevant.isEmpty else { return nil }
            var sumLogProb = 0.0
            var minLogProb = Double.infinity
            for item in relevant {
                guard item.logprob.isFinite, item.logprob <= 0 else { return nil }
                sumLogProb += item.logprob
                if item.logprob < minLogProb { minLogProb = item.logprob }
            }
            let meanLP = sumLogProb / Double(relevant.count)
            let lengthNormProb = exp(min(0.0, meanLP))
            let firstProb = exp(min(0.0, relevant[0].logprob))
            let minProb = exp(min(0.0, minLogProb))
            return TokenMetrics(
                meanLogProb: meanLP,
                lengthNormalizedProb: lengthNormProb,
                firstContentTokenProb: firstProb,
                minTokenProb: minProb,
                tokenCount: relevant.count,
                marginOverSecond: relevant[0].marginOverSecond
            )
        }

        private func finishInfill(_ context: PredictionPhrase.InfillContext, complete: Bool) {
            let word = String(generated.drop(while: { $0 == " " }))
            let start = generated.utf8.count - word.utf8.count
            let relevant = scores.filter { $0.bytes.overlaps(start..<generated.utf8.count) }
            guard complete, context.edit(for: word) != nil,
                  let metrics = Self.computeMetrics(from: relevant),
                  confidence.accepts(metrics.meanLogProb, completing: false, firstWord: true) else { finish(.finished(nil, nil)); return }
            finish(.finished(word, metrics))
        }

        private func consumeCompletion(_ input: Input, complete: Bool, stopped: Bool) {
            guard generated.hasPrefix(input.replay) else {
                if !input.replay.hasPrefix(generated) { finish(.failed("prediction.invalidResponse")) }
                else if stopped { finish(.finished(nil, nil)) }
                return
            }
            let suffix = generated.dropFirst(input.replay.count)
            let words = suffix.split(separator: " ", omittingEmptySubsequences: false)
            let completeWords = complete ? words[...] : words.dropLast()
            var parts: [String] = []
            var offset = input.replay.utf8.count
            var acceptedEnd = offset
            for word in completeWords {
                let key = WordCompletionIndex.key(String(word))
                // A clean boundary immediately after the typed stem is an abstention.
                guard WordCompletionIndex.isWord(key), parts.count < 3 else { break }
                if parts.isEmpty {
                    guard key != WordCompletionIndex.key(input.contextWord) else { break }
                    if input.completing {
                        guard word.count >= 2,
                              key.unicodeScalars.first?.isASCII == input.contextWord.unicodeScalars.first?.isASCII
                        else { break }
                    }
                }
                let span = offset..<(offset + word.utf8.count)
                let relevant = scores.filter { $0.bytes.overlaps(span) }
                // Length-normalized across subword tokens so Cyrillic tokenization is not penalized.
                guard !relevant.isEmpty else { break }
                let meanLogProbability = relevant.reduce(0) { $0 + $1.logprob } / Double(relevant.count)
                guard confidence.accepts(meanLogProbability, completing: input.completing, firstWord: parts.isEmpty) else { break }
                let uppercaseSuffix = parts.isEmpty && input.completing && input.contextWord == input.contextWord.uppercased()
                parts.append(uppercaseSuffix ? key.uppercased() : String(word))
                acceptedEnd = span.upperBound
                offset = span.upperBound + 1
                // Never let a strong second word hide a weak first word by
                // averaging the probabilities of the whole phrase.
                if confidence.primeShortRussianContext, !input.completing,
                   parts.count == 1, meanLogProbability < log(0.22) { break }
            }
            let phrase = parts.joined(separator: " ")
            if phrase.count >= 2, phrase != visible {
                let phraseSpan = input.replay.utf8.count..<acceptedEnd
                let phraseScores = scores.filter { $0.bytes.overlaps(phraseSpan) }
                if let metrics = Self.computeMetrics(from: phraseScores) {
                    visible = phrase
                    visibleMetrics = metrics
                    if !stopped { receive(.partial(phrase, metrics)) }
                }
            }
            if stopped || parts.count < completeWords.count {
                if let visible, let visibleMetrics {
                    finish(.finished(visible, visibleMetrics))
                } else {
                    finish(.failed("prediction.lowConfidence"))
                }
            }
        }
    }

    private final class StreamDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var streams: [Int: Stream] = [:]
        private var generation: UInt64 = 0
        private var warmKey: CacheKey?

        func begin(_ key: CacheKey?) -> CacheAccess {
            lock.withLock {
                generation &+= 1
                if key != warmKey { warmKey = nil }
                return CacheAccess(key: key, generation: generation, reuse: warmKey != nil)
            }
        }

        private func confirmPrompt(_ stream: Stream) {
            guard !stream.confirmedPrompt, let key = stream.cache.key else { return }
            stream.confirmedPrompt = true
            lock.withLock {
                // A delayed packet from a cancelled request cannot warm a different scope.
                if generation == stream.cache.generation { warmKey = key }
            }
        }

        func register(_ stream: Stream, for task: URLSessionTask) {
            lock.withLock { streams[task.taskIdentifier] = stream }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                let stream = lock.withLock { streams[dataTask.taskIdentifier] }
                if let stream, !stream.request.isCancelled {
                    stream.finish(.failed(DispatchTime.now() < stream.deadline ? "prediction.unavailable" : "prediction.timeout"))
                }
                completionHandler(.cancel)
                return
            }
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let stream = lock.withLock({ streams[dataTask.taskIdentifier] }), !stream.terminal,
                  !stream.request.isCancelled, DispatchTime.now() < stream.deadline else { return }
            stream.pending.append(data)
            // Native /completion sends one JSON object per "data:" line, followed by a blank line.
            while !stream.request.isCancelled, DispatchTime.now() < stream.deadline,
                  let newline = stream.pending.firstIndex(of: 10) {
                let line = stream.pending[..<newline]
                stream.pending.removeSubrange(...newline)
                guard line.starts(with: "data:".utf8) else { continue }
                let json = Data(line.dropFirst(5))
                guard let chunk = try? JSONDecoder().decode(Stream.Chunk.self, from: json) else {
                    stream.finish(.failed("prediction.invalidResponse"))
                    break
                }
                if chunk.stop || !chunk.content.isEmpty { confirmPrompt(stream) }
                stream.consume(chunk)
                if stream.terminal { break }
            }
            if stream.pending.count > 65_536 { stream.finish(.failed("prediction.invalidResponse")) }
            if stream.terminal { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let stream = lock.withLock({ streams.removeValue(forKey: task.taskIdentifier) }),
                  !stream.terminal else { return }
            if stream.request.isCancelled { stream.finish(.finished(nil, nil)) }
            else if let visible = stream.visible, let metrics = stream.visibleMetrics { stream.finish(.finished(visible, metrics)) }
            else if DispatchTime.now() >= stream.deadline { stream.finish(.failed("prediction.timeout")) }
            else { stream.finish(.failed(error == nil ? "prediction.invalidResponse" : "prediction.unavailable")) }
        }
    }
}
