import AppKit
import Sparkle

/// Sparkle asks before download in ordinary mode. In silent mode a prepared update
/// may relaunch Keyboop during idle time; Sparkle can also install it on quit.
final class UpdaterController: NSObject, SPUUpdaterDelegate {
    static let shared = UpdaterController()

    private let defaults: UserDefaults
    private let now: () -> Date
    private let schedule: (TimeInterval, DispatchWorkItem) -> Void
    private var availableBeta: String?

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
         schedule: @escaping (TimeInterval, DispatchWorkItem) -> Void = {
             DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1)
         }) {
        self.defaults = defaults
        self.now = now
        self.schedule = schedule
        super.init()
    }

    private var controller: SPUStandardUpdaterController?
    private var pendingInstall: (() -> Void)?       // immediateInstallHandler от Sparkle, ждёт решения
    private(set) var pendingVersion = ""
    private let idleThreshold: TimeInterval = 300    // 5 минут простоя для тихой установки
    private var lastDeferReason: String?             // чтобы не писать одну и ту же причину отказа в лог

    /// Колбэк в AppDelegate: показать наше уведомление, что версия `$0` готова к установке.
    var onUpdateReady: ((String) -> Void)?

    static var hasFeed: Bool {
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              !feed.contains(where: \.isWhitespace), feed.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URLComponents(string: feed), url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil, url.fragment == nil,
              url.url != nil,
              let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String
        else { return false }
        // Use the original authority. URLComponents can normalize an empty
        // port away or return nil for an overflowing one. See configure-updates.py.
        let authority = feed.dropFirst("https://".count).prefix { $0 != "/" && $0 != "?" }
        guard authority.range(of: #"^(?:\[[a-fA-F0-9:.]+\]|[^\[\]:@%\\]+)(?::[0-9]+)?$"#,
                              options: .regularExpression) != nil,
              url.rangeOfPort == nil || (1...65535).contains(url.port ?? 0) else { return false }
        if authority.first == "[", let end = authority.firstIndex(of: "]") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(authority[..<end].dropFirst()), &address) == 1 else { return false }
        }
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
        kbLog("updater: нажата проверка вручную (версия \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"), канал \(AppSettings.shared.betaChannel ? "beta" : "стабильный"))")
        if pendingInstall != nil {
            NSApp?.activate(ignoringOtherApps: true)
            showPendingUpdate()
            return
        }
        guard Self.hasFeed else {
            NSWorkspace.shared.open(URL(string: "https://github.com/maximmarch/keyboop/releases")!)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }

    // If no idle period occurs, surface the prepared update. The installation
    // handler remains usable even after the banner has disappeared.
    private let silentFallbackTTL: TimeInterval = 3600
    private var silentFallback: DispatchWorkItem?

    private func armSilentFallback() {
        silentFallback?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingInstall != nil else { return }
            kbLog("updater: тихо поставить \(self.pendingVersion) не вышло за \(Int(self.silentFallbackTTL / 60)) мин — показываю плашку")
            self.showPendingUpdate()
        }
        silentFallback = work
        schedule(silentFallbackTTL, work)
    }

    private func showPendingUpdate() {
        guard pendingInstall != nil else { return }
        IdleMonitor.shared.stop()
        silentFallback?.cancel()
        silentFallback = nil
        lastDeferReason = nil
        onUpdateReady?(pendingVersion)
    }

    func installPendingNow() {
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
        rememberBeta(in: appcast.items, signed: appcast.signingValidationStatus == .succeeded,
                     currentVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        let top = appcast.items.first?.displayVersionString ?? "?"
        kbLog("updater: фид получен, записей \(appcast.items.count), верхняя \(top)")
    }

    @objc(updater:didFindValidUpdate:)
    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        recordSuccessfulCheck()
        kbLog("updater: найден апдейт \(item.displayVersionString)\(item.isCriticalUpdate ? " (критический)" : "")")
    }

    @objc(updaterDidNotFindUpdate:error:)
    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        recordSuccessfulCheck()
        let e = error as NSError
        // Sparkle кладёт сюда ПРИЧИНУ отказа. Без неё «апдейта нет» неотличимо от «мы его отбраковали».
        let why: String
        let reason = e.userInfo[SPUNoUpdateFoundReasonKey] as? Int
        switch reason {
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
        guard reason == Int(SPUNoUpdateFoundReason.onLatestVersion.rawValue) ||
                reason == Int(SPUNoUpdateFoundReason.onNewerThanLatestVersion.rawValue),
              e.userInfo[SPUNoUpdateFoundUserInitiatedKey] as? Bool == true,
              !AppSettings.shared.betaChannel, let ver = availableBeta else { return }
        offerBeta(version: ver)
    }

    // Sparkle filters channels before reporting its no-update result. Only the
    // original verified appcast can identify a newer beta when the channel is off.
    func rememberBeta(in items: [SUAppcastItem], signed: Bool, currentVersion: String?) {
        availableBeta = nil
        guard signed, !AppSettings.shared.betaChannel, let currentVersion else { return }
        let comparator = SUStandardVersionComparator.default
        let beta = items.filter {
            $0.channel == "beta" && $0.isMacOsUpdate && !$0.isDeltaUpdate && !$0.isInformationOnlyUpdate &&
            $0.minimumOperatingSystemVersionIsOK && $0.maximumOperatingSystemVersionIsOK &&
            $0.arm64HardwareRequirementIsOK && $0.minimumUpdateVersionIsOK &&
            comparator.compareVersion($0.versionString, toVersion: currentVersion) == .orderedDescending
        }.max { comparator.compareVersion($0.versionString, toVersion: $1.versionString) == .orderedAscending }
        availableBeta = beta?.displayVersionString
    }

    private func offerBeta(version ver: String) {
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

    // SULastCheckTime advances on a failed request. Keep the successful check
    // and the first failed attempt independently across application restarts.
    private var checkHistory: [String: Any] {
        get { defaults.dictionary(forKey: "KeyboopUpdateCheckHistory") ?? [:] }
        set { defaults.set(newValue, forKey: "KeyboopUpdateCheckHistory") }
    }

    var lastSuccessfulCheck: Date? { checkHistory["success"] as? Date }
    var lastCheckError: String? { checkHistory["error"] as? String }

    func checksAreStale(automatic: Bool) -> Bool {
        guard automatic, let since = lastSuccessfulCheck ?? checkHistory["firstFailure"] as? Date else { return false }
        return now().timeIntervalSince(since) >= 7 * 86400
    }

    private func recordSuccessfulCheck() {
        checkHistory = ["success": now()]
        notifyStatusChanged()
    }

    private func notifyStatusChanged() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: .updaterStatusChanged, object: nil) }
    }

    @objc(updater:didAbortWithError:)
    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let e = error as NSError
        guard e.domain != SUSparkleErrorDomain || e.code != Int(SUError.noUpdateError.rawValue) else { return }
        kbLog("updater: проверка сорвалась — \(e.localizedDescription) (код \(e.code))")
        var history = checkHistory
        if history["firstFailure"] == nil { history["firstFailure"] = now() }
        history["error"] = e.localizedDescription
        checkHistory = history
        notifyStatusChanged()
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
        else if case .downloading = SageRuntime.shared.state { reason = "скачивается SAGE" }
        else if [PredictionRuntime.shared, .dictation].contains(where: { $0.isDownloading || $0.isImporting }) {
            reason = "скачивается или импортируется GGUF"
        }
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
        lastDeferReason = nil
        armSilentFallback()
        IdleMonitor.shared.waitForIdle(threshold: idleThreshold) { [weak self] in self?.installWhenClear() }
    }
}
