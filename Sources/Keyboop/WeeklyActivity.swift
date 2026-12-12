import Foundation

/// Seven local calendar dates. Only the daily totals survive an application restart.
final class WeeklyActivity: NSObject {
    static let shared = WeeklyActivity()
    static let changed = Notification.Name("KeyboopWeeklyActivityChanged")

    enum Event {
        case corrections(Int), words(Int), saved(Int), undoSavings(Int, acceptedAt: Date), reverted(Int)
    }

    struct Day {
        let date: Date
        var corrections = 0
        var savedKeys = 0
        var words = 0
        var reverted = 0
    }

    struct Snapshot {
        let days: [Day]
        let enabled: Bool
        let unavailable: Bool
    }

    private struct Archive: Codable {
        let version: Int
        let days: [Totals]
    }

    private struct Totals: Codable {
        let date: Int    // Local YYYYMMDD, independent of the offset at midnight.
        var corrections = 0
        var savedKeys = 0
        var words = 0
        var reverted = 0

        // The view sums up to seven days. Leave headroom even for malformed input.
        static let limit = Int.max / 7
        var valid: Bool {
            [corrections, savedKeys, words, reverted].allSatisfy { (0...Self.limit).contains($0) }
        }

        mutating func add(_ count: Int, to metric: WritableKeyPath<Self, Int>) -> Bool {
            guard count > 0, count <= Self.limit - self[keyPath: metric] else { return false }
            self[keyPath: metric] += count
            return true
        }
    }

    private static let archiveKey = "weeklyActivity"
    private static let enabledKey = "weeklyActivityEnabled"
    private let queue = DispatchQueue(label: "ru.keyboop.weekly-activity", qos: .utility)
    private let calendar: Calendar
    private let storage: Foundation.UserDefaults?
    // Engine observes .standard synchronously on main. A writer on our queue
    // must never wait for that observer while main is reading a snapshot.
    private lazy var defaults: Foundation.UserDefaults? = {
        if let storage { return storage }
        let appID = Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName
        return Foundation.UserDefaults(suiteName: appID + ".weekly")
    }()
    private var writeFailed = false
    // WordCompletion can undo only its most recent acceptance. Never persist the timestamp.
    private var lastSaving: (at: Date, day: Int, count: Int)?
    private lazy var changes: DispatchSourceUserDataAdd = {
        let source = DispatchSource.makeUserDataAddSource(queue: .main)
        source.setEventHandler { [weak self] in
            guard let self else { return }
            NotificationCenter.default.post(name: Self.changed, object: self)
        }
        source.activate()
        return source
    }()

    private override init() {
        storage = nil
        calendar = .autoupdatingCurrent
    }

    init(defaults: Foundation.UserDefaults, calendar: Calendar) {
        storage = defaults
        self.calendar = calendar
    }

    // Do not open preferences, calculate a date or wait for a pending write on the event tap.
    func record(_ event: Event, at date: Date = Date()) {
        queue.async { self.apply(event, at: date) }
    }

    func setEnabled(_ enabled: Bool) {
        queue.async {
            self.lastSaving = nil
            self.defaults?.set(enabled, forKey: Self.enabledKey)
            self.writeFailed = self.defaults == nil || self.enabled != enabled
            self.changes.add(data: 1)
        }
    }

    func clear() {
        queue.async {
            self.lastSaving = nil
            self.store([])
            self.changes.add(data: 1)
        }
    }

    /// Run on launch and on day changes even when tracking is off and Settings is closed.
    func expireOldDays(at date: Date = Date()) {
        queue.async {
            let local = self.localCalendar
            guard let first = Self.oldestDay(endingAt: Self.key(date, in: local), in: local) else { return }
            _ = self.retainedDays(since: first, in: local)
            self.changes.add(data: 1)
        }
    }

    private func retainedDays(since oldest: Int, in calendar: Calendar) -> [Totals]? {
        guard var totals = load(in: calendar) else { return nil }
        if let past = totals.first, past.date < oldest {
            totals.removeAll { $0.date < oldest }
            store(totals)
        }
        return totals
    }

    func snapshot(at date: Date = Date()) -> Snapshot {
        queue.sync {
            let local = localCalendar
            let today = local.startOfDay(for: date)
            let dates = (-6...0).compactMap { local.date(byAdding: .day, value: $0, to: today) }
            var days = dates.map { Day(date: local.startOfDay(for: $0)) }
            guard let first = days.first,
                  let totals = retainedDays(since: Self.key(first.date, in: local), in: local) else {
                return Snapshot(days: days, enabled: enabled, unavailable: true)
            }
            // A clock jump beyond our entire window would reject every new
            // event. Preserve the archive but expose the recovery action.
            if let latest = totals.last, let start = Self.oldestDay(endingAt: latest.date, in: local),
               Self.key(today, in: local) < start {
                return Snapshot(days: days, enabled: enabled, unavailable: true)
            }
            for index in days.indices {
                let key = Self.key(days[index].date, in: local)
                guard let row = totals.first(where: { $0.date == key }) else { continue }
                days[index] = Day(date: days[index].date, corrections: row.corrections, savedKeys: row.savedKeys,
                                  words: row.words, reverted: row.reverted)
            }
            return Snapshot(days: days, enabled: enabled, unavailable: writeFailed)
        }
    }

