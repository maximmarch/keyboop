import AppKit
import AVFoundation

/// Оркестратор голосового ввода (диктовка): hold-хоткей → запись → transcribe.cpp →
/// вставка БЕЗ буфера (принцип №1). Всё локально, без сети (принцип №2).
final class VoiceController {
    // Resolve the archive only on begin(), never when the event tap queries recording state.
    static let shared = VoiceController { PersonalDictionary.shared.snapshot(for: $0) }
    private let vocabularyForApp: (String) -> PersonalVocabulary
    private let settings = AppSettings.shared
    private let recorder = AudioRecorder()
    private let layout = LayoutManager()
    private var engine: TranscribeBridge?
    private var preloadWhenIdle = false  // main queue
    private var starting = false   // begin() уже запустил async-старт — не запускать второй (гонка)
    private var abortStart = false // end()/cancel() пришёл во время async-старта → прервать его
    /// СИНХРОННЫЙ флаг намерения: true с момента begin() и до остановки записи. Источник истины
    /// для toggle (EventTap), т.к. begin() асинхронный и recorder.isRecording в момент toggle ещё false.
    /// Прокси к атомарному VoiceGate: колбэк CGEventTap читает это СИНХРОННО, а сам begin/end
    /// уезжает на main (см. VoiceGate — там причина). Семантика прежняя: «намерение записывать».
    var isActive: Bool { VoiceGate.isActive }
    /// Сериализация транскрипции: новая ЗАПИСЬ может начаться, пока прошлая транскрибируется
    /// (запись и whisper независимы), но сами whisper-вызовы — строго по одному (не реентерабельно).
    /// ⚠️ QoS ЗАДАН ЯВНО (01.08.2026). Без него очередь получала неопределённый приоритет и для
    /// планировщика была равна интерактивной работе — а распознавание занимает все выделенные ядра
    /// на секунды. Отсюда заикание звука в других программах во время диктовки.
    /// Берём `.userInitiated`, а НЕ `.utility`: человек нажал хоткей и ждёт результат, поэтому нам
    /// нужны производительные ядра. `.utility` на Apple Silicon уводит поток на экономичные, и
    /// распознавание стало бы втрое дольше — это ухудшение, а не улучшение.
    private let transcribeQueue = DispatchQueue(label: "ru.keyboop.voice.transcribe", qos: .userInitiated)
    private var transcribing = 0   // сколько клипов сейчас в транскрипции (для индикатора)
    private var transcribeGen = 0              // генерации задач транскрипции (main-only)
    private var liveTranscriptions = Set<Int>()  // ещё не завершившиеся генерации (main-only)
    /// Поколения, которые надо положить ТОЛЬКО в историю, без вставки в поле (отмена по Escape, R37).
    private var historyOnlyGens = Set<Int>()
    private var sessionPostProcess: VoicePostProcessor.DictationRequest?
    /// Keep the app and its active project's immutable vocabulary together across async recognition.
    private var sessionContext: (bundleID: String, vocabulary: PersonalVocabulary)?
    private final class Destination {
        let target = TextReplacer.Target.capture(dictation: true)
        var receipts: [TextReplacer.Target.DictationReceipt] = []
        var indicatorClick: (event: TextReplacer.Target.IndicatorClick, recording: TextReplacer.Target)?
    }
    private var sessionTarget: Destination?
    private let waitingDestinations = NSHashTable<Destination>.weakObjects()
    private let deliveryOrder = VoiceDeliveryQueue()
    private let receiptQueue = DispatchQueue(label: "ru.keyboop.dictation.receipts", qos: .userInitiated)
    private let recoveryBanner = AppBanner()
    private var recoverableText: [String] = []
    private var recoveryGeneration = 0
    private var sessionRecognition = VoiceRecognitionJob()
    private var sessionModelID = ""
    private var sessionLanguage = "auto"
    private var previewJob = VoiceRecognitionJob()
    private var finalTasks: [Int: Task<Void, Never>] = [:]
    // Accessed exclusively on transcribeQueue.
    private var streamOwner: Int?
    private var streamSampleCount = 0
    private let loadedStateLock = NSLock()
    private struct ModelPackage: Equatable {
        let id: String
        let path: String
        // A verified replacement can have the same installation path and model ID.
        let fileNumber: UInt64?
    }
    private var readyModel: (package: ModelPackage, supportsStreaming: Bool)?
    /// Фоновая нарезка длинных диктовок на естественных паузах во время записи.
    private var pauseSession: LivePauseSession?

    // MARK: - Live HUD (нативный стриминг + безопасный превью-драфт)

    private var recordingSessionToken = 0
    private let liveLock = NSLock()
    private var nativeStreamSessionId = 0
    private var nativeStreamStarted = false
    private var nativeStreamSamples: [Float] = []
    private var nativeStreamDrainScheduled = false
    private var nativeStreamOverrun = false
    private var previewSessionId = 0
    private var preview: VoicePreview?
    private var previewCommittedPrefix = ""
    private var lastLiveHudText = ""

    /// Снять невостребованную пометку «только в историю».
    ///
    /// Ставится она при отмене на СЛЕДУЮЩЕЕ поколение (`transcribeGen + 1`) в расчёте, что его
    /// заведёт текущая запись. Если запись до расшифровки не дошла, поколение не создаётся и метка
    /// остаётся ждать чужую диктовку. Зовётся из каждой ветки раннего выхода `end()`.
    private func dropPendingHistoryOnly() {
        if historyOnlyGens.remove(transcribeGen + 1) != nil {
            kbLog("voice: снял невостребованную пометку «только в историю» (запись не дошла до расшифровки)")
        }
    }

    enum State { case idle, recording, processing }
    var onStateChange: ((State) -> Void)?

    init(vocabularyForApp: @escaping (String) -> PersonalVocabulary) {
        self.vocabularyForApp = vocabularyForApp
        recorder.setLevelHook { rms in
            VoiceIndicator.shared.pushLevel(rms)
            MenuBarController.shared?.pushLevel(rms)
        }
        recorder.onDied = { [weak self] capture, reason in
            guard let self else { return }
            kbLog("voice: вход недоступен, завершаю сохранённую часть диктовки")
            self.end(interruptedCapture: capture)
            VoiceIndicator.shared.showToast(capture.hasSignal ? L10n.t("voice.inputInterrupted") : reason)
        }
        // The singleton also owns warm capture sessions and a pending microphone
        // prompt. Neither needs an active keyboard binding in order to be stopped.
        NotificationCenter.default.addObserver(forName: VoiceGate.didDisable, object: nil, queue: .main) {
            [weak self] _ in
            self?.abortHold()
            self?.recorder.releaseNow()
        }
        setupMemoryPressureUnload()
    }

    /// ОСНОВНОЙ триггер выгрузки модели (~1.5 ГБ): системный memory pressure, а не таймер.
    /// Урок регрессии 0.2.58 (баг-репорт): выгрузка по 5-минутному будильнику заставляла
    /// перегружать модель почти на каждую диктовку (750–1550мс + всплеск аллокации 1.5 ГБ + циклы
    /// init/free Metal-контекста ggml) — «стало дольше и подтормаживает». Правильная семантика:
    /// пока памяти хватает — модель живёт (мгновенная диктовка); система прижала память (.warning/
    /// .critical) и мы простаиваем — отдаём немедленно. Таймер остаётся страховкой на долгий простой.
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var lastVoiceUseAt = Date.distantPast   // последняя диктовка (main-only) — для анти-карусели
    private func setupMemoryPressureUnload() {
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler { [weak self] in
            guard let self else { return }
            guard self.loadedStateLock.withLock({ self.readyModel != nil }), self.transcribing == 0, !self.isActive, !self.recorder.isRecording
            else { return }   // заняты диктовкой — не дёргаем; таймер/следующее событие доберёт
            // КАРУСЕЛЬ ПЕРЕЗАГРУЗОК (баг-репорт): крупная модель сама создаёт
            // warning-давление → мы выгружаем → следующая диктовка платит за перезагрузку →
            // снова давление, по кругу каждые полчаса. Warning в течение 10 минут после последней
            // диктовки игнорируем — пользователь РАБОТАЕТ; по warning выгружаем только в простое.
            // Critical уважаем всегда: системе реально плохо — отдаём немедленно.
            let ev = DispatchSource.MemoryPressureEvent(rawValue: self.memoryPressureSource?.data ?? 0)
            if !ev.contains(.critical), Date().timeIntervalSince(self.lastVoiceUseAt) < 600 {
                kbLog("voice: memory warning в активной сессии диктовок — модель НЕ выгружаю")
                return
            }
            self.modelIdleRelease?.cancel(); self.modelIdleRelease = nil
            self.transcribeQueue.async { [weak self] in
                self?.unloadEngineOnQueue()
                kbLog("voice: системе не хватает памяти (pressure) — модель выгружена")
            }
        }
        src.resume()
        memoryPressureSource = src
    }

