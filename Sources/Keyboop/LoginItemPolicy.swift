import Foundation

protocol LoginItemPreferences: AnyObject {
    var didLoginSeed: Bool { get set }
    var launchAtLogin: Bool { get set }
}

struct LoginItemPolicy {
    static let current = LoginItemPolicy(bundleURL: Bundle.main.bundleURL,
                                         identifier: Bundle.main.bundleIdentifier)
    let canManage: Bool

    init(bundleURL: URL, identifier: String?) {
        // A build in /tmp or the checkout can share the installed app's defaults and ID.
        let name = bundleURL.lastPathComponent
        let supported = (identifier == "ru.keyboop.app" && name == "Keyboop.app")
            || (identifier == "ru.keyboop.app.dev" && (name == "Keyboop.app" || name == "Keyboop Dev.app"))
        let directory = bundleURL.deletingLastPathComponent().path
        let installed = directory == "/Applications" || directory == NSHomeDirectory() + "/Applications"
        canManage = supported && installed && bundleURL.isFileURL
            && bundleURL.resolvingSymlinksInPath().path == bundleURL.path
    }

    func seedIfNeeded(_ settings: LoginItemPreferences) {
        guard canManage, !settings.didLoginSeed else { return }
        settings.didLoginSeed = true
        if !settings.launchAtLogin { settings.launchAtLogin = true }
    }
}
