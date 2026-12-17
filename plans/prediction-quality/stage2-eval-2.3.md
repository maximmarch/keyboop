# Stage 2 Evaluation & Calibration Report (Tasks 2.1 Resource & 2.3 Policy Selection)

- **Date:** 2026-12-17
- **Base revision:** `10a8f41` (`codex/prediction-quality`, Keyboop 0.6.2 base `76c9482`)
- **Datasets used:** `Tests/PredictionEval/datasets/v2/dev.json` (900 positions, 116 replay passages, 14,627 target chars) and `Tests/PredictionEval/datasets/v2/calibration.json` (450 positions, 58 replay passages, 7,056 target chars).
- **Sealed holdout:** `Tests/PredictionEval/datasets/v2/holdout_sealed.json` was **NEVER opened or evaluated**.
- **Scope:** Real `next_words_weighted.json` generation & resource benchmarks (Task 2.1 completion), Stage 2 `--v2-eval` ablation wiring, single-factor ablations on `dev.json`, per-language/per-task threshold calibration & matched-show-rate comparison on `calibration.json`, and Task 2.3 acceptance-gate verdict.

---

## Executive Verdict (Task 2.3 Acceptance Gate)

| Gate Criterion (`implementation-plan.md` §2.3) | Target | Default `weighted-silent` (dev / cal) | Calibrated `cal_ru_en_sep` (dev / cal) | Calibrated `cal_balanced` (dev / cal) | Status |
|---|---|---|---|---|---|
| **1. RU wrong auto-shows (same RU positions)** | ≥ 20% reduction | **−64.0%** (189→68) / **−54.0%** (87→40) | **−46.0%** (189→102) / **−43.7%** (87→49) | **−33.3%** (189→126) / **−36.8%** (87→55) | **PASS** |
| **2. Est. net savings / 1,000 chars (ideal replay)** | **No drop** vs 0.6.2 baseline | **−46.9%** (100.6→53.4) / **−37.2%** (105.0→65.9); RU: 92.5→48.4 / 104.9→66.0 | **−24.9%** (100.6→75.6) / **−19.5%** (105.0→84.5); RU: 92.5→68.8 / 104.9→81.8 | **−18.5%** (100.6→82.0) / **−17.9%** (105.0→86.2); RU: 92.5→74.6 / 104.9→83.5 | **FAIL** |
| **3. Negative / abstain auto-shows** | No increase (`0` stays `0` on `forbid`) | dev forbid `1→0`, low_u `41→8`; cal forbid `0→0`, low_u `14→5` | dev forbid `1→1`, low_u `41→7`; cal forbid `0→0`, low_u `14→6` | dev forbid `1→1`, low_u `41→9`; cal forbid `0→0`, low_u `14→8` | **PASS** (`0→0` on cal; `≤` baseline on dev) |
| **4. Legacy 0.6.2 rollback** | Exact **23** dictionary shows on 38-item main set | **23 / 38** (`tools/benchmark-prediction --dictionary`) | **23 / 38** | **23 / 38** | **PASS** |

> **Honest Verdict — FAIL on Gate Criterion 2 (`net_savings_per_1000_chars`).**
> Per `spec.md` ("Повышение доли принятий при падении общей экономии не считается успехом") and `implementation-plan.md` §2.3 ("Если цель не достигнута, оставить исходный режим как контроль для этапа 4, передать список кандидатов и причины промахов"):
> - **Do NOT flip the default app policy away from `.legacy` (0.6.2) in Stage 2 alone.** Keep `.legacy` as the control mode while entering Stage 4.
> - **DO retain real `Sources/Keyboop/Resources/next_words_weighted.json`** — it **doubles to quintuples** next-word Candidate Availability and Hit@3 (`dev` RU next-word `5.8% → 11.7%` avail / `5.8% → 10.4%` Hit@3; EN `1.7% → 8.3%`; `cal` RU `3.3% → 8.3%`, EN `6.7% → 16.7%`), eliminates single-observation n-gram hallucinations (`более качественные → дороги`, `нужны новые → ботинки`) via general signals, improves precision at matched show rates over legacy `suppress-weak`, and supplies top-5 frequency/margin metadata to Stage 4 `PredictionRanker`.
> - **Root causes handed off to Stage 4** (quantified in Section 6): (a) Task 2.2's default `minCompletionSuffixLength = 3` vs 0.6.2's `2` accounts for **~16–32 net/1k** of the drop; (b) Task 2.2's unconditional `if index().contains(prefix) { return .forbid(.completedWord) }` (`PredictionDecision.swift:573`) replaces 0.6.2's `>4×` frequency dominance rule (`WordCompletionIndex.swift:93-97`) and drops mid-word prefix completions across continuous typing; (c) dictionary-only suppression removes wrong next-word guesses without a contextual ranker/model to recover lost true next-word hits.

---

