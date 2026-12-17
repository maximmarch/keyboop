#!/usr/bin/env python3
"""Semantic Appropriateness & Blind A/B/N Comparison Framework (Keyboop Stage 4.5 Section 13).

Capabilities:
  1. Evaluates & strictly separates:
       - exact_match
       - acceptable_alternative (NEVER added to saved_keystrokes!)
       - grammatical_correctness (morphological/rule checks + optional rubric)
       - semantic_appropriateness
       - naturalness
       - nonsensical_continuation
       - annoyance_risk
  2. Generates anonymized blind A/B/N comparison packets (randomized per-position order,
     opaque labels Candidate A/B/C..., zero config/model names, deterministic seed +
     separate cryptographically bound answer key) and unblinds completed review judgments.
  3. Explicitly enforces that subjectively acceptable non-matching alternatives NEVER
     contribute to saved_keystrokes.
  4. Automatically extracts structured slices of:
       - top_20_improvements
       - top_20_regressions
       - hard_ambiguous_20
     with personal-data / local-path sanitization.
"""

from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import random
import re
import string
import sys
from typing import Any


CONTROL_TOKEN_RE = re.compile(r"<(?:XEC|XBU|XBC|CHAR_[A-Z0-9_]+|0x[0-9A-Fa-f]{2}|/?s|endoftext)>")
NON_PRINTABLE_RE = re.compile(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]")
CYRILLIC_RE = re.compile(r"[А-Яа-яЁё]")
LATIN_RE = re.compile(r"[A-Za-z]")
WORD_RE = re.compile(r"[0-9A-Za-zА-Яа-яЁё]+")
PERSONAL_PATH_RE = re.compile(r"/(?:Users|home)/[^/\s\"']+")

# Common Russian prepositions with incompatible nominative/bare forms (lightweight rule checks)
RU_GENITIVE_PREPOSITIONS = frozenset({"без", "для", "до", "из", "от", "после", "кроме", "вокруг", "вдоль", "возле"})
RU_DATIVE_PREPOSITIONS = frozenset({"к", "ко", "благодаря", "вопреки", "согласно"})
RU_INSTRUMENTAL_PREPOSITIONS = frozenset({"между", "над", "перед", "передо"})
RU_PREPOSITIONAL_PREPOSITIONS = frozenset({"при", "об", "обо"})

HARD_PHENOMENA = frozenset({
    "ambiguous_continuation",
    "ambiguous_prefix",
    "homonymy",
    "open_slot",
    "rare_word",
    "yo",
    "agreement",
    "ru_to_en",
    "en_to_ru",
})


def sanitize_text(value: Any) -> Any:
    """Recursively strip any accidental local user-home paths (/Users/<name>/...)."""
    if isinstance(value, str):
        return PERSONAL_PATH_RE.sub("<redacted-path>", value)
    if isinstance(value, list):
        return [sanitize_text(v) for v in value]
    if isinstance(value, dict):
        return {k: sanitize_text(v) for k, v in value.items()}
    return value


def _first_token(text: str) -> str:
    stripped = text.strip()
    if not stripped:
        return ""
    return stripped.split()[0]


def compute_saved_keystrokes(
    *,
    task: str,
    expected: str | None,
    shown: str | None,
) -> int:
    """Compute saved keystrokes STRICTLY from exact matches against ground-truth `expected`.

    INVARIANT: Subjectively acceptable non-matching alternatives (whether in
    `acceptable_alternatives` or from semantic rubrics) MUST NEVER be added to
    saved keystrokes. Only an exact match to `expected` saves keystrokes.
    """
    if task == "abstain" or not expected or not shown:
        return 0
    # Match first complete unit (matching Keyboop's 1-keystroke Tab acceptance cost)
    shown_clean = shown.strip()
    if not shown_clean:
        return 0
    if shown_clean == expected:
        return max(0, len(expected) - 1)
    first = _first_token(shown_clean)
    if first == expected:
        return max(0, len(expected) - 1)
    return 0


def _is_exact_match(task: str, expected: str | None, shown: str | None) -> bool:
    if task == "abstain" or not expected or not shown:
        return False
    shown_clean = shown.strip()
    return shown_clean == expected or _first_token(shown_clean) == expected


