import Foundation
import CoreGraphics
import Carbon
import AppKit   // замена в НАШЕМ собственном поле ввода идёт через AppKit (см. replaceInOwnField)

/// Маркер «это наша синтетика» в поле `.eventSourceUserData` каждого синтетического события.
/// EventTap фильтрует наши события ПО ЭТОМУ МАРКЕРУ (а не по временно́му флагу muted) → различение
/// «наше/чужое» становится свойством СОБЫТИЯ, а не тайминга. Раньше единственным барьером был muted,
/// который в окне постинга+дренажа РОНЯЛ реальные нажатия быстрого набора (буфер↔экран рассинхрон →
/// «иногда не переключается», «gпривет»). (Аудит 15.06, корни №1/№2.)
///
/// СЛУЧАЙНЫЙ per-launch (security-аудит L3, 01.07): раньше был хардкод `0x4B42_4F50` — открытая
/// константа, которую со-резидентный вредонос мог подставить в `.eventSourceUserData` своих
/// инжектов, чтобы Keyboop их пропускал (обход авто-коррекции, self-DoS). Непредсказуемый ключ,
/// заново на каждый запуск процесса, это исключает. Ненулевой (0 = обычное значение реальных событий).
let kbSyntheticMarker: Int64 = {
    var v: Int64 = 0
    while v == 0 { v = Int64.random(in: .min ... .max) }
    return v
}()

/// Метка события-ПУСТЫШКИ паузной правки (#19). Отдельная от `kbSyntheticMarker`, потому что смысл
/// противоположный: печатающую синтетику тап пропускает НАСКВОЗЬ, а пустышку — ГЛОТАЕТ и выполняет
/// по ней замену. Одна метка на оба смысла означала бы, что любое наше событие может быть принято
/// за команду «чини сейчас».
///
/// ⚠️ Тип события — именно keyDown (28.07). Первая версия слала `flagsChanged` с текущими флагами,
/// и она НЕ ДОХОДИЛА: flagsChanged описывает ПЕРЕХОД состояния модификаторов, а событие «состояние
/// не изменилось» система отбрасывает как no-op. В логе было 53 срабатывания inline-пути и ровно
/// НОЛЬ паузных. keyDown доходит гарантированно — на нём же работает вся синтетика замены.
/// virtualKey 255 не назначен ни на что и без keyboardSetUnicodeString не печатает ничего, поэтому
/// даже утечка (тап умер между постингом и доставкой) безвредна. Пары keyUp мы не шлём вовсе, так
/// что глотание пустышки инвариант парности не затрагивает.
let kbPauseFixMarker: Int64 = {
    var v: Int64 = 0
    while v == 0 || v == kbSyntheticMarker { v = Int64.random(in: .min ... .max) }
    return v
}()

/// Замена текста БЕЗ буфера обмена: синтетические Backspace + печать Unicode напрямую
/// через `keyboardSetUnicodeString` (минуя раскладку). Краеугольный принцип Keyboop.
enum TextReplacer {
    /// Remote desktop clients do not reliably preserve the Unicode payload of synthetic
    /// keyboard events. For them replacement text must be sent as physical key presses.
    private static let remoteDesktopBundleIDs: Set<String> = [
        "com.apple.screensharing",
        "com.realvnc.vncviewer",
        "com.teamviewer.teamviewer",
        "com.philandro.anydesk",
        "com.carriez.rustdesk",
        "com.microsoft.rdc.macos",
        "com.microsoft.rdc.mac",
        "com.vmware.horizon",
        "com.vmware.remotemks",
    ]

    /// VMware Horizon launches published apps as proxy processes with dynamic bundle IDs
    /// (`com.vmware.proxyApp.<uuid>.<id>`), and Citrix uses `com.citrix.*` (Issue #28).
    private static let remoteDesktopBundlePrefixes: [String] = [
        "com.vmware.proxyapp.",
        "com.citrix.",
    ]

    static func isRemoteDesktopBundleID(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        if remoteDesktopBundleIDs.contains(lower) { return true }
        return remoteDesktopBundlePrefixes.contains { lower.hasPrefix($0) }
    }

    /// Пауза перед первым Backspace. ЕДИНАЯ для всех приложений: попытка удлинить её для
    /// Chromium/Electron (25.07) сделала хуже — она растягивает окно, в которое успевает вклиниться
    /// реальное нажатие пользователя. См. разбор в Engine рядом с F6.
    static var settleMicros: UInt32 = 9_000

    private static let backspaceKey: CGKeyCode = 51

    /// Clear confirmed autocomplete selection before counting Backspaces in Spotlight.
    private static let forwardDeleteKey: CGKeyCode = 117
    private static let returnKey: CGKeyCode = 36

