import AVFoundation
import AppKit
import CoreAudio
import Darwin

// ЗАПИСЬ ЗВОНКА НА MAC (задача 230, 04.09.2026). Захват и конвейер.
//
// автор выбрал Core Audio process tap (macOS 14.2+), а не ScreenCaptureKit: тап отдаёт звук всех
// программ без «Записи экрана», а микрофон подключается к тому же агрегатному устройству, и оба
// потока идут по одним часам с компенсацией дрейфа. Дальше всё как у импорта файла: моно 16 кГц,
// `AudioChunker` режет по тишине, куски уходят в общий движок, текст собирается с абзацами.
//
// Функция скрытая: ⌥-клик по значку в строке меню начинает и останавливает запись, на значке
// красный кружок, ни настроек, ни пункта меню. Разрешение на запись системного звука macOS
// спрашивает сама при первом тапе (текст в `NSAudioCaptureUsageDescription`).
//
// Что делается ради «сказанное потом не восстановить»: сегменты по две минуты на диске, сторож
// потока с перезапуском захвата, добор незавершённой сессии при следующем старте, автостоп по
// тишине только после вопроса. В лог не идут ни имена файлов, ни текст: длительности и счётчики.

// MARK: - Захват: тап + микрофон одним агрегатным устройством

@available(macOS 14.2, *)
final class SystemAudioCapture {
    enum CaptureError: Error { case tap(OSStatus), aggregate(OSStatus), ioProc(OSStatus), start(OSStatus) }

    private(set) var tapID = AudioObjectID(kAudioObjectUnknown)
    private(set) var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private(set) var sampleRate: Double = 48_000
    private let queue: DispatchQueue
    private let onSamples: ([Float]) -> Void

    /// `queue` — очередь, на которой приходят буферы: CoreAudio сам диспатчит IO-блок на неё,
    /// поэтому внутри можно ресемплировать и писать файлы, не трогая realtime-поток.
    init(queue: DispatchQueue, onSamples: @escaping ([Float]) -> Void) {
        self.queue = queue
        self.onSamples = onSamples
    }

    func start(micUID: String?) throws { try prepare(micUID: micUID); try run() }

    /// Тап и агрегатное устройство: после этого известна частота, а звука ещё нет.
    func prepare(micUID: String?) throws {
        let desc = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        desc.name = "Keyboop call tap"
        desc.isPrivate = true
        desc.muteBehavior = .unmuted
        var tap = AudioObjectID(kAudioObjectUnknown)
        var st = AudioHardwareCreateProcessTap(desc, &tap)
        guard st == noErr, tap != kAudioObjectUnknown else { throw CaptureError.tap(st) }
        tapID = tap

        var subDevices: [[String: Any]] = []
        if let mic = micUID {
            subDevices.append([kAudioSubDeviceUIDKey: mic, kAudioSubDeviceDriftCompensationKey: true])
        }
        var dict: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Keyboop Call",
            kAudioAggregateDeviceUIDKey: "ru.keyboop.call." + UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            // ⚠️ `kAudioAggregateDeviceTapAutoStartKey` УБРАН НАМЕРЕННО (13.09.2026, отзыв #269).
            // Заголовок Apple (AudioHardware.h): «calling AudioDeviceStart with the aggregate device
            // will wait until a tapped process begins receiving its first audio from any tapped
            // applications». То есть с этим ключом старт откладывается до первого звука В СИСТЕМЕ, и
            // до тех пор обработчик не зовётся ВООБЩЕ — молчит и микрофонный сабдевайс тоже.
            //
            // Что это стоило человеку: он включал запись в тишине, чтобы проверить функцию, и каждый
            // раз получал «в записи не нашлось речи». В логе это выглядело как «микрофон есть, 48000
            // Гц» и следом ноль кадров. Функция работала бы только если начать запись ПОСЛЕ того,
            // как собеседник заговорил, и об этом нигде не сказано.
            //
            // Второй, менее очевидный ущерб: macOS спрашивает разрешение на запись системного звука
            // при ПЕРВОМ РЕАЛЬНОМ СТАРТЕ агрегата с тапом. Отложенный старт означает, что диалога
            // человек может не увидеть никогда — он честно пишет «все разрешения выданы», потому что
            // то, которого не хватает, у него никто не спрашивал.
            //
            // Без ключа старт происходит сразу: микрофон пишется с первой секунды, системный звук
            // подмешивается, когда появится, а диалог разрешения всплывает тогда же, когда человек
            // нажал на запись.
            kAudioAggregateDeviceSubDeviceListKey: subDevices,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: desc.uuid.uuidString,
                                              kAudioSubTapDriftCompensationKey: true]],
        ]
        // Микрофон задаёт часы: у него настоящий аппаратный тактовый генератор, а тап подстраивается.
        if let mic = micUID { dict[kAudioAggregateDeviceMainSubDeviceKey] = mic }
        var agg = AudioObjectID(kAudioObjectUnknown)
        st = AudioHardwareCreateAggregateDevice(dict as CFDictionary, &agg)
        guard st == noErr, agg != kAudioObjectUnknown else {
            AudioHardwareDestroyProcessTap(tap); tapID = kAudioObjectUnknown
            throw CaptureError.aggregate(st)
        }
        aggregateID = agg
        sampleRate = AudioDevices.nominalSampleRate(agg) ?? 48_000
    }

    /// IO-блок и старт устройства: с этого момента идут буферы.
    func run() throws {
        let agg = aggregateID
        guard agg != kAudioObjectUnknown else { throw CaptureError.start(-1) }
        var proc: AudioDeviceIOProcID? = nil
        var st = AudioDeviceCreateIOProcIDWithBlock(&proc, agg, queue) { [weak self] _, input, _, _, _ in
            self?.handle(input)
        }
        guard st == noErr, let p = proc else { teardown(); throw CaptureError.ioProc(st) }
        procID = p
        st = AudioDeviceStart(agg, p)
        guard st == noErr else { teardown(); throw CaptureError.start(st) }
    }

    func stop() { teardown() }

    private func teardown() {
        if aggregateID != kAudioObjectUnknown {
            if let p = procID {
                AudioDeviceStop(aggregateID, p)
                AudioDeviceDestroyIOProcID(aggregateID, p)
                procID = nil
            }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = kAudioObjectUnknown
        }
    }

    /// Каждый входной буфер это один поток (микрофон или тап) с чередующимися каналами;
    /// сводим все в моно и складываем.
    private func handle(_ input: UnsafePointer<AudioBufferList>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        var sources: [[Float]] = []
        for buf in list {
            guard let data = buf.mData, buf.mDataByteSize > 0 else { continue }
            let count = Int(buf.mDataByteSize) / MemoryLayout<Float>.size
            let ptr = data.assumingMemoryBound(to: Float.self)
            let arr = Array(UnsafeBufferPointer(start: ptr, count: count))
            sources.append(MonoMixer.monoFromInterleaved(arr, channels: max(1, Int(buf.mNumberChannels))))
        }
        notePerStreamLevels(sources)
        let mono = MonoMixer.mix(sources)
        if !mono.isEmpty { onSamples(mono) }
    }

    /// ГРОМКОСТЬ КАЖДОГО ПОТОКА ОТДЕЛЬНО — ЕДИНСТВЕННЫЙ СПОСОБ УЗНАТЬ ПРО РАЗРЕШЕНИЕ (13.09.2026).
    ///
    /// Спросить систему, разрешена ли нам запись системного звука, нельзя: API не существует, и это
    /// сказано инженером Apple прямым текстом (форум 756783, «There is no API to determine whether
    /// an app still has permission to capture system audio… In some situations, you might be able to
    /// detect if a tap is silent by measuring the loudness of the incoming buffers»). Без разрешения
    /// всё возвращает `noErr` и отдаёт тишину: так сделано нарочно, чтобы вредонос не мог отличить
    /// отказ от молчания.
    ///
    /// Поэтому меряем сами. Порядок потоков в агрегате повторяет состав: сначала сабдевайсы
    /// (микрофон), потом тапы. Когда микрофон есть, поток 0 это он, поток 1 это системный звук.
    /// Допущение записано здесь, а не подразумевается: если Apple когда-нибудь переставит порядок,
    /// сломается диагностика, а не запись.
    private func notePerStreamLevels(_ sources: [[Float]]) {
        for (i, s) in sources.enumerated() where !s.isEmpty {
            var peak: Float = 0
            for v in s { let a = abs(v); if a > peak { peak = a } }
            if peak > 0.002 { heardStreams.insert(i) }      // −54 dBFS: тише этого и человека не слышно
        }
        streamCount = max(streamCount, sources.count)
    }

    /// Какие потоки хоть раз дали звук за эту запись, и сколько их было. Читает `CallRecorder`,
    /// чтобы на финале сказать человеку правду, а не «речи не нашлось».
    private(set) var heardStreams = Set<Int>()
    private(set) var streamCount = 0
}

