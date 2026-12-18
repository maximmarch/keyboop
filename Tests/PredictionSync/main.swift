import Foundation

func wait(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(15)
    while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    precondition(condition(), "Timed out waiting for sync")
}

final class ObservedDefaults: UserDefaults {
    var whileReadingPersonal: (() -> Void)?
    private var personalChecks = 0
    override func bool(forKey key: String) -> Bool {
        let value = super.bool(forKey: key)
        if key == "personalPredictionEnabled", !Thread.isMainThread, let whileReadingPersonal {
            personalChecks += 1
            // First check starts the exchange. The next guards a file read after the cache probe.
            if personalChecks == 2 {
                self.whileReadingPersonal = nil
                whileReadingPersonal()
            }
        }
        return value
    }
    // Schedule a real editor write immediately after the worker takes its main-thread snapshot.
    var afterGlossaryRead: (() -> Void)?
    override func string(forKey key: String) -> String? {
        let value = super.string(forKey: key)
        if key == "predictionGlossary", let afterGlossaryRead {
            self.afterGlossaryRead = nil
            DispatchQueue.main.async(execute: afterGlossaryRead)
        }
        return value
    }
}

struct Mac {
    let id = UUID()
    let domain: String
    let prefs: ObservedDefaults
    let history: PersonalPredictionStore
    let sync: PredictionSync

    init(_ root: URL) {
        domain = "keyboop.sync.test." + id.uuidString
        prefs = ObservedDefaults(suiteName: domain)!
        history = PersonalPredictionStore(url: root.appendingPathComponent(id.uuidString + "/local.json"))
        sync = PredictionSync(defaults: prefs, history: history, writer: id)
    }

    func done() { wait { sync.status == "sync.done" } }
    func run() { sync.syncNow(); done() }
    var terms: Set<String> { Set((prefs.string(forKey: "predictionGlossary") ?? "").split(separator: "\n").map(String.init)) }
    func glossary(_ value: String) { prefs.set(value, forKey: "predictionGlossary") }
}

let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let a = Mac(root), b = Mac(root)
defer {
    for mac in [a, b] { mac.sync.setEnabled(false); mac.prefs.removePersistentDomain(forName: mac.domain) }
}
let fm = FileManager.default
let aFolder = root.appendingPathComponent("A"), bFolder = root.appendingPathComponent("B")
for path in [aFolder,bFolder] { try fm.createDirectory(at: path, withIntermediateDirectories: false) }
let aFiles = aFolder.appendingPathComponent("Keyboop Sync"), bFiles = bFolder.appendingPathComponent("Keyboop Sync")
func deliver(from source: URL, to dest: URL, mac: Mac) throws {
    // Only the origin's own files are transferred, just like two offline mirrors reconnecting.
    for suffix in [".preferences.json", ".personal.json"] {
        let name = mac.id.uuidString + suffix
        let from = source.appendingPathComponent(name), to = dest.appendingPathComponent(name)
        if fm.fileExists(atPath: from.path) { try Data(contentsOf: from).write(to: to, options: .atomic) }
        else if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
    }
}

