import Accelerate
import Foundation

/// Параметры фоновой нарезки длинной диктовки по естественным паузам.
struct LivePausePolicy {
    let sampleRate: Double
    /// Минимальная длительность накопленного буфера до первой автонарезки.
    let minChunkDuration: Double
    /// Жёсткий потолок одного чанка, если человек говорит без пауз.
    let maxChunkDuration: Double
    /// Длительность тишины для естественного разрыва после minChunkDuration.
    let pauseMinDuration: Double
    /// Порог RMS-громкости кадра тишины.
    let silenceRmsThreshold: Float
    /// Only frames below this floor may be discarded between phrases.
    let discardRmsThreshold: Float
    let leadingContextSeconds: Double
    /// Шаг анализа (50 мс = 800 сэмплов на 16 кГц).
    let frameDuration: Double
    /// Окно поиска самого тихого места при достижении maxChunkDuration.
    let hardSplitLookbackSeconds: Double

    static let `default` = LivePausePolicy(
        sampleRate: 16_000,
        minChunkDuration: 10.0,
        maxChunkDuration: 25.0,
        pauseMinDuration: 0.35,
        silenceRmsThreshold: 0.008,
        discardRmsThreshold: 0.008,
        leadingContextSeconds: 0,
        frameDuration: 0.05,
        hardSplitLookbackSeconds: 4.0
    )

    /// With a live transcript, finish a spoken phrase after a half-second pause.
    /// A continuous phrase fits in the preview window even without a natural break.
    static let liveDictation = LivePausePolicy(
        sampleRate: Double(AudioImportPolicy.sampleRate),
        minChunkDuration: 0.5,
        maxChunkDuration: 15.0,
        pauseMinDuration: 0.5,
        silenceRmsThreshold: AudioImportPolicy.silenceRMS,
        // A second speaker can be much quieter than the first. Preserve even frames
        // well below the recorder's 0.001 whole-utterance signal threshold.
        discardRmsThreshold: 0.0001,
        leadingContextSeconds: 0.1,
        frameDuration: AudioImportPolicy.frameSeconds,
        hardSplitLookbackSeconds: 2.0
    )

    func pauseThreshold(peak: Float) -> Float {
        min(silenceRmsThreshold, max(discardRmsThreshold, peak * 0.2))
    }

    var frameSamples: Int {
        max(1, Int((sampleRate * frameDuration).rounded()))
    }
}

/// Инкрементальный чанкер для живого микрофонного потока:
/// накапливает аудио во время записи и отдаёт готовые фрагменты на фоновое распознавание
/// на естественных паузах, как только фрагмент становится достаточно длинным.
final class LivePauseChunker {
    let policy: LivePausePolicy

    private var unemittedSamples: [Float] = []
    private var frameRmsHistory: [Float] = []
    private var pendingFrameTail: [Float] = []
    private var emittedCount: Int = 0
    private var emittedSamplesTotal: Int = 0
    private var pendingGapBefore: Double = 0
    private var consecutiveSilentFrames: Int = 0
    private var hasSpeechInChunk = false
    private var peakRms: Float = 0
    private var leadingFrames: [[Float]] = []
    private let leadingFrameLimit: Int

    init(policy: LivePausePolicy = .default) {
        self.policy = policy
        self.leadingFrameLimit = Int((policy.leadingContextSeconds / policy.frameDuration).rounded())
    }

    var hasEmittedChunks: Bool { emittedCount > 0 }
    /// Absolute offset of the still-open phrase, including any leading silence skipped so far.
    var openStartSample: Int { emittedSamplesTotal - leadingFrames.count * policy.frameSamples }

