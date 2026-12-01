import Foundation

/// The most recent request allowed to select a speech model after its download.
/// The UI reads and updates this on the main thread.
struct ModelDownloadSelection {
    private var pending: UUID?

    mutating func begin() -> UUID {
        let request = UUID()
        pending = request
        return request
    }

    func allows(_ request: UUID) -> Bool { pending == request }

    mutating func dismiss(_ request: UUID?) {
        if pending == request { pending = nil }
    }

    mutating func didSelectModel() { pending = nil }
}
