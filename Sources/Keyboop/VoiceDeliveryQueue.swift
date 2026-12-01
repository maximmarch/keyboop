import Foundation

/// Main-thread FIFO. Recognition and AI may finish out of order. Keep the next field
/// write parked until the earlier write has either completed or been abandoned.
final class VoiceDeliveryQueue {
    typealias Operation = (@escaping () -> Void) -> Void
    private var order: [Int] = []
    private var prepared: [Int: Operation] = [:]
    private var active: Int?

    func register(_ id: Int) { order.append(id) }

    func submit(_ id: Int, _ operation: @escaping Operation) {
        guard order.contains(id), active != id else { return }
        prepared[id] = operation
        advance()
    }

    func discard(_ id: Int) {
        guard active != id else { return }
        order.removeAll { $0 == id }
        prepared.removeValue(forKey: id)
        advance()
    }

    private func advance() {
        guard active == nil, let id = order.first, let operation = prepared.removeValue(forKey: id) else { return }
        active = id
        operation { [weak self] in
            guard let self, self.active == id else { return }
            self.active = nil
            self.order.removeFirst()
            self.advance()
        }
    }
}
