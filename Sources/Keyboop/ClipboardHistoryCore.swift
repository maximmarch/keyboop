import Foundation

/// Тип записи в единой истории.
enum HistoryKind: String, Codable {
    case dictation
    case clipboard
    /// Расшифровка импортированного аудиофайла (задача 229): живёт по своим правилам, см. `HistoryPolicy`.
    case imported
    /// Расшифровка записанного на Mac звонка (задача 230): те же правила, что у файла, своя подпись.
    case call
}

/// Одна запись истории. Раньше жила внутри `VoiceHistory` как `Entry`; вынесена сюда, чтобы стенд
/// мог проверить чтение старых файлов без самой истории.
///
/// ⚠️ ВСЕ ПОЛЯ, ПОЯВИВШИЕСЯ ПОСЛЕ ПЕРВОЙ ВЕРСИИ, ОБЯЗАНЫ ОСТАВАТЬСЯ Optional. Файл `history.enc`
/// у людей содержит записи без `audio` (до 08.08.2026), без `wave` (до 10.08.2026) и без `kind`
/// и `app` (до 04.09.2026). `JSONDecoder` читает их только потому, что отсутствующий ключ у
/// Optional это nil, а не ошибка. Сделать любое из них обязательным значит обнулить историю всем,
/// кто обновится.
struct HistoryEntry: Codable, Equatable {
    let date: Date
    let text: String
    var audio: String? = nil
    /// Огибающая для волны, 64 значения 0…15.
    var wave: [UInt8]? = nil
    var audioDuration: TimeInterval? = nil
    /// nil у записей, сделанных до появления буфера в истории: все они диктовки.
    var kind: HistoryKind? = nil
    /// Источник для подписи и поиска: имя программы у записи буфера, имя файла у импорта.
    var app: String? = nil
    /// Stable identity for deferred dictation audio and recorded-call recovery.
    var sessionID: String? = nil
    /// Manifest-order segments represented by an explicitly partial call. Nil for complete and legacy recordings.
    var recoveredSegments: [String]? = nil
    /// Live ASR may have heard words that never reached disk. Keep them across subsequent disk retries.
    var earlierCallText: String? = nil
    /// A complete live transcript may have only a subset of the original audio.
    var partialAudioSegments: [String]? = nil

    var callCoverage: [String]? {
        if let partialAudioSegments { return partialAudioSegments }
        if let recoveredSegments { return recoveredSegments }
        // Historical releases recorded a live partial with a localized source label only.
        guard kind == .call, let app, app.hasSuffix(" (неполная запись)") || app.hasSuffix(" (partial recording)") else { return nil }
        return []
    }

    var resolvedKind: HistoryKind { kind ?? .dictation }
    var isClipboard: Bool { resolvedKind == .clipboard }
    /// «Длинные» записи с общими правилами: файл и звонок. Не по сроку хранения, свой потолок,
    /// не подменяют последнюю диктовку, есть «сохранить текст».
    var isImported: Bool { resolvedKind == .imported || resolvedKind == .call }
}

extension HistoryEntry {
    private enum CodingKeys: String, CodingKey { case date, text, audio, wave, audioDuration, kind, app, sessionID, recoveredSegments, earlierCallText, partialAudioSegments }

    /// Чтение написано руками ради одного: неизвестное значение `kind` из более новой версии
    /// читается как nil (диктовка), а не роняет ВСЮ историю. `VoiceHistory.load()` оборачивает
    /// разбор в `try?`, и одна незнакомая запись иначе показала бы человеку пустое окно после
    /// отката на предыдущую версию. Запись остаётся синтезированной.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        date = try c.decode(Date.self, forKey: .date)
        text = try c.decode(String.self, forKey: .text)
        audio = try c.decodeIfPresent(String.self, forKey: .audio)
        wave = try c.decodeIfPresent([UInt8].self, forKey: .wave)
        audioDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .audioDuration)
        kind = (try? c.decodeIfPresent(HistoryKind.self, forKey: .kind)) ?? nil
        app = try c.decodeIfPresent(String.self, forKey: .app)
        sessionID = try c.decodeIfPresent(String.self, forKey: .sessionID)
        recoveredSegments = try c.decodeIfPresent([String].self, forKey: .recoveredSegments)
        earlierCallText = try c.decodeIfPresent(String.self, forKey: .earlierCallText)
        partialAudioSegments = try c.decodeIfPresent([String].self, forKey: .partialAudioSegments)
    }
}

