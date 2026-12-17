# Stage 4.5 — Ordered Execution Plan (Waves 1–3, Sections 1–20)

- **Date:** 2026-12-17
- **Branch:** `codex/prediction-quality-4-5` (Base `026e999`)
- **Spec:** [stage4.5-spec.md](stage4.5-spec.md)
- **Tracker & Baseline Passport:** [stage4.5-progress.md](stage4.5-progress.md)
- **Engineering Discipline:** Strict TDD (failing test -> minimal implementation -> green) on every behavioral change; independent QA review by `@verifier2` before every merge; zero modifications to sealed holdout datasets once frozen; zero personal paths or user data in repo.

---

## Dependency Graph

```mermaid
flowchart TD
  W1A["Wave 1: Sec 1 Docs & Passport (docs45)"]
  W1B["Wave 1: Sec 2, 3, 4, 14 P0 Runtime & Isolation (p0-runtime)"]
  W1C["Wave 1: Sec 11 RUTO Deep Audit (ruto-deep)"]
  W1D["Wave 1: Sec 12, 13 Holdout v3 & Semantic Eval (holdout-v3)"]
  V1["Verifier Gate 1 (verifier2)"]

  W2A["Wave 2: Sec 5 Harness Parity & Real Logprobs"]
  W2B["Wave 2: Sec 6, 7, 8, 10 RU/EN Calibration & 12 Diagnostics"]
  W2C["Wave 2: Sec 9 Multi-Model Comparison (0.6B vs 1.7B vs 0.8B)"]
  V2["Verifier Gate 2 (verifier2)"]

  W3A["Wave 3: Sec 15 Code & Threshold Freeze"]
  W3B["Wave 3: Sec 16 v2 Sealed Regression + Sec 17 v3 One-Shot Eval"]
  W3C["Wave 3: Sec 18 Blind Semantic Eval"]
  W3D["Wave 3: Sec 19 Isolated Build & CI + Sec 20 Final Report & Pilot Handoff"]

  W1A --> V1
  W1B --> V1
  W1C --> V1
  W1D --> V1
  V1 --> W2A
  W2A --> W2B
  W2A --> W2C
  W2B --> V2
  W2C --> V2
  V2 --> W3A
  W3A --> W3B
  W3B --> W3C
  W3C --> W3D
```

---

## Wave 1 — Foundation, P0 Runtime Fixes, RUTO Audit & Independent Holdout v3

