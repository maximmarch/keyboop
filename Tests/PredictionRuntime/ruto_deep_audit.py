#!/usr/bin/env python3
"""
Section 11 — Deep Root-Cause Investigation of RUTO 65M (Q8_0 and F16).

Modes:
  1. --self-test
     Offline unit tests (sandbox-safe): GGUF v2 full KV reader, embedded
     SentencePiece ModelProto protobuf parser, exact SentencePiece BPE
     suffix-space encoder, and output/metric helpers.
  2. --audit [--port 18192] [--json-out /tmp/keyboop-eval-models/ruto-deep-audit-report.json]
     Verifies SHA-256 of already-downloaded Q8_0 and F16 GGUF files in
     /tmp/keyboop-eval-models/, dumps complete GGUF v2 metadata & embedded
     SentencePiece config, runs live root-cause diagnostic batteries on
     isolated loopback llama-server (port 18192, single slot, Bearer auth,
     clean teardown), and evaluates RU next-word and RU completion on
     dev.json and calibration.json (NEVER opens holdout_sealed.json).
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import os
import re
import struct
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request
import uuid
from collections import Counter
from pathlib import Path
from typing import Any, Dict, List, Optional, Sequence, Tuple

REPO_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SERVER = "/Applications/Keyboop.app/Contents/Helpers/llama/llama-server"
DEFAULT_Q8_PATH = "/tmp/keyboop-eval-models/futo_ru_65m_v2_Q8_0.gguf"
DEFAULT_F16_PATH = "/tmp/keyboop-eval-models/futo_ru_65m_v2_f16.gguf"
EXPECTED_Q8_SHA256 = "f0d3766d918e42d1eff29c81e3617737b9ed59400c94c0b7c2bfb93e00a1efac"
EXPECTED_F16_SHA256 = "6367ed47db22aec6a7a27bdec3659804513845d2c218e313ea33206baffcf74f"

# GGUF v2/v3 constants
GGUF_MAGIC = b"GGUF"
SCALAR_FORMATS: Dict[int, Tuple[str, int]] = {
    0: ("<B", 1),
    1: ("<b", 1),
    2: ("<H", 2),
    3: ("<h", 2),
    4: ("<I", 4),
    5: ("<i", 4),
    6: ("<f", 4),
    7: ("<?", 1),
    10: ("<Q", 8),
    11: ("<q", 8),
    12: ("<d", 8),
}

SPECIAL_TOKEN_RE = re.compile(r"<[A-Z0-9_]+>|<0x[0-9A-Fa-f]{2}>")
CYR_WORD_RE = re.compile(r"^[А-Яа-яЁё]+$")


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
# Complete GGUF v2/v3 metadata & vocab loader
# ---------------------------------------------------------------------------

def _read_exact(f, n: int) -> bytes:
    buf = f.read(n)
    if len(buf) != n:
        raise EOFError(f"Unexpected EOF: needed {n}, got {len(buf)}")
    return buf


def _read_gguf_string(f) -> str:
    (length,) = struct.unpack("<Q", _read_exact(f, 8))
    return _read_exact(f, length).decode("utf-8", errors="replace")


def _read_gguf_value(f, vtype: int, keep_array: bool = False) -> Any:
    if vtype in SCALAR_FORMATS:
        fmt, sz = SCALAR_FORMATS[vtype]
        return struct.unpack(fmt, _read_exact(f, sz))[0]
    if vtype == 8:
        return _read_gguf_string(f)
    if vtype == 9:
        et, cnt = struct.unpack("<IQ", _read_exact(f, 12))
        if keep_array:
            if et == 0:
                return _read_exact(f, cnt)
            return [_read_gguf_value(f, et, False) for _ in range(cnt)]
        if et in SCALAR_FORMATS:
            f.seek(SCALAR_FORMATS[et][1] * cnt, os.SEEK_CUR)
            return f"<array[{cnt}] type={et}>"
        for _ in range(cnt):
            _read_gguf_value(f, et, False)
        return f"<array[{cnt}] type={et}>"
    raise ValueError(f"Unknown GGUF type: {vtype}")


def read_gguf_full(path: str) -> Dict[str, Any]:
    """Read complete GGUF header, all KV entries, tokens, scores, token_types, and ext_tokenizer_data."""
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        magic = _read_exact(f, 4)
        if magic != GGUF_MAGIC:
            raise ValueError(f"Not GGUF: {magic!r}")
        version, tensor_count, kv_count = struct.unpack("<IQQ", _read_exact(f, 20))
        kv_summary: Dict[str, Any] = {}
        tokens: List[str] = []
        scores: List[float] = []
        token_types: List[int] = []
        ext_tok_bytes: Optional[bytes] = None
        for _ in range(kv_count):
            key = _read_gguf_string(f)
            (vtype,) = struct.unpack("<I", _read_exact(f, 4))
            if key == "tokenizer.ggml.tokens":
                tokens = _read_gguf_value(f, vtype, True)
                kv_summary[key] = f"<string[{len(tokens)}]>"
            elif key == "tokenizer.ggml.scores":
                scores = _read_gguf_value(f, vtype, True)
                kv_summary[key] = f"<float32[{len(scores)}] min={min(scores):.1f} max={max(scores):.1f}>"
            elif key == "tokenizer.ggml.token_type":
                token_types = _read_gguf_value(f, vtype, True)
                kv_summary[key] = f"<int32[{len(token_types)}] dist={dict(Counter(token_types))}>"
            elif key == "keyboardlm.ext_tokenizer_data":
                ext_tok_bytes = _read_gguf_value(f, vtype, True)
                kv_summary[key] = (
                    f"<uint8[{len(ext_tok_bytes)}] sha256={hashlib.sha256(ext_tok_bytes).hexdigest()[:16]}>"
                )
            else:
                kv_summary[key] = _read_gguf_value(f, vtype, False)

    return {
        "path": path,
        "bytes": size,
        "gguf_version": version,
        "tensor_count": tensor_count,
        "kv_count": kv_count,
        "kv": kv_summary,
        "tokens": tokens,
        "scores": scores,
        "token_types": token_types,
        "ext_tokenizer_data": ext_tok_bytes,
    }


# ---------------------------------------------------------------------------
# Pure-Python SentencePiece ModelProto protobuf parser
# ---------------------------------------------------------------------------

def _parse_protobuf(buf: bytes) -> List[Tuple[int, int, Any]]:
    i = 0
    n = len(buf)
    fields: List[Tuple[int, int, Any]] = []
    while i < n:
        tag = 0
        shift = 0
        while True:
            b = buf[i]
            i += 1
            tag |= (b & 0x7F) << shift
            if not (b & 0x80):
                break
            shift += 7
        fn = tag >> 3
        wt = tag & 7
        if wt == 0:
            val = 0
            shift = 0
            while True:
                b = buf[i]
                i += 1
                val |= (b & 0x7F) << shift
                if not (b & 0x80):
                    break
                shift += 7
        elif wt == 1:
            val = buf[i : i + 8]
            i += 8
        elif wt == 2:
            ln = 0
            shift = 0
            while True:
                b = buf[i]
                i += 1
                ln |= (b & 0x7F) << shift
                if not (b & 0x80):
                    break
                shift += 7
            val = buf[i : i + ln]
            i += ln
        elif wt == 5:
            val = buf[i : i + 4]
            i += 4
        else:
            raise ValueError(f"Unsupported protobuf wire type {wt}")
        fields.append((fn, wt, val))
    return fields


def parse_sentencepiece_model(sp_bytes: bytes) -> Dict[str, Any]:
    """Parse TrainerSpec, NormalizerSpec, and SentencePiece piece type counts."""
    top = _parse_protobuf(sp_bytes)
    piece_type_counts: Counter[int] = Counter()
    piece_strings: List[str] = []
    trainer_spec: Dict[str, Any] = {}
    normalizer_spec: Dict[str, Any] = {}

    # Exact field numbers from google/sentencepiece sentencepiece_model.proto
    trainer_field_map = {
        1: ("input", "str"),
        2: ("model_prefix", "str"),
        3: ("model_type", "enum_model_type"),
        4: ("vocab_size", "int"),
        10: ("character_coverage", "float"),
        11: ("input_sentence_size", "int"),
        19: ("split_by_whitespace", "bool"),
        24: ("treat_whitespace_as_suffix", "bool"),
        26: ("split_digits", "bool"),
        33: ("hard_vocab_limit", "bool"),
        35: ("byte_fallback", "bool"),
        40: ("unk_id", "int"),
        41: ("bos_id", "int"),
        42: ("eos_id", "int"),
        43: ("pad_id", "int"),
    }
    model_type_names = {1: "UNIGRAM", 2: "BPE", 3: "WORD", 4: "CHAR"}
    norm_field_map = {
        1: ("name", "str"),
        2: ("precompiled_charsmap", "bytes_len"),
        3: ("add_dummy_prefix", "bool"),
        4: ("remove_extra_whitespaces", "bool"),
        5: ("escape_whitespaces", "bool"),
    }

    uds_count = 0
    for fn, wt, val in top:
        if fn == 1:
            p_str = ""
            p_type = 1
            for pfn, _, pval in _parse_protobuf(val):
                if pfn == 1:
                    p_str = pval.decode("utf-8", errors="replace")
                elif pfn == 3:
                    p_type = int(pval)
            piece_strings.append(p_str)
            piece_type_counts[p_type] += 1
        elif fn == 2:
            for k, wt2, v2 in _parse_protobuf(val):
                if k == 31:
                    uds_count += 1
                    continue
                if k in trainer_field_map:
                    fname, fkind = trainer_field_map[k]
                    if fkind == "str":
                        trainer_spec[fname] = v2.decode("utf-8", errors="replace")
                    elif fkind == "float":
                        trainer_spec[fname] = round(struct.unpack("<f", v2)[0], 6)
                    elif fkind == "bool":
                        trainer_spec[fname] = bool(v2)
                    elif fkind == "enum_model_type":
                        trainer_spec[fname] = model_type_names.get(int(v2), str(v2))
                    else:
                        trainer_spec[fname] = int(v2)
                else:
                    trainer_spec[f"field_{k}"] = v2.decode("utf-8", errors="replace") if wt2 == 2 else v2
            trainer_spec["user_defined_symbols_count"] = uds_count
        elif fn == 3:
            for k, wt2, v2 in _parse_protobuf(val):
                if k in norm_field_map:
                    fname, fkind = norm_field_map[k]
                    if fkind == "str":
                        normalizer_spec[fname] = v2.decode("utf-8", errors="replace")
                    elif fkind == "bytes_len":
                        normalizer_spec[fname] = f"<{len(v2)} bytes>"
                    elif fkind == "bool":
                        normalizer_spec[fname] = bool(v2)
                else:
                    normalizer_spec[f"field_{k}"] = f"<{len(v2)} bytes>" if wt2 == 2 else v2

    return {
        "piece_count": len(piece_strings),
        "piece_type_dist": dict(piece_type_counts),
        "trainer_spec": trainer_spec,
        "normalizer_spec": normalizer_spec,
        "piece_strings": piece_strings,
    }


# ---------------------------------------------------------------------------
# Exact SentencePiece BPE suffix-space encoder (no bogus leading ▁)
# ---------------------------------------------------------------------------

class ExactSpBpeTokenizer:
    """
    Deterministic SentencePiece BPE encoder matching RUTO's embedded SP model
    (model_type=BPE, treat_whitespace_as_suffix=true, byte_fallback=true).
    """

    def __init__(self, tokens: Sequence[str], scores: Sequence[float], token_types: Sequence[int]):
        self.tokens = list(tokens)
        self.scores = list(scores)
        self.token_types = list(token_types)
        self.tok2id: Dict[str, int] = {t: i for i, t in enumerate(self.tokens)}
        self.normal_scores: Dict[str, float] = {
            t: self.scores[i] for i, t in enumerate(self.tokens) if self.token_types[i] == 1
        }
        self.bos_id = self.tok2id.get("<s>", 1)
        self.eos_id = self.tok2id.get("</s>", 2)
        self.space_id = self.tok2id.get("\u2581", -1)

    def encode(self, text: str, add_dummy_prefix: bool = False, add_dummy_suffix: bool = False) -> List[int]:
        if not text:
            return []
        s = text.replace(" ", "\u2581")
        if add_dummy_prefix:
            s = "\u2581" + s
        if add_dummy_suffix:
            s = s + "\u2581"
        syms: List[str] = []
        for ch in s:
            if ch in self.normal_scores:
                syms.append(ch)
            else:
                for b in ch.encode("utf-8"):
                    syms.append(f"<0x{b:02X}>")
        while len(syms) >= 2:
            best_score = -1e18
            best_idx = -1
            for i in range(len(syms) - 1):
                pair = syms[i] + syms[i + 1]
                sc = self.normal_scores.get(pair)
                if sc is not None and sc > best_score:
                    best_score = sc
                    best_idx = i
            if best_idx < 0:
                break
            syms[best_idx : best_idx + 2] = [syms[best_idx] + syms[best_idx + 1]]
        return [self.tok2id[x] for x in syms]

    def decode_ids(self, ids: Sequence[int]) -> str:
        """Properly decode token IDs including <0xXX> byte fallback sequences."""
        out_bytes = bytearray()
        for tid in ids:
            piece = self.tokens[tid]
            if len(piece) == 6 and piece.startswith("<0x") and piece.endswith(">"):
                out_bytes.append(int(piece[3:5], 16))
            else:
                out_bytes.extend(piece.replace("\u2581", " ").encode("utf-8"))
        return out_bytes.decode("utf-8", errors="replace")


# ---------------------------------------------------------------------------
# Live llama-server helper (isolated loopback port 18192, Bearer auth)
# ---------------------------------------------------------------------------

class IsolatedLlamaServer:
    def __init__(self, server_bin: str, model_path: str, port: int = 18192, ctx_size: int = 512, gpu_layers: int = 99):
        self.server_bin = server_bin
        self.model_path = model_path
        self.port = port
        self.ctx_size = ctx_size
        self.gpu_layers = gpu_layers
        self.api_key = str(uuid.uuid4())
        self.alias = str(uuid.uuid4())
        self.base_url = f"http://127.0.0.1:{port}"
        self.proc: Optional[subprocess.Popen] = None
        self.startup_ms: float = 0.0
        self.rss_after_load_mib: Optional[float] = None
        self.peak_rss_mib: float = 0.0

    def _rss_mib(self) -> Optional[float]:
        if not self.proc:
            return None
        try:
            out = subprocess.check_output(["ps", "-o", "rss=", "-p", str(self.proc.pid)], text=True).strip()
            val = round(int(out) / 1024.0, 2) if out else None
            if val is not None and val > self.peak_rss_mib:
                self.peak_rss_mib = val
            return val
        except Exception:
            return None

    def http_json(self, path: str, payload: Optional[Dict[str, Any]] = None, timeout: float = 10.0) -> Tuple[int, Any]:
        headers = {"Authorization": f"Bearer {self.api_key}"}
        data = None
        method = "GET"
        if payload is not None:
            method = "POST"
            headers["Content-Type"] = "application/json"
            data = json.dumps(payload).encode("utf-8")
        req = urllib.request.Request(f"{self.base_url}{path}", data=data, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                body = r.read().decode("utf-8", errors="replace")
                return r.status, json.loads(body) if body else {}
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8", errors="replace")

    def __enter__(self) -> "IsolatedLlamaServer":
        env = os.environ.copy()
        env["LLAMA_API_KEY"] = self.api_key
        cmd = [
            self.server_bin,
            "-m", self.model_path,
            "--host", "127.0.0.1",
            "--port", str(self.port),
            "--ctx-size", str(self.ctx_size),
            "--parallel", "1",
            "--threads", "2",
            "--poll", "0",
            "--cache-ram", "0",
            "--n-gpu-layers", str(self.gpu_layers),
            "--alias", self.alias,
            "--offline",
            "--no-webui",
            "--log-disable",
        ]
        self.proc = subprocess.Popen(
            cmd, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL
        )
        t0 = time.monotonic()
        deadline = t0 + 30.0
        while time.monotonic() < deadline:
            if self.proc.poll() is not None:
                raise RuntimeError(f"llama-server exited early with code {self.proc.returncode}")
            try:
                st, d = self.http_json("/v1/models", timeout=1.0)
                if st == 200 and any(m.get("id") == self.alias for m in d.get("data", [])):
                    self.startup_ms = round((time.monotonic() - t0) * 1000.0, 2)
                    self.rss_after_load_mib = self._rss_mib()
                    return self
            except Exception:
                pass
            time.sleep(0.1)
        self.__exit__(None, None, None)
        raise TimeoutError("llama-server did not become ready in 30s")

    def __exit__(self, exc_type, exc, tb) -> None:
        if self.proc is not None:
            self._rss_mib()
            self.proc.terminate()
            try:
                self.proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                self.proc.kill()
                self.proc.wait(timeout=5)
            self.proc = None


# ---------------------------------------------------------------------------
# Dataset loading (strictly refuses sealed/holdout)
# ---------------------------------------------------------------------------

def load_v2_ru_positions(path: Path) -> Tuple[List[Dict[str, Any]], List[Dict[str, Any]]]:
    if "holdout" in path.name.lower() or "sealed" in path.name.lower():
        raise ValueError(f"Refused sealed/holdout dataset: {path}")
    data = json.loads(path.read_text(encoding="utf-8"))
    if data.get("sealed") is True or str(data.get("split", "")).lower() == "holdout":
        raise ValueError(f"Refused sealed/holdout dataset: {path}")
    ru_next = [p for p in data["positions"] if p.get("language") == "ru" and p.get("task") == "next_word"]
    ru_comp = [p for p in data["positions"] if p.get("language") == "ru" and p.get("task") == "completion"]
    return ru_next, ru_comp


# ---------------------------------------------------------------------------
# Diagnostic batteries & quantitative evaluator
# ---------------------------------------------------------------------------

def percentile(vals: Sequence[float], pct: float) -> float:
    if not vals:
        return 0.0
    s = sorted(vals)
    idx = min(len(s) - 1, max(0, int(math.ceil(pct / 100.0 * len(s))) - 1))
    return round(s[idx], 2)


def extract_first_word_from_unconstrained(text: str, completing: bool) -> Optional[str]:
    """
    Extract the first candidate word/suffix from unconstrained RUTO output.
    Rejects special/byte tokens, leading spaces, empty output, or non-Cyrillic junk.
    """
    if not text or SPECIAL_TOKEN_RE.search(text):
        # Stop before any special token if it appears AFTER a valid first word
        m_sp = SPECIAL_TOKEN_RE.search(text or "")
        if not m_sp or m_sp.start() == 0:
            return None
        text = text[: m_sp.start()]
    if text.startswith(" "):
        return None
    # Split on first space or punctuation/newline
    m = re.match(r"^([А-Яа-яЁё]+)", text)
    if not m:
        return None
    cand = m.group(1)
    if completing and len(cand) < 1:
        return None
    if not completing and len(cand) < 2:
        return None
    return cand


def run_single_model_audit(
    label: str,
    model_path: str,
    expected_sha256: str,
    server_bin: str,
    port: int,
    dev_ru_next: List[Dict[str, Any]],
    dev_ru_comp: List[Dict[str, Any]],
    cal_ru_next: List[Dict[str, Any]],
    cal_ru_comp: List[Dict[str, Any]],
) -> Dict[str, Any]:
    actual_sha = sha256_file(model_path)
    if actual_sha.lower() != expected_sha256.lower():
        raise ValueError(f"{label} SHA-256 mismatch: expected={expected_sha256}, actual={actual_sha}")

    gguf = read_gguf_full(model_path)
    sp_info = parse_sentencepiece_model(gguf["ext_tokenizer_data"]) if gguf["ext_tokenizer_data"] else {}
    tok = ExactSpBpeTokenizer(gguf["tokens"], gguf["scores"], gguf["token_types"])

    # Vocab distribution stats
    tokens = gguf["tokens"]
    vocab_stats = {
        "vocab_size": len(tokens),
        "leading_sp": sum(1 for t in tokens if t.startswith("\u2581") and not t.endswith("\u2581")),
        "trailing_sp": sum(1 for t in tokens if t.endswith("\u2581") and not t.startswith("\u2581")),
        "bare_sp_count": sum(1 for t in tokens if t == "\u2581"),
        "bare_sp_id": tok.space_id,
        "gguf_token_type_dist": dict(Counter(gguf["token_types"])),
        "sp_piece_type_dist": sp_info.get("piece_type_dist", {}),
        "sp_piece_mismatches": sum(
            1 for a, b in zip(tokens, sp_info.get("piece_strings", [])) if a != b
        ),
        "byte_tokens_mislabeled_as_user_defined": sum(
            1 for i in range(304, 560) if tokens[i].startswith("<0x") and gguf["token_types"][i] == 4
        ),
    }

    report: Dict[str, Any] = {
        "label": label,
        "path": model_path,
        "sha256": actual_sha,
        "bytes": gguf["bytes"],
        "gguf_version": gguf["gguf_version"],
        "tensor_count": gguf["tensor_count"],
        "kv_count": gguf["kv_count"],
        "kv": gguf["kv"],
        "sp_trainer_spec": sp_info.get("trainer_spec", {}),
        "sp_normalizer_spec": sp_info.get("normalizer_spec", {}),
        "vocab_stats": vocab_stats,
    }

    with IsolatedLlamaServer(server_bin, model_path, port=port, ctx_size=512, gpu_layers=99) as srv:
        report["startup_ms"] = srv.startup_ms
        report["rss_after_load_mib"] = srv.rss_after_load_mib

        # ------------------------------------------------------------------
        # Battery A: Tokenization & Detokenization comparison
        # ------------------------------------------------------------------
        tok_cases = [
            "Привет, как твои ",
            "привет, как твои ",
            "Спасибо за обратную ",
            "Добрый ",
            "добрый ",
            "после согласова",
            "ёлка ",
            "елка ",
            "Отлично 👍 давай ",
            "Первая строка.\nПривет, как ",
            "Отправь запрос в API ",
            "Готово. ",
            "СЛОВО ",
        ]
        tok_audit = []
        for s in tok_cases:
            _, r_ns = srv.http_json("/tokenize", {"content": s, "add_special": False})
            _, r_sp = srv.http_json("/tokenize", {"content": s, "add_special": True})
            llama_ids = r_ns.get("tokens", [])
            exact_ids = tok.encode(s)
            _, detok_llama = srv.http_json("/detokenize", {"tokens": llama_ids})
            _, detok_exact = srv.http_json("/detokenize", {"tokens": exact_ids})
            tok_audit.append({
                "input": s,
                "llama_ids_no_special": llama_ids,
                "llama_pieces": [tokens[i] for i in llama_ids],
                "llama_has_bogus_lead_space": bool(llama_ids and llama_ids[0] == tok.space_id),
                "llama_ids_with_special": r_sp.get("tokens", []),
                "exact_sp_ids": exact_ids,
                "exact_sp_pieces": [tokens[i] for i in exact_ids],
                "ids_match_after_stripping_lead_space": (
                    (llama_ids[1:] if llama_ids and llama_ids[0] == tok.space_id else llama_ids) == exact_ids
                ),
                "llama_detok_exact_ids": detok_exact.get("content", ""),
                "exact_roundtrip_via_llama_detok": detok_exact.get("content", "") == s,
                "exact_roundtrip_via_byte_decode": tok.decode_ids(exact_ids) == s,
            })
        report["battery_a_tokenization"] = tok_audit

        # Explicit byte-fallback detokenization bug check (<0xD0><0x99> = 'Й', emoji 👍)
        _, detok_й = srv.http_json("/detokenize", {"tokens": [tok.tok2id["<0xD0>"], tok.tok2id["<0x99>"]]})
        emoji_ids = tok.encode("👍")
        _, detok_emoji = srv.http_json("/detokenize", {"tokens": emoji_ids})
        report["battery_a_byte_detok_bug"] = {
            "cyrillic_short_i_ids": [tok.tok2id["<0xD0>"], tok.tok2id["<0x99>"]],
            "llama_detok_short_i": detok_й.get("content", ""),
            "expected_short_i": "Й",
            "emoji_ids": emoji_ids,
            "llama_detok_emoji": detok_emoji.get("content", ""),
            "expected_emoji": "👍",
            "bug_confirmed": detok_й.get("content", "") != "Й" or detok_emoji.get("content", "") != "👍",
        }

        # ------------------------------------------------------------------
        # Battery B: Unconstrained vs GBNF, BOS vs no-BOS, Casing, Long context
        # ------------------------------------------------------------------
        probe_prompts = [
            ("ru_greet_cap", "Привет, как твои ", False),
            ("ru_greet_low", "привет, как твои ", False),
            ("ru_dobry_cap", "Добрый ", False),
            ("ru_dobry_low", "добрый ", False),
            ("ru_feedback_cap", "Спасибо за обратную ", False),
            ("ru_feedback_low", "спасибо за обратную ", False),
            ("ru_quality", "Хочу более качественные ", False),
            ("ru_tomorrow", "Завтра будет ", False),
            ("ru_weather", "Сегодня хорошая ", False),
            ("ru_long_ctx", "Вчера вечером мы долго обсуждали план релиза на следующую неделю и решили отправить финальный отчёт в ", False),
            ("ru_long_chat", "Привет! Ты уже выехал из дома или ещё собираешься? Напиши мне, когда будешь ", False),
            ("ru_comp_soglasova", "после согласова", True),
            ("ru_comp_priv", "Прив", True),
            ("ru_comp_yol", "ёл", True),
            ("ru_period", "Готово. ", False),
            ("ru_emoji", "Отлично 👍 давай ", False),
            ("ru_newline", "Первая строка.\nПривет, как ", False),
            ("ru_allcaps", "СЛОВО ", False),
        ]
        next_gram = 'root ::= ruword (" " ruword){0,2} " "?\nruword ::= [А-Яа-яЁё]{1,32}'
        battery_b = []
        for pid, text, is_comp in probe_prompts:
            exact_ids = tok.encode(text)
            row: Dict[str, Any] = {"id": pid, "prompt": text, "completing": is_comp, "modes": {}}
            mode_specs = [
                ("str_unconstrained", text, None),
                ("exact_bos_unconstrained", [tok.bos_id] + exact_ids, None),
                ("exact_nobos_unconstrained", exact_ids, None),
            ]
            if not is_comp:
                mode_specs.append(("exact_bos_gbnf", [tok.bos_id] + exact_ids, next_gram))
                mode_specs.append(("exact_nobos_gbnf", exact_ids, next_gram))
            for mname, pr, gram in mode_specs:
                payload: Dict[str, Any] = {
                    "prompt": pr,
                    "n_predict": 6,
                    "temperature": 0,
                    "n_probs": 5,
                    "post_sampling_probs": False,
                    "cache_prompt": False,
                    "id_slot": 0,
                }
                if gram:
                    payload["grammar"] = gram
                st, resp = srv.http_json("/completion", payload)
                if st == 200:
                    probs = resp.get("completion_probabilities", [])
                    step0 = [
                        (tp["token"], round(float(tp["logprob"]), 3))
                        for tp in (probs[0].get("top_logprobs", [])[:5] if probs else [])
                    ]
                    gen_toks = [x.get("token", "") for x in probs]
                    row["modes"][mname] = {
                        "content": resp.get("content", ""),
                        "gen_tokens": gen_toks,
                        "step0_top5": step0,
                        "step0_is_xec": bool(step0 and step0[0][0] == "<XEC>"),
                    }
                else:
                    row["modes"][mname] = {"http_error": st}
            battery_b.append(row)
        report["battery_b_generation_modes"] = battery_b

        # ------------------------------------------------------------------
        # Battery C: FUTO special tokens & xbu_char_autocorrect_v1 format probe
        # ------------------------------------------------------------------
        xbu = tok.tok2id["<XBU>"]
        xbc = tok.tok2id["<XBC>"]
        xec = tok.tok2id["<XEC>"]
        futo0 = tok.tok2id["<FUTO0>"]
        xc0 = tok.tok2id["<XC0>"]

        prefix_probes = []
        for p in ["Добрый ", "Спасибо за обратную ", "Привет, как твои "]:
            ids = tok.encode(p)
            sub: Dict[str, Any] = {}
            for sp_name, sp_prefix in [
                ("<XEC>", [xec]),
                ("<s>+<XEC>", [tok.bos_id, xec]),
                ("<FUTO0>", [futo0]),
                ("<XC0>", [xc0]),
            ]:
                st, resp = srv.http_json(
                    "/completion",
                    {
                        "prompt": sp_prefix + ids,
                        "n_predict": 4,
                        "temperature": 0,
                        "n_probs": 5,
                        "post_sampling_probs": False,
                        "cache_prompt": False,
                        "id_slot": 0,
                    },
                )
                probs = resp.get("completion_probabilities", []) if st == 200 else []
                sub[sp_name] = {
                    "gen_tokens": [x.get("token", "") for x in probs],
                    "step0_top3": [
                        (tp["token"], round(float(tp["logprob"]), 3))
                        for tp in (probs[0].get("top_logprobs", [])[:3] if probs else [])
                    ],
                }
            prefix_probes.append({"prompt": p, "results": sub})

        # XBU autocorrect training-format diagnostic (STRICTLY diagnostic — NOT for production)
        xbu_probes = []
        for ctx, typed_word in [
            ("Добрый ", "ден"),
            ("Добрый ", "день"),
            ("Добрый ", "дегь"),
            ("Привет, как твои ", "дел"),
            ("Привет, как твои ", "дела"),
            ("Привет, как твои ", "дкла"),
            ("Спасибо за обратную ", "свя"),
            ("Спасибо за обратную ", "связб"),
            ("после ", "согласова"),
            ("Сегодня хорошая ", "погола"),
        ]:
            char_ids = [tok.tok2id[f"<CHAR_RU_{ch.upper()}>"] for ch in typed_word]
            for bos_tag, prefix_ids in [("bos", [tok.bos_id]), ("nobos", [])]:
                pr = prefix_ids + tok.encode(ctx) + [xbu] + char_ids + [xbc]
                st, resp = srv.http_json(
                    "/completion",
                    {
                        "prompt": pr,
                        "n_predict": 6,
                        "temperature": 0,
                        "n_probs": 5,
                        "post_sampling_probs": False,
                        "cache_prompt": False,
                        "id_slot": 0,
                    },
                )
                probs = resp.get("completion_probabilities", []) if st == 200 else []
                xbu_probes.append({
                    "ctx": ctx,
                    "typed": typed_word,
                    "bos_mode": bos_tag,
                    "gen_tokens": [x.get("token", "") for x in probs],
                    "step0_top3": [
                        (tp["token"], round(float(tp["logprob"]), 3))
                        for tp in (probs[0].get("top_logprobs", [])[:3] if probs else [])
                    ],
                })
        report["battery_c_futo_format"] = {
            "special_prefix_probes": prefix_probes,
            "xbu_autocorrect_diagnostic": xbu_probes,
        }

        # ------------------------------------------------------------------
        # Battery D: Quantitative Eval on dev.json & calibration.json (RU only)
        # Compare 3 adapters:
        #   1. exact_bos_unconstrained (no GBNF, exact SP BPE + BOS)
        #   2. exact_nobos_unconstrained (no GBNF, exact SP BPE, no BOS)
        #   3. exact_bos_gbnf (exact SP BPE + BOS + suffix-space GBNF)
        #   4. exact_nobos_gbnf (exact SP BPE + no BOS + suffix-space GBNF)
        # ------------------------------------------------------------------
        def eval_slice(positions: List[Dict[str, Any]], completing: bool, mode: str) -> Dict[str, Any]:
            n = len(positions)
            shown = 0
            hit1 = 0
            hit3 = 0
            xec_step0 = 0
            special_leaks = 0
            http_errors = 0
            latencies: List[float] = []
            saved_chars = 0
            wasted_chars = 0
            samples_hit: List[Dict[str, Any]] = []
            samples_miss: List[Dict[str, Any]] = []

            use_bos = "bos" in mode and "nobos" not in mode
            use_gbnf = "gbnf" in mode

            for pos in positions:
                left = pos["left_context"]
                prefix = pos.get("prefix") or ""
                expected = pos["expected"]
                alts = [expected.lower()] + [a.lower() for a in pos.get("acceptable_alternatives", [])]

                if completing:
                    if not prefix or not left.endswith(prefix):
                        continue
                    if use_gbnf:
                        # Replay prefix in GBNF; prompt is left without prefix
                        prompt_str = left[: -len(prefix)]
                        ids = tok.encode(prompt_str)
                        if len(ids) > 106:
                            ids = ids[-106:]
                        pr = ([tok.bos_id] + ids) if use_bos else (ids if ids else [tok.bos_id])
                        gram = (
                            f'root ::= "{prefix}" [А-Яа-яЁё]{{0,24}} (" " ruword){{0,1}} " "?\n'
                            'ruword ::= [А-Яа-яЁё]{1,32}'
                        )
                    else:
                        # Unconstrained completion: feed FULL left_context (including partial word!)
                        ids = tok.encode(left)
                        if len(ids) > 106:
                            ids = ids[-106:]
                        pr = ([tok.bos_id] + ids) if use_bos else ids
                        gram = None
                else:
                    ids = tok.encode(left)
                    if len(ids) > 106:
                        ids = ids[-106:]
                    pr = ([tok.bos_id] + ids) if use_bos else ids
                    gram = next_gram if use_gbnf else None

                payload: Dict[str, Any] = {
                    "prompt": pr,
                    "n_predict": 8,
                    "temperature": 0,
                    "n_probs": 5,
                    "post_sampling_probs": False,
                    "cache_prompt": False,
                    "id_slot": 0,
                }
                if gram:
                    payload["grammar"] = gram

                t0 = time.monotonic()
                st, resp = srv.http_json("/completion", payload)
                latencies.append((time.monotonic() - t0) * 1000.0)
                if st != 200:
                    http_errors += 1
                    continue

                content = resp.get("content", "")
                probs = resp.get("completion_probabilities", [])
                if probs:
                    top_lps = probs[0].get("top_logprobs", [])
                    if top_lps and top_lps[0].get("token") == "<XEC>":
                        xec_step0 += 1

                if SPECIAL_TOKEN_RE.search(content):
                    special_leaks += 1

                # Extract predicted word/suffix
                if completing and use_gbnf:
                    if not content.startswith(prefix):
                        continue
                    raw_suffix = content[len(prefix) :]
                    cand = extract_first_word_from_unconstrained(raw_suffix, completing=True)
                else:
                    cand = extract_first_word_from_unconstrained(content, completing=completing)

                # Step-0 top-3 check (for unconstrained or next-word single-token hits)
                top3_cands: List[str] = []
                if probs and probs[0].get("top_logprobs"):
                    for tp in probs[0]["top_logprobs"][:3]:
                        tstr = tp.get("token", "").rstrip(" ")
                        c_t = extract_first_word_from_unconstrained(tstr, completing=completing)
                        if c_t:
                            top3_cands.append(c_t.lower())

                if cand is not None:
                    shown += 1
                    is_hit = cand.lower() in alts
                    if is_hit:
                        hit1 += 1
                        saved_chars += len(cand)
                        if len(samples_hit) < 5:
                            samples_hit.append({"left": left[-40:], "exp": expected, "got": cand})
                    else:
                        wasted_chars += 1
                        if len(samples_miss) < 5:
                            samples_miss.append({"left": left[-40:], "exp": expected, "got": cand, "raw": content[:30]})
                    if is_hit or any(c in alts for c in top3_cands):
                        hit3 += 1
                else:
                    if any(c in alts for c in top3_cands):
                        hit3 += 1

            srv._rss_mib()
            return {
                "n": n,
                "shown": shown,
                "show_rate_pct": round(100.0 * shown / n, 2) if n else 0.0,
                "hit1": hit1,
                "hit1_pct": round(100.0 * hit1 / n, 2) if n else 0.0,
                "hit3_step0": hit3,
                "hit3_step0_pct": round(100.0 * hit3 / n, 2) if n else 0.0,
                "precision_shown_pct": round(100.0 * hit1 / shown, 2) if shown else 0.0,
                "xec_step0_count": xec_step0,
                "xec_step0_pct": round(100.0 * xec_step0 / n, 2) if n else 0.0,
                "special_token_emitted_count": special_leaks,
                "http_errors": http_errors,
                "p50_ms": percentile(latencies, 50),
                "p95_ms": percentile(latencies, 95),
                "samples_hit": samples_hit,
                "samples_miss": samples_miss,
            }

        eval_results: Dict[str, Any] = {}
        modes_to_eval = [
            "exact_bos_unconstrained",
            "exact_nobos_unconstrained",
            "exact_bos_gbnf",
            "exact_nobos_gbnf",
        ]
        for mode in modes_to_eval:
            eval_results[mode] = {
                "dev_ru_next_word": eval_slice(dev_ru_next, False, mode),
                "dev_ru_completion": eval_slice(dev_ru_comp, True, mode),
                "cal_ru_next_word": eval_slice(cal_ru_next, False, mode),
                "cal_ru_completion": eval_slice(cal_ru_comp, True, mode),
            }
        report["battery_d_eval"] = eval_results
        report["peak_rss_mib"] = srv.peak_rss_mib

    return report


# ---------------------------------------------------------------------------
# Offline self-test (sandbox-safe)
# ---------------------------------------------------------------------------

def run_self_test() -> int:
    tokens = ["<unk>", "<s>", "</s>", "<pad>", "<0xD0>", "<0x99>", "п", "р", "и", "в", "е", "т", "\u2581", "пр", "ет", "при", "прив", "привет", "привет\u2581"]
    scores = [0.0, 0.0, 0.0, 0.0, 0.0, 0.0, -100.0, -101.0, -102.0, -103.0, -104.0, -105.0, -106.0, -6.0, -5.0, -4.0, -3.0, -2.0, -1.0]
    ttypes = [3, 3, 3, 3, 4, 4] + [1] * 13
    tok = ExactSpBpeTokenizer(tokens, scores, ttypes)
    ids = tok.encode("привет ")
    assert ids == [tokens.index("привет\u2581")], ids
    assert tok.decode_ids(ids) == "привет "
    assert tok.decode_ids([4, 5]) == "Й"
    assert extract_first_word_from_unconstrained("дела сегодня", False) == "дела"
    assert extract_first_word_from_unconstrained("<XEC>дела", False) is None
    assert extract_first_word_from_unconstrained("ния <XEC>", True) == "ния"
    assert extract_first_word_from_unconstrained(" дела", False) is None
    print("ruto_deep_audit --self-test: PASSED")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="RUTO 65M deep root-cause audit")
    ap.add_argument("--self-test", action="store_true", help="Run offline unit checks")
    ap.add_argument("--audit", action="store_true", help="Run live audit on Q8_0 and F16")
    ap.add_argument("--q8", default=DEFAULT_Q8_PATH)
    ap.add_argument("--f16", default=DEFAULT_F16_PATH)
    ap.add_argument("--server", default=DEFAULT_SERVER)
    ap.add_argument("--port", type=int, default=18192)
    ap.add_argument("--json-out", default="/tmp/keyboop-eval-models/ruto-deep-audit-report.json")
    args = ap.parse_args()

    if args.self_test:
        return run_self_test()

    if not args.audit:
        ap.print_help()
        return 1

    dev_next, dev_comp = load_v2_ru_positions(REPO_ROOT / "Tests/PredictionEval/datasets/v2/dev.json")
    cal_next, cal_comp = load_v2_ru_positions(REPO_ROOT / "Tests/PredictionEval/datasets/v2/calibration.json")

    full_report: Dict[str, Any] = {
        "dataset_counts": {
            "dev_ru_next_word": len(dev_next),
            "dev_ru_completion": len(dev_comp),
            "cal_ru_next_word": len(cal_next),
            "cal_ru_completion": len(cal_comp),
        },
        "models": {},
    }

    for label, path, sha in [
        ("ruto_q8_0", args.q8, EXPECTED_Q8_SHA256),
        ("ruto_f16", args.f16, EXPECTED_F16_SHA256),
    ]:
        print(f"=== Auditing {label} ({path}) ===", flush=True)
        res = run_single_model_audit(
            label, path, sha, args.server, args.port, dev_next, dev_comp, cal_next, cal_comp
        )
        full_report["models"][label] = res
        print(f"  startup={res['startup_ms']}ms rss_load={res['rss_after_load_mib']}MiB peak_rss={res['peak_rss_mib']}MiB")
        for mode, slices in res["battery_d_eval"].items():
            dn = slices["dev_ru_next_word"]
            dc = slices["dev_ru_completion"]
            cn = slices["cal_ru_next_word"]
            cc = slices["cal_ru_completion"]
            print(
                f"  [{mode:26s}] "
                f"dev_next: H1={dn['hit1_pct']:5.2f}% H3={dn['hit3_step0_pct']:5.2f}% P={dn['precision_shown_pct']:5.2f}% XEC={dn['xec_step0_pct']:5.1f}% p95={dn['p95_ms']:5.1f}ms | "
                f"dev_comp: H1={dc['hit1_pct']:5.2f}% H3={dc['hit3_step0_pct']:5.2f}% P={dc['precision_shown_pct']:5.2f}% XEC={dc['xec_step0_pct']:5.1f}% p95={dc['p95_ms']:5.1f}ms | "
                f"cal_next: H1={cn['hit1_pct']:5.2f}% | cal_comp: H1={cc['hit1_pct']:5.2f}%"
            )

    out_path = Path(args.json_out)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text(json.dumps(full_report, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"Saved full JSON report to {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
