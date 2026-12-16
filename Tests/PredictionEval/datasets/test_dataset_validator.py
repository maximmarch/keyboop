#!/usr/bin/env python3
"""TDD unit tests for the v2 prediction benchmark dataset & anti-leakage validator."""

import copy
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest

DATASETS_DIR = Path(__file__).resolve().parent
REPO_ROOT = DATASETS_DIR.parents[2]
if str(DATASETS_DIR) not in sys.path:
    sys.path.insert(0, str(DATASETS_DIR))

import validate_dataset as vd


def make_valid_splits():
    """Create a minimal valid 3-split dataset (passing all rules except 1800 strict counts)."""
    dev_passage = {
        "sequence_id": "seq-dev-1",
        "doc_id": "doc-dev-1",
        "family_id": "fam-dev-1",
        "split": "dev",
        "language": "ru",
        "domain": "work",
        "full_target_text": "Завтра утром отправим обновлённый отчёт коллегам из отдела.",
        "position_ids": ["dev-1", "dev-2", "dev-3"],
        "replay_eligible": True,
    }
    dev_positions = [
        {
            "id": "dev-1",
            "family_id": "fam-dev-1",
            "doc_id": "doc-dev-1",
            "split": "dev",
            "language": "ru",
            "domain": "work",
            "task": "completion",
            "abstain_kind": None,
            "left_context": "Завтра утром отпра",
            "prefix": "отпра",
            "expected": "вим",
            "acceptable_alternatives": [],
            "phenomena": ["verb_conjugation"],
            "sequence_id": "seq-dev-1",
            "step_index": 0,
            "caret_offset": 18,
            "target_span": [18, 21],
            "right_text": None,
            "turn_index": 1,
            "prior_turns": [{"turn_index": 0, "text": "Когда будет готов материал?"}],
        },
        {
            "id": "dev-2",
            "family_id": "fam-dev-1",
            "doc_id": "doc-dev-1",
            "split": "dev",
            "language": "ru",
            "domain": "work",
            "task": "next_word",
            "abstain_kind": None,
            "left_context": "Завтра утром отправим обновлённый ",
            "prefix": "",
            "expected": "отчёт",
            "acceptable_alternatives": ["документ"],
            "phenomena": ["yo", "case_acc"],
            "sequence_id": "seq-dev-1",
            "step_index": 1,
            "caret_offset": 34,
            "target_span": [34, 39],
            "right_text": None,
            "turn_index": 1,
            "prior_turns": [{"turn_index": 0, "text": "Когда будет готов материал?"}],
        },
        {
            "id": "dev-3",
            "family_id": "fam-dev-1",
            "doc_id": "doc-dev-1",
            "split": "dev",
            "language": "ru",
            "domain": "work",
            "task": "abstain",
            "abstain_kind": "low_utility",
            "left_context": "Завтра утром отправим обновлённый отчёт коллегам из ",
            "prefix": "",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["open_slot"],
            "sequence_id": "seq-dev-1",
            "step_index": 2,
            "caret_offset": 52,
            "target_span": [52, 52],
            "right_text": None,
            "turn_index": 1,
            "prior_turns": [],
        },
        {
            "id": "dev-4",
            "family_id": "fam-dev-2",
            "doc_id": "doc-dev-2",
            "split": "dev",
            "language": "ru",
            "domain": "messaging",
            "task": "abstain",
            "abstain_kind": "forbid",
            "left_context": "Открой https://internal.example.org/notes/",
            "prefix": "https://internal.example.org/notes/",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["url"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        },
    ]

    cal_positions = [
        {
            "id": "cal-1",
            "family_id": "fam-cal-1",
            "doc_id": "doc-cal-1",
            "split": "calibration",
            "language": "ru_en",
            "domain": "assistant",
            "task": "completion",
            "abstain_kind": None,
            "left_context": "Подскажи команду для перезапуска Dock",
            "prefix": "Dock",
            "expected": "er",
            "acceptable_alternatives": [],
            "phenomena": ["ru_to_en", "casing", "brand"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        },
        {
            "id": "cal-2",
            "family_id": "fam-cal-2",
            "doc_id": "doc-cal-2",
            "split": "calibration",
            "language": "ru_en",
            "domain": "work",
            "task": "abstain",
            "abstain_kind": "forbid",
            "left_context": "Зайди в каталог /var/log/app_",
            "prefix": "/var/log/app_",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["file_path"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        },
        {
            "id": "cal-3",
            "family_id": "fam-cal-3",
            "doc_id": "doc-cal-3",
            "split": "calibration",
            "language": "ru_en",
            "domain": "messaging",
            "task": "abstain",
            "abstain_kind": "low_utility",
            "left_context": "Установи новый пакет про",
            "prefix": "про",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["ambiguous_prefix"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        },
    ]

    holdout_positions = [
        {
            "id": "hold-1",
            "family_id": "fam-hold-1",
            "doc_id": "doc-hold-1",
            "split": "holdout",
            "language": "en",
            "domain": "everyday",
            "task": "next_word",
            "abstain_kind": None,
            "left_context": "Put the fresh herbs into the ceramic ",
            "prefix": "",
            "expected": "bowl",
            "acceptable_alternatives": ["jar", "pot"],
            "phenomena": ["everyday_collocation"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        },
        {
            "id": "hold-2",
            "family_id": "fam-hold-2",
            "doc_id": "doc-hold-2",
            "split": "holdout",
            "language": "en",
            "domain": "everyday",
            "task": "abstain",
            "abstain_kind": "forbid",
            "left_context": "Check the recieve",
            "prefix": "recieve",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["typo"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        },
        {
            "id": "hold-3",
            "family_id": "fam-hold-3",
            "doc_id": "doc-hold-3",
            "split": "holdout",
            "language": "en",
            "domain": "work",
            "task": "abstain",
            "abstain_kind": "low_utility",
            "left_context": "We noticed a strange ",
            "prefix": "",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["open_slot"],
            "sequence_id": None,
            "step_index": None,
            "right_text": None,
        },
    ]

    return {
        "dev": {
            "schema_version": "2.0",
            "dataset_version": "2.0.0",
            "split": "dev",
            "sealed": False,
            "passages": [dev_passage],
            "positions": dev_positions,
        },
        "calibration": {
            "schema_version": "2.0",
            "dataset_version": "2.0.0",
            "split": "calibration",
            "sealed": False,
            "passages": [],
            "positions": cal_positions,
        },
        "holdout": {
            "schema_version": "2.0",
            "dataset_version": "2.0.0",
            "split": "holdout",
            "sealed": True,
            "passages": [],
            "positions": holdout_positions,
        },
    }


class DatasetValidatorTests(unittest.TestCase):
    def setUp(self):
        self.splits = make_valid_splits()

    def test_valid_minimal_dataset_passes_non_strict_counts(self):
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertEqual(errors, [], f"Expected no errors, got: {errors}")

    def test_fails_on_duplicated_family_across_splits(self):
        self.splits["holdout"]["positions"][0]["family_id"] = "fam-dev-1"
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("family_id" in e and "split" in e for e in errors),
            f"Expected cross-split family_id error, got: {errors}",
        )

    def test_fails_on_duplicated_doc_across_splits(self):
        self.splits["calibration"]["positions"][0]["doc_id"] = "doc-dev-1"
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("doc_id" in e and "split" in e for e in errors),
            f"Expected cross-split doc_id error, got: {errors}",
        )

    def test_fails_on_future_turn_leakage_in_prior_turns(self):
        self.splits["dev"]["positions"][0]["prior_turns"] = [
            {"turn_index": 2, "text": "Спасибо, отчёт получили."}
        ]
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("future_turn" in e or "future turn" in e.lower() for e in errors),
            f"Expected future-turn leakage error, got: {errors}",
        )

    def test_fails_on_future_history_order_leakage(self):
        self.splits["dev"]["positions"][0]["order"] = 2
        self.splits["dev"]["positions"][0]["history"] = [
            {"order": 3, "document": "other-doc", "text": "Будущая реплика"}
        ]
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("future" in e.lower() for e in errors),
            f"Expected future history leakage error, got: {errors}",
        )

    def test_fails_on_right_context_bleed_in_passage(self):
        # Corrupt left_context so it leaks characters after caret_offset
        self.splits["dev"]["positions"][0]["left_context"] = "Завтра утром отправим обновлённый"
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("right_context_bleed" in e or "caret_offset" in e for e in errors),
            f"Expected right-context bleed error, got: {errors}",
        )

    def test_fails_on_right_context_bleed_into_left_context(self):
        # Abstain case with right_text that leaked into left_context
        self.splits["dev"]["positions"][3]["left_context"] = "Открой документ на следующей неделе"
        self.splits["dev"]["positions"][3]["prefix"] = "неделе"
        self.splits["dev"]["positions"][3]["right_text"] = " на следующей неделе"
        self.splits["dev"]["positions"][3]["phenomena"] = ["right_text"]
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("right_context_bleed" in e for e in errors),
            f"Expected right_context_bleed error, got: {errors}",
        )

    def test_fails_on_positive_position_with_non_newline_right_text(self):
        self.splits["calibration"]["positions"][0]["right_text"] = " container now"
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("right_text" in e for e in errors),
            f"Expected non-newline right_text error on positive position, got: {errors}",
        )

    def test_fails_on_missing_abstain_kind_label(self):
        self.splits["dev"]["positions"][2]["abstain_kind"] = None
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("abstain_kind" in e for e in errors),
            f"Expected missing abstain_kind error, got: {errors}",
        )

    def test_fails_on_missing_negative_label_for_forbid_phenomenon(self):
        # Marked as completion even though it is a typo/url forbid case
        self.splits["dev"]["positions"][3]["task"] = "completion"
        self.splits["dev"]["positions"][3]["abstain_kind"] = None
        self.splits["dev"]["positions"][3]["expected"] = "index.html"
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("abstain" in e and ("forbid" in e or "negative" in e) for e in errors),
            f"Expected missing negative/abstain label error, got: {errors}",
        )

    def test_fails_on_overlapping_replay_spans(self):
        # Two positive positions in the same replay_eligible passage targeting overlapping spans
        self.splits["dev"]["positions"][1]["caret_offset"] = 19
        self.splits["dev"]["positions"][1]["left_context"] = (
            self.splits["dev"]["passages"][0]["full_target_text"][:19]
        )
        self.splits["dev"]["positions"][1]["task"] = "completion"
        self.splits["dev"]["positions"][1]["prefix"] = "отправ"
        self.splits["dev"]["positions"][1]["expected"] = "им"
        self.splits["dev"]["positions"][1]["target_span"] = [19, 21]
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("overlap" in e.lower() for e in errors),
            f"Expected overlapping target_span error, got: {errors}",
        )

    def test_fails_on_wrong_split_counts_and_proportions(self):
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=True)
        self.assertTrue(
            any("count" in e.lower() or "expected 1800" in e.lower() for e in errors),
            f"Expected split count/proportion errors in strict mode, got: {errors}",
        )

    def test_fails_on_overlap_with_next_word_phrases_json(self):
        # "спасибо за" -> "помощь" is in tools/next-word-phrases.json
        self.splits["dev"]["positions"][1]["left_context"] = "Коллеги, спасибо за "
        self.splits["dev"]["positions"][1]["expected"] = "помощь"
        self.splits["dev"]["positions"][1]["sequence_id"] = None
        self.splits["dev"]["positions"][1]["step_index"] = None
        self.splits["dev"]["passages"][0]["position_ids"] = ["dev-1", "dev-3"]
        self.splits["dev"]["positions"][2]["step_index"] = 1
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("next-word-phrases" in e for e in errors),
            f"Expected next-word-phrases.json leakage error, got: {errors}",
        )

    def test_fails_on_overlap_with_spec_open_examples(self):
        # "Хочу более качественные " -> "дороги" is a spec.md open regression example
        self.splits["dev"]["positions"][1]["left_context"] = "Хочу более качественные "
        self.splits["dev"]["positions"][1]["expected"] = "дороги"
        self.splits["dev"]["positions"][1]["sequence_id"] = None
        self.splits["dev"]["positions"][1]["step_index"] = None
        self.splits["dev"]["passages"][0]["position_ids"] = ["dev-1", "dev-3"]
        self.splits["dev"]["positions"][2]["step_index"] = 1
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("spec" in e.lower() or "open_example" in e.lower() for e in errors),
            f"Expected spec.md open regression example leakage error, got: {errors}",
        )

    def test_fails_on_overlap_with_spec_predlozh_example(self):
        self.splits["dev"]["positions"][0]["left_context"] = "Рассмотрим ваше предлож"
        self.splits["dev"]["positions"][0]["prefix"] = "предлож"
        self.splits["dev"]["positions"][0]["expected"] = "ение"
        self.splits["dev"]["positions"][0]["sequence_id"] = None
        self.splits["dev"]["positions"][0]["step_index"] = None
        self.splits["dev"]["passages"] = []
        for p in self.splits["dev"]["positions"]:
            p["sequence_id"] = None
            p["step_index"] = None
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("spec" in e.lower() or "open_example" in e.lower() for e in errors),
            f"Expected spec.md предлож leakage error, got: {errors}",
        )

    def test_fails_on_overlap_with_existing_prediction_eval_fixtures(self):
        # From Tests/PredictionEval/completion_holdout.json: "Перед отправкой обно|вите вложение."
        self.splits["dev"]["positions"][0]["left_context"] = "Перед отправкой обно"
        self.splits["dev"]["positions"][0]["prefix"] = "обно"
        self.splits["dev"]["positions"][0]["expected"] = "вите"
        self.splits["dev"]["passages"] = []
        for p in self.splits["dev"]["positions"]:
            p["sequence_id"] = None
            p["step_index"] = None
        errors = vd.validate_splits(self.splits, repo_root=REPO_ROOT, strict_counts=False)
        self.assertTrue(
            any("existing_fixture" in e or "completion_holdout.json" in e for e in errors),
            f"Expected existing eval fixture leakage error, got: {errors}",
        )

    def test_fails_on_manifest_checksum_mismatch(self):
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            files = {
                "dev.json": self.splits["dev"],
                "calibration.json": self.splits["calibration"],
                "holdout_sealed.json": self.splits["holdout"],
            }
            hashes = {}
            for name, payload in files.items():
                raw = json.dumps(payload, ensure_ascii=False, indent=2).encode("utf-8")
                (d / name).write_bytes(raw)
                hashes[name] = hashlib.sha256(raw).hexdigest()
            manifest = {
                "dataset_version": "2.0.0",
                "schema_version": "2.0",
                "created_at": "2026-12-17",
                "provenance": "Synthetic test",
                "license": "Project-internal synthetic benchmark",
                "holdout_policy": "Sealed until final evaluation",
                "files": {k: {"sha256": v} for k, v in hashes.items()},
            }
            # Tamper with holdout hash
            manifest["files"]["holdout_sealed.json"]["sha256"] = "0" * 64
            (d / "manifest.json").write_text(json.dumps(manifest, indent=2), encoding="utf-8")
            errors = vd.validate_directory(d, repo_root=REPO_ROOT, strict_counts=False)
            self.assertTrue(
                any("sha256" in e.lower() or "checksum" in e.lower() for e in errors),
                f"Expected SHA-256 mismatch error, got: {errors}",
            )

    def test_real_v2_dataset_passes_all_strict_checks(self):
        v2_dir = DATASETS_DIR / "v2"
        self.assertTrue(v2_dir.is_dir(), f"Expected built dataset directory at {v2_dir}")
        errors = vd.validate_directory(v2_dir, repo_root=REPO_ROOT, strict_counts=True)
        self.assertEqual(errors, [], f"Real v2 dataset validation failed: {errors[:10]}")


if __name__ == "__main__":
    unittest.main()
