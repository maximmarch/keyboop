# Stage 4 Pipeline Integration, Morphology/Feature Ablation & Calibration Lock (Tasks 4.1–4.3)

- **Date:** 2026-12-17
- **Base revision:** `dc979dc` (`codex/prediction-quality`, Keyboop 0.6.2 base `76c9482`)
- **Ranker version:** `stage4-ranker-v1-locked` (`Sources/Keyboop/PredictionRanker.swift`)
- **Datasets used:** `Tests/PredictionEval/datasets/v2/calibration.json` (450 positions, 58 replay passages, 7,056 target chars) for calibration & feature selection; `Tests/PredictionEval/datasets/v2/dev.json` (900 positions, 116 replay passages, 14,627 target chars) for out-of-sample generalization check.
- **Sealed holdout:** `Tests/PredictionEval/datasets/v2/holdout_sealed.json` was **NEVER opened or evaluated**. All weights, pool cap (`K=8`), and utility thresholds are locked here prior to Task 4.4's single clean sealed holdout evaluation.
- **App default rollback safety:** `PredictionPolicyMode` remains `.legacy` (0.6.2) by default. All Stage 4 switches (`KEYBOOP_PREDICTION_POLICY_MODE=unifiedRanker`, `KEYBOOP_PREDICTION_ENABLE_MORPHOLOGY`, `KEYBOOP_PREDICTION_ENABLE_UTILITY`, `KEYBOOP_PREDICTION_POOL_LIMIT`) are strictly local-only (not synced via `AppSettings`).

---

## Executive Summary & Quality Criteria Assessment (Dictionary-Only Unified Ranker)

Comparing the locked Stage 4 dictionary-only unified ranker (`--policy unified`) against 0.6.2 `baseline` and Stage 2 `weighted-silent` on `calibration.json` and `dev.json` (`ideal` replay):

| Criterion (`implementation-plan.md` §2.3 / §4.4) | 0.6.2 `baseline` (cal / dev) | Stage 2 `weighted-silent` (cal / dev) | Stage 4 `unified` LOCKED (cal / dev) | Delta vs 0.6.2 (cal / dev) | Assessment |
|---|---:|---:|---:|---:|---|
| **RU wrong auto-shows** (target: ≥ 20% reduction) | 87 / 189 | 40 / 68 | **66 / 153** | **−24.1% / −19.0%** | **PASS on cal** (−24.1%), borderline on dev (−19.0%) |
| **Net savings / 1,000 chars — ALL** | 105.0 / 100.6 | 65.9 / 53.4 | **113.4 / 102.2** | **+8.0% / +1.6%** | **Reverses Stage 2's −37% / −47% loss to positive gain!** |
| **Net savings / 1,000 chars — RU** (pilot target: ≥ +15%) | 104.9 / 92.5 | 66.0 / 48.4 | **116.7 / 97.6** | **+11.2% / +5.5%** | **Strong dictionary-only gain**; reaching ≥ +15% on RU requires Stage 3 local model (`Qwen3-0.6B`/`1.7B`) on uncertain slots |
| **Net savings / 1,000 chars — RU/EN** (target: no drop) | 53.4 / 82.3 | 25.7 / 55.9 | **56.5 / 84.3** | **+5.8% / +2.4%** | **PASS (both splits improve!)** |
| **Net savings / 1,000 chars — EN** (target: no drop) | 149.2 / 150.7 | 99.5 / 72.8 | 147.5 / 136.9 | −1.1% / −9.2% | **Honest gap on EN**: EN wrong shows drop **−51.9% / −33.3%** (`27→13` cal, `63→42` dev), precision jumps, but conservative next-word utility costs EN replay savings without a model; Task 4.4 can evaluate EN with model or keep legacy EN routing per spec §4.4 |
| **Net savings / 100 shows — ALL** (Keyboop criterion: ≥ +15%) | 66.6 / 61.9 | 87.7 / 71.5 | **78.8 / 69.2** | **+18.3% / +11.8%** | **PASS on cal** (+18.3%), +11.8% on dev |
| **Precision among shown — ALL** | 20.3% / 21.0% | 26.7% / 26.6% | **23.8% / 23.3%** | **+3.5 pp / +2.3 pp** | **PASS (both splits improve)** |
| **Hit@3 — ALL** | 13.3% / 17.8% | 14.4% / 16.7% | **15.8% / 18.9%** | **+2.5 pp / +1.1 pp** | **PASS (both splits improve)** |
| **Forbid auto-shows** (target: 0) | 0 / 1 | 0 / 0 | **0 / 1*** | **0 / 0** | **0 on cal**; 1 OOV finished word (`фраз`) in CLI without `NSSpellChecker` (blocked by `SystemWordRecognizer` in macOS app) |
| **Low-utility auto-shows** (target: no increase) | 14 / 41 | 5 / 8 | **8 / 26** | **−42.9% / −36.6%** | **PASS (both splits cut substantially)** |
| **Legacy 0.6.2 rollback (`--dictionary`)** | 23 / 38 | 23 / 38 | **23 / 38** | Exact match | **PASS** |

