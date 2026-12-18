import Foundation

let now = Date(timeIntervalSince1970: 1_800_000_000)
func heard(_ word: String, after context: [String], at date: Date = now, id: UUID = UUID()) -> PersonalPredictionObservation {
    PersonalPredictionObservation(id: id, word: word, context: context, at: date)!
}

var first = PersonalPredictionHistory()
first.record(heard("макет", after: ["завтра", "пришлю"]))
precondition(first.nextWord(after: ["завтра", "пришлю"], at: now) == nil)
first.record(heard("макет", after: ["завтра", "пришлю"]))
precondition(first.nextWord(after: ["завтра", "пришлю"], at: now) == "макет")
precondition(first.nextWord(after: ["пришлю"], at: now) == nil)

// The one-word row is a rollup of unrelated pairs. It cannot settle a
// missing, weak, or conflicting two-word context.
var requests = PersonalPredictionHistory()
for _ in 0..<9 { requests.record(heard("вы", after: ["могли", "бы"])) }
precondition(requests.nextWord(after: ["могли", "бы"], at: now) == "вы")
precondition(requests.nextWord(after: ["хотел", "бы"], at: now) == nil, "cross-context rollup")
requests.record(heard("узнать", after: ["хотел", "бы"]))
precondition(requests.nextWord(after: ["хотел", "бы"], at: now) == nil)
requests.record(heard("узнать", after: ["хотел", "бы"]))
precondition(requests.nextWord(after: ["хотел", "бы"], at: now) == "узнать")
for _ in 0..<2 { requests.record(heard("уточнить", after: ["хотел", "бы"])) }
precondition(requests.nextWord(after: ["хотел", "бы"], at: now) == nil)
let restoredRequests = try JSONDecoder().decode(PersonalPredictionHistory.self, from: JSONEncoder().encode(requests))
precondition(restoredRequests.nextWord(after: ["хотел", "бы"], at: now) == nil)
precondition(restoredRequests.nextWord(after: ["бы"], at: now) == "вы")
precondition(preservesContextAfterMerge())

func preservesContextAfterMerge() -> Bool {
    var one = PersonalPredictionHistory()
    for _ in 0..<3 { one.record(heard("макет", after: ["утром", "пришлю"])) }
    let merged = PersonalPredictionHistory.combined([one, first])
    return merged.nextWord(after: ["вечером", "пришлю"], at: now) == nil
        && merged.nextWord(after: ["пришлю"], at: now) == "макет"
        && merged.completion(for: "мак", after: ["вечером", "пришлю"], at: now) == "ет"
}

var second = PersonalPredictionHistory()
for _ in 0..<3 {
    second.record(heard("смету", after: ["сегодня", "пришлю"]))
    second.record(heard("макет", after: ["завтра", "пришлю"]))
}
precondition(second.nextWord(after: ["сегодня", "пришлю"], at: now) == "смету")
precondition(second.nextWord(after: ["завтра", "пришлю"], at: now) == "макет")
precondition(second.nextWord(after: ["пришлю"], at: now) == nil)
precondition(second.completion(for: "мак", after: [], at: now) == "ет")
for _ in 0..<3 { second.record(heard("макетирование", after: [])) }
precondition(second.completion(for: "мак", after: [], at: now) == nil)
precondition(second.completion(for: "мак", after: ["завтра", "пришлю"], at: now) == "ет")
precondition(second.completion(for: "макет", after: [], at: now) == nil)
precondition(first.nextWord(after: ["завтра", "пришлю"], at: now.addingTimeInterval(90 * 86_400)) == nil)

let checked = PersonalPredictionObservation.manual("пришлю", in: "Завтра пришлю ",
                                                   startsAtFieldStart: true, confirmedContext: ["завтра"], at: now)!
let chain = PersonalPredictionTail(editor: 1, end: "Завтра пришлю ".utf16.count, observation: checked)
let words = chain.context(editor: 1, start: "Завтра пришлю ".utf16.count)
precondition(words == ["завтра", "пришлю"] && chain.context(editor: 2, start: chain.end).isEmpty)
precondition(chain.context(editor: 1, start: chain.end + 1).isEmpty)
let boundary = PersonalPredictionObservation.manual("макет", in: "Завтра пришлю макет\u{00A0}",
                                                    startsAtFieldStart: true, confirmedContext: words, at: now)
precondition(boundary?.word == "макет" && boundary?.context == ["завтра", "пришлю"] && boundary?.language == .russian)
precondition(PersonalPredictionObservation.manual("макет", in: "секрет пришлю макет ",
             startsAtFieldStart: true, confirmedContext: words)?.context == ["пришлю"])
