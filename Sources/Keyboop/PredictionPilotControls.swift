import AppKit

/// Mounted only in the isolated pilot build. A launch override always wins.
final class PredictionPilotControls: NSStackView {
    private let defaults: UserDefaults
    private let environment: [String: String]
    private let selector = NSPopUpButton(frame: .zero, pullsDown: false)
    private let values = ["legacy", "weightedConfidence", "unifiedRanker", "hybrid-s2comp-s4next"]

    init(defaults: UserDefaults = .standard, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.defaults = defaults
        self.environment = environment
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 8
        let label = L10n.t("prediction.pilot.policy")
        addArrangedSubview(NSTextField(labelWithString: label))
        selector.setAccessibilityLabel(label)
        selector.addItems(withTitles: ["Legacy", "Stage 2", "Stage 4", "Hybrid (2 + 4)"])
        selector.target = self
        selector.action = #selector(selectPolicy)
        addArrangedSubview(selector)
        refresh(external: false)
    }

    required init?(coder: NSCoder) { fatalError("no xib") }

    func refresh(external: Bool) {
        let forced = environment["KEYBOOP_PREDICTION_POLICY_MODE"]
        let policy = PredictionDecision.Policy.localCurrent(defaults: defaults, environment: environment)
        let index: Int
        switch policy.mode {
        case .legacy: index = 0
        case .weightedConfidence: index = 1
        case .unifiedRanker: index = policy.hybridS2CompS4Next ? 3 : 2
        }
        selector.selectItem(at: external ? 0 : index)
        selector.isEnabled = !external && forced == nil
        selector.toolTip = L10n.t(external ? "prediction.pilot.external" :
                                  (forced == nil ? "prediction.pilot.detail" : "prediction.pilot.locked"))
    }

    @objc private func selectPolicy() {
        let i = selector.indexOfSelectedItem
        guard selector.isEnabled, values.indices.contains(i) else { return }
        defaults.set(values[i], forKey: PredictionDecision.Policy.localModeDefaultsKey)
    }
}