    /// ВСЯ синтетика (Backspace + печать Unicode) с usleep-паузами идёт на ВЫДЕЛЕННОЙ serial-очереди,
    /// а НЕ на главном потоке. На main живёт активный CGEventTap (.defaultTap, глотает ввод); синхронные
    /// usleep там морозили бы доставку ВСЕГО ввода системы (security review 15.06 — класс бага уже был
    /// в 0.1.34). `completion` зовётся на main по факту завершения постинга — там вызывающий снимает
    /// `muted` (с дренаж-задержкой), а не по фикс-таймеру, иначе размьютит до того, как синтетика отыграет.
    private static let synthQueue = DispatchQueue(label: "ru.keyboop.synth", qos: .userInteractive)

    /// КУДА ОТПРАВЛЯЕМ СИНТЕТИКУ. Не `.cghidEventTap`, и это принципиально (11.09.2026).
    ///
    /// Перехватчики клавиатуры в macOS стоят цепочкой: HID → session → annotated → приложение.
    /// `CGEventPost` кладёт событие ПЕРЕД перехватчиками той ступени, которую назвали, и дальше оно
    /// идёт вниз через всех (CGEvent.h: «posts the specified event immediately before any event taps
    /// instantiated for that location, and the event passes through any such taps»). Мы годами
    /// отправляли с самой верхней ступени, то есть предъявляли каждый свой символ ВСЕМ чужим
    /// перехватчикам в системе. Пока сосед по классу был один (Punto, и того мы просим закрыться),
    /// это ничего не стоило.
    ///
    /// 11.09.2026 замерено, чего это стоит на самом деле. На машине автора параллельно работал второй
    /// переключатель раскладки с АКТИВНЫМ фильтром на ступени session (проверено `CGGetEventTapList`:
    /// tapPoint = session, options = default, слушает всю систему). Активный фильтр вправе вернуть
    /// NULL и УДАЛИТЬ событие (CGEventTypes.h: «or NULL if the event is to be deleted»). Из 34 вставок
    /// диктовки три потеряли по 1, 1 и 6 кусков целиком: пассивный слушатель, поставленный на
    /// последнюю ступень, их не увидел вовсе, хотя мы их отправили. Плюс сосед дописывал поверх свой
    /// перенабор латиницей и обгрызал хвосты Backspace'ами. Ни пауза, ни повтор, ни другой источник
    /// событий против удаления не помогают — помогает только войти в поток НИЖЕ чужого фильтра.
    ///
    /// `.cgAnnotatedSessionEventTap` это ступень ПОСЛЕ session: перехватчики, стоящие на HID и
    /// session, наших событий больше не видят, а приложение получает их как обычно, вместе со
    /// строкой из `keyboardSetUnicodeString`. Так делают те, кто уже наступал на эти грабли:
    /// viet-ime (там это записано прямо: отправляем на annotated, чтобы обойти собственный тап),
    /// skhd (`synthesize_text`), Clipy и Quicksilver для своего ⌘V.
    ///
    /// ⚠️ ЦЕНА, КОТОРУЮ НАДО ПОМНИТЬ. Наш СОБСТВЕННЫЙ тап стоит на session и тоже перестаёт видеть
    /// эти события. Для печатающей синтетики это ровно то же самое, что было раньше: тап и так
    /// пропускал её насквозь по маркеру. НО пустышка паузной правки (`kbPauseFixMarker`,
    /// `Engine.pauseFixTick`) живёт наоборот — она существует РАДИ того, чтобы наш тап её поймал и
    /// проглотил. Её отправка обязана остаться на `.cghidEventTap`, иначе паузная правка умрёт
    /// молча. Там это написано у места отправки; если будешь двигать точки отправки дальше, начни
    /// с вопроса «а кто должен это событие УВИДЕТЬ».
    ///
    /// Замер после правки — тем же способом: `scratchpad/evtap.swift` (слушатель на annotated,
    /// listenOnly, tailAppend — события, отправленные НА annotated, он видит) плюс сверка текста
    /// истории диктовки с тем, что доехало.
    /// ⚠️ ВЫБОР СТУПЕНИ ТЕПЕРЬ УСЛОВНЫЙ, И ЭТО ИСПРАВЛЕНИЕ СЛОМАННОГО ВЫПУСКА (12.09.2026).
    ///
    /// Утром 12.09 сюда встала безусловная `.cgAnnotatedSessionEventTap`: она спасает от соседа,
    /// чей активный тап съедал куски нашей вставки. Через несколько часов выяснилось, чем это
    /// оплачено: в Spotlight конверсия перестала работать совсем. События на annotated идут тому
    /// приложению, которое система считает передним, а Spotlight передним не становится. В логе всё
    /// выглядело исправным («convert-word(авто): 7 симв. LAT → RU», «synth: replace −7+7»), а текст
    /// не доезжал. Опыт, снявший все сомнения: одну и ту же строку отправили в открытый Spotlight
    /// дважды, с hid она появилась, с annotated нет.
    ///
    /// Поэтому: ниже чужого тапа уходим ТОЛЬКО когда сосед реально есть, и никогда — когда открыт
    /// Spotlight, где «переднее приложение» врёт. Во всех остальных случаях отправляем как раньше,
    /// с самой ранней ступени.
    private static var synthPostTap: CGEventTapLocation {
        // Накладные панели вроде Raycast передним приложением тоже не становятся (задача 21).
        (RivalTapWatch.present && !SpotlightWatch.isOpen && !OverlayFocusWatch.focusIsElsewhere)
            ? .cgAnnotatedSessionEventTap : .cghidEventTap
    }

