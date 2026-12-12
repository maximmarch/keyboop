import AppKit

private let weeklyCoral = NSColor(srgbRed: 1, green: 122 / 255, blue: 89 / 255, alpha: 1)

private extension NSControl {
    // NSAccessibility may expose the cell directly, bypassing the view's label.
    func weeklyAccessibilityLabel(_ label: String) {
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
    }
}

private struct WeeklyMetric {
    let key: KeyPath<WeeklyActivity.Day, Int>
    let name: String
    let detail: String

    static func all(ru: Bool) -> [Self] {
        [
            Self(key: \.corrections, name: ru ? "Исправления" : "Corrections",
                 detail: ru ? "Слова, в которых Keyboop исправил раскладку, регистр или опечатку."
                            : "Words corrected for keyboard layout, capitalization or spelling."),
            Self(key: \.savedKeys, name: ru ? "Экономия нажатий" : "Keystrokes saved",
                 detail: ru ? "Сколько нажатий сэкономили подсказки, которые вы приняли и не отменили."
                            : "Keystrokes saved by accepting suggestions, excluding those you undid."),
            Self(key: \.words, name: ru ? "Надиктовано слов" : "Words dictated",
                 detail: ru ? "Слова из подтверждённых диктовок. Записи звонков и импорт файлов не входят."
                            : "Words in confirmed dictations. Call recordings and imported files are excluded."),
            Self(key: \.reverted, name: ru ? "Отмены" : "Reverts",
                 detail: ru ? "Возвраты исходного слова после автоисправления. Отмены подсказок не входят."
                            : "Original words restored after autocorrection. This excludes undone suggestions.")
        ]
    }
}

private func weeklyLabel(_ id: String, _ size: CGFloat, _ weight: NSFont.Weight = .regular,
                         _ color: NSColor = .labelColor) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.identifier = NSUserInterfaceItemIdentifier("week." + id)
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    return label
}

private func weeklySymbol(_ name: String) -> NSImageView {
    let icon = NSImageView()
    icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
    icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
    icon.contentTintColor = weeklyCoral
    icon.setAccessibilityElement(false)
    icon.cell?.setAccessibilityElement(false)
    return icon
}

private func weeklyRow(_ views: [NSView], evenly: Bool = false) -> NSStackView {
    let row = NSStackView(views: views)
    row.alignment = .centerY
    row.distribution = evenly ? .fillEqually : .fill
    row.spacing = 8
    return row
}

/// The settings stack fixes width. The content, including wrapped labels, fixes height.
class WeeklyCard: NSView {
    fileprivate let store: WeeklyActivity
    fileprivate let ru: Bool
    fileprivate let metrics: [WeeklyMetric]
    fileprivate let locale: Locale
    fileprivate let status = weeklyLabel("status", 12, .regular, .secondaryLabelColor)
    private let now: () -> Date
    private let rows = NSStackView()
    private var observers: [NSObjectProtocol] = []

    fileprivate init(store: WeeklyActivity, ru: Bool, now: @escaping () -> Date) {
        self.store = store
        self.ru = ru
        self.now = now
        metrics = WeeklyMetric.all(ru: ru)
        locale = Locale(identifier: ru ? "ru_RU" : "en_US")
        super.init(frame: .zero)
        rows.translatesAutoresizingMaskIntoConstraints = false
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 10
        addSubview(rows)
        NSLayoutConstraint.activate([
            rows.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            rows.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            rows.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            rows.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14)
        ])
        let center = NotificationCenter.default
        for name in [WeeklyActivity.changed, .NSCalendarDayChanged, .NSSystemTimeZoneDidChange,
                     NSApplication.didBecomeActiveNotification] {
            let sender = name == WeeklyActivity.changed ? store : nil
            observers.append(center.addObserver(forName: name, object: sender, queue: .main) { [weak self] _ in
                if self?.window != nil { self?.refresh() }
            })
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refresh() }
    }

    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 11, yRadius: 11)
        let tint: NSColor = dark ? .white : .black
        tint.withAlphaComponent(dark ? 0.075 : 0.035).setFill()
        path.fill()
        tint.withAlphaComponent(dark ? 0.10 : 0.06).setStroke()
        path.stroke()
    }

    fileprivate func addRow(_ row: NSView) {
        rows.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
    }

    fileprivate func refresh() {
        let snapshot = store.snapshot(at: now())
        let amounts = metrics.map { metric in snapshot.days.reduce(0) { $0 + $1[keyPath: metric.key] } }
        if snapshot.unavailable { status.stringValue = ru ? "Данные недоступны" : "Data unavailable" }
        else if !snapshot.enabled { status.stringValue = ru ? "Сбор отключён" : "Tracking off" }
        else if amounts.allSatisfy({ $0 == 0 }) { status.stringValue = ru ? "Пока нет данных" : "No activity yet" }
        else { status.stringValue = "" }
        render(snapshot, totals: amounts)
    }

    fileprivate func render(_ snapshot: WeeklyActivity.Snapshot, totals: [Int]) {}

    fileprivate func number(_ value: Int, unavailable: Bool, compact: Bool = false) -> String {
        if unavailable { return "—" }
        if compact && value >= 1_000_000_000_000_000 {
            return value.formatted(.number.notation(.scientific).precision(.significantDigits(1...3)).locale(locale))
        }
        if compact && value >= 100_000 {
            return value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(locale))
        }
        return value.formatted(.number.locale(locale))
    }
}

