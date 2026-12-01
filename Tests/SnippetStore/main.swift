import Foundation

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
