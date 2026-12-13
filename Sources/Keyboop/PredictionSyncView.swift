import AppKit

final class PredictionSyncView: NSStackView {
    private let sync: PredictionSync
    private let folder = NSButton(title: L10n.t("sync.folder"), target: nil, action: nil)
    private let toggle = NSButton(title: "", target: nil, action: nil)
    private let now = NSButton(title: L10n.t("sync.now"), target: nil, action: nil)
    private let personal = NSButton(checkboxWithTitle: L10n.t("sync.personal"), target: nil, action: nil)
    private var categories = [LibraryCategory: NSButton]()
    private let status = WrappingLabel(string: "")
    private var minimumHeights = [(NSTextField, NSLayoutConstraint)]()

    // AppKit can report an intrinsic height one line short near a wrapping
    // boundary. Measure the actual cell at the final card width.
    private func addParagraph(_ label: WrappingLabel) {
        let height = label.heightAnchor.constraint(greaterThanOrEqualToConstant: 0)
        addFullWidthRow(label)
        height.isActive = true
        minimumHeights.append((label, height))
    }

    override func layout() {
        super.layout()
        for (label, height) in minimumHeights where label.bounds.width > 0 {
            let limit = NSRect(x: 0, y: 0, width: label.bounds.width, height: .greatestFiniteMagnitude)
            if let size = label.cell?.cellSize(forBounds: limit), height.constant != ceil(size.height) {
                height.constant = ceil(size.height)
            }
        }
    }

    private func title(_ category: LibraryCategory) -> String {
        let ru = L10n.current == .ru
        switch category {
        case .dictionary:
            return ru ? "Персональный словарь, проекты и приложения" : "Personal dictionary, projects and apps"
        case .snippets:
            return ru ? "Неприватные сниппеты и шаблоны без буфера обмена" : "Non-private snippets and templates without clipboard access"
        case .profiles:
            return ru ? "Профили диктовки для приложений без промптов" : "App dictation profiles without prompts"
        case .settings:
            return ru ? "Оформление диктовки, индикаторы и звуки" : "Dictation formatting, indicators and sounds"
        }
    }

    init(sync: PredictionSync = .shared) {
        self.sync = sync
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 8
        addParagraph(WrappingLabel(string: L10n.t("sync.help")))
        let ru = L10n.current == .ru
        let privacy = WrappingLabel(string: ru
            ? "Все, у кого есть доступ к папке, могут читать и менять файлы. Выберите доверенную папку и проверьте тексты на секреты."
            : "Anyone with access to the folder can read and change its files. Choose a trusted folder and check your text for secrets.")
        privacy.identifier = .init("sync.privacy")
        addParagraph(privacy)
        let actions = NSStackView(views: [folder, toggle, now])
        actions.spacing = 6
        addArrangedSubview(actions)
        let note = WrappingLabel(string: ru
            ? "Выберите категории на каждом Mac. Пауза оставляет файлы в папке. Если снять галочку, Keyboop удалит из папки файл этой категории, созданный на этом Mac. Уже полученные данные и облачные копии останутся."
            : "Select categories on each Mac. Pausing leaves files in place. Unchecking a category removes this Mac’s file from the folder. Imported data and cloud copies remain.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        addParagraph(note)
        for category in LibraryCategory.allCases {
            let box = NSButton(checkboxWithTitle: title(category), target: self, action: #selector(toggleCategory(_:)))
            box.identifier = .init("sync." + category.rawValue)
            box.setAccessibilityLabel(box.title)
            categories[category] = box
            addArrangedSubview(box)
        }
        addArrangedSubview(personal)
        let review = WrappingLabel(string: ru
            ? "Новые и изменённые сниппеты с другого Mac выключены. Проверьте их перед включением в «Автозамене»."
            : "New or changed snippets from another Mac arrive disabled. Review them before enabling them in Snippets.")
        review.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        addParagraph(review)
        addParagraph(status)
        for (id, control) in [("folder", folder), ("toggle", toggle), ("now", now), ("personal", personal)] {
            control.identifier = .init("sync." + id)
            control.setAccessibilityLabel(control.title)
        }
        status.identifier = .init("sync.status")
        status.setAccessibilityLabel(ru ? "Состояние синхронизации" : "Sync status")
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        folder.target = self; folder.action = #selector(choose)
        toggle.target = self; toggle.action = #selector(toggleSync)
        now.target = self; now.action = #selector(run)
        personal.target = self; personal.action = #selector(togglePersonal)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: PredictionSync.changed, object: nil)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    @objc private func choose() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = L10n.t("sync.connect")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            do { try self.sync.choose(url) }
            catch { self.status.stringValue = L10n.t("sync.retry") }
        }
    }

    @objc private func toggleSync() { sync.setEnabled(!sync.enabled) }
    @objc private func togglePersonal() { sync.setSharesPersonal(personal.state == .on) }
    @objc private func toggleCategory(_ sender: NSButton) {
        guard let category = categories.first(where: { $0.value === sender })?.key else { return }
        sync.setShares(category, sender.state == .on)
    }
    @objc private func run() { sync.syncNow() }

    @objc private func refresh() {
        let ru = L10n.current == .ru
        toggle.isHidden = sync.folderPath == nil || sync.needsReselection
        toggle.title = L10n.t(sync.enabled ? "sync.pause" : "sync.resume")
        toggle.setAccessibilityLabel(toggle.title)
        now.isHidden = (!sync.enabled || sync.needsReselection) && sync.status != "sync.withdrawalPending"
        now.isEnabled = sync.status != "sync.working"
        let mayEnable = sync.enabled && sync.libraryReady
        personal.isEnabled = mayEnable || sync.sharesPersonal
        personal.state = sync.sharesPersonal ? .on : .off
        for (category, button) in categories {
            button.isEnabled = mayEnable || sync.shares(category)
            button.state = sync.shares(category) ? .on : .off
        }
        var lines = [sync.folderPath].compactMap { $0 }
        if sync.libraryWithdrawalPending {
            lines.append(ru ? "Не все опубликованные файлы удалены. Подключите прежнюю папку, и Keyboop повторит попытку."
                         : "Some published files still need removal. Reconnect the original folder and Keyboop will retry.")
        } else if sync.waitingForSnippetEditor && sync.status == "sync.done" {
            lines.append(ru ? "Завершите редактирование сниппета. Обмен продолжится автоматически."
                         : "Finish editing your snippet. Sync will continue automatically.")
        } else if !sync.needsReselection { lines.append(L10n.t(sync.status)) }
        if sync.needsReselection {
            lines.append(ru ? "Папка изменилась. Выберите её заново и подтвердите категории."
                         : "The folder changed. Select it again and confirm your categories.")
        }
        if !sync.libraryConflicts.isEmpty {
            let names = LibraryCategory.allCases.filter(sync.libraryConflicts.contains).map(title)
            lines.append(ru ? "Есть одновременные правки. На каждом Mac осталась своя версия. Отредактируйте нужную запись ещё раз для обмена."
                         : "Both Macs edited the same item. Each kept its own version. Edit the desired version again to share it.")
            lines.append(contentsOf: names)
        }
        if sync.enabled, sync.sharesPersonal, !AppSettings.shared.personalPredictionEnabled {
            lines.append(L10n.t("sync.learningOff"))
        }
        if let last = sync.lastSuccess { lines.append(L10n.t("sync.last", last.formatted(date: .abbreviated, time: .shortened))) }
        status.stringValue = lines.joined(separator: "\n")
    }
}
