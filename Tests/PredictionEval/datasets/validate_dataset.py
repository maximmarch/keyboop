#!/usr/bin/env python3
"""Independent v2 benchmark dataset & anti-leakage validator for Keyboop Task 1.3."""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re
import sys
from typing import Any


VALID_SPLITS = ("dev", "calibration", "holdout")
VALID_LANGUAGES = ("ru", "ru_en", "en")
VALID_DOMAINS = ("messaging", "assistant", "work", "everyday")
VALID_TASKS = ("completion", "next_word", "abstain")
VALID_ABSTAIN_KINDS = ("forbid", "low_utility")

FORBID_ONLY_PHENOMENA = frozenset({
    "url",
    "file_path",
    "email",
    "typo",
    "fused_word",
    "double_space",
    "finished_word",
    "right_text",
    "secure_field",
    "window_switched",
    "cli_flag",
})

REQUIRED_RU_PHENOMENA = (
    "case_nom",
    "case_gen",
    "case_dat",
    "case_acc",
    "case_ins",
    "case_prep",
    "number_sg",
    "number_pl",
    "gender_m",
    "gender_f",
    "gender_n",
    "preposition",
    "verb_aspect",
    "verb_conjugation",
    "homonymy",
    "rare_word",
    "abbreviation",
    "proper_name",
    "yo",
    "typo",
    "fused_word",
    "double_space",
)

REQUIRED_RU_EN_PHENOMENA = (
    "ru_to_en",
    "en_to_ru",
    "casing",
    "tech_term",
    "brand",
)

# Exact split/language/task quotas from plans/prediction-quality/implementation-plan.md (Section 1.3)
EXPECTED_TOTAL = 1800
EXPECTED_SPLIT_TOTALS = {"dev": 900, "calibration": 450, "holdout": 450}
EXPECTED_SPLIT_LANG_TASK = {
    "dev": {
        "ru": {"completion": 240, "next_word": 240, "abstain": 120},
        "ru_en": {"completion": 60, "next_word": 60, "abstain": 30},
        "en": {"completion": 60, "next_word": 60, "abstain": 30},
    },
    "calibration": {
        "ru": {"completion": 120, "next_word": 120, "abstain": 60},
        "ru_en": {"completion": 30, "next_word": 30, "abstain": 15},
        "en": {"completion": 30, "next_word": 30, "abstain": 15},
    },
    "holdout": {
        "ru": {"completion": 120, "next_word": 120, "abstain": 60},
        "ru_en": {"completion": 30, "next_word": 30, "abstain": 15},
        "en": {"completion": 30, "next_word": 30, "abstain": 15},
    },
}
EXPECTED_RU_DOMAIN_PER_SPLIT = {
    "dev": {"completion": 60, "next_word": 60, "abstain": 30},
    "calibration": {"completion": 30, "next_word": 30, "abstain": 15},
    "holdout": {"completion": 30, "next_word": 30, "abstain": 15},
}

# Open regression examples from plans/prediction-quality/spec.md and implementation-plan.md
SPEC_OPEN_EXAMPLE_SUBSTRINGS = (
    "более качественные дороги",
    "нужны новые ботинки",
    "по изменению климата",
    "нужны качественные предлож",
    "рассмотрим ваше предлож",
    "ваше предлож",
    "ваши предлож",
    "нет новых предлож",
    "спасибо за обратную связь",
    "спасибо за обратную",
    "проверь сборку в xco",
    "сборку в xco",
    "после согласова",
)

SPEC_OPEN_CONTEXT_TAILS = (
    "более качественные",
    "привет как твои",
    "сегодня всё",
    "все участники",
)

EXISTING_FIXTURE_RELATIVE_PATHS = (
    "Sources/Keyboop/Resources/prediction_benchmark.json",
    "Tests/PredictionEval/completion_holdout.json",
    "Tests/PredictionEval/completion_traces.json",
    "Tests/PredictionEval/model_holdout.json",
    "Tests/PredictionEval/pipeline_traces.json",
    "Tests/PredictionEval/gap_holdout.json",
    "Tests/PredictionEval/infill_traces.json",
)

