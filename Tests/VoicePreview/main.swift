import Foundation

let rate = 16_000
let capacity = 9 * rate
let blockSize = rate / 20

// An oversized audio callback can wrap the ring by more than one full revolution.
let delayed = VoicePreview(isGigaAM: true, now: 0)
let large = (0..<(2 * capacity + 17)).map(Float.init)
let oldDraft = delayed.append(large, now: 20)!
precondition(oldDraft.samples.elementsEqual(large.suffix(capacity)))
let follow = (large.count..<(large.count + 23_000)).map(Float.init)
precondition(delayed.append(follow, now: 22) == nil)
let committed = large.count + 4_000
delayed.commit(through: committed, now: 22)
precondition(!delayed.isCurrent(oldDraft))
delayed.finishDraft()
let next = (large.count + follow.count..<(large.count + follow.count + 5_000)).map(Float.init)
let newer = delayed.append(next, now: 23.25)!
precondition(newer.samples.elementsEqual(follow.dropFirst(4_000) + next))
precondition(delayed.isCurrent(newer))
precondition(oldDraft.samples.elementsEqual(large.suffix(capacity)))

struct Summary {
    var times = [Double]()
    var samples = 0
}

func replay(isGigaAM: Bool) -> Summary {
    let window = VoicePreview(isGigaAM: isGigaAM, now: 0)
    var summary = Summary()
    for block in 0..<(60 * 20) {
        let start = block * blockSize
        let end = start + blockSize
        let now = Double(end) / Double(rate)
        let samples = (start..<end).map(Float.init)
        guard let draft = window.append(samples, now: now) else { continue }
        precondition(draft.samples.count == min(end, capacity))
        precondition(draft.samples.enumerated().allSatisfy { $0.element == Float(end - draft.samples.count + $0.offset) })
        summary.times.append(now)
        summary.samples += draft.samples.count
        window.finishDraft()
    }
    return summary
}

let originalCadence = replay(isGigaAM: false)
let adaptive = replay(isGigaAM: true)
precondition(originalCadence.times.count == 48 && originalCadence.times.first == 1.25)
precondition(adaptive.times.prefix(3).elementsEqual(originalCadence.times.prefix(3)))
precondition(zip(adaptive.times.dropFirst(), adaptive.times).allSatisfy { $0 - $1 <= 3.05 })
precondition(adaptive.samples * 2 < originalCadence.samples)
print("PASS ring chronology, delayed chunk commit, stale draft and unchanged first previews")
print("60 s input, original cadence: \(originalCadence.times.count) drafts, \(Double(originalCadence.samples) / Double(rate)) s sent to ASR")
print("60 s input, adaptive GigaAM: \(adaptive.times.count) drafts, \(Double(adaptive.samples) / Double(rate)) s sent to ASR")