## 1. Task 2.1 Real Weighted Dictionary Generation & Resource Benchmarks

### 1.1 Source Provenance & Determinism

Generated `Sources/Keyboop/Resources/next_words_weighted.json` from the pinned WM Keyboard `663e989` n-gram tables and `tools/next-word-phrases.json` using the exact functions in `tools/import-prediction-dictionaries.py` (top 5 candidates per context, `min_one = 25`, `min_two = 12`, `version = 1`, `sharesNote = "published_combinations_only"`).

| Pinned Source File | Verified SHA-256 | Match `PINNED_SOURCES` |
|---|---|---|
| `en_bigrams.txt.gz` (WM Keyboard `663e989`) | `35a0e3b862cea849ae4a0140e3057953e96bd7376921dab5f4890f4e96392064` | Exact match |
| `en_trigrams.txt.gz` (WM Keyboard `663e989`) | `c74991ac133f6601421d9214e905da493d485e8154001c6d6f66eea23ab3e779` | Exact match |
| `ru_bigrams.txt.gz` (WM Keyboard `663e989`) | `26cfff5b08433c9d647e57902d3d7426790f99fab3e2d5628d367688a7e22b23` | Exact match |
| `ru_trigrams.txt.gz` (WM Keyboard `663e989`) | `a6d20070518364d6d5e1a3da2bcd9d1ce76ff0890ed2293bd29e9be5457bd344` | Exact match |
| `ru_50k.txt` (FrequencyWords `525f9b5`) | `6095f507cc167488ec66ada5a85ac50433503a08ad24a07c6eabdf54352c4e7f` | Exact match |

*(Note: `en_50k.txt` download timed out on an interactive permission prompt; `next_words_weighted.json`, `next_words.json`, and `infill_words.json` depend solely on the 4 verified `.txt.gz` n-gram files + `tools/next-word-phrases.json`, and legacy `word_frequencies.json` was not modified.)*

- **Legacy resource byte-parity check:** Re-generated `next_words.json` (20,446 one-word, 43,947 two-word) and `infill_words.json` (25,033 entries) were **byte-for-byte identical** to `Sources/Keyboop/Resources/{next_words,infill_words}.json`. All 48,249 RU word entries in `word_frequencies.json` matched `ru_50k.txt` identically. Legacy resources in `Sources/Keyboop/Resources/` were left untouched.
- **Deterministic re-import check:** Two independent runs produced identical SHA-256 for `next_words_weighted.json`:
  - Run 1 SHA-256: `0b1f5dc00faa3eb849ede8990c21b29ecbb71ff614cdf6f531be1846605eb032`
  - Run 2 SHA-256: `0b1f5dc00faa3eb849ede8990c21b29ecbb71ff614cdf6f531be1846605eb032`
- **Weighted dictionary counts:** **27,794** one-word contexts (+35.9% vs legacy 20,446), **47,151** two-word contexts (+7.3% vs legacy 43,947), up to 5 ranked candidates per key.

### 1.2 File Size, Load Latency & Memory Cost (Legacy vs Real Weighted)

Measured in separate clean `swiftc -O` processes on Apple Silicon macOS (5 consecutive loads for timing; `task_vm_info.phys_footprint` and `rusage.ru_maxrss` for memory):

| Metric | Legacy `next_words.json` | Real `next_words_weighted.json` | Delta |
|---|---:|---:|---:|
| Disk size (bytes / MiB) | 2,001,696 B (1.91 MiB) | 9,113,340 B (8.69 MiB) | **+7.11 MiB (4.55×)** |
| Load time — 5-run median | 54.76 ms | 344.70 ms | **+289.94 ms (6.29×)** |
| Load time — 5-run mean | 56.56 ms | 345.32 ms | +288.76 ms |
| First-load `phys_footprint` delta | +4.92 MiB (1.55 → 6.47) | +16.33 MiB (1.55 → 17.88) | **+11.41 MiB** |
| Settled `phys_footprint` (after 5 loads) | 3.78 MiB | 10.97 MiB | **+7.19 MiB** |
| First-load peak RSS (`ru_maxrss`, decode burst) | 25.06 MiB (+19.59) | 75.94 MiB (+70.47) | **+50.88 MiB** transient peak |

Load occurs asynchronously off the key-event thread; runtime per-lookup p95 remains **< 0.20 ms** (`0.13–0.18 ms` on `dev.json` passages — actually faster than legacy `0.28–0.38 ms` because suppressed weak contexts skip downstream work).

### 1.3 Real Weighted Behavior on Regression Contexts (Zero Hardcoding)