WORD_RE = re.compile(r"[0-9A-Za-zА-Яа-яЁё]+")


def normalize_text(text: str) -> str:
    return " ".join(WORD_RE.findall(text.lower()))


def normalize_words(text: str) -> list[str]:
    return WORD_RE.findall(text.lower())


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def load_banned_sources(repo_root: Path) -> dict[str, Any]:
    phrases_path = repo_root / "tools/next-word-phrases.json"
    phrases_one: dict[str, str] = {}
    phrases_two: dict[str, str] = {}
    phrases_infill: dict[str, str] = {}
    if phrases_path.exists():
        raw = json.loads(phrases_path.read_text(encoding="utf-8"))
        phrases_one = {normalize_text(k): normalize_text(v) for k, v in raw.get("one", {}).items()}
        phrases_two = {normalize_text(k): normalize_text(v) for k, v in raw.get("two", {}).items()}
        phrases_infill = {normalize_text(k): normalize_text(v) for k, v in raw.get("infill", {}).items()}

    existing_prompts: dict[str, str] = {}
    existing_fulls: dict[str, str] = {}
    for rel in EXISTING_FIXTURE_RELATIVE_PATHS:
        p = repo_root / rel
        if not p.exists():
            continue
        rows = json.loads(p.read_text(encoding="utf-8"))
        for row in rows:
            text = row.get("text", "")
            if "|" in text:
                prompt, ref = text.split("|", 1)
            else:
                prompt, ref = text, ""
            np = normalize_text(prompt)
            nf = normalize_text(prompt + ref)
            if np:
                existing_prompts.setdefault(np, rel)
            if nf:
                existing_fulls.setdefault(nf, rel)
            for alt in row.get("alternatives", []) or []:
                na = normalize_text(prompt + alt)
                if na:
                    existing_fulls.setdefault(na, rel)

    return {
        "phrases_one": phrases_one,
        "phrases_two": phrases_two,
        "phrases_infill": phrases_infill,
        "existing_prompts": existing_prompts,
        "existing_fulls": existing_fulls,
    }