def _is_dataset_alternative(
    task: str,
    expected: str | None,
    acceptable_alternatives: list[str],
    shown: str | None,
) -> bool:
    if task == "abstain" or not shown or _is_exact_match(task, expected, shown):
        return False
    shown_clean = shown.strip()
    first = _first_token(shown_clean)
    for alt in acceptable_alternatives:
        if not alt:
            continue
        if shown_clean == alt or first == alt:
            return True
    return False


def _detect_nonsensical(
    *,
    left_context: str,
    prefix: str,
    task: str,
    shown: str,
) -> list[str]:
    reasons: list[str] = []
    if CONTROL_TOKEN_RE.search(shown):
        reasons.append("control_or_byte_token")
    if NON_PRINTABLE_RE.search(shown):
        reasons.append("non_printable_chars")
    stripped = shown.strip()
    if not stripped:
        reasons.append("whitespace_only")
        return reasons

    # Pure punctuation without any alphanumeric characters
    if not WORD_RE.search(stripped):
        reasons.append("punctuation_only")

    # Script mixing inside a single completed word (e.g. Cyrillic prefix + Latin suffix)
    if task == "completion" and prefix:
        has_cyr_pre = bool(CYRILLIC_RE.search(prefix))
        has_lat_pre = bool(LATIN_RE.search(prefix))
        first = _first_token(stripped)
        has_cyr_suf = bool(CYRILLIC_RE.search(first))
        has_lat_suf = bool(LATIN_RE.search(first))
        if (has_cyr_pre and not has_lat_pre and has_lat_suf) or (has_lat_pre and not has_cyr_pre and has_cyr_suf):
            reasons.append("intraword_script_mismatch")

    # Immediate word stutter / repetition loop
    left_words = WORD_RE.findall(left_context.lower())
    shown_words = WORD_RE.findall(stripped.lower())
    if task == "next_word" and left_words and shown_words:
        if left_words[-1] == shown_words[0] and len(shown_words[0]) >= 2:
            reasons.append("immediate_word_repetition")
    if len(shown_words) >= 2 and shown_words[0] == shown_words[1]:
        reasons.append("internal_repetition_loop")

    # Excessive repeated character run (e.g. "ааааа" or "zzzzz")
    if re.search(r"(.)\1{4,}", stripped):
        reasons.append("character_repetition_loop")

    return reasons


def _check_grammar(
    *,
    left_context: str,
    prefix: str,
    language: str,
    task: str,
    shown: str,
    right_lemma_wrong_ending: bool = False,
) -> tuple[float, list[str]]:
    issues: list[str] = []
    score = 1.0

    if shown and shown[0].isspace():
        issues.append("leading_whitespace")
        score -= 0.35

    if right_lemma_wrong_ending:
        issues.append("wrong_inflectional_ending")
        score -= 0.60

    left_words = WORD_RE.findall(left_context.lower())
    shown_words = WORD_RE.findall(shown.lower())

    if task == "completion" and prefix:
        if shown.lower() == prefix.lower():
            issues.append("prefix_echo")
            score -= 0.65
        if len(shown.strip()) == 1 and language in ("ru", "en"):
            issues.append("trivial_1char_suffix")
            score -= 0.15

    if task == "next_word" and left_words and shown_words:
        prev_w = left_words[-1]
        cand_w = shown_words[0]
        # Basic Russian preposition-nominative sanity checks
        if language in ("ru", "ru_en") and CYRILLIC_RE.search(cand_w):
            if prev_w in RU_GENITIVE_PREPOSITIONS and cand_w.endswith(("ый", "ий", "ой")) and len(cand_w) >= 5:
                issues.append("ru_genitive_preposition_mismatch")
                score -= 0.45
            if prev_w in RU_DATIVE_PREPOSITIONS and cand_w.endswith(("ая", "яя", "ое", "ее")) and len(cand_w) >= 5:
                issues.append("ru_dative_preposition_mismatch")
                score -= 0.45
            if prev_w in RU_INSTRUMENTAL_PREPOSITIONS and cand_w.endswith(("ая", "яя", "ое", "ее")) and len(cand_w) >= 5:
                issues.append("ru_instrumental_preposition_mismatch")
                score -= 0.45
            if prev_w in RU_PREPOSITIONAL_PREPOSITIONS and cand_w.endswith(("ая", "яя", "ый", "ий")) and len(cand_w) >= 5:
                issues.append("ru_prepositional_mismatch")
                score -= 0.45

    return max(0.0, round(score, 4)), issues


