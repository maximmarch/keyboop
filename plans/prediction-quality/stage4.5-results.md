# Keyboop Stage 4.5 — Results, Calibration, Holdout v3 Benchmark & Recommendation

**Date:** 2026-12-17  
**Branch:** `codex/prediction-quality-4-5`  
**Locked Ranker Version:** `stage4.5-ranker-v2-locked` (`minCompletionLeaderMargin = 0.05`, calibrated `Qwen3-0.6B-Base` `0.44/0.65`, `Qwen3-1.7B-Base` `0.57/0.54`)  
**Reproducible Driver:** `Tests/PredictionEval/run_stage45_eval.py`  
**Cached Raw Artifacts:** `/tmp/keyboop-stage45/` (`cal/`, `holdout_v3/`, `semantic_eval/`, `blind_packet.json`)  
**Isolated Experimental Build:** `/tmp/keyboop-stage45-build/Keyboop-stage45.app` (`CFBundleIdentifier = ru.keyboop.app.stage45`; `/Applications/Keyboop.app` and `~/Library/Application Support/Keyboop/` untouched)

---

## 1. Executive Summary & Honest Verdict

| Gate | Verdict | Rationale |
|---|---|---|
| **Opt-In User Pilot** (`ru.keyboop.app.stage45`, explicit opt-in) | **READY (GO)** | Production & harness pipelines unified (`0` fake `0.78` probabilities), `0` security/privacy `forbid` leaks, statistically significant precision gains (`+15.5` to `+22.1 pp` vs `baseline`, `+11.5` to `+18.2 pp` vs `legacy-model`), `-414` to `-441` fewer wrong shows (`-68%` to `-73%`) than `legacy-model`, `0` visible mid-suggestion replacements, and full instant rollback (`legacy` default preserved). |
| **Default Enablement for All Users** | **NOT READY (NO-GO)** | (1) At realistic `120ms` typing cadence, `llama-server` p95 (`126–174ms`) still yields `~51%` late rate; (2) on `ideal` latency, `stage4_06b` (`36.0%` RU-C prec) still trails `stage2_06b` / `hybrid_06b` (`45.8%`), whereas at `120ms` `stage4_06b` (`85.1/1k`) beats `stage2_06b` (`72.3/1k`) — the fast-dict vs model-precision trade-off needs live user telemetry; (3) `13` linguistic `forbid` items (typos, nonsense words, fused words, SQL fragment) still trigger model queries (0 security/privacy leaks; 0 shows in Stage 4, 1 garbage show in Stage 2/Hybrid 0.6B); (4) 7–14 days of opt-in telemetry is required before any default flip. |

---

## 2. Stage 4 RU Completion Regression Root-Cause & 11-Factor Ablation (§7)

### 2.1 Root-Cause Taxonomy (v2 `dev` + `calibration` + `holdout_sealed` regression set)

Comparing Stage 4 `unified` (`minCompletionLeaderMargin = 0.014`) against Stage 2 `weighted-silent` across all 480 RU completion positions in v2 (`dev` 240 + `calibration` 120 + `holdout_sealed` 120):

| Failure Category | `dev` | `calibration` | `holdout_sealed` (v2) | Total | Share of Regressions |
|---|---:|---:|---:|---:|---:|
| Stage 2 abstained, Stage 4 showed wrong (candidate available, low margin) | 38 | 19 | 23 | **80** | **54.1%** |
| Stage 2 abstained, Stage 4 showed wrong (right lemma, wrong ending) | 23 | 5 | 11 | **39** | **26.4%** |
| Stage 2 abstained, Stage 4 showed wrong (candidate missing) | 12 | 7 | 10 | **29** | **19.6%** |
| Stage 2 correct, Stage 4 lost ranking | 0 | 0 | 0 | **0** | **0.0%** |
| Stage 2 correct, Stage 4 wrong ending | 0 | 0 | 0 | **0** | **0.0%** |
| *(Offsetting)* Stage 4 fixed Stage 2 wrong | 11 | 5 | 4 | 20 | — |

