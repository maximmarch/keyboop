# Stage 4 Final Report — Sealed Holdout Comparison, Verification & Release Decision (Task 4.4)

- **Date:** 2026-12-17
- **Code revision:** `aa16315` (`codex/prediction-quality`, Keyboop 0.6.2 base `76c9482`)
- **Locked ranker version:** `stage4-ranker-v1-locked` (`Sources/Keyboop/PredictionRanker.swift`, **zero Swift modifications after opening `holdout_sealed.json`**)
- **Sealed dataset:** `Tests/PredictionEval/datasets/v2/holdout_sealed.json` (`450` positions across `155` `family_id` clusters; `58` sequential passages across `58` `family_id` clusters; `7,129` target chars: `4,928` RU, `1,152` EN, `1,049` RU/EN; SHA-256 `16eed9aca104a6d2dc7f78fe7dfe38955ab206c1be01597024e1b0e3f3d3133a`)
- **Evaluation script:** `Tests/PredictionEval/run_sealed_holdout_4_4.py` (compiled ephemeral Swift driver against unmodified `Sources/Keyboop/*.swift`; paired 2,000-resample bootstrap clustered by `family_id`, seed `20261217`)
- **Hardware & server passport:** Apple M4 Pro (`arm64`), 64 GiB RAM, macOS 27.2 (`26B123`), AC Power; bundled `llama-server` `0.6.0-dev` b11490 (`9c2e0e491`), `--host 127.0.0.1 --port 18181 --ctx-size 512 --parallel 1 --threads 2 --n-gpu-layers 99 --cache-ram 0 --offline --no-webui`, ephemeral per-run Bearer auth, clean SIGTERM teardown
- **Isolated test `.app` build:** `/private/tmp/keyboop-build.I9ST8YJK/Keyboop.app` (`ru.keyboop.app.dev` 0.6.2, `arm64`, ad-hoc signed, `codesign --deep --strict` + `./script/check-app-bundle.sh` PASS; `/Applications/Keyboop.app` and user settings untouched)

> **Evidence-Tier Separation Notice:**
> This report strictly separates:
> 1. **Offline sealed-holdout benchmarks (`ideal` speed)** — Section 1
> 2. **Synthetic typing-speed simulations (`120ms` inter-keystroke cadence)** — Section 2 (never pooled with `ideal` as independent texts)
> 3. **Automated regression, safety, privacy, rollback & bundle checks** — Section 4
> 4. **Live Mac editor pilot status (TextEdit / Telegram / Chrome / Codex)** — Section 5 (**NOT yet executed interactively; real-world acceptance-rate growth and live editor savings are explicitly NOT claimed until ≥ 500 latency-instrumented live impressions per A–B / B–A period confirm them.**)

---

## Executive Decision Matrix (Task 4.4 Release & Pilot Verdict)

| Task / Language / Model | Offline Sealed Holdout (`ideal` / `120ms`) | Verdict | Cost & Constraints | Residual Risks & Next Step |
|---|---|---|---|---|
| **Stage 4 `unified` + `Qwen3-0.6B-Base` (calibrated `0.44/0.65`) — RU** | **`+31.7%`** RU Net/1k (`87.66 → 115.46`, 95% CI `[+17.0%, +49.9%]`) / **`+31.7%`** at `120ms` (`63.31 → 83.40`, CI `[+13.9%, +53.6%]`); RU Net/100 **`+29.0%`** / **`+22.0%`**; RU next-word wrong **`-82.1%`** (`28 → 5`) | **RECOMMENDED FOR LIVE MAC PILOT** (keep `.legacy` as app default until live pilot passes ≥ 500 timed shows/period) | Disk: `+8.69 MiB` (`next_words_weighted.json`) + `+1.16 MiB` (`morphology_ru_v1.json`) + `397 MB` GGUF (opt-in); Server peak RSS **`605.1 MiB`**; p95 **`78.5–86.3 ms`** (`< 120 ms` cadence) | RU completion wrong shows rise (`38 → 62`) while RU next-word wrong drops (`28 → 5`), leaving total RU wrong flat (`72 → 72`) on single positions; live editor distraction must be verified in A–B/B–A pilot |
| **Stage 4 `unified` + `Qwen3-0.6B-Base` (calibrated `0.44/0.65`) — EN** | **`+6.8%`** EN Net/1k ideal (`128.47 → 137.15`, CI `[-11.7%, +27.1%]`), `-4.3%` at `120ms` (`81.60 → 78.12`, CI `[-19.3%, +11.7%]`); EN Net/100 **`+34.4%`** / **`+21.2%`**; EN wrong **`-37.5%`** (`24 → 15`, CI `[-65.0%, -10.0%]`) | **ADMIT FOR PILOT (MONITOR `120ms` EN)** — strong EN precision/wrong-show win; if live EN pilot shows negative Net/1k, retain legacy EN routing per spec §4.4 | Same runtime; EN p95 `62.2–68.4 ms` | Small EN passage sample (`9` families) produces wide CI crossing 0 |
| **Stage 4 `unified` + `Qwen3-0.6B-Base` (calibrated `0.44/0.65`) — RU/EN Mixed** | **`+10.2%`** ideal (`112.49 → 123.93`, CI `[-4.8%, +32.4%]`), **`+1.2%`** at `120ms` (`77.22 → 78.17`); RU/EN wrong **`-42.9%`** (`21 → 12`, CI `[-69.2%, -20.0%]`) | **ADMIT FOR PILOT** — zero regression, strong mixed-script wrong-show reduction | Same runtime; RU/EN p95 `73.0–77.0 ms` | Small sample (`9` families); verify live mixed RU/EN editor transitions |
| **Stage 4 `unified` + `Qwen3-0.6B-Base` (0.6.2 default `qwen3` `0.16/0.15`)** | Higher raw Net/1k (`+52.4%` ideal, `+43.7%` 120ms), **BUT** explodes RU wrong shows **`+62.5%`** (`72 → 117`, CI `[+30.4%, +105.1%]`) and low-utility shows **`+75.0%`** (`12 → 21`, CI `[+18.2%, +200.0%]`), p95 spikes to `102.2 ms` (`p99 218.1 ms`) | **DO NOT SHIP UNCALIBRATED** — proves Stage 3 calibration (`0.44/0.65`) is mandatory when pairing `unified` with `Qwen3-0.6B-Base` | Higher distraction & tail latency | Confirms why `Confidence.calibrated(forModel:)` (`0.44/0.65`) must be used instead of `0.16/0.15` |
| **Stage 4 `unified` Dictionary-Only (No Model)** | ALL Net/1k flat (`-1.6%` ideal, `-1.4%` 120ms); RU Net/1k **`0.0%`** ideal (`87.66`), **`+1.6%`** 120ms (`64.33`); ALL wrong **`-18.0%`** (`117 → 96`, CI `[-32.3%, -2.0%]`); RU next-word wrong **`-85.7%`** (`28 → 4`); Hit@3 `14.4% → 16.4%`; EN Net/1k `-7.4%` | **KEEP `.legacy` AS DEFAULT NO-MODEL MODE; OPT-IN PILOT ONLY** — completely fixes Stage 2's `-41.6%` collapse, improves RU completion morphology & slashes next-word noise, but does NOT achieve `+15%` RU Net/1k without a model | Disk `+9.85 MiB`, ready `+282 ms`, peak RSS `+42.6 MiB` (`73.4 → 115.9 MiB`), lookup p95 **`0.58–0.60 ms`** | Does not beat 0.6.2 Net/1k without local model; EN dict-only drops `-7.4%` |
| **Stage 2 Dictionary-Only (`weighted-silent` / `cal_ru_en_sep`)** | ALL Net/1k **`-41.6%` / `-21.8%`** ideal (`-44.8%` / `-26.9%` at `120ms`); RU wrong `-59.7%` / `-41.7%` | **REJECT AS STANDALONE POLICY** (retain `next_words_weighted.json` as data substrate for Stage 4) | Severe savings loss (`-21.8%` to `-44.8%`) violates spec §2.3 | Superseded by Stage 4 `unified` |
| **Stage 2 + `Qwen3-0.6B-Base` (`0.44/0.65`)** | ALL Net/1k `+9.6%` ideal, **`-7.0%`** at `120ms`; EN Net/1k **`-19.6%`** ideal, **`-58.5%`** at `120ms`; high Net/100 (`+83.2%` ideal) | **SUPERSEDED BY STAGE 4 `unified` + `Qwen3-0.6B-Base`** | Makes `+34%` to `+46%` MORE model calls (`1,987` vs `1,486` ideal; `1,067` vs `730` at 120ms), slower p95 (`97.6 ms` vs `80.9 ms`), loses EN savings | Stage 4 `unified` dominates on ALL/RU/EN/RU-EN Net/1k, latency, and call count |
| **`Qwen3-1.7B-Base` (`Q4_K_M`, Apache-2.0)** | **NOT RUN on `holdout_sealed.json` in this session** (unsandboxed loopback permission prompt timed out after 60s waiting for user approval; not circumvented). Stage 3 `dev.json` showed highest precision (`40.2%`) & calibrated savings at `131.8 ms` p95 / `1,274 MiB` RSS | **DEFERRED (NOT IN APP CATALOG)** — ready for optional one-shot sealed holdout run when interactive user approval is granted | `1.11 GB` weights, `1.27 GiB` RSS (32–64 GiB Apple Silicon tier only) | Exact one-shot command documented in Section 1.5; do NOT add to `PredictionRuntime.swift` until sealed holdout & pilot complete |
| **RUTO 65M (`Q8_0` & `F16`, `mrfukk7/ruto-keyboard-ru-65m`, rev `bc8df27`)** | **EXCLUDED PRIOR TO SEALED HOLDOUT (Stage 3.2–3.4):** `0.42%` RU next-word Top-1 (`1/240`), `0.83%` RU completion Top-1 (`2/240`), `100%` abstain after calibration on `calibration.json`, missing GGUF `add_space_prefix=false` metadata (`0/13` round-trip), `<XEC>` autocorrect token bias | **REJECTED & CATALOG-BLOCKED** (quality failure + unresolved **HTTP 404** `FUTO Model Weights License 1.0`; `futo-swipe` license does not apply) | `82.6 MB` (`Q8_0`) / `132.4 MB` (`F16`), `201–251 MiB` RSS | Zero RUTO code added to `Sources/Keyboop/`; excluded from `THIRD_PARTY.md` and app catalog; re-testable only if publisher releases valid license and plain-LM weights |