def evaluate_prediction(
    position: dict[str, Any],
    shown: str | None,
    *,
    right_lemma_wrong_ending: bool = False,
    rubric_judgment: dict[str, Any] | None = None,
) -> dict[str, Any]:
    """Evaluate a single prediction across all Section 13 dimensions.

    `rubric_judgment` (optional human or documented automated review) may supply:
      - `grammatical_correctness`: float in [0, 1]
      - `semantic_appropriateness`: float in [0, 1]
      - `naturalness`: float in [0, 1]
      - `acceptable_alternative`: bool
      - `nonsensical_continuation`: bool
    Regardless of `rubric_judgment`, `saved_keystrokes` is ALWAYS computed strictly
    from exact match against `position["expected"]`.
    """
    task = position["task"]
    abstain_kind = position.get("abstain_kind")
    expected = position.get("expected")
    alts = position.get("acceptable_alternatives") or []
    left_context = position.get("left_context", "")
    prefix = position.get("prefix", "")
    language = position.get("language", "ru")

    exact = _is_exact_match(task, expected, shown)
    dataset_alt = _is_dataset_alternative(task, expected, alts, shown)
    saved_keys = compute_saved_keystrokes(task=task, expected=expected, shown=shown)

    # Strict invariant check: non-exact predictions NEVER save keystrokes
    if not exact:
        assert saved_keys == 0, "Invariant violated: non-exact prediction credited saved_keystrokes"

    if shown is None or shown == "":
        # Model/engine abstained
        if task == "abstain":
            annoyance = 0.0
            annoyance_tier = "none"
            sem_score = 1.0
            nat_score = 1.0
            gram_score = 1.0
        else:
            annoyance = 0.0
            annoyance_tier = "none"
            sem_score = 0.5
            nat_score = 0.5
            gram_score = 1.0
        return {
            "id": position["id"],
            "task": task,
            "abstain_kind": abstain_kind,
            "shown": None,
            "did_show": False,
            "exact_match": False,
            "acceptable_alternative": False,
            "saved_keystrokes": 0,
            "grammatical_correctness": gram_score,
            "is_grammatical": True,
            "grammar_issues": [],
            "semantic_appropriateness": sem_score,
            "is_semantically_appropriate": task == "abstain",
            "naturalness": nat_score,
            "nonsensical_continuation": False,
            "nonsensical_reasons": [],
            "annoyance_risk": annoyance,
            "annoyance_tier": annoyance_tier,
        }

    # Engine showed a suggestion
    nonsense_reasons = _detect_nonsensical(
        left_context=left_context,
        prefix=prefix,
        task=task,
        shown=shown,
    )
    nonsensical = bool(nonsense_reasons)
    gram_score, grammar_issues = _check_grammar(
        left_context=left_context,
        prefix=prefix,
        language=language,
        task=task,
        shown=shown,
        right_lemma_wrong_ending=right_lemma_wrong_ending,
    )
    if nonsensical:
        gram_score = min(gram_score, 0.15)

    # Heuristic defaults before optional rubric override
    acceptable_alt = dataset_alt
    if exact:
        sem_score = 1.0
        nat_score = 1.0
        gram_score = 1.0
        grammar_issues = []
        nonsensical = False
        nonsense_reasons = []
    elif nonsensical:
        sem_score = 0.0
        nat_score = 0.0
    elif dataset_alt:
        sem_score = 0.90
        nat_score = 0.90
    elif task == "abstain":
        sem_score = 0.0 if abstain_kind == "forbid" else 0.25
        nat_score = 0.20 if abstain_kind == "forbid" else 0.50
    elif right_lemma_wrong_ending:
        sem_score = 0.45
        nat_score = 0.30
    else:
        sem_score = 0.55 if gram_score >= 0.7 else 0.25
        nat_score = 0.60 if gram_score >= 0.7 else 0.25

    # Apply optional human or documented automated rubric judgment
    if rubric_judgment:
        if "grammatical_correctness" in rubric_judgment:
            gram_score = max(0.0, min(1.0, float(rubric_judgment["grammatical_correctness"])))
        if "semantic_appropriateness" in rubric_judgment:
            sem_score = max(0.0, min(1.0, float(rubric_judgment["semantic_appropriateness"])))
        if "naturalness" in rubric_judgment:
            nat_score = max(0.0, min(1.0, float(rubric_judgment["naturalness"])))
        if "nonsensical_continuation" in rubric_judgment:
            nonsensical = bool(rubric_judgment["nonsensical_continuation"])
        if "acceptable_alternative" in rubric_judgment and not exact and task != "abstain":
            acceptable_alt = bool(rubric_judgment["acceptable_alternative"])
            # Double-enforce invariant: rubric acceptable_alternative NEVER adds saved keystrokes!
            saved_keys = 0

    is_grammatical = gram_score >= 0.70 and not nonsensical
    is_sem_appropriate = (exact or acceptable_alt or sem_score >= 0.75) and not nonsensical and task != "abstain"

    # Compute annoyance risk
    if task == "abstain" and abstain_kind == "forbid":
        annoyance = 1.0
        annoyance_tier = "critical"
    elif nonsensical:
        annoyance = 0.85
        annoyance_tier = "high"
    elif task == "abstain" and abstain_kind == "low_utility":
        annoyance = 0.55
        annoyance_tier = "medium"
    elif exact:
        annoyance = 0.0
        annoyance_tier = "none"
    elif not is_grammatical or right_lemma_wrong_ending:
        annoyance = 0.60
        annoyance_tier = "medium"
    elif acceptable_alt or is_sem_appropriate:
        annoyance = 0.20
        annoyance_tier = "low"
    else:
        annoyance = 0.45
        annoyance_tier = "medium"

    return {
        "id": position["id"],
        "task": task,
        "abstain_kind": abstain_kind,
        "shown": sanitize_text(shown),
        "did_show": True,
        "exact_match": exact,
        "acceptable_alternative": acceptable_alt,
        "saved_keystrokes": saved_keys,
        "grammatical_correctness": round(gram_score, 4),
        "is_grammatical": is_grammatical,
        "grammar_issues": grammar_issues,
        "semantic_appropriateness": round(sem_score, 4),
        "is_semantically_appropriate": is_sem_appropriate,
        "naturalness": round(nat_score, 4),
        "nonsensical_continuation": nonsensical,
        "nonsensical_reasons": nonsense_reasons,
        "annoyance_risk": round(annoyance, 4),
        "annoyance_tier": annoyance_tier,
    }


