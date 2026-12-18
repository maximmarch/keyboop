
extension WordCompletion {
    func panelHasImmediateTransitions() -> Bool {
        _ = NSApplication.shared
        displayOverlay(NSView(), frame: NSRect(x: -30000, y: -30000, width: 1, height: 1))
        defer { invalidate() }
        return overlay?.animationBehavior == NSWindow.AnimationBehavior.none
    }

    var lookupActive: Bool { request != nil }
    var resultSettled: Bool { request == nil || (hasSuggestion && pendingCycles == 0 && queuedCommands == 0) }
    var currentSuffix: String? { suggestion?.displayedSuffix }
    var liveRequest: WordCompletionRequest? { request }
    func flushWorker() { worker.sync {} }
    func seedLexicon() {
        worker.sync {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [PreviewProtocol.self]
            localModel = PredictiveLocalModel(configuration: configuration)
            let counts = ["presentation": 100, "president": 99, "pressure": 75, "schedule": 15]
            index = WordCompletionIndex(words: Set(counts.keys), frequencies: counts)
            nextWordIndex = NextWordIndex(one: ["the": "project", "hello": "kind", "good": "morning"],
                                          two: ["for the": "meeting", "say hello": "kind", "hello kind": "world"])
            infillWords = ["good everyone": "morning"]
        }
    }
    func teach(_ word: String, in app: String = "fixture") {
        let session = PersonalPredictionStore.shared.session!
        for _ in 0..<3 {
            savePersonalObservation(PersonalPredictionObservation(word: word, context: ["notify"])!,
                                    session: session, scope: WebsiteContextProvider.shared.learningScope(in: app)!)
        }
        worker.sync {}
    }
    private final class FixtureKeyboard {}
    private static func TISCopyCurrentKeyboardInputSource() -> Unmanaged<FixtureKeyboard>? { .passRetained(FixtureKeyboard()) }
    private static func TISGetInputSourceProperty(_ source: FixtureKeyboard, _ key: CFString) -> UnsafeMutableRawPointer? {
        Unmanaged.passUnretained(kTISTypeKeyboardLayout as CFString).toOpaque()
    }

    func stageVisible(_ suffix: String, infill: Bool = false) {
        resetInferenceContext()
        let field = Self.readField(pid: TextReplacer.pid)!
        suggestion = Suggestion(field: field, trigger: infill ? .infill : .completion(useContext: false),
                                prefix: infill ? "" : field.before, suffix: suffix, inputSource: Self.keyboardLayoutID()!,
                                displayedSuffix: suffix, usageLanguage: .en)
    }

    // Serialize behind the delayed verification read and its main-queue update.
    func finishUsageRead(_ done: @escaping () -> Void) {
        worker.asyncAfter(deadline: .now() + .milliseconds(50)) { DispatchQueue.main.async(execute: done) }
    }
}