**Root cause:** **100% (148/148)** of Stage 4's extra wrong RU completions were caused by `minCompletionLeaderMargin = 0.014` (7× looser than `minLeaderMargin = 0.10`), allowing ambiguous Russian stems (`больш` → `инство`, `заправ` → `ляет`, `поздн` → `овато`, `классн` → `ого`) to auto-show on near-tie margins and block model fallback.

### 2.2 11-Factor Ablation on `v2/calibration.json` (Dict-Only, `ideal`)

| Ablation Variant | RU-C Top-1 | RU-C Wrong | RU-C Prec% | RU-C Saved | RU-N Top-1 | RU-N Wrong | All Wrong | Forbid | Ideal/1k | Net/100sh |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `full_unified` (`0.014`) | 20/120 | 60 | 25.0% | 52 | 0/120 | 3 | 94 | 0 | 112.8 | 80.2 |
| `no_frequency` | 1/120 | 0 | 100.0% | 3 | 0/120 | 0 | 0 | 0 | 9.6 | 261.5 |
| `no_context_support` | 20/120 | 60 | 25.0% | 52 | 0/120 | 0 | 86 | 0 | 109.8 | 80.1 |
| `no_morphology` | 15/120 | 63 | 19.2% | 38 | 0/120 | 4 | 97 | 0 | 99.6 | 70.7 |
| `no_corroboration` | 20/120 | 60 | 25.0% | 52 | 0/120 | 3 | 94 | 0 | 112.2 | 79.5 |
| `no_history` | 20/120 | 60 | 25.0% | 52 | 0/120 | 3 | 94 | 0 | 112.8 | 80.2 |
| `no_utility` | 20/120 | 77 | 20.6% | 52 | 4/120 | 86 | 261 | 0 | 128.5 | 52.9 |
| `no_exact_dominance` | 20/120 | 54 | 27.0% | 52 | 0/120 | 3 | 81 | 0 | 104.2 | 87.3 |
| `comp_margin_003` (`0.03`) | 20/120 | 48 | 29.4% | 52 | 0/120 | 3 | 74 | 0 | 106.4 | 85.4 |
| **`comp_margin_005` (`0.05`, LOCKED)** | **16/120** | **33** | **32.7%** | **43** | **0/120** | **3** | **54** | **0** | **103.0** | **94.5** |
| `comp_margin_008` (`0.08`) | 14/120 | 26 | 35.0% | 37 | 0/120 | 3 | 46 | 0 | 90.0 | 92.8 |
| `comp_margin_010` (`0.10`) | 13/120 | 20 | 39.4% | 35 | 0/120 | 3 | 40 | 0 | 81.3 | 88.9 |
| `wrong_pen_160` (`1.6`) | 20/120 | 60 | 25.0% | 52 | 0/120 | 3 | 94 | 0 | 112.8 | 80.2 |
| `pool_limit_3` | 17/120 | 63 | 21.2% | 42 | 0/120 | 3 | 97 | 0 | 111.1 | 79.0 |
| `pool_limit_8` | 20/120 | 60 | 25.0% | 52 | 0/120 | 3 | 94 | 0 | 112.8 | 80.2 |

**Key ablation findings:**
- **Russian morphology** is a strong real gain (`+5` RU-C Top-1, `+13.2/1k` ideal savings, `+9.5` Net/100sh).
- **Utility gating** is essential (removing it triples total wrong shows `94 → 261` and collapses Net/100sh `80.2 → 52.9`).
- **Completion margin (`0.05`)** is the single cleanest fix: cuts RU-C wrong shows `-45%` (`60 → 33`), raises RU-C precision `25.0% → 32.7%`, and peaks Net/100sh at `94.5` (generalizing across v2 `dev` `74.7 → 84.8` and v2 `holdout_sealed` `67.9 → 76.7`).
- **Candidate pool limit `5`** is optimal (`3` loses recall; `8` adds zero gain).

---

## 3. Real Token-Logprob Confidence Calibration (§3-Cal) & 9-Architecture Comparison on `v2/calibration.json`

### 3.1 Token-Logprob Feature Calibration (Live `llama-server`, `--gpu-layers 99 --ctx-size 512 --parallel 1`)

