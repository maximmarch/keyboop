import Foundation
import CryptoKit

final class AppSettings {
    static let shared = AppSettings()
    private var generation: UInt64 = 0
    var voiceHistoryEnabled = true { didSet { if !voiceHistoryEnabled { generation += 1 } } }
    var voiceHistoryMinutes = 0
    var voiceAudioPurgePending = false
    var voiceSaveAudio = true { didSet { if !voiceSaveAudio { generation += 1 } } }
    var dictationAudioPermission: UInt64? { voiceSaveAudio && voiceHistoryEnabled ? generation : nil }
}

extension Notification.Name {
    static let keyboopVoiceHistoryChanged = Notification.Name("test-history-changed")
}
func kbLog(_ text: String) {}
enum L10n { static func t(_ key: String) -> String { key } }
final class VoiceIndicator {
    static let shared = VoiceIndicator()
    func showToast(_ text: String) {}
}

// The real history store, encrypted archive and journal use fixture audio and an ephemeral key.
enum VoiceClips {
    struct Prepared { let wave: [UInt8]; var duration: TimeInterval = 1 }
    static var prepareClip: ([Float]) -> Prepared? = { _ in nil }
    static var root: URL!
    static func prepare(samples: [Float]) -> Prepared? { prepareClip(samples) }

    static func write(_ clip: Prepared, id: String) throws {
        try Data(clip.wave).write(to: root.appendingPathComponent(id), options: .atomic)
    }
    static func removeUnreferenced(_ id: String) -> Bool {
        let path = root.appendingPathComponent(id)
        guard FileManager.default.fileExists(atPath: path.path) else { return true }
        do { try FileManager.default.removeItem(at: path); return true }
        catch { return false }
    }
    static var orphanCheck: (Set<String>) -> Set<String> = { _ in [] }
    static func legacyOrphans(excluding referenced: Set<String>, keys: () -> [SymmetricKey]) throws -> Set<String> {
        orphanCheck(referenced)
    }
    static func delete(_ id: String) { _ = removeUnreferenced(id) }
}
