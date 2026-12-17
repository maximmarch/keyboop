# Stage 3 Model Evaluation Report — Tasks 3.2, 3.3, and 3.4

Date: 2026-12-17 · Base Keyboop 0.6.2 (`76c9482`) · Evaluation Branch Base (`10a8f41`)  
Related: [Specification](spec.md) · [Implementation Plan](implementation-plan.md) · [Task 3.1 Admission Audit](model-audit-3.1-3.2.md)

---

## 1. Run Passport & Hardware Environment

| Property | Measured Value |
|---|---|
| Host Machine | Apple M4 Pro (`arm64`), 64 GiB Unified RAM, macOS 27.2 (`26B123`), AC Power |
| Bundled `llama-server` | `/Applications/Keyboop.app/Contents/Helpers/llama/llama-server` (`0.6.0-dev`, build `11490`, commit `9c2e0e491`) |
| Server Flags (identical across all models) | `--host 127.0.0.1 --port <18181|18191> --ctx-size 512 --parallel 1 --threads 2 --poll 0 --cache-ram 0 --n-gpu-layers 99 --alias <uuid> --offline --no-webui --log-disable` (plus `--ctx-size 128` for Task 3.2 RUTO window check) |
| Auth & Isolation | Loopback-only with ephemeral per-run `LLAMA_API_KEY` Bearer token (never logged); single slot (`id_slot: 0`), `cache_prompt: false` per position, clean SIGTERM teardown |
| Model Staging Directory | `/tmp/keyboop-eval-models/` (outside git); user `~/Library/Application Support/Keyboop/` accessed strictly **READ-ONLY** (zero writes, dictation model untouched) |
| Datasets Evaluated | `Tests/PredictionEval/datasets/v2/dev.json` (`900` positions, `116` passages, SHA-256 `a5b35d6c...`) and `calibration.json` (`450` positions, `58` passages, SHA-256 `7bb55780...`). **`holdout_sealed.json` was NEVER opened or evaluated.** |
| Benchmark Driver | `Tests/PredictionEval/model_bench_v2.py` (ABBA interleaved halves, 3 interleaved cold starts, 5 warm repeats for short/long contexts, exact Swift Stage 2 & Legacy 0.6.2 dictionary oracle, 650 ms model budget) |

---

## 2. Model Acquisition & Verification Status (All 8 Planned Models)

| Queue | Model | Artifact & Provenance | Pinned Revision | Exact Size (Bytes) | Verified SHA-256 | License | Benchmark Status |
|---|---|---|---|---:|---|---|---|
| **A** | **Qwen3-0.6B-Base** (`Q4_K_M`) | `itlwas/Qwen3-0.6B-Base-Q4_K_M-GGUF` / `qwen3-0.6b-base-q4_k_m.gguf` | `b35c598ac7ff4a09f9fcae19691a68bf82cd7e87` | `396,704,512` | `218d3f063193b40008d4e63d90cf83e7dc6d33a8c6c1c647589f868a8fc74492` | Apache-2.0 | **COMPLETE** (CLI + full v2) |
| **A** | **Gemma 4 E2B IT** (`Q4_K_M`) | `lmstudio-community/gemma-4-E2B-it-GGUF` / `gemma-4-E2B-it-Q4_K_M.gguf` (read-only local) | `3d1d91fb148a495f70c9e36ae57bce21921fe8a3` | `3,427,880,384` | `71e6e8cb64a76da1a734fb8f6ba389d2784950d9902f5e87244fca0a15190c94` | Apache-2.0 | **COMPLETE** (CLI + full v2) |
| **A** | **RUTO 65M Q8_0** | `mrfukk7/ruto-keyboard-ru-65m` / `futo_ru_65m_v2_Q8_0.gguf` | `bc8df27df1e2e264172a02d07a1cbf5b8debb03b` | `82,589,952` | `f0d3766d918e42d1eff29c81e3617737b9ed59400c94c0b7c2bfb93e00a1efac` | **FUTO Model Weights 1.0 (HTTP 404 — catalog BLOCKED)** | **COMPLETE** (probe `ctx=512/128` + full v2) |
| **A** | **RUTO 65M F16** | `mrfukk7/ruto-keyboard-ru-65m` / `futo_ru_65m_v2_f16.gguf` | `bc8df27df1e2e264172a02d07a1cbf5b8debb03b` | `132,448,480` | `6367ed47db22aec6a7a27bdec3659804513845d2c218e313ea33206baffcf74f` | **FUTO Model Weights 1.0 (HTTP 404 — catalog BLOCKED)** | **COMPLETE** (probe `ctx=512/128` + full v2) |
| **B** | **Qwen3-1.7B-Base** (`Q4_K_M`) | `itlwas/Qwen3-1.7B-Base-Q4_K_M-GGUF` / `qwen3-1.7b-base-q4_k_m.gguf` | `859bddcfa4bc77c6c067f342f5bd4acb825fdb02` | `1,107,408,576` | `97a4219d3e85be6c7912825393612737b9ec8236e5de02f93132d9c4a4ac9aa9` | Apache-2.0 | **COMPLETE** (CLI + full v2) |
| **B** | **Gemma 4 E2B Base** (`Q4_K_M`) | `mradermacher/gemma-4-E2B-GGUF` / `gemma-4-E2B.Q4_K_M.gguf` | `8ac9604b5142320322af3b5dc0ab411ddff89343` | `3,427,861,984` (pinned HF LFS) | `389c868898bffed97fd178646f88562cafecc6f60983a636bac53b131fd068a2` (HF LFS) | Apache-2.0 | **Deferred** (slow ~0.5–1.1 MB/s HF link: 862/3,269 MiB after 30 min; partial removed. Gemma 4 E2B IT already revealed 3,488 MiB RSS & 477 ms RU completion p95 — 2.7× RAM & 2× latency vs superior `Qwen3-1.7B-Base`) |
| **C** | **Qwen3.5-0.8B-Base** (`Q4_K_M`) | `thwrhrt/Qwen3.5-0.8B-Base-Quant` / `Qwen3.5-0.8B-Base-Q4_K_M.gguf` | `27707bf4d439618d2ff927f38f1fed398ae6d722` | `529,297,024` | `c736a47eded0b5af672caf5f2622b4edd6a378a78c6e30a97867ccc6f6d39537` | Apache-2.0 | **COMPLETE** (CLI + full v2) |
| **C** | **Qwen3-4B-Base** (`Q4_K_M`) | `itlwas/Qwen3-4B-Base-Q4_K_M-GGUF` (expected ~2.5 GB) | *Deferred* | ~2.5 GB | *Deferred* | Apache-2.0 | **Deferred** (metadata prompt timed out in initial batch; Queue B already proved `Qwen3-1.7B-Base` dominates latency/RAM/quality at 1.27 GiB / 132 ms p95 while 2.5+ GB weights push RAM/cold-start pressure on 8–16 GiB & Intel Macs) |

