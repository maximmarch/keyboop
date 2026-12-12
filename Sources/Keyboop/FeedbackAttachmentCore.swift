import Foundation

/// После отправки JSON выбор файла зафиксирован. Если загрузка не удалась,
/// можно повторить её с тем же токеном или закончить без файла.
struct FeedbackSubmission {
    struct File {
        let url: URL
        let type: String
        let size: Int
        private let selected: stat

        init?(_ url: URL, type: String, size: Int) {
            var info = stat()
            guard url.isFileURL, lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                  info.st_size == size, FeedbackAttachmentPolicy.verdict(fileExtension: url.pathExtension,
                                                                        size: size) == .ok(type: type) else { return nil }
            self.url = url
            self.type = type
            self.size = size
            selected = info
        }

        /// Read on a worker only after Send. Bound the read even if the file grows,
        /// and avoid sending bytes from a replacement at the same path.
        func snapshot() -> Data? {
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            defer { close(fd) }
            func unchanged() -> Bool {
                var current = stat()
                return fstat(fd, &current) == 0 && current.st_dev == selected.st_dev
                    && current.st_ino == selected.st_ino && current.st_size == size
                    && current.st_ctimespec.tv_sec == selected.st_ctimespec.tv_sec
                    && current.st_ctimespec.tv_nsec == selected.st_ctimespec.tv_nsec
            }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
            guard unchanged(), let bytes = try? file.read(upToCount: size),
                  bytes.count == size, unchanged() else { return nil }
            return bytes
        }
    }

    typealias Upload = (token: String, type: String, bytes: Data)
    private enum Phase { case editing, sending, uploading(Upload), retry(Upload), done }
    private var phase = Phase.editing
    private(set) var file: File?

    var canEdit: Bool {
        if case .editing = phase { return true }
        return false
    }
    var canRetry: Bool {
        if case .retry = phase { return true }
        return false
    }
    var canRemove: Bool { canEdit || canRetry }

    mutating func select(_ url: URL, type: String, size: Int) -> Bool {
        guard canEdit, let selected = File(url, type: type, size: size) else { return false }
        file = selected
        return true
    }

    mutating func remove() -> Bool {
        guard canRemove else { return false }
        if canRetry { phase = .done }
        file = nil
        return true
    }

    mutating func begin() -> Bool {
        guard canEdit else { return false }
        phase = .sending
        return true
    }

    mutating func sendFailed() {
        if case .sending = phase { phase = .editing }
    }

    mutating func sent(token: String?, bytes: Data?) -> Upload? {
        guard case .sending = phase else { return nil }
        guard let file, let token, let bytes, bytes.count == file.size else {
            phase = .done    // если файл остался, его можно предложить отправить по почте
            return nil
        }
        let upload = (token, file.type, bytes)
        phase = .uploading(upload)
        return upload
    }

    mutating func uploadFinished(_ ok: Bool) {
        guard case let .uploading(upload) = phase else { return }
        phase = ok ? .done : .retry(upload)
        if ok { file = nil }
    }

    mutating func retry() -> Upload? {
        guard case let .retry(upload) = phase else { return nil }
        phase = .uploading(upload)
        return upload
    }
}

/// Вложение к отзыву (задача 191, 05.09.2026): что принимаем и как везём. Чистая часть без AppKit,
/// проверяется стендом `stands/run-feedbackattach.sh`.
///
/// Протокол в два шага, зеркало серверного (`site-admin/server.py` + `feedback_attachment.py`):
///   1. обычный JSON в /api/feedback получает поле `attachment: {type, size}`; сервер кладёт текст
///      в базу и отвечает `upload.token`;
///   2. сырой файл уходит в /api/feedback/attachment с токеном в заголовке `X-Keyboop-Upload`.
/// Разделено намеренно: если файл не дойдёт, текст уже у автора, и человек не переписывает отзыв.
/// На сервере файл живёт секунды: временный файл → Telegram владельца → удаление. Хранилища нет,
/// и подпись под кнопкой говорит это прямо (принцип №2: человек видит, что и куда уходит).
enum FeedbackAttachmentPolicy {
    static let imageMaxBytes = 10 * 1024 * 1024
    static let videoMaxBytes = 25 * 1024 * 1024
    static let endpoint = URL(string: "https://keyboop.com/api/feedback")!
    static let uploadEndpoint = URL(string: "https://keyboop.com/api/feedback/attachment")!

    /// Тип по расширению. Сигнатуру файла сверяет сервер; здесь отсеиваем заранее, чтобы не гонять
    /// мегабайты, которые всё равно отклонят.
    static func contentType(forExtension ext: String) -> String? {
        switch ext.lowercased() {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "mp4": return "video/mp4"
        case "mov": return "video/quicktime"
        default: return nil
        }
    }

    static func isImage(_ type: String) -> Bool { type.hasPrefix("image/") }
    static func limit(for type: String) -> Int { isImage(type) ? imageMaxBytes : videoMaxBytes }

    enum Verdict: Equatable { case ok(type: String), unsupported, empty, tooLarge(limit: Int) }

    static func verdict(fileExtension: String, size: Int) -> Verdict {
        guard let type = contentType(forExtension: fileExtension) else { return .unsupported }
        guard size > 0 else { return .empty }
        let cap = limit(for: type)
        return size > cap ? .tooLarge(limit: cap) : .ok(type: type)
    }

    /// «1.2 МБ» / «340 КБ». Единицы подставляет вызывающий: локализация живёт в L10n, а не здесь.
    static func humanSize(_ bytes: Int, mb: String = "МБ", kb: String = "КБ") -> String {
        if bytes >= 1_048_576 { return String(format: "%.1f %@", Double(bytes) / 1_048_576, mb) }
        return "\(max(1, bytes / 1024)) \(kb)"
    }

    /// Поле `attachment` для JSON первого шага.
    static func declaration(type: String, size: Int) -> [String: Any] { ["type": type, "size": size] }

    /// Токен второго шага из ответа сервера; nil — сервер файла не ждёт (старый сервер или отказ).
    static func uploadToken(fromResponse data: Data) -> String? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let up = obj["upload"] as? [String: Any],
              let token = up["token"] as? String, !token.isEmpty else { return nil }
        return token
    }

    /// Запрос второго шага: тело — сам файл, тип и токен в заголовках. Content-Length URLSession
    /// ставит по файлу сам, а сервер сверяет его с заявленным размером байт в байт.
    static func uploadRequest(token: String, type: String, url: URL = uploadEndpoint) -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue(type, forHTTPHeaderField: "Content-Type")
        req.setValue(token, forHTTPHeaderField: "X-Keyboop-Upload")
        req.timeoutInterval = 120
        return req
    }
}