---

## 1. Evidence Tier A — Offline Sealed Holdout Benchmarks (`ideal` Speed)

Executed **ONCE** on `Tests/PredictionEval/datasets/v2/holdout_sealed.json` (`--allow-sealed-holdout`) with zero subsequent changes to weights, thresholds, or Swift code. All 95% CIs are **paired bootstrap intervals clustered by `family_id`** (2,000 resamples).

### 1.1 Sequential Passage Replay — `ideal` Speed (`58` Passages / `58` Families / `7,129` Target Chars)

| Group | Configuration | Shown | Accepted | Net Saved | **Net / 1k chars [95% CI]** | **Δ Net / 1k vs 0.6.2 [95% CI %]** | **Net / 100 shows (Δ % [95% CI])** | `sim_cli` p50 / p95 / p99 (ms) |
|---|---|---:|---:|---:|---|---|---|---|
| **ALL** (`58` fam, `7,129` ch) | `baseline` (0.6.2 legacy) | 1,165 | 244 | 698 | `97.91` `[86.09, 110.36]` | `0.0%` | `59.91` (`0.0%`) | `0.01 / 0.29 / 3.38` |
| | `s2_weighted_silent` | 519 | 112 | 408 | `57.23` `[46.92, 69.42]` | `-41.55%` `[-48.87, -34.60]` | `78.61` (`+31.2%` `[+15.5, +46.7]`) | `0.01 / 0.14 / 0.59` |
| | `s2_cal_ru_en_sep` | 789 | 188 | 546 | `76.59` `[65.94, 87.93]` | `-21.78%` `[-27.55, -16.46]` | `69.20` (`+15.5%` `[+6.6, +24.3]`) | `0.01 / 0.15 / 0.61` |
| | `s4_unified_dict` | 1,075 | 224 | 687 | `96.37` `[85.40, 108.03]` | `-1.58%` `[-7.98, +6.49]` | `63.91` (`+6.7%` `[-0.9, +15.3]`) | `0.02 / 0.60 / 3.75` |
| | `s2_qwen3_0.6b_cal` (`0.44/0.65`) | 697 | 234 | 765 | `107.31` `[92.38, 122.60]` | `+9.60%` `[-3.13, +24.19]` | **`109.76`** (`+83.2%` `[+62.5, +108.8]`) | `0.03 / 91.75 / 155.77` |
| | **`s4_unified_qwen3_0.6b_cal`** (`0.44/0.65`) | **1,129** | **267** | **857** | **`120.21`** `[106.79, 133.12]` | **`+22.78%`** `[+11.96, +34.96]` | **`75.91`** (`+26.7%` `[+14.7, +40.0]`) | **`0.06 / 78.54 / 116.21`** |
| | `s4_unified_qwen3_0.6b_qwen3` (`0.16/0.15`) | 1,543 | 328 | 1,064 | `149.25` `[132.59, 165.86]` | `+52.44%` `[+38.60, +68.07]` | `68.96` (`+15.1%` `[+2.7, +29.4]`) | `0.06 / 93.49 / 203.44` |
| **RU** (`40` fam, `4,928` ch) | `baseline` (0.6.2 legacy) | 765 | 150 | 432 | `87.66` `[73.97, 101.78]` | `0.0%` | `56.47` (`0.0%`) | `0.01 / 0.36 / 3.79` |
| | `s2_weighted_silent` | 355 | 65 | 247 | `50.12` `[37.94, 62.74]` | `-42.82%` `[-51.86, -34.60]` | `69.58` (`+23.2%` `[+4.5, +41.8]`) | `0.01 / 0.19 / 0.61` |
| | `s2_cal_ru_en_sep` | 539 | 114 | 335 | `67.98` `[55.26, 81.37]` | `-22.45%` `[-28.98, -16.71]` | `62.15` (`+10.1%` `[+0.8, +19.4]`) | `0.01 / 0.20 / 0.65` |
| | `s4_unified_dict` | 741 | 137 | 432 | `87.66` `[75.36, 99.57]` | `0.00%` `[-9.03, +10.91]` | `58.30` (`+3.2%` `[-6.0, +14.5]`) | `0.03 / 0.68 / 4.12` |
| | `s2_qwen3_0.6b_cal` (`0.44/0.65`) | 494 | 160 | 534 | `108.36` `[89.51, 128.40]` | `+23.61%` `[+5.98, +43.82]` | `108.10` (`+91.4%` `[+62.8, +125.9]`) | `0.04 / 96.75 / 177.44` |
| | **`s4_unified_qwen3_0.6b_cal`** (`0.44/0.65`) | **781** | **170** | **569** | **`115.46`** `[100.06, 130.84]` | **`+31.71%`** `[+16.99, +49.88]` | **`72.86`** (`+29.0%` `[+13.6, +48.7]`) | **`0.08 / 82.22 / 123.54`** |
| | `s4_unified_qwen3_0.6b_qwen3` (`0.16/0.15`) | 1,078 | 209 | 702 | `142.45` `[123.53, 162.22]` | `+62.50%` `[+44.35, +85.04]` | `65.12` (`+15.3%` `[+0.2, +35.4]`) | `0.08 / 99.39 / 213.03` |
| **RU/EN** (`9` fam, `1,049` ch) | `baseline` (0.6.2 legacy) | 162 | 36 | 118 | `112.49` `[85.29, 144.37]` | `0.0%` | `72.84` (`0.0%`) | `0.01 / 0.36 / 3.65` |
| | `s2_weighted_silent` | 77 | 20 | 76 | `72.45` `[44.69, 105.26]` | `-35.59%` `[-53.13, -21.01]` | `98.70` (`+35.5%` `[-1.6, +68.0]`) | `0.01 / 0.16 / 0.69` |
| | `s2_cal_ru_en_sep` | 117 | 29 | 96 | `91.52` `[68.97, 119.12]` | `-18.64%` `[-34.19, -6.86]` | `82.05` (`+12.7%` `[-7.4, +31.7]`) | `0.01 / 0.16 / 0.71` |
| | `s4_unified_dict` | 151 | 33 | 118 | `112.49` `[81.42, 144.21]` | `0.00%` `[-14.71, +19.23]` | `78.15` (`+7.3%` `[-9.8, +25.2]`) | `0.02 / 0.63 / 3.88` |
| | `s2_qwen3_0.6b_cal` (`0.44/0.65`) | 102 | 37 | 112 | `106.77` `[77.00, 138.33]` | `-5.08%` `[-23.28, +16.81]` | `109.80` (`+50.8%` `[+19.0, +85.2]`) | `0.03 / 85.86 / 119.51` |
| | **`s4_unified_qwen3_0.6b_cal`** (`0.44/0.65`) | **159** | **38** | **130** | **`123.93`** `[95.79, 154.28]` | **`+10.17%`** `[-4.84, +32.35]` | **`81.76`** (`+12.3%` `[-0.5, +28.4]`) | **`0.06 / 72.98 / 99.95`** |
| | `s4_unified_qwen3_0.6b_qwen3` (`0.16/0.15`) | 206 | 47 | 166 | `158.25` `[118.11, 199.41]` | `+40.68%` `[+10.43, +81.37]` | `80.58` (`+10.6%` `[-9.8, +40.2]`) | `0.06 / 82.62 / 166.71` |
| **EN** (`9` fam, `1,152` ch) | `baseline` (0.6.2 legacy) | 238 | 58 | 148 | `128.47` `[107.63, 146.76]` | `0.0%` | `62.18` (`0.0%`) | `0.01 / 0.02 / 0.06` |
| | `s2_weighted_silent` | 87 | 27 | 85 | `73.78` `[49.17, 98.18]` | `-42.57%` `[-61.33, -26.62]` | `97.70` (`+57.1%` `[+12.5, +91.1]`) | `0.01 / 0.02 / 0.04` |
| | `s2_cal_ru_en_sep` | 133 | 45 | 115 | `99.83` `[81.15, 118.78]` | `-22.30%` `[-38.00, -8.11]` | `86.47` (`+39.1%` `[+10.9, +65.3]`) | `0.01 / 0.02 / 0.04` |
| | `s4_unified_dict` | 183 | 54 | 137 | `118.92` `[90.11, 141.22]` | `-7.43%` `[-19.20, +1.33]` | `74.86` (`+20.4%` `[+8.5, +33.0]`) | `0.01 / 0.13 / 0.17` |
| | `s2_qwen3_0.6b_cal` (`0.44/0.65`) | 101 | 37 | 119 | `103.30` `[74.83, 133.04]` | `-19.59%` `[-40.88, +0.68]` | `117.82` (`+89.5%` `[+46.8, +130.3]`) | `0.02 / 73.36 / 110.38` |
| | **`s4_unified_qwen3_0.6b_cal`** (`0.44/0.65`) | **189** | **59** | **158** | **`137.15`** `[101.08, 167.67]` | **`+6.76%`** `[-11.72, +27.14]` | **`83.60`** (`+34.4%` `[+13.4, +62.4]`) | **`0.03 / 62.15 / 89.97`** |
| | `s4_unified_qwen3_0.6b_qwen3` (`0.16/0.15`) | 259 | 72 | 196 | `170.14` `[131.20, 207.99]` | `+32.43%` `[+9.72, +60.14]` | `75.68` (`+21.7%` `[+0.1, +52.5]`) | `0.03 / 79.86 / 151.47` |