precondition(PersonalPredictionObservation.manual("макет", in: "Завтра пришлю макет ",
             startsAtFieldStart: true)?.context == [])
let preposition = PersonalPredictionObservation.manual("в", in: "завтра в ", startsAtFieldStart: true,
                                                       confirmedContext: ["завтра"])
precondition(preposition?.context == ["завтра"], "a typed preposition can provide context")
var shortWords = PersonalPredictionHistory()
let shortEncoder = JSONEncoder()
shortEncoder.outputFormatting = .sortedKeys
let emptyHistory = try shortEncoder.encode(shortWords)
shortWords.record(preposition!)
let noStandaloneWord = try shortEncoder.encode(shortWords)
precondition(noStandaloneWord == emptyHistory, "a preposition is not a standalone suggestion")
precondition(PersonalPredictionObservation.manual("макет", in: "пришлю макет дизай",
                                                   startsAtFieldStart: true, followedBy: "дизай", at: now)?.word == "макет")
precondition(PersonalPredictionObservation.manual("макет", in: "пришлю макетдизай",
                                                   startsAtFieldStart: true, followedBy: "дизай", at: now) == nil)
precondition(PersonalPredictionObservation.manual("кет", in: "пришлю макет ", startsAtFieldStart: true, at: now) == nil)
precondition(PersonalPredictionObservation.manual("макет", in: "макет ", startsAtFieldStart: false, at: now) == nil)
precondition(PersonalPredictionObservation.manual("макет", in: "пришлю `let макет ", startsAtFieldStart: true, at: now) == nil)
precondition(PersonalPredictionObservation.context(before: "завтра\nпришлю ", startsAtFieldStart: true) == ["пришлю"])
precondition(PersonalPredictionObservation.context(before: "автра пришлю ", startsAtFieldStart: false) == ["пришлю"])

var pending = PendingPredictionLearning<Int>()
let accepted = heard("макет", after: ["пришлю"])
let following = heard("завтра", after: ["пришлю", "макет"])
precondition(pending.accepted(accepted, at: 10, follows: { $0 == 9 }) == nil)
precondition(pending.accepted(accepted, at: 10, follows: { $0 == 10 }) == nil)
precondition(pending.accepted(following, at: 17, follows: { $0 == 10 })?.id == accepted.id)
precondition(pending.advance(following.id, verified: true)?.id == following.id)
precondition(pending.advance(following.id, verified: true) == nil)
let other = heard("смету", after: ["пришлю"])
_ = pending.accepted(other, at: 20, follows: { _ in true })
pending.cancel()
precondition(pending.advance(other.id, verified: true) == nil)
let wrongField = heard("смету", after: ["пришлю"])
_ = pending.accepted(wrongField, at: 21, follows: { _ in true })
precondition(pending.advance(wrongField.id, verified: false) == nil)
precondition(pending.advance(wrongField.id, verified: true) == nil)

let location = FileManager.default.temporaryDirectory.appendingPathComponent("keyboop-personal-tests-\(UUID())")
defer { try? FileManager.default.removeItem(at: location) }
try FileManager.default.createDirectory(at: location, withIntermediateDirectories: true)
let url = location.appendingPathComponent("history.json")

