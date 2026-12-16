"""Shared helpers for building the synthetic v2 Keyboop prediction benchmark."""

from __future__ import annotations

import re
from typing import Any


MARKER_RE = re.compile(r"\{\{([cna]):(.*?)\}\}")


def parse_passage(
    *,
    seq_id: str,
    doc_id: str,
    family_id: str,
    split: str,
    language: str,
    domain: str,
    annotated_text: str,
    prior_turns: list[dict[str, Any]] | None = None,
    turn_index: int = 0,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    """Parse an inline-annotated passage into (passage_dict, list_of_position_dicts).

    Supported markers:
      {{c:prefix|suffix|alt1;alt2|tag1,tag2}}
      {{n:word|alt1;alt2|tag1,tag2}}
      {{a:forbid_or_low_utility|prefix_or_empty|tag1,tag2}}
    """
    full_parts: list[str] = []
    positions: list[dict[str, Any]] = []
    cursor = 0
    current_len = 0
    step_idx = 0

    for m in MARKER_RE.finditer(annotated_text):
        literal = annotated_text[cursor : m.start()]
        full_parts.append(literal)
        current_len += len(literal)
        kind = m.group(1)
        payload = m.group(2)

        pid = f"{seq_id}-s{step_idx}"
        if kind == "c":
            prefix, suffix, alts_raw, tags_raw = payload.split("|")
            full_parts.append(prefix)
            current_len += len(prefix)
            caret = current_len
            full_parts.append(suffix)
            current_len += len(suffix)
            alts = [a for a in alts_raw.split(";") if a]
            tags = [t.strip() for t in tags_raw.split(",") if t.strip()]
            pos = {
                "id": pid,
                "family_id": family_id,
                "doc_id": doc_id,
                "split": split,
                "language": language,
                "domain": domain,
                "task": "completion",
                "abstain_kind": None,
                "left_context": None,  # filled after full_target_text assembled
                "prefix": prefix,
                "expected": suffix,
                "acceptable_alternatives": alts,
                "phenomena": tags,
                "sequence_id": seq_id,
                "step_index": step_idx,
                "caret_offset": caret,
                "target_span": [caret, caret + len(suffix)],
                "right_text": None,
            }
        elif kind == "n":
            word, alts_raw, tags_raw = payload.split("|")
            caret = current_len
            full_parts.append(word)
            current_len += len(word)
            alts = [a for a in alts_raw.split(";") if a]
            tags = [t.strip() for t in tags_raw.split(",") if t.strip()]
            pos = {
                "id": pid,
                "family_id": family_id,
                "doc_id": doc_id,
                "split": split,
                "language": language,
                "domain": domain,
                "task": "next_word",
                "abstain_kind": None,
                "left_context": None,
                "prefix": "",
                "expected": word,
                "acceptable_alternatives": alts,
                "phenomena": tags,
                "sequence_id": seq_id,
                "step_index": step_idx,
                "caret_offset": caret,
                "target_span": [caret, caret + len(word)],
                "right_text": None,
            }
        elif kind == "a":
            abstain_kind, prefix, tags_raw = payload.split("|")
            if prefix:
                full_parts.append(prefix)
                current_len += len(prefix)
            caret = current_len
            tags = [t.strip() for t in tags_raw.split(",") if t.strip()]
            pos = {
                "id": pid,
                "family_id": family_id,
                "doc_id": doc_id,
                "split": split,
                "language": language,
                "domain": domain,
                "task": "abstain",
                "abstain_kind": abstain_kind,
                "left_context": None,
                "prefix": prefix,
                "expected": None,
                "acceptable_alternatives": [],
                "phenomena": tags,
                "sequence_id": seq_id,
                "step_index": step_idx,
                "caret_offset": caret,
                "target_span": [caret, caret],
                "right_text": None,
            }
        else:
            raise ValueError(f"Unknown marker kind: {kind}")

        if prior_turns:
            pos["turn_index"] = turn_index
            pos["prior_turns"] = prior_turns
        positions.append(pos)
        step_idx += 1
        cursor = m.end()

    full_parts.append(annotated_text[cursor:])
    full_target_text = "".join(full_parts)

    for pos in positions:
        pos["left_context"] = full_target_text[: pos["caret_offset"]]

    passage = {
        "sequence_id": seq_id,
        "doc_id": doc_id,
        "family_id": family_id,
        "split": split,
        "language": language,
        "domain": domain,
        "full_target_text": full_target_text,
        "position_ids": [p["id"] for p in positions],
        "replay_eligible": True,
    }
    return passage, positions


def make_standalone(
    *,
    pos_id: str,
    family_id: str,
    doc_id: str,
    split: str,
    language: str,
    domain: str,
    task: str,
    left_context: str,
    prefix: str,
    expected: str | None,
    phenomena: list[str],
    abstain_kind: str | None = None,
    alternatives: list[str] | None = None,
    right_text: str | None = None,
    field_context: dict[str, Any] | None = None,
    turn_index: int | None = None,
    prior_turns: list[dict[str, Any]] | None = None,
) -> dict[str, Any]:
    item: dict[str, Any] = {
        "id": pos_id,
        "family_id": family_id,
        "doc_id": doc_id,
        "split": split,
        "language": language,
        "domain": domain,
        "task": task,
        "abstain_kind": abstain_kind,
        "left_context": left_context,
        "prefix": prefix,
        "expected": expected,
        "acceptable_alternatives": alternatives or [],
        "phenomena": phenomena,
        "sequence_id": None,
        "step_index": None,
        "right_text": right_text,
    }
    if field_context:
        item["field_context"] = field_context
    if prior_turns is not None:
        item["turn_index"] = turn_index if turn_index is not None else 1
        item["prior_turns"] = prior_turns
    return item


def build_bucket(
    *,
    prefix_code: str,
    split: str,
    language: str,
    default_domain: str,
    passage_specs: list[dict[str, Any]],
    standalone_specs: list[dict[str, Any]],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    """Build passages and positions for one bucket (keeps every family & doc strictly in `split`)."""
    passages: list[dict[str, Any]] = []
    positions: list[dict[str, Any]] = []

    for idx, spec in enumerate(passage_specs, start=1):
        domain = spec.get("domain", default_domain)
        seq_id = f"seq-{prefix_code}-{split}-{idx:02d}"
        doc_id = f"doc-{prefix_code}-{split}-p{idx:02d}"
        fam_id = f"fam-{prefix_code}-{split}-p{idx:02d}"
        pas, pos_list = parse_passage(
            seq_id=seq_id,
            doc_id=doc_id,
            family_id=fam_id,
            split=split,
            language=language,
            domain=domain,
            annotated_text=spec["text"],
            prior_turns=spec.get("prior_turns"),
            turn_index=spec.get("turn_index", 1),
        )
        passages.append(pas)
        positions.extend(pos_list)

    for idx, spec in enumerate(standalone_specs, start=1):
        domain = spec.get("domain", default_domain)
        fam_suffix = spec["family"]
        fam_id = f"fam-{prefix_code}-{split}-{fam_suffix}"
        doc_id = f"doc-{prefix_code}-{split}-{spec.get('doc', f's{idx:02d}')}"
        pid = f"{prefix_code}-{split}-s{idx:02d}"
        positions.append(
            make_standalone(
                pos_id=pid,
                family_id=fam_id,
                doc_id=doc_id,
                split=split,
                language=language,
                domain=domain,
                task=spec["task"],
                left_context=spec["left"],
                prefix=spec.get("prefix", ""),
                expected=spec.get("expected"),
                phenomena=spec["tags"],
                abstain_kind=spec.get("abstain_kind"),
                alternatives=spec.get("alts"),
                right_text=spec.get("right_text"),
                field_context=spec.get("field_context"),
                turn_index=spec.get("turn_index"),
                prior_turns=spec.get("prior_turns"),
            )
        )

    return passages, positions
