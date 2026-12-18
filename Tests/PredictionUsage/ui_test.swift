import AppKit

final class AppSettings {
    static let shared = AppSettings()
    var language = "en"
}

final class WrappingLabel: NSTextField {
    init(string: String) {
        super.init(frame: .zero)
        isEditable = false; isSelectable = false; isBordered = false; isBezeled = false
        drawsBackground = false
        alignment = .left
        usesSingleLineMode = false
        cell?.usesSingleLineMode = false
        cell?.wraps = true
        cell?.isScrollable = false
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = 0
        stringValue = string
    }
    required init?(coder: NSCoder) { fatalError("no xib") }
}

extension NSStackView {
    func addFullWidthRow(_ row: NSView) {
        addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

@main
struct PredictionUsageUITest {
    static func allVisibleStrings(in view: NSView) -> [String] {
        guard !view.isHidden else { return [] }
        var out: [String] = []
        if let field = view as? NSTextField, !field.stringValue.isEmpty {
            out.append(field.stringValue)
        }
        for sub in view.subviews {
            out.append(contentsOf: allVisibleStrings(in: sub))
        }
        return out
    }

    static func waitUntil(_ condition: () -> Bool) {
        let limit = Date().addingTimeInterval(5)
        while !condition() && Date() < limit {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        precondition(condition(), "Timed out waiting for PredictionUsageView render")
    }

    static func main() throws {
        // 1. Verify PredictionDecision multi-source attribution with fixed precedence & zero double-counting
        do {
            let words = WordCompletionIndex(words: ["предложение", "предложения", "presentation"],
                                            frequencies: ["предложение": 50, "предложения": 40, "presentation": 100])
            let next = NextWordIndex(one: ["качественные": "предложения", "обратную": "связь"], two: [:])
            let choice = PredictionDecision.resolve(before: "качественные предлож", after: "", startsAtFieldStart: true,
                                                    trigger: .completion(useContext: true), index: words, next: next)
            precondition(choice == .dictionary(prefix: "предлож", suffix: "ения"))
            let attr = PredictionDecision.attribute(choice, trigger: .completion(useContext: true),
                                                    before: "качественные предлож", after: "",
                                                    startsAtFieldStart: true, index: words, next: next)!
            precondition(attr.primary == .frequencyDict && attr.hasMultiSourceAgreement
                         && attr.agreeing == [.frequencyDict, .nextWordPhrases])

            let glossary = PredictionReferenceIndex(glossary: "presentation")
            let termChoice = PredictionDecision.resolve(before: "pres", after: "", startsAtFieldStart: true,
                                                        trigger: .completion(useContext: false), index: words, next: nil,
                                                        references: glossary)
            precondition(termChoice == .reference(prefix: "pres", suffix: "entation", source: .glossary))
            let termAttr = PredictionDecision.attribute(termChoice, trigger: .completion(useContext: false),
                                                        before: "pres", after: "", startsAtFieldStart: true,
                                                        index: words, next: nil, references: glossary)!
            precondition(termAttr.primary == .glossary && termAttr.hasMultiSourceAgreement
                         && termAttr.agreeing == [.glossary, .frequencyDict])
            print("PASS: PredictionDecision multi-source attribution and precedence")
        }

        // 2. Verify PredictionUsageView across RU/EN, Light/Dark, legacy, available, incomplete, corrupted
        _ = NSApplication.shared

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 2a. Legacy period (v1 only, no telemetry file) in RU + Dark mode, and EN + Light mode
        let legacyBuild = PredictionUsage.Build(id: "legacy-ui", version: "0.6.1")
        let legacyStore = PredictionUsageStore(directory: dir, build: legacyBuild)
        legacyStore.record(.shown(latencyMS: 80), language: .ru)
        legacyStore.record(.accepted(saved: 5), language: .ru)

        for (lang, appearanceName) in [("ru", NSAppearance.Name.darkAqua), ("en", NSAppearance.Name.aqua)] {
            AppSettings.shared.language = lang
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearanceName)
            let view = PredictionUsageView(store: legacyStore)
            window.contentView = view
            view.reloadNow()
            let expectedUnavailable = L10n.t("usage.breakdown.unavailable")
            waitUntil { allVisibleStrings(in: view).contains(expectedUnavailable) }
            let visible = allVisibleStrings(in: view)
            precondition(visible.contains(L10n.t("usage.shown")) && visible.contains(L10n.t("usage.p95")),
                         "Existing v1 summary must stay visible")
            precondition(visible.contains(expectedUnavailable), "Legacy period must display unavailable breakdown note (\(lang))")
            precondition(!visible.contains(L10n.t("usage.breakdown.byTask")), "Empty/legacy period must hide task breakdown table")
        }

        // 2b. Active period with telemetry breakdown (per-task + per-source with explicit sample sizes)
        let richDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: richDir) }
        let richBuild = PredictionUsage.Build(id: "rich-ui", version: "0.6.2")
        let richStore = PredictionUsageStore(directory: richDir, build: richBuild, environment: [
            "KEYBOOP_PREDICTION_EXPERIMENT_ID": "pilot-A"
        ])
        let richTracker = PredictionTelemetry.SessionTracker(store: richStore)

        let o1 = richTracker.beginOpportunity(task: .completion, trigger: .auto, language: .ru,
                                              profile: .baseline062, model: .none, keyUptime: 10.0)
        _ = richTracker.recordShow(correlationID: o1, language: .ru, task: .completion, trigger: .auto,
                                   attribution: PredictionTelemetry.Source.attribute([.frequencyDict])!,
                                   displayedSuffix: "ение", shownUptime: 10.075, v1Language: .ru)
        _ = richTracker.recordAcceptConfirmed(correlationID: o1, saved: 4, acceptedUptime: 10.2, v1Language: .ru)

        let o2 = richTracker.beginOpportunity(task: .nextWord, trigger: .auto, language: .ru,
                                              profile: .baseline062, model: .none, keyUptime: 20.0)
        _ = richTracker.recordShow(correlationID: o2, language: .ru, task: .nextWord, trigger: .auto,
                                   attribution: PredictionTelemetry.Source.attribute([.nextWordPhrases])!,
                                   displayedSuffix: "связь", shownUptime: 20.045, v1Language: .ru)

        for (lang, appearanceName) in [("ru", NSAppearance.Name.aqua), ("en", NSAppearance.Name.darkAqua)] {
            AppSettings.shared.language = lang
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: appearanceName)
            let view = PredictionUsageView(store: richStore)
            window.contentView = view
            view.reloadNow()
            let expectedTask = L10n.t("usage.task.completion")
            let expectedSource = L10n.t("usage.source.frequencyDict")
            waitUntil {
                let strings = allVisibleStrings(in: view)
                return strings.contains(expectedTask) && strings.contains(expectedSource)
            }
            let strings = allVisibleStrings(in: view)
            precondition(strings.contains(L10n.t("usage.task.nextWord")))
            precondition(strings.contains(where: { $0.contains("pilot-A") && $0.contains("legacy") }))
            precondition(strings.contains(L10n.t("usage.source.nextWordPhrases")))
            precondition(strings.contains("n=1"), "Explicit sample size must be visible")
            precondition(!strings.contains(L10n.t("usage.breakdown.unavailable")))
            precondition(!strings.contains(L10n.t("usage.breakdown.incomplete")))
        }

