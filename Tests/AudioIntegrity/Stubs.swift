import AppKit
import AVFoundation

// Exercise the media pipeline on synthetic files. Hardware, Keychain, application settings,
// alerts and the archive use in-memory stand-ins.
func kbLog(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
enum L10n { static func t(_ key: String) -> String { key == "hist.importPartialSource" ? "%@ (%@/%@)" : key } }
final class AppSettings {
    static let shared = AppSettings()
    var voiceHistoryEnabled = true
    var voiceSaveAudio = false
    var voiceMicUID = ""
}
final class VoiceController {
    static let shared = VoiceController()
    var hasUsableModel = true
    var onNeedModel: (() -> Void)?
    var transcriber: ([Float]) async -> String? = { _ in "speech" }
    func importFinished() {}
    func transcribeImported(_ samples: [Float]) async -> String? { await transcriber(samples) }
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
    static func saveEncoded(_ raw: Data, wave: [UInt8]) -> (id: String, wave: [UInt8])? {
        accept ? ("clip",wave) : nil
    }
}
enum HistoryKind { case imported, call }
enum VoiceHistorySaveResult { case saved, writeFailed }
final class VoiceHistory {
    static let shared = VoiceHistory()
    var result = VoiceHistorySaveResult.saved
    var added: [(text: String, title: String, audio: String?, callID: String?)] = []
    static func reportFailure(_ r: VoiceHistorySaveResult) {}
    func addImported(_ text: String, fileName: String, audio: String?, wave: [UInt8]?, kind: HistoryKind = .imported,
                     sessionID: String? = nil, completion: @escaping (VoiceHistorySaveResult) -> Void) {
        DispatchQueue.main.async {
            self.added.append((text,fileName,audio,sessionID))
            completion(self.result)
        }
    }
}
final class VoiceIndicator { static let shared = VoiceIndicator(); func showToast(_ text: String) {} }
final class AppBanner {
    struct Action { let title: String; let coral: Bool; let handler: () -> Void }
    static let shared = AppBanner()
    var actions: [Action] = []
    func show(title: String, body: String, actions: [Action] = [], autoDismiss: TimeInterval = 0) { self.actions = actions }
    func dismiss() {}
}
final class MenuBarController { static var shared: MenuBarController?; func setCallRecording(_ active: Bool) {} }
enum WhisperGhosts { static func clean(_ s: String) -> String { s } }
final class VoiceDictionary { static let shared = VoiceDictionary(); func apply(_ s: String) -> String { s } }