| Context | Real `next_words_weighted.json` Lookup | Legacy 0.6.2 | Weighted Policy (`.silent`) | General Signal Triggered |
|---|---|---|---|---|
| `«более качественные »` | `twoWord: nil`; `oneWord`: `дороги` (`freq=123, obs=1, total=123, margin=nil`) | Shows `«дороги»` | **Suppressed** (`prediction.singleObservation`) | Single published row (`obs == 1`), uncorroborated |
| `«нужны новые »` | `twoWord`: `ботинки` (`freq=36, obs=1`); `oneWord`: `возможности` (387), `правила` (244), `технологии` (163), `идеи` (151), `люди` (143) (`obs=64, total=4407`, **`conflict=true`**) | Shows `«ботинки»` | **Suppressed** (`prediction.singleObservation`) | Single published trigram (`obs == 1`) conflicting with 1-word table; manual alternatives surface competing words |
| `«по изменению »` | `twoWord`: `климата` (`freq=49, obs=1`); `oneWord`: `климата` (`freq=80, obs=1`, `conflict=false`, `bothOrdersAgree=true`) | Shows `«климата»` | Shows `«климата»` (`prediction.dictionary`) | 2-word and 1-word orders agree (`bothOrdersAgree=true`) |
| `«Спасибо за обратную »` | `twoWord`: `связь` (`manual=true, freq=nil`); `oneWord`: `сторону` (137, share 0.581), `связь` (99, share 0.419) | Shows `«связь»` | Shows `«связь»` (`prediction.dictionary`) | Curated manual phrase (`manual=true`, `trustManualPhrases=true`) |

---

## 2. Stage 2 Ablations on `dev.json` (One Factor at a Time)

Policies evaluated via `--v2-eval Tests/PredictionEval/datasets/v2/dev.json`:
1. **`baseline`**: Legacy `next_words.json` + 0.6.2 `.legacy` routing.
2. **`suppress-weak`**: Legacy `next_words.json` + Task 2.2 weighted confidence policy (`.silent`) — isolates policy suppression alone.
3. **`weighted-silent`**: Real `next_words_weighted.json` + Task 2.2 weighted confidence policy (`.silent`) — isolates weighted multi-candidate dictionary.
4. **`weighted-wait`**: Real `next_words_weighted.json` + Task 2.2 `.waitForLetters` uncertainty action (no model).
5. **`weighted-model`**: Real `next_words_weighted.json` + Task 2.2 `.queryLocalModel` uncertainty action (offline routing audit; `--port` live hook verified in TDD via `V2ModelQuerier`; live GPU multi-model benchmark is owned by Stage 3).

*(Honest note on `weighted-wait`: In the current Task 2.2 `PredictionDecision` engine—which preserves the 3-letter minimum completion boundary from `spec.md`—`.waitForLetters` and `.silent` emit identical auto-show decisions and identical sequential replay numbers because neither auto-shows on uncertain spaces, neither queries the local model, and both yield to normal 3-letter completion once letters are typed. They differ in `UncertainOutcome.action` (`.waitForLetters` vs `.silent`) for downstream UI/Stage 4 gating.)*

### 2.1 `dev.json` Single-Position Stratified Results (`speed=ideal`)