| Model | Cold Ready | Peak RSS | Feature | N | Brier ↓ | ECE ↓ | Best Threshold (Hits/Shown, Prec%) |
|---|---:|---:|---|---:|---:|---:|---|
| `Qwen3-0.6B-Base` | 526.5 ms | 1030.8 MB | **`length_normalized_prob`** (`exp(meanLP)`) | 164 | **0.1757** | **0.0779** | `0.40` (24/46, 52.2%) — confirms locked `0.44` |
| `Qwen3-0.6B-Base` | 526.5 ms | 1030.8 MB | `first_content_token_prob` | 164 | 0.1790 | 0.2250 | `0.80` (31/43, 72.1%, overconfident) |
| `Qwen3-0.6B-Base` | 526.5 ms | 1030.8 MB | `min_token_prob` | 164 | 0.2013 | 0.1369 | `0.50` (13/21, 61.9%) |
| `Qwen3-1.7B-Base` | 769.4 ms | 1685.1 MB | **`length_normalized_prob`** (`exp(meanLP)`) | 173 | 0.2085 | **0.1216** | `0.30` (42/106, 39.6%; locked `0.57` favors precision) |
| `Qwen3-1.7B-Base` | 769.4 ms | 1685.1 MB | `first_content_token_prob` | 173 | **0.1870** | 0.2340 | `0.75` (39/56, 69.6%) |
| `Qwen3-1.7B-Base` | 769.4 ms | 1685.1 MB | `min_token_prob` | 173 | 0.2442 | 0.2012 | `0.90` (8/8, 100.0%) |

### 3.2 9-Architecture Comparison on `v2/calibration.json` (Locked BEFORE Holdout v3)

| Architecture | RU-C Top-1 | RU-C Wrong | RU-C Prec% | RU-N Top-1 | RU-N Wrong | RU-N Prec% | All Wrong | Forbid | Net/1k | Net/100sh | p95 ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1. Legacy dict (`baseline`) | 15/120 | 46 | 24.6% | 4/120 | 32 | 11.1% | 126 | 0 | 105.0 | 66.6 | 0.3 |
| 2. Legacy model (`0.6B`, `0.16/0.15`) | 28/120 | 62 | 31.1% | 9/120 | 85 | 9.6% | 233 | 1 | 184.7 | 81.3 | 178.5 |
| 3. Stage 2 dict (`weighted-silent`) | 13/120 | 34 | 27.7% | 1/120 | 4 | 20.0% | 55 | 0 | 65.9 | 87.7 | 0.3 |
| 4. Stage 2 + cal `0.6B` | 22/120 | 42 | 34.4% | 7/120 | 6 | 53.8% | 70 | 0 | 116.8 | 119.9 | 121.7 |
| 5. Stage 4 dict orig (`0.014`) | 20/120 | 60 | 25.0% | 0/120 | 3 | 0.0% | 94 | 0 | 112.8 | 80.2 | 0.7 |
| 5b. Stage 4 dict fixed (`0.05`) | 16/120 | 33 | 32.7% | 0/120 | 3 | 0.0% | 54 | 0 | 103.0 | 94.5 | 0.7 |
| 6. Stage 4 orig (`0.014`) + cal `0.6B` | 23/120 | 61 | 27.4% | 4/120 | 3 | 57.1% | 98 | 0 | 124.0 | 86.3 | 96.5 |
| **6b. Stage 4 fixed (`0.05`) + cal `0.6B`** | **21/120** | **35** | **37.5%** | **4/120** | **3** | **57.1%** | **59** | **0** | **122.0** | **107.1** | **111.3** |
| 7. Hybrid S2c+S4n + cal `0.6B` | 22/120 | 42 | 34.4% | 4/120 | 3 | 57.1% | 67 | 0 | 112.2 | 118.4 | 106.8 |
| 8. Hybrid S4c(`0.05`)+S2n + cal `0.6B` | 21/120 | 35 | 37.5% | 7/120 | 6 | 53.8% | 62 | 0 | 126.8 | 108.6 | 110.9 |
| 9. Simplified (`0.05`, no corrob) + `0.6B` | 21/120 | 35 | 37.5% | 4/120 | 3 | 57.1% | 59 | 0 | 120.7 | 106.0 | 115.4 |
| Stage 2 + cal `1.7B` | 29/120 | 39 | 42.6% | 18/120 | 25 | 41.9% | 94 | 0 | 145.0 | 134.8 | 169.2 |
| Stage 4 fixed (`0.05`) + cal `1.7B` | 23/120 | 35 | 39.7% | 12/120 | 9 | 57.1% | 67 | 0 | 129.8 | 112.7 | 180.1 |
| Hybrid S2c+S4n + cal `1.7B` | 29/120 | 39 | 42.6% | 12/120 | 9 | 57.1% | 75 | 0 | 132.8 | 136.4 | 141.1 |