### 1.2 Single-Position Stratified Breakdown (`450` Sealed Positions, `155` Families, `ideal`)

| Slice (`n`, families) | Configuration | Shown | Exact OK | Wrong (Δ % [95% CI]) | Avail % | Top-1 % (Δ pp [95% CI]) | Hit@3 % | Prec % | Forbid Show / Q* | Low-U Show | RLWE | p95 ms |
|---|---|---:|---:|---|---:|---|---:|---:|---:|---:|---:|---:|
| **`all`** (`450`, `155`) | `baseline` | 149 | 32 | `117` (`0.0%`) | 37.5 | `8.9` (`0.0`) | 14.4 | 21.5 | `0 / 17` | 12 | 12 | 0.15 |
| | `s2_weighted_silent` | 60 | 16 | `44` (`-62.4%` `[-71.6, -53.3]`) | 39.7 | `4.4` (`-4.4` `[-6.6, -2.4]`) | 13.3 | 26.7 | `0 / 0` | 3 | 6 | 0.14 |
| | `s2_cal_ru_en_sep` | 85 | 22 | `63` (`-46.2%` `[-56.5, -37.1]`) | 39.7 | `6.1` (`-2.8` `[-4.5, -1.2]`) | 14.7 | 25.9 | `0 / 0` | 4 | 11 | 0.14 |
| | `s4_unified_dict` | 129 | 33 | `96` (`-18.0%` `[-32.3, -2.0]`) | 39.7 | `9.2` (`+0.3` `[-1.6, +2.2]`) | **16.4** | 25.6 | `0 / 0` | 10 | 17 | 0.49 |
| | `s2_qwen3_0.6b_cal` | 105 | 46 | `59` (`-49.6%` `[-60.6, -37.6]`) | **42.5** | `12.8` (`+3.9` `[+0.3, +7.8]`) | 13.3 | **43.8** | `0 / 11` | **4** | 8 | 102.16 |
| | **`s4_unified_qwen3_0.6b_cal`** | **147** | **48** | **`99`** (`-15.4%` `[-29.8, +1.0]`) | 41.1 | **`13.3`** (`+4.4` `[+2.2, +6.9]`) | **16.4** | **32.6** | **`0 / 11`** | **10** | 17 | **93.41** |
| | `s4_unified_qwen3_0.6b_qwen3` | 216 | 55 | `161` (`+37.6%` `[+14.9, +65.2]`) | 41.9 | `15.3` (`+6.4` `[+3.9, +9.1]`) | 16.4 | 25.5 | `0 / 11` | 21 | 17 | 170.85 |
| **`RU completion`** (`120`, `63`) | `baseline` | 50 | 12 | `38` (`0.0%`) | 74.2 | `10.0` (`0.0`) | 19.2 | 24.0 | — | — | 10 | 0.23 |
| | `s2_weighted_silent` | 32 | 8 | `24` (`-36.8%` `[-53.6, -21.2]`) | 74.2 | `6.7` (`-3.3` `[-6.8, -0.8]`) | 15.8 | 25.0 | — | — | 4 | 0.23 |
| | `s2_cal_ru_en_sep` | 45 | 10 | `35` (`-7.9%` `[-17.2, 0.0]`) | 74.2 | `8.3` (`-1.7` `[-4.2, 0.0]`) | 17.5 | 22.2 | — | — | 9 | 0.24 |
| | `s4_unified_dict` | 79 | 17 | `62` (`+63.2%` `[+28.9, +115.6]`) | 74.2 | `14.2` (`+4.2` `[0.0, +9.2]`) | **22.5** | 21.5 | — | — | 15 | 0.61 |
| | `s2_qwen3_0.6b_cal` | 59 | 27 | `32` (`-15.8%` `[-34.7, +6.1]`) | **77.5** | **`22.5`** (`+12.5` `[+5.0, +20.3]`) | 15.8 | **45.8** | — | — | 6 | 125.64 |
| | **`s4_unified_qwen3_0.6b_cal`** | **86** | **24** | **`62`** (`+63.2%` `[+28.9, +115.6]`) | 75.0 | **`20.0`** (`+10.0` `[+4.7, +16.0]`) | **22.5** | 27.9 | — | — | 15 | **104.73** |
| | `s4_unified_qwen3_0.6b_qwen3` | 90 | 26 | `64` (`+68.4%` `[+31.7, +125.0]`) | 75.8 | `21.7` (`+11.7` `[+5.7, +17.7]`) | 22.5 | 28.9 | — | — | 15 | 109.01 |
| **`RU next_word`** (`120`, `56`) | `baseline` | 32 | 4 | `28` (`0.0%`) | 3.3 | `3.3` (`0.0`) | 3.3 | 12.5 | — | — | 0 | 0.03 |
| | `s2_weighted_silent` | 2 | 0 | `2` (`-92.9%` `[-100.0, -82.8]`) | 9.2 | `0.0` (`-3.3` `[-6.7, -0.8]`) | **7.5** | 0.0 | — | — | 0 | 0.03 |
| | `s2_cal_ru_en_sep` | 4 | 0 | `4` (`-85.7%` `[-96.8, -72.0]`) | 9.2 | `0.0` (`-3.3` `[-6.7, -0.8]`) | **7.5** | 0.0 | — | — | 0 | 0.04 |
| | `s4_unified_dict` | 4 | 0 | `4` (`-85.7%` `[-96.8, -72.4]`) | 9.2 | `0.0` (`-3.3` `[-6.7, -0.8]`) | 6.7 | 0.0 | — | — | 0 | 0.16 |
| | `s2_qwen3_0.6b_cal` | 13 | 7 | `6` (`-78.6%` `[-93.3, -60.0]`) | **12.5** | **`5.8`** (`+2.5` `[-1.8, +6.8]`) | **7.5** | 53.9 | — | — | 0 | 74.19 |
| | **`s4_unified_qwen3_0.6b_cal`** | **11** | **6** | **`5`** (`-82.1%` `[-96.0, -65.5]`) | 11.7 | **`5.0`** (`+1.7` `[-2.5, +5.7]`) | 6.7 | **54.5** | — | — | 0 | **73.58** |
| | `s4_unified_qwen3_0.6b_qwen3` | 51 | 11 | `40` (`+42.9%` `[-5.7, +120.0]`) | 13.3 | `9.2` (`+5.8` `[+1.7, +10.1]`) | 6.7 | 21.6 | — | — | 0 | 201.82 |
| **`EN overall`** (`75`, `29`) | `baseline` | 33 | 9 | `24` (`0.0%`) | 43.3 | `15.0` (`0.0`) | 25.0 | 27.3 | `0 / 3` | 4 | 0 | 0.02 |
| | `s2_weighted_silent` | 11 | 4 | `7` (`-70.8%` `[-88.9, -53.9]`) | 45.0 | `6.7` (`-8.3` `[-16.4, -1.6]`) | 21.7 | 36.4 | `0 / 0` | 0 | 0 | 0.02 |
| | `s2_cal_ru_en_sep` | 16 | 7 | `9` (`-62.5%` `[-80.0, -43.5]`) | 45.0 | `11.7` (`-3.3` `[-8.6, 0.0]`) | 25.0 | **43.8** | `0 / 0` | 0 | 0 | 0.02 |
| | `s4_unified_dict` | 23 | 9 | `14` (`-41.7%` `[-68.4, -15.0]`) | 45.0 | `15.0` (`0.0` `[-4.8, +5.2]`) | 23.3 | 39.1 | `0 / 0` | 3 | 0 | 0.11 |
| | `s2_qwen3_0.6b_cal` | 16 | 7 | `9` (`-62.5%` `[-83.3, -40.0]`) | **46.7** | `11.7` (`-3.3` `[-12.6, +5.7]`) | 21.7 | **43.8** | `0 / 2` | 1 | 0 | 84.93 |
| | **`s4_unified_qwen3_0.6b_cal`** | **25** | **10** | **`15`** (`-37.5%` `[-65.0, -10.0]`) | 45.0 | **`16.7`** (`+1.7` `[0.0, +6.0]`) | 23.3 | 40.0 | `0 / 2` | 3 | 0 | **83.87** |
| | `s4_unified_qwen3_0.6b_qwen3` | 33 | 10 | `23` (`-4.2%` `[-35.3, +32.1]`) | 45.0 | `16.7` (`+1.7` `[0.0, +6.0]`) | 23.3 | 30.3 | `0 / 2` | 4 | 0 | 98.01 |
| **`RU/EN mixed`** (`75`, `27`) | `baseline` | 28 | 7 | `21` (`0.0%`) | 26.7 | `11.7` (`0.0`) | 16.7 | 25.0 | `0 / 2` | 2 | 2 | 0.09 |
| | `s2_weighted_silent` | 12 | 4 | `8` (`-61.9%` `[-80.0, -36.8]`) | 26.7 | `6.7` (`-5.0` `[-10.7, 0.0]`) | 11.7 | 33.3 | `0 / 0` | 0 | 2 | 0.12 |
| | `s2_cal_ru_en_sep` | 17 | 5 | `12` (`-42.9%` `[-73.3, -14.3]`) | 26.7 | `8.3` (`-3.3` `[-8.6, 0.0]`) | 13.3 | 29.4 | `0 / 0` | 1 | 2 | 0.12 |
| | `s4_unified_dict` | 18 | 7 | `11` (`-47.6%` `[-71.4, -26.7]`) | 26.7 | `11.7` (`0.0` `[0.0, 0.0]`) | 16.7 | 38.9 | `0 / 0` | 2 | 2 | 0.48 |
| | `s2_qwen3_0.6b_cal` | 14 | 5 | `9` (`-57.1%` `[-73.7, -35.7]`) | **28.3** | `8.3` (`-3.3` `[-10.0, +2.1]`) | 11.7 | 35.7 | `0 / 1` | 0 | 2 | 97.06 |
| | **`s4_unified_qwen3_0.6b_cal`** | **20** | **8** | **`12`** (`-42.9%` `[-69.2, -20.0]`) | **28.3** | **`13.3`** (`+1.7` `[0.0, +5.4]`) | **16.7** | **40.0** | `0 / 1` | 2 | 2 | **94.81** |
| | `s4_unified_qwen3_0.6b_qwen3` | 29 | 8 | `21` (`0.0%` `[-27.3, +50.0]`) | 28.3 | `13.3` (`+1.7` `[0.0, +5.4]`) | 16.7 | 27.6 | `0 / 1` | 4 | 2 | 102.18 |
| **`abstain: forbid`** (`36`, `36`) | All 7 configs | **0** | 0 | **0** | — | — | — | — | `0` shows (`17` base / `0` dict / `11*` model) | — | — | — |
| **`abstain: low_utility`** (`54`, `54`) | `baseline` | 12 | 0 | `12` (`0.0%`) | — | — | — | — | — | `12` | — | 2.85 |
| | `s2_weighted_silent` / `s2_cal` / `s2_q06` | 3 / 4 / 4 | 0 | `-75% / -67% / -67%` | — | — | — | — | — | `3 / 4 / 4` | — | — |
| | `s4_unified_dict` / **`s4_unified_q06_cal`** | **10 / 10** | 0 | **`-16.7%`** `[-46.2, +16.7]` | — | — | — | — | — | **`10 / 10`** | — | 4.17 / 75.26 |
| | `s4_unified_q06_qwen3` (`0.16/0.15`) | 21 | 0 | **`+75.0%`** `[+18.2, +200.0]` | — | — | — | — | — | `21` | — | 219.12 |

