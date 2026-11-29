import Foundation

private final class TestUptime: @unchecked Sendable {
    private let lock = NSLock()
    private var time: TimeInterval = 0

    func now() -> TimeInterval { lock.withLock { time } }
    func advance(_ seconds: TimeInterval) { lock.withLock { time += seconds } }
}

func testRecognitionDeadlines() {
    let queue = DispatchQueue(label: "test.shared-engine")
    let clock = TestUptime()
    let job = VoiceRecognitionJob(uptime: clock.now)
    let releaseOther = DispatchSemaphore(value: 0)
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let interrupted = DispatchSemaphore(value: 0)
    var expirations = 0

    // First chunk waits behind another recording, runs for four seconds, and yields the
    // engine again. Neither wait consumes any of this recording's 15-second budget.
    queue.async { wait(releaseOther) }
    job.watchActiveTime(15) { expirations += 1; job.cancel() }
    job.enqueue(on: queue) { entered.signal(); wait(release) }
    clock.advance(150)
    job.checkDeadline()
    precondition(expirations == 0)
    releaseOther.signal()
    wait(entered)
    clock.advance(4)
    release.signal()
    queue.sync {}
    clock.advance(150)
    job.checkDeadline()
    precondition(expirations == 0)

    // A native finalization or batch retry receives the remaining eleven seconds.
    // Expiry interrupts this invocation exactly once and its late return is discarded.
    job.enqueue(on: queue) {
        let result = job.run(prepare: {}, interrupt: { interrupted.signal() }) {
            entered.signal()
            wait(interrupted)
            return "late"
        }
        precondition(result == nil)
    }
    wait(entered)
    clock.advance(10)
    job.checkDeadline()
    precondition(expirations == 0)
    clock.advance(1)
    job.checkDeadline()
    queue.sync {}
    job.checkDeadline()
    precondition(expirations == 1 && job.isCancelled)

    // A live stream or cold load can already own the engine when the hotkey is released.
    // Only the work after release counts. A postprocessor can continue with the same budget.
    let live = VoiceRecognitionJob(uptime: clock.now)
    var liveExpired = false
    live.enqueue(on: queue) { entered.signal(); wait(release) }
    wait(entered)
    clock.advance(100)
    live.watchActiveTime(15) { liveExpired = true }
    live.watchActiveTime(1) { preconditionFailure("replaced a running watchdog") }
    clock.advance(2)
    release.signal()
    queue.sync {}
    clock.advance(500)
    live.checkDeadline()
    precondition(!liveExpired)
    live.beginWork()
    clock.advance(13)
    live.checkDeadline()
    live.endWork()
    precondition(liveExpired)

    let complete = VoiceRecognitionJob(uptime: clock.now)
    complete.watchActiveTime(1) { preconditionFailure("expired after completion") }
    complete.beginWork()
    complete.stopWatching()
    clock.advance(100)
    complete.endWork()
    complete.checkDeadline()
    let cancelled = VoiceRecognitionJob(uptime: clock.now)
    cancelled.watchActiveTime(1) { preconditionFailure("expired after cancellation") }
    cancelled.beginWork()
    cancelled.cancel()
    clock.advance(100)
    cancelled.checkDeadline()
    cancelled.endWork()

    // Exercise the actual main-queue timer as well as the deterministic clock transitions.
    let stalled = VoiceRecognitionJob()
    var fired = false
    stalled.beginWork()
    stalled.watchActiveTime(0.01) { fired = true }
    let stop = Date().addingTimeInterval(3)
    while !fired && Date() < stop {
        RunLoop.main.run(until: Date().addingTimeInterval(0.002))
    }
    stalled.endWork()
    precondition(fired, "active watchdog never fired")
    print("PASS queued, running and interrupted ASR, active-time budget across chunks and postprocessing")
}