final class WeeklySummaryView: WeeklyCard {
    private let onOpen: () -> Void
    private var amounts: [NSTextField] = []

    init(store: WeeklyActivity = .shared, ru: Bool, now: @escaping () -> Date = Date.init,
         onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        super.init(store: store, ru: ru, now: now)
        let title = weeklyLabel("title", 14, .semibold)
        title.stringValue = ru ? "За 7 дней" : "Last 7 days"
        let open = NSButton(title: ru ? "Подробнее" : "View details", target: self, action: #selector(showDetails))
        open.identifier = .init("week.open")
        open.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        open.imagePosition = .imageTrailing
        open.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        open.weeklyAccessibilityLabel(ru ? "Открыть итоги недели" : "Open weekly summary")
        addRow(weeklyRow([weeklySymbol("chart.bar.fill"), title, status, NSView(), open]))
        let columns = metrics.enumerated().map { index, metric in
            let amount = weeklyLabel("summary.\(index)", 21, .semibold)
            let caption = weeklyLabel("caption.\(index)", 12, .regular, .secondaryLabelColor)
            caption.stringValue = metric.name
            caption.setAccessibilityElement(false)
            caption.cell?.setAccessibilityElement(false)
            amounts.append(amount)
            let column = NSStackView(views: [amount, caption])
            column.orientation = .vertical
            column.alignment = .centerX
            column.spacing = 2
            return column
        }
        addRow(weeklyRow(columns, evenly: true))
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }
    @objc private func showDetails() { onOpen() }

    fileprivate override func render(_ snapshot: WeeklyActivity.Snapshot, totals: [Int]) {
        for (index, label) in amounts.enumerated() {
            label.stringValue = number(totals[index], unavailable: snapshot.unavailable, compact: true)
            let exact = number(totals[index], unavailable: snapshot.unavailable)
            label.toolTip = exact
            label.weeklyAccessibilityLabel("\(metrics[index].name), \(exact)")
        }
    }
}

private final class WeeklyMetricButton: NSButton {
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           let owner = target as? WeeklyActivityView,
           event.specialKey == .leftArrow || event.specialKey == .rightArrow {
            owner.focusMetric(tag + (event.specialKey == .leftArrow ? -1 : 1))
        } else {
            super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        let selected = state == .on
        let tint = selected ? weeklyCoral : NSColor.labelColor
        tint.withAlphaComponent(isHighlighted ? 0.18 : (selected ? 0.12 : 0.035)).setFill()
        path.fill()
        if selected {
            weeklyCoral.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
        super.draw(dirtyRect)
    }

    func update(name: String, amount: String, exact: String, selected: Bool) {
        state = selected ? .on : .off
        weeklyAccessibilityLabel("\(name), \(exact)")
        setAccessibilitySelected(selected)
        cell?.setAccessibilitySelected(selected)
        toolTip = "\(name), \(exact)"
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineSpacing = 2
        let title = NSMutableAttributedString(string: "\(amount)\n\(name)", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: selected ? .medium : .regular),
            .paragraphStyle: style, .foregroundColor: NSColor.labelColor
        ])
        title.addAttribute(.font, value: NSFont.systemFont(ofSize: 22, weight: .semibold),
                           range: NSRange(location: 0, length: amount.utf16.count))
        attributedTitle = title
    }
}