    /// Добавляет очередной блок 16 кГц PCM и возвращает чанки, готовые к распознаванию прямо сейчас.
    func append(_ samples: [Float]) -> [AudioChunk] {
        guard !samples.isEmpty else { return [] }
        pendingFrameTail.append(contentsOf: samples)

        let frameLen = policy.frameSamples
        let frameDur = policy.frameDuration
        var ready: [AudioChunk] = []

        var offset = 0
        while offset + frameLen <= pendingFrameTail.count {
            var rms: Float = 0
            pendingFrameTail.withUnsafeBufferPointer { buf in
                vDSP_rmsqv(buf.baseAddress! + offset, 1, &rms, vDSP_Length(frameLen))
            }
            if !hasSpeechInChunk {
                if rms < policy.discardRmsThreshold {
                    // После уже отданного фрагмента продолжаем копить длительность паузы в gapBefore,
                    // не забивая новый фрагмент и Whisper/Parakeet чистой тишиной.
                    if emittedCount > 0 {
                        pendingGapBefore += frameDur
                    }
                    retainQuietFrame(pendingFrameTail[offset..<(offset + frameLen)])
                    emittedSamplesTotal += frameLen
                    offset += frameLen
                    continue
                }
                beginSpeech()
            }

            let frameSlice = pendingFrameTail[offset..<(offset + frameLen)]
            unemittedSamples.append(contentsOf: frameSlice)
            frameRmsHistory.append(rms)
            peakRms = max(peakRms, rms)
            if rms < policy.pauseThreshold(peak: peakRms) {
                consecutiveSilentFrames += 1
            } else {
                consecutiveSilentFrames = 0
            }
            offset += frameLen

            if let chunk = tryExtractChunkIfNeeded() {
                ready.append(chunk)
            }
        }
        if offset > 0 {
            pendingFrameTail.removeFirst(offset)
        }
        return ready
    }

    /// Возвращает оставшийся хвост аудио при остановке записи (если чанкер уже успел отдать предыдущие части).
    func finishTail() -> AudioChunk? {
        // A new word can begin during the final, short frame after a pause.
        if !pendingFrameTail.isEmpty &&
            (hasSpeechInChunk || AudioChunker.rms(pendingFrameTail) >= policy.discardRmsThreshold) {
            if !hasSpeechInChunk { beginSpeech() }
            unemittedSamples.append(contentsOf: pendingFrameTail)
        }
        pendingFrameTail.removeAll()
        guard hasSpeechInChunk, !unemittedSamples.isEmpty else {
            unemittedSamples.removeAll()
            frameRmsHistory.removeAll()
            hasSpeechInChunk = false
            consecutiveSilentFrames = 0
            return nil
        }
        let chunk = AudioChunk(
            samples: unemittedSamples,
            startSeconds: Double(emittedSamplesTotal) / policy.sampleRate,
            gapBefore: pendingGapBefore
        )
        emittedSamplesTotal += unemittedSamples.count
        unemittedSamples.removeAll()
        frameRmsHistory.removeAll()
        consecutiveSilentFrames = 0
        hasSpeechInChunk = false
        pendingGapBefore = 0
        emittedCount += 1
        return chunk
    }

    private func tryExtractChunkIfNeeded() -> AudioChunk? {
        let currentFrames = frameRmsHistory.count
        let frameDur = policy.frameDuration
        let unemittedDur = Double(currentFrames) * frameDur

        guard unemittedDur >= policy.minChunkDuration else { return nil }

        let requiredSilentFrames = max(1, Int((policy.pauseMinDuration / frameDur).rounded()))
        if consecutiveSilentFrames >= requiredSilentFrames {
            // Режем по середине паузы: первую половину оставляем в хвосте уходящего чанка,
            // а остаток тишины до следующей речи считаем в pendingGapBefore (см. append).
            let silentSplit = max(1, currentFrames - (consecutiveSilentFrames / 2))
            let tailDroppedFrames = currentFrames - silentSplit
            let pauseDuration = Double(consecutiveSilentFrames) * frameDur
            let canDiscard = frameRmsHistory[silentSplit...].allSatisfy { $0 < policy.discardRmsThreshold }
            let chunk = sliceChunk(upToFrame: silentSplit, nextGap: pauseDuration, dropRemainingTail: canDiscard)
            if canDiscard { emittedSamplesTotal += tailDroppedFrames * policy.frameSamples }
            updateRemainingTail()
            return chunk
        }

        if unemittedDur >= policy.maxChunkDuration {
            let lookbackFrames = max(1, Int((policy.hardSplitLookbackSeconds / frameDur).rounded()))
            let searchStart = max(1, currentFrames - lookbackFrames)
            var bestFrame = currentFrames
            var bestRms = Float.greatestFiniteMagnitude
            for idx in searchStart..<currentFrames where frameRmsHistory[idx] < bestRms {
                bestRms = frameRmsHistory[idx]
                bestFrame = idx
            }
            let chunk = sliceChunk(upToFrame: bestFrame, nextGap: 0, dropRemainingTail: false)
            updateRemainingTail()
            return chunk
        }

        return nil
    }