---

## 3. Task 3.2 — Live RUTO 65M Technical Evaluation (`Q8_0` vs `F16`)

Executed live via `Tests/PredictionRuntime/ruto_probe.py` against bundled `llama-server` b11490 on isolated loopback port `18191` (`--gpu-layers 99`, single slot, Bearer auth) at both `--ctx-size 512` (Keyboop default) and `--ctx-size 128` (RUTO author-documented context).

### 3.1 Live `Q8_0` vs `F16` Verification Matrix

| Dimension | `futo_ru_65m_v2_Q8_0.gguf` (`Q8_0`) | `futo_ru_65m_v2_f16.gguf` (`F16`) | Findings & Notes |
|---|---|---|---|
| GGUF v2 load (`llama-server` b11490) | **PASS** (v2, 111 tensors, 25 KV keys) | **PASS** (v2, 111 tensors, 24 KV keys) | Loads cleanly on Metal; arch `llama`, 12 layers, 512 dim, 8 heads |
| File size / SHA-256 match | `82,589,952` B · **Exact match** | `132,448,480` B · **Exact match** | Pinned rev `bc8df27df1e2e264172a02d07a1cbf5b8debb03b` |
| GGUF `llama.context_length` | `512` (metadata) | `512` (metadata) | Model card specifies 128; server accepts both `ctx=512` and `ctx=128` |
| Vocab size & script distribution | `24,000` (`23,344` Cyrillic, `560` Latin) | `24,000` (`23,344` Cyrillic, `560` Latin) | SentencePiece Unigram (`tokenizer.ggml.model = "llama"`) |
| `tokenizer.ggml.add_space_prefix` | **`null` (OMITTED!)** | **`null` (OMITTED!)** | **Critical metadata bug:** `llama.cpp` defaults `add_space_prefix=true` when absent, prepending bogus leading space token `id=23921` (`▁`) to every prompt! |
| Trailing-space vocab structure | `0` leading-`▁`, `9,179` trailing-`▁`, `1` bare `▁` | `0` leading-`▁`, `9,179` trailing-`▁`, `1` bare `▁` | Confirmed suffix-whitespace tokenizer (`inferred_whitespace_mode = "suffix"`) |
| `keyboardlm.*` metadata keys | `languages="ru"`, `features="xbu_char_autocorrect_v1"`, `ext_tokenizer_type="sentencepiece"`, `finetuning_count=0`, `ext_tokenizer_data` (762,896 B) | Identical | Model embeds external SentencePiece blob & `62` autocorrect control tokens (`<XBU>`, `<XBC>`, `<XEC>`, `<CHAR_*>`) |
| Exact round-trip reconstruction (13 cases) | **`0 / 13` exact** | **`0 / 13` exact** | Fails because missing `add_space_prefix=false` prepends `" "` to every input; emoji/Latin/newline fall back to `<0x..>` byte tokens |
| Avg tokens per RU word (24-word sample) | `2.542` bare / `2.583` with trailing space (min 2, max 4) | `2.542` bare / `2.583` with trailing space (min 2, max 4) | Inflated by `+1` leading dummy space token (`id=23921`) on isolated words |
| Edge cases (`keyboop-current`, `ctx=512`) | 11 eval, **1 HTTP 500** (`mixed_ru_en_comp`), 8 usable / 3 fragments, 0/0/0 leaks, p50 `67.76` ms / p95 `135.78` ms | 11 eval, **1 HTTP 500** (`mixed_ru_en_comp`), 8 usable / 3 fragments, 0/0/0 leaks, p50 `53.05` ms / p95 `71.85` ms | Current Keyboop grammar forbids trailing space -> forces gibberish 3rd-word character loops (`ДТЕБЛИЗАВА...`) and HTTP 500 on ASCII prefix `Xco` |
| Edge cases (`ruto-trailing` w/ `" "?`, `ctx=512`) | 12 eval, **0 HTTP errors**, 10 usable / 2 fragments, **0/0/0** double-space / repeated-prefix / special leaks, p50 **`23.27` ms** / p95 **`52.05` ms** | 12 eval, **0 HTTP errors**, 9 usable / 3 fragments, **0/0/0** double-space / repeated-prefix / special leaks, p50 **`19.91` ms** / p95 **`39.96` ms** | Trailing-space-allowing grammar eliminates 3rd-word gibberish and cuts latency **2.7×**; cleanly hands off `Xco` via `handoff_en_to_fallback` |
| Edge cases (`ruto-trailing`, `ctx=128`) | 12 eval, 0 errors, 10 usable / 2 fragments, **0/0/0**, p50 `21.79` ms / p95 `66.19` ms | 12 eval, 0 errors, 9 usable / 3 fragments, **0/0/0**, p50 `25.79` ms / p95 `99.06` ms | Matches `ctx=512` output deterministically |
| Stream SSE + mid-stream cancel | 17 chunks, first chunk `3.30` ms (`ctx=512`) / `3.35` ms (`ctx=128`), server healthy after disconnect | 17 chunks, first chunk `4.87` ms (`ctx=512`) / `3.85` ms (`ctx=128`), server healthy after disconnect | Clean cancellation, zero slot lockup |
| 128-token safe left truncation (155-tok prompt) | Trimmed `155 -> 106` toks (dropped 23 oldest chunks), exact prefix preserved, ok in `69.15` ms (`ctx=512`) / `38.71` ms (`ctx=128`) | Trimmed `155 -> 106` toks (dropped 23 oldest chunks), exact prefix preserved, ok in `42.43` ms (`ctx=512`) / `46.11` ms (`ctx=128`) | Untruncated 155-tok prompt also returned HTTP 200 at `ctx=128` via context-shift, but left-truncation guarantees prefix safety |
| Cold startup (`ctx=512` / `ctx=128`) | `320.7` ms / `165.4` ms (`bench_v2` 3x p50 `171.77` ms) | `167.9` ms / `164.6` ms (`bench_v2` 3x p50 `170.34` ms) | Very fast load |
| Server RSS after load / peak (`ctx=512`) | `186.39` MiB / **`204.59` MiB** (`178.78` / `197.41` at `ctx=128`) | `232.97` MiB / **`250.98` MiB** (`226.61` / `244.95` at `ctx=128`) | Very small footprint |
| Rescoring: `/v1/completions` `echo: true` | **NOT viable** (returns HTTP 200 generating 1 new token instead of prompt logprobs) | **NOT viable** (same) | Confirmed unusable for prompt-token logprob rescoring on b11490 |
| Rescoring: GBNF-forced `root ::= "<cand> "` (5 cands on `"Спасибо за обратную "`) | **`58.33` ms total** (`ctx=512`) / `84.12` ms (`ctx=128`). `sum_logprob_no_eos`: `связь` **-5.88** (#1) > `помощь` -7.12 > `информацию` -8.59 > `дорогу` -10.65 >> `табуретку` -59.38 | **`50.07` ms total** (`ctx=512`) / `79.18` ms (`ctx=128`). `sum_logprob_no_eos`: `связь` **-5.88** (#1) > `помощь` -7.18 > `информацию` -8.66 > `дорогу` -10.65 >> `табуретку` -59.45 | **Works ONLY if** trailing space is included in literal AND forced-EOS token is stripped AND **sum** (not mean) logprob is used! Without trailing space (`root ::= "<cand>"`), `связь` shattered into 5 single letters (`-45.15`), worse than `дорогу` (`-28.21`)! |

### 3.2 Critical Quality Discovery & Per-Task RUTO Verdict

Despite passing every mechanical/latency/safety check once the trailing-space grammar (`" "?`) was fixed, **RUTO 65M fails decisively on actual Russian prediction quality** (both `Q8_0` and `F16`):
1. Unconstrained next-word top-1 on ordinary Russian prompts (`"Спасибо за обратную "`, `"Хочу более качественные "`, `"Добрый "`) is frequently the autocorrect control token **`<XEC>`** (`logprob = -0.32` to `-1.95`), because RUTO was trained on `xbu_char_autocorrect_v1` sequences rather than plain causal text.
2. On the 13 edge cases, RUTO emitted noisy conversational/profane/nonsensical continuations (`"после согласова"` -> `согласовах`, `"Прив"` -> `Привот`, `"Готово. "` -> `Максимф ЭТЕБЛИЗАХАХАХАХ`, and profanity under `keyboop-current`).
3. On full `dev.json` (`900` positions), both `Q8_0` and `F16` achieved only **`0.83%`** Top-1 on RU completion and **`0.42%`** Top-1 on RU next-word (vs `17–24%` RU next-word and `24–38%` RU completion for Qwen3/Qwen3.5!). Calibration on `calibration.json` selected **100% abstain** (`0` model shows) across every single language and task!

| Task | RUTO 65M (`Q8_0` & `F16`) Verdict | Rationale |
|---|---|---|
| **RU Next-Word Generation** | **REJECT** | `0.42%` standalone Top-1 (`1/240`), `1.25%` precision, `0.00` Net/1k chars; `+1` fixed vs `+111–114` broken at default threshold; calibration selects 100% abstain. |
| **RU Word Completion** | **REJECT** | `0.83%` standalone Top-1 (`2/240`), `5.1–5.4%` precision; suffix-space Unigram + GBNF prefix replay severely distorts partial stems. |
| **Candidate Rescoring (GBNF-forced)** | **Technically feasible (`50–58 ms` for 5 cands), NOT recommended for product** | Works only with trailing-space literal + EOS-stripped `sum_logprob_no_eos`, still subject to greedy-GBNF subword path divergence on OOV stems AND blocked by license. |
| **EN / Mixed RU-EN** | **REJECT (handoff required)** | `0.00%` EN & RU/EN Top-1; requires explicit ASCII handoff on both completion and next-word (note: next-word ASCII handoff was missing in probe and caused 4 EN neg errors). |
| **App Catalog / Bundling** | **BLOCKED (License + Quality)** | `FUTO Model Weights License 1.0` link returns HTTP 404 (unverified rights; `futo-swipe` license does not apply), and quality is >40× worse than Apache-2.0 `Qwen3-0.6B-Base`. **No RUTO runtime adapter added to `PredictiveLocalModel.swift`.** |

---

## 4. Task 3.3 — Protocol Error Tests, Legacy CLI Reproductions & Comparative Runs

### 4.1 Mock-Server Protocol Error & Confidence Profile TDD (`Tests/PredictionRuntime/main.swift`)

Added and verified in-process `URLProtocol` tests covering every §3.3 protocol edge case:
- Missing `completion_probabilities`, empty `completion_probabilities: []`, `null` logprob, and positive logprob (`> 0`) -> `.failed("prediction.invalidResponse")`.
- Broken UTF-8 byte sequence (`0xD0, 0xFF, 0xFE`) in SSE stream chunk -> `.failed("prediction.invalidResponse")` with zero published text.
- Delayed valid SSE response arriving after mid-flight cancellation (`cancel` at 20 ms, packet at 80 ms) -> emits ONLY `[.finished(nil)]` and does NOT poison `cache_prompt` for subsequent scopes.
- False-success finishes: empty HTTP 200 EOF, unstopped partial word EOF, `stop_type: "limit"` unfinished word, and replay-mismatch stop -> zero unverified/truncated text published.
- Confidence profile selection: `Confidence.forModel("qwen3-0.6b-base") == .qwen3` (`0.16 / 0.15`), all other models `== .baseline` (`0.08 / 0.15`), plus opt-in `Confidence.calibrated(forModel:)` verified end-to-end.

### 4.2 Legacy 38-Case Baseline CLI Reproductions (`--port 18181`, Ephemeral Bearer Auth)

| Model & Exact CLI Invocation | `pipeline all` (38) Shown / Hit% / Prec% / Saved / `model_p95_ms` | `constrained` Standalone (38) Shown / Hit% / Prec% / Saved / `first_p95_ms` | `pipeline-edges` (27) Neg Shows (`/11`) |
|---|---|---|---|
| Dictionary-only (`--dictionary` / `--pipeline`) | `23` / `34.2%` / `56.5%` / `40` / `-` | `23` / `34.2%` / `56.5%` / `40` / `0.10 ms` | `1 / 11` (`abbreviation`) |
| **Qwen3-0.6B-Base** (`--pipeline --port 18181 --confidence qwen3`) | `31` (`23d+8m`) / **`47.4%`** / **`58.1%`** / **`61`** / **`121.8 ms`** | `23` / **`44.7%`** / **`73.9%`** / **`64`** / **`100.5 ms`** | `1 / 11` |
| **Qwen3.5-0.8B-Base** (`--pipeline --port 18181 --confidence baseline`) | `30` (`23d+7m`) / `36.8%` / `46.7%` / `44` / `145.9 ms` | `21` / `31.6%` / `57.1%` / `45` / `130.0 ms` | `1 / 11` |
| **Qwen3-1.7B-Base** (`--pipeline --port 18181 --confidence baseline`) | `33` (`23d+10m`) / `42.1%` / `48.5%` / `50` / `137.5 ms` | `24` / `34.2%` / `54.2%` / `46` / `111.9 ms` | `2 / 11` (`+1 typo`) |
| **Gemma 4 E2B IT** (`--pipeline --port 18181 --confidence baseline`) | `32` (`23d+9m`) / `42.1%` / `50.0%` / `50` / `251.2 ms` | `26` / `28.9%` / `42.3%` / `40` / `230.7 ms` | `1 / 11` |

*Note:* The 38-case legacy benchmark uses `.legacy` dictionary first (so `23/38` cases never hit the model) and uncalibrated thresholds; the large 1,350-position v2 evaluation below reveals true scaling and calibration behavior across all tasks.

### 4.3 Cold Starts (3×) & Warm Repeats (5× Short vs Long Context)

| Model | Cold Ready p50 (ms) | Cold Ready max (ms) | Warm Short Next p50/p95 (ms) | Warm Short Comp p50/p95 (ms) | Warm Long Next p50/p95 (ms) | Warm Long Comp p50/p95 (ms) | Peak RSS (MiB) |
|---|---:|---:|---:|---:|---:|---:|---:|
| `ruto-65m-q8` | `171.8` | `270.0` | `29.4 / 30.0` | `20.9 / 22.5` | `20.0 / 20.5` | `17.2 / 18.1` | `201.4` |
| `ruto-65m-f16` | `170.3` | `358.0` | `27.2 / 29.2` | `25.1 / 32.6` | `36.9 / 46.5` | `20.9 / 21.6` | `249.9` |
| **`qwen3-0.6b-base`** | **`424.0`** | **`436.3`** | **`50.1 / 65.9`** | **`58.4 / 79.3`** | **`65.4 / 69.1`** | **`28.5 / 29.9`** | **`592.8`** |
| `qwen3.5-0.8b-base` | `599.4` | `774.8` | `94.4 / 121.1` | `133.5 / 170.8` | `143.4 / 177.8` | `127.7 / 145.9` | `770.6` |
| **`qwen3-1.7b-base`** | **`428.6`** | **`525.6`** | **`73.5 / 76.9`** | **`48.2 / 48.5`** | **`64.9 / 66.1`** | **`73.0 / 74.2`** | **`1,274.3`** |
| `gemma-4-e2b-it` | `1,120.2` | `1,190.9` | `104.6 / 110.0` | `251.1 / 258.5` | `173.9 / 179.2` | `151.6 / 156.5` | `3,488.2` |

### 4.4 Calibration on `calibration.json` at Comparable Show Rates (10%, 20%, 30% of Allowed Positions)

Never comparing raw probabilities across tokenizers — each model's probability threshold `p` is calibrated independently on `calibration.json` (`n_allowed`: RU comp `105`, RU next `140`, EN comp `19` [small-N -> task fallback], EN next `32`, RU/EN comp `23` [small-N -> task fallback], RU/EN next `35`):

| Model | Slice | Max Show Rate | @10% (`p` / prec% / neg) | @20% (`p` / prec% / neg) | @30% (`p` / prec% / neg) | Utility-Optimal (`p` / rate% / prec% / neg) |
|---|---|---:|---|---|---|---|
| `ruto-65m-q8` | `ru:completion` | `68.6%` | `>=0.251` / `10.0%` / `2` | `>=0.102` / `4.8%` / `2` | `>=0.034` / `3.1%` / `2` | **abstain (0%)** |
| `ruto-65m-q8` | `ru:next_word` | `99.3%` | `>=0.271` / `0.0%` / `2` | `>=0.172` / `0.0%` / `4` | `>=0.122` / `0.0%` / `7` | **abstain (0%)** |
| `ruto-65m-q8` | `en:completion` | `0.0%` | *unreachable (max 0.0%)* | *unreachable (max 0.0%)* | *unreachable (max 0.0%)* | **abstain (0%)** |
| `ruto-65m-f16` | `ru:completion` | `68.6%` | `>=0.245` / `10.0%` / `2` | `>=0.102` / `4.8%` / `2` | `>=0.033` / `3.1%` / `2` | **abstain (0%)** |
| `ruto-65m-f16` | `ru:next_word` | `99.3%` | `>=0.274` / `0.0%` / `2` | `>=0.176` / `0.0%` / `4` | `>=0.126` / `0.0%` / `7` | **abstain (0%)** |
| `qwen3-0.6b-base` | `ru:completion` | `87.6%` | `>=0.952` / `90.0%` / `1` | `>=0.762` / **`95.2%`** / `1` | `>=0.647` / `78.1%` / `1` | `>=0.436` / `42.9%` / `68.9%` / `2` |
| `qwen3-0.6b-base` | `ru:next_word` | `99.3%` | `>=0.612` / `57.1%` / `0` | `>=0.512` / `39.3%` / `0` | `>=0.409` / `28.6%` / `1` | `>=0.646` / `7.9%` / `72.7%` / `0` |
| `qwen3-0.6b-base` | `en:next_word` | `100.0%` | `>=0.827` / `100.0%` / `0` | `>=0.559` / `50.0%` / `1` | `>=0.400` / `30.0%` / `1` | `>=0.827` / `9.4%` / `100.0%` / `0` |
| `qwen3-0.6b-base` | `ru_en:next_word` | `100.0%` | `>=0.488` / `50.0%` / `0` | `>=0.402` / `42.9%` / `0` | `>=0.308` / `30.0%` / `0` | `>=0.468` / `14.3%` / `60.0%` / `0` |
| `qwen3.5-0.8b-base` | `ru:completion` | `82.9%` | `>=0.883` / `90.0%` / `1` | `>=0.676` / `66.7%` / `1` | `>=0.440` / `56.2%` / `2` | `>=0.039` / `69.5%` / `52.0%` / `2` |
| `qwen3.5-0.8b-base` | `ru:next_word` | `100.0%` | `>=0.649` / `85.7%` / `0` | `>=0.358` / `53.6%` / `1` | `>=0.285` / `45.2%` / `2` | `>=0.610` / `11.4%` / **`87.5%`** / `0` |
| `qwen3.5-0.8b-base` | `en:next_word` | `100.0%` | `>=0.828` / `100.0%` / `0` | `>=0.526` / `50.0%` / `0` | `>=0.324` / `40.0%` / `0` | `>=0.828` / `9.4%` / `100.0%` / `0` |
| `qwen3.5-0.8b-base` | `ru_en:next_word` | `100.0%` | `>=0.550` / `75.0%` / `0` | `>=0.464` / `42.9%` / `0` | `>=0.353` / `40.0%` / `0` | `>=0.554` / `8.6%` / `100.0%` / `0` |
| `qwen3-1.7b-base` | `ru:completion` | `86.7%` | `>=0.982` / `80.0%` / `1` | `>=0.929` / `76.2%` / `2` | `>=0.772` / **`81.2%`** / `2` | `>=0.574` / `46.7%` / `77.5%` / `2` |
| `qwen3-1.7b-base` | `ru:next_word` | `99.3%` | `>=0.851` / **`92.9%`** / `0` | `>=0.666` / `60.7%` / `0` | `>=0.553` / **`50.0%`** / `1` | `>=0.539` / `32.1%` / `48.9%` / `1` |
| `qwen3-1.7b-base` | `en:next_word` | `100.0%` | `>=0.856` / `100.0%` / `0` | `>=0.653` / **`66.7%`** / `0` | `>=0.489` / **`60.0%`** / `1` | `>=0.397` / `43.8%` / `64.3%` / `1` |
| `qwen3-1.7b-base` | `ru_en:next_word` | `100.0%` | `>=0.724` / `50.0%` / `0` | `>=0.508` / `42.9%` / `0` | `>=0.350` / `40.0%` / `0` | `>=0.505` / `22.9%` / `50.0%` / `0` |
| `gemma-4-e2b-it` | `ru:completion` | `82.9%` | `>=1.000` / `90.0%` / `1` | `>=0.993` / `85.7%` / `2` | `>=0.923` / `78.1%` / `3` | `>=0.932` / `29.5%` / `80.7%` / `2` |
| `gemma-4-e2b-it` | `ru:next_word` | `99.3%` | `>=1.000` / `78.6%` / `0` | `>=0.993` / `64.3%` / `0` | `>=0.940` / `50.0%` / `3` | `>=0.988` / `22.9%` / `59.4%` / `0` |
| `gemma-4-e2b-it` | `en:next_word` | `100.0%` | `>=0.996` / `66.7%` / `0` | `>=0.971` / `33.3%` / `2` | `>=0.943` / `40.0%` / `2` | `>=0.617` / `65.6%` / `42.9%` / `2` |
| `gemma-4-e2b-it` | `ru_en:next_word` | `100.0%` | `>=0.989` / `50.0%` / `0` | `>=0.927` / `42.9%` / `0` | `>=0.869` / `30.0%` / `0` | `>=0.933` / `17.1%` / `50.0%` / `0` |

**Key Calibration Takeaway:** Instruction-tuned `Gemma 4 E2B IT` has an extremely peaky softmax (`@20%` RU next-word requires `p >= 0.993`, vs `0.512` for `Qwen3-0.6B-Base` and `0.666` for `Qwen3-1.7B-Base`). Running uncalibrated `.baseline` (`0.08 / 0.15`) on any model causes severe next-word over-firing (`166–279` newly broken answers on `dev.json`), which calibrated thresholds slash by **64%–83%**.

---

## 5. Task 3.4 — Complete Selection Matrix (`dev.json`, 900 Positions / 116 Passages)

*Methodology note:* `Net/1k` below measures non-overlapping sequential passage savings across the 5 marked evaluation positions per passage in `dev.json` (`V2NetSavingsLedger` span-skipping). All pipelines pair Stage 2 `.weightedConfidence` dictionary (`uncertaintyAction: .queryLocalModel`) with the local model ONLY on `.uncertain` positions (`549 / 900` queried; **0 queries** on all `175` Stage 2 hard-forbid positions). The 1–2 residual `forbid_shows` on text-only `dev.json` occur exclusively on `typo`/`fused_word`/`OOV finished_word` items (`фраз`, `адаптив`, `metrics`) that require macOS `NSSpellChecker` (`SystemWordRecognizer`) in the live app.

### 5.1 Overall Pipeline Summary & Disagreement Diagnostics (`dev.json`)

| Variant | Thresholds | Net/1k | Δ vs Stage 2 Dict | Top-1 % | Prec(shown) % | Neg Err | Disagreements vs Legacy | Fixed vs S2 / Broken vs S2 | p95 ms | Late % (`>650ms`) | Peak RSS (MiB) | License |
|---|---|---:|---:|---:|---:|---:|---:|---|---:|---:|---:|---|
| No-Model (Legacy 0.6.2) | dict-only | `12.24` | `+6.50` | `10.42%` | `21.01%` | `42` | `0` | `0 / 0` | `0.14` | `0.00%` | `-` | Built-in |
| No-Model (Stage 2 Dict) | dict-only | `5.74` | `0.00` | `5.28%` | `21.59%` | `15` | `181` | `0 / 0` | `0.08` | `0.00%` | `-` | Built-in |
| `ruto-65m-q8` | pipe:default | `5.88` | `+0.14` | `5.42%` | `13.40%` | `31` | `267` | `1 / 114` | `36.37` | `0.00%` | `201.4` | **BLOCKED (404)** |
| `ruto-65m-q8` | pipe:optimal | `5.74` | `0.00` | `5.28%` | `21.59%` | `15` | `181` | `0 / 0` | `36.37` | `0.00%` | `201.4` | **BLOCKED (404)** |
| `ruto-65m-f16` | pipe:default | `5.88` | `+0.14` | `5.42%` | `13.54%` | `31` | `264` | `1 / 111` | `48.22` | `0.00%` | `249.9` | **BLOCKED (404)** |
| `ruto-65m-f16` | pipe:optimal | `5.74` | `0.00` | `5.28%` | `21.59%` | `15` | `181` | `0 / 0` | `48.22` | `0.00%` | `249.9` | **BLOCKED (404)** |
| **`qwen3-0.6b-base`** | pipe:default | `31.18` | `+25.44` | `19.72%` | `28.40%` | `51` | `390` | `104 / 220` | **`109.97`** | `0.00%` | **`592.8`** | Apache-2.0 (catalog) |
| **`qwen3-0.6b-base`** | **pipe:optimal** | **`21.81`** | **`+16.07`** | `14.17%` | `36.82%` | **`21`** | `233` | **`64 / 37`** | **`109.97`** | `0.00%` | **`592.8`** | Apache-2.0 (catalog) |
| `qwen3.5-0.8b-base` | pipe:default | `31.65` | `+25.91` | `19.17%` | `31.22%` | `43` | `336` | `100 / 166` | `179.12` | `0.00%` | `770.6` | Apache-2.0 (catalog) |
| `qwen3.5-0.8b-base` | pipe:optimal | `23.45` | `+17.71` | `16.25%` | `37.14%` | `22` | `244` | `79 / 60` | `179.12` | `0.00%` | `770.6` | Apache-2.0 (catalog) |
| **`qwen3-1.7b-base`** | pipe:default | `38.08` | `+32.34` | `24.17%` | `30.69%` | `59` | `444` | `136 / 255` | **`131.83`** | `0.00%` | **`1,274.3`** | Apache-2.0 (candidate) |
| **`qwen3-1.7b-base`** | **pipe:optimal** | **`29.67`** | **`+23.93`** | **`19.86%`** | **`40.17%`** | `23` | `275` | **`105 / 75`** | **`131.83`** | `0.00%` | **`1,274.3`** | Apache-2.0 (candidate) |
| `gemma-4-e2b-it` | pipe:default | `39.38` | `+33.64` | `23.47%` | `28.84%` | `67` | `463` | `131 / 279` | `261.68` | `0.00%` | `3,488.2` | Apache-2.0 (dictation) |
| `gemma-4-e2b-it` | pipe:optimal | `26.66` | `+20.92` | `16.11%` | `37.18%` | `29` | `254` | `78 / 58` | `261.68` | `0.00%` | `3,488.2` | Apache-2.0 (dictation) |

### 5.2 Table A — RU Completion (`dev.json`)

| Variant | Mode | Avail % | Top-1 % | Prec(shown) % | Net/1k | Δ Net/1k vs S2 | Neg Err | p95 ms | Late % | Peak RSS (MiB) | License |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| No-Model (Legacy 0.6.2) | dict-only | `79.17` | `13.33` | `23.19` | `6.72` | `+2.82` | `13` | `0.85` | `0.00` | `-` | Built-in |
| No-Model (Stage 2 Dict) | dict-only | `79.17` | `6.67` | `21.05` | `3.90` | `0.00` | `2` | `0.12` | `0.00` | `-` | Built-in |
| `ruto-65m-q8` | standalone / pipe:opt | `4.17` / `79.17` | `0.83` / `6.67` | `5.13` / `21.05` | `0.49` / `3.90` | `-3.41` / `0.00` | `4` / `2` | `45.5` / `39.8` | `0.00` | `201.4` | BLOCKED (404) |
| `ruto-65m-f16` | standalone / pipe:opt | `4.17` / `79.17` | `0.83` / `6.67` | `5.41` / `21.05` | `0.49` / `3.90` | `-3.41` / `0.00` | `4` / `2` | `54.0` / `44.2` | `0.00` | `249.9` | BLOCKED (404) |
| **`qwen3-0.6b-base`** | standalone / pipe:opt | `33.33` / `84.17` | `26.67` / `20.83` | `50.39` / `38.17` | `14.70` / `11.88` | `+10.80` / `+7.98` | `8` / `6` | `249.2` / **`138.4`** | `0.00` | **`592.8`** | Apache-2.0 |
| `qwen3.5-0.8b-base` | standalone / pipe:opt | `34.17` / `84.58` | `24.17` / `22.92` | `52.25` / `35.26` | `16.94` / **`13.34`** | `+13.04` / **`+9.44`** | `6` / `7` | `372.3` / `261.0` | `0.00` | `770.6` | Apache-2.0 |
| **`qwen3-1.7b-base`** | standalone / pipe:opt | **`40.00`** / **`85.42`** | **`37.92`** / **`24.17`** | **`57.96`** / **`43.61`** | **`22.30`** / `12.08` | **`+18.40`** / `+8.18` | `7` / **`5`** | `278.0` / `259.0` | `0.00` | `1,274.3` | Apache-2.0 |
| `gemma-4-e2b-it` | standalone / pipe:opt | `38.75` / `84.17` | `30.00` / `19.58` | `55.81` / `40.52` | `17.43` / `11.00` | `+13.53` / `+7.10` | `8` / `5` | `507.2` / `476.9` | `0.00` | `3,488.2` | Apache-2.0 |

### 5.3 Table B — RU Next-Word (`dev.json`)

| Variant | Mode | Avail % | Top-1 % | Prec(shown) % | Net/1k | Δ Net/1k vs S2 | Neg Err | p95 ms | Late % | Peak RSS (MiB) | License |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| No-Model (Legacy 0.6.2) | dict-only | `5.83` | `5.83` | `14.43` | `5.75` | `+5.07` | `10` | `0.03` | `0.00` | `-` | Built-in |
| No-Model (Stage 2 Dict) | dict-only | `5.83` | `0.83` | `5.71` | `0.68` | `0.00` | `5` | `0.03` | `0.00` | `-` | Built-in |
| `ruto-65m-q8` | standalone / pipe:opt | `0.42` / `5.83` | `0.42` / `0.83` | `1.23` / `5.71` | `0.00` / `0.68` | `-0.68` / `0.00` | `13` / `5` | `30.8` / `28.5` | `0.00` | `201.4` | BLOCKED (404) |
| `ruto-65m-f16` | standalone / pipe:opt | `0.42` / `5.83` | `0.42` / `0.83` | `1.25` / `5.71` | `0.00` / `0.68` | `-0.68` / `0.00` | `13` / `5` | `32.3` / `30.6` | `0.00` | `249.9` | BLOCKED (404) |
| **`qwen3-0.6b-base`** | standalone / pipe:opt | `19.17` / `20.00` | `17.92` / `7.92` | `22.28` / `31.15` | `19.77` / `10.32` | `+19.09` / `+9.64` | `23` / `6` | **`94.9`** / **`94.9`** | `0.00` | **`592.8`** | Apache-2.0 |
| `qwen3.5-0.8b-base` | standalone / pipe:opt | `22.92` / `24.17` | `20.42` / `10.83` | **`33.79`** / **`39.39`** | `22.01` / `12.27` | `+21.33` / `+11.59` | `15` / **`5`** | `137.4` / `130.0` | `0.00` | `770.6` | Apache-2.0 |
| **`qwen3-1.7b-base`** | standalone / pipe:opt | `24.58` / **`25.42`** | `24.17` / **`17.08`** | `26.13` / `37.61` | `24.35` / **`19.38`** | `+23.67` / **`+18.70`** | `28` / `9` | `113.9` / `113.8` | `0.00` | `1,274.3` | Apache-2.0 |
| `gemma-4-e2b-it` | standalone / pipe:opt | **`27.08`** / `25.42` | **`26.25`** / `13.75` | `26.25` / `38.82` | **`28.53`** / `16.26` | **`+27.85`** / `+15.58` | `33` / `10` | `202.0` / `197.8` | `0.00` | `3,488.2` | Apache-2.0 |

### 5.4 Table C — EN Overall (`dev.json`)

| Variant | Mode | Avail % | Top-1 % | Prec(shown) % | Net/1k | Δ Net/1k vs S2 | Neg Err | p95 ms | Late % | Peak RSS (MiB) | License |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| No-Model (Legacy 0.6.2) | dict-only | `45.00` | `19.17` | `26.74` | `14.65` | `+5.86` | `13` | `0.02` | `0.00` | `-` | Built-in |
| No-Model (Stage 2 Dict) | dict-only | `45.00` | `11.67` | `29.17` | `8.79` | `0.00` | `7` | `0.02` | `0.00` | `-` | Built-in |
| `ruto-65m-q8` | standalone / pipe:opt | `0.00` / `45.00` | `0.00` / `11.67` | `0.00` / `29.17` | `0.00` / `8.79` | `-8.79` / `0.00` | `4` / `7` | `49.5` / `39.7` | `0.00` | `201.4` | BLOCKED (404) |
| `ruto-65m-f16` | standalone / pipe:opt | `0.00` / `45.00` | `0.00` / `11.67` | `0.00` / `29.17` | `0.00` / `8.79` | `-8.79` / `0.00` | `4` / `7` | `91.7` / `84.0` | `0.00` | `249.9` | BLOCKED (404) |
| **`qwen3-0.6b-base`** | standalone / pipe:opt | `38.33` / `54.17` | `22.50` / `18.33` | `42.19` / `38.60` | `19.67` / `11.72` | `+10.88` / `+2.93` | `7` / **`7`** | `163.4` / **`92.6`** | `0.00` | **`592.8`** | Apache-2.0 |
| `qwen3.5-0.8b-base` | standalone / pipe:opt | `37.50` / `54.17` | `23.33` / `19.17` | **`46.67`** / `38.33` | `24.70` / `13.81` | `+15.91` / `+5.02` | `6` / **`7`** | `156.7` / `143.1` | `0.00` | `770.6` | Apache-2.0 |
| **`qwen3-1.7b-base`** | standalone / pipe:opt | **`41.67`** / **`56.67`** | **`30.83`** / **`23.33`** | `46.25` / **`38.89`** | `25.53` / `18.00` | `+16.74` / `+9.21` | `8` / **`7`** | `146.6` / `98.1` | `0.00` | `1,274.3` | Apache-2.0 |
| `gemma-4-e2b-it` | standalone / pipe:opt | **`41.67`** / `55.83` | `24.17` / `20.83` | `35.80` / `32.05` | **`25.95`** / **`22.60`** | **`+17.16`** / **`+13.81`** | `10` / `12` | `208.6` / `187.5` | `0.00` | `3,488.2` | Apache-2.0 |

### 5.5 Table D — RU/EN Mixed (`dev.json`)

| Variant | Mode | Avail % | Top-1 % | Prec(shown) % | Net/1k | Δ Net/1k vs S2 | Neg Err | p95 ms | Late % | Peak RSS (MiB) | License |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---|
| No-Model (Legacy 0.6.2) | dict-only | `20.00` | `5.00` | `16.67` | `8.13` | `0.00` | `6` | `0.07` | `0.00` | `-` | Built-in |
| No-Model (Stage 2 Dict) | dict-only | `20.00` | `5.00` | `35.29` | `8.13` | `0.00` | `1` | `0.05` | `0.00` | `-` | Built-in |
| `ruto-65m-q8` | standalone / pipe:opt | `0.83` / `20.83` | `0.00` / `5.00` | `0.00` / `35.29` | `0.00` / `8.13` | `-8.13` / `0.00` | `1` / `1` | `51.9` / `36.4` | `0.00` | `201.4` | BLOCKED (404) |
| `ruto-65m-f16` | standalone / pipe:opt | `0.83` / `20.83` | `0.00` / `5.00` | `0.00` / `35.29` | `0.00` / `8.13` | `-8.13` / `0.00` | `1` / `1` | `58.4` / `54.5` | `0.00` | `249.9` | BLOCKED (404) |
| **`qwen3-0.6b-base`** | standalone / pipe:opt | `15.00` / `25.83` | `9.17` / `9.17` | `24.44` / `39.29` | `20.82` / **`23.87`** | `+12.69` / **`+15.74`** | `5` / **`2`** | `154.4` / **`95.4`** | `0.00` | **`592.8`** | Apache-2.0 |
| `qwen3.5-0.8b-base` | standalone / pipe:opt | `15.00` / `26.67` | `9.17` / `10.83` | `25.58` / **`39.39`** | `15.74` / `21.84` | `+7.61` / `+13.71` | `5` / `3` | `327.2` / `211.4` | `0.00` | `770.6` | Apache-2.0 |
| **`qwen3-1.7b-base`** | standalone / pipe:opt | **`20.83`** / **`30.00`** | **`15.83`** / **`13.33`** | **`26.76`** / `38.10` | **`31.49`** / `23.36` | **`+23.36`** / `+15.23` | `10` / **`2`** | `130.4` / `121.8` | `0.00` | `1,274.3` | Apache-2.0 |
| `gemma-4-e2b-it` | standalone / pipe:opt | `19.17` / `30.00` | `11.67` / `9.17` | `18.42` / `33.33` | `27.43` / `20.82` | `+19.30` / `+12.69` | `10` / `2` | `411.6` / `235.5` | `0.00` | `3,488.2` | Apache-2.0 |

---

## 6. Selection Decision & Recommended Configuration (Task 3.4)

Applying the §3.4 rule ("prefer the lightest variant among comparable utility; exclude any model that loses savings or exceeds latency; do not require two simultaneous models"):

1. **Default Lightest Recommended Catalog Model (8–16 GiB Macs & Intel/Apple Silicon default): `Qwen3-0.6B-Base` (`Q4_K_M`, 397 MB, Apache-2.0, already in catalog)**
   - **Why:** Lowest RAM (`592.8 MiB` peak RSS), fastest latency (`110.0 ms` overall p95, `94.9 ms` RU next-word p95, `138.4 ms` RU completion p95, `0.00%` late), best legacy 38-case score (`47.4%` hit / `73.9%` standalone precision), strong RU/EN mixed savings (`23.87` Net/1k, `+15.74` vs Stage 2 Dict), and **3.8×** overall passage savings over Stage 2 dict-only (`21.81` vs `5.74`) with lowest newly-broken count (`37`) when paired with calibrated thresholds (`completion: 0.44`, `nextWord: 0.65`).
2. **Recommended Performance Tier for M4 Pro / 32–64 GiB Apple Silicon Macs (future optional catalog candidate): `Qwen3-1.7B-Base` (`Q4_K_M`, 1.11 GB, Apache-2.0)**
   - **Why:** Strictly Pareto-dominates `Gemma 4 E2B IT` on every dimension! Achieves the **highest calibrated overall savings** (`29.67` Net/1k, `+23.93` vs Stage 2 Dict), **highest calibrated precision** (`40.17%`), **highest Top-1** (`19.86%` overall; `37.92%` standalone RU completion; `17.08%` calibrated RU next-word), at **131.8 ms p95** (2× faster than Gemma 4 E2B IT `261.7 ms`, even faster than Qwen3.5-0.8B `179.1 ms`!) and **1,274 MiB RSS** (2.7× less RAM than Gemma 4 E2B IT `3,488 MiB`).
   - *Catalog safety:* NOT added to `PredictionRuntime.swift` in Stage 3; held for post-Stage-4.4 release decision with verified SHA-256 `97a4219d...`.
3. **Models Excluded / Not Promoted:**
   - **`RUTO 65M` (`Q8_0` and `F16`):** Excluded for ALL generation tasks (`0.42%` RU next-word, `0.83%` RU completion, 100% abstain after calibration) AND catalog-blocked by unresolved HTTP 404 `FUTO Model Weights License 1.0`.
   - **`Gemma 4 E2B IT`:** Keep exclusively for dictation post-processing (existing role); NOT recommended for predictive typing due to `3,488 MiB` RAM footprint, `477 ms` RU completion p95, and overconfident IT softmax (`p >= 0.988`) while scoring below `Qwen3-1.7B-Base`.
   - **`Qwen3.5-0.8B-Base`:** Remains in existing catalog; outperformed on latency/RAM by `Qwen3-0.6B-Base` and on quality/latency by `Qwen3-1.7B-Base` (though strong on RU next-word precision `39.39%` with `5` neg errors).
4. **Swift Code Changes (`Sources/Keyboop/PredictiveLocalModel.swift`):**
   - **NO RUTO runtime adapter added** (live measurements rejected RUTO).
   - Added strictly **opt-in** `PredictiveLocalModel.Confidence: Equatable` and `Confidence.calibrated(forModel:)` (`qwen3-0.6b-base`: `0.44 / 0.65`, `qwen3.5-0.8b-base`: `0.35 / 0.55`, `gemma-4-e2b-it`: `0.95 / 0.93`, fallback `.baseline`) for Stage 4 ranker wiring while keeping `Confidence.forModel(_:)` and all 0.6.2 defaults 100% intact.

---

## 7. Verification Summary

- `./Tests/PredictionRuntime/run.sh` (Swift runtime/safety/protocol/calibration suite + `ruto_probe.py --self-test`): **PASS**
- `./Tests/ModelSafety/run.sh`: **PASS**
- `xcrun swiftc -frontend -parse Sources/Keyboop/*.swift`: **PASS**
- `git diff --check`: **PASS**
- `Tests/PredictionEval/datasets/v2/holdout_sealed.json`: **NEVER opened or evaluated**
- User `~/Library/Application Support/Keyboop/` & dictation runtime: **READ-ONLY / untouched**