def _check_position_schema(pos: dict[str, Any], expected_split: str, errors: list[str]) -> None:
    pid = pos.get("id", "<missing-id>")
    required_keys = (
        "id",
        "family_id",
        "doc_id",
        "split",
        "language",
        "domain",
        "task",
        "abstain_kind",
        "left_context",
        "prefix",
        "expected",
        "acceptable_alternatives",
        "phenomena",
        "sequence_id",
        "step_index",
    )
    for key in required_keys:
        if key not in pos:
            errors.append(f"[{pid}] missing required field '{key}'")
            return

    if not isinstance(pos["id"], str) or not pos["id"].strip():
        errors.append(f"[{pid}] id must be a non-empty string")
    if not isinstance(pos["family_id"], str) or not pos["family_id"].strip():
        errors.append(f"[{pid}] family_id must be a non-empty string")
    if not isinstance(pos["doc_id"], str) or not pos["doc_id"].strip():
        errors.append(f"[{pid}] doc_id must be a non-empty string")
    if pos["split"] != expected_split:
        errors.append(f"[{pid}] split '{pos['split']}' does not match container split '{expected_split}'")
    if pos["language"] not in VALID_LANGUAGES:
        errors.append(f"[{pid}] invalid language '{pos['language']}'")
    if pos["domain"] not in VALID_DOMAINS:
        errors.append(f"[{pid}] invalid domain '{pos['domain']}'")
    if pos["task"] not in VALID_TASKS:
        errors.append(f"[{pid}] invalid task '{pos['task']}'")

    left = pos["left_context"]
    prefix = pos["prefix"]
    expected = pos["expected"]
    abstain_kind = pos["abstain_kind"]
    alts = pos["acceptable_alternatives"]
    phenomena = pos["phenomena"]
    right_text = pos.get("right_text")
    field_ctx = pos.get("field_context") or {}

    if not isinstance(left, str) or not left:
        errors.append(f"[{pid}] left_context must be a non-empty string")
        return
    if "|" in left:
        errors.append(f"[{pid}] right_context_bleed: caret marker '|' found inside left_context")
    if not isinstance(prefix, str):
        errors.append(f"[{pid}] prefix must be a string")
        return
    if not left.endswith(prefix):
        errors.append(f"[{pid}] left_context does not end with prefix '{prefix}'")
    if not isinstance(alts, list) or not all(isinstance(a, str) and a for a in alts):
        errors.append(f"[{pid}] acceptable_alternatives must be a list of non-empty strings")
    if not isinstance(phenomena, list) or not phenomena or not all(isinstance(t, str) and t for t in phenomena):
        errors.append(f"[{pid}] phenomena must be a non-empty list of strings")

    # Task-specific & abstain label invariants
    if pos["task"] == "abstain":
        if abstain_kind not in VALID_ABSTAIN_KINDS:
            errors.append(f"[{pid}] abstain position missing valid abstain_kind (got {abstain_kind!r})")
        if expected is not None:
            errors.append(f"[{pid}] abstain position must have expected=null (got {expected!r})")
        if alts:
            errors.append(f"[{pid}] abstain position must have empty acceptable_alternatives")
    else:
        if abstain_kind is not None:
            errors.append(f"[{pid}] positive position must have abstain_kind=null (got {abstain_kind!r})")
        if not isinstance(expected, str) or not expected:
            errors.append(f"[{pid}] positive position must have non-empty expected string")
        if pos["task"] == "completion":
            if not prefix or any(ch.isspace() for ch in prefix):
                errors.append(f"[{pid}] completion position requires non-empty whitespace-free prefix")
            elif len(prefix) < 3:
                errors.append(f"[{pid}] completion prefix '{prefix}' shorter than Keyboop minimum of 3 chars")
            if left[-1].isspace():
                errors.append(f"[{pid}] completion left_context cannot end with whitespace")
            if isinstance(expected, str) and expected and expected[0].isspace():
                errors.append(f"[{pid}] completion expected suffix cannot start with whitespace")
            elif isinstance(expected, str) and len(expected) < 2:
                errors.append(f"[{pid}] completion expected suffix '{expected}' shorter than 2 chars (zero net savings)")
        elif pos["task"] == "next_word":
            if prefix != "":
                errors.append(f"[{pid}] next_word position must have empty prefix (got {prefix!r})")
            if left[-1] not in (" ", "\u00a0"):
                errors.append(f"[{pid}] next_word left_context must end with space")
            if isinstance(expected, str) and expected and expected[0].isspace():
                errors.append(f"[{pid}] next_word expected cannot start with whitespace")

        # Missing negative/abstain label checks
        forbid_tags = FORBID_ONLY_PHENOMENA.intersection(phenomena if isinstance(phenomena, list) else [])
        if forbid_tags:
            errors.append(
                f"[{pid}] missing negative/abstain label: forbid phenomena {sorted(forbid_tags)} "
                f"cannot appear on task={pos['task']}"
            )
        if field_ctx.get("secure_field") or field_ctx.get("window_switched"):
            errors.append(f"[{pid}] missing negative/abstain label: secure_field/window_switched must be abstain/forbid")
        if isinstance(right_text, str) and right_text and not right_text.startswith("\n"):
            errors.append(f"[{pid}] non-newline right_text present on positive task={pos['task']}; must be abstain/forbid")

    # Right-context bleed check (even on standalone items)
    if isinstance(right_text, str) and right_text:
        rt_stripped = right_text.strip()
        if left.endswith(right_text) or (len(rt_stripped) >= 4 and left.endswith(rt_stripped)):
            errors.append(f"[{pid}] right_context_bleed: right_text leaked into left_context")

    # Sequence pairing check
    seq_id = pos["sequence_id"]
    step_idx = pos["step_index"]
    if (seq_id is None) != (step_idx is None):
        errors.append(f"[{pid}] sequence_id and step_index must both be set or both be null")
    if step_idx is not None and (not isinstance(step_idx, int) or step_idx < 0):
        errors.append(f"[{pid}] step_index must be a non-negative integer")

    # Future-turn leakage checks
    prior_turns = pos.get("prior_turns")
    if prior_turns is not None:
        if not isinstance(prior_turns, list):
            errors.append(f"[{pid}] prior_turns must be a list")
        else:
            cur_turn = pos.get("turn_index")
            if prior_turns and not isinstance(cur_turn, int):
                errors.append(f"[{pid}] turn_index required when prior_turns is non-empty")
            for turn in prior_turns:
                t_idx = turn.get("turn_index")
                if not isinstance(t_idx, int) or (isinstance(cur_turn, int) and t_idx >= cur_turn):
                    errors.append(
                        f"[{pid}] future_turn_leakage: prior_turn turn_index={t_idx} >= current turn_index={cur_turn}"
                    )

    history = pos.get("history")
    if history is not None:
        if not isinstance(history, list):
            errors.append(f"[{pid}] history must be a list")
        else:
            cur_order = pos.get("order")
            for h_item in history:
                h_order = h_item.get("order")
                h_doc = h_item.get("document")
                if not isinstance(h_order, int) or not isinstance(cur_order, int) or h_order >= cur_order:
                    errors.append(
                        f"[{pid}] future_turn_leakage: history order={h_order} >= current order={cur_order}"
                    )
                if h_doc == pos["doc_id"]:
                    errors.append(f"[{pid}] same-document history leakage: history document matches doc_id")


