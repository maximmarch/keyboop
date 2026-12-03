import Foundation

let rate = 16_000
func samples(_ range: Range<Int>) -> [Float] { range.map(Float.init) }

// Continuous speech beyond the old nine-second window retains its opening words.
let longPhrase = VoicePreview(now: 0)
let firstEnd = 12 * rate
let first = longPhrase.append(samples(0..<firstEnd), now: 12)!
precondition(first.samples == samples(0..<firstEnd))
longPhrase.seal(through: firstEnd, now: 12)
precondition(!longPhrase.isCurrent(first))
longPhrase.finishDraft()
let nextEnd = firstEnd + 2 * rate
precondition(longPhrase.append(samples(firstEnd..<nextEnd), now: 14) == nil)
precondition(longPhrase.commit(through: firstEnd, now: 14))
let resumed = longPhrase.append(samples(nextEnd..<(nextEnd + 601)), now: 14.05)!
precondition(resumed.samples == samples(firstEnd..<(nextEnd + 601)))
precondition(longPhrase.isCurrent(resumed))

// Segmentation can run ahead of PCM delivery and queue several phrases while recognition is busy.
let queued = VoicePreview(now: 0)
queued.seal(through: rate, now: 1)
queued.seal(through: 2 * rate, now: 2)
queued.skipSilence(through: 2 * rate + 800)
precondition(queued.commit(through: rate, now: 2.1))
let incoming = 4 * rate
precondition(queued.append(samples(0..<incoming), now: 4) == nil)
precondition(queued.commit(through: 2 * rate, now: 4))
precondition(!queued.commit(through: rate, now: 4.1))
let after = queued.append(samples(incoming..<(incoming + 1)), now: 4.1)!
precondition(after.samples == samples((2 * rate + 800)..<(incoming + 1)))
queued.skipSilence(through: 2 * rate) // stale notification cannot replay old speech
precondition(queued.isCurrent(after))

// An oversized callback must never produce a suffix presented as a complete phrase. Once the
// chunker knows the boundary, the unpublished tail spanning the ring wrap is still available.
let cap = 2 * rate
let backlog = VoicePreview(now: 0, maxPhraseSamples: cap)
let late = 5 * cap + 97
precondition(backlog.append(samples(0..<late), now: 11) == nil)
let boundary = late - rate - 137
backlog.seal(through: boundary, now: 11)
precondition(backlog.commit(through: boundary, now: 11))
let recovered = backlog.append(samples(late..<(late + 100)), now: 12.5)!
precondition(recovered.samples == samples(boundary..<(late + 100)))

// A long leading pause does not consume the capacity intended for the next spoken phrase.
let silence = VoicePreview(now: 0, maxPhraseSamples: cap)
silence.skipSilence(through: 100 * rate)
precondition(silence.append([Float](repeating: 0, count: 100 * rate), now: 100) == nil)
let speech = samples(0..<rate)
precondition(silence.append(speech, now: 101.25)!.samples == speech)

// All windowed backends share an adaptive cadence. Compare the same growing phrase with the
// old fixed 1.25-second schedule and verify exact coverage in every draft.
let cadence = VoicePreview(now: 0)
let blockSize = rate / 20
var times = [Double]()
var processed = 0
var fixedSchedule = 0
for block in 0..<(20 * 20) {
    let start = block * blockSize
    let end = start + blockSize
    if (block + 1).isMultiple(of: 25) { fixedSchedule += end }
    let now = Double(end) / Double(rate)
    if let draft = cadence.append(samples(start..<end), now: now) {
        precondition(draft.samples.count == end)
        precondition(draft.samples.first == 0 && draft.samples.last == Float(end - 1))
        times.append(now)
        processed += draft.samples.count
        cadence.finishDraft()
    }
}
precondition(times.first == 1.25)
precondition(zip(times.dropFirst(), times).allSatisfy { $0 - $1 <= 3.05 })
precondition(processed < fixedSchedule * 2 / 3)
print("PASS complete open phrases, exact boundaries, delayed and out-of-order callbacks, bounded backlog and long pauses")
print("20 s continuous speech: \(times.count) adaptive drafts, \(Double(processed) / Double(rate)) s sent to ASR")

var hud = VoiceHUDRecording()
let start = Date(timeIntervalSince1970: 100)
hud.begin(1, now: start)
hud.text = "first draft"
hud.begin(2, now: start.addingTimeInterval(3))
precondition(hud.text.isEmpty && hud.showsClock(inIsland: false))
hud.text = "second draft"
hud.begin(2, now: start.addingTimeInterval(5))
precondition(hud.startedAt == start.addingTimeInterval(3) && hud.text == "second draft")
precondition(hud.showsClock(inIsland: true) && !hud.showsClock(inIsland: false))

let fullText = String(repeating: "обычная диктовка ", count: 2_000) + "конец фразы"
var measures = 0
let visible = VoiceHUDRecording.visibleTail(fullText) { candidate in
    measures += 1
    precondition(candidate.count <= 161)
    return candidate.count <= 17
}
precondition(measures <= 9 && visible == "…конец фразы")
let composed = String(repeating: "👩🏽‍💻", count: 230)
precondition(VoiceHUDRecording.visibleTail(composed) { $0.count <= 3 } == "…👩🏽‍💻👩🏽‍💻")
precondition(VoiceHUDRecording.visibleTail("без обрезки") { _ in true } == "без обрезки")
print("PASS HUD recording ownership, island timer and bounded Unicode tail metrics")
