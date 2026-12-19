import AppKit

let app = NSApplication.shared
let keyboopGlobeFixRequested = false
let env = ProcessInfo.processInfo.environment
var checks = 0
func check(_ success: Bool, _ what: String) {
    checks += 1
    guard success else { print("FAIL", what); exit(1) }
}

let home = URL(fileURLWithPath: env["CFFIXED_USER_HOME"] ?? "/").resolvingSymlinksInPath()
check(home.path.hasPrefix("/tmp/keyboop-") || home.path.hasPrefix("/private/tmp/keyboop-"), "isolated test directory")
check(URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath() == home, "test home")
check(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .resolvingSymlinksInPath().path.hasPrefix(home.path + "/"), "isolated application data")

extension NSView {
    var tree: [NSView] { [self] + subviews.flatMap(\.tree) }
    func find(_ name: String) -> NSView? { tree.first { $0.identifier?.rawValue == name } }
    var visibleTitles: [String] { tree.compactMap { ($0 as? NSTextField)?.stringValue ?? ($0 as? NSButton)?.title } }
}
func capture(_ window: NSWindow, _ name: String) throws {
    guard let folder = env["KEYBOOP_SETTINGS_SCREENSHOTS"], let view = window.contentView?.superview else { return }
    view.layoutSubtreeIfNeeded()
    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
        view.cacheDisplay(in: view.bounds, to: rep)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.windowBackgroundColor.setFill()
        view.bounds.fill(using: .destinationOver)
        NSGraphicsContext.restoreGraphicsState()
    }
    let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

check(Bundle.main.bundleIdentifier?.hasPrefix("test.keyboop.settings.") == true, "unique app preferences")
let settings = AppSettings.shared
check(settings.predictionRequestKeyCode == -1 && !settings.predictionManualOnly && !settings.predictionPaused,
      "no new global shortcut, mode or pause on upgrade")
check(!settings.predictionAppStyleEnabled && !settings.predictionAdaptiveLength, "local pilots require opt-in")
check(!HotkeyGuard.allowsBareKey(48, for: .predictionRequest), "a request must never steal Tab")
settings.predictionManualOnly = true
check(!settings.predictionManualOnly, "manual mode requires a usable shortcut")
settings.predictionRequestKeyCode = 38
settings.predictionRequestModifiers = CGEventFlags([.maskControl, .maskAlternate]).rawValue
settings.wordCompletionEnabled = true
check(HotkeyGuard.ourBusy(mode: "key", keyCode: 38, mods: settings.predictionRequestModifiers, excluding: .dictionary)
      == L10n.t("completion.request"), "a request conflicts with another action")
settings.predictionManualOnly = true
check(settings.predictionManualOnly, "manual mode with a usable shortcut")
settings.predictionRequestKeyCode = -1
check(!settings.predictionManualOnly, "removing the shortcut restores automatic suggestions")
settings.predictionRequestModifiers = 0
settings.wordCompletionEnabled = false
settings.setPredictionPause(seconds: 0.08)
check(settings.predictionPaused && !Pause.active, "suggestion pause is independent")
let pauseLimit = DispatchTime.now() + .seconds(3)
while settings.predictionPaused && DispatchTime.now() < pauseLimit {
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
}
check(!settings.predictionPaused, "pause expires")
// Compare actual rows in the AppKit grid, using only the isolated test home.
let usageStore = PredictionUsageStore.shared
let usageFile = usageStore.directory.appendingPathComponent(PredictionUsageStore.filename)
check(usageFile.resolvingSymlinksInPath().path.hasPrefix(home.path + "/"), "usage fixture inside test home")
var live = usageStore.build
var earlier = PredictionUsage.Build(id: "fixture-base", version: "0.6.2")
for i in 0..<600 {
    for language in PredictionUsage.Language.allCases {
        earlier[language].record(.shown(latencyMS: 140))
        live[language].record(.shown(latencyMS: 132))
        if i.isMultiple(of: 5) {
            earlier[language].record(.accepted(saved: 3))
            live[language].record(.accepted(saved: language == .ru ? 4 : 3))
        }
        if i.isMultiple(of: 20) { live[language].record(.requested) }
        if i.isMultiple(of: 30) { live[language].record(.cycled) }
    }
}
try FileManager.default.createDirectory(at: usageStore.directory, withIntermediateDirectories: true)
try JSONEncoder().encode([live, earlier]).write(to: usageFile, options: .withoutOverwriting)
let store = WeeklyActivity.shared
// Engine observes standard preferences on the main queue. An activity write
// must never wait for that queue while the UI is refreshing a snapshot.
let token = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
    object: UserDefaults.standard, queue: .main) { _ in }
