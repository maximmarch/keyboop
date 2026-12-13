import AppKit

func kbLog(_ message: String) {}

func check(_ condition: Bool, _ reason: String, line: Int = #line) {
    if !condition { fputs("FAIL \(line) \(reason)\n", stderr); exit(1) }
}

for unsafe in ["Authorization: Basic YWxhZGRpbjpvcGVuc2VzYW1l", "localhost:9999/api/v1", "127.0.0.1:8080/v1",
               "/home/synthetic/account.key", "server.example:5000/v1", "[::1]:4443/v1", "Basic YWxhZGRpbjpwYXNz",
               "192.168.1.8:443", "Authorization: Token EXAMPLE", "api.example.test/v1/inference"] {
    check(!LibraryValue.Snippet(.init(trigger: "ab", body: unsafe)).safe, "Unfiltered credential or endpoint \(unsafe)")
}
check(LibraryValue.Snippet(.init(trigger: "ab", body: "Meeting at 12:30 at the office")).safe,
      "A clock time is not a service address")

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let fm = FileManager.default

final class LibraryTestDefaults: UserDefaults {
    var afterRead: ((String) -> Void)?
    override func object(forKey key: String) -> Any? {
        let result = super.object(forKey: key)
        if Thread.isMainThread { afterRead?(key) }
        return result
    }
}

final class Mac {
    let id = UUID()
    let domain = "keyboop.library.sync.test." + UUID().uuidString
    lazy var defaults = LibraryTestDefaults(suiteName: domain)!
    lazy var dictionaryFile = root.appendingPathComponent(id.uuidString + "/dictionary.json")
    lazy var dictionary = PersonalDictionary(file: dictionaryFile)
    lazy var snippets = SnippetStore(defaults: defaults)
    lazy var profiles = VoiceContextProfileStore(defaults: defaults)
    lazy var history = PersonalPredictionStore(url: root.appendingPathComponent(id.uuidString + "/history.json"))
    lazy var sync = makeSync()
    lazy var mirror = root.appendingPathComponent(id.uuidString + "-mirror")
    var files: URL { mirror.appendingPathComponent("Keyboop Sync") }
    func own(_ category: LibraryCategory) -> URL { file(of: self, category) }
    func file(of mac: Mac, _ category: LibraryCategory) -> URL {
        files.appendingPathComponent(mac.id.uuidString + "." + category.rawValue + ".v1.json")
    }

    func makeSync() -> PredictionSync {
        let stores = LibrarySyncStores(dictionary: dictionary, snippets: snippets, profiles: profiles)
        return PredictionSync(defaults: defaults, history: history, writer: id, libraries: stores)
    }

    func start() throws {
        try fm.createDirectory(at: mirror, withIntermediateDirectories: true)
        try sync.choose(mirror)
        wait()
    }

    func wait(_ status: String = "sync.done", line: Int = #line) {
        let deadline = Date().addingTimeInterval(8)
        while sync.status != status && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        check(sync.status == status, "Expected \(status), got \(sync.status)", line: line)
    }