    private func sliceChunk(upToFrame splitFrame: Int, nextGap: Double, dropRemainingTail: Bool) -> AudioChunk? {
        let frameLen = policy.frameSamples
        let splitSample = min(unemittedSamples.count, splitFrame * frameLen)
        guard splitSample > 0 else { return nil }

        let samples = Array(unemittedSamples[..<splitSample])
        let startSeconds = Double(emittedSamplesTotal) / policy.sampleRate
        let chunk = AudioChunk(
            samples: samples,
            startSeconds: startSeconds,
            gapBefore: pendingGapBefore
        )

        if dropRemainingTail {
            retainQuietTail(after: splitSample)
            unemittedSamples.removeAll(keepingCapacity: true)
            frameRmsHistory.removeAll(keepingCapacity: true)
        } else {
            unemittedSamples.removeFirst(splitSample)
            let removedFrames = min(frameRmsHistory.count, splitFrame)
            frameRmsHistory.removeFirst(removedFrames)
        }
        emittedSamplesTotal += splitSample
        emittedCount += 1
        pendingGapBefore = nextGap
        return chunk
    }

    private func retainQuietFrame(_ frame: ArraySlice<Float>) {
        guard leadingFrameLimit > 0 else { return }
        if leadingFrames.count == leadingFrameLimit { leadingFrames.removeFirst() }
        leadingFrames.append(Array(frame))
    }

    private func retainQuietTail(after cut: Int) {
        let length = policy.frameSamples
        let start = max(cut, unemittedSamples.count - leadingFrameLimit * length)
        for offset in stride(from: start, to: unemittedSamples.count, by: length) {
            retainQuietFrame(unemittedSamples[offset..<(offset + length)])
        }
    }

    private func beginSpeech() {
        // Keep the onset and a little acoustic context. Every retained frame comes
        // from the uncommitted interval, so adjacent ASR inputs never overlap.
        emittedSamplesTotal = openStartSample
        for frame in leadingFrames {
            unemittedSamples.append(contentsOf: frame)
            frameRmsHistory.append(0)
        }
        leadingFrames.removeAll(keepingCapacity: true)
        hasSpeechInChunk = true
    }

    private func updateRemainingTail() {
        peakRms = frameRmsHistory.max() ?? 0
        hasSpeechInChunk = !frameRmsHistory.isEmpty && peakRms >= policy.discardRmsThreshold
        if hasSpeechInChunk {
            let threshold = policy.pauseThreshold(peak: peakRms)
            consecutiveSilentFrames = frameRmsHistory.reversed().prefix { $0 < threshold }.count
        } else {
            retainQuietTail(after: 0)
            emittedSamplesTotal += unemittedSamples.count
            pendingGapBefore += Double(unemittedSamples.count) / policy.sampleRate
            unemittedSamples.removeAll(keepingCapacity: true)
            frameRmsHistory.removeAll(keepingCapacity: true)
            consecutiveSilentFrames = 0
        }
    }
}

/// Управляет фоновой последовательной транскрибацией чанков во время долгой диктовки.
/// Гарантирует строгий FIFO-порядок распознавания (модели Whisper/Parakeet не thread-safe для параллельного вызова).
final class LivePauseSession: @unchecked Sendable {
    typealias Transcriber = @Sendable ([Float]) async -> String?
    typealias ProgressCallback = @Sendable (_ text: String, _ endSample: Int) -> Void

