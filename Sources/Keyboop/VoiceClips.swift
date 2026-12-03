import AVFoundation
import CryptoKit
import Foundation

/// АУДИО ДИКТОВОК: сохранение исходной записи рядом с распознанным текстом (задача 101, просьба
/// @alexey_vakhrushev в отзыве #110 от 08.08.2026).
///
/// Повод дословно: «распознавание это хорошо, но иногда хочется достать и переслушать оригинальный
/// файл». Человек прямо назвал это единственной причиной, по которой он до сих пор пользуется чужим
/// приложением вместо нашей диктовки.
///
/// ⚠️ ТРИ РЕШЕНИЯ, КОТОРЫЕ ЗДЕСЬ НЕЛЬЗЯ ОСЛАБЛЯТЬ.
///
/// **1. Выключено по умолчанию.** Принципу №2 («ничего не покидает устройство») сохранение не
/// противоречит: файл лежит на маке и никуда не уходит. Противоречит оно другому нашему обещанию —
/// у нас в лог не пишется ни текст, ни речь, а тут на диске заводятся часы чужого голоса. Поэтому
/// только по явному включению, и в интерфейсе рядом сказано честно, что это такое.
///
/// **2. Шифруем тем же ключом, что и текст истории.** Класть открытый m4a рядом с зашифрованным
/// `history.enc` было бы бессмысленно: голос восстанавливает содержание диктовки не хуже текста, и
/// незашифрованный клип стал бы самым слабым звеном. Ключ живёт в Keychain, см. `VoiceHistory`.
/// Проигрываем из памяти (`AVAudioPlayer(data:)`), автоматически расшифрованный файл на диск не
/// кладём. Единственное исключение — явная команда человека «Сохранить аудио…»: тогда байты из
/// `data(for:)` пишутся в выбранный им `.m4a`, не появляясь в нашем Application Support или temp.
///
/// **3. Клип живёт ровно столько, сколько его запись.** Отдельного срока хранения нет намеренно:
/// два разных срока на одну и ту же диктовку это два разных обещания, и человек неизбежно решит,
/// что сработает то, которое он помнит. Удаление записи, истечение срока хранения истории, «очистить
/// всё» и выключение самой опции — каждый из этих путей обязан унести и файл (см. `VoiceHistory`).
///
/// ФОРМАТ И БИТРЕЙТ, ЗАМЕРЕНО, А НЕ ВЗЯТО ИЗ ДОКУМЕНТАЦИИ (08.08.2026). Пишем AAC в .m4a, 16 кГц
/// моно. Частота ровно та, на которой мы и записываем для распознавания (`AudioRecorder`: 16000 Hz
/// 1ch Float32), пересчёта нет.
///
/// ⚠️ `AVEncoderBitRateKey` НЕ означает «столько и будет». Замер на десятисекундном речеподобном
/// сигнале, все значения реальные:
///
/// | просим | получаем | размер |
/// |---|---|---|
/// | не указывать | 43 кбит/с | 316 КБ/мин |
/// | 16000 | 34 кбит/с | 252 КБ/мин |
/// | 24000 | 43 кбит/с | 316 КБ/мин |
/// | 32000 | 51 кбит/с | 376 КБ/мин |
/// | PCM 16 бит | 259 кбит/с | 1899 КБ/мин |
///
/// То есть кодировщик округляет запрос к своей сетке и выдаёт примерно вдвое больше запрошенного, а
/// `AVEncoderBitRatePerChannelKey` и `AVEncoderAudioQualityKey` на моно 16 кГц не делают ВООБЩЕ
/// НИЧЕГО (все три дали ровно те же 53984 байта, что и настройки по умолчанию). Поэтому просим
/// 16000: это нижняя доступная ступень, на выходе 34 кбит/с, чего речи с ноутбучного микрофона
/// хватает с запасом. Практический потолок: 50 записей по полминуты ≈ 6 МБ.
enum VoiceClips {

    private static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Keyboop/voice", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func url(_ id: String) -> URL { dir.appendingPathComponent(id + ".enc") }

    // MARK: - Запись