    func run(_ status: String = "sync.done", line: Int = #line) { sync.syncNow(); wait(status, line: line) }
    func share(_ categories: [LibraryCategory] = LibraryCategory.allCases) {
        for category in categories { sync.setShares(category, true) }
        wait()
    }
    func receive(_ mac: Mac) throws {
        for kind in LibraryCategory.allCases {
            let from = mac.own(kind), to = file(of: mac, kind)
            if fm.fileExists(atPath: from.path) { try Data(contentsOf: from).write(to: to, options: .atomic) }
            else if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
        }
    }
    func close() {
        sync.setEnabled(false)
        defaults.removePersistentDomain(forName: domain)
    }
}

let a = Mac(), b = Mac()
defer { a.close(); b.close() }
var term = PersonalTerm(heard: "тайм прогресс", spelling: "TimeProgress", bundleID: "com.example.editor", project: "Sun")
try a.dictionary.upsert(term)
try a.dictionary.selectProject(term.project)
var snippet = SnippetV2(trigger: "brb", body: "Back soon")
let form = SnippetV2(trigger: "dear", kind: .template, body: "Hello {{person}} {{date}}",
                     fields: [.init(key: "person", label: "Name", defaultValue: "Example")])
try a.snippets.upsert(snippet)
try a.snippets.upsert(form)
try a.snippets.upsert(.init(trigger: "pri", body: "REDACT-private", isPrivate: true))
try a.snippets.upsert(.init(trigger: "clip", kind: .template, body: "REDACT-clip {{clipboard}}"))
try a.snippets.upsert(.init(trigger: "flag", body: "REDACT-flag", allowClipboard: true))
let app = "com.example.writer"
a.profiles.upsertRule(.init(id: app, appName: "REDACT-name", category: .chat, noCapitalOverride: true,
                            customPrompt: "REDACT-prompt"))
a.defaults.set(true, forKey: "voiceNoCapital")
a.defaults.set(false, forKey: "menuBarShowLanguage")
a.defaults.set(true, forKey: "voiceAutoEnter")
a.defaults.set(true, forKey: "voicePostProcessEnabled")
for key in ["voicePostProcessAPIKey", "voiceMicUID", "voicePostProcessBaseURL", "predictionStyle", "weeklyActivity",
            "voiceHistory", "voiceModel", "snippetsByDigit"] { a.defaults.set("REDACT-" + key, forKey: key) }

try a.start()
try b.start()
check(LibraryCategory.allCases.allSatisfy { !a.sync.shares($0) && !fm.fileExists(atPath: a.own($0).path) },
      "Old folder consent cannot publish another category")
a.share()
try b.receive(a)
b.run()
check(b.dictionary.entries.isEmpty && b.snippets.allSnippets().isEmpty, "Local opt-in required")
b.share([.dictionary])
check(b.dictionary.entries == [term] && b.dictionary.activeProject.isEmpty, "Term and scope should travel, active project should stay local")
check(b.snippets.allSnippets().isEmpty && b.profiles.customRulesCount() == 0, "Independent approvals")
b.share([.snippets, .profiles, .settings])
check(b.snippets.allSnippets().count == 2 && b.snippets.snippet(id: form.id)?.fields == form.fields, "Plain and safe templates only")
check(b.snippets.allSnippets().allSatisfy { !$0.enabled } && b.snippets.expansion(forTyped: "brb") == nil, "Remote text must not activate")
func rule(_ mac: Mac) -> VoiceContextRule? { mac.profiles.allEffectiveRules().first { $0.id == app } }
check(rule(b)?.category == .chat && rule(b)?.noCapitalOverride == true && rule(b)?.customPrompt == "", "Safe profile")
check(b.defaults.bool(forKey: "voiceNoCapital") && b.defaults.object(forKey: "menuBarShowLanguage") as? Bool == false, "Transfer settings")
check(!b.defaults.bool(forKey: "voiceAutoEnter") && !b.defaults.bool(forKey: "voicePostProcessEnabled"), "Do not grant access")
for file in try fm.contentsOfDirectory(at: a.files, includingPropertiesForKeys: nil) {
    let data = try String(contentsOf: file, encoding: .utf8)
    check(!["REDACT", "voiceAutoEnter", "voicePostProcess", "allowClipboard", "customPrompt", "weeklyActivity"].contains(where: data.contains),
          "Private data in \(file.lastPathComponent)")
}
print("✓ independent approvals, allowlist, safe templates, disabled incoming snippets, no leaked prompt, statistics or secret settings")

try b.snippets.setEnabled(id: snippet.id, enabled: true)
snippet.body = "Changed text"
try a.snippets.upsert(snippet)
var newProfile = rule(b)!
newProfile.category = .emailDocs
b.profiles.upsertRule(newProfile)
let other = PersonalTerm(spelling: "LocalApp")
try b.dictionary.upsert(other)
a.defaults.set(true, forKey: "voiceNoEmDash")
b.defaults.set(false, forKey: "voiceRemoveFillers")
a.run()
b.run()
try a.receive(b)
try b.receive(a)
a.run()
b.run()
check(b.snippets.snippet(id: snippet.id)?.body == snippet.body && b.snippets.expansion(forTyped: "brb") == nil, "Require review after remote edit")
check(rule(a)?.category == .emailDocs && rule(a)?.customPrompt == "REDACT-prompt" && rule(a)?.appName == "REDACT-name", "Preserve local prompt")
check(a.dictionary.entries.contains(other) && b.defaults.bool(forKey: "voiceNoEmDash") &&
      a.defaults.object(forKey: "voiceRemoveFillers") as? Bool == false, "Merge independent edits")
let stale = try Data(contentsOf: a.own(.dictionary))
try a.dictionary.remove(term.id)
a.run()
try b.receive(a)
b.run()
check(b.dictionary.entries == [other], "Peer delete")
try stale.write(to: b.file(of: a, .dictionary))
b.run()
check(b.dictionary.entries == [other], "Stale peer may not resurrect deleted terms")
print("✓ bidirectional edits, local prompt preserved, stale delivery after removal")

var left = other, right = other
left.spelling = "Left"
right.spelling = "Right"
try a.dictionary.upsert(left)
try b.dictionary.upsert(right)
a.run()
b.run()
try a.receive(b)
try b.receive(a)
a.run()
b.run()
check(a.dictionary.entries == [left] && b.dictionary.entries == [right], "Concurrent edit must preserve both local versions")
check(a.sync.libraryConflicts.contains(.dictionary) && b.sync.libraryConflicts.contains(.dictionary), "Conflict is visible")
left.spelling = "Resolved"
try a.dictionary.upsert(left)
a.run()
try b.receive(a)
b.run()
check(b.dictionary.entries == [left] && b.sync.libraryConflicts.isEmpty, "Editing after conflict resolves it")
print("✓ concurrent edits preserved, conflict reported, explicit resolution")

snippet.isPrivate = true
snippet.body = "REDACT-new"
try a.snippets.upsert(snippet)
a.run()
let sanitized = try String(contentsOf: a.own(.snippets), encoding: .utf8)
check(!sanitized.contains("REDACT") && !sanitized.contains("Changed text"), "Making private removes the last public copy")
try b.receive(a)
b.run()
check(b.snippets.snippet(id: snippet.id) == nil && a.snippets.snippet(id: snippet.id)?.isPrivate == true, "Tombstone does not delete local private item")
print("✓ making a public snippet private withdraws content")

// AppKit surface with the actual labels, stack and coordinator, no application defaults.
func checkControls(_ mac: Mac, language: String) throws {
    _ = NSApplication.shared
    AppSettings.shared.language = language
    let view = PredictionSyncView(sync: mac.sync)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 496, height: 850),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: language == "ru" ? .aqua : .darkAqua)
    let host = window.contentView!
    view.translatesAutoresizingMaskIntoConstraints = false
    host.addSubview(view)
    NSLayoutConstraint.activate([view.leftAnchor.constraint(equalTo: host.leftAnchor),
                                 view.rightAnchor.constraint(equalTo: host.rightAnchor),
                                 view.topAnchor.constraint(equalTo: host.topAnchor)])
    host.layoutSubtreeIfNeeded()
    for category in LibraryCategory.allCases {
        let control = view.arrangedSubviews.first { $0.identifier?.rawValue == "sync." + category.rawValue } as? NSButton
        check(control != nil, "Missing sync checkbox \(category.rawValue)")
        guard let box = control else { return }
        check(box.accessibilityLabel()?.isEmpty == false && box.title == box.accessibilityLabel(), "Accessible localized checkbox")
        check(box.title.contains(where: { $0 >= "А" && $0 <= "я" }) == (language == "ru"), "Checkbox localization")
        check(box.frame.maxX <= view.bounds.maxX + 1 && box.frame.height >= 12, "Checkbox clipped")
        check(box.state == .on && box.isEnabled, "Mirrors current approval")
        box.performClick(nil)
        mac.wait()
        check(!mac.sync.shares(category) && !fm.fileExists(atPath: mac.own(category).path), "Withdrawal from checkbox")
        box.performClick(nil)
        mac.wait()
        check(mac.sync.shares(category), "Re-enable from checkbox")
    }
    host.layoutSubtreeIfNeeded()
    for text in view.arrangedSubviews.compactMap({ $0 as? NSTextField }) {
        let size = text.cell!.cellSize(forBounds: NSRect(x: 0, y: 0, width: text.bounds.width, height: 2_000))
        check(size.height <= text.bounds.height + 1, "Clipped text \(text.stringValue) \(size.height) vs \(text.bounds.height)")
    }
    let label = view.arrangedSubviews.first { $0.identifier?.rawValue == "sync.status" } as? NSTextField
    check(label?.stringValue.contains(L10n.t("sync.done")) == true && label?.accessibilityLabel()?.isEmpty == false, "Accessible status")
    check(view.frame.height < 850 && view.frame.height > 175, "Self-sizing content")
    if let path = ProcessInfo.processInfo.environment["KEYBOOP_SYNC_SHOTS"],
       let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            view.cacheDisplay(in: view.bounds, to: bitmap)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSColor.textBackgroundColor.setFill()
            view.bounds.fill(using: .destinationOver)
            NSGraphicsContext.restoreGraphicsState()
        }
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path + "-" + language + ".png"))
    }
}

