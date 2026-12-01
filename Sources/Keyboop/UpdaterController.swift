import AppKit
import Sparkle

/// Sparkle asks before download in ordinary mode. In silent mode a prepared update
/// may relaunch Keyboop during idle time; Sparkle can also install it on quit.
final class UpdaterController: NSObject, SPUUpdaterDelegate {
    static let shared = UpdaterController()

    private var controller: SPUStandardUpdaterController?
    private var pendingInstall: (() -> Void)?       // immediateInstallHandler от Sparkle, ждёт решения
    private(set) var pendingVersion = ""
    private let idleThreshold: TimeInterval = 300    // 5 минут простоя для тихой установки
    private var lastDeferReason: String?             // чтобы не писать одну и ту же причину отказа в лог

    /// Колбэк в AppDelegate: показать наше уведомление, что версия `$0` готова к установке.
    var onUpdateReady: ((String) -> Void)?

    static var hasFeed: Bool {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https", url.host != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        else { return false }
        return Data(base64Encoded: key)?.count == 32
    }

    func start() {
        guard controller == nil else { return }
        guard Self.hasFeed else {
            kbLog("updater: SUFeedURL не задан — Sparkle отключён")
            return
        }
        controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        synchronizeDownloads()
        controller?.startUpdater()
        kbLog("updater: started (check=\(automaticChecks) silent=\(AppSettings.shared.silentAutoUpdate))")

        guard automaticChecks else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 25) { [weak self] in
            guard let u = self?.controller?.updater, u.automaticallyChecksForUpdates else { return }
            // Не дублируем Sparkle. Если интервал к моменту запуска уже истёк, он проверяет сам, и
            // тогда наша проверка была бы вторым запросом за полминуты (наблюдалось при отладке
            // 30.07: его проверка в 08:55:47, наша в 08:56:12). Спрашиваем у него самого, когда он
            // ходил в последний раз, вместо того чтобы вести свой счёт.
            if let last = u.lastUpdateCheckDate, Date().timeIntervalSince(last) < 300 {
                kbLog("updater: проверку при запуске пропускаю — Sparkle только что проверял сам")
                return
            }
            kbLog("updater: проверка при запуске")
            u.checkForUpdatesInBackground()
        }
    }

    /// Мастер-тумблер «Проверять обновления» (Sparkle хранит стейт в UserDefaults сам).
    var automaticChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set {
            controller?.updater.automaticallyChecksForUpdates = newValue
            synchronizeDownloads()
        }
    }

    // A prepared update can install on quit. In ordinary mode Sparkle must ask before download.
    private func synchronizeDownloads() {
        guard let updater = controller?.updater else { return }
        let allow = automaticChecks && AppSettings.shared.silentAutoUpdate &&
            !(Bundle.main.bundleIdentifier ?? "").hasSuffix(".dev")
        if updater.automaticallyDownloadsUpdates != allow { updater.automaticallyDownloadsUpdates = allow }
    }

    /// Проверить вручную («Проверить сейчас» / меню). Sparkle сам показывает окно «Проверяю…» → результат
    /// («Установлена последняя версия» либо предложение обновиться). НО мы — LSUIElement-агент без иконки
    /// в доке: без явной активации это окно НЕ выходит вперёд, и юзеру кажется, что «ничего не произошло»
    /// (фидбэк 16.06). Поэтому активируем приложение прямо перед проверкой.
    func checkNow() {
        guard Self.hasFeed else {
            NSWorkspace.shared.open(URL(string: "https://github.com/maximmarch/keyboop/releases")!)
            return
        }
        // ⚠️ ЗАПИСЬ О САМОМ НАЖАТИИ, ДО ВСЯКОЙ ЛОГИКИ (13.09.2026, отзыв #268). Человек пишет:
        // «нажимаешь обновить, ничего не происходит; заходишь в раздел Обновления, жмёшь проверить
        // сейчас, тоже ничего». В его диагностике за всё окно лога НЕТ НИ ОДНОЙ строки про
        // обновление, и это значит ровно одно: мы не знаем, дошло ли нажатие до нас вообще. Разбор
        // упирается в отсутствие следа, а не в загадку. Одна строка здесь стоит ноль и превращает
        // «непонятно» в «видно».
        kbLog("updater: нажата проверка вручную (версия \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"), канал \(AppSettings.shared.betaChannel ? "beta" : "стабильный"))")
        NSApp.activate(ignoringOtherApps: true)
        // ⚠️ ЕСЛИ АПДЕЙТ УЖЕ У НАС НА РУКАХ, кнопка обязана показать ЕГО, а не уходить в Sparkle.
        //
        // Воспроизведено на реальной машине 09.08 (0.3.16): 0.3.17 скачана в 10:23, тихая установка
        // отложена в 11:00 («открыто окно»), и с тех пор нажатие «Проверить сейчас» не делает
        // РОВНО НИЧЕГО: ни окна, ни строки в логе. Причина та же, что у задачи 110: вернув `true`
        // из `willInstallUpdateOnQuit`, мы забрали цикл себе, и `checkForUpdates` внутри Sparkle
        // становится пустышкой. Человек при этом видит мёртвую кнопку и идёт качать с сайта.
        //
        // Кнопка, которая молчит, хуже кнопки, которой нет.
        if pendingInstall != nil {
            kbLog("updater: проверка вручную при готовом \(pendingVersion) — показываю плашку вместо пустого запроса")
            showPendingUpdate()
            return
        }
        controller?.checkForUpdates(nil)
    }

    /// Как долго держим у себя право установить, если человек не нажал ни одной кнопки в плашке.
    /// По истечении — отпускаем и перезаводим цикл Sparkle, иначе плановые проверки не возобновятся
    /// (см. большой комментарий в делегате). Десять минут: плашка живёт на экране куда меньше.
    private let pendingTTL: TimeInterval = 600
    private var pendingSafety: DispatchWorkItem?

    /// Сколько ждём удобного момента в ТИХОМ режиме, прежде чем перестать молчать.
    ///
    /// ⚠️ Час, а не десять минут: тихая установка ждёт пяти минут без ввода, и у человека, который
    /// весь день за компьютером, такой паузы может не случиться до вечера. Ронять её раньше значит
    /// показывать плашку тем, кто явно попросил его не трогать.
    private let silentFallbackTTL: TimeInterval = 3600
    private var silentFallback: DispatchWorkItem?

    /// ⚠️ ГЛАВНАЯ ПОЧИНКА 09.08.2026: в тихом режиме апдейт мог зависнуть НАВСЕГДА.
    ///
    /// Возврат `true` из `willInstallUpdateOnQuit` означает «установку беру на себя», и Sparkle в
    /// ответ паркует не только этот цикл, но и ВСЕ будущие проверки. В обычном режиме от этого
    /// защищает `armPendingSafety()`, и рядом с ним прямо написано «без неё не возвращать true».
    /// А тихая ветка возвращала `true` БЕЗ всякой страховки. Дальше достаточно, чтобы пяти минут
    /// простоя не случилось (человек работает, окно открыто, идёт диктовка), и апдейт оставался
    /// скачанным, но не поставленным, а проверки не возобновлялись уже никогда. Ровно это люди и
    /// описывают словами «само не обновляется, скачал с сайта руками».
    ///
    /// Симптом воспроизведён на реальной машине 09.08: 0.3.17 скачана в 10:23, и после строки
    /// «готов к установке (silent=true)» в логе НЕТ НИ ОДНОЙ строки про обновления. Не потому что
    /// всё хорошо, а потому что состояние стало невидимым.
    ///
    /// Что делаем по истечении часа: перестаём молчать и показываем обычную плашку. Это честнее
    /// тишины, и человек получает кнопку. Заодно взводим `armPendingSafety()`, то есть дальше
    /// работает обычный десятиминутный предохранитель.
    private func armSilentFallback() {
        silentFallback?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingInstall != nil else { return }
            kbLog("updater: тихо поставить \(self.pendingVersion) не вышло за \(Int(self.silentFallbackTTL / 60)) мин — показываю плашку")
            self.showPendingUpdate()
        }
        silentFallback = work
        DispatchQueue.main.asyncAfter(deadline: .now() + silentFallbackTTL, execute: work)
    }

    /// Страховка от «плашку закрыли, а установку никто не позвал». Без неё возврат `true` из делегата
    /// убивает ВСЕ будущие проверки обновлений — тот самый механизм, из-за которого люди сидят на
    /// 0.2.69 до сих пор.
    private func armPendingSafety() {
        pendingSafety?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingInstall != nil else { return }
            self.pendingInstall = nil
            kbLog("updater: плашку \(self.pendingVersion) не тронули за \(Int(self.pendingTTL / 60)) мин — "
                  + "отпускаю установку и перезавожу расписание")
            self.controller?.updater.resetUpdateCycle()
        }
        pendingSafety = work
        DispatchQueue.main.asyncAfter(deadline: .now() + pendingTTL, execute: work)
    }

    private func showPendingUpdate() {
        guard pendingInstall != nil else { return }
        IdleMonitor.shared.stop()
        silentFallback?.cancel()
        silentFallback = nil
        lastDeferReason = nil
        armPendingSafety()
        onUpdateReady?(pendingVersion)
    }

    func installPendingNow() {
        pendingSafety?.cancel(); pendingSafety = nil
        silentFallback?.cancel(); silentFallback = nil
        IdleMonitor.shared.stop()
        guard let block = pendingInstall else {
            kbLog("updater: показываю штатное окно установки \(pendingVersion)")
            checkNow()
            return
        }
        pendingInstall = nil
        kbLog("updater: ставлю \(pendingVersion) по запросу пользователя")
        block()
    }

    /// Включить тихий режим и поставить текущий (кнопка «Обновлять автоматически»).
    func enableSilentAndInstall() {
        AppSettings.shared.silentAutoUpdate = true
        automaticChecks = true
        kbLog("updater: пользователь выбрал тихие автообновления")
        installPendingNow()
    }

    /// Тумблер «бета-версии» переключили — перезаводим цикл, иначе смена канала доедет только к
    /// следующей плановой проверке (а у агента в строке меню она может быть через сутки).
    func noteChannelChanged() {
        kbLog("updater: канал = \(AppSettings.shared.betaChannel ? "beta" : "стабильный")")
        controller?.updater.resetUpdateCycle()
    }

    // MARK: SPUUpdaterDelegate

    /// В какие каналы нам разрешено смотреть.
    ///
    /// Механика Sparkle (`SPUUpdaterDelegate.h:90-113`): элемент appcast без `<sparkle:channel>`
    /// лежит в канале по умолчанию и виден ВСЕМ, а помеченный `beta` — только тем, у кого «beta»
    /// есть в этом наборе. Канал по умолчанию входит в разрешённые ВСЕГДА, поэтому бета-участник
    /// продолжает получать и обычные релизы: он видит строго больше, а не другое.
    ///
    /// Зачем это вообще: приложение стоит перехватчиком клавиатуры у всех сразу, и 0.2.70 появился
    /// ровно потому, что глотание клавиш убивало пробел во всей системе. Обкатка на добровольцах
    /// ловит такой класс на десятках людей вместо тысяч.
    /// ⚠️ Селектор пришпилен явно. Методы `SPUUpdaterDelegate` необязательные, и Sparkle зовёт их
    /// через ObjC-протокол: если бы Swift переименовал метод хоть на букву иначе, компилятор бы
    /// промолчал, а канал просто никогда не спрашивался. То есть тумблер «бета» стоял бы в
    /// настройках и не делал ничего — молчаливый отказ, а их мы в этом проекте ловим весь день.
    @objc(allowedChannelsForUpdater:)
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        AppSettings.shared.betaChannel ? ["beta"] : []
    }

    // MARK: Видимость проверки в логе
    //
    // ⚠️ До 29.07 в логе было ровно две строки на всю жизнь апдейтера: «started» при запуске и
    // «скачан» уже перед установкой. Между ними — ничего. Поэтому жалоба «у меня не обновляется»
    // была принципиально неразбираемой: мы не знали даже, ходило ли приложение за фидом. Разбор
    // 29.07 пришлось вести по системному логу macOS (CFNetwork + os_log Sparkle), которого у
    // пользователя в отчёте нет и быть не может. Ниже — весь путь проверки, по строке на событие,
    // словами. Ни версии текста, ни адресов, ни идентификаторов — только наши же номера версий.

    @objc(updater:didFinishLoadingAppcast:)
    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        let top = appcast.items.first?.displayVersionString ?? "?"
        kbLog("updater: фид получен, записей \(appcast.items.count), верхняя \(top)")
    }

    @objc(updater:didFindValidUpdate:)
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        kbLog("updater: найден апдейт \(item.displayVersionString)\(item.isCriticalUpdate ? " (критический)" : "")")
    }

    @objc(updaterDidNotFindUpdate:error:)
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        let e = error as NSError
        // Sparkle кладёт сюда ПРИЧИНУ отказа. Без неё «апдейта нет» неотличимо от «мы его отбраковали».
        let why: String
        switch e.userInfo[SPUNoUpdateFoundReasonKey] as? Int {
        case Int(SPUNoUpdateFoundReason.onLatestVersion.rawValue):          why = "у нас уже свежая"
        case Int(SPUNoUpdateFoundReason.onNewerThanLatestVersion.rawValue): why = "у нас новее, чем в фиде"
        case Int(SPUNoUpdateFoundReason.systemIsTooOld.rawValue):           why = "версия требует более новой macOS"
        case Int(SPUNoUpdateFoundReason.systemIsTooNew.rawValue):           why = "версия помечена как несовместимая с этой macOS"
        case Int(SPUNoUpdateFoundReason.hardwareDoesNotSupportARM64.rawValue): why = "версия только для Apple Silicon"
        default:                                                             why = "причина не указана"
        }
        let latestItem = e.userInfo[SPULatestAppcastItemFoundKey] as? SUAppcastItem
        let latest = latestItem?.displayVersionString
        kbLog("updater: апдейта нет — \(why)\(latest.map { ", свежайшая в фиде \($0)" } ?? "")")
        offerBetaIfNewerExists(latestItem)
    }

    /// «У ВАС ПОСЛЕДНЯЯ ВЕРСИЯ», КОГДА НОВЕЕ ЕСТЬ, НО ОНА БЕТА (задача 107).
    ///
    /// Это не баг, но выглядит багом, и в отзыве это видно построчно: человек честно нажимает
    /// «Проверить обновления», Sparkle честно отвечает «установлена последняя версия», а на сайте в
    /// это же время лежит версия новее. Он делает единственный доступный вывод: обновления сломаны.
    /// Правда же в том, что новее только бета, а бета-канал у него выключен, и об этом ему никто не
    /// сказал ни словом.
    ///
    /// Поэтому после ответа «нечего ставить» мы смотрим, что за версия лежит в фиде самой свежей.
    /// Если она НОВЕЕ нашей, значит существует сборка, которую мы сознательно не берём, и человеку
    /// про неё говорим сами, вместе с кнопкой включить бета-канал.
    ///
    /// ⚠️ ЧЕСТНО ПРО ГРАНИЦУ ЗНАНИЯ. Отдаёт ли Sparkle в `SPULatestAppcastItemFoundKey` сборку из
    /// ЧУЖОГО канала или уже отфильтрованную, из документации не следует, а проверить это можно
    /// только на живой бете новее нашей: сейчас такой в фиде нет. Код написан так, что оба ответа
    /// безопасны. Пришла версия новее — говорим о ней. Пришла отфильтрованная (не новее) — молчим,
    /// как молчали раньше, и ни одного ложного сообщения не появляется. Проверить на следующем же
    /// бета-релизе: `Tools/updateprobe` умеет притвориться клиентом любой версии.
    private func offerBetaIfNewerExists(_ latest: SUAppcastItem?) {
        guard !AppSettings.shared.betaChannel else { return }   // человек и так на бете, говорить не о чем
        guard let latest, let ver = latest.displayVersionString as String? else { return }
        let mine = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        guard ver.compare(mine, options: .numeric) == .orderedDescending else { return }
        kbLog("updater: в фиде есть \(ver), новее нашей \(mine), но бета-канал выключен — предлагаю включить")
        DispatchQueue.main.async {
            AppBanner.shared.show(
                title: L10n.t("upd.betaExistsTitle"),
                body: String(format: L10n.t("upd.betaExistsBody"), ver),
                actions: [.init(title: L10n.t("upd.betaExistsYes"), coral: true) {
                    AppSettings.shared.betaChannel = true
                    NotificationCenter.default.post(name: .updaterStatusChanged, object: nil)
                    UpdaterController.shared.checkNow()
                }])
        }
    }

    @objc(updater:willDownloadUpdate:withRequest:)
    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        kbLog("updater: качаю \(item.displayVersionString)")
    }

    @objc(updater:failedToDownloadUpdate:error:)
    func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: Error) {
        kbLog("updater: не скачалось \(item.displayVersionString) — \(error.localizedDescription)")
    }

    @objc(updater:willScheduleUpdateCheckAfterDelay:)
    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        kbLog("updater: следующая проверка через \(Int(delay / 60)) мин")
    }

    /// Любой обрыв цикла проверки. `noUpdateError` — это не обрыв, а нормальный ответ «нечего ставить»,
    /// его уже написал `updaterDidNotFindUpdate`, второй раз не дублируем.
    /// Последний сбой проверки обновлений: текст для человека и когда случился. `nil` — всё в порядке.
    ///
    /// ⚠️ ЗАВЕДЕНО, ПОТОМУ ЧТО СБОЙ БЫЛ МОЛЧАЛИВЫМ (03.08.2026). Раньше эта функция только писала в
    /// лог, и человек не узнавал ничего: жмёт «Проверить обновления», а в ответ тишина. Ровно так
    /// выглядела жалоба («скачал с сайта, пару дней обновлялось, потом перестало, нажимаю проверить
    /// и ничего не происходит») и ровно это видно в отчёте с Intel-мака, где в логе висело
    /// «код 1005» — Sparkle отказывался обновлять приложение, запущенное не из «Программ».
    ///
    /// Причин, по которым проверка срывается, много и все они снаружи: нет сети, VPN режет домен,
    /// корпоративный фильтр, антивирус, запуск не из «Программ». Мы ни одну из них не исправим,
    /// но человек ОБЯЗАН узнать, что обновления не работают, иначе он месяцами сидит на старой
    /// версии и жалуется на давно починенное. Половина нашей почты именно такая.
    static private(set) var lastFailure: (text: String, at: Date)?

    /// Когда в последний раз проверка ЗАВЕРШИЛАСЬ УСПЕШНО (неважно, нашла обновление или нет).
    /// По ней считаем «давно не проверялось»: одиночный сбой это шум, две недели тишины это поломка.
    static var lastSuccessfulCheck: Date? {
        UpdaterController.shared.controller?.updater.lastUpdateCheckDate
    }

    /// Сколько дней тишины считаем поводом сказать вслух. Неделя: при интервале в два часа это
    /// восемьдесят с лишним неудачных попыток подряд, случайностью такое уже не объяснить.
    static let staleAfterDays = 7

    /// Проверки не проходят достаточно долго, чтобы об этом сказать.
    static var updatesLookBroken: Bool {
        // Сам выключил проверки — не наше дело напоминать.
        guard UpdaterController.shared.automaticChecks else { return false }
        guard let last = lastSuccessfulCheck else { return lastFailure != nil }
        return Date().timeIntervalSince(last) > Double(staleAfterDays) * 86400
    }

    @objc(updater:didAbortWithError:)
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let e = error as NSError
        guard e.code != Int(SUError.noUpdateError.rawValue) else { return }
        kbLog("updater: проверка сорвалась — \(e.localizedDescription) (код \(e.code))")
        Self.lastFailure = (e.localizedDescription, Date())
        DispatchQueue.main.async { NotificationCenter.default.post(name: .updaterStatusChanged, object: nil) }
    }

    /// YES lets Keyboop schedule an immediate relaunch. Sparkle still attempts
    /// installation at a normal quit independently of the retained handler.
    @objc(updater:willInstallUpdateOnQuit:immediateInstallationBlock:)
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                 immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        updateIsPrepared(version: item.displayVersionString, install: immediateInstallHandler)
        return true
    }

    func updateIsPrepared(version: String, install: @escaping () -> Void) {
        pendingVersion = version
        pendingInstall = install
        if AppSettings.shared.silentAutoUpdate {
            noteSilentModeEnabled()
        } else {
            showPendingUpdate()
        }
    }

    /// Тихая установка только когда реально никто не мешает.
    ///
    /// ⚠️ Отказ ПЕРЕВЗВОДИТ ожидание простоя (28.07). Раньше отказ был тупиком: ждали простоя один
    /// раз, при занятости молча выходили — и апдейт висел до перезапуска приложения. Плюс ни строки
    /// в лог, из-за чего этот путь и был невидим при разборе.
    private func installWhenClear() {
        guard pendingInstall != nil else { return }
        // ⚠️ Тумблер могли ВЫКЛЮЧИТЬ уже после того, как мы взвели ожидание (найдено ревью 28.07:
        // человек включил тихий режим, дочитал подпись, передумал — а мы через 5 минут молча
        // подменяли бинарь и перезапускались вопреки явному «нет»). Правило проекта: установка
        // только с согласия пользователя.
        guard AppSettings.shared.silentAutoUpdate else {
            showPendingUpdate()
            return
        }
        // Причины отказа. Модель качается без возобновления (до 1.6 ГБ), а перезапуск её убьёт;
        // запись хоткея держит движок отключённым, перезапуск посреди неё — гарантированная путаница.
        let reason: String?
        if CallRecorder.shared.isBusy { reason = "идёт или завершается запись звонка" }
        else if AudioImporter.shared.isRunning { reason = "идёт импорт аудио" }
        else if VoiceController.shared.hasPendingDictationWork { reason = "идёт диктовка или обработка текста" }
        else if ModelDownloader.shared.downloadingName != nil { reason = "качается модель" }
        else if HotkeyRecording.active { reason = "идёт запись комбинации" }
        else if NSApp?.windows.contains(where: { $0.isVisible && $0.canBecomeKey }) == true { reason = "открыто окно" }
        else { reason = nil }
        guard let reason else { installPendingNow(); return }
        // ⚠️ Логируем только СМЕНУ причины. Ожидание перевзводится каждые ~20с, и строка на каждый
        // отказ забивала бы лог целиком: за сутки это сотни килобайт, а в багрепорт уходит хвост
        // из 300 строк — то есть шум вытеснил бы всё полезное (найдено ревью 28.07).
        if reason != lastDeferReason {
            lastDeferReason = reason
            kbLog("updater: тихая установка отложена (\(reason)) — жду простоя снова")
        }
        IdleMonitor.shared.waitForIdle(threshold: idleThreshold) { [weak self] in self?.installWhenClear() }
    }

    func cancelSilentWait() {
        synchronizeDownloads()
        showPendingUpdate()
    }

    func noteSilentModeEnabled() {
        synchronizeDownloads()
        guard pendingInstall != nil else { return }
        pendingSafety?.cancel()
        pendingSafety = nil
        lastDeferReason = nil
        armSilentFallback()
        IdleMonitor.shared.waitForIdle(threshold: idleThreshold) { [weak self] in self?.installWhenClear() }
    }
}
