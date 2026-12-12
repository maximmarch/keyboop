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
        store.addImported(text, fileName: "Call", clip: audio.map { _ in .init(wave: [1]) }, kind: .call,
                          sessionID: name, recoveredSegments: segments) { result = $0 }
        let end = ProcessInfo.processInfo.systemUptime + 5
        while result == nil && ProcessInfo.processInfo.systemUptime < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        return result!
    }
    let id = UUID().uuidString
    precondition(put("[Gap]\n\nAAA", segments: ["A"], audio: id) == .saved)
    let reloaded = VoiceHistory(fileURL: directory.appendingPathComponent("calls.enc"), readKeys: { [key] }, writeKey: { key })
    check("call clip duration survives archive reload", reloaded.all().first?.audioDuration == 1)
    let firstID = store.all().first!.audio!
    precondition(FileManager.default.fileExists(atPath: clips.appendingPathComponent(firstID).path))
    check("incomparable coverage reports previous call retained",
          put("[Gap]\n\nBBB", segments: ["B"], audio: UUID().uuidString) == .partialCallRetained &&
          store.all().first?.text == "[Gap]\n\nAAA")
    check("missing requested audio blocks full-recovery receipt",
          put("AAA BBB", segments: nil) == .partialCallRetained && store.all().first?.audio == firstID)
    settings.voiceSaveAudio = false
    check("audio opt-out allows complete text and durable success",
          put("AAA BBB", segments: nil) == .saved && store.all().count == 1 &&
          store.all().first?.text == "AAA BBB" && store.all().first?.audio == nil)
    let orphan = UUID().uuidString
    let orphanPath = clips.appendingPathComponent(orphan)
    try Data([0]).write(to: orphanPath)
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    VoiceClips.orphanCheck = { _ in
        precondition(!Thread.isMainThread)
        entered.signal()
        precondition(release.wait(timeout: .now() + 5) == .success)
        return [orphan]
    }
    defer { VoiceClips.orphanCheck = { _ in [] } }
    var purge: VoiceHistorySaveResult?
    store.forgetAudio {
        precondition(Thread.isMainThread)
        purge = $0
    }
    precondition(entered.wait(timeout: .now() + 5) == .success && purge == nil)
    var mainQueueRan = false
    DispatchQueue.main.async {
        mainQueueRan = true
        release.signal()
    }
    let end = ProcessInfo.processInfo.systemUptime + 5
    while purge == nil && ProcessInfo.processInfo.systemUptime < end {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    check("UI queue runs while legacy clips are scanned; completion follows commit on main",
          mainQueueRan && purge == .saved && !FileManager.default.fileExists(atPath: orphanPath.path))

    precondition(store.clearConfirmed(store.all()) == .saved)
    precondition(put("[Gap]", segments: ["A"]) == .saved)
    check("a complete quiet retry clears a notice-only card", put("", segments: nil) == .saved && store.all().isEmpty)
    check("a complete quiet call produces no empty card", put("", segments: nil) == .saved && store.all().isEmpty)

    settings.voiceSaveAudio = true
    precondition(put("Full live text", segments: nil) == .saved)
    let originalDate = store.all()[0].date
    precondition(put("[Missing B]\n\nA", segments: ["A"], audio: id) == .saved)
    let restored = VoiceHistory(fileURL: directory.appendingPathComponent("calls.enc"), readKeys: { [key] }, writeKey: { key })
    let card = restored.all()[0]
    check("partial audio is durable alongside the complete transcript",
          restored.all().count == 1 && card.text == "Full live text" && card.date == originalDate && card.partialAudioSegments == ["A"] &&
          card.audio.map { FileManager.default.fileExists(atPath: clips.appendingPathComponent($0).path) } == true)
    check("different missing segments cannot replace earlier partial audio",
          put("B", segments: ["B"], audio: id) == .partialCallRetained && store.all()[0] == card)
    check("complete retry upgrades audio without replacing complete live text",
          put("Disk transcript", segments: nil, audio: id) == .saved && store.all()[0].audio != card.audio &&
          store.all()[0].text == card.text && store.all()[0].callCoverage == nil)
}