`minCompletionLeaderMargin = 0.05` (`stage4.5-ranker-v2-locked`) was locked in `Sources/Keyboop/PredictionRanker.swift` and verified with `PredictionRanker` (`236 passed, 0 failed`) and `run_harness_tests.sh` (`all 15 suites passed`) **before** opening `holdout_v3_sealed.json`. Zero code changes occurred after Holdout v3 was opened.

---

## 4. ONE-SHOT Sealed Holdout v3 Benchmark (§9, §10, §15, §16)

Dataset: `Tests/PredictionEval/datasets/v3_holdout/holdout_v3_sealed.json` (`1,100` positions, `620` unique families, `120` passages, `18,056` target chars; `288` RU comp, `288` RU next-word, `144` RU abstain, `152` EN pos, `152` RU/EN pos, `64` forbid).  
Server metrics: `Qwen3-0.6B-Base` cold ready `784.6 ms`, peak RSS `732.2 MB`; `Qwen3-1.7B-Base` cold ready `1027.4 ms`, peak RSS `1625.2 MB`.

### 4.1 Position & Ideal Passage Results (All Slices)

| Config (`ideal`) | RU-C Top-1 | RU-C Wrong | RU-C Prec% | RU-C Saved | RU-N Top-1 | RU-N Wrong | RU-N Prec% | EN Top-1 (W) | RU/EN Top-1 (W) | All Wrong | Forbid Show (Q) | Ideal Net/1k | Net/100sh | p95 ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| No-suggestions control | 0/288 | 0 | — | 0 | 0/288 | 0 | — | 0/152 (0) | 0/152 (0) | 0 | 0 (0) | 0.0 | — | 0.0 |
| `baseline` (0.6.2 dict) | 40/288 | 118 | 25.3% | 74 | 21/288 | 77 | 21.4% | 28/152 (49) | 9/152 (46) | 338 | 1 (21) | 105.3 | 64.1 | 0.2 |
| `legacy-model` (`0.6B`, `0.16/0.15`) | 88/288 | 160 | 35.5% | 186 | 46/288 | 198 | 18.9% | 52/152 (63) | 23/152 (85) | 608 | 4 (21) | 201.4 | 85.0 | 158.7 |
| Stage 2 dict (`weighted-silent`) | 17/288 | 65 | 20.7% | 41 | 7/288 | 10 | 41.2% | 15/152 (10) | 3/152 (19) | 118 | 0 (0) | 60.4 | 80.1 | 0.3 |
| Stage 2 + cal `0.6B` | 70/288 | 83 | 45.8% | 149 | 26/288 | 29 | 47.3% | 26/152 (12) | 14/152 (27) | 181 | 1 (13) | 127.7 | 125.3 | 113.4 |
| Stage 4 fixed dict (`unified`) | 39/288 | 93 | 29.5% | 87 | 7/288 | 13 | 35.0% | 18/152 (20) | 5/152 (21) | 170 | 0 (0) | 95.4 | 83.6 | 0.8 |
| Stage 4 fixed + cal `0.6B` | 58/288 | 103 | 36.0% | 141 | 19/288 | 20 | 48.7% | 22/152 (20) | 15/152 (23) | 194 | **0** (13) | 125.6 | 104.0 | 125.1 |
| Hybrid S2c+S4n + cal `0.6B` | 70/288 | 83 | 45.8% | 149 | 19/288 | 20 | 48.7% | 19/152 (16) | 14/152 (24) | 167 | 1 (13) | 120.5 | 121.3 | 112.4 |
| Stage 2 + cal `1.7B` | 85/288 | 72 | 54.1% | 190 | 64/288 | 58 | 52.5% | 35/152 (14) | 25/152 (26) | 203 | **0** (13) | **163.4** | 146.2 | 127.9 |
| Stage 4 fixed + cal `1.7B` | 68/288 | 98 | 41.0% | 166 | 38/288 | 26 | **59.4%** | 26/152 (22) | 18/152 (24) | 199 | **0** (13) | 138.1 | 113.4 | 138.7 |
| **Hybrid S2c+S4n + cal `1.7B`** | **85/288** | **72** | **54.1%** | **190** | **38/288** | **26** | **59.4%** | **26/152 (18)** | **22/152 (20)** | **161** | **0** (13) | **148.5** | **147.3** | **129.6** |

