import Foundation

/// Clip IDs are immutable. Older archives contain only an attachment ID and waveform.
final class VoiceClipDurations {
    private let cache = NSCache<NSString, NSNumber>()
    private let queue = DispatchQueue(label: "ru.keyboop.clip-durations", qos: .utility)
    private let read: (String) -> TimeInterval?

    init(read: @escaping (String) -> TimeInterval?) {
        self.read = read
        cache.countLimit = 3_200
    }

    /// Called from the UI. All completions also run on the main thread.
    func resolve(id: String, known: TimeInterval?, completion: @escaping (TimeInterval) -> Void) {
        if let known, valid(known) {
            completion(known)
            return
        }
        let key = id as NSString
        if let cached = cache.object(forKey: key) {
            completion(cached.doubleValue)
            return
        }
        queue.async { [self] in
            // A search can rebuild a card while its first lookup is still in progress.
            let value = cache.object(forKey: id as NSString)?.doubleValue ?? autoreleasepool { read(id) }
            guard let value, valid(value) else { return }
            cache.setObject(NSNumber(value: value), forKey: id as NSString)
            DispatchQueue.main.async { completion(value) }
        }
    }

    private func valid(_ value: TimeInterval) -> Bool {
        value.isFinite && value >= 0 && value < Double(Int.max)
    }
}
