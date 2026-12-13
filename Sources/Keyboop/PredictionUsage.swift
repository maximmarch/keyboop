import Darwin
import Foundation
import MachO

enum PredictionUsage {
    enum Language: String, CaseIterable {
        case ru, en

        init?(suggestion: String) {
            for scalar in suggestion.unicodeScalars {
                switch scalar.value {
                case 0x410...0x44F, 0x401, 0x451: self = .ru; return
                case 65...90, 97...122: self = .en; return
                default: continue
                }
            }
            return nil
        }

        // A numeric date can be the entire suggestion. Use its nearest preceding word.
        static func infer(from suggestion: String, after before: String) -> Language? {
            Language(suggestion: suggestion) ?? Language(suggestion: String(before.reversed()))
        }
    }

    enum Event {
        case requested, cycled
        case shown(latencyMS: Double?)
        case accepted(saved: Int)
        case undone(saved: Int)
    }

    struct Counts: Codable, Equatable {
        var shown = 0
        var accepted = 0
        var undone = 0
        var saved = 0
        var timed = 0
        var totalMS = 0.0
        // Old builds saved six counters only. Never infer a percentile from a mean.
        private(set) var requests: Int?
        private(set) var cycles: Int?
        private var latencyBins: [Int: Int]?
        static let maxLatencyMS = 5_000
        // Reserve headroom for arithmetic when opening an existing local file.
        fileprivate var valid: Bool {
            let limit = Int.max / 4
            return [shown, accepted, undone, timed, requests ?? 0, cycles ?? 0].allSatisfy { (0...limit).contains($0) }
                && (-limit...limit).contains(saved) && timed <= shown && totalMS.isFinite && totalMS >= 0
                && (latencyBins == nil || p95MS != nil)
        }
        var acceptancePercent: Double? { shown > 0 ? 100 * Double(accepted) / Double(shown) : nil }
        var meanMS: Double? { timed > 0 ? totalMS / Double(timed) : nil }
        var undoPercent: Double? { accepted > 0 ? 100 * Double(undone) / Double(accepted) : nil }
        var netSaved: Int { saved - (requests ?? 0) - (cycles ?? 0) }
        var netPerHundred: Double? { shown > 0 ? 100 * Double(netSaved) / Double(shown) : nil }

        // Millisecond histogram, with one overflow bin. Only aggregate numbers go to disk.
        var p95MS: Int? {
            guard timed > 0, let bins = latencyBins else { return nil }
            var rank = timed - timed / 20
            var remaining = timed
            var result: Int?
            for ms in bins.keys.sorted() {
                guard (0...Self.maxLatencyMS + 1).contains(ms),
                      let count = bins[ms], count > 0, count <= remaining else { return nil }
                remaining -= count
                if result == nil {
                    if count >= rank { result = ms } else { rank -= count }
                }
            }
            return remaining == 0 ? result : nil
        }

        /// A descriptive pilot comparison, never an automatic model or mode switch.
        func meetsPilotGoal(comparedTo base: Self) -> Bool? {
            guard min(shown, base.shown) >= 500, min(timed, base.timed) >= 500,
                  let net = netPerHundred, let previous = base.netPerHundred, previous > 0,
                  let rate = undoPercent, let previousRate = base.undoPercent,
                  let ms = p95MS, let previousMS = base.p95MS, previousMS > 0,
                  max(ms, previousMS) <= Self.maxLatencyMS else { return nil }
            return net * 100 >= previous * 115 && rate <= previousRate + 1 && ms * 10 <= previousMS * 11
        }

        mutating func record(_ event: Event) {
            switch event {
            case .requested: requests = (requests ?? 0) + 1
            case .cycled: cycles = (cycles ?? 0) + 1
            case let .shown(latency):
                shown += 1
                if let latency, latency.isFinite, latency >= 0 {
                    totalMS += latency
                    let ms = Int(min(latency.rounded(.up), Double(Self.maxLatencyMS + 1)))
                    if latencyBins == nil { latencyBins = [:] }
                    latencyBins?[ms, default: 0] += 1
                    timed += 1
                }
            case let .accepted(keys):
                accepted += 1
                saved += keys
            case let .undone(keys):
                undone += 1
                saved -= keys
            }
        }
    }

    struct Build: Codable {
        let id: String
        let version: String
        var ru = Counts()
        var en = Counts()

        // The original linker UUID remains the key of the first measurement.
        // Additional measurements use the same aggregate-only schema.
        var binary: String { String(id.prefix { $0 != "#" }) }
        var number: Int { Int(id.dropFirst(binary.count + 1)) ?? 1 }
        var hasShows: Bool { ru.shown > 0 || en.shown > 0 }

        subscript(_ language: Language) -> Counts {
            get { language == .ru ? ru : en }
            set { if language == .ru { ru = newValue } else { en = newValue } }
        }

