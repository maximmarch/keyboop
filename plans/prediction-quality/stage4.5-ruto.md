# Stage 4.5 — Section 11: Deep Root-Cause Investigation of RUTO 65M (`Q8_0` & `F16`)

Date: 2026-12-17 · Branch `codex/prediction-quality-4-5` (base `026e999`) · Harness: [`Tests/PredictionRuntime/ruto_deep_audit.py`](../../Tests/PredictionRuntime/ruto_deep_audit.py)

Related: [Task 3.1/3.2 Audit](model-audit-3.1-3.2.md) · [Stage 3 Model Evaluation](stage3-models-3.2-3.4.md) · [Stage 3 Probe](../../Tests/PredictionRuntime/ruto_probe.py)

---

## Executive Verdict

**RUTO 65M (`futo_ru_65m_v2_Q8_0.gguf` and `futo_ru_65m_v2_f16.gguf`) is conclusively REJECTED for Keyboop predictive typing (both RU next-word and RU completion), and remains BLOCKED from catalog/bundling on both quality and licensing grounds.**

Our deep forensic audit proved **two distinct layers of failure**:
1. **Real GGUF v2 export / tokenizer bugs (fixable via raw token-ID prompting):** Both GGUFs omit `tokenizer.ggml.add_space_prefix` (causing `llama.cpp` b11490 to prepend a bogus bare space token `id=23921` `'▁'` to `100%` of string prompts) and mislabel all `256` byte-fallback tokens (`<0x00>`..`<0xFF>`, IDs `304..559`) as `type=4` (`USER_DEFINED`) instead of `type=6` (`BYTE`), breaking `/detokenize` on `Й`, emoji, newlines, and ASCII. Bypassing `llama.cpp`'s string tokenizer with exact SentencePiece BPE suffix-space token IDs rescues RU completion **`5.5×–9.0×`** relative (`0.83%` -> `4.58%–7.50%` Hit@1, up to `12.08%` Hit@3).
2. **Fundamental model/training-task mismatch (NOT fixable by any adapter):** Even with **exact, byte-accurate SentencePiece BPE token IDs** (testing both BOS and no-BOS, both unconstrained and GBNF, on both `Q8_0` and `F16`), RUTO 65M achieves only **`0.83%` RU next-word Hit@1** (`2/240` on `dev.json`, `1/120` on `calibration.json`) and **`4.58%–7.50%` RU completion Hit@1** (still `4–5×` below `Qwen3-0.6B-Base`'s `26.67%` and `Qwen3-1.7B-Base`'s `37.92%`). The root cause is proven directly from step-0 logits: **`<XEC>` (ID `176`, End-of-Correction) is RUTO's unconstrained Step-0 Top-1 prediction on `50.8%–60.0%` of plain Russian next-word prompts**, because the model is dominated by the FUTO `xbu_char_autocorrect_v1` character-correction objective (`<XBU><CHAR_RU_*><XBC><word><XEC>`) and an undertrained/noisy 65.5M checkpoint that emits profanity and `<XEC>` loops even on long business Russian contexts.

---

## 1. Complete GGUF v2 Metadata & Embedded SentencePiece Forensics

Both already-downloaded artifacts in `/tmp/keyboop-eval-models/` were SHA-256 verified before any live test:

| Property | `futo_ru_65m_v2_Q8_0.gguf` (`Q8_0`) | `futo_ru_65m_v2_f16.gguf` (`F16`) |
|---|---|---|
| Verified SHA-256 | `f0d3766d918e42d1eff29c81e3617737b9ed59400c94c0b7c2bfb93e00a1efac` (exact match) | `6367ed47db22aec6a7a27bdec3659804513845d2c218e313ea33206baffcf74f` (exact match) |
| File Size | `82,589,952` bytes (`78.76` MiB) | `132,448,480` bytes (`126.31` MiB) |
| Container | GGUF `v2`, `111` tensors, `25` KV keys | GGUF `v2`, `111` tensors, `24` KV keys |
| `general.file_type` / `quantization_version` | `7` (`Q8_0`) / `2` | `1` (`F16`) / *(absent)* |
| Tokenizer / Vocab Parity (`Q8_0` vs `F16`) | **100% byte-for-byte identical** (`tokens`, `scores`, `token_type`, `ext_tokenizer_data`) | **100% byte-for-byte identical** |

### 1.1 Complete KV Metadata Dump

Every KV key present in `futo_ru_65m_v2_Q8_0.gguf` (identical in `F16` except `general.file_type = 1` and no `general.quantization_version`):