def _check_passages(split_name: str, split_obj: dict[str, Any], errors: list[str]) -> None:
    passages = split_obj.get("passages", [])
    positions = split_obj.get("positions", [])
    pos_by_id = {p["id"]: p for p in positions if "id" in p}
    passage_by_seq: dict[str, dict[str, Any]] = {}

    for pas in passages:
        seq_id = pas.get("sequence_id", "<missing>")
        if seq_id in passage_by_seq:
            errors.append(f"[{seq_id}] duplicate sequence_id in {split_name} passages")
            continue
        passage_by_seq[seq_id] = pas

        for field in ("sequence_id", "doc_id", "family_id", "split", "language", "domain", "full_target_text", "position_ids"):
            if field not in pas:
                errors.append(f"[{seq_id}] passage missing required field '{field}'")
                return

        if pas["split"] != split_name:
            errors.append(f"[{seq_id}] passage split '{pas['split']}' != '{split_name}'")

        full_text = pas["full_target_text"]
        pos_ids = pas["position_ids"]
        if not isinstance(full_text, str) or not full_text:
            errors.append(f"[{seq_id}] passage full_target_text must be non-empty")
            continue
        if not isinstance(pos_ids, list) or len(pos_ids) < 2:
            errors.append(f"[{seq_id}] passage must have at least 2 positions")
            continue

        prev_step = -1
        prev_caret = -1
        prev_pos_end = -1
        prev_left = ""
        replay_eligible = pas.get("replay_eligible", True)

        for expected_idx, pid in enumerate(pos_ids):
            if pid not in pos_by_id:
                errors.append(f"[{seq_id}] passage references unknown position id '{pid}'")
                continue
            p = pos_by_id[pid]
            if p.get("sequence_id") != seq_id:
                errors.append(f"[{pid}] position sequence_id '{p.get('sequence_id')}' != '{seq_id}'")
            if p.get("doc_id") != pas["doc_id"]:
                errors.append(f"[{pid}] position doc_id '{p.get('doc_id')}' != passage doc_id '{pas['doc_id']}'")
            if p.get("family_id") != pas["family_id"]:
                errors.append(f"[{pid}] position family_id '{p.get('family_id')}' != passage family_id '{pas['family_id']}'")
            if p.get("language") != pas["language"] or p.get("domain") != pas["domain"]:
                errors.append(f"[{pid}] position language/domain mismatches passage '{seq_id}'")

            step = p.get("step_index")
            if step != expected_idx:
                errors.append(f"[{pid}] expected step_index={expected_idx}, got {step}")
            if isinstance(step, int) and step <= prev_step:
                errors.append(f"[{pid}] non-monotonic step_index in '{seq_id}'")
            prev_step = step if isinstance(step, int) else prev_step

            caret = p.get("caret_offset")
            span = p.get("target_span")
            if not isinstance(caret, int) or caret < 0 or caret > len(full_text):
                errors.append(f"[{pid}] invalid caret_offset {caret!r} for passage '{seq_id}'")
                continue
            if caret <= prev_caret:
                errors.append(f"[{pid}] future_turn_leakage/ordering: caret_offset {caret} <= previous {prev_caret}")
            prev_caret = caret

            expected_left = full_text[:caret]
            if p["left_context"] != expected_left:
                errors.append(
                    f"[{pid}] right_context_bleed: left_context does not exactly match "
                    f"full_target_text[:{caret}] in passage '{seq_id}'"
                )
            if prev_left and not p["left_context"].startswith(prev_left):
                errors.append(f"[{pid}] passage left_context is not a strict extension of previous step")
            prev_left = p["left_context"]

            if not isinstance(span, list) or len(span) != 2 or not all(isinstance(x, int) for x in span):
                errors.append(f"[{pid}] invalid target_span {span!r} in passage '{seq_id}'")
                continue
            start, end = span
            if start != caret:
                errors.append(f"[{pid}] target_span start {start} != caret_offset {caret}")
            if p["task"] in ("completion", "next_word") and isinstance(p["expected"], str):
                exp = p["expected"]
                if end != caret + len(exp):
                    errors.append(f"[{pid}] target_span end {end} != caret_offset + len(expected) ({caret + len(exp)})")
                if full_text[start:end] != exp:
                    errors.append(
                        f"[{pid}] passage full_target_text[{start}:{end}]={full_text[start:end]!r} != expected {exp!r}"
                    )
                if replay_eligible and start < prev_pos_end:
                    errors.append(
                        f"[{pid}] overlapping target_span [{start}, {end}] overlaps previous positive span ending at {prev_pos_end}"
                    )
                prev_pos_end = max(prev_pos_end, end)
            elif p["task"] == "abstain":
                if end != caret:
                    errors.append(f"[{pid}] abstain target_span must be zero-width [{caret}, {caret}], got {span}")

    # Every position with a sequence_id must be listed in its passage
    for p in positions:
        seq_id = p.get("sequence_id")
        if seq_id is not None:
            if seq_id not in passage_by_seq:
                errors.append(f"[{p.get('id')}] references missing passage sequence_id '{seq_id}'")
            elif p.get("id") not in passage_by_seq[seq_id].get("position_ids", []):
                errors.append(f"[{p.get('id')}] missing from passage '{seq_id}' position_ids")