let timeout = DispatchWorkItem { print("FAIL preference observer deadlock"); exit(1) }
DispatchQueue.global().asyncAfter(deadline: .now() + 5, execute: timeout)
store.clear()
store.setEnabled(true)
for delta in -6...0 {
    let at = Calendar.current.date(byAdding: .day, value: delta, to: Date())!
    let n = [7, 12, 0, 24, 16, 18, 9][delta + 6]
    store.record(.corrections(n), at: at)
    store.record(.saved(n * 5), at: at)
    store.record(.words(n * 23), at: at)
    if n >= 12 { store.record(.reverted(1), at: at) }
}
check(store.snapshot().days.last?.corrections == 9, "real weekly preferences")
timeout.cancel()
NotificationCenter.default.removeObserver(token)
check(UserDefaults.standard.object(forKey: "weeklyActivity") == nil, "weekly preferences isolated")

for (lang, dark) in [("ru", false), ("en", true), ("ru", true), ("en", false)] {
    let prefix = lang + (dark ? "-dark" : "-light")
    settings.proWindowHeight = 720
    settings.voiceHoldMode = "hold"
    settings.language = lang
    settings.simpleMode = true
    settings.autoEnabled = true
    let controller = SettingsWindowController()
    let window = controller.window!
    let view = window.contentView!
    let picker = window.titlebarAccessoryViewControllers[0].view.tree.compactMap { $0 as? ModePicker }.first!
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    func settle() {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        view.layoutSubtreeIfNeeded()
    }
    func click(_ id: String) {
        guard let button = view.find(id) as? NSButton else { print("FAIL missing", id); exit(1) }
        button.performClick(nil)
        settle()
    }
    settle()
    for title in lang == "ru"
        ? ["Исправление раскладки", "Подсказки", "Диктовка", "Сниппеты", "Приватность", "За 7 дней"]
        : ["Layout correction", "Suggestions", "Dictation", "Snippets", "Privacy", "Last 7 days"] {
        check(view.visibleTitles.contains(title), "missing " + title)
    }
    check(picker.accessibilityValue() as? String == L10n.t("mode.simple"), "current mode")
    check(window.makeFirstResponder(picker), "focus mode picker")
    for page in BasicSettingsPage.rows {
        click("basic." + page.rawValue)
        check(view.find("block." + page.key) != nil, "opened " + page.key)
        try capture(window, prefix + "-" + page.rawValue)
        if page == .layout {
            settings.autoEnabled = false
            controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            settle()
            check(view.find("switch.live")?.alphaValue == 0.5, "menu toggle reflected while layout page is open")
            settings.autoEnabled = true
            controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            settle()
            let toggle = view.find("switch.auto")!.tree.compactMap { $0 as? NSSwitch }.first!
            toggle.state = .off
            _ = toggle.sendAction(toggle.action, to: toggle.target)
            settle()
            check(!settings.autoEnabled && view.find("switch.live")?.alphaValue == 0.5, "refresh stays in layout")
        }
        if page == .privacy { check(view.tree.contains { $0 is WeeklyPrivacyView }, "privacy settings") }
        if page == .suggestions {
            for key in ["dictionary.correct", "completion.fullShortcut", "completion.request"] {
                let buttons = view.find(key)!.tree.compactMap { $0 as? NSButton }
                check(buttons.contains { $0.cell?.accessibilityLabel()?.contains(L10n.t(key)) == true }, "AX shortcut " + key)
            }
            let manual = view.find("completion.manual")!.tree.compactMap { $0 as? NSSwitch }.first!
            check(!manual.isEnabled && manual.state == .off, "manual-only unavailable without a shortcut")
            func togglePause() {
                view.find("completion.pause")!.tree.compactMap { $0 as? NSButton }.first!.performClick(nil)
                settle()
            }
            togglePause()
            check(settings.predictionPaused && view.visibleTitles.contains(L10n.t("completion.resume")), "pause from settings")
            let staleResume = view.find("completion.pause")!.tree.compactMap { $0 as? NSButton }.first!
            togglePause()
            check(!settings.predictionPaused, "resume from settings")
            _ = staleResume.sendAction(staleResume.action, to: staleResume.target)
            check(!settings.predictionPaused, "a stale Resume must never start a new pause")
        }
        if page == .dictation {
            check(view.visibleTitles.contains(L10n.t("basic.model")), "missing speech model")
            check(view.visibleTitles.contains(L10n.t("root.voiceKeySubHold")), "instructions for hold mode")
            let control = view.find("voice.mode")!.tree.compactMap { $0 as? NSSegmentedControl }.first!
            control.selectedSegment = 1
            _ = control.sendAction(control.action, to: control.target)
            settle()
            check(view.visibleTitles.contains(L10n.t("root.voiceKeySub")), "instructions after mode change")

            // Just enough structure for the file availability check. No model is loaded.
            let oldModel = settings.voiceModel
            settings.voiceModel = "fixture"
            var header = Data(repeating: 0, count: 96)
            header.replaceSubrange(0..<4, with: "GGUF".utf8)
            header[4] = 3
            header[8] = 1
            header[16] = 1
            header[24] = 2
            let file = VoiceController.modelsDir.appendingPathComponent("fixture.gguf")
            try header.write(to: file, options: .withoutOverwriting)
            controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            settle()
            check(!view.visibleTitles.contains(L10n.t("basic.model")), "new model visible on return")
            try FileManager.default.removeItem(at: file)
            settings.voiceModel = oldModel
            controller.windowDidBecomeKey(Notification(name: NSWindow.didBecomeKeyNotification, object: window))
            settle()
            check(view.visibleTitles.contains(L10n.t("basic.model")), "lost model visible on return")
        }
        click("basic.back")
        check(view.find("basic.layout") != nil, "returned to home")
        check(view.visibleTitles.contains(L10n.t("basic.manual")), "updated status")
    }
    settings.autoEnabled = true
    controller.autoSettingChanged()
    settle()
    check(view.visibleTitles.contains(L10n.t("basic.auto")), "menu status refresh")
    try capture(window, prefix + "-home")
    settings.autoEnabled = false
    controller.autoSettingChanged()
    settle()
    click("week.open")
    check(view.tree.contains { $0 is WeeklyActivityView }, "weekly navigation")
    try capture(window, prefix + "-week")
    check(picker.accessibilityPerformPress(), "accessibility mode selection")
    settle()
    check(!settings.simpleMode && !settings.autoEnabled, "mode only changes presentation")
    check(view.tree.contains { $0 is WeeklyActivityView }, "weekly in advanced mode")
    try capture(window, prefix + "-advanced")
    settings.predictionRequestKeyCode = 38
    settings.predictionRequestModifiers = CGEventFlags([.maskControl, .maskAlternate]).rawValue
    settings.wordCompletionEnabled = true
    controller.navigate(to: .predictiveInput)
    settle()
    func setSwitch(_ key: String, to state: NSControl.StateValue) {
        let toggle = view.find(key)!.tree.compactMap { $0 as? NSSwitch }.first!
        check(toggle.isEnabled, "enabled " + key)
        toggle.state = state
        _ = toggle.sendAction(toggle.action, to: toggle.target)
        settle()
    }
    setSwitch("completion.manual", to: .on)
    setSwitch("completion.adaptive", to: .on)
    check(!settings.predictionGapPilotEnabled && view.find("completion.gapPilot")?.alphaValue == 0.5,
          "gap pilot is opt-in and requires infill")
    setSwitch("completion.infill", to: .on)
    setSwitch("completion.gapPilot", to: .on)
    check(settings.predictionGapPilotEnabled, "pilot enabled")
    setSwitch("completion.gapPilot", to: .off)
    setSwitch("completion.infill", to: .off)
    check(settings.predictionManualOnly && settings.predictionAdaptiveLength, "advanced suggestion controls")
    try capture(window, prefix + "-prediction")
    check(view.find("completion.appStyle")?.alphaValue == 0.5, "application style requires local learning")
    setSwitch("completion.personal", to: .on)
    setSwitch("completion.appStyle", to: .on)
    check(settings.predictionAppStyleEnabled, "style explicitly enabled")
    setSwitch("completion.personal", to: .off)
    check(!settings.predictionAppStyleEnabled, "revoking learning also disables app style")
    check(view.visibleTitles.contains(L10n.t("usage.p95")) && view.visibleTitles.contains(L10n.t("usage.netRate")),
          "cost and latency are visible")
    func reveal(_ part: NSView) {
        let scroll = part.enclosingScrollView!
        let doc = scroll.documentView!
        let y = doc.convert(part.bounds, from: part).minY
        doc.scroll(NSPoint(x: 0, y: y - 36))
        settle()
    }
    for key in ["sync.dictionary", "sync.snippets", "sync.profiles", "sync.settings"] {
        guard let box = view.find(key) as? NSButton else { print("FAIL missing", key); exit(1) }
        check(box.state == .off && !box.isEnabled && box.accessibilityLabel() == box.title, "opt-in " + key)
        check(box.frame.width + 1 >= box.intrinsicContentSize.width, "unclipped " + key)
    }
    let sync = view.tree.compactMap { $0 as? PredictionSyncView }.first!
    reveal(sync)
    try capture(window, prefix + "-sync")
    let stats = view.tree.compactMap { $0 as? PredictionUsageView }.first!
    let goal = L10n.t("usage.pilot")
    let deadline = DispatchTime.now() + .seconds(5)
    while !stats.visibleTitles.contains(where: { $0.hasPrefix(goal) }) && DispatchTime.now() < deadline { settle() }
    let verdict = stats.visibleTitles.first { $0.hasPrefix(goal) } ?? ""
    check(verdict.contains("RU · " + L10n.t("usage.met")) && verdict.contains("EN · " + L10n.t("usage.missed")),
          "pilot goal is evaluated separately in each language")
    check(stats.visibleTitles.contains("71.7") && stats.visibleTitles.contains("132"), "display net savings and p95")
    reveal(stats)
    try capture(window, prefix + "-metrics")
    guard let again = stats.find("usage.new") as? NSButton else { print("FAIL new measurement"); exit(1) }
    check(again.isEnabled && !again.title.isEmpty, "measurement can be saved")
    if prefix == "en-light" {
        again.performClick(nil)
        let timeLimit = DispatchTime.now() + .seconds(5)
        while !stats.visibleTitles.contains(where: { $0.contains("#2") }) && DispatchTime.now() < timeLimit { settle() }
        check(stats.visibleTitles.contains(where: { $0.contains("#2") }) && !again.isEnabled,
              "empty second measurement")
        check(stats.visibleTitles.contains("71.7") && !stats.visibleTitles.contains("140"),
              "previous interval automatically selected as baseline")
        check(stats.visibleTitles.contains(where: { $0.contains(L10n.t("usage.more")) }),
              "no verdict on an empty measurement")
    }
    setSwitch("completion.adaptive", to: .off)
    view.find("completion.request")!.tree.compactMap { $0 as? NSButton }.last!.performClick(nil)
    settle()
    check(settings.predictionRequestKeyCode == -1 && !settings.predictionManualOnly, "clear request shortcut")
    settings.wordCompletionEnabled = false
    let general = view.tree.compactMap { $0 as? SidebarRow }.first {
        $0.label.stringValue == L10n.t(SettingsSection.general.l10nKey)
    }!
    general.performClick(nil)
    settle()
    let login = view.find("switch.login")?.tree.compactMap { $0 as? NSSwitch }.first
    check(login?.isEnabled == false && login?.state == .off, "temporary app cannot enable launch at login")
    for section in [SettingsSection.personalization, .privacy] {
        let button = view.tree.compactMap { $0 as? SidebarRow }.first { $0.label.stringValue == L10n.t(section.l10nKey) }!
        button.performClick(nil)
        settle()
        try capture(window, prefix + "-advanced-" + section.l10nKey)
        check(view.find(section == .privacy ? "voice.history" : "voice.ctxProfiles") != nil, "advanced " + section.l10nKey)
    }
    check(picker.accessibilityPerformPress(), "return to basic")
    settle()
    check(settings.simpleMode && view.find("basic.layout") != nil, "saved basic mode")

    click("basic.layout")
    click("basic.advanced")
    check(settings.simpleMode && picker.selected == 1 && view.find("switch.auto") != nil, "temporary advanced link")
    controller.navigate(to: .ambiguous)
    settle()
    check(view.tree.compactMap { $0 as? SidebarRow }.contains {
        $0.label.stringValue == L10n.t("sec.exceptions") && $0.isAccessibilitySelected()
    }, "parent of nested section")
    controller.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: window))
    controller.navigate(to: nil)
    settle()
    check(settings.simpleMode && picker.selected == 0 && view.find("basic.layout") != nil, "return after deep link")
    window.minSize = NSSize(width: 608, height: 300)
    window.setContentSize(NSSize(width: 608, height: 360))
    settle()
    let scroll = view.tree.compactMap { $0 as? NSScrollView }.first!
    let lastButton = view.find("basic.models")!
    check(scroll.documentView!.frame.height > scroll.contentView.frame.height, "short window scrolls")
    lastButton.scrollToVisible(lastButton.bounds)
    check(lastButton.visibleRect.height > 0, "last action reachable")
    click("basic.privacy")
    check(view.find("basic.back")!.visibleRect.height > 0, "page opens from the top")
    click("basic.back")
    check(view.find("week.open")!.visibleRect.height > 0, "return to top")
    let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                              windowNumber: window.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                              isARepeat: false, keyCode: 124)!
    picker.keyDown(with: key)
    settle()
    check(!settings.simpleMode && picker.selected == 1, "arrow key persists advanced mode")
    let fresh = SettingsWindowController()
    check(fresh.window!.contentView!.tree.contains { $0 is SidebarRow }, "reopen with advanced selected")
    let sidebar = SidebarVC()
    sidebar.view.frame = NSRect(x: 0, y: 0, width: 220, height: 568)
    sidebar.viewDidLayout()
    let support = sidebar.view.tree.compactMap { $0 as? NSButton }.first { $0.title == L10n.t("about.support") }!
    let last = sidebar.view.tree.compactMap { $0 as? SidebarRow }.last!
    check(last.frame.maxY < support.frame.minY, "short sidebar avoids overlap")
    settings.language = lang == "ru" ? "en" : "ru"
    sidebar.refreshTitles()
    check(support.title == L10n.t("about.support"), "support language")
}
// Check conflicts without arming a hotkey or touching the system Globe setting.
UserDefaults.standard.set(false, forKey: "voiceEnabled")
settings.voiceHotkeyMode = "key"
settings.voiceHotkeyKeyCode = 38
settings.voiceHotkeyModifiers = CGEventFlags([.maskControl, .maskAlternate]).rawValue
settings.dictionaryKeyCode = 38
settings.dictionaryModifiers = settings.voiceHotkeyModifiers
check(HotkeyGuard.activeClashes().isEmpty, "disabled voice shortcut is free")
check(HotkeyGuard.voiceActivationConflict() == L10n.t("dictionary.correct"), "prevent reactivation conflict")
settings.voiceHotkeyKeyCode = 40
settings.voicePostProcessHotkeyKeyCode = 38
settings.voicePostProcessHotkeyModifiers = settings.dictionaryModifiers
check(HotkeyGuard.voiceActivationConflict() == L10n.t("dictionary.correct"), "secondary voice shortcut conflict")
settings.dictionaryKeyCode = -1
check(HotkeyGuard.voiceActivationConflict() == nil, "unrelated shortcuts permitted")
settings.hotkeyMode = "modkey"
settings.voiceHotkeyMode = "modkey"
settings.hotkeyKeyCode = 57
settings.voiceHotkeyKeyCode = 63
check(hotkeyDisplayString().contains("Caps Lock"), "Caps Lock label")
check(voiceHotkeyDisplayString() == L10n.t("voice.hkFn"), "Globe label")
settings.hotkeyKeyCode = 59
check(hotkeyDisplayString() == L10n.t("hk.lCtrl"), "left control label")
print("Settings window passed \(checks) checks")