        // 2c. Incomplete breakdown after simulated crash between writes -> shows incomplete note + preserves recorded rows
        richStore.simulateCrashBeforeTelemetryWrite = true
        let o3 = richTracker.beginOpportunity(task: .completion, trigger: .auto, language: .en,
                                              profile: .baseline062, model: .none, keyUptime: 30.0)
        _ = richTracker.recordShow(correlationID: o3, language: .en, task: .completion, trigger: .auto,
                                   attribution: PredictionTelemetry.Source.attribute([.localModel])!,
                                   displayedSuffix: "world", shownUptime: 30.15, v1Language: .en)

        AppSettings.shared.language = "ru"
        do {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            let view = PredictionUsageView(store: richStore)
            window.contentView = view
            view.reloadNow()
            let expectedIncomplete = L10n.t("usage.breakdown.incomplete")
            waitUntil { allVisibleStrings(in: view).contains(expectedIncomplete) }
            let strings = allVisibleStrings(in: view)
            precondition(strings.contains(expectedIncomplete), "Incomplete note must show after crash discrepancy")
            precondition(strings.contains(L10n.t("usage.task.completion")), "Recorded rows stay visible without guessing")
        }

        // 2d. Corrupted telemetry file -> shows corrupted note, v1 summary intact
        try Data("not-json".utf8).write(to: richDir.appendingPathComponent(PredictionUsageStore.breakdownFilename))
        AppSettings.shared.language = "en"
        do {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .aqua)
            let view = PredictionUsageView(store: richStore)
            window.contentView = view
            view.reloadNow()
            let expectedCorrupt = L10n.t("usage.breakdown.corrupted")
            waitUntil { allVisibleStrings(in: view).contains(expectedCorrupt) }
            let strings = allVisibleStrings(in: view)
            precondition(strings.contains(expectedCorrupt))
            precondition(strings.contains(L10n.t("usage.shown")))
        }

        print("PASS: PredictionUsageView RU/EN localization, light/dark themes, legacy/available/incomplete/corrupted breakdowns")
    }
}