| KV Key | Type | Value |
|---|---|---|
| `general.architecture` | string | `"llama"` |
| `general.name` | string | `"futo-keyboard-ru-65m"` |
| `general.file_type` | uint32 | `7` (`Q8_0`) / `1` (`F16`) |
| `general.quantization_version` | uint32 | `2` (`Q8_0` only) |
| `llama.context_length` | uint32 | `512` *(model card documents `128`)* |
| `llama.embedding_length` | uint32 | `512` |
| `llama.block_count` | uint32 | `12` |
| `llama.feed_forward_length` | uint32 | `1536` |
| `llama.attention.head_count` | uint32 | `8` |
| `llama.attention.head_count_kv` | uint32 | `8` |
| `llama.attention.layer_norm_rms_epsilon` | float32 | `1e-6` (`9.999999974752427e-07`) |
| `llama.rope.freq_base` | float32 | `10000.0` |
| `tokenizer.ggml.model` | string | `"llama"` |
| `tokenizer.ggml.tokens` | string[24000] | `24,000` pieces (`0` leading-`▁`, `9,179` trailing-`▁`, `1` bare `'▁'` at `id=23921`) |
| `tokenizer.ggml.scores` | float32[24000] | `0.0` for IDs `0..559`, then `-0.0` down to `-23439.0` (exact BPE merge ranks!) |
| `tokenizer.ggml.token_type` | int32[24000] | `{3 (CONTROL): 4, 4 (USER_DEFINED): 556, 1 (NORMAL): 23440}` — **`0` BYTE tokens!** |
| `tokenizer.ggml.bos_token_id` | uint32 | `1` (`"<s>"`) |
| `tokenizer.ggml.eos_token_id` | uint32 | `2` (`"</s>"`) |
| `tokenizer.ggml.unknown_token_id` | uint32 | `0` (`"<unk>"`) |
| `tokenizer.ggml.padding_token_id` | uint32 | `3` (`"<pad>"`) |
| `tokenizer.ggml.add_space_prefix` | *(OMITTED)* | **Missing!** Causes `llama.cpp` to default to `true` |
| `tokenizer.ggml.add_bos_token` / `add_eos_token` | *(OMITTED)* | **Missing!** Relies on `llama.cpp` SPM defaults |
| `keyboardlm.languages` | string | `"ru"` |
| `keyboardlm.features` | string | `"xbu_char_autocorrect_v1"` |
| `keyboardlm.ext_tokenizer_type` | string | `"sentencepiece"` |
| `keyboardlm.finetuning_count` | uint32 | `0` |
| `keyboardlm.ext_tokenizer_data` | uint8[762896] | Embedded SentencePiece `ModelProto` (`sha256: ca5dc644f3b9d47d...`) |

### 1.2 Embedded SentencePiece `ModelProto` & Token Inventory (`0..23999`)

Parsing `keyboardlm.ext_tokenizer_data` (`762,896` bytes) directly from protobuf proves:
- **`trainer_spec.model_type = BPE`** (NOT Unigram, correcting earlier assumption; confirmed by integer merge-rank scores `0.0` .. `-23439.0`).
- **`trainer_spec.treat_whitespace_as_suffix = true`**, `split_by_whitespace = true`, `split_digits = true`, `byte_fallback = true`, `vocab_size = 24000`, `character_coverage = 0.9999`, `input_sentence_size = 200000`, `user_defined_symbols = 300`.
- **`trainer_spec.input`**: `"/root/Developer/futo-keyboard-ru/training/corpus_ru_clean.txt"`, **`model_prefix`**: `"/root/Developer/futo-keyboard-ru/training/ru_spm_suffix_24k"`.
- **`normalizer_spec`**: `name = "nmt_nfkc"`, `precompiled_charsmap = 240,007 bytes`.
- **Piece alignment:** `0` string mismatches between `ext_tokenizer_data` and `tokenizer.ggml.tokens` across all `24,000` IDs.
- **Exact special-token layout (IDs `0..559`, all score `0.0`):**
  - `0..3`: `<unk>`, `<s>`, `</s>`, `<pad>` (GGUF `type=3`; SP `type=2` for `<unk>`, `type=3` for `1..3`)
  - `4..27`: `<FUTO0>`..`<FUTO23>` (`24` tokens, `type=4`)
  - `28..173`: `<FILL_0>`..`<FILL_145>` (`146` tokens, `type=4`)
  - `174..176`: `<XBU>`, `<XBC>`, `<XEC>` (`3` autocorrect delimiters, `type=4`)
  - `177..181`: `<XC0>`..`<XC4>` (`5` tokens, `type=4`)
  - `182..207`: `<CHAR_A>`..`<CHAR_Z>` (`26` Latin char tokens, `type=4`)
  - `208..240`: `<CHAR_RU_А>`..`<CHAR_RU_Я>` (`33` Cyrillic char tokens incl. `Ё`, `type=4`)
  - `241..303`: `<EXTRA_241>`..`<EXTRA_303>` (`63` reserved tokens, `type=4`)
  - `304..559`: `<0x00>`..`<0xFF>` (`256` byte-fallback tokens — **`type=6` `BYTE` in SP, corrupted to `type=4` `USER_DEFINED` in GGUF!**)
  - `560..23999`: `23,440` normal BPE pieces (`560: '.▁'`, `561: 'о▁'`, ..., `23921: '▁'`, ..., `23999: '6'`).