/// Правила самой ленты: потолки, «последняя диктовка», поиск.
enum HistoryPolicy {
    /// Потолок диктовок. До 24.09.2026 он был 50, и это молча противоречило бы сроку хранения
    /// в днях: человек, диктующий двадцать раз в день, при «30 днях» видел бы историю за два с
    /// половиной дня. Теперь срок хранения решает сам, а потолок остался страховкой от
    /// бесконечного роста. Замер 24.09: 3000 записей это файл около 2 МБ, запись 22 мс, чтение на
    /// старте 70 мс. Окно истории рисует ленту порциями (`VoiceHistoryWindow.pageSize`), поэтому
    /// длина ленты его не тормозит.
    static let maxDictation = 3000
    /// Буфер копируют чаще, чем диктуют, и его записи короче. Отдельный потолок, чтобы сотня
    /// скопированных строк не вытеснила диктовки, ради которых история и заведена.
    /// Расшифровки файлов (задача 229) дорогие: час звонка это минуты работы движка. Свой потолок,
    /// чтобы их не вытесняли ни диктовки, ни буфер; по сроку хранения они тоже не удаляются.
    static let maxImported = 20

    /// Варианты срока хранения в минутах, 0 значит «не удалять» (решение автора 24.09.2026:
    /// убрать 2 и 4 часа, добавить 7 и 30 дней).
    static let retentionChoices = [30, 60, 480, 7 * 24 * 60, 30 * 24 * 60, 0]

    /// Пункты списка для текущего значения. Если человек когда-то выбрал вариант, которого в
    /// списке больше нет (2 или 4 часа), он остаётся отдельным пунктом на своём месте, пока не
    /// выбран другой. Иначе список показал бы чужой пункт, а чистка шла бы по старому сроку, и
    /// человек не видел бы, что у него на самом деле включено.
    static func retentionMenu(current: Int) -> [Int] {
        guard current > 0, !retentionChoices.contains(current) else { return retentionChoices }
        var timed = retentionChoices.filter { $0 > 0 }
        timed.append(current)
        timed.sort()
        return timed + [0]
    }

    /// Обрезать ленту по потолкам ОТДЕЛЬНО для каждого типа, сохранив порядок по времени.
    /// Возвращает то, что осталось, и то, что выброшено (у выброшенных диктовок надо унести клипы).
    static func capped(_ entries: [HistoryEntry],
                       maxDictation: Int = maxDictation,
                       maxImported: Int = maxImported) -> (kept: [HistoryEntry], dropped: [HistoryEntry]) {
        var room: [HistoryKind: Int] = [.dictation: maxDictation,
                                        .imported: maxImported, .call: maxImported]
        var keptReversed: [HistoryEntry] = [], droppedReversed: [HistoryEntry] = []
        for e in entries.reversed() {
            let k = e.resolvedKind
            if e.isClipboard { keptReversed.append(e); continue }
            if (room[k] ?? 0) > 0 { room[k]! -= 1; keptReversed.append(e) } else { droppedReversed.append(e) }
        }
        return (Array(keptReversed.reversed()), Array(droppedReversed.reversed()))
    }

    /// Последняя ДИКТОВКА, а не последняя запись: пункт «Скопировать последнюю диктовку» обещает
    /// именно диктовку, и скопированная минуту назад строка из письма его обещанием не является.
    /// Расшифровка файла тоже не диктовка: положить часовой созвон в буфер по пункту меню было бы
    /// сюрпризом.
    static func lastDictation(_ entries: [HistoryEntry]) -> HistoryEntry? {
        entries.last { $0.resolvedKind == .dictation }
    }

    static func isExpired(_ entry: HistoryEntry, before cutoff: Date) -> Bool {
        !entry.isClipboard && !entry.isImported && entry.date < cutoff
    }

    static func visibleVoiceEntries(_ entries: [HistoryEntry]) -> [HistoryEntry] {
        entries.filter { !$0.isClipboard }
    }

    static func clearingVoice(in entries: [HistoryEntry], confirmed snapshot: [HistoryEntry]) -> [HistoryEntry]? {
        guard visibleVoiceEntries(entries) == snapshot else { return nil }
        return entries.filter(\.isClipboard)
    }

