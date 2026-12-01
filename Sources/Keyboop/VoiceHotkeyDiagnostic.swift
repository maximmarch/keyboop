import CoreGraphics

enum VoiceHotkeyDiagnostic {
    /// A nil verdict leaves the panel listening for the rest of the configured chord.
    static func match(mode: String, flags: CGEventFlags, isKeyDown: Bool,
                      expectedKeyPressed: Bool, pressedFlags: CGEventFlags) -> Bool? {
        var meaningful: CGEventFlags = [.maskCommand, .maskControl, .maskShift, .maskAlternate]
        if mode == "modkey" { meaningful.insert(.maskSecondaryFn) }
        let target = flags.intersection(meaningful)
        let pressed = pressedFlags.intersection(meaningful)
        if mode == "key" { return isKeyDown ? expectedKeyPressed && !target.isEmpty && pressed == target : nil }
        if isKeyDown { return false }
        guard !pressed.isEmpty else { return nil }
        if mode == "modkey" { return expectedKeyPressed && pressed == target }
        guard mode == "combo" else { return false }
        if pressed == target { return true }
        return pressed.isSubset(of: target) ? nil : false
    }
}
