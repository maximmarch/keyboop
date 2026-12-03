import Darwin
import Foundation

/// The app delegate and both cooperative signals run cleanup on the main queue.
final class ApplicationTermination {
    private var sources: [DispatchSourceSignal] = []
    private var cleanup: (() -> Void)?

    init(cleanup: @escaping () -> Void) { self.cleanup = cleanup }

    func installSignalHandlers() {
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { [weak self] in
                self?.finish()
                exit(0)
            }
            sources.append(source)
            source.resume()
        }
    }

    func finish() {
        let action = cleanup
        cleanup = nil
        action?()
    }
}
