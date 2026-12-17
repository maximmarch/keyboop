#!/usr/bin/env python3
"""
Task 4.4 ONE-SHOT Sealed Holdout Evaluator & Family-Clustered Bootstrapper.

Compiles an ephemeral Swift runner against the UNMODIFIED Sources/Keyboop/*.swift
engine so every configuration (baseline, Stage 2, Stage 3+2 models, Stage 4
unified dict-only, Stage 4 unified + models) runs through the exact production
PredictionV2Harness.evaluatePosition and V2SequentialReplay.replayPassage code
paths, exporting per-position and per-passage records for paired 95% bootstrap
confidence intervals clustered by `family_id` (2,000 resamples; never pooling
repeated typing speeds as independent texts).

Strictly requires `--allow-sealed-holdout` to read any sealed/holdout dataset.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import platform
import random
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.request
import uuid
from collections import defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SERVER = "/Applications/Keyboop.app/Contents/Helpers/llama/llama-server"
DEFAULT_QWEN06 = "/tmp/keyboop-eval-models/qwen3-0.6b-base-q4_k_m.gguf"
DEFAULT_QWEN17 = "/tmp/keyboop-eval-models/qwen3-1.7b-base-q4_k_m.gguf"

# Exact Swift sources from tools/benchmark-prediction (unmodified production code)
SWIFT_SOURCES = [
    "Sources/Keyboop/WordCompletionIndex.swift",
    "Sources/Keyboop/NextWordIndex.swift",
    "Sources/Keyboop/LayoutData.swift",
    "Sources/Keyboop/ExtraWords.swift",
    "Sources/Keyboop/PredictionPhrase.swift",
    "Sources/Keyboop/PredictionStyle.swift",
    "Sources/Keyboop/PredictiveLocalModel.swift",
    "Sources/Keyboop/WordCompletionRequest.swift",
    "Sources/Keyboop/PredictionReferenceIndex.swift",
    "Sources/Keyboop/PersonalPredictionStore.swift",
    "Sources/Keyboop/RussianMorphology.swift",
    "Sources/Keyboop/PredictionRanker.swift",
    "Sources/Keyboop/PredictionDecision.swift",
    "Sources/Keyboop/PredictionAlternatives.swift",
    "Sources/Keyboop/PredictionComparison.swift",
    "Sources/Keyboop/PredictionUsage.swift",
]

SWIFT_DRIVER_SOURCE = r"""
import Foundation

struct PassageRecord: Codable {
    let sequenceID: String
    let familyID: String
    let language: String
    let domain: String
    let targetChars: Int
    let shown: Int
    let accepted: Int
    let skippedSpans: Int
    let netSavings: Int
    let totalOpportunities: Int
    let lateCount: Int
    let totalRequests: Int
    let cancelledCount: Int
    let lookupP50MS: Double?
    let lookupP95MS: Double?
    let lookupP99MS: Double?
    let lookupLatenciesMS: [Double]
}

struct FullEvalOutput: Codable {
    let configName: String
    let datasetVersion: String
    let datasetSplit: String
    let policy: String
    let nextWordLoadSource: String
    let modelConfidenceComp: Double?
    let modelConfidenceNext: Double?
    let readyTimeMS: Double
    let peakRSSMB: Double?
    let posModelQueries: Int
    let idealModelQueries: Int
    let ms120ModelQueries: Int
    let positions: [V2PositionEvaluation]
    let passagesIdeal: [PassageRecord]
    let passages120ms: [PassageRecord]
    let stratified: [V2StratifiedMetrics]
    let passageSummariesIdeal: [V2PassageSummary]
    let passageSummaries120ms: [V2PassageSummary]
}

func summarizePassages(
    _ replays: [V2PassageReplayResult],
    idealRef: [V2PassageReplayResult],
    speedLabel: String
) -> [V2PassageSummary] {
    let groups = ["all", "lang:ru", "lang:ru_en", "lang:en"]
    return groups.compactMap { group in
        let simRows = replays.filter { group == "all" || group == "lang:\($0.language)" }
        let idealRows = idealRef.filter { group == "all" || group == "lang:\($0.language)" }
        if simRows.isEmpty && group != "all" { return nil }
        var merged = V2NetSavingsLedger()
        var idealLedger = V2NetSavingsLedger()
        var targetChars = 0
        var accepted = 0
        var skipped = 0
        var latencies: [Double] = []
        var opps = 0
        var lates = 0
        var reqs = 0
        var cancels = 0
        for r in simRows {
            merged.merge(r.ledger)
            targetChars += r.targetChars
            accepted += r.accepted
            skipped += r.skippedSpans
            latencies.append(contentsOf: r.lookupLatenciesMS)
            opps += r.totalOpportunities
            lates += r.lateCount
            reqs += r.totalRequests
            cancels += r.cancelledCount
        }
        for r in idealRows {
            idealLedger.merge(r.ledger)
        }
        return V2PassageSummary(
            group: group,
            speed: speedLabel,
            passages: simRows.count,
            targetChars: targetChars,
            shown: merged.shown,
            accepted: accepted,
            skippedSpans: skipped,
            netSavings: merged.netSavings,
            netSavingsPer100Shows: merged.netSavingsPer100Shows,
            simNetSavingsPer1000Chars: merged.netSavingsPer1000Chars(targetChars: targetChars),
            idealNetSavingsPer1000Chars: idealLedger.netSavingsPer1000Chars(targetChars: targetChars),
            simCliP50MS: PredictionV2Harness.percentile(0.50, in: latencies),
            simCliP95MS: PredictionV2Harness.percentile(0.95, in: latencies),
            simCliP99MS: PredictionV2Harness.percentile(0.99, in: latencies),
            editorMeasuredP95MS: nil,
            lateRatePercent: opps > 0 ? 100.0 * Double(lates) / Double(opps) : nil,
            cancelRatePercent: reqs > 0 ? 100.0 * Double(cancels) / Double(reqs) : nil
        )
    }
}

