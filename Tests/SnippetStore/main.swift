import AppKit

// Bind the form to in-memory dependencies. There is no system clipboard access
// and no window, global monitor or key event.
enum L10n { static func t(_ key: String, _ arguments: CVarArg...) -> String { key } }
enum DS { static let coral = NSColor.red }
func kbLog(_ value: String) {}
final class NSPasteboard {
    static let general = NSPasteboard()
    var value = ""
    var reads = 0
    func string(forType type: AppKit.NSPasteboard.PasteboardType) -> String? {
        reads += 1
        return value
    }
}

let domain = "KeyboopSnippetMigration-" + UUID().uuidString
let defaults = UserDefaults(suiteName: domain)!
defer { defaults.removePersistentDomain(forName: domain) }

let v1 = [["hello", "one"], ["bye", "two"]]
defaults.set(v1, forKey: "snippetsOrdered")
let migrated = SnippetStore(defaults: defaults)
precondition(migrated.pairs().map { $0.1 } == ["one", "two"])
precondition(defaults.array(forKey: "snippetsOrdered") as? [[String]] == v1)
var rich = migrated.allSnippets()[0]
rich.kind = .template
rich.isPrivate = true
try migrated.upsert(rich)
let good = defaults.data(forKey: "snippetsV2")!
let reopened = SnippetStore(defaults: defaults)
precondition(reopened.allSnippets()[0].id == rich.id && reopened.allSnippets()[0].isPrivate)
precondition(reopened.allSnippets()[0].kind == .template)
var future = rich
future.schemaVersion += 1
let encoder = JSONEncoder()
let validRow = try JSONSerialization.jsonObject(with: encoder.encode(rich))
let malformedRow = try JSONSerialization.data(withJSONObject: [validRow, ["body": "incomplete"]])
let badArchives = try [Data([0x12]), encoder.encode([future]), malformedRow, encoder.encode([rich, rich])]
for original in badArchives {
    defaults.set(original, forKey: "snippetsV2")
    let blocked = SnippetStore(defaults: defaults)
    precondition(blocked.archiveUnavailable && blocked.allSnippets().isEmpty)
    blocked.setAll([("a", "b")])
    _ = blocked.syncInlineRows([(nil, "a", "b")])
    blocked.remove(id: rich.id)
    do { try blocked.upsert(rich); fatalError("wrote into blocked archive") }
    catch SnippetStoreError.unreadableArchive { }
    do { try blocked.setEnabled(id: rich.id, enabled: false); fatalError("unblocked edit") }
    catch SnippetStoreError.unreadableArchive { }
    precondition(defaults.data(forKey: "snippetsV2") == original)
}
defaults.set("unsupported", forKey: "snippetsV2")
precondition(SnippetStore(defaults: defaults).archiveUnavailable && defaults.string(forKey: "snippetsV2") == "unsupported")
defaults.removeObject(forKey: "snippetsV2")
defaults.set([["short"]], forKey: "snippetsOrdered")
precondition(SnippetStore(defaults: defaults).archiveUnavailable && defaults.object(forKey: "snippetsV2") == nil)
defaults.set(good, forKey: "snippetsV2")
precondition(SnippetStore(defaults: defaults).allSnippets().first?.id == rich.id)
print("PASS snippet migration, valid rich V2, unknown schema, damaged archives, duplicate IDs and read-only protection")

let copySource = [
    SnippetV2(trigger: "public", body: "ordinary"),
    SnippetV2(trigger: "private", body: "hidden", isPrivate: true),
    SnippetV2(trigger: "form", kind: .template, body: "{{name}}"),
    SnippetV2(trigger: "off", body: "disabled", enabled: false)
]
precondition(TextSnippetStore.copyablePairs(copySource).map { $0.0 } == ["public"])
print("PASS only explicit, enabled plain entries are offered to the snippet picker")

var failures = 0
func expect(_ ok: Bool, _ reason: String) {
    if !ok { print("FAIL " + reason); failures += 1 }
}