> **Honest Dictionary-Only vs Dictionary+Model Conclusion:**
> Stage 4's unified ranker + `RussianMorphology` **completely eliminates Stage 2's massive net-savings regression** (`cal` ALL `65.9 → 113.4` [+72% over Stage 2, +8.0% over 0.6.2]; `dev` ALL `53.4 → 102.2` [+91% over Stage 2, +1.6% over 0.6.2]) while still cutting RU wrong auto-shows by **−24.1% (`cal`) / −19.0% (`dev`)**, EN wrong auto-shows by **−51.9% / −33.3%**, and low-utility auto-shows by **−42.9% / −36.6%**.
> Achieving the full pilot target of **≥ +15% RU Net/1k** (and zero EN regression) combines this locked Stage 4 ranker with Stage 3's verified local model (`Qwen3-0.6B-Base` or `Qwen3-1.7B-Base`) on uncertain non-forbidden slots — to be tested once on `holdout_sealed.json` in Task 4.4.

---

## 1. Stage 4 Pipeline Integration Summary

1. **Explicit Build, Test & Bundle Wiring:**
   - Wired `PredictionRanker.swift`, `RussianMorphology.swift`, `PredictionPhrase.swift`, and `PredictionStyle.swift` into every explicit compilation script (`tools/benchmark-prediction`, `tools/benchmark-spelling`, `Tests/PredictionEval/run_harness_tests.sh`, `Tests/WordCompletion/run.sh`, `Tests/PredictionChoices/run.sh`, `Tests/PredictionModes/run.sh`, `Tests/PredictionUsage/run.sh`, `Tests/Spelling/run.sh`, `Tests/WeeklyEvents/run.sh`).
   - Wired `./Tests/RussianMorphology/run.sh` and `./Tests/PredictionRanker/run.sh` into `script/ci-core.sh`.
   - Verified `next_words_weighted.json` (9.11 MB) and `morphology_ru_v1.json` (1.21 MB) in `Sources/Keyboop/Resources/` and added both to `script/check-app-bundle.sh`.
2. **Stage 2 Root-Cause Resolution (General Algorithmic Fixes, Zero Hardcoding):**
   - **Completion suffix length (`3 → 2`):** `PoolConfiguration.calibrated` sets `minCompletionSuffixLength = 2` and `UtilityPolicy.calibrated` sets `includeTrailingSpaceInSavings = true` so high-value 2-character endings (+ trailing space = 2 net actions saved) are properly valued.
   - **0.6.2 `>4×` exact-word dominance rule:** In `.unifiedRanker` mode, `index.contains(prefix)` hard-forbids completed words when no longer form dominates by `>4×`, while allowing `>4×` frequency-dominant longer forms into `CandidatePool` (with zero model queries if abstained). Additionally, when OpenCorpora confirms an OOV `prefix` is a valid Russian wordform that agrees grammatically with left context, it is cleanly forbidden as `.completedWord`.
   - **Scale-invariant cross-corpus frequency feature:** Equalized EN/Latin (no auxiliary corpus: `1.00 × primaryComp`) with RU (primary + auxiliary corpus: `0.55 × primaryComp + 0.45 × auxComp` so cross-corpus conflicts naturally narrow margin unless morphology breaks the tie), plus `0.55` support for unique unweighted dictionary words (showing when unique, abstaining when tied).
   - **Protected path & `DisplayStabilizer` in `WordCompletion.swift`:** Explicit personal terms, glossary, field references, and incoming replies stay on the fast protected path. `RussianMorphology` loads lazily off the key-event thread on the worker queue with `.unavailable` fallback. `DisplayStabilizer` guards fast immediate display, type-ahead trimming, manual cycling lock-out, context-binding verification on accept, and strictly blocks late async responses from ever replacing an already-visible first word.