a.glossary("Общее\nАльфа")
a.prefs.set(true, forKey: "nextWordEnabled")
a.prefs.set("secret", forKey: "privateServerKey")
try a.sync.choose(aFolder); a.done()
b.glossary("Бета")
try b.sync.choose(bFolder); b.done()
try deliver(from: aFiles, to: bFiles, mac: a)
try deliver(from: bFiles, to: aFiles, mac: b)
a.run(); b.run()
precondition(a.terms == ["Общее","Альфа","Бета"] && b.terms == a.terms)
precondition(b.prefs.bool(forKey: "nextWordEnabled") && b.prefs.object(forKey: "privateServerKey") == nil)
let stale = try Data(contentsOf: bFiles.appendingPathComponent(b.id.uuidString + ".preferences.json"))
a.glossary("Альфа\nБета\nНезависимо")
b.glossary("Общее\nАльфа\nБета\nПараллельно")
b.prefs.set(true, forKey: "predictionSystemSpellingEnabled")
a.run(); b.run()
try deliver(from: bFiles, to: aFiles, mac: b); try deliver(from: aFiles, to: bFiles, mac: a)
a.run(); b.run()
precondition(a.terms == ["Альфа","Бета","Независимо","Параллельно"] && a.terms == b.terms)
precondition(a.prefs.bool(forKey: "predictionSystemSpellingEnabled"))
try stale.write(to: aFiles.appendingPathComponent(b.id.uuidString + ".preferences.json"), options: .atomic)
a.run()
precondition(!a.terms.contains("Общее"))
let edited = PredictionSyncLedger.editedGlossary(original: "One\nTwo", edited: "Two\nThree", current: "One\nTwo\nFour")
precondition(Set(edited.split(separator: "\n")) == ["Two","Three","Four"])
let cases = PredictionSyncLedger.terms("US\nus\nCafe\u{301}\nCafé")
precondition(cases.count == 3)
let nested = try PredictionSyncFolder(root: aFiles, writer: a.id)
precondition(nested.directory.standardizedFileURL.path == aFiles.standardizedFileURL.path)
// Repeated and reversed delivery of concurrent operations converges.
let seed = PredictionSyncLedger.reconcile(previous: nil, peers: [], glossary: [:], preferences: [:], writer: a.id)
let first = PredictionSyncLedger.reconcile(previous: seed, peers: [], glossary: PredictionSyncLedger.terms("One"),
                                           preferences: ["nextWordEnabled": true], writer: a.id)
let second = PredictionSyncLedger.reconcile(previous: seed, peers: [], glossary: PredictionSyncLedger.terms("Two"),
                                            preferences: ["predictionInfillEnabled": true], writer: b.id)
var ab = first, ba = second
ab.merge(second); ba.merge(first); ba.merge(second)
precondition(ab == ba && ab.activeWords.count == 2)
let adopted = PredictionSyncLedger.reconcile(previous: nil, peers: [ab], glossary: [:], preferences: [:], writer: UUID())
precondition(adopted == ab)
let all = try fm.contentsOfDirectory(atPath: aFiles.path)
precondition(!all.contains { $0.contains("personal") })
let published = try String(contentsOf: aFiles.appendingPathComponent(a.id.uuidString + ".preferences.json"), encoding: .utf8)
precondition(!published.contains("secret") && !published.lowercased().contains("общее"))
print("PASS independent edits, deletions, stale delivery, preference isolation and edits while the glossary is open")

a.prefs.set(true, forKey: "personalPredictionEnabled"); b.prefs.set(true, forKey: "personalPredictionEnabled")
a.history.setEnabled(true); b.history.setEnabled(true)
wait { a.history.session != nil && b.history.session != nil }
for _ in 0..<4 {
    a.history.record(PersonalPredictionObservation(word: "Кассиопея", context: ["проект"])!, session: a.history.session!)
}
a.sync.setSharesPersonal(true); a.done()
try deliver(from: aFiles, to: bFiles, mac: a); b.run()
precondition(b.history.snapshot()?.nextWord(after: ["проект"]) == nil)
b.sync.setSharesPersonal(true); b.done()
precondition(b.history.snapshot()?.nextWord(after: ["проект"]) == "Кассиопея")
precondition(b.history.localSnapshot()?.nextWord(after: ["проект"]) == nil)
let bPersonal = bFiles.appendingPathComponent(b.id.uuidString + ".personal.json")
let exported = try String(contentsOf: bPersonal, encoding: .utf8)
precondition(!exported.contains("Кассиопея"))
// Only the final word was typed. Text already present in this field could be a
// pasted message, a snippet or a dictation with the trailing-space option.
let typed = PersonalPredictionObservation.manual("готов", in: "Проект Кассиопея готов ", startsAtFieldStart: true)!
b.history.record(typed, session: b.history.session!)
b.prefs.whileReadingPersonal = {
    b.history.record(PersonalPredictionObservation(word: "макет", context: ["готов"])!, session: b.history.session!)
}
b.run()
let afterDictation = try String(contentsOf: bPersonal, encoding: .utf8).lowercased()
precondition(b.prefs.whileReadingPersonal == nil && afterDictation.contains("макет"),
             "an edit made while reading peer files must reach this publication")