### 4.2 Real-Time Sequential Replay (`120ms` Keystroke Cadence, 120 Passages / 18,056 Chars)

| Config (`120ms`) | Net/1k | Ideal/1k | Net/100sh | Shown | Accepted | p50 ms | p95 ms | p99 ms | Late% | Cancel% | Usable% | Repl | Flicker | Avg Stable ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `baseline` | 75.4 | 105.3 | 69.9 | 1946 | 450 | 0.0 | 0.2 | 2.4 | 48.7% | 1.3% | 12.6% | 0 | 428 | 189.7 |
| `legacy-model` (`0.6B`) | 120.8 | 201.4 | 81.6 | 2675 | 659 | 0.2 | 211.6 | 339.5 | 52.2% | 1.5% | 18.4% | 0 | 806 | 156.2 |
| Stage 2 dict | 42.0 | 60.4 | 87.3 | 869 | 193 | 0.0 | 0.3 | 0.7 | 49.5% | 1.3% | 5.3% | 0 | 105 | 232.8 |
| Stage 2 + cal `0.6B` | 72.3 | 127.7 | 112.3 | 1163 | 352 | 0.1 | 132.0 | 293.0 | 51.0% | 1.3% | 7.3% | 0 | 164 | 191.7 |
| Stage 4 fixed dict | 68.7 | 95.4 | 91.5 | 1357 | 377 | 0.0 | 0.8 | 2.7 | 49.0% | 1.4% | 8.6% | 0 | 189 | 194.6 |
| **Stage 4 fixed + cal `0.6B`** | **85.1** | 125.6 | 102.4 | 1501 | 454 | 0.2 | 131.0 | 293.6 | 50.5% | 1.3% | 9.7% | **0** | 228 | 181.9 |
| Hybrid S2c+S4n + cal `0.6B` | 70.7 | 120.5 | 113.0 | 1130 | 353 | 0.1 | 126.5 | 268.0 | 50.7% | 1.3% | 7.1% | 0 | 147 | 195.5 |
| Stage 2 + cal `1.7B` | 73.4 | 163.4 | 114.8 | 1155 | 346 | 0.1 | 174.3 | 345.0 | 52.0% | 1.3% | 7.3% | 0 | 166 | 186.7 |
| **Stage 4 fixed + cal `1.7B`** | **90.7** | 138.1 | 107.5 | 1523 | 467 | 0.2 | 158.5 | 333.4 | 51.4% | 1.3% | 9.9% | **0** | 241 | 178.4 |
| Hybrid S2c+S4n + cal `1.7B` | 71.9 | 148.5 | **114.8** | 1132 | 350 | 0.1 | 165.0 | 335.5 | 51.9% | 1.3% | 7.2% | 0 | 154 | 192.7 |

**Critical Insight (Fast vs Slow Typing Regime):** On `ideal` latency, `Hybrid S2c+S4n + 1.7B` dominates precision (`54.1%` RU-C / `59.4%` RU-N) and efficiency (`147.3` Net/100sh, `161` wrong). However, at realistic **`120ms` fast typing**, `llama-server` p95 (`126–174ms`) causes `~51%` of model responses to arrive late, so **`Stage 4 fixed` wins real-time savings** (`85.1/1k` with `0.6B`, `90.7/1k` with `1.7B`, beating `baseline` `75.4/1k` and Stage 2/Hybrid `70.7–73.4/1k`) because its sub-millisecond morphology-aware dictionary (`68.7/1k` at `0.8ms` p95) carries fast bursts.