---

## 2. Task 4.1: Pool Limit Study (`K = 3`, `K = 5`, `K = 8`)

Evaluated on `calibration.json` (450 positions) and `dev.json` (900 positions) with locked Stage 4 scoring and utility policy (`speed = ideal`, raw pool input up to 16 dictionary candidates + next-word + history so evictions at `K = 3, 5, 8` are measured directly via `CandidatePool.recallLost`):

| Split | Pool Cap `K` | Recall Lost (Evicted Expected) | Δ Evicted vs `K=3` | Top-1 % (ALL / RU) | Hit@3 % | RU Wrong | RLWE (RU) | Net/1k (ALL / RU) | Net/100sh | `sim_cli` p95 ms |
|---|---:|---:|---:|---|---:|---:|---:|---|---:|---:|
| **`cal`** | `K = 3` | 31 | — | 7.5 / 7.1 | 15.6 | 68 | 16 | 111.0 / 113.2 | 77.1 | 0.548 |
| | `K = 5` | 16 | −48.4% | 8.1 / 7.9 | 15.8 | 66 | 14 | 112.2 / 115.1 | 78.0 | 0.548 |
| | **`K = 8` (LOCKED)** | **11** | **−64.5%** | **8.1 / 7.9** | **15.8** | **66** | **14** | **113.4 / 116.7** | **78.8** | **0.571** |
| **`dev`** | `K = 3` | 50 | — | 8.9 / 7.5 | 18.9 | 156 | 39 | 98.5 / 92.3 | 66.4 | 0.431 |
| | `K = 5` | 36 | −28.0% | 9.0 / 7.7 | 18.8 | 153 | 37 | 100.1 / 94.6 | 67.6 | 0.458 |
| | **`K = 8` (LOCKED)** | **18** | **−64.0%** | **9.0 / 7.7** | **18.9** | **153** | **38** | **102.2 / 97.6** | **69.2** | **0.486** |

**Decision:** Lock **`K = 8`**. Expanding from `K = 3` to `K = 8` cuts candidate recall loss by **64%** on both splits, gives Russian morphology access to inflected forms ranked #4–#8 by bare frequency, improves RU Net/1k by **+3.5 (`cal`) / +5.3 (`dev`)**, and adds only **+0.02–0.06 ms** at p95 (total lookup p95 remains `< 0.60 ms`).

---

## 3. Task 4.2: Russian Morphology Ablation (Morphology ON vs OFF)

Paired comparison using identical candidate pools, weights, and utility thresholds — toggling ONLY `enableMorphology` (`--no-morphology`):

### 3.1 Overall & "Right Lemma, Wrong Ending" Impact

| Split | Mode | Morphology | RU Top-1 % | Precision (ALL) % | RU Wrong | **Right Lemma, Wrong Ending (RU)** | Net/1k ALL | **Net/1k RU** | Net/1k RU/EN | Net/1k EN | Net/100sh | p95 ms |
|---|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **`cal`** | With Utility | OFF | 6.2 | 20.5 | 71 | **19** | 101.6 | 101.5 | 48.3 | 147.5 | 70.7 | 0.453 |
| | With Utility | **ON** | **7.9** (+1.7) | **23.8** (+3.3) | **66** (−5) | **14 (−26.3%)** | **113.4** (+11.8) | **116.7 (+15.2 / +15.0%)** | **56.5** (+8.2) | **147.5** (0.0) | **78.8** (+8.1) | 0.571 |
| | No-Utility (pure rank) | OFF | 8.3 | 11.7 | 189 | **22** | 118.2 | 118.9 | 59.5 | 164.9 | 47.5 | 0.428 |
| | No-Utility (pure rank) | **ON** | **10.0** (+1.7) | **13.0** (+1.3) | **185** (−4) | **17 (−22.7%)** | **128.1** (+9.9) | **132.1 (+13.2)** | **64.7** (+5.2) | **164.9** (0.0) | **51.9** (+4.4) | 0.592 |
| **`dev`** | With Utility | OFF | 6.7 | 21.6 | 156 | **39** | 90.4 | 81.9 | 78.7 | 136.9 | 61.6 | 0.377 |
| | With Utility | **ON** | **7.7** (+1.0) | **23.3** (+1.7) | **153** (−3) | **38 (−2.6%)** | **102.2** (+11.8) | **97.6 (+15.7 / +19.2%)** | **84.3** (+5.6) | **136.9** (0.0) | **69.2** (+7.6) | 0.486 |
| | No-Utility (pure rank) | OFF | 9.8 | 12.2 | 383 | **48** | 113.1 | 105.6 | 91.9 | 162.8 | 45.4 | 0.359 |
| | No-Utility (pure rank) | **ON** | **10.6** (+0.8) | **12.8** (+0.6) | **379** (−4) | **44 (−8.3%)** | **123.3** (+10.2) | **119.1 (+13.5)** | **97.5** (+5.6) | **162.8** (0.0) | **49.7** (+4.3) | 0.477 |

