import Foundation

/// Confined to the live session lock. Only scheduled recognitions copy the chronological tail.
final class VoicePreview {
    struct Draft {
        let samples: [Float]
        let committedThrough: Int
    }

    private static let sampleRate = 16_000
    private var ring = [Float](repeating: 0, count: 9 * sampleRate)
    private var received = 0
    private var committedThrough = 0
    private var lastDraftEnd: Int?
    private var lastAttempt: TimeInterval
    private var inFlight = false
    private let isGigaAM: Bool

    init(isGigaAM: Bool, now: TimeInterval) {
        self.isGigaAM = isGigaAM
        lastAttempt = now
    }

    func append(_ buffer: [Float], now: TimeInterval) -> Draft? {
        guard !buffer.isEmpty else { return nil }
        let capacity = ring.count
        let stored = min(buffer.count, capacity)
        let skipped = buffer.count - stored
        let start = (received + skipped) % capacity
        let first = min(stored, capacity - start)
        ring.withUnsafeMutableBufferPointer { destination in
            buffer.withUnsafeBufferPointer { source in
                let input = source.baseAddress! + skipped
                let output = destination.baseAddress!
                (output + start).update(from: input, count: first)
                if first < stored { output.update(from: input + first, count: stored - first) }
            }
        }
        received += buffer.count
        let count = min(capacity, received - committedThrough)
        guard !inFlight, count >= Self.sampleRate else { return nil }

        // Preserve the prompt first draft. GigaAM subsequently recomputes the whole window:
        // as it grows, let roughly a third of it change, capped at three seconds between drafts.
        let interval = isGigaAM && lastDraftEnd != nil
            ? min(3, max(1.25, Double(count) / Double(Self.sampleRate * 3)))
            : 1.25
        guard now - lastAttempt >= interval,
              received - (lastDraftEnd ?? committedThrough) >= Self.sampleRate else { return nil }
        inFlight = true
        lastAttempt = now
        lastDraftEnd = received
        let oldest = (received - count) % capacity
        let contiguous = min(count, capacity - oldest)
        var samples = [Float]()
        samples.reserveCapacity(count)
        samples.append(contentsOf: ring[oldest..<(oldest + contiguous)])
        samples.append(contentsOf: ring.prefix(count - contiguous))
        return Draft(samples: samples, committedThrough: committedThrough)
    }

    func finishDraft() { inFlight = false }

    func isCurrent(_ draft: Draft) -> Bool {
        draft.committedThrough == committedThrough
    }

    /// Keep audio captured while the completed pause chunk was waiting for recognition.
    func commit(through end: Int, now: TimeInterval) {
        guard end > committedThrough, end <= received else { return }
        committedThrough = end
        lastDraftEnd = nil
        lastAttempt = now
    }
}