try checkControls(a, language: "ru")
try checkControls(a, language: "en")
print("✓ localized AppKit controls and status, each category can withdraw and re-enable in place")

func verifyRejection(_ mac: Mac, source: Mac, category: LibraryCategory, from: String, to: String) throws {
    let path = mac.file(of: source, category)
    let original = try String(contentsOf: path, encoding: .utf8)
    let altered = original.replacingOccurrences(of: from, with: to)
    check(altered != original, "Test must change actual wire format")
    try Data(altered.utf8).write(to: path, options: .atomic)
    mac.run("sync.retry")
    try Data(original.utf8).write(to: path, options: .atomic)
}

try b.receive(a)
try verifyRejection(b, source: a, category: .snippets, from: "\"version\":1", to: "\"version\":2")
try verifyRejection(b, source: a, category: .snippets, from: "{{date}}", to: "{{clipboard}}")
try verifyRejection(b, source: a, category: .snippets, from: "\"body\":", to: "\"allowClipboard\":true,\"body\":")
try verifyRejection(b, source: a, category: .snippets, from: "\"sortOrder\":0", to: "\"sortOrder\":9223372036854775807")
try verifyRejection(b, source: a, category: .settings, from: "voiceNoCapital", to: "voicePostProcessEnabled")
try verifyRejection(b, source: a, category: .settings, from: a.id.uuidString, to: UUID().uuidString)
try verifyRejection(b, source: a, category: .dictionary, from: "\"version\":1", to: "\"version\":1,\"version\":1")
let incoming = b.file(of: a, .snippets)
try Data(repeating: 32, count: 4 * 1024 * 1024 + 1).write(to: incoming, options: .atomic)
b.run("sync.retry")
try fm.removeItem(at: incoming)
try fm.createSymbolicLink(at: incoming, withDestinationURL: a.own(.snippets))
b.run("sync.retry")
try fm.removeItem(at: incoming)
try b.receive(a)
b.run()
check(!b.defaults.bool(forKey: "voicePostProcessEnabled") && b.snippets.snippet(id: form.id)?.body == form.body,
      "Corrupt peers may not enable processing or replace the reviewed form")
