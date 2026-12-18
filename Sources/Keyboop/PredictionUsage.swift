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

// MARK: - Task 1.2: Aggregate-only per-source usage & outcome telemetry

enum PredictionTelemetry {
    enum Language: String, Codable, CaseIterable, Hashable {
        case ru, en, mixed, other

        static func classify(prefix: String, suffix: String, before: String) -> Language {
            let clause = currentClause(in: before)
            let candidate = clause.hasSuffix(prefix) ? suffix : (prefix + suffix)
            let combined = clause + candidate
            var hasRu = false
            var hasEn = false
            for scalar in combined.unicodeScalars {
                switch scalar.value {
                case 0x410...0x44F, 0x401, 0x451:
                    hasRu = true
                case 65...90, 97...122:
                    hasEn = true
                default:
                    continue
                }
                if hasRu && hasEn { return .mixed }
            }
            if hasRu { return .ru }
            if hasEn { return .en }
            return .other
        }

        static func classify(before: String) -> Language {
            classify(prefix: "", suffix: "", before: before)
        }

        private static func currentClause(in text: String) -> Substring {
            if let boundary = text.lastIndex(where: { $0 == "." || $0 == "!" || $0 == "?" || $0.isNewline }) {
                return text[text.index(after: boundary)...]
            }
            return text[...]
        }
    }

    enum Task: String, Codable, CaseIterable, Hashable {
        case completion
        case nextWord
        case infill
    }

    enum Trigger: String, Codable, CaseIterable, Hashable {
        case auto
        case manual
    }

    enum Source: String, Codable, CaseIterable, Hashable {
        case personalTerm
        case glossary
        case fieldContext
        case incomingReply
        case learnedHistory
        case frequencyDict
        case nextWordPhrases
        case localModel
        case none

        /// Fixed precedence when multiple sources propose the same candidate.
        static let precedence: [Source] = [
            .personalTerm,
            .glossary,
            .fieldContext,
            .incomingReply,
            .learnedHistory,
            .frequencyDict,
            .nextWordPhrases,
            .localModel
        ]

        static func attribute(_ sources: [Source]) -> SourceAttribution? {
            let valid = Set(sources.filter { $0 != .none })
            guard !valid.isEmpty, let primary = precedence.first(where: { valid.contains($0) }) else {
                return nil
            }
            return SourceAttribution(primary: primary, agreeing: valid)
        }
    }

    struct SourceAttribution: Equatable, Hashable {
        let primary: Source
        let agreeing: Set<Source>

        var hasMultiSourceAgreement: Bool { agreeing.count > 1 }
    }

    enum Outcome: String, Codable, CaseIterable, Hashable {
        case noCandidate
        case lowConfidence
        case timedOut
        case modelNotReady
        case typingCancelled
        case noRoom
        case shown
        case dismissedEsc
        case manualTypedMatch
        case diverged
        case unknown
    }

    /// Strict allowlist for model categories. Imported models always collapse to a neutral category
    /// with no filename, path, or content hash.
    enum ModelCategory: String, Codable, CaseIterable, Hashable {
        case none = "none"
        case builtInQwen3_0_6B = "qwen3-0.6b-base"
        case builtInQwen3_1_7B = "qwen3-1.7b-base"
        case builtInQwen3_5_0_8B = "qwen3.5-0.8b-base"
        case builtInGemma4_E2B_IT = "gemma-4-e2b-it"
        case builtInQwen2_5_1_5B = "qwen2.5-1.5b-instruct"
        case builtInQwen2_5_0_5B = "qwen2.5-0.5b-instruct"
        case importedModel = "imported-model"
        case externalServer = "external-server"

        /// Verified Qwen3-1.7B-Base Q4_K_M artifact imported under the neutral `gguf-<sha256>` id.
        static let qwen3_1_7BGGUFHash = "gguf-97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9"

        static func classify(modelID: String?, usesExternalServer: Bool, enabled: Bool) -> ModelCategory {
            guard enabled else { return .none }
            if usesExternalServer { return .externalServer }
            let trimmed = modelID?.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved = (trimmed?.isEmpty == false) ? trimmed! : "qwen3-0.6b-base"
            switch resolved {
            case builtInQwen3_0_6B.rawValue: return .builtInQwen3_0_6B
            case builtInQwen3_1_7B.rawValue, qwen3_1_7BGGUFHash: return .builtInQwen3_1_7B
            case builtInQwen3_5_0_8B.rawValue: return .builtInQwen3_5_0_8B
            case builtInGemma4_E2B_IT.rawValue: return .builtInGemma4_E2B_IT
            case builtInQwen2_5_1_5B.rawValue: return .builtInQwen2_5_1_5B
            case builtInQwen2_5_0_5B.rawValue: return .builtInQwen2_5_0_5B
            default: return .importedModel
            }
        }
    }

    enum ExperimentProfile: String, Codable, CaseIterable, Hashable {
        case baseline062 = "baseline-0.6.2"
        case weightedConfidence = "weighted-confidence"
        case unifiedRanker = "unified-ranker"
        case unifiedNoMorph = "unified-ranker-nomorph"
        case unifiedNoUtility = "unified-ranker-noutility"
        case hybridS2CompS4Next = "hybrid-s2comp-s4next"
        case customExperiment = "custom-experiment"

        var canonicalPolicyMode: String {
            switch self {
            case .baseline062, .customExperiment: return "legacy"
            case .weightedConfidence: return Self.weightedConfidence.rawValue
            case .unifiedRanker: return Self.unifiedRanker.rawValue
            case .unifiedNoMorph: return Self.unifiedNoMorph.rawValue
            case .unifiedNoUtility: return Self.unifiedNoUtility.rawValue
            case .hybridS2CompS4Next: return Self.hybridS2CompS4Next.rawValue
            }
        }

        private static func parseLocalBool(_ raw: String?) -> Bool? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else { return nil }
            if ["1", "true", "yes", "on"].contains(raw) { return true }
            if ["0", "false", "no", "off"].contains(raw) { return false }
            return nil
        }

