import AppKit

// Only the external state of the updater is replaced; the staging, timers and
// user/idle transitions come from the same UpdaterController as the app.
final class AppSettings {
    static let shared = AppSettings()
    var silentAutoUpdate = true
    var betaChannel = false
}
final class CallRecorder {
    static let shared = CallRecorder()
    var isBusy = false
}
final class AudioImporter {
    static let shared = AudioImporter()
    var isRunning = false
}
final class VoiceController {
    static let shared = VoiceController()
    var hasPendingDictationWork = false
}
final class ModelDownloader {
    static let shared = ModelDownloader()
    var downloadingName: String?
}
enum HotkeyRecording { static var active = false }
final class IdleMonitor {
    static let shared = IdleMonitor()
    var fire: (() -> Void)?
    func stop() { fire = nil }
    func waitForIdle(threshold: TimeInterval, onIdle: @escaping () -> Void) { fire = onIdle }
}
struct BannerAction { let title: String; let coral: Bool; let handler: () -> Void }
final class AppBanner {
    static let shared = AppBanner()
    func show(title: String, body: String, actions: [BannerAction]) {}
}
func kbLog(_ message: String) {}
enum L10n { static func t(_ key: String) -> String { key } }
extension Notification.Name { static let updaterStatusChanged = Self("test") }

let updater = UpdaterController()
var installs = 0
var banners = [String]()
updater.onUpdateReady = { banners.append($0) }
updater.updateIsPrepared(version: "one", install: { installs += 1 })
CallRecorder.shared.isBusy = true
IdleMonitor.shared.fire?()
precondition(installs == 0 && IdleMonitor.shared.fire != nil)
CallRecorder.shared.isBusy = false
VoiceController.shared.hasPendingDictationWork = true
IdleMonitor.shared.fire?()
precondition(installs == 0)
VoiceController.shared.hasPendingDictationWork = false
AudioImporter.shared.isRunning = true
IdleMonitor.shared.fire?()
precondition(installs == 0)
AudioImporter.shared.isRunning = false
IdleMonitor.shared.fire?()
precondition(installs == 1 && IdleMonitor.shared.fire == nil)
updater.updateIsPrepared(version: "two", install: { installs += 1 })
AppSettings.shared.silentAutoUpdate = false
updater.cancelSilentWait()
precondition(IdleMonitor.shared.fire == nil && banners == ["two"] && installs == 1)
updater.installPendingNow()
precondition(installs == 2)
print("PASS active work defers silent restart; switching to manual surfaces the staged update")