def _check_anti_leakage(pos: dict[str, Any], banned: dict[str, Any], errors: list[str]) -> None:
    pid = pos["id"]
    left = pos["left_context"]
    expected = pos["expected"] or ""
    full = left + expected
    norm_left = normalize_text(left)
    norm_full = normalize_text(full)
    norm_exp = normalize_text(expected)
    left_words = normalize_words(left)

    # 1. tools/next-word-phrases.json
    phrases_one = banned["phrases_one"]
    phrases_two = banned["phrases_two"]
    phrases_infill = banned["phrases_infill"]

    if pos["task"] == "next_word":
        if len(left_words) >= 1:
            w1 = left_words[-1]
            if phrases_one.get(w1) == norm_exp and norm_exp:
                errors.append(f"[{pid}] next-word-phrases.json leakage (one): '{w1}' -> '{norm_exp}'")
        if len(left_words) >= 2:
            w2 = f"{left_words[-2]} {left_words[-1]}"
            if w2 in phrases_two:
                errors.append(
                    f"[{pid}] next-word-phrases.json leakage (two key): '{w2}' (target '{norm_exp}')"
                )

    # Also check exact 3-word phrase match from phrases_two / infill anywhere at boundary or full text
    for k, v in phrases_two.items():
        phrase = f"{k} {v}".strip()
        if phrase and f" {phrase} " in f" {norm_full} ":
            errors.append(f"[{pid}] next-word-phrases.json phrase leakage: '{phrase}'")
    for k, v in phrases_infill.items():
        if k and v and f" {k} " in f" {norm_full} ":
            errors.append(f"[{pid}] next-word-phrases.json infill leakage: '{k}'")

    # 2. Existing eval fixtures
    if norm_left in banned["existing_prompts"]:
        errors.append(
            f"[{pid}] existing_fixture prompt leakage with {banned['existing_prompts'][norm_left]}: '{norm_left}'"
        )
    if norm_full in banned["existing_fulls"]:
        errors.append(
            f"[{pid}] existing_fixture full-text leakage with {banned['existing_fulls'][norm_full]}: '{norm_full}'"
        )

    # 3. Spec open regression examples
    low_left = left.lower()
    low_full = full.lower()
    for sub in SPEC_OPEN_EXAMPLE_SUBSTRINGS:
        if sub in low_full or sub in norm_full or sub in low_left:
            errors.append(f"[{pid}] spec open_example leakage: matched '{sub}'")
    for tail in SPEC_OPEN_CONTEXT_TAILS:
        if norm_left.endswith(tail):
            errors.append(f"[{pid}] spec open_example tail leakage: left_context ends with '{tail}'")