        static let current: Build = {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            // The linker UUID distinguishes development builds that share a version number.
            if let header = _dyld_get_image_header(0), header.pointee.magic == MH_MAGIC_64 {
                var command = UnsafeRawPointer(header).advanced(by: MemoryLayout<mach_header_64>.size)
                for _ in 0..<header.pointee.ncmds {
                    let load = command.load(as: load_command.self)
                    if load.cmd == LC_UUID {
                        let uuid = command.load(as: uuid_command.self).uuid
                        return Build(id: UUID(uuid: uuid).uuidString, version: version)
                    }
                    command = command.advanced(by: Int(load.cmdsize))
                }
            }
            return Build(id: version, version: version)
        }()
    }

    static let undoWindow: TimeInterval = 2

    // A shortcut invocation costs one action, the same unit used by the replay benchmark.
    static func savedKeys(for insertion: String) -> Int { max(0, insertion.count - 1) }
}

final class PredictionUsageStore {
    static let changed = Notification.Name("KeyboopPredictionUsageChanged")
    static let shared = PredictionUsageStore(directory: FileManager.default.urls(for: .applicationSupportDirectory,
        in: .userDomainMask)[0].appendingPathComponent("Keyboop", isDirectory: true))
    static let filename = "prediction-usage-v1.json"
    let directory: URL
    let build: PredictionUsage.Build
    private let queue = DispatchQueue(label: "ru.keyboop.prediction-usage", qos: .utility)
    private var acceptanceRun: [PredictionUsage.Language: String] = [:]  // queue only

    init(directory: URL, build: PredictionUsage.Build = .current) {
        self.directory = directory
        self.build = build
    }

    static func read(_ url: URL) throws -> [PredictionUsage.Build] {
        do {
            let rows = try JSONDecoder().decode([PredictionUsage.Build].self, from: Data(contentsOf: url))
            guard Set(rows.map(\.id)).count == rows.count, rows.allSatisfy({
                !$0.binary.isEmpty && ($0.id == $0.binary || ($0.number >= 2 && $0.id == "\($0.binary)#\($0.number)"))
                    && $0.ru.valid && $0.en.valid
            }) else { throw CocoaError(.fileReadCorruptFile) }
            return rows
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return []
        }
    }

    func load(_ completion: @escaping (Result<[PredictionUsage.Build], Error>) -> Void) {
        queue.async {
            let result = Result { try Self.read(self.directory.appendingPathComponent(Self.filename)) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func active(in rows: [PredictionUsage.Build]) -> PredictionUsage.Build {
        rows.first { $0.binary == build.id } ?? build
    }

    func beginMeasurement(_ completion: @escaping (Bool) -> Void) {
        queue.async {
            let started: Bool
            do {
                started = try self.update { rows in
                    let live = self.active(in: rows)
                    guard live.hasShows, live.number < Int.max else { return false }
                    let id = "\(self.build.id)#\(live.number + 1)"
                    guard !rows.contains(where: { $0.id == id }) else { return false }
                    rows.insert(.init(id: id, version: self.build.version), at: 0)
                    return true
                }
            } catch {
                started = false
            }
            DispatchQueue.main.async {
                completion(started)
                if started { NotificationCenter.default.post(name: Self.changed, object: self) }
            }
        }
    }

    func record(_ event: PredictionUsage.Event, language: PredictionUsage.Language) {
        queue.async {
            do {
                var acceptedIn: String?
                _ = try self.update { rows in
                    // An undo can arrive within two seconds of starting another
                    // measurement. Amend the original without making it active.
                    if case .undone = event, let id = self.acceptanceRun[language],
                       let index = rows.firstIndex(where: { $0.id == id }) {
                        rows[index][language].record(event)
                        return true
                    }
                    let index = rows.firstIndex { $0.binary == self.build.id }
                    var live = index.map { rows.remove(at: $0) } ?? self.build
                    live[language].record(event)
                    if case .accepted = event { acceptedIn = live.id }
                    rows.insert(live, at: 0)
                    return true
                }
                if case .accepted = event { self.acceptanceRun[language] = acceptedIn }
                if case .undone = event { self.acceptanceRun[language] = nil }
            } catch {
                NSLog("Keyboop: could not update prediction usage (%ld)", (error as NSError).code)
            }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
        }
    }

    // Dev and release may run concurrently. The lock covers the complete read/modify/rename.
    private func update(_ edit: (inout [PredictionUsage.Build]) -> Bool) throws -> Bool {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = open(directory.appendingPathComponent(".prediction-usage.lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        let url = directory.appendingPathComponent(Self.filename)
        var builds = try Self.read(url)
        guard edit(&builds) else { return false }
        try JSONEncoder().encode(builds).write(to: url, options: .atomic)
        return true
    }
}
