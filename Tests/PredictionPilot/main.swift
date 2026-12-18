import AppKit

final class AppSettings {
    static let shared = AppSettings()
    var language = "ru"
}

let app = NSApplication.shared
let pilotID = "ru.keyboop.app.stage46"
if PersonalPredictionStore.appSupportFolderName(bundleID: pilotID, environment: ["KEYBOOP_DATA_DIR_NAME": "Keyboop"]) != "Keyboop-" + pilotID {
    print("Pilot must never write to the production history")
    exit(1)
}
let name = "KeyboopPilotTests-" + UUID().uuidString
let defaults = UserDefaults(suiteName: name)!
defer { defaults.removePersistentDomain(forName: name) }
for lang in ["ru", "en"] {
    AppSettings.shared.language = lang
    let controls = PredictionPilotControls(defaults: defaults, environment: [:])
    let selector = controls.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first!
    precondition(selector.numberOfItems == 4 && selector.isEnabled)
    for (i, id) in ["legacy", "weightedConfidence", "unifiedRanker", "hybrid-s2comp-s4next"].enumerated() {
        selector.selectItem(at: i)
        precondition(selector.sendAction(selector.action, to: selector.target))
        precondition(defaults.string(forKey: "keyboop.local.predictionPolicyMode") == id)
        let active = PredictionDecision.Policy.localCurrent(defaults: defaults, environment: [:])
        precondition((active == .legacy) == (i == 0))
    }
    let fixed = PredictionPilotControls(defaults: defaults, environment: ["KEYBOOP_PREDICTION_POLICY_MODE": "unified-ranker"])
    let locked = fixed.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first!
    precondition(!locked.isEnabled && locked.indexOfSelectedItem == 2)
    let hybrid = PredictionPilotControls(defaults: defaults, environment: ["KEYBOOP_PREDICTION_POLICY_MODE": "hybridS2CompS4Next"])
    let hybridButton = hybrid.arrangedSubviews.compactMap { $0 as? NSPopUpButton }.first!
    if hybridButton.isEnabled || hybridButton.indexOfSelectedItem != 3 { print("Wrong hybrid override"); exit(1) }
    controls.refresh(external: true)
    precondition(!selector.isEnabled && selector.indexOfSelectedItem == 0)
    controls.refresh(external: false)
    precondition(selector.isEnabled && selector.indexOfSelectedItem == 3)
    selector.selectItem(at: 0)
    precondition(selector.sendAction(selector.action, to: selector.target))
}
print("PASS pilot RU/EN AppKit mode selection, overrides and rollback")