---

## 2. Proven Root Causes

### Proven Cause 1 (Primary, Non-Recoverable): `xbu_char_autocorrect_v1` Training Objective & Undertrained 65.5M Checkpoint

1. **`<XEC>` dominates plain causal next-word predictions:** When prompted with exact SentencePiece BPE token IDs (zero tokenizer bugs, unconstrained decoding), `<XEC>` (`id=176`, End-of-Correction) is the **Step-0 Top-1 token** on:
   - `Q8_0`: **`52.1%`** (`125/240`, `+BOS`) and **`59.2%`** (`142/240`, `-BOS`) of `dev.json` RU next-word positions (`50.8%` / `59.2%` on `calibration.json`).
   - `F16`: **`52.5%`** (`126/240`, `+BOS`) and **`60.0%`** (`144/240`, `-BOS`) of `dev.json` RU next-word positions (`50.8%` / `60.0%` on `calibration.json`).
   - Concrete live logits (`Q8_0`, exact SP BPE IDs):
     - `"Спасибо за обратную "` (`[1, 3035, 740, 2518, 1196]`): Step-0 top-3 = **`[('<XEC>', -1.975), ('часть ', -2.92), ('физи', -3.30)]`**.
     - `"Хочу более качественные "` (`[1, 4861, 1815, 3453, 23230]`): Step-0 top-3 = **`[('<XEC>', -1.689), ('самые ', -3.32), ('ги', -3.50)]`** (`-BOS`: `('<XEC>', -0.318)`!).
     - `"Добрый "` (`[1, 12132]`): `+BOS` -> `('бы ', -1.648)`, `-BOS` -> `('Вы ', -2.645)` (neither predicts `'день '`). Lowercase `"добрый "` (`[14786]`): `-BOS` -> `('<XEC>', -2.878)`.
     - `"Привет, как твои "` (`[1, 6310, 564, 727, 2803]`): `+BOS` -> `['родители ', 'говорили ', 'тебе ', 'понравилась ']` (`-1.454`), `-BOS` -> `['родители ', ...]` (`-0.978`); lowercase `"привет, как твои "` -> `['родители ', -0.898]` (never predicts `'дела '`).
2. **Direct proof that the checkpoint WAS trained for `<XBU><CHAR_RU_*><XBC><target><XEC>`:** Feeding FUTO's native autocorrect sequence (diagnostic probe only — strictly forbidden in Keyboop) immediately unlocks coherent target words followed by `<XEC>`:
   - `XBU("Добрый " + "день") [-BOS]` -> **`['день ', '<XEC>']`** (`logprob = -0.047`, `95.4%` prob!)
   - `XBU("Добрый " + "дегь") [-BOS]` -> **`['день ', '<XEC>']`** (`logprob = -0.270`, `76.3%` prob — corrects typo `дегь -> день`!)
   - `XBU("Добрый " + "ден") [-BOS]` -> **`['день ', '<XEC>']`** (`logprob = -1.684`)
   - `XBU("Привет, как твои " + "дела") [-BOS]` -> **`['дела ', '<XEC>']`** (`logprob = -1.948`)
   - Yet even in native `<XBU>` mode, harder words fail (`XBU("Спасибо за обратную " + "связб") -> ['месяц ', '<XEC>']`, `XBU("Сегодня хорошая " + "погола") -> ['ла', 'га ', '<XEC>']`, `XBU("после " + "согласова") -> ['слова ', '<XEC>']`), proving the 65.5M model is also heavily undertrained on Russian semantics.
