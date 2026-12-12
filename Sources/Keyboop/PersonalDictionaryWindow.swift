import AppKit

private func dictionaryMessage(_ error: Error, ru: Bool) -> String {
    switch error as? PersonalDictionary.Failure {
    case .duplicate:
        return ru ? "В этой области уже есть такое написание или произношение."
                  : "This spelling or pronunciation already exists in this scope."
    case .invalidTerm:
        return ru ? "Введите слово и выберите хотя бы один режим. До 128 символов в одной строке."
                  : "Enter a word and select at least one use. Up to 128 characters per field, on one line."
    case .changed:
        return ru ? "Другая копия Keyboop изменила словарь. Перезапустите приложение."
                  : "The dictionary changed outside this copy of Keyboop. Restart the app to reload it."
    case .unreadable:
        return ru ? "Не удалось прочитать словарь. Файл оставлен без изменений."
                  : "Couldn’t read the dictionary. The file hasn’t been changed."
    default:
        return ru ? "Не удалось сохранить словарь. Проверьте доступ к диску."
                  : "Couldn’t save the dictionary. Check disk access."
    }
}

private extension PersonalDictionary {
    var projectNames: [String] { Set(entries.map(\.project)).filter { !$0.isEmpty }.sorted() }
}

private func note(_ text: String) -> NSTextField {
    let label = NSTextField(wrappingLabelWithString: text)
    label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
    label.textColor = .secondaryLabelColor
    return label
}

private func install(_ stack: NSStackView, in window: NSWindow) {
    guard let content = window.contentView else { return }
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 14
    stack.translatesAutoresizingMaskIntoConstraints = false
    content.addSubview(stack)
    NSLayoutConstraint.activate([
        stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
        stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -20),
        stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
        stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -22)
    ] + stack.arrangedSubviews.map { $0.widthAnchor.constraint(equalTo: stack.widthAnchor) })
    window.recalculateKeyViewLoop()
}

final class DictionaryEditor: NSPanel {
    private let store: PersonalDictionary
    private let initial: PersonalTerm
    private let ru: Bool
    private var onSaved: ((PersonalTerm) -> Void)?
    private let heard = NSTextField()
    let spelling = NSTextField()
    private let application = NSComboBox()
    let project = NSComboBox()
    private let voice = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let suggest = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let protect = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private var appIDs = [String: String]()
    let errorLabel = note("")

    override var canBecomeKey: Bool { true }

