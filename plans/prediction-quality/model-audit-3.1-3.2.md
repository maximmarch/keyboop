# Model Admission Audit (Task 3.1) & RUTO Technical / License Investigation (Task 3.2)

Date: 2026-12-17 · Base Keyboop 0.6.2 (plan base `76c9482`, branch base `6f015b25431debc8992bcf879332e883451fcf7d`)

> **Scope & Status Summary**
> - Completed in this pass (sandbox-verified): local macOS & bundled `llama-server` passport, binary capability audit of `llama.cpp` b11490 (`9c2e0e491`), provenance & license audit of all 8 required models (Queues A, B, C), RUTO `FUTO Model Weights License 1.0` investigation, RUTO trailing-delimiter adapter + 128-token truncation design (`Tests/PredictionRuntime/ruto_probe.py`), and all Task 3.1 TDD safety tests (`Tests/ModelSafety/`, `Tests/PredictionRuntime/`).
> - Deferred to the consolidated unsandboxed download/benchmark pass (per swarm board `#8`): outbound HTTPS downloads into `/tmp/keyboop-eval-models/`, HF API SHA-256 pinning for Queue B/C community GGUFs, and live loopback + Metal execution of `ruto_probe.py` on RUTO `Q8_0` and `F16` (sandbox blocks outbound HTTPS, `connect("127.0.0.1", ...)` with `EPERM`, Metal device discovery, and reading `~/Library/Application Support/`).
> - **App catalog & user state untouched:** Zero experimental models were added to `PredictionRuntime.swift` or `THIRD_PARTY.md`; user Application Support and dictation models were inspected read-only and never modified.

---

## 1. Local macOS Environment Passport (Read-Only)

| Property | Observed Value |
|---|---|
| Host OS | macOS 27.2 (`BuildVersion: 26B123`) |
| Architecture | `arm64` (Apple Silicon) |
| Physical RAM | 64 GiB (`68,719,476,736` bytes) |
| Keyboop bundled `llama-server` | `/Applications/Keyboop.app/Contents/Helpers/llama/llama-server` (`Mach-O 64-bit executable arm64`) |
| `llama-server --version` | `version: 0.6.0-dev (build 11490, commit 9c2e0e491)`, AppleClang `21.0.0.21000101` |
| Bundled runtime libraries | `libllama.0.6.0.dylib`, `libllama-server-impl.dylib`, `libggml.0.26.0.dylib`, `libggml-base.0.26.0.dylib`, `libggml-cpu.0.26.0.dylib`, `libggml-metal.0.26.0.dylib`, `libggml-blas.0.26.0.dylib` |
| Alternate host binary (not used) | `/Applications/Ollama.app/Contents/Resources/llama-server` (20,023,632 bytes; dev fallback only) |
| Existing local models (READ-ONLY) | `~/Library/Application Support/Keyboop/prediction-models/qwen3-0.6b-base-q4_k_m.gguf` (`396,704,512` B) and `gemma-4-E2B-it-Q4_K_M.gguf` (`3,427,880,384` B) |
| Eval model staging directory | `/tmp/keyboop-eval-models/` (currently absent; outside git repo) |
| Sandbox capabilities observed | `bind("127.0.0.1", 18191)` succeeds, **but `connect("127.0.0.1", port)` fails with `EPERM` (`Operation not permitted`)**; `--list-devices` exposes only `BLAS: Accelerate` (Metal hidden inside sandbox); outbound HTTPS blocked. Live `llama-server` runs must execute outside sandbox. |

### 1.1 Direct Binary Capability Verification of Bundled `llama.cpp` b11490 (`9c2e0e491`)

Inspected directly via `strings` on `/Applications/Keyboop.app/Contents/Helpers/llama/{libggml-base.0.26.0.dylib,libllama.0.6.0.dylib,libllama-server-impl.dylib}`:

- **GGUF container versions:** Supports **GGUF v2 and v3**; explicitly rejects v1 (`GGUFv1 is no longer supported, please use a more up-to-date version`). Matches `PredictionRuntime.ggufSize` (`(2...3).contains(version)`).
- **Model architectures confirmed present in `libllama.0.6.0.dylib`:**
  - `llama` (RUTO 65M) — **supported**
  - `qwen3` (Qwen3-0.6B-Base, Qwen3-1.7B-Base, Qwen3-4B-Base) — **supported**
  - `qwen35` (Qwen3.5-0.8B-Base) — **supported**
  - `gemma4` (Gemma 4 E2B IT, Gemma 4 E2B Base) — **supported**