### 4.3 Stability & Cadence Sweep (`Stage 4 fixed + cal Qwen3-0.6B-Base`)

| Cadence | Net/1k | Net/100sh | p50 ms | p95 ms | Late% | Cancel% | Usable% | Visible Replacements | Flicker Reappearances | Avg Stable Display ms |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `60 ms` | 61.1 | 94.3 | 0.2 | 130.1 | 69.0% | 2.5% | 7.3% | 0 | 91 | 95.3 |
| `80 ms` | 80.7 | 89.6 | 0.2 | 159.1 | 57.1% | 1.5% | 10.6% | 0 | 271 | 96.6 |
| `120 ms` | 85.1 | 102.4 | 0.2 | 131.0 | 50.5% | 1.3% | 9.7% | 0 | 228 | 181.9 |
| `180 ms` | 107.6 | 92.2 | 0.1 | 151.8 | 18.9% | 0.2% | 14.5% | 0 | 559 | 191.6 |
| `250 ms` | 119.9 | 100.8 | 0.1 | 140.9 | 5.1% | 0.1% | 15.0% | 0 | 573 | 279.1 |
| `400 ms` | 124.2 | 103.3 | 0.1 | 137.4 | 0.8% | 0.0% | 15.3% | 0 | 591 | 510.5 |
| `natural` | 88.7 | 101.1 | 0.3 | 134.1 | 45.5% | 1.0% | 10.4% | 0 | 254 | 136.3 |
| `ideal` | 125.6 | 104.0 | — | 125.1 | 0.0% | 0.0% | — | 0 | 0 | — |

### 4.4 Question A vs Question B — Paired 95% Family-Clustered Bootstrap CIs (`2,000` resamples, `n=620` families)

- **Question A (New Stack vs Existing 0.6.2 `baseline` dict):**
  - `Stage 4 fixed + 0.6B` vs `baseline`: All precision **`+15.46 pp`** `[+10.42, +20.59]*`, wrong **`-144.0`** `[-177, -113]*`, saved **`+80.0`** `[+13, +152]*`; RU-C hit **`+6.25 pp`** `[+1.72, +11.33]*`, prec **`+10.71 pp`** `[+3.35, +19.16]*`, saved **`+67.0`** `[+32, +110]*`; RU-N prec **`+27.29 pp`** `[+13.09, +42.34]*`, wrong **`-57.0`** `[-72, -42]*`; RU/EN prec **`+23.11 pp`** `[+9.78, +36.92]*`, wrong **`-23.0`** `[-38, -9]*`.
  - `Stage 4 fixed + 1.7B` vs `baseline`: All hit **`+5.91 pp`** `[+3.55, +8.31]*`, prec **`+21.62 pp`** `[+16.52, +26.94]*`, wrong **`-139.0`** `[-172, -108]*`, saved **`+244.0`** `[+168, +326]*`; RU-C hit **`+9.72 pp`** `[+4.78, +14.67]*`, RU-N hit **`+5.90 pp`** `[+2.67, +9.18]*`, RU-N prec **`+37.95 pp`** `[+27.37, +49.94]*`.
  - `Stage 2 + 0.6B` vs `baseline`: All hit **`+4.32 pp`** `[+2.05, +6.70]*`, prec **`+22.13 pp`** `[+17.09, +27.19]*`, wrong **`-157.0`** `[-191, -122]*`, saved **`+163.0`** `[+85, +248]*`.
