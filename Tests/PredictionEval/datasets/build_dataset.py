#!/usr/bin/env python3
"""Deterministic builder for Keyboop v2 1,800-position benchmark dataset.

Writes:
  Tests/PredictionEval/datasets/v2/dev.json             (900 positions)
  Tests/PredictionEval/datasets/v2/calibration.json     (450 positions)
  Tests/PredictionEval/datasets/v2/holdout_sealed.json  (450 positions, sealed)
  Tests/PredictionEval/datasets/v2/manifest.json        (provenance, stats, SHA-256)
  Tests/PredictionEval/datasets/v2/SHA256SUMS           (checksums)

And immediately validates the output via validate_dataset.py (strict 1,800 counts + anti-leakage).
"""

from __future__ import annotations

from collections import Counter
import hashlib
import json
from pathlib import Path
import sys
from typing import Any

DATASETS_DIR = Path(__file__).resolve().parent
REPO_ROOT = DATASETS_DIR.parents[2]
if str(DATASETS_DIR) not in sys.path:
    sys.path.insert(0, str(DATASETS_DIR))

from corpus import (
    en_corpus,
    ru_assistant,
    ru_en_mixed,
    ru_everyday,
    ru_messaging,
    ru_work,
)
import validate_dataset as vd


DATASET_VERSION = "2.0.0"
SCHEMA_VERSION = "2.0"
CREATED_AT = "2026-12-17"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def build_all() -> dict[str, dict[str, Any]]:
    modules = [
        ru_messaging,
        ru_assistant,
        ru_work,
        ru_everyday,
        ru_en_mixed,
        en_corpus,
    ]
    splits: dict[str, dict[str, Any]] = {
        "dev": {
            "schema_version": SCHEMA_VERSION,
            "dataset_version": DATASET_VERSION,
            "split": "dev",
            "sealed": False,
            "passages": [],
            "positions": [],
        },
        "calibration": {
            "schema_version": SCHEMA_VERSION,
            "dataset_version": DATASET_VERSION,
            "split": "calibration",
            "sealed": False,
            "passages": [],
            "positions": [],
        },
        "holdout": {
            "schema_version": SCHEMA_VERSION,
            "dataset_version": DATASET_VERSION,
            "split": "holdout",
            "sealed": True,
            "passages": [],
            "positions": [],
        },
    }

    for mod in modules:
        built = mod.build()
        for split_name in ("dev", "calibration", "holdout"):
            passages, positions = built[split_name]
            splits[split_name]["passages"].extend(passages)
            splits[split_name]["positions"].extend(positions)

    return splits


def compute_stats(splits: dict[str, dict[str, Any]]) -> dict[str, Any]:
    by_split: dict[str, Any] = {}
    overall_lang_task: dict[str, Counter[str]] = {}
    ru_domain_totals: dict[str, Counter[str]] = {}
    abstain_breakdown: Counter[str] = Counter()
    phenomena_counts: Counter[str] = Counter()
    total_passages = 0
    total_passage_positions = 0

    for split_name, obj in splits.items():
        positions = obj["positions"]
        passages = obj["passages"]
        total_passages += len(passages)
        split_lt: dict[str, Counter[str]] = {}
        split_ru_dom: dict[str, Counter[str]] = {}
        split_abs: Counter[str] = Counter()

        for p in positions:
            lang = p["language"]
            task = p["task"]
            dom = p["domain"]
            split_lt.setdefault(lang, Counter())[task] += 1
            overall_lang_task.setdefault(lang, Counter())[task] += 1
            if lang == "ru":
                split_ru_dom.setdefault(dom, Counter())[task] += 1
                ru_domain_totals.setdefault(dom, Counter())[task] += 1
            if task == "abstain":
                abstain_breakdown[p["abstain_kind"]] += 1
                split_abs[p["abstain_kind"]] += 1
            if p.get("sequence_id") is not None:
                total_passage_positions += 1
            for tag in p["phenomena"]:
                phenomena_counts[tag] += 1

        by_split[split_name] = {
            "total_positions": len(positions),
            "passages": len(passages),
            "families": len({p["family_id"] for p in positions}),
            "documents": len({p["doc_id"] for p in positions}),
            "by_language_task": {k: dict(sorted(v.items())) for k, v in sorted(split_lt.items())},
            "ru_by_domain_task": {k: dict(sorted(v.items())) for k, v in sorted(split_ru_dom.items())},
            "abstain_kinds": dict(sorted(split_abs.items())),
        }

    return {
        "total_positions": sum(len(s["positions"]) for s in splits.values()),
        "total_passages": total_passages,
        "positions_in_passages": total_passage_positions,
        "overall_by_language_task": {k: dict(sorted(v.items())) for k, v in sorted(overall_lang_task.items())},
        "ru_by_domain_task": {k: dict(sorted(v.items())) for k, v in sorted(ru_domain_totals.items())},
        "abstain_kinds": dict(sorted(abstain_breakdown.items())),
        "phenomena_counts": dict(sorted(phenomena_counts.items())),
        "splits": by_split,
    }


