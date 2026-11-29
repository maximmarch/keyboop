import Foundation

enum LiveDictationTests {
    private final class Probe: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var calls: [[Float]] = []
        private(set) var boundaries: [Int] = []
        private(set) var starts: [Int] = []
        private(set) var deliveries: [(lastBoundary: Int?, lastStart: Int?, count: Int)] = []

        func boundary(_ end: Int) { lock.withLock { boundaries.append(end) } }
        func open(_ start: Int) { lock.withLock { starts.append(start) } }
        func audio(_ samples: [Float]) {
            lock.withLock { deliveries.append((boundaries.last, starts.last, samples.count)) }
        }

        func recognize(_ samples: [Float]) -> String? {
            lock.withLock {
                calls.append(samples)
                return samples.first(where: { $0 > 0 }).map { String($0) }
            }
        }
    }

    static func run() async throws {
        let rate = AudioImportPolicy.sampleRate
        let policy = LivePausePolicy.liveDictation
        let first = [Float](repeating: 0.03, count: rate)
        let pause = [Float](repeating: 0, count: rate)
        let quiet = [Float](repeating: 0.0058, count: rate)
        let finalWord = [Float](repeating: 0.04, count: 101)
        let firstTwo = first + pause + quiet + pause
        let full = firstTwo + finalWord
        let probe = Probe()
        let session = LivePauseSession(policy: policy,
            onBoundary: { probe.boundary($0) }, onOpenStart: { probe.open($0) },
            onAudio: { probe.audio($0) }) { probe.recognize($0) }
        session.append(first + pause)
        session.append(quiet + pause)
        // The final microphone callback has not reached the live session at release.
        let result = await session.finishAndAssemble(recording: full)
        precondition(result == "0.03 0.0058 0.04")
        precondition(probe.calls.flatMap { $0.filter { $0 > 0 } } == full.filter { $0 > 0 })
        precondition(probe.calls.last!.suffix(finalWord.count) == finalWord[...])
        precondition(probe.boundaries.count == 2 && probe.starts == [2 * rate - rate / 10, 4 * rate - rate / 10])
        precondition(probe.deliveries.map(\.lastBoundary) == probe.boundaries)
        precondition(probe.deliveries.map(\.lastStart) == probe.starts)
        session.append(finalWord)
        let again = await session.finishAndAssemble(recording: full)
        precondition(again == result && probe.calls.count == 3)

        // A much quieter speaker can start immediately, with no all-zero gap.
        // Carry even the uncertain half of a boundary into the following phrase.
        let softVoice = [Float](repeating: 0.003, count: 2 * rate)
        let transition = first + softVoice
        let cutter = LivePauseChunker(policy: policy)
        let split = cutter.append(transition)
        let ending = cutter.finishTail()!
        precondition(split.count == 1 && (split + [ending]).flatMap(\.samples) == transition)
        precondition(ending.samples.count > rate)

        let marker = Probe()
        let delayed = LivePauseSession(policy: policy, onOpenStart: { marker.open($0) }) { marker.recognize($0) }
        delayed.append([Float](repeating: 0, count: 18 * rate))
        let longLead = [Float](repeating: 0, count: 18 * rate) + first
        let single = await delayed.finishAndAssemble(recording: longLead)
        precondition(single == "0.03" && marker.starts == [18 * rate - rate / 10])
        precondition(marker.calls == [[Float](repeating: 0, count: rate / 10) + first])

        // Two attempts may fail in the middle. Recover only the unrecognized audio,
        // retaining the first piece even if a trailing capture callback is still in flight.
        let stub = StubASR(["once", nil, nil, "recovered", "ending"])
        let retry = LivePauseSession(policy: policy) { await stub.next(frames: $0.count) }
        retry.append(firstTwo)
        let recovered = await retry.finishAndAssemble(recording: full)
        let calls = await stub.seen
        precondition(recovered == "once recovered ending")
        precondition(calls.count == 5 && calls[1] == calls[2] && calls[2] == calls[3] && calls[4] == rate / 10 + finalWord.count)

        // A burst containing five completed phrases is larger than the live backlog.
        let burst = (1...5).flatMap { value in [Float](repeating: Float(value), count: rate) + pause }
        let backlog = Probe()
        let bounded = LivePauseSession(policy: policy) { backlog.recognize($0) }
        bounded.append(burst)
        let drained = await bounded.finishAndAssemble(recording: burst)
        precondition(drained == "1.0 2.0 3.0 4.0 5.0" && backlog.calls.count == 5)
        precondition(backlog.calls.flatMap { $0.filter { $0 > 0 } } == burst.filter { $0 > 0 })

        // An engine can confirm a quiet stretch of room tone with an empty result.
        // A genuine inference error remains a failure, even at the same volume.
        let roomTone = [Float](repeating: 0.002, count: rate)
        let room = first + pause + roomTone
        for (tailAnswer, expected) in [("" as String?, "first" as String?), (nil, nil)] {
            let stub = StubASR(["first", tailAnswer, tailAnswer, tailAnswer, tailAnswer])
            let progress = Probe()
            let speechThenRoom = LivePauseSession(policy: policy,
                onProgress: { _, end in progress.boundary(end) }) { await stub.next(frames: $0.count) }
            speechThenRoom.append(room)
            let text = await speechThenRoom.finishAndAssemble(recording: room)
            precondition(text == expected)
            if tailAnswer != nil { precondition(progress.boundaries.last == room.count) }
        }

        // A moderately loud fan can yield no tokens above the ordinary silence gate.
        // A single contextual call must recognize the previous phrase; only new words are appended.
        let noisy = first + pause + first + pause + [Float](repeating: 0.01, count: rate)
        let retryLength = noisy.count - (2 * rate - rate / 10)
        for (combined, expected) in [
            ("SECOND phrase.", "early words second phrase" as String?),
            ("Second phrase, new detail!", "early words second phrase new detail!"),
            ("Other phrase, new detail!", nil),
            ("", nil)
        ] {
            let stub = StubASR(["early words", "second phrase", "", "", combined])
            let check = LivePauseSession(policy: policy) { await stub.next(frames: $0.count) }
            check.append(noisy)
            let final = await check.finishAndAssemble(recording: noisy)
            let intervals = await stub.seen
            precondition(final == expected && intervals.count == 5 && intervals.last == retryLength)
        }
        // A true backend failure must never be confirmed as silence by an unrelated success.
        let hardFailure = StubASR(["early", "second phrase", nil, nil, "", "", "second phrase"])
        let fail = LivePauseSession(policy: policy) { await hardFailure.next(frames: $0.count) }
        fail.append(noisy)
        let failedFinal = await fail.finishAndAssemble(recording: noisy)
        let failedCalls = await hardFailure.seen
        precondition(failedFinal == nil && failedCalls.count == 6)

        // Context requests must fit the selected phrase window even after a long pause.
        let farApart = first + [Float](repeating: 0, count: 20 * rate) + [Float](repeating: 0.01, count: rate)
        let noRoom = StubASR(["known", "", "", "known"])
        let limit = LivePauseSession(policy: policy) { await noRoom.next(frames: $0.count) }
        limit.append(farApart)
        let notVerified = await limit.finishAndAssemble(recording: farApart)
        let limitedCalls = await noRoom.seen
        precondition(notVerified == nil && limitedCalls.count == 3 && limitedCalls.max()! <= 15 * rate)

        // A steady voice must make progress even if it never pauses.
        let continuous = [Float](repeating: 0.01, count: 34 * rate + 7)
        let chunks = LivePauseChunker(policy: policy)
        let closed = chunks.append(continuous)
        let tail = chunks.finishTail()!
        precondition(closed.count >= 2 && (closed + [tail]).flatMap(\.samples) == continuous)
        precondition(closed.allSatisfy { $0.seconds <= policy.maxChunkDuration })

        let cancelled = LivePauseSession(policy: policy) { _ in "late" }
        cancelled.append(first)
        cancelled.cancel()
        let discarded = await cancelled.finishAndAssemble(recording: first)
        precondition(discarded == nil)
        print("PASS live phrase boundaries, quiet speech, final microphone race, bounded queue, suffix recovery and cancellation")
    }
}
