import Foundation

// Exercise the UserDefaults boundary without reading or changing any real preferences.
final class MemoryDefaults: Foundation.UserDefaults {
    var values: [String: Any] = ["otherSetting": 42]
    var rejectWrites = false
    var onAccess: (() -> Void)?
    override func object(forKey key: String) -> Any? { onAccess?(); return values[key] }
    override func set(_ value: Any?, forKey key: String) {
        onAccess?()
        if !rejectWrites { values[key] = value }
    }
    override func set(_ value: Bool, forKey key: String) { set(value as Any, forKey: key) }
    override func removeObject(forKey key: String) { set(nil, forKey: key) }
}

var checks = 0
func check(_ result: Bool, _ name: String) {
    guard result else { print("FAIL", name); exit(1) }
    checks += 1
}
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
func date(_ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0, year: Int = 2026) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))!
}
let key = "weeklyActivity"
let settings = MemoryDefaults()
let store = WeeklyActivity(defaults: settings, calendar: calendar)
let march = date(3, 31, 10)
let empty = store.snapshot(at: march)
check(empty.enabled && !empty.unavailable, "default is active")
check(empty.days.map(\.date) == (25...31).map { date(3, $0) }, "spring DST, chronological days")
check(empty.days.allSatisfy { $0.savedKeys == 0 && $0.corrections == 0 && $0.words == 0 && $0.reverted == 0 },
      "starts empty")
check(settings.values.count == 1, "no migration or write on first read")

let accepted = date(3, 30, 23, 59, 59)
let undone = date(3, 31)
store.record(.corrections(2), at: accepted)
store.record(.words(4), at: accepted)
store.record(.saved(3), at: accepted.addingTimeInterval(-5))
store.record(.saved(5), at: accepted)
store.record(.undoSavings(5, acceptedAt: accepted), at: undone)
store.record(.undoSavings(5, acceptedAt: accepted), at: undone)
store.record(.reverted(1), at: undone)
store.record(.corrections(1), at: march)
store.record(.saved(7), at: march)
let midnight = store.snapshot(at: march)
check(midnight.days[5].savedKeys == 3 && midnight.days[6].savedKeys == 7, "undo once on the local acceptance date")
check(midnight.days[5].corrections == 2 && midnight.days[6].corrections == 1, "corrections stay separate")
check(midnight.days[5].words == 4 && midnight.days[6].words == 0, "dictation counted once")
check(midnight.days[5].reverted == 0 && midnight.days[6].reverted == 1, "correction reverts only")
let reloaded = WeeklyActivity(defaults: settings, calendar: calendar)
check(reloaded.snapshot(at: march).days[5].words == 4, "reopening preserves daily counts")
let path = settings.values[key] as! Data
let root = try JSONSerialization.jsonObject(with: path) as! [String: Any]
let encoded = root["days"] as! [[String: Int]]
check(Set(root.keys) == ["version", "days"] && encoded.count == 2 &&
      encoded.allSatisfy { Set($0.keys) == ["date", "savedKeys", "corrections", "words", "reverted"] },
      "only dated counters, no per-event data")

for event in [WeeklyActivity.Event.words(0), .corrections(-1), .saved(-2), .reverted(Int.max), .words(Int.max),
              .undoSavings(-7, acceptedAt: march), .undoSavings(18, acceptedAt: march)] {
    store.record(event, at: march)
}
let safe = store.snapshot(at: march).days[6]
check(safe.savedKeys == 7 && safe.corrections == 1 && safe.words == 0 && safe.reverted == 1, "invalid events ignored")
store.setEnabled(false)
store.record(.words(9), at: march)
check(!store.snapshot(at: march).enabled && !reloaded.snapshot(at: march).enabled, "disabled setting persists")
store.setEnabled(true)
let later = march.addingTimeInterval(1)
store.record(.saved(9), at: later)
store.record(.undoSavings(7, acceptedAt: march), at: later)
let resumed = store.snapshot(at: later).days[6]
check(resumed.savedKeys == 16 && resumed.words == 0, "pause breaks undo continuity without erasing counts")
store.clear()
store.record(.saved(2), at: later.addingTimeInterval(1))
store.record(.undoSavings(9, acceptedAt: later), at: later.addingTimeInterval(1))
check(store.snapshot(at: march).days[6].savedKeys == 2, "clear invalidates a prior undo")

store.clear()
for i in 18...26 { store.record(.words(i), at: date(10, i, 16)) }
store.record(.words(1), at: date(10, 24, 10))
store.record(.words(17), at: date(10, 17, 13))
let autumn = store.snapshot(at: date(10, 26, 19))
check(autumn.days.map(\.date) == (20...26).map { date(10, $0) }, "fall DST")
check(autumn.days.map(\.words) == [20, 21, 22, 23, 25, 25, 26], "late event and bounded retention")
let week = try JSONSerialization.jsonObject(with: settings.values[key] as! Data) as! [String: Any]
check((week["days"] as! [Any]).count == 7, "no eighth day on disk")
store.setEnabled(false)
let nextWeek = store.snapshot(at: date(11, 2))
check(nextWeek.days.allSatisfy { $0.words == 0 } && settings.values[key] == nil, "age out while paused")
store.clear()
check(!store.snapshot(at: march).enabled && settings.values["otherSetting"] as? Int == 42, "isolated clear")