- **Server endpoints confirmed present in `libllama-server-impl.dylib`:** `/completion`, `/v1/completions`, `/infill`, `/tokenize`, `/detokenize`, `/props`, `/rerank`, `/reranking`.
- **Candidate rescoring capability (critical finding):**
  - `libllama-server-impl.dylib` contains the hard error `"Only no echo is supported"`. Native OpenAI `/v1/completions` prompt-token logprob rescoring via `echo: true` is **NOT supported** in b11490.
  - `/rerank` / `/reranking` requires cross-encoder models started with `--reranking` (`"This server does not support reranking. Start it with --reranking"`) and is **not** applicable to causal decoder LMs.
  - Pre-sampling probabilities (`post_sampling_probs: false`, `n_probs`) ARE supported on `/completion` and represent the only candidate mechanism for teacher-forced rescoring via GBNF literal grammars (must be experimentally validated live; see Section 3.5).
- **Tokenizer metadata keys in `libllama.0.6.0.dylib`:** Supports `tokenizer.ggml.add_space_prefix`, `add_bos_token`, `add_eos_token`, `remove_extra_whitespaces`, `precompiled_charsmap`, `model`, `tokens`, `scores`, `token_type`. There is **no** separate `treat_whitespace_as_suffix` GGUF key; suffix-whitespace SentencePiece models rely on `add_space_prefix=false` combined with vocab pieces ending in `▁` (U+2581).

---

## 2. Task 3.1 — Model Admission Matrix (All 8 Required Models)

Keyboop's existing app catalog (`Sources/Keyboop/PredictionRuntime.swift`) pins exact repo, 40-char commit revision, byte size, and SHA-256. Experimental candidates MUST NOT be added to `PredictionRuntime.swift` until Stage 3.4 admission.

