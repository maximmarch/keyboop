import ApplicationServices
import AppKit
import Carbon

// MARK: - Что стоит слева от каретки (задача 187)

/// Что находится непосредственно СЛЕВА от точки ввода.
enum CaretLeft {
    /// Буква: каретка внутри слова или сразу за ним. Одиночную букву тут трогать нельзя.
    case letter
    /// Пробел, знак препинания или самое начало поля: слева слова нет, конверсия безопасна.
    case boundary
    /// Accessibility не ответил (Electron, web, запрет доступа, таймаут). Ведём себя осторожно.
    case unknown
}

enum SelectionText {
    /// Спросить у системы, что слева от каретки. ⚠️ ТОЛЬКО В ФОНЕ И ТОЛЬКО ЗАРАНЕЕ.
    ///
    /// Зачем это вообще (задача 187, наблюдение автора 22.08.2026). После прыжка каретки мы не трогаем
    /// первую одиночную букву: слева на экране может стоять целое слово, которого мы не видим, и
    /// «починив» букву внутри него, мы отменяем правку, которую человек только что сделал руками
    /// (его же баг 02.08). Но правило слепое: в пустом поле оно тоже молчит, хотя там чинить безопасно.
    /// Этот запрос превращает догадку в наблюдение.
    ///
    /// ⚠️ ПОЧЕМУ ЗАРАНЕЕ, А НЕ В МОМЕНТ РЕШЕНИЯ. Решение принимается на границе слова, в главном
    /// потоке, где живёт runloop нашего перехватчика. Обращение к Accessibility оттуда может занять
    /// десятки миллисекунд, а система убивает перехватчик, если колбэк не уложился в срок. У проекта
    /// уже есть шрам ровно этого рода: вызов за разрешением из горячего пути заморозил ВЕСЬ ввод в
    /// системе. Поэтому спрашиваем в момент КЛИКА, в фоне, и к границе слова ответ уже лежит готовым.
    ///
    /// ⚠️ Таймаут обязателен: неотвечающее приложение (зависший Electron) иначе держит наш фоновый
    /// поток минутами, и ответ приходит к чужому уже клику.
    static func caretLeftAsync(_ done: @escaping (CaretLeft) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            done(caretLeftBlocking())
        }
    }

    /// Синхронная часть. Отдельно — чтобы её можно было позвать из стенда.
    static func caretLeftBlocking() -> CaretLeft {
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(sys, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let raw = focused, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return .unknown }
        let element = raw as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.25)

        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rv = rangeRef, CFGetTypeID(rv) == AXValueGetTypeID() else { return .unknown }
        var range = CFRange()
        guard AXValueGetValue(rv as! AXValue, .cfRange, &range) else { return .unknown }
        // Каретка в самом начале поля: слева заведомо ничего нет.
        if range.location <= 0 { return .boundary }

        var before = CFRange(location: range.location - 1, length: 1)
        guard let arg = AXValueCreate(.cfRange, &before) else { return .unknown }
        var strRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
                element, kAXStringForRangeParameterizedAttribute as CFString, arg, &strRef) == .success,
              let ch = (strRef as? String)?.first else { return .unknown }
        return ch.isLetter ? .letter : .boundary
    }
}

extension SelectionText {
    /// Identity of a selection that will survive a background operation and a preview.
    /// Revalidate the field, range and text before writing, even if the same app is still open.
    struct CorrectionTarget {
        let text: String
        fileprivate let pid: pid_t
        fileprivate let element: AXUIElement
        fileprivate let range: CFTypeRef
        fileprivate let context: CorrectionContext

        func isCurrent() -> Bool {
            SelectionText.checkedSelection(in: pid, matching: self) != nil
        }

        func replace(with replacement: String) -> Bool {
            replace(with: replacement, permitted: { true })
        }

