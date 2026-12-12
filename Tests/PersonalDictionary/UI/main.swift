import AppKit

let app = NSApplication.shared
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
let dictionary = PersonalDictionary(file: dir.appendingPathComponent("dictionary.json"))
var checks = 0
func verify(_ condition: @autoclosure () -> Bool, _ label: String) {
    checks += 1
    guard condition() else { print("FAIL \(label)"); exit(1) }
}

func snapshot(_ window: NSWindow, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["KEYBOOP_DICTIONARY_SCREENSHOTS"],
          let view = window.contentView else { return }
    view.layoutSubtreeIfNeeded()
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fatalError("missing bitmap") }
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
        view.cacheDisplay(in: view.bounds, to: rep)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.windowBackgroundColor.setFill()
        view.bounds.fill(using: .destinationOver)
        NSGraphicsContext.restoreGraphicsState()
    }
    let url = URL(fileURLWithPath: folder).appendingPathComponent(name + ".png")
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let before = "тайм прогресс"
let term = PersonalTerm(heard: before, spelling: "", bundleID: "com.apple.TextEdit")
var selected = before
var writes = 0
var attempts = 0
func edit(_ store: PersonalDictionary, ru: Bool = true) -> DictionaryEditor {
    var fresh = term
    fresh.id = UUID()
    return DictionaryEditor(store: store, term: fresh, selection: true, ru: ru) { result in
        verify(store.entries.contains(result), "persist before write")
        attempts += 1
        if selected == before { selected = result.spelling; writes += 1 }
    }
}
let cancel = edit(dictionary)
cancel.spelling.stringValue = "Cancelled"
cancel.cancel(nil)
verify(dictionary.entries.isEmpty && writes == 0 && attempts == 0, "cancel saves and replaces nothing")
let failure = PersonalDictionary(file: dir.appendingPathComponent("blocked/data"))
try Data().write(to: dir.appendingPathComponent("blocked"))
let denied = edit(failure)
denied.spelling.stringValue = "Denied"
denied.save(nil)
verify(!denied.errorLabel.stringValue.isEmpty && attempts == 0 && failure.entries.isEmpty, "record failure prevents a write")
let panel = edit(dictionary)
panel.appearance = NSAppearance(named: .aqua)
panel.save(nil)
verify(!panel.errorLabel.stringValue.isEmpty && attempts == 0, "invalid spelling")
panel.spelling.stringValue = "TimeProgress"
panel.project.stringValue = "Work"
panel.errorLabel.stringValue = ""
try snapshot(panel, "correction-ru")
panel.save(nil)
verify(writes == 1 && selected == "TimeProgress" && dictionary.entries.first?.project == "Work", "replace confirmed selection")
let changed = edit(dictionary, ru: false)
changed.spelling.stringValue = "AnotherName"
changed.appearance = NSAppearance(named: .darkAqua)
try snapshot(changed, "correction-en")
selected = "a different field"
changed.save(nil)
verify(attempts == 2 && writes == 1 && selected == "a different field", "skip stale selection")
let duplicate = edit(dictionary)
duplicate.spelling.stringValue = "AnotherName"
duplicate.save(nil)
verify(!duplicate.errorLabel.stringValue.isEmpty && attempts == 2, "duplicate keeps editor open")
try snapshot(duplicate, "duplicate-ru")
let sample = PersonalTerm(heard: "кейбуп", spelling: "Keyboop", suggestions: false)
try dictionary.upsert(sample)
try dictionary.upsert(PersonalTerm(spelling: "Codex", dictation: false, protection: false, project: "Work"))
for ru in [true, false] {
    let manager = PersonalDictionaryWindow(store: dictionary, ru: ru) { _ in [sample] }
    manager.appearance = NSAppearance(named: ru ? .aqua : .darkAqua)
    verify(manager.table.numberOfRows == 4, "all records")
    manager.active.selectItem(at: 1)
    manager.chooseProject(nil)
    verify(dictionary.activeProject == "Work", "choose project")
    try snapshot(manager, ru ? "manager-ru" : "manager-en")
    manager.search.stringValue = "ТАЙМ"
    manager.reload()
    verify(manager.table.numberOfRows == 2, "search spoken variant")
    manager.search.stringValue = ""
    manager.source.selectItem(at: 1)
    manager.reload()
    verify(manager.table.numberOfRows == 1 && dictionary.entries.count == 4, "source preview does not migrate")
    try snapshot(manager, ru ? "source-ru" : "source-en")
}
print("Personal Dictionary AppKit: \(checks) checks passed")