print("✓ future format, clipboard, unexpected keys, overflow, unauthorized option, forged author, duplicate keys, oversized and symlink peers")

let existingRuleData = b.defaults.data(forKey: "voiceContextRulesData")!
let existingSnippets = b.defaults.data(forKey: "snippetsV2")!
let existingTerms = try Data(contentsOf: b.dictionaryFile)
let damaged = Data("damaged".utf8)
b.defaults.set(damaged, forKey: "voiceContextRulesData")
b.defaults.set(damaged, forKey: "snippetsV2")
try damaged.write(to: b.dictionaryFile, options: .atomic)
b.run("sync.retry")
check(try Data(contentsOf: b.dictionaryFile) == damaged, "Refuse stale dictionary")
check(b.defaults.data(forKey: "voiceContextRulesData") == damaged && b.defaults.data(forKey: "snippetsV2") == damaged,
      "Refuse malformed profile and snippet archives")
b.defaults.set(existingRuleData, forKey: "voiceContextRulesData")
b.defaults.set(existingSnippets, forKey: "snippetsV2")
try existingTerms.write(to: b.dictionaryFile, options: .atomic)
b.run()
print("✓ malformed or externally changed archives are neither empty snapshots nor writable targets")

// The user edits on the main queue between a captured profile and the checked batch.
var intervened = false
var update = rule(a)!
update.noFinalPeriodOverride = true
a.profiles.upsertRule(update)
a.run()
try b.receive(a)
b.defaults.afterRead = { key in
    guard key == "voiceContextRulesData" else { return }
    b.defaults.afterRead = nil
    DispatchQueue.main.async {
        intervened = true
        var profile = rule(b)!
        profile.category = .custom
        b.profiles.upsertRule(profile)
    }
}
b.run()
check(intervened && rule(b)?.category == .custom && b.sync.libraryConflicts.contains(.profiles),
      "Keep unseen local edit while a remote change is in flight")
