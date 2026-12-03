import AVFoundation
import Foundation

/// Real AVAssetReader/AVAudioFile processing in a private temporary directory.
@MainActor
enum MediaTests {
    static func fixture(_ file: URL, seconds: Int, silent: Bool = false, frequency: Float = 440) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let settings = file.pathExtension == "m4a" ? VoiceClips.encoderSettings : format.settings
        let audio = try AVAudioFile(forWriting: file, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
        buffer.frameLength = 16_000
        for i in 0..<16_000 {
            buffer.floatChannelData![0][i] = silent ? 0 : 0.3 * sin(2 * .pi * frequency * Float(i) / 16_000)
        }
        for _ in 0..<seconds { try audio.write(from: buffer) }
    }

    static func signalRecorder(at url: URL, aac: Bool) throws {
        let fmt = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        var file: AVAudioFile?
        try autoreleasepool {
            file = try AVAudioFile(forWriting: url, settings: aac ? VoiceClips.encoderSettings : fmt.settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 16_000)!
            buffer.frameLength = 16_000
            buffer.floatChannelData![0].initialize(repeating: 0, count: 16_000)
            try file!.write(from: buffer)
        }
        let termination = ApplicationTermination {
            CallRecorder.closeSegment(&file)
            try! Data().write(to: url.appendingPathExtension("closed"))
        }
        termination.installSignalHandlers()
        try Data().write(to: url.appendingPathExtension("ready"))
        withExtendedLifetime(termination) { RunLoop.main.run() }
    }

    static func checkTermination(in root: URL, aac: Bool) async throws {
        var cleanups = 0
        let termination = ApplicationTermination { cleanups += 1 }
        termination.finish()
        termination.finish()
        precondition(cleanups == 1)

        for signal in [SIGTERM, SIGINT] {
            let path = root.appendingPathComponent("termination-\(signal).\(aac ? "m4a" : "wav")")
            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["termination-fixture", path.path, aac ? "aac" : "pcm"]
            try child.run()
            defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
            await waitFor { !child.isRunning || FileManager.default.fileExists(atPath: path.appendingPathExtension("ready").path) }
            precondition(child.isRunning && kill(child.processIdentifier, signal) == 0)
            await waitFor { !child.isRunning }
            precondition(child.terminationReason == .exit && child.terminationStatus == 0)
            precondition(FileManager.default.fileExists(atPath: path.appendingPathExtension("closed").path), "cleanup did not run")
            let file = try CallPCMFileReader(path)
            while try file.nextBuffer() != nil {}
            precondition(file.framesRead >= 16_000, "truncated segment after signal: \(file.framesRead) frames")
        }
        print("PASS SIGTERM and SIGINT close readable audio segments; repeated cleanup runs once")
    }

    static func load(_ url: URL, call: CallSession? = nil, importer: AudioImporter = .shared) async -> AudioImporter.Outcome {
        await withCheckedContinuation { continuation in
            let accepted = importer.start(url: url, recoveredCall: call) { continuation.resume(returning: $0) }
            precondition(accepted)
        }
    }

