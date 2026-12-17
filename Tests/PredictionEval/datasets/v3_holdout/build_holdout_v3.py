#!/usr/bin/env python3
"""Deterministic builder for Keyboop v3 independent sealed holdout benchmark (Stage 4.5 Section 12).

Writes:
  Tests/PredictionEval/datasets/v3_holdout/holdout_v3_sealed.json  (1,100 independent positions, 120 passages)
  Tests/PredictionEval/datasets/v3_holdout/manifest.json           (provenance, rights, seed, quotas, stats, SHA-256)
  Tests/PredictionEval/datasets/v3_holdout/SHA256SUMS              (checksums)

And immediately validates the output via validate_holdout_v3.py (strict quotas + zero-leakage checks).
"""

from __future__ import annotations

from collections import Counter
import hashlib
import json
from pathlib import Path
import random
import re
import sys
from typing import Any

V3_DIR = Path(__file__).resolve().parent
REPO_ROOT = V3_DIR.parents[3]
if str(V3_DIR) not in sys.path:
    sys.path.insert(0, str(V3_DIR))

import corpus_en
import corpus_ru_assistant
import corpus_ru_en
import corpus_ru_everyday
import corpus_ru_messaging
import corpus_ru_work
import validate_holdout_v3 as v3


DATASET_VERSION = "3.0.0"
SCHEMA_VERSION = "2.0"
CREATED_AT = "2026-12-17"
DETERMINISTIC_SEED = 45003

MARKER_RE = re.compile(r"\{\{([cna]):(.*?)\}\}")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def parse_passage(
    *,
    seq_id: str,
    doc_id: str,
    family_id: str,
    language: str,
    domain: str,
    annotated_text: str,
) -> tuple[dict[str, Any], list[dict[str, Any]]]:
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
                "split": "holdout",
                "language": language,
                "domain": domain,
                "task": "completion",
                "abstain_kind": None,
                "left_context": None,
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
                "split": "holdout",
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
                "split": "holdout",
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
        "split": "holdout",
        "language": language,
        "domain": domain,
        "full_target_text": full_target_text,
        "position_ids": [p["id"] for p in positions],
        "replay_eligible": True,
    }
    return passage, positions


def build_bucket(
    *,
    bucket_code: str,
    language: str,
    passage_specs: list[dict[str, Any]],
    standalone_specs: list[dict[str, Any]],
) -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    passages: list[dict[str, Any]] = []
    positions: list[dict[str, Any]] = []

    for idx, spec in enumerate(passage_specs, start=1):
        domain = spec["domain"]
        seq_id = f"v3-seq-{bucket_code}-{idx:02d}"
        doc_id = f"v3-doc-{bucket_code}-p{idx:02d}"
        fam_id = f"v3-fam-{bucket_code}-p{idx:02d}"
        pas, pos_list = parse_passage(
            seq_id=seq_id,
            doc_id=doc_id,
            family_id=fam_id,
            language=language,
            domain=domain,
            annotated_text=spec["text"],
        )
        passages.append(pas)
        positions.extend(pos_list)

    for idx, spec in enumerate(standalone_specs, start=1):
        domain = spec["domain"]
        fam_suffix = spec["family"]
        fam_id = f"v3-fam-{bucket_code}-{fam_suffix}"
        doc_id = f"v3-doc-{bucket_code}-s{idx:02d}"
        pid = f"v3-{bucket_code}-s{idx:02d}"
        item: dict[str, Any] = {
            "id": pid,
            "family_id": fam_id,
            "doc_id": doc_id,
            "split": "holdout",
            "language": language,
            "domain": domain,
            "task": spec["task"],
            "abstain_kind": spec.get("abstain_kind"),
            "left_context": spec["left"],
            "prefix": spec.get("prefix", ""),
            "expected": spec.get("expected"),
            "acceptable_alternatives": spec.get("alts") or [],
            "phenomena": spec["tags"],
            "sequence_id": None,
            "step_index": None,
            "right_text": spec.get("right_text"),
        }
        if spec.get("field_context"):
            item["field_context"] = spec["field_context"]
        positions.append(item)

    return passages, positions


