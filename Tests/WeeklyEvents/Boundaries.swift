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
struct AppSettings {
    static let shared = AppSettings()
    let predictionReplyContextEnabled = false, predictionReplyOCREnabled = false
    let nextWordEnabled = false, wordCompletionEnabled = true
    let predictionSystemSpellingEnabled = false, predictiveLocalModelEnabled = false
    let predictionReferencePreferences = PredictionReferenceIndex.Preferences(useField: false, glossary: "")
}
struct PersonalDictionary {
    static let shared = PersonalDictionary()
    let revision: UInt64 = 0
    func snapshot(for bundle: String) -> Self { fatalError() }
    func completion(for prefix: String) -> String? { fatalError() }
    func reservesForLearning(_ word: String) -> Bool { fatalError() }
}
struct WebsiteContextProvider {
    static let shared = WebsiteContextProvider()
    struct LearningScope: Equatable { let bundleID: String }
    func learningScope(in bundleID: String) -> LearningScope? { nil }
    func blocksPrivateReplyContext(in bundleID: String) -> Bool { true }
}
enum ReplyMessageReader {
    enum Host { case browser, chatGPT, antigravity, mail, messages
        init?(bundleID: String?) { return nil }
    }
    struct Source {
        let usedOCR = false, text = ""
        func matches(_ current: Source?) -> Bool { false }
    }
    static func read(host: Host, editor: AXUIElement, pid: pid_t, position: Int, length: Int, caret: CGRect,
                     allowOCR: Bool, allowPrivateBrowser: Bool, previous: Source?,
                     cancelled: @escaping () -> Bool) -> Source? { fatalError() }
}
struct PredictionRuntime {
    static let shared = PredictionRuntime()
    struct Endpoint { let apiKey: String?, baseURL: URL, modelID: String? }
    struct Status { let messageKey = "" }
    let infillStatus = Status()
    func infillConnection() -> Endpoint? { fatalError() }
    func connection() -> Endpoint? { fatalError() }
}
struct PredictionDiagnostic {
    static let shared = PredictionDiagnostic()
    func record(_ reason: String, geometry: String = "") {}
}
