import Foundation

func number(_ n: Double?) -> String {
    n.map { String(format: "%.1f", $0) } ?? "-"
}

func milliseconds(_ n: Double?) -> String {
    n.map { String(format: "%.3f", $0) } ?? "-"
}

do {
    enum Mode: String { case pipeline = "--pipeline", compare = "--compare-completion", confidence = "--tune-confidence" }
    var args = Array(CommandLine.arguments.dropFirst())
    let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    if args.first == "--compare-gaps" {
        guard args.count == 1 || (args.count == 2 && !args[1].hasPrefix("--")) else {
            throw NSError(domain: "KeyboopEvaluation", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Expected --compare-gaps [traces.json]"])
        }
        let file = args.count == 2 ? args[1] : "Tests/PredictionEval/gap_holdout.json"
        try GapEvaluation.report(traces: URL(fileURLWithPath: file), resources: resources)
        exit(0)
    }
    if args.first == "--usage" {
        guard args.count <= 2 else {
            throw NSError(domain: "KeyboopEvaluation", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Expected --usage [report.json]"])
        }
        let url = args.count == 2 ? URL(fileURLWithPath: args[1])
            : PredictionUsageStore.shared.directory.appendingPathComponent(PredictionUsageStore.filename)
        if args.count == 2, !FileManager.default.fileExists(atPath: url.path) { throw CocoaError(.fileNoSuchFile) }
        let builds = try PredictionUsageStore.read(url)
        print("version\tbuild\tlanguage\tshown\taccepted\taccepted_%\tundone\tsaved_keys\ttimed_shows\tmean_key_to_show_ms"
              + "\trequests\tcycles\tnet_saved_keys\tnet_keys_per_100\tundo_%\tp95_key_to_show_ms")
        for build in builds {
            for language in PredictionUsage.Language.allCases {
                let c = build[language]
                let p95 = c.p95MS.map { $0 > PredictionUsage.Counts.maxLatencyMS
                    ? ">\(PredictionUsage.Counts.maxLatencyMS)" : String($0) } ?? "-"
                let fields = [build.version, build.id, language.rawValue, String(c.shown), String(c.accepted),
                              number(c.acceptancePercent), String(c.undone), String(c.saved), String(c.timed),
                              milliseconds(c.meanMS), String(c.requests ?? 0), String(c.cycles ?? 0),
                              String(c.netSaved), number(c.netPerHundred), number(c.undoPercent), p95]
                print(fields.joined(separator: "\t"))
            }
        }
        let telemetryURL = url.deletingLastPathComponent().appendingPathComponent(PredictionUsageStore.breakdownFilename)
        if FileManager.default.fileExists(atPath: telemetryURL.path) {
            print("")
            print("period\tstatus\tprofile\tmodel\tlanguage\ttask\ttrigger\tsource\tshown\tmulti_source_agreed"
                  + "\taccepted_primary\taccepted_alt\tswitched_away\tunconfirmed\tundone\tsaved_keys\tnet_saved_keys"
                  + "\tkey_show_p50_ms\tkey_show_p95_ms\tkey_show_p99_ms\tcompute_p95_ms\tnext_key_p50_ms\tlate_%"
                  + "\tno_candidate\tlow_confidence\ttimed_out\tmodel_not_ready\ttyping_cancelled\tno_room"
                  + "\tdismissed_esc\tmanual_match\tdiverged\tunknown")
            do {
                let archive = try PredictionUsageStore.readTelemetry(telemetryURL)
                let byID = Dictionary(uniqueKeysWithValues: archive.periods.map { ($0.periodID, $0) })
                let snapshot = PredictionUsageStore.Snapshot(builds: builds, breakdowns: byID, telemetryCorrupted: false)
                func fmtMS(_ ms: Int?) -> String {
                    ms.map { $0 > PredictionTelemetry.LatencyHistogram.maxMS
                        ? ">\(PredictionTelemetry.LatencyHistogram.maxMS)" : String($0) } ?? "-"
                }
                for build in builds {
                    switch snapshot.breakdown(for: build.id) {
                    case .unavailable:
                        print("\(build.id)\tunavailable\t-\t-\t-\t-\t-\t-\t0\t0\t0\t0\t0\t0\t0\t0\t0\t-\t-\t-\t-\t-\t-\t0\t0\t0\t0\t0\t0\t0\t0\t0\t0")
                    case .corrupted:
                        print("\(build.id)\tcorrupted\t-\t-\t-\t-\t-\t-\t0\t0\t0\t0\t0\t0\t0\t0\t0\t-\t-\t-\t-\t-\t-\t0\t0\t0\t0\t0\t0\t0\t0\t0\t0")
                    case let .available(period), let .incomplete(period):
                        let statusLabel: String
                        if case .incomplete = snapshot.breakdown(for: build.id) { statusLabel = "incomplete" }
                        else { statusLabel = "available" }
                        for entry in period.slices {
                            let k = entry.key
                            let m = entry.metrics
                            let row = [
                                build.id, statusLabel, k.profile.rawValue, k.model.rawValue,
                                k.language.rawValue, k.task.rawValue, k.trigger.rawValue, k.source.rawValue,
                                String(m.shown), String(m.multiSourceAgreed),
                                String(m.acceptedAsPrimary), String(m.acceptedAsAlternate), String(m.switchedAwayAccepted),
                                String(m.unconfirmedAccepts), String(m.undone), String(m.saved), String(m.netSaved),
                                fmtMS(m.keyToFirstShow.p50MS), fmtMS(m.keyToFirstShow.p95MS), fmtMS(m.keyToFirstShow.p99MS),
                                fmtMS(m.computeToReady.p95MS), fmtMS(m.timeToNextKey.p50MS), number(m.latePercent),
                                String(m.outcome(.noCandidate)), String(m.outcome(.lowConfidence)),
                                String(m.outcome(.timedOut)), String(m.outcome(.modelNotReady)),
                                String(m.outcome(.typingCancelled)), String(m.outcome(.noRoom)),
                                String(m.outcome(.dismissedEsc)), String(m.outcome(.manualTypedMatch)),
                                String(m.outcome(.diverged)), String(m.outcome(.unknown))
                            ]
                            print(row.joined(separator: "\t"))
                        }
                    }
                }
            } catch {
                print("-\tcorrupted\t-\t-\t-\t-\t-\t-\t0\t0\t0\t0\t0\t0\t0\t0\t0\t-\t-\t-\t-\t-\t-\t0\t0\t0\t0\t0\t0\t0\t0\t0\t0")
            }
        }
        exit(0)
    }
    let mode = args.first.flatMap(Mode.init(rawValue:))
    if mode != nil { args.removeFirst() }
    var baseURL: URL?
    var tracesURL: URL?
    var completionCandidates: [URL] = []
    var pipelineCandidate: URL?
    var infillTraces: URL?
    var holdout: URL?
    var confidence: PredictiveLocalModel.Confidence = .qwen3
    let usage = "Expected --dictionary, --port <number>, --pipeline [--port <number>] [--completion-data <candidate.json>] [--infill <traces.json>], "
        + "--compare-completion <traces.json> <candidate.json>..., or --tune-confidence <holdout.json> --port <number> [--completion-data <candidate.json>]. Model runs accept --confidence <qwen3|baseline>."
    func invalidArguments() -> NSError {
        NSError(domain: "KeyboopEvaluation", code: 1, userInfo: [NSLocalizedDescriptionKey: usage])
    }
    if mode == .compare {
        guard args.count >= 2 else { throw invalidArguments() }
        tracesURL = URL(fileURLWithPath: args[0])
        completionCandidates = args.dropFirst().map { URL(fileURLWithPath: $0) }
    } else {
        if mode == .confidence {
            guard let path = args.first, !path.hasPrefix("--") else { throw invalidArguments() }
            holdout = URL(fileURLWithPath: path)
            args.removeFirst()
        } else if mode == nil, args == ["--dictionary"] {
            args = []
        }
        var options = Set<String>()
        var remaining = args[...]
        while let option = remaining.popFirst() {
            guard options.insert(option).inserted, let value = remaining.popFirst(), !value.hasPrefix("--") else {
                throw invalidArguments()
            }
            switch option {
            case "--port":
                guard let port = Int(value), (1...65535).contains(port) else { throw invalidArguments() }
                baseURL = URL(string: "http://127.0.0.1:\(port)")
            case "--infill" where mode == .pipeline:
                infillTraces = URL(fileURLWithPath: value)
            case "--completion-data" where mode == .pipeline || mode == .confidence:
                pipelineCandidate = URL(fileURLWithPath: value)
            case "--confidence" where mode != .confidence && (value == "qwen3" || value == "baseline"):
                confidence = value == "qwen3" ? .qwen3 : .baseline
            default:
                throw invalidArguments()
            }
        }
        if mode == .confidence && baseURL == nil { throw invalidArguments() }
    }
    let header = "mode\tgroup\tcases\tshown\thit_%\tprecision_%\twrong_shows\tpotential_saved_keys\tfirst_p50_ms\tfirst_p95_ms\tmodeled_key_p95_ms\tinterrupted\terrors\tlookup_p95_ms"
    let sourceHeader = "\tnegative_cases\tnegative_shows\tmisses\tdictionary_shows\tmodel_shows\thistory_shows\tmodel_p95_ms"
    let includeSourceMetrics = mode != nil
    print(includeSourceMetrics ? header + sourceHeader : header)
    let edges = URL(fileURLWithPath: "Tests/PredictionEval/pipeline_traces.json")
    let apiKey = ProcessInfo.processInfo.environment["KEYBOOP_EVAL_API_KEY"]
    func report(_ summaries: [PredictionComparison.Summary]) {
        for s in summaries {
            let recall = s.cases > 0 ? 100 * Double(s.correct) / Double(s.cases) : nil
            let precision = s.shown > 0 ? 100 * Double(s.correct) / Double(s.shown) : nil
            var values = [s.mode, s.group, String(s.cases), String(s.shown), number(recall), number(precision),
                          String(s.shown - s.correct), String(s.savedKeys), milliseconds(s.firstP50MS),
                          milliseconds(s.firstP95MS), milliseconds(s.modeledKeyP95MS), String(s.interrupted),
                          String(s.errors), milliseconds(s.lookupP95MS)]
            if includeSourceMetrics {
                values += [String(s.negativeCases), String(s.negativeShows), String(s.misses),
                           String(s.dictionaryShows), String(s.modelShows), String(s.historyShows), milliseconds(s.modelP95MS)]
            }
            print(values.joined(separator: "\t"))
        }
    }
    let comparison = PredictionComparison()
    if let holdout, let baseURL {
        try comparison.compareConfidence(resources: resources, edgesURL: edges, holdoutURL: holdout, baseURL: baseURL,
                                         apiKey: apiKey, completionData: pipelineCandidate, report: report)
    } else if mode == .pipeline {
        try comparison.comparePipeline(resources: resources, edgesURL: edges, baseURL: baseURL, apiKey: apiKey,
                                       completionData: pipelineCandidate, confidence: confidence, report: report)
        if let infillTraces {
            try comparison.compareInfill(tracesURL: infillTraces, baseURL: baseURL, apiKey: apiKey, report: report)
        }
    } else {
        _ = try comparison.compare(resources: resources, baseURL: baseURL, apiKey: apiKey,
                                   tracesURL: tracesURL, completionCandidates: completionCandidates,
                                   confidence: confidence, report: report)
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exit(1)
}
