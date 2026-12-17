# Stage 4.5 — Live Progress Tracker & Baseline Reproduction Passport

- **Date Updated:** 2026-12-17
- **Branch:** `codex/prediction-quality-4-5`
- **Base Revision:** `026e999db5752536b75af034950c3af7ce523a57` (short: `026e999`)
- **App Default Mode:** `.legacy` (0.6.2, exact `23/38` dictionary shows — preserved until live Mac pilot passes)
- **Related Documents:** [Stage 4.5 Spec](stage4.5-spec.md), [Stage 4.5 Plan](stage4.5-plan.md), [Stage 4 Final Report (4.4)](stage4-final-4.4.md)

---

## 1. Section-by-Section Progress Tracker (20 Sections across Waves 1–3)

| Sec | Wave | Title | Owner | Status | Notes / Commit |
|---:|---:|---|---|---|---|
| **1** | 1 | Independent Review Verification, Spec/Plan & Fresh Baseline Passport | `docs45` | **READY FOR REVIEW** | 8/9 sub-claims confirmed, 1 nuanced (R5b); `026e999` baseline reproduced |
| **2** | 1 | P0 — Unified Confidence Profile Resolution (`WordCompletion` + `PredictiveLocalModel`) | `p0-runtime` | **IN PROGRESS** | Wave 1 parallel worker |
| **3** | 1 | P0 — Eliminate Hardcoded `0.78` & Wire Real Token Logprobs | `p0-runtime` | **IN PROGRESS** | Wave 1 parallel worker |
| **4** | 1 | P0 — Privacy Boundaries (`isManagedBuiltInLocalServer`) & 0-Query Forbid Gate (11 cases) | `p0-runtime` | **IN PROGRESS** | Wave 1 parallel worker |
| **5** | 2 | P0 — Evaluation Harness Parity (`PredictionRanker`/`DisplayStabilizer` in replay, `top3` post-rerank) | TBD (Wave 2) | **PENDING** | Blocked on Wave 1 (`p0-runtime`) |
| **6** | 2 | Russian Completion & Next-Word Error Analysis | TBD (Wave 2) | **PENDING** | Blocked on Section 5 |
| **7** | 2 | Real-Logprob Calibration & Utility Tuning (`dev`/`cal` only) | TBD (Wave 2) | **PENDING** | Blocked on Sections 5, 6 |
| **8** | 2 | 12 Diagnostic Russian Phrases & Open Regression Verification | TBD (Wave 2) | **PENDING** | Blocked on Sections 6, 7 |
| **9** | 2 | Multi-Model Comparison (`0.6B` vs `1.7B` vs `0.8B` + Rescoring Audit) | TBD (Wave 2) | **PENDING** | Blocked on Sections 5, 7, 11 |
| **10** | 2 | Language-Specific Routing & EN / RU-EN Regression Fix | TBD (Wave 2) | **PENDING** | Blocked on Sections 7, 9 |
| **11** | 1 | Deep Root-Cause Audit of RUTO 65M (`Q8_0` & `F16` GGUF, raw token-IDs, license) | `ruto-deep` | **IN PROGRESS** | Wave 1 parallel worker |
| **12** | 1 | New Independent Sealed Holdout v3 (`>= 1,050` positions, zero-leakage validator) | `holdout-v3` | **IN PROGRESS** | Wave 1 parallel worker |
| **13** | 1 | Semantic Appropriateness & Anonymized Blind A/B/N Comparison Framework | `holdout-v3` | **IN PROGRESS** | Wave 1 parallel worker |
| **14** | 1 | P1 — Dynamic `ExperimentProfile.current` & True Dev/Prod `Application Support` Isolation | `p0-runtime` | **IN PROGRESS** | Wave 1 parallel worker |
| **15** | 3 | Lock `stage4.5-ranker-locked` & Full Pre-Holdout CI/Safety Gate | TBD (Wave 3) | **PENDING** | Blocked on Wave 2 |
| **16** | 3 | v2 `holdout_sealed.json` Regression Re-Run (Fixed Harness + `0.6B`/`1.7B`) | TBD (Wave 3) | **PENDING** | Blocked on Section 15 |
| **17** | 3 | One-Shot Sealed Evaluation on New `holdout_v3_sealed.json` | TBD (Wave 3) | **PENDING** | Blocked on Sections 12, 15 |
| **18** | 3 | Blind A/B/N Semantic Evaluation & Top-20 Slices | TBD (Wave 3) | **PENDING** | Blocked on Sections 13, 17 |
| **19** | 3 | Isolated Dev/Experimental `.app` Bundle Build & Full Verification | TBD (Wave 3) | **PENDING** | Blocked on Section 15 |
| **20** | 3 | Final Stage 4.5 Report, Docs & Interactive Live Mac Pilot Handoff | TBD (Wave 3) | **PENDING** | Blocked on Sections 16–19 |

