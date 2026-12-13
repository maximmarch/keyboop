import Foundation

typealias Usage = PredictionUsage
precondition(Usage.Language(suggestion: "25 ноября") == .ru)
precondition(Usage.Language(suggestion: "… Report") == .en)
precondition(Usage.Language(suggestion: "123") == nil)
precondition(Usage.Language.infer(from: "25.11", after: "Meeting. Встреча ") == .ru)
precondition(Usage.Language.infer(from: "25.11", after: "Встреча. Meeting ") == .en)
precondition(Usage.savedKeys(for: "ение ") == 4)
precondition(Usage.savedKeys(for: "e\u{301} ") == 1)
precondition(Usage.savedKeys(for: "") == 0)
precondition(UUID(uuidString: Usage.Build.current.id) != nil)
var counts = Usage.Counts()
precondition(counts.meanMS == nil && counts.acceptancePercent == nil)
for sample: Double? in [100, nil, 50, -1, .nan] { counts.record(.shown(latencyMS: sample)) }
counts.record(.accepted(saved: 5))
counts.record(.accepted(saved: 4))
counts.record(.undone(saved: 4))
precondition(counts.shown == 5 && counts.accepted == 2 && counts.undone == 1)
precondition(counts.saved == 5 && counts.acceptancePercent == 40 && counts.meanMS == 75 && counts.timed == 2)