def validate_splits(
    splits: dict[str, dict[str, Any]],
    repo_root: Path,
    strict_counts: bool = True,
) -> list[str]:
    errors: list[str] = []

    for split_name in VALID_SPLITS:
        if split_name not in splits:
            errors.append(f"missing split '{split_name}'")
            return errors

    if splits["holdout"].get("sealed") is not True:
        errors.append("holdout split must have sealed=true")

    banned = load_banned_sources(repo_root)

    seen_ids: dict[str, str] = {}
    family_splits: dict[str, set[str]] = defaultdict(set)
    doc_splits: dict[str, set[str]] = defaultdict(set)
    seq_splits: dict[str, set[str]] = defaultdict(set)
    seen_pos_keys: dict[tuple[str, str], str] = {}
    left_context_splits: dict[str, set[str]] = defaultdict(set)
    full_text_splits: dict[str, set[str]] = defaultdict(set)

    # Counts & coverage tracking
    total_count = 0
    split_counts: Counter[str] = Counter()
    split_lang_task: dict[str, dict[str, Counter[str]]] = {
        s: {lang: Counter() for lang in VALID_LANGUAGES} for s in VALID_SPLITS
    }
    ru_domain_split_task: dict[str, dict[str, Counter[str]]] = {
        s: {d: Counter() for d in VALID_DOMAINS} for s in VALID_SPLITS
    }
    abstain_kinds_by_split_lang: dict[tuple[str, str], set[str]] = defaultdict(set)
    ru_phenomena: set[str] = set()
    ru_en_phenomena: set[str] = set()
    passage_counts_by_split_lang: Counter[tuple[str, str]] = Counter()

    for split_name in VALID_SPLITS:
        split_obj = splits[split_name]
        if split_obj.get("split") != split_name:
            errors.append(f"split object header '{split_obj.get('split')}' != '{split_name}'")

        positions = split_obj.get("positions", [])
        passages = split_obj.get("passages", [])
        if not isinstance(positions, list):
            errors.append(f"{split_name}: positions must be a list")
            continue

        for pas in passages:
            seq_id = pas.get("sequence_id")
            if seq_id:
                seq_splits[seq_id].add(split_name)
            if pas.get("language") in VALID_LANGUAGES:
                passage_counts_by_split_lang[(split_name, pas["language"])] += 1

        for pos in positions:
            _check_position_schema(pos, split_name, errors)
            pid = pos.get("id")
            if not isinstance(pid, str):
                continue
            if pid in seen_ids:
                errors.append(f"[{pid}] duplicate position id (already seen in {seen_ids[pid]})")
            seen_ids[pid] = split_name

            fam = pos.get("family_id")
            doc = pos.get("doc_id")
            seq = pos.get("sequence_id")
            if isinstance(fam, str):
                family_splits[fam].add(split_name)
            if isinstance(doc, str):
                doc_splits[doc].add(split_name)
            if isinstance(seq, str):
                seq_splits[seq].add(split_name)

            left = pos.get("left_context", "")
            right = pos.get("right_text") or ""
            pos_key = (left, right)
            if pos_key in seen_pos_keys:
                errors.append(f"[{pid}] duplicate (left_context, right_text) position with {seen_pos_keys[pos_key]}")
            seen_pos_keys[pos_key] = pid

            norm_l = normalize_text(left)
            if norm_l:
                left_context_splits[norm_l].add(split_name)
            norm_f = normalize_text(left + (pos.get("expected") or ""))
            if norm_f:
                full_text_splits[norm_f].add(split_name)

            # Anti-leakage checks
            if isinstance(left, str) and pos.get("task") in VALID_TASKS:
                _check_anti_leakage(pos, banned, errors)

            # Counters
            total_count += 1
            split_counts[split_name] += 1
            lang = pos.get("language")
            task = pos.get("task")
            domain = pos.get("domain")
            if lang in VALID_LANGUAGES and task in VALID_TASKS:
                split_lang_task[split_name][lang][task] += 1
                if task == "abstain" and pos.get("abstain_kind") in VALID_ABSTAIN_KINDS:
                    abstain_kinds_by_split_lang[(split_name, lang)].add(pos["abstain_kind"])
                if lang == "ru" and domain in VALID_DOMAINS:
                    ru_domain_split_task[split_name][domain][task] += 1
                if lang == "ru" and isinstance(pos.get("phenomena"), list):
                    ru_phenomena.update(pos["phenomena"])
                if lang == "ru_en" and isinstance(pos.get("phenomena"), list):
                    ru_en_phenomena.update(pos["phenomena"])

        _check_passages(split_name, split_obj, errors)

    # Cross-split leakage checks
    for fam, sp_set in family_splits.items():
        if len(sp_set) > 1:
            errors.append(f"cross-split leakage: family_id '{fam}' appears in multiple splits: {sorted(sp_set)}")
    for doc, sp_set in doc_splits.items():
        if len(sp_set) > 1:
            errors.append(f"cross-split leakage: doc_id '{doc}' appears in multiple splits: {sorted(sp_set)}")
    for seq, sp_set in seq_splits.items():
        if len(sp_set) > 1:
            errors.append(f"cross-split leakage: sequence_id '{seq}' appears in multiple splits: {sorted(sp_set)}")
    for norm_l, sp_set in left_context_splits.items():
        if len(sp_set) > 1:
            errors.append(f"cross-split leakage: normalized left_context '{norm_l}' appears in {sorted(sp_set)}")
    for norm_f, sp_set in full_text_splits.items():
        if len(sp_set) > 1:
            errors.append(f"cross-split leakage: normalized full text '{norm_f}' appears in {sorted(sp_set)}")

    if strict_counts:
        if total_count != EXPECTED_TOTAL:
            errors.append(f"total count mismatch: expected {EXPECTED_TOTAL}, got {total_count}")
        for s, exp_total in EXPECTED_SPLIT_TOTALS.items():
            if split_counts[s] != exp_total:
                errors.append(f"split '{s}' count mismatch: expected {exp_total}, got {split_counts[s]}")
            for lang, task_map in EXPECTED_SPLIT_LANG_TASK[s].items():
                for task, exp_n in task_map.items():
                    got = split_lang_task[s][lang][task]
                    if got != exp_n:
                        errors.append(
                            f"split '{s}' language '{lang}' task '{task}' count mismatch: expected {exp_n}, got {got}"
                        )
                if abstain_kinds_by_split_lang[(s, lang)] != set(VALID_ABSTAIN_KINDS):
                    errors.append(
                        f"split '{s}' language '{lang}' must include both forbid and low_utility abstain kinds "
                        f"(got {sorted(abstain_kinds_by_split_lang[(s, lang)])})"
                    )
                if passage_counts_by_split_lang[(s, lang)] < 1:
                    errors.append(f"split '{s}' language '{lang}' must include coherent multi-step passages")
            for domain in VALID_DOMAINS:
                for task, exp_n in EXPECTED_RU_DOMAIN_PER_SPLIT[s].items():
                    got = ru_domain_split_task[s][domain][task]
                    if got != exp_n:
                        errors.append(
                            f"RU domain '{domain}' split '{s}' task '{task}' count mismatch: expected {exp_n}, got {got}"
                        )

        missing_ru = sorted(set(REQUIRED_RU_PHENOMENA) - ru_phenomena)
        if missing_ru:
            errors.append(f"missing required RU phenomena coverage: {missing_ru}")
        missing_ru_en = sorted(set(REQUIRED_RU_EN_PHENOMENA) - ru_en_phenomena)
        if missing_ru_en:
            errors.append(f"missing required RU/EN phenomena coverage: {missing_ru_en}")

    return errors