---

## 2. Fresh Stage 4.5 Baseline Environment Passport (Captured 2026-12-17 on `026e999`)

### 2.1 Hardware, OS & Runtime

| Property | Measured Value |
|---|---|
| **Git Branch / Revision** | `codex/prediction-quality-4-5` @ `026e999db5752536b75af034950c3af7ce523a57` |
| **Host OS** | macOS `27.2` (`BuildVersion: 26B123`) |
| **Hardware** | `Apple M4 Pro` (`arm64`), `64 GiB` RAM (`68,719,476,736` bytes) |
| **Bundled `llama-server`** | `/Applications/Keyboop.app/Contents/Helpers/llama/llama-server` — `version: 0.6.0-dev (build 11490, commit 9c2e0e491)`, `AppleClang 21.0.0.21000101`, `Darwin arm64` |
| **Production App & Settings** | `/Applications/Keyboop.app` and `~/Library/Application Support/Keyboop/` untouched (zero writes) |

### 2.2 Verified SHA-256 Checksums

#### Local Evaluation Models (`/tmp/keyboop-eval-models/*.gguf`)

| File | Verified SHA-256 |
|---|---|
| `/tmp/keyboop-eval-models/futo_ru_65m_v2_f16.gguf` | `6367ed47db22aec6a7a27bdec3659804513845d2c218e313ea33206baffcf74f` |
| `/tmp/keyboop-eval-models/futo_ru_65m_v2_Q8_0.gguf` | `f0d3766d918e42d1eff29c81e3617737b9ed59400c94c0b7c2bfb93e00a1efac` |
| `/tmp/keyboop-eval-models/qwen3-0.6b-base-q4_k_m.gguf` | `218d3f063193b40008d4e63d90cf83e7dc6d33a8c6c1c647589f868a8fc74492` |
| `/tmp/keyboop-eval-models/qwen3-1.7b-base-q4_k_m.gguf` | `97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9` |
| `/tmp/keyboop-eval-models/Qwen3.5-0.8B-Base-Q4_K_M.gguf` | `c736a47eded0b5af672caf5f2622b4edd6a378a78c6e30a97867ccc6f6d39537` |

#### App Resources (`Sources/Keyboop/Resources/*.json`)

| Resource | Verified SHA-256 |
|---|---|
| `completion_dictionary_ru.json` | `f484d99d03633c72128f6b6cb65d96149b3fee52f19849fd127754c076280b51` |
| `gigaam-onnx-catalog.json` | `ed792b564ed528e3669c38ce9eb08eee73c6671437bf0312f3feea61cd20884a` |
| `infill_words.json` | `1444881b008109bb0e908f4ae7531825ce4001579b00707ad893f067a8a5ba7d` |
| `models-catalog.json` | `9ba828230f328afb3a138807e2b832f662bd4e7bc8ebc0b8db123c3ecbe8a0a8` |
| `morphology_ru_v1.json` | `eccb2d762581406d7b6a146ee676fb47747076326d5386647511b7a7e715d46c` |
| `next_words_weighted.json` | `0b1f5dc00faa3eb849ede8990c21b29ecbb71ff614cdf6f531be1846605eb032` |
| `next_words.json` | `c77a9a87f321ffabd1605584c6f1dfe8e7fec747913fc18f967d657bbaa1f373` |
| `prediction_benchmark.json` | `293afec1956e249b2b2afebd863a78140a3b8145a639a4cc4ed426071cea522a` |
| `trigrams_en.json` | `681b522337091c1518cdc8ea6a8654681fabd3a8356d59be49e98c441db469bf` |
| `trigrams_ru.json` | `69056ac090486cfe6746b8910fa3dc1f45182bd47f5d08ee0b3688ad7d94adb3` |
| `typo_rules.json` | `c4a8fc6496dc8acb925fddc34d83ee5d5beb6f72d749a7a22e883244e00bace1` |
| `word_frequencies.json` | `8a21a2f9e4f3c93ed3227cc08d6578c227d3a96826e6fd56df51e1f12dc64019` |
| `words_en.json` | `1d16ce0065f60c0126ec24bf62179780c4203bb485eb1dcaa81e7e6b7385ee98` |
| `words_ru.json` | `704f45617f2b9aeea99e3abc21b0d2a3e795ab98a95d90292c8b04e7f962c4d2` |

#### v2 Evaluation Datasets (`Tests/PredictionEval/datasets/v2/*.json`)

| Dataset | Verified SHA-256 |
|---|---|
| `dev.json` | `a5b35d6cd02900931d0c9bfa43ddfa5a276c8362394c713a0a8108b9f50a4306` |
| `calibration.json` | `7bb55780c0fc4fbcc664236c1b763fb8e007dada038362b8e7b235d6357f1fb1` |
| `holdout_sealed.json` | `16eed9aca104a6d2dc7f78fe7dfe38955ab206c1be01597024e1b0e3f3d3133a` |
| `manifest.json` | `48f4631a1a743d8bfa7e9c8ca1b22b9833168395177d74ede760be5bf3f964be` |

