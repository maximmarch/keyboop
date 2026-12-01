import AppKit
import ApplicationServices

struct SnippetInsertionOutcome {
    let insertedText: String
    let glue: String
}

/// Захваченный снимок контекста ввода на момент активации динамического сниппета (KB-004).
private struct SnippetContextSnapshot {
    let pid: pid_t
    let bundleID: String
    let sourceApp: NSRunningApplication?
    weak var ownWindow: NSWindow?
    let input: TextReplacer.Target.Snapshot
    let caretRect: NSRect?

    static func captureCurrent() -> SnippetContextSnapshot? {
        guard let front = NSWorkspace.shared.frontmostApplication,
              let input = TextReplacer.Target.snapshot(readCaret: true),
              input.receiver == front.processIdentifier,
              input.selection?.length == 0 else { return nil }
        let own = front.processIdentifier == ProcessInfo.processInfo.processIdentifier
        return SnippetContextSnapshot(pid: front.processIdentifier, bundleID: front.bundleIdentifier ?? "",
                                      sourceApp: front, ownWindow: own ? NSApp.keyWindow : nil,
                                      input: input, caretRect: CaretLocator.caretScreenRect())
    }
}

private enum ContextCheckFailure {
    case appChangedOrTerminated
    case windowChangedOrClosed
    case fieldChanged
    case secureInput
}

/// Координатор жизненного цикла формы динамического сниппета и безопасной вставки (KB-004).
/// Выносит UI и AX-проверки из горячего CGEventTap-колбэка на main thread, проверяет совпадение
/// исходного окна/поля перед вставкой и подавляет повторное срабатывание триггера.
final class SnippetInsertionCoordinator {
    static let shared = SnippetInsertionCoordinator()

    private let stateLock = NSLock()
    private var _isFormActive = false

    private var activeForm: SnippetFormController?
    private var activeSnapshot: SnippetContextSnapshot?
    private var pendingTrigger: String = ""
    private var pendingWhitespace: String = " "
    private var completionHandler: ((SnippetInsertionOutcome?) -> Void)?

