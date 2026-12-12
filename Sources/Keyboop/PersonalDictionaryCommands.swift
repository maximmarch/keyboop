import AppKit
import Carbon

final class PersonalDictionaryCommands: NSObject, NSWindowDelegate {
    static let shared = PersonalDictionaryCommands()
    private var manager: PersonalDictionaryWindow?
    private var correction: DictionaryEditor?

    func show() {
        if let correction { correction.makeKeyAndOrderFront(nil); return }
        if manager == nil {
            let window = PersonalDictionaryWindow(store: .shared, ru: L10n.current == .ru, loadSource: Self.source)
            window.delegate = self
            manager = window
        }
        NSApp.activate(ignoringOtherApps: true)
        manager?.makeKeyAndOrderFront(nil)
    }

    private static func source(_ source: PersonalDictionaryWindow.Source) -> [PersonalTerm] {
        switch source {
        case .personal: return PersonalDictionary.shared.entries
        case .voice:
            return VoiceDictionary.shared.pairs().map { PersonalTerm(heard: $0.0, spelling: $0.1) }
        case .glossary:
            return AppSettings.shared.predictionGlossary.split(whereSeparator: \.isNewline)
                .map { PersonalTerm(spelling: String($0)) }
        case .exceptions:
            return ExceptionStore.shared.ignored.union(ExceptionStore.shared.learned).sorted()
                .map { PersonalTerm(spelling: $0, dictation: false, suggestions: false) }
        case .learned:
            return (PersonalPredictionStore.shared.localSnapshot()?.learnedWords ?? [])
                .map { PersonalTerm(spelling: $0, dictation: false) }
        }
    }

    private static func scope(_ app: NSRunningApplication) -> WebsiteContextProvider.LearningScope? {
        guard !Pause.active, !IsSecureEventInputEnabled(), !app.isTerminated,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier,
              let bid = app.bundleIdentifier else { return nil }
        let context = RuleResolver.resolveCurrent(bundleID: bid)
        guard !context.appHardExcluded, context.effectiveExceptionMode != "off" else { return nil }
        return WebsiteContextProvider.shared.learningScope(in: bid)
    }

    func correct(in app: NSRunningApplication?) {
        if let correction { correction.makeKeyAndOrderFront(nil); return }
        guard manager?.attachedSheet == nil, let app, let scope = Self.scope(app),
              let target = SelectionText.correctionTarget(in: app.processIdentifier),
              let change = PersonalCorrection(target.text), Self.scope(app) == scope else {
            VoiceIndicator.shared.showToast(L10n.t("dictionary.unavailable"))
            return
        }
        let term = PersonalTerm(heard: change.heard, spelling: "", project: PersonalDictionary.shared.activeProject)
        let panel = DictionaryEditor(store: .shared, term: term, selection: true, ru: L10n.current == .ru) { [weak self] saved in
            self?.manager?.reload()
            // Yield focus back from the nonactivating panel. Never switch apps or
            // send simulated input if the owner, field, selection or site changed.
            DispatchQueue.main.async {
                let permitted = { Self.scope(app) == scope }
                let replaced = change.apply(saved.spelling, permitted: permitted) {
                    target.replace(with: $0, permitted: permitted)
                }
                VoiceIndicator.shared.showToast(L10n.t(replaced ? "dictionary.saved" : "dictionary.savedOnly"))
            }
        }
        correction = panel
        panel.delegate = self
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === manager { manager = nil }
        if notification.object as? NSWindow === correction { correction = nil }
    }
}
