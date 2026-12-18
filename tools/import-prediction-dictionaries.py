#!/usr/bin/env python3
"""Build offline Keyboop resources from the pinned dictionaries in THIRD_PARTY.md."""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import gzip
import hashlib
import json
from pathlib import Path
import re

WEIGHTED_SCHEMA_VERSION = 1
DEFAULT_MAX_CANDIDATES = 5
SHARES_NOTE = "published_combinations_only"

PINNED_SOURCES = {
    "en_50k.txt": {
        "sha256": "5351ff405b1126ef555791dd4d9798a48e3e9a501a9fc481a9da957752cfb458",
        "url": "https://raw.githubusercontent.com/hermitdave/FrequencyWords/525f9b560de45753a5ea01069454e72e9aa541c6/content/2018/en/en_50k.txt",
        "source": "FrequencyWords 525f9b5 (OpenSubtitles 2018)",
        "license": "CC-BY-SA-4.0",
    },
    "ru_50k.txt": {
        "sha256": "6095f507cc167488ec66ada5a85ac50433503a08ad24a07c6eabdf54352c4e7f",
        "url": "https://raw.githubusercontent.com/hermitdave/FrequencyWords/525f9b560de45753a5ea01069454e72e9aa541c6/content/2018/ru/ru_50k.txt",
        "source": "FrequencyWords 525f9b5 (OpenSubtitles 2018)",
        "license": "CC-BY-SA-4.0",
    },
    "en_bigrams.txt.gz": {
        "sha256": "35a0e3b862cea849ae4a0140e3057953e96bd7376921dab5f4890f4e96392064",
        "url": "https://raw.githubusercontent.com/wasi-master/wmkeyboard-data/663e989ac1de7505a103b2ebdbdc7aa6f4c4d9b5/data/en/en_bigrams.txt.gz",
        "source": "WM Keyboard 663e989 (Leipzig Corpora / Tatoeba)",
        "license": "CC-BY-4.0 / CC-BY-2.0-FR / CC0-1.0",
    },
    "en_trigrams.txt.gz": {
        "sha256": "c74991ac133f6601421d9214e905da493d485e8154001c6d6f66eea23ab3e779",
        "url": "https://raw.githubusercontent.com/wasi-master/wmkeyboard-data/663e989ac1de7505a103b2ebdbdc7aa6f4c4d9b5/data/en/en_trigrams.txt.gz",
        "source": "WM Keyboard 663e989 (Leipzig Corpora / Tatoeba)",
        "license": "CC-BY-4.0 / CC-BY-2.0-FR / CC0-1.0",
    },
    "ru_bigrams.txt.gz": {
        "sha256": "26cfff5b08433c9d647e57902d3d7426790f99fab3e2d5628d367688a7e22b23",
        "url": "https://raw.githubusercontent.com/wasi-master/wmkeyboard-data/663e989ac1de7505a103b2ebdbdc7aa6f4c4d9b5/data/ru/ru_bigrams.txt.gz",
        "source": "WM Keyboard 663e989 (Leipzig Corpora / Tatoeba)",
        "license": "CC-BY-4.0 / CC-BY-2.0-FR / CC0-1.0",
    },
    "ru_trigrams.txt.gz": {
        "sha256": "a6d20070518364d6d5e1a3da2bcd9d1ce76ff0890ed2293bd29e9be5457bd344",
        "url": "https://raw.githubusercontent.com/wasi-master/wmkeyboard-data/663e989ac1de7505a103b2ebdbdc7aa6f4c4d9b5/data/ru/ru_trigrams.txt.gz",
        "source": "WM Keyboard 663e989 (Leipzig Corpora / Tatoeba)",
        "license": "CC-BY-4.0 / CC-BY-2.0-FR / CC0-1.0",
    },
}

CHECKSUMS = {name: meta["sha256"] for name, meta in PINNED_SOURCES.items()}


def load_ngram_rows(path, alphabet, context_size):
    rows = defaultdict(Counter)
    with gzip.open(path, "rt", encoding="utf-8") as source:
        for line in source:
            parts = line.split()
            if len(parts) < context_size + 2:
                continue
            *context, word, count = parts
            if len(context) == context_size and all(map(alphabet.fullmatch, context)):
                rows[" ".join(context)][word] += int(count)
    return rows


