import AppKit

// Real event producers, isolated preferences and an in-memory weekly sink.
final class WeeklyActivity {
    enum Event: Equatable {
        case corrections(Int), saved(Int), undoSavings(Int, acceptedAt: Date), reverted(Int)
    }
    static let shared = WeeklyActivity()
    var events: [Event] = []
    var dates: [Date] = []
    func record(_ event: Event, at: Date = Date()) {
        precondition(Thread.isMainThread)
        events.append(event)
        dates.append(at)
    }
    func reset() { events = []; dates = [] }
}
final class UserDefaults {
    static let standard = UserDefaults()
    private var values: [String: Any] = [:]
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func object(forKey key: String) -> Any? { values[key] }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func string(forKey key: String) -> String? { values[key] as? String }
    func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    func removeObject(forKey key: String) { values[key] = nil }
}
struct FileManager {
    static let `default` = FileManager()
    func urls(for: Foundation.FileManager.SearchPathDirectory, in: Foundation.FileManager.SearchPathDomainMask) -> [URL] {
        [URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)]
    }
    func createDirectory(at url: URL, withIntermediateDirectories: Bool, attributes: [FileAttributeKey: Any]? = nil) throws {
        precondition(url.path.hasPrefix(CommandLine.arguments[1] + "/"))
        try Foundation.FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: attributes)
    }
    func setAttributes(_ attributes: [FileAttributeKey: Any], ofItemAtPath path: String) throws { fatalError() }
    func fileExists(atPath path: String) -> Bool { fatalError() }
    func removeItem(at url: URL) throws { fatalError() }
}
func kbLog(_ message: String) {}
final class ExceptionStore {
    static let shared = ExceptionStore()
    var learned = Set<String>()
    func addLearned(_ word: String) { learned.insert(word) }
}
final class AppSettings {
    struct SuggestionPreferences {
        let completion, next, manual, paused: Bool
    }
    static let shared = AppSettings()
    var predictionReplyContextEnabled = false, predictionReplyOCREnabled = false
    var nextWordEnabled = false, wordCompletionEnabled = true
    var predictionManualOnly = false, predictionPaused = false
    var predictionAdaptiveLength = false, predictionAppStyleEnabled = false
    var predictionInfillEnabled = false, predictionGapPilotEnabled = false
    var hasPredictionRequest = true
    let predictionSystemSpellingEnabled = false
    var predictiveLocalModelEnabled = false
    var modelID: String?
    var predictionReferencePreferences = PredictionReferenceIndex.Preferences(useField: false, glossary: "")
}
struct PersonalDictionary {
    static let shared = PersonalDictionary()
    let revision: UInt64 = 0
    func snapshot(for bundle: String) -> Self { self }
    func completion(for prefix: String) -> String? { prefix == "inv" ? "invoices due" : nil }
    func reservesForLearning(_ word: String) -> Bool { word.lowercased() == "sensitive" }
}
final class WebsiteContextProvider {
    static let shared = WebsiteContextProvider()
    var allowed = true, revision = 0
    struct LearningScope: Equatable { let bundleID: String; let revision: Int }
    func learningScope(in bundleID: String) -> LearningScope? {
        allowed ? LearningScope(bundleID: bundleID, revision: revision) : nil
    }
    func blocksPrivateReplyContext(in bundleID: String) -> Bool { true }
}
enum ReplyMessageReader {
    enum Host { case browser, chatGPT, antigravity, mail, messages
        init?(bundleID: String?) {
            guard bundleID == "reply" else { return nil }
            self = .messages
        }
    }
    struct Source {
        let usedOCR = false, text = "Встреча 25 ноября\nПроект Orion"
        func matches(_ current: Source?) -> Bool { current?.text == text }
    }
    static func read(host: Host, editor: AXUIElement, pid: pid_t, position: Int, length: Int, caret: CGRect,
                     allowOCR: Bool, allowPrivateBrowser: Bool, previous: Source?,
                     cancelled: @escaping () -> Bool) -> Source? {
        precondition(!Thread.isMainThread && host == .messages)
        return Source()
    }
}
struct PredictionRoutingSnapshot: Equatable, Hashable, Sendable {
    var needsLocalStart: Bool { false } // The intercepted test endpoint is always ready.
    let enabled: Bool
    let usesExternalServer: Bool
    let isManagedBuiltInLocalServer: Bool
    let modelID: String?
    let generation: UInt64
}
struct PredictionRuntime {
    static let shared = PredictionRuntime()
    struct Endpoint {
        let apiKey: String?
        let baseURL: URL
        let modelID: String?
        var isManagedBuiltInLocalServer: Bool = true
        var generation: UInt64 = 0
    }
    struct Status { let messageKey = "" }
    let infillStatus = Status()
    func routingSnapshot() -> PredictionRoutingSnapshot {
        PredictionRoutingSnapshot(
            enabled: AppSettings.shared.predictiveLocalModelEnabled,
            usesExternalServer: false,
            isManagedBuiltInLocalServer: true,
            modelID: AppSettings.shared.modelID,
            generation: 0
        )
    }
    func isConnectionCurrent(_ endpoint: Endpoint) -> Bool { true }
    func prepareForPrediction(ifCurrent snapshot: PredictionRoutingSnapshot) -> Bool {
        fatalError("Unexpected startup for the ready test endpoint")
    }
    func infillConnection() -> Endpoint? { fatalError() }
    func connection() -> Endpoint? {
        precondition(!Thread.isMainThread)
        return Endpoint(apiKey: "test", baseURL: URL(string: "http://127.0.0.1:19111")!, modelID: AppSettings.shared.modelID)
    }
}
// Intercept all traffic in the model's private session. Emit each stream
// fragment by hand to exercise commands before and after the first token.
final class PreviewProtocol: URLProtocol {
    static var current: PreviewProtocol?
    static var started = 0
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(request.url?.absoluteString == "http://127.0.0.1:19111/completion")
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        DispatchQueue.main.async {
            Self.started += 1
            Self.current = self
        }
    }
    override func stopLoading() {}
    func send(_ content: String, last: Bool = false, logprob: Double = -0.05) {
        let event: [String: Any] = ["stop": last, "stop_type": "eos", "content": content,
                                    "completion_probabilities": [["logprob": logprob]]]
        var line = Data("data: ".utf8)
        line.append(try! JSONSerialization.data(withJSONObject: event))
        line.append(Data("\n\n".utf8))
        client?.urlProtocol(self, didLoad: line)
        if last { client?.urlProtocolDidFinishLoading(self) }
    }
}
struct PredictionDiagnostic {
    static let shared = PredictionDiagnostic()
    func record(_ reason: String, geometry: String = "") {}
}