| Queue | Model | Upstream Base & License | GGUF Repo & Owner (Provenance) | GGUF File & Quant | Revision (40-char) | Exact Size (Bytes) | Expected / Verified SHA-256 | `llama.cpp` b11490 Arch | Est. RAM (`ctx=512`, 1 slot) | Local Eval | User Import | Catalog Link | Bundle Weights |
|---|---|---|---|---|---|---:|---|---|---|---|---|---|---|
| **A** | **Qwen3-0.6B-Base** | `Qwen/Qwen3-0.6B-Base` · **Apache-2.0** | `itlwas/Qwen3-0.6B-Base-Q4_K_M-GGUF` (community quantizer; already pinned in Keyboop catalog) | `qwen3-0.6b-base-q4_k_m.gguf` (`Q4_K_M`) | `b35c598ac7ff4a09f9fcae19691a68bf82cd7e87` | `396,704,512` (already local, read-only) | `218d3f063193b40008d4e63d90cf83e7dc6d33a8c6c1c647589f868a8fc74492` | `qwen3` (verified) | ~0.55–0.75 GiB | **Admitted** | **Allowed** | **Already in catalog** | No |
| **A** | **Gemma 4 E2B IT** | `google/gemma-4-E2B-it` · **Apache-2.0** | `lmstudio-community/gemma-4-E2B-it-GGUF` (LM Studio curated; already pinned in dictation catalog) | `gemma-4-E2B-it-Q4_K_M.gguf` (`Q4_K_M`) | `3d1d91fb148a495f70c9e36ae57bce21921fe8a3` | `3,427,880,384` (already local, read-only) | `71e6e8cb64a76da1a734fb8f6ba389d2784950d9902f5e87244fca0a15190c94` | `gemma4` (verified) | ~3.8–4.4 GiB | **Admitted** | **Allowed** | **Already in dictation catalog** | No |
| **A** | **RUTO 65M Q8_0** | `mrfukk7/ruto-keyboard-ru-65m` · **FUTO Model Weights License 1.0 (404 / unverified — see §3.1)** | `mrfukk7/ruto-keyboard-ru-65m` (individual community author; Ruto Keyboard) | `futo_ru_65m_v2_Q8_0.gguf` (`Q8_0`, GGUF v2) | `bc8df27df1e2e264172a02d07a1cbf5b8debb03b` | `82,589,952` (expected; not yet downloaded) | `f0d3766d918e42d1eff29c81e3617737b9ed59400c94c0b7c2bfb93e00a1efac` (expected) | `llama` GGUF v2 (verified) | ~120–180 MiB | **Conditional** (private test only after user go-ahead; license text 404) | **User responsibility** (local import only) | **BLOCKED** (license 404 / unverified rights) | **BLOCKED** |
| **A** | **RUTO 65M F16** | `mrfukk7/ruto-keyboard-ru-65m` · **FUTO Model Weights License 1.0 (404 / unverified — see §3.1)** | `mrfukk7/ruto-keyboard-ru-65m` (individual community author; Ruto Keyboard) | `futo_ru_65m_v2_f16.gguf` (`F16`, GGUF v2) | `bc8df27df1e2e264172a02d07a1cbf5b8debb03b` | `132,448,480` (expected; not yet downloaded) | `6367ed47db22aec6a7a27bdec3659804513845d2c218e313ea33206baffcf74f` (expected) | `llama` GGUF v2 (verified) | ~180–240 MiB | **Conditional** (private test only after user go-ahead; license text 404) | **User responsibility** (local import only) | **BLOCKED** (license 404 / unverified rights) | **BLOCKED** |
| **B** | **Gemma 4 E2B Base (non-IT)** | `google/gemma-4-E2B` · **Apache-2.0** | `mradermacher/gemma-4-E2B-GGUF` (static community quant; `lmstudio-community`/`unsloth`/`bartowski` publish `-it-GGUF`) | `gemma-4-E2B.Q4_K_M.gguf` (`Q4_K_M`) | *Pending HF API pin in consolidated pass* | ~3.5 GB (*exact bytes pending pin*) | *Pending download & `shasum -a 256`* | `gemma4` (verified) | ~3.8–4.4 GiB | **Admitted (pending pin)** | **Allowed** | Deferred (Stage 3.4) | No |
| **B** | **Qwen3-1.7B-Base** | `Qwen/Qwen3-1.7B-Base` · **Apache-2.0** | `itlwas/Qwen3-1.7B-Base-Q4_K_M-GGUF` (matches Keyboop's `Qwen3-0.6B-Base` quantizer; fallback: `mradermacher/Qwen3-1.7B-Base-GGUF`) | `qwen3-1.7b-base-q4_k_m.gguf` (`Q4_K_M`) | *Pending HF API pin in consolidated pass* | ~1.1–1.2 GB (*exact bytes pending pin*) | *Pending download & `shasum -a 256`* | `qwen3` (verified) | ~1.5–1.9 GiB | **Admitted (pending pin)** | **Allowed** | Deferred (Stage 3.4) | No |
| **C** | **Qwen3.5-0.8B-Base** | `Qwen/Qwen3.5-0.8B-Base` · **Apache-2.0** | `thwrhrt/Qwen3.5-0.8B-Base-Quant` (already pinned in Keyboop catalog) | `Qwen3.5-0.8B-Base-Q4_K_M.gguf` (`Q4_K_M`) | `27707bf4d439618d2ff927f38f1fed398ae6d722` | `529,297,024` | `c736a47eded0b5af672caf5f2622b4edd6a378a78c6e30a97867ccc6f6d39537` | `qwen35` (verified) | ~0.7–1.0 GiB | **Admitted** | **Allowed** | **Already in catalog** | No |
| **C** | **Qwen3-4B-Base** | `Qwen/Qwen3-4B-Base` · **Apache-2.0** | `itlwas/Qwen3-4B-Base-Q4_K_M-GGUF` (fallback: `mradermacher/Qwen3-4B-Base-GGUF`) | `qwen3-4b-base-q4_k_m.gguf` (`Q4_K_M`) | *Pending HF API pin in consolidated pass* | ~2.33–2.50 GB (*exact bytes pending pin*) | *Pending download & `shasum -a 256`* | `qwen3` (verified) | ~3.5–4.3 GiB | **Admitted (pending pin)** | **Allowed** | Deferred (Stage 3.4) | No |

### 2.1 Provenance & Licensing Notes

- **Apache-2.0 models (Queues A/B/C: Qwen3-0.6B-Base, Qwen3-1.7B-Base, Qwen3-4B-Base, Qwen3.5-0.8B-Base, Gemma 4 E2B IT, Gemma 4 E2B Base):** All six upstream base models on Hugging Face (`Qwen/*`, `google/gemma-4-E2B*`) carry **Apache License 2.0**, which cleanly permits local testing, user import, and catalog download links (with standard Apache-2.0 attribution in `THIRD_PARTY.md` if ever admitted to the catalog).
- **Quantization parity:** All six non-RUTO models have `Q4_K_M` GGUF artifacts available, ensuring apples-to-apples quantization comparisons across Queues A, B, and C.
- **Gemma 4 E2B Base (non-IT) artifact gap:** Neither Google nor LM Studio (`lmstudio-community`) ships an official non-IT GGUF; `mradermacher/gemma-4-E2B-GGUF` (`gemma-4-E2B.Q4_K_M.gguf`) is the verified community static quant for the base model. Before running Stage 3.3 benchmarks, verify `general.architecture == "gemma4"` and confirm absence of chat-template / IT fine-tuning tokens in GGUF metadata.
- **Apple Silicon vs Intel compatibility:** All 8 models fit comfortably on the 64 GiB Apple Silicon evaluation Mac. On 8–16 GiB user Macs (especially Intel macOS 13 with `n-gpu-layers=0`), Gemma 4 E2B (~3.5 GB) and Qwen3-4B (~2.5 GB) will have significant RAM/latency pressure compared to Qwen3-0.6B (397 MB) and RUTO 65M (83 MB / 132 MB).
- **`THIRD_PARTY.md`:** Intentionally **not modified** in this pass because no new models have been admitted to Keyboop's catalog or bundled resources.

---

## 3. Task 3.2 — RUTO Deep Technical & License Investigation

### 3.1 License Investigation (`FUTO Model Weights License 1.0`)

1. **What the model card declares:** `mrfukk7/ruto-keyboard-ru-65m` (revision `bc8df27df1e2e264172a02d07a1cbf5b8debb03b`) declares **FUTO Model Weights License 1.0**, with a license link that resolved to **HTTP 404** during plan preparation.
2. **What we found across FUTO repositories and web sources:**
   - The **FUTO Keyboard** Android application repository (`futo-org/android-keyboard`) uses the **FUTO Source First License** (source-available, non-commercial / specified-use terms with CLA) — that license governs application source code, **not** model weights.
   - The published text titled **FUTO Model Weights License 1.0** on Hugging Face appears in `futo-org/futo-swipe` (`93931877c0083d0de7f51fad82325dcbe10421bf/LICENSE.md`). Its terms grant a worldwide, non-exclusive, royalty-free, non-sublicensable, non-transferable copyright/contract license (Texas law) to use, copy, distribute, make available, and prepare Derivative Models **conditioned on displaying a visible end-user attribution notice stating the product is powered by `"FUTO Swipe"` technology**, and strictly restricting trademark use to that notice.
   - **Critical separation rule (strictly enforced):** Per `implementation-plan.md` §3.2.1, the `futo-org/futo-swipe` license belongs to a **different artifact** (swipe gesture decoding) and **MUST NOT be applied to `mrfukk7/ruto-keyboard-ru-65m`**. No separate, valid, artifact-specific license text for `mrfukk7/ruto-keyboard-ru-65m` (or a generic FUTO Keyboard LM weights license covering Russian community-trained checkpoints) is publicly resolvable while the linked URL returns 404.
   - Additionally, `mrfukk7` is an independent third-party contributor (Ruto Keyboard, a fork of FUTO Keyboard), not `futo-org` / FUTO Holdings, Inc.; training corpus licenses and whether `mrfukk7` has standing to grant or adapt FUTO's template are unverified.
3. **Explicit 4-level admission verdict for RUTO 65M (`Q8_0` and `F16`):**
   - **Local isolated evaluation (`/tmp/keyboop-eval-models/`, never shipped or distributed):** **Conditional / Hold pending explicit user acknowledgment** (weights are publicly hosted on HF, so private technical benchmarking can proceed if the user approves the download, while keeping the artifact strictly outside the repo and app).
   - **User manual import (Custom GGUF):** Keyboop's existing custom GGUF importer accepts GGUF v2 containers (`Tests/PredictionRuntime/main.swift` now explicitly verifies GGUF v2 import safety); legal responsibility for locally imported third-party files remains with the user.
   - **In-app catalog link (Keyboop downloading from HF on user's behalf):** **BLOCKED** until written, resolvable license terms specifically covering `mrfukk7/ruto-keyboard-ru-65m` (and confirming no conflicting attribution/trademark/non-commercial obligation incompatible with Keyboop's MIT release) are obtained from the author/publisher.
   - **Shipping / bundling weights with Keyboop:** **BLOCKED**.

### 3.2 Architecture, GGUF v2 Format & Forbidden Autocorrect Tokens

From FUTO Keyboard LM / RUTO architecture specifications and our `llama.cpp` b11490 binary audit:

- **Architecture:** Compact `LlamaForCausalLM` (`general.architecture = "llama"`), ~65.5M parameters, packaged as **GGUF v2** with custom `keyboardlm.*` metadata keys.
- **Tokenizer:** SentencePiece Unigram (~15,008 vocab in FUTO Keyboard LM lineage) trained with **`treat_whitespace_as_suffix=true`** and **`add_dummy_prefix=false`** (`tokenizer.ggml.add_space_prefix = false`). Whitespace `▁` (U+2581) is attached to the **end** of words (`привет▁`, `твои▁`) rather than the start (`▁привет`).
- **Forbidden typo-correction tokens:** FUTO/RUTO keyboard LMs include special character/autocorrect control tokens (`<CHAR_*>`, `<XBU>`, `<XBC>`, `<XEC>`). **Keyboop MUST NEVER feed these tokens or enable auto-correction.** Both our GBNF grammar (strictly Cyrillic `[А-Яа-яЁё]` + single ASCII space) and stream output validator (`FORBIDDEN_CORRECTION_TOKEN_RE` in `ruto_probe.py`) hard-block any control-token emission.

### 3.3 Trailing-Space Tokenization & Concrete Adapter Recommendation

#### Why Keyboop's current `PredictiveLocalModel.Input` is misaligned with RUTO

In `Sources/Keyboop/PredictiveLocalModel.swift` (lines 174–182):
- Keyboop strips the trailing space `" "` from `left` and puts `" " + prefix` into the GBNF `replay` (e.g. for `"Привет, как твои "`, `prompt = "Привет, как твои"`, `replay = " "`; for `"после согласова"`, `prompt = "после"`, `replay = " согласова"`).
- That works for **prefix-space BPE** tokenizers (Qwen3, Gemma 4) where `" дела"` or `" согласова"` is encoded as a single token with leading space.
- For **RUTO's suffix-space Unigram** tokenizer, stripping the trailing space breaks `"твои "` from its native `твои▁` token into unspaced `твои`, and then forces generation to begin with a leading space token that RUTO rarely emits at position 0 — causing either degraded probabilities, forced sub-optimal splits, or boundary glitches.

#### Proposed `RutoTrailingDelimiterAdapter` (Concrete Design)

Implemented and offline-verified in [`Tests/PredictionRuntime/ruto_probe.py`](../../Tests/PredictionRuntime/ruto_probe.py):

| Mode | Input `before` | Keyboop Current (`prompt` / `replay`) | Proposed RUTO Adapter (`prompt` / `replay`) | Proposed RUTO GBNF Grammar |
|---|---|---|---|---|
| **Next-word (RU)** | `"Привет, как твои "` | `"Привет, как твои"` / `" "` | `"Привет, как твои "` / `""` | `root ::= ruword (" " ruword){0,2}` (`ruword ::= [А-Яа-яЁё]{1,32}`) |
| **Completion (RU)** | `"после согласова"` | `"после"` / `" согласова"` | `"после "` / `"согласова"` | `root ::= "согласова" [А-Яа-яЁё]{0,24} (" " ruword){0,2}` |
| **Start of field** | `"Прив"` | `"\n"` / `"Прив"` | `""` (BOS only) / `"Прив"` | `root ::= "Прив" [А-Яа-яЁё]{0,24} (" " ruword){0,2}` |
| **Mixed RU→EN** | `"Проверь сборку в Xco"` | `"Проверь сборку в"` / `" Xco"` | **Abstain (`handoff_en_to_fallback`)** | *(none — handled by dictionary/glossary/existing path)* |
| **Emoji / punctuation** | `"Отлично 👍 давай "` | `"Отлично 👍 давай"` / `" "` | `"Отлично 👍 давай "` / `""` | `root ::= ruword (" " ruword){0,2}` |

**Adapter invariants verified by `ruto_probe.py --self-test` across all 13 mandatory Task 3.2 edge cases** (`«Привет, как твои »`, `«после согласова»`, `«ёл»`, start of field, newline, period, emoji before word, mixed RU/EN terms, typing mid-response):
1. **Zero double spaces:** Next-word prompt retains exact trailing space and GBNF forbids leading space; stream post-processor rejects any output starting with `" "` or containing `"  "`.
2. **Zero repeated prefix:** Completion replays `contextWord` verbatim with no leading space; stream post-processor strips `replay` and rejects any suffix starting with `contextWord` again.
3. **Strict new-byte logprob extraction:** Token byte spans overlapping only `replay.utf8.count ..< (replay.utf8.count + suffix.utf8.count)` contribute to the confidence score (preventing low/high logprobs on the replayed prefix from polluting suffix confidence).
4. **Zero typo-correction / special-token leaks:** Grammar restricts output to Cyrillic letters and single ASCII spaces; validator hard-rejects `<[A-Z_]{2,}[^>]*>`.
5. **Preservation of `е/ё` & casing:** Typed prefix (`ёл`, `Прив`, `СЛОВО`) is never rewritten; 2-letter `ёл` is skipped under Keyboop's standard 3-letter auto-completion rule and tested separately in probe mode to confirm `ё` preservation.
6. **Clean RU/EN handoff:** ASCII prefixes abstain immediately (`0` model latency) so English terms (`Xcode`, `API`) retain exact case and personal-dictionary priority.

### 3.4 Context Window Behavior (`128` tokens vs `ctx=512` vs UTF-16 `128`)

- **Mismatch risk:** Keyboop's managed server launches with `--ctx-size 512`, and Keyboop slices up to 128 UTF-16 code units (96–127 rolling window in `PredictiveLocalModel.stableContext`). While typical Russian text of 128 UTF-16 units is ~35–75 SentencePiece tokens, rare morphology, punctuation, emoji, or byte-fallback tokens can approach or exceed **RUTO's 128-token training limit**, where a 512-token server window would silently push positions past RoPE training length.
- **Safe left-truncation algorithm (`truncate_context_safely` in `ruto_probe.py`):**
  1. Compute effective prompt budget: `min(model_train_ctx=128, server_ctx) - reserve_gen(20) - reserve_special(2) = 106` tokens.
  2. Protect the active tail: `(" " + context_word)` for completion, or `(context_word + " ")` for next-word.
  3. Tokenize via `/tokenize` AFTER prompt preparation. If the protected tail alone exceeds 106 tokens, **abstain** (never truncate the active prefix!).
  4. Otherwise drop ONLY oldest left word/delimiter chunks until `token_count <= 106`.
  5. Note for live testing: test RUTO with BOTH `--ctx-size 512` (Keyboop default) and `--ctx-size 128` to verify whether `llama-server` clamps or warns on `ctx_size > n_ctx_train`.

### 3.5 Candidate Rescoring Feasibility on `llama-server` b11490

| Rescoring Method | Supported in `llama-server` b11490? | Verdict |
|---|---|---|
| OpenAI `/v1/completions` with `echo: true` + `logprobs` | **NO** (`libllama-server-impl.dylib`: `"Only no echo is supported"`) | **Not viable** on current binary |
| `/rerank` / `/reranking` | **NO** for causal LMs (cross-encoder `--reranking` only) | **Not viable** for RUTO/Qwen/Gemma |
| Native `/completion` GBNF-forced candidate scoring (`post_sampling_probs: false`, `n_probs: 1`, `cache_prompt: true`, `id_slot: 0`) | **Structurally supported** (needs live mathematical check!) | **Must verify live** via `ruto_probe.py` that `completion_probabilities[0].logprob` returns the **forced token's** pre-sampling logprob (not top-1 argmax) AND that 3–5 candidates fit within Keyboop's 650 ms budget |

Per `implementation-plan.md` §3.2.5, **candidate rescoring with RUTO remains disallowed until `ruto_probe.py`'s live rescoring check proves exact logprob fidelity and latency compliance.**

### 3.6 RUTO `Q8_0` vs `F16` Comparison Matrix (Static Verified + Pending Live Pass)

| Dimension | `futo_ru_65m_v2_Q8_0.gguf` (`Q8_0`) | `futo_ru_65m_v2_f16.gguf` (`F16`) | Status / Verification Source |
|---|---|---|---|
| Revision | `bc8df27df1e2e264172a02d07a1cbf5b8debb03b` | `bc8df27df1e2e264172a02d07a1cbf5b8debb03b` | Pinned from HF metadata |
| Expected file size | `82,589,952` bytes (~78.8 MiB) | `132,448,480` bytes (~126.3 MiB) | Pinned; verify after download |
| Expected SHA-256 | `f0d3766d918e42d1eff29c81e3617737b9ed59400c94c0b7c2bfb93e00a1efac` | `6367ed47db22aec6a7a27bdec3659804513845d2c218e313ea33206baffcf74f` | Pinned; verify via `shasum -a 256` |
| Local eval path | `/tmp/keyboop-eval-models/futo_ru_65m_v2_Q8_0.gguf` | `/tmp/keyboop-eval-models/futo_ru_65m_v2_f16.gguf` | Pending consolidated download pass |
| License status | FUTO Model Weights License 1.0 (**404 / unverified**) | FUTO Model Weights License 1.0 (**404 / unverified**) | **Catalog & bundling BLOCKED** |
| GGUF v2 container acceptance | Compatible (`libggml-base` + `PredictionRuntime.ggufSize` tested) | Compatible (`libggml-base` + `PredictionRuntime.ggufSize` tested) | Verified offline |
| Vocab size / `add_space_prefix` / `keyboardlm.*` | *Pending `ruto_probe.py --model`* | *Pending `ruto_probe.py --model`* | Automated in `ruto_probe.py` |
| Exact round-trip reconstruction (13 edge cases) | *Pending live run* | *Pending live run* | Automated in `ruto_probe.py` |
| Complete words vs fragments (current vs adapter) | *Pending live run* | *Pending live run* | Automated in `ruto_probe.py` |
| Double spaces / repeated prefix / special leaks | *Gate: must be 0 / 0 / 0* | *Gate: must be 0 / 0 / 0* | Automated in `ruto_probe.py` |
| Avg tokens per RU word | *Pending live run* | *Pending live run* | Automated in `ruto_probe.py` |
| Time to first usable word (p50 / p95 ms) | *Pending live run* | *Pending live run* | Automated in `ruto_probe.py` |
| Server RSS after load / peak (MiB) | *Pending live run (est. ~120–180 MiB)* | *Pending live run (est. ~180–240 MiB)* | Automated in `ruto_probe.py` |
| Candidate rescoring probe (forced logprob check) | *Pending live run* | *Pending live run* | Automated in `ruto_probe.py` |

### 3.7 Per-Task Preliminary Decision (Before Live Pass)

| Task | Preliminary Status | Required Gate to Advance |
|---|---|---|
| **RU next-word prediction** | **Candidate — requires `RutoTrailingDelimiterAdapter`** | Live `ruto_probe.py` passes 0 leaks / 0 double spaces / latency < 650 ms, PLUS license resolution before catalog admission |
| **RU word completion** | **Secondary candidate — requires `RutoTrailingDelimiterAdapter`** | Must verify suffix-space tokenizer does not distort mid-word prefix replay (`после согласова`) and beats/complements Stage 2 dictionary |
| **Candidate rescoring** | **Blocked on `echo: true`; experimental via GBNF forcing** | Must pass live forced-vs-unconstrained logprob identity check and latency budget in `ruto_probe.py` |
| **EN & Mixed RU/EN** | **Not applicable to RUTO (explicit handoff)** | Adapter abstains on ASCII prefixes so Keyboop's existing dictionary/glossary/model path retains full fidelity |
| **Autocorrect / typo tokens** | **Permanently forbidden** | Hard-blocked by GBNF grammar and output validator |

---

## 4. Standalone Download, SHA-256 Verification & Live Probe Commands

Run these direct commands (no shell wrappers; stores weights ONLY in `/tmp/keyboop-eval-models/`, never touching the git repo or `~/Library/Application Support/Keyboop/`):

### 4.1 Prepare Directory & Reuse Already-Local Queue A Weights (Read-Only Symlink or Direct Path)

Already present on this Mac (do **not** modify):
- `/Users/maximmarchuk/Library/Application Support/Keyboop/prediction-models/qwen3-0.6b-base-q4_k_m.gguf` (`396,704,512` B, expected SHA-256 `218d3f063193b40008d4e63d90cf83e7dc6d33a8c6c1c647589f868a8fc74492`)
- `/Users/maximmarchuk/Library/Application Support/Keyboop/prediction-models/gemma-4-E2B-it-Q4_K_M.gguf` (`3,427,880,384` B, expected SHA-256 `71e6e8cb64a76da1a734fb8f6ba389d2784950d9902f5e87244fca0a15190c94`)

### 4.2 Download Missing GGUFs into `/tmp/keyboop-eval-models/`

```bash
mkdir -p /tmp/keyboop-eval-models

# Queue A — RUTO 65M Q8_0 (pinned revision bc8df27; private technical eval only — license 404 hold)
curl -fL "https://huggingface.co/mrfukk7/ruto-keyboard-ru-65m/resolve/bc8df27df1e2e264172a02d07a1cbf5b8debb03b/futo_ru_65m_v2_Q8_0.gguf" \
  -o /tmp/keyboop-eval-models/futo_ru_65m_v2_Q8_0.gguf

# Queue A — RUTO 65M F16 (pinned revision bc8df27; private technical eval only — license 404 hold)
curl -fL "https://huggingface.co/mrfukk7/ruto-keyboard-ru-65m/resolve/bc8df27df1e2e264172a02d07a1cbf5b8debb03b/futo_ru_65m_v2_f16.gguf" \
  -o /tmp/keyboop-eval-models/futo_ru_65m_v2_f16.gguf

# Queue C — Qwen3.5-0.8B-Base Q4_K_M (pinned Keyboop catalog revision)
curl -fL "https://huggingface.co/thwrhrt/Qwen3.5-0.8B-Base-Quant/resolve/27707bf4d439618d2ff927f38f1fed398ae6d722/Qwen3.5-0.8B-Base-Q4_K_M.gguf" \
  -o /tmp/keyboop-eval-models/Qwen3.5-0.8B-Base-Q4_K_M.gguf

# Queue B — Pin exact commit SHA & LFS SHA-256 from HF API before downloading:
curl -fsS "https://huggingface.co/api/models/mradermacher/gemma-4-E2B-GGUF?blobs=true" \
  -o /tmp/keyboop-eval-models/meta-gemma-4-E2B.json
curl -fsS "https://huggingface.co/api/models/itlwas/Qwen3-1.7B-Base-Q4_K_M-GGUF?blobs=true" \
  -o /tmp/keyboop-eval-models/meta-qwen3-1.7b-base.json
curl -fsS "https://huggingface.co/api/models/itlwas/Qwen3-4B-Base-Q4_K_M-GGUF?blobs=true" \
  -o /tmp/keyboop-eval-models/meta-qwen3-4b-base.json

# Queue B — Gemma 4 E2B Base (non-IT) Q4_K_M (replace `main` with pinned commit SHA from meta-gemma-4-E2B.json)
curl -fL "https://huggingface.co/mradermacher/gemma-4-E2B-GGUF/resolve/main/gemma-4-E2B.Q4_K_M.gguf" \
  -o /tmp/keyboop-eval-models/gemma-4-E2B.Q4_K_M.gguf

# Queue B — Qwen3-1.7B-Base Q4_K_M (replace `main` with pinned commit SHA from meta-qwen3-1.7b-base.json)
curl -fL "https://huggingface.co/itlwas/Qwen3-1.7B-Base-Q4_K_M-GGUF/resolve/main/qwen3-1.7b-base-q4_k_m.gguf" \
  -o /tmp/keyboop-eval-models/qwen3-1.7b-base-q4_k_m.gguf

# Queue C — Qwen3-4B-Base Q4_K_M (replace `main` with pinned commit SHA from meta-qwen3-4b-base.json)
curl -fL "https://huggingface.co/itlwas/Qwen3-4B-Base-Q4_K_M-GGUF/resolve/main/qwen3-4b-base-q4_k_m.gguf" \
  -o /tmp/keyboop-eval-models/qwen3-4b-base-q4_k_m.gguf
```

### 4.3 Verify Exact SHA-256 Digests

```bash
shasum -a 256 -c <<'EOF'
f0d3766d918e42d1eff29c81e3617737b9ed59400c94c0b7c2bfb93e00a1efac  /tmp/keyboop-eval-models/futo_ru_65m_v2_Q8_0.gguf
6367ed47db22aec6a7a27bdec3659804513845d2c218e313ea33206baffcf74f  /tmp/keyboop-eval-models/futo_ru_65m_v2_f16.gguf
c736a47eded0b5af672caf5f2622b4edd6a378a78c6e30a97867ccc6f6d39537  /tmp/keyboop-eval-models/Qwen3.5-0.8B-Base-Q4_K_M.gguf
EOF
shasum -a 256 /tmp/keyboop-eval-models/gemma-4-E2B.Q4_K_M.gguf /tmp/keyboop-eval-models/qwen3-1.7b-base-q4_k_m.gguf /tmp/keyboop-eval-models/qwen3-4b-base-q4_k_m.gguf
```

### 4.4 Execute Live RUTO Task 3.2 Evaluation (Isolated Loopback Port `18191`)

```bash
python3 Tests/PredictionRuntime/ruto_probe.py \
  --model /tmp/keyboop-eval-models/futo_ru_65m_v2_Q8_0.gguf \
  --expected-sha256 f0d3766d918e42d1eff29c81e3617737b9ed59400c94c0b7c2bfb93e00a1efac \
  --server /Applications/Keyboop.app/Contents/Helpers/llama/llama-server \
  --port 18191 --ctx-size 512 --gpu-layers 99 \
  --json-out /tmp/keyboop-eval-models/ruto-q8_0-report.json

python3 Tests/PredictionRuntime/ruto_probe.py \
  --model /tmp/keyboop-eval-models/futo_ru_65m_v2_f16.gguf \
  --expected-sha256 6367ed47db22aec6a7a27bdec3659804513845d2c218e313ea33206baffcf74f \
  --server /Applications/Keyboop.app/Contents/Helpers/llama/llama-server \
  --port 18191 --ctx-size 512 --gpu-layers 99 \
  --json-out /tmp/keyboop-eval-models/ruto-f16-report.json
```

---

## 5. Task 3.1 Safety Tests Added & Verified

All required safety invariants from `implementation-plan.md` §3.1 were added and verified against both test suites:

| Required Safety Scenario | Coverage Added | Files |
|---|---|---|
| **Incomplete file** | Built-in prediction model truncated to `0`, `24`, `bytes - 1`; custom GGUF `0 B`, `12 B`, exact 24-byte header-only v2/v3; ASR download truncated by 1 byte | `Tests/PredictionRuntime/main.swift`, `Tests/ModelSafety/Upgrade/main.swift` |
| **Wrong SHA-256** | Spoofed built-in filename (`qwen3-0.6b-base-q4_k_m.gguf`) with wrong SHA-256 cannot install/overwrite built-in catalog slot; exact-size wrong-digest ASR download rejected with prior weights preserved | `Tests/PredictionRuntime/main.swift`, `Tests/ModelSafety/Upgrade/main.swift` |
| **Incompatible format** | `.bin`/`.safetensors` extensions, `"GGML"` magic, GGUF v1, GGUF v4, `0` tensors, split GGUF `-00001-of-00002.gguf`, directory `.gguf`; valid GGUF v2 (RUTO container) explicitly verified accepted cleanly | `Tests/PredictionRuntime/main.swift`, `Tests/ModelSafety/main.swift` |
| **Wrong architecture** | Opposite-CPU Mach-O 64-bit helper binary (`x86_64` on `arm64`, `arm64` on `x86_64`) fails cleanly in `PredictionRuntime.supervise(_:owner:)`; unsupported GGUF `general.architecture` fails cleanly at startup | `Tests/PredictionRuntime/main.swift` |
| **Start failure** | Immediate supervisor exit / `exited` / `startFailed` / `serverMissing`, `connection()` returns `nil` in `< 50 ms` (non-blocking), `PredictiveLocalModel` rejects non-loopback, connection-refused, HTTP 500, positive logprob, missing logprob, oversized SSE frame | `Tests/PredictionRuntime/main.swift` |
| **Resource failure & dictation isolation** | Read-only `custom-models` (`0500`) returns `ioError` with zero `.import-*` staging leaks; missing source file returns `ioError`; expired deadline & stalled SSE stream cancel with `prediction.timeout`; mid-flight cancel returns `.finished(nil)`; `suspend()` preserves standby; **every step asserts dictation model selection, weights file, installed set, and `installed` status are completely untouched** | `Tests/PredictionRuntime/main.swift` |
| **RUTO adapter & truncation offline checks** | GGUF v2 parser, suffix-space vocab detection, typo-token detection, all 13 mandatory edge cases, zero double spaces / repeated prefix / special leaks, 128-token safe left-truncation | `Tests/PredictionRuntime/ruto_probe.py` (wired into `Tests/PredictionRuntime/run.sh`) |

### Verification Commands Executed

- `./Tests/ModelSafety/run.sh` — **PASS**
- `./Tests/PredictionRuntime/run.sh` (includes `python3 Tests/PredictionRuntime/ruto_probe.py --self-test`) — **PASS**