def write_dataset(out_dir: Path) -> int:
    out_dir.mkdir(parents=True, exist_ok=True)
    splits = build_all()

    file_specs = [
        ("dev.json", splits["dev"]),
        ("calibration.json", splits["calibration"]),
        ("holdout_sealed.json", splits["holdout"]),
    ]

    file_meta: dict[str, Any] = {}
    checksum_lines: list[str] = []

    for fname, payload in file_specs:
        raw = (json.dumps(payload, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
        (out_dir / fname).write_bytes(raw)
        digest = sha256_bytes(raw)
        file_meta[fname] = {
            "bytes": len(raw),
            "positions": len(payload["positions"]),
            "passages": len(payload["passages"]),
            "sealed": payload["sealed"],
            "sha256": digest,
        }
        checksum_lines.append(f"{digest}  {fname}")

    anti_leakage_sources: dict[str, str] = {}
    for rel in ("tools/next-word-phrases.json",) + vd.EXISTING_FIXTURE_RELATIVE_PATHS:
        p = REPO_ROOT / rel
        if p.exists():
            anti_leakage_sources[rel] = vd.sha256_file(p)

    manifest = {
        "dataset_version": DATASET_VERSION,
        "schema_version": SCHEMA_VERSION,
        "created_at": CREATED_AT,
        "provenance": (
            "Freshly authored synthetic original realistic corpus constructed specifically for Keyboop Task 1.3. "
            "Zero personal user messages, zero user history, zero external scraped private text, and zero overlap "
            "with tools/next-word-phrases.json, prior Tests/PredictionEval fixtures, or spec.md open regression examples."
        ),
        "license": "Project-internal synthetic evaluation benchmark (same license terms as Keyboop repository)",
        "holdout_policy": (
            "holdout_sealed.json is strictly sealed before parameter/threshold tuning. Do not open, inspect, "
            "or iterate on holdout_sealed.json during Stages 2-3 development or calibration. If holdout errors "
            "are ever disclosed for re-tuning, author a fresh independent holdout set."
        ),
        "builder_script": "Tests/PredictionEval/datasets/build_dataset.py",
        "builder_sha256": vd.sha256_file(Path(__file__).resolve()),
        "anti_leakage_checked_sources_sha256": anti_leakage_sources,
        "stats": compute_stats(splits),
        "files": file_meta,
    }

    manifest_raw = (json.dumps(manifest, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    (out_dir / "manifest.json").write_bytes(manifest_raw)
    checksum_lines.append(f"{sha256_bytes(manifest_raw)}  manifest.json")

    (out_dir / "SHA256SUMS").write_text("\n".join(checksum_lines) + "\n", encoding="utf-8")

    errors = vd.validate_directory(out_dir, repo_root=REPO_ROOT, strict_counts=True)
    if errors:
        print(f"BUILD VALIDATION FAILED ({len(errors)} error(s)):", file=sys.stderr)
        for err in errors[:60]:
            print(f"  - {err}", file=sys.stderr)
        if len(errors) > 60:
            print(f"  ... and {len(errors) - 60} more", file=sys.stderr)
        return 1

    print(f"Built and validated v2 dataset cleanly at {out_dir}")
    print(f"Total positions: {manifest['stats']['total_positions']}")
    print(f"Total coherent passages: {manifest['stats']['total_passages']} ({manifest['stats']['positions_in_passages']} positions)")
    for fname, info in file_meta.items():
        print(f"  {fname}: {info['positions']} positions, {info['passages']} passages, sha256={info['sha256']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(write_dataset(DATASETS_DIR / "v2"))