        static func usesExternalServer(
            defaults: UserDefaults,
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> Bool {
            defaults.bool(forKey: "predictionExternalServer")
        }

        static func resolve(
            defaults: UserDefaults = .standard,
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> ExperimentProfile {
            guard !usesExternalServer(defaults: defaults, environment: environment) else {
                return .baseline062
            }
            let modeRaw = (environment["KEYBOOP_PREDICTION_POLICY_MODE"]
                ?? defaults.string(forKey: "keyboop.local.predictionPolicyMode"))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let modeRaw, !modeRaw.isEmpty else { return .baseline062 }
            switch modeRaw {
            case "legacy", "baseline", "baseline062", "baseline-0.6.2":
                return .baseline062
            case "weightedConfidence", "weighted-confidence":
                return .weightedConfidence
            case "unifiedRanker", "unified-ranker":
                let morphOn = parseLocalBool(environment["KEYBOOP_PREDICTION_ENABLE_MORPHOLOGY"])
                    ?? (defaults.object(forKey: "keyboop.local.predictionEnableMorphology") as? Bool)
                    ?? true
                let utilOn = parseLocalBool(environment["KEYBOOP_PREDICTION_ENABLE_UTILITY"])
                    ?? (defaults.object(forKey: "keyboop.local.predictionEnableUtility") as? Bool)
                    ?? true
                if !morphOn { return .unifiedNoMorph }
                if !utilOn { return .unifiedNoUtility }
                return .unifiedRanker
            case "hybrid-s2comp-s4next", "hybridS2CompS4Next":
                return .hybridS2CompS4Next
            default:
                return .baseline062
            }
        }

        static var current: ExperimentProfile { resolve() }

        // The period records the selected arm. A slice describes the algorithm
        // that ran for this particular input and task, including silent outcomes.
        func routed(language: Language, task: Task) -> ExperimentProfile {
            guard language == .ru else { return .baseline062 }
            guard self == .hybridS2CompS4Next else { return self }
            switch task {
            case .completion: return .weightedConfidence
            case .nextWord: return .unifiedRanker
            case .infill: return .baseline062
            }
        }
    }

    /// Aggregate-only snapshot of active experiment configuration (zero user text).
    struct ExperimentConfigSnapshot: Codable, Equatable, Hashable {
        let policyMode: String
        let modelCategory: ModelCategory
        let confidenceProfileID: String
        let experimentID: String?
        let algorithmVersion: String
        let completionEnabled: Bool
        let nextWordEnabled: Bool
        let infillEnabled: Bool
        let manualOnly: Bool

        static func resolve(
            defaults: UserDefaults = .standard,
            environment: [String: String] = ProcessInfo.processInfo.environment,
            bundleID: String? = Bundle.main.bundleIdentifier
        ) -> ExperimentConfigSnapshot {
            let profile = ExperimentProfile.resolve(defaults: defaults, environment: environment)
            let usesExternal = ExperimentProfile.usesExternalServer(defaults: defaults, environment: environment)
            let modelEnabled = defaults.bool(forKey: "predictiveLocalModelEnabled")
            let rawModelID = defaults.string(forKey: "predictionModelID")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let modelID = (rawModelID?.isEmpty == false) ? rawModelID! : "qwen3-0.6b-base"
            let knownModelID = modelID == ModelCategory.qwen3_1_7BGGUFHash ? "qwen3-1.7b-base" : modelID
            let modelCat = ModelCategory.classify(modelID: modelID, usesExternalServer: usesExternal, enabled: modelEnabled)
            let confProfileID: String
            if usesExternal {
                confProfileID = "legacy-baseline"
            } else if profile == .baseline062 {
                confProfileID = modelID == "qwen3-0.6b-base" ? "legacy-qwen3-0.6b-base" : "legacy-baseline"
            } else {
                switch knownModelID {
                case "qwen3-0.6b-base": confProfileID = "calibrated-qwen3-0.6b-base"
                case "qwen3-1.7b-base": confProfileID = "calibrated-qwen3-1.7b-base"
                case "qwen3.5-0.8b-base": confProfileID = "calibrated-qwen3.5-0.8b-base"
                case "gemma-4-e2b-it": confProfileID = "calibrated-gemma-4-e2b-it"
                default: confProfileID = "calibrated-conservative-fallback"
                }
            }
            let rawExpID = (environment["KEYBOOP_PREDICTION_EXPERIMENT_ID"]
                ?? defaults.string(forKey: "keyboop.local.predictionExperimentID"))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanExpID: String?
            if let rawExpID, !rawExpID.isEmpty, rawExpID.count <= 48,
               rawExpID.unicodeScalars.allSatisfy({ scalar in
                   let v = scalar.value
                   let isDigit = v >= 48 && v <= 57
                   let isUpper = v >= 65 && v <= 90
                   let isLower = v >= 97 && v <= 122
                   let isPunct = v == 45 || v == 95 || v == 46
                   return isDigit || isUpper || isLower || isPunct
               }) {
                cleanExpID = rawExpID
            } else {
                cleanExpID = nil
            }
            return ExperimentConfigSnapshot(
                policyMode: profile.canonicalPolicyMode,
                modelCategory: modelCat,
                confidenceProfileID: confProfileID,
                experimentID: cleanExpID,
                algorithmVersion: bundleID == "ru.keyboop.app.stage46" ? "stage4.6-pilot" : "stage4.6",
                completionEnabled: defaults.bool(forKey: "wordCompletionEnabled"),
                nextWordEnabled: defaults.bool(forKey: "nextWordEnabled"),
                infillEnabled: defaults.bool(forKey: "predictionInfillEnabled"),
                manualOnly: defaults.bool(forKey: "predictionManualOnly")
            )
        }
    }

    /// Per-1,000-char denominator tracking (accessible typed + accepted - undone chars).
    struct DenominatorCounts: Codable, Equatable {
        var typedChars = 0
        var acceptedChars = 0
        var undoneChars = 0

        var effectiveChars: Int { max(0, typedChars + acceptedChars - undoneChars) }

        var valid: Bool {
            let limit = Int.max / 4
            return [typedChars, acceptedChars, undoneChars].allSatisfy { (0...limit).contains($0) }
        }
    }

    struct LatencyHistogram: Codable, Equatable {
        static let maxMS = 5_000
        var count = 0
        var totalMS = 0.0
        private(set) var bins: [Int: Int] = [:]

        var valid: Bool {
            let limit = Int.max / 4
            guard (0...limit).contains(count), totalMS.isFinite, totalMS >= 0 else { return false }
            var sum = 0
            for (ms, n) in bins {
                guard (0...Self.maxMS + 1).contains(ms), n > 0, n <= count - sum else { return false }
                sum += n
            }
            return sum == count
        }

        var meanMS: Double? { count > 0 ? totalMS / Double(count) : nil }
        var p50MS: Int? { percentile(0.50) }
        var p95MS: Int? { percentile(0.95) }
        var p99MS: Int? { percentile(0.99) }

        func percentile(_ quantile: Double) -> Int? {
            guard count > 0, quantile > 0, quantile <= 1 else { return nil }
            var rank = max(1, min(count, Int((quantile * Double(count)).rounded(.up))))
            var remaining = count
            var result: Int?
            for ms in bins.keys.sorted() {
                guard (0...Self.maxMS + 1).contains(ms),
                      let n = bins[ms], n > 0, n <= remaining else { return nil }
                remaining -= n
                if result == nil {
                    if n >= rank { result = ms } else { rank -= n }
                }
            }
            return remaining == 0 ? result : nil
        }

        mutating func record(_ ms: Double?) {
            guard let ms, ms.isFinite, ms >= 0 else { return }
            totalMS += ms
            let clean = (ms * 1_000).rounded() / 1_000
            let bucket = Int(min(clean.rounded(.up), Double(Self.maxMS + 1)))
            bins[bucket, default: 0] += 1
            count += 1
        }

        mutating func merge(_ other: LatencyHistogram) {
            count += other.count
            totalMS += other.totalMS
            for (ms, n) in other.bins {
                bins[ms, default: 0] += n
            }
        }
    }

    struct SliceKey: Codable, Hashable {
        let language: Language
        let task: Task
        let trigger: Trigger
        let source: Source
        let profile: ExperimentProfile
        let model: ModelCategory
    }

    struct SliceMetrics: Codable, Equatable {
        var shown = 0
        var multiSourceAgreed = 0
        var requests = 0
        var cycles = 0
        var acceptAttempts = 0
        var acceptedAsPrimary = 0
        var acceptedAsAlternate = 0
        var switchedAwayAccepted = 0
        var unconfirmedAccepts = 0
        var undone = 0
        var saved = 0
        var late = 0
        var timingOpportunities = 0
        // Stage 4.5 optional stability metrics (nil-defaulted for 100% backward compatibility).
        var replacements: Int? = nil
        var staleIgnored: Int? = nil
        var cancels: Int? = nil
        private(set) var outcomes: [String: Int] = [:]
        var keyToFirstShow = LatencyHistogram()
        var computeToReady = LatencyHistogram()
        var timeToNextKey = LatencyHistogram()

        var accepted: Int { acceptedAsPrimary + acceptedAsAlternate }
        var primaryAccepted: Int { acceptedAsPrimary + switchedAwayAccepted }
        var netSaved: Int { saved - requests - cycles }
        var acceptancePercent: Double? { shown > 0 ? 100 * Double(accepted) / Double(shown) : nil }
        var primaryAcceptancePercent: Double? { shown > 0 ? 100 * Double(primaryAccepted) / Double(shown) : nil }
        var undoPercent: Double? { accepted > 0 ? 100 * Double(undone) / Double(accepted) : nil }
        var netPerHundred: Double? { shown > 0 ? 100 * Double(netSaved) / Double(shown) : nil }
        var latePercent: Double? { timingOpportunities > 0 ? 100 * Double(late) / Double(timingOpportunities) : nil }
        var staleRatioPercent: Double? {
            let s = staleIgnored ?? 0
            let denom = shown + s
            return denom > 0 ? 100 * Double(s) / Double(denom) : nil
        }

        var totalOutcomes: Int {
            outcomes.values.reduce(0, +)
        }

        func outcome(_ kind: Outcome) -> Int {
            outcomes[kind.rawValue] ?? 0
        }

        mutating func recordOutcome(_ kind: Outcome) {
            outcomes[kind.rawValue, default: 0] += 1
        }

        var valid: Bool {
            let limit = Int.max / 4
            let nonNegative = [
                shown, multiSourceAgreed, requests, cycles, acceptAttempts,
                acceptedAsPrimary, acceptedAsAlternate, switchedAwayAccepted,
                unconfirmedAccepts, undone, late, timingOpportunities,
                replacements ?? 0, staleIgnored ?? 0, cancels ?? 0
            ]
            guard nonNegative.allSatisfy({ (0...limit).contains($0) }),
                  (-limit...limit).contains(saved),
                  multiSourceAgreed <= shown,
                  late <= timingOpportunities,
                  keyToFirstShow.count <= shown,
                  keyToFirstShow.valid, computeToReady.valid, timeToNextKey.valid else {
                return false
            }
            for (raw, n) in outcomes {
                guard Outcome(rawValue: raw) != nil, (1...limit).contains(n) else { return false }
            }
            return true
        }

        mutating func merge(_ other: SliceMetrics) {
            shown += other.shown
            multiSourceAgreed += other.multiSourceAgreed
            requests += other.requests
            cycles += other.cycles
            acceptAttempts += other.acceptAttempts
            acceptedAsPrimary += other.acceptedAsPrimary
            acceptedAsAlternate += other.acceptedAsAlternate
            switchedAwayAccepted += other.switchedAwayAccepted
            unconfirmedAccepts += other.unconfirmedAccepts
            undone += other.undone
            saved += other.saved
            late += other.late
            timingOpportunities += other.timingOpportunities
            if let r = other.replacements { replacements = (replacements ?? 0) + r }
            if let s = other.staleIgnored { staleIgnored = (staleIgnored ?? 0) + s }
            if let c = other.cancels { cancels = (cancels ?? 0) + c }
            for (k, v) in other.outcomes {
                outcomes[k, default: 0] += v
            }
            keyToFirstShow.merge(other.keyToFirstShow)
            computeToReady.merge(other.computeToReady)
            timeToNextKey.merge(other.timeToNextKey)
        }
    }

    struct SliceEntry: Codable, Equatable {
        let key: SliceKey
        var metrics: SliceMetrics
    }

    struct CrossSourceAccept: Codable, Equatable, Hashable {
        let primary: Source
        let accepted: Source
        var count: Int

        var valid: Bool {
            let limit = Int.max / 4
            return primary != .none && accepted != .none && (1...limit).contains(count)
        }
    }

    struct V1SyncTotals: Codable, Equatable {
        var shown = 0
        var accepted = 0
        var undone = 0
        var saved = 0
        var requests = 0
        var cycles = 0

        var valid: Bool {
            let limit = Int.max / 4
            return [shown, accepted, undone, requests, cycles].allSatisfy { (0...limit).contains($0) }
                && (-limit...limit).contains(saved)
        }

        mutating func apply(_ event: PredictionUsage.Event) {
            switch event {
            case .shown: shown += 1
            case .accepted(let keys):
                accepted += 1
                saved += keys
            case .undone(let keys):
                undone += 1
                saved -= keys
            case .requested: requests += 1
            case .cycled: cycles += 1
            }
        }

        func matches(_ counts: PredictionUsage.Counts) -> Bool {
            shown == counts.shown
                && accepted == counts.accepted
                && undone == counts.undone
                && saved == counts.saved
                && requests == (counts.requests ?? 0)
                && cycles == (counts.cycles ?? 0)
        }
    }

    struct PeriodBreakdown: Codable, Equatable {
        let periodID: String
        let version: String
        var incomplete = false
        var v1RU = V1SyncTotals()
        var v1EN = V1SyncTotals()
        var slices: [SliceEntry] = []
        var crossSourceAccepts: [CrossSourceAccept] = []
        var denominatorByLanguage: [String: DenominatorCounts]? = nil
        var experimentConfig: ExperimentConfigSnapshot? = nil

        var valid: Bool {
            guard !periodID.isEmpty, v1RU.valid, v1EN.valid else { return false }
            let keys = slices.map(\.key)
            guard Set(keys).count == keys.count, slices.allSatisfy({ $0.metrics.valid }) else { return false }
            let pairs = crossSourceAccepts.map { "\($0.primary.rawValue)->\($0.accepted.rawValue)" }
            guard Set(pairs).count == pairs.count, crossSourceAccepts.allSatisfy(\.valid) else { return false }
            if let denom = denominatorByLanguage {
                for (raw, counts) in denom {
                    guard Language(rawValue: raw) != nil, counts.valid else { return false }
                }
            }
            return true
        }

        mutating func addDenominator(language: Language, typed: Int = 0, accepted: Int = 0, undone: Int = 0) {
            guard typed >= 0, accepted >= 0, undone >= 0 else { return }
            if denominatorByLanguage == nil { denominatorByLanguage = [:] }
            var current = denominatorByLanguage?[language.rawValue] ?? DenominatorCounts()
            current.typedChars += typed
            current.acceptedChars += accepted
            current.undoneChars += undone
            denominatorByLanguage?[language.rawValue] = current
        }

        func effectiveChars(for language: Language? = nil) -> Int {
            guard let denom = denominatorByLanguage else { return 0 }
            if let language {
                return denom[language.rawValue]?.effectiveChars ?? 0
            }
            return denom.values.reduce(0) { $0 + $1.effectiveChars }
        }

        func showsPer1kChars(for language: Language? = nil) -> Double? {
            let chars = effectiveChars(for: language)
            guard chars > 0 else { return nil }
            let totalShown = slices
                .filter { language == nil || $0.key.language == language }
                .reduce(0) { $0 + $1.metrics.shown }
            return 1000.0 * Double(totalShown) / Double(chars)
        }

        func acceptsPer1kChars(for language: Language? = nil) -> Double? {
            let chars = effectiveChars(for: language)
            guard chars > 0 else { return nil }
            let totalAccepted = slices
                .filter { language == nil || $0.key.language == language }
                .reduce(0) { $0 + $1.metrics.accepted }
            return 1000.0 * Double(totalAccepted) / Double(chars)
        }

        func netSavedPer1kChars(for language: Language? = nil) -> Double? {
            let chars = effectiveChars(for: language)
            guard chars > 0 else { return nil }
            let totalNet = slices
                .filter { language == nil || $0.key.language == language }
                .reduce(0) { $0 + $1.metrics.netSaved }
            return 1000.0 * Double(totalNet) / Double(chars)
        }

        func matchesV1(_ build: PredictionUsage.Build) -> Bool {
            v1RU.matches(build.ru) && v1EN.matches(build.en)
        }

        mutating func mutateSlice(_ key: SliceKey, _ edit: (inout SliceMetrics) -> Void) {
            if let index = slices.firstIndex(where: { $0.key == key }) {
                edit(&slices[index].metrics)
            } else {
                var metrics = SliceMetrics()
                edit(&metrics)
                slices.append(SliceEntry(key: key, metrics: metrics))
            }
        }

        mutating func recordCrossSourceAccept(primary: Source, accepted: Source) {
            guard primary != .none, accepted != .none, primary != accepted else { return }
            if let index = crossSourceAccepts.firstIndex(where: { $0.primary == primary && $0.accepted == accepted }) {
                crossSourceAccepts[index].count += 1
            } else {
                crossSourceAccepts.append(CrossSourceAccept(primary: primary, accepted: accepted, count: 1))
            }
        }

        func totals() -> SliceMetrics {
            var sum = SliceMetrics()
            for entry in slices { sum.merge(entry.metrics) }
            return sum
        }

        func summaryByTask() -> [(task: Task, metrics: SliceMetrics)] {
            var grouped: [Task: SliceMetrics] = [:]
            for entry in slices {
                grouped[entry.key.task, default: SliceMetrics()].merge(entry.metrics)
            }
            return Task.allCases.compactMap { task in
                grouped[task].map { (task, $0) }
            }
        }

        func summaryBySource() -> [(source: Source, metrics: SliceMetrics)] {
            var grouped: [Source: SliceMetrics] = [:]
            for entry in slices where entry.key.source != .none {
                grouped[entry.key.source, default: SliceMetrics()].merge(entry.metrics)
            }
            return Source.precedence.compactMap { source in
                grouped[source].map { (source, $0) }
            }
        }

        func summaryByLanguage() -> [(language: Language, metrics: SliceMetrics)] {
            var grouped: [Language: SliceMetrics] = [:]
            for entry in slices {
                grouped[entry.key.language, default: SliceMetrics()].merge(entry.metrics)
            }
            return Language.allCases.compactMap { lang in
                grouped[lang].map { (lang, $0) }
            }
        }
    }

    struct Archive: Codable, Equatable {
        static let currentSchemaVersion = 1
        let schemaVersion: Int
        var periods: [PeriodBreakdown]

        init(schemaVersion: Int = currentSchemaVersion, periods: [PeriodBreakdown] = []) {
            self.schemaVersion = schemaVersion
            self.periods = periods
        }

        var valid: Bool {
            guard schemaVersion == Self.currentSchemaVersion else { return false }
            let ids = periods.map(\.periodID)
            return Set(ids).count == ids.count && periods.allSatisfy(\.valid)
        }
    }

    enum BreakdownStatus: Equatable {
        case available(PeriodBreakdown)
        case incomplete(PeriodBreakdown)
        case unavailable
        case corrupted
    }

    struct UndoToken: Equatable {
        let correlationID: UInt64
        let primaryKey: SliceKey
        let acceptedKey: SliceKey
        let saved: Int
        let acceptedUptime: TimeInterval
        let v1Language: PredictionUsage.Language?
    }

    enum StoreEvent {
        case primaryShow(key: SliceKey, multiSourceAgreed: Bool, keyToFirstShowMS: Double?, computeToReadyMS: Double?,
                         pendingRequests: Int, v1Language: PredictionUsage.Language?)
        case manualRequest(key: SliceKey, count: Int, v1Language: PredictionUsage.Language?)
        case cycled(primaryKey: SliceKey, v1Language: PredictionUsage.Language?)
        case acceptAttempt(acceptedKey: SliceKey)
        case acceptConfirmed(correlationID: UInt64, primaryKey: SliceKey, acceptedKey: SliceKey, saved: Int,
                             v1Language: PredictionUsage.Language?)
        case acceptUnconfirmed(acceptedKey: SliceKey)
        case undo(correlationID: UInt64, acceptedKey: SliceKey, saved: Int, v1Language: PredictionUsage.Language?)
        case outcome(key: SliceKey, outcome: Outcome, isLate: Bool)
        case nextKeyTiming(key: SliceKey, ms: Double)
        case denominatorChars(language: Language, typed: Int, accepted: Int, undone: Int)
        case stability(key: SliceKey, replacements: Int, staleIgnored: Int, cancels: Int)
    }

    /// Ephemeral in-memory correlation tracker for allowed prediction opportunities.
    /// Keeps correlation IDs and transient matching targets strictly in memory and never persists user text.
    final class SessionTracker {
        private struct Opportunity {
            let correlationID: UInt64
            var task: Task
            var trigger: Trigger
            var language: Language
            var profile: ExperimentProfile
            var model: ModelCategory
            let keyUptime: TimeInterval?
            var computeStartUptime: TimeInterval?
            var computeReadyMS: Double?
            var hasRecordedPrimaryShow = false
            var primaryAttribution: SourceAttribution?
            var primaryKey: SliceKey?
            var currentSource: Source = .none
            var displayedTarget: String?
            var typedMatched = ""
            var awaitingWordBoundary = false
            var recordedNextKey = false
            var terminalDispositionRecorded = false
            var pendingManualRequests = 0
            var pendingRequestV1Language: PredictionUsage.Language?
        }

        private let store: PredictionUsageStore
        private let lock = NSLock()
        private var nextID: UInt64 = 1
        private var active: Opportunity?

        init(store: PredictionUsageStore = .shared) {
            self.store = store
        }

        @discardableResult
        func beginOpportunity(task: Task, trigger: Trigger, language: Language,
                              profile: ExperimentProfile = .current, model: ModelCategory = .none,
                              keyUptime: TimeInterval?, computeStartUptime: TimeInterval? = nil) -> UInt64 {
            let events = lock.withLock { () -> (UInt64, [StoreEvent]) in
                var pending: [StoreEvent] = []
                if let existing = active {
                    pending.append(contentsOf: closeLocked(existing, unshownOutcome: nil, shownOutcome: .unknown, isLate: false))
                }
                let id = nextID
                nextID &+= 1
                active = Opportunity(correlationID: id, task: task, trigger: trigger, language: language,
                                     profile: profile, model: model, keyUptime: keyUptime,
                                     computeStartUptime: computeStartUptime)
                return (id, pending)
            }
            for event in events.1 { store.recordTelemetry(event) }
            return events.0
        }

        @discardableResult
        func beginRemainderOpportunity(after previousID: UInt64, task: Task, language: Language,
                                       profile: ExperimentProfile = .current, model: ModelCategory = .none,
                                       source: Source, keyUptime: TimeInterval?) -> UInt64 {
            let result = lock.withLock { () -> (UInt64, [StoreEvent]) in
                var pending: [StoreEvent] = []
                if let existing = active, existing.correlationID != previousID {
                    pending.append(contentsOf: closeLocked(existing, unshownOutcome: nil, shownOutcome: .unknown, isLate: false))
                }
                let id = nextID
                nextID &+= 1
                var opp = Opportunity(correlationID: id, task: task, trigger: .auto, language: language,
                                      profile: profile, model: model, keyUptime: keyUptime,
                                      computeStartUptime: nil)
                opp.currentSource = source
                active = opp
                return (id, pending)
            }
            for event in result.1 { store.recordTelemetry(event) }
            return result.0
        }

        func promoteToManual(correlationID: UInt64) {
            lock.withLock {
                guard active?.correlationID == correlationID else { return }
                active?.trigger = .manual
            }
        }

        func recordManualRequest(correlationID: UInt64, language: Language, v1Language: PredictionUsage.Language?) {
            let immediate: StoreEvent? = lock.withLock {
                guard var opp = active, opp.correlationID == correlationID else { return nil }
                opp.trigger = .manual
                if opp.hasRecordedPrimaryShow, let key = opp.primaryKey {
                    active = opp
                    return .manualRequest(key: key, count: 1, v1Language: v1Language)
                }
                opp.pendingManualRequests += 1
                opp.pendingRequestV1Language = v1Language ?? opp.pendingRequestV1Language
                active = opp
                return nil
            }
            if let immediate { store.recordTelemetry(immediate) }
        }

        func recordCandidateReady(correlationID: UInt64, readyUptime: TimeInterval) {
            lock.withLock {
                guard var opp = active, opp.correlationID == correlationID,
                      opp.computeReadyMS == nil, let start = opp.computeStartUptime else { return }
                let ms = (readyUptime - start) * 1000
                if ms.isFinite, ms >= 0 {
                    opp.computeReadyMS = ms
                    active = opp
                }
            }
        }

        func recordModelCategory(correlationID: UInt64, model: ModelCategory) {
            lock.withLock {
                guard active?.correlationID == correlationID else { return }
                active?.model = model
            }
        }

        /// Records a display event. Returns `true` only on the first primary impression for this correlation ID.
        @discardableResult
        func recordShow(correlationID: UInt64, language: Language, task: Task, trigger: Trigger,
                        attribution: SourceAttribution, displayedSuffix: String,
                        shownUptime: TimeInterval, v1Language: PredictionUsage.Language?,
                        inputLanguage: Language? = nil) -> Bool {
            let event: StoreEvent? = lock.withLock {
                guard var opp = active, opp.correlationID == correlationID else { return nil }
                opp.displayedTarget = displayedSuffix
                opp.typedMatched = ""
                opp.awaitingWordBoundary = false
                if opp.hasRecordedPrimaryShow {
                    active = opp
                    return nil
                }
                opp.hasRecordedPrimaryShow = true
                opp.profile = opp.profile.routed(language: inputLanguage ?? language, task: task)
                opp.language = language
                opp.task = task
                opp.trigger = trigger
                opp.primaryAttribution = attribution
                opp.currentSource = attribution.primary
                let key = SliceKey(language: language, task: task, trigger: trigger,
                                   source: attribution.primary, profile: opp.profile, model: opp.model)
                opp.primaryKey = key
                let latencyMS = opp.keyUptime.map { (shownUptime - $0) * 1000 }
                let computeMS = opp.computeReadyMS
                let requests = opp.pendingManualRequests
                opp.pendingManualRequests = 0
                opp.pendingRequestV1Language = nil
                active = opp
                return .primaryShow(key: key, multiSourceAgreed: attribution.hasMultiSourceAgreement,
                                    keyToFirstShowMS: latencyMS, computeToReadyMS: computeMS,
                                    pendingRequests: requests, v1Language: v1Language)
            }
            if let event {
                store.recordTelemetry(event)
                return true
            }
            return false
        }

        func recordCandidateSwitch(correlationID: UInt64, newSource: Source, newDisplayedSuffix: String,
                                   v1Language: PredictionUsage.Language?) {
            let event: StoreEvent? = lock.withLock {
                guard var opp = active, opp.correlationID == correlationID,
                      opp.hasRecordedPrimaryShow, let primaryKey = opp.primaryKey else { return nil }
                opp.currentSource = newSource == .none ? primaryKey.source : newSource
                opp.displayedTarget = newDisplayedSuffix
                opp.typedMatched = ""
                opp.awaitingWordBoundary = false
                active = opp
                return .cycled(primaryKey: primaryKey, v1Language: v1Language)
            }
            if let event { store.recordTelemetry(event) }
        }

        func recordPartialTyped(correlationID: UInt64, characters: String, newRemainder: String, at uptime: TimeInterval) {
            let event: StoreEvent? = lock.withLock {
                guard var opp = active, opp.correlationID == correlationID,
                      opp.hasRecordedPrimaryShow, let primaryKey = opp.primaryKey else { return nil }
                opp.displayedTarget = newRemainder
                opp.typedMatched = ""
                opp.awaitingWordBoundary = false
                let nextKeyEvent = nextKeyTimingEventLocked(&opp, keyUptime: uptime, key: primaryKey)
                active = opp
                return nextKeyEvent
            }
            if let event { store.recordTelemetry(event) }
        }

        /// Observe an allowed typed character/space in the same field to classify manualTypedMatch vs diverged.
        func observeAllowedCharacter(_ character: String, at uptime: TimeInterval) {
            let events: [StoreEvent] = lock.withLock {
                guard var opp = active, opp.hasRecordedPrimaryShow, !opp.terminalDispositionRecorded,
                      let primaryKey = opp.primaryKey, let target = opp.displayedTarget, !character.isEmpty else {
                    return []
                }
                var emitted: [StoreEvent] = []
                if let timing = nextKeyTimingEventLocked(&opp, keyUptime: uptime, key: primaryKey) {
                    emitted.append(timing)
                }
                if character == " " {
                    let wordTarget = firstWord(of: target)
                    let outcome: Outcome = (opp.awaitingWordBoundary || opp.typedMatched == target || opp.typedMatched == wordTarget)
                        ? .manualTypedMatch : .diverged
                    opp.terminalDispositionRecorded = true
                    opp.displayedTarget = nil
                    opp.typedMatched = ""
                    opp.awaitingWordBoundary = false
                    active = nil
                    emitted.append(.outcome(key: primaryKey, outcome: outcome, isLate: false))
                    return emitted
                }
                opp.typedMatched += character
                if target.hasPrefix(opp.typedMatched) {
                    if opp.typedMatched == target {
                        opp.awaitingWordBoundary = true
                    }
                    active = opp
                    return emitted
                }
                opp.terminalDispositionRecorded = true
                opp.displayedTarget = nil
                opp.typedMatched = ""
                opp.awaitingWordBoundary = false
                active = nil
                emitted.append(.outcome(key: primaryKey, outcome: .diverged, isLate: false))
                return emitted
            }
            for event in events { store.recordTelemetry(event) }
        }

        func recordNextKeyTiming(at uptime: TimeInterval) {
            let event: StoreEvent? = lock.withLock {
                guard var opp = active, !opp.recordedNextKey else { return nil }
                let key = opp.primaryKey ?? SliceKey(language: opp.language, task: opp.task, trigger: opp.trigger,
                                                     source: opp.currentSource, profile: opp.profile, model: opp.model)
                let ev = nextKeyTimingEventLocked(&opp, keyUptime: uptime, key: key)
                active = opp
                return ev
            }
            if let event { store.recordTelemetry(event) }
        }

        func recordAcceptAttempt(correlationID: UInt64) {
            let event: StoreEvent? = lock.withLock {
                guard let opp = active, opp.correlationID == correlationID,
                      opp.hasRecordedPrimaryShow, let primaryKey = opp.primaryKey else { return nil }
                let acceptedKey = SliceKey(language: primaryKey.language, task: primaryKey.task,
                                           trigger: primaryKey.trigger, source: opp.currentSource,
                                           profile: primaryKey.profile, model: primaryKey.model)
                return .acceptAttempt(acceptedKey: acceptedKey)
            }
            if let event { store.recordTelemetry(event) }
        }

        @discardableResult
        func recordAcceptConfirmed(correlationID: UInt64, saved: Int, acceptedUptime: TimeInterval,
                                   v1Language: PredictionUsage.Language?) -> UndoToken? {
            let result: (UndoToken, StoreEvent)? = lock.withLock {
                guard var opp = active, opp.correlationID == correlationID,
                      opp.hasRecordedPrimaryShow, let primaryKey = opp.primaryKey else { return nil }
                let acceptedSource = opp.currentSource == .none ? primaryKey.source : opp.currentSource
                let acceptedKey = SliceKey(language: primaryKey.language, task: primaryKey.task,
                                           trigger: primaryKey.trigger, source: acceptedSource,
                                           profile: primaryKey.profile, model: primaryKey.model)
                opp.terminalDispositionRecorded = true
                opp.displayedTarget = nil
                opp.typedMatched = ""
                opp.awaitingWordBoundary = false
                active = nil
                let token = UndoToken(correlationID: correlationID, primaryKey: primaryKey,
                                      acceptedKey: acceptedKey, saved: saved,
                                      acceptedUptime: acceptedUptime, v1Language: v1Language)
                let event = StoreEvent.acceptConfirmed(correlationID: correlationID, primaryKey: primaryKey,
                                                       acceptedKey: acceptedKey, saved: saved,
                                                       v1Language: v1Language)
                return (token, event)
            }
            guard let (token, event) = result else { return nil }
            store.recordTelemetry(event)
            return token
        }

        func recordAcceptUnconfirmed(correlationID: UInt64) {
            let event: StoreEvent? = lock.withLock {
                guard var opp = active, opp.correlationID == correlationID,
                      opp.hasRecordedPrimaryShow, let primaryKey = opp.primaryKey else { return nil }
                let acceptedSource = opp.currentSource == .none ? primaryKey.source : opp.currentSource
                let acceptedKey = SliceKey(language: primaryKey.language, task: primaryKey.task,
                                           trigger: primaryKey.trigger, source: acceptedSource,
                                           profile: primaryKey.profile, model: primaryKey.model)
                opp.terminalDispositionRecorded = true
                opp.displayedTarget = nil
                opp.typedMatched = ""
                active = nil
                return .acceptUnconfirmed(acceptedKey: acceptedKey)
            }
            if let event { store.recordTelemetry(event) }
        }

        @discardableResult
        func recordUndo(token: UndoToken, undoUptime: TimeInterval) -> Bool {
            guard (0...PredictionUsage.undoWindow).contains(undoUptime - token.acceptedUptime) else {
                return false
            }
            store.recordTelemetry(.undo(correlationID: token.correlationID, acceptedKey: token.acceptedKey,
                                        saved: token.saved, v1Language: token.v1Language))
            return true
        }

        func recordDismissEsc(correlationID: UInt64? = nil) {
            let events: [StoreEvent] = lock.withLock {
                guard let opp = active, correlationID == nil || opp.correlationID == correlationID else { return [] }
                active = nil
                return closeLocked(opp, unshownOutcome: .dismissedEsc, shownOutcome: .dismissedEsc, isLate: false)
            }
            for event in events { store.recordTelemetry(event) }
        }

        func recordUnshownOutcome(_ outcome: Outcome, correlationID: UInt64, isLate: Bool,
                                  language: Language? = nil, source: Source = .none) {
            let events: [StoreEvent] = lock.withLock {
                guard var opp = active, opp.correlationID == correlationID, !opp.hasRecordedPrimaryShow else { return [] }
                if let language { opp.language = language }
                if source != .none { opp.currentSource = source }
                active = nil
                return closeLocked(opp, unshownOutcome: outcome, shownOutcome: nil, isLate: isLate)
            }
            for event in events { store.recordTelemetry(event) }
        }

        /// Focus loss, silence expiry, or ambiguous edit -> unknown (never treated as error/diverged).
        func recordFocusLossOrSilence(correlationID: UInt64? = nil) {
            let events: [StoreEvent] = lock.withLock {
                guard let opp = active, correlationID == nil || opp.correlationID == correlationID else { return [] }
                active = nil
                return closeLocked(opp, unshownOutcome: nil, shownOutcome: .unknown, isLate: false)
            }
            for event in events { store.recordTelemetry(event) }
        }

        /// Discards an in-memory opportunity without recording any outcome (e.g. Keyboop's own preview box or ineligible input).
        func discardActive() {
            lock.withLock { active = nil }
        }

        /// Records physically typed characters in accessible, allowed editable fields
        /// (excludes clipboard paste, dictation, rapid undo, and synthetic keystrokes).
        func recordTypedCharacters(count: Int, language: Language) {
            guard count > 0 else { return }
            store.recordTelemetry(.denominatorChars(language: language, typed: count, accepted: 0, undone: 0))
        }

        /// Records aggregate display stability counters (replacements, late/stale ignored, cancels).
        func recordStability(key: SliceKey, replacements: Int = 0, staleIgnored: Int = 0, cancels: Int = 0) {
            guard replacements > 0 || staleIgnored > 0 || cancels > 0 else { return }
            store.recordTelemetry(.stability(key: key, replacements: replacements, staleIgnored: staleIgnored, cancels: cancels))
        }

        private func nextKeyTimingEventLocked(_ opp: inout Opportunity, keyUptime: TimeInterval,
                                              key: SliceKey) -> StoreEvent? {
            guard !opp.recordedNextKey, let origin = opp.keyUptime else { return nil }
            let ms = (keyUptime - origin) * 1000
            guard ms.isFinite, ms >= 0 else { return nil }
            opp.recordedNextKey = true
            return .nextKeyTiming(key: key, ms: ms)
        }

        private func closeLocked(_ opp: Opportunity, unshownOutcome: Outcome?, shownOutcome: Outcome?,
                                 isLate: Bool) -> [StoreEvent] {
            var events: [StoreEvent] = []
            if opp.hasRecordedPrimaryShow {
                if !opp.terminalDispositionRecorded, let shownOutcome, let primaryKey = opp.primaryKey {
                    events.append(.outcome(key: primaryKey, outcome: shownOutcome, isLate: false))
                }
            } else {
                let key = SliceKey(language: opp.language, task: opp.task, trigger: opp.trigger,
                                   source: opp.currentSource,
                                   profile: opp.profile.routed(language: opp.language, task: opp.task), model: opp.model)
                if opp.pendingManualRequests > 0 {
                    events.append(.manualRequest(key: key, count: opp.pendingManualRequests,
                                                 v1Language: opp.pendingRequestV1Language))
                }
                if let unshownOutcome {
                    events.append(.outcome(key: key, outcome: unshownOutcome, isLate: isLate))
                }
            }
            return events
        }

        private func firstWord(of text: String) -> String {
            let leading = text.prefix(while: { $0 == " " })
            return String(leading + text.dropFirst(leading.count).prefix(while: { !$0.isWhitespace }))
        }
    }
}

// MARK: - Store

final class PredictionUsageStore {
    struct Snapshot {
        let builds: [PredictionUsage.Build]
        let breakdowns: [String: PredictionTelemetry.PeriodBreakdown]
        let telemetryCorrupted: Bool