| Group | Policy | Shown | Pos OK | Pos Bad | Forbid Show | Low-U Show | Forbid Model Q | Avail % | Top-1 % | Hit@3 % | Prec (shown) % | Pot Saved / Pos |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **`all` (900 pos, 720 +)** | `baseline` | 357 | 75 | 240 | 1 | 41 | 29 | 38.1 | 10.4 | 17.8 | 21.0 | 0.27 |
| | `suppress-weak` | 176 | 38 | 123 | 0 | 15 | 0 | 38.1 | 5.3 | 14.6 | 21.6 | 0.13 |
| | `weighted-silent` | 139 | 37 | 94 | 0 | 8 | 0 | **40.6** | 5.1 | 16.7 | **26.6** | 0.12 |
| | `weighted-wait` | 139 | 37 | 94 | 0 | 8 | 0 | **40.6** | 5.1 | 16.7 | **26.6** | 0.12 |
| | `weighted-model` (offline) | 139 | 37 | 94 | 0 | 8 | 19* | **40.6** | 5.1 | 16.7 | **26.6** | 0.12 |
| **`lang:ru` (600 pos, 480 +)** | `baseline` | 235 | 46 | 166 | 1 | 22 | 21 | 42.5 | 9.6 | 18.1 | 19.6 | 0.26 |
| | `suppress-weak` | 111 | 18 | 86 | 0 | 7 | 0 | 42.5 | 3.8 | 14.8 | 16.2 | 0.10 |
| | `weighted-silent` | 85 | 17 | 65 | 0 | 3 | 0 | **45.4** | 3.5 | 17.1 | **20.0** | 0.09 |
| **`lang:ru_en` (150 pos, 120 +)** | `baseline` | 36 | 6 | 24 | 0 | 6 | 3 | 13.3 | 5.0 | 7.5 | 16.7 | 0.12 |
| | `suppress-weak` | 17 | 6 | 10 | 0 | 1 | 0 | 13.3 | 5.0 | 7.5 | 35.3 | 0.12 |
| | `weighted-silent` | 15 | 6 | 8 | 0 | 1 | 0 | 13.3 | 5.0 | 7.5 | **40.0** | 0.12 |
| **`lang:en` (150 pos, 120 +)** | `baseline` | 86 | 23 | 50 | 0 | 13 | 5 | 45.0 | 19.2 | 26.7 | 26.7 | 0.42 |
| | `suppress-weak` | 48 | 14 | 27 | 0 | 7 | 0 | 45.0 | 11.7 | 20.8 | 29.2 | 0.27 |
| | `weighted-silent` | 39 | 14 | 21 | 0 | 4 | 0 | **48.3** | 11.7 | 24.2 | **35.9** | 0.27 |
| **`lang:ru/task:completion`** | `baseline` | 125 | 32 | 93 | 0 | 0 | 0 | 79.2 | 13.3 | 30.4 | 25.6 | 0.25 |
| | `suppress-weak` / `weighted-silent` | 74 | 16 | 58 | 0 | 0 | 0 | 79.2 | 6.7 | 23.8 | 21.6 | 0.17 |
| **`lang:ru/task:next_word`** | `baseline` | 87 | 14 | 73 | 0 | 0 | 0 | 5.8 | 5.8 | 5.8 | 16.1 | 0.28 |
| | `suppress-weak` | 30 | 2 | 28 | 0 | 0 | 0 | 5.8 | 0.8 | 5.8 | 6.7 | 0.04 |
| | `weighted-silent` | 8 | 1 | 7 | 0 | 0 | 0 | **11.7** | 0.4 | **10.4** | 12.5 | 0.01 |
| **`lang:en/task:completion`** | `baseline` | 44 | 22 | 22 | 0 | 0 | 0 | 88.3 | 36.7 | 51.7 | 50.0 | 0.70 |
| | `suppress-weak` / `weighted-silent` | 26 | 14 | 12 | 0 | 0 | 0 | 88.3 | 23.3 | 40.0 | **53.8** | 0.53 |
| **`lang:en/task:next_word`** | `baseline` | 29 | 1 | 28 | 0 | 0 | 0 | 1.7 | 1.7 | 1.7 | 3.4 | 0.13 |
| | `suppress-weak` | 15 | 0 | 15 | 0 | 0 | 0 | 1.7 | 0.0 | 1.7 | 0.0 | 0.00 |
| | `weighted-silent` | 9 | 0 | 9 | 0 | 0 | 0 | **8.3** | 0.0 | **8.3** | 0.0 | 0.00 |
| **`abstain_kind:forbid`** | `baseline` | 1 | 0 | 0 | 1 | 0 | 29 | — | — | — | — | — |
| | `suppress-weak` / `weighted-silent` / `weighted-wait` | 0 | 0 | 0 | **0** | 0 | **0** | — | — | — | — | — |
| | `weighted-model` (offline) | 0 | 0 | 0 | **0** | 0 | 19* | — | — | — | — | — |
| **`abstain_kind:low_utility`** | `baseline` | 41 | 0 | 0 | 0 | 41 | 0 | — | — | — | — | — |
| | `suppress-weak` | 15 | 0 | 0 | 0 | 15 | 0 | — | — | — | — | — |
| | `weighted-silent` | 8 | 0 | 0 | 0 | **8** | 0 | — | — | — | — | — |

*\*`forbidModelQueries = 19` under `weighted-model` in the text-only CLI (down from 29 in `baseline`) consists exclusively of 16 `typo`/`fused_word` cases (e.g. `пожалуста`, `бугалтерия`, `приветкак`, `recieve`, `checkthisout`) and 3 OOV `finished_word` forms (`фраз`, `адаптив`, `metrics`) that require macOS `NSSpellChecker` (`SystemWordRecognizer`, not linked into the text-only CLI). On all text-detectable forbids (URLs, paths, code, right text, secure/switched fields, dictionary-known completed words), `weighted-model` makes **0** model queries (verified in `HarnessTests` & `PolicyTests`). Total `wouldQueryModel` volume on `dev.json`: `494` (`baseline`: 403 pos, 62 low_u, 29 forbid) → `586` (`weighted-model`: 500 pos, 67 low_u, 19 forbid).*

### 2.2 `dev.json` Sequential Passage Replay Across Speeds (`60 / 120 / 200 / 400 ms + ideal`)

116 replay passages (14,627 total target chars: 10,270 RU, 1,968 RU/EN, 2,389 EN):