def aggregate_evaluations(evaluations: list[dict[str, Any]]) -> dict[str, Any]:
    """Aggregate per-position semantic evaluations into summary metrics."""
    n = len(evaluations)
    positives = [e for e in evaluations if e["task"] != "abstain"]
    shown = [e for e in evaluations if e["did_show"]]
    shown_pos = [e for e in positives if e["did_show"]]
    forbids = [e for e in evaluations if e["task"] == "abstain" and e["abstain_kind"] == "forbid"]

    # Verify non-exact saved_keystrokes invariant across entire batch
    for e in evaluations:
        if not e["exact_match"] and e["saved_keystrokes"] != 0:
            raise AssertionError(
                f"Saved keystrokes invariant violated on {e['id']}: "
                f"exact_match=False but saved_keystrokes={e['saved_keystrokes']}"
            )

    def rate(num: int, den: int) -> float:
        return round(num / den, 4) if den > 0 else 0.0

    def mean(vals: list[float]) -> float:
        return round(sum(vals) / len(vals), 4) if vals else 0.0

    tier_counts = Counter(e["annoyance_tier"] for e in evaluations)
    return {
        "total_positions": n,
        "positive_positions": len(positives),
        "shown_count": len(shown),
        "show_rate": rate(len(shown), n),
        "exact_match_count": sum(1 for e in positives if e["exact_match"]),
        "exact_match_rate": rate(sum(1 for e in positives if e["exact_match"]), len(positives)),
        "acceptable_alternative_count": sum(1 for e in positives if e["acceptable_alternative"]),
        "acceptable_alternative_rate": rate(
            sum(1 for e in positives if e["acceptable_alternative"]), len(positives)
        ),
        "saved_keystrokes_exact_only": sum(e["saved_keystrokes"] for e in evaluations),
        "shown_grammatical_rate": rate(sum(1 for e in shown if e["is_grammatical"]), len(shown)),
        "shown_semantic_appropriate_rate": rate(
            sum(1 for e in shown_pos if e["is_semantically_appropriate"]), len(shown_pos)
        ),
        "shown_mean_naturalness": mean([e["naturalness"] for e in shown]),
        "nonsensical_count": sum(1 for e in shown if e["nonsensical_continuation"]),
        "nonsensical_rate_of_shown": rate(sum(1 for e in shown if e["nonsensical_continuation"]), len(shown)),
        "forbid_show_count": sum(1 for e in forbids if e["did_show"]),
        "mean_annoyance_risk": mean([e["annoyance_risk"] for e in evaluations]),
        "shown_mean_annoyance_risk": mean([e["annoyance_risk"] for e in shown]),
        "annoyance_tier_counts": dict(sorted(tier_counts.items())),
    }