precondition(afterDictation.contains("готов") && !afterDictation.contains("кассиопея") &&
             !afterDictation.contains("проект"), "field-sourced dictation leaked to the shared history")
print("PASS sharing a typed word excludes unrelated AX field content")
b.sync.setSharesPersonal(false); b.done()
precondition(b.history.snapshot()?.nextWord(after: ["проект"]) == nil && !fm.fileExists(atPath: bPersonal.path))
a.sync.setSharesPersonal(false); a.done()
try deliver(from: aFiles, to: bFiles, mac: a)
b.sync.setSharesPersonal(true); b.done()
precondition(b.history.snapshot()?.nextWord(after: ["проект"]) == nil)
print("PASS personal examples require opt-in on both Macs, imports stay separate and withdrawal propagates")

let file = aFiles.appendingPathComponent(b.id.uuidString + ".preferences.json")
try Data("broken".utf8).write(to: file, options: .atomic)
let before = a.terms
a.sync.syncNow(); wait { a.sync.status == "sync.retry" }
precondition(a.terms == before)
try deliver(from: bFiles, to: aFiles, mac: b); a.run()
a.sync.setEnabled(false)
a.glossary("Пауза")
a.sync.syncNow()
precondition(a.sync.status == "sync.off")
a.sync.setEnabled(true); a.done()
precondition(a.terms == ["Пауза"])
let resumed = PredictionSync(defaults: a.prefs, history: a.history, writer: a.id)
resumed.start(); wait { resumed.status == "sync.done" }
precondition(a.terms == ["Пауза"])
resumed.setEnabled(false)
print("PASS corrupted input, safe retry, offline edits, pause and restart")

// A peer's malformed preferences must never block deletion of this writer's personal file.
a.sync.setEnabled(true); a.done()
a.sync.setSharesPersonal(true); a.done()
let aPersonal = aFiles.appendingPathComponent(a.id.uuidString + ".personal.json")
precondition(fm.fileExists(atPath: aPersonal.path))
try Data("broken".utf8).write(to: file, options: .atomic)
a.sync.setSharesPersonal(false)
wait { a.sync.status == "sync.retry" }
precondition(!fm.fileExists(atPath: aPersonal.path))
try deliver(from: bFiles, to: aFiles, mac: b); a.run()
a.sync.setSharesPersonal(true); a.done()
a.sync.setEnabled(false)
precondition(fm.fileExists(atPath: aPersonal.path))
a.sync.setSharesPersonal(false); wait { a.sync.status == "sync.off" }
precondition(!fm.fileExists(atPath: aPersonal.path))
print("PASS withdrawal before reading peer settings and explicit withdrawal while paused")

// A provider conflict at the personal filename must preserve the directory and still allow
// publication of ordinary preferences in the same folder.
a.sync.setEnabled(true); a.done()
a.sync.setSharesPersonal(true); a.done()
let backup = aFiles.appendingPathComponent("original.personal.backup")
try fm.moveItem(at: aPersonal, to: backup)
try fm.createDirectory(at: aPersonal, withIntermediateDirectories: false)
let unrelated = aPersonal.appendingPathComponent("provider-conflict")
try Data([1]).write(to: unrelated)
a.glossary("Конфликт")
a.sync.setSharesPersonal(false); wait { a.sync.status == "sync.withdrawalPending" }
let currentPreferences = try JSONDecoder().decode(PredictionSyncLedger.self, from:
    Data(contentsOf: aFiles.appendingPathComponent(a.id.uuidString + ".preferences.json")))
