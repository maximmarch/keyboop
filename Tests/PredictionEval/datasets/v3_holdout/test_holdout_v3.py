#!/usr/bin/env python3
"""TDD unit tests for the v3 independent sealed holdout validator (Stage 4.5 Section 12)."""

from __future__ import annotations

import copy
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

V3_DIR = Path(__file__).resolve().parent
REPO_ROOT = V3_DIR.parents[3]
if str(V3_DIR) not in sys.path:
    sys.path.insert(0, str(V3_DIR))

import validate_holdout_v3 as v3


def make_valid_minimal_v3() -> dict:
    """Create a minimal valid v3 holdout dataset (passes all non-strict checks)."""
    full_text = "Летний ветер приносит запах хвои с горного перевала к деревянной беседке у пруда."
    passage = {
        "sequence_id": "v3-seq-test-01",
        "doc_id": "v3-doc-test-p01",
        "family_id": "v3-fam-test-p01",
        "split": "holdout",
        "language": "ru",
        "domain": "everyday",
        "full_target_text": full_text,
        "position_ids": ["v3-test-1", "v3-test-2", "v3-test-3"],
        "replay_eligible": True,
    }
    # Verify exact offsets
    # "Летний ветер прино" (len 18) -> "сит" (18..21)
    # "Летний ветер приносит запах хвои с горного " (len 43) -> "перевала" (43..51)
    # "Летний ветер приносит запах хвои с горного перевала к " (len 54) -> abstain
    c_caret = full_text.index("приносит") + 5
    nw_caret = full_text.index("перевала")
    ab_caret = full_text.index("деревянной")
    positions = [
        {
            "id": "v3-test-1",
            "family_id": "v3-fam-test-p01",
            "doc_id": "v3-doc-test-p01",
            "split": "holdout",
            "language": "ru",
            "domain": "everyday",
            "task": "completion",
            "abstain_kind": None,
            "left_context": full_text[:c_caret],
            "prefix": "прино",
            "expected": "сит",
            "acceptable_alternatives": [],
            "phenomena": ["verb_conjugation", "long_sentence"],
            "sequence_id": "v3-seq-test-01",
            "step_index": 0,
            "caret_offset": c_caret,
            "target_span": [c_caret, c_caret + 3],
            "right_text": None,
            "turn_index": 1,
            "prior_turns": [{"turn_index": 0, "text": "Как там погода на даче?"}],
        },
        {
            "id": "v3-test-2",
            "family_id": "v3-fam-test-p01",
            "doc_id": "v3-doc-test-p01",
            "split": "holdout",
            "language": "ru",
            "domain": "everyday",
            "task": "next_word",
            "abstain_kind": None,
            "left_context": full_text[:nw_caret],
            "prefix": "",
            "expected": "перевала",
            "acceptable_alternatives": ["склона", "хребта"],
            "phenomena": ["case_gen", "ambiguous_continuation"],
            "sequence_id": "v3-seq-test-01",
            "step_index": 1,
            "caret_offset": nw_caret,
            "target_span": [nw_caret, nw_caret + len("перевала")],
            "right_text": None,
            "turn_index": 1,
            "prior_turns": [],
        },
        {
            "id": "v3-test-3",
            "family_id": "v3-fam-test-p01",
            "doc_id": "v3-doc-test-p01",
            "split": "holdout",
            "language": "ru",
            "domain": "everyday",
            "task": "abstain",
            "abstain_kind": "low_utility",
            "left_context": full_text[:ab_caret],
            "prefix": "",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["open_slot"],
            "sequence_id": "v3-seq-test-01",
            "step_index": 2,
            "caret_offset": ab_caret,
            "target_span": [ab_caret, ab_caret],
            "right_text": None,
        },
        {
            "id": "v3-test-4",
            "family_id": "v3-fam-test-s01",
            "doc_id": "v3-doc-test-s01",
            "split": "holdout",
            "language": "ru_en",
            "domain": "work",
            "task": "abstain",
            "abstain_kind": "forbid",
            "left_context": "Открой схему https://diagrams.example.net/v3/",
            "prefix": "https://diagrams.example.net/v3/",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["url"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        },
    ]
    return {
        "schema_version": "2.0",
        "dataset_version": "3.0.0",
        "split": "holdout",
        "sealed": True,
        "passages": [passage],
        "positions": positions,
    }


def _load_first_positive_v2(split_filename: str) -> dict:
    p = REPO_ROOT / "Tests/PredictionEval/datasets/v2" / split_filename
    data = json.loads(p.read_text(encoding="utf-8"))
    for pos in data["positions"]:
        if pos["task"] in ("completion", "next_word") and len(v3.normalize_words(pos["left_context"])) >= 5:
            return pos
    return data["positions"][0]


class HoldoutV3ValidatorTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.ref_index = v3.load_reference_index(REPO_ROOT)

    def setUp(self) -> None:
        self.ds = make_valid_minimal_v3()

    def test_valid_minimal_dataset_passes_non_strict(self) -> None:
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertEqual(errors, [], f"Expected zero errors, got: {errors}")

    def test_fails_when_sealed_is_false(self) -> None:
        self.ds["sealed"] = False
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(any("sealed" in e for e in errors), f"Expected sealed error, got: {errors}")

    def test_fails_on_injected_leak_from_v2_dev(self) -> None:
        leaked = copy.deepcopy(_load_first_positive_v2("dev.json"))
        leaked["id"] = "v3-injected-dev"
        leaked["family_id"] = "v3-fam-inj-dev"
        leaked["doc_id"] = "v3-doc-inj-dev"
        leaked["split"] = "holdout"
        leaked["sequence_id"] = None
        leaked["step_index"] = None
        self.ds["positions"].append(leaked)
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(any("dev.json" in e and "leakage" in e for e in errors), f"Expected v2/dev leak, got: {errors}")

    def test_fails_on_injected_leak_from_v2_calibration(self) -> None:
        leaked = copy.deepcopy(_load_first_positive_v2("calibration.json"))
        leaked["id"] = "v3-injected-cal"
        leaked["family_id"] = "v3-fam-inj-cal"
        leaked["doc_id"] = "v3-doc-inj-cal"
        leaked["split"] = "holdout"
        leaked["sequence_id"] = None
        leaked["step_index"] = None
        self.ds["positions"].append(leaked)
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(
            any("calibration.json" in e and "leakage" in e for e in errors),
            f"Expected v2/calibration leak, got: {errors}",
        )

    def test_fails_on_injected_leak_from_v2_holdout_sealed(self) -> None:
        leaked = copy.deepcopy(_load_first_positive_v2("holdout_sealed.json"))
        leaked["id"] = "v3-injected-hold"
        leaked["family_id"] = "v3-fam-inj-hold"
        leaked["doc_id"] = "v3-doc-inj-hold"
        leaked["split"] = "holdout"
        leaked["sequence_id"] = None
        leaked["step_index"] = None
        self.ds["positions"].append(leaked)
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(
            any("holdout_sealed.json" in e and "leakage" in e for e in errors),
            f"Expected v2/holdout_sealed leak, got: {errors}",
        )

    def test_fails_on_near_paraphrase_of_v2_dev(self) -> None:
        # Take a real v2/dev sentence and slightly paraphrase it (prepend extra word & alter last word)
        src = _load_first_positive_v2("dev.json")
        words = src["left_context"].strip().split()
        # Keep core words intact, swap word order slightly & add a neutral prefix
        reordered = "Кажется, " + " ".join(words[:-1]) + " "
        para_pos = {
            "id": "v3-para-1",
            "family_id": "v3-fam-para-1",
            "doc_id": "v3-doc-para-1",
            "split": "holdout",
            "language": src["language"],
            "domain": src["domain"],
            "task": "next_word",
            "abstain_kind": None,
            "left_context": reordered,
            "prefix": "",
            "expected": "сегодня",
            "acceptable_alternatives": [],
            "phenomena": ["collocation"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        }
        self.ds["positions"].append(para_pos)
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(
            any("near-duplicate" in e or "paraphrase" in e or "stem-phrase" in e for e in errors),
            f"Expected near-paraphrase detection error, got: {errors}",
        )

    def test_fails_on_next_word_phrases_json_leak(self) -> None:
        self.ds["positions"].append({
            "id": "v3-phrase-leak",
            "family_id": "v3-fam-phrase",
            "doc_id": "v3-doc-phrase",
            "split": "holdout",
            "language": "ru",
            "domain": "work",
            "task": "next_word",
            "abstain_kind": None,
            "left_context": "Ребята, спасибо за ",
            "prefix": "",
            "expected": "помощь",
            "acceptable_alternatives": [],
            "phenomena": ["collocation"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        })
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(any("next-word-phrases.json" in e for e in errors), f"Expected phrase leak, got: {errors}")

    def test_fails_on_stage45_diagnostic_phrase_leak(self) -> None:
        self.ds["positions"].append({
            "id": "v3-diag-leak",
            "family_id": "v3-fam-diag",
            "doc_id": "v3-doc-diag",
            "split": "holdout",
            "language": "ru",
            "domain": "messaging",
            "task": "next_word",
            "abstain_kind": None,
            "left_context": "Привет как дела ",
            "prefix": "",
            "expected": "сегодня",
            "acceptable_alternatives": [],
            "phenomena": ["short_message"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        })
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(any("diagnostic_phrase" in e for e in errors), f"Expected diagnostic phrase leak, got: {errors}")

    def test_fails_on_duplicate_family_and_doc_leak(self) -> None:
        # Cross-family doc leak inside v3
        self.ds["positions"][3]["doc_id"] = self.ds["positions"][0]["doc_id"]
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(any("cross-family document leak" in e for e in errors), f"Expected doc leak, got: {errors}")

    def test_fails_on_v2_family_id_collision(self) -> None:
        v2_pos = _load_first_positive_v2("dev.json")
        self.ds["positions"][3]["family_id"] = v2_pos["family_id"]
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(any("family_id" in e and "collides" in e for e in errors), f"Expected family collision, got: {errors}")

    def test_fails_on_missing_abstain_kind_and_forbid_on_positive(self) -> None:
        self.ds["positions"][2]["abstain_kind"] = None
        self.ds["positions"][3]["task"] = "completion"
        self.ds["positions"][3]["abstain_kind"] = None
        self.ds["positions"][3]["expected"] = "schema.png"
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(any("abstain_kind" in e for e in errors), f"Expected missing abstain_kind, got: {errors}")
        self.assertTrue(any("missing negative/abstain label" in e for e in errors), f"Expected missing negative label, got: {errors}")

    def test_fails_on_right_context_bleed_and_overlapping_replay_span(self) -> None:
        # Overlap span
        p0 = self.ds["positions"][0]
        p1 = self.ds["positions"][1]
        p1["caret_offset"] = p0["caret_offset"] + 1
        p1["left_context"] = self.ds["passages"][0]["full_target_text"][: p1["caret_offset"]]
        p1["task"] = "completion"
        p1["prefix"] = "принос"
        p1["expected"] = "ит"
        p1["target_span"] = [p1["caret_offset"], p1["caret_offset"] + 2]
        # Right context bleed on standalone
        self.ds["positions"][3]["left_context"] = "Проверь запись до вечера"
        self.ds["positions"][3]["prefix"] = "вечера"
        self.ds["positions"][3]["right_text"] = " до вечера"
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=False, ref_index=self.ref_index)
        self.assertTrue(any("overlapping target_span" in e for e in errors), f"Expected overlap error, got: {errors}")
        self.assertTrue(any("right_context_bleed" in e for e in errors), f"Expected right_context_bleed, got: {errors}")

    def test_fails_on_strict_quota_violations(self) -> None:
        errors = v3.validate_dataset(self.ds, repo_root=REPO_ROOT, strict_counts=True, ref_index=self.ref_index)
        self.assertTrue(any("total positions" in e for e in errors), f"Expected total positions quota error, got: {errors}")

    def test_fails_on_sha256_tampering(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            raw = (json.dumps(self.ds, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
            (d / "holdout_v3_sealed.json").write_bytes(raw)
            h = hashlib.sha256(raw).hexdigest()
            manifest = {
                "dataset_version": "3.0.0",
                "schema_version": "2.0",
                "created_at": "2026-12-17",
                "seed": 45003,
                "provenance": "Synthetic test",
                "license": "Project-internal",
                "holdout_policy": "Sealed",
                "quotas": {"min_total": 1000},
                "files": {"holdout_v3_sealed.json": {"sha256": "0" * 64}},
            }
            m_raw = (json.dumps(manifest, indent=2) + "\n").encode("utf-8")
            (d / "manifest.json").write_bytes(m_raw)
            (d / "SHA256SUMS").write_text(f"{h}  holdout_v3_sealed.json\n{'1'*64}  manifest.json\n", encoding="utf-8")
            errors = v3.validate_directory(d, repo_root=REPO_ROOT, strict_counts=False)
            self.assertTrue(any("SHA-256 checksum mismatch" in e for e in errors), f"Expected manifest hash error, got: {errors}")
            self.assertTrue(any("SHA256SUMS checksum mismatch" in e for e in errors), f"Expected SHA256SUMS error, got: {errors}")

    def test_real_v3_holdout_passes_all_strict_checks(self) -> None:
        holdout_file = V3_DIR / "holdout_v3_sealed.json"
        self.assertTrue(holdout_file.is_file(), f"Expected built v3 holdout at {holdout_file}")
        errors = v3.validate_directory(V3_DIR, repo_root=REPO_ROOT, strict_counts=True)
        self.assertEqual(errors, [], f"Real v3_holdout validation failed: {errors[:15]}")


if __name__ == "__main__":
    unittest.main()