---

## 3. Live Reproduced `026e999` Baseline Metrics (2026-12-17)

### 3.1 Legacy 38-Case Dictionary & Pipeline Benchmarks

| Command | Group | Cases | Shown | Hit % | Prec % | Wrong | Potential Saved | `first_p95_ms` | Notes |
|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| `tools/benchmark-prediction --dictionary` | `all` | 38 | **23** | 34.2% | 56.5% | 10 | 40 | `0.122` | Exact 0.6.2 baseline (1 interrupted, 0 errors) |
| `tools/benchmark-prediction --pipeline` | `pipeline all` | 38 | **23** | 34.2% | 56.5% | 10 | 40 | `0.203` | `dictionary_shows=23`, `model_shows=0`, `misses=14` |
| `tools/benchmark-prediction --pipeline` | `pipeline-edges` | 27 | 8 | 18.5% | 62.5% | 3 | 12 | `0.091` | `negative_shows=1/11` (`abbreviation`) |
| `tools/benchmark-prediction --pipeline` | `pipeline-empty` → `pipeline-history` | 5 | `0 → 1` | `0.0% → 20.0%` | `— → 100.0%` | 0 | `0 → 5` | `0.212` | `personal-learn` only, 0 leaks |

### 3.2 v2 Dataset Baseline (`--v2-eval`, `--policy baseline --speed ideal`)

#### Single-Position Summary

| Split | Slice | Total (Pos) | Avail % | Top-1 % | Hit@3 % | Prec % | Extra Pos | Forbid Show / Q | Low-U Show | RLWE | `p95` ms |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **`dev.json`** | **`all`** | **900 (720)** | **38.1** | **10.4** | **17.8** | **21.0** | **240** | **1 / 29** | **41** | **37** | `0.161` |
| `dev.json` | `lang:ru` | 600 (480) | 42.5 | 9.6 | 18.1 | 19.6 | 166 | 1 / 21 | 22 | 37 | `0.248` |
| `dev.json` | `lang:ru_en` | 150 (120) | 13.3 | 5.0 | 7.5 | 16.7 | 24 | 0 / 3 | 6 | 0 | `0.083` |
| `dev.json` | `lang:en` | 150 (120) | 45.0 | 19.2 | 26.7 | 26.7 | 50 | 0 / 5 | 13 | 0 | `0.024` |
| **`calibration.json`** | **`all`** | **450 (360)** | **39.4** | **8.9** | **13.3** | **20.3** | **112** | **0 / 17** | **14** | **15** | `0.237` |
| `calibration.json` | `lang:ru` | 300 (240) | 40.8 | 7.9 | 12.9 | 17.9 | 78 | 0 / 12 | 9 | 14 | `0.387` |
| `calibration.json` | `lang:ru_en` | 75 (60) | 28.3 | 6.7 | 8.3 | 25.0 | 11 | 0 / 2 | 1 | 1 | `0.210` |
| `calibration.json` | `lang:en` | 75 (60) | 45.0 | 15.0 | 20.0 | 25.0 | 23 | 0 / 3 | 4 | 0 | `0.026` |

#### Sequential Passage Replay (`ideal`, `simulated_cli`)

| Split | Group | Passages | Target Chars | Shown | Accepted | Net Saved | `Net / 100` | **`Net / 1k chars`** | `sim_cli p95` ms | Ready ms / Peak RSS |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| **`dev.json`** | **`all`** | **116** | **14,627** | **2,378** | **514** | **1,472** | **61.9** | **`100.6`** | `0.313` | `826.7 ms` / `73.7 MiB` |
| `dev.json` | `ru` / `ru_en` / `en` | 80 / 18 / 18 | 10,269 / 1,969 / 2,389 | 1,580 / 301 / 497 | 314 / 57 / 143 | 950 / 162 / 360 | 60.1 / 53.8 / 72.4 | `92.5` / `82.3` / `150.7` | `0.407` / `0.323` / `0.029` | — |
| **`calibration.json`** | **`all`** | **58** | **7,056** | **1,112** | **233** | **741** | **66.6** | **`105.0`** | `0.275` | `813.5 ms` / `73.6 MiB` |
| `calibration.json` | `ru` / `ru_en` / `en` | 40 / 9 / 9 | 4,936 / 974 / 1,146 | 745 / 128 / 239 | 156 / 19 / 58 | 518 / 52 / 171 | 69.5 / 40.6 / 71.5 | `104.9` / `53.4` / `149.2` | `0.352` / `0.287` / `0.031` | — |