    /// Сохранить запись и вернуть идентификатор клипа. nil — не сохраняли (выключено, пусто, ошибка).
    ///
    /// ⚠️ Зовётся из фонового потока транскрипции и НИКОГДА не должно ронять диктовку: любая
    /// неудача это просто отсутствие клипа, текст при этом сохраняется как раньше.
    /// ОГИБАЮЩАЯ ДЛЯ ВОЛНЫ. Считаем ЗДЕСЬ, при сохранении, а не при воспроизведении: сэмплы уже на
    /// руках, а декодировать клип ради картинки означало бы платить за неё каждым открытием окна.
    ///
    /// 64 корзины по пиковому значению, квантованные в 0…15. Это 64 байта на запись, то есть на всю
    /// историю в 50 записей около трёх килобайт. Пик, а не среднее: среднее по корзине сглаживает
    /// речь в ровную колбасу, и волна перестаёт показывать то единственное, ради чего нужна, — где
    /// говорили, а где пауза.
    static func envelope(samples: [Float], buckets: Int = 64) -> [UInt8] {
        guard !samples.isEmpty else { return [] }
        let per = max(1, samples.count / buckets)
        var peaks: [Float] = []
        peaks.reserveCapacity(buckets)
        var i = 0
        while i < samples.count && peaks.count < buckets {
            var m: Float = 0
            for j in i..<min(i + per, samples.count) { m = max(m, abs(samples[j])) }
            peaks.append(m)
            i += per
        }
        // Нормируем по САМОМУ ГРОМКОМУ месту записи, а не по абсолютной шкале: тихая диктовка
        // иначе нарисовалась бы плоской ниткой, хотя внутри неё есть и речь, и паузы.
        let top = peaks.max() ?? 0
        guard top > 0.0001 else { return Array(repeating: 0, count: peaks.count) }
        return peaks.map { UInt8(max(0, min(15, Int((($0 / top).squareRoot() * 15).rounded())))) }
    }

    struct Prepared {
        let ciphertext: Data
        let wave: [UInt8]
        let duration: TimeInterval
    }

    /// Keep the encrypted attachment in memory until the history queue verifies its owner.
    static func prepare(samples: [Float]) -> Prepared? {
        guard AppSettings.shared.voiceSaveAudio, !samples.isEmpty else { return nil }
        guard let key = VoiceHistory.storageKey else { return nil }

        // Кодируем через временный файл: AVAudioFile умеет писать AAC только в файл, а нам нужны
        // байты контейнера, чтобы их зашифровать. Временный файл живёт миллисекунды и удаляется
        // в defer — незашифрованного аудио в Application Support не появляется ни на мгновение.
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("kb-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: tmp) }

        guard let raw = encodeAAC(samples: samples, to: tmp) else { return nil }
        do {
            let sealed = try AES.GCM.seal(raw, using: key)
            guard let combined = sealed.combined else { return nil }
            return Prepared(ciphertext: combined, wave: envelope(samples: samples), duration: Double(samples.count) / 16_000)
        } catch {
            kbLog("аудио диктовки: не зашифровать (\(error))")
            return nil
        }
    }

    static func write(_ clip: Prepared, id: String) throws {
        let destination = url(id)
        try clip.ciphertext.write(to: destination, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destination.path)
    }

    static func save(samples: [Float]) -> (id: String, wave: [UInt8])? {
        guard let clip = prepare(samples: samples) else { return nil }
        let id = UUID().uuidString
        do {
            try write(clip, id: id)
            return (id, clip.wave)
        } catch { return nil }
    }

    /// Формат клипа, общий для диктовки и импорта файла (задача 229): AAC 16 кГц моно, на выходе
    /// ~34 кбит/с (таблица замеров выше). Импорт пишет этот же формат потоково, по ходу чтения.
    static let encoderSettings: [String: Any] = [
        AVFormatIDKey:         kAudioFormatMPEG4AAC,
        AVSampleRateKey:       16_000.0,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey:   16_000,
    ]

    /// Сохранить уже закодированный .m4a (импорт файла, задача 229). Байты шифруются так же, как у
    /// диктовки; огибающая приходит снаружи, потому что сэмплов целиком у импорта нет никогда.
    static func prepareEncoded(_ raw: Data, wave: [UInt8], duration: TimeInterval) -> Prepared? {
        guard AppSettings.shared.voiceSaveAudio, !raw.isEmpty, let key = VoiceHistory.storageKey else { return nil }
        do {
            let sealed = try AES.GCM.seal(raw, using: key)
            guard let combined = sealed.combined else { return nil }
            return Prepared(ciphertext: combined, wave: wave, duration: duration)
        } catch {
            kbLog("аудио импорта: не зашифровать (\(error))")
            return nil
        }
    }

    /// [Float] 16 кГц моно → AAC .m4a. Возвращает байты файла.
    private static func encodeAAC(samples: [Float], to tmp: URL) -> Data? {
        guard let inFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                           channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let dst = buffer.floatChannelData?[0]
        else { return nil }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            dst.update(from: src.baseAddress!, count: samples.count)
        }
        let settings = encoderSettings
        // ⚠️ ФАЙЛ ОБЯЗАН БЫТЬ ЗАКРЫТ ДО ЧТЕНИЯ БАЙТОВ, и ровно это делает вложенный do: `AVAudioFile`
        // дописывает заголовок контейнера в deinit. Прочитанный при живом объекте .m4a получается
        // битым, и `AVAudioPlayer(data:)` возвращает nil — поймано на стенде, где сразу все
        // двенадцать вариантов кодирования показали «плеер=НЕТ», включая несжатый PCM, что и выдало
        // общую причину.
        do {
            do {
                let file = try AVAudioFile(forWriting: tmp, settings: settings)
                try file.write(from: buffer)
            }
        } catch {
            // Не находим кодек / система отказала — молча остаёмся без клипа. Ронять из-за этого
            // диктовку нельзя: текст человеку нужнее записи.
            kbLog("аудио диктовки: кодирование не удалось (\(error))")
            return nil
        }
        return try? Data(contentsOf: tmp)
    }