    /// Предзагрузка модели в фоне (на старте приложения, если голос включён и модель есть) — чтобы
    /// ПЕРВОЕ нажатие диктовки не платило за загрузку.
    func preload() {
        guard settings.voiceEnabled else { preloadWhenIdle = false; return }
        guard !starting, !isActive, !recorder.isRecording, transcribing == 0,
              !AudioImporter.shared.isRunning, !CallRecorder.shared.isBusy else {
            preloadWhenIdle = true
            return
        }
        preloadWhenIdle = false
        guard let targetId = installedModelID(preferring: settings.voiceModel) else { return }
        DispatchQueue.global(qos: .utility).async { _ = AVCaptureDevice.default(for: .audio) }
        if settings.voiceUnloadAfterDictation {
            kbLog("voice: прогрев модели пропущен — включена выгрузка после каждой диктовки")
            releaseModelsNow()
            return
        }
        transcribeQueue.async { [weak self] in
            guard let self else { return }
            guard self.streamOwner == nil else {
                DispatchQueue.main.async { self.preloadWhenIdle = true }
                return
            }
            self.loadModelIfNeeded(targetId)
            DispatchQueue.main.async { [weak self] in self?.scheduleModelRelease() }
        }
    }

    // MARK: - Модель

    static var modelsDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keyboop/models", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }
    static func modelPath(_ name: String) -> String {
        ModelDownloader.resolvedModelPath(for: name)
    }
    private func installedModelID(preferring preferred: String) -> String? {
        if let installed = ModelDownloader.runtimeModel(for: preferred) { return installed.id }
        if ModelDownloader.shared.isInstalled(preferred) { return preferred }  // uncatalogued legacy Whisper
        guard let fallback = ModelDownloader.firstInstalledModelId() else { return nil }
        return ModelDownloader.runtimeModel(for: fallback)?.id ?? fallback
    }
    var modelInstalled: Bool { ModelDownloader.shared.isInstalled(settings.voiceModel) }
    var availableModelID: String? { installedModelID(preferring: settings.voiceModel) }
    var hasUsableModel: Bool { availableModelID != nil }
    /// Зовётся, когда диктовку нажали, а модели нет — UI предложит скачать.
    var onNeedModel: (() -> Void)?

    // MARK: - Hold-to-talk

    /// Зажали хоткей диктовки. ВАЖНО: НЕ блокируем по «идёт транскрипция прошлого клипа» — запись и
    /// whisper независимы (баг «не сработало с первого раза»: новую запись глушил busy предыдущей).
    func begin(forcePostProcess: Bool = false) {
        guard settings.voiceEnabled else { return }
        if starting { kbLog("voice: begin пропущен — старт уже идёт"); return }
        if recorder.isRecording { kbLog("voice: begin пропущен — запись уже идёт"); return }
        VoiceGate.set(true)            // СИНХРОННО: намерение записывать — toggle сразу видит активность
        starting = true
        abortStart = false
        sessionPostProcess = VoicePostProcessor.DictationRequest(explicit: forcePostProcess)
        let destination = Destination()
        waitingDestinations.add(destination)
        sessionTarget = destination
        // Keep the existing voice profile, but never lend the front application's
        // private entries to a different process hosting the focused editor.
        let receiver = destination.target.dictationReceiverPID.flatMap {
            NSRunningApplication(processIdentifier: $0)?.bundleIdentifier
        }
        sessionContext = (Engine.frontmostBundleID(), vocabularyForApp(receiver ?? ""))
        sessionRecognition = VoiceRecognitionJob()
        lastVoiceUseAt = Date()        // маркер «пользователь диктует» для анти-карусели pressure-выгрузки
        Task { @MainActor [self] in
            defer {
                starting = false
                if !recorder.isRecording { sessionTarget = nil; sessionContext = nil }
            }
            // Доступ к микрофону — ПЕРВЫМ (даже без модели), чтобы новый юзер увидел системный промпт.
            guard !abortStart, settings.voiceEnabled else { VoiceGate.set(false); return }
            guard await AudioRecorder.requestAccess() else {
                kbLog("voice: нет доступа к микрофону"); Sounds.beep(); VoiceGate.set(false); sessionPostProcess = nil; return
            }
            if abortStart || !settings.voiceEnabled { kbLog("voice: старт прерван (отпустили до начала записи)"); VoiceGate.set(false); sessionPostProcess = nil; setState(.idle); return }
            guard let activeId = installedModelID(preferring: settings.voiceModel) else {
                kbLog("voice: нет модели распознавания — предлагаем скачать")
                VoiceGate.set(false); sessionPostProcess = nil; onNeedModel?(); return
            }
            // Загрузка модели — строго на transcribeQueue, НЕ на @MainActor.
            // whisper_init_from_file_with_params() читает модель с диска (75–1500+ МБ) несколько секунд.
            // Вызов на main thread замораживал RunLoop: CGEventTap переставал отвечать → весь ввод
            // (мышь, клавиатура) зависал до конца загрузки. Serializes с preload() — оба на одной очереди.
            // ТОЛЬКО если диктовать будет whisper. Раньше грузили безусловно — при движке Parakeet
            // (дефолт!) это впустую тянуло с диска 1.5 ГБ и задерживало старт записи на секунды,
            // а в dev-домене (модель `small` не скачана) давало «модель не загрузилась» на каждой
            // диктовке. Parakeet свою модель грузит сам в transcribe() и греется в preload().
            //
            // БЕЗ ОЖИДАНИЯ (баг-репорт: «старт диктовки стал дольше»): раньше begin() ждал
            // загрузку ЦЕЛИКОМ (large-v3-turbo ~1.2с) и только потом включал микрофон. Записи модель
            // не нужна, а транскрипция встаёт на transcribeQueue ПОЗАДИ загрузки — порядок гарантирует
            // сама очередь. Параллельно: старт мгновенный, загрузка прячется под время речи.
            sessionModelID = activeId
            sessionLanguage = languageForTranscribe(modelID: activeId)
            let job = sessionRecognition
            job.enqueue(on: transcribeQueue) { [weak self] in
                if !job.isCancelled { self?.loadModelIfNeeded(activeId) }
            }
            if abortStart { VoiceGate.set(false); sessionPostProcess = nil; setState(.idle); return }
            do {
                self.recordingSessionToken &+= 1
                let sessionToken = self.recordingSessionToken
                let streamLang = self.sessionLanguage
                let wantStreamingHUD = self.settings.voiceStreaming
                self.configureLiveSession(sessionToken: sessionToken, language: streamLang,
                                          modelId: activeId, showDraft: wantStreamingHUD)
                // The stream and recorder must start at the same sample, including warm microphone starts.
                try recorder.start()
                if sessionPostProcess?.provider == .builtIn, sessionPostProcess?.authorized == true {
                    PredictionRuntime.dictation.prepareForDictation()
                }
                if abortStart { abortHold(); return }
                setState(.recording)
                playCue(startSound)    // восходящее «тук-тук» — пошла запись
            } catch {
                kbLog("voice: старт записи не удался: \(error)")
                job.cancel()
                self.invalidateLiveSession()
                self.recorder.setChunkHook(nil)
                self.pauseSession?.cancel()
                self.pauseSession = nil
                self.cancelNativeStreamOnQueue(owner: self.recordingSessionToken)
                sessionPostProcess = nil
                VoiceGate.set(false); setState(.idle)
            }
        }
    }

    /// Отпустили хоткей — стоп, транскрипция, вставка.
    func end() { end(interruptedCapture: nil) }

    func endFromIndicator(session: Int, click: TextReplacer.Target.IndicatorClick?) {
        guard recorder.isRecording, recordingSessionToken == session else { return }
        if let click, let current = sessionTarget {
            for pending in waitingDestinations.allObjects where pending.indicatorClick == nil {
                pending.indicatorClick = (click, current.target)
            }
        } else { sessionTarget = nil } // No matching tap event. Preserve the text without typing.
        end()
    }