*\*`forbidModelQueries = 11` in text-only CLI (reduced from `17` in 0.6.2 `baseline`, with **`0 / 36`** forbid auto-shows) consists exclusively of 11 OOV `typo` / `fused_word` items (`соотвественно`, `добрыйдень`, `докуммент`, `переведитекст`, `инфрмацию`, `подпишидокумент`, `лампочкку`, `вынестимусор`, `конфигуратция`, `occured`, `seeyousoon`) that require macOS `NSSpellChecker` (`SystemWordRecognizer`, active in the macOS app and tested in `Tests/Spelling/run.sh`). On every text-detectable forbid (URLs, paths, code tokens, right-text, secure/private/switched fields, selections, dictionary-finished words), Stage 4 makes **0** model queries.*

### 1.3 Resource Footprint & Server Telemetry (Measured Live)

| Configuration | Driver Ready (ms) | Driver Peak RSS (MiB) | `llama-server` Ready (ms) | `llama-server` Peak RSS (MiB) | Model Calls (`pos` / `ideal` / `120ms`) |
|---|---:|---:|---:|---:|---:|
| `baseline` (legacy dict) | `834.8` | `73.4` | — | — | `0 / 0 / 0` |
| `s2_weighted_silent` / `s2_cal_ru_en_sep` | `1,124–1,161` | `115.9` | — | — | `0 / 0 / 0` |
| `s4_unified_dict` | `1,116.5` | `115.9` | — | — | `0 / 0 / 0` |
| `s2_qwen3_0.6b_cal` (`0.44/0.65`) | `1,130.2` | `139.5` | `606.7` | `605.1` | `301 / 1,987 / 1,067` |
| **`s4_unified_qwen3_0.6b_cal`** (`0.44/0.65`) | **`1,079.9`** | **`125.6`** | **`606.7`** | **`605.1`** | **`243 / 1,486 / 730`** |
| `s4_unified_qwen3_0.6b_qwen3` (`0.16/0.15`) | `1,321.0` | `123.9` | `606.7` | `605.6` | `243 / 1,362 / 731` |

