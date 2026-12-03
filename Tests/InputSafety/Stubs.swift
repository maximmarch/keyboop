import Foundation

// Isolated settings and services used by the production input paths.
final class AppSettings {
    static let shared = AppSettings()
    var instantSwitchEnabled = false, capsRemapApplied = false, voiceEnabled = true
    var instantSwitchMode = "modkey", hotkeyMode = "key", voiceHoldMode = "hold", voiceHotkeyMode = "key"
    var instantSwitchKeyCode = 57, hotkeyKeyCode = 12, voiceHotkeyKeyCode = 15, voicePostProcessHotkeyKeyCode = 24
    var voiceHotkeyModifiers: UInt64 = 0, voicePostProcessHotkeyModifiers: UInt64 = 0
}
extension Notification.Name { static let capsRemapStatusChanged = Self("test-caps") }
func kbLog(_ text: String) {}
enum SpotlightWatch {
    static let isOpen = false
    static func ownsSelection(in pid: pid_t) -> Bool { false }
}
enum AXScreenCheck { static func hasSelection() -> Bool? { false } }
enum OverlayFocusWatch { static let focusIsElsewhere = false }
enum RivalTapWatch { static let present = false }
enum DynamicKeymap {
    static var remoteKeys: [Character: (keyCode: Int, shift: Bool)] = [:]
    static func physicalKeys(for text: String) -> [(keyCode: Int, shift: Bool)] { text.compactMap { remoteKeys[$0] } }
}