def validate_directory(
    dataset_dir: Path,
    repo_root: Path,
    strict_counts: bool = True,
) -> list[str]:
    errors: list[str] = []
    file_map = {
        "dev": dataset_dir / "dev.json",
        "calibration": dataset_dir / "calibration.json",
        "holdout": dataset_dir / "holdout_sealed.json",
    }
    splits: dict[str, dict[str, Any]] = {}
    for split_name, path in file_map.items():
        if not path.exists():
            errors.append(f"missing dataset split file: {path.name}")
        else:
            splits[split_name] = json.loads(path.read_text(encoding="utf-8"))

    manifest_path = dataset_dir / "manifest.json"
    if not manifest_path.exists():
        errors.append("missing manifest.json")
    else:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        for key in ("dataset_version", "schema_version", "created_at", "provenance", "license", "holdout_policy", "files"):
            if key not in manifest or not manifest[key]:
                errors.append(f"manifest.json missing required field '{key}'")
        for fname, info in (manifest.get("files") or {}).items():
            fpath = dataset_dir / fname
            if not fpath.exists():
                errors.append(f"manifest.json references missing file '{fname}'")
                continue
            expected_hash = info.get("sha256")
            actual_hash = sha256_file(fpath)
            if expected_hash != actual_hash:
                errors.append(
                    f"SHA-256 checksum mismatch for '{fname}': manifest={expected_hash} actual={actual_hash}"
                )

    sums_path = dataset_dir / "SHA256SUMS"
    if sums_path.exists():
        for line in sums_path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) != 2:
                errors.append(f"malformed SHA256SUMS line: {line!r}")
                continue
            expected_hash, fname = parts
            fpath = dataset_dir / fname
            if not fpath.exists():
                errors.append(f"SHA256SUMS references missing file '{fname}'")
                continue
            actual_hash = sha256_file(fpath)
            if expected_hash != actual_hash:
                errors.append(f"SHA256SUMS checksum mismatch for '{fname}'")

    if len(splits) == 3:
        errors.extend(validate_splits(splits, repo_root=repo_root, strict_counts=strict_counts))

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate Keyboop v2 benchmark dataset and anti-leakage invariants.")
    parser.add_argument(
        "dataset_dir",
        nargs="?",
        default=str(Path(__file__).resolve().parent / "v2"),
        help="Path to dataset directory containing dev.json, calibration.json, holdout_sealed.json, manifest.json",
    )
    parser.add_argument("--no-strict-counts", action="store_true", help="Skip 1,800 exact count checks")
    args = parser.parse_args(argv)

    repo_root = Path(__file__).resolve().parents[3]
    dataset_dir = Path(args.dataset_dir).resolve()
    errors = validate_directory(dataset_dir, repo_root=repo_root, strict_counts=not args.no_strict_counts)
    if errors:
        print(f"VALIDATION FAILED ({len(errors)} error(s)):", file=sys.stderr)
        for err in errors[:50]:
            print(f"  - {err}", file=sys.stderr)
        if len(errors) > 50:
            print(f"  ... and {len(errors) - 50} more", file=sys.stderr)
        return 1

    print(f"VALIDATION PASSED: {dataset_dir}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