func makeStratified(_ posEvals: [V2PositionEvaluation]) -> [V2StratifiedMetrics] {
    var groupNames = ["all"]
    let languages = ["ru", "ru_en", "en"]
    for lang in languages { groupNames.append("lang:\(lang)") }
    for task in V2Task.allCases { groupNames.append("task:\(task.rawValue)") }
    for kind in V2AbstainKind.allCases { groupNames.append("abstain_kind:\(kind.rawValue)") }
    for lang in languages {
        for task in V2Task.allCases {
            groupNames.append("lang:\(lang)/task:\(task.rawValue)")
        }
    }
    func matchesGroup(_ eval: V2PositionEvaluation, _ group: String) -> Bool {
        if group == "all" { return true }
        if group == "lang:\(eval.language)" { return true }
        if group == "task:\(eval.task.rawValue)" { return true }
        if let kind = eval.abstainKind, group == "abstain_kind:\(kind.rawValue)" { return true }
        if group == "lang:\(eval.language)/task:\(eval.task.rawValue)" { return true }
        return false
    }
    return groupNames.compactMap { group in
        let rows = posEvals.filter { matchesGroup($0, group) }
        if rows.isEmpty && group != "all" { return nil }
        var m = V2StratifiedMetrics(group: group)
        for row in rows {
            m.totalPositions += 1
            m.totalOpportunities += 1
            m.totalRequests += 1
            if row.lateForSpeed { m.lateCount += 1 }
            m.simLookupLatenciesMS.append(row.simLookupMS)
            let shown = row.autoShown != nil
            if shown { m.shownTotal += 1 }
            if row.task != .abstain {
                m.positives += 1
                if row.candidateAvailable { m.candidateAvailable += 1 }
                if row.poolRecallLost { m.poolRecallLostCount += 1 }
                if row.rightLemmaWrongEnding { m.rightLemmaWrongEndingCount += 1 }
                if row.top1Exact { m.top1Exact += 1 }
                if row.hit3Exact { m.hit3Exact += 1 }
                if row.top1Acceptable { m.top1Acceptable += 1 }
                if row.hit3Acceptable { m.hit3Acceptable += 1 }
                if shown {
                    m.shownPositive += 1
                    if !row.top1Exact { m.extraShowsPositiveMismatch += 1 }
                }
                m.potentialSavedKeys += row.potentialSavedKeys
                if row.isStandalone {
                    m.standalonePositives += 1
                    m.standalonePotentialSavedKeys += row.potentialSavedKeys
                }
            } else {
                m.negatives += 1
                switch row.abstainKind {
                case .forbid:
                    m.negativesForbid += 1
                    if shown { m.extraShowsForbid += 1 }
                    if row.wouldQueryModel { m.forbidModelQueries += 1 }
                case .lowUtility, .none:
                    m.negativesLowUtility += 1
                    if shown { m.extraShowsLowUtility += 1 }
                }
            }
        }
        return m
    }
}

