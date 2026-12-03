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

    static func captureCurrent(input: TextReplacer.Target.Snapshot) -> SnippetContextSnapshot? {
        guard let front = NSWorkspace.shared.frontmostApplication,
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
    private enum FormState { case idle, opening, visible }
    private var state: FormState = .idle

    private var activeForm: SnippetFormController?
    private var activeSnapshot: SnippetContextSnapshot?
    private var completionHandler: ((SnippetInsertionOutcome?) -> Void)?

    /// Потокобезопасный флаг для CGEventTap: пока открыта форма сниппета, блокируем авто-замены и ре-триггеры.
    var isFormActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return state == .visible
    }

    private func setState(_ newState: FormState) {
        stateLock.lock()
        state = newState
        stateLock.unlock()
    }

    func beginInteractiveExpansion(
        snippet: SnippetV2,
        boundary: InputEventPolicy.InteractiveSnippetBoundary,
        completion: @escaping (SnippetInsertionOutcome?) -> Void
    ) -> Bool {
        stateLock.lock()
        guard state == .idle else { stateLock.unlock(); return false }
        state = .opening
        stateLock.unlock()

        let activation = TextReplacer.Target.capture(readCaret: false)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // The triggering Space may still be travelling to the editor. The form
            // must never take keyboard focus before the physical key has landed.
            var input: TextReplacer.Target.Snapshot?
            for attempt in 0..<5 {
                guard activation.generationIsCurrent else { break }
                if attempt > 0 { Thread.sleep(forTimeInterval: 0.015) }
                input = activation.replacementSnapshot(boundary.editorSuffix)
                if input != nil { break }
            }
            let captured = input
            DispatchQueue.main.async {
                guard let self else { return }
                guard activation.generationIsCurrent, let captured,
                      let snapshot = SnippetContextSnapshot.captureCurrent(input: captured),
                      activation.generationIsCurrent else {
                    self.setState(.idle)
                    completion(nil)
                    return
                }
                self.presentOnMain(snippet: snippet, boundary: boundary, snapshot: snapshot, completion: completion)
            }
        }
        return true
    }

    private func presentOnMain(
        snippet: SnippetV2,
        boundary: InputEventPolicy.InteractiveSnippetBoundary,
        snapshot: SnippetContextSnapshot,
        completion: @escaping (SnippetInsertionOutcome?) -> Void
    ) {
        if !SecureInputPolicy.canWrite("snippet-form-open") {
            setState(.idle)
            AppBanner.shared.show(
                title: L10n.t("snip.form.abortTitle"),
                body: L10n.t("snip.form.abortSecure"),
                autoDismiss: 4.0
            )
            completion(nil)
            return
        }

        setState(.visible)
        activeSnapshot = snapshot
        completionHandler = completion

        let form = SnippetFormController(
            snippet: snippet,
            onConfirm: { [weak self] renderedText in
                self?.handleConfirm(renderedText: renderedText, boundary: boundary)
            },
            onCancel: { [weak self] in
                self?.handleCancel()
            }
        )
        activeForm = form
        form.show(nearCaretRect: snapshot.caretRect)
    }

    private func handleConfirm(renderedText: String, boundary: InputEventPolicy.InteractiveSnippetBoundary) {
        guard let snapshot = activeSnapshot else {
            finishSession(with: nil)
            return
        }
        let trigger = boundary.trigger
        let ws = boundary.whitespace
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
            TextReplacer.replaceChecked(suffix: boundary.editorSuffix, with: finalPayload, target: target, settle: 55_000) { [weak self] applied in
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
        activeForm = nil
        restoreFocusAndRun(snapshot: snapshot) { [weak self] in self?.finishSession(with: nil) }
    }

    private func finishSession(with outcome: SnippetInsertionOutcome?) {
        let cb = completionHandler
        activeForm = nil
        activeSnapshot = nil
        completionHandler = nil
        setState(.idle)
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