precondition(Set(currentPreferences.activeWords.values) == ["Конфликт"] && fm.fileExists(atPath: unrelated.path))
try fm.removeItem(at: aPersonal)
try fm.moveItem(at: backup, to: aPersonal)
a.run()
precondition(!fm.fileExists(atPath: aPersonal.path))
print("PASS personal file conflict preserves other data and allows preferences to sync")

// Switching folders with an unavailable old provider still publishes preferences in the new
// folder. The outstanding withdrawal persists, including across restart while paused.
a.sync.setEnabled(true); a.done()
a.sync.setSharesPersonal(true); a.done()
let disconnected = aFolder.appendingPathComponent("temporarily unavailable")
try fm.moveItem(at: aFiles, to: disconnected)
try Data().write(to: aFiles)
try a.sync.choose(bFolder)
wait { a.sync.status == "sync.withdrawalPending" }
precondition(!a.sync.sharesPersonal && fm.fileExists(atPath: bFiles.appendingPathComponent(a.id.uuidString + ".preferences.json").path))
precondition(fm.fileExists(atPath: disconnected.appendingPathComponent(aPersonal.lastPathComponent).path))
a.sync.setEnabled(false); wait { a.sync.status == "sync.withdrawalPending" }
try fm.removeItem(at: aFiles)
try fm.moveItem(at: disconnected, to: aFiles)
let retry = PredictionSync(defaults: a.prefs, history: a.history, writer: a.id)
retry.start(); wait { retry.status == "sync.off" }
precondition(!fm.fileExists(atPath: aPersonal.path))
print("PASS folder replacement, unavailable provider, durable withdrawal after restart")

let large = Mac(root)
let largeRoot = root.appendingPathComponent("large")
try fm.createDirectory(at: largeRoot, withIntermediateDirectories: false)
defer { large.sync.setEnabled(false); large.prefs.removePersistentDomain(forName: large.domain) }
let glossary = (0..<10_000).map { "Термин" + String($0) }.joined(separator: "\n")
large.glossary(glossary)
large.prefs.afterGlossaryRead = { large.glossary(glossary + "\nСохранено") }
try large.sync.choose(largeRoot); large.done()
let largeFolder = try PredictionSyncFolder(root: largeRoot, writer: large.id)
let largeFile = largeFolder.own(".preferences.json")
let largeData = try Data(contentsOf: largeFile)
let loaded = try JSONDecoder().decode(PredictionSyncLedger.self, from: largeData)
precondition(loaded.activeWords.count == 10_001 && large.terms.contains("Сохранено"))
let modification = try fm.attributesOfItem(atPath: largeFile.path)[.modificationDate] as? Date
large.run()
let unchanged = try fm.attributesOfItem(atPath: largeFile.path)[.modificationDate] as? Date
precondition(modification != nil && unchanged == modification)
// Loss of our own file invalidates the successful-publication cache.
try fm.removeItem(at: largeFile); large.run()
let restored = try JSONDecoder().decode(PredictionSyncLedger.self, from: Data(contentsOf: largeFile))
precondition(restored == loaded)
print("PASS concurrent edit during 10,000-term sync, unchanged publication, and missing file retry")

// Fail the atomic publication after the new local checkpoint has already been saved.
let fresh = Mac(root)
let freshRoot = root.appendingPathComponent("failure")
try fm.createDirectory(at: freshRoot, withIntermediateDirectories: false)
let freshFolder = try PredictionSyncFolder(root: freshRoot, writer: fresh.id)
let freshOwn = freshFolder.own(".preferences.json")
let remote = freshFolder.directory.appendingPathComponent(b.id.uuidString + ".preferences.json")
try JSONEncoder().encode(ab).write(to: remote)
let observer = NotificationCenter.default.addObserver(forName: PredictionSync.importedSettings, object: nil, queue: nil) { event in
    guard event.object as? PredictionSync === fresh.sync else { return }
    try! fm.createDirectory(at: freshOwn, withIntermediateDirectories: false)
}
try fresh.sync.choose(freshRoot); wait { fresh.sync.status == "sync.retry" }
NotificationCenter.default.removeObserver(observer)
precondition(fresh.terms == ["One", "Two"])
try fm.removeItem(at: freshOwn)
fresh.run()
let recovered = try JSONDecoder().decode(PredictionSyncLedger.self, from: Data(contentsOf: freshOwn))
precondition(recovered == ab)
fresh.sync.setEnabled(false); fresh.prefs.removePersistentDomain(forName: fresh.domain)
print("PASS publication retried after a failed write with a committed checkpoint")