    /// Потокобезопасный флаг для CGEventTap: пока открыта форма сниппета, блокируем авто-замены и ре-триггеры.
    var isFormActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isFormActive
    }

    private func setFormActive(_ active: Bool) {
        stateLock.lock()
        _isFormActive = active
        stateLock.unlock()
    }

    func beginInteractiveExpansion(
        snippet: SnippetV2,
        trigger: String,
        whitespace: String,
        completion: @escaping (SnippetInsertionOutcome?) -> Void
    ) {
        // Ставим флаг немедленно (синхронно до выхода из тапа), чтобы следующие нажатия не ушли мимо.
        stateLock.lock()
        if _isFormActive {
            stateLock.unlock()
            completion(nil)
            return
        }
        _isFormActive = true
        stateLock.unlock()

        let activation = TextReplacer.Target.capture(readCaret: false)
        DispatchQueue.main.async { [weak self] in
            self?.presentOnMain(snippet: snippet, trigger: trigger, whitespace: whitespace, activation: activation, completion: completion)
        }
    }

    private func presentOnMain(
        snippet: SnippetV2,
        trigger: String,
        whitespace: String,
        activation: TextReplacer.Target,
        completion: @escaping (SnippetInsertionOutcome?) -> Void
    ) {
        guard activation.generationIsCurrent, let snapshot = SnippetContextSnapshot.captureCurrent(),
              activation.generationIsCurrent else {
            kbLog("snippet-form: не удалось захватить контекст ввода — отмена")
            setFormActive(false)
            completion(nil)
            return
        }

        if !SecureInputPolicy.canWrite("snippet-form-open") {
            kbLog("snippet-form: Secure Input активен в \(snapshot.bundleID) — форма не показана")
            setFormActive(false)
            AppBanner.shared.show(
                title: L10n.t("snip.form.abortTitle"),
                body: L10n.t("snip.form.abortSecure"),
                autoDismiss: 4.0
            )
            completion(nil)
            return
        }

        activeSnapshot = snapshot
        pendingTrigger = trigger
        pendingWhitespace = whitespace
        completionHandler = completion

        let form = SnippetFormController(
            snippet: snippet,
            onConfirm: { [weak self] renderedText in
                self?.handleConfirm(renderedText: renderedText)
            },
            onCancel: { [weak self] in
                self?.handleCancel()
            }
        )
        activeForm = form
        form.show(nearCaretRect: snapshot.caretRect)
    }

    private func handleConfirm(renderedText: String) {
        guard let snapshot = activeSnapshot else {
            finishSession(with: nil)
            return
        }
        let trigger = pendingTrigger
        let ws = pendingWhitespace
        activeForm = nil

        guard !renderedText.isEmpty else {
            kbLog("snippet-form: пустой результат рендера — триггер сохранен")
            restoreFocusAndRun(snapshot: snapshot) { [weak self] in
                AppBanner.shared.show(
                    title: L10n.t("snip.form.abortTitle"),
                    body: L10n.t("snip.form.emptyResult"),
                    autoDismiss: 4.0
                )
                self?.finishSession(with: nil)
            }
            return
        }

        restoreFocusAndRun(snapshot: snapshot) { [weak self] in
            guard let self else { return }
            if let failure = self.verifyTargetContext(snapshot: snapshot) {
                self.reportAbort(failure: failure, bundleID: snapshot.bundleID, text: renderedText)
                self.finishSession(with: nil)
                return
            }

            // §7: Если форма была открыта по Enter или Tab, не отправляем их после вставки,
            // чтобы не отправить сообщение в чате и не увести фокус из формы.
            let glue: String
            if ws == " " {
                if let last = renderedText.last, last == " " || last == "\n" || last == "\t" {
                    glue = ""
                } else {
                    glue = " "
                }
            } else {
                glue = ""
            }

            let finalPayload = renderedText + glue
            let target = TextReplacer.Target.capture(matching: snapshot.input)
            TextReplacer.replaceChecked(suffix: trigger, with: finalPayload, target: target, settle: 55_000) { [weak self] applied in
                guard applied else {
                    self?.reportAbort(failure: .fieldChanged, bundleID: snapshot.bundleID, text: renderedText)
                    self?.finishSession(with: nil)
                    return
                }
                kbLog("snippet-form: вставка -\(trigger.count)+\(renderedText.count) симв. в \(snapshot.bundleID)")
                self?.finishSession(with: SnippetInsertionOutcome(insertedText: renderedText, glue: glue))
            }
        }
    }

    private func handleCancel() {
        guard let snapshot = activeSnapshot else {
            finishSession(with: nil)
            return
        }
        let ws = pendingWhitespace
        activeForm = nil

        restoreFocusAndRun(snapshot: snapshot) { [weak self] in
            guard let self else { return }
            // Проглоченный пробел восстанавливаем только если остались в том же окне/поле.
            // Enter и Tab после отмены НЕ пересылаем, чтобы не отправить неготовый триггер в чат.
            if ws == " ", self.verifyTargetContext(snapshot: snapshot) == nil {
                let target = TextReplacer.Target.capture(matching: snapshot.input)
                TextReplacer.insert(" ", target: target) { [weak self] applied in
                    if applied { kbLog("snippet-form: отмена, пробел восстановлен в \(snapshot.bundleID)") }
                    self?.finishSession(with: nil)
                }
            } else {
                kbLog("snippet-form: отмена, триггер сохранён в \(snapshot.bundleID)")
                self.finishSession(with: nil)
            }
        }
    }

    private func finishSession(with outcome: SnippetInsertionOutcome?) {
        let cb = completionHandler
        activeForm = nil
        activeSnapshot = nil
        pendingTrigger = ""
        pendingWhitespace = " "
        completionHandler = nil
        setFormActive(false)
        cb?(outcome)
    }

    // MARK: - Focus Restoration & Context Verification

    private func restoreFocusAndRun(snapshot: SnippetContextSnapshot, deadlineOffset: TimeInterval = 0.35, action: @escaping () -> Void) {
        if snapshot.pid == ProcessInfo.processInfo.processIdentifier {
            snapshot.ownWindow?.makeKeyAndOrderFront(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: action)
            return
        }

        if let app = snapshot.sourceApp, !app.isTerminated {
            app.activate(options: [])
        } else {
            action()
            return
        }

        let deadline = ProcessInfo.processInfo.systemUptime + deadlineOffset
        func poll() {
            let frontPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if frontPid == snapshot.pid && !NSApp.isActive {
                // Небольшая пауза на фиксацию firstResponder целевым приложением.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: action)
                return
            }
            if ProcessInfo.processInfo.systemUptime >= deadline {
                action()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025, execute: poll)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03, execute: poll)
    }

    private func verifyTargetContext(snapshot: SnippetContextSnapshot) -> ContextCheckFailure? {
        guard let currentFront = NSWorkspace.shared.frontmostApplication,
              currentFront.processIdentifier == snapshot.pid,
              snapshot.sourceApp?.isTerminated == false else {
            return .appChangedOrTerminated
        }

        guard SecureInputPolicy.canWrite("snippet-form-verify") else {
            return .secureInput
        }

        let isOwnApp = (snapshot.pid == ProcessInfo.processInfo.processIdentifier)
        if isOwnApp, let origOwn = snapshot.ownWindow {
            if NSApp.keyWindow !== origOwn {
                return .windowChangedOrClosed
            }
        }

        // The captured field, window, document and selection are revalidated on the
        // synthesis queue immediately before the first event, including expected trigger text.
        return nil
    }

    private func reportAbort(failure: ContextCheckFailure, bundleID: String, text: String) {
        let bodyKey: String
        let reasonLog: String
        switch failure {
        case .appChangedOrTerminated:
            bodyKey = "snip.form.abortApp"
            reasonLog = "app_changed"
        case .windowChangedOrClosed:
            bodyKey = "snip.form.abortWindow"
            reasonLog = "window_changed"
        case .fieldChanged:
            bodyKey = "snip.form.abortField"
            reasonLog = "field_changed"
        case .secureInput:
            bodyKey = "snip.form.abortSecure"
            reasonLog = "secure_input"
        }
        kbLog("snippet-form: вставка отменена (\(reasonLog), \(bundleID))")
        AppBanner.shared.show(
            title: L10n.t("snip.form.abortTitle"),
            body: L10n.t(bodyKey),
            actions: [AppBanner.Action(title: L10n.t("hist.copy"), coral: true) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            }]
        )
    }
}