    /// Активен «секретный ввод» (поле пароля, системный диалог аутентификации). Синтетику в этот
    /// момент постить НЕЛЬЗЯ: текст ушёл бы в невидимое поле пароля, а Backspace/Return могли бы
    /// подтвердить чужой диалог (инцидент 23.07.2026 — диалог пароля украл фокус в конце диктовки).
    /// Carbon-флаг глобален и честен для всей системы. Проверяем в момент ПОСТИНГА (на synthQueue),
    /// а не постановки в очередь — окно гонки минимально.
    ///
    /// ⚠️ САМ ПО СЕБЕ ЭТОТ ФЛАГ БОЛЬШЕ НЕ РЕШАЕТ, ПИСАТЬ ИЛИ НЕТ (25.08.2026). Он сессионный, и его
    /// поднимает любая программа на своём поле пароля, делая нас мёртвыми во всех остальных сразу.
    /// Решение принимает `SecureInputPolicy.canWrite`, которая спрашивает САМО ПОЛЕ под кареткой.
    /// Здесь остался сырой признак — он ещё нужен там, где вопрос именно «флаг поднят?».
    static var secureInputActive: Bool { IsSecureEventInputEnabled() }

    /// Впечатать текст без удаления (для голосового ввода / перевода).
    ///
    /// `thenReturn` — сразу после текста отправить настоящий Return (авто-Enter диктовки, задача #36).
    /// Enter уходит В ТОМ ЖЕ synth-задании, как и у `replace`: между текстом и отправкой физически
    /// нечему вклиниться. Отдельным событием следом это было бы гонкой — реальное нажатие человека
    /// или чужая синтетика могли бы лечь между ними, и отправилось бы полсообщения.
    static func insert(_ text: String, thenReturn: Bool = false, returnMods: CGEventFlags = [],
                       completion: (() -> Void)? = nil) {
        insert(text, target: Target.capture(readCaret: thenReturn), thenReturn: thenReturn, returnMods: returnMods) { _ in completion?() }
    }

    static func insert(_ text: String, target: Target, thenReturn: Bool = false, returnMods: CGEventFlags = [],
                       completion: @escaping (Bool) -> Void) {
        synthQueue.async {
            let applied = performInsertion(text: text, target: target, thenReturn: thenReturn, returnMods: returnMods)
            DispatchQueue.main.async { completion(applied) }
        }
    }

    /// Замена в НАШЕМ собственном поле ввода, через AppKit. true — сделали, синтетика не нужна.
    ///
    /// Работает только когда наше приложение активно и первый откликающийся — редактируемый текст:
    /// NSTextView (форма отзыва) или полевой редактор NSTextField (поле контакта, поля настроек).
    /// nil — фокус в другом приложении; false — локальный редактор отклонил действие.
    ///
    /// Удаляем ровно `deleteCount` символов ПЕРЕД кареткой и вставляем новый текст одной операцией:
    /// `insertText(_:replacementRange:)` проходит через штатный ввод, поэтому Undo (⌘Z) продолжает
    /// работать, а делегаты поля (у нас на нём висит плейсхолдер) получают своё уведомление.
    static func replaceInOwnField(suffix: String, alternate: String? = nil, with text: String, thenReturn: Bool = false) -> Bool? {
        guard Thread.isMainThread else {
            return DispatchQueue.main.sync { replaceInOwnField(suffix: suffix, alternate: alternate, with: text, thenReturn: thenReturn) }
        }
        // OverlayFocusWatch can synchronously query Accessibility. Never call
        // it from the input tap, including while Keyboop's own window is active.
        guard NSApp?.isActive == true, !SpotlightWatch.isOpen,
              Target.observedReceiver == ProcessInfo.processInfo.processIdentifier,
              let window = NSApp?.keyWindow, window.isKeyWindow,
              let tv = window.firstResponder as? NSTextView, tv.isEditable else { return nil }
        guard !(tv.delegate is NSSecureTextField), !(tv.superview is NSSecureTextField) else { return false }
        return applyReplacement(to: tv, deleteCount: suffix.count, expected: suffix, alternate: alternate, text: text, thenReturn: thenReturn) {
            NSApp?.keyWindow === window && window.firstResponder === tv
        }
    }

