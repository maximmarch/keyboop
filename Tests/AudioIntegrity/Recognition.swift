import Foundation

@MainActor
enum RecognitionSelectionTests {
    static func run() async throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        let input = root.appendingPathComponent("speech.wav")
        try MediaTests.fixture(input, seconds: 47)
        let first = AudioRecognitionConfiguration(modelID: "multilingual", language: "ru-en")
        let second = AudioRecognitionConfiguration(modelID: "bilingual", language: "auto")
        let controller = VoiceController.shared
        AppSettings.shared.voiceSaveAudio = false
        controller.selected = first
        controller.transcriber = { _, recognition in
            await MainActor.run { controller.selected = second }
            return recognition.modelID + "/" + recognition.language
        }

        // The actual file reader splits this fixture twice. Change the selection in the
        // first native call and inspect the transcript committed by the history callback.
        let original = await MediaTests.load(input)
        guard case .done = original else { fatalError("First import failed: \(original)") }
        precondition(VoiceHistory.shared.added.last?.text == "multilingual/ru-en multilingual/ru-en")
        let changed = await MediaTests.load(input)
        guard case .done = changed else { fatalError("Second import failed: \(changed)") }
        precondition(VoiceHistory.shared.added.last?.text == "bilingual/auto bilingual/auto")

        // A restarted call uses its recorded settings even when another model is active.
        let call = CallSession.fresh(app: "test", recognition: first)
        let restored = try JSONDecoder().decode(CallSession.self, from: JSONEncoder().encode(call))
        precondition(restored.recognition == first)
        let recovered = await MediaTests.load(input, call: restored)
        guard case .done = recovered else { fatalError("Pinned call failed: \(recovered)") }
        precondition(VoiceHistory.shared.added.last?.text == "multilingual/ru-en multilingual/ru-en")
        var levels = CallTrackLevels()
        levels.observe(bufferCount: 2)
        precondition(!levels.microphoneOnly)
        levels.heard(stream: 0)
        precondition(levels.microphoneOnly)
        var micCall = restored
        micCall.microphoneOnly = levels.microphoneOnly
        let micSaved = await MediaTests.load(input, call: micCall)
        guard case .done = micSaved, let row = VoiceHistory.shared.added.last else { fatalError("microphone-only recovery failed") }
        precondition(!row.text.isEmpty && row.title.contains("microphone only"))
        var restarted = CallTrackLevels()
        restarted.heard(stream: 1)
        levels.merge(restarted)
        precondition(!levels.microphoneOnly)
        controller.unavailableModels.insert(first.modelID)
        let rows = VoiceHistory.shared.added.count
        let missing = await MediaTests.load(input, call: restored)
        guard case .engineFailed = missing else { fatalError("Missing pinned model returned \(missing)") }
        precondition(VoiceHistory.shared.added.count == rows)
        controller.unavailableModels = []

        // A legacy call gets a persistent selection on its first retry. Simulate a failed
        // history write, a preference change and the user's second attempt from the banner.
        let legacy = CallSession.fresh(app: "legacy")
        let dir = root.appendingPathComponent(legacy.id, isDirectory: true)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        var old = legacy
        old.segments = ["seg-0001.m4a"]
        old.recordedSeconds = 2
        try MediaTests.fixture(dir.appendingPathComponent(old.segments[0]), seconds: 2)
        let manifestURL = dir.appendingPathComponent("session.json")
        let oldBytes = try JSONEncoder().encode(old)
        let fields = try JSONSerialization.jsonObject(with: oldBytes) as! [String: Any]
        precondition(fields["recognition"] == nil)
        try oldBytes.write(to: manifestURL)
        controller.selected = first
        VoiceHistory.shared.result = .writeFailed
        CallRecorder.recoverUnfinishedSessions(in: root)
        await MediaTests.waitFor { files.fileExists(atPath: dir.appendingPathComponent(".retry-manually").path) }
        let migrated = try JSONDecoder().decode(CallSession.self, from: Data(contentsOf: manifestURL))
        precondition(migrated.recognition == first && controller.selected == second)
        VoiceHistory.shared.result = .saved
        AppBanner.shared.actions.first!.handler()
        await MediaTests.waitFor { !files.fileExists(atPath: dir.path) }
        precondition(VoiceHistory.shared.added.last?.callID == old.id)
        precondition(VoiceHistory.shared.added.last?.text == "multilingual/ru-en")
        print("PASS pinned model/language across file chunks, next import, removed model and legacy call recovery")
        for (modelID, displayName) in [("multilingual", "GigaAM Multilingual v2"), ("old-catalog-id", "old-catalog-id")] {
            let pinned = AudioRecognitionConfiguration(modelID: modelID, language: "fr")
            var saved = CallSession.fresh(app: "test", recognition: pinned)
            saved.recordedSeconds = 4
            saved.segments = ["seg-0001.m4a", "seg-0002.m4a"]
            let callDir = root.appendingPathComponent(saved.id, isDirectory: true)
            try files.createDirectory(at: callDir, withIntermediateDirectories: false)
            let firstSegment = callDir.appendingPathComponent(saved.segments[0])
            let secondSegment = callDir.appendingPathComponent(saved.segments[1])
            try MediaTests.fixture(firstSegment, seconds: 2)
            let bytes = try Data(contentsOf: firstSegment)
            let manifest = callDir.appendingPathComponent("session.json")
            let encoded = try JSONEncoder().encode(saved)
            try encoded.write(to: manifest)
            let marker = callDir.appendingPathComponent(".retry-manually")
            controller.unavailableModels.insert(modelID)
            let count = VoiceHistory.shared.added.count
            CallRecorder.recoverUnfinishedSessions(in: root)
            await MediaTests.waitFor { files.fileExists(atPath: marker.path) }
            // The second segment is deliberately absent. Looking at segments before checking
            // the model would flag damaged audio and offer to save only the available part.
            let reason = try Data(contentsOf: marker)
            precondition(reason.isEmpty && AppBanner.shared.body.contains(displayName))
            precondition(!AppBanner.shared.actions.contains { $0.title == L10n.t("call.salvage") })
            CallRecorder.recoverUnfinishedSessions(in: root)
            precondition(AppBanner.shared.body.contains(displayName))
            let retainedSegment = try Data(contentsOf: firstSegment)
            let retainedManifest = try Data(contentsOf: manifest)
            precondition(bytes == retainedSegment && encoded == retainedManifest && VoiceHistory.shared.added.count == count)
            precondition(controller.selected == second)
            controller.unavailableModels.remove(modelID)
            try bytes.write(to: secondSegment)
            AppBanner.shared.actions.first!.handler()
            await MediaTests.waitFor { !files.fileExists(atPath: callDir.path) }
            precondition(VoiceHistory.shared.added.last?.text == modelID + "/fr")
        }
        print("PASS named missing-model banner before segment access, catalog fallback and retry")
    }
}