b.profiles.removeCustomRule(bundleID: app)
b.run()
try a.receive(b)
a.run()
check(rule(a)?.customPrompt == "REDACT-prompt", "Remote profile removal cannot delete a local prompt")
print("✓ edit during merge and local prompt survive remote overwrite/deletion")

// Revocation is independent of malformed input, persists across launches, and
// never deletes the other writer's files or recursively removes provider conflicts.
let c = Mac()
defer { c.close() }
try c.dictionary.upsert(term)
try c.snippets.upsert(form)
try c.start()
c.share()
try c.receive(a)
try damaged.write(to: c.file(of: a, .snippets), options: .atomic)
var hidden = form
hidden.isPrivate = true
hidden.body = "REDACT-now-private"
try c.snippets.upsert(hidden)
c.run("sync.retry")
check(!fm.fileExists(atPath: c.own(.snippets).path), "A malformed peer cannot block making a snippet private")
c.sync.setShares(.snippets, false)
c.wait()
check(try Data(contentsOf: c.file(of: a, .snippets)) == damaged, "Do not modify another writer's file")
c.sync.setEnabled(false)
check(fm.fileExists(atPath: c.own(.dictionary).path), "Pause retains publication")
let offline = c.mirror.appendingPathComponent("offline")
try fm.moveItem(at: c.files, to: offline)
try damaged.write(to: c.files)
c.sync.setShares(.dictionary, false)
c.wait("sync.withdrawalPending")
check(c.sync.libraryWithdrawalPending, "Show pending cleanup")
try fm.removeItem(at: c.files)
try fm.moveItem(at: offline, to: c.files)
c.sync = c.makeSync()
c.sync.start()
c.wait("sync.off")
check(!c.sync.shares(.dictionary) && !fm.fileExists(atPath: c.own(.dictionary).path), "Durable withdrawal while paused")
c.sync.setEnabled(true)
c.wait()
c.share([.dictionary])
let conflict = c.own(.dictionary)
try fm.removeItem(at: conflict)
try fm.createDirectory(at: conflict, withIntermediateDirectories: false)
let untouched = conflict.appendingPathComponent("other-data")
try damaged.write(to: untouched)
c.sync.setShares(.dictionary, false)
c.wait("sync.withdrawalPending")
check(try Data(contentsOf: untouched) == damaged, "Never remove a provider conflict directory")
try fm.removeItem(at: conflict)
c.run()
print("✓ privacy withdrawal during peer failure, pause, offline retry across restart and provider conflict")