    /// A restarted recorder may finish a session whose card was already committed.
    static func replayCall(_ entry: HistoryEntry, in entries: [HistoryEntry], allowAudio: Bool,
                           earlierTextLabel: String = "") -> [HistoryEntry]? {
        guard entry.kind == .call, let id = entry.sessionID,
              let index = entries.firstIndex(where: { $0.kind == .call && $0.sessionID == id }) else { return nil }
        let existing = entries[index]
        if let coverage = entry.recoveredSegments, let previous = existing.callCoverage {
            // Never discard earlier (disjoint) salvaged segments.
            guard Set(previous).isSubset(of: Set(coverage)) else { return entries }
            if Set(previous) == Set(coverage), existing.audio != nil || entry.audio == nil { return entries }
        }
        if existing.partialAudioSegments != nil || (existing.callCoverage == nil && entry.recoveredSegments != nil) {
            // Only extend the audio. A re-transcription of the readable pieces
            // cannot stand in for words the microphone captured live.
            guard allowAudio, entry.audio != nil, entry.recoveredSegments?.isEmpty != true,
                  existing.audio == nil || existing.partialAudioSegments != nil else { return entries }
            var updated = entries
            updated[index].audio = entry.audio
            updated[index].wave = entry.wave
            updated[index].audioDuration = entry.audioDuration
            updated[index].partialAudioSegments = entry.recoveredSegments
            return updated
        }
        if let previous = existing.callCoverage {
            // Do not relabel an older, shorter clip as complete if encoding its replacement failed.
            if allowAudio, existing.audio != nil, entry.audio == nil { return entries }
            let earlier = existing.earlierCallText ?? (previous.isEmpty ? existing.text : nil)
            var text = entry.text
            if text.isEmpty, entry.recoveredSegments == nil {
                // A salvaged transcript starts with a generated gap notice on its own paragraph.
                // Preserve any previously recognized speech when a full pass yields silence.
                if previous.isEmpty { text = existing.text }
                else if let separator = existing.text.range(of: "\n\n") { text = String(existing.text[separator.upperBound...]) }
            }
            if let earlier, !earlier.isEmpty, !text.contains(earlier) {
                text = text.isEmpty ? earlier : text + "\n\n" + earlierTextLabel + "\n" + earlier
            }
            var updated = entries
            if text.isEmpty, entry.audio == nil, entry.recoveredSegments == nil {
                updated.remove(at: index)
                return updated
            }
            updated[index] = HistoryEntry(date: existing.date, text: text,
                                          audio: allowAudio ? entry.audio : nil, wave: allowAudio ? entry.wave : nil,
                                          audioDuration: allowAudio ? entry.audioDuration : nil, kind: .call, app: entry.app, sessionID: id, recoveredSegments: entry.recoveredSegments,
                                          earlierCallText: entry.recoveredSegments == nil ? nil : earlier)
            return updated
        }
        guard allowAudio, existing.audio == nil, entry.audio != nil else { return entries }
        var updated = entries
        updated[index] = HistoryEntry(date: existing.date, text: entry.text.isEmpty ? existing.text : entry.text, audio: entry.audio, wave: entry.wave,
                                      audioDuration: entry.audioDuration, kind: .call, app: existing.app, sessionID: id)
        return updated
    }

    /// Поиск по обоим типам сразу: по тексту и по имени программы, без учёта регистра.
    /// Пустой запрос совпадает со всем.
    static func matches(_ e: HistoryEntry, query: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return true }
        if e.text.lowercased().contains(q) { return true }
        if let app = e.app, app.lowercased().contains(q) { return true }
        return false
    }
}

/// Tracks writes and multi-step clipboard operations owned by Keyboop.
enum PasteboardOwnership {
    private static let lock = NSLock()
    private static var counts: [Int] = []
    private static var windowDepth = 0
    private static let remembered = 32

    static func note(_ changeCount: Int) {
        lock.lock(); defer { lock.unlock() }
        counts.append(changeCount)
        if counts.count > remembered { counts.removeFirst(counts.count - remembered) }
    }

    static func isOurs(_ changeCount: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return counts.contains(changeCount)
    }

    static func ownCounts() -> Set<Int> {
        lock.lock(); defer { lock.unlock() }
        return Set(counts)
    }

    static func beginOwnedWindow() {
        lock.lock(); defer { lock.unlock() }
        windowDepth += 1
    }

    static func endOwnedWindow() {
        lock.lock(); defer { lock.unlock() }
        windowDepth = max(0, windowDepth - 1)
    }

    static var inOwnedWindow: Bool {
        lock.lock(); defer { lock.unlock() }
        return windowDepth > 0
    }

    /// Только для стенда: между проверками реестр должен быть пустым.
    static func resetForTests() {
        lock.lock(); defer { lock.unlock() }
        counts.removeAll(); windowDepth = 0
    }
}