        func breakdown(for periodID: String) -> PredictionTelemetry.BreakdownStatus {
            if telemetryCorrupted { return .corrupted }
            guard let period = breakdowns[periodID] else { return .unavailable }
            guard let build = builds.first(where: { $0.id == periodID }) else {
                return period.incomplete ? .incomplete(period) : .available(period)
            }
            if period.incomplete || !period.matchesV1(build) {
                return .incomplete(period)
            }
            return .available(period)
        }
    }

    static let changed = Notification.Name("KeyboopPredictionUsageChanged")
    static func appSupportFolderName(
        bundleID: String? = Bundle.main.bundleIdentifier,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> String {
        if bundleID != "ru.keyboop.app.stage46",
           let override = environment["KEYBOOP_DATA_DIR_NAME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !override.isEmpty, !override.contains("/"), !override.contains("..") {
            return override
        }
        guard let bundleID, !bundleID.isEmpty, bundleID != "ru.keyboop.app" else {
            return "Keyboop"
        }
        if bundleID == "ru.keyboop.app.dev" {
            return "Keyboop-Dev"
        }
        let safe = bundleID.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "-", options: .regularExpression)
        return "Keyboop-\(safe)"
    }
    static let shared = PredictionUsageStore(directory: FileManager.default.urls(for: .applicationSupportDirectory,
        in: .userDomainMask)[0].appendingPathComponent(appSupportFolderName(), isDirectory: true))
    static let filename = "prediction-usage-v1.json"
    static let breakdownFilename = "prediction-telemetry-v1.json"
    let directory: URL
    let build: PredictionUsage.Build
    private let defaults: UserDefaults
    private let environment: [String: String]
    private let configOverride: PredictionTelemetry.ExperimentConfigSnapshot?
    // Serialize the read / period selection / two-file update across reopened stores.
    private static let writer = DispatchQueue(label: "ru.keyboop.prediction-usage", qos: .utility)
    private var queue: DispatchQueue { Self.writer }
    private var acceptanceRun: [PredictionUsage.Language: String] = [:]  // queue only
    private var correlationPeriod: [UInt64: String] = [:]                // queue only
    private var telemetryWriteFaulted = false                            // queue only
    // Test hook to simulate a process crash between the v1 write and the telemetry write.
    var simulateCrashBeforeTelemetryWrite = false