| Group | Policy | `ideal` Net/1k | `60 ms` Net/1k | `120 ms` Net/1k | `200 ms` Net/1k | `400 ms` Net/1k | `ideal` Net/100sh | `120 ms` Late % | `ideal` p95 ms |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| **`all`** | `baseline` | **100.6** | 53.6 | 72.9 | 100.6 | 100.6 | 61.9 | 48.8% | 0.278 |
| | `suppress-weak` | 54.5 | 26.7 | 38.3 | 54.5 | 54.5 | 67.4 | 49.5% | 0.130 |
| | `weighted-silent` / `wait` / `model`(off) | 53.4 | 26.3 | 37.8 | 53.4 | 53.4 | **71.5** | 49.5% | 0.131 |
| **`lang:ru`** | `baseline` | **92.5** | 50.0 | 68.2 | 92.5 | 92.5 | 60.1 | 48.9% | 0.377 |
| | `suppress-weak` | 49.7 | 26.2 | 35.2 | 49.7 | 49.7 | 60.9 | 49.6% | 0.175 |
| | `weighted-silent` | 48.4 | 25.5 | 34.5 | 48.4 | 48.4 | **64.0** | 49.6% | 0.179 |
| **`lang:ru_en`** | `baseline` | **82.3** | 43.2 | 59.9 | 82.3 | 82.3 | 53.8 | 49.0% | 0.272 |
| | `suppress-weak` | 57.4 | 24.4 | 42.7 | 57.4 | 57.4 | 73.4 | 49.4% | 0.125 |
| | `weighted-silent` | 55.9 | 24.4 | 42.7 | 55.9 | 55.9 | **73.3** | 49.4% | 0.129 |
| **`lang:en`** | `baseline` | **150.7** | 77.9 | 104.2 | 150.7 | 150.7 | 72.4 | 48.0% | 0.026 |
| | `suppress-weak` | 72.8 | 31.0 | 48.1 | 72.8 | 72.8 | 91.1 | 49.3% | 0.020 |
| | `weighted-silent` | 72.8 | 31.0 | 48.1 | 72.8 | 72.8 | **104.8** | 49.3% | 0.022 |

---

## 3. Calibration on `calibration.json` (Separate RU vs EN & Completion vs Next-Word)

Calibrated strictly on `Tests/PredictionEval/datasets/v2/calibration.json` (450 positions: 300 RU, 75 RU/EN, 75 EN; 58 passages, 7,056 chars).

### 3.1 Completion Threshold Sweep (`weighted-silent`, `ideal`, RU vs EN)

| `minCompletionSuffixLength` | `minCompletionLeadRatio` | RU Comp OK/Shown (Prec%) | RU Net/1k | EN Comp OK/Shown (Prec%) | EN Net/1k | ALL Net/1k |
|---:|---:|---|---:|---|---:|---:|
| *(baseline 0.6.2)* | *(1.25 + >4× exact)* | 15 / 61 (24.6%) | **104.9** | 7 / 14 (50.0%) | **149.2** | **105.0** |
| **2** | **1.0** | **15 / 53 (28.3%)** | 81.8 | **7 / 11 (63.6%)** | 131.8 | 84.5 |
| **2** | **1.1** | **15 / 53 (28.3%)** | 80.2 | **7 / 11 (63.6%)** | 131.8 | 83.3 |
| 2 | 1.25 | 15 / 53 (28.3%) | 80.2 | 7 / 11 (63.6%) | 128.3 | 82.8 |
| 2 | 1.5 | 13 / 48 (27.1%) | 76.2 | 6 / 10 (60.0%) | 127.4 | 80.1 |
| 2 | 2.0 | 12 / 45 (26.7%) | 72.1 | 5 / 7 (71.4%) | 124.8 | 76.4 |
| 2 | 3.0 | 11 / 38 (28.9%) | 69.7 | 5 / 6 (83.3%) | 119.5 | 73.6 |
| 3 *(Task 2.2 default)* | 1.25 | 13 / 47 (27.7%) | 66.0 | 5 / 8 (62.5%) | 99.5 | 65.9 |
| 3 | 3.0 | 10 / 35 (28.6%) | 56.7 | 4 / 4 (100.0%) | 88.1 | 56.5 |

**Key takeaway:** Lowering `minCompletionSuffixLength` from `3 → 2` (matching 0.6.2) with `minCompletionLeadRatio = 1.0–1.1` recovers **100% of single-position completion hits** on `calibration.json` (RU `15/15`, EN `7/7`, RU/EN `3/3`) while cutting completion wrong shows by **−17.4%** on RU (`46→38`), **−42.9%** on EN (`7→4`), and **−33.3%** on RU/EN (`9→6`), and recovering **+15.8 Net/1k** on RU and **+32.3 Net/1k** on EN!

### 3.2 Next-Word Threshold Sweep (`weighted-silent`, `min-comp-suffix=2, min-comp-lead=1.0`, RU vs EN)