def build_v3_dataset() -> dict[str, Any]:
    buckets = [
        ("ru-msg", "ru", corpus_ru_messaging.RU_MESSAGING_PASSAGES, corpus_ru_messaging.RU_MESSAGING_STANDALONE),
        ("ru-wrk", "ru", corpus_ru_work.RU_WORK_PASSAGES, corpus_ru_work.RU_WORK_STANDALONE),
        ("ru-ast", "ru", corpus_ru_assistant.RU_ASSISTANT_PASSAGES, corpus_ru_assistant.RU_ASSISTANT_STANDALONE),
        ("ru-evd", "ru", corpus_ru_everyday.RU_EVERYDAY_PASSAGES, corpus_ru_everyday.RU_EVERYDAY_STANDALONE),
        ("ru-en", "ru_en", corpus_ru_en.RU_EN_PASSAGES, corpus_ru_en.RU_EN_STANDALONE),
        ("en", "en", corpus_en.EN_PASSAGES, corpus_en.EN_STANDALONE),
    ]

    all_passages: list[dict[str, Any]] = []
    all_positions: list[dict[str, Any]] = []

    for code, lang, p_specs, s_specs in buckets:
        pas, pos = build_bucket(
            bucket_code=code,
            language=lang,
            passage_specs=p_specs,
            standalone_specs=s_specs,
        )
        all_passages.extend(pas)
        all_positions.extend(pos)

    # Deterministic seeded shuffle of passage order (while preserving step order inside each passage)
    # and standalone order so categories are interleaved cleanly without breaking replay ordering.
    rng = random.Random(DETERMINISTIC_SEED)
    rng.shuffle(all_passages)

    pos_by_id = {p["id"]: p for p in all_positions}
    ordered_positions: list[dict[str, Any]] = []
    for pas in all_passages:
        for pid in pas["position_ids"]:
            ordered_positions.append(pos_by_id[pid])
    standalone_positions = [p for p in all_positions if p["sequence_id"] is None]
    rng.shuffle(standalone_positions)
    ordered_positions.extend(standalone_positions)

    return {
        "schema_version": SCHEMA_VERSION,
        "dataset_version": DATASET_VERSION,
        "split": "holdout",
        "sealed": True,
        "passages": all_passages,
        "positions": ordered_positions,
    }


def compute_stats(dataset: dict[str, Any]) -> dict[str, Any]:
    positions = dataset["positions"]
    passages = dataset["passages"]
    by_lang_task: dict[str, Counter[str]] = {}
    ru_by_domain_task: dict[str, Counter[str]] = {}
    abstain_kinds: Counter[str] = Counter()
    phenomena_counts: Counter[str] = Counter()
    positions_in_passages = 0
    positions_with_alts = 0

    for p in positions:
        lang = p["language"]
        task = p["task"]
        dom = p["domain"]
        by_lang_task.setdefault(lang, Counter())[task] += 1
        if lang == "ru":
            ru_by_domain_task.setdefault(dom, Counter())[task] += 1
        if task == "abstain":
            abstain_kinds[p["abstain_kind"]] += 1
        elif p.get("acceptable_alternatives"):
            positions_with_alts += 1
        if p.get("sequence_id") is not None:
            positions_in_passages += 1
        for tag in p["phenomena"]:
            phenomena_counts[tag] += 1

    total_passage_chars = sum(len(pas["full_target_text"]) for pas in passages)

    return {
        "total_positions": len(positions),
        "total_passages": len(passages),
        "positions_in_passages": positions_in_passages,
        "standalone_positions": len(positions) - positions_in_passages,
        "total_passage_target_chars": total_passage_chars,
        "unique_families": len({p["family_id"] for p in positions}),
        "unique_documents": len({p["doc_id"] for p in positions}),
        "positions_with_acceptable_alternatives": positions_with_alts,
        "by_language_task": {k: dict(sorted(v.items())) for k, v in sorted(by_lang_task.items())},
        "ru_by_domain_task": {k: dict(sorted(v.items())) for k, v in sorted(ru_by_domain_task.items())},
        "abstain_kinds": dict(sorted(abstain_kinds.items())),
        "phenomena_counts": dict(sorted(phenomena_counts.items())),
    }