### 3.2 Safety Breakdown on Edge Phenomena (Morphology ON vs OFF)

| Phenomenon Group | `cal` Count | `cal` Top-1 Wins / Regs | `cal` Wrong OFF → ON | `dev` Count | `dev` Top-1 Wins / Regs | `dev` Wrong OFF → ON |
|---|---:|---|---:|---:|---|---:|
| **`yo` («е/ё»)** | 17 | **+1 / 0** | 5 → **4** | 41 | **0 / 0** | 14 → 14 |
| **Proper names / surnames** | 7 | **0 / 0** | 4 → 4 | 17 | **0 / 0** | 4 → 4 |
| **Unknown / rare / slang / abbr** | 15 | **0 / 0** | 0 → 0 | 29 | **0 / 0** | 5 → 5 |
| **RU/EN mixed** | 75 | **0 / 0** | 13 → 14 | 150 | **0 / 0** | 20 → **19** |
| **EN only** | 75 | **0 / 0** | 13 → 13 | 150 | **0 / 0** | 42 → 42 |

**Zero Top-1 regressions across ALL 1,350 positions (`cal` + `dev`)**: **9 Top-1 exact wins, 0 regressions!**

### 3.3 Real Morphological Agreement Wins (Zero Hardcoding)

| Split | Position ID | Left Context | Expected | Morph OFF | Morph ON | Grammatical Signal |
|---|---|---|---|---|---|---|
| `cal` | `seq-ru-msg-calibration-06-s0` | `Тимур, мы уже оплат` | `или` | `ить` | **`или`** | Subject-verb plural (`мы уже оплатили`) |
| `cal` | `ru-msg-calibration-s03` | `Мы прилетели без чемо` | `дана` | `дан` | **`дана`** | Preposition + genitive (`без чемодана`) |
| `cal` | `ru-asst-calibration-s02` | `Сравни сложность этих алго` | `ритмов` | `ритм` | **`ритмов`** | Adj/pron + genitive plural (`этих алгоритмов`) |
| `cal` | `ru-asst-calibration-s05` | `Проверь все расч` | `ёты` | `еты` | **`ёты`** | Proper `ё` deduplication + plural (`все расчёты`) |
| `dev` | `seq-ru-msg-dev-05-s3` | `подожди меня около терми` | `нала` | `нал` | **`нала`** | Preposition + genitive (`около терминала`) |
| `dev` | `seq-ru-msg-dev-06-s0` | `Ребята, кто ещё собир` | `ается` | `-` | **`ается`** | Subject-verb singular (`кто ещё собирается`) |
| `dev` | `ru-msg-dev-s15` | `Они уже возвра` | `щаются` | `-` | **`щаются`** | Subject-verb plural (`они уже возвращаются`) |
| `dev` | `seq-ru-asst-dev-19-s0` | `упражнения для укреп` | `ления` | `-` | **`ления`** | Preposition + genitive (`для укрепления`) |
| `dev` | `seq-ru-evd-dev-19-s0` | `забрать книги из библио` | `теки` | `теке` | **`теки`** | Preposition + genitive (`из библиотеки`) |

---

## 4. Task 4.3: Sequential Feature Ablation & Calibration Lock