3. **Special-prefix workarounds fail:** Prepending `<XEC>`, `<s>+<XEC>`, `<FUTO0>`, or `<XC0>` before plain text did not fix predictions (`"Привет, как твои "` still predicted `'родители '` at `-1.21` to `-1.76` across all four prefixes).
4. **Long context does not rescue quality & unconstrained outputs leak profanity/control tokens:**
   - 15-word business prompt `"Вчера вечером мы долго обсуждали план релиза на следующую неделю и решили отправить финальный отчёт в "` -> `+BOS: ['школу ', '<XEC>', 'около ', 'пяти ']`, `-BOS: ['<XEC>', 'трёх ', 'часов ', 'рождения ']`.
   - On `dev.json` (`exact_bos_unconstrained`, 8 tokens), `<XEC>` or literal `<0x..>` byte tokens appear in **`211/240` (`87.9%`)** of next-word generations and **`215/240` (`89.6%`)** of completion generations, alongside profanity (`"Катя, я уже подъез"` -> `"ьь <XEC>нахуй <XEC>БЛ"`).

### Proven Cause 2 (GGUF Export Bug): Omitted `tokenizer.ggml.add_space_prefix`

- Because `tokenizer.ggml.add_space_prefix` is absent from both GGUFs, `llama.cpp` b11490 defaults it to `true` and prepends bare `'▁'` (`id=23921`) to **`13/13` (`100%`)** of `/tokenize` string inputs (e.g., `"Добрый "` -> `[23921, 12132]` instead of `[12132]`).
- Stripping `id=23921` makes `llama.cpp /tokenize` match our exact SentencePiece BPE encoder (`treat_whitespace_as_suffix=true, add_dummy_prefix=false`) on **`13/13` (`100%`)** of test prompts.

### Proven Cause 3 (GGUF Export Bug): 256 Byte-Fallback Tokens Mislabeled as `USER_DEFINED`

- All `256` byte tokens `<0x00>`..`<0xFF>` (IDs `304..559`) are `type=6` (`BYTE`) in the embedded SentencePiece `ModelProto`, but `type=4` (`USER_DEFINED`) in GGUF `tokenizer.ggml.token_type`.
- Proven live via `llama-server /detokenize`:
  - `[512, 457]` (`<0xD0><0x99>`, UTF-8 for `'Й'`) -> returns literal `"<0xD0><0x99>"` instead of `"Й"`.
  - `[544, 463, 449, 445]` (UTF-8 for `'👍'`) -> returns literal `"<0xF0><0x9F><0x91><0x8D>"` instead of `"👍"`.
  - Exact round-trip via `llama-server /detokenize` fails on emoji (`"Отлично 👍 давай "`), newline (`"Первая строка.\nПривет, как "`), and ASCII (`"Отправь запрос в API "` -> `<0x41><0x50><0x49>`), whereas byte-aware decoding succeeds on `13/13` (`100%`).
  - During generation, `llama-server` emits literal byte strings (`"Готово. "` -> `['О', '<0xD0>', '<0x99>', ' ']`).

### Proven Cause 4 (Secondary): Stage 3 GBNF Prefix-Replay Penalty on Partial Words

- In Stage 3 (`ruto_probe.py` / `model_bench_v2.py`), RU completion stripped `prefix` from the prompt and replayed it inside GBNF while also suffering from the bogus leading `'▁'`, yielding **`0.83%`** Hit@1 (`2/240`).
- Feeding exact BPE token IDs of the full partial word (`exact_bos_unconstrained`, no GBNF) drops step-0 `<XEC>` emission on completion from **`37.9%–48.8%`** down to **`0.4%`** (`1/240`) and lifts RU completion Hit@1 from `0.83%` -> **`4.58%` (`Q8_0`) / `5.00%` (`F16`)** (Hit@3 **`12.08%`**); `exact_nobos_gbnf` reaches **`7.50%`** (`18/240`, Precision `7.83%–7.89%`).
- This proves the Stage 3 prompt/tokenizer mismatch was real (~5.5–9× relative lift on completion), **but eliminating it still leaves RUTO far below usable thresholds**.

---

## 3. Unconfirmed Hypotheses