c.share([.dictionary])
let destination = root.appendingPathComponent("other-folder")
try fm.createDirectory(at: destination, withIntermediateDirectories: false)
let previousPublication = c.own(.dictionary)
try c.sync.choose(destination)
c.wait()
c.mirror = destination
check(LibraryCategory.allCases.allSatisfy { !c.sync.shares($0) && !fm.fileExists(atPath: c.own($0).path) },
      "No consent follows a folder change")
check(!fm.fileExists(atPath: previousPublication.path), "Withdraw from previous destination")
c.share([.dictionary])
let swapped = destination.appendingPathComponent("swapped")
try fm.moveItem(at: c.files, to: swapped)
try fm.createDirectory(at: c.files, withIntermediateDirectories: false)
c.sync.syncNow()
c.wait("sync.withdrawalPending")
check(c.sync.needsReselection && !c.sync.shares(.dictionary), "A directory at the same path is not the selected folder")
check(try fm.contentsOfDirectory(atPath: c.files.path).isEmpty, "No publication into a substituted directory")
try fm.removeItem(at: c.files)
try fm.moveItem(at: swapped, to: c.files)
try c.sync.choose(destination)
c.wait()
check(!c.sync.shares(.dictionary) && !fm.fileExists(atPath: c.own(.dictionary).path), "Explicit reselection still needs consent")
print("✓ new folder and substituted directory require new consent, including at the same path")

// Independently created terms with colliding spellings must not block unrelated work.
let d = Mac(), e = Mac()
defer { d.close(); e.close() }
let distinct = PersonalTerm(spelling: "Unaffected")
let first = PersonalTerm(heard: "инструмент", spelling: "Tool")
let second = PersonalTerm(heard: "тул", spelling: "tool")
try d.dictionary.upsert(first)
try d.dictionary.upsert(distinct)
try e.dictionary.upsert(second)
try d.start()
try e.start()
d.share()
e.share()
try e.receive(d)
e.run()
check(e.dictionary.entries.contains(second) && e.dictionary.entries.contains(distinct)
      && e.sync.libraryConflicts.contains(.dictionary), "Skip just a colliding spelling and expose the conflict")
print("✓ independent dictionary work survives a duplicate spelling")

let profileID = "example.untrusted-instructions"
d.profiles.upsertRule(.init(id: profileID, appName: "REDACT-unsafe-name", category: .chat))
for (i, body) in ["API_KEY=REDACT-01", "sk-REDACT012345678901234567890", "Bearer REDACT-02",
                  "/Users/REDACT/file.txt", "https://REDACT.invalid/v1/chat/completions"].enumerated() {
    try d.snippets.upsert(.init(trigger: "hidden\(i)", body: body))
}
try d.snippets.upsert(form)
d.run()
try e.receive(d)
e.run()
let profileDecision = e.profiles.resolve(bundleID: profileID, enabled: true, globalNoFinalPeriod: false,
    globalNoCapital: false, globalNoEmDash: false, globalPrompt: "Safe")
check(profileDecision.isProfileApplied && profileDecision.postProcessPromptOverride?.contains(profileID) == false,
      "Never interpolate a peer-chosen bundle ID into an AI prompt")
let text = try String(contentsOf: d.own(.snippets), encoding: .utf8)
check(!text.contains("REDACT") && text.contains("Hello"), "Do not send obvious credentials, local paths or service endpoints")
print("✓ prompt injection boundary, obvious credentials, local paths and service URLs")