    static func waitFor(_ predicate: () -> Bool) async {
        for _ in 0..<500 {
            if predicate() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        preconditionFailure("Timed out waiting for filesystem state")
    }

    // The first AAC track is silent; the second is a generated 880 Hz tone.
    static func checkMultitrackImport() async throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("two-tracks.mp4")
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        precondition(tracks.count == 2)
        let reference = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ])
        reference.add(output)
        let mixAvailable = reference.startReading()
        if mixAvailable { reference.cancelReading() }
        do {
            let source = try AudioImporter.openMedia(url, isCancelled: { false })
            var peak: Float = 0
            while let samples = try source.nextSamples() {
                peak = max(peak, samples.map(abs).max() ?? 0)
            }
            precondition(peak > 0.01, "Importer omitted the audible second track")
            print("PASS multi-track import includes audio on second track")
        } catch {
            if mixAvailable { throw error }
            print("PASS unavailable system mixer returns recoverable error on two-track MP4")
        }
    }

    static func checkCaptureBoundaries() async throws {
        let queue = DispatchQueue(label: "test.call.restart")
        let stopped = CallCaptureSession()
        let next = CallCaptureSession()
        var actions: [String] = []
        queue.suspend()
        stopped.enqueue(on: queue) { actions.append("late restart") }
        stopped.invalidate()
        next.enqueue(on: queue) { actions.append("next call") }
        queue.resume()
        queue.sync { precondition(actions == ["next call"]) }

        // Same-rate calls must get separate filter state, and the first call must keep its tail.
        let first = MonoResampler(from: 48_000)!
        let lastWord = [Float](repeating: 0, count: 4320) + [Float](repeating: 0.75, count: 480)
        let head = first.convert(lastWord)
        let tail = first.finish()
        precondition(!head.isEmpty && !tail.isEmpty && tail.contains { abs($0) > 0.001 })
        let second = MonoResampler(from: 48_000)!
        let quiet = second.convert([Float](repeating: 0, count: 4800)) + second.finish()
        precondition(!quiet.isEmpty && quiet.allSatisfy { $0 == 0 })

        let speakers = OutputVolumeChannel(device: 101, element: 0)
        let headphones = OutputVolumeChannel(device: 102, element: 0)
        var route = speakers
        var volumes: [OutputVolumeChannel: Float] = [speakers: 0.8, headphones: 0.2]
        let ducker = OutputVolumeDucker(outputs: { [route] }, read: { volumes[$0] },
                                        write: { volumes[$0] = $1; return true })
        ducker.duck(to: 0.2)
        route = headphones
        await waitFor { abs(volumes[speakers]! - 0.2) < 0.001 }
        ducker.restore()
        await waitFor { abs(volumes[speakers]! - 0.8) < 0.001 }
        precondition(volumes[headphones] == 0.2)
        route = speakers
        ducker.duck(to: 0.2)
        await waitFor { volumes[speakers]! < 0.79 }
        volumes[speakers] = 0.45
        ducker.restore()
        try await Task.sleep(nanoseconds: 250_000_000)
        precondition(volumes[speakers] == 0.45)
        volumes[speakers] = 0.8
        ducker.duck(to: 0.1)
        await waitFor { volumes[speakers]! < 0.75 }
        ducker.restoreImmediately()
        precondition(abs(volumes[speakers]! - 0.8) < 0.001)
        ducker.duck(to: 0.1)
        await waitFor { volumes[speakers]! < 0.15 }
        ducker.restore()
        await waitFor { volumes[speakers]! > 0.3 }
        ducker.restoreImmediately()
        precondition(abs(volumes[speakers]! - 0.8) < 0.001)
        ducker.duck(to: 0.1)
        await waitFor { volumes[speakers]! < 0.5 }
        volumes[speakers] = 0.65
        ducker.restoreImmediately()
        ducker.restoreImmediately()
        precondition(volumes[speakers] == 0.65)
        print("PASS synchronous volume cleanup during duck and restore, including manual override")
        print("PASS cancelled watchdog restart, isolated resampler tails and device-bound volume restoration")
    }

    static func run() async throws {
        try await checkMultitrackImport()
        try await checkCaptureBoundaries()
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let wav = root.appendingPathComponent("test audio.wav")
        try fixture(wav, seconds: 47)
        AppSettings.shared.voiceSaveAudio = true
        let answers = StubASR(["first", nil])
        VoiceController.shared.transcriber = { _, _ in await answers.next() }
        let outcome = await load(wav)
        guard case let .partial(chars, processed, total) = outcome else { fatalError("Incomplete import reported as \(outcome)") }
        precondition(chars == 5 && processed > 0 && processed < total)
        precondition(VoiceHistory.shared.added.last?.text == "first" && VoiceHistory.shared.added.last?.audio == nil)
        precondition(fm.fileExists(atPath: wav.path))
        print("PASS partial import and original audio retention")

        let call = CallSession.fresh(app: "Synthetic")
        let retryAnswers = StubASR(["first", nil])
        VoiceController.shared.transcriber = { _, _ in await retryAnswers.next() }
        let failed = await load(wav, call: call)
        guard case .recoveryPartial = failed else { fatalError("Broken recovery returned \(failed)") }
        precondition(VoiceHistory.shared.added.count == 1)

        let shortWav = root.appendingPathComponent("short.wav")
        try fixture(shortWav, seconds: 2)
        VoiceController.shared.transcriber = { _, _ in "complete" }
        VoiceClips.accept = false
        let withoutClip = await load(shortWav)
        guard case .audioNotSaved = withoutClip else { fatalError("Missing attachment returned \(withoutClip)") }
        precondition(VoiceHistory.shared.added.last?.text == "complete")
        VoiceClips.accept = true

        VoiceController.shared.transcriber = { _, _ in
            AudioImporter.shared.cancel()
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            return nil
        }
        let cancelled = await load(shortWav)
        guard case .cancelled = cancelled else { fatalError("Cancelled import returned \(cancelled)") }
        print("PASS failed recovery, attachment failure and in-flight cancellation")

        do {
            try fixture(root.appendingPathComponent("encoder-check.m4a"), seconds: 1)
        } catch {
            // Sandboxed hosts can lack the AAC codec. Exercise the same file, frame-count and
            // transaction paths with PCM in a locally supported Core Audio container.
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            VoiceClips.encoderSettings = format.settings
            print("AAC encoder unavailable on this host; exercising attachment transactions with PCM")
        }
        try await checkTermination(in: root, aac: VoiceClips.encoderSettings[AVFormatIDKey] as? UInt32 == kAudioFormatMPEG4AAC)
        let brokenReader = AudioImporter { url, cancelled in
            let source = try AudioImporter.openMedia(url, isCancelled: cancelled)
            var frames = 0
            return AudioImporter.Source(duration: source.duration, nextSamples: {
                if frames >= 16_000 * 45 { throw CocoaError(.fileReadCorruptFile) }
                let next = try source.nextSamples()
                frames += next?.count ?? 0
                return next
            }, cancel: source.cancel)
        }
        VoiceController.shared.transcriber = { _, _ in "part" }
        let interrupted = await load(wav, importer: brokenReader)
        guard case let .partial(_, consumed, duration) = interrupted else {
            fatalError("Read error treated as a complete file: \(interrupted)")
        }
        precondition(consumed < duration && VoiceHistory.shared.added.last?.audio == nil)
        print("PASS media read failure retains text boundary and discards incomplete attachment")

        let silent = root.appendingPathComponent("silence.wav")
        try fixture(silent, seconds: 2, silent: true)
        let empty = await load(silent, call: call)
        guard case .done(chars: 0) = empty else { fatalError("Requested silent call audio missing: \(empty)") }
        precondition(VoiceHistory.shared.added.last?.callID == call.id && VoiceHistory.shared.added.last?.audio == "clip")

        let calls = root.appendingPathComponent("calls")
        var s = CallSession.fresh(app: "Synthetic")
        let dir = calls.appendingPathComponent(s.id)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        s.state = .stopped
        let segment = dir.appendingPathComponent("seg-0001.m4a")
        try fixture(segment, seconds: 2)
        s.segments = [segment.lastPathComponent, "seg-0002.m4a"]
        let manifest = dir.appendingPathComponent("session.json")
        try JSONEncoder().encode(s).write(to: manifest)
        let original = try Data(contentsOf: segment)
        precondition(!AudioImporter.hasCompleteAudio(at: segment, frames: 16_000 * 3))
        let marker = dir.appendingPathComponent(".retry-manually")
        CallRecorder.recoverUnfinishedSessions(in: calls)
        await waitFor { fm.fileExists(atPath: marker.path) }
        let retained = try Data(contentsOf: segment)
        precondition(original == retained)
        precondition(VoiceHistory.shared.added.last?.callID != s.id)
        print("PASS missing segment retains source, schedules manual retry")

        // The user explicitly salvages an interrupted call with a missing middle segment and
        // an unreadable file. Recognition receives the two intact segments in manifest order.
        let third = dir.appendingPathComponent("seg-0003.m4a")
        let corrupt = dir.appendingPathComponent("seg-0004.m4a")
        try fixture(third, seconds: 2, frequency: 800)
        try Data([0x01, 0x02, 0x03]).write(to: corrupt)
        s.segments += [third.lastPathComponent, corrupt.lastPathComponent]
        try JSONEncoder().encode(s).write(to: manifest, options: .atomic)
        VoiceController.shared.transcriber = { samples, _ in
            func crosses(_ window: ArraySlice<Float>) -> Int {
                zip(window, window.dropFirst()).filter { $0 <= 0 && $1 > 0 }.count
            }
            guard samples.count >= 48_000 else { return nil }
            let firstTone = crosses(samples[8000..<24_000])
            let lastTone = crosses(samples[32_000..<48_000])
            precondition((400...470).contains(firstTone) && (750...840).contains(lastTone))
            return "first then third"
        }
        AppBanner.shared.actions.first { $0.title == "call.salvage" }!.handler()
        await waitFor { VoiceHistory.shared.added.last?.callID == s.id && !AudioImporter.shared.isRunning }
        let salvaged = VoiceHistory.shared.added.last!
        let afterSalvage = try Data(contentsOf: segment)
        precondition(salvaged.segments == ["seg-0001.m4a", "seg-0003.m4a"] && salvaged.audio != nil &&
                     salvaged.text == "[Missing parts: 2, 4.]\n\nfirst then third" && afterSalvage == original &&
                     fm.fileExists(atPath: corrupt.path))
        // Repair all the original segments, then perform a normal full retry. An attachment or
        // archive failure must leave the source available until a successful complete commit.
        try fixture(dir.appendingPathComponent("seg-0002.m4a"), seconds: 2)
        try fm.removeItem(at: corrupt)
        try fixture(corrupt, seconds: 2)
        VoiceController.shared.transcriber = { _, _ in "full fixed call" }
        VoiceClips.accept = false
        let partialCount = VoiceHistory.shared.added.count
        AppBanner.shared.actions.first!.handler()
        await waitFor { VoiceHistory.shared.added.count > partialCount && !AudioImporter.shared.isRunning }
        precondition(VoiceHistory.shared.added.last?.audio == nil && fm.fileExists(atPath: dir.path))
        VoiceClips.accept = true
        print("PASS explicit salvage marks holes, retains sources, preserves audio order and retries missing attachment")

        try JSONEncoder().encode(s).write(to: manifest, options: .atomic)
        VoiceController.shared.transcriber = { _, _ in "retry" }
        VoiceHistory.shared.result = .writeFailed
        let before = VoiceHistory.shared.added.count
        CallRecorder.recoverUnfinishedSessions(in: calls)
        try await Task.sleep(nanoseconds: 250_000_000)
        precondition(VoiceHistory.shared.added.count == before && fm.fileExists(atPath: dir.path))
        AppBanner.shared.actions.first!.handler()
        await waitFor { VoiceHistory.shared.added.count > before && !AudioImporter.shared.isRunning }
        let retainedAfterFailure = try Data(contentsOf: segment)
        precondition(retainedAfterFailure == original && VoiceHistory.shared.added.last?.callID == s.id)
        VoiceHistory.shared.result = .saved
        AppBanner.shared.actions.first!.handler()
        await waitFor { !fm.fileExists(atPath: dir.path) }
        precondition(VoiceHistory.shared.added.last?.text == "retry" && VoiceHistory.shared.added.last?.callID == s.id)
        print("PASS retry waits for durable history and requested attachment before removing source")

        let other = CallSession.fresh(app: "Concurrent")
        let recording = calls.appendingPathComponent(other.id)
        try fm.createDirectory(at: recording, withIntermediateDirectories: true)
        try JSONEncoder().encode(other).write(to: recording.appendingPathComponent("session.json"))
        let fd = open(recording.path, O_RDONLY | O_DIRECTORY)
        precondition(fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0)
        CallRecorder.recoverUnfinishedSessions(in: calls)
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(fm.fileExists(atPath: recording.path))
        close(fd)
        CallRecorder.recoverUnfinishedSessions(in: calls)
        await waitFor { !fm.fileExists(atPath: recording.path) }
        print("PASS concurrent recording is skipped until its owner releases the directory")

        var queued: [URL] = []
        for _ in 0..<2 {
            let pending = CallSession.fresh(app: "Queued")
            let path = calls.appendingPathComponent(pending.id)
            try fm.createDirectory(at: path, withIntermediateDirectories: true)
            try JSONEncoder().encode(pending).write(to: path.appendingPathComponent("session.json"))
            try Data().write(to: path.appendingPathComponent(".retry-manually"))
            queued.append(path)
        }
        CallRecorder.recoverUnfinishedSessions(in: calls)
        AppBanner.shared.actions.first!.handler()
        await waitFor { queued.allSatisfy { !fm.fileExists(atPath: $0.path) } }
        print("PASS manual recovery covers all pending sessions")
    }
}