    private func end(interruptedCapture: AudioRecorder.Recording?) {
        // Отпустили/нажали стоп ДО того как async-begin реально завёл запись — прерываем старт.
        if interruptedCapture == nil && starting && !recorder.isRecording {
            abortStart = true; VoiceGate.set(false); sessionPostProcess = nil; dropPendingHistoryOnly()
            kbLog("voice: end во время старта — прерываю запуск (запись ещё не пошла)")
            return
        }
        guard interruptedCapture != nil || recorder.isRecording else { VoiceGate.set(false); sessionPostProcess = nil; dropPendingHistoryOnly(); return }
        let target = sessionTarget
        sessionTarget = nil
        let autoEnter = interruptedCapture == nil && (settings.voiceAutoEnter || sendGestureRequested())
        let returnMods = CGEventFlags(rawValue: settings.voiceAutoEnterMods)
        let job = sessionRecognition
        let sessionID = recordingSessionToken
        let postProcess = sessionPostProcess
        let wantPostProcess = postProcess?.authorized == true
        let wantProofreading = settings.sageEnabled && settings.voiceSageProofreading && SageRuntime.shared.state == .ready
        sessionPostProcess = nil
        let (targetBundleID, vocabulary) = sessionContext ?? ("", .empty)
        sessionContext = nil
        recordingSessionToken &+= 1
        let usedNativeStream = liveLock.withLock { nativeStreamSessionId == sessionID }
        invalidateLiveSession()
        recorder.setChunkHook(nil)
        let activePauseSession = pauseSession
        pauseSession = nil
        let capture = interruptedCapture ?? recorder.stopWithLevel()
        let samples = capture.samples
        let rms = capture.rms
        let duration = Double(samples.count) / 16_000
        // Отсчёт «сколько человек ждал»: от отпускания клавиши до текста в поле. Время самого
        // whisper пишет WhisperBridge, но оно отвечает лишь за часть ожидания, а спрашивают всегда
        // про всё ожидание целиком.
        let stopStamp = CFAbsoluteTimeGetCurrent()
        VoiceGate.set(false)      // ЗАПИСЬ окончена → можно сразу начинать НОВУЮ (транскрипция идёт в фоне)
        playCue(stopSound)    // нисходящее «тук-тук» — запись остановлена (до транскрипции)
        kbLog("voice: \(samples.count) сэмплов, \(String(format: "%.1f", duration))с, RMS=\(String(format: "%.4f", rms))")
        // ⚠️ ПОМЕТКА «ТОЛЬКО В ИСТОРИЮ» ОБЯЗАНА СНИМАТЬСЯ НА КАЖДОМ ВЫХОДЕ ОТСЮДА (баг-репорт,
        // 03.08.2026, подтверждён логом трижды).
        //
        // Симптом: диктовка распознана, лежит в истории, копируется, но в поле не вставилась.
        // Причина: отмена по Escape метит СЛЕДУЮЩЕЕ поколение (`transcribeGen + 1`) в расчёте, что
        // его заберёт текущая запись. Но если запись до расшифровки не доходит — а после случайного
        // Escape она как раз почти всегда тихая, потому что человек уже молчит — поколение никто не
        // забирает, и метка висит. Её подбирает следующая, ни в чём не повинная диктовка, и молча
        // уезжает в историю вместо поля. В логе это выглядело так:
        //   16:51:40  отмена (Escape)
        //   16:51:40  тишина — пропуск            ← поколение не создано, метка осталась
        //   16:52:00  отменённая диктовка сохранена, 45 симв.   ← съело ЧУЖУЮ диктовку
        // Разрыв доходил до двух минут, поэтому связь никак не читалась.
        //
        // Escape тут не виноват: у автора хоткей диктовки ⌥`, а тильда прямо под Escape, задеть её
        // проще простого. Цена случайного нажатия должна быть нулевой, а не «съем следующую».
        //
        // ⚠️ Снимаем метку ТОЛЬКО в ветках раннего выхода, а НЕ здесь, до проверок. Отмена по
        // Escape зовёт `end()` сразу после того, как поставила метку, и снятие в начале функции
        // убило бы саму функцию «Отменённую всё равно сохранять»: текст поехал бы в поле, чего
        // человек как раз и не просил.

        // Слишком короткое нажатие (< 0.3 c) — просто отмена, без шума.
        guard duration >= 0.3 || (interruptedCapture != nil && capture.hasSignal) else {
            job.cancel()
            activePauseSession?.cancel()
            if usedNativeStream { cancelNativeStreamOnQueue(owner: sessionID) }
            dropPendingHistoryOnly()
            kbLog("voice: слишком коротко (\(String(format: "%.2f", duration))с) — отмена")
            recorder.releaseNow()   // отзыв #114: отброшенный подход не должен держать микрофон тёплым
            refreshIndicator(); return
        }
        // Тишина (нет сигнала) — не зовём whisper (иначе галлюцинации «Продолжение следует»).
        guard capture.hasSignal else {
            job.cancel()
            activePauseSession?.cancel()
            if usedNativeStream { cancelNativeStreamOnQueue(owner: sessionID) }
            dropPendingHistoryOnly()
            kbLog("voice: тишина (RMS \(String(format: "%.4f", rms))) — пропуск (микрофон молчал — мог быть занят другим приложением)")
            recorder.releaseNow()   // то же, что и у слишком короткой: держать микрофон не за чем
            refreshIndicator(); playCue(failSound)
            return
        }
        let lang = sessionLanguage
        let activeId = sessionModelID
        let cold = loadedStateLock.withLock { readyModel?.package.id != activeId }
        let contextDecision = VoiceContextProfileStore.shared.resolve(
            bundleID: targetBundleID,
            enabled: settings.voiceContextProfilesEnabled,
            globalNoFinalPeriod: settings.voiceNoFinalPeriod,
            globalNoCapital: settings.voiceNoCapital,
            globalNoEmDash: settings.voiceNoEmDash,
            globalPrompt: postProcess?.prompt ?? settings.voicePostProcessPrompt
        )
        if contextDecision.isProfileApplied {
            kbLog("voice: профиль=\(contextDecision.category.rawValue) (\(contextDecision.appName.isEmpty ? contextDecision.bundleID : contextDecision.appName))")
        }
        let extraBudget = (wantPostProcess ? 18.0 : 0) + (wantProofreading ? SageRuntime.dictationBudget : 0)
        let gen = beginTranscription(duration: duration, coldLoad: cold, extraBudget: extraBudget, job: job, pause: activePauseSession)
        refreshIndicator()   // НЕ setState(.processing) напрямую: отменённую диктовку считаем молча

        kbLog("voice: transcribe.cpp · модель=\(activeId) язык=\(lang) cold=\(cold) stream=\(usedNativeStream) aiPost=\(wantPostProcess)")
        finalTasks[gen] = Task { [weak self] in
            defer { job.stopWatching() }
            guard let self else { return }
            let recognitionStart = ProcessInfo.processInfo.systemUptime
            let text: String?
            if let activePauseSession {
                text = await activePauseSession.finishAndAssemble(recording: samples)
            } else if usedNativeStream,
                      let streamed = await self.finishNativeStreamOnQueue(sessionID: sessionID, samples: samples, job: job),
                      !streamed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                text = streamed
                kbLog("voice: stream финал \(streamed.count) симв.")
            } else {
                text = await self.transcribeWithEngine(samples: samples, language: lang, modelId: activeId, job: job)
            }

            kbLog("voice #\(gen): final ASR \(Int((ProcessInfo.processInfo.systemUptime - recognitionStart) * 1000)) ms")

            // Model work has left the shared queue (also true when pause chunks supplied
            // the entire text). Continue the same budget through cleanup, SAGE and AI.
            job.beginWork()
            defer { job.endWork() }
            guard let text, !Task.isCancelled, !job.isCancelled else {
                await MainActor.run {
                    job.checkDeadline()
                    guard self.discardTranscription(gen), !Task.isCancelled, !job.isCancelled else { return }
                    VoiceIndicator.shared.showToast(L10n.t("voice.recognitionFailed"))
                }
                return
            }
            let ghostsCleaned = WhisperGhosts.clean(text, modelID: activeId).trimmingCharacters(in: .whitespacesAndNewlines)
            let candidate = VoiceTextCleaner.clean(
                ghostsCleaned,
                languageHint: lang,
                removeFillers: self.settings.voiceRemoveFillers,
                collapseStutters: self.settings.voiceCollapseStutters
            )
            let cleaned = Self.preserveTerms(in: ghostsCleaned, candidate: candidate, vocabulary: vocabulary)
            var corrected = cleaned
            if wantProofreading, SageCorrectionText.supports(cleaned),
               await MainActor.run(body: { self.shouldProofread(gen) }) {
                await MainActor.run {
                    if !self.recorder.isRecording { VoiceIndicator.shared.showProcessing(L10n.t("voice.sage.checking")) }
                }
                let sageStart = ProcessInfo.processInfo.systemUptime
                let proofread = await SageRuntime.shared.correctDictation(cleaned) {
                    await MainActor.run { self.shouldProofread(gen) }
                }
                corrected = Self.preserveTerms(in: cleaned, candidate: proofread, vocabulary: vocabulary)
                kbLog("voice #\(gen): SAGE \(Int((ProcessInfo.processInfo.systemUptime - sageStart) * 1000)) ms")
            }
            var finalText = vocabulary.applyDictation(corrected, fallback: VoiceDictionary.shared.apply)
            var showFallbackToast = false

            // Personal pronunciations and spellings stay local, including on an explicit
            // AI shortcut. The ordinary dictionary can itself introduce a matching spelling.
            if wantPostProcess, let postProcess, !finalText.isEmpty,
               !vocabulary.hasDictationTerm(in: corrected), !vocabulary.hasDictationTerm(in: finalText) {
                let shouldRunLLM = await MainActor.run {
                    self.liveTranscriptions.contains(gen) && !self.historyOnlyGens.contains(gen) && postProcess.authorized
                }
                if shouldRunLLM {
                    await MainActor.run {
                        if !self.recorder.isRecording { VoiceIndicator.shared.showProcessing(L10n.t("voice.enhancing")) }
                    }
                    switch await VoicePostProcessor.shared.process(
                        finalText,
                        prompt: contextDecision.postProcessPromptOverride,
                        languageHint: lang, generationID: gen, dictation: postProcess
                    ) {
                    case .success(let enhanced):
                        guard vocabulary.allowsCorrection(from: finalText, to: enhanced) else { break }
                        finalText = enhanced
                        kbLog("voice: ai-post (\(postProcess.provider)) → \(enhanced.count) симв.")
                    case .failure(let err):
                        if case .cancelled = err { break }
                        if case .emptyInput = err { break }
                        kbLog("voice: ai-post отказ (\(err.diagnosticCode)) — отдаю исходный текст")
                        showFallbackToast = true
                    }
                }
            }

            let deliveredText = finalText
            let triggerFallbackToast = showFallbackToast
            await MainActor.run {
                // The main queue may have received a finished result and a timer event together.
                job.checkDeadline()
                if Task.isCancelled || job.isCancelled {
                    _ = self.discardTranscription(gen)
                    return
                }
                guard self.liveTranscriptions.contains(gen) else { return }
                job.stopWatching()
                let historyOnly = self.historyOnlyGens.contains(gen)
                let recording = VoiceHistory.DictationAudio(samples: samples, permission: self.settings.dictationAudioPermission)
                self.deliveryOrder.submit(gen) { advance in
                    self.deliver(
                        deliveredText, destination: target, autoEnter: autoEnter, returnMods: returnMods, stopStamp: stopStamp,
                        historyOnly: historyOnly, contextDecision: contextDecision, vocabulary: vocabulary, recording: recording
                    ) {
                        _ = self.endTranscription(gen)
                        self.historyOnlyGens.remove(gen)
                        self.refreshIndicator()
                        if triggerFallbackToast && !historyOnly {
                            VoiceIndicator.shared.showToast(L10n.t("voice.postprocess.fallbackToast"))
                        }
                        advance()
                    }
                }
            }
        }
    }

    /// Local cleanup and SAGE may add punctuation or reveal a new pronunciation, but
    /// cannot discard one already recognized, even for a dictation-only entry.
    private static func preserveTerms(in original: String, candidate: String, vocabulary: PersonalVocabulary) -> String {
        guard candidate != original else { return original }
        guard vocabulary.allowsCorrection(from: original, to: candidate),
              !vocabulary.hasDictationTerm(in: original) || vocabulary.preservesDictationTerms(from: original, to: candidate)
        else { return original }
        return candidate
    }

    @MainActor
    private func shouldProofread(_ generation: Int) -> Bool {
        settings.sageEnabled && settings.voiceSageProofreading &&
            liveTranscriptions.contains(generation) && !historyOnlyGens.contains(generation)
    }

    private func transcribeWithEngine(samples: [Float], language: String, modelId: String,
                                      job: VoiceRecognitionJob, allowEmptyPhrase: Bool = false) async -> String? {
        await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { continuation in
                job.enqueue(on: transcribeQueue) { [weak self] in
                    guard let self, !job.isCancelled else { return continuation.resume(returning: nil) }
                    self.loadModelIfNeeded(modelId)
                    guard let bridge = self.engine else { return continuation.resume(returning: nil) }
                    self.resetStreamOnQueue()
                    let text = job.run(prepare: bridge.clearAbort, interrupt: bridge.requestAbort) {
                        bridge.transcribe(samples: samples, language: language, allowEmptyPhrase: allowEmptyPhrase)
                    }
                    // A CPU retry may have released the GPU session and then failed to
                    // initialize its replacement. Invalidate both the cache and its HUD hint.
                    if !bridge.isReady { self.unloadEngineOnQueue() }
                    continuation.resume(returning: text)
                }
            }
        }, onCancel: { job.cancel() })
    }

    private func beginTranscription(duration: Double, coldLoad: Bool, extraBudget: Double,
                                    job: VoiceRecognitionJob, pause: LivePauseSession?) -> Int {
        transcribing += 1
        transcribeGen += 1
        let gen = transcribeGen
        liveTranscriptions.insert(gen)
        deliveryOrder.register(gen)
        let timeout = min(90, max(15, duration * 1.5)) + extraBudget + (coldLoad ? 60 : 0)
        job.watchActiveTime(timeout) { [weak self, weak pause, weak job] in
            guard let self else { return }
            let task = self.finalTasks[gen]
            guard self.discardTranscription(gen) else { return }
            kbLog("voice: транскрипция №\(gen) висит >\(Int(timeout))с — бросаю (поздний результат отброшу)")
            VoiceIndicator.shared.showToast(L10n.t("voice.stuck"))
            job?.cancel()
            pause?.cancel()
            task?.cancel()
        }
        return gen
    }

    /// true = задача ещё живая (сторож не срабатывал) — результат можно доставлять.
    private func endTranscription(_ gen: Int) -> Bool {
        guard liveTranscriptions.remove(gen) != nil else { return false }
        transcribing -= 1
        finalTasks.removeValue(forKey: gen)
        return true
    }

    private func discardTranscription(_ gen: Int) -> Bool {
        guard endTranscription(gen) else { return false }
        deliveryOrder.discard(gen)
        historyOnlyGens.remove(gen)
        refreshIndicator()
        return true
    }

    /// Индикатор после события: если сейчас пишем — recording; если ещё идёт транскрипция — processing;
    /// иначе — idle. Чтобы back-to-back диктовки не схлопывали индикатор раньше времени.
    ///
    /// ⚠️ ОТМЕНЁННАЯ ДИКТОВКА РАСПОЗНАЁТСЯ МОЛЧА (автор 31.07). Человек нажал Escape — для него
    /// диктовка закончилась, и всплывающая следом плашка «Распознаю» выглядит так, будто отмена не
    /// сработала. Текст всё равно посчитается и ляжет в историю, просто без показа процесса.
    /// Считаем по МНОЖЕСТВАМ, а не по счётчику: пока молчаливая расшифровка считается, человек уже
    /// мог начать обычную диктовку, и её плашку прятать нельзя. Плашка нужна, только если есть хотя
    /// бы одна живая расшифровка, которую ждут в поле.
    /// Идёт ли ПРЯМО СЕЙЧАС запись или расшифровка, результат которой ждут в поле.
    ///
    /// Условие дословно то же, что у плашки (`refreshIndicator`), и это не совпадение: «плашка
    /// висит» и «результата ещё нет» — одно и то же состояние. Нужен вставке последней диктовки
    /// (задача 242): свежая запись ложится в историю ПОСЛЕ доставки текста, поэтому во время
    /// записи и расшифровки `lastVisible()` отдаёт ПРЕДЫДУЩУЮ диктовку — хоткей вставил бы вчерашний
    /// текст, а через секунду в то же поле приехал бы свежий, и человек разбирал бы склейку.
    /// ⚠️ Только с главного потока: `liveTranscriptions` main-only.
    var hasPendingDictationWork: Bool { starting || isActive || recorder.isRecording || !liveTranscriptions.isEmpty }

    var isBusyWithDictation: Bool {
        recorder.isRecording || liveTranscriptions.contains(where: { !historyOnlyGens.contains($0) })
    }

    private func refreshIndicator() {
        if recorder.isRecording { setState(.recording) }
        else if liveTranscriptions.contains(where: { !historyOnlyGens.contains($0) }) { setState(.processing) }
        else { setState(.idle) }
    }

    // Свои звуковые метки записи (CueSynth): восходящее «тук-тук» на старте,
    // нисходящее — на стопе. Отличаются от звука конвертации. Инстансы держим
    // в свойствах (локальный NSSound освободился бы и оборвал звук). Подчиняются
    // общему переключателю звука и громкости (settings.soundEnabled / soundVolume).
    private let startSound = NSSound(data: CueSynth.startData)
    private let stopSound  = NSSound(data: CueSynth.stopData)
    private let failSound  = NSSound(data: CueSynth.failData)
    private func playCue(_ sound: NSSound?) {
        guard settings.voiceSoundEnabled, !Sounds.allMuted, let sound else { return }
        // Ноль на ползунке = не играть вовсе (задача #60): иначе ползунок врёт, а звук «есть,
        // но не слышно» ещё и будит аудиоустройство.
        let vol = max(0, min(1, settings.voiceSoundVolume))
        guard vol > 0 else { return }
        sound.stop()   // на случай быстрого повторного вызова — переиграть с начала
        sound.volume = Float(vol)
        sound.play()
    }

    /// Отмена текущей диктовки (Escape) — запись отбрасываем, ничего не вставляем.
    func cancel() {
        if starting && !recorder.isRecording {   // отмена во время async-старта — прерываем запуск
            abortStart = true; VoiceGate.set(false)
            kbLog("voice: отмена во время старта — прерываю запуск")
            return
        }
        guard recorder.isRecording else { VoiceGate.set(false); return }
        // ОТМЕНА С СОХРАНЕНИЕМ В ИСТОРИЮ (R37, выключено по умолчанию). Человек просил: «нажал
        // Escape — пусть всё равно распознает и положит куда-нибудь». Идём ТЕМ ЖЕ путём, что и
        // обычное завершение, чтобы не заводить второй конвейер транскрипции со своими проверками
        // длительности, тишины и сторожем; отличие ровно одно и оно в самом конце — в поле ничего не
        // вставляем. Поколение помечаем в множестве, а не флагом: пока эта расшифровка считается,
        // человек уже может начать следующую диктовку, и перепутать их нельзя.
        if settings.escSaveToHistory {
            kbLog("voice: отмена (Escape) — распознаю и положу в историю, вставлять не буду")
            historyOnlyGens.insert(transcribeGen + 1)   // следующее поколение заведёт end()
            end()
            return
        }
        sessionTarget = nil
        sessionContext = nil
        let owner = recordingSessionToken
        recordingSessionToken &+= 1
        invalidateLiveSession()
        sessionRecognition.cancel()
        recorder.setChunkHook(nil)
        pauseSession?.cancel()
        pauseSession = nil
        cancelNativeStreamOnQueue(owner: owner)
        sessionPostProcess = nil
        _ = recorder.stop()
        VoiceGate.set(false)
        refreshIndicator()
        playCue(failSound)   // мягкий нисходящий «отменено»
        kbLog("voice: диктовка отменена (Escape)")
    }

    /// Тихо обрывает текущее удержание (например, нажали Fn+<клавиша> — системное сочетание).
    func abortHold() {
        if starting && !recorder.isRecording {
            abortStart = true
            VoiceGate.set(false)
            sessionPostProcess = nil
            return
        }
        guard recorder.isRecording else { VoiceGate.set(false); return }
        sessionTarget = nil
        sessionContext = nil
        let owner = recordingSessionToken
        recordingSessionToken &+= 1
        invalidateLiveSession()
        sessionRecognition.cancel()
        recorder.setChunkHook(nil)
        pauseSession?.cancel()
        pauseSession = nil
        cancelNativeStreamOnQueue(owner: owner)
        sessionPostProcess = nil
        if recorder.isRecording {
            _ = recorder.stop()
        }
        VoiceGate.set(false)
        refreshIndicator()
    }

    /// Текущее состояние записи (для кнопки в окне истории).
    var isRecording: Bool { recorder.isRecording }
    /// Запись по кнопке (toggle): не активна → старт; активна → стоп. Опирается на isActive
    /// (синхронный), а не isRecording — иначе быстрый второй тап во время async-старта рассинхронит.
    func toggleRecording() {
        if isActive { kbLog("voice: toggle → СТОП"); end() }
        else { kbLog("voice: toggle → СТАРТ"); begin() }
    }

    /// ФАЙЛ-МАРКЕР «ИДЁТ ДИКТОВКА» — для того, кто снаружи собирается нас прибить.
    ///
    /// ⚠️ Заведено по просьбе автора 17.08: агент разработки перезапускает dev-сборку десятки раз за
    /// сессию и не раз обрывал длинную диктовку на полуслове. Спрашивать состояние по IPC негде и
    /// незачем: наружу нужен один бит, и файл на диске это самый дешёвый способ его отдать любому
    /// скрипту. В маркере лежит время ПОСЛЕДНЕЙ активности — по нему `Tools/safe-quit.sh` выдерживает
    /// паузу после вставки текста, иначе перезапуск придётся ровно на момент, когда человек
    /// дочитывает вставленное и может докиктовать следом.
    static let busyMarker = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/Keyboop/voice-busy")

    private func markBusy(_ busy: Bool) {
        let url = Self.busyMarker
        if busy {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? "\(Date().timeIntervalSince1970)".write(to: url, atomically: true, encoding: .utf8)
        } else {
            // Не удаляем, а перезаписываем временем окончания: пауза «несколько секунд после
            // вставки» считается именно от него.
            try? "\(Date().timeIntervalSince1970)".write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Единая точка смены состояния: статус-бар (onStateChange) + плашка у курсора.
    private func setState(_ s: State) {
        onStateChange?(s)
        markBusy(s != .idle)
        // ГРОМКОСТЬ ПРИГЛУШАЕМ ЗДЕСЬ, а не рядом с recorder.start()/stop() (30.07). Выходов из
        // записи много: обычный конец, Escape, слишком короткое нажатие, тишина, смерть устройства,
        // прерванный старт. Развесить restore() по каждому — гарантированно забыть один и оставить
        // человеку тихий Mac. Смена состояния же одна на всех: ушли из .recording — вернули громкость.
        switch s {
        case .recording:
            if settings.voiceDuck { SystemVolume.duck(to: Float(settings.voiceDuckLevel) / 100) }
            VoiceIndicator.shared.showRecording(session: recordingSessionToken)
        case .processing:
            SystemVolume.restore()          // распознавание идёт в фоне, слушать музыку уже можно
            VoiceIndicator.shared.showProcessing()
        case .idle:
            SystemVolume.restore()
            VoiceIndicator.shared.hide()
            if preloadWhenIdle {
                DispatchQueue.main.async { [weak self] in self?.resumeDeferredPreload() }
            }
            // Even cancelled, silent and very short recordings may have queued a cold
            // load. Rearm after it finishes and cancels the old timer, without blocking UI.
            transcribeQueue.async { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.hasPendingDictationWork,
                          !AudioImporter.shared.isRunning, !CallRecorder.shared.isBusy else { return }
                    self.scheduleModelRelease()
                }
            }
        }
    }

    /// СКРЫТЫЙ ЖЕСТ «СКАЗАЛ И ОТПРАВИЛ» (задача 124, «для себя и друзей»).
    ///
    /// Держишь клавишу диктовки, договорил и, не отпуская её, дожимаешь ПРАВЫЙ ⌘ — распознанный
    /// текст встанет в поле и следом уйдёт Enter. В мессенджере это значит «сообщение отправлено».
    ///
    /// ⚠️ ПО УМОЛЧАНИЮ ВЫКЛЮЧЕН, И ЭТО ГЛАВНОЕ В ЗАДАЧЕ. Случайное совпадение у постороннего
    /// человека выглядело бы как «программа сама отправила недописанное сообщение» — худший класс
    /// сюрпризов, какой может выдать программа, живущая в чужой клавиатуре. Поэтому включение
    /// живёт только в настройках по имени ключа и в интерфейсе не показывается:
    ///
    ///     defaults write ru.keyboop.app voiceSendGesture -bool true
    ///
    /// Второе условие — диктовка должна висеть на УДЕРЖАНИИ модификатора. При «нажал-сказал-нажал»
    /// момента «отпускания с дожатым ⌘» просто не существует, и жест был бы случайным.

    private func sendGestureRequested() -> Bool {
        guard UserDefaults.standard.bool(forKey: "voiceSendGesture") else { return false }
        guard settings.voiceHotkeyMode == "modkey" else { return false }
        // ⚠️ Спрашиваем СОСТОЯНИЕ КЛАВИШ, а не флаги последнего события: событие отпускания придёт
        // позже и уже без ⌘. И именно правый: `maskCommand` горит от любого из двух, а бит
        // 0x000010 — device-dependent признак правой клавиши (тот же приём, что у сторон
        // модификаторов в EventTap).
        let flags = CGEventSource.flagsState(.combinedSessionState)
        let rightCommand: UInt64 = 0x000010
        guard flags.rawValue & rightCommand != 0 else { return false }
        kbLog("voice: жест отправки (правый ⌘) — после вставки нажму Enter")
        return true
    }

    /// Опции вывода (#41). Порядок важен: сначала убираем точку, потом регистр — иначе строка из
    /// одной буквы с точкой («А.») после снятия точки осталась бы заглавной.
    ///
    /// Точку снимаем ТОЛЬКО одиночную в самом конце и только её: «...» и «?»/«!» не трогаем, они
    /// несут смысл, а многоточие вдобавок часто ставит сама модель на оборванной фразе.
    /// Регистр опускаем только у первой буквы предложения; имена, аббревиатуры и намеренный регистр
    /// словаря диктовки защищает `VoiceOutputCase`.
    static func applyOutputOptions(_ text: String, context: VoiceContextDecision? = nil,
                                   vocabulary: PersonalVocabulary = .empty) -> String {
        let s = AppSettings.shared
        let noFinalPeriod = context?.noFinalPeriod ?? s.voiceNoFinalPeriod
        let noCapital = context?.noCapital ?? s.voiceNoCapital
        let noEmDash = context?.noEmDash ?? s.voiceNoEmDash

        var out = text
        if noFinalPeriod || noEmDash {
            // Periods and dashes may belong to an explicit spelling, e.g. “Acme Inc.”
            out = vocabulary.formatPunctuation(text) { fragment, atEnd in
                var result = fragment
                if atEnd, noFinalPeriod, result.hasSuffix("."), !text.hasSuffix("..") {
                    result.removeLast()
                    result = String(result.reversed().drop { $0 == " " }.reversed())
                }
                if noEmDash {
                    result = result.replacingOccurrences(of: "—", with: "-").replacingOccurrences(of: "–", with: "-")
                }
                return result
            }
        }
        if noCapital { out = lowercasedSentenceStarts(out, vocabulary: vocabulary) }
        return out
    }

    /// Чистая production-логика живёт отдельно и тем же файлом линкуется в VoiceCaseSim. Здесь
    /// остаётся только проводка пользовательского словаря, который знает намеренный регистр слов.
    static func lowercasedSentenceStarts(_ text: String, vocabulary: PersonalVocabulary = .empty) -> String {
        VoiceOutputCase.lowercasedSentenceStarts(text) {
            vocabulary.keepsCase($0) || VoiceDictionary.shared.keepsCase($0)
        }
    }

    private func deliver(
        _ text: String, destination: Destination?, autoEnter: Bool, returnMods: CGEventFlags, stopStamp: CFAbsoluteTime,
        historyOnly: Bool = false,
        contextDecision: VoiceContextDecision? = nil,
        vocabulary: PersonalVocabulary,
        recording: VoiceHistory.DictationAudio?, completion: @escaping () -> Void
    ) {
        if let destination { waitingDestinations.remove(destination) }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Диктовку отменили по Escape, но человек попросил её всё-таки сохранять (R37). В поле не
        // пишем ничего: Escape означает «не вставляй». Кладём в историю и говорим об этом тостом,
        // иначе сохранение выглядело бы как то, что программа проигнорировала отмену.
        if historyOnly {
            guard !clean.isEmpty else {
                kbLog("voice: отменённая диктовка пустая — в историю нечего класть"); completion(); return
            }
            VoiceHistory.shared.add(clean, recording: recording) { result in
                if result == .saved { VoiceIndicator.shared.showToast(L10n.t("voice.escSaved")) }
                else { VoiceHistory.reportFailure(result) }
            }
            noteVoiceStats(clean)
            completion()
            return
        }
        guard !clean.isEmpty else {
            kbLog("voice: пустой результат — ничего не вставляю")
            playCue(failSound)   // мягкий нисходящий сигнал «не вышло», чтобы не было тихо
            completion()
            return
        }
        // Поле пароля/системный диалог украли фокус (инцидент 23.07.2026): печатать нельзя,
        // но распознанное НЕ теряем — история + честный тост вместо молчаливой пропажи.
        if !SecureInputPolicy.canWrite("диктовка \(clean.count) симв.") {
            VoiceHistory.shared.add(clean, recording: recording) { result in
                if result == .saved { VoiceIndicator.shared.showToast(L10n.t("voice.securePwd")) }
                else { self.offerCopy(clean) }
            }
            noteVoiceStats(clean)
            completion()
            return
        }
        // Диагностика «пропадает пунктуация» (10.07): считаем ЗНАКИ ПРЕПИНАНИЯ в выводе (только счётчик,
        // не контент). По логу видно, когда распознавание пришло «сплошняком» (пунктуация=0) — на любом
        // движке. Корень исследован (whisper «no-punctuation mode» / Parakeet не эмитит знак-токены на
        // тихих хвостах). Коррелировать с длительностью/noSpeechMax из строк выше.
        let punct = clean.reduce(0) { $0 + (".,!?;:…—–".contains($1) ? 1 : 0) }
        kbLog("voice: распознано \(clean.count) симв., пунктуация=\(punct)")
        noteVoiceStats(clean)
        // Пробел в конце — чтобы следующая фраза не слиплась с этой (предложил пользователь).
        // insert — async на serial-очереди; notification шлём в completion (после постинга), чтобы Engine
        // очистил буфер не раньше времени: надиктованный текст не должен попасть в групповую конвертацию (G3).
        // Авто-Enter гасит хвостовой пробел: « текст » + Enter отправляет сообщение с пробелом на
        // конце, и это видно получателю. Настройку пробела при этом НЕ трогаем — человек включит
        // авто-Enter, потом выключит, и его выбор про пробел должен вернуться (тот же принцип, что
        // с громкостями при «Звуки выкл»).
        // Скрытый жест «сказал и отправил» (задача 124): к обычной настройке добавляется разовое
        // намерение, заявленное правым ⌘ в момент окончания диктовки.
        let formatted = Self.applyOutputOptions(clean, context: contextDecision, vocabulary: vocabulary)
        let out = formatted + ((settings.voiceTrailingSpace && !autoEnter) ? " " : "")
        // См. второй post ниже по файлу: время НАЧАЛА вставки нужно получателю, чтобы отличить
        // «человек ещё ничего не печатал» от «человек уже набрал слово, пока мы печатали своё».
        let insertT0 = ProcessInfo.processInfo.systemUptime
        let complete: (Bool) -> Void = { inserted in
            if inserted {
                // Plain delivery and auto-Enter have both been acknowledged here.
                // Count the formatted result once, excluding standalone punctuation.
                let words = formatted.split(whereSeparator: \.isWhitespace).lazy.filter { token in
                    token.contains { $0.isLetter || $0.isNumber }
                }.count
                if words > 0 { WeeklyActivity.shared.record(.words(words)) }
                kbLog("voice: ожидание от конца записи до вставки \(Int((CFAbsoluteTimeGetCurrent() - stopStamp) * 1000))мс")
                NotificationCenter.default.post(name: .keyboopVoiceInserted, object: nil,
                                                userInfo: ["startedAt": insertT0])
            }
            VoiceHistory.shared.add(clean, recording: recording) { result in
                if !inserted, result == .saved {
                    VoiceIndicator.shared.showToast(L10n.t("voice.focusChanged"))
                } else if !inserted {
                    self.offerCopy(clean)
                } else if result != .disabled {
                    VoiceHistory.reportFailure(result)
                }
            }
            completion()
        }
        guard let destination else { complete(false); return }
        let receipts = destination.receipts
        let click = destination.indicatorClick
        receiptQueue.async {
            let target: TextReplacer.Target
            if let click {
                guard let original = destination.target.revalidated(after: click.event, through: receipts,
                                                                    matching: click.recording) else {
                    DispatchQueue.main.async { complete(false) }
                    return
                }
                target = original
            } else {
                target = destination.target.rebased(through: receipts)
            }
            TextReplacer.insert(out, target: target, thenReturn: autoEnter, returnMods: returnMods) { inserted in
                // Auto-Enter already requires an acknowledgement inside TextReplacer.
                // Plain insertion also needs one, even if no other phrase is waiting.
                guard inserted, !autoEnter else {
                    complete(inserted)
                    return
                }
                self.receiptQueue.async {
                    // Posted events reach some editors after the final keyUp callback.
                    var receipt = target.confirmedInsertion(out)
                    for _ in 0..<3 where receipt == nil && target.generationIsCurrent {
                        Thread.sleep(forTimeInterval: 0.015)
                        receipt = target.confirmedInsertion(out)
                    }
                    let confirmed = receipt
                    DispatchQueue.main.async {
                        if let confirmed {
                            for other in self.waitingDestinations.allObjects { other.receipts.append(confirmed) }
                        }
                        complete(confirmed != nil)
                    }
                }
            }
        }
    }

    /// Explicit one-shot recovery when the original field cannot accept the whole result.
    /// Successive undelivered phrases share one short-lived offer. Nothing is copied on timeout.
    private func offerCopy(_ text: String) {
        recoverableText.append(text)
        recoveryGeneration &+= 1
        let generation = recoveryGeneration
        recoveryBanner.show(title: L10n.t("voice.copyUndelivered"), body: L10n.t("voice.copyUndeliveredDetail"),
                            actions: [.init(title: L10n.t("voice.copyRecovery"), coral: true, handler: { [weak self] in
            guard let self, self.recoveryGeneration == generation, !self.recoverableText.isEmpty else { return }
            let content = self.recoverableText.joined(separator: "\n")
            self.recoverableText.removeAll()
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(content, forType: .string)
        })], autoDismiss: 20, onAbandon: { [weak self] in
            if self?.recoveryGeneration == generation { self?.recoverableText.removeAll() }
        })
    }

    /// Старый счётчик «О программе» учитывает и распознанный текст, оставшийся только в истории.
    /// Итоги недели обновляются отдельно, после подтверждения вставки.
    private func noteVoiceStats(_ clean: String) {
        settings.voiceChars += clean.count
        settings.voiceWords += clean.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).count
    }

    private var modelIdleRelease: DispatchWorkItem?

    private static func resolvePackage(_ requestedID: String) -> (identity: ModelPackage, model: ModelDownloader.Model?) {
        let directory = modelsDir
        let model = ModelDownloader.runtimeModel(for: requestedID, in: directory)
        let path = model.map { $0.installedURL(in: directory)?.path ?? "" } ?? modelPath(requestedID)
        let attributes = path.isEmpty ? nil : try? FileManager.default.attributesOfItem(atPath: path)
        let number = (attributes?[.systemFileNumber] as? NSNumber)?.uint64Value
        return (ModelPackage(id: model?.id ?? requestedID, path: path, fileNumber: number), model)
    }

    private func loadModelIfNeeded(_ requestedID: String) {
        DispatchQueue.main.async { self.modelIdleRelease?.cancel(); self.modelIdleRelease = nil }
        var package = Self.resolvePackage(requestedID)
        guard engine == nil || loadedStateLock.withLock({ readyModel?.package != package.identity }) else { return }
        unloadEngineOnQueue()
        let t0 = ProcessInfo.processInfo.systemUptime
        var loaded = TranscribeBridge(modelPath: package.identity.path, model: package.model)
        if loaded == nil {
            // An update can finish between resolving the old directory and opening its graphs.
            let replacement = Self.resolvePackage(requestedID)
            if replacement.identity != package.identity {
                package = replacement
                loaded = TranscribeBridge(modelPath: package.identity.path, model: package.model)
            }
        }
        guard let loaded else {
            kbLog("voice: модель \(requestedID) не загрузилась (\(package.identity.path))")
            return
        }
        engine = loaded
        loadedStateLock.withLock { readyModel = (package.identity, loaded.supportsStreaming) }
        kbLog("voice: модель \(package.identity.id) загружена за \(Int((ProcessInfo.processInfo.systemUptime - t0) * 1000))мс")
    }

    private func resumeDeferredPreload() {
        if preloadWhenIdle { preload() }
    }

    private func scheduleModelRelease() {
        modelIdleRelease?.cancel(); modelIdleRelease = nil
        if settings.voiceUnloadAfterDictation { releaseModelsNow(); return }
        let minutes = settings.voiceModelIdleMinutes
        guard minutes > 0, loadedStateLock.withLock({ readyModel != nil }) else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            guard self.transcribing == 0, !self.isActive, !self.recorder.isRecording else {
                self.scheduleModelRelease(); return
            }
            self.transcribeQueue.async { [weak self] in
                self?.unloadEngineOnQueue()
                kbLog("voice: модель выгружена после \(minutes) мин простоя — память освобождена")
            }
        }
        modelIdleRelease = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Double(minutes) * 60, execute: work)
    }

    /// Настройку выгрузки переключили в окне настроек: включили — выгрузить сейчас, выключили —
    /// прогреть модель обратно, как на старте.
    func applyUnloadSetting() {
        if settings.voiceUnloadAfterDictation { releaseModelsNow() } else { preload() }
    }

    private func releaseModelsNow() {
        guard transcribing == 0, !isActive, !recorder.isRecording, !starting,
              !AudioImporter.shared.isRunning, !CallRecorder.shared.isBusy else { return }
        transcribeQueue.async { [weak self] in
            guard let self, self.engine != nil else { return }
            self.unloadEngineOnQueue()
            kbLog("voice: модель выгружена после диктовки (настройка)")
        }
    }

    /// Язык для transcribe.cpp — из настроек. "auto" → авто-определение.
    private func languageForTranscribe(modelID: String) -> String {
        ModelDownloader.languageHint(settings.voiceLanguage, for: modelID)
    }

    // MARK: - Импорт файла (задача 229)

    func importRecognitionConfiguration() -> AudioRecognitionConfiguration? {
        guard let modelID = installedModelID(preferring: settings.voiceModel) else { return nil }
        return .init(modelID: modelID, language: languageForTranscribe(modelID: modelID))
    }

    func transcribeImported(_ samples: [Float], using recognition: AudioRecognitionConfiguration) async -> String? {
        guard ModelDownloader.shared.isInstalled(recognition.modelID) else {
            kbLog("voice: модель записи недоступна (\(recognition.modelID))")
            return nil
        }
        await MainActor.run {
            self.lastVoiceUseAt = Date()
            self.modelIdleRelease?.cancel(); self.modelIdleRelease = nil
        }
        return await transcribeWithEngine(samples: samples, language: recognition.language,
                                          modelId: recognition.modelID, job: VoiceRecognitionJob())
    }

    /// Импорт закончился: вернуть модели обычный режим выгрузки по простою.
    func importFinished() {
        DispatchQueue.main.async { [weak self] in
            self?.resumeDeferredPreload()
            self?.scheduleModelRelease()
        }
    }

    /// Синхронно освободить модель ПЕРЕД выходом из процесса (applicationWillTerminate).
    func unloadForTermination() {
        modelIdleRelease?.cancel(); modelIdleRelease = nil
        let sem = DispatchSemaphore(value: 0)
        transcribeQueue.async { [weak self] in
            self?.unloadEngineOnQueue()
            sem.signal()
        }
        if sem.wait(timeout: .now() + 2.0) == .timedOut {
            kbLog("voice: транскрипция висит — выходим, не дожидаясь выгрузки модели")
        }
    }

    // MARK: - Live HUD (нативный стриминг и спекулятивное превью)

    private func unloadEngineOnQueue() {
        engine?.cancelStream()
        engine = nil
        loadedStateLock.withLock { readyModel = nil }
        streamOwner = nil
    }

    private func invalidateLiveSession() {
        let oldPreview = liveLock.withLock {
            nativeStreamSessionId = 0
            nativeStreamStarted = false
            nativeStreamSamples.removeAll()
            nativeStreamDrainScheduled = false
            nativeStreamOverrun = false
            previewSessionId = 0
            preview = nil
            previewCommittedPrefix = ""
            lastLiveHudText = ""
            return previewJob
        }
        oldPreview.cancel()
    }

    private func configureLiveSession(sessionToken: Int, language: String, modelId: String, showDraft: Bool) {
        invalidateLiveSession()
        guard showDraft || settings.voicePauseChunking else { return }

        if let ready = loadedStateLock.withLock({ readyModel }), !ready.supportsStreaming,
           ready.package == Self.resolvePackage(modelId).identity {
            startPhraseRecognition(sessionToken, modelId: modelId, language: language, showDraft: showDraft,
                                   replayCapture: false)
            return
        }

        // Read the actual loaded engine's capability on its serial queue. This also
        // covers installed models that are absent from, or newer than, the catalog.
        let job = sessionRecognition
        liveLock.withLock {
            nativeStreamSessionId = sessionToken
            nativeStreamStarted = false
            nativeStreamDrainScheduled = false
        }
        job.enqueue(on: transcribeQueue) { [weak self] in
            guard let self, !job.isCancelled else { return }
            let stillSame = self.liveLock.withLock { self.nativeStreamSessionId == sessionToken }
            guard stillSame else { return }
            self.loadModelIfNeeded(modelId)
            guard let bridge = self.engine, bridge.supportsStreaming else {
                self.switchToPhraseRecognition(sessionToken, showDraft: showDraft)
                return
            }
            let started = job.run(prepare: bridge.clearAbort, interrupt: bridge.requestAbort) {
                guard bridge.beginStream(language: language) else { return false }
                self.streamOwner = sessionToken
                self.streamSampleCount = 0
                return true
            }
            guard started == true else {
                if self.streamOwner == sessionToken { self.resetStreamOnQueue() }
                if !job.isCancelled { self.switchToPhraseRecognition(sessionToken, showDraft: showDraft) }
                return
            }
            self.liveLock.withLock {
                if self.nativeStreamSessionId == sessionToken {
                    self.nativeStreamStarted = true
                }
            }
            self.drainNativeStreamOnQueue(sessionId: sessionToken, job: job, showDraft: showDraft)
        }
        recorder.setChunkHook { [weak self] buf in
            guard let self, !buf.isEmpty else { return }
            var overrun = false
            let shouldSchedule: Bool = self.liveLock.withLock {
                guard self.nativeStreamSessionId == sessionToken, !self.nativeStreamOverrun else { return false }
                // The recorder already owns the full PCM. Bound the second copy if a
                // model is loading or the transcription queue cannot keep up.
                guard self.nativeStreamSamples.count + buf.count <= 30 * 16_000 else {
                    self.nativeStreamSamples.removeAll()
                    self.nativeStreamOverrun = true
                    overrun = true
                    return false
                }
                self.nativeStreamSamples.append(contentsOf: buf)
                if self.nativeStreamStarted,
                   !self.nativeStreamDrainScheduled,
                   self.nativeStreamSamples.count >= 3200 {
                    self.nativeStreamDrainScheduled = true
                    return true
                }
                return false
            }
            if overrun { self.switchToPhraseRecognition(sessionToken, showDraft: showDraft) }
            if shouldSchedule {
                job.enqueue(on: self.transcribeQueue) { [weak self] in
                    self?.drainNativeStreamOnQueue(sessionId: sessionToken, job: job, showDraft: showDraft)
                }
            }
        }
    }

    private func startPhraseRecognition(_ sessionToken: Int, modelId: String, language: String, showDraft: Bool,
                                        replayCapture: Bool) {
        let job = sessionRecognition
        let transcribe: LivePauseSession.Transcriber = { [weak self] piece in
            guard let self else { return nil }
            return await self.transcribeWithEngine(samples: piece, language: language, modelId: modelId,
                                                   job: job, allowEmptyPhrase: true)
        }
        let session: LivePauseSession
        if showDraft {
            let policy = LivePausePolicy.liveDictation
            liveLock.withLock {
                previewSessionId = sessionToken
                previewJob = VoiceRecognitionJob()
                preview = VoicePreview(now: ProcessInfo.processInfo.systemUptime,
                                       maxPhraseSamples: Int(policy.sampleRate * policy.maxChunkDuration))
            }
            session = LivePauseSession(policy: policy, onBoundary: { [weak self] end in
                guard let self else { return }
                // A draft for this interval can be in the native recognizer already.
                // Stop that speculative job so the completed phrase can run immediately.
                let obsolete: VoiceRecognitionJob? = self.liveLock.withLock {
                    guard self.previewSessionId == sessionToken else { return nil }
                    self.preview?.seal(through: end, now: ProcessInfo.processInfo.systemUptime)
                    let previous = self.previewJob
                    self.previewJob = VoiceRecognitionJob()
                    return previous
                }
                obsolete?.cancel()
            }, onOpenStart: { [weak self] start in
                guard let self else { return }
                self.liveLock.withLock {
                    guard self.previewSessionId == sessionToken else { return }
                    self.preview?.skipSilence(through: start)
                }
            }, onAudio: { [weak self] samples in
                guard let self else { return }
                let draft: VoicePreview.Draft? = self.liveLock.withLock {
                    guard self.previewSessionId == sessionToken else { return nil }
                    return self.preview?.append(samples, now: ProcessInfo.processInfo.systemUptime)
                }
                if let draft {
                    self.scheduleSpeculativePreviewOnQueue(draft: draft, language: language,
                                                            modelId: modelId, sessionId: sessionToken)
                }
            }, onProgress: { [weak self] text, end in
                self?.handlePauseProgress(text, through: end, sessionToken: sessionToken, modelID: modelId)
            }, transcriber: transcribe)
        } else {
            session = LivePauseSession(transcriber: transcribe)
        }
        pauseSession = session
        let receive: ([Float]) -> Void = { [weak session] in session?.append($0) }
        if replayCapture {
            recorder.switchChunkHookReplayingCapture(receive)
        } else {
            recorder.setChunkHook(receive)
        }
    }

    private func drainNativeStreamOnQueue(sessionId: Int, job: VoiceRecognitionJob, showDraft: Bool) {
        let batch: [Float] = liveLock.withLock {
            guard nativeStreamSessionId == sessionId else { return [] }
            nativeStreamDrainScheduled = false
            let out = nativeStreamSamples
            nativeStreamSamples.removeAll(keepingCapacity: true)
            return out
        }
        guard !batch.isEmpty else { return }
        guard streamOwner == sessionId, let bridge = engine else {
            switchToPhraseRecognition(sessionId, showDraft: showDraft)
            return
        }
        guard let (rawText, changed) = job.run(prepare: bridge.clearAbort, interrupt: bridge.requestAbort, perform: {
            bridge.feedStream(samples: batch)
        }) else {
            resetStreamOnQueue()
            if !job.isCancelled { switchToPhraseRecognition(sessionId, showDraft: showDraft) }
            return
        }
        streamSampleCount += batch.count
        if showDraft && changed {
            let clean = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty {
                publishLiveHUD(clean, sessionToken: sessionId)
            }
        }
    }

    private func switchToPhraseRecognition(_ sessionID: Int, showDraft: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.recordingSessionToken == sessionID, self.recorder.isRecording,
                  self.liveLock.withLock({ self.nativeStreamSessionId == sessionID }) else { return }
            self.invalidateLiveSession()
            self.cancelNativeStreamOnQueue(owner: sessionID)
            self.startPhraseRecognition(sessionID, modelId: self.sessionModelID,
                                        language: self.sessionLanguage, showDraft: showDraft, replayCapture: true)
        }
    }

    private func finishNativeStreamOnQueue(sessionID: Int, samples: [Float], job: VoiceRecognitionJob) async -> String? {
        await withCheckedContinuation { continuation in
            job.enqueue(on: transcribeQueue) { [weak self] in
                guard let self, self.streamOwner == sessionID, let bridge = self.engine else {
                    return continuation.resume(returning: nil)
                }
                defer { self.resetStreamOnQueue() }
                let text = job.run(prepare: bridge.clearAbort, interrupt: bridge.requestAbort) {
                    VoiceStreamFinalizer.finish(recording: samples, acknowledged: self.streamSampleCount,
                                                feed: { bridge.feedStream(samples: $0) != nil },
                                                finalize: bridge.finalizeStream)
                }
                continuation.resume(returning: text)
            }
        }
    }

    private func resetStreamOnQueue() {
        if streamOwner != nil {
            engine?.cancelStream()
            DispatchQueue.main.async { [weak self] in self?.resumeDeferredPreload() }
        }
        streamOwner = nil
        streamSampleCount = 0
    }

    private func cancelNativeStreamOnQueue(owner: Int) {
        transcribeQueue.async { [weak self] in
            guard let self, self.streamOwner == owner else { return }
            self.resetStreamOnQueue()
        }
    }

    private func scheduleSpeculativePreviewOnQueue(
        draft: VoicePreview.Draft,
        language: String,
        modelId: String,
        sessionId: Int
    ) {
        transcribeQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.liveLock.withLock {
                    if self.previewSessionId == sessionId {
                        self.preview?.finishDraft()
                    }
                }
            }
            guard let job = self.liveLock.withLock({
                self.previewSessionId == sessionId && self.preview?.isCurrent(draft) == true ? self.previewJob : nil
            }),
                  !job.isCancelled else { return }
            self.loadModelIfNeeded(modelId)
            guard let bridge = self.engine else { return }
            self.resetStreamOnQueue()
            guard let raw = job.run(prepare: bridge.clearAbort, interrupt: bridge.requestAbort, perform: {
                bridge.transcribePreview(samples: draft.samples, language: language)
            }) else { return }
            let cleanTail = WhisperGhosts.clean(raw, modelID: modelId).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanTail.isEmpty else { return }

            let composed: String? = self.liveLock.withLock {
                guard self.previewSessionId == sessionId, self.preview?.isCurrent(draft) == true else { return nil }
                if self.previewCommittedPrefix.isEmpty {
                    return cleanTail
                }
                return "\(self.previewCommittedPrefix) \(cleanTail)"
            }
            if let composed {
                self.publishLiveHUD(composed, sessionToken: sessionId, draft: draft)
            }
        }
    }

    private func handlePauseProgress(_ assembled: String, through endSample: Int, sessionToken: Int, modelID: String) {
        let cleanPrefix = WhisperGhosts.clean(assembled, modelID: modelID).trimmingCharacters(in: .whitespacesAndNewlines)
        let textToShow: String? = liveLock.withLock {
            guard previewSessionId == sessionToken,
                  preview?.commit(through: endSample, now: ProcessInfo.processInfo.systemUptime) == true else { return nil }
            previewCommittedPrefix = cleanPrefix
            guard !cleanPrefix.isEmpty else { return nil }
            return cleanPrefix
        }
        if let textToShow {
            publishLiveHUD(textToShow, sessionToken: sessionToken)
        }
    }

    private func publishLiveHUD(_ text: String, sessionToken: Int, draft: VoicePreview.Draft? = nil) {
        let shouldSend = liveLock.withLock { () -> Bool in
            let validSession = (nativeStreamSessionId == sessionToken || previewSessionId == sessionToken)
            guard validSession, text != lastLiveHudText else { return false }
            if let draft, preview?.isCurrent(draft) != true { return false }
            lastLiveHudText = text
            return true
        }
        guard shouldSend else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.recordingSessionToken == sessionToken, self.recorder.isRecording,
                  self.liveLock.withLock({ self.lastLiveHudText == text }) else { return }
            VoiceIndicator.shared.showLive(text, session: sessionToken)
        }
    }
}
