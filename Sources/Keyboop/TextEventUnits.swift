import Foundation

enum TextEventUnits {
    static func range(before caret: Int, removing count: Int, in text: String) -> NSRange? {
        guard count >= 0, caret >= 0, caret <= text.utf16.count,
              let end = String.Index(text.utf16.index(text.utf16.startIndex, offsetBy: caret), within: text),
              let start = text.index(end, offsetBy: -count, limitedBy: text.startIndex) else { return nil }
        return NSRange(start..<end, in: text)
    }

    /// Prefer whole graphemes. An exceptionally long grapheme is split only between scalars.
    static func packets(_ text: String) -> [[UInt16]] {
        let limit = 12
        var packets: [[UInt16]] = []
        var current: [UInt16] = []
        for character in text {
            let value = String(character)
            if !current.isEmpty, current.count + value.utf16.count > limit {
                packets.append(current)
                current.removeAll(keepingCapacity: true)
            }
            for scalar in value.unicodeScalars {
                if current.count + scalar.utf16.count > limit {
                    packets.append(current)
                    current.removeAll(keepingCapacity: true)
                }
                current.append(contentsOf: scalar.utf16)
            }
        }
        if !current.isEmpty { packets.append(current) }
        return packets
    }
}