let badDay = #"{"date":20260231,"corrections":1,"savedKeys":0,"words":0,"reverted":0}"#
let day = badDay.replacingOccurrences(of: "20260231", with: "20260331")
for invalid in [
    #"{"version":1,"version":2,"days":[]}"#, #"{"version":1,"days":[],"days":[{}]}"#,
    "not JSON", #"{"version":2,"days":[]}"#, #"{"version":1,"days":[{}]}"#,
    #"{"version":1,"days":[],"futureField":1}"#,
    #"{"version":1,"days":[\#(day)]}"#.replacingOccurrences(of: #""words":0"#, with: #""words":0,"future":0"#),
    #"{"version":1,"days":[\#(badDay)]}"#, #"{"version":1,"days":[\#(day),\#(day)]}"#,
    #"{"version":1,"days":[\#(day.replacingOccurrences(of: "20260331", with: "20260301")),\#(day)]}"#,
    #"{"version":1,"days":[\#(day)]}"#.replacingOccurrences(of: #""words":0"#, with: #""words":-1"#),
    #"{"version":1,"days":[\#(day)]}"#.replacingOccurrences(of: #""words":0"#, with: #""words":9223372036854775807"#)
] {
    let data = Data(invalid.utf8)
    settings.values[key] = data
    store.setEnabled(true)
    store.record(.words(9), at: march)
    let blocked = store.snapshot(at: march)
    check(blocked.unavailable && blocked.days.count == 7 && settings.values[key] as? Data == data, "invalid archive untouched")
    store.setEnabled(false)
    store.clear()
    let reset = store.snapshot(at: march)
    check(!reset.unavailable && !reset.enabled && settings.values[key] == nil, "explicit clear after invalid data")
}
settings.values[key] = "old format"
check(store.snapshot(at: march).unavailable, "wrong preference type")
store.clear()
store.setEnabled(true)
store.record(.words(3), at: march)
check(store.snapshot(at: march).days.last?.words == 3, "usable after reset")
settings.rejectWrites = true
store.record(.words(3), at: march)
check(store.snapshot(at: march).unavailable, "write failure is not a success")
settings.rejectWrites = false
check(reloaded.snapshot(at: march).days[6].words == 3, "previously confirmed data survives")
store.clear()
check(!store.snapshot(at: march).unavailable, "clear recovers from failed write")

let future = MemoryDefaults()
let ahead = WeeklyActivity(defaults: future, calendar: calendar)
ahead.record(.words(4), at: date(4, 18))
ahead.record(.words(8), at: march)
check(ahead.snapshot(at: march).unavailable, "show a clock error instead of silently discarding all new events")
check(ahead.snapshot(at: date(4, 18)).days[6].words == 4, "clock rollback does not erase newer counters")

// A disabled store must expire old days without an open window or an event.
ahead.setEnabled(false)
ahead.expireOldDays(at: date(5, 18))
// Drain the serial queue with a read of the original date, which cannot purge it by itself.
check(!ahead.snapshot(at: date(4, 18)).enabled && future.values[key] == nil, "idle retention while tracking is off")
let previousYear = date(12, 31, 23, year: 2025)
store.record(.corrections(4), at: previousYear)
check(store.snapshot(at: date(1, 1)).days[5].corrections == 4, "year boundary")
for i in 25...31 {
    store.record(.reverted(Int.max / 7), at: date(3, i))
    store.record(.reverted(1), at: date(3, i))
}
check(store.snapshot(at: march).days.reduce(0) { $0 + $1.reverted } == (Int.max / 7) * 7, "safe weekly totals")
DispatchQueue.concurrentPerform(iterations: 200) { _ in store.record(.words(1), at: march) }
check(store.snapshot(at: march).days.last?.words == 200, "concurrent callers do not lose events")

// Block the preference service and show that neither the first event nor a burst waits for it.
let slow = MemoryDefaults()
let background = WeeklyActivity(defaults: slow, calendar: calendar)
let release = DispatchSemaphore(value: 0)
var timedOut = false
slow.onAccess = {
    slow.onAccess = nil
    timedOut = release.wait(timeout: .now() + 2) == .timedOut
}
var received = false
let observer = NotificationCenter.default.addObserver(forName: WeeklyActivity.changed, object: background, queue: nil) { _ in
    precondition(Thread.isMainThread)
    received = true
}
let start = ProcessInfo.processInfo.systemUptime
for _ in 0..<200 { background.record(.corrections(1), at: march) }
let elapsed = ProcessInfo.processInfo.systemUptime - start
release.signal()
check(background.snapshot(at: march).days.last?.corrections == 200 && !timedOut, "event tap never waits for preferences")
let deadline = Date(timeIntervalSinceNow: 2)
while !received && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
NotificationCenter.default.removeObserver(observer)
check(received, "main-thread notification")
print("PASS WeeklyActivity \(checks) checks, 200 events queued in \(String(format: "%.2f", elapsed * 1_000)) ms")