let queue = DispatchQueue(label: "test.personal-prediction")
let store = PersonalPredictionStore(url: url, queue: queue, saveDelay: .milliseconds(25))
for invalid in ["broken JSON", #"{"version":2,"words":{},"contexts":{},"futureMetadata":"keep"}"#, ""] {
    let original = Data(invalid.utf8)
    try original.write(to: url)
    store.setEnabled(true)
    queue.sync {}
    precondition(store.session == nil && store.snapshot() == nil && store.versionedLocalSnapshot() == nil)
    store.record(heard("макет", after: []), session: 0)
    let preserved = try Data(contentsOf: url)
    precondition(preserved == original)
    store.setEnabled(false)
}
store.reset()
queue.sync {}
store.setEnabled(true)
queue.sync {}
precondition(store.snapshot()?.nextWord(after: ["завтра", "пришлю"], at: now) == nil)
let revision = store.session!
let duplicate = heard("макет", after: ["завтра", "пришлю"])
let emptyVersion = store.versionedLocalSnapshot()!.version
store.record(duplicate, session: revision)
let observedVersion = store.versionedLocalSnapshot()!.version
precondition(observedVersion != emptyVersion)
store.record(duplicate, session: revision)
precondition(store.versionedLocalSnapshot()!.version == observedVersion)
precondition(store.snapshot()?.nextWord(after: ["завтра", "пришлю"], at: now) == nil)
store.record(heard("макет", after: ["завтра", "пришлю"]), session: revision)
let saved = DispatchSemaphore(value: 0)
queue.asyncAfter(deadline: .now() + .milliseconds(50)) { saved.signal() }
precondition(saved.wait(timeout: .now() + .seconds(2)) == .success)
let reloaded = PersonalPredictionStore(url: url, queue: queue)
reloaded.setEnabled(true)
queue.sync {}
precondition(reloaded.snapshot()?.nextWord(after: ["завтра", "пришлю"], at: now) == "макет")
store.record(heard("смету", after: ["сегодня", "пришлю"]), session: revision)
store.reset()
store.record(heard("макет", after: ["завтра", "пришлю"]), session: revision)
precondition(store.snapshot()?.nextWord(after: ["завтра", "пришлю"], at: now) == nil)
queue.asyncAfter(deadline: .now() + .milliseconds(50)) { saved.signal() }
precondition(saved.wait(timeout: .now() + .seconds(2)) == .success)
precondition(!FileManager.default.fileExists(atPath: url.path))
let nextRevision = store.session!
store.record(heard("макет", after: ["завтра", "пришлю"]), session: nextRevision)
store.setEnabled(false)
precondition(store.snapshot() == nil && store.session == nil)
queue.asyncAfter(deadline: .now() + .milliseconds(50)) { saved.signal() }
precondition(saved.wait(timeout: .now() + .seconds(2)) == .success)
precondition(!FileManager.default.fileExists(atPath: url.path))
print("Personal prediction: context, decay, verified input, deduplication, restart, off and reset checks passed")

// Continuous typing must checkpoint before the typist pauses. Normal exit must flush the
// final edit even when its timer is still pending.
let busyURL = location.appendingPathComponent("busy.json")
let busy = PersonalPredictionStore(url: busyURL, queue: queue, saveDelay: .milliseconds(150))
busy.setEnabled(true)
queue.sync {}
let busySession = busy.session!
let deadline = DispatchTime.now() + .seconds(3)
repeat {
    busy.record(heard("макет", after: ["завтра", "пришлю"]), session: busySession)
    Thread.sleep(forTimeInterval: 0.025)
} while !FileManager.default.fileExists(atPath: busyURL.path) && DispatchTime.now() < deadline
precondition(FileManager.default.fileExists(atPath: busyURL.path))
for _ in 0..<3 { busy.record(heard("смету", after: ["сегодня", "пришлю"]), session: busySession) }
busy.flush()
busy.flush()
let atExit = PersonalPredictionStore(url: busyURL, queue: queue)
atExit.setEnabled(true)
queue.sync {}
precondition(atExit.snapshot()?.nextWord(after: ["сегодня", "пришлю"], at: now) == "смету")
print("PASS uninterrupted typing checkpoint and immediate clean-exit reload")

// A peer import computes its snapshot on a worker. An edit, reset or withdrawal
// between preparation and commit must invalidate the candidate.
let merger = DispatchQueue(label: "fixture.merge", qos: .utility)
func prepare() -> PersonalPredictionStore.PeerUpdate {
    let reply = DispatchSemaphore(value: 0)
    let result = MergeResult()
    merger.async {
        result.update = atExit.preparePeerHistory(second)
        reply.signal()
    }
    precondition(reply.wait(timeout: .now() + 3) == .success)
    return result.update!
}
final class MergeResult { var update: PersonalPredictionStore.PeerUpdate? }
let stale = prepare()
for _ in 0..<3 { atExit.record(heard("сегодня", after: ["приходи"]), session: atExit.session!) }
precondition(!atExit.installPeerHistory(stale))
let fresh = prepare()
precondition(atExit.installPeerHistory(fresh))
precondition(atExit.snapshot()?.nextWord(after: ["приходи"], at: now) == "сегодня")
precondition(atExit.snapshot()?.nextWord(after: ["завтра", "пришлю"], at: now) == "макет")
let withdrawn = prepare()
atExit.clearPeerHistory()
precondition(!atExit.installPeerHistory(withdrawn))
let beforeReset = prepare()
atExit.reset()
queue.sync {}
precondition(!atExit.installPeerHistory(beforeReset))
precondition(atExit.snapshot()?.nextWord(after: ["приходи"], at: now) == nil)
let disabled = prepare()
atExit.setEnabled(false)
precondition(!atExit.installPeerHistory(disabled) && atExit.snapshot() == nil)
print("PASS peer merge rejects intervening edits, opt-out, reset and disable")
