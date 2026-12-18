import Foundation

func number(_ n: Double?) -> String {
    n.map { String(format: "%.1f", $0) } ?? "-"
}

func milliseconds(_ n: Double?) -> String {
    n.map { String(format: "%.3f", $0) } ?? "-"
}

// Probe the same grammar, prefix replay and token spans as the app. Only the first
// usable event is scored. Lower the gate solely to observe rejected candidates too.
private func scoreCalibration(modelID: String, port: Int, apiKey: String) throws {
    let file = URL(fileURLWithPath: "Tests/PredictionEval/datasets/v2/calibration.json")
    let dataset = try JSONDecoder().decode(V2Dataset.self, from: Data(contentsOf: file))
    guard !dataset.sealed, dataset.split == "calibration" else { throw CocoaError(.fileReadCorruptFile) }
    let model = PredictiveLocalModel()
    let endpoint = URL(string: "http://127.0.0.1:\(port)")!
    var rows: [[String: Any]] = []
    for pos in dataset.positions where pos.isPositive && pos.fieldContext?.blocksPrediction != true {
        let completing = pos.task == .completion
        let before = PredictiveLocalModel.stableContext(pos.leftContext, caretPosition: pos.leftContext.utf16.count)
        let word = completing ? pos.prefix : String(before.dropLast().reversed().prefix(while: \.isLetter).reversed())
        let deadline = DispatchTime.now() + .milliseconds(PredictionDecision.modelBudgetMS)
        let request = WordCompletionRequest()
        let lock = NSLock()
        let done = DispatchSemaphore(value: 0)
        var sample: (String, PredictiveLocalModel.TokenMetrics)?
        model.predictScored(before: before, contextWord: word, completing: completing, endpoint: endpoint,
                            apiKey: apiKey, request: request, deadline: deadline,
                            confidence: .init(completion: 1e-12, nextWord: 1e-12)) { event in
            lock.withLock {
                switch event {
                case let .partial(s, m), let .finished(.some(s), .some(m)):
                    if sample == nil { sample = (s, m) }
                default: break
                }
            }
            if case .partial = event { return }
            done.signal()
        }
        _ = done.wait(timeout: deadline)
        request.cancel()
        var row: [String: Any] = ["id": pos.id, "task": pos.task.rawValue, "language": pos.language]
        if let (phrase, m) = lock.withLock({ sample }) {
            let first = phrase.split(separator: " ").first.map(String.init)
            let score = PredictionRanker.ModelScore.calibrated(
                meanLogProb: m.meanLogProb, firstContentTokenProb: m.firstContentTokenProb,
                minTokenProb: m.minTokenProb, tokenCount: m.tokenCount, marginOverSecond: m.marginOverSecond,
                modelID: modelID, task: completing ? .completion : .nextWord)
            row["exact"] = first == pos.expected
            row["mean_logprob"] = m.meanLogProb
            row["length_normalized_prob"] = m.lengthNormalizedProb
            row["first_content_token_prob"] = m.firstContentTokenProb
            row["min_token_prob"] = m.minTokenProb
            row["ranker_score"] = score.calibratedProbability
        }
        rows.append(row)
    }
    FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]))
}

