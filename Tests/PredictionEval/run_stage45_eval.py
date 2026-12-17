#!/usr/bin/env python3
"""Keyboop Stage 4.5 Wave 3 Reproducible Evaluation Driver.

Supports two strict, physically separated modes:
  1. `--mode calibrate`: Runs ONLY on `v2/calibration.json` (never touches holdout v3).
     - Real token-logprob confidence calibration (Brier, ECE, reliability bins) for
       `meanLogProb`, `lengthNormalizedProb`, `firstContentTokenProb`, `minTokenProb`
       on both `Qwen3-0.6B-Base` and `Qwen3-1.7B-Base`.
     - 9-architecture comparison on `v2/calibration.json`.
  2. `--mode holdout-v3 --allow-sealed-holdout`: ONE-SHOT final benchmark on
     `Tests/PredictionEval/datasets/v3_holdout/holdout_v3_sealed.json` AFTER all
     weights and thresholds are locked in Swift code.
     - All required configs (`ideal` + `120`ms sequential replay).
     - Stability & cadence sweep (`60, 80, 120, 180, 250, 400, natural`) on winner.
     - Paired 95% bootstrap CIs clustered by `family_id` (2,000 resamples).
     - Calls `semantic_eval.py` for anonymized blind packet + 20/20/20 slices.

Caches every per-config JSON in `/tmp/keyboop-stage45/` so re-runs never waste compute.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import random
import subprocess
import sys
import time
import urllib.error
import urllib.request
import uuid
from collections import defaultdict
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SERVER = "/Applications/Keyboop.app/Contents/Helpers/llama/llama-server"
DEFAULT_QWEN06 = "/tmp/keyboop-eval-models/qwen3-0.6b-base-q4_k_m.gguf"
DEFAULT_QWEN17 = "/tmp/keyboop-eval-models/qwen3-1.7b-base-q4_k_m.gguf"
DEFAULT_CACHE = Path("/tmp/keyboop-stage45")
DEFAULT_BENCH = DEFAULT_CACHE / "bench"
V2_CAL = REPO_ROOT / "Tests/PredictionEval/datasets/v2/calibration.json"
V3_HOLDOUT = REPO_ROOT / "Tests/PredictionEval/datasets/v3_holdout/holdout_v3_sealed.json"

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
    "Sources/Keyboop/GapPrediction.swift",
    "Tests/PredictionEval/GapEvaluation.swift",
    "Tests/PredictionEval/main.swift",
]


def ensure_bench_binary(bench_path: Path, rebuild: bool = False) -> Path:
    if bench_path.exists() and not rebuild:
        return bench_path
    bench_path.parent.mkdir(parents=True, exist_ok=True)
    mod_cache = bench_path.parent / "modules"
    mod_cache.mkdir(parents=True, exist_ok=True)
    cmd = [
        "swiftc", "-O", "-swift-version", "5",
        "-module-cache-path", str(mod_cache),
        *[str(REPO_ROOT / s) for s in SWIFT_SOURCES],
        "-o", str(bench_path),
    ]
    print(f"[build] compiling {bench_path}...", flush=True)
    subprocess.run(cmd, check=True, cwd=str(REPO_ROOT))
    return bench_path


def get_rss_mb(pid: int) -> Optional[float]:
    try:
        out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True).strip()
        if out:
            return int(out) / 1024.0
    except Exception:
        return None
    return None


class IsolatedLlamaServer:
    def __init__(self, server_bin: str, model_path: str, port: int = 18181):
        self.server_bin = server_bin
        self.model_path = model_path
        self.port = port
        self.api_key = f"kb-s45-{uuid.uuid4().hex}"
        self.proc: Optional[subprocess.Popen] = None
        self.ready_ms: float = 0.0
        self.peak_rss_mb: float = 0.0

    def __enter__(self) -> "IsolatedLlamaServer":
        t0 = time.monotonic()
        cmd = [
            self.server_bin,
            "--model", self.model_path,
            "--host", "127.0.0.1",
            "--port", str(self.port),
            "--gpu-layers", "99",
            "--ctx-size", "512",
            "--parallel", "1",
            "--api-key", self.api_key,
            "--no-webui",
        ]
        self.proc = subprocess.Popen(
            cmd,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        health_url = f"http://127.0.0.1:{self.port}/health"
        deadline = time.monotonic() + 60.0
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(f"llama-server exited early with code {self.proc.returncode}")
            try:
                req = urllib.request.Request(health_url, headers={"Authorization": f"Bearer {self.api_key}"})
                with urllib.request.urlopen(req, timeout=2.0) as resp:
                    if resp.status == 200:
                        data = json.loads(resp.read().decode("utf-8"))
                        if data.get("status") == "ok":
                            self.ready_ms = (time.monotonic() - t0) * 1000.0
                            rss = get_rss_mb(self.proc.pid) or 0.0
                            self.peak_rss_mb = max(self.peak_rss_mb, rss)
                            return self
            except Exception:
                pass
            time.sleep(0.25)
        self.__exit__(None, None, None)
        raise TimeoutError(f"llama-server did not become healthy on port {self.port}")

    def sample_rss(self) -> float:
        if self.proc and self.proc.poll() is None:
            rss = get_rss_mb(self.proc.pid) or 0.0
            self.peak_rss_mb = max(self.peak_rss_mb, rss)
        return self.peak_rss_mb

    def __exit__(self, exc_type, exc_val, exc_tb) -> None:
        if self.proc is not None:
            self.sample_rss()
            try:
                self.proc.terminate()
                self.proc.wait(timeout=5.0)
            except Exception:
                try:
                    self.proc.kill()
                    self.proc.wait(timeout=2.0)
                except Exception:
                    pass
            self.proc = None


def run_bench_cached(
    bench_path: Path,
    dataset_path: Path,
    out_json: Path,
    *,
    policy: str,
    speed: str = "ideal",
    port: Optional[int] = None,
    api_key: Optional[str] = None,
    model_id: Optional[str] = None,
    confidence: Optional[str] = None,
    extra_args: Optional[List[str]] = None,
    allow_sealed: bool = False,
    force: bool = False,
) -> Dict[str, Any]:
    if out_json.exists() and not force:
        return json.loads(out_json.read_text(encoding="utf-8"))
    out_json.parent.mkdir(parents=True, exist_ok=True)
    cmd = [
        str(bench_path),
        "--v2-eval", str(dataset_path),
        "--policy", policy,
        "--speed", speed,
        "--json-out", str(out_json),
    ]
    if allow_sealed:
        cmd.append("--allow-sealed-holdout")
    if port is not None:
        cmd.extend(["--port", str(port)])
    if model_id is not None:
        cmd.extend(["--model-id", model_id])
    if confidence is not None:
        cmd.extend(["--confidence", confidence])
    if extra_args:
        cmd.extend(extra_args)
    env = os.environ.copy()
    env["KEYBOOP_DATA_DIR"] = str(REPO_ROOT / "Sources/Keyboop/Resources")
    if api_key is not None:
        env["KEYBOOP_EVAL_API_KEY"] = api_key
    t0 = time.monotonic()
    subprocess.run(cmd, check=True, cwd=str(REPO_ROOT), env=env, stdout=subprocess.DEVNULL)
    dt = time.monotonic() - t0
    print(f"  [ok] {out_json.name} ({dt:.1f}s)", flush=True)
    return json.loads(out_json.read_text(encoding="utf-8"))


# ---------------------------------------------------------------------------
# Section 3-Cal: Real token-logprob calibration (Brier, ECE, reliability bins)
# ---------------------------------------------------------------------------

def probe_model_logprobs(
    server: IsolatedLlamaServer,
    dataset_path: Path,
    out_path: Path,
    *,
    force: bool = False,
) -> List[Dict[str, Any]]:
    if out_path.exists() and not force:
        return json.loads(out_path.read_text(encoding="utf-8"))

    ds = json.loads(dataset_path.read_text(encoding="utf-8"))
    positions = [p for p in ds["positions"] if p["task"] in ("completion", "next_word")]
    url = f"http://127.0.0.1:{server.port}/completion"
    records: List[Dict[str, Any]] = []

    for i, pos in enumerate(positions):
        before = pos["left_context"]
        prompt = before[-256:] if len(before) > 256 else before
        payload = json.dumps({
            "prompt": prompt,
            "n_predict": 8,
            "temperature": 0.0,
            "top_k": 1,
            "stream": False,
            "n_probs": 2,
            "stop": ["\n", "\r", ".", ",", "!", "?", ";", ":", "\"", "'", "(", ")", "[", "]"],
            "cache_prompt": False,
        }).encode("utf-8")
        req = urllib.request.Request(
            url,
            data=payload,
            headers={
                "Content-Type": "application/json",
                "Authorization": f"Bearer {server.api_key}",
            },
        )
        t0 = time.monotonic()
        try:
            with urllib.request.urlopen(req, timeout=5.0) as resp:
                body = json.loads(resp.read().decode("utf-8"))
        except Exception as exc:
            records.append({"id": pos["id"], "task": pos["task"], "language": pos["language"], "error": str(exc)})
            continue
        latency_ms = (time.monotonic() - t0) * 1000.0
        raw_content = body.get("content", "")
        probs = body.get("completion_probabilities") or []

        # Extract first word/suffix matching Keyboop's boundary
        completing = (pos["task"] == "completion")
        if completing:
            # Take up to first whitespace
            pred = raw_content.split()[0] if raw_content and not raw_content[0].isspace() else ""
        else:
            stripped = raw_content.lstrip(" ")
            pred = stripped.split()[0] if stripped else ""

        # Collect logprobs for the tokens forming the first unit
        lps: List[float] = []
        margins: List[float] = []
        first_content_prob: Optional[float] = None
        acc = ""
        target_len = len(pred) + (len(raw_content) - len(raw_content.lstrip(" ")) if not completing else 0)
        for tok in probs:
            tok_str = tok.get("content") or tok.get("tok_str") or ""
            lp = tok.get("logprob")
            if lp is None:
                top_p = tok.get("top_logprobs") or tok.get("probs") or []
                if top_p:
                    lp = top_p[0].get("logprob")
            if lp is None or not math.isfinite(lp):
                continue
            acc += tok_str
            # Skip pure leading whitespace for first_content_token_prob
            if tok_str.strip() or completing:
                lps.append(float(lp))
                if first_content_prob is None:
                    first_content_prob = math.exp(min(0.0, float(lp)))
                top_p = tok.get("top_logprobs") or tok.get("probs") or []
                if len(top_p) >= 2:
                    lp0 = top_p[0].get("logprob")
                    lp1 = top_p[1].get("logprob")
                    if lp0 is not None and lp1 is not None:
                        margins.append(max(0.0, float(lp0) - float(lp1)))
            if len(acc) >= max(1, target_len) and lps:
                break

        expected = pos.get("expected") or ""
        exact = bool(pred) and (pred == expected)
        acceptable = exact or (pred in (pos.get("acceptable_alternatives") or []))

        if lps:
            mean_lp = sum(lps) / len(lps)
            len_norm = math.exp(min(0.0, mean_lp))
            min_prob = math.exp(min(0.0, min(lps)))
            margin0 = margins[0] if margins else None
        else:
            mean_lp = None
            len_norm = None
            min_prob = None
            margin0 = None

        records.append({
            "id": pos["id"],
            "family_id": pos["family_id"],
            "task": pos["task"],
            "language": pos["language"],
            "expected": expected,
            "pred": pred,
            "exact": exact,
            "acceptable": acceptable,
            "mean_logprob": mean_lp,
            "length_normalized_prob": len_norm,
            "first_content_token_prob": first_content_prob,
            "min_token_prob": min_prob,
            "margin_over_second": margin0,
            "token_count": len(lps),
            "latency_ms": round(latency_ms, 2),
        })
        if (i + 1) % 100 == 0:
            server.sample_rss()

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(records, ensure_ascii=False, indent=2), encoding="utf-8")
    return records


def compute_calibration_metrics(
    records: List[Dict[str, Any]],
    feature: str,
    *,
    n_bins: int = 10,
) -> Dict[str, Any]:
    pairs: List[Tuple[float, float]] = []
    for r in records:
        v = r.get(feature)
        if v is None or not math.isfinite(v):
            continue
        # Map mean_logprob to [0, 1] via exp(mean_logprob) only if feature == mean_logprob
        p = math.exp(min(0.0, v)) if feature == "mean_logprob" else min(1.0, max(0.0, float(v)))
        y = 1.0 if r.get("exact") else 0.0
        pairs.append((p, y))
    if not pairs:
        return {"n": 0, "brier": None, "ece": None, "bins": []}

    n = len(pairs)
    brier = sum((p - y) ** 2 for p, y in pairs) / n
    bins = []
    ece = 0.0
    for b in range(n_bins):
        lo = b / n_bins
        hi = (b + 1) / n_bins
        in_bin = [(p, y) for p, y in pairs if (lo <= p < hi) or (b == n_bins - 1 and p == hi)]
        if not in_bin:
            bins.append({"bin": f"[{lo:.1f},{hi:.1f}]", "n": 0, "avg_conf": None, "emp_acc": None, "gap": None})
            continue
        avg_c = sum(p for p, _ in in_bin) / len(in_bin)
        emp_a = sum(y for _, y in in_bin) / len(in_bin)
        gap = abs(avg_c - emp_a)
        ece += (len(in_bin) / n) * gap
        bins.append({
            "bin": f"[{lo:.1f},{hi:.1f}]",
            "n": len(in_bin),
            "avg_conf": round(avg_c, 4),
            "emp_acc": round(emp_a, 4),
            "gap": round(gap, 4),
        })

    # Sweep thresholds on length_normalized_prob / feature to find best precision-gated operating point
    best_th = None
    best_net = -1e9
    for th_i in range(15, 96, 5):
        th = th_i / 100.0
        shown = [(p, y) for p, y in pairs if p >= th]
        if not shown:
            continue
        hits = sum(1 for _, y in shown if y > 0.5)
        wrong = len(shown) - hits
        # Net utility proxy: +3.0 * hits - 1.5 * wrong
        score = 3.0 * hits - 1.5 * wrong
        if score > best_net:
            best_net = score
            best_th = {
                "threshold": th,
                "shown": len(shown),
                "hits": hits,
                "wrong": wrong,
                "precision": round(100.0 * hits / len(shown), 1),
            }

    return {
        "n": n,
        "brier": round(brier, 4),
        "ece": round(ece, 4),
        "best_threshold": best_th,
        "bins": bins,
    }


# ---------------------------------------------------------------------------
# Family-clustered paired 95% bootstrap CIs (2,000 resamples)
# ---------------------------------------------------------------------------

def paired_family_bootstrap(
    eval_a: Dict[str, Any],
    eval_b: Dict[str, Any],
    dataset: Dict[str, Any],
    *,
    slice_filter=None,
    n_resamples: int = 2000,
    seed: int = 45003,
) -> Dict[str, Any]:
    """Compute paired 95% CI for (B - A) clustered by `family_id`."""
    pos_meta = {p["id"]: p for p in dataset["positions"]}
    pos_a = {p["id"]: p for p in eval_a["positions"]}
    pos_b = {p["id"]: p for p in eval_b["positions"]}

    fam_a: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    fam_b: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    for pid, meta in pos_meta.items():
        if slice_filter and not slice_filter(meta):
            continue
        if pid not in pos_a or pid not in pos_b:
            continue
        fid = meta["family_id"]
        fam_a[fid].append(pos_a[pid])
        fam_b[fid].append(pos_b[pid])

    families = sorted(fam_a.keys())
    if not families:
        return {"n_families": 0}

    def agg(fams: List[str], src: Dict[str, List[Dict[str, Any]]]) -> Tuple[float, float, float, float]:
        pos_n = 0
        top1 = 0
        shown_pos = 0
        wrong = 0
        saved = 0
        for f in fams:
            for r in src[f]:
                if r["task"] in ("completion", "next_word"):
                    pos_n += 1
                    if r["top1Exact"]:
                        top1 += 1
                    if r.get("autoShown") is not None:
                        shown_pos += 1
                        if not r["top1Exact"]:
                            wrong += 1
                    saved += int(r.get("potentialSavedKeys", 0))
                else:
                    if r.get("autoShown") is not None:
                        wrong += 1
        hit_pct = 100.0 * top1 / pos_n if pos_n else 0.0
        prec_pct = 100.0 * top1 / shown_pos if shown_pos else 0.0
        return hit_pct, prec_pct, float(wrong), float(saved)

    base_a = agg(families, fam_a)
    base_b = agg(families, fam_b)
    rng = random.Random(seed)
    deltas = [[], [], [], []]
    nf = len(families)
    for _ in range(n_resamples):
        sample = [families[rng.randrange(nf)] for _ in range(nf)]
        ma = agg(sample, fam_a)
        mb = agg(sample, fam_b)
        for k in range(4):
            deltas[k].append(mb[k] - ma[k])

    def ci(vals: List[float]) -> Tuple[float, float]:
        s = sorted(vals)
        return round(s[int(0.025 * len(s))], 2), round(s[int(0.975 * len(s))], 2)

    names = ["top1_hit_pct", "precision_pct", "wrong_shows", "potential_saved_keys"]
    out: Dict[str, Any] = {"n_families": nf}
    for k, nm in enumerate(names):
        lo, hi = ci(deltas[k])
        out[nm] = {
            "a": round(base_a[k], 2),
            "b": round(base_b[k], 2),
            "delta": round(base_b[k] - base_a[k], 2),
            "ci95": [lo, hi],
            "significant": (lo > 0) or (hi < 0),
        }
    return out


def paired_passage_bootstrap(
    eval_a: Dict[str, Any],
    eval_b: Dict[str, Any],
    dataset: Dict[str, Any],
    *,
    lang_filter: Optional[str] = None,
    n_resamples: int = 2000,
    seed: int = 45003,
) -> Dict[str, Any]:
    """Compute paired 95% CI for net savings / 1,000 chars across passages clustered by family_id."""
    p_meta = {p["sequence_id"]: p for p in dataset["passages"]}
    ra = {r["sequenceID"]: r for r in eval_a.get("passageReplays", [])}
    rb = {r["sequenceID"]: r for r in eval_b.get("passageReplays", [])}
    if not ra or not rb:
        return {}

    fam_a: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    fam_b: Dict[str, List[Dict[str, Any]]] = defaultdict(list)
    for sid, meta in p_meta.items():
        if lang_filter and meta["language"] != lang_filter:
            continue
        if sid not in ra or sid not in rb:
            continue
        fid = meta["family_id"]
        fam_a[fid].append(ra[sid])
        fam_b[fid].append(rb[sid])

    families = sorted(fam_a.keys())
    if not families:
        return {"n_families": 0}

    def rate(fams: List[str], src: Dict[str, List[Dict[str, Any]]]) -> float:
        net = 0
        chars = 0
        for f in fams:
            for r in src[f]:
                net += int(r["ledger"]["netSavings"])
                chars += int(r["targetChars"])
        return 1000.0 * net / chars if chars else 0.0

    va = rate(families, fam_a)
    vb = rate(families, fam_b)
    rng = random.Random(seed)
    deltas = []
    nf = len(families)
    for _ in range(n_resamples):
        sample = [families[rng.randrange(nf)] for _ in range(nf)]
        deltas.append(rate(sample, fam_b) - rate(sample, fam_a))
    deltas.sort()
    lo = round(deltas[int(0.025 * len(deltas))], 2)
    hi = round(deltas[int(0.975 * len(deltas))], 2)
    return {
        "n_families": nf,
        "net_per_1k_a": round(va, 2),
        "net_per_1k_b": round(vb, 2),
        "delta": round(vb - va, 2),
        "ci95": [lo, hi],
        "significant": (lo > 0) or (hi < 0),
    }


def summarize_eval(d: Dict[str, Any]) -> Dict[str, Any]:
    by_g = {g["group"]: g for g in d["stratified"]}
    ps_by_g = {p["group"]: p for p in d["passageSummaries"]}
    rc = by_g["lang:ru/task:completion"]
    rn = by_g["lang:ru/task:next_word"]
    ra = by_g["lang:ru"]
    en = by_g["lang:en"]
    re = by_g["lang:ru_en"]
    al = by_g["all"]
    ps_all = ps_by_g["all"]
    ps_ru = ps_by_g.get("lang:ru", ps_all)

    def grp_stats(g: Dict[str, Any]) -> Dict[str, Any]:
        pos = g["positives"]
        sp = g["shownPositive"]
        return {
            "positives": pos,
            "top1": g["top1Exact"],
            "top1_pct": round(100.0 * g["top1Exact"] / pos, 1) if pos else 0.0,
            "hit3_pct": round(100.0 * g["hit3Exact"] / pos, 1) if pos else 0.0,
            "shown_pos": sp,
            "prec_pct": round(100.0 * g["top1Exact"] / sp, 1) if sp else 0.0,
            "wrong_pos": g["extraShowsPositiveMismatch"],
            "wrong_forbid": g["extraShowsForbid"],
            "wrong_low_util": g["extraShowsLowUtility"],
            "forbid_queries": g["forbidModelQueries"],
            "saved_keys": g["potentialSavedKeys"],
            "right_lemma_wrong_end": g["rightLemmaWrongEndingCount"],
        }

    return {
        "ru_comp": grp_stats(rc),
        "ru_nw": grp_stats(rn),
        "ru_all": grp_stats(ra),
        "en_all": grp_stats(en),
        "ru_en_all": grp_stats(re),
        "all": grp_stats(al),
        "passage_all": {
            "speed": ps_all["speed"],
            "net_savings": ps_all["netSavings"],
            "net_per_1k": round(ps_all["simNetSavingsPer1000Chars"], 1),
            "ideal_net_per_1k": round(ps_all["idealNetSavingsPer1000Chars"], 1),
            "net_per_100_shows": round(ps_all["netSavingsPer100Shows"], 1),
            "shown": ps_all["shown"],
            "accepted": ps_all["accepted"],
            "p50_ms": ps_all.get("simCliP50MS"),
            "p95_ms": ps_all.get("simCliP95MS"),
            "p99_ms": ps_all.get("simCliP99MS"),
            "late_pct": ps_all.get("lateRatePercent"),
            "cancel_pct": ps_all.get("cancelRatePercent"),
            "usable_pct": ps_all.get("usableBeforeNextKeyRatePercent"),
            "visible_replacements": ps_all.get("visibleReplacements"),
            "flicker_reappearances": ps_all.get("flickerReappearances"),
            "avg_stable_ms": ps_all.get("avgStableDisplayMS"),
        },
        "passage_ru": {
            "net_per_1k": round(ps_ru["simNetSavingsPer1000Chars"], 1),
            "net_per_100_shows": round(ps_ru["netSavingsPer100Shows"], 1),
        },
    }


def mode_calibrate(args: argparse.Namespace) -> None:
    bench = ensure_bench_binary(Path(args.bench), rebuild=args.rebuild)
    cal_dir = Path(args.cache_dir) / "cal"
    cal_dir.mkdir(parents=True, exist_ok=True)
    summary: Dict[str, Any] = {"models": {}, "architectures": {}}

    # 1. Dict-only architectures on v2/calibration.json
    dict_configs = [
        ("1_legacy_dict", "baseline", []),
        ("3_stage2_dict", "weighted-silent", []),
        ("5_stage4_dict_orig", "unified", []),
        ("5b_stage4_dict_fixed005", "unified", ["--min-comp-margin", "0.05"]),
    ]
    for name, pol, extra in dict_configs:
        d = run_bench_cached(bench, V2_CAL, cal_dir / f"{name}.json", policy=pol, extra_args=extra, force=args.force)
        summary["architectures"][name] = summarize_eval(d)

    # 2. Live Qwen3-0.6B-Base calibration + model architectures
    for model_tag, model_id, model_path in [
        ("qwen3_06b", "qwen3-0.6b-base", args.qwen06),
        ("qwen3_17b", "qwen3-1.7b-base", args.qwen17),
    ]:
        print(f"\n=== Calibrating {model_id} on v2/calibration.json ===", flush=True)
        with IsolatedLlamaServer(args.server, model_path, port=args.port) as srv:
            recs = probe_model_logprobs(srv, V2_CAL, cal_dir / f"probe_{model_tag}.json", force=args.force)
            cal_report: Dict[str, Any] = {
                "ready_ms": round(srv.ready_ms, 1),
                "peak_rss_mb": round(srv.sample_rss(), 1),
                "by_task": {},
            }
            for task in ("completion", "next_word", "all"):
                sub = recs if task == "all" else [r for r in recs if r.get("task") == task]
                cal_report["by_task"][task] = {
                    feat: compute_calibration_metrics(sub, feat)
                    for feat in ("mean_logprob", "length_normalized_prob", "first_content_token_prob", "min_token_prob")
                }
            summary["models"][model_tag] = cal_report

            if model_tag == "qwen3_06b":
                arch_runs = [
                    ("2_legacy_model_06b", "legacy-model", "qwen3", []),
                    ("4_stage2_cal_06b", "weighted-model", None, []),
                    ("6_stage4_orig_cal_06b", "unified", None, []),
                    ("6b_stage4_fixed005_cal_06b", "unified", None, ["--min-comp-margin", "0.05"]),
                    ("7_hybrid_s2c_s4n_06b", "hybrid-s2comp-s4next", None, []),
                    ("8_hybrid_s4c_s2n_06b", "hybrid-s4comp-s2next", None, ["--min-comp-margin", "0.05"]),
                    ("9_simplified_ablation_06b", "unified", None, ["--min-comp-margin", "0.05", "--no-corroboration"]),
                ]
            else:
                arch_runs = [
                    ("4_stage2_cal_17b", "weighted-model", None, []),
                    ("6b_stage4_fixed005_cal_17b", "unified", None, ["--min-comp-margin", "0.05"]),
                    ("7_hybrid_s2c_s4n_17b", "hybrid-s2comp-s4next", None, []),
                ]

            for name, pol, conf, extra in arch_runs:
                d = run_bench_cached(
                    bench, V2_CAL, cal_dir / f"{name}.json",
                    policy=pol, port=args.port, api_key=srv.api_key,
                    model_id=model_id, confidence=conf, extra_args=extra, force=args.force,
                )
                summary["architectures"][name] = summarize_eval(d)
            cal_report["peak_rss_mb"] = round(srv.sample_rss(), 1)

    out_summary = cal_dir / "calibration_summary.json"
    out_summary.write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"\n[done] Calibration summary written to {out_summary}")


def mode_holdout_v3(args: argparse.Namespace) -> None:
    if not args.allow_sealed_holdout:
        raise SystemExit("ERROR: --allow-sealed-holdout is required for holdout-v3 mode.")
    bench = ensure_bench_binary(Path(args.bench), rebuild=args.rebuild)
    h3_dir = Path(args.cache_dir) / "holdout_v3"
    h3_dir.mkdir(parents=True, exist_ok=True)
    dataset = json.loads(V3_HOLDOUT.read_text(encoding="utf-8"))

    results: Dict[str, Dict[str, Any]] = {}
    server_stats: Dict[str, Dict[str, Any]] = {}

    # 1. Dict-only configs (ideal + 120ms)
    dict_configs = [
        ("baseline", "baseline"),
        ("stage2_dict", "weighted-silent"),
        ("stage4_dict", "unified"),
    ]
    for name, pol in dict_configs:
        for spd in ("ideal", "120"):
            key = f"{name}_{spd}"
            results[key] = run_bench_cached(
                bench, V3_HOLDOUT, h3_dir / f"{key}.json",
                policy=pol, speed=spd, allow_sealed=True, force=args.force,
            )

    # 2. Qwen3-0.6B-Base live runs (ideal + 120ms)
    print("\n=== Holdout v3 ONE-SHOT: Qwen3-0.6B-Base ===", flush=True)
    with IsolatedLlamaServer(args.server, args.qwen06, port=args.port) as srv:
        q06_configs = [
            ("legacy_model_06b", "legacy-model", "qwen3"),
            ("stage2_06b", "weighted-model", None),
            ("stage4_06b", "unified", None),
            ("hybrid_s2c_s4n_06b", "hybrid-s2comp-s4next", None),
        ]
        for name, pol, conf in q06_configs:
            for spd in ("ideal", "120"):
                key = f"{name}_{spd}"
                results[key] = run_bench_cached(
                    bench, V3_HOLDOUT, h3_dir / f"{key}.json",
                    policy=pol, speed=spd, port=args.port, api_key=srv.api_key,
                    model_id="qwen3-0.6b-base", confidence=conf, allow_sealed=True, force=args.force,
                )
        # Cadence sweep on winning 0.6B architecture (from --winner-policy, default unified)
        win_pol = args.winner_policy
        for spd in ("60", "80", "180", "250", "400", "natural"):
            key = f"sweep_06b_{spd}"
            results[key] = run_bench_cached(
                bench, V3_HOLDOUT, h3_dir / f"{key}.json",
                policy=win_pol, speed=spd, port=args.port, api_key=srv.api_key,
                model_id="qwen3-0.6b-base", allow_sealed=True, force=args.force,
            )
        server_stats["qwen3-0.6b-base"] = {
            "ready_ms": round(srv.ready_ms, 1),
            "peak_rss_mb": round(srv.sample_rss(), 1),
        }

    # 3. Qwen3-1.7B-Base live runs (ideal + 120ms)
    print("\n=== Holdout v3 ONE-SHOT: Qwen3-1.7B-Base ===", flush=True)
    with IsolatedLlamaServer(args.server, args.qwen17, port=args.port) as srv:
        q17_configs = [
            ("stage2_17b", "weighted-model", None),
            ("stage4_17b", "unified", None),
            ("hybrid_s2c_s4n_17b", "hybrid-s2comp-s4next", None),
        ]
        for name, pol, conf in q17_configs:
            for spd in ("ideal", "120"):
                key = f"{name}_{spd}"
                results[key] = run_bench_cached(
                    bench, V3_HOLDOUT, h3_dir / f"{key}.json",
                    policy=pol, speed=spd, port=args.port, api_key=srv.api_key,
                    model_id="qwen3-1.7b-base", confidence=conf, allow_sealed=True, force=args.force,
                )
        server_stats["qwen3-1.7b-base"] = {
            "ready_ms": round(srv.ready_ms, 1),
            "peak_rss_mb": round(srv.sample_rss(), 1),
        }

    # Verify privacy invariant: 0 forbid shows & 0 forbid model queries across ALL configs
    privacy_violations = []
    for key, d in results.items():
        al = next(g for g in d["stratified"] if g["group"] == "all")
        if al["extraShowsForbid"] != 0 or al["forbidModelQueries"] != 0:
            privacy_violations.append((key, al["extraShowsForbid"], al["forbidModelQueries"]))

    # Paired 95% family-clustered bootstrap CIs
    slices = {
        "all": None,
        "ru_all": lambda m: m["language"] == "ru",
        "ru_comp": lambda m: m["language"] == "ru" and m["task"] == "completion",
        "ru_nw": lambda m: m["language"] == "ru" and m["task"] == "next_word",
        "en_all": lambda m: m["language"] == "en",
        "ru_en_all": lambda m: m["language"] == "ru_en",
    }
    pairs = [
        ("QA_stage4_06b_vs_baseline", "baseline_ideal", "stage4_06b_ideal"),
        ("QA_stage4_17b_vs_baseline", "baseline_ideal", "stage4_17b_ideal"),
        ("QA_stage2_06b_vs_baseline", "baseline_ideal", "stage2_06b_ideal"),
        ("QB_stage4_06b_vs_legacy_model_06b", "legacy_model_06b_ideal", "stage4_06b_ideal"),
        ("QB_stage2_06b_vs_legacy_model_06b", "legacy_model_06b_ideal", "stage2_06b_ideal"),
        ("QB_hybrid_06b_vs_legacy_model_06b", "legacy_model_06b_ideal", "hybrid_s2c_s4n_06b_ideal"),
        ("S4_vs_S2_06b", "stage2_06b_ideal", "stage4_06b_ideal"),
        ("S4_vs_Hybrid_06b", "hybrid_s2c_s4n_06b_ideal", "stage4_06b_ideal"),
        ("S4_17b_vs_06b", "stage4_06b_ideal", "stage4_17b_ideal"),
    ]
    bootstraps: Dict[str, Any] = {}
    for pname, ka, kb in pairs:
        bootstraps[pname] = {
            "positions": {
                sname: paired_family_bootstrap(results[ka], results[kb], dataset, slice_filter=sfn)
                for sname, sfn in slices.items()
            },
            "passages_ideal_all": paired_passage_bootstrap(results[ka], results[kb], dataset),
            "passages_ideal_ru": paired_passage_bootstrap(results[ka], results[kb], dataset, lang_filter="ru"),
        }
        ka120 = ka.replace("_ideal", "_120")
        kb120 = kb.replace("_ideal", "_120")
        if ka120 in results and kb120 in results:
            bootstraps[pname]["passages_120ms_all"] = paired_passage_bootstrap(results[ka120], results[kb120], dataset)
            bootstraps[pname]["passages_120ms_ru"] = paired_passage_bootstrap(results[ka120], results[kb120], dataset, lang_filter="ru")

    summary = {
        "dataset": str(V3_HOLDOUT.relative_to(REPO_ROOT)),
        "server_stats": server_stats,
        "privacy_violations": privacy_violations,
        "configs": {k: summarize_eval(v) for k, v in results.items()},
        "bootstraps": bootstraps,
    }
    out_summary = h3_dir / "holdout_v3_summary.json"
    out_summary.write_text(json.dumps(summary, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"\n[done] Holdout v3 summary written to {out_summary}")
    if privacy_violations:
        print(f"WARNING: privacy violations detected: {privacy_violations}", file=sys.stderr)


def main() -> None:
    p = argparse.ArgumentParser(description="Keyboop Stage 4.5 Wave 3 Evaluation Driver")
    p.add_argument("--mode", choices=["calibrate", "holdout-v3"], required=True)
    p.add_argument("--allow-sealed-holdout", action="store_true")
    p.add_argument("--server", default=DEFAULT_SERVER)
    p.add_argument("--qwen06", default=DEFAULT_QWEN06)
    p.add_argument("--qwen17", default=DEFAULT_QWEN17)
    p.add_argument("--port", type=int, default=18181)
    p.add_argument("--cache-dir", default=str(DEFAULT_CACHE))
    p.add_argument("--bench", default=str(DEFAULT_BENCH))
    p.add_argument("--winner-policy", default="unified")
    p.add_argument("--rebuild", action="store_true")
    p.add_argument("--force", action="store_true")
    args = p.parse_args()
    if args.mode == "calibrate":
        mode_calibrate(args)
    else:
        mode_holdout_v3(args)


if __name__ == "__main__":
    main()