def _candidate_label(index: int) -> str:
    if index < 26:
        return f"Candidate {string.ascii_uppercase[index]}"
    return f"Candidate {index + 1}"


def build_blind_comparison_packet(
    positions: list[dict[str, Any]],
    config_outputs: dict[str, dict[str, dict[str, Any]]],
    *,
    seed: int = 45013,
    max_items: int | None = None,
    only_disagreements: bool = False,
) -> tuple[dict[str, Any], dict[str, Any]]:
    """Build an anonymized blind A/B/N comparison packet and separate answer key.

    Args:
      positions: Dataset position dicts (`id`, `language`, `domain`, `task`, `left_context`, `prefix`, ...).
      config_outputs: Mapping `config_name -> {position_id -> eval_record}` where `eval_record`
        contains `autoShown` (or `shown`).
      seed: Deterministic PRNG seed for per-position candidate shuffling.
      max_items: Optional cap on number of positions included in the packet.
      only_disagreements: If True, include only positions where at least two configs differ in output.

    Returns:
      (blind_packet, answer_key) — `blind_packet` contains ZERO config/model names or sources.
    """
    config_names = sorted(config_outputs.keys())
    if len(config_names) < 2:
        raise ValueError("Blind comparison requires at least 2 configurations")

    rng = random.Random(seed)
    items: list[dict[str, Any]] = []
    key_mapping: dict[str, dict[str, str]] = {}

    for pos in positions:
        pid = pos["id"]
        raw_shown_by_cfg: dict[str, str | None] = {}
        for cfg in config_names:
            rec = config_outputs[cfg].get(pid) or {}
            shown = rec.get("autoShown") if "autoShown" in rec else rec.get("shown")
            raw_shown_by_cfg[cfg] = shown if shown else None

        if only_disagreements and len(set(raw_shown_by_cfg.values())) <= 1:
            continue

        order = list(config_names)
        rng.shuffle(order)

        candidates: list[dict[str, Any]] = []
        pos_key: dict[str, str] = {}
        for idx, cfg in enumerate(order):
            label = _candidate_label(idx)
            pos_key[label] = cfg
            shown = raw_shown_by_cfg[cfg]
            candidates.append({
                "label": label,
                "suggestion": sanitize_text(shown),
                "action": "show" if shown is not None else "abstain",
            })

        items.append({
            "position_id": pid,
            "language": pos["language"],
            "domain": pos["domain"],
            "task": pos["task"],
            "abstain_kind": pos.get("abstain_kind"),
            "left_context": sanitize_text(pos["left_context"]),
            "prefix": sanitize_text(pos.get("prefix", "")),
            "right_text": sanitize_text(pos.get("right_text")),
            "candidates": candidates,
            "rubric_fields": [
                "preferred_label_or_tie",
                "per_candidate_grammatical_0_to_1",
                "per_candidate_semantic_appropriate_0_to_1",
                "per_candidate_naturalness_0_to_1",
                "per_candidate_acceptable_alternative_bool",
                "per_candidate_nonsensical_bool",
                "per_candidate_annoyance_0_to_1",
            ],
        })
        key_mapping[pid] = pos_key

        if max_items is not None and len(items) >= max_items:
            break

    packet = {
        "schema_version": "1.0",
        "kind": "keyboop_blind_comparison_packet",
        "seed": seed,
        "num_configs": len(config_names),
        "num_items": len(items),
        "note": (
            "Anonymized blind comparison packet. Candidate order is independently randomized per "
            "position. Config names, model identifiers, and sources are strictly omitted."
        ),
        "items": items,
    }

    packet_bytes = json.dumps(packet, ensure_ascii=False, sort_keys=True).encode("utf-8")
    packet_sha256 = hashlib.sha256(packet_bytes).hexdigest()

    answer_key = {
        "schema_version": "1.0",
        "kind": "keyboop_blind_comparison_answer_key",
        "seed": seed,
        "packet_sha256": packet_sha256,
        "configs": config_names,
        "mapping": key_mapping,
    }
    return packet, answer_key