    init(store: PersonalDictionary, term: PersonalTerm, selection: Bool, ru: Bool,
         onSaved: @escaping (PersonalTerm) -> Void) {
        self.store = store
        self.initial = term
        self.ru = ru
        self.onSaved = onSaved
        var style: NSWindow.StyleMask = [.titled, .closable]
        if selection { style.insert(.nonactivatingPanel) }
        super.init(contentRect: NSRect(x: 0, y: 0, width: 530, height: 372), styleMask: style, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        isExcludedFromWindowsMenu = true
        hidesOnDeactivate = false
        if selection {
            level = .floating
            collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        }
        title = selection ? (ru ? "Исправить и запомнить" : "Correct and Remember")
                          : (ru ? "Запись в словаре" : "Dictionary Entry")
        heard.stringValue = term.heard
        heard.isEditable = !selection
        heard.isSelectable = true
        heard.placeholderString = ru ? "Необязательно" : "Optional"
        spelling.stringValue = term.spelling
        spelling.placeholderString = ru ? "Например, TimeProgress" : "For example, TimeProgress"
        voice.title = ru ? "Использовать при диктовке" : "Use in dictation"
        suggest.title = ru ? "Предлагать при наборе" : "Suggest when typing"
        protect.title = ru ? "Защитить от автоисправлений" : "Protect from automatic corrections"
        voice.state = term.dictation ? .on : .off
        suggest.state = term.suggestions ? .on : .off
        protect.state = term.protection ? .on : .off
        let options = NSStackView(views: [voice, suggest, protect])
        options.orientation = .vertical
        options.alignment = .leading
        options.spacing = 8

        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier, let name = app.localizedName else { continue }
            appIDs["\(name)  ·  \(id)"] = id
        }
        let all = ru ? "Все приложения" : "All apps"
        application.addItems(withObjectValues: [all] + appIDs.keys.sorted())
        appIDs[all] = ""
        application.stringValue = appIDs.first { $0.value == term.bundleID }?.key ?? term.bundleID
        application.placeholderString = all
        application.toolTip = ru ? "Выберите приложение или введите его Bundle ID." : "Choose an app or enter its bundle ID."
        project.addItems(withObjectValues: store.projectNames)
        project.stringValue = term.project
        project.placeholderString = ru ? "Все проекты" : "All projects"
        project.toolTip = ru ? "Введите название нового проекта или выберите существующий." : "Type a new project name or choose an existing one."
        func label(_ text: String, _ field: NSView) -> NSTextField {
            field.setAccessibilityLabel(text)
            return NSTextField(labelWithString: text)
        }
        let heardTitle = selection ? (ru ? "Было" : "Original") : (ru ? "Как слышится" : "Pronunciation")
        let writtenTitle = selection ? (ru ? "Стало" : "Correction") : (ru ? "Написание" : "Spelling")
        let grid = NSGridView(views: [
            [label(heardTitle, heard), heard],
            [label(writtenTitle, spelling), spelling],
            [NSTextField(labelWithString: ru ? "Использование" : "Use for"), options],
            [label(ru ? "Приложение" : "Application", application), application],
            [label(ru ? "Проект" : "Project", project), project]
        ])
        grid.columnSpacing = 16
        grid.rowSpacing = 13
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 0).width = 113
        grid.column(at: 1).xPlacement = .fill
        grid.yPlacement = .center
        grid.cell(atColumnIndex: 0, rowIndex: 2).yPlacement = .top
        for field in [heard, spelling, application, project] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentHuggingPriority(.defaultLow, for: .horizontal)
            field.cell?.usesSingleLineMode = true
        }
        let help = note(ru
            ? "Оставьте проект пустым для общих слов. Новый проект появится в меню словаря после сохранения. Выберите его там, чтобы включить правила."
            : "Leave the project blank for shared words. After saving, select the new project in the dictionary to activate its rules.")
        errorLabel.textColor = .systemRed
        errorLabel.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
        let cancel = NSButton(title: ru ? "Отмена" : "Cancel", target: self, action: #selector(cancel(_:)))
        cancel.keyEquivalent = "\u{1b}"
        let commit = NSButton(title: selection ? (ru ? "Исправить и сохранить" : "Correct and Save") : (ru ? "Сохранить" : "Save"),
                              target: self, action: #selector(save(_:)))
        commit.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, commit])
        let root = NSStackView(views: [grid, help, errorLabel, buttons])
        install(root, in: self)
        root.setCustomSpacing(5, after: help)
        root.setCustomSpacing(5, after: errorLabel)
        initialFirstResponder = spelling
    }

    @objc func save(_ sender: Any?) {
        guard let callback = onSaved else { return }
        var entry = initial
        entry.heard = heard.stringValue
        entry.spelling = spelling.stringValue
        entry.dictation = voice.state == .on
        entry.suggestions = suggest.state == .on
        entry.protection = protect.state == .on
        entry.bundleID = appIDs[application.stringValue] ?? application.stringValue
        entry.project = project.stringValue
        do {
            try store.upsert(entry)
            guard let saved = store.entries.first(where: { $0.id == entry.id }) else { return }
            finish()
            callback(saved)
        } catch {
            errorLabel.stringValue = dictionaryMessage(error, ru: ru)
        }
    }

    @objc func cancel(_ sender: Any?) { finish() }

    private func finish() {
        onSaved = nil
        if let sheetParent { sheetParent.endSheet(self) } else { close() }
    }
}

