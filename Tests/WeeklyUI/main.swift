import AppKit

// Nothing in the test may inspect production preferences.
final class MemoryDefaults: Foundation.UserDefaults {
    var values: [String: Any] = ["other": 42]
    override func object(forKey key: String) -> Any? { values[key] }
    // A cold write can outlast several main-loop iterations on a CI worker.
    private var cold = true
    override func set(_ value: Any?, forKey key: String) {
        if cold {
            cold = false
            Thread.sleep(forTimeInterval: 0.12)
        }
        values[key] = value
    }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }
}

let app = NSApplication.shared
var checks = 0
func check(_ result: Bool, _ message: String) {
    guard result else { print("FAIL", message); exit(1) }
    checks += 1
}

// Observe AppKit itself. Reading the store here would flush the writer but
// could still race the notification that redraws a particular card.
func waitForUI(_ state: String, _ ready: () -> Bool, diagnostic: () -> String = { "" }) {
    let deadline = DispatchTime.now() + .seconds(5)
    while !ready() {
        guard DispatchTime.now() < deadline else {
            print("FAIL timed out waiting for", state, diagnostic())
            exit(1)
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005))
    }
}

extension NSView {
    func find(_ id: String) -> NSView? {
        if identifier?.rawValue == "week." + id { return self }
        return subviews.lazy.compactMap { $0.find(id) }.first
    }

    func label(_ id: String) -> String { (find(id) as? NSTextField)?.stringValue ?? "" }
    func button(_ id: String) -> NSButton {
        guard let button = find(id) as? NSButton else { print("FAIL missing button", id); exit(1) }
        check(button.accessibilityLabel()?.isEmpty == false, "VoiceOver name for \(id)")
        return button
    }

    // AppKit often exposes an NSCell instead of its control to VoiceOver.
    func exposedControl(_ control: NSControl) -> NSAccessibilityProtocol? {
        for child in accessibilityChildren() ?? [] {
            if let cell = child as? NSCell, cell.controlView === control { return cell }
            if let view = child as? NSView {
                if view === control { return view }
                if let item = view.exposedControl(control) { return item }
            }
        }
        return nil
    }
}

// Mirror the settings stack. The parent sets width only, each card supplies its own height.
func stage(_ cards: [NSView], width: CGFloat, dark: Bool) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let root = window.contentView!
    let stack = NSStackView(views: cards)
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 18
    stack.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(stack)
    NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
        stack.topAnchor.constraint(equalTo: root.topAnchor),
        stack.widthAnchor.constraint(equalToConstant: width)
    ] + cards.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
    root.layoutSubtreeIfNeeded()
    window.recalculateKeyViewLoop()
    return window
}

func capture(_ window: NSWindow, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["KEYBOOP_WEEKLY_SCREENSHOTS"] else { return }
    window.contentView!.layoutSubtreeIfNeeded()
    let view = window.contentView!.subviews.first!
    let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
        view.cacheDisplay(in: view.bounds, to: bitmap)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        NSColor.textBackgroundColor.setFill()
        view.bounds.fill(using: .destinationOver)
        NSGraphicsContext.restoreGraphicsState()
    }
    let file = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
    try bitmap.representation(using: .png, properties: [:])!.write(to: file)
}

let calendar = Calendar.current
let anchor = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12))!
func date(_ day: Int) -> Date { calendar.date(byAdding: .day, value: day - 6, to: anchor)! }
let series = [
    [3, 16, 0, 19, 9, 12, 4],
    [34, 75, 26, 103, 96, 40, 10],
    [90, 135, 21, 47, 78, 88, 15],
    [0, 1, 0, 2, 1, 0, 1]
]