// MARK: - Ресемплер в 16 кГц

/// Моно Float32 с частоты устройства в 16 кГц движка. Состояние конвертера живёт между вызовами,
/// поэтому границы буферов стыкуются без щелчков.
final class MonoResampler {
    private let converter: AVAudioConverter?
    private let inFormat: AVAudioFormat
    private let outFormat: AVAudioFormat
    let inputRate: Double

    init?(from rate: Double) {
        guard let i = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let o = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioImportPolicy.sampleRate),
                                    channels: 1, interleaved: false) else { return nil }
        inputRate = rate
        inFormat = i; outFormat = o
        converter = rate == o.sampleRate ? nil : AVAudioConverter(from: i, to: o)
        if rate != o.sampleRate && converter == nil { return nil }
    }

    func convert(_ samples: [Float]) -> [Float] {
        guard !samples.isEmpty else { return [] }
        guard let converter else { return samples }
        guard let inBuf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let src = inBuf.floatChannelData?[0] else { return [] }
        inBuf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src.update(from: $0.baseAddress!, count: samples.count) }
        let ratio = outFormat.sampleRate / inFormat.sampleRate
        let cap = AVAudioFrameCount(Double(samples.count) * ratio) + 64
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: cap) else { return [] }
        var given = false
        var err: NSError?
        let status = converter.convert(to: outBuf, error: &err) { _, outStatus in
            if given { outStatus.pointee = .noDataNow; return nil }
            given = true; outStatus.pointee = .haveData; return inBuf
        }
        guard status != .error, let out = outBuf.floatChannelData?[0] else { return [] }
        return Array(UnsafeBufferPointer(start: out, count: Int(outBuf.frameLength)))
    }
    /// Finish the current converter before releasing it. Its filter can retain the end of a word.
    func finish() -> [Float] {
        guard let converter,
              let buffer = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: 1024) else { return [] }
        var result: [Float] = []
        while true {
            buffer.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }
            guard status != .error, let samples = buffer.floatChannelData?[0] else { break }
            result.append(contentsOf: UnsafeBufferPointer(start: samples, count: Int(buffer.frameLength)))
            if status == .endOfStream || buffer.frameLength == 0 { break }
        }
        return result
    }

}

// MARK: - Рекордер

/// Two app instances can share the calls directory. A process crash releases its lock.
private final class CallDirectoryLease {
    private let descriptor: Int32