### 1.4 Real Examples of Improved Predictions (Synthetic Datasets Only — Zero Personal Text)

| Dataset | Position ID | Task / Phenomenon | Left Context | Expected | 0.6.2 `baseline` | Stage 4 `unified` Dict | Stage 4 `unified` + `Qwen3-0.6B` (`0.44/0.65`) |
|---|---|---|---|---|---|---|---|
| `holdout_sealed` | `seq-ru-work-holdout-08-s3` | RU comp (`verb_conjugation`) | `...теперь квитанция форми` | `руется` | `рования` *(wrong POS)* | **`руется`** | **`руется`** |
| `holdout_sealed` | `seq-ru-work-holdout-02-s3` | RU comp (`case_prep`) | `...линия запущена в штатном режи` | `ме` | *(none)* | **`ме`** | **`ме`** |
| `holdout_sealed` | `ru-work-holdout-s10` | RU comp (`gender_n`, `agreement`) | `Подготовлено подробное заклю` | `чение` | *(none)* | **`чение`** | **`чение`** |
| `holdout_sealed` | `seq-ru-work-holdout-03-s4` | RU next-word (`case_nom`) | `...банковские реквизиты и юридический ` | `адрес` | `факультет` *(1-word noise)* | *(abstain)* | **`адрес`** |
| `holdout_sealed` | `seq-ru-work-holdout-02-s4` | RU next-word (`case_gen`) | `...в штатном режиме без потери ` | `производительности` | `качества` | *(abstain)* | **`производительности`** |
| `holdout_sealed` | `ru-msg-holdout-s19` | RU next-word (`yo`, `case_ins`) | `Не волнуйся, я всё держу под ` | `контролем` | *(none)* | *(abstain)* | **`контролем`** |
| `holdout_sealed` | `ru-work-holdout-s19` | RU next-word (`case_gen`) | `Требуется подпись генерального ` | `директора` | *(none)* | *(abstain)* | **`директора`** |
| `holdout_sealed` | `ruen-holdout-s08` | RU/EN comp (`ru_to_en`, `brand`) | `Отредактировал фотографии в Lightr` | `oom` | *(none)* | *(abstain)* | **`oom`** |
| `spec.md` (open) | regression | RU next-word (1-word noise) | `Хочу более качественные ` | *(abstain)* | `дороги` *(wrong)* | *(abstain)* | *(abstain)* |
| `spec.md` (open) | regression | RU next-word (strong collocation) | `Спасибо за обратную ` | `связь` | **`связь`** | **`связь`** | **`связь`** |

