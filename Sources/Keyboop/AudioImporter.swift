import AVFoundation
import AppKit

extension Notification.Name {
    /// Импорт аудиофайла (задача 229): прогресс, object = `AudioImporter.Progress`.
    static let keyboopAudioImportProgress = Notification.Name("keyboopAudioImportProgress")
    /// Импорт закончился, object = `AudioImporter.Outcome`. Окно истории показывает тост и перечитывает ленту.
    static let keyboopAudioImportFinished = Notification.Name("keyboopAudioImportFinished")
}

/// Импорт аудиофайла в историю (задача 229, 04.09.2026).
///
/// Файл читается `AVAssetReader` уже в формате движка (16 кГц, моно, Float32) небольшими буферами,
/// `AudioChunker` режет поток на куски по тишине, каждый кусок уходит в тот же движок, что и
/// диктовка (`VoiceController.transcribeImported`), текст собирается с абзацами по паузам. Памяти
/// нужно на один кусок, а не на весь файл; прогресс и отмена живут между кусками.
///
/// Клип для карточки кодируется по ходу чтения в тот же AAC 16 кбит/с, что у диктовок: часовая
/// запись это около 7 МБ на диске, и плеер карточки загружает её без заметной паузы. Перекодировать
/// исходник системным пресетом было бы в разы тяжелее и по размеру, и для окна истории.
///
/// ⚠️ Пока идёт импорт, незашифрованный `.m4a` живёт во временной папке системы: AVAudioFile умеет
/// писать AAC только в файл. Он удаляется при любом исходе, включая отмену и ошибку; исходный файл
/// человека и так лежит на его диске открытым. В лог не пишется ни имя файла, ни текст: только
/// длительности и счётчики (принцип №2).
final class AudioImporter {
    static let shared = AudioImporter()

    struct Progress {
        let fileName: String
        let processed: Double   // секунд разобрано
        let total: Double       // секунд в файле
        let remaining: Double?  // оценка остатка, nil в самом начале
    }

    enum Outcome {
        case done(chars: Int)
        case partial(chars: Int, processed: Double, total: Double)
        case recoveryPartial(processed: Double, total: Double)
        case availableSegmentsSaved
        case audioNotSaved         // полный текст сохранён без запрошенного звука
        case cancelled             // отменили до первого куска
        case empty                 // речи не нашлось
        case unreadable            // файл не открылся или в нём нет звуковой дорожки
        case historyNotSaved(VoiceHistorySaveResult)
        case engineFailed          // движок отказал или завис
    }

    private let queue = DispatchQueue(label: "ru.keyboop.import", qos: .userInitiated)
    private let lock = NSLock()
    private var running = false
    private var cancelRequested = false
    private var progress: Progress?
    var lastProgress: Progress? { lock.withLock { progress } }
    private var completion: ((Outcome) -> Void)?
    /// Сколько ждём один кусок, прежде чем считать движок зависшим. Кусок ≤ 45 с, whisper на CPU
    /// думает над ним секунды; три минуты это уже не «медленно», а «застрял».
    private let chunkTimeout: TimeInterval = 180

    struct Source {
        let duration: Double
        let nextSamples: () throws -> [Float]?
        let cancel: () -> Void
    }

    typealias OpenSource = (URL, () -> Bool) throws -> Source
    private let openSource: OpenSource

