import Foundation

/// All offsets are relative to the start of the recording. Access is serialized by the live session lock.
final class VoicePreview {
    struct Draft {
        let samples: [Float]
        fileprivate let start: Int
    }

    private static let sampleRate = 16_000
    private var ring: [Float]
    private var received = 0
    private var openStart = 0
    private var sealedThrough = 0
    private var committedThrough = 0
    private var lastDraftEnd: Int?
    private var lastAttempt: TimeInterval
    private var inFlight = false

    init(now: TimeInterval, maxPhraseSamples: Int = 25 * 16_000) {
        precondition(maxPhraseSamples > 0)
        ring = [Float](repeating: 0, count: maxPhraseSamples)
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
        let count = received - openStart
        // If segmentation is behind and the beginning no longer fits, keep the visible draft.
        // A suffix alone could erase its first words. A later boundary makes drafts possible again.
        guard !inFlight, sealedThrough == committedThrough,
              count >= Self.sampleRate, count <= capacity else { return nil }

        // Full-context backends recompute the open phrase. Let more new speech accumulate as it grows.
        let interval = lastDraftEnd != nil
            ? min(3, max(1.25, Double(count) / Double(Self.sampleRate * 3)))
            : 1.25
        guard now - lastAttempt >= interval,
              received - max(openStart, lastDraftEnd ?? 0) >= Self.sampleRate else { return nil }
        inFlight = true
        lastAttempt = now
        lastDraftEnd = received
        let oldest = openStart % capacity
        let contiguous = min(count, capacity - oldest)
        var samples = [Float]()
        samples.reserveCapacity(count)
        samples.append(contentsOf: ring[oldest..<(oldest + contiguous)])
        samples.append(contentsOf: ring.prefix(count - contiguous))
        return Draft(samples: samples, start: openStart)
    }

    func finishDraft() { inFlight = false }

    func isCurrent(_ draft: Draft) -> Bool {
        sealedThrough == committedThrough && draft.start == openStart
    }

    /// A queued phrase already owns this audio, even before its recognizer has produced text.
    func seal(through end: Int, now: TimeInterval) {
        guard end > sealedThrough else { return }
        sealedThrough = end
        openStart = max(openStart, end)
        lastDraftEnd = nil
        lastAttempt = now
    }

    /// The chunker can skip leading silence without producing a phrase. Its watermark can arrive
    /// before the recording callback copies the corresponding samples into the ring.
    func skipSilence(through end: Int) {
        openStart = max(openStart, end)
    }

    @discardableResult
    func commit(through end: Int, now: TimeInterval) -> Bool {
        guard end > committedThrough else { return false }
        seal(through: end, now: now)
        committedThrough = end
        return true
    }
}

/// Presentation state belongs to the recording, including when an older transcript finishes.
struct VoiceHUDRecording {
    private(set) var session: Int?
    private(set) var startedAt: Date?
    var text = ""

    mutating func begin(_ id: Int, now: Date = Date()) {
        guard session != id else { return }
        session = id
        startedAt = now
        text = ""
    }

    func showsClock(inIsland: Bool) -> Bool { inIsland || text.isEmpty }

    /// Only a short suffix can be displayed. Bound shaping work before measuring it.
    static func visibleTail(_ text: String, fits: (String) -> Bool) -> String {
        let suffix = text.suffix(160)
        if suffix.startIndex == text.startIndex, fits(String(suffix)) { return String(suffix) }
        let chars = Array(suffix)
        var lo = 0, hi = chars.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if fits("…" + String(chars[mid...])) { hi = mid }
            else { lo = mid + 1 }
        }
        if lo > 0, !chars[lo - 1].isWhitespace,
           let space = chars[lo...].firstIndex(where: { $0.isWhitespace }), space + 1 < chars.count {
            lo = space + 1
        }
        return "…" + String(chars[lo...])
    }
}