1. **Exact training corpus composition & epochs:** `trainer_spec.input` references `/root/Developer/futo-keyboard-ru/training/corpus_ru_clean.txt` (`input_sentence_size = 200000` for tokenizer training), but the full LM pretraining corpus size, domain mix (informal/profane chat vs news/books), and `<XBU>`-corruption ratio are not published in the GGUF or model card.
2. **SentencePiece `add_dummy_prefix` default during upstream training:** `normalizer_spec` in `ext_tokenizer_data` omits explicit field `3` (`add_dummy_prefix`), which defaults to `true` in SentencePiece proto2 (appending a trailing `▁` when `treat_whitespace_as_suffix=true`). Because our next-word prompts already end in `" "` (`▁`), this does not affect next-word prompts, and for partial-word completion adding a trailing `▁` would incorrectly mark the partial word as finished.
3. **Whether a differently trained FUTO Russian LM exists:** Only `mrfukk7/ruto-keyboard-ru-65m` (revision `bc8df27df1e2e264172a02d07a1cbf5b8debb03b`) was evaluated; `futo-org` does not publish an official Russian Keyboard LM.

---

## 4. Technical & Licensing Limitations

- **Licensing (Hard Blocker):** `mrfukk7/ruto-keyboard-ru-65m` declares `FUTO Model Weights License 1.0`, whose linked license text remains **HTTP 404 / unresolvable** for this artifact (the `futo-org/futo-swipe` license text covers a different artifact and requires `"FUTO Swipe"` attribution, which cannot be extrapolated to a third-party community checkpoint). Catalog linking and weight bundling remain **BLOCKED**.
- **Language & Script Scope:** Russian-only vocabulary (`23,344` Cyrillic pieces; ASCII Latin falls back to `<0x..>` single bytes). Completely unsuitable for English or mixed RU/EN typing.
- **Safety / Content Quality:** Unconstrained decoding emits profanity and control tokens (`<XEC>`, `<0x..>`) on ~88–90% of 8-token generations.
- **Context Window:** Documented `128` tokens on model card vs `512` in `llama.context_length` metadata.

---

## 5. Reproducible Measurements (`Q8_0` vs `F16`, Next-Word vs Completion)

Evaluated live on Apple M4 Pro (64 GiB, macOS 27.2), bundled `/Applications/Keyboop.app/Contents/Helpers/llama/llama-server` (`0.6.0-dev` b11490 `9c2e0e491`), isolated loopback port `18192`, `--ctx-size 512 --parallel 1 --threads 2 --n-gpu-layers 99`, ephemeral Bearer auth, `temperature=0`, `n_predict=8`, `cache_prompt=false`. **`holdout_sealed.json` was NEVER opened or evaluated.**

### 5.1 Runtime Footprint (`Q8_0` vs `F16`)

| Model | File Size (MiB) | Cold Startup (ms) | RSS After Load (MiB) | Peak RSS (MiB) |
|---|---:|---:|---:|---:|
| `ruto-65m-q8` (`Q8_0`) | `78.76` | `332.41` | `182.06` | `201.41` |
| `ruto-65m-f16` (`F16`) | `126.31` | `210.17` | `227.72` | `247.02` |

### 5.2 `dev.json` — RU Next-Word (`n = 240`) & RU Completion (`n = 240`)