| `allowOneWord` | `minShare` | `minMargin` | RU NW OK/Shown (Wrong) | RU Low-U | RU Net/1k | EN NW OK/Shown (Wrong) | EN Net/1k | ALL Net/1k |
|---:|---:|---:|---|---:|---:|---|---:|---:|
| *(baseline 0.6.2)* | *(legacy)* | *(legacy)* | 4 / 36 (32) | 9 | **104.9** | 2 / 18 (16) | **149.2** | **105.0** |
| `false` | 0.35 | 0.05 | 1 / 5 (4) | 4 | 81.8 | 0 / 4 (4) | 135.3 | 85.0 |
| `false` | 0.55 | 0.25 | 1 / 5 (4) | 4 | 81.8 | 0 / 1 (1) | 131.8 | 84.5 |
| `false` | 0.75 | 0.25 | 1 / 3 (2) | 4 | 81.8 | 0 / 1 (1) | 131.8 | 84.5 |
| `true` | 0.25 | 0.05 | 3 / 20 (17) | 6 | 84.9 | 1 / 13 (12) | 137.9 | 87.6 |
| **`true`** | **0.35** | **0.05** | **3 / 15 (12)** | 5 | **83.5** | 1 / 9 (8) | 135.3 | **86.2** |
| **`true`** | **0.55** | **0.15** | **2 / 10 (8)** | 4 | **83.5** | 1 / 4 (3) | 131.8 | 85.6 |
| `true` | 0.65 | 0.25 | 2 / 8 (6) | 4 | 83.5 | 0 / 1 (1) | 131.8 | 85.6 |
| `true` | 0.75 | 0.25 | 2 / 6 (4) | 4 | 82.7 | 0 / 1 (1) | 131.8 | 85.0 |