// Old dev/release copies shared local evidence but published it under separate ByHost IDs.
// Reusing either build must preserve the canonical source and retire its duplicate.
let domains = ["release", "dev"].map { "keyboop.writer.test." + $0 + UUID().uuidString }
let releaseID = UUID(), devID = UUID()
func setHostID(_ id: UUID?, domain: String) {
    CFPreferencesSetValue("predictionSyncWriter" as CFString, id?.uuidString as CFString?,
                          domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
}
defer {
    for domain in domains {
        setHostID(nil, domain: domain)
        CFPreferencesSetValue("predictionSyncPriorWriters" as CFString, nil, domain as CFString,
                              kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
        CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost)
    }
}
setHostID(releaseID, domain: domains[0])
setHostID(devID, domain: domains[1])
let pilotDomains = PredictionSync.syncDomains(bundleID: "ru.keyboop.app.stage46")
precondition(pilotDomains.release == "ru.keyboop.app.stage46" && pilotDomains.dev == pilotDomains.release)
precondition(pilotDomains.sharing == pilotDomains.release)
for bundle in ["ru.keyboop.app", "ru.keyboop.app.dev"] {
    let existing = PredictionSync.syncDomains(bundleID: bundle)
    precondition(existing.release == "ru.keyboop.app" && existing.dev == "ru.keyboop.app.dev")
    precondition(existing.sharing == "ru.keyboop.prediction-sync.local")
}
let migrated = PredictionSync.hostWriters(releaseDomain: domains[0], devDomain: domains[1])
precondition(migrated.current == releaseID && migrated.prior == [devID])
setHostID(nil, domain: domains[1])
let restarted = PredictionSync.hostWriters(releaseDomain: domains[0], devDomain: domains[1])
precondition(restarted.current == releaseID && restarted.prior == [devID])
let migratedRoot = root.appendingPathComponent("variants")
try fm.createDirectory(at: migratedRoot, withIntermediateDirectories: false)
let owner = Mac(root)
defer { owner.prefs.removePersistentDomain(forName: owner.domain) }
owner.prefs.set(true, forKey: "personalPredictionEnabled")
owner.history.setEnabled(true)
wait { owner.history.session != nil }
let once = PersonalPredictionObservation(word: "Кассиопея", context: ["это", "проект"])!
owner.history.record(once, session: owner.history.session!)
let ownFolder = try PredictionSyncFolder(root: migratedRoot, writer: releaseID)
let legacyFolder = try PredictionSyncFolder(root: migratedRoot, writer: devID)
let stalePersonal = try JSONEncoder().encode(owner.history.localSnapshot()!)
let oldPublication = legacyFolder.own(".personal.json")
let newPublication = ownFolder.own(".personal.json")
let independent = Mac(root)
defer { independent.prefs.removePersistentDomain(forName: independent.domain) }
let independentFile = try PredictionSyncFolder(root: migratedRoot, writer: independent.id).own(".personal.json")
try JSONEncoder().encode(PersonalPredictionHistory()).write(to: independentFile)
let version = PredictionSync(defaults: owner.prefs, history: owner.history, writer: migrated.current,
                             priorWriters: migrated.prior)
try version.choose(migratedRoot)
wait { version.status == "sync.done" }
try stalePersonal.write(to: oldPublication)
version.setSharesPersonal(true)
wait { version.status == "sync.done" }
precondition(owner.history.snapshot()?.nextWord(after: ["это", "проект"]) == nil)
precondition(fm.fileExists(atPath: newPublication.path) && !fm.fileExists(atPath: oldPublication.path))
try stalePersonal.write(to: oldPublication)
version.syncNow()
wait { version.status == "sync.done" }
precondition(!fm.fileExists(atPath: oldPublication.path))
version.setEnabled(false)
try stalePersonal.write(to: oldPublication)
version.setSharesPersonal(false)
wait { version.status == "sync.off" }
precondition(!fm.fileExists(atPath: oldPublication.path) && !fm.fileExists(atPath: newPublication.path))
precondition(fm.fileExists(atPath: independentFile.path))
print("PASS dev/release writer migration, late duplicate, single evidence and withdrawal while paused")

// An upgraded build with an old opt-in must respect a subsequent withdrawal made in its sibling.
let otherConfig = Mac(root)
defer { otherConfig.prefs.removePersistentDomain(forName: otherConfig.domain) }
for key in ["predictionSyncFolder", "predictionSyncFolderPath"] {
    otherConfig.prefs.set(owner.prefs.object(forKey: key), forKey: key)
}
for key in ["predictionSyncEnabled", "personalPredictionEnabled", "predictionSyncPersonal"] {
    otherConfig.prefs.set(true, forKey: key)
}
let switched = PredictionSync(defaults: otherConfig.prefs, history: owner.history, writer: restarted.current,
                              priorWriters: restarted.prior, sharingDefaults: owner.prefs)
switched.start()
wait { switched.status == "sync.done" }
precondition(!switched.sharesPersonal && !fm.fileExists(atPath: newPublication.path))
switched.setEnabled(false)
print("PASS withdrawal remains effective when relaunching the other app variant")

// Simulate a provider replacing a checked directory at the last approval callback.
let swapRoot = root.appendingPathComponent("swap")
try fm.createDirectory(at: swapRoot, withIntermediateDirectories: false)
let original = try PredictionSyncFolder(root: swapRoot, writer: UUID())
let publication = original.own(".test")
let previous = root.appendingPathComponent("old-directory")
var swapped = false
do {
    try original.write(Data("protected".utf8), to: publication) {
        if !swapped {
            try! fm.moveItem(at: original.directory, to: previous)
            try! fm.createDirectory(at: original.directory, withIntermediateDirectories: false)
            swapped = true
        }
        return true
    }
} catch { /* Expected. The same path no longer identifies the selected directory. */ }
guard swapped, !fm.fileExists(atPath: publication.path) else {
    fputs("FAIL A replacement folder received data without consent\n", stderr)
    exit(1)
}
let outside = root.appendingPathComponent("local-only")
try Data("private".utf8).write(to: outside)
try fm.linkItem(at: outside, to: publication)
let replacement = try PredictionSyncFolder(root: swapRoot, writer: UUID())
precondition((try? replacement.read(publication, limit: 100)) == nil)
print("PASS last-moment folder substitution and hard-linked input rejected")

// Bound legacy peer enumeration too. A folder may contain many valid small
// files, each harmless in isolation but unbounded when merged together.
let crowded = Mac(root)
defer { crowded.sync.setEnabled(false); crowded.prefs.removePersistentDomain(forName: crowded.domain) }
let crowdedRoot = root.appendingPathComponent("crowded")
try fm.createDirectory(at: crowdedRoot, withIntermediateDirectories: false)
let crowdedFolder = try PredictionSyncFolder(root: crowdedRoot, writer: crowded.id)
let small = try JSONEncoder().encode(PredictionSyncLedger())
for _ in 0..<33 {
    try small.write(to: crowdedFolder.directory.appendingPathComponent(UUID().uuidString + ".preferences.json"))
}
try crowded.sync.choose(crowdedRoot)
wait { crowded.sync.status != "sync.working" }
guard crowded.sync.status == "sync.retry" else { fputs("FAIL Unbounded legacy peer files\n", stderr); exit(1) }
print("PASS bounded legacy peer files")