### 1.5 Transparent Note on `Qwen3-1.7B-Base` Sealed-Holdout Run

The verified artifact `/tmp/keyboop-eval-models/qwen3-1.7b-base-q4_k_m.gguf` (SHA-256 `97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9`, Apache-2.0) was already present locally, and its Stage 3 locked calibration thresholds (`0.57 / 0.54`) are wired into `Tests/PredictionEval/run_sealed_holdout_4_4.py`. During execution, the unsandboxed loopback permission prompt for the `Qwen3-1.7B-Base` batch timed out after 60s without user response; per safety rules, it was not bypassed. To append `s2_qwen3_1.7b_cal` and `s4_unified_qwen3_1.7b_cal` to the cached results on this Mac without re-running completed configs:

```bash
python3 Tests/PredictionEval/run_sealed_holdout_4_4.py \
  --dataset Tests/PredictionEval/datasets/v2/holdout_sealed.json \
  --allow-sealed-holdout \
  --out-dir /tmp/keyboop-sealed-4-4 \
  --resume
```

---

## 2. Evidence Tier B — Synthetic Realistic Typing-Speed Simulation (`120ms` Cadence)

Simulated sequentially via `TypingSessionSimulator` (`120ms` inter-keystroke interval, `120ms` debounce, type-ahead absorption, `15ms` in-flight retry, `650ms` model budget). Evaluated separately from `ideal` (never pooled as independent samples).

| Group (`58` fam total) | Configuration | Shown | Accepted | Net Saved | **Net / 1k chars [95% CI]** | **Δ Net / 1k vs 0.6.2 [95% CI %]** | **Net / 100 shows (Δ % [95% CI])** | `sim_cli` p50 / p95 / p99 (ms) | Late % |
|---|---|---:|---:|---:|---|---|---|---|---:|
| **ALL** (`7,129` ch) | `baseline` | 736 | 168 | 487 | `68.31` `[58.42, 78.55]` | `0.0%` | `66.17` (`0.0%`) | `0.01 / 0.28 / 3.55` | 48.9 |
| | `s2_weighted_silent` | 324 | 73 | 269 | `37.73` `[28.07, 47.50]` | `-44.76%` `[-53.79, -36.81]` | `83.02` (`+25.5%` `[+6.1, +42.3]`) | `0.01 / 0.14 / 0.57` | 49.5 |
| | `s2_cal_ru_en_sep` | 509 | 125 | 356 | `49.94` `[40.19, 59.77]` | `-26.90%` `[-34.43, -20.04]` | `69.94` (`+5.7%` `[-5.2, +16.4]`) | `0.01 / 0.15 / 0.54` | 49.2 |
| | `s4_unified_dict` | 713 | 155 | 480 | `67.33` `[57.37, 77.42]` | `-1.44%` `[-10.70, +9.45]` | `67.32` (`+1.7%` `[-8.1, +12.3]`) | `0.03 / 0.58 / 3.77` | 49.0 |
| | `s2_qwen3_0.6b_cal` | 439 | 146 | 453 | `63.54` `[50.93, 76.79]` | `-6.98%` `[-21.13, +8.42]` | **`103.19`** (`+56.0%` `[+35.0, +78.6]`) | `0.04 / 97.56 / 191.18` | 49.9 |
| | **`s4_unified_qwen3_0.6b_cal`** | **748** | **180** | **583** | **`81.78`** `[69.59, 94.03]` | **`+19.71%`** `[+7.37, +34.01]` | **`77.94`** (`+17.8%` `[+6.0, +32.4]`) | **`0.09 / 80.88 / 129.61`** | 49.2 |
| | `s4_unified_qwen3_0.6b_qwen3` | 945 | 209 | 700 | `98.19` `[83.84, 113.56]` | `+43.74%` `[+27.37, +61.64]` | `74.07` (`+12.0%` `[-2.2, +27.1]`) | `0.09 / 102.17 / 218.07` | 49.6 |
| **RU** (`4,928` ch) | `baseline` | 489 | 106 | 312 | `63.31` `[51.51, 75.85]` | `0.0%` | `63.80` (`0.0%`) | `0.02 / 0.34 / 3.88` | 49.0 |
| | `s4_unified_dict` | 497 | 100 | 317 | `64.33` `[52.96, 75.50]` | `+1.60%` `[-11.19, +17.22]` | `63.78` (`0.0%` `[-12.4, +13.9]`) | `0.03 / 0.66 / 3.99` | 49.0 |
| | `s2_qwen3_0.6b_cal` | 326 | 109 | 345 | `70.01` `[54.96, 85.50]` | `+10.58%` `[-6.19, +29.91]` | `105.83` (`+65.9%` `[+40.0, +96.5]`) | `0.04 / 100.93 / 197.47` | 49.9 |
| | **`s4_unified_qwen3_0.6b_cal`** | **528** | **122** | **411** | **`83.40`** `[68.05, 99.15]` | **`+31.73%`** `[+13.93, +53.58]` | **`77.84`** (`+22.0%` `[+5.3, +42.6]`) | **`0.13 / 86.25 / 136.51`** | 49.4 |
| **RU/EN** (`1,049` ch) | `baseline` | 104 | 23 | 81 | `77.22` `[52.18, 103.76]` | `0.0%` | `77.88` (`0.0%`) | `0.01 / 0.31 / 3.08` | 48.8 |
| | `s4_unified_dict` | 106 | 19 | 76 | `72.45` `[47.25, 100.00]` | `-6.17%` `[-26.74, +18.31]` | `71.70` (`-7.9%` `[-32.0, +13.8]`) | `0.03 / 0.65 / 3.19` | 49.1 |
| | **`s4_unified_qwen3_0.6b_cal`** | **107** | **21** | **82** | **`78.17`** `[50.05, 106.86]` | **`+1.23%`** `[-20.90, +23.26]` | `76.64` (`-1.6%` `[-17.1, +13.6]`) | **`0.10 / 76.95 / 109.65`** | 49.1 |
| **EN** (`1,152` ch) | `baseline` | 143 | 39 | 94 | `81.60` `[58.19, 105.64]` | `0.0%` | `65.73` (`0.0%`) | `0.01 / 0.02 / 0.06` | 48.4 |
| | `s4_unified_dict` | 110 | 36 | 87 | `75.52` `[51.19, 96.80]` | `-7.45%` `[-20.18, +6.25]` | `79.09` (`+20.3%` `[+8.8, +36.8]`) | `0.01 / 0.13 / 0.18` | 48.6 |
| | `s2_qwen3_0.6b_cal` | 47 | 14 | 39 | `33.85` `[14.68, 55.61]` | `-58.51%` `[-77.42, -43.88]` | `82.98` (`+26.2%` `[-21.0, +60.3]`) | `0.02 / 74.46 / 102.64` | 49.8 |
| | **`s4_unified_qwen3_0.6b_cal`** | **113** | **37** | **90** | **`78.12`** `[52.99, 101.91]` | `-4.26%` `[-19.32, +11.69]` | **`79.65`** (`+21.2%` `[+6.7, +40.4]`) | **`0.04 / 68.44 / 93.20`** | 48.7 |