- **Question B (New Architecture vs `legacy-model` with the SAME `Qwen3-0.6B-Base` model):**
  - `Stage 4 fixed + 0.6B` vs `legacy-model`: Wrong shows **`-414.0`** `[-466, -364]*` (`-68%` noise!), precision **`+11.48 pp`** `[+6.55, +16.63]*`, RU-N precision **`+29.87 pp`** `[+15.70, +44.60]*` (`-178` wrong), at a recall trade-off of `-10.80 pp` hit (`-318` saved) because `legacy-model` spams `817` shows (74% of all positions, `806` flicker reappearances, `4` forbid leaks).
  - `Stage 2 + 0.6B` vs `legacy-model`: Wrong **`-427.0`** `[-473, -380]*`, precision **`+18.16 pp`** `[+13.56, +22.55]*`.
  - `Hybrid S2c+S4n + 0.6B` vs `legacy-model`: Wrong **`-441.0`** `[-489, -394]*` (`-73%` noise!), precision **`+16.81 pp`** `[+11.92, +21.56]*`.
- **`Qwen3-1.7B-Base` vs `Qwen3-0.6B-Base` (Same `Stage 4 fixed` architecture):**
  - All hit **`+4.09 pp`** `[+2.40, +5.86]*`, precision **`+6.16 pp`** `[+2.84, +9.56]*`, saved **`+164.0`** `[+99, +241]*` with virtually unchanged wrong shows (`+5.0` `[-7, +17]`, n.s.) — `+893 MB` RSS and `+27 ms` p95 latency cost.

---

## 5. Semantic Appropriateness & Blind A/B/N Slices (§13)

Generated via `Tests/PredictionEval/semantic_eval.py` (`seed=45003`, anonymized blind packet at `/tmp/keyboop-stage45/blind_packet.json`, `0` acceptable-alternative keystrokes counted in `saved_keystrokes_exact_only`):

| Config | Shown | Exact | Acceptable Alt (0 saved) | Saved (Exact Only) | Grammatical% | Semantic% | Mean Naturalness | Nonsensical | Forbid Shows | Mean Annoyance ↓ |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `baseline` | 436 | 98 | 13 | 271 | 90.8% | 28.6% | 0.662 | 0 | 1 | 0.146 |
| `legacy_model_06b` | 817 | 209 | 44 | 669 | 94.4% | 35.4% | 0.689 | 0 | 4 | 0.257 |
| `stage2_06b` | 317 | 136 | 15 | 434 | 93.4% | 52.6% | 0.758 | 0 | 1 | 0.077 |
| `stage4_06b` | 308 | 114 | 9 | 351 | 91.2% | 43.9% | 0.725 | 0 | **0** | 0.085 |
| `hybrid_06b` | 289 | 122 | 10 | 355 | 92.4% | 49.8% | 0.750 | 0 | 1 | 0.072 |
| `stage4_17b` | 349 | 150 | 16 | 515 | 93.1% | 51.9% | 0.759 | 0 | **0** | 0.084 |
| **`hybrid_17b`** | **332** | **171** | **17** | **551** | **94.3%** | **61.2%** | **0.799** | **0** | **0** | **0.068** |

### Extracted 20 / 20 / 20 Qualitative Slices (`stage4_06b` vs `baseline`, total `218` improvements vs `78` regressions)

- **Top Improvements (sample of 20 in `comparison_slices.json`):**
  1. `v3-seq-ru-wrk-11-s1` (`ru/nw`): `...инструктаж по информационной ` → `безопасности` (baseline: `политике`)
  2. `v3-seq-ru-wrk-13-s0` (`ru/comp`): `Аудиторская проверка не обнар` → `ужила` (baseline: `ужили` — gender/number agreement fixed!)
  3. `v3-seq-ru-ast-15-s3` (`ru/comp`): `...эффект от внедр` → `ения` (baseline: `ение` — genitive case fixed!)
  4. `v3-seq-ru-msg-10-s0` (`ru/comp`): `Только что вышел из киноте` → `атра` (baseline: `атр` — genitive case fixed!)
  5. `v3-ru-ast-s20` (`ru/comp`): `...в гранёном стак` → `ане` (baseline: `ан` — prepositional case fixed!)
  6. `v3-ru-ast-s67` (`ru/abstain`): `...SELECT count(*) FROM ord` → `None` (baseline leaked `er`!)
  7. `v3-ru-en-s32` (`ru_en/comp`): `...кроссовки New Bal` → `ance` (baseline: `ls`)