    private let chunker: LivePauseChunker
    private let transcriber: Transcriber
    private let onBoundary: (@Sendable (Int) -> Void)?
    private let onOpenStart: (@Sendable (Int) -> Void)?
    private let onAudio: (@Sendable ([Float]) -> Void)?
    private let onProgress: ProgressCallback?
    private let lock = NSLock()
    private let chunkQueue = DispatchQueue(label: "keyboop.voice.pausechunk", qos: .utility)

    // Only chunkQueue accesses the chunker and its input offsets.
    private var acceptedSamples = 0
    private var lastOpenStart = 0
    private var sealed = false

    private struct SpokenPhrase {
        let start: Int
        let text: String
    }

    private enum Recognition {
        case text(String)
        case repeatedlyEmpty
        case failed
    }

    private struct Recovery {
        let start: Int
        let gap: Double
        // Reuse a known result only for exactly the same absolute audio range.
        var emptyEnd: Int?
        var failedEnd: Int?
    }

    private var queue: [AudioChunk] = []
    private var pieces: [TranscriptAssembler.Piece] = []
    // The earliest phrase we couldn't queue or recognize. Everything before it remains reusable.
    private var recovery: Recovery?
    private var lastSpoken: SpokenPhrase?
    private var maxInputSamples: Int { Int(chunker.policy.maxChunkDuration * chunker.policy.sampleRate) }
    private var workerRunning = false
    private var cancelled = false
    private var finishedWaiters: [CheckedContinuation<Void, Never>] = []
    private var finalization: Task<String?, Never>?

    init(policy: LivePausePolicy = .default,
         onBoundary: (@Sendable (Int) -> Void)? = nil,
         onOpenStart: (@Sendable (Int) -> Void)? = nil,
         onAudio: (@Sendable ([Float]) -> Void)? = nil,
         onProgress: ProgressCallback? = nil,
         transcriber: @escaping Transcriber) {
        self.chunker = LivePauseChunker(policy: policy)
        self.transcriber = transcriber
        self.onBoundary = onBoundary
        self.onOpenStart = onOpenStart
        self.onAudio = onAudio
        self.onProgress = onProgress
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        chunkQueue.async { [weak self] in
            guard let self, !self.sealed, self.lock.withLock({ !self.cancelled && self.recovery == nil }) else { return }
            self.acceptedSamples += samples.count
            let chunks = self.chunker.append(samples)
            self.enqueue(chunks, live: true)
            let start = self.chunker.openStartSample
            if start != self.lastOpenStart {
                self.lastOpenStart = start
                self.onOpenStart?(start)
            }
            self.onAudio?(samples)
        }
    }

    func cancel() {
        let (waiters, task) = lock.withLock {
            cancelled = true
            queue.removeAll()
            let waiters = finishedWaiters
            finishedWaiters.removeAll()
            return (waiters, finalization)
        }
        task?.cancel()
        waiters.forEach { $0.resume() }
    }

    /// The recorder owns the complete waveform. A late microphone callback cannot
    /// append the same tail twice, and multiple callers share one final inference.
    func finishAndAssemble(recording: [Float]) async -> String? {
        let task = lock.withLock {
            if let finalization { return finalization }
            let task = Task { await self.finalize(recording) }
            finalization = task
            return task
        }
        return await task.value
    }