Each feature was dropped one by one on `calibration.json` (and cross-checked on `dev.json`):

### 4.1 Feature Ablation Table (`calibration.json` & `dev.json`, `ideal`)

| Variant | `cal` RU Wrong | `cal` Prec % | `cal` Net/1k ALL (RU / EN / RE) | `cal` n/100 | `dev` RU Wrong | `dev` Prec % | `dev` Net/1k ALL (RU / EN / RE) | `dev` n/100 | Keep? |
|---|---:|---:|---|---:|---:|---:|---|---:|---|
| `baseline` (0.6.2) | 87 | 20.3 | 105.0 (104.9 / 149.2 / 53.4) | 66.6 | 189 | 21.0 | 100.6 (92.5 / 150.7 / 82.3) | 61.9 | Control |
| Stage 2 `weighted-silent` | 40 | 26.7 | 65.9 (66.0 / 99.5 / 25.7) | 87.7 | 68 | 26.6 | 53.4 (48.4 / 72.8 / 55.9) | 71.5 | Control |
| **`unified` FULL (LOCKED)** | **66** | **23.8** | **113.4 (116.7 / 147.5 / 56.5)** | **78.8** | **153** | **23.3** | **102.2 (97.6 / 136.9 / 84.3)** | **69.2** | **LOCKED** |
| Drop `--no-frequency` | 0 | 100.0 | 8.5 (12.2 / 0.0 / 0.0) | 250.0 | 2 | 60.0 | 8.1 (11.0 / 1.3 / 1.0) | 231.4 | **KEEP** (−104.9 / −94.1) |
| Drop `--no-morphology` | 71 | 20.5 | 101.6 (101.5 / 147.5 / 48.3) | 70.7 | 156 | 21.6 | 90.4 (81.9 / 136.9 / 78.7) | 61.6 | **KEEP** (−11.8 / −11.8; RU −15.2 / −15.7) |
| Drop `--no-exact-dominance` | 59 | 26.6 | 103.7 (106.4 / 136.1 / 52.4) | 85.1 | 133 | 24.5 | 93.1 (90.2 / 117.6 / 78.7) | 74.3 | **KEEP** (−9.7 / −9.1) |
| Drop `--no-context-support` | 62 | 25.4 | 110.8 (114.3 / 142.2 / 56.5) | 79.0 | 141 | 25.5 | 98.8 (94.6 / 131.4 / 81.3) | 69.1 | **KEEP** (−2.6 / −3.4) |
| Drop `--no-corroboration` | 66 | 23.8 | 112.8 (115.9 / 147.5 / 56.5) | 78.1 | 154 | 22.9 | 100.8 (95.5 / 136.9 / 84.3) | 68.4 | **KEEP** (−0.6 / −1.4) |
| Drop `--no-utility` | 185 | 13.0 | 128.1 (132.1 / 164.9 / 64.7) | 51.9 | 379 | 12.8 | 123.3 (119.1 / 162.8 / 97.5) | 49.7 | **KEEP** (prevents +180% / +148% RU wrong-show explosion & −26.9 / −19.5 n/100 crash) |
| Drop `--no-history` | 66 | 23.8 | 113.4 (116.7 / 147.5 / 56.5) | 78.8 | 153 | 23.3 | 102.2 (97.6 / 136.9 / 84.3) | 69.2 | **KEEP (opt-in personal)** (`cal` has 0 `prior_turns`; causal personal learning verified in `HarnessTests` & `pipeline-history`) |

### 4.2 Multi-Speed Sequential Passage Replay (`60 / 120 / 200 / 400 ms + ideal`)

