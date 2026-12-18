import Foundation

final class WordCompletionRequest {
    enum WriteResult { case skipped, confirmed, unconfirmed }

    /// WebContent can own the editor even though the browser owns the active window.
    static func acceptsFocus(owner: pid_t, foreground: pid_t, isBrowser: @autoclosure () -> Bool,
                             browserConfirms: () -> Bool) -> Bool {
        owner == foreground || (isBrowser() && browserConfirms())
    }

    private static let idLock = NSLock()
    private static var nextID: UInt64 = 1

    /// Ephemeral in-memory correlation ID linking request -> show -> switch -> accept -> undo.
    /// Never persisted to disk or written to logs.
    let correlationID: UInt64
    let createdUptime: TimeInterval

    private let lock = NSLock()
    private var cancelled = false
    private var inference: URLSessionDataTask?
    private var typed = ""
    private var computeStarted: TimeInterval?

    init() {
        correlationID = Self.idLock.withLock {
            let id = Self.nextID
            Self.nextID &+= 1
            return id
        }
        createdUptime = ProcessInfo.processInfo.systemUptime
    }

    var isCancelled: Bool { lock.withLock { cancelled } }
    var hasInference: Bool { lock.withLock { inference != nil } }
    var typedAhead: String { lock.withLock { typed } }
    var computeStartUptime: TimeInterval? { lock.withLock { computeStarted } }

    /// Retry a failed AX snapshot once on the worker. A missing focus, a
    /// selection or secure input returns nil without a snapshot diagnostic.
    func readForWatch<T>(_ read: ((String) -> Void) -> T?) -> T? {
        guard !isCancelled else { return nil }
        var transient = false
        let value = read { transient = $0 == "prediction.caret" || $0 == "prediction.field" }
        guard value == nil, transient, !isCancelled else { return value }
        return read { _ in }
    }

    func markComputeStarted(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            if computeStarted == nil { computeStarted = uptime }
        }
    }

    /// A space changes the task, even if the previous lookup is still debouncing.
    func appendWithinWord(_ text: String) -> Bool {
        text != " " && appendTyped(text)
    }

    /// Additional physical input during this lookup. Bound stale work during long bursts.
    func appendTyped(_ text: String) -> Bool {
        lock.withLock {
            guard !cancelled, text.count == 1, text == " " || text.first?.isLetter == true,
                  typed.utf16.count + text.utf16.count <= 16 else { return false }
            typed += text
            return true
        }
    }
    func cancel() {
        let task = lock.withLock {
            cancelled = true
            let task = inference
            inference = nil
            return task
        }
        task?.cancel()
    }

    func startInference(_ task: URLSessionDataTask) {
        lock.withLock {
            guard !cancelled else { task.cancel(); return }
            inference = task
            task.resume()
        }
    }

    func insert<T>(readTarget: () -> T?, write: (T) -> Bool, verify: () -> Bool) -> WriteResult {
        guard !isCancelled, let target = readTarget(), !isCancelled else { return .skipped }
        // AX timeouts can occur after an edit was applied. Attempt the write at most once.
        guard write(target), !isCancelled, verify(), !isCancelled else { return .unconfirmed }
        return .confirmed
    }
}