private final class WeeklyBar: NSView {
    var fraction = 0.0 { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.055).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 5, yRadius: 5).fill()
        guard fraction > 0 else { return }
        let fill = NSRect(x: 0, y: 0, width: bounds.width, height: bounds.height * fraction)
        weeklyCoral.setFill()
        NSBezierPath(roundedRect: fill, xRadius: 5, yRadius: 5).fill()
    }
}

private final class WeeklyDayColumn: NSStackView {
    let value: NSTextField
    let weekday: NSTextField
    let date: NSTextField
    let bar = WeeklyBar()

    init(index: Int) {
        value = weeklyLabel("value.\(index)", 13, .semibold)
        weekday = weeklyLabel("weekday.\(index)", 12, index == 6 ? .semibold : .regular)
        date = weeklyLabel("date.\(index)", 11, .regular, .secondaryLabelColor)
        super.init(frame: .zero)
        identifier = .init("week.day.\(index)")
        orientation = .vertical
        alignment = .centerX
        spacing = 3
        for item in [value, bar, weekday, date] {
            item.setAccessibilityElement(false)
            addArrangedSubview(item)
        }
        setCustomSpacing(7, after: value)
        setCustomSpacing(7, after: bar)
        bar.widthAnchor.constraint(equalToConstant: 36).isActive = true
        bar.heightAnchor.constraint(equalToConstant: 105).isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityChildren([])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }
}

final class WeeklyActivityView: WeeklyCard {
    private let period = weeklyLabel("period", 16, .semibold)
    private let metricTitle = weeklyLabel("metricTitle", 13, .semibold)
    private let explanation = weeklyLabel("description", 12, .regular, .secondaryLabelColor)
    private var selected = 0
    private var buttons: [WeeklyMetricButton] = []
    private let columns = (0..<7).map(WeeklyDayColumn.init)

    override init(store: WeeklyActivity = .shared, ru: Bool, now: @escaping () -> Date = Date.init) {
        super.init(store: store, ru: ru, now: now)
        addRow(weeklyRow([weeklySymbol("calendar"), period, NSView(), status]))
        for index in metrics.indices {
            let button = WeeklyMetricButton()
            button.identifier = .init("week.metric.\(index)")
            button.isBordered = false
            button.tag = index
            button.target = self
            button.action = #selector(choose)
            button.heightAnchor.constraint(equalToConstant: 67).isActive = true
            button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            button.setAccessibilityHelp(ru ? "Показать по дням" : "Show daily values")
            button.cell?.setAccessibilityHelp(button.accessibilityHelp())
            buttons.append(button)
        }
        addRow(weeklyRow(buttons, evenly: true))
        addRow(metricTitle)
        addRow(weeklyRow(columns, evenly: true))
        explanation.lineBreakMode = .byWordWrapping
        explanation.maximumNumberOfLines = 0
        addRow(explanation)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    @objc private func choose(_ sender: NSButton) {
        selected = sender.tag
        refresh()
    }

    fileprivate func focusMetric(_ index: Int) {
        guard buttons.indices.contains(index) else { return }
        window?.makeFirstResponder(buttons[index])
        buttons[index].performClick(nil)
    }

    fileprivate override func render(_ snapshot: WeeklyActivity.Snapshot, totals: [Int]) {
        let interval = DateIntervalFormatter()
        interval.locale = locale
        interval.dateStyle = .medium
        interval.timeStyle = .none
        if let first = snapshot.days.first, let last = snapshot.days.last {
            period.stringValue = interval.string(from: first.date, to: last.date)
        }
        for (index, button) in buttons.enumerated() {
            button.update(name: metrics[index].name,
                          amount: number(totals[index], unavailable: snapshot.unavailable, compact: true),
                          exact: number(totals[index], unavailable: snapshot.unavailable),
                          selected: index == selected)
        }
        let metric = metrics[selected]
        let subject = ru && metric.key == \.words ? "Надиктованные слова" : metric.name
        metricTitle.stringValue = subject + (ru ? " по дням" : " by day")
        explanation.stringValue = snapshot.unavailable
            ? (ru ? "Проверьте данные в разделе «Приватность»." : "Check weekly data in Privacy.")
            : metric.detail
        let values = snapshot.days.map { $0[keyPath: metric.key] }
        let peak = max(values.max() ?? 0, 1)
        let weekday = DateFormatter()
        weekday.locale = locale
        weekday.dateFormat = "EEE"
        let date = DateFormatter()
        date.locale = locale
        date.setLocalizedDateFormatFromTemplate("dMMM")
        for (index, day) in snapshot.days.enumerated() {
            let column = columns[index]
            column.weekday.stringValue = index == 6 ? (ru ? "Сегодня" : "Today") : weekday.string(from: day.date)
            column.date.stringValue = date.string(from: day.date)
            column.bar.fraction = snapshot.unavailable ? 0 : Double(values[index]) / Double(peak)
            column.value.stringValue = number(values[index], unavailable: snapshot.unavailable, compact: true)
            let exact = number(values[index], unavailable: snapshot.unavailable)
            let label = "\(column.weekday.stringValue), \(column.date.stringValue), \(metric.name), \(exact)"
            column.setAccessibilityLabel(label)
            column.toolTip = label
        }
    }
}

final class WeeklyPrivacyView: WeeklyCard {
    private let title = weeklyLabel("title", 13, .medium)
    private let explanation = weeklyLabel("description", 12, .regular, .secondaryLabelColor)
    private let enabled = NSSwitch()
    private let reset = NSButton()
    private let confirm = NSButton()
    private let cancel = NSButton()
    private var asking = false