for (ru, dark, width) in [(true, false, CGFloat(560)), (false, true, 600),
                          (false, false, 560), (true, true, 600)] {
    let variant = (ru ? "ru-" : "en-") + (dark ? "dark" : "light")
    let prefs = MemoryDefaults()
    let store = WeeklyActivity(defaults: prefs, calendar: calendar)
    var now = anchor
    var opens = 0
    let summary = WeeklySummaryView(store: store, ru: ru, now: { now }) { opens += 1 }
    let details = WeeklyActivityView(store: store, ru: ru, now: { now })
    let privacy = WeeklyPrivacyView(store: store, ru: ru, now: { now })
    let window = stage([summary, details, privacy], width: width, dark: dark)
    func values() -> [String] { (0..<7).map { details.label("value.\($0)") } }
    func totals() -> [String] { (0..<4).map { summary.label("summary.\($0)") } }
    let zeros = Array(repeating: "0", count: 4)
    check(totals() == zeros, "compact summary presents four empty counters")
    check(values() == Array(repeating: "0", count: 7), "seven zero days")
    check(summary.label("title") == (ru ? "За 7 дней" : "Last 7 days"), "localized summary")
    check((95...120).contains(summary.frame.height) && details.frame.height > 250 &&
          privacy.frame.height >= 52, "self-sized panels, including compact summary")
    check([summary, details, privacy].allSatisfy { $0.frame.width == width }, "cards fit \(width) pt")
    let open = summary.button("open")
    check(summary.exposedControl(open)?.accessibilityLabel() == open.accessibilityLabel(),
          "VoiceOver announces the weekly destination, not the chevron")
    check(window.makeFirstResponder(open) && window.firstResponder === open, "summary accepts keyboard focus")
    _ = open.accessibilityPerformPress()
    check(opens == 1, "details action")
    try capture(window, variant + "-empty")
    for i in 0..<7 {
        store.record(.corrections(series[0][i]), at: date(i))
        store.record(.saved(series[1][i]), at: date(i))
        store.record(.words(series[2][i]), at: date(i))
        store.record(.reverted(series[3][i]), at: date(i))
    }
    let expected = series.map { String($0.reduce(0, +)) }
    waitForUI(variant + " live totals in compact summary", {
        totals() == expected && values() == series[0].map(String.init)
    }, diagnostic: { "expected \(expected), displayed \(totals()), daily \(values())" })
    check(totals() == expected, "live totals in compact summary")
    let period = details.label("period")
    check(period.contains("6") && period.contains("12"), "inclusive dates")
    func arrow(right: Bool, expecting index: Int) {
        let text = right ? "\u{F703}" : "\u{F702}"
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function],
                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                     characters: text, charactersIgnoringModifiers: text,
                                     isARepeat: false, keyCode: right ? 124 : 123)!
        window.firstResponder?.keyDown(with: event)
        check(window.firstResponder === details.button("metric.\(index)") &&
              values() == series[index].map(String.init), "arrow selects and focuses metric \(index)")
    }
    check(window.makeFirstResponder(details.button("metric.0")), "initial keyboard focus")
    arrow(right: true, expecting: 1)
    arrow(right: false, expecting: 0)
    for i in 0..<4 {
        let button = details.button("metric.\(i)")
        check(window.makeFirstResponder(button), "metric accepts keyboard focus")
        check(button.accessibilityLabel()?.contains(expected[i]) == true, "metric announces total")
        button.performClick(nil)
        window.contentView!.layoutSubtreeIfNeeded()
        check(button.state == .on && button.isAccessibilitySelected(), "chosen metric remains selected")
        let exposed = details.exposedControl(button)
        check(exposed?.isAccessibilitySelected() == true && exposed?.accessibilityLabel() == button.accessibilityLabel(),
              "accessibility tree includes selection and total")
        check(values() == series[i].map(String.init), "daily series \(i) includes zero days in order")
        check(!details.label("description").isEmpty, "explains the current metric")
        for j in 0..<7 {
            let day = details.find("day.\(j)")!
            check(day.accessibilityLabel()?.contains(String(series[i][j])) == true, "day accessible")
            check(day.accessibilityChildren()?.isEmpty != false, "one announcement per day")
            check(day.frame.width < width / 6 && day.frame.width > 55, "day fits its column")
        }
        try capture(window, variant + "-\(i)")
    }
    now = date(7)
    NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
    waitForUI(variant + " midnight", { details.label("period") != period && totals()[0] == "60" })
    check(details.label("period") != period, "date range refresh at midnight")
    check(totals()[0] == "60", "oldest day drops out at midnight")
    check(values() == (Array(series[3].dropFirst()) + [0]).map(String.init), "refresh retains metric")

    let toggle = privacy.find("enabled") as! NSSwitch
    check(toggle.state == .on && toggle.accessibilityLabel()?.isEmpty == false, "labeled privacy switch")
    check(window.makeFirstResponder(toggle), "switch accepts keyboard focus")
    toggle.performClick(nil)
    waitForUI(variant + " paused", { !summary.label("status").isEmpty && !details.label("status").isEmpty })
    check(!store.snapshot(at: now).enabled && totals()[0] == "60", "pause retains history")
    check(!summary.label("status").isEmpty && !details.label("status").isEmpty, "paused status")
    try capture(window, variant + "-paused")
    let reset = privacy.button("reset")
    let firstClick = reset.convert(reset.bounds, to: privacy)
    reset.performClick(nil)
    check(totals()[0] == "60", "asking to clear has no side effect")
    check(window.firstResponder === privacy.button("cancel"), "safe focus on cancel")
    window.contentView!.layoutSubtreeIfNeeded()
    let confirm = privacy.button("confirm")
    check(!firstClick.intersects(confirm.convert(confirm.bounds, to: privacy)),
          "a double click on Clear cannot hit the confirmation button")
    try capture(window, variant + "-confirm")
    privacy.button("cancel").performClick(nil)
    check(store.snapshot(at: now).days.contains { $0.savedKeys > 0 }, "cancel retains history")
    reset.performClick(nil)
    privacy.button("confirm").performClick(nil)
    waitForUI(variant + " clear", { totals() == zeros })
    check(totals() == zeros && !store.snapshot(at: now).enabled, "confirmed clear keeps setting")
    check(prefs.values["other"] as? Int == 42, "other settings untouched")

    let corrupt = Data("corrupt".utf8)
    prefs.values["weeklyActivity"] = corrupt
    NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: app)
    waitForUI(variant + " invalid archive", { totals().allSatisfy { $0 == "—" } })
    check(totals() == Array(repeating: "—", count: 4), "unknown counts are not zeros")
    check(!privacy.label("description").isEmpty && values().allSatisfy { $0 == "—" }, "unknown state")
    try capture(window, variant + "-unavailable")
    reset.performClick(nil)
    check(prefs.values["weeklyActivity"] as? Data == corrupt, "unknown archive preserved until confirmation")
    privacy.button("confirm").performClick(nil)
    waitForUI(variant + " recovery", { totals() == zeros })
    check(!store.snapshot(at: now).unavailable && totals() == zeros, "confirmed recovery")

    _ = toggle.accessibilityPerformPress()
    let large = Int.max / 7
    store.record(.corrections(large), at: now)
    waitForUI(variant + " large value", {
        summary.find("summary.0")?.toolTip?.filter(\.isNumber) == String(large)
    })
    let corrections = details.button("metric.0")
    corrections.performClick(nil)
    window.contentView!.layoutSubtreeIfNeeded()
    let total = summary.find("summary.0") as! NSTextField
    let daily = details.find("value.6") as! NSTextField
    check(total.intrinsicContentSize.width <= total.frame.width &&
          daily.intrinsicContentSize.width < (width - 76) / 7, "large valid numbers fit")
    check(total.toolTip?.filter(\.isNumber) == String(large) &&
          corrections.accessibilityLabel()?.filter(\.isNumber) == String(large) &&
          details.find("day.6")?.accessibilityLabel()?.filter(\.isNumber).hasSuffix(String(large)) == true,
          "exact counts available for compact values")
    try capture(window, variant + "-wide")
}
print("Weekly AppKit: \(checks) checks passed")