**Key `120ms` Takeaway:** Under realistic continuous typing (`120ms` between keystrokes), `s4_unified_qwen3_0.6b_cal` keeps **statistically significant gains** on ALL (`+19.71%`, CI `[+7.37%, +34.01%]`), RU (`+31.73%`, CI `[+13.93%, +53.58%]`), ALL Net/100 (`+17.79%`, CI `[+6.03%, +32.41%]`), and RU Net/100 (`+22.00%`, CI `[+5.29%, +42.55%]`), because `Qwen3-0.6B-Base`'s `p95 = 80.9 ms` completes inside the `120ms` inter-keystroke window while Stage 4 resolves strong dictionary hits immediately in `< 0.10 ms` (cutting model calls by `32%` vs Stage 2 + model).

---

## 3. Evidence Tier C — Automated Regression, Safety, Privacy, Rollback & Isolated Build Verification

### 3.1 Full Automated Test & Safety Suite (All Exit Code `0`)

| Check Command | Exit Code | Key Output Summary |
|---|---:|---|
| `./script/ci-core.sh` | **0** | Full Swift syntax parse + core suites (`PredictionUsage`, `PredictionChoices`, `PredictionModes`, `WordCompletion`, `RussianMorphology`, `PredictionRanker`, `Spelling`, `PersonalDictionary`, `PersonalPrediction`, `WeeklyEvents`, `SageTokenizer`, etc.) all PASS |
| `./script/test-input-safety.sh` | **0** | `Input safety: 138 checks passed` (Secure Input, dictation transitions, verified Return, single-use replacement) |
| `python3 Tests/PredictionEval/pipeline_test.py` | **0** | `Prediction pipeline CLI, infill fencing, model fallback, cancellation and personal holdout checks passed` (live loopback mock server + v2 guards + `--usage` + `--compare-gaps` + `--tune-confidence`) |
| `./Tests/BrowserContext/run.sh` | **0** | Privacy/preference changes, Stable/Beta/unknown socket owner, site rules, fragmented frames PASS |
| `./Tests/GapPrediction/run.sh` | **0** | `Gap prediction passed 46 checks` |
| `./Tests/SageRuntime/run.sh` | **0** | SAGE runtime checks PASS |
| `./Tests/PredictionSync/run.sh` | **0** | Independent edits, withdrawal propagation, dev/release migration, 10k-term sync, bounded legacy peers PASS |
| `./Tests/WeeklyActivity/run.sh` | **0** | `PASS WeeklyActivity 56 checks, 200 events queued in 0.04 ms` |
| `./Tests/ModelSafety/run.sh` | **0** | Unsafe destination protection, upgrade/retry/cancel, single-file ASR verification PASS |
| `./Tests/PredictionRuntime/run.sh` | **0** | Runtime lifecycle, infill probe, dictation isolation, Stage 3.1/3.3 protocol/safety checks, `ruto_probe --self-test` PASS |
| `./Tests/PredictionEval/run_harness_tests.sh` | **0** | `Task 1.4 + Stage 2 + Stage 4 harness TDD tests: all 11 suites passed` |
| `python3 -B -m unittest Tests/PredictionEval/datasets/test_dataset_validator.py` | **0** | `Ran 18 tests in 0.098s — OK` |
| `tools/benchmark-prediction --dictionary` | **0** | **Exact 0.6.2 baseline:** `38` cases, **`23` shown**, `13` exact (`34.2%`), `56.5%` prec, `10` wrong, `40` saved keys, `0` errors |
| `git diff --check` | **0** | Zero whitespace/conflict marker issues |

### 3.2 Explicit Rollback & Privacy Verification