    override init(store: WeeklyActivity = .shared, ru: Bool, now: @escaping () -> Date = Date.init) {
        super.init(store: store, ru: ru, now: now)
        let labels = NSStackView(views: [title, explanation])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 4
        explanation.lineBreakMode = .byWordWrapping
        explanation.maximumNumberOfLines = 0
        explanation.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
        enabled.identifier = .init("week.enabled")
        enabled.target = self
        enabled.action = #selector(toggle)
        enabled.weeklyAccessibilityLabel(ru ? "Собирать итоги недели" : "Track weekly activity")
        reset.title = ru ? "Очистить…" : "Clear…"
        cancel.title = ru ? "Отмена" : "Cancel"
        confirm.title = ru ? "Очистить" : "Clear"
        for (button, id) in [(reset, "reset"), (confirm, "confirm"), (cancel, "cancel")] {
            button.identifier = .init("week." + id)
            button.target = self
            button.action = #selector(clearAction)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.weeklyAccessibilityLabel(button.title)
        }
        reset.weeklyAccessibilityLabel(ru ? "Очистить итоги недели…" : "Clear weekly activity…")
        // A second click at the same position must cancel, never confirm the deletion.
        let controlsWidth = reset.intrinsicContentSize.width + 8 + enabled.intrinsicContentSize.width
        cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: controlsWidth).isActive = true
        confirm.hasDestructiveAction = true
        addRow(weeklyRow([labels, NSView(), reset, enabled, confirm, cancel]))
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    @objc private func toggle() {
        store.setEnabled(enabled.state == .on)
    }

    @objc private func clearAction(_ sender: NSButton) {
        if asking && sender === confirm { store.clear() }
        asking = sender === reset
        refresh()
        window?.recalculateKeyViewLoop()
        window?.makeFirstResponder(asking ? cancel : enabled)
    }

    fileprivate override func render(_ snapshot: WeeklyActivity.Snapshot, totals: [Int]) {
        title.stringValue = ru ? "Собирать итоги недели" : "Track weekly activity"
        enabled.state = snapshot.enabled ? .on : .off
        if asking {
            title.stringValue = ru ? "Очистить итоги за 7 дней?" : "Clear the last 7 days?"
            explanation.stringValue = ru ? "История и обучение сохранятся." : "History and learning data will be kept."
        } else if snapshot.unavailable {
            explanation.stringValue = ru ? "Данные недоступны. Можно очистить итоги и начать заново."
                                         : "Data unavailable. Clear weekly activity to start over."
        } else {
            explanation.stringValue = ru ? "Только числа за 7 дней на этом Mac, без текста и аудио."
                                         : "Only 7 days of counts on this Mac, without text or audio."
        }
        enabled.isHidden = asking
        reset.isHidden = asking
        confirm.isHidden = !asking
        cancel.isHidden = !asking
    }
}