d.sync.setEnabled(false)
let savedPublication = try Data(contentsOf: d.own(.snippets))
var pausedForm = form
pausedForm.body = "A new local draft {{person}}"
try d.snippets.upsert(pausedForm)
d.wait("sync.off")
check((try? Data(contentsOf: d.own(.snippets))) == savedPublication,
      "Ordinary editing during pause must leave the published snapshot unchanged")
pausedForm.isPrivate = true
try d.snippets.upsert(pausedForm)
d.wait("sync.off")
check(!fm.fileExists(atPath: d.own(.snippets).path), "Explicit privacy applies even when sync is paused")
d.sync.setEnabled(true)
d.wait()
d.profiles.removeCustomRule(bundleID: profileID)
d.run()
let tombstone = try String(contentsOf: d.own(.profiles), encoding: .utf8)
check(!tombstone.contains(profileID), "A removed app identifier should not stay in a shared tombstone")
try e.receive(d)
e.run()
check(!e.profiles.isCustomized(bundleID: profileID), "Profile deletion still reaches its peer")
print("✓ ordinary edits during pause, immediate privacy revocation and profile deletion without a visible app ID")

let original = SnippetV2(trigger: "initial", body: "Original")
try d.snippets.upsert(original)
d.run()
try e.receive(d)
e.run()
var fromD = original, fromE = e.snippets.snippet(id: original.id)!
fromD.body = "First"
fromE.body = "Second"
try d.snippets.upsert(fromD)
try e.snippets.upsert(fromE)
d.run()
e.run()
try d.receive(e)
d.run()
check(d.sync.libraryConflicts.contains(.snippets), "Diverging values produce a conflict")
fromE.body = fromD.body
try e.snippets.upsert(fromE)
e.run()
try d.receive(e)
d.run()
check(!d.sync.libraryConflicts.contains(.snippets), "Converging values clear an earlier conflict")
print("✓ independently matching values clear conflicts")

// An uncommitted trigger and an unnamed expansion exist only in the live editor.
// A peer import must not recreate the rows underneath that editor.
do {
    let editor = SnippetsEditor(frame: .zero, store: e.snippets)
    let doc = editor.subviews.compactMap { $0 as? NSScrollView }.first!.documentView!
    let rows = doc.subviews.compactMap { $0 as? NSStackView }.first!
    func fields(_ row: Int) -> [NSTextField] {
        (rows.arrangedSubviews[row] as! NSStackView).arrangedSubviews.compactMap { $0 as? NSTextField }
    }
    func draft(_ text: String, _ field: NSTextField) {
        field.stringValue = text
        editor.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
    }
    func end(_ field: NSTextField) {
        editor.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification, object: field))
    }
    let entry = fields(rows.arrangedSubviews.count - 1)
    draft("A local draft", entry[1])
    end(entry[1])
    let remote = SnippetV2(trigger: "other", body: "External addition")
    try d.snippets.upsert(remote)
    d.run()
    try e.receive(d)
    e.run()
    check(rows.arrangedSubviews.indices.contains { fields($0)[1].stringValue == "A local draft" }, "Uncommitted snippet body lost on import")
    draft("local", entry[0])
    end(entry[0])
    e.run()
    check(e.snippets.snippet(id: remote.id) != nil && e.snippets.expansion(forTyped: "local") == "A local draft",
          "Deferred import completes after committing the trigger")
    let idx = rows.arrangedSubviews.indices.first { fields($0)[0].stringValue == "local" }!
    let trigger = fields(idx)[0]
    draft("renamed", trigger)
    try d.snippets.upsert(.init(trigger: "more", body: "Another addition"))
    d.run()
    try e.receive(d)
    e.run()
    check(fields(idx)[0].stringValue == "renamed", "Pending rename lost on import")
    end(trigger)
    e.run()
    check(e.snippets.expansion(forTyped: "renamed") == "A local draft", "Rename commits against the current record")
}
print("✓ sync preserves live snippet drafts, renames and unrelated remote additions")