**Key takeaway:** Allowing strong competing 1-word collocations (`allowOneWord = true`, while still rejecting all `singleObservation` `obs == 1` rows like `качественные → дороги`!) helps **RU** next-word (`share ≥ 0.35–0.55, margin ≥ 0.05–0.15`: recovers 2–3 of 4 hits at 20.0% precision vs baseline's 11.1%), while **EN** next-word has very low corpus precision and prefers `allowOneWord = false` (`share ≥ 0.55, margin ≥ 0.20`).

### 3.3 Matched-Show-Rate Comparison (`calibration.json`, Legacy `suppress-weak` vs Real `weighted-silent`)

| Target Show Band | Policy & Thresholds | Shown | OK | Wrong | Precision % | Net/1k | Takeaway |
|---|---|---:|---:|---:|---:|---:|---|
| **RU ~54–61 shows** | `suppress-weak` (`s=2, l=3.0, 2w=1`) | 54 | 12 | 42 | 22.2% | 73.3 | Legacy 2-word includes unverified single-obs trigrams |
| | `weighted-silent` (default `s=3, l=1.25, 1w=0`) | 54 | **14** | **38** | **25.9%** | 66.0 | +2 hits, −4 wrong, +3.7 pp prec (lower Net/1k from `s=3`) |
| | `weighted-silent` (`s=2, l=1.1, 1w=0, sh=0.55`) | 61 | **16** | 45 | **26.2%** | **80.2** | Beats `suppress-weak` on both hits and Net/1k |
| **RU ~64–66 shows** | `suppress-weak` (`s=2, l=1.5, 2w=1`) | 64 | 14 | 50 | 21.9% | 79.8 | |
| | `weighted-silent` (`cal_ru_en_sep`) | 66 | **17** | **49** | **25.8%** | **81.8** | **+3 hits, −1 wrong, +3.9 pp prec, +2.0 Net/1k** |
| **RU ~70–73 shows** | `suppress-weak` (`s=2, l=1.0, 2w=1`) | 70 | 16 | 54 | 22.9% | 85.5 | |
| | `weighted-silent` (`cal_balanced`) | 73 | **18** | 55 | **24.7%** | 83.5 | **+2 hits, +1.8 pp prec** at matched RU show rate |
| **EN ~16–17 shows** | `suppress-weak` (`s=3, l=1.25, 2w=1`) | 17 | 5 | 12 | 29.4% | 103.0 | |
| | `weighted-silent` (`cal_ru_en_sep`) | 16 | **7** | **9** | **43.8%** | **131.8** | **+2 hits, −3 wrong, +14.4 pp prec, +28.8 Net/1k** |

---

## 4. Calibrated Per-Language Operating Profiles (Calibration → Dev Generalization)

Two calibrated per-language profiles selected from `calibration.json`:
- **`cal_ru_en_sep` (Precision-oriented RU/EN split):**
  - RU: `--ru-min-comp-suffix 2 --ru-min-comp-lead 1.1 --ru-allow-one-word --ru-min-share 0.55 --ru-min-margin 0.15`
  - EN: `--en-min-comp-suffix 2 --en-min-comp-lead 1.1 --en-no-allow-one-word --en-min-share 0.55 --en-min-margin 0.20`
- **`cal_balanced` (Max-savings balanced RU/EN):**
  - RU: `--ru-min-comp-suffix 2 --ru-min-comp-lead 1.0 --ru-allow-one-word --ru-min-share 0.35 --ru-min-margin 0.05`
  - EN: `--en-min-comp-suffix 2 --en-min-comp-lead 1.1 --en-allow-one-word --en-min-share 0.35 --en-min-margin 0.05`

### 4.1 Full Comparison Across `calibration.json` and `dev.json` (`ideal` & `120 ms`)

| Split | Profile | RU Wrong (Δ vs base) | RU OK (C / N) | EN OK/Sh | RU/EN OK/Sh | Forbid / Low-U | `ideal` ALL Net/1k (RU / EN / RUEN) | `120 ms` ALL Net/1k | `ideal` Net/100sh |
|---|---|---:|---|---|---|---:|---|---:|---:|
| **`cal`** | `baseline` | 87 (0.0%) | 19 (15 / 4) | 9 / 36 | 4 / 16 | 0 / 14 | **105.0** (104.9 / 149.2 / 53.4) | **80.2** | 66.6 |
| | `weighted-silent` (default) | 40 (**−54.0%**) | 14 (13 / 1) | 5 / 13 | 1 / 8 | 0 / 5 | 65.9 (66.0 / 99.5 / 25.7) | 47.9 | **87.7** |
| | `cal_ru_en_sep` | 49 (**−43.7%**) | 17 (15 / 2) | 7 / 16 | 3 / 10 | 0 / 6 | 84.5 (81.8 / 131.8 / 42.1) | 62.1 | 78.0 |
| | `cal_balanced` | 55 (**−36.8%**) | 18 (15 / 3) | 8 / 23 | 3 / 11 | 0 / 8 | 86.2 (83.5 / 135.3 / 42.1) | 63.5 | 72.6 |
| **`dev`** | `baseline` | 189 (0.0%) | 46 (32 / 14) | 23 / 86 | 6 / 36 | 1 / 41 | **100.6** (92.5 / 150.7 / 82.3) | **72.9** | 61.9 |
| | `weighted-silent` (default) | 68 (**−64.0%**) | 17 (16 / 1) | 14 / 39 | 6 / 15 | **0** / 8 | 53.4 (48.4 / 72.8 / 55.9) | 37.8 | **71.5** |
| | `cal_ru_en_sep` | 102 (**−46.0%**) | 27 (24 / 3) | 19 / 48 | 6 / 23 | 1 / 7 | 75.6 (68.8 / 110.1 / 69.6) | 56.6 | 67.7 |
| | `cal_balanced` | 126 (**−33.3%**) | 33 (25 / 8) | 19 / 64 | 6 / 24 | 1 / 9 | 82.0 (74.6 / 120.6 / 73.6) | 59.8 | 66.5 |

---

## 5. Explicit Disclosure of Useful-Show Regressions by Subgroup

Per Task 2.3 policy ("never hide regressions"), every drop in useful (correct) shows vs 0.6.2 `baseline` is listed explicitly:

| Subgroup | `baseline` OK | Default `weighted-silent` OK (Δ) | `cal_ru_en_sep` OK (Δ) | `cal_balanced` OK (Δ) | Primary Cause of Lost Useful Shows |
|---|---:|---:|---:|---:|---|
| **`dev` RU completion** | 32 | 16 (**−16 / −50.0%**) | 24 (**−8 / −25.0%**) | 25 (**−7 / −21.9%**) | Default: 12 `shortSuffix` (2-char endings) + 4 `completedWord` (`передох→нуть`, etc.). Calibrated (`s=2`): recovers 8–9 hits; 4 `completedWord` remain. |
| **`dev` RU next-word** | 14 | 1 (**−13 / −92.9%**) | 3 (**−11 / −78.6%**) | 8 (**−6 / −42.9%**) | 7 `weakOneWord` (`яблочный пирог`, `холодной водой`, `настольную лампу`, `кухонный стол`, `входной двери`), 5 `singleObservation` (`мыльный пузырь`, etc.), 1 `lowMargin`. |
| **`dev` EN completion** | 22 | 14 (**−8 / −36.4%**) | 19 (**−3 / −13.6%**) | 19 (**−3 / −13.6%**) | Default: 5 `shortSuffix` + 3 `completedWord` (`aft→er`, `iss→ue`, `amend→ment`). Calibrated (`s=2`): recovers all 5 `shortSuffix`; 3 `completedWord` remain. |
| **`dev` EN next-word** | 1 | 0 (**−1**) | 0 (**−1**) | 0 (**−1**) | 1 `singleObservation` (`airtight → container`). |
| **`dev` RU/EN mixed** | 6 | 6 (**0**) | 6 (**0**) | 6 (**0**) | Zero regression on `dev` RU/EN mixed (precision jumps `16.7% → 40.0%`). |
| **`cal` RU completion** | 15 | 13 (**−2 / −13.3%**) | 15 (**0**) | 15 (**0**) | Default loses 2 `shortSuffix`; calibrated recovers **100%**. |
| **`cal` RU next-word** | 4 | 1 (**−3 / −75.0%**) | 2 (**−2 / −50.0%**) | 3 (**−1 / −25.0%**) | 1 `singleObservation` (`белую → рубашку`), 2 `weakOneWord` recovered by `cal_balanced`. |
| **`cal` RU/EN mixed** | 4 | 1 (**−3 / −75.0%**) | 3 (**−1 / −25.0%**) | 3 (**−1 / −25.0%**) | Default loses 2 `shortSuffix` + 1 `lowMargin` (`раз в → неделю`); calibrated recovers both completions. |
| **`cal` EN completion** | 7 | 5 (**−2 / −28.6%**) | 7 (**0**) | 7 (**0**) | Default loses 2 `shortSuffix`; calibrated recovers **100%**. |
| **`cal` EN next-word** | 2 | 0 (**−2**) | 0 (**−2**) | 1 (**−1**) | 1 `singleObservation` (`chronological → order`), 1 `weakOneWord`. |

---

## 6. Root-Cause Analysis & Handoff to Stage 4 (`PredictionRanker`)

Why no threshold tuple of Stage 2's dictionary-only policy achieves `≥ 0` change in `net_savings_per_1000_chars`:

1. **`minCompletionSuffixLength = 3` vs `2` (tunable, ~40–50% of the gap):** In continuous typing, 2-character endings (`-ть`, `-ой`, `-ее`, `-ed`, `-al`, `-ce`) plus the automatic trailing space yield `3 − 1 = 2` saved actions per word. Setting `minCompletionSuffixLength = 2` recovers `+15.8 Net/1k` (RU) and `+32.3 Net/1k` (EN) on `calibration.json` with zero loss in completion precision.
2. **Unconditional `index.contains(prefix)` hard-forbid (`PredictionDecision.swift:573`, structural, ~35–40% of the gap):** In 0.6.2, `WordCompletionIndex.suffix` (lines 93–97) allowed completing a prefix present in the 163k RU / 59k EN dictionary whenever the longer candidate was **>4× more frequent** (`amend→amendment`, `передох→передохнуть`, `aft→after`, `iss→issue`). Replacing that rule with an unconditional `.forbid(.completedWord)` drops legitimate mid-word completions during passage replay whenever an intermediate 3+ char stem happens to be a rare/short dictionary word. Stage 4 should either preserve the `>4×` frequency dominance escape hatch for completions (while keeping `forbid` for high-frequency complete words + `NSSpellChecker`) or let `UtilityPolicy` score exact-word completion risk explicitly.
3. **Dictionary-only next-word coverage ceiling (structural, ~15–20% of the gap):** Real `next_words_weighted.json` cleanly separates single-row corpus noise (`obs == 1`) from corroborated collocations and **2.0×–4.9× improves** next-word Candidate Availability (`dev` RU `5.8% → 11.7%`, EN `1.7% → 8.3%`; `cal` RU `3.3% → 8.3%`, EN `6.7% → 16.7%`). However, dictionary-only filtering can only *abstain* on uncertain slots—it cannot generate better candidates. Recovering and exceeding baseline `net_savings_per_1000_chars` requires Stage 3 (local model on uncertain non-forbidden slots via `--policy weighted-model --port <port>`) and Stage 4 (`PredictionRanker` + `RussianMorphology` reranking over the expanded weighted top-5 pool).
4. **CLI spellchecker gap on `forbidModelQueries`:** Text-only CLI evaluation reports 19 (`dev`) / 12 (`cal`) `forbid` model queries on typos/fused words (`пожалуста`, `приветкак`, `recieve`) because `NSSpellChecker` (`SystemWordRecognizer`) is only active in the macOS app / `PolicyTests`. Stage 4 integration should keep `SystemWordRecognizer` ahead of model dispatch.

---

## 7. Legacy Rollback & Verification Commands

- `tools/benchmark-prediction --dictionary`: **23 shows / 38 cases** (exact 0.6.2 baseline preserved).
- `tools/benchmark-prediction --pipeline`: all legacy pipeline rows preserved (`pipeline`, `pipeline-edges`, `pipeline-empty`, `pipeline-history`).
- `./Tests/PredictionEval/run_harness_tests.sh`: 10/10 TDD suites passed (including all 5 Stage 2 policy modes, real weighted resource loading, mock `weighted-model` success/timeout/forbid-0-calls, per-language RU/EN overrides, and legacy rollback).
- `./Tests/WordCompletion/run.sh`, `./Tests/PredictionModes/run.sh`, `./Tests/PredictionChoices/run.sh`, `xcrun swiftc -frontend -parse Sources/Keyboop/*.swift`: all pass cleanly.