    init(directory: URL, build: PredictionUsage.Build = .current,
         defaults: UserDefaults = .standard,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         config: PredictionTelemetry.ExperimentConfigSnapshot? = nil) {
        self.directory = directory
        self.build = build
        self.defaults = defaults
        self.environment = environment
        self.configOverride = config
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

    static func readTelemetry(_ url: URL) throws -> PredictionTelemetry.Archive {
        do {
            let archive = try JSONDecoder().decode(PredictionTelemetry.Archive.self, from: Data(contentsOf: url))
            guard archive.valid else { throw CocoaError(.fileReadCorruptFile) }
            return archive
        } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoSuchFileError {
            return PredictionTelemetry.Archive()
        }
    }

    func load(_ completion: @escaping (Result<[PredictionUsage.Build], Error>) -> Void) {
        queue.async {
            let result = Result { try Self.read(self.directory.appendingPathComponent(Self.filename)) }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func loadSnapshot(_ completion: @escaping (Result<Snapshot, Error>) -> Void) {
        queue.async {
            let result = Result<Snapshot, Error> {
                let builds = try Self.read(self.directory.appendingPathComponent(Self.filename))
                var breakdowns: [String: PredictionTelemetry.PeriodBreakdown] = [:]
                var corrupted = false
                do {
                    let archive = try Self.readTelemetry(self.directory.appendingPathComponent(Self.breakdownFilename))
                    for period in archive.periods {
                        breakdowns[period.periodID] = period
                    }
                } catch {
                    corrupted = true
                }
                return Snapshot(builds: builds, breakdowns: breakdowns, telemetryCorrupted: corrupted)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    func active(in rows: [PredictionUsage.Build]) -> PredictionUsage.Build {
        rows.first { $0.binary == build.id } ?? build
    }

    func beginMeasurement(_ completion: @escaping (Bool) -> Void) {
        queue.async {
            let started: Bool
            var newPeriodID: String?
            do {
                started = try self.update { rows in
                    let live = self.active(in: rows)
                    guard live.hasShows, live.number < Int.max else { return false }
                    let id = "\(self.build.id)#\(live.number + 1)"
                    guard !rows.contains(where: { $0.id == id }) else { return false }
                    rows.insert(.init(id: id, version: self.build.version), at: 0)
                    newPeriodID = id
                    return true
                }
            } catch {
                started = false
            }
            if started, let periodID = newPeriodID {
                self.registerTelemetryPeriod(periodID)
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

    private func currentExperimentConfig() -> PredictionTelemetry.ExperimentConfigSnapshot {
        configOverride ?? PredictionTelemetry.ExperimentConfigSnapshot.resolve(defaults: defaults, environment: environment)
    }

    /// Keep separate periods when the effective experiment config changes for the same binary.
    private func periodForCurrentConfig(_ config: PredictionTelemetry.ExperimentConfigSnapshot) -> String? {
        let rows: [PredictionUsage.Build]
        do {
            rows = try Self.read(directory.appendingPathComponent(Self.filename))
        } catch {
            return nil
        }
        let activeID = active(in: rows).id
        let archive: PredictionTelemetry.Archive
        do {
            archive = try Self.readTelemetry(directory.appendingPathComponent(Self.breakdownFilename))
        } catch {
            return activeID
        }
        guard let existing = archive.periods.first(where: { $0.periodID == activeID }) else {
            return activeID
        }
        guard existing.experimentConfig != config else { return activeID }
        var nextID: String?
        do {
            _ = try update { rows in
                let live = self.active(in: rows)
                guard live.number < Int.max else { return false }
                var number = live.number + 1
                var candidate = "\(self.build.id)#\(number)"
                while rows.contains(where: { $0.id == candidate }) {
                    guard number < Int.max else { return false }
                    number += 1
                    candidate = "\(self.build.id)#\(number)"
                }
                rows.insert(.init(id: candidate, version: self.build.version), at: 0)
                nextID = candidate
                return true
            }
        } catch {
            return activeID
        }
        return nextID ?? activeID
    }

    /// Writes v1 aggregate (when applicable) and versioned telemetry breakdown off the input thread.
    /// Any error in telemetry is isolated and never disrupts typing or v1 usage storage.
    func recordTelemetry(_ event: PredictionTelemetry.StoreEvent) {
        let config = currentExperimentConfig()
        queue.async {
            var isUndo = false
            if case .undo = event { isUndo = true }
            let preferredPeriodID = isUndo ? nil : self.periodForCurrentConfig(config)
            let periodID = self.applyV1ForTelemetry(event, preferredPeriodID: preferredPeriodID)
            if self.simulateCrashBeforeTelemetryWrite {
                self.telemetryWriteFaulted = true
                DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
                return
            }
            guard let periodID else {
                DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
                return
            }
            do {
                _ = try self.updateTelemetry { archive in
                    var index = archive.periods.firstIndex(where: { $0.periodID == periodID })
                    if index == nil {
                        var period = PredictionTelemetry.PeriodBreakdown(periodID: periodID, version: self.build.version)
                        period.experimentConfig = config
                        archive.periods.insert(period, at: 0)
                        index = 0
                    }
                    guard let idx = index else { return false }
                    if self.telemetryWriteFaulted {
                        archive.periods[idx].incomplete = true
                    }
                    if archive.periods[idx].experimentConfig == nil && !isUndo {
                        archive.periods[idx].experimentConfig = config
                    }
                    self.applyTelemetryEvent(event, to: &archive.periods[idx])
                    return true
                }
            } catch {
                self.telemetryWriteFaulted = true
                NSLog("Keyboop: could not update prediction telemetry (%ld)", (error as NSError).code)
            }
            DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
        }
    }

    private func registerTelemetryPeriod(_ periodID: String) {
        guard !simulateCrashBeforeTelemetryWrite else {
            telemetryWriteFaulted = true
            return
        }
        let config = currentExperimentConfig()
        do {
            _ = try updateTelemetry { archive in
                guard !archive.periods.contains(where: { $0.periodID == periodID }) else { return false }
                var period = PredictionTelemetry.PeriodBreakdown(periodID: periodID, version: self.build.version)
                period.experimentConfig = config
                archive.periods.insert(period, at: 0)
                return true
            }
        } catch {
            telemetryWriteFaulted = true
            NSLog("Keyboop: could not register telemetry period (%ld)", (error as NSError).code)
        }
    }

    private func applyV1ForTelemetry(_ event: PredictionTelemetry.StoreEvent,
                                     preferredPeriodID: String? = nil) -> String? {
        var v1Events: [(PredictionUsage.Event, PredictionUsage.Language)] = []
        var correlationToRemember: UInt64?
        var correlationForUndo: UInt64?

        switch event {
        case let .primaryShow(_, _, keyToFirstShowMS, _, pendingRequests, v1Language):
            if let lang = v1Language {
                v1Events.append((.shown(latencyMS: keyToFirstShowMS), lang))
                for _ in 0..<pendingRequests { v1Events.append((.requested, lang)) }
            }
        case let .manualRequest(_, count, v1Language):
            if let lang = v1Language, count > 0 {
                for _ in 0..<count { v1Events.append((.requested, lang)) }
            }
        case let .cycled(_, v1Language):
            if let lang = v1Language { v1Events.append((.cycled, lang)) }
        case let .acceptConfirmed(correlationID, _, _, saved, v1Language):
            correlationToRemember = correlationID
            if let lang = v1Language { v1Events.append((.accepted(saved: saved), lang)) }
        case let .undo(correlationID, _, saved, v1Language):
            correlationForUndo = correlationID
            if let lang = v1Language { v1Events.append((.undone(saved: saved), lang)) }
        case .acceptAttempt, .acceptUnconfirmed, .outcome, .nextKeyTiming, .denominatorChars, .stability:
            break
        }

        if let undoID = correlationForUndo {
            let targetPeriod = correlationPeriod.removeValue(forKey: undoID)
            if !v1Events.isEmpty {
                do {
                    var resolvedPeriod: String?
                    _ = try update { rows in
                        let (_, lang) = v1Events[0]
                        if let preferred = targetPeriod ?? self.acceptanceRun[lang],
                           let idx = rows.firstIndex(where: { $0.id == preferred }) {
                            for (ev, l) in v1Events { rows[idx][l].record(ev) }
                            resolvedPeriod = rows[idx].id
                            return true
                        }
                        let idx = rows.firstIndex { $0.binary == self.build.id }
                        var live = idx.map { rows.remove(at: $0) } ?? self.build
                        for (ev, l) in v1Events { live[l].record(ev) }
                        resolvedPeriod = live.id
                        rows.insert(live, at: 0)
                        return true
                    }
                    if let (_, lang) = v1Events.first { acceptanceRun[lang] = nil }
                    return targetPeriod ?? resolvedPeriod
                } catch {
                    NSLog("Keyboop: could not update prediction usage (%ld)", (error as NSError).code)
                    return targetPeriod
                }
            }
            return targetPeriod ?? currentActivePeriodID()
        }

        if v1Events.isEmpty {
            let activeID = preferredPeriodID ?? currentActivePeriodID()
            if let id = correlationToRemember, let activeID {
                rememberCorrelation(id, periodID: activeID)
            }
            return activeID
        }

        do {
            var targetID: String?
            _ = try update { rows in
                let idx: Int?
                if let preferred = preferredPeriodID {
                    idx = rows.firstIndex(where: { $0.id == preferred })
                        ?? rows.firstIndex { $0.binary == self.build.id }
                } else {
                    idx = rows.firstIndex { $0.binary == self.build.id }
                }
                var live = idx.map { rows.remove(at: $0) } ?? self.build
                for (ev, lang) in v1Events { live[lang].record(ev) }
                targetID = live.id
                rows.insert(live, at: 0)
                return true
            }
            if let targetID {
                if let id = correlationToRemember { rememberCorrelation(id, periodID: targetID) }
                for (ev, lang) in v1Events {
                    if case .accepted = ev { acceptanceRun[lang] = targetID }
                }
            }
            return targetID
        } catch {
            NSLog("Keyboop: could not update prediction usage (%ld)", (error as NSError).code)
            return currentActivePeriodID()
        }
    }

    private func rememberCorrelation(_ id: UInt64, periodID: String) {
        if correlationPeriod.count >= 64 {
            correlationPeriod.removeAll(keepingCapacity: true)
        }
        correlationPeriod[id] = periodID
    }

    private func currentActivePeriodID() -> String? {
        do {
            let rows = try Self.read(directory.appendingPathComponent(Self.filename))
            return active(in: rows).id
        } catch {
            return build.id
        }
    }

    private func applyTelemetryEvent(_ event: PredictionTelemetry.StoreEvent,
                                     to period: inout PredictionTelemetry.PeriodBreakdown) {
        func applyV1(_ v1Event: PredictionUsage.Event, language: PredictionUsage.Language?) {
            guard let language else { return }
            if language == .ru { period.v1RU.apply(v1Event) }
            else { period.v1EN.apply(v1Event) }
        }

        switch event {
        case let .primaryShow(key, multiSourceAgreed, keyToFirstShowMS, computeToReadyMS, pendingRequests, v1Language):
            period.mutateSlice(key) { metrics in
                metrics.shown += 1
                if multiSourceAgreed { metrics.multiSourceAgreed += 1 }
                metrics.requests += pendingRequests
                metrics.recordOutcome(.shown)
                metrics.timingOpportunities += 1
                metrics.keyToFirstShow.record(keyToFirstShowMS)
                metrics.computeToReady.record(computeToReadyMS)
            }
            applyV1(.shown(latencyMS: keyToFirstShowMS), language: v1Language)
            for _ in 0..<pendingRequests { applyV1(.requested, language: v1Language) }

        case let .manualRequest(key, count, v1Language):
            guard count > 0 else { return }
            period.mutateSlice(key) { metrics in
                metrics.requests += count
            }
            for _ in 0..<count { applyV1(.requested, language: v1Language) }

        case let .cycled(primaryKey, v1Language):
            period.mutateSlice(primaryKey) { metrics in
                metrics.cycles += 1
            }
            applyV1(.cycled, language: v1Language)

        case let .acceptAttempt(acceptedKey):
            period.mutateSlice(acceptedKey) { metrics in
                metrics.acceptAttempts += 1
            }

        case let .acceptConfirmed(_, primaryKey, acceptedKey, saved, v1Language):
            if primaryKey == acceptedKey {
                period.mutateSlice(primaryKey) { metrics in
                    metrics.acceptedAsPrimary += 1
                    metrics.saved += saved
                }
            } else {
                period.mutateSlice(primaryKey) { metrics in
                    metrics.switchedAwayAccepted += 1
                }
                period.mutateSlice(acceptedKey) { metrics in
                    metrics.acceptedAsAlternate += 1
                    metrics.saved += saved
                }
                period.recordCrossSourceAccept(primary: primaryKey.source, accepted: acceptedKey.source)
            }
            period.addDenominator(language: acceptedKey.language, accepted: saved + 1)
            applyV1(.accepted(saved: saved), language: v1Language)

        case let .acceptUnconfirmed(acceptedKey):
            period.mutateSlice(acceptedKey) { metrics in
                metrics.unconfirmedAccepts += 1
            }

        case let .undo(_, acceptedKey, saved, v1Language):
            period.mutateSlice(acceptedKey) { metrics in
                metrics.undone += 1
                metrics.saved -= saved
            }
            period.addDenominator(language: acceptedKey.language, undone: saved + 1)
            applyV1(.undone(saved: saved), language: v1Language)

        case let .outcome(key, outcome, isLate):
            period.mutateSlice(key) { metrics in
                metrics.recordOutcome(outcome)
                if isLate {
                    metrics.late += 1
                    metrics.timingOpportunities += 1
                }
            }

        case let .nextKeyTiming(key, ms):
            period.mutateSlice(key) { metrics in
                metrics.timeToNextKey.record(ms)
            }

        case let .denominatorChars(language, typed, accepted, undone):
            period.addDenominator(language: language, typed: typed, accepted: accepted, undone: undone)

        case let .stability(key, replacements, staleIgnored, cancels):
            period.mutateSlice(key) { metrics in
                if replacements > 0 { metrics.replacements = (metrics.replacements ?? 0) + replacements }
                if staleIgnored > 0 { metrics.staleIgnored = (metrics.staleIgnored ?? 0) + staleIgnored }
                if cancels > 0 { metrics.cancels = (metrics.cancels ?? 0) + cancels }
            }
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

    private func updateTelemetry(_ edit: (inout PredictionTelemetry.Archive) -> Bool) throws -> Bool {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lock = open(directory.appendingPathComponent(".prediction-telemetry.lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(lock) }
        while flock(lock, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        let url = directory.appendingPathComponent(Self.breakdownFilename)
        var archive = try Self.readTelemetry(url)
        guard edit(&archive) else { return false }
        try JSONEncoder().encode(archive).write(to: url, options: .atomic)
        return true
    }
}
