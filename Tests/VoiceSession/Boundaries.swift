import AppKit
import Foundation

// No user defaults, models, devices, credentials, network, system volume, or keyboard events.
let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

// Count confirmed deliveries in memory. Never resolve the application's preferences.
final class WeeklyActivity {
    static let shared = WeeklyActivity()
    enum Event { case words(Int) }
    var counts = [Int]()
    func record(_ event: Event, at: Date = Date()) {
        precondition(Thread.isMainThread)
        if case let .words(count) = event { counts.append(count) }
    }
}

func NSHomeDirectory() -> String { scratch.path }
struct FileManager {
    static let `default` = FileManager()
    func urls(for: Foundation.FileManager.SearchPathDirectory,
              in: Foundation.FileManager.SearchPathDomainMask) -> [URL] { [scratch] }
    func createDirectory(at url: URL, withIntermediateDirectories: Bool) throws {
        precondition(url.path.hasPrefix(scratch.path + "/"))
        try Foundation.FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func fileExists(atPath path: String) -> Bool { Foundation.FileManager.default.fileExists(atPath: path) }
    func attributesOfItem(atPath path: String) throws -> [FileAttributeKey: Any] {
        try Foundation.FileManager.default.attributesOfItem(atPath: path)
    }
}

final class UserDefaults {
    static let standard = UserDefaults()
    private var values: [String: Any] = [:]
    private let lock = NSLock()
    func register(defaults: [String: Any]) { lock.withLock { values.merge(defaults) { a, _ in a } } }
    func set(_ value: Any?, forKey key: String) { lock.withLock { values[key] = value } }
    func removeObject(forKey key: String) { set(nil, forKey: key) }
    func object(forKey key: String) -> Any? { lock.withLock { values[key] } }
    func bool(forKey key: String) -> Bool { object(forKey: key) as? Bool ?? false }
    func integer(forKey key: String) -> Int { object(forKey: key) as? Int ?? 0 }
    func double(forKey key: String) -> Double { object(forKey: key) as? Double ?? 0 }
    func string(forKey key: String) -> String? { object(forKey: key) as? String }
    func data(forKey key: String) -> Data? { object(forKey: key) as? Data }
    func array(forKey key: String) -> [Any]? { object(forKey: key) as? [Any] }
}

final class AudioRecorder {
    static var next = Recording()
    static var waitForPermission = false
    static var access: CheckedContinuation<Bool, Never>?
    static var starts = 0
    static var microphoneOpen = false
    struct Recording {
        var samples = [Float](repeating: 0.5, count: 8_000)
        var rms: Float = 0.5
        var hasSignal = true
    }
    var onDied: ((Recording, String) -> Void)?
    var isRecording = false
    @MainActor static func requestAccess() async -> Bool {
        if !waitForPermission { return true }
        return await withCheckedContinuation { access = $0 }
    }
    func start() throws { Self.starts += 1; isRecording = true; Self.microphoneOpen = true }
    func stopWithLevel() -> Recording { isRecording = false; return Self.next }
    func stop() -> [Float] { stopWithLevel().samples }
    func releaseNow() { Self.microphoneOpen = false }
    func setChunkHook(_ hook: (([Float]) -> Void)?) {}
    func switchChunkHookReplayingCapture(_ hook: @escaping ([Float]) -> Void) {}
    func setLevelHook(_ hook: @escaping (Float) -> Void) {}
}

struct ModelDownloader {
    static let shared = ModelDownloader()
    static let defaultModelId = "fixture"
    struct Model {
        let id = "fixture", hasModelDirectory = false, languages: [String] = []
        let capabilities = Capabilities()
        struct Capabilities { let languageDetection = false }
        func installedURL(in directory: URL) -> URL? { directory.appendingPathComponent("fixture") }
    }
    static func runtimeModel(for name: String, in directory: URL? = nil) -> Model? { Model() }
    static func canonicalModelID(for name: String) -> String { name }
    static func resolvedModelPath(for name: String) -> String { "" }
    static func firstInstalledModelId() -> String? { nil }
    static func languageHint(_ setting: String, for id: String) -> String { "auto" }
    func isInstalled(_ name: String) -> Bool { true }
}
struct GigaAMONNX {
    let supportsStreaming = false, backend = ""
    init?(directory: String, model: ModelDownloader.Model, threads: Int, forceCPU: Bool) { return nil }
    func setAborted(_ b: Bool) {}
    func transcribe(samples: [Float], language: String, allowEmptyPhrase: Bool = false) -> String? { nil }
    func beginStream(language: String) -> Bool { false }
    func feedStream(_ samples: [Float]) -> (text: String, changed: Bool)? { nil }
    func finishStream() -> String? { nil }
    func resetStream() {}
}
protocol PairListStore: AnyObject {
    func pairs() -> [(String, String)]
    func setAll(_ pairs: [(String, String)])
}

final class URLSession {
    static let lock = NSLock()
    static var hosts: [String] = []
    static var reply: String?
    init(configuration: URLSessionConfiguration, delegate: LoopbackModelRequestDelegate, delegateQueue: OperationQueue?) {}
    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let reply = Self.lock.withLock {
            Self.hosts.append(request.url!.host!)
            return Self.reply
        }
        guard let reply else {
            precondition(String(decoding: request.httpBody!, as: UTF8.self).contains("testing"))
            throw URLError(.cancelled)
        }
        let body = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": reply]]]])
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
struct LoopbackModelRequestDelegate {}
struct PostProcessCredential {
    static let shared = PostProcessCredential()
    static var onRead: (() -> Void)?
    func value(for url: String) -> String {
        Self.onRead?()
        return ""
    }
}
struct PredictionRuntime {
    static let dictation = PredictionRuntime(), hasBuiltInServer = false, gemmaDictationModelID = "fixture"
    let hasSelectedModel = false, statusText = ""
    struct Connection { let baseURL: URL, modelAlias: String?, modelID: String?, apiKey: String? }
    func prepareForDictation() {}
    func waitForChatConnection() async throws -> Connection? { nil }
}
enum PredictionReferenceIndex {
    struct Preferences: Equatable { let useField: Bool, glossary: String, replyContext: Bool, replyOCR: Bool }
}
struct SageRuntime {
    static let shared = SageRuntime(), dictationBudget: Double = 1
    enum State { case unavailable, ready }
    static var reply: String?
    var state: State { Self.reply == nil ? .unavailable : .ready }
    func correctDictation(_ text: String, allowed: () async -> Bool) async -> String {
        guard await allowed(), let reply = Self.reply else { return text }
        return SageCorrectionText.validatedDictation(reply, for: text) ?? text
    }
}
struct VoiceHistory {
    static let shared = VoiceHistory()
    enum Result { case saved, disabled }
    struct DictationAudio { let samples: [Float], permission: UInt64? }
    func add(_ text: String, recording: DictationAudio?, completion: (Result) -> Void) {
        completion(AppSettings.shared.voiceHistoryEnabled ? .saved : .disabled)
    }
    static func reportFailure(_ result: Result) {}
}

struct AppBanner {
    static var recoveries = 0
    static var recover: (() -> Void)?
    static var abandon: (() -> Void)?
    struct Action { let title: String, coral: Bool, handler: () -> Void }
    func show(title: String, body: String, actions: [Action], autoDismiss: Double, onAbandon: @escaping () -> Void) {
        precondition(title == "voice.copyUndelivered" && actions.first?.title == "voice.copyRecovery")
        Self.recoveries += 1
        Self.abandon?()
        Self.recover = actions.first?.handler
        Self.abandon = onAbandon
    }
}
final class NSPasteboard {
    enum PasteboardType { case string }
    static let general = NSPasteboard()
    var contents: String?
    func clearContents() { contents = nil }
    func setString(_ text: String, forType: PasteboardType) { contents = text }
}
struct VoiceIndicator {
    static let shared = VoiceIndicator()
    func pushLevel(_ rms: Float) {}
    static var session: Int?
    func showRecording(session: Int) { Self.session = session }
    func showProcessing(_ text: String = "") {}
    func showLive(_ text: String, session: Int) {}
    func showToast(_ text: String) {}
    func hide() {}
}
struct LayoutManager {}
struct MenuBarController { static let shared: Self? = nil; func pushLevel(_ rms: Float) {} }
struct AudioImporter { static let shared = Self(); let isRunning = false }
struct CallRecorder { static let shared = Self(); let isBusy = false }
enum Engine {
    static var bundleID = "test"
    static func frontmostBundleID() -> String { bundleID }
}
enum Sounds { static let allMuted = true; static func beep() {} }
enum CueSynth { static let startData = Data(), stopData = Data(), failData = Data() }
enum SystemVolume { static func restore() {}; static func duck(to level: Float) {} }
enum L10n { static func t(_ key: String) -> String { key } }
enum SpotlightWatch { static func ownsSelection(in pid: pid_t) -> Bool { false } }
extension Notification.Name { static let keyboopVoiceInserted = Self("test-voice-inserted") }
func kbLog(_ message: String) {}
