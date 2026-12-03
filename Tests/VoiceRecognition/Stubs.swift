enum AppSettings {
    static let shared = Settings()
    struct Settings {
        let voiceMicUID = ""
        let voiceMicGain = false
        let voiceMicGainLevel = 90
        let voiceWarmSeconds = 0
        let voiceWarmWindow = false
    }
}

enum L10n { static func t(_ key: String) -> String { key } }
func kbLog(_ text: String) {}