    static func applyReplacement(to tv: NSTextView, deleteCount: Int, expected: String? = nil, alternate: String? = nil, text: String, thenReturn: Bool,
                                 stillFocused: () -> Bool) -> Bool {
        let sel = tv.selectedRange()
        guard sel.length == 0,
              let range = TextEventUnits.range(before: sel.location, removing: deleteCount, in: tv.string),
              expected == nil || (tv.string as NSString).substring(with: range) == expected
                || (alternate != nil && (tv.string as NSString).substring(with: range) == alternate),
              tv.shouldChangeText(in: range, replacementString: text) else { return false }
        tv.insertText(text, replacementRange: range)
        if thenReturn {
            guard stillFocused() else { return false }
            tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
        return true
    }

    /// Complete a short edit before returning the physical delimiter from the event tap.
    /// The external editor must already have acknowledged the suffix off the tap.
    static func replaceBeforeBoundary(suffix: String, with text: String, remote: Bool,
                                      confirmation: Target.BoundaryConfirmation?, post: ((CGEvent) -> Void)?) -> Bool {
        if let applied = replaceInOwnField(suffix: suffix, alternate: nil, with: text, thenReturn: false) {
            return applied
        }
        guard let post, confirmation?.permits(suffix) == true, !SpotlightWatch.isOpen,
              suffix.utf16.prefix(65).count <= 64, text.utf16.prefix(257).count <= 256 else { return false }
        return replaceInline(deleteCount: suffix.count, with: text, remote: remote, post: post)
    }

    static func replaceChecked(suffix: String, alternate: String? = nil, with text: String,
                               target original: Target? = nil, settle: UInt32? = nil,
                               completion: @escaping (Bool) -> Void) {
        if original == nil, let applied = replaceInOwnField(suffix: suffix, alternate: alternate, with: text) {
            DispatchQueue.main.async { completion(applied) }
            return
        }
        let target = original ?? Target.capture(readCaret: false)
        let delay = settle ?? settleMicros
        synthQueue.async {
            if delay > 0 { usleep(delay) }
            let batch = CheckedReplacement.prepare(suffix: suffix, alternate: alternate, text: text, target: target)
            let applied = batch?.sendMarker { $0.post(tap: .cghidEventTap) } ?? false
            DispatchQueue.main.async { completion(applied) }
        }
    }

    /// AX validation, key mapping and allocation run on the serial synthesis queue.
    /// The tap either discards the whole edit or enqueues every pair before the
    /// next physical key. No selected range is exposed to that key and no rollback
    /// is needed. A lost marker fails closed without holding the tap or main thread.
    final class CheckedReplacement {
        private static let lock = NSLock()
        private static var pending: CheckedReplacement?
        private let target: Target
        private let stamp: Target.EditorChanges.Stamp
        private let events: [CGEvent]
        private let marker: CGEvent
        private let expires: DispatchTime
        private let done = DispatchSemaphore(value: 0)
        private var applied = false
        private var sent = false

        private init(target: Target, stamp: Target.EditorChanges.Stamp, events: [CGEvent], marker: CGEvent) {
            self.target = target
            self.stamp = stamp
            self.events = events
            self.marker = marker
            self.expires = .now() + .milliseconds(30)
        }

        static func prepare(suffix: String, alternate: String? = nil, text: String, target: Target,
                            readText: (AXUIElement, CFRange) -> String? = Target.readSuffix,
                            remote: (pid_t) -> Bool = { pid in
                                NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map(isRemoteDesktopBundleID) ?? false
                            }) -> CheckedReplacement? {
            // Bound the number of calls in the tap, even for an imported template.
            // 1024 pairs allow about 12k UTF-16 units of ordinary local text.
            let maxKeys = 1024
            guard suffix.utf16.prefix(maxKeys + 1).count <= maxKeys,
                  text.utf16.prefix(12 * maxKeys + 1).count <= 12 * maxKeys,
                  let observed = target.editorBeforeValidation,
                  let pid = target.validatedPID(), observed.pid == pid,
                  let input = replacementKeys(deleteCount: suffix.count, text: text, remote: remote(pid)),
                  input.count <= maxKeys, !input.isEmpty,
                  let marker = CGEvent(keyboardEventSource: nil, virtualKey: 255, keyDown: true) else { return nil }
            marker.flags = []
            marker.setIntegerValueField(.eventSourceUserData, value: kbPauseFixMarker)
            let source = CGEventSource(stateID: .privateState)
            guard var events = makeEvents(input, source: source), let stamp = observed.afterKey(),
                  let site = target.replacementSite(suffix, alternate: alternate, readText: readText),
                  site.pid == pid, stamp.unchanged else { return nil }
            if site.selected {
                let clear = TextKey(code: forwardDeleteKey, flags: [], unicode: nil)
                guard input.count < maxKeys, let pair = makeEvents([clear], source: source) else { return nil }
                events.insert(contentsOf: pair, at: 0)
            }
            return CheckedReplacement(target: target, stamp: stamp, events: events, marker: marker)
        }

        /// Called only from synthQueue. A timeout races the tap for the same
        /// single-use slot. If the tap already took it, wait for its result.
        func sendMarker(_ send: (CGEvent) -> Void) -> Bool {
            guard target.generationIsCurrent, DispatchTime.now() < expires,
                  Self.lock.withLock({
                      guard Self.pending == nil, !sent else { return false }
                      sent = true
                      Self.pending = self
                      return true
                  }) else { return false }
            send(marker)
            if done.wait(timeout: expires) == .timedOut {
                if Self.take(marker.timestamp) != nil { return false }
                done.wait()
            }
            return applied
        }

        private static func take(_ timestamp: UInt64) -> CheckedReplacement? {
            lock.withLock {
                guard let edit = pending, edit.marker.timestamp == timestamp else { return nil }
                pending = nil
                return edit
            }
        }

        /// Same callback as the pause marker. Never wait on AX, synthQueue or
        /// another event here. The proxy is valid only until this callback returns.
        static func handleMarker(timestamp: UInt64, allowed: Bool, flags: CGEventFlags, post: (CGEvent) -> Void) -> Bool {
            guard let edit = take(timestamp) else { return false }
            defer { edit.done.signal() }
            // AX notifications are asynchronous. The receiver can still change
            // between the last observed state and delivery. Keep that interval
            // short and never retry an expired marker against another editor.
            guard allowed, flags.intersection([.maskShift, .maskAlternate, .maskCommand, .maskControl]).isEmpty,
                  DispatchTime.now() < edit.expires, edit.target.generationIsCurrent,
                  edit.stamp.unchanged else { return true }
            for event in edit.events { post(event) }
            edit.applied = true
            return true
        }
    }

    private static func performInsertion(text: String, target: Target, thenReturn: Bool, returnMods: CGEventFlags) -> Bool {
        let source = CGEventSource(stateID: .privateState)
        guard let pid = target.validatedPID(requireCaret: target.requiresCaret) else { return false }
        let remote = (NSRunningApplication(processIdentifier: pid)?.bundleIdentifier).map(isRemoteDesktopBundleID) ?? false
        guard let input = replacementKeys(deleteCount: 0, text: text, remote: remote) else { return false }
        for (i, key) in input.enumerated() {
            guard target.canContinue(at: i, pid: pid) else { return false }
            if let chunk = key.unicode {
                guard postUnicodeChunkChecked(chunk, flags: key.flags, source: source, pid: pid) else { return false }
            } else {
                guard postKey(key.code, source: source, mods: key.flags, pid: pid) else { return false }
            }
            usleep(800)
        }
        if thenReturn {
            return target.submitConfirmedInsertion(text) { receiver in
                receiver == pid && postKey(returnKey, source: source, mods: returnMods, pid: receiver)
            }
        }
        return true
    }

    // MARK: - INLINE-замена ВНУТРИ колбэка тапа (гонка закрыта по построению)
    //
    // Почему так (research, 25.07.2026): наш tap АКТИВНЫЙ (.defaultTap), значит
    // WindowServer ЖДЁТ возврата из колбэка — пока мы внутри, НИ ОДНО клавиатурное событие не проходит
    // дальше по цепочке. А `CGEventTapPostEvent` кладёт событие «впереди» того, что вернёт колбэк
    // (CGEvent.h: "The new event enters the system before the event returned by the callback").
    // Итог: окно, в которое вклинивались реальные клавиши (рваное «yнормаmyj»), не сужено, а
    // СТРУКТУРНО ОТСУТСТВУЕТ. Приём известен и в других переключателях (но обычно через keycode-replay + буфер обмена
    // — этого мы не копируем: Unicode не зависит от раскладки, а буфер священен).
    //
    // ЖЁСТКИЕ ПРАВИЛА этого пути: НИ ОДНОГО usleep (мы держим WindowServer), ни одного системного
    // вызова (AX/TIS/NSSound/NSWorkspace) — только создание и постинг событий.

    /// Источник событий создаём ОДИН раз: замер 25.07 показал 23 мс на первом «холодном» создании
    /// внутри колбэка (это выше нашего порога 15 мс — риск kCGEventTapDisabledByTimeout) против
    /// 0.01 мс на прогретом. Дешевле держать источник и прогреть его на старте.
    private static let inlineSource: CGEventSource? = CGEventSource(stateID: .privateState)

    /// Прогрев: создаём (НЕ постим) пару событий, чтобы первый реальный burst не платил за
    /// ленивую инициализацию CoreGraphics. Зовётся один раз при старте движка.
    static func warmUpInline() {
        guard let src = inlineSource else { return }
        for _ in 0..<8 {
            _ = CGEvent(keyboardEventSource: src, virtualKey: backspaceKey, keyDown: true)
            let e = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)
            let u = Array("прогрев".utf16)
            u.withUnsafeBufferPointer { e?.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress) }
        }
    }

    /// Удалить `deleteCount` символов и впечатать `text` — ЦЕЛИКОМ внутри колбэка тапа.
    /// `post` — замыкание над `event.tapPostEvent(proxy)` (proxy валиден только внутри колбэка).
    ///
    /// F1 (ревью 25.07): «проглотили клавишу, а пакет не ушёл» = съеденное нажатие. Поэтому СНАЧАЛА
    /// строим ВСЕ события, и только если построились ВСЕ — постим и разрешаем глотать. Любой сбой →
    /// false, вызывающий не глотает и падает на прежний асинхронный путь.
    /// F5: `IsSecureEventInputEnabled()` стоит до ~44мс на холодную — в колбэке его НЕ зовём,
    /// вызывающий проверяет заранее (Engine держит поллер secure input).
    @discardableResult
    static func replaceInline(deleteCount n: Int, with text: String, remote: Bool = false, post: (CGEvent) -> Void) -> Bool {
        guard n >= 0, !SpotlightWatch.isOpen || n == 0,
              let input = replacementKeys(deleteCount: n, text: text, remote: remote),
              let batch = makeEvents(input, source: inlineSource), !batch.isEmpty else { return false }
        for event in batch { post(event) }
        return true
    }

    private static func makeEvents(_ input: [TextKey], source: CGEventSource?) -> [CGEvent]? {
        var batch: [CGEvent] = []
        batch.reserveCapacity(input.count * 2)
        for key in input {
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: source, virtualKey: key.code, keyDown: down) else { return nil }
                e.flags = key.flags
                e.setIntegerValueField(.eventSourceUserData, value: kbSyntheticMarker)
                if let chunk = key.unicode {
                    chunk.withUnsafeBufferPointer {
                        e.keyboardSetUnicodeString(stringLength: $0.count, unicodeString: $0.baseAddress)
                    }
                }
                batch.append(e)
            }
        }
        return batch
    }

    struct TextKey {
        let code: CGKeyCode
        let flags: CGEventFlags
        let unicode: [UInt16]?
    }

    /// Prepare the complete replacement before allowing even the first Backspace.
    static func replacementKeys(deleteCount: Int, text: String, remote: Bool) -> [TextKey]? {
        guard deleteCount >= 0 else { return nil }
        let replacement: [TextKey]
        if remote {
            let keys = DynamicKeymap.physicalKeys(for: text)
            guard keys.count == text.count else { return nil }
            replacement = keys.map { TextKey(code: CGKeyCode($0.keyCode), flags: $0.shift ? .maskShift : [], unicode: nil) }
        } else {
            replacement = TextEventUnits.packets(text).map { TextKey(code: 0, flags: [], unicode: $0) }
        }
        return Array(repeating: TextKey(code: backspaceKey, flags: [], unicode: nil), count: deleteCount) + replacement
    }

    /// `mods` — модификаторы для отправки (авто-Enter: разные приложения шлют по разным сочетаниям).
    /// Пустые по умолчанию: это же postKey используют Backspace'ы, которым модификаторы противопоказаны.
    private static func postKey(_ key: CGKeyCode, source: CGEventSource?, mods: CGEventFlags = [], pid: pid_t) -> Bool {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = mods
            event.setIntegerValueField(.eventSourceUserData, value: kbSyntheticMarker)
        }
        down.postToPid(pid)
        usleep(900)
        up.postToPid(pid)
        return true
    }

    /// ⚠️ ЖЕРТВЕННОЕ ПЕРВОЕ СОБЫТИЕ ДЛЯ CHROMIUM/ELECTRON (Figma, отзыв @alpus, доказано 08.09.2026).
    ///
    /// Правило, установленное опытом в живой Figma: приложение СЪЕДАЕТ ПЕРВОЕ наше клавиатурное
    /// событие после срабатывания хоткея — целиком, каким бы оно ни было. Доказательства:
    ///  · кусок 12 → на экране «егодня» вместо «привет мир сегодня» (пропали первые 12 символов);
    ///  · кусок 6 → на экране « мир сегодня» (пропали первые 6). Значит теряется КУСОК, а не 12 знаков;
    ///  · пауза 40 мс перед первым куском не помогла — дело не в том, что мы спешим;
    ///  · пустышка `flagsChanged` не помогла — аппетит именно на клавишу, а не на любое событие;
    ///  · пустое Unicode-событие перед текстом помогло: «привет мир сегодня» доехало целиком.
    ///
    /// Тот же дефект много месяцев жил на пути `replace` под другим именем: «первый Backspace
    /// иногда теряется, и первый символ остаётся в старой раскладке („gривет")». Лечили паузой
    /// (`settleMicros`), и она помогала «иногда» — потому что лечила не то.
    ///
    /// Жертва — keyDown с ПУСТОЙ Unicode-строкой. Приложение, которое честно читает
    /// `keyboardSetUnicodeString` (а без этого у нас не работала бы вся печать вообще), вставит из
    /// неё ровно ничего. Поэтому включаем её ТОЛЬКО там, где доказана нужда: Chromium и Electron.
    /// Флаг ставит `Engine` на смене активного приложения — он и так считает `frontAppIsChromium`.
    /// Ставит `Engine` на смене активного приложения. Читается только в
    /// `sacrificeKeyAfterClipboardRead` — вне Chromium/Electron жертва не посылается.
    static var primeFirstKey = false

    /// ⛔️ ОТКЛЮЧЕНО В ТОТ ЖЕ ДЕНЬ, 08.09.2026, ПО ЖИВОЙ ЖАЛОБЕ ИВАНА. Оставлено кодом, потому что
    /// сама идея верна, а неверным было ровно одно допущение — и его надо помнить.
    ///
    /// Жертва посылалась как keyDown с ПУСТОЙ Unicode-строкой и виртуальным кодом 0. Я рассуждал
    /// так: приложение, которое честно читает `keyboardSetUnicodeString` (а без этого у нас не
    /// работала бы вся печать), из пустой строки вставит ровно ничего. На деле пустая строка — это
    /// для приложения «строки нет», и оно откатывается на КОД КЛАВИШИ. Код 0 — это «a» в латинской
    /// раскладке и «ф» в русской. автор получил лишнюю букву в начале каждой диктовки: «фво всех
    /// последних диктовках у меня почему-то в начале первая буква вставляется». Проверял я правку
    /// только на конверсии выделения в Figma, где лишний символ съедало само выделение, — и не
    /// проверил её на пути, ради которого `insert` вообще существует, на вставке диктовки.
    ///
    /// Что остаётся верным и доказанным: Chromium и Electron съедают ПЕРВОЕ наше клавиатурное
    /// событие после срабатывания хоткея (кусок 12 → пропали 12 символов, кусок 6 → пропали 6,
    /// пауза 40 мс не помогла, пустышка flagsChanged не помогла). Нужна жертва, которая не может
    /// породить символ НИ В КАКОЙ раскладке, и проверять её надо на всех трёх путях сразу:
    /// конверсия выделения, смена регистра, вставка диктовки.
    /// ЖЕРТВЕННАЯ КЛАВИША ПОСЛЕ НАШЕГО СИНТЕТИЧЕСКОГО ⌘C (11.09.2026, задача 249).
    ///
    /// Что происходит без неё. Figma съедает ПЕРВОЕ клавиатурное событие, пришедшее после нашего
    /// ⌘C (мы шлём его, когда читаем выделение через буфер, потому что Accessibility в этом
    /// приложении текст отдаёт не всегда). Съедает целиком, каким бы оно ни было: вставка из
    /// восемнадцати символов приезжала как «егодня», то есть ровно без первого куска в двенадцать
    /// символов, а короткое слово в один кусок не менялось вообще.
    ///
    /// ⚠️ ПРАВИЛО ПЕРЕПИСАНО ПО ОПЫТУ 11.09, ПРЕЖНЯЯ ФОРМУЛИРОВКА БЫЛА НЕВЕРНОЙ. В карточке 249
    /// с 08.09 стояло «Chromium съедает первое событие после хоткея». Опыт в живой Figma это
    /// опроверг: дело не в хоткее и не в точке отправки событий, а именно в ⌘C. Матрица из шести
    /// прогонов, одна и та же строка, одно и то же поле:
    ///   · чтение через ⌘C + старая точка отправки → 6 из 18 (потеря);
    ///   · чтение через ⌘C + новая точка отправки  → 6 из 18 (потеря);
    ///   · чтение через Accessibility + старая     → 18 из 18;
    ///   · чтение через Accessibility + новая      → 18 из 18.
    /// Отсюда же объяснение старой загадки «почему смена регистра в той же Figma не теряла ничего»:
    /// она читала выделение через Accessibility и ⌘C не посылала вовсе.
    ///
    /// Почему жертва именно такая. Пожирателю нужно НАЖАТИЕ: одиночное отпускание F18 без пары он
    /// пропустил мимо, и текст снова приехал обрезанным (проверено). Значит шлём пару нажатие плюс
    /// отпускание. Код F18 (79) выбран потому, что у него нет символа НИ В ОДНОЙ раскладке — в
    /// отличие от кода 0, которым была прежняя, отключённая жертва: пустая Unicode-строка означает
    /// для приложения «строки нет», оно откатывается на код клавиши, и человек получал лишнюю «ф»
    /// или «a» в начале каждой диктовки. F17 (64) проверен как запасной и работает так же.
    ///
    /// ⚠️ ОБЛАСТЬ ДЕЙСТВИЯ УЖЕ, ЧЕМ БЫЛА, И ЭТО ГЛАВНАЯ ЗАЩИТА ОТ ПОВТОРА ТОЙ ОШИБКИ. Жертва
    /// посылается ТОЛЬКО из пути чтения выделения через буфер и ТОЛЬКО в Chromium/Electron. Путь
    /// вставки диктовки ⌘C не шлёт вовсе, поэтому эта правка до него физически не дотягивается.
    ///
    /// Побочная польза: съеденной оказывается наша жертва, а не следующая клавиша ЧЕЛОВЕКА. Если он
    /// начнёт печатать сразу после конверсии, его первый символ больше не пропадёт.
    static func sacrificeKeyAfterClipboardRead() {
        guard primeFirstKey else { return }
        let src = CGEventSource(stateID: .privateState)
        postRawKey(sacrificeKey, keyDown: true, source: src)
        usleep(1200)
        postRawKey(sacrificeKey, keyDown: false, source: src)
        usleep(1200)
        kbLog("жертва после ⌘C отправлена (Chromium/Electron)")
    }

    /// F18. Ни в одной раскладке не даёт символа, по умолчанию в macOS ни на что не назначена.
    private static let sacrificeKey: CGKeyCode = 79

    /// Событие клавиши БЕЗ Unicode-строки: приложение переведёт код само. Для жертвы это и нужно —
    /// у F17…F20 нет символа ни в одной раскладке, поэтому вставить им нечего.
    private static func postRawKey(_ key: CGKeyCode, keyDown: Bool, source: CGEventSource?) {
        guard let e = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: keyDown) else { return }
        e.flags = []
        e.setIntegerValueField(.eventSourceUserData, value: kbSyntheticMarker)
        e.post(tap: synthPostTap)
    }

    /// Пара keyDown/keyUp с Unicode-строкой; false — событие не создалось (ничего из пары не ушло).
    static func postSuggestion(_ text: String, to pid: pid_t) -> Bool {
        TextEventUnits.packets(text).allSatisfy { postUnicodeChunkChecked($0, flags: [], source: nil, pid: pid) }
    }

    static func postSuggestionRightArrow(to pid: pid_t) -> Bool {
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightArrow), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_RightArrow), keyDown: false) else { return false }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.eventSourceUserData, value: kbSyntheticMarker)
            event.postToPid(pid)
        }
        return true
    }

    private static func postUnicodeChunkChecked(_ chunk: [UniChar], flags: CGEventFlags,
                                                source: CGEventSource?, pid: pid_t) -> Bool {
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) else { return false }
        for e in [down, up] {
            e.flags = flags
            e.setIntegerValueField(.eventSourceUserData, value: kbSyntheticMarker)
            chunk.withUnsafeBufferPointer { buf in
                e.keyboardSetUnicodeString(stringLength: buf.count, unicodeString: buf.baseAddress)
            }
        }
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

}