    init?(_ directory: URL) {
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { close(fd); return nil }
        descriptor = fd
    }

    deinit { close(descriptor) }
}

final class CallRecorder {
    static let shared = CallRecorder()

    enum StopReason { case user, silence, stalled, termination }

    private let processing = DispatchQueue(label: "ru.keyboop.call.audio", qos: .userInitiated)
    private let transcribing = DispatchQueue(label: "ru.keyboop.call.transcribe", qos: .userInitiated)
    /// ⚠️ Захват поднимаем и гасим ЗДЕСЬ, а не на processing. IO-блоки CoreAudio диспатчатся на
    /// processing, и AudioDeviceStop / DestroyIOProcID, вызванные оттуда, ждут завершения цикла,
    /// который сами же и заняли. Первая тестовая запись 04.09 так и повисла на остановке: сегмент
    /// не закрылся, файл остался без заголовка, сессия осталась «recording».
    private let control = DispatchQueue(label: "ru.keyboop.call.control", qos: .userInitiated)
    private var capture: AnyObject?
    // Main owns the reference. Each queued callback retains only its originating session.
    private var captureSession: CallCaptureSession?
    /// Статистика системного захвата, снятая при остановке: к финалу `capture` уже nil.
    private var captureStats: (streams: Int, heard: Set<Int>)?
    private var resampler: MonoResampler?
    private var chunker = AudioChunker()
    private var planner = SegmentPlanner()
    private var silence = SilenceWatch(startAt: 0)
    /// Сколько целых минут тишины уже отмечено в логе (чтобы писать раз в минуту, а не на каждый буфер).
    private var lastSilenceLogMinute = 0
    private var watchdog = StreamWatchdog(startAt: 0)
    private var envelope = LiveEnvelope()
    private var pieces: [TranscriptAssembler.Piece] = []     // только на очереди transcribing
    private var chunksDone = 0
    private var recognitionFailed = false  // transcribing
    private var replayFromDisk = false     // processing
    private let pendingChunkSlots = DispatchSemaphore(value: 2)
    private var session: CallSession?
    private var sessionDir: URL?
    private var sessionLease: CallDirectoryLease?
    private var segmentFile: AVAudioFile?
    private var recordedFrames = 0
    private var watchTimer: Timer?
    private var stopping = false
    private var micUID: String?
    /// Читается с главного потока (меню, ⌥-клик).
    private(set) var isRecording = false
    /// Запись ИЛИ её хвост: после stop() последние куски ещё расшифровываются, и модель им нужна.
    /// Этим признаком выгрузка модели после диктовки понимает, что звонок её пока держит.
    var isBusy: Bool { isRecording || stopping }
    private let chunkTimeout: TimeInterval = 180

    private init() {}