    init(openSource: @escaping OpenSource = AudioImporter.openMedia) { self.openSource = openSource }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return running }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelRequested }

    /// Запустить импорт. false — импорт уже идёт (один за раз: движок и так общий).
    @discardableResult
    func start(url: URL, recoveredCall: CallSession? = nil, recoveredSegments: [String]? = nil,
               completion: ((Outcome) -> Void)? = nil) -> Bool {
        lock.lock()
        if running { lock.unlock(); return false }
        running = true; cancelRequested = false
        self.completion = completion
        let name = recoveredCall.map {
            String(format: L10n.t(recoveredSegments == nil ? "call.recoveredSource" : "call.partialSource"), $0.sourceName)
        } ?? url.lastPathComponent
        progress = Progress(fileName: name, processed: 0, total: 0, remaining: nil)
        lock.unlock()
        guard let recognition = recoveredCall?.recognition ?? VoiceController.shared.importRecognitionConfiguration() else {
            finish(.engineFailed, tmp: nil)
            return true
        }
        queue.async { [self] in
            run(url: url, name: name, recoveredCall: recoveredCall, recoveredSegments: recoveredSegments, recognition: recognition)
        }
        return true
    }

    func cancel() {
        lock.lock(); cancelRequested = true; lock.unlock()
        kbLog("импорт: отмена запрошена")
    }

    // MARK: - Конвейер

    static func openMedia(_ url: URL, isCancelled: () -> Bool) throws -> Source {
        let asset = AVURLAsset(url: url)
        // Свойства грузим современным async API, а ждём синхронно: конвейер намеренно
        // последовательный, и своя очередь у него именно для этого.
        var tracks: [AVAssetTrack] = []
        var duration = CMTime.zero
        let loaded = DispatchSemaphore(value: 0)
        let metadata = Task {
            tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            duration = (try? await asset.load(.duration)) ?? .zero
            loaded.signal()
        }
        let deadline = DispatchTime.now() + 30
        while loaded.wait(timeout: .now() + 0.1) == .timedOut {
            if isCancelled() || DispatchTime.now() >= deadline {
                metadata.cancel()
                asset.cancelLoading()
                throw CocoaError(.fileReadUnknown)
            }
        }
        let totalSeconds = CMTimeGetSeconds(duration)
        guard !tracks.isEmpty, totalSeconds.isFinite, totalSeconds > 0,
              totalSeconds < Double(Int.max) / Double(AudioImportPolicy.sampleRate),
              let reader = try? AVAssetReader(asset: asset) else {
            kbLog("импорт: файл не читается (дорожек: \(tracks.count))")
            throw CocoaError(.fileReadCorruptFile)
        }
        let pcm: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Double(AudioImportPolicy.sampleRate),
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        // AudioMixOutput, а не TrackOutput: он честно сводит стерео в моно и пересчитывает частоту.
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: pcm)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw CocoaError(.fileReadCorruptFile) }
        reader.add(output)
        let nextSamples: () throws -> [Float]?
        if reader.startReading() {
            nextSamples = {
                guard let sb = output.copyNextSampleBuffer() else {
                    if reader.status == .completed { return nil }
                    throw reader.error ?? CocoaError(.fileReadCorruptFile)
                }
                guard let block = CMSampleBufferGetDataBuffer(sb) else { throw CocoaError(.fileReadCorruptFile) }
                let length = CMBlockBufferGetDataLength(block)
                guard length.isMultiple(of: MemoryLayout<Float>.size) else { throw CocoaError(.fileReadCorruptFile) }
                if length == 0 { return [] }
                var floats = [Float](repeating: 0, count: length / MemoryLayout<Float>.size)
                let copied = floats.withUnsafeMutableBytes { raw in
                    CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: raw.baseAddress!)
                }
                guard copied == noErr else { throw CocoaError(.fileReadCorruptFile) }
                return floats
            }
        } else if tracks.count == 1, let file = try? CallPCMFileReader(url) {
            // Segment files in the native capture format need no offline mixer.
            // A single-file fallback cannot represent two independent program tracks.
            nextSamples = {
                guard let buffer = try file.nextBuffer(), let channel = buffer.floatChannelData?[0] else { return nil }
                return Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            }
        } else {
            kbLog("импорт: reader не стартовал (\(reader.error.map { "\($0)" } ?? "?"))")
            throw reader.error ?? CocoaError(.fileReadUnknown)
        }
        return Source(duration: totalSeconds, nextSamples: nextSamples, cancel: {
            if reader.status == .reading { reader.cancelReading() }
        })
    }

    private func run(url: URL, name: String, recoveredCall: CallSession?, recoveredSegments: [String]?,
                     recognition: AudioRecognitionConfiguration) {
        let t0 = Date()
        let source: Source
        do { source = try openSource(url, { self.isCancelled }) }
        catch { finish(isCancelled ? .cancelled : .unreadable, tmp: nil); return }
        let totalSeconds = source.duration
        kbLog("импорт: старт, \(ImportProgressFormat.clock(totalSeconds)) аудио, .\(url.pathExtension.lowercased())")

        // Клип пишем по ходу, если человек хранит записи голоса. Иначе файла нет вовсе.
        var tmp: URL? = nil
        var aac: AVAudioFile? = nil
        let pcmFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                      sampleRate: Double(AudioImportPolicy.sampleRate), channels: 1, interleaved: false)
        let saveAudio = AppSettings.shared.voiceSaveAudio
        if saveAudio, recoveredCall?.audioIncomplete != true || recoveredSegments != nil, pcmFormat != nil {
            let u = FileManager.default.temporaryDirectory.appendingPathComponent("kb-import-\(UUID().uuidString).m4a")
            if let f = try? AVAudioFile(forWriting: u, settings: VoiceClips.encoderSettings) { aac = f; tmp = u }
            else { kbLog("импорт: клип писать не удалось, продолжаю без него") }
        }

        let chunker = AudioChunker()
        var envelope = aac.map { _ in EnvelopeAccumulator(totalSamples: Int(totalSeconds * Double(AudioImportPolicy.sampleRate))) }
        var pieces: [TranscriptAssembler.Piece] = []
        var processed = 0.0
        var capturedFrames: Int64 = 0
        var engineFailed = false

        func handle(_ chunk: AudioChunk) -> Bool {   // false = остановиться
            if isCancelled { return false }
            guard let raw = transcribe(chunk.samples, using: recognition) else { engineFailed = true; return false }
            let text = VoiceDictionary.shared.apply(WhisperGhosts.clean(raw, modelID: recognition.modelID).trimmingCharacters(in: .whitespacesAndNewlines))
            pieces.append(.init(text: text, gapBefore: chunk.gapBefore))
            processed = chunk.startSeconds + chunk.seconds
            report(name: name, processed: processed, total: totalSeconds, elapsed: Date().timeIntervalSince(t0))
            return true
        }

        var readFailed = false
        var stopped = false
        readLoop: while true {
            if isCancelled { stopped = true; break }
            let floats: [Float]
            do {
                guard let next = try source.nextSamples() else { break }
                if next.isEmpty { continue }
                floats = next
            } catch {
                readFailed = true
                kbLog("импорт: чтение оборвалось (\(error))")
                break
            }
            capturedFrames += Int64(floats.count)
            if let file = aac {
                if let fmt = pcmFormat,
                   let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(floats.count)),
                   let dst = buf.floatChannelData?[0] {
                    buf.frameLength = AVAudioFrameCount(floats.count)
                    floats.withUnsafeBufferPointer { dst.update(from: $0.baseAddress!, count: floats.count) }
                    do {
                        try file.write(from: buf)
                        envelope?.feed(floats)
                    } catch { aac = nil }
                } else {
                    aac = nil
                }
            }
            for chunk in chunker.feed(floats) {
                if !handle(chunk) { stopped = true; break readLoop }
            }
        }
        if !stopped {
            for chunk in chunker.flush() {
                if !handle(chunk) { stopped = true; break }
            }
        }
        if stopped || readFailed { source.cancel() }

        // AVAudioFile дописывает заголовок в deinit: отпускаем объект ДО чтения байтов (тот же
        // урок, что и в VoiceClips.encodeAAC).
        let hasCompleteAudio = !readFailed && !stopped && aac != nil
        aac = nil

        let text = TranscriptAssembler.join(pieces)
        let cancelled = isCancelled
        if cancelled && text.isEmpty { finish(.cancelled, tmp: tmp); return }
        if engineFailed && text.isEmpty { finish(.engineFailed, tmp: tmp); return }
        if readFailed && text.isEmpty { finish(.unreadable, tmp: tmp); return }
        if text.isEmpty && recoveredCall == nil {
            kbLog("импорт: речи не нашлось (\(pieces.count) кусков)")
            finish(.empty, tmp: tmp); return
        }

        let partial = cancelled || engineFailed || readFailed
        // Recovery retains the source until every chunk was processed. Publishing a partial
        // recovery under the stable call ID would make the next retry look already committed.
        if recoveredCall != nil && partial {
            finish(.recoveryPartial(processed: processed, total: totalSeconds), tmp: tmp)
            return
        }
        var clip: VoiceClips.Prepared?
        if hasCompleteAudio, recoveredCall?.audioIncomplete != true || recoveredSegments != nil, let u = tmp,
           Self.hasCompleteAudio(at: u, frames: capturedFrames), let raw = try? Data(contentsOf: u), let envelope {
            clip = VoiceClips.prepareEncoded(raw, wave: envelope.finish(), duration: Double(capturedFrames) / Double(AudioImportPolicy.sampleRate))
        }
        let missingAudio = saveAudio && clip == nil
        if text.isEmpty && missingAudio { finish(.audioNotSaved, tmp: tmp); return }
        let historyText: String
        if let recoveredCall, let recoveredSegments {
            let available = Set(recoveredSegments)
            let missing = recoveredCall.segments.enumerated().compactMap { available.contains($0.element) ? nil : String($0.offset + 1) }
            let note = missing.isEmpty ? L10n.t("call.salvageGap")
                : String(format: L10n.t("call.salvageMissing"), missing.joined(separator: ", "))
            historyText = text.isEmpty ? note : note + "\n\n" + text
        } else { historyText = text }
        let title = partial
            ? String(format: L10n.t("hist.importPartialSource"), name, ImportProgressFormat.clock(processed), ImportProgressFormat.clock(totalSeconds))
            : (recoveredCall?.audioIncomplete == true && recoveredSegments == nil ? String(format: L10n.t("call.partialSource"), name) : name)
        VoiceHistory.shared.addImported(historyText, fileName: title, clip: clip,
                                        kind: recoveredCall == nil ? .imported : .call,
                                        sessionID: recoveredCall?.id, recoveredSegments: recoveredSegments) { result in
            let outcome: Outcome
            if result != .saved {
                outcome = .historyNotSaved(result)
            } else if partial {
                outcome = .partial(chars: text.count, processed: processed, total: totalSeconds)
            } else if recoveredSegments != nil, !missingAudio {
                outcome = .availableSegmentsSaved
            } else {
                outcome = missingAudio ? .audioNotSaved : .done(chars: text.count)
            }
            self.finish(outcome, tmp: tmp)
        }
    }

    /// A successful write must leave a readable, finalized container spanning the input.
    static func hasCompleteAudio(at url: URL, frames: Int64) -> Bool {
        guard frames > 0, let file = try? CallPCMFileReader(url), file.length >= frames else { return false }
        do {
            try file.seek(to: frames - 1)
            return try file.nextBuffer(limit: 1)?.frameLength == 1
        } catch {
            return false
        }
    }

    /// Расшифровка куска через общий движок, синхронно для конвейера. nil — отказ или таймаут.
    private func transcribe(_ samples: [Float], using recognition: AudioRecognitionConfiguration) -> String? {
        let done = DispatchSemaphore(value: 0)
        var result: String? = nil
        let task = Task {
            result = await VoiceController.shared.transcribeImported(samples, using: recognition)
            done.signal()
        }
        let deadline = DispatchTime.now() + chunkTimeout
        while done.wait(timeout: .now() + 0.1) == .timedOut {
            if isCancelled || DispatchTime.now() >= deadline {
                task.cancel()
                return nil
            }
        }
        return result
    }

    private func report(name: String, processed: Double, total: Double, elapsed: TimeInterval) {
        let p = Progress(fileName: name, processed: processed, total: total,
                         remaining: ImportProgressFormat.remaining(processed: processed, total: total, elapsed: elapsed))
        lock.withLock { progress = p }
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .keyboopAudioImportProgress, object: p)
        }
    }

    private func finish(_ outcome: Outcome, tmp: URL?) {
        if let u = tmp { try? FileManager.default.removeItem(at: u) }
        DispatchQueue.main.async { [self] in
            let callback = lock.withLock { () -> ((Outcome) -> Void)? in
                running = false
                progress = nil
                defer { completion = nil }
                return completion
            }
            VoiceController.shared.importFinished()
            NotificationCenter.default.post(name: .keyboopAudioImportFinished, object: outcome)
            callback?(outcome)
        }
    }
}

