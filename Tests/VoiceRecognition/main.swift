import Foundation

func wait(_ event: DispatchSemaphore) {
    precondition(event.wait(timeout: .now() + 5) == .success)
}

testRecognitionDeadlines()

let queue = DispatchQueue(label: "test.recognition")

// A queued or completed operation can be cancelled while a different one owns the engine.
let final = VoiceRecognitionJob()
let draft = VoiceRecognitionJob()
let importJob = VoiceRecognitionJob()
let entered = DispatchSemaphore(value: 0)
let allowFinal = DispatchSemaphore(value: 0)
let finished = DispatchSemaphore(value: 0)
queue.async {
    let result = final.run(prepare: {}, interrupt: { fatalError("interrupted another job") }) {
        entered.signal()
        wait(allowFinal)
        return "complete"
    }
    precondition(result == "complete")
    finished.signal()
}
wait(entered)
draft.cancel()
let skipped: String? = draft.run(prepare: { fatalError("reset another job") }, interrupt: {}) {
    fatalError("started cancelled preview")
}
precondition(skipped == nil)
allowFinal.signal()
wait(finished)

// Late results and repeated cancellation cannot escape into the next invocation.
let active = DispatchSemaphore(value: 0)
let interrupt = DispatchSemaphore(value: 0)
let attempted = DispatchSemaphore(value: 0)
queue.async {
    let result = importJob.run(prepare: {}, interrupt: { interrupt.signal() }) {
        active.signal()
        wait(interrupt)
        return "partial"
    }
    precondition(result == nil)
    attempted.signal()
}
wait(active)
final.cancel()
precondition(interrupt.wait(timeout: .now()) == .timedOut)
importJob.cancel()
importJob.cancel()
wait(attempted)
precondition(interrupt.wait(timeout: .now()) == .timedOut)

let next = VoiceRecognitionJob()
let complete = next.run(prepare: {}, interrupt: { fatalError("stale cancellation") }) {
    importJob.cancel()
    return "next recording"
}
precondition(complete == "next recording")
print("PASS cancelled preview, isolated interruption and rejection of late recognition")
let silent = [Float](repeating: 0, count: 16_000)
let signal = silent + [Float](repeating: 0.25, count: 320) + silent
precondition(VoiceRecognitionOutput.validated("", samples: silent[...]) == "")
precondition(VoiceRecognitionOutput.validated(" ", samples: signal[...]) == nil)
precondition(VoiceRecognitionOutput.validated("words", samples: signal[...]) == "words")

// Capture remains in memory for ASR. Detaching a long utterance must retain its exact
// samples and weighted RMS while the next recording starts from an empty buffer.
var recording = AudioRecorder.RecordingBuffer()
let second = [Float](repeating: 0.5, count: 16_000)
let tail = [Float](repeating: 1, count: 7_999)
for _ in 0..<600 {
    second.withUnsafeBufferPointer { recording.append($0, rms: 0.5) }
}
tail.withUnsafeBufferPointer { recording.append($0, rms: 1) }
let beforeStop = ProcessInfo.processInfo.systemUptime
let first = recording.finish()
let elapsed = (ProcessInfo.processInfo.systemUptime - beforeStop) * 1_000
let count = 600 * second.count + tail.count
precondition(first.samples.count == count)
precondition(first.samples[600 * second.count - 1] == 0.5 && first.samples.suffix(tail.count).elementsEqual(tail))
let reference = Float(sqrt((Double(600 * second.count) * 0.25 + Double(tail.count)) / Double(count)))
precondition(abs(reference - first.rms) < 0.000_001)
let empty = recording.finish()
precondition(empty.samples.isEmpty && empty.rms == 0)
tail.withUnsafeBufferPointer { recording.append($0, rms: 1) }
let another = recording.finish()
precondition(another.samples == tail && another.rms == 1 && first.samples.first == 0.5)
print("PASS 10-minute PCM capture, weighted RMS, detach and reuse (stop \(elapsed) ms)")

// A quiet word followed by a long pause must survive release of the dictation hotkey.
// Use callback sizes that do not divide the 20 ms analysis frame.
func feed(_ samples: [Float], packetSize: Int, to recording: inout AudioRecorder.RecordingBuffer) {
    samples.withUnsafeBufferPointer { pcm in
        for start in stride(from: 0, to: pcm.count, by: packetSize) {
            let packet = UnsafeBufferPointer(rebasing: pcm[start..<min(start + packetSize, pcm.count)])
            let rms = sqrt(packet.reduce(Float.zero) { $0 + $1 * $1 } / Float(packet.count))
            recording.append(packet, rms: rms)
        }
    }
}

var paused = AudioRecorder.RecordingBuffer()
let tone = (0..<16_000).map { Float(0.01 * sqrt(2.0) * sin(2.0 * .pi * 400 * Double($0) / 16_000)) }
feed(tone, packetSize: 157, to: &paused)
for _ in 0..<119 {
    silent.withUnsafeBufferPointer { paused.append($0, rms: 0) }
}
let quietWord = paused.finish()
precondition(quietWord.samples.count == 120 * 16_000 && quietWord.rms < 0.001 && quietWord.hasSignal)

// Reusing the recorder resets the decision. Two adjacent loud frames and a separate
// click cannot satisfy the sustained-signal gate, including when all arrive in one callback.
var clicks = [Float](repeating: 0, count: 160_000)
for index in [0, 320, 960] { clicks[index] = 0.2 }
feed(clicks, packetSize: clicks.count, to: &paused)
precondition(!paused.finish().hasSignal)
feed(silent, packetSize: 257, to: &paused)
precondition(!paused.finish().hasSignal)
feed([Float](repeating: 0.002, count: 16_000), packetSize: 257, to: &paused)
precondition(paused.finish().hasSignal, "preserve the original whole-recording RMS gate")
print("PASS quiet word followed by 119 seconds of silence, irregular callbacks, isolated clicks and silence")

let captured = (0..<36_701).map(Float.init)
for acknowledged in [0, 257, 16_000, captured.count - 1, captured.count] {
    var received = Array(captured.prefix(acknowledged))
    let answer = VoiceStreamFinalizer.finish(recording: captured, acknowledged: acknowledged, feed: { packet in
        precondition(!packet.isEmpty && packet.count <= 16_000)
        received.append(contentsOf: packet)
        return true
    }, finalize: { received == captured ? "complete" : nil })
    precondition(answer == "complete")
}
var attempts = 0
let rejected = VoiceStreamFinalizer.finish(recording: captured, acknowledged: 1, feed: { _ in
    attempts += 1
    return attempts < 2
}, finalize: { fatalError("cannot deliver a partial stream as the final transcript") })
precondition(rejected == nil && attempts == 2)
precondition(VoiceStreamFinalizer.finish(recording: captured, acknowledged: captured.count + 1,
    feed: { _ in fatalError("bad coverage") }, finalize: { fatalError("bad coverage") }) == nil)
print("PASS streamed final includes the exact unsent tail and rejects incomplete coverage and failed feeds")
