
extension WordCompletion {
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
