import Foundation

enum VoiceRecognitionLanguage {
    static let russianEnglish = "ru-en"

    /// GigaAM's explicit language pair and ordinary locale identifiers both contain a dash.
    static func effectiveCode(_ hint: String?) -> String? {
        guard let code = hint?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !code.isEmpty, code != "auto" else { return nil }
        if code == russianEnglish { return code }
        return String(code.prefix { $0 != "-" && $0 != "_" })
    }
}
