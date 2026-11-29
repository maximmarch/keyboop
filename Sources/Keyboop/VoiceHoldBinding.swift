/// The release belongs to the binding in effect when hold-to-talk started.
struct VoiceHoldBinding: Equatable {
    let ai: Bool
    let enabled: Bool
    let holdMode: String
    let hotkeyMode: String
    let keyCode: Int
    let modifiers: UInt64

    static func shouldEnd(_ held: VoiceHoldBinding?, tapAvailable: Bool) -> Bool {
        guard let held else { return false }
        return !tapAvailable || held != current(ai: held.ai)
    }

    static func current(ai: Bool) -> VoiceHoldBinding {
        let s = AppSettings.shared
        return VoiceHoldBinding(ai: ai, enabled: s.voiceEnabled, holdMode: s.voiceHoldMode,
                                hotkeyMode: ai ? "key" : s.voiceHotkeyMode,
                                keyCode: ai ? s.voicePostProcessHotkeyKeyCode : s.voiceHotkeyKeyCode,
                                modifiers: ai ? s.voicePostProcessHotkeyModifiers : s.voiceHotkeyModifiers)
    }
}