    private var enabled: Bool {
        guard let defaults else { return false }
        guard let value = defaults.object(forKey: Self.enabledKey) else { return true }
        return value as? Bool ?? false
    }

    // The user's time zone defines a day. The stored year, month and day must not
    // change when a different calendar system is selected for display.
    private var localCalendar: Calendar {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        return local
    }

    private static func key(_ date: Date, in calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return (parts.year ?? 0) * 10_000 + (parts.month ?? 0) * 100 + (parts.day ?? 0)
    }

    private static func noon(_ key: Int, in calendar: Calendar) -> Date? {
        guard (10_101...99_991_231).contains(key) else { return nil }
        let parts = DateComponents(year: key / 10_000, month: key / 100 % 100, day: key % 100, hour: 12)
        guard parts.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: parts)
    }

    private static func oldestDay(endingAt latest: Int, in calendar: Calendar) -> Int? {
        guard let anchor = noon(latest, in: calendar),
              let start = calendar.date(byAdding: .day, value: -6, to: anchor) else { return nil }
        return key(start, in: calendar)
    }

    private func apply(_ event: Event, at date: Date) {
        guard date.timeIntervalSinceReferenceDate.isFinite, enabled, !writeFailed else { return }
        let local = localCalendar
        guard var totals = load(in: local) else { return }
        let today = Self.key(date, in: local)
        // Previous events can reach the worker out of order around midnight.
        let latest = max(today, totals.last?.date ?? today)
        guard let oldest = Self.oldestDay(endingAt: latest, in: local), today >= oldest else { return }
        totals.removeAll { $0.date < oldest }
        var row = totals.first { $0.date == today } ?? Totals(date: today)
        switch event {
        case .corrections(let count): guard row.add(count, to: \.corrections) else { return }
        case .words(let count): guard row.add(count, to: \.words) else { return }
        case .reverted(let count): guard row.add(count, to: \.reverted) else { return }
        case .saved(let count):
            guard row.add(count, to: \.savedKeys) else { return }
            lastSaving = (date, today, count)
        case let .undoSavings(count, acceptedAt):
            guard let previous = lastSaving, previous.at == acceptedAt, previous.count == count, acceptedAt <= date,
                  let original = totals.first(where: { $0.date == previous.day }), original.savedKeys >= count else { return }
            row = original
            row.savedKeys -= count
            lastSaving = nil
        }
        totals.removeAll { $0.date == row.date }
        totals.append(row)
        totals.sort { $0.date < $1.date }
        store(totals)
        changes.add(data: 1)
    }

    // An unsupported or corrupt archive is read-only until the user explicitly clears it.
    private func load(in calendar: Calendar) -> [Totals]? {
        guard let defaults else { return nil }
        guard let value = defaults.object(forKey: Self.archiveKey) else { return [] }
        guard let data = value as? Data, data.count <= 4096,
              let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.version == 1, archive.days.count <= 7 else { return nil }
        // v1 has fixed field names and numeric values only. Codable requires
        // every field but ignores unknown and duplicate keys. Count separators
        // in the original JSON before these extra fields are lost.
        guard data.lazy.filter({ $0 == UInt8(ascii: ":") }).count == 2 + 5 * archive.days.count else { return nil }
        if let first = archive.days.first, let latest = archive.days.last {
            guard let start = Self.oldestDay(endingAt: latest.date, in: calendar), first.date >= start else { return nil }
        }
        var last = 0
        for day in archive.days {
            guard day.date > last, day.valid, Self.noon(day.date, in: calendar) != nil else { return nil }
            last = day.date
        }
        return archive.days
    }

    private func store(_ days: [Totals]) {
        guard let defaults else { writeFailed = true; return }
        if days.isEmpty {
            defaults.removeObject(forKey: Self.archiveKey)
            writeFailed = defaults.object(forKey: Self.archiveKey) != nil
        } else if let data = try? JSONEncoder().encode(Archive(version: 1, days: days)) {
            defaults.set(data, forKey: Self.archiveKey)
            writeFailed = defaults.object(forKey: Self.archiveKey) as? Data != data
        } else {
            writeFailed = true
        }
    }
}
