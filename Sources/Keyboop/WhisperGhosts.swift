import Foundation

/// Known subtitle credits hallucinated by Whisper. Only remove a complete credit
/// at an edge. Ordinary speech, domains and formatting inside the transcript survive.
enum WhisperGhosts {
    private static let credit = #"(?:субтитры\s+(?:создал|создавал|сделал|делал|подготовил|by)\s+dimatorzok|редактор субтитров\s*[:–—-]?\s*[аa]\.\s*синецкая|subtitles?(?: and translation)? by\s+(?:dimatorzok|the amara\.org community))"#
    private static let leading = try! NSRegularExpression(
        pattern: #"\A\s*"# + credit + #"(?:[.!?…]+(?=\s|\z)|(?=\h*(?:\R|\z)))\s*"#,
        options: .caseInsensitive)
    private static let trailing = try! NSRegularExpression(
        pattern: #"(?:\A\s*|(?<=[.!?…])\s+|\R\s*)"# + credit + #"[.!?…]*\s*\z"#,
        options: .caseInsensitive)

    static func clean(_ text: String, modelID: String) -> String {
        guard modelID.hasPrefix("whisper-") || ["large-v3-turbo", "medium", "small", "base", "tiny"].contains(modelID) else {
            return text
        }
        var result = text
        var removed = 0
        for pattern in [leading, trailing] {
            while let match = pattern.firstMatch(in: result, range: NSRange(result.startIndex..., in: result)),
                  let range = Range(match.range, in: result) {
                result.removeSubrange(range)
                removed += 1
            }
        }
        if removed > 0 { kbLog("whisper: убрано фраз-призраков: \(removed)") }
        return result
    }
}
