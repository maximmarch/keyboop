import AppKit
import AVFoundation

// Exercise the media pipeline on synthetic files. Hardware, Keychain, application settings,
// alerts and the archive use in-memory stand-ins.
func kbLog(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
enum L10n {
    static func t(_ key: String) -> String {
        switch key {
        case "hist.importPartialSource": return "%@ (%@/%@)"
        case "call.downloadRecoveryModel": return "Download %@ again to recover the recording."
        case "call.partialSource": return "%@ (partial)"
        case "call.micOnlySource": return "%@ (microphone only)"
        case "call.recoveredSource": return "%@ (recovered)"
        case "call.salvageMissing": return "[Missing parts: %@.]"
        default: return key
        }
    }
}
final class AppSettings {
    static let shared = AppSettings()
    var voiceHistoryEnabled = true
    var voiceSaveAudio = false
    var voiceMicUID = ""
}
final class VoiceController {
    static let shared = VoiceController()
    var selected = AudioRecognitionConfiguration(modelID: "fixture", language: "auto")
    var unavailableModels: Set<String> = []
    var onNeedModel: (() -> Void)?
    var transcriber: ([Float], AudioRecognitionConfiguration) async -> String? = { _, _ in "speech" }
    func importFinished() {}
    func importRecognitionConfiguration() -> AudioRecognitionConfiguration? {
        unavailableModels.contains(selected.modelID) ? nil : selected
    }
    func transcribeImported(_ samples: [Float], using recognition: AudioRecognitionConfiguration) async -> String? {
        guard !unavailableModels.contains(recognition.modelID) else { return nil }
        return await transcriber(samples, recognition)
    }
}
final class ModelDownloader {
    static let shared = ModelDownloader()
    static func displayName(for id: String) -> String? { id == "multilingual" ? "GigaAM Multilingual v2" : nil }
    func isInstalled(_ id: String) -> Bool { !VoiceController.shared.unavailableModels.contains(id) }
}
enum AudioDevices {
    static func nominalSampleRate(_ id: AudioObjectID) -> Double? { nil }
    static func systemDefaultInputUID() -> String? { nil }
}
enum VoiceClips {
    static var encoderSettings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16_000.0,
        AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 16_000
    ]
    static var accept = true
    struct Prepared { let wave: [UInt8] }
    static func prepareEncoded(_ raw: Data, wave: [UInt8], duration: TimeInterval) -> Prepared? {
        accept ? Prepared(wave: wave) : nil
    }
}
enum HistoryKind { case imported, call }
enum VoiceHistorySaveResult { case saved, writeFailed }
final class VoiceHistory {
    static let shared = VoiceHistory()
    var result = VoiceHistorySaveResult.saved
    var added: [(text: String, title: String, audio: String?, callID: String?, segments: [String]?)] = []
    static func reportFailure(_ r: VoiceHistorySaveResult) {}
    func addImported(_ text: String, fileName: String, clip: VoiceClips.Prepared?, kind: HistoryKind = .imported,
                     sessionID: String? = nil, recoveredSegments: [String]? = nil, completion: @escaping (VoiceHistorySaveResult) -> Void) {
        DispatchQueue.main.async {
            self.added.append((text,fileName,clip.map { _ in "clip" },sessionID,recoveredSegments))
            completion(self.result)
        }
    }
}
final class VoiceIndicator { static let shared = VoiceIndicator(); func showToast(_ text: String) {} }
final class AppBanner {
    struct Action { let title: String; let coral: Bool; let handler: () -> Void }
    static let shared = AppBanner()
    var actions: [Action] = []
    private(set) var body = ""
    func show(title: String, body: String, actions: [Action] = [], autoDismiss: TimeInterval = 0) { self.actions = actions; self.body = body }
    func dismiss() {}
}
final class MenuBarController { static var shared: MenuBarController?; func setCallRecording(_ active: Bool) {} }
enum WhisperGhosts { static func clean(_ s: String, modelID: String) -> String { s } }
final class VoiceDictionary { static let shared = VoiceDictionary(); func apply(_ s: String) -> String { s } }