do {
    var args = Array(CommandLine.arguments.dropFirst())
    var configName = "unnamed"
    var datasetPath = ""
    var outPath = ""
    var resourcesPath = "Sources/Keyboop/Resources"
    var allowSealed = false
    var policyConfig = V2PolicyConfig(mode: .baseline)
    var baseURL: URL? = nil
    var confComp: Double? = nil
    var confNext: Double? = nil
    var skipPassages = false

    var idx = 0
    func nextStr(_ opt: String) throws -> String {
        guard idx < args.count else { throw NSError(domain: "Eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "Missing arg for \(opt)"]) }
        let v = args[idx]; idx += 1; return v
    }
    func nextDouble(_ opt: String) throws -> Double {
        let s = try nextStr(opt)
        guard let v = Double(s), v.isFinite else { throw NSError(domain: "Eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "Bad double for \(opt): \(s)"]) }
        return v
    }
    func nextInt(_ opt: String) throws -> Int {
        let s = try nextStr(opt)
        guard let v = Int(s) else { throw NSError(domain: "Eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "Bad int for \(opt): \(s)"]) }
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
        default: return false
        }
        return true
    }

    while idx < args.count {
        let opt = args[idx]; idx += 1
        switch opt {
        case "--name": configName = try nextStr(opt)
        case "--dataset": datasetPath = try nextStr(opt)
        case "--out": outPath = try nextStr(opt)
        case "--resources": resourcesPath = try nextStr(opt)
        case "--allow-sealed-holdout": allowSealed = true
        case "--skip-passages": skipPassages = true
        case "--policy":
            let raw = try nextStr(opt)
            guard let p = V2Policy(rawValue: raw) else { throw NSError(domain: "Eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "Invalid policy: \(raw)"]) }
            policyConfig.mode = p
        case "--port":
            let port = try nextInt(opt)
            baseURL = URL(string: "http://127.0.0.1:\(port)")
        case "--conf-comp": confComp = try nextDouble(opt)
        case "--conf-next": confNext = try nextDouble(opt)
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
                throw NSError(domain: "Eval", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unknown option: \(opt)"])
            }
        }
    }

    let datasetURL = URL(fileURLWithPath: datasetPath)
    let resources = URL(fileURLWithPath: resourcesPath)
    let dataset = try PredictionV2Harness.loadDataset(at: datasetURL, allowSealedHoldout: allowSealed)
    let readyStart = DispatchTime.now().uptimeNanoseconds
    let data = LayoutData.shared
    guard data.isLoaded else { throw NSError(domain: "Eval", code: 2, userInfo: [NSLocalizedDescriptionKey: "LayoutData not loaded"]) }
    let index = try CompletionVocabulary.index(words: data.wordsRu.union(data.wordsEn), resources: resources)
    let next: NextWordIndex
    if policyConfig.mode.usesWeightedResource {
        next = try NextWordIndex.load(in: resources)
    } else {
        next = try JSONDecoder().decode(
            NextWordIndex.self,
            from: Data(contentsOf: resources.appendingPathComponent(NextWordIndex.legacyResourceName))
        )
    }
    let morphURL = resources.appendingPathComponent("morphology_ru_v1.json")
    let morphology: RussianMorphology? = FileManager.default.fileExists(atPath: morphURL.path)
        ? RussianMorphology.load(from: morphURL)
        : nil

    let apiKey = ProcessInfo.processInfo.environment["KEYBOOP_EVAL_API_KEY"]
    let confidence = PredictiveLocalModel.Confidence(
        completion: confComp ?? PredictiveLocalModel.Confidence.qwen3.completion,
        nextWord: confNext ?? PredictiveLocalModel.Confidence.qwen3.nextWord
    )
    let liveModel = PredictiveLocalModel()
    var callCounter = 0
    var querier: V2ModelQuerier? = nil
    if (policyConfig.mode == .weightedModel || policyConfig.mode == .unified), let baseURL {
        // Verify /health on loopback server before running
        var req = URLRequest(url: baseURL.appendingPathComponent("health"))
        req.timeoutInterval = 3
        if let apiKey { req.setValue("Bearer " + apiKey, forHTTPHeaderField: "Authorization") }
        let semReady = DispatchSemaphore(value: 0)
        var readyOK = false
        URLSession.shared.dataTask(with: req) { _, resp, _ in
            if let http = resp as? HTTPURLResponse, http.statusCode == 200 { readyOK = true }
            semReady.signal()
        }.resume()
        _ = semReady.wait(timeout: .now() + 5)
        guard readyOK else {
            throw NSError(domain: "Eval", code: 3, userInfo: [NSLocalizedDescriptionKey: "llama-server /health not ready at \(baseURL)"])
        }
        querier = { query, completing, maxBudgetMS in
            callCounter += 1
            let budget = min(650.0, maxBudgetMS)
            guard budget > 0 else { return (nil, 0) }
            let start = DispatchTime.now().uptimeNanoseconds
            let request = WordCompletionRequest()
            let deadline = DispatchTime(uptimeNanoseconds: start) + .nanoseconds(Int(budget * 1_000_000))
            let sem = DispatchSemaphore(value: 0)
            let lock = NSLock()
            var text: String?
            var done = false
            liveModel.predict(
                before: query.before, contextWord: query.contextWord, completing: completing,
                endpoint: baseURL, apiKey: apiKey, request: request, deadline: deadline,
                confidence: confidence
            ) { event in
                lock.withLock {
                    guard !done else { return }
                    switch event {
                    case let .partial(s):
                        if !s.isEmpty { text = s }
                    case let .finished(s):
                        if let s, !s.isEmpty { text = s }
                        done = true
                        sem.signal()
                    case .failed:
                        done = true
                        sem.signal()
                    }
                }
            }
            _ = sem.wait(timeout: deadline)
            request.cancel()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
            return (lock.withLock { text }, elapsed)
        }
    }
    let readyMS = Double(DispatchTime.now().uptimeNanoseconds - readyStart) / 1_000_000.0

    // 1. Evaluate all 450 positions (speed = ideal)
    callCounter = 0
    let posEvals = dataset.positions.map {
        PredictionV2Harness.evaluatePosition(
            $0, index: index, next: next, morphology: morphology,
            config: policyConfig, speed: .ideal, modelQuerier: querier
        )
    }
    let posQueries = callCounter
    let stratified = makeStratified(posEvals)

    // 2. Sequential passage replays at ideal and 120ms
    let eligiblePassages = skipPassages ? [] : dataset.passages.filter(\.replayEligible)
    let positionsBySeq = Dictionary(grouping: dataset.positions.filter { $0.sequenceID != nil }, by: { $0.sequenceID! })

    callCounter = 0
    var idealReplays: [V2PassageReplayResult] = []
    var idealRecords: [PassageRecord] = []
    for (pIdx, passage) in eligiblePassages.enumerated() {
        let r = V2SequentialReplay.replayPassage(
            passage, positions: positionsBySeq[passage.sequenceID] ?? [],
            index: index, next: next, morphology: morphology,
            speed: .ideal, config: policyConfig, modelQuerier: querier
        )
        idealReplays.append(r)
        idealRecords.append(PassageRecord(
            sequenceID: r.sequenceID, familyID: passage.familyID,
            language: r.language, domain: r.domain,
            targetChars: r.targetChars, shown: r.ledger.shown,
            accepted: r.accepted, skippedSpans: r.skippedSpans,
            netSavings: r.ledger.netSavings, totalOpportunities: r.totalOpportunities,
            lateCount: r.lateCount, totalRequests: r.totalRequests,
            cancelledCount: r.cancelledCount,
            lookupP50MS: PredictionV2Harness.percentile(0.50, in: r.lookupLatenciesMS),
            lookupP95MS: PredictionV2Harness.percentile(0.95, in: r.lookupLatenciesMS),
            lookupP99MS: PredictionV2Harness.percentile(0.99, in: r.lookupLatenciesMS),
            lookupLatenciesMS: r.lookupLatenciesMS
        ))
        if (pIdx + 1) % 15 == 0 || pIdx + 1 == eligiblePassages.count {
            fputs("  [\(configName)] ideal passages: \(pIdx + 1)/\(eligiblePassages.count) (modelCalls=\(callCounter))\n", stderr)
        }
    }
    let idealQueries = callCounter

    callCounter = 0
    var ms120Replays: [V2PassageReplayResult] = []
    var ms120Records: [PassageRecord] = []
    for (pIdx, passage) in eligiblePassages.enumerated() {
        let r = V2SequentialReplay.replayPassage(
            passage, positions: positionsBySeq[passage.sequenceID] ?? [],
            index: index, next: next, morphology: morphology,
            speed: .ms120, config: policyConfig, modelQuerier: querier
        )
        ms120Replays.append(r)
        ms120Records.append(PassageRecord(
            sequenceID: r.sequenceID, familyID: passage.familyID,
            language: r.language, domain: r.domain,
            targetChars: r.targetChars, shown: r.ledger.shown,
            accepted: r.accepted, skippedSpans: r.skippedSpans,
            netSavings: r.ledger.netSavings, totalOpportunities: r.totalOpportunities,
            lateCount: r.lateCount, totalRequests: r.totalRequests,
            cancelledCount: r.cancelledCount,
            lookupP50MS: PredictionV2Harness.percentile(0.50, in: r.lookupLatenciesMS),
            lookupP95MS: PredictionV2Harness.percentile(0.95, in: r.lookupLatenciesMS),
            lookupP99MS: PredictionV2Harness.percentile(0.99, in: r.lookupLatenciesMS),
            lookupLatenciesMS: r.lookupLatenciesMS
        ))
        if (pIdx + 1) % 15 == 0 || pIdx + 1 == eligiblePassages.count {
            fputs("  [\(configName)] 120ms passages: \(pIdx + 1)/\(eligiblePassages.count) (modelCalls=\(callCounter))\n", stderr)
        }
    }
    let ms120Queries = callCounter

    _ = liveModel

    let output = FullEvalOutput(
        configName: configName,
        datasetVersion: dataset.datasetVersion,
        datasetSplit: dataset.split,
        policy: policyConfig.mode.rawValue,
        nextWordLoadSource: next.loadSource == .weighted ? "weighted" : "legacyFallback",
        modelConfidenceComp: baseURL != nil ? confidence.completion : nil,
        modelConfidenceNext: baseURL != nil ? confidence.nextWord : nil,
        readyTimeMS: readyMS,
        peakRSSMB: PredictionV2Harness.peakRSSMB(),
        posModelQueries: posQueries,
        idealModelQueries: idealQueries,
        ms120ModelQueries: ms120Queries,
        positions: posEvals,
        passagesIdeal: idealRecords,
        passages120ms: ms120Records,
        stratified: stratified,
        passageSummariesIdeal: summarizePassages(idealReplays, idealRef: idealReplays, speedLabel: "ideal"),
        passageSummaries120ms: summarizePassages(ms120Replays, idealRef: idealReplays, speedLabel: "120ms")
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let encoded = try encoder.encode(output)
    try encoded.write(to: URL(fileURLWithPath: outPath), options: .atomic)
} catch {
    fputs("Driver error: \(error)\n", stderr)
    exit(1)
}
"""


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1 << 20)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def rss_mib(pid: int) -> Optional[float]:
    try:
        out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True).strip()
        return round(int(out) / 1024.0, 2) if out else None
    except Exception:
        return None


def percentile(values: Sequence[float], frac: float) -> Optional[float]:
    if not values:
        return None
    sv = sorted(values)
    idx = max(0, min(len(sv) - 1, int(math.ceil(len(sv) * frac)) - 1))
    return round(sv[idx], 3)


class LlamaServerSession:
    """Isolated loopback llama-server session with ephemeral Bearer auth."""

    def __init__(self, server_bin: str, model_path: str, port: int, ctx_size: int = 512, gpu_layers: int = 99):
        self.server_bin = server_bin
        self.model_path = model_path
        self.port = port
        self.ctx_size = ctx_size
        self.gpu_layers = gpu_layers
        self.api_key = str(uuid.uuid4())
        self.alias = str(uuid.uuid4())
        self.base_url = f"http://127.0.0.1:{port}"
        self.proc: Optional[subprocess.Popen] = None
        self.startup_ms: Optional[float] = None
        self.rss_after_load_mib: Optional[float] = None
        self.peak_rss_mib: float = 0.0

    def __enter__(self) -> "LlamaServerSession":
        env = os.environ.copy()
        env["LLAMA_API_KEY"] = self.api_key
        cmd = [
            self.server_bin,
            "-m", self.model_path,
            "--host", "127.0.0.1",
            "--port", str(self.port),
            "--ctx-size", str(self.ctx_size),
            "--parallel", "1",
            "--threads", "2",
            "--poll", "0",
            "--cache-ram", "0",
            "--n-gpu-layers", str(self.gpu_layers),
            "--alias", self.alias,
            "--offline",
            "--no-webui",
            "--log-disable",
        ]
        t0 = time.monotonic()
        self.proc = subprocess.Popen(
            cmd, env=env,
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        deadline = time.monotonic() + 45.0
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(f"llama-server exited early ({self.proc.returncode}) for {self.model_path}")
            try:
                req = urllib.request.Request(
                    f"{self.base_url}/v1/models",
                    headers={"Authorization": f"Bearer {self.api_key}"},
                )
                with urllib.request.urlopen(req, timeout=1.0) as resp:
                    if resp.status == 200:
                        payload = json.loads(resp.read().decode("utf-8"))
                        if any(m.get("id") == self.alias for m in payload.get("data", [])):
                            self.startup_ms = round((time.monotonic() - t0) * 1000.0, 2)
                            r = rss_mib(self.proc.pid)
                            self.rss_after_load_mib = r
                            if r:
                                self.peak_rss_mib = max(self.peak_rss_mib, r)
                            return self
            except Exception:
                pass
            time.sleep(0.08)
        self.close()
        raise TimeoutError(f"llama-server timed out: {self.model_path}")

    def sample_rss(self) -> Optional[float]:
        if not self.proc:
            return None
        r = rss_mib(self.proc.pid)
        if r:
            self.peak_rss_mib = max(self.peak_rss_mib, r)
        return r

    def close(self) -> None:
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=2)
        self.proc = None

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()


def compile_swift_driver(scratch: Path) -> Path:
    main_swift = scratch / "main.swift"
    main_swift.write_text(SWIFT_DRIVER_SOURCE, encoding="utf-8")
    binary = scratch / "sealed_eval_driver"
    cmd = [
        "swiftc", "-O", "-swift-version", "5",
        "-module-cache-path", str(scratch / "modules"),
        *[str(REPO_ROOT / s) for s in SWIFT_SOURCES],
        str(main_swift),
        "-o", str(binary),
    ]
    print(f"[4.4] Compiling ephemeral Swift driver against unmodified Sources/Keyboop/*.swift...", flush=True)
    res = subprocess.run(cmd, capture_output=True, text=True)
    if res.returncode != 0:
        print(res.stderr, file=sys.stderr)
        raise RuntimeError(f"swiftc failed ({res.returncode})")
    return binary


def build_configs(qwen06: Optional[str], qwen17: Optional[str]) -> List[Dict[str, Any]]:
    """
    Locked configurations to evaluate ONCE on holdout_sealed.json.
    Zero weights or thresholds are tuned after opening holdout_sealed.json.
    """
    cal_ru_en_sep_args = [
        "--policy", "weighted-silent",
        "--ru-min-comp-suffix", "2", "--ru-min-comp-lead", "1.1",
        "--ru-allow-one-word", "--ru-min-share", "0.55", "--ru-min-margin", "0.15",
        "--en-min-comp-suffix", "2", "--en-min-comp-lead", "1.1",
        "--en-no-allow-one-word", "--en-min-share", "0.55", "--en-min-margin", "0.20",
    ]
    configs: List[Dict[str, Any]] = [
        {
            "name": "baseline",
            "label": "0.6.2 Baseline (legacy dict)",
            "model": None,
            "args": ["--policy", "baseline"],
        },
        {
            "name": "s2_weighted_silent",
            "label": "Stage 2 weighted-silent (dict)",
            "model": None,
            "args": ["--policy", "weighted-silent"],
        },
        {
            "name": "s2_cal_ru_en_sep",
            "label": "Stage 2 cal_ru_en_sep (dict)",
            "model": None,
            "args": cal_ru_en_sep_args,
        },
        {
            "name": "s4_unified_dict",
            "label": "Stage 4 unified locked (dict-only)",
            "model": None,
            "args": ["--policy", "unified"],
        },
    ]
    if qwen06 and os.path.isfile(qwen06):
        configs.extend([
            {
                "name": "s2_qwen3_0.6b_cal",
                "label": "Stage 2 + Qwen3-0.6B-Base (cal 0.44/0.65)",
                "model": qwen06,
                "model_id": "qwen3-0.6b-base",
                "args": ["--policy", "weighted-model", "--conf-comp", "0.44", "--conf-next", "0.65"],
            },
            {
                "name": "s4_unified_qwen3_0.6b_cal",
                "label": "Stage 4 unified + Qwen3-0.6B-Base (cal 0.44/0.65)",
                "model": qwen06,
                "model_id": "qwen3-0.6b-base",
                "args": ["--policy", "unified", "--conf-comp", "0.44", "--conf-next", "0.65"],
            },
            {
                "name": "s4_unified_qwen3_0.6b_qwen3",
                "label": "Stage 4 unified + Qwen3-0.6B-Base (default qwen3 0.16/0.15)",
                "model": qwen06,
                "model_id": "qwen3-0.6b-base",
                "args": ["--policy", "unified", "--conf-comp", "0.16", "--conf-next", "0.15"],
            },
        ])
    if qwen17 and os.path.isfile(qwen17):
        configs.extend([
            {
                "name": "s2_qwen3_1.7b_cal",
                "label": "Stage 2 + Qwen3-1.7B-Base (cal 0.57/0.54)",
                "model": qwen17,
                "model_id": "qwen3-1.7b-base",
                "args": ["--policy", "weighted-model", "--conf-comp", "0.57", "--conf-next", "0.54"],
            },
            {
                "name": "s4_unified_qwen3_1.7b_cal",
                "label": "Stage 4 unified + Qwen3-1.7B-Base (cal 0.57/0.54)",
                "model": qwen17,
                "model_id": "qwen3-1.7b-base",
                "args": ["--policy", "unified", "--conf-comp", "0.57", "--conf-next", "0.54"],
            },
        ])
    return configs


def run_config(
    binary: Path,
    dataset_path: Path,
    cfg: Dict[str, Any],
    out_file: Path,
    allow_sealed: bool,
    server: Optional[LlamaServerSession],
    skip_passages: bool = False,
) -> Dict[str, Any]:
    cmd = [
        str(binary),
        "--name", cfg["name"],
        "--dataset", str(dataset_path),
        "--resources", str(REPO_ROOT / "Sources" / "Keyboop" / "Resources"),
        "--out", str(out_file),
        *cfg["args"],
    ]
    if allow_sealed:
        cmd.append("--allow-sealed-holdout")
    if skip_passages:
        cmd.append("--skip-passages")
    env = os.environ.copy()
    env["KEYBOOP_DATA_DIR"] = str(REPO_ROOT / "Sources" / "Keyboop" / "Resources")
    if server is not None:
        cmd.extend(["--port", str(server.port)])
        env["KEYBOOP_EVAL_API_KEY"] = server.api_key

    t0 = time.monotonic()
    print(f"[4.4] Running {cfg['name']} ({cfg['label']})...", flush=True)
    proc = subprocess.Popen(cmd, env=env)
    while proc.poll() is None:
        if server is not None:
            server.sample_rss()
        time.sleep(0.5)
    rc = proc.returncode
    elapsed = round(time.monotonic() - t0, 2)
    if rc != 0:
        raise RuntimeError(f"Driver failed for {cfg['name']} with exit code {rc}")
    data = json.loads(out_file.read_text(encoding="utf-8"))
    data["wall_seconds"] = elapsed
    if server is not None:
        server.sample_rss()
        data["server_startup_ms"] = server.startup_ms
        data["server_rss_after_load_mib"] = server.rss_after_load_mib
        data["server_peak_rss_mib"] = server.peak_rss_mib
    out_file.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
    print(f"[4.4] Finished {cfg['name']} in {elapsed}s (posCalls={data['posModelQueries']}, idealCalls={data['idealModelQueries']}, 120msCalls={data['ms120ModelQueries']})", flush=True)
    return data


# ---------------------------------------------------------------------------
# Family-Clustered 95% Bootstrap Confidence Intervals (Paired)
# ---------------------------------------------------------------------------

def ci95(samples: Sequence[float]) -> Tuple[float, float]:
    if not samples:
        return (0.0, 0.0)
    sv = sorted(samples)
    n = len(sv)
    lo = sv[max(0, int(math.floor(0.025 * (n - 1))))]
    hi = sv[min(n - 1, int(math.ceil(0.975 * (n - 1))))]
    return (round(lo, 2), round(hi, 2))


def compute_pos_metrics_for_rows(rows: Sequence[Dict[str, Any]]) -> Dict[str, float]:
    positives = 0
    cand_avail = 0
    top1 = 0
    hit3 = 0
    top1_acc = 0
    shown_total = 0
    pos_wrong = 0
    forbid_shows = 0
    low_u_shows = 0
    forbid_queries = 0
    rlwe = 0
    pot_saved = 0
    for r in rows:
        shown = r.get("autoShown") is not None
        if shown:
            shown_total += 1
        if r["task"] != "abstain":
            positives += 1
            if r["candidateAvailable"]:
                cand_avail += 1
            if r["top1Exact"]:
                top1 += 1
            if r["hit3Exact"]:
                hit3 += 1
            if r["top1Acceptable"]:
                top1_acc += 1
            if r["rightLemmaWrongEnding"]:
                rlwe += 1
            if shown and not r["top1Exact"]:
                pos_wrong += 1
            pot_saved += int(r["potentialSavedKeys"])
        else:
            if r.get("abstainKind") == "forbid":
                if shown:
                    forbid_shows += 1
                if r.get("wouldQueryModel"):
                    forbid_queries += 1
            else:
                if shown:
                    low_u_shows += 1
    return {
        "positives": positives,
        "shown": shown_total,
        "top1_count": top1,
        "hit3_count": hit3,
        "cand_avail_%": (100.0 * cand_avail / positives) if positives else 0.0,
        "top1_%": (100.0 * top1 / positives) if positives else 0.0,
        "hit3_%": (100.0 * hit3 / positives) if positives else 0.0,
        "top1_acc_%": (100.0 * top1_acc / positives) if positives else 0.0,
        "prec_shown_%": (100.0 * top1 / shown_total) if shown_total else 0.0,
        "pos_wrong": pos_wrong,
        "forbid_shows": forbid_shows,
        "low_u_shows": low_u_shows,
        "wrong_total": pos_wrong + forbid_shows + low_u_shows,
        "forbid_queries": forbid_queries,
        "rlwe": rlwe,
        "pot_saved_per_pos": (pot_saved / positives) if positives else 0.0,
    }


def compute_passage_metrics_for_rows(rows: Sequence[Dict[str, Any]]) -> Dict[str, float]:
    tc = sum(int(r["targetChars"]) for r in rows)
    sh = sum(int(r["shown"]) for r in rows)
    acc = sum(int(r["accepted"]) for r in rows)
    net = sum(int(r["netSavings"]) for r in rows)
    opps = sum(int(r["totalOpportunities"]) for r in rows)
    lates = sum(int(r["lateCount"]) for r in rows)
    return {
        "target_chars": tc,
        "shown": sh,
        "accepted": acc,
        "net_savings": net,
        "net_per_1k": (1000.0 * net / tc) if tc > 0 else 0.0,
        "net_per_100": (100.0 * net / sh) if sh > 0 else 0.0,
        "late_%": (100.0 * lates / opps) if opps > 0 else 0.0,
    }


def bootstrap_summary(
    dataset: Dict[str, Any],
    results_by_name: Dict[str, Dict[str, Any]],
    n_resamples: int = 2000,
    seed: int = 20261217,
) -> Dict[str, Any]:
    pos_fam_by_id = {p["id"]: p["family_id"] for p in dataset["positions"]}
    base_name = "baseline"
    names = list(results_by_name.keys())

    # Index positions by (config, id)
    pos_by_cfg_id = {
        name: {r["id"]: r for r in results_by_name[name]["positions"]}
        for name in names
    }

    # --- 1. Position slices clustered by family_id ---
    pos_slices = [
        ("all", lambda p: True),
        ("lang:ru", lambda p: p["language"] == "ru"),
        ("lang:ru_en", lambda p: p["language"] == "ru_en"),
        ("lang:en", lambda p: p["language"] == "en"),
        ("lang:ru/task:completion", lambda p: p["language"] == "ru" and p["task"] == "completion"),
        ("lang:ru/task:next_word", lambda p: p["language"] == "ru" and p["task"] == "next_word"),
        ("lang:en/task:completion", lambda p: p["language"] == "en" and p["task"] == "completion"),
        ("lang:en/task:next_word", lambda p: p["language"] == "en" and p["task"] == "next_word"),
        ("lang:ru_en/task:completion", lambda p: p["language"] == "ru_en" and p["task"] == "completion"),
        ("lang:ru_en/task:next_word", lambda p: p["language"] == "ru_en" and p["task"] == "next_word"),
        ("abstain_kind:forbid", lambda p: p["task"] == "abstain" and p.get("abstain_kind") == "forbid"),
        ("abstain_kind:low_utility", lambda p: p["task"] == "abstain" and p.get("abstain_kind") != "forbid"),
    ]

    pos_bootstrap: Dict[str, Any] = {}
    for slice_name, pred in pos_slices:
        slice_pos = [p for p in dataset["positions"] if pred(p)]
        by_fam: Dict[str, List[str]] = defaultdict(list)
        for p in slice_pos:
            by_fam[p["family_id"]].append(p["id"])
        fams = sorted(by_fam.keys())
        n_fams = len(fams)

        # Pre-aggregate per-family counts per config for super-fast exact bootstrapping
        fam_stats: Dict[str, List[Dict[str, float]]] = {}
        point: Dict[str, Dict[str, Any]] = {}
        for name in names:
            all_rows = [pos_by_cfg_id[name][p["id"]] for p in slice_pos]
            pt = compute_pos_metrics_for_rows(all_rows)
            lats = [float(r["simLookupMS"]) for r in all_rows]
            pt["p50_ms"] = percentile(lats, 0.50)
            pt["p95_ms"] = percentile(lats, 0.95)
            pt["p99_ms"] = percentile(lats, 0.99)
            point[name] = pt
            per_fam = []
            for fid in fams:
                rows_f = [pos_by_cfg_id[name][pid] for pid in by_fam[fid]]
                per_fam.append(compute_pos_metrics_for_rows(rows_f))
            fam_stats[name] = per_fam

        rng = random.Random(seed ^ hash(slice_name))
        # Metrics to bootstrap (absolute and paired delta vs baseline)
        abs_samples: Dict[str, Dict[str, List[float]]] = {
            name: defaultdict(list) for name in names
        }
        delta_samples: Dict[str, Dict[str, List[float]]] = {
            name: defaultdict(list) for name in names
        }
        for _ in range(n_resamples):
            idxs = [rng.randrange(n_fams) for _ in range(n_fams)] if n_fams > 0 else []
            # Compute baseline on this replicate first
            def agg(cfg_name: str) -> Dict[str, float]:
                fs = fam_stats[cfg_name]
                pos_c = sum(fs[i]["positives"] for i in idxs)
                sh_c = sum(fs[i]["shown"] for i in idxs)
                t1_c = sum(fs[i]["top1_count"] for i in idxs)
                h3_c = sum(fs[i]["hit3_count"] for i in idxs)
                wr_c = sum(fs[i]["wrong_total"] for i in idxs)
                pw_c = sum(fs[i]["pos_wrong"] for i in idxs)
                lu_c = sum(fs[i]["low_u_shows"] for i in idxs)
                fb_c = sum(fs[i]["forbid_shows"] for i in idxs)
                rl_c = sum(fs[i]["rlwe"] for i in idxs)
                return {
                    "top1_%": (100.0 * t1_c / pos_c) if pos_c else 0.0,
                    "hit3_%": (100.0 * h3_c / pos_c) if pos_c else 0.0,
                    "prec_shown_%": (100.0 * t1_c / sh_c) if sh_c else 0.0,
                    "wrong_total": wr_c,
                    "pos_wrong": pw_c,
                    "low_u_shows": lu_c,
                    "forbid_shows": fb_c,
                    "rlwe": rl_c,
                }
            b_rep = agg(base_name)
            for name in names:
                c_rep = agg(name)
                for k, v in c_rep.items():
                    abs_samples[name][k].append(v)
                    delta_samples[name][k].append(v - b_rep[k])
                if b_rep["wrong_total"] > 0:
                    delta_samples[name]["wrong_total_rel_%"].append(
                        100.0 * (c_rep["wrong_total"] - b_rep["wrong_total"]) / b_rep["wrong_total"]
                    )
        slice_out: Dict[str, Any] = {"n_positions": len(slice_pos), "n_families": n_fams, "configs": {}}
        for name in names:
            pt = point[name]
            bpt = point[base_name]
            rel_wrong = (
                round(100.0 * (pt["wrong_total"] - bpt["wrong_total"]) / bpt["wrong_total"], 2)
                if bpt["wrong_total"] > 0 else None
            )
            slice_out["configs"][name] = {
                "point": {k: (round(v, 2) if isinstance(v, float) else v) for k, v in pt.items()},
                "delta_vs_baseline": {
                    "top1_pp": round(pt["top1_%"] - bpt["top1_%"], 2),
                    "hit3_pp": round(pt["hit3_%"] - bpt["hit3_%"], 2),
                    "prec_shown_pp": round(pt["prec_shown_%"] - bpt["prec_shown_%"], 2),
                    "wrong_total": pt["wrong_total"] - bpt["wrong_total"],
                    "wrong_total_rel_%": rel_wrong,
                    "low_u_shows": pt["low_u_shows"] - bpt["low_u_shows"],
                    "forbid_shows": pt["forbid_shows"] - bpt["forbid_shows"],
                    "rlwe": pt["rlwe"] - bpt["rlwe"],
                },
                "ci95": {k: list(ci95(v)) for k, v in abs_samples[name].items()},
                "delta_ci95": {k: list(ci95(v)) for k, v in delta_samples[name].items()},
            }
        pos_bootstrap[slice_name] = slice_out

    # --- 2. Passage slices clustered by family_id (SEPARATELY for ideal & 120ms!) ---
    passage_bootstrap: Dict[str, Any] = {}
    for speed_key, field_name in [("ideal", "passagesIdeal"), ("120ms", "passages120ms")]:
        passage_bootstrap[speed_key] = {}
        for group_name, lang_filter in [("all", None), ("lang:ru", "ru"), ("lang:ru_en", "ru_en"), ("lang:en", "en")]:
            base_rows = [
                r for r in results_by_name[base_name][field_name]
                if lang_filter is None or r["language"] == lang_filter
            ]
            by_fam_ids: Dict[str, List[str]] = defaultdict(list)
            for r in base_rows:
                by_fam_ids[r["familyID"]].append(r["sequenceID"])
            fams = sorted(by_fam_ids.keys())
            n_fams = len(fams)

            row_lookup = {
                name: {r["sequenceID"]: r for r in results_by_name[name][field_name]}
                for name in names
            }
            fam_agg: Dict[str, List[Dict[str, float]]] = {}
            point_p: Dict[str, Dict[str, Any]] = {}
            for name in names:
                grows = [row_lookup[name][r["sequenceID"]] for r in base_rows]
                pt = compute_passage_metrics_for_rows(grows)
                all_lats = [lat for r in grows for lat in r["lookupLatenciesMS"]]
                pt["p50_ms"] = percentile(all_lats, 0.50)
                pt["p95_ms"] = percentile(all_lats, 0.95)
                pt["p99_ms"] = percentile(all_lats, 0.99)
                point_p[name] = pt
                per_fam = []
                for fid in fams:
                    frows = [row_lookup[name][sid] for sid in by_fam_ids[fid]]
                    per_fam.append(compute_passage_metrics_for_rows(frows))
                fam_agg[name] = per_fam

            rng = random.Random(seed ^ hash((speed_key, group_name)))
            abs_p: Dict[str, Dict[str, List[float]]] = {name: defaultdict(list) for name in names}
            delta_p: Dict[str, Dict[str, List[float]]] = {name: defaultdict(list) for name in names}
            for _ in range(n_resamples):
                idxs = [rng.randrange(n_fams) for _ in range(n_fams)] if n_fams > 0 else []
                def agg_p(cfg_name: str) -> Dict[str, float]:
                    fa = fam_agg[cfg_name]
                    tc = sum(fa[i]["target_chars"] for i in idxs)
                    sh = sum(fa[i]["shown"] for i in idxs)
                    net = sum(fa[i]["net_savings"] for i in idxs)
                    return {
                        "net_per_1k": (1000.0 * net / tc) if tc > 0 else 0.0,
                        "net_per_100": (100.0 * net / sh) if sh > 0 else 0.0,
                        "net_savings": net,
                        "shown": sh,
                    }
                b_rep = agg_p(base_name)
                for name in names:
                    c_rep = agg_p(name)
                    for k, v in c_rep.items():
                        abs_p[name][k].append(v)
                        delta_p[name][k].append(v - b_rep[k])
                    if b_rep["net_per_1k"] > 0:
                        delta_p[name]["net_per_1k_rel_%"].append(
                            100.0 * (c_rep["net_per_1k"] - b_rep["net_per_1k"]) / b_rep["net_per_1k"]
                        )
                    if b_rep["net_per_100"] > 0:
                        delta_p[name]["net_per_100_rel_%"].append(
                            100.0 * (c_rep["net_per_100"] - b_rep["net_per_100"]) / b_rep["net_per_100"]
                        )

            gout: Dict[str, Any] = {"n_passages": len(base_rows), "n_families": n_fams, "configs": {}}
            for name in names:
                pt = point_p[name]
                bpt = point_p[base_name]
                rel_1k = (
                    round(100.0 * (pt["net_per_1k"] - bpt["net_per_1k"]) / bpt["net_per_1k"], 2)
                    if bpt["net_per_1k"] > 0 else None
                )
                rel_100 = (
                    round(100.0 * (pt["net_per_100"] - bpt["net_per_100"]) / bpt["net_per_100"], 2)
                    if bpt["net_per_100"] > 0 else None
                )
                gout["configs"][name] = {
                    "point": {k: (round(v, 2) if isinstance(v, float) else v) for k, v in pt.items()},
                    "delta_vs_baseline": {
                        "net_per_1k": round(pt["net_per_1k"] - bpt["net_per_1k"], 2),
                        "net_per_1k_rel_%": rel_1k,
                        "net_per_100": round(pt["net_per_100"] - bpt["net_per_100"], 2),
                        "net_per_100_rel_%": rel_100,
                        "net_savings": pt["net_savings"] - bpt["net_savings"],
                        "shown": pt["shown"] - bpt["shown"],
                    },
                    "ci95": {k: list(ci95(v)) for k, v in abs_p[name].items()},
                    "delta_ci95": {k: list(ci95(v)) for k, v in delta_p[name].items()},
                }
            passage_bootstrap[speed_key][group_name] = gout

    return {
        "n_resamples": n_resamples,
        "seed": seed,
        "positions": pos_bootstrap,
        "passages": passage_bootstrap,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Task 4.4 One-Shot Sealed Holdout Evaluator")
    parser.add_argument("--dataset", required=True, help="Path to v2 dataset JSON")
    parser.add_argument("--allow-sealed-holdout", action="store_true", help="Explicitly unlock sealed holdout")
    parser.add_argument("--out-dir", required=True, help="Directory for raw JSONs and bootstrap summary")
    parser.add_argument("--server", default=DEFAULT_SERVER, help="Path to llama-server binary")
    parser.add_argument("--port", type=int, default=18181, help="Loopback port for isolated llama-server")
    parser.add_argument("--qwen06", default=DEFAULT_QWEN06, help="Path to Qwen3-0.6B-Base GGUF")
    parser.add_argument("--qwen17", default=DEFAULT_QWEN17, help="Path to Qwen3-1.7B-Base GGUF")
    parser.add_argument("--dict-only", action="store_true", help="Run dictionary-only configs only")
    parser.add_argument("--only", nargs="*", default=None, help="Run only specific config names")
    parser.add_argument("--resume", action="store_true", help="Reuse already-written config JSONs in out-dir")
    parser.add_argument("--resamples", type=int, default=2000, help="Bootstrap resamples (default 2000)")
    args = parser.parse_args()

    ds_path = Path(args.dataset).resolve()
    if ("holdout" in ds_path.name.lower() or "sealed" in ds_path.name.lower()) and not args.allow_sealed_holdout:
        print("Refusing sealed/holdout dataset without --allow-sealed-holdout", file=sys.stderr)
        return 2

    dataset = json.loads(ds_path.read_text(encoding="utf-8"))
    if dataset.get("sealed") and not args.allow_sealed_holdout:
        print("Dataset marked sealed=true; pass --allow-sealed-holdout", file=sys.stderr)
        return 2

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    configs = build_configs(
        None if args.dict_only else args.qwen06,
        None if args.dict_only else args.qwen17,
    )
    if args.only:
        allowed = set(args.only)
        configs = [c for c in configs if c["name"] in allowed]

    scratch = Path(tempfile.mkdtemp(prefix="keyboop-sealed-4-4-"))
    try:
        results: Dict[str, Dict[str, Any]] = {}
        need_compile = any(
            not (args.resume and (out_dir / f"{c['name']}.json").is_file())
            for c in configs
        )
        binary = compile_swift_driver(scratch) if need_compile else None

        # Group configs by model path so each GGUF loads once cleanly and tears down cleanly
        by_model: Dict[Optional[str], List[Dict[str, Any]]] = defaultdict(list)
        for c in configs:
            by_model[c.get("model")].append(c)

        for model_path, group_cfgs in by_model.items():
            to_run = []
            for c in group_cfgs:
                out_file = out_dir / f"{c['name']}.json"
                if args.resume and out_file.is_file():
                    print(f"[4.4] Reusing cached {c['name']} ({out_file})", flush=True)
                    results[c["name"]] = json.loads(out_file.read_text(encoding="utf-8"))
                else:
                    to_run.append(c)
            if not to_run:
                continue
            assert binary is not None
            if model_path is None:
                for c in to_run:
                    results[c["name"]] = run_config(
                        binary, ds_path, c, out_dir / f"{c['name']}.json",
                        allow_sealed=args.allow_sealed_holdout, server=None,
                    )
            else:
                print(f"[4.4] Starting isolated llama-server for {Path(model_path).name} on 127.0.0.1:{args.port}...", flush=True)
                with LlamaServerSession(args.server, model_path, args.port, ctx_size=512, gpu_layers=99) as srv:
                    print(f"[4.4] Server ready in {srv.startup_ms} ms (RSS={srv.rss_after_load_mib} MiB)", flush=True)
                    for c in to_run:
                        results[c["name"]] = run_config(
                            binary, ds_path, c, out_dir / f"{c['name']}.json",
                            allow_sealed=args.allow_sealed_holdout, server=srv,
                        )
                print(f"[4.4] Cleanly stopped llama-server for {Path(model_path).name}.", flush=True)

        # Preserve canonical config order
        ordered_results = {c["name"]: results[c["name"]] for c in configs if c["name"] in results}

        if "baseline" in ordered_results:
            print(f"[4.4] Computing paired {args.resamples}-resample family-clustered 95% bootstrap CIs...", flush=True)
            boot = bootstrap_summary(dataset, ordered_results, n_resamples=args.resamples)
            passport = {
                "dataset_path": str(ds_path.relative_to(REPO_ROOT)) if ds_path.is_relative_to(REPO_ROOT) else ds_path.name,
                "dataset_sha256": sha256_file(ds_path),
                "dataset_split": dataset.get("split"),
                "dataset_sealed": dataset.get("sealed"),
                "n_positions": len(dataset["positions"]),
                "n_passages": len([p for p in dataset["passages"] if p.get("replay_eligible", True)]),
                "platform": platform.machine(),
                "configs": {
                    name: {
                        "policy": ordered_results[name]["policy"],
                        "nextWordLoadSource": ordered_results[name]["nextWordLoadSource"],
                        "modelConfidenceComp": ordered_results[name].get("modelConfidenceComp"),
                        "modelConfidenceNext": ordered_results[name].get("modelConfidenceNext"),
                        "readyTimeMS": ordered_results[name].get("readyTimeMS"),
                        "peakRSSMB": ordered_results[name].get("peakRSSMB"),
                        "server_startup_ms": ordered_results[name].get("server_startup_ms"),
                        "server_rss_after_load_mib": ordered_results[name].get("server_rss_after_load_mib"),
                        "server_peak_rss_mib": ordered_results[name].get("server_peak_rss_mib"),
                        "posModelQueries": ordered_results[name].get("posModelQueries"),
                        "idealModelQueries": ordered_results[name].get("idealModelQueries"),
                        "ms120ModelQueries": ordered_results[name].get("ms120ModelQueries"),
                        "wall_seconds": ordered_results[name].get("wall_seconds"),
                    }
                    for name in ordered_results
                },
                "bootstrap": boot,
            }
            summary_path = out_dir / "summary_4_4.json"
            summary_path.write_text(json.dumps(passport, indent=2, ensure_ascii=False), encoding="utf-8")
            print(f"[4.4] Wrote complete summary to {summary_path}", flush=True)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