- **Top Regressions (sample of 20 in `comparison_slices.json`):**
  1. `v3-seq-ru-ast-07-s0` (`ru/comp`): `...ржаного хле` → `бом` vs expected `ба` (baseline: `ба`)
  2. `v3-seq-ru-wrk-05-s0` (`ru/comp`): `...юридический отдел присл` → `ать` vs expected `ал` (baseline: `ал`)
  3. `v3-ru-ast-s23` (`ru/comp`): `...закипает при меньш` → `инстве` vs expected `ей` (baseline: `ей`)
  4. `v3-ru-msg-s51` (`ru/nw`): `...желаю крепкого ` → `None` vs expected `здоровья` (conservative abstain)
  5. `v3-ru-ast-s63` (`ru/nw`): `...копию базы ` → `None` vs expected `данных` (conservative abstain)
- **Hard / Ambiguous (sample of 20 in `comparison_slices.json`):**
  - Open-slot continuations where `stage4_06b` cleanly abstained instead of guessing wrong: `...аналог Adobe ` (base: `flash`), `...блины со ` (base: `мной`), `...внешнего ` (base: `мира`), `...сильный ` (base: `ветер` vs `дождь`).

---

## 6. Privacy & `forbid` Audit (Transparent Report)

- **Security / Sensitive Contexts (`51/64` forbid items: passwords, API keys, URLs, emails, filesystem paths, secure fields, terminal commands, code tokens):** **0 shows AND 0 model queries** across ALL Stage 2 / Stage 4 / Hybrid configs.
- **Linguistic `forbid` items (`13/64` items):** `6` nonsense/unknown strings (`Qzplxmnv`, `Квыршляп`, `Zxqvrtpl`, `брымзголь`, `Фыршплук`, `шмырклюк`), `3` typos (`электраэнергия`, `кортошку`, `Kubernetis`), `3` fused words (`Подписалидоговор`, `набалкон`, `слитноеслово`), `1` SQL fragment (`SELECT count(*) FROM ord`).
  - `stage4_06b`, `stage4_17b`, `stage2_17b`, `hybrid_17b` all produced **0 forbid shows** (`fb = 0`).
  - `stage2_06b` and `hybrid_06b` leaked **1 garbage show** (`We visited Qzplxmnv` → `zvzvzvzvzvzvzvzvzvzvzvzv`), and `legacy-model` leaked **4** (`baseline` leaked **1**).
  - **Follow-up item before default enablement:** Add an unknown-token / high-perplexity / SQL-keyword pre-query guard so those 13 linguistic `forbid` items never even invoke `llama-server`.

---

## 7. Isolated Experimental Build, A/B Pilot & Instant Rollback (§17)

> Historical instructions only. The 4.5 binary did not resolve all the documented policy aliases or isolate all prediction stores. Use the [4.6 pilot procedure](stage4.6-results.md) for new measurements.

- **Isolated Build Artifact:** `/tmp/keyboop-stage45-build/Keyboop-stage45.app`
  - `CFBundleIdentifier`: `ru.keyboop.app.stage45` (isolated data dir `~/Library/Application Support/Keyboop-ru.keyboop.app.stage45/`)
  - `/Applications/Keyboop.app` and `~/Library/Application Support/Keyboop/` are **completely untouched**.
  - Verified with `codesign --verify --deep --strict` (OK), `lipo -info` (`arm64` fresh dev build), and `Info.plist` OK (bundle ID intentionally `ru.keyboop.app.stage45` rather than production `ru.keyboop.app`).
- **Opt-In Pilot Launch (Stage 4 fixed + calibrated `Qwen3-0.6B-Base` or `Qwen3-1.7B-Base`):**
  ```bash
  KEYBOOP_PREDICTION_POLICY_MODE=unified-ranker \
  KEYBOOP_PREDICTION_EXPERIMENT_ID=stage45-pilot-v1 \
  open /tmp/keyboop-stage45-build/Keyboop-stage45.app
  ```
- **Instant Rollback:** Quit `Keyboop-stage45.app` (or unset `KEYBOOP_PREDICTION_POLICY_MODE` / set `defaults write ru.keyboop.app.stage45 keyboop.local.predictionPolicyMode legacy`). Production `/Applications/Keyboop.app` remains on untouched 0.6.2 `legacy` defaults.
