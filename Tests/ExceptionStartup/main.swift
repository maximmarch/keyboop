import Foundation

let defaults = UserDefaults.standard
defer {
    let domain = ProcessInfo.processInfo.processName
    if domain.hasPrefix("keyboop-exception-startup.") {
        defaults.removePersistentDomain(forName: domain)
    }
}
precondition(defaults.object(forKey: "didSeedExcExamples") == nil)
var constructing = true
var observed = false
let token = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                    object: defaults, queue: .main) { _ in
    if constructing {
        print("FAIL first access published defaults before ExceptionStore.shared was available")
        exit(1)
    }
    _ = ExceptionStore.shared.appMode("com.apple.Spotlight")
    observed = true
}
let store = ExceptionStore.shared
constructing = false
store.applyInitialDefaults()
precondition(observed && store.ignored.isSuperset(of: ["вк", "тг", "vk"]))
store.removeIgnored("вк")
observed = false
store.applyInitialDefaults()
precondition(!observed && !store.ignored.contains("вк"))
NotificationCenter.default.removeObserver(token)
print("PASS first-launch defaults allow reentrant reads and preserve removed exceptions")