def predictions_from_rows(rows, alphabet, context_size):
    result = {}
    for context, successors in rows.items():
        top = successors.most_common(2)
        word, count = top[0]
        runner_up = top[1][1] if len(top) == 2 else 0
        total = sum(successors.values())
        # Shares refer to the published top n-grams, not to all corpus occurrences.
        minimum, share, lead = (25, 0.25, 0.05) if context_size == 1 else (12, 0.15, 0.015)
        if (count >= minimum and count >= total * share and count - runner_up >= total * lead
                and alphabet.fullmatch(word) and len(word) >= 2 and word != context.split()[-1]):
            result[context] = word
    return result


def predictions(path, alphabet, context_size):
    return predictions_from_rows(load_ngram_rows(path, alphabet, context_size), alphabet, context_size)


def _valid_candidate(word, alphabet, last_context_word):
    return bool(alphabet.fullmatch(word)) and len(word) >= 2 and word != last_context_word


def _weighted_entry_from_successors(context, successors, alphabet, max_candidates):
    total = sum(successors.values())
    observed = len(successors)
    all_sorted = sorted(successors.items(), key=lambda item: (-item[1], item[0]))
    last_word = context.split()[-1]
    valid = [(word, count) for word, count in all_sorted if _valid_candidate(word, alphabet, last_word)]
    if not valid:
        return None
    best_word, best_count = valid[0]
    margin = None
    # Never fabricate a margin or treat a single published row as 100% probability.
    if observed >= 2:
        runner_up = all_sorted[1][1] if all_sorted[0][0] == best_word else all_sorted[0][1]
        margin = best_count - runner_up
    entry = {
        "total": total,
        "observed": observed,
        "candidates": [
            {"word": word, "freq": count}
            for word, count in valid[:max_candidates]
        ],
    }
    if margin is not None:
        entry["margin"] = margin
    return entry


def weighted_predictions_from_rows(rows, alphabet, context_size, max_candidates=DEFAULT_MAX_CANDIDATES, minimum=None):
    if minimum is None:
        minimum = 25 if context_size == 1 else 12
    result = {}
    for context in sorted(rows):
        successors = rows[context]
        entry = _weighted_entry_from_successors(context, successors, alphabet, max_candidates)
        if entry is None:
            continue
        if entry["candidates"][0]["freq"] < minimum:
            continue
        result[context] = entry
    return result


def merge_manual_phrases(weighted_bucket, raw_rows_bucket, manual_phrases, max_candidates=DEFAULT_MAX_CANDIDATES):
    for context in sorted(manual_phrases):
        manual_word = manual_phrases[context]
        successors = raw_rows_bucket.get(context)
        real_freq = successors.get(manual_word) if successors else None

        manual_candidate = {"word": manual_word, "manual": True}
        if real_freq is not None:
            manual_candidate["freq"] = real_freq

        if context in weighted_bucket:
            entry = weighted_bucket[context]
            others = [c for c in entry["candidates"] if c["word"] != manual_word]
            entry["candidates"] = [manual_candidate] + others[: max_candidates - 1]
        elif successors:
            # Context had published corpus rows below threshold: keep real corpus totals without fabricating freq.
            lang_pattern = "[а-яё]+" if any("а" <= ch <= "я" or ch == "ё" for ch in context) else "[a-z]+"
            alphabet = re.compile(lang_pattern)
            corpus_entry = _weighted_entry_from_successors(context, successors, alphabet, max_candidates)
            if corpus_entry is not None:
                others = [c for c in corpus_entry["candidates"] if c["word"] != manual_word]
                corpus_entry["candidates"] = [manual_candidate] + others[: max_candidates - 1]
                weighted_bucket[context] = corpus_entry
            else:
                weighted_bucket[context] = {
                    "total": sum(successors.values()),
                    "observed": len(successors),
                    "candidates": [manual_candidate],
                }
        else:
            weighted_bucket[context] = {
                "total": 0,
                "observed": 0,
                "candidates": [manual_candidate],
            }