| Section | Title | Owner | Key Deliverables & Files | Gate / Verification |
|---|---|---|---|---|
| **1** | Independent Review Verification, Spec/Plan & Fresh Baseline Passport | `docs45` | `plans/prediction-quality/stage4.5-{spec,plan,progress}.md`; read-only verification of all 5 review claims with `file:line`; live `026e999` reproduction of `--dictionary`, `--pipeline`, `--v2-eval` (`dev`/`cal`) + SHA-256 passport | Verified by `verifier2`; zero Swift/Python edits |
| **2** | P0 — Unified Confidence Profile Resolution | `p0-runtime` | `PredictiveLocalModel.swift`, `WordCompletion.swift`: single `ConfidenceProfileResolver(modelID, policyMode, task, language)` preserving `.legacy`, applying calibrated thresholds in experimental modes (`Qwen3-0.6B-Base`, `Qwen3-1.7B-Base`, conservative unknown fallback), wired across all paths | Integration tests proving live `WordCompletion` applies calibrated thresholds in experimental mode and legacy thresholds in `.legacy` |
| **3** | P0 — Eliminate Fake `0.78` Probability & Wire Real Token Logprobs | `p0-runtime` | `PredictiveLocalModel.swift`, `PredictionRanker.swift`, `WordCompletion.swift`: remove all hardcoded `0.78`; propagate real `meanLogProb`, `lengthNormalizedProb`, `firstContentTokenProb`, `minTokenProb`, `tokenCount` into `ModelScore`; abstain when logprobs missing/invalid | `grep` confirms 0 fake `0.78` in runtime; TDD tests prove distinct logprobs yield distinct ranks and weak model never beats strong dict |
| **4** | P0 — Privacy Boundaries (`isManagedBuiltInLocalServer`) & 0-Query Forbid Gate | `p0-runtime` | `PredictionRuntime.swift`, `PredictionDecision.swift`, `WordCompletion.swift`, `SystemWordRecognizer.swift`, `Engine.swift`: explicit managed-server identity (never trusting arbitrary `localhost`); custom servers strictly locked to 0.6.2 boundaries; audit & fix all 11 OOV/typo/fused-word `forbid` items | Mock-server request counter tests proving **0 shows AND 0 model queries** on every true `forbid` case and zero expanded queries to custom servers |
| **11** | Deep Root-Cause Investigation of RUTO 65M (`Q8_0` & `F16`) | `ruto-deep` | `Tests/PredictionRuntime/ruto_deep_audit.py`, `plans/prediction-quality/stage4.5-ruto.md`: complete GGUF v2 metadata dump, live raw token-ID prompting vs string prompting, BOS/unconstrained/GBNF experiments on `Q8_0` and `F16`, license status re-check | Strictly separates proven causes, unconfirmed hypotheses, license limits, and reproducible metrics |
| **12** | New Independent Sealed Holdout v3 (`>= 1,050` Positions) | `holdout-v3` | `Tests/PredictionEval/datasets/v3_holdout/{build_holdout_v3.py,validate_holdout_v3.py,test_holdout_v3.py,holdout_v3_sealed.json,manifest.json,SHA256SUMS}`: `1,050–1,200` independent positions, `>= 100` long passages (`>= 15,000` chars), zero exact/paraphrase leaks vs v2 `dev`/`cal`/`holdout_sealed`, `next-word-phrases.json`, `spec.md`, and 12 diagnostic phrases | `test_holdout_v3.py`, `validate_holdout_v3.py`, `shasum -a 256 -c SHA256SUMS` all PASS |
| **13** | Semantic Appropriateness & Blind A/B/N Comparison Framework | `holdout-v3` | `Tests/PredictionEval/{semantic_eval.py,test_semantic_eval.py}`: separates exact match, grammar, semantic appropriateness, naturalness, acceptable alternative, nonsense, annoyance; anonymized blind A/B/N packets; enforces non-matching alternatives NEVER add to saved keystrokes; auto-extracts top-20 improvements/regressions/hard cases | `test_semantic_eval.py` PASS |
| **14** | P1 — Fix `ExperimentProfile.current` & True Dev/Prod Isolation | `p0-runtime` | `PredictionUsage.swift`, `PersonalPredictionStore.swift`, `PersonalDictionary.swift`, `PredictionRuntime.swift`, `AppSettings.swift`, `Engine.swift`, `build-app.sh`: dynamic `ExperimentProfile.current`, per-1k-char denominator & stability metrics, `Keyboop-Dev` `Application Support` isolation for `ru.keyboop.app.dev`, dual event-tap conflict guard | `PredictionUsage`, `PersonalPrediction`, `PredictionSync`, `test-input-safety.sh` PASS; zero writes to production `Application Support/Keyboop/` |

---

## Wave 2 — Harness Parity, Russian/EN Calibration & Multi-Model Evaluation (Dev/Cal Only)

> **Strict Rule:** `holdout_sealed.json` (v2) and `holdout_v3_sealed.json` (v3) are **NOT opened** during Wave 2. All debugging, feature tuning, and threshold calibration happen strictly on `v2/dev.json`, `v2/calibration.json`, and open diagnostic cases.