        func replace(with replacement: String, permitted: () -> Bool) -> Bool {
            // Browser privacy and the front application can change during AX IPC.
            guard isCurrent(), permitted(), !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return false }
            return SelectionText.write(element, replacement, over: range)
        }
    }

    /// A tabbed editor can keep the very same native text view for multiple documents.
    /// Missing optional metadata is stable only if the app actually reports it missing.
    fileprivate struct CorrectionContext {
        private let window: AXUIElement?
        private let fieldDocument: String?
        private let document: String?
        private let title: String?

        init?(_ field: AXUIElement) {
            var failed = false
            func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
                var value: CFTypeRef?
                switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
                case .success: return value
                case .noValue, .attributeUnsupported: return nil
                default: failed = true; return nil
                }
            }
            fieldDocument = read(field, kAXDocumentAttribute) as? String
            if let value = read(field, kAXWindowAttribute) {
                guard CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
                let owner = value as! AXUIElement
                AXUIElementSetMessagingTimeout(owner, 0.08)
                window = owner
                document = read(owner, kAXDocumentAttribute) as? String
                title = read(owner, kAXTitleAttribute) as? String
            } else {
                window = nil
                document = nil
                title = nil
            }
            if failed { return nil }
        }

        func matches(_ other: Self) -> Bool {
            guard fieldDocument == other.fieldDocument, document == other.document, title == other.title else { return false }
            switch (window, other.window) {
            case (.none, .none): return true
            case let (a?, b?): return CFEqual(a, b)
            default: return false
            }
        }
    }

    static func correctionTarget(in pid: pid_t) -> CorrectionTarget? {
        checkedSelection(in: pid, matching: nil)
    }

    private static func checkedSelection(in pid: pid_t, matching original: CorrectionTarget?) -> CorrectionTarget? {
        // Reject a different field or document before asking it for any selected text.
        guard let element = focusedTypingElement(in: pid, requireSystemFocus: true),
              original.map({ CFEqual($0.element, element) }) ?? true,
              let context = CorrectionContext(element),
              original?.context.matches(context) ?? true else { return nil }
        if original == nil {
            let owner = ownerApp(of: element)
            guard !isGecko(bundleID: owner.bid, bundleURL: owner.url) else { return nil }
        }
        var writable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXSelectedTextAttribute as CFString, &writable) == .success,
              writable.boolValue, let range = selectionRange(in: element),
              original.map({ CFEqual($0.range, range) }) ?? true,
              let text = selectedText(in: element), !text.isEmpty,
              characterRange(range).map({ $0.length == text.utf16.count }) ?? true,
              original.map({ $0.text.utf16.elementsEqual(text.utf16) }) ?? true else { return nil }
        // AX exposes range and content separately. Confirm the pair is stable across
        // those reads, including for an identical range whose contents were replaced.
        guard let focused = focusedTypingElement(in: pid, requireSystemFocus: true), CFEqual(element, focused),
              let latest = CorrectionContext(element), context.matches(latest),
              let current = selectionRange(in: element), CFEqual(range, current),
              let confirmed = selectedText(in: element), text.utf16.elementsEqual(confirmed.utf16),
              !IsSecureEventInputEnabled() else { return nil }
        return CorrectionTarget(text: text, pid: pid, element: element, range: range, context: context)
    }

    private static func characterRange(_ value: CFTypeRef) -> CFRange? {
        var span = CFRange()
        guard CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &span),
              span.location >= 0, span.length > 0, span.location <= Int.max - span.length else { return nil }
        return span
    }

    private static func selectionRange(in element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) {
        case .success:
            guard let value, characterRange(value) != nil else { return nil }
            return value
        case .attributeUnsupported, .noValue:
            return typingAttribute(element, "AXSelectedTextMarkerRange")
        default: return nil
        }
    }

    private static func selectedText(in element: AXUIElement) -> String? {
        var subrole: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole)
        guard (status == .success && subrole is String) || status == .attributeUnsupported || status == .noValue,
              subrole as? String != kAXSecureTextFieldSubrole as String, !IsSecureEventInputEnabled() else { return nil }
        var sel: CFTypeRef?
        let sErr = AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &sel)
        if sErr == .noValue { return "" } // some editors collapse the selection after a write
        return sErr == .success ? sel as? String : nil
    }

    /// Известные программы на Gecko. Форки с незнакомым id ловит проверка XUL в `isGecko`.
    static let geckoBundleIDs: Set<String> = [
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "org.mozilla.thunderbird", "org.mozilla.seamonkey", "org.torproject.torbrowser",
        "net.mullvad.mullvadbrowser", "io.gitlab.librewolf-community", "app.zen-browser.zen",
        "net.waterfox.waterfox", "one.ablaze.floorp", "eu.betterbird.Betterbird",
    ]

    /// ⚠️ ТОЛЬКО ТОЧНОЕ СОВПАДЕНИЕ, БЕЗ ПРЕФИКСА `org.mozilla.` (ревью, 26.09.2026). Префикс ловил и
    /// программы Mozilla НЕ на Gecko: Firefox для iOS на Mac с Apple Silicon (`org.mozilla.ios.*`,
    /// это WebKit) и Mozilla VPN (Qt). У них AX-запись работает, а префикс перевёл бы их на печать и
    /// отказ для многострочного, то есть поменял бы то, что работает. Настоящий Gecko с незнакомым
    /// id ловит проверка XUL: libxul это и есть движок, без неё Gecko не запустится. Ошибись путь,
    /// мы просто останемся на прежней AX-записи, то есть на сегодняшнем поведении.
    static func isGeckoBundleID(_ bid: String) -> Bool {
        geckoBundleIDs.contains(bid)
    }

    /// Gecko по bundle id, а для незнакомого id по факту: лежит ли в пакете библиотека движка
    /// `Contents/MacOS/XUL`. ⚠️ Путь к XUL на живом Firefox.app не сверен (на машине разработки его
    /// нет), поэтому это только ДОБАВКА к списку: ошибись он, список всё равно ловит основные
    /// программы, а ложное срабатывание стоит двух вещей: однострочное пишем печатью, как в
    /// Electron, а от многострочного отказываемся.
    /// Кэш по bundle id, как у `Engine.isElectronApp`: файловая система один раз на приложение.
    private static var geckoCache: [String: Bool] = [:]
    static func isGecko(bundleID bid: String, bundleURL: URL?) -> Bool {
        if isGeckoBundleID(bid) { return true }
        if !bid.isEmpty, let cached = geckoCache[bid] { return cached }
        guard let url = bundleURL else { return false }   // без пакета не кэшируем: спросим ещё раз
        let found = FileManager.default.fileExists(atPath: url.appendingPathComponent("Contents/MacOS/XUL").path)
        if !bid.isEmpty { geckoCache[bid] = found }
        return found
    }

    /// Чьё это поле. Спрашиваем у самого элемента, а не у переднего приложения: запись через AX
    /// уйдёт именно владельцу элемента. Не вышло — переднее приложение, как раньше в логе.
    private static func ownerApp(of element: AXUIElement) -> (bid: String, url: URL?) {
        var pid: pid_t = 0
        if AXUIElementGetPid(element, &pid) == .success, pid > 0,
           let app = NSRunningApplication(processIdentifier: pid), let bid = app.bundleIdentifier {
            return (bid, app.bundleURL)
        }
        // ⚠️ Пакет берём, только если он того же приложения: при открытом Spotlight
        // `frontmostBundleID` отвечает за Spotlight, а `frontmostApplication` за программу под ним,
        // и кэш Gecko записал бы Spotlight движком чужого пакета.
        let bid = Engine.frontmostBundleID()
        let front = NSWorkspace.shared.frontmostApplication
        return (bid, front?.bundleIdentifier == bid ? front?.bundleURL : nil)
    }

    private static func write(_ element: AXUIElement, _ replacement: String, over selection: CFTypeRef) -> Bool {
        guard AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                          replacement as CFTypeRef) == .success,
              !IsSecureEventInputEnabled(), let current = selectedText(in: element) else { return false }
        if !current.isEmpty { return current.utf16.elementsEqual(replacement.utf16) }
        // AppKit normally collapses the selection. Verify the actual inserted span
        // without moving the caret, retrying the write or reading an entire large document.
        let count = replacement.utf16.count
        guard !IsSecureEventInputEnabled(), let before = characterRange(selection),
              before.location <= Int.max - count,
              let caret = typingSelection(in: element), caret.length == 0, caret.location == before.location + count,
              let inserted = typingText(in: element, range: NSRange(location: before.location, length: count),
                                        requireKnownSize: true) else { return false }
        return inserted.utf16.elementsEqual(replacement.utf16)
    }

    /// A bounded snapshot at a collapsed caret. Auto-proofreading uses only editors with
    /// native AX range and selected-text setters.
    struct TypingTarget {
        let text: String
        fileprivate let field: TypingField
        fileprivate let range: NSRange

        func isCurrent() -> Bool {
            guard let current = SelectionText.typingField(in: field.pid) else { return false }
            return CFEqual(field.element, current.element) && field.position == current.position
                && field.length == current.length
                && field.before.utf16.elementsEqual(current.before.utf16)
                && field.after.utf16.elementsEqual(current.after.utf16)
        }

        func replace(_ edit: SageCorrectionText.TypingEdit) -> Bool {
            guard isCurrent() else { return false }
            return edit.apply(to: text, startingAt: range.location, in: field)
        }
    }

    fileprivate struct TypingField: SageTypingEditor {
        let pid: pid_t
        let element: AXUIElement
        let position: Int
        let length: Int
        let before: String
        let after: String

        var isFocused: Bool {
            SelectionText.focusedTypingElement(in: pid).map { CFEqual($0, element) } == true
        }

        var selection: NSRange? { SelectionText.typingSelection(in: element) }

        func select(_ range: NSRange) -> Bool {
            SelectionText.setTypingSelection(range, in: element)
        }

        func text(in range: NSRange) -> String? {
            SelectionText.typingText(in: element, range: range)
        }

        func replaceSelection(with text: String) -> Bool {
            AXUIElementSetAttributeValue(element, kAXSelectedTextAttribute as CFString,
                                         text as CFTypeRef) == .success
        }

        func collapseSelection() {
            _ = TextReplacer.postSuggestionRightArrow(to: pid)
        }
    }

    static func typingTarget(in pid: pid_t, afterTyping key: Character) -> TypingTarget? {
        guard let field = typingField(in: pid), let last = field.before.last,
              last == key || (key == " " && last.isWhitespace && !last.isNewline),
              field.after.isEmpty || field.after.first?.isNewline == true,
              let local = SageCorrectionText.typingRange(before: field.before,
                                                         startsAtFieldStart: field.position == field.before.utf16.count) else { return nil }
        let start = field.position - field.before.utf16.count + local.location
        return TypingTarget(text: (field.before as NSString).substring(with: local), field: field,
                            range: NSRange(location: start, length: local.length))
    }

    private static func typingField(in pid: pid_t) -> TypingField? {
        guard let element = focusedTypingElement(in: pid),
              typingAttribute(element, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole as String,
              typingAttribute(element, kAXEnabledAttribute) as? Bool != false,
              let selected = typingSelection(in: element), selected.length == 0, selected.location > 0 else { return nil }
        let owner = ownerApp(of: element)
        guard !isGecko(bundleID: owner.bid, bundleURL: owner.url) else { return nil }
        for name in [kAXSelectedTextRangeAttribute, kAXSelectedTextAttribute] {
            var writable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(element, name as CFString, &writable) == .success,
                  writable.boolValue else { return nil }
        }

        let start = max(0, selected.location - SageCorrectionText.typingWindowLength)
        let left = NSRange(location: start, length: selected.location - start)
        if let length = typingAttribute(element, kAXNumberOfCharactersAttribute) as? Int, length >= selected.location,
           let before = typingText(in: element, range: left),
           let after = typingText(in: element, range: NSRange(location: selected.location,
                                                              length: min(16, length - selected.location))) {
            return TypingField(pid: pid, element: element, position: selected.location, length: length,
                               before: before, after: after)
        }
        guard let value = typingAttribute(element, kAXValueAttribute) as? NSString,
              value.length <= 16_384, value.length >= selected.location else { return nil }
        return TypingField(pid: pid, element: element, position: selected.location, length: value.length,
                           before: value.substring(with: left),
                           after: value.substring(with: NSRange(location: selected.location,
                                                                length: min(16, value.length - selected.location))))
    }

    private static func focusedTypingElement(in pid: pid_t, requireSystemFocus: Bool = false) -> AXUIElement? {
        guard !IsSecureEventInputEnabled(), pid != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        var focus = typingAttribute(system, kAXFocusedUIElementAttribute)
        if focus == nil, !requireSystemFocus {
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.08)
            focus = typingAttribute(app, kAXFocusedUIElementAttribute)
        }
        guard let focus, CFGetTypeID(focus) == AXUIElementGetTypeID() else { return nil }
        let element = focus as! AXUIElement
        var owner: pid_t = 0
        guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.08)
        let role = typingAttribute(element, kAXRoleAttribute) as? String
        guard (!requireSystemFocus || role != nil), role != kAXSecureTextFieldSubrole as String else { return nil }
        return element
    }

    private static func typingAttribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func typingSelection(in element: AXUIElement) -> NSRange? {
        var range = CFRange()
        guard let value = typingAttribute(element, kAXSelectedTextRangeAttribute),
              CFGetTypeID(value) == AXValueGetTypeID(),
              AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 else { return nil }
        return NSRange(location: range.location, length: range.length)
    }

    private static func setTypingSelection(_ range: NSRange, in element: AXUIElement) -> Bool {
        var selection = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &selection) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success
    }

    private static func typingText(in element: AXUIElement, range: NSRange, requireKnownSize: Bool = false) -> String? {
        guard range.length > 0 else { return "" }
        var parameter = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &parameter) else { return nil }
        var result: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString,
                                                      value, &result) == .success, let text = result as? String,
           text.utf16.count == range.length {
            return text
        }
        if requireKnownSize {
            guard let size = typingAttribute(element, kAXNumberOfCharactersAttribute) as? Int,
                  size <= 16_384, NSMaxRange(range) <= size else { return nil }
        }
        guard let full = typingAttribute(element, kAXValueAttribute) as? NSString,
              full.length <= 16_384, NSMaxRange(range) <= full.length else { return nil }
        return full.substring(with: range)
    }
}
