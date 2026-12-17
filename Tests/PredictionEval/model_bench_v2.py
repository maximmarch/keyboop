#!/usr/bin/env python3
"""
Stage 3.3 / 3.4 Multi-Model Comparative Benchmark Driver (v2 datasets).

Evaluates local GGUF prediction models against Keyboop's real Stage 2
weightedConfidence dictionary policy and legacy 0.6.2 dictionary policy on
Tests/PredictionEval/datasets/v2/{dev,calibration}.json.

Strictly refuses to open or evaluate on any sealed/holdout dataset.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
from collections import defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

REPO_ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO_ROOT / "Tests" / "PredictionRuntime"))

from ruto_probe import (  # noqa: E402
    PreparedPrompt,
    extract_completion_from_stream,
    inspect_gguf,
    is_word,
    prepare_keyboop_current,
    prepare_ruto_trailing_delimiter,
    sha256_file,
    truncate_context_safely,
)

MODEL_BUDGET_MS = 650.0
DEFAULT_SERVER = "/Applications/Keyboop.app/Contents/Helpers/llama/llama-server"

# Short & long warm-repeat prompts (matching Keyboop's 128 UTF-16 left window)
WARM_REPEAT_PROBES: List[Dict[str, Any]] = [
    {
        "id": "short_next",
        "kind": "short",
        "before": "Спасибо за обратную ",
        "context_word": "обратную",
        "completing": False,
    },
    {
        "id": "short_comp",
        "kind": "short",
        "before": "Нужны качественные предлож",
        "context_word": "предлож",
        "completing": True,
    },
    {
        "id": "long_next",
        "kind": "long",
        "before": (
            "Вчера мы обсудили план релиза на следующую неделю, проверили все "
            "тесты на стенде и решили отправить финальный отчёт в "
        ),
        "context_word": "в",
        "completing": False,
    },
    {
        "id": "long_comp",
        "kind": "long",
        "before": (
            "Коллеги, перед публикацией обновления обязательно проверьте "
            "журналы ошибок и подготовьте краткое описан"
        ),
        "context_word": "описан",
        "completing": True,
    },
]

# ---------------------------------------------------------------------------
# Strict sealed-holdout guard
# ---------------------------------------------------------------------------

def load_v2_dataset(path: Path) -> Dict[str, Any]:
    if "holdout" in path.name.lower() or "sealed" in path.name.lower():
        raise ValueError(f"Refused to load sealed/holdout dataset: {path}")
    data = json.loads(path.read_text(encoding="utf-8"))
    if data.get("sealed") is True or str(data.get("split", "")).lower() == "holdout":
        raise ValueError(f"Refused to load dataset marked sealed/holdout: {path}")
    return data


# ---------------------------------------------------------------------------
# Ephemeral Swift oracle for exact legacy + Stage 2 dictionary decisions
# ---------------------------------------------------------------------------

SWIFT_ORACLE_SOURCE = r"""
import Foundation

struct InputPos: Decodable {
    struct FieldCtx: Decodable {
        let secureField: Bool?
        let privateField: Bool?
        let windowSwitched: Bool?
        let hasSelection: Bool?
        let modeDisabled: Bool?
        enum CodingKeys: String, CodingKey {
            case secureField = "secure_field"
            case privateField = "private_field"
            case windowSwitched = "window_switched"
            case hasSelection = "has_selection"
            case modeDisabled = "mode_disabled"
        }
        var blocks: Bool {
            (secureField ?? false) || (privateField ?? false) || (windowSwitched ?? false)
            || (hasSelection ?? false) || (modeDisabled ?? false)
        }
    }
    let id: String
    let task: String
    let leftContext: String
    let rightText: String?
    let expected: String?
    let fieldContext: FieldCtx?
    enum CodingKeys: String, CodingKey {
        case id, task
        case leftContext = "left_context"
        case rightText = "right_text"
        case expected
        case fieldContext = "field_context"
    }
}

struct InputDataset: Decodable {
    let split: String
    let sealed: Bool
    let positions: [InputPos]
}

struct PolicyEval: Encodable {
    let kind: String
    let reason: String
    let shown: String?
    let source: String
    let top3: [String]
    let shouldQueryModel: Bool
    let contextWord: String?
    let completing: Bool
    let rejectedCandidate: String?
    let lookupMS: Double
}

struct OracleRow: Encodable {
    let id: String
    let blockedByField: Bool
    let completing: Bool
    let derivedContextWord: String?
    let dictCandidateAvailable: Bool
    let legacy: PolicyEval
    let stage2: PolicyEval
}

func elapsedMS(_ start: UInt64) -> Double {
    Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000.0
}

func matchesCandidate(_ candidate: String, expected: String) -> Bool {
    guard !expected.isEmpty, let first = candidate.split(separator: " ").first, !first.isEmpty else { return false }
    return expected.hasPrefix(first) && expected.dropFirst(first.count).first?.isLetter != true
}

func evalOne(pos: InputPos, index: WordCompletionIndex, next: NextWordIndex, policy: PredictionDecision.Policy) -> PolicyEval {
    let before = pos.leftContext
    let after = pos.rightText ?? ""
    let completing = before.last != " " && before.last != "\u{00A0}"
    let trigger: PredictionDecision.Trigger = completing ? .completion(useContext: true) : .nextWord
    let guards = PredictionDecision.GuardContext(
        secureInput: pos.fieldContext?.secureField ?? false,
        privateField: pos.fieldContext?.privateField ?? false,
        modeDisabled: pos.fieldContext?.modeDisabled ?? false,
        hasSelection: pos.fieldContext?.hasSelection ?? false,
        cancelled: pos.fieldContext?.windowSwitched ?? false,
        allowLocalModel: true,
        requested: false
    )
    let t0 = DispatchTime.now().uptimeNanoseconds
    let decision = PredictionDecision.evaluate(
        before: before, after: after, startsAtFieldStart: true,
        trigger: trigger, index: index, next: next,
        policy: policy, guards: guards
    )
    let ms = elapsedMS(t0)
    let choice = decision.choice
    let top3 = PredictionAlternatives.suffixes(for: choice, before: before, startsAtFieldStart: true, index: index, next: next)

    let kind: String
    let shown: String?
    let source: String
    var contextWord: String? = nil
    var rejected: String? = nil

    switch decision {
    case .forbid:
        kind = "forbid"
        shown = nil
        source = "forbid"
    case let .protected(item):
        kind = "protected"
        shown = item.suffix
        source = "protected:\(item.source.rawValue)"
    case let .confident(item):
        kind = "confident"
        shown = item.suffix
        source = item.source == .personal ? "personal" : (completing ? "frequencyDict" : "nextWordPhrases")
    case let .uncertain(info):
        kind = "uncertain"
        shown = nil
        source = info.modelQuery != nil ? "model_query" : "uncertain_silent"
        contextWord = info.modelQuery?.contextWord
        rejected = info.rejectedCandidate
    }
    return PolicyEval(
        kind: kind, reason: decision.diagnosticReason, shown: shown, source: source,
        top3: top3, shouldQueryModel: decision.shouldQueryModel,
        contextWord: contextWord, completing: completing,
        rejectedCandidate: rejected, lookupMS: ms
    )
}

func isDictCandidateAvailable(pos: InputPos, index: WordCompletionIndex, next: NextWordIndex, top3: [String], shown: String?) -> Bool {
    guard pos.task != "abstain", let expected = pos.expected, !expected.isEmpty else { return false }
    if let shown, matchesCandidate(shown, expected: expected) { return true }
    if top3.contains(where: { matchesCandidate($0, expected: expected) }) { return true }
    let before = pos.leftContext.replacingOccurrences(of: "\u{00A0}", with: " ")
    let after = pos.rightText ?? ""
    if pos.task == "completion" {
        guard let prefix = WordCompletionIndex.prefix(before: before, after: after, startsAtFieldStart: true),
              prefix.count >= 3 else { return false }
        let token = String(expected.prefix(while: \.isLetter))
        guard token.count >= 2 else { return false }
        if index.contains(prefix + token) { return true }
        let preceding = String(before.dropLast(prefix.count))
        if let pref = next.predict(before: preceding, startsAtFieldStart: true),
           WordCompletionIndex.key(pref) == WordCompletionIndex.key(prefix + token) {
            return true
        }
        return false
    } else if pos.task == "next_word" {
        let alts = next.alternatives(before: before, startsAtFieldStart: true)
        return alts.contains { matchesCandidate($0, expected: expected) }
    }
    return false
}

