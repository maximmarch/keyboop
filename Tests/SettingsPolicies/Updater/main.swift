import AppKit
import Sparkle

if CommandLine.arguments.contains("--check-feed") {
    print(UpdaterController.hasFeed ? "enabled" : "disabled")
    exit(0)
}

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
final class PredictionRuntime {
    static let shared = PredictionRuntime()
    static let dictation = PredictionRuntime()
    var isDownloading = false
    var isImporting = false
}
final class SageRuntime {
    static let shared = SageRuntime()
    enum State { case ready, downloading(Double) }
    var state = State.ready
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
    private(set) var invitations = [String]()
    func show(title: String, body: String, actions: [BannerAction]) { invitations.append(body) }
}
func kbLog(_ message: String) {}
enum L10n { static func t(_ key: String) -> String { key == "upd.betaExistsBody" ? "%@" : key } }
extension Notification.Name { static let updaterStatusChanged = Self("test") }

let suite = "Keyboop.UpdaterTests." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
var clock = Date()
var scheduled = [(deadline: Date, work: DispatchWorkItem)]()
let updater = UpdaterController(defaults: defaults, now: { clock }) { delay, work in
    scheduled.append((clock.addingTimeInterval(delay), work))
}
func advance(_ seconds: TimeInterval) {
    clock.addTimeInterval(seconds)
    let due = scheduled.filter { $0.deadline <= clock }
    scheduled.removeAll { $0.deadline <= clock }
    for item in due where !item.work.isCancelled { item.work.perform() }
}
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
func expectDeferral(_ reason: String) {
    let onIdle = IdleMonitor.shared.fire
    IdleMonitor.shared.fire = nil
    onIdle?()
    precondition(installs == 0 && IdleMonitor.shared.fire != nil, reason)
}
ModelDownloader.shared.downloadingName = "asr"
expectDeferral("ASR download")
ModelDownloader.shared.downloadingName = nil
for runtime in [PredictionRuntime.shared, PredictionRuntime.dictation] {
    runtime.isDownloading = true
    expectDeferral("GGUF download")
    runtime.isDownloading = false
    runtime.isImporting = true
    expectDeferral("GGUF import")
    runtime.isImporting = false
}
SageRuntime.shared.state = .downloading(1)
expectDeferral("SAGE transfer still owns the files")
SageRuntime.shared.state = .ready
IdleMonitor.shared.fire?()
precondition(installs == 1 && IdleMonitor.shared.fire == nil)
updater.updateIsPrepared(version: "two", install: { installs += 1 })
AppSettings.shared.silentAutoUpdate = false
updater.cancelSilentWait()
precondition(IdleMonitor.shared.fire == nil && banners == ["two"] && installs == 1)
updater.installPendingNow()
precondition(installs == 2)
print("PASS active work defers silent restart; switching to manual surfaces the staged update")

// Leave a prepared update unattended through both the silent fallback and the old banner timeout.
AppSettings.shared.silentAutoUpdate = true
updater.updateIsPrepared(version: "three", install: { installs += 1 })
advance(3601)
precondition(banners.last == "three" && installs == 2)
advance(601)
updater.checkNow()
precondition(banners.suffix(2) == ["three", "three"])
updater.installPendingNow()
precondition(installs == 3)
advance(7200)
precondition(installs == 3)
print("PASS a prepared update can be reopened and installed after both timeouts")

// Create a Sparkle updater for delegate arguments. Starting it would contact a live feed.
let sparkle = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil).updater
let timedOut = URLError(.timedOut)
func noUpdate(_ reason: SPUNoUpdateFoundReason, latest: SUAppcastItem? = nil, manual: Bool = true) -> NSError {
    var info: [String: Any] = [SPUNoUpdateFoundReasonKey: Int(reason.rawValue), SPUNoUpdateFoundUserInitiatedKey: manual]
    info[SPULatestAppcastItemFoundKey] = latest
    return NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue), userInfo: info)
}
func release(_ build: String, label: String, channel: String? = nil) -> SUAppcastItem {
    var fields: [String: Any] = [
        "sparkle:version": build,
        "sparkle:shortVersionString": label,
        "enclosure": ["url": "https://example.invalid/keyboop.zip"]
    ]
    fields["sparkle:channel"] = channel
    return SUAppcastItem(dictionary: fields)!
}

let successAt = clock
updater.updaterDidNotFindUpdate(sparkle, error: noUpdate(.onLatestVersion))
updater.updater(sparkle, didAbortWithError: noUpdate(.onLatestVersion))
precondition(updater.lastSuccessfulCheck == successAt && updater.lastCheckError == nil)
for day in 1...8 {
    advance(86400)
    updater.updater(sparkle, didAbortWithError: timedOut)
    precondition(updater.checksAreStale(automatic: true) == (day >= 7))
}
let reopened = UpdaterController(defaults: defaults, now: { clock })
precondition(reopened.lastSuccessfulCheck == successAt && reopened.lastCheckError != nil)
precondition(reopened.checksAreStale(automatic: true) && !reopened.checksAreStale(automatic: false))
let stable = release("101", label: "1.1")
updater.updater(sparkle, didFindValidUpdate: stable)
precondition(updater.lastSuccessfulCheck == clock && updater.lastCheckError == nil && !updater.checksAreStale(automatic: true))

defaults.removePersistentDomain(forName: suite)
updater.updater(sparkle, didAbortWithError: timedOut)
precondition(!updater.checksAreStale(automatic: true))
advance(86400 * 8)
updater.updater(sparkle, didAbortWithError: timedOut)
precondition(updater.checksAreStale(automatic: true))
updater.updaterDidNotFindUpdate(sparkle, error: noUpdate(.onLatestVersion))
precondition(!updater.checksAreStale(automatic: true) && updater.lastCheckError == nil)
print("PASS successful checks and prolonged failures are tracked across launches")

let beta = release("102", label: "1.2-beta", channel: "beta")
let earlierBeta = release("100", label: "1.2-early", channel: "beta")
func checkBanner(items: [SUAppcastItem], reason: SPUNoUpdateFoundReason, latest: SUAppcastItem?, signed: Bool = true, manual: Bool = true) -> [String] {
    let start = AppBanner.shared.invitations.count
    updater.rememberBeta(in: items, signed: signed, currentVersion: "100")
    updater.updaterDidNotFindUpdate(sparkle, error: noUpdate(reason, latest: latest, manual: manual))
    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    return Array(AppBanner.shared.invitations.dropFirst(start))
}
precondition(checkBanner(items: [stable], reason: .systemIsTooOld, latest: stable).isEmpty)
precondition(checkBanner(items: [stable, beta], reason: .hardwareDoesNotSupportARM64, latest: stable).isEmpty)
precondition(checkBanner(items: [stable], reason: .onLatestVersion, latest: stable).isEmpty)
precondition(checkBanner(items: [beta], reason: .onLatestVersion, latest: nil, signed: false).isEmpty)
precondition(checkBanner(items: [earlierBeta], reason: .onLatestVersion, latest: nil).isEmpty)
precondition(checkBanner(items: [beta], reason: .onLatestVersion, latest: nil, manual: false).isEmpty)
precondition(checkBanner(items: [beta, earlierBeta], reason: .onLatestVersion, latest: nil) == ["1.2-beta"])
AppSettings.shared.betaChannel = true
precondition(checkBanner(items: [beta], reason: .onLatestVersion, latest: nil).isEmpty)
print("PASS only a newer compatible beta from the verified feed produces a beta invitation")