def write_v3_holdout(out_dir: Path) -> int:
    out_dir.mkdir(parents=True, exist_ok=True)
    dataset = build_v3_dataset()

    holdout_raw = (json.dumps(dataset, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    holdout_path = out_dir / "holdout_v3_sealed.json"
    holdout_path.write_bytes(holdout_raw)
    holdout_sha = sha256_bytes(holdout_raw)

    anti_leakage_sources: dict[str, str] = {}
    for rel in (
        ("tools/next-word-phrases.json",)
        + v3.V2_SPLIT_RELATIVE_PATHS
        + v3.EXISTING_FIXTURE_RELATIVE_PATHS
    ):
        p = REPO_ROOT / rel
        if p.exists():
            anti_leakage_sources[rel] = v3.sha256_file(p)

    stats = compute_stats(dataset)
    manifest = {
        "dataset_version": DATASET_VERSION,
        "schema_version": SCHEMA_VERSION,
        "created_at": CREATED_AT,
        "seed": DETERMINISTIC_SEED,
        "provenance": (
            "Freshly authored synthetic original realistic corpus constructed specifically for Keyboop Stage 4.5 "
            "Section 12 independent sealed holdout v3. Zero personal user messages, zero user history, zero scraped "
            "private text, and verified zero exact or near-paraphrase overlap with v2/{dev,calibration,holdout_sealed}, "
            "tools/next-word-phrases.json, prior Tests/PredictionEval fixtures, spec.md open examples, and Stage 4.5 "
            "Section 8 diagnostic phrases."
        ),
        "license": "Project-internal synthetic evaluation benchmark (same license terms as Keyboop repository)",
        "holdout_policy": (
            "holdout_v3_sealed.json is strictly sealed prior to Stage 4.5 parameter/threshold tuning. Do not open, "
            "inspect, or iterate on holdout_v3_sealed.json during development or calibration. Evaluate once at final "
            "Stage 4.5 sign-off with --allow-sealed-holdout."
        ),
        "builder_script": "Tests/PredictionEval/datasets/v3_holdout/build_holdout_v3.py",
        "builder_sha256": v3.sha256_file(Path(__file__).resolve()),
        "quotas": {
            "min_total_positions": v3.MIN_TOTAL_POSITIONS,
            "max_total_positions": v3.MAX_TOTAL_POSITIONS,
            "min_by_language": v3.MIN_LANG_COUNTS,
            "min_passages": v3.MIN_PASSAGES,
            "min_passage_target_chars": v3.MIN_PASSAGE_TARGET_CHARS,
            "min_unique_families": v3.MIN_UNIQUE_FAMILIES,
            "min_unique_documents": v3.MIN_UNIQUE_DOCS,
            "min_positions_with_alternatives": v3.MIN_ALTERNATIVES_POSITIONS,
        },
        "anti_leakage_checked_sources_sha256": anti_leakage_sources,
        "stats": stats,
        "files": {
            "holdout_v3_sealed.json": {
                "bytes": len(holdout_raw),
                "positions": stats["total_positions"],
                "passages": stats["total_passages"],
                "total_passage_target_chars": stats["total_passage_target_chars"],
                "sealed": True,
                "sha256": holdout_sha,
            }
        },
    }

    manifest_raw = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    (out_dir / "manifest.json").write_bytes(manifest_raw)
    manifest_sha = sha256_bytes(manifest_raw)

    checksum_lines = [
        f"{holdout_sha}  holdout_v3_sealed.json",
        f"{manifest_sha}  manifest.json",
    ]
    (out_dir / "SHA256SUMS").write_text("\n".join(checksum_lines) + "\n", encoding="utf-8")

    errors = v3.validate_directory(out_dir, repo_root=REPO_ROOT, strict_counts=True)
    if errors:
        print(f"BUILD VALIDATION FAILED ({len(errors)} error(s)):", file=sys.stderr)
        for err in errors[:80]:
            print(f"  - {err}", file=sys.stderr)
        if len(errors) > 80:
            print(f"  ... and {len(errors) - 80} more", file=sys.stderr)
        return 1

    print(f"Built and validated v3 sealed holdout cleanly at {out_dir}")
    print(f"Total positions: {stats['total_positions']} (families={stats['unique_families']}, docs={stats['unique_documents']})")
    print(
        f"Coherent passages: {stats['total_passages']} ({stats['positions_in_passages']} positions, "
        f"{stats['total_passage_target_chars']} target chars)"
    )
    print(f"By language/task: {stats['by_language_task']}")
    print(f"Abstain kinds: {stats['abstain_kinds']}")
    print(f"holdout_v3_sealed.json sha256={holdout_sha}")
    print(f"manifest.json sha256={manifest_sha}")
    return 0


if __name__ == "__main__":
    raise SystemExit(write_v3_holdout(V3_DIR))