    private static var callsDir: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keyboop/calls", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir
    }

    // MARK: старт и стоп

    /// ⌥-клик по значку: начать или остановить.
    func toggle() {
        if isRecording { stop(.user) } else { start() }
    }

    func start() {
        // Каждый отказ пишем в лог (26.09.2026): раньше эти выходы молчали, и «запись не начинается»
        // нельзя было отличить от «клик до нас не дошёл».
        guard !isRecording, !stopping else {
            kbLog("звонок: не начинаю, уже \(isRecording ? "идёт запись" : "дописывается прошлая")"); return
        }
        guard #available(macOS 14.2, *) else {
            kbLog("звонок: не начинаю, нужна macOS 14.2")
            VoiceIndicator.shared.showToast(L10n.t("call.unavailable")); return
        }
        guard AppSettings.shared.voiceHistoryEnabled else {
            kbLog("звонок: не начинаю, история выключена")
            VoiceIndicator.shared.showToast(L10n.t("hist.importNoHistory")); return
        }
        guard let recognition = VoiceController.shared.importRecognitionConfiguration() else {
            kbLog("звонок: не начинаю, нет модели распознавания")
            VoiceController.shared.onNeedModel?(); return
        }
        if let free = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())[.systemFreeSize] as? Int64,
           free < CallRecordingPolicy.minFreeBytes {
            VoiceIndicator.shared.showToast(L10n.t("call.noSpace")); return
        }
        let app = NSWorkspace.shared.frontmostApplication?.localizedName ?? "Mac"
        let s = CallSession.fresh(app: app, recognition: recognition)
        let dir = Self.callsDir.appendingPathComponent(s.id, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        } catch {
            kbLog("звонок: папка сессии не создалась (\(error))"); return
        }
        guard let lease = CallDirectoryLease(dir) else { return }
        sessionLease = lease
        session = s; sessionDir = dir; save(s)
        let pinned = AppSettings.shared.voiceMicUID
        micUID = pinned.isEmpty ? AudioDevices.systemDefaultInputUID() : pinned
        let owner = CallCaptureSession()
        captureSession = owner
        captureStats = nil
        isRecording = true; stopping = false
        MenuBarController.shared?.setCallRecording(true)
        let now = ProcessInfo.processInfo.systemUptime
        processing.sync { [self] in
            chunker = AudioChunker(); planner = SegmentPlanner(); envelope = LiveEnvelope()
            silence = SilenceWatch(startAt: now); watchdog = StreamWatchdog(startAt: now)
            resampler = nil
            lastSilenceLogMinute = 0
            recordedFrames = 0; replayFromDisk = false
        }
        transcribing.async { [self] in pieces.removeAll(); chunksDone = 0; recognitionFailed = false }
        owner.enqueue(on: control) { [self] in
            if let err = openCapture(owner) {
                DispatchQueue.main.async { if owner.isActive { self.captureFailed(err) } }
                return
            }
            DispatchQueue.main.async {
                guard owner.isActive else { return }
                self.startWatchdog()
                VoiceIndicator.shared.showToast(L10n.t("call.started"))
                kbLog("звонок: запись началась, микрофон \(self.micUID == nil ? "нет" : "есть")")
            }
        }
    }

    /// На очереди control. nil — захват поднят. Ресемплер выставляется ДО старта IO, чтобы первые
    /// буферы не попали в конвертер с чужой частотой.
    private func openCapture(_ owner: CallCaptureSession) -> Error? {
        guard owner.isActive else { return nil }
        guard #available(macOS 14.2, *) else {
            return NSError(domain: "ru.keyboop.call", code: -1, userInfo: [NSLocalizedDescriptionKey: "macOS < 14.2"])
        }
        let cap = SystemAudioCapture(queue: processing) { [weak self] mono in
            guard owner.isActive else { return }
            self?.ingest(mono, owner: owner)
        }
        do {
            try cap.prepare(micUID: micUID)
            let rate = cap.sampleRate
            processing.sync { [self] in
                if resampler?.inputRate != rate {
                    finishResampling()
                    resampler = MonoResampler(from: rate)
                }
            }
            guard owner.isActive else { cap.stop(); return nil }
            try cap.run()
            guard owner.isActive else { cap.stop(); return nil }
        } catch { cap.stop(); return error }
        capture = cap
        return nil
    }

    /// РАЗДЕЛ НАСТРОЕК, КУДА ВЕСТИ ЧЕЛОВЕКА ЗА РАЗРЕШЕНИЕМ НА СИСТЕМНЫЙ ЗВУК.
    ///
    /// ⚠️ Адрес сменился, и старый ведёт не туда (проверено на macOS 26.3, 13.09.2026). Раздел
    /// теперь живёт внутри «Запись экрана и системного звука» отдельным списком «Только запись
    /// системного звука», а панель приватности переехала в расширение настроек. Старый якорь
    /// `com.apple.preference.security?Privacy_AudioCapture` открывал общие настройки, и человек
    /// включал не тот переключатель либо не находил ничего. Пробуем новый, при неудаче старый.
    static func openAudioCaptureSettings() {
        let modern = "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AudioCapture"
        let legacy = "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture"
        for s in [modern, legacy] {
            if let u = URL(string: s), NSWorkspace.shared.open(u) { return }
        }
    }

    private func captureFailed(_ error: Error) {
        kbLog("звонок: захват не поднялся (\(error))")
        captureSession?.invalidate()
        captureSession = nil
        isRecording = false
        MenuBarController.shared?.setCallRecording(false)
        if let dir = sessionDir {
            if (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.allSatisfy({ $0 == "session.json" }) == true {
                try? FileManager.default.removeItem(at: dir)
            } else {
                Self.offerRecovery(dir)
            }
        }
        session = nil; sessionDir = nil; sessionLease = nil
        AppBanner.shared.show(title: L10n.t("call.noPermissionTitle"), body: L10n.t("call.noPermissionBody"),
                              actions: [AppBanner.Action(title: L10n.t("call.noPermissionOpen"), coral: true) {
                                  CallRecorder.openAudioCaptureSettings()
                              }], autoDismiss: 20)
    }

    func stop(_ reason: StopReason) {
        guard isRecording, !stopping else { return }
        stopping = true
        captureSession?.invalidate()
        captureSession = nil
        isRecording = false
        MenuBarController.shared?.setCallRecording(false)
        watchTimer?.invalidate(); watchTimer = nil
        if reason == .silence { AppBanner.shared.dismiss() }
        kbLog("звонок: остановка (\(reason))")
        control.async { [self] in
            if #available(macOS 14.2, *) { (capture as? SystemAudioCapture)?.stop() }
            if #available(macOS 14.2, *), let sys = capture as? SystemAudioCapture {
                captureStats = (sys.streamCount, sys.heardStreams)
            }
            capture = nil
            processing.async { [self] in
                finishResampling()
                closeSegment()
                for chunk in chunker.flush() { schedule(chunk) }
                if var s = session { s.state = .stopped; s.recordedSeconds = Double(recordedFrames) / Double(AudioImportPolicy.sampleRate); session = s; save(s) }
                transcribing.async { self.finalize(reason) }
            }
        }
    }

    /// Выход из приложения: остановить захват и закрыть сегмент синхронно; расшифровку доберёт
    /// следующий запуск.
    func stopForTermination() {
        guard isRecording || session != nil else { return }
        captureSession?.invalidate()
        captureSession = nil
        isRecording = false; stopping = true
        watchTimer?.invalidate(); watchTimer = nil
        control.sync { [self] in
            if #available(macOS 14.2, *) { (capture as? SystemAudioCapture)?.stop() }
            capture = nil
        }
        // Сегмент закрывается там же, где пишется, но ждём ограниченно: выход приложения не должен
        // зависнуть из-за очереди.
        let done = DispatchGroup(); done.enter()
        processing.async { [self] in
            finishResampling()
            closeSegment()
            if var s = session { s.state = .stopped; s.recordedSeconds = Double(recordedFrames) / Double(AudioImportPolicy.sampleRate); save(s) }
            done.leave()
        }
        _ = done.wait(timeout: .now() + 2)
        kbLog("звонок: приложение закрывается посреди записи, сессия сохранена для восстановления")
    }

    // MARK: конвейер (очередь processing)

    private func finishResampling() {
        if let resampler { acceptSamples(resampler.finish(), owner: nil) }
        resampler = nil
    }

    private func ingest(_ mono: [Float], owner: CallCaptureSession) {
        let now = ProcessInfo.processInfo.systemUptime
        watchdog.noteBuffer(at: now)
        guard let r = resampler else { return }
        acceptSamples(r.convert(mono), owner: owner)
    }

    private func acceptSamples(_ s16: [Float], owner: CallCaptureSession?) {
        guard !s16.isEmpty else { return }
        envelope.feed(s16)
        writeSegment(s16)
        recordedFrames += s16.count
        for chunk in chunker.feed(s16) { schedule(chunk) }
        guard let owner else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let rms = AudioChunker.rms(s16)
        switch silence.feed(rms: rms, at: now) {
        case .none:
            // Раз в минуту тишины — строка в лог. Без неё разбор случая «почему не остановилось»
            // упирается в расшифровку сохранённого клипа: именно так пришлось разбирать 07.09.
            // Уровней и текста тут нет, только длительность (принцип №2).
            let silent = silence.silentSeconds(at: now)
            if silent >= 60, Int(silent) / 60 > lastSilenceLogMinute {
                lastSilenceLogMinute = Int(silent) / 60
                kbLog("запись: тихо уже \(lastSilenceLogMinute) мин (вопрос на 5, остановка на 7)")
            }
            if silent == 0 { lastSilenceLogMinute = 0 }
        case .prompt:
            kbLog("запись: 5 минут тишины — спрашиваю, продолжать ли")
            DispatchQueue.main.async { if owner.isActive { self.promptSilence(owner) } }
        case .stop:
            kbLog("запись: 7 минут тишины — останавливаю сам")
            DispatchQueue.main.async { if owner.isActive { self.stop(.silence) } }
        }
    }

    /// Never block the audio queue. Slower-than-real-time inference can catch up from the AAC spool.
    private func schedule(_ chunk: AudioChunk) {
        guard !replayFromDisk else { return }
        guard let recognition = session?.recognition, pendingChunkSlots.wait(timeout: .now()) == .success else {
            replayFromDisk = true
            return
        }
        transcribing.async { [self] in
            defer { pendingChunkSlots.signal() }
            transcribe(chunk, using: recognition)
        }
    }

    private func writeSegment(_ s16: [Float]) {
        guard let dir = sessionDir else { return }
        if segmentFile == nil {
            let name = String(format: "seg-%04d.m4a", (session?.segments.count ?? 0) + 1)
            let url = dir.appendingPathComponent(name)
            segmentFile = try? AVAudioFile(forWriting: url, settings: VoiceClips.encoderSettings)
            if segmentFile == nil { noteMissingAudio(); return }
            if var s = session { s.segments.append(name); session = s; save(s) }
        }
        if let file = segmentFile,
           let fmt = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioImportPolicy.sampleRate), channels: 1, interleaved: false),
           let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(s16.count)),
           let dst = buf.floatChannelData?[0] {
            buf.frameLength = AVAudioFrameCount(s16.count)
            s16.withUnsafeBufferPointer { dst.update(from: $0.baseAddress!, count: s16.count) }
            if (try? file.write(from: buf)) == nil { noteMissingAudio(); segmentFile = nil }
        } else { noteMissingAudio() }
        if planner.add(frames: s16.count) { closeSegment() }
    }

    private func noteMissingAudio() {
        guard var s = session, s.audioIncomplete != true else { return }
        s.audioIncomplete = true
        session = s
        save(s)
        kbLog("звонок: часть звука не записана")
    }

    /// AVAudioFile дописывает заголовок в deinit: закрыть значит отпустить объект.
    private func closeSegment() { segmentFile = nil }

    // MARK: расшифровка (очередь transcribing)

    private func transcribe(_ chunk: AudioChunk, using recognition: AudioRecognitionConfiguration) {
        guard let raw = Self.transcribeSync(chunk.samples, using: recognition, timeout: chunkTimeout) else {
            recognitionFailed = true
            kbLog("звонок: кусок \(chunksDone + 1) не расшифрован (движок молчит)"); return
        }
        let text = VoiceDictionary.shared.apply(WhisperGhosts.clean(raw, modelID: recognition.modelID).trimmingCharacters(in: .whitespacesAndNewlines))
        pieces.append(.init(text: text, gapBefore: chunk.gapBefore))
        chunksDone += 1
        if chunksDone % 10 == 0 { kbLog("звонок: расшифровано кусков \(chunksDone)") }
    }

    private static func transcribeSync(_ samples: [Float], using recognition: AudioRecognitionConfiguration, timeout: TimeInterval) -> String? {
        let done = DispatchSemaphore(value: 0)
        var result: String? = nil
        let task = Task { result = await VoiceController.shared.transcribeImported(samples, using: recognition); done.signal() }
        if done.wait(timeout: .now() + timeout) == .timedOut { task.cancel(); return nil }
        return result
    }

    private func finalize(_ reason: StopReason) {
        let text = TranscriptAssembler.join(pieces)
        let dir = sessionDir
        let s = session
        let segmentsCount = s?.segments.count ?? 0
        let seconds = Double(recordedFrames) / Double(AudioImportPolicy.sampleRate)
        let wave = envelope.finish()
        let needsReplay = recognitionFailed || replayFromDisk
        let wantsAudio = AppSettings.shared.voiceSaveAudio
        var clip: VoiceClips.Prepared?
        if !needsReplay, wantsAudio, let dir, let s, s.audioIncomplete != true {
            if let data = Self.mergeSegments(in: dir, names: s.segments, minimumFrames: Int64(recordedFrames)) { clip = VoiceClips.prepareEncoded(data, wave: wave) }
        }
        DispatchQueue.main.async { [self] in
            func finish(removeSession: Bool) {
                if removeSession, let dir { Self.removeCommittedSession(dir, session: s) }
                session = nil; sessionDir = nil; sessionLease = nil; stopping = false
                VoiceController.shared.importFinished()
            }
            if needsReplay, let dir, let s, s.audioIncomplete == true, !text.isEmpty {
                let title = String(format: L10n.t("call.partialSource"), s.app)
                VoiceHistory.shared.addImported(text, fileName: title, clip: nil, kind: .call,
                                                sessionID: s.id, recoveredSegments: []) { result in
                    finish(removeSession: false)
                    if result != .saved { VoiceHistory.reportFailure(result) }
                    Self.offerRecovery(dir, damagedSegments: true)
                }
                return
            }
            if needsReplay, let dir {
                // Re-read the entire spool once. Further attempts require a user action.
                finish(removeSession: false)
                Self.enqueueRecovery(dir)
                return
            }
            if text.isEmpty {
                // ⚠️ ПУСТАЯ ЗАПИСЬ БЫВАЕТ ДВУХ РОДОВ, И ЧЕЛОВЕКУ ВАЖНО ЗНАТЬ, КАКОГО (13.09.2026).
                // «Речи не нашлось» честно только если звук ШЁЛ, а речи в нём не было. Если же от
                // системного звука не пришло ни одного ненулевого кадра, а от микрофона пришли, то
                // почти наверняка не выдано отдельное разрешение на запись системного звука: без
                // него Core Audio возвращает успех и отдаёт тишину, и узнать это иначе как замером
                // громкости нельзя (инженер Apple, форум 756783). Отзыв #269: человек трижды получил
                // «в записи не нашлось речи» и написал «разрешения все выданы» — то, которого не
                // хватало, у него просто никто не спросил.
                var tapSilent = false, micHeard = false, streams = 0, heardList = "—"
                if let st = captureStats {
                    streams = st.streams
                    tapSilent = st.streams > 1 && !st.heard.contains(1)
                    micHeard = st.heard.contains(0)
                    heardList = st.heard.sorted().map(String.init).joined(separator: ",")
                }
                kbLog("звонок: речи не нашлось (\(segmentsCount) сегментов, \(ImportProgressFormat.clock(seconds)), потоков \(streams), звучали \(heardList))")
                if tapSilent, micHeard {
                    AppBanner.shared.show(title: L10n.t("call.noSystemAudioTitle"),
                                          body: L10n.t("call.noSystemAudioBody"),
                                          actions: [AppBanner.Action(title: L10n.t("call.noPermissionOpen"), coral: true) {
                                              CallRecorder.openAudioCaptureSettings()
                                          }], autoDismiss: 30)
                } else {
                    VoiceIndicator.shared.showToast(L10n.t("call.empty"))
                }
            }
            guard let s, !text.isEmpty || clip != nil else {
                let retain = s?.audioIncomplete == true || (wantsAudio && segmentsCount > 0)
                finish(removeSession: !retain)
                if retain, let dir { Self.offerRecovery(dir) }
                return
            }
            let title = s.audioIncomplete == true ? String(format: L10n.t("call.partialSource"), s.app) : s.app
            VoiceHistory.shared.addImported(text, fileName: title, clip: clip, kind: .call,
                                            sessionID: s.id, recoveredSegments: s.audioIncomplete == true ? [] : nil) { result in
                let complete = result == .saved && s.audioIncomplete != true && (!wantsAudio || clip != nil)
                finish(removeSession: complete)
                guard complete else {
                    if result != .saved { VoiceHistory.reportFailure(result) }
                    if let dir { Self.offerRecovery(dir, damagedSegments: s.audioIncomplete == true) }
                    return
                }
                if !text.isEmpty {
                    VoiceIndicator.shared.showToast(L10n.t(reason == .stalled ? "call.savedAfterStall" : "call.saved"))
                }
            }
        }
    }

    /// Сегменты → один AAC того же формата для клипа карточки. Потоково, по 32k кадров.
    static func mergeSegments(in dir: URL, names: [String], minimumFrames: Int64 = 0) -> Data? {
        let tmp = dir.appendingPathComponent(".merge-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }
        do {
            try mergeSegments(in: dir, names: names, to: tmp, minimumFrames: minimumFrames)
            return try Data(contentsOf: tmp)
        } catch {
            kbLog("звонок: склейка сегментов не удалась")
            return nil
        }
    }

    /// Fail the whole merge on a missing or unreadable segment. A partial container cannot
    /// confirm that the original recording is safely stored.
    static func mergeSegments(in dir: URL, names: [String], to output: URL, minimumFrames: Int64 = 0) throws {
        let fm = FileManager.default
        let segments = try fm.contentsOfDirectory(atPath: dir.path).filter {
            $0.hasPrefix("seg-") && $0.hasSuffix(".m4a")
        }
        guard !names.isEmpty, names.count == segments.count, Set(names) == Set(segments) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        try writeSegments(in: dir, names: names, to: output, minimumFrames: minimumFrames)
    }

    private static func readSegment(_ url: URL, consume: (AVAudioPCMBuffer) throws -> Void) throws -> Int64 {
        guard try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeRegular else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try CallPCMFileReader(url)
        while let buffer = try file.nextBuffer() { try consume(buffer) }
        return file.framesRead
    }

    private static func writeSegments(in dir: URL, names: [String], to output: URL, minimumFrames: Int64) throws {
        var frames: Int64 = 0
        do {
            let out = try AVAudioFile(forWriting: output, settings: VoiceClips.encoderSettings)
            for name in names {
                frames += try readSegment(dir.appendingPathComponent(name)) { try out.write(from: $0) }
            }
        }
        guard frames >= minimumFrames, AudioImporter.hasCompleteAudio(at: output, frames: frames) else {
            throw CocoaError(.fileReadCorruptFile)
        }
    }

    // MARK: тишина и сторож (главный поток)

    /// Validate each input before including any of its samples. A late read failure in a segment
    /// must not leak its prefix into the merged audio, or hide valid segments that follow it.
    private static func mergeAvailable(in dir: URL, names: [String], to output: URL) throws -> [String] {
        let onDisk = Set(try FileManager.default.contentsOfDirectory(atPath: dir.path))
        guard Set(names).count == names.count else { throw CocoaError(.fileReadCorruptFile) }
        let available = names.filter { name in
            guard onDisk.contains(name), name.hasPrefix("seg-"), name.hasSuffix(".m4a") else { return false }
            return (try? readSegment(dir.appendingPathComponent(name), consume: { _ in })) != nil
        }
        guard !available.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        try writeSegments(in: dir, names: available, to: output, minimumFrames: 0)
        return available
    }

    private func promptSilence(_ owner: CallCaptureSession) {
        guard isRecording else { return }
        AppBanner.shared.show(title: L10n.t("call.silenceTitle"), body: L10n.t("call.silenceBody"), actions: [
            AppBanner.Action(title: L10n.t("call.silenceStop"), coral: true) { [weak self] in if owner.isActive { self?.stop(.silence) } },
            AppBanner.Action(title: L10n.t("call.silenceContinue"), coral: false) { [weak self] in
                guard let self else { return }
                let now = ProcessInfo.processInfo.systemUptime
                self.processing.async { if owner.isActive { self.silence.snooze(at: now) } }
            },
        ], autoDismiss: 0)
    }

    private func startWatchdog() {
        watchTimer?.invalidate()
        let t = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in self?.watchTick() }
        RunLoop.main.add(t, forMode: .common)
        watchTimer = t
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didWakeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(wokeUp),
                                                          name: NSWorkspace.didWakeNotification, object: nil)
    }

    @objc private func wokeUp() { watchTick() }

    private func watchTick() {
        guard let owner = captureSession, owner.isActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        processing.async { [self] in
            guard owner.isActive else { return }
            switch watchdog.check(now: now) {
            case .fine: return
            case .restart(let attempt):
                kbLog("звонок: звук не приходит, перезапуск захвата №\(attempt)")
                owner.enqueue(on: control) { [self] in
                    if #available(macOS 14.2, *) { (capture as? SystemAudioCapture)?.stop() }
                    capture = nil
                    if let err = openCapture(owner) { kbLog("звонок: перезапуск не удался (\(err))") }
                }
            case .giveUp:
                DispatchQueue.main.async { [self] in
                    guard owner.isActive else { return }
                    AppBanner.shared.show(title: L10n.t("call.stalledTitle"), body: L10n.t("call.stalledBody"), autoDismiss: 30)
                    stop(.stalled)
                }
            }
        }
    }

    // MARK: сессия на диске

    private func save(_ s: CallSession) {
        let dir = sessionDir ?? Self.callsDir.appendingPathComponent(s.id, isDirectory: true)
        if let data = try? JSONEncoder().encode(s) {
            try? data.write(to: dir.appendingPathComponent("session.json"), options: [.atomic])
        }
    }

    // MARK: восстановление после крэша или выключения

    private static var recoveryQueue: [(dir: URL, availableOnly: Bool)] = []
    private static var activeRecovery: URL?
    private static var recoveryLease: CallDirectoryLease?
    private static var pendingManualRecovery: [URL] = []
    private static var partialRecoveryOffered = Set<URL>()
    private static var missingRecoveryModels: [URL: String] = [:]
    private static let segmentFailure = Data("segments".utf8)

    private static func removeCommittedSession(_ dir: URL, session: CallSession?) {
        // If cleanup fails, the next launch can retry it without duplicating the history record.
        if var session {
            session.state = .done
            if let data = try? JSONEncoder().encode(session) {
                try? data.write(to: dir.appendingPathComponent("session.json"), options: .atomic)
            }
        }
        try? FileManager.default.removeItem(at: dir)
    }

    private static func recoveryManifest(in dir: URL) -> CallSession? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("session.json")),
              let manifest = try? JSONDecoder().decode(CallSession.self, from: data),
              manifest.id == dir.lastPathComponent else { return nil }
        return manifest
    }

    private static func missingModelName(_ recognition: AudioRecognitionConfiguration?) -> String? {
        guard let modelID = recognition?.modelID, !ModelDownloader.shared.isInstalled(modelID) else { return nil }
        return ModelDownloader.displayName(for: modelID) ?? modelID
    }

    private static func offerRecovery(_ dir: URL, remaining: Double? = nil, damagedSegments: Bool = false,
                                      missingModel: String? = nil) {
        let marker = dir.appendingPathComponent(".retry-manually")
        if damagedSegments {
            try? segmentFailure.write(to: marker, options: .atomic)
            partialRecoveryOffered.insert(dir)
        } else if !FileManager.default.fileExists(atPath: marker.path) {
            try? Data().write(to: marker, options: .atomic)
        }
        if !pendingManualRecovery.contains(dir) { pendingManualRecovery.append(dir) }
        missingRecoveryModels[dir] = missingModel ?? missingModelName(recoveryManifest(in: dir)?.recognition)
        var body = L10n.t("call.retryBody")
        if let remaining {
            body += " " + String(format: L10n.t("hist.unprocessedAudio"), ImportProgressFormat.clock(remaining))
        }
        func request(_ directories: [URL], availableOnly: Bool) {
            pendingManualRecovery.removeAll { directories.contains($0) }
            for directory in directories {
                missingRecoveryModels.removeValue(forKey: directory)
                enqueueRecovery(directory, availableOnly: availableOnly)
            }
        }
        var actions = [AppBanner.Action(title: L10n.t("call.retry"), coral: true) {
            request(pendingManualRecovery, availableOnly: false)
        }]
        let damaged = pendingManualRecovery.filter { partialRecoveryOffered.contains($0) && missingRecoveryModels[$0] == nil }
        if !damaged.isEmpty {
            body = L10n.t("call.salvageBody")
            actions.append(AppBanner.Action(title: L10n.t("call.salvage"), coral: false) {
                request(damaged, availableOnly: true)
            })
        }
        let unavailable = pendingManualRecovery.compactMap { missingRecoveryModels[$0] }
        if !unavailable.isEmpty {
            let names = Set(unavailable).sorted().joined(separator: ", ")
            let instruction = String(format: L10n.t("call.downloadRecoveryModel"), names)
            body = unavailable.count == pendingManualRecovery.count ? instruction : body + " " + instruction
        }
        actions.append(AppBanner.Action(title: L10n.t("call.reveal"), coral: false) {
            NSWorkspace.shared.activateFileViewerSelecting(pendingManualRecovery)
        })
        AppBanner.shared.show(title: L10n.t("call.retryTitle"), body: body, actions: actions, autoDismiss: 0)
    }

    static func recoverUnfinishedSessions(in root: URL? = nil) {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root ?? callsDir, includingPropertiesForKeys: nil) else { return }
        for dir in dirs where UUID(uuidString: dir.lastPathComponent) != nil {
            guard (try? fm.attributesOfItem(atPath: dir.path)[.type]) as? FileAttributeType == .typeDirectory else { continue }
            let marker = dir.appendingPathComponent(".retry-manually")
            if fm.fileExists(atPath: marker.path) {
                if (try? Data(contentsOf: marker)) == segmentFailure { partialRecoveryOffered.insert(dir) }
                offerRecovery(dir)
            } else {
                enqueueRecovery(dir)
            }
        }
    }

    private static func enqueueRecovery(_ dir: URL, availableOnly: Bool = false) {
        guard activeRecovery != dir, !recoveryQueue.contains(where: { $0.dir == dir }) else { return }
        recoveryQueue.append((dir, availableOnly))
        if activeRecovery == nil { recoverNext() }
    }

    private static func recoverNext() {
        guard activeRecovery == nil, !recoveryQueue.isEmpty else { return }
        let (dir, availableOnly) = recoveryQueue.removeFirst()
        guard let lease = CallDirectoryLease(dir) else {
            DispatchQueue.main.async { recoverNext() }
            return
        }
        recoveryLease = lease
        activeRecovery = dir
        let tmp = dir.appendingPathComponent(".recovery.m4a")
        func finish(_ removeSession: Bool, _ session: CallSession? = nil, remaining: Double? = nil,
                    damagedSegments: Bool = false, missingModel: String? = nil) {
            try? FileManager.default.removeItem(at: tmp)
            if removeSession {
                removeCommittedSession(dir, session: session)
                pendingManualRecovery.removeAll { $0 == dir }
                partialRecoveryOffered.remove(dir)
                missingRecoveryModels.removeValue(forKey: dir)
            }
            activeRecovery = nil
            if !removeSession { offerRecovery(dir, remaining: remaining, damagedSegments: damagedSegments, missingModel: missingModel) }
            recoveryLease = nil
            DispatchQueue.main.async { recoverNext() }
        }
        let manifestURL = dir.appendingPathComponent("session.json")
        guard var manifest = recoveryManifest(in: dir) else { finish(false); return }
        if manifest.state == .done { finish(true, manifest); return }
        guard manifest.needsRecovery else {
            // Only an empty directory with an intact manifest represents an empty session.
            let files = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
            finish(files?.allSatisfy { ["session.json", ".retry-manually"].contains($0) } == true, manifest)
            return
        }
        if manifest.recognition == nil {
            guard let recognition = VoiceController.shared.importRecognitionConfiguration() else { finish(false); return }
            manifest.recognition = recognition
            do { try JSONEncoder().encode(manifest).write(to: manifestURL, options: .atomic) }
            catch { finish(false); return }
        }
        if let name = missingModelName(manifest.recognition) {
            finish(false, missingModel: name)
            return
        }
        let s = manifest
        DispatchQueue.global(qos: .userInitiated).async {
            let covered: [String]?
            do {
                if FileManager.default.fileExists(atPath: tmp.path) { try FileManager.default.removeItem(at: tmp) }
                let duration = s.recordedSeconds * Double(AudioImportPolicy.sampleRate)
                guard duration.isFinite, duration >= 0, duration < Double(Int64.max) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                if availableOnly {
                    covered = try mergeAvailable(in: dir, names: s.segments, to: tmp)
                } else {
                    guard s.audioIncomplete != true else { throw CocoaError(.fileReadCorruptFile) }
                    try mergeSegments(in: dir, names: s.segments, to: tmp, minimumFrames: Int64(duration.rounded()))
                    covered = nil
                }
            } catch {
                DispatchQueue.main.async { finish(false, damagedSegments: true) }
                return
            }
            DispatchQueue.main.async {
                VoiceIndicator.shared.showToast(L10n.t("call.recovering"))
                let started = AudioImporter.shared.start(url: tmp, recoveredCall: s, recoveredSegments: covered) { outcome in
                    if case .done = outcome, covered == nil {
                        finish(true, s)
                    } else if case let .recoveryPartial(processed, total) = outcome {
                        finish(false, remaining: total - processed)
                    } else {
                        finish(false)
                    }
                }
                if !started { finish(false) }
            }
        }
    }
}