final class PersonalDictionaryWindow: NSWindow, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    enum Source: Int, CaseIterable { case personal, voice, glossary, exceptions, learned }
    private let store: PersonalDictionary
    private let ru: Bool
    private let loadSource: (Source) -> [PersonalTerm]
    private var rows = [PersonalTerm]()
    private let hint = note("")
    private let empty = note("")
    let active = NSPopUpButton()
    let source = NSPopUpButton()
    let search = NSSearchField()
    let table = NSTableView()
    private let add = NSButton()
    private let edit = NSButton()
    private let remove = NSButton()
    private var currentSource: Source { Source(rawValue: source.indexOfSelectedItem) ?? .personal }
    private var selected: PersonalTerm? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    init(store: PersonalDictionary, ru: Bool, loadSource: @escaping (Source) -> [PersonalTerm]) {
        self.store = store
        self.ru = ru
        self.loadSource = loadSource
        super.init(contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
                   styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        contentMinSize = NSSize(width: 690, height: 410)
        title = ru ? "Персональный словарь" : "Personal Dictionary"
        let label = NSTextField(labelWithString: ru ? "Активный проект" : "Active project")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        active.target = self
        active.action = #selector(chooseProject(_:))
        active.setAccessibilityLabel(label.stringValue)
        active.widthAnchor.constraint(equalToConstant: 222).isActive = true
        let status = NSTextField(labelWithString: ru ? "Только на этом Mac" : "Only on this Mac")
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: 12)
        let top = NSStackView(views: [label, active, NSView(), status])

        source.addItems(withTitles: ru
            ? ["Мои слова", "Из словаря диктовки", "Из глоссария", "Из исключений раскладки", "Из обучения подсказок"]
            : ["My words", "From dictation", "From glossary", "From layout exceptions", "From learned suggestions"])
        source.target = self
        source.action = #selector(changeSource)
        source.setAccessibilityLabel(ru ? "Источник слов" : "Word source")
        search.placeholderString = ru ? "Найти слово, приложение или проект" : "Search words, apps or projects"
        search.delegate = self
        search.setAccessibilityLabel(search.placeholderString)
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let filters = NSStackView(views: [source, search])
        let headers = ru ? ["Написание", "Как слышится", "Где действует", "Режимы"] : ["Spelling", "Pronunciation", "Scope", "Uses"]
        for (i, header) in headers.enumerated() {
            let column = NSTableColumn(identifier: .init(String(i)))
            column.title = header
            column.minWidth = 78
            column.width = [150, 145, 191, 155][i]
            table.addTableColumn(column)
        }
        table.rowHeight = 30
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(editEntry)
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        empty.alignment = .center
        empty.font = .systemFont(ofSize: 13)
        empty.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(empty)
        NSLayoutConstraint.activate([
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 155),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.widthAnchor.constraint(equalTo: scroll.widthAnchor, constant: -80)
        ])
        add.title = ru ? "Добавить…" : "Add…"
        remove.title = ru ? "Удалить…" : "Delete…"
        for (button, action) in [(add, #selector(addEntry)), (edit, #selector(editEntry)), (remove, #selector(deleteEntry))] {
            button.bezelStyle = .rounded
            button.target = self
            button.action = action
        }
        add.keyEquivalent = "n"
        add.keyEquivalentModifierMask = [.command]
        hint.heightAnchor.constraint(greaterThanOrEqualToConstant: 28).isActive = true
        let bottom = NSStackView(views: [remove, NSView(), edit, add])
        install(NSStackView(views: [top, filters, scroll, hint, bottom]), in: self)
        initialFirstResponder = search
        reload()
        center()
    }

    @objc func chooseProject(_ sender: Any?) {
        let index = active.indexOfSelectedItem
        let projects = store.projectNames
        guard index == 0 || projects.indices.contains(index - 1) else { reload(); return }
        do {
            try store.selectProject(index == 0 ? "" : projects[index - 1])
            reload()
        } catch { showError(error) }
    }

    @objc private func changeSource() {
        search.stringValue = ""
        reload()
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    func reload() {
        let personal = currentSource == .personal
        let terms = personal ? store.entries : loadSource(currentSource)
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        rows = terms.filter { term in
            query.isEmpty || [term.spelling, term.heard, term.bundleID, term.project].contains { $0.localizedCaseInsensitiveContains(query) }
        }.sorted { $0.spelling.localizedStandardCompare($1.spelling) == .orderedAscending }
        let projects = store.projectNames
        active.removeAllItems()
        active.addItem(withTitle: ru ? "Только общие правила" : "Shared rules only")
        for name in projects { active.menu?.addItem(withTitle: name, action: nil, keyEquivalent: "") }
        active.selectItem(at: (projects.firstIndex(of: store.activeProject) ?? -1) + 1)
        active.isEnabled = !store.unreadable && !projects.isEmpty
        add.isEnabled = !store.unreadable
        edit.title = personal ? (ru ? "Изменить…" : "Edit…") : (ru ? "Взять за основу…" : "Use as Template…")
        hint.textColor = .secondaryLabelColor
        hint.stringValue = personal
            ? (ru ? "Здесь видны все записи. Выбранный проект дополняет общие правила. Подсказки работают, когда включено завершение слов."
                  : "All entries are shown. The active project adds to your shared rules. Suggestions require word completion to be on.")
            : (ru ? "Выберите запись и проверьте её настройки перед добавлением. Исходное правило продолжит работать отдельно."
                  : "Choose an entry and review its settings before adding it. The original rule will continue to work independently.")
        if store.unreadable {
            hint.stringValue = dictionaryMessage(PersonalDictionary.Failure.unreadable, ru: ru)
            hint.textColor = .systemRed
        }
        empty.stringValue = !query.isEmpty ? (ru ? "Ничего не найдено" : "No matches")
            : personal ? (ru ? "Добавьте первое слово или выберите источник в меню «Мои слова»." : "Add your first word or choose a source from the My words menu.")
            : (ru ? "В этом списке пока нет слов." : "This list has no words yet.")
        empty.isHidden = !rows.isEmpty
        table.deselectAll(nil)
        table.reloadData()
        refreshActions()
    }

    private func refreshActions() {
        edit.isEnabled = !store.unreadable && selected != nil
        remove.isEnabled = edit.isEnabled && currentSource == .personal
    }
    func tableViewSelectionDidChange(_ notification: Notification) { refreshActions() }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn?.identifier, rows.indices.contains(row) else { return nil }
        let entry = rows[row]
        let field = table.makeView(withIdentifier: column, owner: self) as? NSTextField ?? NSTextField(labelWithString: "")
        field.identifier = column
        field.lineBreakMode = .byTruncatingTail
        switch column.rawValue {
        case "0":
            field.font = .systemFont(ofSize: 13, weight: .medium)
            field.stringValue = entry.spelling
        case "1": field.stringValue = entry.heard.isEmpty ? "—" : entry.heard
        case "2":
            let scope = [entry.project, entry.bundleID].filter { !$0.isEmpty }
            field.stringValue = scope.isEmpty ? (ru ? "Везде" : "Everywhere") : scope.joined(separator: " · ")
        default:
            field.font = .systemFont(ofSize: 11)
            field.stringValue = [entry.dictation ? (ru ? "Голос" : "Voice") : nil,
                                 entry.suggestions ? (ru ? "Ввод" : "Typing") : nil,
                                 entry.protection ? (ru ? "Защита" : "Protect") : nil].compactMap { $0 }.joined(separator: " · ")
        }
        field.toolTip = field.stringValue
        return field
    }

    @objc private func addEntry() { present(PersonalTerm(spelling: "", project: store.activeProject)) }
    @objc private func editEntry() {
        guard var term = selected else { return }
        if currentSource != .personal { term.id = UUID(); term.project = store.activeProject }
        present(term)
    }

    private func present(_ term: PersonalTerm) {
        guard attachedSheet == nil, !store.unreadable else { return }
        let sheet = DictionaryEditor(store: store, term: term, selection: false, ru: ru) { [weak self] saved in
            guard let self else { return }
            self.source.selectItem(at: 0)
            self.changeSource()
            if let index = self.rows.firstIndex(where: { $0.id == saved.id }) {
                self.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
                self.table.scrollRowToVisible(index)
            }
        }
        beginSheet(sheet)
    }

    @objc private func deleteEntry() {
        guard currentSource == .personal, let term = selected else { return }
        let alert = NSAlert()
        alert.messageText = ru ? "Удалить «\(term.spelling)» из словаря?" : "Delete “\(term.spelling)” from the dictionary?"
        alert.addButton(withTitle: ru ? "Удалить" : "Delete").hasDestructiveAction = true
        alert.addButton(withTitle: ru ? "Отмена" : "Cancel")
        alert.beginSheetModal(for: self) { [weak self] result in
            guard result == .alertFirstButtonReturn, let self else { return }
            do { try self.store.remove(term.id); self.reload() } catch { self.showError(error) }
        }
    }

    private func showError(_ error: Error) {
        reload()
        hint.stringValue = dictionaryMessage(error, ru: ru)
        hint.textColor = .systemRed
    }
}