def infill_words(directory, lang, alphabet):
    # Count the missing middle word, including the competing choice of no insertion.
    gaps = defaultdict(Counter)
    with gzip.open(directory / f"{lang}_trigrams.txt.gz", "rt", encoding="utf-8") as source:
        for line in source:
            left, middle, right, count = line.split()
            if left != right and middle not in (left, right) and all(map(alphabet.fullmatch, (left, middle, right))):
                gaps[left, right][middle] += int(count)
    with gzip.open(directory / f"{lang}_bigrams.txt.gz", "rt", encoding="utf-8") as source:
        for line in source:
            left, right, count = line.split()
            if (left, right) in gaps:
                gaps[left, right][""] += int(count)
    result = {}
    for (left, right), candidates in gaps.items():
        word, count = candidates.most_common(1)[0]
        if word and count >= 50 and count >= 0.85 * sum(candidates.values()):
            result[f"{left} {right}"] = word
    return result


def import_dictionaries(
    source_dir: Path,
    output_dir: Path,
    *,
    phrases_path: Path | None = None,
    verify_checksums: bool = True,
    max_candidates: int = DEFAULT_MAX_CANDIDATES,
    min_one: int = 25,
    min_two: int = 12,
):
    if verify_checksums:
        for name, digest in CHECKSUMS.items():
            file_path = source_dir / name
            if not file_path.is_file() or hashlib.sha256(file_path.read_bytes()).hexdigest() != digest:
                raise ValueError(f"Unexpected source version: {name}")

    frequencies = {}
    next_words = {"one": {}, "two": {}}
    weighted_next_words = {
        "version": WEIGHTED_SCHEMA_VERSION,
        "maxCandidates": max_candidates,
        "sharesNote": SHARES_NOTE,
        "one": {},
        "two": {},
    }
    raw_rows = {"one": {}, "two": {}}
    infill = {}

    for lang, pattern in [("ru", "[а-яё]+"), ("en", "[a-z]+")]:
        alphabet = re.compile(pattern)
        infill.update(infill_words(source_dir, lang, alphabet))
        with (source_dir / f"{lang}_50k.txt").open(encoding="utf-8") as source:
            for line in source:
                word, count = line.split()
                if alphabet.fullmatch(word):
                    frequencies[word] = int(count)
        for size, key, gram, minimum in [(1, "one", "bi", min_one), (2, "two", "tri", min_two)]:
            path = source_dir / f"{lang}_{gram}grams.txt.gz"
            rows = load_ngram_rows(path, alphabet, size)
            raw_rows[key].update(rows)
            next_words[key].update(predictions_from_rows(rows, alphabet, size))
            weighted_next_words[key].update(
                weighted_predictions_from_rows(rows, alphabet, size, max_candidates=max_candidates, minimum=minimum)
            )

    phrases_file = phrases_path or Path(__file__).with_name("next-word-phrases.json")
    phrases = json.loads(phrases_file.read_text(encoding="utf-8"))
    for key in ("one", "two"):
        next_words[key].update(phrases[key])
        merge_manual_phrases(weighted_next_words[key], raw_rows[key], phrases[key], max_candidates=max_candidates)
    infill.update(phrases["infill"])

    output_dir.mkdir(parents=True, exist_ok=True)
    for name, data in [("word_frequencies", frequencies), ("next_words", next_words), ("infill_words", infill)]:
        path = output_dir / f"{name}.json"
        path.write_text(json.dumps(data, ensure_ascii=False, sort_keys=True, indent=1) + "\n", encoding="utf-8")

    weighted_path = output_dir / "next_words_weighted.json"
    weighted_path.write_text(
        json.dumps(weighted_next_words, ensure_ascii=False, sort_keys=True, separators=(",", ":")) + "\n",
        encoding="utf-8",
    )

    return {
        "word_frequencies": len(frequencies),
        "legacy_one": len(next_words["one"]),
        "legacy_two": len(next_words["two"]),
        "weighted_one": len(weighted_next_words["one"]),
        "weighted_two": len(weighted_next_words["two"]),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source_dir", type=Path)
    parser.add_argument("output_dir", type=Path)
    parser.add_argument("--max-candidates", type=int, default=DEFAULT_MAX_CANDIDATES)
    args = parser.parse_args()
    try:
        stats = import_dictionaries(args.source_dir, args.output_dir, max_candidates=args.max_candidates)
    except ValueError as exc:
        parser.error(str(exc))
    print(
        f"{stats['word_frequencies']} word frequencies, {stats['legacy_one']} one-word contexts, "
        f"{stats['legacy_two']} two-word contexts; weighted: {stats['weighted_one']} one-word, "
        f"{stats['weighted_two']} two-word (top {args.max_candidates})."
    )


if __name__ == "__main__":
    main()