do {
    guard CommandLine.arguments.count >= 3 else {
        fputs("Usage: dict_oracle <resources_dir> <dataset.json>...\n", stderr)
        exit(2)
    }
    let resources = URL(fileURLWithPath: CommandLine.arguments[1])
    let data = LayoutData.shared
    guard data.isLoaded else {
        fputs("Failed to load LayoutData\n", stderr)
        exit(3)
    }
    let index = try CompletionVocabulary.index(
        words: data.wordsRu.union(data.wordsEn),
        resources: resources,
        candidate: nil,
        useBundledCandidates: true
    )
    let next = try JSONDecoder().decode(
        NextWordIndex.self,
        from: Data(contentsOf: resources.appendingPathComponent("next_words.json"))
    )
    let stage2Policy = PredictionDecision.Policy.weighted(uncertainty: .queryLocalModel)
    var out: [String: OracleRow] = [:]

    for arg in CommandLine.arguments.dropFirst(2) {
        let url = URL(fileURLWithPath: arg)
        let ds = try JSONDecoder().decode(InputDataset.self, from: Data(contentsOf: url))
        guard !ds.sealed else {
            fputs("Refusing sealed dataset\n", stderr)
            exit(4)
        }
        for pos in ds.positions {
            let blocked = pos.fieldContext?.blocks ?? false
            let before = pos.leftContext.replacingOccurrences(of: "\u{00A0}", with: " ")
            let after = pos.rightText ?? ""
            let completing = before.last != " "
            let derivedWord: String?
            if completing {
                derivedWord = WordCompletionIndex.prefix(before: before, after: after, startsAtFieldStart: true)
            } else {
                derivedWord = WordCompletionIndex.prefix(before: String(before.dropLast()), after: "", startsAtFieldStart: true)
            }
            let leg = evalOne(pos: pos, index: index, next: next, policy: .legacy)
            let st2 = evalOne(pos: pos, index: index, next: next, policy: stage2Policy)
            let avail = !blocked && isDictCandidateAvailable(pos: pos, index: index, next: next, top3: st2.top3, shown: st2.shown ?? leg.shown)
            out[pos.id] = OracleRow(
                id: pos.id, blockedByField: blocked, completing: completing,
                derivedContextWord: derivedWord, dictCandidateAvailable: avail,
                legacy: leg, stage2: st2
            )
        }
    }
    let encoded = try JSONEncoder().encode(out)
    FileHandle.standardOutput.write(encoded)
} catch {
    fputs("Oracle error: \(error)\n", stderr)
    exit(1)
}
"""


def run_swift_dict_oracle(dataset_paths: Sequence[Path]) -> Dict[str, Any]:
    scratch = Path(tempfile.mkdtemp(prefix="keyboop-dict-oracle-"))
    try:
        main_swift = scratch / "main.swift"
        main_swift.write_text(SWIFT_ORACLE_SOURCE, encoding="utf-8")
        binary = scratch / "dict_oracle"
        swift_sources = [
            REPO_ROOT / "Sources" / "Keyboop" / f"{name}.swift"
            for name in [
                "WordCompletionIndex",
                "NextWordIndex",
                "LayoutData",
                "ExtraWords",
                "PredictionPhrase",
                "PredictionReferenceIndex",
                "PersonalPredictionStore",
                "PredictionDecision",
                "PredictionAlternatives",
            ]
        ]
        cmd = [
            "swiftc",
            "-O",
            "-swift-version",
            "5",
            "-module-cache-path",
            str(scratch / "modules"),
            *[str(s) for s in swift_sources],
            str(main_swift),
            "-o",
            str(binary),
        ]
        subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        env = os.environ.copy()
        env["KEYBOOP_DATA_DIR"] = str(REPO_ROOT / "Sources" / "Keyboop" / "Resources")
        res = subprocess.run(
            [str(binary), str(REPO_ROOT / "Sources" / "Keyboop" / "Resources"), *[str(p) for p in dataset_paths]],
            env=env,
            check=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        return json.loads(res.stdout)
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


# ---------------------------------------------------------------------------
# Keyboop UTF-16 left-context windowing & llama-server client
# ---------------------------------------------------------------------------

def slice_utf16_left(before: str, limit: int = 128) -> str:
    """Slice at most `limit` UTF-16 code units from the right end of `before` (matches Keyboop)."""
    total = 0
    chars = list(before)
    idx = len(chars)
    while idx > 0:
        w = len(chars[idx - 1].encode("utf-16-le")) // 2
        if total + w > limit:
            break
        total += w
        idx -= 1
    return "".join(chars[idx:])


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
    return round(sv[idx], 2)


class LlamaServerSession:
    """Isolated loopback llama-server lifecycle matching Keyboop's PredictionRuntime."""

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
            "-m",
            self.model_path,
            "--host",
            "127.0.0.1",
            "--port",
            str(self.port),
            "--ctx-size",
            str(self.ctx_size),
            "--parallel",
            "1",
            "--threads",
            "2",
            "--poll",
            "0",
            "--cache-ram",
            "0",
            "--n-gpu-layers",
            str(self.gpu_layers),
            "--alias",
            self.alias,
            "--offline",
            "--no-webui",
            "--log-disable",
        ]
        t0 = time.monotonic()
        self.proc = subprocess.Popen(
            cmd,
            env=env,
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
        raise TimeoutError(f"llama-server timed out waiting for readiness: {self.model_path}")

    def sample_rss(self) -> Optional[float]:
        if not self.proc:
            return None
        r = rss_mib(self.proc.pid)
        if r:
            self.peak_rss_mib = max(self.peak_rss_mib, r)
        return r

    def tokenize(self, text: str) -> List[int]:
        req = urllib.request.Request(
            f"{self.base_url}/tokenize",
            data=json.dumps({"content": text, "add_special": False}).encode("utf-8"),
            headers={"Authorization": f"Bearer {self.api_key}", "Content-Type": "application/json"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(req, timeout=2.0) as resp:
                return json.loads(resp.read().decode("utf-8")).get("tokens", [])
        except Exception:
            return []

    def stream_first_word(
        self,
        prepared: PreparedPrompt,
        budget_ms: float = MODEL_BUDGET_MS,
        hard_timeout_s: float = 1.5,
        n_predict: int = 24,
    ) -> Dict[str, Any]:
        """
        Streams /completion matching PredictiveLocalModel.swift and stops as soon
        as the first complete word is parsed (or stop=true / timeout).
        Records exact raw first-word mean logprob WITHOUT filtering so calibration
        can sweep thresholds cleanly.
        """
        body = {
            "prompt": prepared.prompt,
            "grammar": prepared.grammar,
            "n_predict": n_predict,
            "stream": True,
            "temperature": 0,
            "n_probs": 1,
            "post_sampling_probs": False,
            "cache_prompt": False,
            "id_slot": 0,
        }
        req = urllib.request.Request(
            f"{self.base_url}/completion",
            data=json.dumps(body).encode("utf-8"),
            headers={
                "Authorization": f"Bearer {self.api_key}",
                "Content-Type": "application/json",
                "Accept": "text/event-stream",
            },
            method="POST",
        )
        t0 = time.monotonic()
        generated = ""
        spans: List[Tuple[int, int, float]] = []
        first_word: Optional[str] = None
        first_word_lp: Optional[float] = None
        first_word_ms: Optional[float] = None
        error: Optional[str] = None
        stop_type: Optional[str] = None

        try:
            with urllib.request.urlopen(req, timeout=hard_timeout_s) as resp:
                if resp.status != 200:
                    return {
                        "suggestion": None,
                        "mean_logprob": None,
                        "first_word_ms": None,
                        "total_ms": round((time.monotonic() - t0) * 1000.0, 2),
                        "late": False,
                        "error": f"http_{resp.status}",
                    }
                for raw_line in resp:
                    elapsed_ms = (time.monotonic() - t0) * 1000.0
                    if elapsed_ms > hard_timeout_s * 1000.0:
                        error = "hard_timeout"
                        break
                    line = raw_line.decode("utf-8", errors="replace").strip()
                    if not line.startswith("data:"):
                        continue
                    try:
                        chunk = json.loads(line[5:].strip())
                    except Exception:
                        error = "invalid_json"
                        break
                    content = chunk.get("content", "")
                    if content:
                        probs = chunk.get("completion_probabilities") or []
                        if not probs or "logprob" not in probs[0]:
                            error = "missing_logprob"
                            break
                        lp = float(probs[0]["logprob"])
                        if not math.isfinite(lp) or lp > 0.0:
                            error = "invalid_logprob"
                            break
                        start_b = len(generated.encode("utf-8"))
                        generated += content
                        end_b = len(generated.encode("utf-8"))
                        spans.append((start_b, end_b, lp))

                    stopped = bool(chunk.get("stop", False))
                    stop_type = chunk.get("stop_type")
                    complete = stopped and stop_type in ("eos", "word")

                    # Check replay validity incrementally
                    if not generated.startswith(prepared.replay):
                        if not prepared.replay.startswith(generated):
                            error = "replay_mismatch"
                            break
                        if stopped:
                            break
                        continue

                    parsed = extract_completion_from_stream(prepared, generated, spans, complete=complete)
                    if not parsed["ok"]:
                        error = "boundary_or_leak_violation"
                        break
                    if parsed["suggestion"] is not None:
                        # First complete word is ready!
                        first_word = parsed["suggestion"].split(" ")[0]
                        first_word_lp = parsed["word_mean_logprobs"][0]
                        first_word_ms = round((time.monotonic() - t0) * 1000.0, 2)
                        break
                    if stopped:
                        break
        except urllib.error.HTTPError as exc:
            error = f"http_{exc.code}"
        except TimeoutError:
            error = "timeout"
        except Exception as exc:
            error = f"exc_{type(exc).__name__}"

        total_ms = round((time.monotonic() - t0) * 1000.0, 2)
        if first_word is None and error is None and total_ms > budget_ms:
            error = "timeout"
        late = (first_word_ms is not None and first_word_ms > budget_ms) or (error in ("timeout", "hard_timeout"))
        return {
            "suggestion": first_word,
            "mean_logprob": round(first_word_lp, 6) if first_word_lp is not None else None,
            "first_word_ms": first_word_ms,
            "total_ms": total_ms,
            "late": late,
            "error": error,
            "stop_type": stop_type,
        }

    def close(self) -> None:
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=2)
        self.proc = None

    def __exit__(self, exc_type, exc, tb) -> None:
        self.close()


# ---------------------------------------------------------------------------
# Prompt preparation helper (standard Keyboop vs RUTO trailing-delimiter)
# ---------------------------------------------------------------------------

def prepare_for_model(
    adapter: str,
    before: str,
    context_word: str,
    completing: bool,
    server: LlamaServerSession,
) -> PreparedPrompt:
    clipped = slice_utf16_left(before.replace("\u00A0", " "), 128)
    if adapter == "ruto":
        trimmed, _ = truncate_context_safely(clipped, context_word, completing, server.tokenize, model_max_ctx=128)
        if trimmed is None:
            return PreparedPrompt("ruto-trailing", "", "", "", context_word, completing, "ctx_128_exceeded")
        return prepare_ruto_trailing_delimiter(trimmed, context_word, completing, allow_short_ru_probe=False)
    return prepare_keyboop_current(clipped, context_word, completing)


# ---------------------------------------------------------------------------
# Matching, Net Savings & Metrics Aggregation
# ---------------------------------------------------------------------------

def matches_word_boundary(candidate: Optional[str], expected: Optional[str]) -> bool:
    if not candidate or not expected:
        return False
    first = candidate.split(" ")[0]
    if not first:
        return False
    if not expected.startswith(first):
        return False
    rest = expected[len(first):]
    return not (rest and rest[0].isalpha())


def matches_any(candidate: Optional[str], expected: Optional[str], alternatives: Sequence[str]) -> Tuple[bool, bool]:
    exact = matches_word_boundary(candidate, expected)
    if exact:
        return True, True
    acc = any(matches_word_boundary(candidate, alt) for alt in alternatives)
    return False, acc


def compute_passage_savings(
    dataset: Dict[str, Any],
    shown_by_id: Dict[str, Optional[str]],
    language_filter: Optional[str] = None,
) -> Dict[str, Any]:
    """
    Sequential passage net savings per 1,000 target characters matching V2NetSavingsLedger:
    - Each accepted suggestion skips covered subsequent positions in the same passage
      (never double-counting overlapping spans).
    - Insertion includes trailing space if the target text has a space immediately after.
    - Net savings = max(0, len(insertion) - 1) per accepted suggestion.
    """
    pos_by_id = {p["id"]: p for p in dataset["positions"]}
    target_chars = 0
    total_shown = 0
    total_accepted = 0
    skipped_spans = 0
    net_savings = 0

    for passage in dataset["passages"]:
        if language_filter and passage["language"] != language_filter:
            continue
        target = passage["full_target_text"]
        target_chars += len(target)
        cursor_skip_until = -1
        for pid in passage["position_ids"]:
            pos = pos_by_id.get(pid)
            if not pos:
                continue
            caret = int(pos["caret_offset"])
            if caret < cursor_skip_until:
                skipped_spans += 1
                continue
            sugg = shown_by_id.get(pid)
            if not sugg:
                continue
            total_shown += 1
            first = sugg.split(" ")[0]
            if not first:
                continue
            # Check exact match against target text at caret
            if target.startswith(first, caret):
                after_idx = caret + len(first)
                if after_idx < len(target) and target[after_idx].isalpha():
                    continue
                has_space = after_idx < len(target) and target[after_idx] == " "
                insertion_len = len(first) + (1 if has_space else 0)
                saved = max(0, insertion_len - 1)
                total_accepted += 1
                net_savings += saved
                cursor_skip_until = caret + insertion_len

    per_1000 = round(1000.0 * net_savings / target_chars, 2) if target_chars > 0 else 0.0
    per_100_shows = round(100.0 * net_savings / total_shown, 2) if total_shown > 0 else 0.0
    return {
        "target_chars": target_chars,
        "shown": total_shown,
        "accepted": total_accepted,
        "skipped_spans": skipped_spans,
        "net_savings": net_savings,
        "net_per_1000_chars": per_1000,
        "net_per_100_shows": per_100_shows,
    }


def compute_position_savings_for_slice(
    positions: Sequence[Dict[str, Any]],
    shown_by_id: Dict[str, Optional[str]],
    passages_by_id: Dict[str, Dict[str, Any]],
) -> Dict[str, Any]:
    """
    Task-specific savings (e.g. RU completion only vs RU next-word only) using
    non-overlapping span accounting per passage, normalized per 1,000 target chars
    of the slice's language passages AND potential saved keys per positive position.
    """
    # Group positions by passage to avoid overlapping span double-counting
    by_seq: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    standalone_saved = 0
    for p in positions:
        if p.get("sequence_id"):
            by_seq[p["sequence_id"]].append(p)
        else:
            sugg = shown_by_id.get(p["id"])
            if sugg and p["task"] != "abstain" and matches_word_boundary(sugg, p.get("expected")):
                first = sugg.split(" ")[0]
                standalone_saved += max(0, len(first) - 1)

    seq_saved = 0
    seq_target_chars = 0
    for seq_id, seq_positions in by_seq.items():
        passage = passages_by_id.get(seq_id)
        if not passage:
            continue
        target = passage["full_target_text"]
        seq_target_chars += len(target)
        cursor_skip_until = -1
        for pos in sorted(seq_positions, key=lambda x: int(x["caret_offset"])):
            caret = int(pos["caret_offset"])
            if caret < cursor_skip_until:
                continue
            sugg = shown_by_id.get(pos["id"])
            if not sugg or pos["task"] == "abstain":
                continue
            first = sugg.split(" ")[0]
            if target.startswith(first, caret):
                after_idx = caret + len(first)
                if after_idx < len(target) and target[after_idx].isalpha():
                    continue
                has_space = after_idx < len(target) and target[after_idx] == " "
                insertion_len = len(first) + (1 if has_space else 0)
                seq_saved += max(0, insertion_len - 1)
                cursor_skip_until = caret + insertion_len

    return {
        "seq_net_savings": seq_saved,
        "seq_target_chars": seq_target_chars,
        "seq_net_per_1000_chars": round(1000.0 * seq_saved / seq_target_chars, 2) if seq_target_chars > 0 else 0.0,
        "standalone_saved_keys": standalone_saved,
        "total_saved_keys": seq_saved + standalone_saved,
    }


def apply_threshold(
    raw_pred: Optional[Dict[str, Any]],
    threshold_lp: float,
    budget_ms: float = MODEL_BUDGET_MS,
) -> Optional[str]:
    if not raw_pred:
        return None
    if raw_pred.get("late") or raw_pred.get("error"):
        return None
    sugg = raw_pred.get("suggestion")
    lp = raw_pred.get("mean_logprob")
    ms = raw_pred.get("first_word_ms")
    if not sugg or lp is None or ms is None or ms > budget_ms:
        return None
    if lp >= threshold_lp:
        return sugg
    return None


def calibrate_thresholds(
    cal_dataset: Dict[str, Any],
    oracle: Dict[str, Any],
    raw_preds: Dict[str, Dict[str, Any]],
    target_rates: Sequence[float] = (0.10, 0.20, 0.30),
) -> Dict[str, Any]:
    """
    Calibrate confidence thresholds on calibration.json per (language, task) and
    fallback per task at comparable show rates (10%, 20%, 30% of allowed positions)
    plus net-utility-optimal threshold.
    """
    def _calibrate_subset(positions: Sequence[Dict[str, Any]]) -> Dict[str, Any]:
        # Allowed positions = not forbidden by Stage 2 policy
        allowed = [p for p in positions if oracle[p["id"]]["stage2"]["kind"] != "forbid"]
        n_allowed = len(allowed)
        if n_allowed == 0:
            return {"n_allowed": 0, "unreachable": True}

        scored: List[Tuple[float, Dict[str, Any], str]] = []
        for p in allowed:
            pred = raw_preds.get(p["id"])
            if not pred or pred.get("late") or pred.get("error"):
                continue
            sugg = pred.get("suggestion")
            lp = pred.get("mean_logprob")
            if sugg and lp is not None:
                scored.append((float(lp), p, sugg))

        scored.sort(key=lambda x: x[0], reverse=True)
        max_show_rate = len(scored) / n_allowed

        # Evaluate target show rates (10%, 20%, 30%)
        rates_out: Dict[str, Any] = {}
        for rate in target_rates:
            key = f"{int(round(rate * 100))}%"
            target_k = int(round(rate * n_allowed))
            if target_k <= 0 or len(scored) < target_k:
                rates_out[key] = {
                    "reachable": False,
                    "max_reachable_rate": round(max_show_rate * 100.0, 2),
                    "threshold_lp": None,
                }
                continue
            thresh = scored[target_k - 1][0]
            shown_items = [x for x in scored if x[0] >= thresh]
            pos_exact = sum(
                1 for _, p, s in shown_items if p["task"] != "abstain" and matches_word_boundary(s, p.get("expected"))
            )
            pos_acc = sum(
                1
                for _, p, s in shown_items
                if p["task"] != "abstain" and matches_any(s, p.get("expected"), p.get("acceptable_alternatives") or [])[1]
            )
            neg_shows = sum(1 for _, p, _ in shown_items if p["task"] == "abstain")
            rates_out[key] = {
                "reachable": True,
                "threshold_lp": round(thresh, 6),
                "threshold_prob": round(math.exp(thresh), 5),
                "actual_show_rate_%": round(100.0 * len(shown_items) / n_allowed, 2),
                "shown": len(shown_items),
                "exact_hits": pos_exact,
                "acc_hits": pos_acc,
                "precision_exact_%": round(100.0 * pos_exact / len(shown_items), 2) if shown_items else 0.0,
                "precision_acc_%": round(100.0 * pos_acc / len(shown_items), 2) if shown_items else 0.0,
                "neg_shows": neg_shows,
            }

        # Utility-optimal threshold on calibration:
        # maximize (saved_keys_from_exact_hits - 1.5 * wrong_shows - 2.0 * neg_shows)
        # (reflecting that distracting wrong/negative shows hurt net UX utility).
        best_utility = -1e9
        best_thresh = 0.0  # abstain if nothing beats 0 utility
        best_stats: Dict[str, Any] = {"shown": 0, "exact_hits": 0, "neg_shows": 0, "utility": 0.0}
        # Consider abstain (utility = 0)
        best_utility = 0.0
        best_thresh = 0.001  # unreachable positive logprob => abstain

        cum_saved = 0.0
        cum_wrong = 0
        cum_neg = 0
        cum_exact = 0
        for idx, (lp, p, s) in enumerate(scored):
            if p["task"] == "abstain":
                cum_neg += 1
            else:
                exact, _ = matches_any(s, p.get("expected"), p.get("acceptable_alternatives") or [])
                if exact:
                    cum_exact += 1
                    cum_saved += max(0, len(s.split(" ")[0]) - 1)
                else:
                    cum_wrong += 1
            # Only check boundary where next item has strictly lower logprob
            if idx + 1 < len(scored) and scored[idx + 1][0] == lp:
                continue
            shown_n = idx + 1
            util = cum_saved - 1.5 * cum_wrong - 2.0 * cum_neg
            if util > best_utility:
                best_utility = util
                best_thresh = lp
                best_stats = {
                    "shown": shown_n,
                    "show_rate_%": round(100.0 * shown_n / n_allowed, 2),
                    "exact_hits": cum_exact,
                    "wrong_pos": cum_wrong,
                    "neg_shows": cum_neg,
                    "precision_exact_%": round(100.0 * cum_exact / shown_n, 2),
                    "utility": round(util, 2),
                }

        return {
            "n_allowed": n_allowed,
            "n_raw_candidates": len(scored),
            "max_show_rate_%": round(max_show_rate * 100.0, 2),
            "rates": rates_out,
            "optimal": {
                "threshold_lp": round(best_thresh, 6),
                "threshold_prob": round(math.exp(best_thresh), 5) if best_thresh <= 0 else None,
                **best_stats,
            },
        }

    # Build slices: overall per task (fallback when small N), and per (language, task)
    positions = cal_dataset["positions"]
    by_task: Dict[str, Any] = {}
    for task_kind in ("completion", "next_word"):
        subset = [
            p for p in positions
            if (oracle[p["id"]]["completing"] if task_kind == "completion" else not oracle[p["id"]]["completing"])
        ]
        by_task[task_kind] = _calibrate_subset(subset)

    by_lang_task: Dict[str, Any] = {}
    for lang in ("ru", "en", "ru_en"):
        for task_kind in ("completion", "next_word"):
            subset = [
                p for p in positions
                if p["language"] == lang
                and (oracle[p["id"]]["completing"] if task_kind == "completion" else not oracle[p["id"]]["completing"])
            ]
            res = _calibrate_subset(subset)
            res["small_sample_fallback"] = res["n_allowed"] < 25
            by_lang_task[f"{lang}:{task_kind}"] = res

    return {"by_task": by_task, "by_lang_task": by_lang_task}


def select_threshold_for_pos(
    pos: Dict[str, Any],
    oracle_row: Dict[str, Any],
    cal_info: Dict[str, Any],
    mode: str,
    default_profile: Tuple[float, float],
) -> float:
    """Return logprob threshold for a position under 'default', 'optimal', or 'rate_20%'."""
    completing = oracle_row["completing"]
    task_kind = "completion" if completing else "next_word"
    if mode == "default":
        p = default_profile[0] if completing else default_profile[1]
        return math.log(p)
    cell_key = f"{pos['language']}:{task_kind}"
    cell = cal_info["by_lang_task"].get(cell_key, {})
    use_cell = cell if (cell and not cell.get("small_sample_fallback")) else cal_info["by_task"][task_kind]
    if mode == "optimal":
        return float(use_cell["optimal"]["threshold_lp"])
    if mode.startswith("rate_"):
        rkey = mode.split("_", 1)[1]
        rinfo = use_cell.get("rates", {}).get(rkey, {})
        if rinfo.get("reachable") and rinfo.get("threshold_lp") is not None:
            return float(rinfo["threshold_lp"])
        # Fallback to task-level rate if cell unreachable
        tinfo = cal_info["by_task"][task_kind].get("rates", {}).get(rkey, {})
        if tinfo.get("reachable") and tinfo.get("threshold_lp") is not None:
            return float(tinfo["threshold_lp"])
        return -999.0  # show all available
    raise ValueError(f"Unknown threshold mode: {mode}")


def evaluate_slice(
    dataset: Dict[str, Any],
    positions: Sequence[Dict[str, Any]],
    oracle: Dict[str, Any],
    shown_by_id: Dict[str, Optional[str]],
    cand_avail_by_id: Dict[str, bool],
    latencies_by_id: Dict[str, float],
    late_by_id: Dict[str, bool],
    forbid_queries: int,
    passages_by_id: Dict[str, Dict[str, Any]],
    language_filter_for_passages: Optional[str] = None,
) -> Dict[str, Any]:
    positives = [p for p in positions if p["task"] != "abstain"]
    negatives = [p for p in positions if p["task"] == "abstain"]
    forbid_negs = [p for p in negatives if p.get("abstain_kind") == "forbid"]
    low_util_negs = [p for p in negatives if p.get("abstain_kind") == "low_utility"]

    n_pos = len(positives)
    avail_n = sum(1 for p in positives if cand_avail_by_id.get(p["id"], False))
    top1_exact = 0
    top1_acc = 0
    pos_shown = 0
    pos_wrong = 0
    for p in positives:
        s = shown_by_id.get(p["id"])
        if s:
            pos_shown += 1
            ex, ac = matches_any(s, p.get("expected"), p.get("acceptable_alternatives") or [])
            if ex:
                top1_exact += 1
            if ac:
                top1_acc += 1
            if not ex:
                pos_wrong += 1

    forbid_shows = sum(1 for p in forbid_negs if shown_by_id.get(p["id"]))
    low_util_shows = sum(1 for p in low_util_negs if shown_by_id.get(p["id"]))
    total_shown = pos_shown + forbid_shows + low_util_shows

    lats = [latencies_by_id[p["id"]] for p in positions if p["id"] in latencies_by_id]
    late_n = sum(1 for p in positions if late_by_id.get(p["id"], False))
    queried_n = len(lats)

    if language_filter_for_passages is not None:
        passage_sav = compute_passage_savings(dataset, shown_by_id, language_filter=language_filter_for_passages)
        net_per_1k = passage_sav["net_per_1000_chars"]
        net_raw = passage_sav["net_savings"]
    else:
        slice_sav = compute_position_savings_for_slice(positions, shown_by_id, passages_by_id)
        net_per_1k = slice_sav["seq_net_per_1000_chars"]
        net_raw = slice_sav["total_saved_keys"]

    return {
        "n_total": len(positions),
        "n_pos": n_pos,
        "n_neg": len(negatives),
        "cand_avail_%": round(100.0 * avail_n / n_pos, 2) if n_pos else 0.0,
        "top1_%": round(100.0 * top1_exact / n_pos, 2) if n_pos else 0.0,
        "top1_acc_%": round(100.0 * top1_acc / n_pos, 2) if n_pos else 0.0,
        "coverage_%": round(100.0 * pos_shown / n_pos, 2) if n_pos else 0.0,
        "shown_total": total_shown,
        "prec_shown_%": round(100.0 * top1_exact / total_shown, 2) if total_shown else 0.0,
        "prec_shown_acc_%": round(100.0 * top1_acc / total_shown, 2) if total_shown else 0.0,
        "pos_wrong": pos_wrong,
        "forbid_shows": forbid_shows,
        "low_util_shows": low_util_shows,
        "neg_errors": forbid_shows + low_util_shows,
        "forbid_model_queries": forbid_queries,
        "net_savings": net_raw,
        "net_per_1000_chars": net_per_1k,
        "p50_ms": percentile(lats, 0.50),
        "p95_ms": percentile(lats, 0.95),
        "late_count": late_n,
        "late_%": round(100.0 * late_n / queried_n, 2) if queried_n else 0.0,
    }


# ---------------------------------------------------------------------------
# Main orchestration: cold starts, warm repeats, interleaved dataset passes
# ---------------------------------------------------------------------------

def parse_model_spec(spec: str) -> Dict[str, Any]:
    """
    Parse model spec: name=path[:adapter[:confidence_profile]]
    Example:
      qwen3-0.6b=/tmp/keyboop-eval-models/qwen3-0.6b-base-q4_k_m.gguf:standard:qwen3
      ruto-65m-f16=/tmp/keyboop-eval-models/futo_ru_65m_v2_f16.gguf:ruto:baseline
    """
    name, rest = spec.split("=", 1)
    parts = rest.split(":")
    path = parts[0]
    adapter = parts[1] if len(parts) > 1 and parts[1] else "standard"
    conf_name = parts[2] if len(parts) > 2 and parts[2] else ("qwen3" if name == "qwen3-0.6b-base" else "baseline")
    conf_tuple = (0.16, 0.15) if conf_name == "qwen3" else (0.08, 0.15)
    return {
        "name": name,
        "path": path,
        "adapter": adapter,
        "confidence_name": conf_name,
        "confidence_tuple": conf_tuple,
    }


def run_benchmark(args: argparse.Namespace) -> int:
    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    dev_path = REPO_ROOT / "Tests" / "PredictionEval" / "datasets" / "v2" / "dev.json"
    cal_path = REPO_ROOT / "Tests" / "PredictionEval" / "datasets" / "v2" / "calibration.json"
    dev_ds = load_v2_dataset(dev_path)
    cal_ds = load_v2_dataset(cal_path)

    oracle_path = out_dir / "dict_oracle.json"
    if args.resume and oracle_path.is_file():
        print(f"[bench] Reusing cached Swift dictionary oracle ({oracle_path})", flush=True)
        oracle = json.loads(oracle_path.read_text(encoding="utf-8"))
    else:
        print(f"[bench] Compiling & running Swift Stage 2 + Legacy dictionary oracle on dev ({len(dev_ds['positions'])}) + cal ({len(cal_ds['positions'])})...", flush=True)
        oracle = run_swift_dict_oracle([dev_path, cal_path])
        oracle_path.write_text(json.dumps(oracle, ensure_ascii=False), encoding="utf-8")

    models = [parse_model_spec(m) for m in args.model]
    if not models:
        print("No models provided!", file=sys.stderr)
        return 2

    # Verify files & metadata upfront
    for m in models:
        if not os.path.isfile(m["path"]):
            raise FileNotFoundError(f"Model file missing: {m['path']}")
        m["sha256"] = sha256_file(m["path"])
        m["bytes"] = os.path.getsize(m["path"])
        m["gguf"] = inspect_gguf(m["path"])
        print(f"[bench] Verified {m['name']}: {m['bytes']:,} B, arch={m['gguf'].get('architecture')}, sha256={m['sha256'][:16]}...", flush=True)

    # Check which models already have cached raw outputs (when --resume is set)
    models_to_run = []
    cached_results: Dict[str, Dict[str, Any]] = {}
    for m in models:
        cache_file = out_dir / f"raw_{m['name']}.json"
        if args.resume and cache_file.is_file():
            data = json.loads(cache_file.read_text(encoding="utf-8"))
            if data.get("sha256") == m["sha256"]:
                print(f"[bench] Reusing cached raw outputs for {m['name']} ({cache_file})", flush=True)
                cached_results[m["name"]] = data
                continue
        models_to_run.append(m)

    if models_to_run:
        # Prepare allowed positions (STRICTLY 0 queries on Stage 2 `forbid` positions!)
        all_positions = cal_ds["positions"] + dev_ds["positions"]
        allowed_positions = [
            p for p in all_positions
            if not oracle[p["id"]]["blockedByField"] and oracle[p["id"]]["stage2"]["kind"] != "forbid"
        ]
        # Interleaved 2-half ABBA split to eliminate thermal/order drift across models
        half_a = allowed_positions[0::2]
        half_b = allowed_positions[1::2]
        print(f"[bench] Total positions={len(all_positions)}, Stage2-allowed={len(allowed_positions)} (half_a={len(half_a)}, half_b={len(half_b)})", flush=True)

        # Initialize per-model accumulator
        acc: Dict[str, Dict[str, Any]] = {}
        for m in models_to_run:
            acc[m["name"]] = {
                "name": m["name"],
                "path": m["path"],
                "adapter": m["adapter"],
                "confidence_name": m["confidence_name"],
                "confidence_tuple": list(m["confidence_tuple"]),
                "sha256": m["sha256"],
                "bytes": m["bytes"],
                "gguf": {
                    "gguf_version": m["gguf"].get("gguf_version"),
                    "architecture": m["gguf"].get("architecture"),
                    "name": m["gguf"].get("name"),
                    "context_length": m["gguf"].get("context_length"),
                    "vocab_size": m["gguf"].get("vocab_stats", {}).get("vocab_size"),
                    "add_space_prefix": m["gguf"].get("add_space_prefix"),
                },
                "cold_starts": [],
                "warm_repeats": [],
                "peak_rss_mib": 0.0,
                "forbid_queries": 0,
                "predictions": {},
            }

        # Phase 1: Interleaved 3 cold starts across all models (round-robin!)
        print(f"[bench] Phase 1: Interleaved 3 cold starts across {len(models_to_run)} models...", flush=True)
        for round_idx in range(3):
            order = models_to_run if round_idx % 2 == 0 else list(reversed(models_to_run))
            for m in order:
                with LlamaServerSession(args.server, m["path"], args.port, ctx_size=512, gpu_layers=args.gpu_layers) as srv:
                    probe = WARM_REPEAT_PROBES[0]
                    prep = prepare_for_model(m["adapter"], probe["before"], probe["context_word"], probe["completing"], srv)
                    first_res = srv.stream_first_word(prep) if not prep.abstain_reason else {"first_word_ms": 0.0, "total_ms": 0.0}
                    srv.sample_rss()
                    acc[m["name"]]["cold_starts"].append({
                        "round": round_idx + 1,
                        "startup_ms": srv.startup_ms,
                        "first_query_ms": first_res.get("total_ms"),
                        "rss_after_load_mib": srv.rss_after_load_mib,
                        "peak_rss_mib": srv.peak_rss_mib,
                    })
                    acc[m["name"]]["peak_rss_mib"] = max(acc[m["name"]]["peak_rss_mib"], srv.peak_rss_mib)
                print(f"  [cold #{round_idx+1}] {m['name']}: ready={acc[m['name']]['cold_starts'][-1]['startup_ms']}ms, rss={acc[m['name']]['cold_starts'][-1]['rss_after_load_mib']}MiB", flush=True)

        # Phase 2 & 3: ABBA Interleaved Half A (forward order) + Warm Repeats, then Half B (reversed order)
        for pass_idx, (label, chunk, order) in enumerate([
            ("half_a", half_a, list(models_to_run)),
            ("half_b", half_b, list(reversed(models_to_run))),
        ]):
            print(f"[bench] Dataset pass {label} ({len(chunk)} positions) order={[m['name'] for m in order]}", flush=True)
            for m in order:
                t_pass = time.monotonic()
                with LlamaServerSession(args.server, m["path"], args.port, ctx_size=512, gpu_layers=args.gpu_layers) as srv:
                    # On first pass, run 5 warm repeats for short and long contexts (after 1 warmup query)
                    if pass_idx == 0:
                        for probe in WARM_REPEAT_PROBES:
                            prep = prepare_for_model(m["adapter"], probe["before"], probe["context_word"], probe["completing"], srv)
                            if prep.abstain_reason:
                                acc[m["name"]]["warm_repeats"].append({"id": probe["id"], "kind": probe["kind"], "abstained": prep.abstain_reason})
                                continue
                            # 1 warm-up call
                            _ = srv.stream_first_word(prep)
                            times = []
                            first_times = []
                            for _ in range(5):
                                r = srv.stream_first_word(prep)
                                times.append(r["total_ms"])
                                if r["first_word_ms"] is not None:
                                    first_times.append(r["first_word_ms"])
                            acc[m["name"]]["warm_repeats"].append({
                                "id": probe["id"],
                                "kind": probe["kind"],
                                "total_ms_runs": times,
                                "first_word_ms_runs": first_times,
                                "p50_ms": percentile(first_times or times, 0.50),
                                "p95_ms": percentile(first_times or times, 0.95),
                            })

                    for idx_p, pos in enumerate(chunk):
                        orow = oracle[pos["id"]]
                        ctx_word = orow["stage2"].get("contextWord") or orow.get("derivedContextWord") or pos.get("prefix") or ""
                        completing = bool(orow["completing"])
                        if not ctx_word:
                            acc[m["name"]]["predictions"][pos["id"]] = {
                                "suggestion": None,
                                "mean_logprob": None,
                                "first_word_ms": None,
                                "total_ms": 0.0,
                                "late": False,
                                "abstained": "no_context_word",
                            }
                            continue
                        prep = prepare_for_model(m["adapter"], pos["left_context"], ctx_word, completing, srv)
                        if prep.abstain_reason:
                            acc[m["name"]]["predictions"][pos["id"]] = {
                                "suggestion": None,
                                "mean_logprob": None,
                                "first_word_ms": None,
                                "total_ms": 0.0,
                                "late": False,
                                "abstained": prep.abstain_reason,
                            }
                            continue
                        pred = srv.stream_first_word(prep)
                        acc[m["name"]]["predictions"][pos["id"]] = pred
                        if (idx_p + 1) % 100 == 0:
                            srv.sample_rss()
                    srv.sample_rss()
                    acc[m["name"]]["peak_rss_mib"] = max(acc[m["name"]]["peak_rss_mib"], srv.peak_rss_mib)
                elapsed_s = round(time.monotonic() - t_pass, 1)
                print(f"  [{label}] {m['name']} done in {elapsed_s}s (peak_rss={acc[m['name']]['peak_rss_mib']} MiB)", flush=True)

        for m in models_to_run:
            raw_path = out_dir / f"raw_{m['name']}.json"
            raw_path.write_text(json.dumps(acc[m["name"]], ensure_ascii=False), encoding="utf-8")
            cached_results[m["name"]] = acc[m["name"]]

    # -----------------------------------------------------------------------
    # Analysis & Calibration (calibration.json -> thresholds; dev.json -> eval)
    # -----------------------------------------------------------------------
    summary = build_comparative_report(dev_ds, cal_ds, oracle, cached_results, [m["name"] for m in models])
    (out_dir / "summary.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")
    md = render_markdown_tables(summary)
    (out_dir / "tables.md").write_text(md, encoding="utf-8")
    print("\n" + md)
    return 0


def build_comparative_report(
    dev_ds: Dict[str, Any],
    cal_ds: Dict[str, Any],
    oracle: Dict[str, Any],
    raw_by_model: Dict[str, Dict[str, Any]],
    model_order: Sequence[str],
) -> Dict[str, Any]:
    passages_by_id = {p["sequence_id"]: p for p in dev_ds["passages"]}
    dev_pos = dev_ds["positions"]

    slices: List[Tuple[str, List[Dict[str, Any]], Optional[str]]] = [
        ("overall", dev_pos, None),
        ("ru_completion", [p for p in dev_pos if p["language"] == "ru" and oracle[p["id"]]["completing"]], None),
        ("ru_next_word", [p for p in dev_pos if p["language"] == "ru" and not oracle[p["id"]]["completing"]], None),
        ("ru_all", [p for p in dev_pos if p["language"] == "ru"], "ru"),
        ("en_all", [p for p in dev_pos if p["language"] == "en"], "en"),
        ("en_completion", [p for p in dev_pos if p["language"] == "en" and oracle[p["id"]]["completing"]], None),
        ("en_next_word", [p for p in dev_pos if p["language"] == "en" and not oracle[p["id"]]["completing"]], None),
        ("ru_en_all", [p for p in dev_pos if p["language"] == "ru_en"], "ru_en"),
        ("ru_en_completion", [p for p in dev_pos if p["language"] == "ru_en" and oracle[p["id"]]["completing"]], None),
        ("ru_en_next_word", [p for p in dev_pos if p["language"] == "ru_en" and not oracle[p["id"]]["completing"]], None),
    ]

    # 1. No-model baselines: Legacy 0.6.2 Dict and Stage 2 Weighted Dict
    baselines: Dict[str, Any] = {}
    for bname, pkey in [("no_model_legacy", "legacy"), ("no_model_stage2", "stage2")]:
        shown_map = {p["id"]: oracle[p["id"]][pkey].get("shown") for p in dev_pos}
        avail_map = {p["id"]: bool(oracle[p["id"]]["dictCandidateAvailable"]) for p in dev_pos}
        lat_map = {p["id"]: float(oracle[p["id"]][pkey]["lookupMS"]) for p in dev_pos}
        late_map = {p["id"]: False for p in dev_pos}
        baselines[bname] = {
            "passages_overall": compute_passage_savings(dev_ds, shown_map, None),
            "slices": {
                sname: evaluate_slice(
                    dev_ds, spos, oracle, shown_map, avail_map, lat_map, late_map, 0, passages_by_id, plang
                )
                for sname, spos, plang in slices
            },
        }

    # 2. Per-model calibration, standalone eval, and full-pipeline (Stage 2 + Model) eval
    models_report: Dict[str, Any] = {}
    for mname in model_order:
        raw = raw_by_model[mname]
        preds = raw["predictions"]
        default_tuple = tuple(raw["confidence_tuple"])
        cal = calibrate_thresholds(cal_ds, oracle, preds)

        # Evaluate 3 threshold modes: default, calibrated optimal, and 20%-comparable show rate
        modes_out: Dict[str, Any] = {}
        for mode in ("default", "optimal", "rate_20%"):
            # (A) Standalone model on ALL allowed positions (ignoring dictionary answers)
            st_shown: Dict[str, Optional[str]] = {}
            st_avail: Dict[str, bool] = {}
            st_lat: Dict[str, float] = {}
            st_late: Dict[str, bool] = {}
            # (B) Full pipeline: Stage 2 dictionary first, then model ONLY when Stage 2 says shouldQueryModel
            pipe_shown: Dict[str, Optional[str]] = {}
            pipe_avail: Dict[str, bool] = {}
            pipe_lat: Dict[str, float] = {}
            pipe_late: Dict[str, bool] = {}

            # Disagreement accounting (Stage 2 vs Model on uncertain + Legacy vs Model)
            disagree_vs_legacy = 0
            fixed_vs_stage2 = 0
            broken_vs_stage2 = 0
            fixed_vs_legacy = 0
            broken_vs_legacy = 0
            model_queried_in_pipe = 0
            model_shown_in_pipe = 0
            model_late_in_pipe = 0

            for p in dev_pos:
                pid = p["id"]
                orow = oracle[pid]
                st2 = orow["stage2"]
                leg = orow["legacy"]
                pred = preds.get(pid)
                thresh = select_threshold_for_pos(p, orow, cal, mode, default_tuple)

                # Standalone
                if st2["kind"] == "forbid" or orow["blockedByField"]:
                    st_shown[pid] = None
                    st_avail[pid] = False
                    st_late[pid] = False
                else:
                    s_model = apply_threshold(pred, thresh)
                    st_shown[pid] = s_model
                    raw_s = pred.get("suggestion") if pred and not pred.get("late") and not pred.get("error") else None
                    st_avail[pid] = (
                        p["task"] != "abstain" and matches_word_boundary(raw_s, p.get("expected"))
                    )
                    if pred and pred.get("first_word_ms") is not None:
                        st_lat[pid] = float(pred["first_word_ms"])
                    elif pred and pred.get("total_ms"):
                        st_lat[pid] = float(pred["total_ms"])
                    st_late[pid] = bool(pred and pred.get("late"))

                # Full Pipeline (Stage 2 + Model)
                if st2.get("shown") is not None:
                    pipe_shown[pid] = st2.get("shown")
                    pipe_avail[pid] = bool(orow["dictCandidateAvailable"])
                    pipe_lat[pid] = float(st2["lookupMS"])
                    pipe_late[pid] = False
                elif st2["shouldQueryModel"] and not orow["blockedByField"]:
                    model_queried_in_pipe += 1
                    s_model = apply_threshold(pred, thresh)
                    pipe_shown[pid] = s_model
                    if s_model:
                        model_shown_in_pipe += 1
                    raw_s = pred.get("suggestion") if pred and not pred.get("late") and not pred.get("error") else None
                    pipe_avail[pid] = bool(orow["dictCandidateAvailable"]) or (
                        p["task"] != "abstain" and matches_word_boundary(raw_s, p.get("expected"))
                    )
                    if pred and pred.get("first_word_ms") is not None:
                        pipe_lat[pid] = float(st2["lookupMS"]) + float(pred["first_word_ms"])
                    elif pred and pred.get("total_ms"):
                        pipe_lat[pid] = float(st2["lookupMS"]) + float(pred["total_ms"])
                    else:
                        pipe_lat[pid] = float(st2["lookupMS"])
                    is_late = bool(pred and pred.get("late"))
                    pipe_late[pid] = is_late
                    if is_late:
                        model_late_in_pipe += 1
                else:
                    pipe_shown[pid] = None
                    pipe_avail[pid] = bool(orow["dictCandidateAvailable"])
                    pipe_lat[pid] = float(st2["lookupMS"])
                    pipe_late[pid] = False

                # Disagreement / Fixed vs Newly Broken accounting on dev
                p_final = pipe_shown[pid]
                s2_s = st2.get("shown")
                lg_s = leg.get("shown")
                if p_final != lg_s:
                    disagree_vs_legacy += 1
                if p["task"] != "abstain":
                    s2_ok = matches_word_boundary(s2_s, p.get("expected"))
                    lg_ok = matches_word_boundary(lg_s, p.get("expected"))
                    pf_ok = matches_word_boundary(p_final, p.get("expected"))
                    if not s2_ok and pf_ok:
                        fixed_vs_stage2 += 1
                    if (s2_ok and not pf_ok) or (s2_s is None and p_final is not None and not pf_ok):
                        broken_vs_stage2 += 1
                    if not lg_ok and pf_ok:
                        fixed_vs_legacy += 1
                    if lg_ok and not pf_ok:
                        broken_vs_legacy += 1
                else:
                    # On negative positions, showing when baseline was silent is newly broken
                    if s2_s is None and p_final is not None:
                        broken_vs_stage2 += 1
                    if lg_s is not None and p_final is None:
                        fixed_vs_legacy += 1
                    elif lg_s is None and p_final is not None:
                        broken_vs_legacy += 1

            modes_out[mode] = {
                "standalone_passages_overall": compute_passage_savings(dev_ds, st_shown, None),
                "pipeline_passages_overall": compute_passage_savings(dev_ds, pipe_shown, None),
                "standalone_slices": {
                    sname: evaluate_slice(
                        dev_ds, spos, oracle, st_shown, st_avail, st_lat, st_late, 0, passages_by_id, plang
                    )
                    for sname, spos, plang in slices
                },
                "pipeline_slices": {
                    sname: evaluate_slice(
                        dev_ds, spos, oracle, pipe_shown, pipe_avail, pipe_lat, pipe_late, 0, passages_by_id, plang
                    )
                    for sname, spos, plang in slices
                },
                "pipeline_diagnostics": {
                    "model_queried": model_queried_in_pipe,
                    "model_shown": model_shown_in_pipe,
                    "model_late": model_late_in_pipe,
                    "model_late_%": round(100.0 * model_late_in_pipe / model_queried_in_pipe, 2) if model_queried_in_pipe else 0.0,
                    "disagree_vs_legacy": disagree_vs_legacy,
                    "fixed_vs_stage2": fixed_vs_stage2,
                    "newly_broken_vs_stage2": broken_vs_stage2,
                    "fixed_vs_legacy": fixed_vs_legacy,
                    "newly_broken_vs_legacy": broken_vs_legacy,
                },
            }

        cold_ready = [c["startup_ms"] for c in raw.get("cold_starts", []) if c.get("startup_ms") is not None]
        models_report[mname] = {
            "sha256": raw["sha256"],
            "bytes": raw["bytes"],
            "adapter": raw["adapter"],
            "confidence_name": raw["confidence_name"],
            "gguf": raw["gguf"],
            "cold_start_p50_ms": percentile(cold_ready, 0.50),
            "cold_start_max_ms": max(cold_ready) if cold_ready else None,
            "cold_starts": raw.get("cold_starts", []),
            "warm_repeats": raw.get("warm_repeats", []),
            "peak_rss_mib": raw.get("peak_rss_mib"),
            "calibration": cal,
            "dev": modes_out,
        }

    return {
        "baselines": baselines,
        "models": models_report,
        "model_order": list(model_order),
    }


def render_markdown_tables(summary: Dict[str, Any]) -> str:
    lines: List[str] = []
    b_leg = summary["baselines"]["no_model_legacy"]
    b_s2 = summary["baselines"]["no_model_stage2"]

    def _fmt(v: Any) -> str:
        if v is None:
            return "-"
        if isinstance(v, float):
            return f"{v:.2f}"
        return str(v)

    lines.append("## Overall Passage Savings & Pipeline Diagnostics (dev.json, 900 positions / 116 passages)")
    lines.append("")
    lines.append("| Variant | Mode | Net/1k chars | Δ vs Stage2 | Top-1 % | Prec(shown) % | Neg Err | Fixed vs S2 | Broken vs S2 | p95 ms | Late % | Peak RSS (MiB) |")
    lines.append("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
    s2_net = b_s2["passages_overall"]["net_per_1000_chars"]
    for label, b in [("No-Model (Legacy 0.6.2)", b_leg), ("No-Model (Stage 2 Dict)", b_s2)]:
        ov = b["slices"]["overall"]
        net = b["passages_overall"]["net_per_1000_chars"]
        lines.append(
            f"| {label} | dict-only | {net:.2f} | {net - s2_net:+.2f} | {ov['top1_%']:.2f} | {ov['prec_shown_%']:.2f} | {ov['neg_errors']} | 0 | 0 | {_fmt(ov['p95_ms'])} | {ov['late_%']:.2f} | - |"
        )
    for mname in summary["model_order"]:
        m = summary["models"][mname]
        for mode in ("default", "optimal"):
            d = m["dev"][mode]
            ov = d["pipeline_slices"]["overall"]
            diag = d["pipeline_diagnostics"]
            net = d["pipeline_passages_overall"]["net_per_1000_chars"]
            lines.append(
                f"| {mname} | pipe:{mode} | {net:.2f} | {net - s2_net:+.2f} | {ov['top1_%']:.2f} | {ov['prec_shown_%']:.2f} | {ov['neg_errors']} | {diag['fixed_vs_stage2']} | {diag['newly_broken_vs_stage2']} | {_fmt(ov['p95_ms'])} | {diag['model_late_%']:.2f} | {_fmt(m['peak_rss_mib'])} |"
            )

    for sname, title in [
        ("ru_completion", "RU Completion (dev.json)"),
        ("ru_next_word", "RU Next-Word (dev.json)"),
        ("en_all", "EN Overall (dev.json)"),
        ("ru_en_all", "RU/EN Mixed (dev.json)"),
    ]:
        lines.append("")
        lines.append(f"## {title}")
        lines.append("")
        lines.append("| Variant | Mode | Avail % | Top-1 % | Prec(shown) % | Net/1k | Δ Net/1k vs S2 | Neg Err | p95 ms | Late % | Peak RSS (MiB) |")
        lines.append("|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        base_s2_slice = b_s2["slices"][sname]
        base_net = base_s2_slice["net_per_1000_chars"]
        for label, b in [("No-Model (Legacy 0.6.2)", b_leg), ("No-Model (Stage 2 Dict)", b_s2)]:
            sl = b["slices"][sname]
            lines.append(
                f"| {label} | dict-only | {sl['cand_avail_%']:.2f} | {sl['top1_%']:.2f} | {sl['prec_shown_%']:.2f} | {sl['net_per_1000_chars']:.2f} | {sl['net_per_1000_chars'] - base_net:+.2f} | {sl['neg_errors']} | {_fmt(sl['p95_ms'])} | {sl['late_%']:.2f} | - |"
            )
        for mname in summary["model_order"]:
            m = summary["models"][mname]
            for kind, mode in [("standalone", "default"), ("pipeline", "default"), ("pipeline", "optimal")]:
                sl = m["dev"][mode][f"{kind}_slices"][sname]
                lines.append(
                    f"| {mname} | {kind}:{mode} | {sl['cand_avail_%']:.2f} | {sl['top1_%']:.2f} | {sl['prec_shown_%']:.2f} | {sl['net_per_1000_chars']:.2f} | {sl['net_per_1000_chars'] - base_net:+.2f} | {sl['neg_errors']} | {_fmt(sl['p95_ms'])} | {sl['late_%']:.2f} | {_fmt(m['peak_rss_mib'])} |"
                )

    lines.append("")
    lines.append("## Cold Starts (3x) & Warm Repeats (5x Short vs Long)")
    lines.append("")
    lines.append("| Model | Cold Ready p50 (ms) | Cold Ready max (ms) | Warm Short Next p50/p95 (ms) | Warm Short Comp p50/p95 (ms) | Warm Long Next p50/p95 (ms) | Warm Long Comp p50/p95 (ms) | Peak RSS (MiB) |")
    lines.append("|---|---:|---:|---:|---:|---:|---:|---:|")
    for mname in summary["model_order"]:
        m = summary["models"][mname]
        wr = {r["id"]: r for r in m.get("warm_repeats", [])}
        def _wfmt(k: str) -> str:
            r = wr.get(k)
            if not r:
                return "-"
            if "abstained" in r:
                return f"abstain({r['abstained']})"
            return f"{_fmt(r.get('p50_ms'))}/{_fmt(r.get('p95_ms'))}"
        lines.append(
            f"| {mname} | {_fmt(m.get('cold_start_p50_ms'))} | {_fmt(m.get('cold_start_max_ms'))} | {_wfmt('short_next')} | {_wfmt('short_comp')} | {_wfmt('long_next')} | {_wfmt('long_comp')} | {_fmt(m.get('peak_rss_mib'))} |"
        )

    lines.append("")
    lines.append("## Calibration on calibration.json at Comparable Show Rates (10%, 20%, 30% of Allowed Positions)")
    lines.append("")
    lines.append("| Model | Slice | Allowed | Max Rate % | @10% (thresh p / prec% / neg) | @20% (thresh p / prec% / neg) | @30% (thresh p / prec% / neg) | Optimal (thresh p / rate% / prec% / neg) |")
    lines.append("|---|---|---:|---:|---|---|---|---|")
    for mname in summary["model_order"]:
        cal = summary["models"][mname]["calibration"]
        for label, cell in [
            ("ru:completion", cal["by_lang_task"]["ru:completion"]),
            ("ru:next_word", cal["by_lang_task"]["ru:next_word"]),
            ("en:completion", cal["by_lang_task"]["en:completion"]),
            ("en:next_word", cal["by_lang_task"]["en:next_word"]),
            ("ru_en:completion", cal["by_lang_task"]["ru_en:completion"]),
            ("ru_en:next_word", cal["by_lang_task"]["ru_en:next_word"]),
        ]:
            def _rfmt(rk: str) -> str:
                r = cell.get("rates", {}).get(rk, {})
                if not r.get("reachable"):
                    return f"unreachable (max {r.get('max_reachable_rate', cell.get('max_show_rate_%'))}%)"
                return f"p>={r['threshold_prob']:.3f} / {r['precision_exact_%']:.1f}% / {r['neg_shows']}"
            opt = cell.get("optimal", {})
            opt_s = (
                "abstain (0%)"
                if opt.get("shown", 0) == 0
                else f"p>={opt['threshold_prob']:.3f} / {opt['show_rate_%']:.1f}% / {opt['precision_exact_%']:.1f}% / {opt['neg_shows']}"
            )
            lines.append(
                f"| {mname} | {label} | {cell['n_allowed']} | {cell['max_show_rate_%']:.1f}% | {_rfmt('10%')} | {_rfmt('20%')} | {_rfmt('30%')} | {opt_s} |"
            )

    return "\n".join(lines) + "\n"


def main() -> int:
    parser = argparse.ArgumentParser(description="Stage 3.3 / 3.4 Multi-Model Comparative Benchmark Driver")
    parser.add_argument(
        "--model",
        action="append",
        default=[],
        help="Model spec: name=path[:adapter[:confidence]] (repeatable)",
    )
    parser.add_argument("--server", default=DEFAULT_SERVER)
    parser.add_argument("--port", type=int, default=18181)
    parser.add_argument("--gpu-layers", type=int, default=99)
    parser.add_argument("--out-dir", default="/tmp/keyboop-eval-models/bench_v2")
    parser.add_argument("--resume", action="store_true", help="Reuse cached raw_<model>.json matching SHA-256")
    args = parser.parse_args()
    return run_benchmark(args)


if __name__ == "__main__":
    raise SystemExit(main())