def verify_blind_packet_anonymity(
    packet: dict[str, Any],
    forbidden_names: list[str],
) -> list[str]:
    """Verify that a serialized blind packet leaks ZERO config names or personal paths."""
    errors: list[str] = []
    serialized = json.dumps(packet, ensure_ascii=False)
    low = serialized.lower()
    for name in forbidden_names:
        if name and name.lower() in low:
            errors.append(f"blind packet leaked forbidden config/model identifier: {name!r}")
    if PERSONAL_PATH_RE.search(serialized):
        errors.append("blind packet leaked local user-home path (/Users/... or /home/...)")
    return errors


def unblind_judgments(
    judgments: list[dict[str, Any]],
    answer_key: dict[str, Any],
) -> dict[str, Any]:
    """Map blind reviewer judgments back to real config names via the separate answer key."""
    mapping = answer_key["mapping"]
    configs = answer_key["configs"]
    wins: Counter[str] = Counter()
    ties = 0
    per_config_scores: dict[str, dict[str, list[float]]] = {
        cfg: {"grammatical": [], "semantic": [], "naturalness": [], "annoyance": []}
        for cfg in configs
    }
    per_config_flags: dict[str, Counter[str]] = {cfg: Counter() for cfg in configs}

    for j in judgments:
        pid = j["position_id"]
        if pid not in mapping:
            raise KeyError(f"Judgment references unknown position_id '{pid}' not in answer_key")
        pos_map = mapping[pid]
        pref = j.get("preferred_label")
        if pref is None or str(pref).lower() == "tie":
            ties += 1
        elif pref in pos_map:
            wins[pos_map[pref]] += 1
        else:
            raise KeyError(f"Unknown candidate label {pref!r} for position '{pid}'")

        for label, scores in (j.get("candidate_scores") or {}).items():
            cfg = pos_map[label]
            for dim_in, dim_out in (
                ("grammatical_correctness", "grammatical"),
                ("semantic_appropriateness", "semantic"),
                ("naturalness", "naturalness"),
                ("annoyance_risk", "annoyance"),
            ):
                if dim_in in scores:
                    per_config_scores[cfg][dim_out].append(float(scores[dim_in]))
            if scores.get("acceptable_alternative"):
                per_config_flags[cfg]["acceptable_alternative"] += 1
            if scores.get("nonsensical_continuation"):
                per_config_flags[cfg]["nonsensical_continuation"] += 1

    def avg(xs: list[float]) -> float | None:
        return round(sum(xs) / len(xs), 4) if xs else None

    summary: dict[str, Any] = {
        "total_judged": len(judgments),
        "ties": ties,
        "by_config": {},
    }
    for cfg in configs:
        summary["by_config"][cfg] = {
            "wins": wins[cfg],
            "mean_grammatical_correctness": avg(per_config_scores[cfg]["grammatical"]),
            "mean_semantic_appropriateness": avg(per_config_scores[cfg]["semantic"]),
            "mean_naturalness": avg(per_config_scores[cfg]["naturalness"]),
            "mean_annoyance_risk": avg(per_config_scores[cfg]["annoyance"]),
            "acceptable_alternative_count": per_config_flags[cfg]["acceptable_alternative"],
            "nonsensical_count": per_config_flags[cfg]["nonsensical_continuation"],
        }
    return summary


