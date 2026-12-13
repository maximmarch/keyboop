import Foundation

enum PredictionLength {
    case disabled, word, phrase

    init(bundleID: String, adaptive: Bool) {
        guard adaptive else { self = .phrase; return }
        switch bundleID.lowercased() {
        case "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.warp-stable",
             "com.github.wez.wezterm", "net.kovidgoyal.kitty", "io.alacritty", "org.alacritty", "co.zeit.hyper",
             "org.tabby", "com.apple.console":
            self = .disabled
        case "ru.keepcoder.telegram", "com.tdesktop.telegram", "org.telegram.desktop",
             "com.apple.ichat", "com.apple.mobilesms", "com.tinyspeck.slackmacgap", "com.hnc.discord",
             "net.whatsapp.whatsapp", "org.whispersystems.signal-desktop", "com.viber.osx",
             "com.vk.vkmessenger", "us.zoom.xos", "com.microsoft.teams2", "com.openai.chat":
            self = .word
        default: self = .phrase
        }
    }

    func limit(_ suffix: String) -> String? {
        switch self {
        case .disabled: return nil
        case .word: return PredictionPhrase.firstChunk(suffix)
        case .phrase: return suffix
        }
    }
}

/// Confined to the suggestion worker. No bundle ID or example is ever
/// serialized, merged with another app or included in the shared history.
struct PredictionStyle {
    private var session: UInt64?
    private var histories: [String: PersonalPredictionHistory] = [:]
    private var recent: [String] = []

    mutating func record(_ observation: PersonalPredictionObservation, in app: String, session: UInt64) {
        guard !app.isEmpty else { return }
        if self.session != session {
            reset()
            self.session = session
        }
        recent.removeAll { $0 == app }
        recent.append(app)
        if recent.count > 8 { histories.removeValue(forKey: recent.removeFirst()) }
        histories[app, default: PersonalPredictionHistory()].record(observation)
    }

    func snapshot(in app: String, session: UInt64?) -> PersonalPredictionHistory? {
        guard let session, session == self.session else { return nil }
        return histories[app]
    }

    mutating func reset() { self = PredictionStyle() }
}
