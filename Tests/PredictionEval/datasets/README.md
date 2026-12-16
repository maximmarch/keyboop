# Keyboop v2 Independent Prediction Benchmark (Task 1.3)

This directory contains the freshly authored, synthetic **1,800-position** evaluation benchmark (`v2/`), deterministic builder (`build_dataset.py`), anti-leakage validator (`validate_dataset.py`), and validator unit test suite (`test_dataset_validator.py`).

## Sealing & Anti-Leakage Policy

- **`v2/holdout_sealed.json` is strictly sealed** prior to Stage 2–3 parameter/threshold tuning. Do not open, inspect, or iterate on `holdout_sealed.json` during development or calibration.
- All dataset texts are freshly authored synthetic original realistic passages and contrast families — zero personal user messages, zero user history, and zero inclusion in app bundle resources (`Sources/Keyboop/Resources/`).
- Zero overlap with `tools/next-word-phrases.json`, existing `Tests/PredictionEval/` regression fixtures, `Sources/Keyboop/Resources/prediction_benchmark.json`, or the open regression examples in `plans/prediction-quality/spec.md`.

## Split & Task Breakdown

| Split | File | RU (c / nw / abs) | RU/EN (c / nw / abs) | EN (c / nw / abs) | Total | Coherent Passages |
|---|---|---:|---:|---:|---:|---:|
| `dev` | `v2/dev.json` | 600 (240 / 240 / 120) | 150 (60 / 60 / 30) | 150 (60 / 60 / 30) | **900** | 116 |
| `calibration` | `v2/calibration.json` | 300 (120 / 120 / 60) | 75 (30 / 30 / 15) | 75 (30 / 30 / 15) | **450** | 58 |
| `holdout` (sealed) | `v2/holdout_sealed.json` | 300 (120 / 120 / 60) | 75 (30 / 30 / 15) | 75 (30 / 30 / 15) | **450** | 58 |
| **Total** | | **1,200** | **300** | **300** | **1,800** | **232** |

- RU is split evenly across 4 domains (`messaging`, `assistant`, `work`, `everyday`): 300 total each (150 dev / 75 calibration / 75 holdout; 120 completion / 120 next-word / 60 abstain).
- Every `family_id`, `doc_id`, and `sequence_id` is strictly isolated within a single split.
- All 232 coherent passages (`1,160` positions) include `full_target_text`, strictly monotonic `caret_offset`, and non-overlapping `target_span` intervals so Task 1.4 can run sequential replay and compute net savings per 1,000 characters without double-counting overlapping prefixes.
- All 360 abstain positions distinguish `abstain_kind`: `"forbid"` (hard prohibition — even model query is forbidden) vs `"low_utility"` (penalize auto-show while manual trigger may be allowed).

## Verification Commands

```bash
# Run TDD validator tests (proves failure on all leakage/malformation cases + validates real v2/)
python3 -m unittest -v Tests/PredictionEval/datasets/test_dataset_validator.py

# Run standalone validator CLI against v2/
python3 Tests/PredictionEval/datasets/validate_dataset.py Tests/PredictionEval/datasets/v2

# Verify SHA-256 checksums
(cd Tests/PredictionEval/datasets/v2 && shasum -a 256 -c SHA256SUMS)

# Rebuild deterministically from corpus sources and re-validate
python3 Tests/PredictionEval/datasets/build_dataset.py
```