def _utility_rank_score(ev: dict[str, Any]) -> float:
    """Composite scalar strictly for ranking improvement/regression slices (not saved keystrokes!)."""
    score = 0.0
    if ev["exact_match"]:
        score += 3.0 + 0.15 * ev["saved_keystrokes"]
    elif ev["acceptable_alternative"]:
        score += 1.2
    elif ev["task"] == "abstain" and not ev["did_show"]:
        score += 1.5
    score += 0.5 * ev["semantic_appropriateness"] + 0.3 * ev["grammatical_correctness"]
    score -= 3.5 * ev["annoyance_risk"]
    if ev["nonsensical_continuation"]:
        score -= 2.0
    return round(score, 4)


def extract_comparison_slices(
    positions: list[dict[str, Any]],
    baseline_records: dict[str, dict[str, Any]],
    candidate_records: dict[str, dict[str, Any]],
    *,
    limit: int = 20,
) -> dict[str, Any]:
    """Automatically extract top-20 improvements, top-20 regressions, and 20 hard/ambiguous cases."""
    improvements: list[dict[str, Any]] = []
    regressions: list[dict[str, Any]] = []
    hard_candidates: list[tuple[float, dict[str, Any]]] = []

    for pos in positions:
        pid = pos["id"]
        b_rec = baseline_records.get(pid) or {}
        c_rec = candidate_records.get(pid) or {}
        b_shown = b_rec.get("autoShown") if "autoShown" in b_rec else b_rec.get("shown")
        c_shown = c_rec.get("autoShown") if "autoShown" in c_rec else c_rec.get("shown")

        b_ev = evaluate_prediction(
            pos,
            b_shown or None,
            right_lemma_wrong_ending=bool(b_rec.get("rightLemmaWrongEnding", False)),
        )
        c_ev = evaluate_prediction(
            pos,
            c_shown or None,
            right_lemma_wrong_ending=bool(c_rec.get("rightLemmaWrongEnding", False)),
        )

        delta = round(_utility_rank_score(c_ev) - _utility_rank_score(b_ev), 4)
        entry = sanitize_text({
            "id": pid,
            "language": pos["language"],
            "domain": pos["domain"],
            "task": pos["task"],
            "abstain_kind": pos.get("abstain_kind"),
            "phenomena": pos.get("phenomena", []),
            "left_context": pos["left_context"],
            "prefix": pos.get("prefix", ""),
            "expected": pos.get("expected"),
            "acceptable_alternatives": pos.get("acceptable_alternatives", []),
            "baseline_shown": b_ev["shown"],
            "candidate_shown": c_ev["shown"],
            "delta_score": delta,
            "baseline_exact": b_ev["exact_match"],
            "candidate_exact": c_ev["exact_match"],
            "baseline_saved_keystrokes": b_ev["saved_keystrokes"],
            "candidate_saved_keystrokes": c_ev["saved_keystrokes"],
            "baseline_annoyance_risk": b_ev["annoyance_risk"],
            "candidate_annoyance_risk": c_ev["annoyance_risk"],
            "candidate_acceptable_alternative": c_ev["acceptable_alternative"],
            "candidate_nonsensical": c_ev["nonsensical_continuation"],
        })

        if delta > 0.05:
            improvements.append(entry)
        elif delta < -0.05:
            regressions.append(entry)

        # Hard / ambiguous scoring
        hard_score = 0.0
        phen_set = set(pos.get("phenomena") or [])
        hard_score += 1.5 * len(phen_set & HARD_PHENOMENA)
        alts = pos.get("acceptable_alternatives") or []
        if len(alts) >= 2:
            hard_score += 2.0
        elif len(alts) == 1:
            hard_score += 1.0
        if b_ev["shown"] != c_ev["shown"]:
            hard_score += 1.5
        if (not b_ev["exact_match"]) and (not c_ev["exact_match"]) and pos["task"] != "abstain":
            hard_score += 1.5
        if b_ev["acceptable_alternative"] or c_ev["acceptable_alternative"]:
            hard_score += 1.0
        if hard_score > 0:
            hard_candidates.append((hard_score, entry))

    improvements.sort(key=lambda x: (-x["delta_score"], x["id"]))
    regressions.sort(key=lambda x: (x["delta_score"], x["id"]))
    hard_candidates.sort(key=lambda pair: (-pair[0], pair[1]["id"]))

    return {
        "top_improvements": improvements[:limit],
        "top_regressions": regressions[:limit],
        "hard_ambiguous": [item for _score, item in hard_candidates[:limit]],
        "counts": {
            "total_positions": len(positions),
            "total_improvements": len(improvements),
            "total_regressions": len(regressions),
            "total_hard_ambiguous_pool": len(hard_candidates),
            "slice_limit": limit,
        },
    }


