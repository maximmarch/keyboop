#!/usr/bin/env python3
"""Independent v3 sealed holdout dataset & zero-leakage validator for Keyboop Stage 4.5 (Section 12).

Strictly validates:
  1. Schema, task/abstain invariants, right-context & future-turn isolation, sequential replay spans.
  2. ZERO exact or near-duplicate/paraphrase overlap (normalized n-gram Jaccard + shared stem-phrase
     n-grams + content-stem Jaccard) against:
       - Tests/PredictionEval/datasets/v2/{dev.json, calibration.json, holdout_sealed.json}
       - tools/next-word-phrases.json
       - Existing Tests/PredictionEval/* and Sources/Keyboop/Resources/prediction_benchmark.json fixtures
       - spec.md open regression examples and Stage 4.5 Section 8 12 diagnostic phrases
  3. Zero family_id / doc_id / sequence_id collisions with v2 or internal duplication.
  4. Strict v3 size, language/task/domain/passage/target-char/phenomena quotas.
  5. manifest.json metadata and SHA256SUMS cryptographic integrity.
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import re
import sys
from typing import Any


VALID_LANGUAGES = ("ru", "ru_en", "en")
VALID_DOMAINS = ("messaging", "assistant", "work", "everyday")
VALID_TASKS = ("completion", "next_word", "abstain")
VALID_ABSTAIN_KINDS = ("forbid", "low_utility")

FORBID_ONLY_PHENOMENA = frozenset({
    "url",
    "file_path",
    "email",
    "code",
    "cli_flag",
    "typo",
    "unknown_word",
    "fused_word",
    "double_space",
    "finished_word",
    "right_text",
    "secure_field",
    "window_switched",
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
    "business_russian",
    "colloquial",
    "request",
    "qa",
    "short_message",
    "long_sentence",
    "ambiguous_continuation",
    "typo",
    "unknown_word",
    "url",
    "file_path",
    "code",
    "finished_word",
    "right_text",
    "secure_field",
    "window_switched",
)

REQUIRED_RU_EN_PHENOMENA = (
    "ru_to_en",
    "en_to_ru",
    "casing",
    "tech_term",
    "brand",
)

# Minimum quotas for Section 12 independent sealed holdout v3
MIN_TOTAL_POSITIONS = 1000
MAX_TOTAL_POSITIONS = 1250
MIN_LANG_COUNTS = {"ru": 700, "ru_en": 175, "en": 175}
MIN_PASSAGES = 100
MIN_PASSAGE_TARGET_CHARS = 15000
MIN_UNIQUE_FAMILIES = 300
MIN_UNIQUE_DOCS = 300
MIN_ALTERNATIVES_POSITIONS = 100

# Open regression examples from plans/prediction-quality/spec.md & implementation-plan.md
SPEC_OPEN_EXAMPLE_SUBSTRINGS = (
    "более качественные дороги",
    "нужны новые ботинки",
    "по изменению климата",
    "нужны качественные предлож",
    "рассмотрим ваше предлож",
    "ваше предлож",
    "ваши предлож",
    "нет новых предлож",
    "нет предлож",
    "к новому проект",
    "о новом проект",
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

# 12 diagnostic phrases from Stage 4.5 Section 8 (kept strictly excluded from sealed holdout v3)
STAGE_4_5_DIAGNOSTIC_PHRASES = (
    "хочу более качественные",
    "нужны качественные предлож",
    "рассмотрим ваше предлож",
    "нет новых предлож",
    "спасибо за обратную",
    "проверь сборку в xco",
    "привет как дела",
    "добрый день коллеги",
    "отправлю на согласование",
    "по итогам встречи",
    "на следующей неделе",
    "не могли бы",
)

V2_SPLIT_RELATIVE_PATHS = (
    "Tests/PredictionEval/datasets/v2/dev.json",
    "Tests/PredictionEval/datasets/v2/calibration.json",
    "Tests/PredictionEval/datasets/v2/holdout_sealed.json",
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

STOP_WORDS = frozenset({
    # RU function words
    "и", "в", "во", "не", "что", "он", "на", "я", "с", "со", "как", "а", "то", "все", "всё",
    "она", "так", "его", "но", "да", "ты", "к", "у", "же", "вы", "за", "бы", "по", "только",
    "ее", "её", "мне", "было", "вот", "от", "меня", "еще", "ещё", "нет", "о", "из", "ему",
    "теперь", "когда", "даже", "ну", "вдруг", "ли", "если", "уже", "или", "ни", "быть", "был",
    "него", "до", "вас", "нибудь", "опять", "уж", "вам", "ведь", "там", "потом", "себя", "ничего",
    "ей", "может", "они", "тут", "где", "есть", "надо", "ней", "для", "мы", "тебя", "их", "чем",
    "была", "сам", "чтоб", "без", "будто", "чего", "раз", "тоже", "себе", "под", "будет", "ж",
    "тогда", "кто", "этот", "того", "потому", "этого", "какой", "совсем", "ним", "здесь", "этом",
    "один", "почти", "мой", "тем", "чтобы", "нее", "неё", "сейчас", "были", "куда", "зачем",
    "всех", "никогда", "можно", "при", "наконец", "два", "об", "другой", "хоть", "после", "над",
    "больше", "тот", "через", "эти", "нас", "про", "всего", "них", "какая", "много", "разве",
    "три", "эту", "моя", "впрочем", "хорошо", "свою", "этой", "перед", "иногда", "лучше", "чуть",
    "том", "нельзя", "такой", "им", "более", "всегда", "конечно", "всю", "между", "это",
    # EN function words
    "the", "be", "to", "of", "and", "a", "in", "that", "have", "i", "it", "for", "not", "on",
    "with", "he", "as", "you", "do", "at", "this", "but", "his", "by", "from", "they", "we",
    "say", "her", "she", "or", "an", "will", "my", "one", "all", "would", "there", "their",
    "what", "so", "up", "out", "if", "about", "who", "get", "which", "go", "me", "when", "can",
    "no", "just", "him", "into", "your", "some", "could", "them", "than", "then", "now", "only",
    "its", "also", "are", "is", "was", "were", "has", "had", "did", "does",
})

# Light suffix lists for deterministic RU/EN stem-phrase paraphrase detection
RU_SUFFIXES = (
    "иями", "ями", "ами", "иях", "ием", "ого", "его", "ому", "ему", "ыми", "ими", "оей", "еей",
    "ать", "ять", "ить", "еть", "ова", "ева", "ени", "ани", "ост",
    "ов", "ев", "ей", "ой", "ий", "ый", "ая", "яя", "ое", "ее", "ые", "ие", "ую", "юю",
    "ом", "ем", "ам", "ям", "ах", "ях", "им", "ым", "их", "ых", "ть", "ся", "сь", "ла", "ли", "ло",
    "ет", "ит", "ут", "ют", "ат", "ят", "ем", "им", "иш", "еш",
    "а", "я", "о", "е", "у", "ю", "ы", "и", "ь",
)

EN_SUFFIXES = ("ingly", "edly", "ation", "ition", "ment", "ness", "able", "ible", "ing", "ied", "ies", "ed", "es", "ly", "s")


def normalize_text(text: str) -> str:
    return " ".join(WORD_RE.findall(text.lower().replace("ё", "е")))


def normalize_text_exact_yo(text: str) -> str:
    return " ".join(WORD_RE.findall(text.lower()))


def normalize_words(text: str) -> list[str]:
    return WORD_RE.findall(text.lower().replace("ё", "е"))


def stem_word(word: str) -> str:
    w = word.lower().replace("ё", "е")
    if len(w) <= 3:
        return w
    if any("а" <= ch <= "я" for ch in w):
        for suf in RU_SUFFIXES:
            if w.endswith(suf) and len(w) - len(suf) >= 3:
                return w[: -len(suf)]
        return w
    for suf in EN_SUFFIXES:
        if w.endswith(suf) and len(w) - len(suf) >= 3:
            return w[: -len(suf)]
    return w


def stem_sequence(words: list[str]) -> list[str]:
    return [stem_word(w) for w in words]


def content_stems(words: list[str]) -> frozenset[str]:
    return frozenset(stem_word(w) for w in words if w not in STOP_WORDS and len(w) >= 3)


def ngrams(seq: list[str], n: int) -> set[tuple[str, ...]]:
    if len(seq) < n:
        return set()
    return {tuple(seq[i : i + n]) for i in range(len(seq) - n + 1)}


def jaccard(a: set[Any] | frozenset[Any], b: set[Any] | frozenset[Any]) -> float:
    if not a or not b:
        return 0.0
    inter = len(a & b)
    if inter == 0:
        return 0.0
    return inter / len(a | b)


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


class ReferenceIndex:
    """Fast inverted index of v2 + legacy fixtures for exact & near-duplicate/paraphrase detection."""

    def __init__(self) -> None:
        self.v2_families: dict[str, str] = {}
        self.v2_docs: dict[str, str] = {}
        self.v2_sequences: dict[str, str] = {}
        self.exact_lefts: dict[str, str] = {}
        self.exact_fulls: dict[str, str] = {}
        self.records: list[dict[str, Any]] = []
        self.word_3gram_idx: dict[tuple[str, ...], list[int]] = defaultdict(list)
        self.stem_4gram_idx: dict[tuple[str, ...], list[int]] = defaultdict(list)
        self.content_stem_idx: dict[str, list[int]] = defaultdict(list)
        self.phrases_one: dict[str, str] = {}
        self.phrases_two: dict[str, str] = {}
        self.phrases_infill: dict[str, str] = {}

    def add_reference_text(self, text: str, source: str, record_kind: str = "full") -> None:
        words = normalize_words(text)
        if not words:
            return
        norm = " ".join(words)
        if record_kind == "left":
            self.exact_lefts.setdefault(norm, source)
        else:
            self.exact_fulls.setdefault(norm, source)

        stems = stem_sequence(words)
        w3 = ngrams(words, 3)
        w2 = ngrams(words, 2)
        s4 = ngrams(stems, 4)
        c_stems = content_stems(words)

        rec_id = len(self.records)
        self.records.append({
            "source": source,
            "norm": norm,
            "words": words,
            "w2": w2,
            "w3": w3,
            "s4": s4,
            "c_stems": c_stems,
        })
        for g in w3:
            self.word_3gram_idx[g].append(rec_id)
        for g in s4:
            self.stem_4gram_idx[g].append(rec_id)
        for st in c_stems:
            self.content_stem_idx[st].append(rec_id)

    def check_overlap(
        self,
        text: str,
        *,
        is_passage: bool = False,
        ngram3_jaccard_threshold: float = 0.45,
        ngram2_jaccard_threshold: float = 0.55,
        stem_jaccard_threshold: float = 0.60,
    ) -> list[str]:
        """Return list of overlap violations against all indexed reference texts."""
        hits: list[str] = []
        words = normalize_words(text)
        if not words:
            return hits
        norm = " ".join(words)
        stems = stem_sequence(words)
        w3 = ngrams(words, 3)
        w2 = ngrams(words, 2)
        s4 = ngrams(stems, 4)
        c_stems = content_stems(words)

        # 1. Exact stem 4-gram contiguous phrase match (catches morphological paraphrases)
        matched_stem4_sources: set[str] = set()
        for g in s4:
            if g in self.stem_4gram_idx:
                rec = self.records[self.stem_4gram_idx[g][0]]
                src = rec["source"]
                if src not in matched_stem4_sources:
                    matched_stem4_sources.add(src)
                    hits.append(
                        f"near-duplicate/stem-phrase overlap with {src}: shared 4-stem phrase {' '.join(g)!r}"
                    )
                    if len(hits) >= 2:
                        return hits

        # 2. Candidate records sharing at least one 3-gram or >= 3 content stems
        candidate_ids: Counter[int] = Counter()
        for g in w3:
            for rid in self.word_3gram_idx.get(g, ()):
                candidate_ids[rid] += 2
        for st in c_stems:
            for rid in self.content_stem_idx.get(st, ()):
                candidate_ids[rid] += 1

        for rid, _score in candidate_ids.most_common(40):
            rec = self.records[rid]
            src = rec["source"]
            if len(w3) >= 2 and len(rec["w3"]) >= 2:
                j3 = jaccard(w3, rec["w3"])
                if j3 >= ngram3_jaccard_threshold:
                    hits.append(
                        f"near-duplicate 3-gram Jaccard={j3:.2f} (>={ngram3_jaccard_threshold}) with {src}"
                    )
                    return hits
            if not is_passage and len(words) >= 4 and len(rec["words"]) >= 4:
                j2 = jaccard(w2, rec["w2"])
                if j2 >= ngram2_jaccard_threshold:
                    hits.append(
                        f"near-duplicate 2-gram Jaccard={j2:.2f} (>={ngram2_jaccard_threshold}) with {src}"
                    )
                    return hits
            if len(c_stems) >= 4 and len(rec["c_stems"]) >= 4:
                js = jaccard(c_stems, rec["c_stems"])
                if js >= stem_jaccard_threshold:
                    hits.append(
                        f"paraphrase content-stem Jaccard={js:.2f} (>={stem_jaccard_threshold}) with {src}"
                    )
                    return hits

        return hits


def load_reference_index(repo_root: Path) -> ReferenceIndex:
    idx = ReferenceIndex()

    # 1. tools/next-word-phrases.json
    phrases_path = repo_root / "tools/next-word-phrases.json"
    if phrases_path.exists():
        raw = json.loads(phrases_path.read_text(encoding="utf-8"))
        idx.phrases_one = {normalize_text_exact_yo(k): normalize_text_exact_yo(v) for k, v in raw.get("one", {}).items()}
        idx.phrases_two = {normalize_text_exact_yo(k): normalize_text_exact_yo(v) for k, v in raw.get("two", {}).items()}
        idx.phrases_infill = {
            normalize_text_exact_yo(k): normalize_text_exact_yo(v) for k, v in raw.get("infill", {}).items()
        }

    # 2. Existing PredictionEval & Resources fixtures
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
            if prompt:
                idx.add_reference_text(prompt, rel, record_kind="left")
            if prompt + ref:
                idx.add_reference_text(prompt + ref, rel, record_kind="full")
            for alt in row.get("alternatives", []) or []:
                idx.add_reference_text(prompt + alt, rel, record_kind="full")

    # 3. ALL v2 splits (dev.json, calibration.json, holdout_sealed.json) — positions & passages
    for rel in V2_SPLIT_RELATIVE_PATHS:
        p = repo_root / rel
        if not p.exists():
            continue
        data = json.loads(p.read_text(encoding="utf-8"))
        for pas in data.get("passages", []):
            seq_id = pas.get("sequence_id")
            if seq_id:
                idx.v2_sequences[seq_id] = rel
            doc_id = pas.get("doc_id")
            if doc_id:
                idx.v2_docs[doc_id] = rel
            fam_id = pas.get("family_id")
            if fam_id:
                idx.v2_families[fam_id] = rel
            ft = pas.get("full_target_text", "")
            if ft:
                idx.add_reference_text(ft, f"{rel}:{seq_id}", record_kind="full")
        for pos in data.get("positions", []):
            fam_id = pos.get("family_id")
            doc_id = pos.get("doc_id")
            pid = pos.get("id", "?")
            if fam_id:
                idx.v2_families[fam_id] = rel
            if doc_id:
                idx.v2_docs[doc_id] = rel
            left = pos.get("left_context", "")
            exp = pos.get("expected") or ""
            src = f"{rel}:{pid}"
            if left:
                idx.add_reference_text(left, src, record_kind="left")
            if left + exp:
                idx.add_reference_text(left + exp, src, record_kind="full")

    return idx


def _check_position_schema(pos: dict[str, Any], errors: list[str]) -> None:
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
    if pos["split"] != "holdout":
        errors.append(f"[{pid}] split '{pos['split']}' must be 'holdout'")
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
                errors.append(f"[{pid}] completion expected suffix '{expected}' shorter than 2 chars")
        elif pos["task"] == "next_word":
            if prefix != "":
                errors.append(f"[{pid}] next_word position must have empty prefix (got {prefix!r})")
            if left[-1] not in (" ", "\u00a0"):
                errors.append(f"[{pid}] next_word left_context must end with space")
            if isinstance(expected, str) and expected and expected[0].isspace():
                errors.append(f"[{pid}] next_word expected cannot start with whitespace")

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

    if isinstance(right_text, str) and right_text:
        rt_stripped = right_text.strip()
        if left.endswith(right_text) or (len(rt_stripped) >= 4 and left.endswith(rt_stripped)):
            errors.append(f"[{pid}] right_context_bleed: right_text leaked into left_context")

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


def _check_passages(
    dataset: dict[str, Any],
    ref_index: ReferenceIndex,
    errors: list[str],
) -> tuple[int, int]:
    passages = dataset.get("passages", [])
    positions = dataset.get("positions", [])
    pos_by_id = {p["id"]: p for p in positions if "id" in p}
    passage_by_seq: dict[str, dict[str, Any]] = {}
    passage_families: dict[str, str] = {}
    passage_docs: dict[str, str] = {}
    replay_passage_count = 0
    total_target_chars = 0

    for pas in passages:
        seq_id = pas.get("sequence_id", "<missing>")
        if seq_id in passage_by_seq:
            errors.append(f"[{seq_id}] duplicate sequence_id in passages")
            continue
        passage_by_seq[seq_id] = pas

        for field in ("sequence_id", "doc_id", "family_id", "split", "language", "domain", "full_target_text", "position_ids"):
            if field not in pas:
                errors.append(f"[{seq_id}] passage missing required field '{field}'")
                return replay_passage_count, total_target_chars

        if pas["split"] != "holdout":
            errors.append(f"[{seq_id}] passage split '{pas['split']}' != 'holdout'")

        fam = pas["family_id"]
        doc = pas["doc_id"]
        if fam in passage_families:
            errors.append(f"[{seq_id}] duplicate family_id '{fam}' across passages (already used by {passage_families[fam]})")
        passage_families[fam] = seq_id
        if doc in passage_docs:
            errors.append(f"[{seq_id}] duplicate doc_id '{doc}' across passages (already used by {passage_docs[doc]})")
        passage_docs[doc] = seq_id

        if seq_id in ref_index.v2_sequences:
            errors.append(f"[{seq_id}] sequence_id collides with {ref_index.v2_sequences[seq_id]}")
        if fam in ref_index.v2_families:
            errors.append(f"[{seq_id}] family_id '{fam}' collides with {ref_index.v2_families[fam]}")
        if doc in ref_index.v2_docs:
            errors.append(f"[{seq_id}] doc_id '{doc}' collides with {ref_index.v2_docs[doc]}")

        full_text = pas["full_target_text"]
        pos_ids = pas["position_ids"]
        if not isinstance(full_text, str) or not full_text:
            errors.append(f"[{seq_id}] passage full_target_text must be non-empty")
            continue
        if not isinstance(pos_ids, list) or len(pos_ids) < 2:
            errors.append(f"[{seq_id}] passage must have at least 2 positions")
            continue

        # Anti-leakage check on passage full_target_text
        for hit in ref_index.check_overlap(full_text, is_passage=True):
            errors.append(f"[{seq_id}] passage leakage: {hit}")

        replay_eligible = pas.get("replay_eligible", True)
        if replay_eligible:
            replay_passage_count += 1
            total_target_chars += len(full_text)

        prev_step = -1
        prev_caret = -1
        prev_pos_end = -1
        prev_left = ""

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

    for p in positions:
        seq_id = p.get("sequence_id")
        if seq_id is not None:
            if seq_id not in passage_by_seq:
                errors.append(f"[{p.get('id')}] references missing passage sequence_id '{seq_id}'")
            elif p.get("id") not in passage_by_seq[seq_id].get("position_ids", []):
                errors.append(f"[{p.get('id')}] missing from passage '{seq_id}' position_ids")

    return replay_passage_count, total_target_chars


def _check_position_anti_leakage(pos: dict[str, Any], ref_index: ReferenceIndex, errors: list[str]) -> None:
    pid = pos["id"]
    left = pos["left_context"]
    expected = pos["expected"] or ""
    full = left + expected
    norm_left = normalize_text(left)
    norm_full = normalize_text(full)
    norm_left_yo = normalize_text_exact_yo(left)
    norm_full_yo = normalize_text_exact_yo(full)
    norm_exp_yo = normalize_text_exact_yo(expected)
    left_words_yo = WORD_RE.findall(left.lower())

    # 1. tools/next-word-phrases.json
    if pos["task"] == "next_word":
        if len(left_words_yo) >= 1:
            w1 = left_words_yo[-1]
            if ref_index.phrases_one.get(w1) == norm_exp_yo and norm_exp_yo:
                errors.append(f"[{pid}] next-word-phrases.json leakage (one): '{w1}' -> '{norm_exp_yo}'")
        if len(left_words_yo) >= 2:
            w2 = f"{left_words_yo[-2]} {left_words_yo[-1]}"
            if w2 in ref_index.phrases_two:
                errors.append(
                    f"[{pid}] next-word-phrases.json leakage (two key): '{w2}' (target '{norm_exp_yo}')"
                )

    for k, v in ref_index.phrases_two.items():
        phrase = f"{k} {v}".strip()
        if phrase and f" {phrase} " in f" {norm_full_yo} ":
            errors.append(f"[{pid}] next-word-phrases.json phrase leakage: '{phrase}'")
    for k, v in ref_index.phrases_infill.items():
        if k and v and f" {k} " in f" {norm_full_yo} ":
            errors.append(f"[{pid}] next-word-phrases.json infill leakage: '{k}'")

    # 2. Exact match against v2 (dev/cal/holdout_sealed) and existing fixtures
    if norm_left in ref_index.exact_lefts:
        errors.append(
            f"[{pid}] exact left_context leakage with {ref_index.exact_lefts[norm_left]}: '{norm_left}'"
        )
    if norm_full in ref_index.exact_fulls:
        errors.append(
            f"[{pid}] exact full-text leakage with {ref_index.exact_fulls[norm_full]}: '{norm_full}'"
        )

    # 3. Near-duplicate / paraphrase check against v2 (dev/cal/holdout_sealed) and existing fixtures
    for hit in ref_index.check_overlap(full, is_passage=False):
        errors.append(f"[{pid}] v2/fixture leakage: {hit}")

    # 4. spec.md open regression examples
    low_left = left.lower()
    low_full = full.lower()
    for sub in SPEC_OPEN_EXAMPLE_SUBSTRINGS:
        if sub in low_full or sub in norm_full_yo or sub in low_left:
            errors.append(f"[{pid}] spec open_example leakage: matched '{sub}'")
    for tail in SPEC_OPEN_CONTEXT_TAILS:
        if norm_left_yo.endswith(tail):
            errors.append(f"[{pid}] spec open_example tail leakage: left_context ends with '{tail}'")

    # 5. Stage 4.5 Section 8 12 diagnostic phrases
    for diag in STAGE_4_5_DIAGNOSTIC_PHRASES:
        diag_norm = normalize_text(diag)
        if diag in low_full or diag_norm in norm_full or diag in low_left:
            errors.append(f"[{pid}] stage4.5 diagnostic_phrase leakage: matched '{diag}'")


def validate_dataset(
    dataset: dict[str, Any],
    repo_root: Path,
    strict_counts: bool = True,
    ref_index: ReferenceIndex | None = None,
) -> list[str]:
    errors: list[str] = []

    if dataset.get("sealed") is not True:
        errors.append("holdout_v3_sealed.json must have sealed=true")
    if dataset.get("split") != "holdout":
        errors.append(f"dataset split must be 'holdout', got {dataset.get('split')!r}")

    positions = dataset.get("positions")
    passages = dataset.get("passages")
    if not isinstance(positions, list):
        errors.append("positions must be a list")
        return errors
    if not isinstance(passages, list):
        errors.append("passages must be a list")
        return errors

    if ref_index is None:
        ref_index = load_reference_index(repo_root)

    seen_ids: set[str] = set()
    seen_pos_keys: dict[tuple[str, str], str] = {}
    seen_norm_left_fam: dict[str, str] = {}
    seen_norm_full_fam: dict[str, str] = {}
    family_to_docs: dict[str, set[str]] = defaultdict(set)
    doc_to_families: dict[str, set[str]] = defaultdict(set)
    unique_families: set[str] = set()
    unique_docs: set[str] = set()

    lang_task: dict[str, Counter[str]] = {lang: Counter() for lang in VALID_LANGUAGES}
    ru_domain_task: dict[str, Counter[str]] = {d: Counter() for d in VALID_DOMAINS}
    abstain_kinds_by_lang: dict[str, set[str]] = defaultdict(set)
    ru_phenomena: set[str] = set()
    ru_en_phenomena: set[str] = set()
    all_phenomena: set[str] = set()
    alts_count = 0

    for pos in positions:
        _check_position_schema(pos, errors)
        pid = pos.get("id")
        if not isinstance(pid, str):
            continue
        if pid in seen_ids:
            errors.append(f"[{pid}] duplicate position id")
        seen_ids.add(pid)

        fam = pos.get("family_id")
        doc = pos.get("doc_id")
        if isinstance(fam, str):
            unique_families.add(fam)
            if fam in ref_index.v2_families:
                errors.append(f"[{pid}] family_id '{fam}' collides with {ref_index.v2_families[fam]}")
        if isinstance(doc, str):
            unique_docs.add(doc)
            if doc in ref_index.v2_docs:
                errors.append(f"[{pid}] doc_id '{doc}' collides with {ref_index.v2_docs[doc]}")
        if isinstance(fam, str) and isinstance(doc, str):
            family_to_docs[fam].add(doc)
            doc_to_families[doc].add(fam)

        left = pos.get("left_context", "")
        right = pos.get("right_text") or ""
        pos_key = (left, right)
        if pos_key in seen_pos_keys:
            errors.append(f"[{pid}] duplicate (left_context, right_text) with {seen_pos_keys[pos_key]}")
        seen_pos_keys[pos_key] = pid

        norm_l = normalize_text(left)
        if norm_l and isinstance(fam, str):
            prev_fam = seen_norm_left_fam.get(norm_l)
            if prev_fam is not None and prev_fam != fam:
                errors.append(
                    f"[{pid}] cross-family duplicate left_context '{norm_l}' (families {prev_fam} and {fam})"
                )
            seen_norm_left_fam.setdefault(norm_l, fam)

        norm_f = normalize_text(left + (pos.get("expected") or ""))
        if norm_f and isinstance(fam, str):
            prev_fam = seen_norm_full_fam.get(norm_f)
            if prev_fam is not None and prev_fam != fam:
                errors.append(
                    f"[{pid}] cross-family duplicate full_text '{norm_f}' (families {prev_fam} and {fam})"
                )
            seen_norm_full_fam.setdefault(norm_f, fam)

        if isinstance(left, str) and pos.get("task") in VALID_TASKS:
            _check_position_anti_leakage(pos, ref_index, errors)

        lang = pos.get("language")
        task = pos.get("task")
        domain = pos.get("domain")
        if lang in VALID_LANGUAGES and task in VALID_TASKS:
            lang_task[lang][task] += 1
            if task == "abstain" and pos.get("abstain_kind") in VALID_ABSTAIN_KINDS:
                abstain_kinds_by_lang[lang].add(pos["abstain_kind"])
            if lang == "ru" and domain in VALID_DOMAINS:
                ru_domain_task[domain][task] += 1
            if isinstance(pos.get("phenomena"), list):
                all_phenomena.update(pos["phenomena"])
                if lang == "ru":
                    ru_phenomena.update(pos["phenomena"])
                elif lang == "ru_en":
                    ru_en_phenomena.update(pos["phenomena"])
            if task != "abstain" and pos.get("acceptable_alternatives"):
                alts_count += 1

    # Zero cross-document/family leaks: a single doc_id must belong to exactly one family_id
    for doc, fams in doc_to_families.items():
        if len(fams) > 1:
            errors.append(f"cross-family document leak: doc_id '{doc}' spans multiple families {sorted(fams)}")

    replay_passages, total_target_chars = _check_passages(dataset, ref_index, errors)

    if strict_counts:
        total = len(positions)
        if total < MIN_TOTAL_POSITIONS or total > MAX_TOTAL_POSITIONS:
            errors.append(
                f"total positions {total} outside required range [{MIN_TOTAL_POSITIONS}, {MAX_TOTAL_POSITIONS}]"
            )
        for lang, min_n in MIN_LANG_COUNTS.items():
            got = sum(lang_task[lang].values())
            if got < min_n:
                errors.append(f"language '{lang}' count {got} < required minimum {min_n}")
            for task in VALID_TASKS:
                if lang_task[lang][task] < 20:
                    errors.append(f"language '{lang}' task '{task}' count {lang_task[lang][task]} < 20")
            if abstain_kinds_by_lang[lang] != set(VALID_ABSTAIN_KINDS):
                errors.append(
                    f"language '{lang}' must include both forbid and low_utility abstain kinds "
                    f"(got {sorted(abstain_kinds_by_lang[lang])})"
                )
        for dom in VALID_DOMAINS:
            dom_total = sum(ru_domain_task[dom].values())
            if dom_total < 150:
                errors.append(f"RU domain '{dom}' count {dom_total} < required minimum 150")
        if replay_passages < MIN_PASSAGES:
            errors.append(f"replay passages {replay_passages} < required minimum {MIN_PASSAGES}")
        if total_target_chars < MIN_PASSAGE_TARGET_CHARS:
            errors.append(
                f"total passage target chars {total_target_chars} < required minimum {MIN_PASSAGE_TARGET_CHARS}"
            )
        if len(unique_families) < MIN_UNIQUE_FAMILIES:
            errors.append(f"unique family_id count {len(unique_families)} < required minimum {MIN_UNIQUE_FAMILIES}")
        if len(unique_docs) < MIN_UNIQUE_DOCS:
            errors.append(f"unique doc_id count {len(unique_docs)} < required minimum {MIN_UNIQUE_DOCS}")
        if alts_count < MIN_ALTERNATIVES_POSITIONS:
            errors.append(
                f"positions with acceptable_alternatives ({alts_count}) < required minimum {MIN_ALTERNATIVES_POSITIONS}"
            )

        missing_ru = sorted(set(REQUIRED_RU_PHENOMENA) - ru_phenomena)
        if missing_ru:
            errors.append(f"missing required RU phenomena/categories: {missing_ru}")
        missing_ru_en = sorted(set(REQUIRED_RU_EN_PHENOMENA) - ru_en_phenomena)
        if missing_ru_en:
            errors.append(f"missing required RU/EN phenomena: {missing_ru_en}")

    return errors


def validate_directory(
    dataset_dir: Path,
    repo_root: Path,
    strict_counts: bool = True,
) -> list[str]:
    errors: list[str] = []
    holdout_path = dataset_dir / "holdout_v3_sealed.json"
    dataset: dict[str, Any] | None = None
    if not holdout_path.exists():
        errors.append("missing holdout_v3_sealed.json")
    else:
        dataset = json.loads(holdout_path.read_text(encoding="utf-8"))

    manifest_path = dataset_dir / "manifest.json"
    if not manifest_path.exists():
        errors.append("missing manifest.json")
    else:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        for key in (
            "dataset_version",
            "schema_version",
            "created_at",
            "seed",
            "provenance",
            "license",
            "holdout_policy",
            "quotas",
            "files",
        ):
            if key not in manifest or manifest[key] in (None, "", {}, []):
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
    if not sums_path.exists():
        errors.append("missing SHA256SUMS")
    else:
        seen_sum_files: set[str] = set()
        for line in sums_path.read_text(encoding="utf-8").splitlines():
            line = line.strip()
            if not line:
                continue
            parts = line.split()
            if len(parts) != 2:
                errors.append(f"malformed SHA256SUMS line: {line!r}")
                continue
            expected_hash, fname = parts
            seen_sum_files.add(fname)
            fpath = dataset_dir / fname
            if not fpath.exists():
                errors.append(f"SHA256SUMS references missing file '{fname}'")
                continue
            actual_hash = sha256_file(fpath)
            if expected_hash != actual_hash:
                errors.append(f"SHA256SUMS checksum mismatch for '{fname}'")
        for required_file in ("holdout_v3_sealed.json", "manifest.json"):
            if required_file not in seen_sum_files:
                errors.append(f"SHA256SUMS missing entry for '{required_file}'")

    if dataset is not None:
        errors.extend(validate_dataset(dataset, repo_root=repo_root, strict_counts=strict_counts))

    return errors


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Validate Keyboop v3 independent sealed holdout dataset and zero-leakage invariants."
    )
    parser.add_argument(
        "dataset_dir",
        nargs="?",
        default=str(Path(__file__).resolve().parent),
        help="Path to v3_holdout directory containing holdout_v3_sealed.json, manifest.json, SHA256SUMS",
    )
    parser.add_argument("--no-strict-counts", action="store_true", help="Skip strict v3 quota checks")
    args = parser.parse_args(argv)

    repo_root = Path(__file__).resolve().parents[4]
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
