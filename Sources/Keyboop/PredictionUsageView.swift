import AppKit

final class PredictionUsageView: NSStackView {
    private let current = WrappingLabel(string: "")
    private let next = NSButton(title: L10n.t("usage.new"), target: nil, action: nil)
    private let comparison = NSPopUpButton(frame: .zero, pullsDown: false)
    private let compareRow = NSStackView()
    private let grid = NSGridView()
    private let detail = WrappingLabel(string: "")
    private let goal = WrappingLabel(string: "")
    private let breakdownTitle = NSTextField(labelWithString: L10n.t("usage.breakdown.title"))
    private let breakdownNote = WrappingLabel(string: "")
    private let taskTitle = NSTextField(labelWithString: L10n.t("usage.breakdown.byTask"))
    private let taskGrid = NSGridView()
    private let sourceTitle = NSTextField(labelWithString: L10n.t("usage.breakdown.bySource"))
    private let sourceGrid = NSGridView()
    private let store: PredictionUsageStore
    private var builds: [PredictionUsage.Build] = []
    private var snapshot: PredictionUsageStore.Snapshot?
    private var reading = false
    private var needsRead = false
    private var starting = false

    init(store: PredictionUsageStore = .shared) {
        self.store = store
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        next.identifier = .init("usage.new")
        next.toolTip = L10n.t("usage.newHelp")
        next.setAccessibilityHelp(next.toolTip)
        next.target = self
        next.action = #selector(beginMeasurement)
        addArrangedSubview(NSStackView(views: [current, next]))
        compareRow.addArrangedSubview(NSTextField(labelWithString: L10n.t("usage.compare")))
        compareRow.addArrangedSubview(comparison)
        comparison.target = self
        comparison.action = #selector(render)
        addArrangedSubview(compareRow)
        let headers = ["", "RU", "EN", L10n.t("usage.baseRU"), L10n.t("usage.baseEN")]
        grid.addRow(with: headers.map { NSTextField(labelWithString: $0) })
        for key in ["usage.shown", "usage.requests", "usage.cycles", "usage.accepted", "usage.rate",
                    "usage.undone", "usage.undoRate", "usage.saved", "usage.netRate", "usage.latency", "usage.p95"] {
            let label = NSTextField(labelWithString: L10n.t(key))
            let values = (0..<4).map { _ -> NSTextField in
                let field = NSTextField(labelWithString: "—")
                field.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
                return field
            }
            grid.addRow(with: [label] + values)
        }
        grid.columnSpacing = 12
        grid.rowSpacing = 4
        for col in 1..<5 { grid.column(at: col).xPlacement = .trailing }
        addArrangedSubview(grid)
        goal.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        addFullWidthRow(goal)
        detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detail.textColor = .secondaryLabelColor
        addFullWidthRow(detail)

        breakdownTitle.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        breakdownTitle.textColor = .labelColor
        breakdownTitle.identifier = .init("usage.breakdown.title")
        addArrangedSubview(breakdownTitle)
        breakdownNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        breakdownNote.textColor = .secondaryLabelColor
        breakdownNote.identifier = .init("usage.breakdown.note")
        addFullWidthRow(breakdownNote)

        taskTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        taskTitle.textColor = .secondaryLabelColor
        addArrangedSubview(taskTitle)
        taskGrid.columnSpacing = 12
        taskGrid.rowSpacing = 4
        taskGrid.identifier = .init("usage.breakdown.taskGrid")
        addArrangedSubview(taskGrid)

        sourceTitle.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        sourceTitle.textColor = .secondaryLabelColor
        addArrangedSubview(sourceTitle)
        sourceGrid.columnSpacing = 12
        sourceGrid.rowSpacing = 4
        sourceGrid.identifier = .init("usage.breakdown.sourceGrid")
        addArrangedSubview(sourceGrid)

        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: PredictionUsageStore.changed, object: nil)
        render()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { refresh() }
    }

    func reloadNow() {
        refresh()
    }

    private func title(_ build: PredictionUsage.Build) -> String {
        let name = "\(build.version) · \(build.binary.prefix(8)) · #\(build.number)"
        guard let snapshot, case let .available(period) = snapshot.breakdown(for: build.id),
              let config = period.experimentConfig else { return name }
        return [name, config.experimentID, config.policyMode, config.modelCategory.rawValue]
            .compactMap { $0 }.joined(separator: " · ")
    }

    @objc private func beginMeasurement() {
        guard !starting else { return }
        starting = true
        next.isEnabled = false
        store.beginMeasurement { [weak self] started in
            guard let self else { return }
            self.starting = false
            if !started {
                self.detail.stringValue = L10n.t("usage.startError")
                self.next.isEnabled = self.store.active(in: self.builds).hasShows
            }
        }
    }

    @objc private func refresh() {
        guard window != nil else { return }
        if reading { needsRead = true; return }
        reading = true
        store.loadSnapshot { [weak self] result in
            guard let self else { return }
            self.reading = false
            switch result {
            case let .success(loaded):
                let saved = loaded.builds
                let previous = self.store.active(in: self.builds)
                let live = self.store.active(in: saved)
                self.builds = saved
                self.snapshot = loaded
                let selected = live.id != previous.id && previous.hasShows
                    ? previous.id : self.comparison.selectedItem?.representedObject as? String
                let alternatives = saved.filter { $0.id != live.id && $0.hasShows }
                if alternatives.map(\.id) != self.comparison.itemArray.compactMap({ $0.representedObject as? String }) {
                    self.comparison.removeAllItems()
                    for build in alternatives {
                        self.comparison.addItem(withTitle: self.title(build))
                        self.comparison.lastItem?.representedObject = build.id
                    }
                    if let selected, let index = alternatives.firstIndex(where: { $0.id == selected }) {
                        self.comparison.selectItem(at: index)
                    }
                }
                self.render()
            case .failure:
                self.next.isEnabled = false
                self.detail.stringValue = L10n.t("usage.readError")
            }
            if self.needsRead { self.needsRead = false; self.refresh() }
        }
    }

    @objc private func render() {
        let live = store.active(in: builds)
        next.isEnabled = !starting && live.hasShows
        current.stringValue = L10n.t("usage.current", title(live))
        let baseline = builds.first { $0.id == comparison.selectedItem?.representedObject as? String }
        detail.stringValue = L10n.t("usage.detail") + (baseline == nil ? "" : "\n" + L10n.t("usage.criteria"))
        goal.isHidden = baseline == nil
        if let baseline {
            let results = PredictionUsage.Language.allCases.map { language in
                let met = live[language].meetsPilotGoal(comparedTo: baseline[language])
                let key = met.map { $0 ? "usage.met" : "usage.missed" } ?? "usage.more"
                return language.rawValue.uppercased() + " · " + L10n.t(key)
            }
            goal.stringValue = ([L10n.t("usage.pilot")] + results).joined(separator: "     ")
        }
        compareRow.isHidden = baseline == nil
        grid.column(at: 3).isHidden = baseline == nil
        grid.column(at: 4).isHidden = baseline == nil
        let columns = [live.ru, live.en] + (baseline.map { [$0.ru, $0.en] } ?? [])
        for (index, counts) in columns.enumerated() {
            let rate = counts.acceptancePercent.map { String(format: "%.1f%%", $0) } ?? "—"
            let undo = counts.undoPercent.map { String(format: "%.1f%%", $0) } ?? "—"
            let net = counts.netPerHundred.map { String(format: "%.1f", $0) } ?? "—"
            let latency = counts.meanMS.map { String(format: "%.0f", $0) } ?? "—"
            let p95 = counts.p95MS.map { $0 > PredictionUsage.Counts.maxLatencyMS
                ? ">\(PredictionUsage.Counts.maxLatencyMS)" : String($0) } ?? "—"
            let values = [String(counts.shown), String(counts.requests ?? 0), String(counts.cycles ?? 0),
                          String(counts.accepted), rate, String(counts.undone), undo, String(counts.saved),
                          net, latency, p95]
            for (row, value) in values.enumerated() {
                (grid.cell(atColumnIndex: index + 1, rowIndex: row + 1).contentView as? NSTextField)?.stringValue = value
            }
        }
        renderBreakdown(live: live, baseline: baseline)
    }

    private func renderBreakdown(live: PredictionUsage.Build, baseline: PredictionUsage.Build?) {
        let status = snapshot?.breakdown(for: live.id) ?? .unavailable
        let baseUnavailable: Bool
        if let baseline, let snapshot {
            if case .unavailable = snapshot.breakdown(for: baseline.id) { baseUnavailable = true }
            else { baseUnavailable = false }
        } else {
            baseUnavailable = false
        }

        let breakdown: PredictionTelemetry.PeriodBreakdown?
        var notes: [String] = []
        switch status {
        case .unavailable:
            breakdown = nil
            notes.append(L10n.t("usage.breakdown.unavailable"))
        case .corrupted:
            breakdown = nil
            notes.append(L10n.t("usage.breakdown.corrupted"))
        case let .incomplete(period):
            breakdown = period
            notes.append(L10n.t("usage.breakdown.incomplete"))
        case let .available(period):
            breakdown = period
            if period.slices.isEmpty {
                notes.append(L10n.t("usage.breakdown.empty"))
            }
        }
        if baseUnavailable {
            notes.append(L10n.t("usage.breakdown.baseUnavailable"))
        }

        breakdownNote.stringValue = notes.joined(separator: "\n")
        breakdownNote.isHidden = notes.isEmpty

        guard let breakdown, !breakdown.slices.isEmpty else {
            taskTitle.isHidden = true
            taskGrid.isHidden = true
            sourceTitle.isHidden = true
            sourceGrid.isHidden = true
            clearGrid(taskGrid)
            clearGrid(sourceGrid)
            return
        }

        let taskRows = breakdown.summaryByTask().filter { $0.task != .infill || $0.metrics.shown > 0 || $0.metrics.totalOutcomes > 0 }
        let sourceRows = breakdown.summaryBySource()

        taskTitle.isHidden = taskRows.isEmpty
        taskGrid.isHidden = taskRows.isEmpty
        rebuildGrid(taskGrid,
                    headers: [L10n.t("usage.breakdown.task"), L10n.t("usage.breakdown.sample"),
                              L10n.t("usage.accepted"), L10n.t("usage.breakdown.net"),
                              L10n.t("usage.p95"), L10n.t("usage.breakdown.late")],
                    rows: taskRows.map { row in
                        let sample = row.metrics.shown > 0 ? row.metrics.shown : row.metrics.totalOutcomes
                        let p95 = row.metrics.keyToFirstShow.p95MS.map {
                            $0 > PredictionTelemetry.LatencyHistogram.maxMS
                                ? ">\(PredictionTelemetry.LatencyHistogram.maxMS)" : String($0)
                        } ?? "—"
                        let late = row.metrics.latePercent.map { String(format: "%.1f%%", $0) } ?? "—"
                        return [
                            L10n.t("usage.task." + row.task.rawValue),
                            "n=\(sample)",
                            String(row.metrics.accepted),
                            String(row.metrics.netSaved),
                            p95,
                            late
                        ]
                    })

        sourceTitle.isHidden = sourceRows.isEmpty
        sourceGrid.isHidden = sourceRows.isEmpty
        rebuildGrid(sourceGrid,
                    headers: [L10n.t("usage.breakdown.source"), L10n.t("usage.breakdown.sample"),
                              L10n.t("usage.accepted"), L10n.t("usage.breakdown.net"),
                              L10n.t("usage.p95")],
                    rows: sourceRows.map { row in
                        let sample = max(row.metrics.shown, row.metrics.accepted)
                        let p95 = row.metrics.keyToFirstShow.p95MS.map {
                            $0 > PredictionTelemetry.LatencyHistogram.maxMS
                                ? ">\(PredictionTelemetry.LatencyHistogram.maxMS)" : String($0)
                        } ?? "—"
                        return [
                            L10n.t("usage.source." + row.source.rawValue),
                            "n=\(sample)",
                            String(row.metrics.accepted),
                            String(row.metrics.netSaved),
                            p95
                        ]
                    })
    }

    private func clearGrid(_ target: NSGridView) {
        while target.numberOfRows > 0 {
            target.removeRow(at: target.numberOfRows - 1)
        }
    }

    private func rebuildGrid(_ target: NSGridView, headers: [String], rows: [[String]]) {
        clearGrid(target)
        guard !rows.isEmpty else { return }
        let headerFields = headers.map { title -> NSTextField in
            let field = NSTextField(labelWithString: title)
            field.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
            field.textColor = .secondaryLabelColor
            return field
        }
        target.addRow(with: headerFields)
        for row in rows {
            let cells = row.enumerated().map { col, text -> NSTextField in
                let field = NSTextField(labelWithString: text)
                field.textColor = .labelColor
                field.font = col == 0
                    ? .systemFont(ofSize: NSFont.smallSystemFontSize)
                    : .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
                return field
            }
            target.addRow(with: cells)
        }
        for col in 1..<target.numberOfColumns {
            target.column(at: col).xPlacement = .trailing
        }
    }
}