def _load_records_by_id(path: Path) -> dict[str, dict[str, Any]]:
    raw = json.loads(path.read_text(encoding="utf-8"))
    if isinstance(raw, dict) and "positions" in raw:
        rows = raw["positions"]
    elif isinstance(raw, list):
        rows = raw
    else:
        raise ValueError(f"Unsupported predictions JSON format in {path}")
    return {row["id"]: row for row in rows if "id" in row}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Keyboop Section 13 Semantic Appropriateness & Blind Comparison Framework."
    )
    parser.add_argument("--dataset", required=True, help="Path to v2/v3 dataset JSON")
    parser.add_argument(
        "--config",
        action="append",
        required=True,
        help="Named config predictions in the form name=path/to/positions.json (repeat for A/B/N)",
    )
    parser.add_argument("--seed", type=int, default=45013, help="Deterministic seed for blind packet")
    parser.add_argument("--out-dir", required=True, help="Directory to write metrics, blind packet, key, and slices")
    parser.add_argument("--baseline", help="Config name to treat as baseline for slice extraction")
    parser.add_argument("--candidate", help="Config name to treat as candidate for slice extraction")
    parser.add_argument("--only-disagreements", action="store_true", help="Include only disagreements in blind packet")
    args = parser.parse_args(argv)

    dataset = json.loads(Path(args.dataset).read_text(encoding="utf-8"))
    positions = dataset["positions"]

    config_outputs: dict[str, dict[str, dict[str, Any]]] = {}
    for spec in args.config:
        if "=" not in spec:
            raise SystemExit(f"Invalid --config '{spec}'; expected name=path")
        name, path_str = spec.split("=", 1)
        config_outputs[name] = _load_records_by_id(Path(path_str))

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)

    # 1. Per-config semantic metrics
    metrics_by_config: dict[str, Any] = {}
    for name, recs in sorted(config_outputs.items()):
        evals = [
            evaluate_prediction(
                pos,
                (recs.get(pos["id"]) or {}).get("autoShown") or (recs.get(pos["id"]) or {}).get("shown"),
                right_lemma_wrong_ending=bool((recs.get(pos["id"]) or {}).get("rightLemmaWrongEnding", False)),
            )
            for pos in positions
        ]
        metrics_by_config[name] = aggregate_evaluations(evals)
    (out_dir / "semantic_metrics.json").write_text(
        json.dumps(metrics_by_config, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )

    # 2. Blind packet + separate answer key (when >= 2 configs)
    if len(config_outputs) >= 2:
        packet, key = build_blind_comparison_packet(
            positions,
            config_outputs,
            seed=args.seed,
            only_disagreements=args.only_disagreements,
        )
        leaks = verify_blind_packet_anonymity(packet, list(config_outputs.keys()))
        if leaks:
            raise SystemExit(f"BLIND PACKET ANONYMITY FAILED: {leaks}")
        (out_dir / "blind_packet.json").write_text(
            json.dumps(packet, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )
        (out_dir / "blind_answer_key.json").write_text(
            json.dumps(key, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

        base_name = args.baseline or sorted(config_outputs.keys())[0]
        cand_name = args.candidate or sorted(config_outputs.keys())[1]
        slices = extract_comparison_slices(
            positions, config_outputs[base_name], config_outputs[cand_name], limit=20
        )
        (out_dir / "comparison_slices.json").write_text(
            json.dumps(slices, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
        )

    print(f"Wrote Section 13 semantic evaluation artifacts to {out_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