do {
    if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--score-calibration",
       let port = Int(CommandLine.arguments[2]), (1...65535).contains(port),
       let key = ProcessInfo.processInfo.environment["KEYBOOP_EVAL_API_KEY"], !key.isEmpty {
        try scoreCalibration(modelID: CommandLine.arguments[3], port: port, apiKey: key)
        exit(0)
    }
    enum Mode: String { case pipeline = "--pipeline", compare = "--compare-completion", confidence = "--tune-confidence" }
    var args = Array(CommandLine.arguments.dropFirst())
    let resources = URL(fileURLWithPath: "Sources/Keyboop/Resources")
    if args.first == "--v2-eval" {
        var remaining = Array(args.dropFirst())
        let allowedSpeeds = V2Speed.allCases.map(\.rawValue).joined(separator: "|")
        let allowedPolicies = V2Policy.allCases.map(\.rawValue).joined(separator: "|")
        let v2Usage = "Expected --v2-eval <dataset.json> [--speed \(allowedSpeeds)] "
            + "[--policy \(allowedPolicies)] "
            + "[--port <number>] [--model-id <id>] [--confidence qwen3|baseline] "
            + "[--pool-limit 3|5|8] [--no-morphology] [--no-corroboration] [--no-context-support] "
            + "[--no-frequency] [--no-history] [--no-model] [--no-utility] "
            + "[--[ru-|en-]min-share <Double>] [--[ru-|en-]min-margin <Double>] [--[ru-|en-]min-total <Int>] "
            + "[--[ru-|en-]min-next-len <Int>] [--[ru-|en-]min-comp-suffix <Int>] [--[ru-|en-]min-comp-lead <Double>] "
            + "[--[ru-|en-][no-]allow-one-word] [--[ru-|en-][no-]allow-legacy-two-word] [--[ru-|en-][no-]trust-manual] "
            + "[--json-out <path>] [--positions-out <path>] [--allow-sealed-holdout]"
        guard let datasetPath = remaining.first, !datasetPath.hasPrefix("--") else {
            throw NSError(domain: "KeyboopEvaluation", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: v2Usage])
        }
        remaining.removeFirst()
        var speed: V2Speed = .ideal
        var policyConfig = V2PolicyConfig(mode: .baseline)
        var v2BaseURL: URL?
        var v2ConfidenceOverride: PredictiveLocalModel.Confidence? = nil
        var jsonOut: URL?
        var positionsOut: URL?
        var allowSealedHoldout = false
        var idx = 0

        func nextDouble(_ opt: String) throws -> Double {
            guard idx < remaining.count, let v = Double(remaining[idx]), v.isFinite else {
                throw NSError(domain: "KeyboopEvaluation", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Expected numeric Double after \(opt)"])
            }
            idx += 1
            return v
        }
        func nextInt(_ opt: String) throws -> Int {
            guard idx < remaining.count, let v = Int(remaining[idx]) else {
                throw NSError(domain: "KeyboopEvaluation", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: "Expected integer after \(opt)"])
            }
            idx += 1
            return v
        }
        func parseOverride(_ opt: String, _ target: inout V2PolicyOverrides) throws -> Bool {
            switch opt {
            case "min-share": target.minNextWordPublishedShare = try nextDouble("--" + opt)
            case "min-margin": target.minNextWordRelativeMargin = try nextDouble("--" + opt)
            case "min-total": target.minNextWordTotalFrequency = try nextInt("--" + opt)
            case "min-next-len": target.minNextWordLength = try nextInt("--" + opt)
            case "min-comp-suffix": target.minCompletionSuffixLength = try nextInt("--" + opt)
            case "min-comp-lead": target.minCompletionLeadRatio = try nextDouble("--" + opt)
            case "allow-one-word": target.allowUncorroboratedOneWordNextWord = true
            case "no-allow-one-word": target.allowUncorroboratedOneWordNextWord = false
            case "allow-legacy-two-word": target.allowLegacyTwoWordNextWord = true
            case "no-allow-legacy-two-word": target.allowLegacyTwoWordNextWord = false
            case "trust-manual": target.trustManualPhrases = true
            case "no-trust-manual": target.trustManualPhrases = false
            case "pool-limit":
                let k = try nextInt("--" + opt)
                guard (1...16).contains(k) else {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Invalid --pool-limit value: \(k)"])
                }
                target.poolLimit = k
            case "no-morphology": target.enableMorphology = false
            case "morphology": target.enableMorphology = true
            case "no-corroboration": target.enableMultiSourceCorroboration = false
            case "corroboration": target.enableMultiSourceCorroboration = true
            case "no-context-support": target.enableContextSupport = false
            case "context-support": target.enableContextSupport = true
            case "no-frequency": target.enableFrequency = false
            case "frequency": target.enableFrequency = true
            case "no-history": target.enableHistory = false
            case "history": target.enableHistory = true
            case "no-model": target.enableCalibratedModel = false
            case "model": target.enableCalibratedModel = true
            case "no-utility": target.enableUtilityGating = false
            case "utility": target.enableUtilityGating = true
            case "no-exact-dominance": target.preserveExactWordDominanceRule = false
            case "exact-dominance": target.preserveExactWordDominanceRule = true
            case "w-context": target.wContextSupport = try nextDouble("--" + opt)
            case "w-frequency": target.wFrequency = try nextDouble("--" + opt)
            case "w-morphology": target.wMorphology = try nextDouble("--" + opt)
            case "w-corroboration": target.wMultiSourceCorroboration = try nextDouble("--" + opt)
            case "w-history": target.wHistory = try nextDouble("--" + opt)
            case "w-model": target.wCalibratedModel = try nextDouble("--" + opt)
            case "min-leader-quality": target.minLeaderQualityScore = try nextDouble("--" + opt)
            case "min-nw-evidence": target.minNextWordPredictiveEvidence = try nextDouble("--" + opt)
            case "min-leader-margin": target.minLeaderMargin = try nextDouble("--" + opt)
            case "min-comp-margin": target.minCompletionLeaderMargin = try nextDouble("--" + opt)
            case "wrong-show-penalty": target.wrongShowPenalty = try nextDouble("--" + opt)
            case "include-trailing-space": target.includeTrailingSpaceInSavings = true
            case "no-include-trailing-space": target.includeTrailingSpaceInSavings = false
            case "quality-norm": target.qualityNormalization = try nextDouble("--" + opt)
            case "margin-norm": target.marginNormalization = try nextDouble("--" + opt)
            default: return false
            }
            return true
        }

        while idx < remaining.count {
            let opt = remaining[idx]
            idx += 1
            switch opt {
            case "--allow-sealed-holdout":
                allowSealedHoldout = true
            case "--speed":
                guard idx < remaining.count, let parsed = V2Speed(rawValue: remaining[idx]) else {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Invalid --speed value; expected \(allowedSpeeds)"])
                }
                speed = parsed
                idx += 1
            case "--pilot-safety":
                policyConfig.pilotSafety = true
            case "--policy":
                guard idx < remaining.count, let parsed = V2Policy(rawValue: remaining[idx]) else {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Invalid --policy value; expected \(allowedPolicies)"])
                }
                policyConfig.mode = parsed
                idx += 1
            case "--port":
                let port = try nextInt(opt)
                guard (1...65535).contains(port) else {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Invalid --port value: \(port)"])
                }
                v2BaseURL = URL(string: "http://127.0.0.1:\(port)")
            case "--model-id":
                guard idx < remaining.count, !remaining[idx].hasPrefix("--") else {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Expected model ID after --model-id"])
                }
                policyConfig.modelID = remaining[idx]
                idx += 1
            case "--confidence":
                guard idx < remaining.count, (remaining[idx] == "qwen3" || remaining[idx] == "baseline") else {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Invalid --confidence value; expected qwen3|baseline"])
                }
                v2ConfidenceOverride = remaining[idx] == "qwen3" ? .qwen3 : .baseline
                idx += 1
            case "--json-out":
                guard idx < remaining.count, !remaining[idx].hasPrefix("--") else {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Expected path after --json-out"])
                }
                jsonOut = URL(fileURLWithPath: remaining[idx])
                idx += 1
            case "--positions-out":
                guard idx < remaining.count, !remaining[idx].hasPrefix("--") else {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Expected path after --positions-out"])
                }
                positionsOut = URL(fileURLWithPath: remaining[idx])
                idx += 1
            default:
                var handled = false
                if opt.hasPrefix("--ru-") {
                    handled = try parseOverride(String(opt.dropFirst(5)), &policyConfig.ru)
                } else if opt.hasPrefix("--en-") {
                    handled = try parseOverride(String(opt.dropFirst(5)), &policyConfig.en)
                } else if opt.hasPrefix("--") {
                    handled = try parseOverride(String(opt.dropFirst(2)), &policyConfig.global)
                }
                if !handled {
                    throw NSError(domain: "KeyboopEvaluation", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: "Unknown --v2-eval option: \(opt)"])
                }
            }
        }
        let v2ApiKey = ProcessInfo.processInfo.environment["KEYBOOP_EVAL_API_KEY"]
        let report = try PredictionV2Harness.run(
            datasetURL: URL(fileURLWithPath: datasetPath),
            resources: resources,
            speed: speed,
            config: policyConfig,
            baseURL: v2BaseURL,
            apiKey: v2ApiKey,
            confidence: v2ConfidenceOverride,
            allowSealedHoldout: allowSealedHoldout
        )
        print("section\tgroup\tspeed\tpolicy\ttotal\tpositives\tcand_avail_%\tinit_top1_%\tinit_hit3_%\ttop1_%\thit3_%\tmrr\ttop1_acc_%\thit3_acc_%\tmanual_hit3_%\tcoverage_%\tprec_shown_%\textra_pos_mismatch\textra_forbid\textra_low_utility\tforbid_model_queries\tpot_saved_per_pos\tstandalone_pot_saved_per_pos\tsim_cli_p50_ms\tsim_cli_p95_ms\tsim_cli_p99_ms\tlate_%\tpool_recall_lost\tright_lemma_wrong_ending")
        for s in report.stratified {
            let pot = s.potentialSavedPerPosition.map { String(format: "%.2f", $0) } ?? "-"
            let sp = s.standalonePotentialSavedPerPosition.map { String(format: "%.2f", $0) } ?? "-"
            let mrrStr = s.mrr.map { String(format: "%.3f", $0) } ?? "-"
            let row = [
                "positions", s.group, report.speed, report.policy,
                String(s.totalPositions), String(s.positives),
                number(s.candidateAvailabilityPercent),
                number(s.initialTop1Percent), number(s.initialHit3Percent),
                number(s.top1Percent), number(s.hit3Percent), mrrStr,
                number(s.top1AcceptablePercent), number(s.hit3AcceptablePercent),
                number(s.manualHit3Percent),
                number(s.coveragePercent), number(s.precisionAmongShownPercent),
                String(s.extraShowsPositiveMismatch), String(s.extraShowsForbid),
                String(s.extraShowsLowUtility), String(s.forbidModelQueries),
                pot, sp,
                milliseconds(s.simLookupP50MS), milliseconds(s.simLookupP95MS), milliseconds(s.simLookupP99MS),
                number(s.lateRatePercent),
                String(s.poolRecallLostCount), String(s.rightLemmaWrongEndingCount)
            ]
            print(row.joined(separator: "\t"))
        }
        print("")
        print("section\tgroup\tspeed\tpolicy\tpassages\ttarget_chars\tshown\taccepted\tskipped_spans\tnet_savings\tnet_per_100_shows\tsim_net_per_1000_chars\tideal_net_per_1000_chars\tsim_cli_p50_ms\tsim_cli_p95_ms\tsim_cli_p99_ms\teditor_measured_p95_ms\tusable_before_next_key_%\tlate_%\tcancel_%\tvisible_replacements\tavg_stable_display_ms\tflicker_reappearances\trepeat_shows\tready_ms\tpeak_rss_mb")
        for p in report.passageSummaries {
            let row = [
                "passages", p.group, p.speed, report.policy,
                String(p.passages), String(p.targetChars), String(p.shown),
                String(p.accepted), String(p.skippedSpans), String(p.netSavings),
                number(p.netSavingsPer100Shows),
                number(p.simNetSavingsPer1000Chars), number(p.idealNetSavingsPer1000Chars),
                milliseconds(p.simCliP50MS), milliseconds(p.simCliP95MS), milliseconds(p.simCliP99MS),
                milliseconds(p.editorMeasuredP95MS),
                number(p.usableBeforeNextKeyRatePercent),
                number(p.lateRatePercent), number(p.cancelRatePercent),
                String(p.visibleReplacements), number(p.avgStableDisplayMS),
                String(p.flickerReappearances), String(p.repeatShows),
                number(report.readyTimeMS), number(report.peakRSSMB)
            ]
            print(row.joined(separator: "\t"))
        }
        if let jsonOut {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(report)
            try data.write(to: jsonOut, options: .atomic)
        }
        if let positionsOut {
            var lines = ["id\tlanguage\tdomain\ttask\tabstain_kind\tis_standalone\tprefix\texpected\tauto_shown\ttop3\tsource\twould_query_model\tcand_avail\ttop1_exact\thit3_exact\ttop1_acc\thit3_acc\tpot_saved\tsim_cli_lookup_ms\tlate\tpool_recall_lost\tright_lemma_wrong_ending\tphenomena"]
            func esc(_ s: String) -> String {
                s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            }
            for pos in report.positions {
                let row = [
                    pos.id, pos.language, pos.domain, pos.task.rawValue, pos.abstainKind?.rawValue ?? "-",
                    pos.isStandalone ? "1" : "0", esc(pos.prefix), esc(pos.expected ?? "-"),
                    esc(pos.autoShown ?? "-"), esc(pos.top3Candidates.joined(separator: "|")),
                    pos.source, pos.wouldQueryModel ? "1" : "0",
                    pos.candidateAvailable ? "1" : "0", pos.top1Exact ? "1" : "0", pos.hit3Exact ? "1" : "0",
                    pos.top1Acceptable ? "1" : "0", pos.hit3Acceptable ? "1" : "0",
                    String(pos.potentialSavedKeys), milliseconds(pos.simLookupMS),
                    pos.lateForSpeed ? "1" : "0",
                    pos.poolRecallLost ? "1" : "0",
                    pos.rightLemmaWrongEnding ? "1" : "0",
                    pos.phenomena.joined(separator: ",")
                ]
                lines.append(row.joined(separator: "\t"))
            }
            try (lines.joined(separator: "\n") + "\n").write(to: positionsOut, atomically: true, encoding: .utf8)
        }
        exit(0)
    }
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
                            // Keep the TSV sections separate to bound Swift's type inference.
                            var row: [String] = [
                                build.id, statusLabel, k.profile.rawValue, k.model.rawValue,
                                k.language.rawValue, k.task.rawValue, k.trigger.rawValue, k.source.rawValue
                            ]
                            row.append(contentsOf: [
                                String(m.shown), String(m.multiSourceAgreed),
                                String(m.acceptedAsPrimary), String(m.acceptedAsAlternate), String(m.switchedAwayAccepted),
                                String(m.unconfirmedAccepts), String(m.undone), String(m.saved), String(m.netSaved)
                            ])
                            row.append(contentsOf: [
                                fmtMS(m.keyToFirstShow.p50MS), fmtMS(m.keyToFirstShow.p95MS), fmtMS(m.keyToFirstShow.p99MS),
                                fmtMS(m.computeToReady.p95MS), fmtMS(m.timeToNextKey.p50MS), number(m.latePercent)
                            ])
                            let outcomes: [PredictionTelemetry.Outcome] = [
                                .noCandidate, .lowConfidence, .timedOut, .modelNotReady, .typingCancelled,
                                .noRoom, .dismissedEsc, .manualTypedMatch, .diverged, .unknown
                            ]
                            row.append(contentsOf: outcomes.map { String(m.outcome($0)) })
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
