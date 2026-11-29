import CryptoKit
import Foundation

func checkRecoveredCallStore(in directory: URL, key: SymmetricKey) throws {
    let name = UUID().uuidString
    let clips = directory.appendingPathComponent("call-clips")
    try FileManager.default.createDirectory(at: clips, withIntermediateDirectories: true)
    VoiceClips.root = clips
    let store = VoiceHistory(fileURL: directory.appendingPathComponent("calls.enc"), readKeys: { [key] }, writeKey: { key })
    let settings = AppSettings.shared
    settings.voiceHistoryEnabled = true
    settings.voiceSaveAudio = true

    func put(_ text: String, segments: [String]?, audio: String? = nil) -> VoiceHistorySaveResult {
        var result: VoiceHistorySaveResult?
        store.addImported(text, fileName: "Call", audio: audio, wave: nil, kind: .call,
                          sessionID: name, recoveredSegments: segments) { result = $0 }
        let end = ProcessInfo.processInfo.systemUptime + 5
        while result == nil && ProcessInfo.processInfo.systemUptime < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        return result!
    }
    let id = UUID().uuidString
    precondition(put("[Gap]\n\nAAA", segments: ["A"], audio: id) == .saved)
    check("incomparable coverage reports previous call retained",
          put("[Gap]\n\nBBB", segments: ["B"], audio: UUID().uuidString) == .partialCallRetained &&
          store.all().first?.text == "[Gap]\n\nAAA")
    check("missing requested audio blocks full-recovery receipt",
          put("AAA BBB", segments: nil) == .partialCallRetained && store.all().first?.audio == id)
    settings.voiceSaveAudio = false
    check("audio opt-out allows complete text and durable success",
          put("AAA BBB", segments: nil) == .saved && store.all().count == 1 &&
          store.all().first?.text == "AAA BBB" && store.all().first?.audio == nil)
    precondition(store.clearConfirmed(store.all()) == .saved)
    precondition(put("[Gap]", segments: ["A"]) == .saved)
    check("a complete quiet retry clears a notice-only card", put("", segments: nil) == .saved && store.all().isEmpty)
    check("a complete quiet call produces no empty card", put("", segments: nil) == .saved && store.all().isEmpty)
}