    // MARK: - Чтение и удаление

    /// Расшифрованные байты .m4a для `AVAudioPlayer(data:)` и явного экспорта человеком.
    /// Сам метод на диск ничего не кладёт.
    static func data(for id: String) -> Data? {
        guard let key = VoiceHistory.storageKey,
              let blob = try? Data(contentsOf: url(id)),
              let box = try? AES.GCM.SealedBox(combined: blob),
              let raw = try? AES.GCM.open(box, using: key)
        else { return nil }
        return raw
    }

    static func exists(_ id: String) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }

    /// Importers in older builds could publish a clip before the archive knew its ID.
    /// Only an explicit audio purge scans for these, under the history write lock.
    static func legacyOrphans(in directory: URL = dir, excluding referenced: Set<String>, keys: () -> [SymmetricKey]) throws -> Set<String> {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        let candidates = files.filter { url in
            let id = url.deletingPathExtension().lastPathComponent
            return url.pathExtension == "enc" && UUID(uuidString: id) != nil && !referenced.contains(id)
        }
        guard !candidates.isEmpty else { return [] }
        let existing = keys()
        guard !existing.isEmpty else { throw CocoaError(.fileReadNoPermission) }
        var ids = Set<String>()
        for url in candidates {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            let owned = try autoreleasepool {
                let blob = try Data(contentsOf: url, options: .mappedIfSafe)
                guard let box = try? AES.GCM.SealedBox(combined: blob) else { return false }
                return existing.contains { (try? AES.GCM.open(box, using: $0)) != nil }
            }
            if owned { ids.insert(url.deletingPathExtension().lastPathComponent) }
        }
        return ids
    }

    static func delete(_ id: String) { _ = removeUnreferenced(id) }

    /// Returns false for retry after a committed history update. No clip identifier
    /// or filesystem error is written to the log.
    static func removeUnreferenced(_ id: String) -> Bool {
        guard UUID(uuidString: id) != nil else { return false }
        do {
            try FileManager.default.removeItem(at: url(id))
            return true
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return true
        } catch {
            kbLog("voice history: deferred cleanup of an unreferenced clip")
            return false
        }
    }

    /// Сколько всего занято на диске, байт. Для честной строки в настройках.
    static func totalBytes() -> Int {
        guard let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// «12,4 МБ» / «812 КБ» — человеческий размер для настроек.
    static func humanSize(_ bytes: Int) -> String {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useKB, .useMB]
        f.countStyle = .file
        return f.string(fromByteCount: Int64(bytes))
    }
}
