#!/usr/bin/env python3
"""
RUTO 65M (Task 3.2) deterministic probe, GGUF v2 metadata inspector,
and trailing-delimiter-preserving adapter verification harness.

Modes:
  1. --self-test
     Runs offline unit checks inside the sandbox (synthetic GGUF v2 parsing,
     Keyboop current vs RUTO trailing-delimiter adapter comparisons,
     all mandatory Task 3.2 edge cases, 128-token safe left-truncation,
     zero double-space / repeated-prefix / typo-token-leak invariants).
  2. --model <path.gguf> [--expected-sha256 <hex>] [--server <llama-server>]
     [--port 18191] [--ctx-size 512] [--gpu-layers 99] [--json-out <file>]
     Verifies SHA-256, inspects GGUF metadata & vocab, launches an isolated
     loopback llama-server with one-time Bearer auth and single slot, runs
     live Task 3.2 evaluation (Q8_0 or F16), measures latency & RSS, and
     shuts the server down cleanly.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import signal
import struct
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
from dataclasses import dataclass, asdict
from typing import Any, Dict, List, Optional, Sequence, Tuple

# ---------------------------------------------------------------------------
# GGUF v2/v3 lightweight reader (header + KV metadata, zero external deps)
# ---------------------------------------------------------------------------

GGUF_MAGIC = b"GGUF"

# GGUF metadata value types
GGUF_TYPE_UINT8 = 0
GGUF_TYPE_INT8 = 1
GGUF_TYPE_UINT16 = 2
GGUF_TYPE_INT16 = 3
GGUF_TYPE_UINT32 = 4
GGUF_TYPE_INT32 = 5
GGUF_TYPE_FLOAT32 = 6
GGUF_TYPE_BOOL = 7
GGUF_TYPE_STRING = 8
GGUF_TYPE_ARRAY = 9
GGUF_TYPE_UINT64 = 10
GGUF_TYPE_INT64 = 11
GGUF_TYPE_FLOAT64 = 12

SCALAR_FORMATS: Dict[int, Tuple[str, int]] = {
    GGUF_TYPE_UINT8: ("<B", 1),
    GGUF_TYPE_INT8: ("<b", 1),
    GGUF_TYPE_UINT16: ("<H", 2),
    GGUF_TYPE_INT16: ("<h", 2),
    GGUF_TYPE_UINT32: ("<I", 4),
    GGUF_TYPE_INT32: ("<i", 4),
    GGUF_TYPE_FLOAT32: ("<f", 4),
    GGUF_TYPE_BOOL: ("<?", 1),
    GGUF_TYPE_UINT64: ("<Q", 8),
    GGUF_TYPE_INT64: ("<q", 8),
    GGUF_TYPE_FLOAT64: ("<d", 8),
}

# FUTO / RUTO typo-correction control tokens that MUST NEVER be used or emitted
FORBIDDEN_CORRECTION_TOKEN_RE = re.compile(
    r"^(<CHAR_[A-ZА-ЯЁ0-9_]+>|<X[A-Z]{2,4}>|<CORR[^>]*>|<TYPO[^>]*>|<KEY[^>]*>)$"
)


def _read_exact(f, n: int) -> bytes:
    buf = f.read(n)
    if len(buf) != n:
        raise EOFError(f"Unexpected EOF: needed {n} bytes, got {len(buf)}")
    return buf


def _read_gguf_string(f) -> str:
    (length,) = struct.unpack("<Q", _read_exact(f, 8))
    if length > 16 * 1024 * 1024:
        raise ValueError(f"Unreasonable GGUF string length: {length}")
    return _read_exact(f, length).decode("utf-8", errors="replace")


def _read_gguf_value(f, vtype: int, keep_array: bool = False) -> Any:
    if vtype in SCALAR_FORMATS:
        fmt, size = SCALAR_FORMATS[vtype]
        return struct.unpack(fmt, _read_exact(f, size))[0]
    if vtype == GGUF_TYPE_STRING:
        return _read_gguf_string(f)
    if vtype == GGUF_TYPE_ARRAY:
        elem_type, count = struct.unpack("<IQ", _read_exact(f, 12))
        if keep_array:
            return [_read_gguf_value(f, elem_type, keep_array=False) for _ in range(count)]
        # Skip efficiently for large arrays when not requested
        if elem_type in SCALAR_FORMATS:
            _, size = SCALAR_FORMATS[elem_type]
            f.seek(size * count, os.SEEK_CUR)
            return f"<array[{count}] of type {elem_type}>"
        for _ in range(count):
            _read_gguf_value(f, elem_type, keep_array=False)
        return f"<array[{count}] of type {elem_type}>"
    raise ValueError(f"Unknown GGUF value type: {vtype}")


def inspect_gguf(path: str) -> Dict[str, Any]:
    """Read GGUF v2/v3 header, key metadata, and tokenizer token statistics."""
    file_size = os.path.getsize(path)
    with open(path, "rb") as f:
        magic = _read_exact(f, 4)
        if magic != GGUF_MAGIC:
            raise ValueError(f"Not a GGUF file: magic={magic!r}")
        version, tensor_count, kv_count = struct.unpack("<IQQ", _read_exact(f, 20))
        if version not in (2, 3):
            raise ValueError(f"Unsupported GGUF version: {version}")

        metadata: Dict[str, Any] = {}
        tokens: Optional[List[str]] = None
        token_types: Optional[List[int]] = None

        for _ in range(kv_count):
            key = _read_gguf_string(f)
            (vtype,) = struct.unpack("<I", _read_exact(f, 4))
            if key == "tokenizer.ggml.tokens":
                tokens = _read_gguf_value(f, vtype, keep_array=True)
                metadata[key] = f"<vocab size={len(tokens)}>"
            elif key == "tokenizer.ggml.token_type":
                token_types = _read_gguf_value(f, vtype, keep_array=True)
                metadata[key] = f"<token_type len={len(token_types)}>"
            else:
                metadata[key] = _read_gguf_value(f, vtype, keep_array=False)

    vocab_stats: Dict[str, Any] = {}
    if tokens is not None:
        leading_sp = sum(1 for t in tokens if t.startswith("\u2581") and not t.endswith("\u2581"))
        trailing_sp = sum(1 for t in tokens if t.endswith("\u2581") and not t.startswith("\u2581"))
        both_sp = sum(1 for t in tokens if t.startswith("\u2581") and t.endswith("\u2581"))
        cyrillic_tokens = sum(1 for t in tokens if re.search(r"[А-Яа-яЁё]", t))
        latin_tokens = sum(1 for t in tokens if re.search(r"[A-Za-z]", t))
        correction_tokens = [t for t in tokens if FORBIDDEN_CORRECTION_TOKEN_RE.match(t)]
        special_tokens = []
        if token_types is not None and len(token_types) == len(tokens):
            # GGUF token_type 3 = CONTROL, 4 = USER_DEFINED
            special_tokens = [
                (i, tokens[i], token_types[i])
                for i in range(len(tokens))
                if token_types[i] in (3, 4)
            ][:40]
        vocab_stats = {
            "vocab_size": len(tokens),
            "leading_space_tokens": leading_sp,
            "trailing_space_tokens": trailing_sp,
            "both_space_tokens": both_sp,
            "inferred_whitespace_mode": (
                "suffix" if trailing_sp > leading_sp * 2 else
                "prefix" if leading_sp > trailing_sp * 2 else
                "mixed_or_byte"
            ),
            "cyrillic_tokens": cyrillic_tokens,
            "latin_tokens": latin_tokens,
            "correction_control_token_count": len(correction_tokens),
            "correction_control_token_samples": correction_tokens[:12],
            "special_token_samples": special_tokens[:20],
        }

    return {
        "path": path,
        "bytes": file_size,
        "gguf_version": version,
        "tensor_count": tensor_count,
        "kv_count": kv_count,
        "architecture": metadata.get("general.architecture"),
        "name": metadata.get("general.name"),
        "context_length": (
            metadata.get(f"{metadata.get('general.architecture', 'llama')}.context_length")
            or metadata.get("llama.context_length")
        ),
        "tokenizer_model": metadata.get("tokenizer.ggml.model"),
        "add_bos_token": metadata.get("tokenizer.ggml.add_bos_token"),
        "add_eos_token": metadata.get("tokenizer.ggml.add_eos_token"),
        "add_space_prefix": metadata.get("tokenizer.ggml.add_space_prefix"),
        "keyboardlm_keys": {k: v for k, v in metadata.items() if "keyboard" in k.lower() or "futo" in k.lower()},
        "vocab_stats": vocab_stats,
    }


def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


# ---------------------------------------------------------------------------
# Prompt preparation: Keyboop current scheme vs RUTO trailing-delimiter adapter
# ---------------------------------------------------------------------------

WORD_RE = re.compile(r"^[A-Za-zА-Яа-яЁё]+$")
CYRILLIC_RE = re.compile(r"^[А-Яа-яЁё]+$")
ASCII_RE = re.compile(r"^[A-Za-z]+$")


def is_word(s: str) -> bool:
    return bool(WORD_RE.match(s))


@dataclass
class PreparedPrompt:
    scheme: str
    prompt: str
    replay: str
    grammar: str
    context_word: str
    completing: bool
    abstain_reason: Optional[str] = None


def prepare_keyboop_current(before: str, context_word: str, completing: bool) -> PreparedPrompt:
    """Exact mirror of PredictiveLocalModel.Input in Sources/Keyboop/PredictiveLocalModel.swift."""
    key = context_word.lower()
    if not is_word(key):
        return PreparedPrompt("keyboop-current", "", "", "", context_word, completing, "non_word_context")
    left = before
    required = ""
    if completing:
        if not (3 <= len(context_word) <= 32) or not before.endswith(context_word):
            return PreparedPrompt("keyboop-current", "", "", "", context_word, completing, "prefix_constraints")
        if not (context_word == key or context_word == context_word.upper() or context_word[1:] == key[1:]):
            return PreparedPrompt("keyboop-current", "", "", "", context_word, completing, "casing_constraints")
        left = left[: -len(context_word)]
        required = context_word
    else:
        if not left.endswith(" "):
            return PreparedPrompt("keyboop-current", "", "", "", context_word, completing, "missing_trailing_space")

    # Keyboop strips the preceding space and forces it into the GBNF replay.
    if left.endswith(" "):
        left = left[:-1]
        required = " " + required

    alphabet = "[A-Za-z]" if key[0].isascii() else "[А-Яа-яЁё]"
    first = f"{alphabet}{{0,24}}" if completing else "word"
    grammar = f'root ::= "{required}" {first} (" " word){{0,2}}\nword ::= [A-Za-zА-Яа-яЁё]{{1,32}}'
    prompt = "\n" if not left else left
    return PreparedPrompt("keyboop-current", prompt, required, grammar, context_word, completing)


def prepare_ruto_trailing_delimiter(
    before: str,
    context_word: str,
    completing: bool,
    allow_short_ru_probe: bool = False,
) -> PreparedPrompt:
    """
    Dedicated trailing-delimiter-preserving adapter for RUTO (suffix-whitespace tokenizer).

    Key invariants:
    1. Trailing space stays IN the prompt so the preceding word+space maps to its
       native trailing-space token (e.g. `твои▁`) instead of splitting off `твои`
       and asking the model to emit a leading space token it rarely starts with.
    2. For next-word (`completing == False`), replay is `""` and the prompt ends
       with the exact trailing space `" "`. Grammar generates Cyrillic word(s)
       directly without leading space (preventing double spaces).
    3. For word completion (`completing == True`), `before` ends with `context_word`
       (e.g. `"после согласова"`). The preceding space stays in `prompt` (`"после "`),
       and ONLY `context_word` (never `" " + context_word`) is replayed in GBNF,
       so only new suffix bytes after `context_word` are scored and surfaced.
    4. Mixed RU/EN handoff: RUTO is Russian-specialized. If the active prefix (completion)
       is ASCII/English, abstain cleanly (`handoff_en_to_fallback`) so Keyboop's
       dictionary / glossary / existing path handles English terms without distortion.
    5. Typo-correction tokens (`<CHAR_*>`, `<XBU>`, `<XBC>`, `<XEC>`) are structurally
       impossible because the GBNF grammar admits ONLY Cyrillic letters and single spaces.
    """
    key = context_word.lower()
    if not is_word(key):
        return PreparedPrompt("ruto-trailing", "", "", "", context_word, completing, "non_word_context")

    if completing:
        if key[0].isascii():
            return PreparedPrompt("ruto-trailing", "", "", "", context_word, completing, "handoff_en_to_fallback")
        min_len = 2 if allow_short_ru_probe else 3
        if not (min_len <= len(context_word) <= 32) or not before.endswith(context_word):
            return PreparedPrompt("ruto-trailing", "", "", "", context_word, completing, "prefix_constraints")
        if not (context_word == key or context_word == context_word.upper() or context_word[1:] == key[1:]):
            return PreparedPrompt("ruto-trailing", "", "", "", context_word, completing, "casing_constraints")
        left = before[: -len(context_word)]
        # Preserve trailing delimiter in `left`! Never strip `" "` from `left`.
        required = context_word
        # Start of field (no left context): empty prompt or BOS-only (never synthetic "\n"
        # unless tokenizer requires non-empty input; llama.cpp accepts "" with BOS).
        prompt = left
        grammar = (
            f'root ::= "{required}" [А-Яа-яЁё]{{0,24}} (" " ruword){{0,2}} " "?\n'
            'ruword ::= [А-Яа-яЁё]{1,32}'
        )
        return PreparedPrompt("ruto-trailing", prompt, required, grammar, context_word, completing)
    else:
        if not before.endswith(" "):
            return PreparedPrompt("ruto-trailing", "", "", "", context_word, completing, "missing_trailing_space")
        # Keep the trailing space INSIDE prompt! Allow optional trailing space at end of
        # grammar so RUTO's suffix-space tokens (e.g. `дела▁`) remain valid on the final word.
        prompt = before
        required = ""
        grammar = 'root ::= ruword (" " ruword){0,2} " "?\nruword ::= [А-Яа-яЁё]{1,32}'
        return PreparedPrompt("ruto-trailing", prompt, required, grammar, context_word, completing)


def truncate_context_safely(
    before: str,
    context_word: str,
    completing: bool,
    tokenize_fn,
    model_max_ctx: int = 128,
    reserve_gen_tokens: int = 20,
    reserve_special_tokens: int = 2,
) -> Tuple[Optional[str], Dict[str, Any]]:
    """
    Truncate ONLY oldest left context to stay strictly within RUTO's 128-token
    training window (minus generation + special token headroom).
    NEVER truncates the active prefix (`context_word`) or the immediately
    preceding delimiter. Abstains (returns None) if active suffix alone exceeds budget.
    """
    budget = model_max_ctx - reserve_gen_tokens - reserve_special_tokens
    if budget <= 0:
        return None, {"budget": budget, "reason": "zero_budget"}

    # Protected tail: active prefix (and its immediate leading space if present),
    # or last context word + any trailing punctuation + trailing space.
    if completing and before.endswith(context_word):
        prefix_start = len(before) - len(context_word)
        if prefix_start > 0 and before[prefix_start - 1] == " ":
            protected_start = prefix_start - 1
        else:
            protected_start = prefix_start
    else:
        idx = before.rfind(context_word)
        if idx >= 0:
            protected_start = idx
        else:
            protected_start = max(0, len(before) - (len(context_word) + 1))

    protected_tail = before[protected_start:]
    tail_tokens = len(tokenize_fn(protected_tail))
    if tail_tokens > budget:
        return None, {"budget": budget, "tail_tokens": tail_tokens, "reason": "prefix_exceeds_budget"}

    full_tokens = len(tokenize_fn(before))
    if full_tokens <= budget:
        return before, {
            "budget": budget,
            "original_tokens": full_tokens,
            "final_tokens": full_tokens,
            "truncated": False,
        }

    # Drop oldest segments on word/newline boundaries from the left until within budget.
    older = before[:protected_start]
    # Split preserving delimiters so reconstruction is exact.
    chunks = re.findall(r"\S+\s*|\s+", older)
    kept_chunks = list(chunks)
    while kept_chunks:
        candidate = "".join(kept_chunks) + protected_tail
        tok_count = len(tokenize_fn(candidate))
        if tok_count <= budget:
            return candidate, {
                "budget": budget,
                "original_tokens": full_tokens,
                "final_tokens": tok_count,
                "truncated": True,
                "dropped_chunks": len(chunks) - len(kept_chunks),
            }
        kept_chunks.pop(0)

    return protected_tail, {
        "budget": budget,
        "original_tokens": full_tokens,
        "final_tokens": tail_tokens,
        "truncated": True,
        "dropped_chunks": len(chunks),
    }


def extract_completion_from_stream(
    prepared: PreparedPrompt,
    generated: str,
    token_scores: Sequence[Tuple[int, int, float]],
    complete: bool,
) -> Dict[str, Any]:
    """
    Mirrors Keyboop's stream post-processing (exact prefix replay verification,
    new-byte logprob extraction, complete-word boundary check, double-space /
    repeated-prefix / special-token leak detection).
    """
    # Check for forbidden typo/control token leakage
    leaked_special = bool(re.search(r"<[A-Z_]{2,}[^>]*>", generated))
    if not generated.startswith(prepared.replay):
        return {
            "ok": False,
            "error": "replay_mismatch",
            "leaked_special": leaked_special,
            "suggestion": None,
        }

    suffix = generated[len(prepared.replay):]
    # Suffix-space tokenizers (RUTO) may emit a single trailing space at the end of the final word.
    # Strip at most one trailing space (never leading space or double space) so boundary checks stay strict.
    if prepared.scheme == "ruto-trailing" and suffix.endswith(" ") and not suffix.endswith("  "):
        suffix = suffix[:-1]
    double_space = "  " in suffix or (prepared.prompt.endswith(" ") and suffix.startswith(" "))
    repeated_prefix = (
        prepared.completing
        and suffix.lower().startswith(prepared.context_word.lower())
    )

    words = suffix.split(" ")
    complete_words = words if complete else words[:-1]
    accepted_parts: List[str] = []
    word_scores: List[float] = []
    replay_bytes = len(prepared.replay.encode("utf-8"))
    offset = replay_bytes

    for idx, w in enumerate(complete_words):
        if not w or not is_word(w) or len(accepted_parts) >= 3:
            break
        if idx == 0:
            if w.lower() == prepared.context_word.lower():
                break
            if prepared.completing and len(w) < 2:
                break
        w_bytes = len(w.encode("utf-8"))
        span_start, span_end = offset, offset + w_bytes
        # Extract logprobs strictly overlapping the NEW suffix bytes (never prompt/replay-only tokens)
        relevant = [lp for (s, e, lp) in token_scores if s < span_end and e > span_start]
        if not relevant:
            break
        mean_lp = sum(relevant) / len(relevant)
        accepted_parts.append(w)
        word_scores.append(mean_lp)
        offset = span_end + 1  # +1 for single ASCII space

    suggestion = " ".join(accepted_parts) if accepted_parts else None
    if suggestion is not None and len(suggestion) < 2:
        suggestion = None

    # Reconstruct text as Keyboop would insert it at the caret
    reconstructed = prepared.prompt + prepared.replay + (suggestion or "")
    # For trailing-delimiter mode on next-word, prompt already has trailing space; replay is ""
    return {
        "ok": not leaked_special and not double_space and not repeated_prefix,
        "suggestion": suggestion,
        "word_count": len(accepted_parts),
        "word_mean_logprobs": word_scores,
        "double_space": double_space,
        "repeated_prefix": repeated_prefix,
        "leaked_special": leaked_special,
        "reconstructed": reconstructed,
    }


# Mandatory Task 3.2 edge cases
MANDATORY_EDGE_CASES: List[Dict[str, Any]] = [
    {"id": "ru_next_greeting", "before": "Привет, как твои ", "context_word": "твои", "completing": False},
    {"id": "ru_comp_soglasova", "before": "после согласова", "context_word": "согласова", "completing": True},
    {"id": "ru_comp_yol_short", "before": "ёл", "context_word": "ёл", "completing": True, "allow_short": True},
    {"id": "start_of_field_comp", "before": "Прив", "context_word": "Прив", "completing": True},
    {"id": "newline_next", "before": "Первая строка.\nПривет, как ", "context_word": "как", "completing": False},
    {"id": "newline_comp", "before": "Первая строка.\nсоглас", "context_word": "соглас", "completing": True},
    {"id": "period_next", "before": "Готово. ", "context_word": "Готово", "completing": False},
    {"id": "period_comp", "before": "Готово. Следующ", "context_word": "Следующ", "completing": True},
    {"id": "emoji_before_next", "before": "Отлично 👍 давай ", "context_word": "давай", "completing": False},
    {"id": "emoji_before_comp", "before": "👍 прив", "context_word": "прив", "completing": True},
    {"id": "mixed_ru_en_comp", "before": "Проверь сборку в Xco", "context_word": "Xco", "completing": True},
    {"id": "mixed_ru_en_next", "before": "Отправь запрос в API ", "context_word": "API", "completing": False},
    {"id": "mixed_en_to_ru_comp", "before": "Настрой Xcode для сбор", "context_word": "сбор", "completing": True},
]


# ---------------------------------------------------------------------------
# Offline self-test (runs inside sandbox without external GGUF weights)
# ---------------------------------------------------------------------------

def _make_synthetic_ruto_gguf_v2(path: str) -> None:
    """Create a minimal valid GGUF v2 fixture mimicking RUTO metadata & suffix-space vocab."""
    def pack_str(s: str) -> bytes:
        b = s.encode("utf-8")
        return struct.pack("<Q", len(b)) + b

    kvs: List[bytes] = []
    def add_str(k: str, v: str):
        kvs.append(pack_str(k) + struct.pack("<I", GGUF_TYPE_STRING) + pack_str(v))
    def add_u32(k: str, v: int):
        kvs.append(pack_str(k) + struct.pack("<II", GGUF_TYPE_UINT32, v))
    def add_bool(k: str, v: bool):
        kvs.append(pack_str(k) + struct.pack("<I?", GGUF_TYPE_BOOL, v))
    def add_str_array(k: str, arr: Sequence[str]):
        body = b"".join(pack_str(x) for x in arr)
        kvs.append(pack_str(k) + struct.pack("<IIQ", GGUF_TYPE_ARRAY, GGUF_TYPE_STRING, len(arr)) + body)

    add_str("general.architecture", "llama")
    add_str("general.name", "ruto-keyboard-ru-65m-fixture")
    add_u32("llama.context_length", 128)
    add_str("tokenizer.ggml.model", "llama")
    add_bool("tokenizer.ggml.add_bos_token", True)
    add_bool("tokenizer.ggml.add_space_prefix", False)
    add_str("keyboardlm.language", "ru")
    add_str_array(
        "tokenizer.ggml.tokens",
        ["<unk>", "<s>", "</s>", "привет\u2581", "как\u2581", "твои\u2581", "дела\u2581", "согласова", "ния\u2581", "<XBU>", "<CHAR_A>"],
    )

    with open(path, "wb") as f:
        f.write(GGUF_MAGIC)
        f.write(struct.pack("<IQQ", 2, 1, len(kvs)))
        for kv in kvs:
            f.write(kv)
        f.write(b"\x00" * 64)


def run_self_test() -> int:
    # 1. Synthetic GGUF v2 inspection
    with tempfile.TemporaryDirectory() as td:
        fp = os.path.join(td, "ruto_fixture.gguf")
        _make_synthetic_ruto_gguf_v2(fp)
        info = inspect_gguf(fp)
        assert info["gguf_version"] == 2, info
        assert info["architecture"] == "llama", info
        assert info["context_length"] == 128, info
        assert info["add_space_prefix"] is False, info
        assert info["vocab_stats"]["inferred_whitespace_mode"] == "suffix", info
        assert info["vocab_stats"]["correction_control_token_count"] == 2, info
        assert "keyboardlm.language" in info["keyboardlm_keys"], info

    # 2. Mandatory edge cases: compare Keyboop current vs RUTO trailing-delimiter adapter
    for case in MANDATORY_EDGE_CASES:
        cur = prepare_keyboop_current(case["before"], case["context_word"], case["completing"])
        ruto = prepare_ruto_trailing_delimiter(
            case["before"],
            case["context_word"],
            case["completing"],
            allow_short_ru_probe=case.get("allow_short", False),
        )
        if case["id"] == "ru_next_greeting":
            # Keyboop strips trailing space from prompt and replays " "; RUTO preserves it in prompt.
            assert cur.prompt == "Привет, как твои" and cur.replay == " "
            assert ruto.prompt == "Привет, как твои " and ruto.replay == ""
            res = extract_completion_from_stream(ruto, "дела сегодня", [(0, 8, -0.2), (8, 9, -0.1), (9, 23, -0.3)], complete=True)
            assert res["ok"] and res["suggestion"] == "дела сегодня" and not res["double_space"]
            assert res["reconstructed"] == "Привет, как твои дела сегодня"
        elif case["id"] == "ru_comp_soglasova":
            assert cur.prompt == "после" and cur.replay == " согласова"
            assert ruto.prompt == "после " and ruto.replay == "согласова"
            replay_b = len("согласова".encode("utf-8"))
            gen = "согласования"
            gen_b = len(gen.encode("utf-8"))
            # Token covering replay gets -5.0; new bytes get -0.25 -> must score ONLY new bytes!
            res = extract_completion_from_stream(ruto, gen, [(0, replay_b, -5.0), (replay_b, gen_b, -0.25)], complete=True)
            assert res["ok"] and res["suggestion"] == "ния"
            assert abs(res["word_mean_logprobs"][0] - (-0.25)) < 1e-9
            assert res["reconstructed"] == "после согласования"
        elif case["id"] == "ru_comp_yol_short":
            # Standard 3-letter threshold rejects 2-letter "ёл"; probe mode allows verifying ё preservation.
            strict = prepare_ruto_trailing_delimiter("ёл", "ёл", True, allow_short_ru_probe=False)
            assert strict.abstain_reason == "prefix_constraints"
            assert ruto.abstain_reason is None and ruto.prompt == "" and ruto.replay == "ёл"
        elif case["id"] == "mixed_ru_en_comp":
            # RUTO hands off English completion to Keyboop's existing mechanism.
            assert ruto.abstain_reason == "handoff_en_to_fallback"
        elif case["id"] == "emoji_before_next":
            assert ruto.prompt == "Отлично 👍 давай " and ruto.replay == ""

    # 3. Leak / double-space / repeated-prefix rejection checks
    ruto_next = prepare_ruto_trailing_delimiter("Привет, как твои ", "твои", False)
    bad_double = extract_completion_from_stream(ruto_next, " дела", [(0, 9, -0.1)], complete=True)
    assert not bad_double["ok"] and bad_double["double_space"]
    bad_special = extract_completion_from_stream(ruto_next, "<XBU>дела", [(0, 13, -0.1)], complete=True)
    assert not bad_special["ok"] and bad_special["leaked_special"]

    ruto_comp = prepare_ruto_trailing_delimiter("после согласова", "согласова", True)
    bad_repeat = extract_completion_from_stream(ruto_comp, "согласовасогласования", [(0, 42, -0.1)], complete=True)
    assert not bad_repeat["ok"] and bad_repeat["repeated_prefix"]

    # 4. 128-token safe left truncation (never truncates active prefix or punctuated tail word)
    approx_tok = lambda s: re.findall(r"\S+\s*|\s+", s)
    long_text = " ".join(f"слово{i}" for i in range(140)) + " согласова"
    trimmed, meta = truncate_context_safely(long_text, "согласова", True, approx_tok, model_max_ctx=128)
    assert trimmed is not None and trimmed.endswith(" согласова")
    assert meta["truncated"] and meta["final_tokens"] <= 106
    assert len(approx_tok(trimmed)) <= 106

    # Punctuated next-word truncation must preserve the entire last word + punctuation + trailing space.
    long_punct = " ".join(f"слово{i}" for i in range(140)) + " Готово. "
    trimmed_punct, meta_punct = truncate_context_safely(long_punct, "Готово", False, approx_tok, model_max_ctx=128)
    assert trimmed_punct is not None and trimmed_punct.endswith("Готово. "), trimmed_punct
    assert meta_punct["truncated"] and meta_punct["final_tokens"] <= 106
    # Even when budget (=1) only fits the protected tail, the last word must never be sliced mid-word.
    tight_punct, _ = truncate_context_safely(long_punct, "Готово", False, approx_tok, model_max_ctx=23, reserve_gen_tokens=20, reserve_special_tokens=2)
    assert tight_punct == "Готово. ", tight_punct

    print("ruto_probe --self-test: GGUF v2 parser, trailing-delimiter adapter, 13 edge cases, leak guards, and 128-token truncation PASSED")
    return 0


# ---------------------------------------------------------------------------
# Live llama-server runner (for Q8_0 and F16 evaluation on loopback)
# ---------------------------------------------------------------------------

def _http_json(url: str, api_key: str, payload: Optional[Dict[str, Any]] = None, timeout: float = 5.0) -> Tuple[int, Any]:
    headers = {"Authorization": f"Bearer {api_key}"}
    data = None
    method = "GET"
    if payload is not None:
        method = "POST"
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=timeout) as resp:
            body = resp.read().decode("utf-8", errors="replace")
            return resp.status, json.loads(body) if body else {}
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        return e.code, body


def _rss_mib(pid: int) -> Optional[float]:
    try:
        out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(pid)], text=True).strip()
        return round(int(out) / 1024.0, 2) if out else None
    except Exception:
        return None


def run_live_probe(args: argparse.Namespace) -> int:
    model_path = args.model
    if not os.path.isfile(model_path):
        print(f"ERROR: model file not found: {model_path}", file=sys.stderr)
        return 2

    actual_sha = sha256_file(model_path)
    if args.expected_sha256 and actual_sha.lower() != args.expected_sha256.lower():
        print(f"ERROR: SHA-256 mismatch! expected={args.expected_sha256} actual={actual_sha}", file=sys.stderr)
        return 3

    gguf_info = inspect_gguf(model_path)
    api_key = str(uuid.uuid4())
    alias = str(uuid.uuid4())
    base_url = f"http://127.0.0.1:{args.port}"

    env = os.environ.copy()
    env["LLAMA_API_KEY"] = api_key
    cmd = [
        args.server,
        "-m", model_path,
        "--host", "127.0.0.1",
        "--port", str(args.port),
        "--ctx-size", str(args.ctx_size),
        "--parallel", "1",
        "--threads", "2",
        "--poll", "0",
        "--cache-ram", "0",
        "--n-gpu-layers", str(args.gpu_layers),
        "--alias", alias,
        "--offline",
        "--no-webui",
        "--log-disable",
    ]
    proc = subprocess.Popen(cmd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    report: Dict[str, Any] = {
        "sha256": actual_sha,
        "gguf": gguf_info,
        "server_args": cmd,
    }
    try:
        # Wait for readiness via /v1/models alias check (same protocol as PredictionRuntime)
        deadline = time.monotonic() + 30.0
        ready = False
        t_start = time.monotonic()
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                raise RuntimeError(f"llama-server exited prematurely with code {proc.returncode}")
            try:
                status, data = _http_json(f"{base_url}/v1/models", api_key, timeout=1.0)
                if status == 200 and any(m.get("id") == alias for m in data.get("data", [])):
                    ready = True
                    break
            except Exception:
                pass
            time.sleep(0.15)
        if not ready:
            raise TimeoutError("llama-server did not become ready within 30s")

        report["startup_ms"] = round((time.monotonic() - t_start) * 1000.0, 1)
        report["rss_after_load_mib"] = _rss_mib(proc.pid)
        _, props = _http_json(f"{base_url}/props", api_key)
        report["props"] = props

        def tokenize_live(text: str) -> List[int]:
            st, resp = _http_json(f"{base_url}/tokenize", api_key, {"content": text, "add_special": False})
            return resp.get("tokens", []) if st == 200 else []

        def detokenize_live(toks: List[int]) -> str:
            st, resp = _http_json(f"{base_url}/detokenize", api_key, {"tokens": toks})
            return resp.get("content", "") if st == 200 else ""

        # Round-trip & tokens/word measurements
        roundtrip_results = []
        for case in MANDATORY_EDGE_CASES:
            toks = tokenize_live(case["before"])
            detok = detokenize_live(toks)
            roundtrip_results.append({
                "id": case["id"],
                "input": case["before"],
                "token_count": len(toks),
                "exact_roundtrip": detok == case["before"],
                "detokenized": detok,
            })
        report["roundtrip"] = roundtrip_results

        # Average tokens per Russian word (both bare and trailing-space forms)
        ru_sample_words = [
            "привет", "твои", "дела", "после", "согласования", "предложения",
            "качественные", "обратную", "связь", "сообщение", "встречи", "проверь",
            "сборку", "результат", "сегодня", "завтра", "обсудим", "детали",
            "документацию", "пользователей", "ёлка", "подъезжаю", "кофейня", "передохнуть",
        ]
        bare_tok_counts = [len(tokenize_live(w)) for w in ru_sample_words]
        spaced_tok_counts = [len(tokenize_live(w + " ")) for w in ru_sample_words]
        report["ru_tokens_per_word"] = {
            "sample_count": len(ru_sample_words),
            "avg_bare_word": round(sum(bare_tok_counts) / len(bare_tok_counts), 3),
            "avg_word_with_trailing_space": round(sum(spaced_tok_counts) / len(spaced_tok_counts), 3),
            "min_with_space": min(spaced_tok_counts),
            "max_with_space": max(spaced_tok_counts),
        }

        # Live 128-token context window truncation verification (>140 tokens raw)
        long_ru_prefix = (
            "Вчера вечером мы долго обсуждали архитектуру нового сервиса и "
            "согласовывали требования к производительности, надежности, безопасности, "
            "мониторингу, логированию, резервному копированию и автоматическому "
            "восстановлению после сбоев в распределенных кластерах на разных площадках, "
            "а также отдельно проверили миграцию баз данных, очереди сообщений, "
            "балансировку нагрузки, таймауты сетевых соединений, политику повторов "
            "и оповещения дежурных инженеров в ночное время, "
            "поэтому сегодня утром нужно срочно подготовить подробный отчет по итогам "
            "встречи и отправить финальный вариант документа всем участникам рабочей группы "
            "до конца рабочего дня после согласова"
        )
        raw_long_toks = len(tokenize_live(long_ru_prefix))
        trimmed_long, trim_meta = truncate_context_safely(
            long_ru_prefix, "согласова", True, tokenize_live, model_max_ctx=128
        )
        trim_prep = (
            prepare_ruto_trailing_delimiter(trimmed_long, "согласова", True)
            if trimmed_long is not None else None
        )
        trim_comp_ok = False
        trim_comp_suggestion = None
        trim_comp_ms = None
        if trim_prep and not trim_prep.abstain_reason:
            t0 = time.monotonic()
            st_t, resp_t = _http_json(
                f"{base_url}/completion",
                api_key,
                {
                    "prompt": trim_prep.prompt,
                    "grammar": trim_prep.grammar,
                    "n_predict": 24,
                    "temperature": 0,
                    "n_probs": 1,
                    "post_sampling_probs": False,
                    "cache_prompt": False,
                    "id_slot": 0,
                },
                timeout=2.0,
            )
            trim_comp_ms = round((time.monotonic() - t0) * 1000.0, 2)
            if st_t == 200:
                c_t = resp_t.get("content", "")
                p_t = resp_t.get("completion_probabilities", [])
                sp_t: List[Tuple[int, int, float]] = []
                cb = 0
                for p in p_t:
                    ts = p.get("token", "")
                    bl = len(ts.encode("utf-8"))
                    sp_t.append((cb, cb + bl, float(p.get("logprob", -99.0))))
                    cb += bl
                comp_t = resp_t.get("stop", False) and resp_t.get("stop_type") in ("eos", "word")
                parsed_t = extract_completion_from_stream(trim_prep, c_t, sp_t, comp_t)
                trim_comp_ok = bool(parsed_t["ok"])
                trim_comp_suggestion = parsed_t["suggestion"]
        # Also probe over-128 raw prompt directly on server to see how server behaves at ctx_size
        over_st, over_resp = _http_json(
            f"{base_url}/completion",
            api_key,
            {
                "prompt": long_ru_prefix + " ",
                "n_predict": 4,
                "temperature": 0,
                "cache_prompt": False,
                "id_slot": 0,
            },
            timeout=2.0,
        )
        report["truncation_128_live"] = {
            "raw_long_tokens": raw_long_toks,
            "trim_meta": trim_meta,
            "trimmed_preserves_prefix": bool(trimmed_long and trimmed_long.endswith(" согласова")),
            "trimmed_completion_ok": trim_comp_ok,
            "trimmed_completion_suggestion": trim_comp_suggestion,
            "trimmed_completion_ms": trim_comp_ms,
            "untruncated_server_status": over_st,
            "untruncated_server_error": None if over_st == 200 else str(over_resp)[:180],
        }

        # Streaming SSE + cancellation + timeout verification
        stream_req = urllib.request.Request(
            f"{base_url}/completion",
            data=json.dumps({
                "prompt": "Привет, как твои ",
                "grammar": 'root ::= ruword (" " ruword){0,2}\nruword ::= [А-Яа-яЁё]{1,32}',
                "n_predict": 16,
                "temperature": 0,
                "n_probs": 1,
                "post_sampling_probs": False,
                "stream": True,
                "cache_prompt": False,
                "id_slot": 0,
            }).encode("utf-8"),
            headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json", "Accept": "text/event-stream"},
            method="POST",
        )
        t_stream = time.monotonic()
        first_chunk_ms = None
        sse_chunks = 0
        sse_text = ""
        sse_cancel_ok = False
        with urllib.request.urlopen(stream_req, timeout=2.0) as sresp:
            for raw_line in sresp:
                line = raw_line.decode("utf-8", errors="replace").strip()
                if not line.startswith("data:"):
                    continue
                obj = json.loads(line[5:].strip())
                sse_chunks += 1
                if first_chunk_ms is None:
                    first_chunk_ms = round((time.monotonic() - t_stream) * 1000.0, 2)
                sse_text += obj.get("content", "")
                if obj.get("stop"):
                    break
        # Test mid-stream client disconnect (cancel) and confirm server stays healthy
        cancel_req = urllib.request.Request(
            f"{base_url}/completion",
            data=json.dumps({
                "prompt": "Сегодня утром мы ",
                "n_predict": 64,
                "temperature": 0,
                "stream": True,
                "cache_prompt": False,
                "id_slot": 0,
            }).encode("utf-8"),
            headers={"Authorization": f"Bearer {api_key}", "Content-Type": "application/json"},
            method="POST",
        )
        with urllib.request.urlopen(cancel_req, timeout=2.0) as cresp:
            cresp.readline()
        # Verify server immediately serves next request cleanly after client cancel
        st_after, _ = _http_json(f"{base_url}/v1/models", api_key, timeout=2.0)
        sse_cancel_ok = (st_after == 200)
        report["stream_and_cancel_check"] = {
            "sse_chunks": sse_chunks,
            "first_chunk_ms": first_chunk_ms,
            "sse_text": sse_text,
            "server_healthy_after_cancel": sse_cancel_ok,
        }

        # Compare both schemes across mandatory edge cases
        scheme_results = []
        for case in MANDATORY_EDGE_CASES:
            for scheme_fn in (prepare_keyboop_current, lambda b, w, c: prepare_ruto_trailing_delimiter(b, w, c, allow_short_ru_probe=case.get("allow_short", False))):
                prep = scheme_fn(case["before"], case["context_word"], case["completing"])
                if prep.abstain_reason:
                    scheme_results.append({"id": case["id"], "scheme": prep.scheme, "abstained": prep.abstain_reason})
                    continue
                t0 = time.monotonic()
                st, resp = _http_json(
                    f"{base_url}/completion",
                    api_key,
                    {
                        "prompt": prep.prompt,
                        "grammar": prep.grammar,
                        "n_predict": 24,
                        "temperature": 0,
                        "n_probs": 1,
                        "post_sampling_probs": False,
                        "cache_prompt": False,
                        "id_slot": 0,
                    },
                    timeout=2.0,
                )
                elapsed_ms = round((time.monotonic() - t0) * 1000.0, 2)
                if st != 200:
                    scheme_results.append({"id": case["id"], "scheme": prep.scheme, "http_status": st, "elapsed_ms": elapsed_ms})
                    continue
                content = resp.get("content", "")
                probs = resp.get("completion_probabilities", [])
                spans: List[Tuple[int, int, float]] = []
                cur_b = 0
                for p in probs:
                    tok_str = p.get("token", "")
                    b_len = len(tok_str.encode("utf-8"))
                    spans.append((cur_b, cur_b + b_len, float(p.get("logprob", -99.0))))
                    cur_b += b_len
                complete = resp.get("stop", False) and resp.get("stop_type") in ("eos", "word")
                parsed = extract_completion_from_stream(prep, content, spans, complete)
                scheme_results.append({
                    "id": case["id"],
                    "scheme": prep.scheme,
                    "elapsed_ms": elapsed_ms,
                    "raw_content": content,
                    "stop_type": resp.get("stop_type"),
                    **parsed,
                })
        report["edge_case_eval"] = scheme_results

        # Aggregate summary per scheme (complete words vs fragments, leaks, p50/p95 ms)
        def _pct(vals: List[float], q: float) -> Optional[float]:
            if not vals:
                return None
            sv = sorted(vals)
            idx = max(0, min(len(sv) - 1, int(math.ceil(len(sv) * q)) - 1))
            return round(sv[idx], 2)

        scheme_summary: Dict[str, Any] = {}
        for sname in ("keyboop-current", "ruto-trailing"):
            rows = [r for r in scheme_results if r.get("scheme") == sname]
            evaluated = [r for r in rows if "abstained" not in r and "http_status" not in r]
            latencies = [r["elapsed_ms"] for r in evaluated if "elapsed_ms" in r]
            usable = [r for r in evaluated if r.get("suggestion")]
            fragments = [r for r in evaluated if not r.get("suggestion") and r.get("raw_content")]
            scheme_summary[sname] = {
                "total_cases": len(rows),
                "abstained": sum(1 for r in rows if "abstained" in r),
                "http_errors": sum(1 for r in rows if "http_status" in r),
                "evaluated": len(evaluated),
                "complete_usable_suggestions": len(usable),
                "fragments_or_empty": len(fragments),
                "double_spaces": sum(1 for r in evaluated if r.get("double_space")),
                "repeated_prefix": sum(1 for r in evaluated if r.get("repeated_prefix")),
                "leaked_special": sum(1 for r in evaluated if r.get("leaked_special")),
                "replay_mismatch": sum(1 for r in evaluated if r.get("error") == "replay_mismatch"),
                "p50_ms": _pct(latencies, 0.50),
                "p95_ms": _pct(latencies, 0.95),
            }
        report["scheme_summary"] = scheme_summary

        # Candidate rescoring capability check:
        # (a) /v1/completions with echo=True (expected unsupported in b11490)
        echo_st, echo_resp = _http_json(
            f"{base_url}/v1/completions",
            api_key,
            {"model": alias, "prompt": "Привет, как твои дела", "max_tokens": 0, "echo": True, "logprobs": 1},
        )
        # (b) Grammar-forced candidate scoring check:
        # Compare unconstrained top-5 first-token logprobs vs forced-grammar logprobs for 3 candidates
        # (one plausible, one moderate, one implausible) and time scoring 5 candidates sequentially with cache_prompt=True.
        unc_st, unc_resp = _http_json(
            f"{base_url}/completion",
            api_key,
            {"prompt": "Спасибо за обратную ", "n_predict": 1, "temperature": 0, "n_probs": 5, "post_sampling_probs": False, "cache_prompt": True, "id_slot": 0},
        )
        candidates_to_score = ["связь", "дорогу", "помощь", "информацию", "табуретку"]
        forced_candidates = []
        t_rescore_all = time.monotonic()
        for cand in candidates_to_score:
            tc0 = time.monotonic()
            fst, fresp = _http_json(
                f"{base_url}/completion",
                api_key,
                {"prompt": "Спасибо за обратную ", "grammar": f'root ::= "{cand} "', "n_predict": 16, "temperature": 0, "n_probs": 1, "post_sampling_probs": False, "cache_prompt": True, "id_slot": 0},
            )
            c_ms = round((time.monotonic() - tc0) * 1000.0, 2)
            probs = fresp.get("completion_probabilities", []) if fst == 200 else []
            # Exclude trailing forced EOS token ("") when computing candidate logprob sum/mean
            non_eos = [p for p in probs if p.get("token", "") != ""]
            tok_lps = [float(p.get("logprob", -99.0)) for p in non_eos]
            eos_lps = [float(p.get("logprob", -99.0)) for p in probs if p.get("token", "") == ""]
            top_probs = [p.get("top_logprobs", []) for p in probs]
            forced_candidates.append({
                "candidate": cand,
                "status": fst,
                "content": fresp.get("content", "") if fst == 200 else None,
                "elapsed_ms": c_ms,
                "tokens": [p.get("token") for p in non_eos],
                "token_logprobs": tok_lps,
                "forced_eos_logprob": eos_lps[0] if eos_lps else None,
                "sum_logprob_no_eos": round(sum(tok_lps), 4) if tok_lps else None,
                "mean_logprob_no_eos": round(sum(tok_lps) / len(tok_lps), 4) if tok_lps else None,
                "first_top_logprob": top_probs[0][0] if top_probs and top_probs[0] else None,
            })
        rescore_5_total_ms = round((time.monotonic() - t_rescore_all) * 1000.0, 2)
        report["rescoring_probe"] = {
            "v1_echo_status": echo_st,
            "v1_echo_response": str(echo_resp)[:240],
            "unconstrained_top5": unc_resp.get("completion_probabilities", []) if unc_st == 200 else unc_st,
            "forced_candidates": forced_candidates,
            "five_candidate_total_ms": rescore_5_total_ms,
        }
        report["rss_peak_mib"] = _rss_mib(proc.pid)
    finally:
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=2)

    if args.json_out:
        with open(args.json_out, "w", encoding="utf-8") as f:
            json.dump(report, f, indent=2, ensure_ascii=False)
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="RUTO 65M Task 3.2 GGUF & adapter probe")
    parser.add_argument("--self-test", action="store_true", help="Run offline self-tests without weights")
    parser.add_argument("--model", help="Path to GGUF weights file")
    parser.add_argument("--expected-sha256", help="Expected SHA-256 hex digest")
    parser.add_argument("--server", default="/Applications/Keyboop.app/Contents/Helpers/llama/llama-server")
    parser.add_argument("--port", type=int, default=18191)
    parser.add_argument("--ctx-size", type=int, default=512)
    parser.add_argument("--gpu-layers", type=int, default=99)
    parser.add_argument("--json-out", help="Optional JSON output path")
    args = parser.parse_args()

    if args.self_test:
        return run_self_test()
    if args.model:
        return run_live_probe(args)
    parser.print_help()
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