| Split | Speed | `baseline` ALL (RU / EN / RE) | `unified` LOCKED ALL (RU / EN / RE) | `unified` Late % | `unified` p95 ms |
|---|---|---|---:|---:|---:|
| **`cal`** | `ideal` | 105.0 (104.9 / 149.2 / 53.4) | **113.4** (**116.7** / 147.5 / **56.5**) | 0.0% | 0.549 |
| | `60 ms` | 60.2 (64.0 / 75.0 / 23.6) | **62.4** (**69.9** / 67.2 / 18.5) | 65.1% | 0.560 |
| | `120 ms` | 80.2 (80.4 / 114.3 / 39.0) | **82.2** (**86.1** / 104.7 / 35.9) | 48.8% | 0.598 |
| | `200 ms` | 105.0 (104.9 / 149.2 / 53.4) | **113.4** (**116.7** / 147.5 / **56.5**) | 0.0% | 0.554 |
| | `400 ms` | 105.0 (104.9 / 149.2 / 53.4) | **113.4** (**116.7** / 147.5 / **56.5**) | 0.0% | 0.562 |
| **`dev`** | `ideal` | 100.6 (92.5 / 150.7 / 82.3) | **102.2** (**97.6** / 136.9 / **84.3**) | 0.0% | 0.554 |
| | `60 ms` | 53.6 (50.0 / 77.9 / 43.2) | **57.4** (**56.0** / 72.4 / **46.7**) | 65.3% | 0.587 |
| | `120 ms` | 72.9 (68.2 / 104.2 / 59.9) | 71.9 (67.6 / 97.1 / **64.0**) | 48.9% | 0.560 |
| | `200 ms` | 100.6 (92.5 / 150.7 / 82.3) | **102.2** (**97.6** / 136.9 / **84.3**) | 0.0% | 0.558 |
| | `400 ms` | 100.6 (92.5 / 150.7 / 82.3) | **102.2** (**97.6** / 136.9 / **84.3**) | 0.0% | 0.556 |

### 4.3 Locked Configuration (`stage4-ranker-v1-locked`)

Locked in `Sources/Keyboop/PredictionRanker.swift` (`PoolConfiguration.calibrated`, `ScoringConfiguration.calibrated`, `UtilityPolicy.calibrated`) and wired as the default for `PredictionDecision.Policy.unified(...)` before opening `holdout_sealed.json`:

| Parameter Group | Key | Locked Value |
|---|---|---|
| **Version & Resources** | `PredictionRanker.version` | `"stage4-ranker-v1-locked"` |
| | Weighted next-word resource | `next_words_weighted.json` (SHA-256 `0b1f5dc0...`) |
| | Morphology resource | `morphology_ru_v1.json` (OpenCorpora rev `417150`, 41,382 wordforms / 7,443 lemmas / 51,352 parses) |
| **Pool (`PoolConfiguration.calibrated`)** | `maxCandidates` | `8` (`reserveModelSlot = true`, `reserveHistorySlot = true`) |
| | `minPrefixLength` / `minCompletionSuffixLength` / `minNextWordLength` | `3` / `2` / `2` (`minProtectedSuffixLength = 2`) |
| | `preserveExactWordDominanceRule` | `true` (0.6.2 `>4×` rule + OpenCorpora agreeing finished-word guard) |
| **Scoring (`ScoringConfiguration.calibrated`)** | `wContextSupport` / `enableContextSupport` | `0.45` / `true` |
| | `wFrequency` / `enableFrequency` | `0.65` / `true` (`0.55/0.45` primary/aux; `1.00` no-aux; `0.55` unique unweighted) |
| | `wMorphology` / `enableMorphology` | `1.00` / `true` (capped at `±0.35`, never overturns protected terms) |
| | `wMultiSourceCorroboration` / `enableMultiSourceCorroboration` | `0.20` / `true` |
| | `wHistory` / `enableHistory` | `0.40` / `true` |
| | `wCalibratedModel` / `enableCalibratedModel` | `0.55` / `true` |
| **Utility (`UtilityPolicy.calibrated`)** | `enableUtilityGating` / `abstainThreshold` | `true` / `0.0` |
| | `acceptActionCost` / `wrongShowPenalty` / `includeTrailingSpaceInSavings` | `1.0` / `1.00` / `true` |
| | `qualityNormalization` / `marginNormalization` | `0.75` / `0.30` |
| | `minLeaderQualityScore` / `minNextWordPredictiveEvidence` | `0.25` / `0.40` |
| | `minLeaderMargin` / `minCompletionLeaderMargin` | `0.10` / `0.014` |
| | `minVisibleCharacters` / `minTimelinessProbability` | `2` / `0.15` |
| | `strongDictionaryQualityThreshold` / `strongDictionaryMarginThreshold` | `0.50` / `0.15` |
| **Rollback Default** | `PredictionDecision.Policy.localCurrent()` default | `.legacy` (0.6.2) until Task 4.4 sealed holdout + Mac pilot verdict |
