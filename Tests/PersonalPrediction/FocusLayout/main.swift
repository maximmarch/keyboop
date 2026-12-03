import Foundation

// Replace process-global AppKit state and supply AX snapshots directly to the production coordinator.
enum Pause { static var active = false }
class AppSettings { static let shared = AppSettings(); var predictLayoutEnabled = true; var developerMode = false }
enum Engine {
    static func frontmostBundleID() -> String { "test.editor" }
    static func appMode(for bundleID: String) -> String { "" }
    static func isDevBundleID(_ bundleID: String) -> Bool { false }
}
enum RuleResolver {
    static func resolveCurrent(bundleID: String) -> (sitePreferredLayoutExplicit: Bool, effectiveExceptionMode: String) {
        (false, "")
    }
}
class ExceptionStore { static let shared = ExceptionStore(); func appLayout(_ bundleID: String) -> String { "" } }
class LayoutData { static let shared = LayoutData(); let wordsEn: Set<String> = [] }
func kbLog(_ message: String) {}

func wait(_ condition: () -> Bool) {
    let end = Date().addingTimeInterval(3)
    while !condition(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    precondition(condition())
}
func snapshot(_ name: String, bundleID: String = Engine.frontmostBundleID()) -> AXFocusSnapshot {
    AXFocusSnapshot(bundleID: bundleID, isEditableTextInput: true, isSecureField: false,
                    contextIdentity: name, hasSpecificIdentity: true, beforeCaret: nil, fieldText: nil,
                    paneText: nil, paneTailHash: "")
}

let domain = "keyboop.focus.test." + UUID().uuidString
let prefs = UserDefaults(suiteName: domain)!
defer { prefs.removePersistentDomain(forName: domain) }
let memory = ContextLayoutMemory(defaults: prefs)
let lock = NSLock()
var current = snapshot("A")
let predictor = FocusLayoutPredictor(memory: memory) { lock.withLock { current } }
func remembered(_ chat: String) -> ContextLayoutMemory.Entry? {
    memory.lookup(hash: ContextLayoutMemory.contextHash(bundleID: Engine.frontmostBundleID(), identity: chat))
}
predictor.noteManualLayoutChoice(cyrillic: false)
wait { remembered("A")?.cyrillic == false }
lock.withLock { current = snapshot("B") }
predictor.schedulePredict(reason: .click, delay: 0.25)
predictor.noteRealKey(at: ProcessInfo.processInfo.systemUptime)
predictor.noteManualLayoutChoice(cyrillic: true)
wait { remembered("B")?.cyrillic == true }
precondition(remembered("A")?.cyrillic == false)
lock.withLock { current = snapshot("C") }
predictor.noteManualLayoutChoice(cyrillic: true)
predictor.schedulePredict(reason: .click, delay: 0.25)
predictor.noteRealKey(at: ProcessInfo.processInfo.systemUptime)
lock.withLock { current = snapshot("D") }
predictor.noteManualLayoutChoice(cyrillic: false)
wait { remembered("D")?.cyrillic == false }
precondition(remembered("C") == nil)
lock.withLock { current = snapshot("stale", bundleID: "another.editor") }
predictor.noteManualLayoutChoice(cyrillic: true)
RunLoop.main.run(until: Date().addingTimeInterval(0.05))
precondition(memory.lookup(hash: ContextLayoutMemory.contextHash(bundleID: "another.editor", identity: "stale")) == nil)

for before in [String(repeating: "😀", count: 12) + " hello", "👨‍👩‍👦 e\u{301} hello"] {
    let whole = before + " привет"
    precondition(AXFocusInspector.textBeforeCaret(in: whole, utf16Offset: before.utf16.count) == before)
}
precondition(AXFocusInspector.textBeforeCaret(in: "😀", utf16Offset: 1) == nil)
precondition(AXFocusInspector.textBeforeCaret(in: "abcd", utf16Offset: 20) == nil)
print("PASS focus change during typing, stale manual choice, UTF-16 caret around emoji and combining marks")
