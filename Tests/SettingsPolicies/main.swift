import CoreGraphics
import Foundation

final class LoginSettings: LoginItemPreferences {
    var didLoginSeed = false
    var registrations = 0
    var launchAtLogin = false {
        didSet { if launchAtLogin { registrations += 1 } }
    }
}

func loginPolicy(_ path: String, _ id: String? = "ru.keyboop.app.dev") -> LoginItemPolicy {
    LoginItemPolicy(bundleURL: URL(fileURLWithPath: path), identifier: id)
}

let installed = loginPolicy("/Applications/Keyboop.app")
precondition(installed.canManage)
precondition(loginPolicy("/Applications/Keyboop.app", "ru.keyboop.app").canManage)
precondition(loginPolicy("/Applications/Keyboop Dev.app").canManage)
precondition(loginPolicy(NSHomeDirectory() + "/Applications/Keyboop.app").canManage)
let prefs = LoginSettings()
for policy in [
    loginPolicy("/private/tmp/keyboop-build.123/Keyboop.app"),
    loginPolicy("/tmp/Applications/Keyboop.app"),
    loginPolicy("/Applications/Build/Keyboop.app"),
    loginPolicy("/Applications/Keyboop.app", "ru.keyboop.app.stage46"),
    loginPolicy("/Applications/Keyboop.app", nil),
    loginPolicy("/Applications/Keyboop 0.6.3.app")
] {
    precondition(!policy.canManage)
    policy.seedIfNeeded(prefs)
    precondition(!prefs.didLoginSeed && prefs.registrations == 0)
}
installed.seedIfNeeded(prefs)
precondition(prefs.didLoginSeed && prefs.registrations == 1)
prefs.launchAtLogin = false
installed.seedIfNeeded(prefs)
precondition(!prefs.launchAtLogin && prefs.registrations == 1)
let existing = LoginSettings()
existing.launchAtLogin = true
installed.seedIfNeeded(existing)
precondition(existing.didLoginSeed && existing.registrations == 1)
print("PASS login item restricted to installations, seeded once and respects opt-out")

func test(_ mode: String, _ key: Int, _ flags: CGEventFlags, _ isDown: Bool,
          _ pressed: Int, _ held: CGEventFlags, _ expected: Bool?) {
    precondition(VoiceHotkeyDiagnostic.match(mode: mode, flags: flags, isKeyDown: isDown,
                                             expectedKeyPressed: pressed == key, pressedFlags: held) == expected)
}

test("key", 50, .maskAlternate, false, 58, .maskAlternate, nil)
test("key", 50, .maskAlternate, true, 50, .maskAlternate, true)
test("key", 50, .maskAlternate, true, 50, [], false)
test("key", 50, [], true, 50, [], false)
test("key", 50, .maskAlternate, true, 4, .maskAlternate, false)
let combo: CGEventFlags = [.maskControl, .maskAlternate]
test("combo", -1, combo, false, 59, .maskControl, nil)
test("combo", -1, combo, false, 58, combo, true)
test("combo", -1, combo, false, 55, .maskCommand, false)
test("combo", -1, combo, false, 58, [], nil)
test("modkey", 61, .maskAlternate, false, 61, .maskAlternate, true)
test("modkey", 61, .maskAlternate, false, 58, .maskAlternate, false)
test("modkey", 63, .maskSecondaryFn, false, 63, .maskSecondaryFn, true)
print("PASS hotkey diagnostic distinguishes modifiers in progress, completed chords, and sides")

var selection = ModelDownloadSelection()
let settingsDownload = selection.begin()
precondition(selection.allows(settingsDownload))
// Switching to B and back to A must not let the original retry select its target.
selection.didSelectModel()
selection.didSelectModel()
precondition(!selection.allows(settingsDownload))
// A reopened window can start a new request. Closing the old window cannot revoke it.
let welcomeDownload = selection.begin()
selection.dismiss(settingsDownload)
precondition(selection.allows(welcomeDownload) && !selection.allows(settingsDownload))
selection.dismiss(welcomeDownload)
precondition(!selection.allows(welcomeDownload))
let reopenedDownload = selection.begin()
precondition(selection.allows(reopenedDownload) && !selection.allows(welcomeDownload))
print("PASS model download completion respects newer choices, retry, window closure and reopening")