| Section | Title | Dependencies | Key Deliverables & Scope | Gate / Verification |
|---|---|---|---|---|
| **5** | P0 — Evaluation Harness Parity & Real Logprobs | Wave 1 (`p0-runtime` merged) | `Sources/Keyboop/PredictionComparison.swift`, `Tests/PredictionEval/{main.swift,run_sealed_holdout_4_4.py,run_harness_tests.sh}`: remove hardcoded `0.78`; wire real logprobs & unified `ConfidenceProfileResolver`; route `TypingSessionSimulator` (`120ms`) and `V2SequentialReplay` (`ideal`) through `PredictionRanker` + `DisplayStabilizer`; compute `top3` **after** model reranking (`Top-1 ⊆ Top-3`) | `run_harness_tests.sh` & `pipeline_test.py` assert `Top-1 ⊆ Top-3` and runtime–simulator parity |
| **6** | Russian Completion & Next-Word Error Analysis | Section 5 | Diagnose why Stage 4.4 RU completion wrong shows rose (`38 -> 62`) and RU next-word coverage remained low; inspect morphology + utility weights on `dev.json` without hardcoded wordlists | Documented error taxonomy + general algorithmic fixes |
| **7** | Real-Logprob Calibration & Utility Tuning | Sections 5, 6 | Re-fit real-logprob `ModelScore` calibration and `PredictionRanker` utility weights on `calibration.json` (cross-checked on `dev.json`) for `Qwen3-0.6B-Base` and `Qwen3-1.7B-Base` | Improves RU `Net/1k` while reducing RU completion wrong shows and keeping low-utility shows bounded |
| **8** | 12 Diagnostic Russian Phrases & Open Regression Check | Sections 6, 7 | Verify general algorithmic behavior on the 12 open diagnostic Russian phrases (and `spec.md` regressions) without phrase blacklists or leakage into `holdout_v3_sealed.json` | All diagnostic expectations documented transparently (wins & remaining gaps) |
| **9** | Multi-Model Comparison (`0.6B` vs `1.7B` vs `0.8B` + Rescoring Audit) | Sections 5, 7 | Fair ABBA live M4 Pro comparison on `dev`/`calibration` with fixed harness parity (`Qwen3-0.6B-Base`, `Qwen3-1.7B-Base`, `Qwen3.5-0.8B-Base`, plus RUTO outcome from Section 11) | Complete latency/RSS/quality matrix with identical server flags |
| **10** | Language-Specific Routing & EN / RU-EN Regression Fix | Sections 7, 9 | Resolve EN `120ms` (`-4.3%`) and dict-only (`-7.4%`) regressions via clean per-language routing / utility calibration (no EN degradation) | `dev`/`calibration` confirm zero EN or RU/EN regression |

---

## Wave 3 — Freeze, Sealed Holdouts (v2 + v3), Blind Semantic Eval & Final Handoff

| Section | Title | Dependencies | Key Deliverables & Scope | Gate / Verification |
|---|---|---|---|---|
| **15** | Code, Weights & Threshold Freeze (`stage4.5-ranker-locked`) | Wave 2 verified by `verifier2` | Freeze `Sources/Keyboop/*.swift` and resources; run full pre-holdout TDD & safety suite (`ci-core.sh`, `test-input-safety.sh`, `pipeline_test.py`, `run_harness_tests.sh`, `PredictionRanker`, `RussianMorphology`) | All suites exit 0; zero code edits allowed during Sections 16–18 |
| **16** | v2 `holdout_sealed.json` Regression Re-Evaluation | Section 15 | Re-run v2 `holdout_sealed.json` with fixed harness parity (including `Qwen3-0.6B-Base` and `Qwen3-1.7B-Base`, `ideal` & `120ms` separate, 2,000-resample family-clustered 95% CIs) to measure exact delta vs Stage 4.4's flawed harness | Reproducible JSON/TSV artifacts + side-by-side comparison vs Stage 4.4 |
| **17** | One-Shot Sealed Evaluation on New `holdout_v3_sealed.json` | Sections 12, 15 | Single clean execution on `Tests/PredictionEval/datasets/v3_holdout/holdout_v3_sealed.json` (`>= 1,050` positions, `>= 100` passages), `ideal` and `120ms` strictly separated, 2,000-resample family-clustered 95% CIs, **0 forbid shows & 0 forbid model queries** | One-shot run only; zero post-hoc tuning |
| **18** | Blind A/B/N Semantic Evaluation & Error-Slice Audit | Sections 13, 17 | Run `semantic_eval.py` on v3 outputs: anonymized blind comparison packets, grammatical/semantic/annoyance breakdown, top-20 improvements, top-20 regressions, 20 hard/ambiguous cases (zero personal text) | Non-matching alternatives strictly excluded from saved keystrokes |
| **19** | Isolated Dev/Experimental `.app` Build & Full Verification | Section 15 | Fresh isolated build (`KEYBOOP_BUILD_FRESH=1`), verify `ru.keyboop.app.dev` + `Keyboop-Dev` `Application Support` isolation, `codesign --verify --deep --strict`, `check-app-bundle.sh`, `arm64` + `x86_64` typecheck, exact `23/38` `.legacy` rollback, 0 test datasets in bundle | All automated checks PASS; `/Applications/Keyboop.app` untouched |
| **20** | Final Stage 4.5 Report, Docs & Live Mac Pilot Protocol | Sections 16–19 | `plans/prediction-quality/stage4.5-final.md`, updated `stage4.5-progress.md`, `Tests/PredictionEval/README.md`, `THIRD_PARTY.md` (if needed). Default mode remains `.legacy` until interactive live Mac pilot confirms `>= 500` timed impressions/period | Verified by `verifier2`; clean commit by coordinator |
