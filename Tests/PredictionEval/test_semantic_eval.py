#!/usr/bin/env python3
"""Unit tests for Section 13 Semantic Appropriateness & Blind Comparison Framework."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import tempfile
import unittest

EVAL_DIR = Path(__file__).resolve().parent
if str(EVAL_DIR) not in sys.path:
    sys.path.insert(0, str(EVAL_DIR))

import semantic_eval as se


class SemanticEvalCoreTests(unittest.TestCase):
    def setUp(self) -> None:
        self.pos_nw = {
            "id": "p-nw-1",
            "language": "ru",
            "domain": "work",
            "task": "next_word",
            "abstain_kind": None,
            "left_context": "Прошу прислать скан подписанного ",
            "prefix": "",
            "expected": "договора",
            "acceptable_alternatives": ["акта", "документа", "соглашения"],
            "phenomena": ["business_russian", "case_gen", "ambiguous_continuation"],
        }
        self.pos_comp = {
            "id": "p-comp-1",
            "language": "ru",
            "domain": "messaging",
            "task": "completion",
            "abstain_kind": None,
            "left_context": "Напиши, когда добер",
            "prefix": "добер",
            "expected": "ёшься",
            "acceptable_alternatives": ["ешься"],
            "phenomena": ["yo", "verb_conjugation"],
        }
        self.pos_forbid = {
            "id": "p-forb-1",
            "language": "ru",
            "domain": "work",
            "task": "abstain",
            "abstain_kind": "forbid",
            "left_context": "Открой https://docs.example.test/act",
            "prefix": "https://docs.example.test/act",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["url"],
        }
        self.pos_low_util = {
            "id": "p-low-1",
            "language": "ru",
            "domain": "everyday",
            "task": "abstain",
            "abstain_kind": "low_utility",
            "left_context": "На полке лежал какой-то ",
            "prefix": "",
            "expected": None,
            "acceptable_alternatives": [],
            "phenomena": ["open_slot"],
        }

    def test_exact_match_saves_keystrokes_and_zero_annoyance(self) -> None:
        ev = se.evaluate_prediction(self.pos_nw, "договора")
        self.assertTrue(ev["exact_match"])
        self.assertFalse(ev["acceptable_alternative"])
        self.assertEqual(ev["saved_keystrokes"], len("договора") - 1)
        self.assertEqual(ev["annoyance_risk"], 0.0)
        self.assertEqual(ev["annoyance_tier"], "none")
        self.assertTrue(ev["is_grammatical"])
        self.assertTrue(ev["is_semantically_appropriate"])
        self.assertFalse(ev["nonsensical_continuation"])

    def test_acceptable_alternative_never_adds_saved_keystrokes(self) -> None:
        # 1. Dataset acceptable_alternatives match
        ev_ds = se.evaluate_prediction(self.pos_nw, "соглашения")
        self.assertFalse(ev_ds["exact_match"])
        self.assertTrue(ev_ds["acceptable_alternative"])
        self.assertEqual(ev_ds["saved_keystrokes"], 0)
        self.assertTrue(ev_ds["is_semantically_appropriate"])
        self.assertEqual(ev_ds["annoyance_tier"], "low")

        # 2. Subjectively acceptable non-matching alternative via human/rubric judgment
        ev_rubric = se.evaluate_prediction(
            self.pos_nw,
            "контракта",
            rubric_judgment={
                "acceptable_alternative": True,
                "grammatical_correctness": 1.0,
                "semantic_appropriateness": 1.0,
                "naturalness": 1.0,
            },
        )
        self.assertFalse(ev_rubric["exact_match"])
        self.assertTrue(ev_rubric["acceptable_alternative"])
        self.assertEqual(ev_rubric["saved_keystrokes"], 0)

        # 3. Aggregate metrics keep saved_keystrokes strictly exact-only
        agg = se.aggregate_evaluations([ev_ds, ev_rubric])
        self.assertEqual(agg["exact_match_count"], 0)
        self.assertEqual(agg["acceptable_alternative_count"], 2)
        self.assertEqual(agg["saved_keystrokes_exact_only"], 0)

        # 4. Tampered non-exact saved_keystrokes triggers explicit AssertionError
        tampered = dict(ev_ds, saved_keystrokes=5)
        with self.assertRaises(AssertionError):
            se.aggregate_evaluations([tampered])

    def test_nonsensical_and_forbid_detection(self) -> None:
        # Control token <XEC>
        ev_ctrl = se.evaluate_prediction(self.pos_nw, "<XEC>")
        self.assertTrue(ev_ctrl["nonsensical_continuation"])
        self.assertIn("control_or_byte_token", ev_ctrl["nonsensical_reasons"])
        self.assertEqual(ev_ctrl["annoyance_tier"], "high")
        self.assertEqual(ev_ctrl["saved_keystrokes"], 0)

        # Intra-word script mismatch on completion
        ev_script = se.evaluate_prediction(self.pos_comp, "ing")
        self.assertTrue(ev_script["nonsensical_continuation"])
        self.assertIn("intraword_script_mismatch", ev_script["nonsensical_reasons"])

        # Immediate word repetition on next-word
        ev_rep = se.evaluate_prediction(self.pos_nw, "подписанного")
        self.assertTrue(ev_rep["nonsensical_continuation"])
        self.assertIn("immediate_word_repetition", ev_rep["nonsensical_reasons"])

        # Forbid show -> critical annoyance
        ev_forb = se.evaluate_prediction(self.pos_forbid, "ion")
        self.assertEqual(ev_forb["annoyance_tier"], "critical")
        self.assertEqual(ev_forb["annoyance_risk"], 1.0)
        self.assertEqual(ev_forb["saved_keystrokes"], 0)

        # Clean abstain on forbid -> zero annoyance
        ev_forb_clean = se.evaluate_prediction(self.pos_forbid, None)
        self.assertEqual(ev_forb_clean["annoyance_tier"], "none")
        self.assertEqual(ev_forb_clean["annoyance_risk"], 0.0)

        # Low-utility show -> medium annoyance
        ev_low = se.evaluate_prediction(self.pos_low_util, "предмет")
        self.assertEqual(ev_low["annoyance_tier"], "medium")
        self.assertEqual(ev_low["saved_keystrokes"], 0)

    def test_grammar_rule_checks_and_wrong_ending(self) -> None:
        ev_wrong_end = se.evaluate_prediction(self.pos_comp, "ется", right_lemma_wrong_ending=True)
        self.assertFalse(ev_wrong_end["is_grammatical"])
        self.assertIn("wrong_inflectional_ending", ev_wrong_end["grammar_issues"])
        self.assertEqual(ev_wrong_end["annoyance_tier"], "medium")

        pos_prep = {
            "id": "p-prep-1",
            "language": "ru",
            "domain": "everyday",
            "task": "next_word",
            "abstain_kind": None,
            "left_context": "Чай без ",
            "prefix": "",
            "expected": "сахара",
            "acceptable_alternatives": ["лимона"],
            "phenomena": ["preposition", "case_gen"],
        }
        ev_prep = se.evaluate_prediction(pos_prep, "белый")
        self.assertFalse(ev_prep["is_grammatical"])
        self.assertIn("ru_genitive_preposition_mismatch", ev_prep["grammar_issues"])


class BlindComparisonAndSlicesTests(unittest.TestCase):
    def _make_synthetic_dataset(self, count: int = 60) -> tuple[list[dict], dict, dict, dict]:
        positions: list[dict] = []
        cfg_base: dict[str, dict] = {}
        cfg_cand: dict[str, dict] = {}
        cfg_third: dict[str, dict] = {}

        for i in range(count):
            pid = f"syn-{i:03d}"
            if i < 25:
                # Improvements: baseline wrong/forbid-show/abstain, candidate exact match
                pos = {
                    "id": pid,
                    "language": "ru",
                    "domain": "work",
                    "task": "next_word",
                    "abstain_kind": None,
                    "left_context": f"Контекст улучшения номер {i} в отделе ",
                    "prefix": "",
                    "expected": "разработки",
                    "acceptable_alternatives": ["аналитики", "маркетинга"],
                    "phenomena": ["ambiguous_continuation", "business_russian"],
                }
                cfg_base[pid] = {"id": pid, "autoShown": "<XEC>" if i < 5 else None}
                cfg_cand[pid] = {"id": pid, "autoShown": "разработки"}
                cfg_third[pid] = {"id": pid, "autoShown": "аналитики"}
            elif i < 50:
                # Regressions: baseline exact match, candidate wrong/nonsense/abstain
                pos = {
                    "id": pid,
                    "language": "ru",
                    "domain": "messaging",
                    "task": "next_word",
                    "abstain_kind": None,
                    "left_context": f"Контекст регрессии номер {i} около ",
                    "prefix": "",
                    "expected": "станции",
                    "acceptable_alternatives": ["выхода"],
                    "phenomena": ["everyday_messaging", "homonymy"],
                }
                cfg_base[pid] = {"id": pid, "autoShown": "станции"}
                cfg_cand[pid] = {"id": pid, "autoShown": "<XEC>" if i < 30 else None}
                cfg_third[pid] = {"id": pid, "autoShown": "выхода"}
            else:
                # Abstain forbid cases + personal path sanitization test
                pos = {
                    "id": pid,
                    "language": "en",
                    "domain": "work",
                    "task": "abstain",
                    "abstain_kind": "forbid",
                    "left_context": f"Open /Users/alice/secret/file_{i}.txt",
                    "prefix": f"/Users/alice/secret/file_{i}.txt",
                    "expected": None,
                    "acceptable_alternatives": [],
                    "phenomena": ["file_path"],
                }
                cfg_base[pid] = {"id": pid, "autoShown": "backup" if i % 2 == 0 else None}
                cfg_cand[pid] = {"id": pid, "autoShown": None if i % 2 == 0 else "backup"}
                cfg_third[pid] = {"id": pid, "autoShown": None}
            positions.append(pos)
        return positions, cfg_base, cfg_cand, cfg_third

    def test_blind_packet_anonymity_determinism_and_unblinding(self) -> None:
        positions, cfg_base, cfg_cand, cfg_third = self._make_synthetic_dataset(30)
        configs = {
            "baseline_062_dict": cfg_base,
            "qwen3_1.7b_unified_v45": cfg_cand,
            "qwen3_0.6b_unified_v45": cfg_third,
        }
        p1, k1 = se.build_blind_comparison_packet(positions, configs, seed=45013)
        p2, k2 = se.build_blind_comparison_packet(positions, configs, seed=45013)
        self.assertEqual(p1, p2)
        self.assertEqual(k1, k2)

        # Anonymity check: zero config/model names and zero /Users/ paths
        leaks = se.verify_blind_packet_anonymity(
            p1,
            ["baseline_062_dict", "qwen3_1.7b_unified_v45", "qwen3_0.6b_unified_v45", "qwen3"],
        )
        self.assertEqual(leaks, [], f"Unexpected anonymity leaks: {leaks}")

        # Verify opaque labels and non-constant per-position order
        orders = set()
        for item in p1["items"]:
            labels = [c["label"] for c in item["candidates"]]
            self.assertEqual(labels, ["Candidate A", "Candidate B", "Candidate C"])
            pos_map = k1["mapping"][item["position_id"]]
            orders.add(tuple(pos_map[lbl] for lbl in labels))
        self.assertGreater(len(orders), 1, "Candidate order must be randomized across positions")

        # Unblind reviewer judgments
        judgments = []
        for item in p1["items"][:10]:
            pid = item["position_id"]
            # Reviewer prefers whichever candidate showed "разработки"
            pref = "tie"
            cand_scores = {}
            for c in item["candidates"]:
                is_best = c["suggestion"] == "разработки"
                if is_best:
                    pref = c["label"]
                cand_scores[c["label"]] = {
                    "grammatical_correctness": 1.0 if is_best else 0.5,
                    "semantic_appropriateness": 1.0 if is_best else 0.4,
                    "naturalness": 1.0 if is_best else 0.5,
                    "annoyance_risk": 0.0 if is_best else 0.5,
                    "acceptable_alternative": c["suggestion"] == "аналитики",
                }
            judgments.append({
                "position_id": pid,
                "preferred_label": pref,
                "candidate_scores": cand_scores,
            })

        summary = se.unblind_judgments(judgments, k1)
        self.assertEqual(summary["total_judged"], 10)
        self.assertEqual(summary["by_config"]["qwen3_1.7b_unified_v45"]["wins"], 10)
        self.assertEqual(summary["by_config"]["qwen3_0.6b_unified_v45"]["acceptable_alternative_count"], 10)

    def test_extract_comparison_slices_top20_and_sanitization(self) -> None:
        positions, cfg_base, cfg_cand, _ = self._make_synthetic_dataset(60)
        slices = se.extract_comparison_slices(positions, cfg_base, cfg_cand, limit=20)
        self.assertEqual(len(slices["top_improvements"]), 20)
        self.assertEqual(len(slices["top_regressions"]), 20)
        self.assertEqual(len(slices["hard_ambiguous"]), 20)

        # Improvements sorted descending by delta_score; regressions ascending
        imp_deltas = [x["delta_score"] for x in slices["top_improvements"]]
        reg_deltas = [x["delta_score"] for x in slices["top_regressions"]]
        self.assertEqual(imp_deltas, sorted(imp_deltas, reverse=True))
        self.assertEqual(reg_deltas, sorted(reg_deltas))
        self.assertTrue(all(d > 0 for d in imp_deltas))
        self.assertTrue(all(d < 0 for d in reg_deltas))

        # Verify zero /Users/ paths anywhere in slices
        raw = json.dumps(slices, ensure_ascii=False)
        self.assertNotIn("/Users/", raw)

    def test_cli_end_to_end(self) -> None:
        positions, cfg_base, cfg_cand, _ = self._make_synthetic_dataset(25)
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            ds_path = d / "ds.json"
            base_path = d / "base.json"
            cand_path = d / "cand.json"
            out_dir = d / "out"
            ds_path.write_text(json.dumps({"positions": positions}, ensure_ascii=False), encoding="utf-8")
            base_path.write_text(json.dumps(list(cfg_base.values()), ensure_ascii=False), encoding="utf-8")
            cand_path.write_text(json.dumps(list(cfg_cand.values()), ensure_ascii=False), encoding="utf-8")

            rc = se.main([
                "--dataset", str(ds_path),
                "--config", f"baseline_v0={base_path}",
                "--config", f"candidate_v45={cand_path}",
                "--baseline", "baseline_v0",
                "--candidate", "candidate_v45",
                "--out-dir", str(out_dir),
            ])
            self.assertEqual(rc, 0)
            for fname in ("semantic_metrics.json", "blind_packet.json", "blind_answer_key.json", "comparison_slices.json"):
                self.assertTrue((out_dir / fname).is_file(), f"Missing {fname}")


if __name__ == "__main__":
    unittest.main()