| Model | Prompting Mode | RU Next Hit@1 | RU Next Hit@3 (step0) | RU Next Prec | RU Next `<XEC>` Top-1 | RU Next p95 (ms) | RU Comp Hit@1 | RU Comp Hit@3 (step0) | RU Comp Prec | RU Comp `<XEC>` Top-1 | RU Comp p95 (ms) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| `ruto-65m-q8` | Stage 3 `str + GBNF` *(before)* | `0.42%` | — | `1.23%` | — | `30.8` | `0.83%` | — | `5.13%` | — | `45.5` |
| `ruto-65m-q8` | `exact_bos_unconstrained` | **`0.83%`** | `0.83%` | `1.92%` | `52.1%` | `32.1` | `4.58%` | **`12.08%`** | `4.74%` | `0.4%` | `28.7` |
| `ruto-65m-q8` | `exact_nobos_unconstrained` | `0.00%` | `0.83%` | `0.00%` | `59.2%` | `17.0` | `4.17%` | `7.08%` | `4.35%` | `0.4%` | `18.5` |
| `ruto-65m-q8` | `exact_bos_gbnf` | `0.83%` | `0.83%` | `0.87%` | `52.1%` | `24.2` | `4.58%` | `4.58%` | `5.09%` | `37.9%` | `25.3` |
| `ruto-65m-q8` | `exact_nobos_gbnf` | `0.00%` | `0.83%` | `0.00%` | `59.2%` | `23.4` | **`7.50%`** | `7.50%` | **`7.83%`** | `48.8%` | `22.0` |
| `ruto-65m-f16` | Stage 3 `str + GBNF` *(before)* | `0.42%` | — | `1.25%` | — | `32.3` | `0.83%` | — | `5.41%` | — | `54.0` |
| `ruto-65m-f16` | `exact_bos_unconstrained` | **`0.83%`** | **`1.25%`** | **`1.94%`** | `52.5%` | `27.7` | `5.00%` | **`12.08%`** | `5.17%` | `0.4%` | `35.9` |
| `ruto-65m-f16` | `exact_nobos_unconstrained` | `0.00%` | `0.42%` | `0.00%` | `60.0%` | `33.1` | `4.17%` | `7.08%` | `4.39%` | `0.4%` | `14.9` |
| `ruto-65m-f16` | `exact_bos_gbnf` | `0.83%` | `1.25%` | `0.87%` | `52.5%` | `25.6` | `4.58%` | `4.58%` | `5.09%` | `37.9%` | `22.6` |
| `ruto-65m-f16` | `exact_nobos_gbnf` | `0.00%` | `0.42%` | `0.00%` | `60.0%` | `26.3` | **`7.50%`** | `7.50%` | **`7.89%`** | `48.8%` | `33.6` |
| *Reference: `qwen3-0.6b-base`* | *Stage 3 standalone (Apache-2.0)* | **`17.92%`** | — | **`22.28%`** | `0%` | `94.9` | **`26.67%`** | — | **`50.39%`** | `0%` | `249.2` |
| *Reference: `qwen3-1.7b-base`* | *Stage 3 standalone (Apache-2.0)* | **`24.17%`** | — | **`26.13%`** | `0%` | `113.9` | **`37.92%`** | — | **`57.96%`** | `0%` | `278.0` |

### 5.3 `calibration.json` — RU Next-Word (`n = 120`) & RU Completion (`n = 120`)

| Model | Prompting Mode | RU Next Hit@1 | RU Next Prec | RU Next `<XEC>` Top-1 | RU Next p95 (ms) | RU Comp Hit@1 | RU Comp Hit@3 (step0) | RU Comp Prec | RU Comp p95 (ms) |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `ruto-65m-q8` | `exact_bos_unconstrained` | `0.83%` | `1.82%` | `50.83%` | `13.0` | `4.17%` | `8.33%` | `4.50%` | `12.9` |
| `ruto-65m-q8` | `exact_nobos_unconstrained` | `0.00%` | `0.00%` | `59.17%` | `21.7` | `4.17%` | `6.67%` | `4.59%` | `24.9` |
| `ruto-65m-q8` | `exact_bos_gbnf` | `0.83%` | `0.84%` | `50.83%` | `29.7` | `6.67%` | `6.67%` | `7.21%` | `20.9` |
| `ruto-65m-q8` | `exact_nobos_gbnf` | `0.00%` | `0.00%` | `59.17%` | `24.1` | `8.33%` | `8.33%` | `8.85%` | `20.8` |
| `ruto-65m-f16` | `exact_bos_unconstrained` | `0.83%` | `1.82%` | `50.83%` | `21.9` | `4.17%` | `9.17%` | `4.50%` | `14.0` |
| `ruto-65m-f16` | `exact_nobos_unconstrained` | `0.00%` | `0.00%` | `60.00%` | `14.4` | `4.17%` | `6.67%` | `4.59%` | `18.1` |
| `ruto-65m-f16` | `exact_bos_gbnf` | `0.83%` | `0.84%` | `50.83%` | `24.1` | `6.67%` | `6.67%` | `7.21%` | `24.3` |
| `ruto-65m-f16` | `exact_nobos_gbnf` | `0.00%` | `0.00%` | `60.00%` | `31.5` | `8.33%` | `8.33%` | `8.85%` | `38.3` |

`Q8_0` and `F16` behave nearly identically across every slice (differences `<= 0.42%`), confirming quantization is **not** the cause of RUTO's failure.

### 5.4 Reproduction Commands

```bash
# Offline unit verification (sandbox-safe)
python3 Tests/PredictionRuntime/ruto_deep_audit.py --self-test

# Full live audit on Q8_0 and F16 (isolated loopback port 18192, requires already-downloaded GGUFs in /tmp/keyboop-eval-models/)
python3 Tests/PredictionRuntime/ruto_deep_audit.py --audit --port 18192 \
  --json-out /tmp/keyboop-eval-models/ruto-deep-audit-report.json
```
