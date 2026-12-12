import CryptoKit
import Foundation

func checkDeferredDictation(in directory: URL, key: SymmetricKey) throws {
    let fs = FileManager.default
    let clips = directory.appendingPathComponent("fixture-clips", isDirectory: true)
    try fs.createDirectory(at: clips, withIntermediateDirectories: false)
    VoiceClips.root = clips

    func until(_ condition: () -> Bool) {
        let end = ProcessInfo.processInfo.systemUptime + 5
        while !condition() && ProcessInfo.processInfo.systemUptime < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        }
        precondition(condition(), "history worker did not finish")
    }
    let settings = AppSettings.shared
    // The menu filters expired items without committing. Changing the policy may be
    // the next write, even if the history window has never been opened.
    for newLimit in [0, 60] {
        var now = Date()
        let url = directory.appendingPathComponent("lengthen-\(newLimit).enc")
        let worker = DispatchQueue(label: "fixture.retention")
        let store = VoiceHistory(fileURL: url, readKeys: { [key] }, writeKey: { key },
                                 now: { now }, clipQueue: worker)
        settings.voiceHistoryEnabled = true
        settings.voiceSaveAudio = true
        settings.voiceHistoryMinutes = 30
        VoiceClips.prepareClip = { _ in .init(wave: [1]) }
        store.add("expired", recording: .init(samples: [1], permission: settings.dictationAudioPermission))
        _ = store.lastVisible()
        worker.sync {}
        let file = clips.appendingPathComponent(store.lastVisible()!.audio!)
        precondition(fs.fileExists(atPath: file.path))
        now.addTimeInterval(31 * 60)
        precondition(store.lastVisible() == nil)
        precondition(store.applyRetention(minutes: newLimit) == .saved)
        settings.voiceHistoryMinutes = newLimit
        let reopened = VoiceHistory(fileURL: url, readKeys: { [key] }, writeKey: { key }, now: { now })
        check("extending retention to \(newLimit) never revives expired text or audio",
              reopened.all().isEmpty && !fs.fileExists(atPath: file.path))
    }
    for action in ["attach", "delete", "clear", "forget-and-enable", "expire", "encoding-failure", "disable-history"] {
        let clock = Date(timeIntervalSince1970: 1_700_000_000)
        var currentTime = clock
        let url = directory.appendingPathComponent("dictation-" + action)
        let encoderQueue = DispatchQueue(label: "fixture.encoder")
        let history = VoiceHistory(fileURL: url, readKeys: { [key] }, writeKey: { key },
                                   now: { currentTime }, clipQueue: encoderQueue)
        settings.voiceHistoryEnabled = true
        settings.voiceSaveAudio = true
        settings.voiceHistoryMinutes = 0
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        VoiceClips.prepareClip = { samples in
            if samples == [1] {
                entered.signal()
                precondition(release.wait(timeout: .now() + 5) == .success, "encoder stayed blocked")
                if action == "encoding-failure" { return nil }
            }
            return .init(wave: samples.map(UInt8.init))
        }
        var saved: VoiceHistorySaveResult?
        let recording = VoiceHistory.DictationAudio(samples: [1], permission: settings.dictationAudioPermission)
        history.add("identical", recording: recording) { saved = $0 }
        precondition(entered.wait(timeout: .now() + 5) == .success)
        until { saved != nil }
        let committed = history.all()
        let original = committed[0]
        check("text completion precedes held encoder (\(action))",
              saved == .saved && committed.count == 1 && original.text == "identical" && original.audio == nil)
        switch action {
        case "delete": precondition(history.remove(date: original.date, text: original.text) == .saved)
        case "clear": precondition(history.clearConfirmed(committed) == .saved)
        case "forget-and-enable":
            settings.voiceSaveAudio = false
            var purge: VoiceHistorySaveResult?
            history.forgetAudio { purge = $0 }
            until { purge != nil }
            precondition(purge == .saved)
            settings.voiceSaveAudio = true
        case "expire":
            settings.voiceHistoryMinutes = 1
            currentTime = clock.addingTimeInterval(61)
        case "disable-history": settings.voiceHistoryEnabled = false
        default: break
        }
        if action == "disable-history" {
            var disabled: VoiceHistorySaveResult?
            history.add("disabled", recording: recording) { disabled = $0 }
            until { disabled != nil }
            precondition(disabled == .disabled)
        }
        if action == "attach" {
            let second = VoiceHistory.DictationAudio(samples: [2], permission: settings.dictationAudioPermission)
            history.add("identical", recording: second)
            precondition(history.all().count == 2)
        }
        release.signal()
        encoderQueue.sync {}
        let entries = history.all()
        let card = entries.first { $0.sessionID == original.sessionID }
        if action == "attach" {
            check("same text/date recordings attach to their own IDs",
                  entries.count == 2 && card?.wave == [1] && card?.audioDuration == 1 && Set(entries.compactMap(\.audio)).count == 2)
        } else {
            check("stale or failed encoder leaves no clip (\(action))",
                  card?.audio == nil && !fs.fileExists(atPath: clips.appendingPathComponent(original.sessionID!).path))
            if ["delete", "clear", "expire"].contains(action) { precondition(card == nil) }
            else { precondition(card?.text == "identical") }
        }
        precondition(history.clearConfirmed(entries) == .saved)
    }

    // Focus validation and synthetic keystrokes can delay insertion completion. Opting out
    // during that interval invalidates its old audio permission even after an immediate opt-in.
    for disableHistory in [true, false] {
        settings.voiceHistoryEnabled = true
        settings.voiceSaveAudio = true
        let encoderQueue = DispatchQueue(label: "fixture.revoked-encoder")
        let history = VoiceHistory(fileURL: directory.appendingPathComponent("permission-\(disableHistory)"),
                                   readKeys: { [key] }, writeKey: { key }, clipQueue: encoderQueue)
        let pending = VoiceHistory.DictationAudio(samples: [1], permission: settings.dictationAudioPermission)
        if disableHistory { settings.voiceHistoryEnabled = false; settings.voiceHistoryEnabled = true }
        else { settings.voiceSaveAudio = false; settings.voiceSaveAudio = true }
        VoiceClips.prepareClip = { _ in fatalError("revoked audio reached the encoder") }
        history.add("text after delayed insertion", recording: pending)
        let entries = history.all()
        encoderQueue.sync {}
        check("revoked permission during insertion keeps text only (history toggle: \(disableHistory))",
              entries.count == 1 && history.all()[0].audio == nil)
    }
}
