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

/// Each dictation, preview and import owns its cancellation. Only the active native
/// invocation registers an interrupt, and unregisters it before the queue can reuse the bridge.
final class VoiceRecognitionJob: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var interrupt: (() -> Void)?

    var isCancelled: Bool { lock.withLock { cancelled } }

    func cancel() {
        lock.withLock {
            guard !cancelled else { return }
            cancelled = true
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