// The same opportunity can incur a request, several cycles, acceptance and an undo.
var manual = Usage.Counts()
precondition(manual.netPerHundred == nil && manual.p95MS == nil && manual.undoPercent == nil)
manual.record(.requested)
manual.record(.shown(latencyMS: 120))
manual.record(.cycled)
manual.record(.accepted(saved: 5))
precondition(manual.netSaved == 3 && manual.netPerHundred == 300 && manual.undoPercent == 0)
manual.record(.undone(saved: 5))
precondition(manual.netSaved == -2 && manual.netPerHundred == -200 && manual.undoPercent == 100)
manual.record(.requested)
precondition(manual.netSaved == -3 && manual.shown == 1, "an empty request still costs a key")
let legacy = try JSONDecoder().decode(Usage.Counts.self,
    from: Data(#"{"shown":3,"accepted":2,"undone":1,"saved":7,"timed":3,"totalMS":333}"#.utf8))
precondition(legacy.netSaved == 7 && legacy.p95MS == nil && legacy.meanMS == 111)
func cohort(shows: Int = 500, saved: Int = 100, undos: Int = 2, ms: Double = 100) -> Usage.Counts {
    var result = Usage.Counts()
    for i in 0..<shows { result.record(.shown(latencyMS: i < 475 ? ms : 680)) }
    for _ in 0..<200 { result.record(.accepted(saved: 0)) }
    result.record(.accepted(saved: saved))
    for _ in 0..<undos { result.record(.undone(saved: 0)) }
    return result
}
let base = cohort()
precondition(base.p95MS == 100 && counts.p95MS == 100)
precondition(cohort(shows: 499).meetsPilotGoal(comparedTo: base) == nil)
precondition(base.meetsPilotGoal(comparedTo: legacy) == nil)
precondition(cohort(saved: 115, undos: 4, ms: 110).meetsPilotGoal(comparedTo: base) == true)
precondition(cohort(saved: 114).meetsPilotGoal(comparedTo: base) == false)
precondition(cohort(saved: 120, undos: 5).meetsPilotGoal(comparedTo: base) == false)
precondition(cohort(saved: 120, ms: 111).meetsPilotGoal(comparedTo: base) == false)
let roundtrip = try JSONDecoder().decode(Usage.Counts.self, from: JSONEncoder().encode(manual))
precondition(roundtrip == manual && roundtrip.p95MS == 120)

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: directory) }
let a = Usage.Build(id: "build-a", version: "0.6.1")
let b = Usage.Build(id: "build-b", version: "0.6.1")
let first = PredictionUsageStore(directory: directory, build: a)
let second = PredictionUsageStore(directory: directory, build: a)
let previous = PredictionUsageStore(directory: directory, build: b)
let report = directory.appendingPathComponent(PredictionUsageStore.filename)
let empty = try PredictionUsageStore.read(report)
precondition(empty.isEmpty)
for _ in 0..<20 {
    first.record(.shown(latencyMS: 60), language: .ru)
    second.record(.shown(latencyMS: nil), language: .ru)
}
first.record(.accepted(saved: 5), language: .ru)
first.record(.undone(saved: 5), language: .ru)
previous.record(.shown(latencyMS: 30), language: .en)
previous.record(.accepted(saved: 3), language: .en)
var finished = 0
for store in [first, second, previous] {
    store.load { result in
        guard case .success = result else { fatalError("Could not reload metrics") }
        finished += 1
    }
}
let deadline = Date().addingTimeInterval(10)
while finished != 3 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
precondition(finished == 3)
let rows = try PredictionUsageStore.read(report)
precondition(rows.count == 2)
let current = rows.first { $0.id == a.id }!
let baseline = rows.first { $0.id == b.id }!
precondition(current.ru.shown == 40 && current.ru.accepted == 1 && current.ru.undone == 1)
precondition(current.ru.timed == 20 && current.ru.meanMS == 60 && current.ru.saved == 0 && current.en == Usage.Counts())
precondition(baseline.en.accepted == 1 && baseline.en.saved == 3 && baseline.ru == Usage.Counts())
let json = try JSONSerialization.jsonObject(with: Data(contentsOf: report)) as! [[String: Any]]
precondition(json.allSatisfy { Set($0.keys) == ["id", "version", "ru", "en"] })
for row in json {
    for lang in ["ru", "en"] {
        var numeric = row[lang] as! [String: Any]
        if let bins = numeric.removeValue(forKey: "latencyBins") {
            guard let histogram = bins as? [String: Int] else { fatalError("Only numeric histogram bins") }
            precondition(histogram.keys.allSatisfy { Int($0) != nil } && histogram.values.reduce(0, +) == numeric["timed"] as? Int)
        }
        precondition(Set(numeric.keys) == ["shown","accepted","undone","saved","timed","totalMS"])
        precondition(numeric.values.allSatisfy { $0 is NSNumber })
    }
}
precondition(current.ru.p95MS == 60 && baseline.en.p95MS == 30)
// A user can measure two modes on one binary. Keep the first run and route
// undos to their own insertion even if a new run starts in the meantime.
func measure(_ store: PredictionUsageStore) -> Bool {
    var result: Bool?
    store.beginMeasurement { result = $0 }
    let limit = DispatchTime.now() + .seconds(5)
    while result == nil && DispatchTime.now() < limit { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01)) }
    return result!
}
first.record(.accepted(saved: 8), language: .ru)
precondition(measure(first))
precondition(!measure(second), "do not archive an empty measurement")
first.record(.undone(saved: 8), language: .ru)
second.record(.requested, language: .en)
second.record(.shown(latencyMS: 88), language: .en)
second.record(.cycled, language: .en)
precondition(measure(second))
precondition(!measure(first))
let restarted = PredictionUsageStore(directory: directory, build: a)
let multi = try PredictionUsageStore.read(report)
precondition(multi.count == 4 && restarted.active(in: multi).number == 3)
precondition(previous.active(in: multi).en == baseline.en)
precondition(multi.first { $0.id == a.id }?.ru.undone == 2)
precondition(multi.first { $0.id == a.id }?.ru.saved == 0)
let middle = multi.first { $0.number == 2 }!
precondition(middle.ru == Usage.Counts() && middle.en.shown == 1 && middle.en.netSaved == -2)
precondition(middle.en.p95MS == 88 && restarted.active(in: multi).en == Usage.Counts())
var bad = json
var invalid = bad[0]["ru"] as! [String: Any]
invalid["requests"] = Int.min
bad[0]["ru"] = invalid
let malformed = try JSONSerialization.data(withJSONObject: bad)
try malformed.write(to: report)
precondition(!measure(previous), "invalid counters must not be used for a comparison")
let rejected = try Data(contentsOf: report)
precondition(rejected == malformed)
print("PASS measurements on one build, undo across a boundary, reopen and invalid counters")
let corrupt = Data("broken".utf8)
try corrupt.write(to: report)
first.record(.shown(latencyMS: 1), language: .en)
var refused = false
first.load { if case .failure = $0 { refused = true } }
let until = Date().addingTimeInterval(3)
while !refused && Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
let preserved = try Data(contentsOf: report)
precondition(refused && preserved == corrupt)
print("PASS: language, savings, latency, undo, persistence, concurrent writers and build comparison")