/// Sequential decoder for the recorder's 16 kHz mono segment format. Core Audio reports
/// read and seek failures via OSStatus even for containers with a missing decoder.
final class CallPCMFileReader {
    private let file: ExtAudioFileRef
    private let buffer: AVAudioPCMBuffer
    let length: Int64
    private(set) var framesRead: Int64 = 0

    init(_ url: URL) throws {
        var opened: ExtAudioFileRef?
        try Self.check(ExtAudioFileOpenURL(url as CFURL, &opened))
        guard let opened else { throw CocoaError(.fileReadCorruptFile) }
        do {
            var disk = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout.size(ofValue: disk))
            try Self.check(ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileDataFormat, &size, &disk))
            var count: Int64 = 0
            size = UInt32(MemoryLayout.size(ofValue: count))
            try Self.check(ExtAudioFileGetProperty(opened, kExtAudioFileProperty_FileLengthFrames, &size, &count))
            guard disk.mChannelsPerFrame == 1, disk.mSampleRate == Double(AudioImportPolicy.sampleRate), count > 0,
                  let format = AVAudioFormat(standardFormatWithSampleRate: disk.mSampleRate, channels: 1),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            var client = format.streamDescription.pointee
            try Self.check(ExtAudioFileSetProperty(opened, kExtAudioFileProperty_ClientDataFormat,
                                                  UInt32(MemoryLayout.size(ofValue: client)), &client))
            self.file = opened
            self.buffer = buffer
            self.length = count
        } catch {
            ExtAudioFileDispose(opened)
            throw error
        }
    }

    deinit { ExtAudioFileDispose(file) }

    func seek(to frame: Int64) throws {
        try Self.check(ExtAudioFileSeek(file, frame))
        framesRead = frame
    }

    func nextBuffer(limit: UInt32? = nil) throws -> AVAudioPCMBuffer? {
        guard framesRead < length else { return nil }
        var frames = UInt32(min(Int64(limit ?? buffer.frameCapacity), length - framesRead))
        buffer.frameLength = frames
        try Self.check(ExtAudioFileRead(file, &frames, buffer.mutableAudioBufferList))
        guard frames > 0 else { throw CocoaError(.fileReadCorruptFile) }
        framesRead += Int64(frames)
        buffer.frameLength = frames
        return buffer
    }

    private static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}