do {
    var original = rich
    original.body = "{{name}}: {{clipboard}}"
    original.fields = [SnippetField(key: "name", required: true)]
    original.allowClipboard = true
    original.enabled = false
    let store = SnippetStore(defaults: defaults)
    try store.upsert(original)
    let other = store.allSnippets()[1]
    func edit(_ name: String) {
        let ids = store.syncInlineRows([(original.id, name, "••••"), (other.id, other.trigger, other.body), (nil, "", "")])
        expect(ids == [original.id, other.id, nil], "draft keeps its identity")
    }
    edit("")
    expect(SnippetStore(defaults: defaults).snippet(id: original.id)?.trigger == original.trigger,
           "empty trigger does not delete a persisted template")
    edit("BYE")
    edit("byes")
    let saved = SnippetStore(defaults: defaults)
    let renamed = saved.snippet(id: original.id)
    expect(renamed?.trigger == "byes" && renamed?.kind == .template && renamed?.fields == original.fields &&
           renamed?.allowClipboard == true && renamed?.body == original.body && renamed?.isPrivate == true &&
           renamed?.enabled == false, "rename preserves private, disabled template and original body")
    expect(saved.snippet(id: other.id)?.enabled == true && TextSnippetStore.copyablePairs(saved.allSnippets()).map { $0.0 } == ["bye"],
           "transient collision neither disables a neighbour nor exposes a private entry")
    try saved.setEnabled(id: original.id, enabled: true)
    _ = saved.syncInlineRows([(original.id, "BYE", "••••"), (other.id, "bye", "two")])
    expect(saved.snippet(forTyped: "bye")?.id == other.id && saved.snippet(forTyped: "byes")?.id == original.id,
           "conflict preserves both previously active entries")
    let disabled = SnippetV2(trigger: "BYE", body: "old", enabled: false)
    try saved.upsert(disabled)
    _ = saved.syncInlineRows([(disabled.id, "BYE", "new")])
    expect(SnippetStore(defaults: defaults).snippet(id: disabled.id)?.body == "new"
           && saved.snippet(forTyped: "bye")?.id == other.id, "disabled duplicate still accepts edits to its own body")
    let displayOrder = [other.id, disabled.id, original.id]
    _ = saved.syncInlineRows([(other.id, "bye", "two"), (disabled.id, "BYE", "new"),
                              (original.id, "byes", "••••"), (nil, "", "")])
    let reordered = SnippetStore(defaults: defaults).allSnippets()
    expect(reordered.map(\.id) == displayOrder && reordered.map(\.sortOrder) == [0, 1, 2]
           && reordered.last?.body == original.body, "display order and template identity survive reopening")
    _ = saved.syncInlineRows([(original.id, "", "••••")])
    expect(saved.allSnippets().map(\.id) == displayOrder, "partial draft cannot discard or reorder other rows")
    saved.remove(id: disabled.id)
    saved.remove(id: original.id)
    expect(SnippetStore(defaults: defaults).allSnippets().map(\.id) == [other.id], "explicit delete removes only the requested row")
}

do {
    let store = SnippetStore(defaults: defaults)
    let original = store.allSnippets()[0]
    let editor = SnippetsEditor(frame: .zero, store: store)
    let doc = editor.subviews.compactMap { $0 as? NSScrollView }.first!.documentView!
    let rows = doc.subviews.compactMap { $0 as? NSStackView }.first!
    let top = rows.arrangedSubviews[0] as! NSStackView
    let trigger = top.arrangedSubviews.compactMap { $0 as? NSTextField }.first!
    for draft in ["", "a", "abc"] {
        trigger.stringValue = draft
        editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: trigger))
        expect(store.snippet(id: original.id)?.trigger == original.trigger, "partial trigger is not published while typing")
    }
    editor.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: trigger))
    expect(SnippetStore(defaults: defaults).snippet(id: original.id)?.trigger == "abc", "end editing commits the rename")
    let trash = top.arrangedSubviews.compactMap { $0 as? NSButton }.first { $0.identifier?.rawValue == "trash" }!
    _ = editor.perform(NSSelectorFromString("deleteRowAction:"), with: trash)
    expect(SnippetStore(defaults: defaults).allSnippets().isEmpty, "editor trash deletes the saved row")
}

for allowed in [true, false] {
    let pasteboard = NSPasteboard.general
    pasteboard.value = "first"
    pasteboard.reads = 0
    let snippet = SnippetV2(trigger: "sig", kind: .template, body: "{{name}}: {{clipboard}}",
                            fields: [SnippetField(key: "name", required: true)], allowClipboard: allowed)
    var confirmed: [String] = []
    let form = SnippetFormController(snippet: snippet, onConfirm: { confirmed.append($0) }, onCancel: {})
    let field = NSTextField()
    field.identifier = NSUserInterfaceItemIdentifier("name")
    field.stringValue = "Max"
    form.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    pasteboard.value = "second"
    _ = form.perform(NSSelectorFromString("insertClicked"))
    _ = form.perform(NSSelectorFromString("insertClicked"))
    expect(confirmed == [allowed ? "Max: first" : "Max: "], "form sends the preview once, including when clipboard access is denied")
    expect(pasteboard.reads == (allowed ? 1 : 0), "confirmation never reads the clipboard again")
}
if failures > 0 { exit(1) }
print("PASS private snippet drafts, conflicts, explicit deletion and form preview confirmation")