    private func finalize(_ recording: [Float]) async -> String? {
        let validCoverage = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            chunkQueue.async {
                self.sealed = true
                guard self.acceptedSamples <= recording.count else {
                    continuation.resume(returning: false)
                    return
                }
                if self.lock.withLock({ !self.cancelled && self.recovery == nil }) {
                    let step = Int(self.chunker.policy.sampleRate)
                    for start in stride(from: self.acceptedSamples, to: recording.count, by: step) {
                        guard self.lock.withLock({ !self.cancelled && self.recovery == nil }) else { break }
                        let end = min(start + step, recording.count)
                        self.enqueue(self.chunker.append(Array(recording[start..<end])), live: false)
                    }
                    if self.chunker.hasEmittedChunks || recording.count > self.maxInputSamples,
                       let tail = self.chunker.finishTail() {
                        self.enqueue([tail], live: false)
                    }
                }
                continuation.resume(returning: true)
            }
        }
        await waitUntilIdle()
        let state = lock.withLock { (cancelled: cancelled, pieces: pieces, recovery: recovery, lastSpoken: lastSpoken) }
        guard !state.cancelled, !Task.isCancelled else { return nil }
        if !validCoverage || (state.pieces.isEmpty && state.recovery == nil) {
            if recording.count > maxInputSamples {
                return await recoverSuffix(in: recording, from: Recovery(start: 0, gap: 0), prefix: [], lastSpoken: nil)
            }
            guard let text = await transcriber(recording), !lock.withLock({ cancelled }) else { return nil }
            return VoiceRecognitionOutput.validated(text, samples: recording[...])
        }
        guard let recovery = state.recovery else { return TranscriptAssembler.join(state.pieces) }
        return await recoverSuffix(in: recording, from: recovery, prefix: state.pieces, lastSpoken: state.lastSpoken)
    }

    /// Feed the unrecognized suffix through the same duration limits as live input.
    /// The recorder owns the waveform; only one small input block and one phrase are copied at a time.
    private func recoverSuffix(in recording: [Float], from retry: Recovery,
                               prefix: [TranscriptAssembler.Piece], lastSpoken: SpokenPhrase?) async -> String? {
        guard recording.indices.contains(retry.start) else { return nil }
        let cutter = LivePauseChunker(policy: chunker.policy)
        let step = Int(cutter.policy.sampleRate)
        var recovered: [TranscriptAssembler.Piece] = []
        var previous = lastSpoken
        var triedContext = false
        var offset = retry.start
        while true {
            guard !Task.isCancelled, !lock.withLock({ cancelled }) else { return nil }
            let atEnd = offset == recording.count
            let chunks: [AudioChunk]
            if atEnd {
                chunks = cutter.finishTail().map { [$0] } ?? []
            } else {
                let end = min(offset + step, recording.count)
                chunks = cutter.append(Array(recording[offset..<end]))
                offset = end
            }
            for chunk in chunks {
                let start = retry.start + startSample(of: chunk)
                let end = start + chunk.samples.count
                let knownEmpty = start == retry.start && end == retry.emptyEnd
                let result = knownEmpty ? Recognition.repeatedlyEmpty : await recognize(chunk)
                let text: String
                switch result {
                case .text(let value): text = value
                case .failed: return nil
                case .repeatedlyEmpty:
                    guard !triedContext, start >= (retry.failedEnd ?? 0), let previous else { return nil }
                    triedContext = true
                    guard let extra = await verifyWithContext(previous, recording: recording, through: end) else { return nil }
                    text = extra
                }
                let gap = recovered.isEmpty ? retry.gap : chunk.gapBefore
                recovered.append(.init(text: text, gapBefore: gap))
                if !text.isEmpty { previous = SpokenPhrase(start: start, text: text) }
            }
            if atEnd { break }
        }
        if recovered.isEmpty {
            guard VoiceRecognitionOutput.validated("", samples: recording[retry.start...]) != nil else { return nil }
        }
        return TranscriptAssembler.join(prefix + recovered)
    }

    /// An isolated noise interval can produce a successful empty result even above the
    /// silence threshold. Recheck it once with a known utterance in the same bounded window.
    /// Every confirmed word must appear in order at the beginning before we accept the continuation.
    private func verifyWithContext(_ phrase: SpokenPhrase, recording: [Float], through end: Int) async -> String? {
        guard phrase.start >= 0, phrase.start < end, end <= recording.count,
              end - phrase.start <= maxInputSamples, !Task.isCancelled, !lock.withLock({ cancelled }),
              let combined = await transcriber(Array(recording[phrase.start..<end])),
              !Task.isCancelled, !lock.withLock({ cancelled }) else { return nil }
        let separator: (Character) -> Bool = { !$0.isLetter && !$0.isNumber }
        let known = phrase.text.split(whereSeparator: separator)
        let words = combined.split(whereSeparator: separator)
        guard !known.isEmpty, words.count >= known.count,
              zip(known, words).allSatisfy({ $0.lowercased() == $1.lowercased() }) else { return nil }
        guard words.count > known.count else { return "" }
        return combined[words[known.count].startIndex...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func startSample(of chunk: AudioChunk) -> Int {
        Int((chunk.startSeconds * chunker.policy.sampleRate).rounded())
    }

    /// Caller holds lock. A running worker may fail before an earlier queue overflow.
    private func recover(from chunk: AudioChunk, result: Recognition? = nil) {
        let start = startSample(of: chunk)
        guard recovery.map({ start <= $0.start }) ?? true else { return }
        let end = start + chunk.samples.count
        var retry = Recovery(start: start, gap: chunk.gapBefore)
        switch result {
        case .repeatedlyEmpty: retry.emptyEnd = end
        case .failed: retry.failedEnd = end
        default: break
        }
        recovery = retry
    }

    private func enqueue(_ chunks: [AudioChunk], live: Bool) {
        guard !chunks.isEmpty else { return }
        // Reserve boundaries before a running ASR worker can observe new audio.
        if live {
            for chunk in chunks { onBoundary?(startSample(of: chunk) + chunk.samples.count) }
        }
        let shouldStartWorker = lock.withLock {
            guard !cancelled, recovery == nil else { return false }
            let available = max(0, 3 - queue.count)
            queue.append(contentsOf: chunks.prefix(available))
            if available < chunks.count { recover(from: chunks[available]) }
            guard !workerRunning, !queue.isEmpty else { return false }
            workerRunning = true
            return true
        }
        if shouldStartWorker {
            Task.detached(priority: .userInitiated) { [weak self] in await self?.drainWorker() }
        }
    }

    private func drainWorker() async {
        while true {
            let (next, waiters) = lock.withLock { () -> (AudioChunk?, [CheckedContinuation<Void, Never>]) in
                if !cancelled, !queue.isEmpty { return (queue.removeFirst(), []) }
                workerRunning = false
                let waiters = finishedWaiters
                finishedWaiters.removeAll()
                return (nil, waiters)
            }
            guard let chunk = next else {
                waiters.forEach { $0.resume() }
                return
            }

            let result = await recognize(chunk)
            let snapshot: String? = lock.withLock {
                guard !cancelled else { return nil }
                guard case .text(let text) = result else {
                    recover(from: chunk, result: result)
                    queue.removeAll()
                    return nil
                }
                if !text.isEmpty { lastSpoken = SpokenPhrase(start: startSample(of: chunk), text: text) }
                pieces.append(.init(text: text, gapBefore: chunk.gapBefore))
                return onProgress == nil ? nil : TranscriptAssembler.join(pieces)
            }
            if let snapshot { onProgress?(snapshot, startSample(of: chunk) + chunk.samples.count) }
        }
    }

    /// Retry this voiced interval once without repeating already recognized speech.
    private func recognize(_ chunk: AudioChunk) async -> Recognition {
        var emptyReplies = 0
        for _ in 0..<2 {
            guard !Task.isCancelled, !lock.withLock({ cancelled }) else { return .failed }
            guard let raw = await transcriber(chunk.samples) else { continue }
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !Task.isCancelled, !lock.withLock({ cancelled }) else { return .failed }
            if !text.isEmpty { return .text(text) }
            emptyReplies += 1
        }
        guard emptyReplies == 2 else { return .failed }
        return VoiceRecognitionOutput.validated("", samples: chunk.samples[...]) == nil ? .repeatedlyEmpty : .text("")
    }

    private func waitUntilIdle() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            lock.withLock {
                if cancelled || !workerRunning { continuation.resume() }
                else { finishedWaiters.append(continuation) }
            }
        }
    }
}