- **Legacy v1 `prediction-usage-v1.json` compatibility:** Verified directly via `tools/benchmark-prediction --usage <temp/prediction-usage-v1.json>` **without** any `prediction-telemetry-v2.json` file (`EXIT 0`; outputs RU `100` shown / `12` accepted / `48.0` net/100 / `-` p95 and EN `50` shown / `8` accepted / `60.0` net/100 / `-` p95 cleanly).
- **Default policy rollback (`.legacy`):** `PredictionDecision.Policy.localCurrent()` returns `.legacy` unless `KEYBOOP_PREDICTION_POLICY_MODE` (or local `UserDefaults`, never synced via `AppSettings`) is explicitly set. Exact 0.6.2 behavior (`23 / 38` dictionary shows) confirmed.
- **Independent component disable switches:** Confirmed in code & `HarnessTests` / `PredictionRanker` tests:
  - Morphology off: `KEYBOOP_PREDICTION_ENABLE_MORPHOLOGY=0` or missing/corrupt `morphology_ru_v1.json` → `.unavailable` fallback (zero impact on typing or remaining signals).
  - Utility gating off: `KEYBOOP_PREDICTION_ENABLE_UTILITY=0`.
  - Weighted next-word off / missing: falls back cleanly to `next_words.json`.
  - Full rollback: unset `KEYBOOP_PREDICTION_POLICY_MODE` or set `legacy` → zero model/ranker/morphology overhead, zero deletion of weights, personal dictionary, history, or usage stats.
- **Zero user text in diagnostics/logs:** Audited `PredictionRanker.swift`, `RussianMorphology.swift`, `PredictionDecision.swift`, and `PredictionUsage.swift` — zero logging of typed text, prompts, app/site names, field IDs, or hashes (`PredictionUsage.swift` logs only numeric `NSError.code`).

### 3.3 Isolated Fresh Test App Build Verification

Built in an isolated temporary source copy via `KEYBOOP_BUILD_FRESH=1 KEYBOOP_SIGN_ID=- bash build-app.sh` (zero artifacts in git working tree; `/Applications/Keyboop.app` completely untouched):

- **Isolated test bundle path:** `/private/tmp/keyboop-build.I9ST8YJK/Keyboop.app`
- **Bundle identifier:** `ru.keyboop.app.dev` (TCC/Accessibility isolated from production `ru.keyboop.app`; `SUFeedURL` and Spotlight keys stripped)
- **Code signature:** Ad-hoc (`-`), `codesign --verify --deep --strict` **valid on disk** & satisfies Designated Requirement
- **`./script/check-app-bundle.sh /private/tmp/keyboop-build.I9ST8YJK/Keyboop.app arm64`:** **PASS (`EXIT 0`)**
- **`lipo -info`:** `arm64` (`LSMinimumSystemVersionByArchitecture: arm64 = 14.0, x86_64 = 13.0`; `x86_64` universal slice was not built because `vendor/transcribe.cpp/install-x86` is not prebuilt locally — flagged as an unverified environment below)
- **Verified bundled resources:**
  - `Contents/Resources/next_words_weighted.json` — SHA-256 `0b1f5dc00faa3eb849ede8990c21b29ecbb71ff614cdf6f531be1846605eb032` (exact match)
  - `Contents/Resources/morphology_ru_v1.json` — SHA-256 `eccb2d762581406d7b6a146ee676fb47747076326d5386647511b7a7e715d46c` (exact match)
  - `Contents/Resources/THIRD_PARTY.md` — includes verified notices for `next_words_weighted.json` and `morphology_ru_v1.json`; **0** mentions of RUTO or unadmitted models
- **Excluded eval datasets:** `find` verified **0** files matching `*holdout*`, `*calibration*`, `*datasets*`, or `dev.json` inside the `.app` bundle.

---

## 4. Evidence Tier D — Real Mac Editor Check & Honest Live Pilot Boundary

### 4.1 What Was Verified Automatically on This Mac

- Read-only inspection of installed editor bundles on this Mac:
  - **Present:** `/System/Applications/TextEdit.app`, `/Applications/Telegram.app`, `/Applications/Google Chrome.app`
  - **Absent:** `/Applications/Codex.app` (not installed at `/Applications/Codex.app`)
- Synthetic editor/field parity verified automatically via `./script/test-input-safety.sh` (138 checks), `./Tests/WordCompletion/run.sh`, `./Tests/BrowserContext/run.sh`, `./Tests/GapPrediction/run.sh`, `./Tests/PredictionModes/run.sh`, and `DisplayStabilizer` tests (caret movement, right-text, type-ahead trimming, late-response non-replacement, Tab/Esc/Ctrl-Z undo, Chrome private/stale-tab isolation).

### 4.2 Interactive Live Mac Pilot — Explicitly Pending (Not Fabricated)

Interactive GUI typing in TextEdit, Telegram, Chrome, and Codex requires a live desktop user session with macOS Accessibility (TCC) explicitly granted to `/private/tmp/keyboop-build.I9ST8YJK/Keyboop.app` (`ru.keyboop.app.dev`) so the agent never hijacks live desktop windows or alters production `/Applications/Keyboop.app` permissions.

**Therefore, the following remain UNVERIFIED and are required before flipping Keyboop's default policy from `.legacy` to `.unifiedRanker`:**

1. **Interactive A–B / B–A live editor pilot** (plus no-prediction control) in TextEdit, Telegram, Chrome (and Codex where installed) on comparable RU, EN, and RU/EN tasks, checking line wrap, scrolling, mid-response typing, word/phrase acceptance, next-key continuation, and rapid undo (`⌘Z`).
2. **Minimum live telemetry gate (`implementation-plan.md` §4.4):** ≥ **500 latency-instrumented impressions per period** per language (`tools/benchmark-prediction --usage`), positive baseline, ≥ **+15%** growth in live `net_keys_per_100` and RU `net_savings_per_1000_chars` (without task-time regression), rapid-undo delta ≤ **+1 pp**, `p95_key_to_show_ms` delta ≤ **+10%**, and **0** cross-field/prefix-corruption/hidden-Tab/forbid violations.
3. **Intel `x86_64` (macOS 13) universal build & runtime verification** once `vendor/transcribe.cpp/install-x86` is compiled.
4. **Optional `Qwen3-1.7B-Base` sealed-holdout run** (32–64 GiB Apple Silicon tier) using the command in Section 1.5.

### 4.3 How to Launch the Isolated Pilot Build Locally (Zero Impact on Production Keyboop)

```bash
# 1. Grant Accessibility to ru.keyboop.app.dev in System Settings when prompted (does not affect /Applications/Keyboop.app).
# 2. Period A (0.6.2 legacy control):
open /private/tmp/keyboop-build.I9ST8YJK/Keyboop.app
# 3. Period B (Stage 4 unifiedRanker + calibrated Qwen3-0.6B-Base; start a new measurement period in "Польза подсказок"):
KEYBOOP_PREDICTION_POLICY_MODE=unifiedRanker open /private/tmp/keyboop-build.I9ST8YJK/Keyboop.app
# 4. Export anonymized aggregate comparison:
tools/benchmark-prediction --usage
```
