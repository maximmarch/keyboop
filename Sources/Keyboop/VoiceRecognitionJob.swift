import Foundation

/// A silent window may legitimately yield no tokens. An empty result for an audible
/// window cannot be joined to neighbouring text as evidence of a complete transcript.
enum VoiceRecognitionOutput {
    static func validated(_ text: String, samples: ArraySlice<Float>) -> String? {
        guard text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
        let frameSize = AudioImportPolicy.frameSamples
        let threshold = AudioImportPolicy.silenceRMS * AudioImportPolicy.silenceRMS
        for start in stride(from: samples.startIndex, to: samples.endIndex, by: frameSize) {
            let frame = samples[start..<min(start + frameSize, samples.endIndex)]
            let energy = frame.reduce(Float.zero) { $0 + $1 * $1 }
            if !energy.isFinite || energy >= threshold * Float(frame.count) { return nil }
        }
        return ""
    }
}

/// The recorder is authoritative when stop races the last microphone callback. Only
/// acknowledged frames precede the tail. Never finalize after a rejected packet.
enum VoiceStreamFinalizer {
    static func finish(recording: [Float], acknowledged: Int, feed: ([Float]) -> Bool,
                       finalize: () -> String?) -> String? {
        guard (0...recording.count).contains(acknowledged) else { return nil }
        for start in stride(from: acknowledged, to: recording.count, by: 16_000) {
            guard feed(Array(recording[start..<min(start + 16_000, recording.count)])) else { return nil }
        }
        return finalize()
    }
}

/// Each dictation, preview and import owns its cancellation. Only the active native
/// invocation registers an interrupt, and unregisters it before the queue can reuse the bridge.
final class VoiceRecognitionJob: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var interrupt: (() -> Void)?

    private let uptime: () -> TimeInterval
    private var timer: DispatchSourceTimer?
    private var onTimeout: (() -> Void)?
    private var remaining: TimeInterval = 0
    private var activeSince: TimeInterval?
    private var activeWork = 0

    init(uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.uptime = uptime
    }

    var isCancelled: Bool { lock.withLock { cancelled } }

    /// Measure only work owned by this job after hotkey release. A live chunk may already
    /// be running, or several chunks and a batch retry may wait behind other dictations.
    func watchActiveTime(_ budget: TimeInterval, onTimeout: @escaping () -> Void) {
        lock.withLock {
            guard !cancelled, timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: .main)
            source.setEventHandler { [weak self] in self?.checkDeadline() }
            timer = source
            self.onTimeout = onTimeout
            remaining = budget
            updateDeadline()
            source.activate()
        }
    }

    func enqueue(on queue: DispatchQueue, _ work: @escaping @Sendable () -> Void) {
        queue.async {
            self.beginWork()
            defer { self.endWork() }
            work()
        }
    }

    func beginWork() {
        lock.withLock {
            activeWork += 1
            if activeWork == 1 { updateDeadline() }
        }
    }

    func endWork() {
        lock.withLock {
            activeWork -= 1
            if activeWork == 0 { updateDeadline() }
        }
    }

    // All timer state is protected by lock. A callback already submitted before a pause
    // must recheck the actual budget before it can cancel the current native invocation.
    private func updateDeadline() {
        guard let timer else { return }
        let now = uptime()
        if let activeSince { remaining = max(0, remaining - (now - activeSince)) }
        activeSince = activeWork > 0 ? now : nil
        timer.schedule(deadline: activeWork > 0 || remaining <= 0 ? .now() + remaining : .distantFuture)
    }

    func checkDeadline() {
        let action = lock.withLock { () -> (() -> Void)? in
            guard timer != nil else { return nil }
            updateDeadline()
            guard remaining <= 0 else { return nil }
            let action = onTimeout
            stopTimer()
            return action
        }
        action?()
    }

    func stopWatching() { lock.withLock { stopTimer() } }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        activeSince = nil
        onTimeout = nil
    }

    func cancel() {
        lock.withLock {
            guard !cancelled else { return }
            cancelled = true
            stopTimer()
            interrupt?()
        }
    }

    func run<T>(prepare: () -> Void, interrupt: @escaping () -> Void, perform: () -> T?) -> T? {
        let ready = lock.withLock {
            guard !cancelled else { return false }
            prepare()
            self.interrupt = interrupt
            return true
        }
        guard ready else { return nil }
        let result = perform()
        return lock.withLock {
            self.interrupt = nil
            return cancelled ? nil : result
        }
    }
}
