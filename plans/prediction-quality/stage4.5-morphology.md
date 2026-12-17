# Stage 4.5 Section 8: Russian Morphology Quality Audit & Targeted Improvements

- **Date:** 2026-12-17
- **Base revision:** `026e999` (`codex/prediction-quality-4-5`)
- **Scope:** `Sources/Keyboop/RussianMorphology.swift`, `tools/build-morphology-index.py`, `Sources/Keyboop/Resources/morphology_ru_v1.json`, `Tests/RussianMorphology/main.swift`
- **Datasets audited:** `Tests/PredictionEval/datasets/v2/calibration.json` (450 positions, 58 passages) and `Tests/PredictionEval/datasets/v2/dev.json` (900 positions, 116 passages). **Sealed holdouts (`holdout_sealed.json`, `holdout_v3_sealed.json`) were NEVER opened or evaluated.**

---

## 1. Executive Summary

An empirical audit of the bundled `morphology_ru_v1.json` (`--source local-lexicon`, originally 41,382 wordforms / 7,443 lemmas / 51,352 parses) and `RussianMorphology.swift` revealed that while the core rule engine was fast and safe (`< 6 µs` p95), **47% of calibration RLWE errors (7/15) and 32% of dev RLWE errors (12/38) had their immediate left context token (`w1`) missing from the morphology index**, driven by specific bugs in `tools/build-morphology-index.py` plus five missing local grammatical constructions in `RussianMorphology.swift`.

After fixing the paradigm-induction bugs (purely general Russian morphology rules, zero hardcoding of test/diagnostic phrases), adding missing closed-class categories (`NUMR`, `ADJS`, reflexive/negative `NPRO`, productive `-о` adverbs, substantivized adjectives, regular imperatives), and adding four soft bounded contextual rules (`Apro + ADJF`, `Aux/Modal + INFN`, primary-case soft preference for `о`/`по`, and unambiguous `NOUN + NOUN(gent)` chains):

| Metric (`--policy unified --speed ideal`) | `cal` Before → After | `dev` Before → After |
|---|---:|---:|
| **RU Net savings / 1,000 chars** | 116.7 → **119.1 (+2.4)** | 97.6 → **109.0 (+11.4 / +11.7%)** |
| **ALL Net savings / 1,000 chars** | 113.4 → **115.1 (+1.7)** | 102.2 → **110.5 (+8.3 / +8.1%)** |
| **RU/EN Net savings / 1,000 chars** | 56.5 → **56.5 (0.0)** | 84.3 → **86.3 (+2.0)** |
| **EN Net savings / 1,000 chars** | 147.5 → **147.5 (0.0)** | 136.9 → **136.9 (0.0)** |
| **RU Net savings / 100 shows** | 82.2 → **84.2 (+2.0)** | 67.0 → **75.0 (+8.0 / +11.9%)** |
| **ALL Precision among shown** | 23.8% → **24.2% (+0.4 pp)** | 23.3% → **25.8% (+2.5 pp)** |
| **RU Precision among shown** | 22.4% → **23.0% (+0.6 pp)** | 19.5% → **23.2% (+3.7 pp)** |
| **RU Top-1 Exact %** | 7.9% → **8.3% (+0.4 pp)** | 7.7% → **9.2% (+1.5 pp)** |
| **RU Completion Top-1 Exact %** | 15.8% → **16.7% (+0.9 pp)** | 15.0% → **17.9% (+2.9 pp)** |
| **RU Wrong auto-shows** (`extra_pos_mismatch`) | 62 → 63 (+1) | 138 → **131 (−7)** |
| **RU Right Lemma, Wrong Ending (RLWE)** | 14 → **12 (−14.3%)** | 38 → **34 (−10.5%)** |
| **Forbid / Low-utility auto-shows** | 0 / 8 → **0 / 8** | 1 / 26 → **1 / 26** |
| **RU `w1` context token coverage** | 77.1% → **84.3% (+7.2 pp)** | 77.9% → **85.3% (+7.4 pp)** |
| **RU target wordform coverage** | 53.7% → **59.5% (+5.8 pp)** | 59.9% → **65.5% (+5.6 pp)** |
| **Benchmark Peak RSS** | 116.2 MB → **116.0 MB** | 116.3 MB → **116.2 MB** |
| **Benchmark `sim_cli` p95 latency** | 0.534 ms → 0.551 ms | 0.552 ms → **0.546 ms** |

---

## 2. Audit Findings on Baseline `morphology_ru_v1.json` & `RussianMorphology.swift`

### 2.1 Grammatical Coverage & Noise in Baseline Index (41,382 wordforms)

1. **Missing POS classes:** `NUMR = 0`, `ADJS = 0`, `PRTS = 0`, `GRND = 0`; only `50` `ADVB` and `62` imperative `VERB` parses.
2. **Spurious parses:**
   - Cardinal numerals `пять`, `шесть`, `семь`, `девять`, `десять` were falsely induced as feminine 3rd-declension `NOUN`s (`пять/пяти/пятью`).
   - Noun `мать` was falsely induced as a `VERB`, giving `мало` a spurious `VERB(past neut, lemma=мать)` parse.
3. **Eight systematic paradigm-induction bugs in `tools/build-morphology-index.py`:**
   - **Feminine `-а` nouns (`2c`):** `is_masc_like` checked `is_attested(stem)`, which is the feminine genitive plural (`таблиц`, `дач`, `касс`). Any feminine `-а` noun whose `-ой/-ей` instrumental was absent from the frequency list was silently dropped (`таблица/таблицу`, `дача/дачу`, `касса/кассы`).
   - **Neuter `-ие` nouns (`2a`):** `stem in adj_stems_seen` unconditionally skipped `-ие` nouns sharing a stem with a `-ый` adjective/participle, dropping `развитие/развития`, `открытие`, `занятие`, `принятие`, `закрытие`, `снятие`, `взятие`. Neuter `-ье` nouns (`воскресенье`, `здоровье`, `счастье`) had no induction rule at all.
   - **`-ой` adjectives (`1`):** `is_attested(stem + "ий")` + `stem in adj_stems_seen` dropped `большой` (freq 251,189) because comparative `больший` claimed stem `больш-` first.
   - **Feminine 3rd-declension `-ь` nouns (`2e`):** Requiring `stem + "ью"` dropped **463** `-ость/-ости` forms (`корректность`, `подробности`, `независимости`, `трудности`, `действительности`) and `-ль/-нь/-дь` nouns (`деталь/детали/деталях`).
   - **Neuter `-о` nouns (`2f`):** Checking `stem in closed_words` dropped `начало/началом/началу/начале` because `начал` was a closed verb form.
   - **Masculine hard nouns (`2h`):** `-ец` nouns (`конец/конце`, `отец`, `образец`, `дворец`, `продавец`) only checked unstressed `-цем/-цев` instead of stressed `-цом/-цов`; masculine nouns without attested `-ом/-ов` (`подъезд/подъезде`, `релиз/релиза/релизе`) were dropped even with clean `stem+а` + `stem+е`.
   - **Adjectives & `-о` adverbs (`1`):** `min_forms=4` dropped valid adjectives with 3 attested forms (`комнатный/комнатной`, `тарифный/тарифной`), and productive `-о` adverbs (`случайно`, `обязательно`, `конструктивно`) were not derived.
   - **Missing closed-class forms:** Reflexive/negative pronouns (`себя/себе/собой`, `никто`, `ничего`), cardinal numerals (`два/две/двух`, `три/трёх`, `четыре`, `пять..тридцать`), modal short adjectives (`должен/должна/должны`, `готов`), high-frequency adverbs (`где`, `больше`, `лучше`, `наконец`, `пожалуйста`, `спасибо`), `давать/давай`, `деньги`, and substantivized adjectives (`данные`, `будущее`).
4. **Edge phenomena audit (verified safe & neutral):**
   - **`е/ё` handling:** Exact lookup first, `е -> ё` fallback without modifying typed prefix, explicit `ё` never folded to `е`, NFD decomposed input normalized to NFC.
   - **Proper names, abbreviations, Latin/tech terms, punctuation boundaries:** Strictly neutral (`0.0`), zero false penalties on `dev.json` / `calibration.json` (0 EN regressions, +2.0 RU/EN Net/1k).

### 2.2 Contextual Discrimination Gaps in `RussianMorphology.swift`

1. **`Apro + ADJF` agreement missing:** `какой сильный` vs `сильного`, `этот новый` vs `нового` returned `0.00` because Priority 1 only checked `ADJF + NOUN`.
2. **`Aux/Modal + INFN` missing:** `будешь проходить` vs `проходит`, `можешь посмотреть` vs `посмотрит`, `хотел бы уточнить` vs `уточнит`, `нужно проверить` vs `проверит` returned `0.00`.
3. **Asymmetric multi-case prepositions `о/об/обо` and `по`:** Equal `+0.08` for `accs` and `loct`/`datv` let raw frequency pick `о проект` / `по договор` over `о проекте` / `по договору`, even though `о+loct` and `по+datv` account for >95% of usages. Adding a gentle primary-case preference (`+0.14` primary vs `+0.04` rare valid case, keeping all valid cases `>= 0.0` and `isAmbiguous = true`, while leaving balanced `в/на/с/за/под/между` strictly equal) preserves full safety while breaking wrong-ending ties.
4. **Unambiguous `NOUN + NOUN(gent)` chains:** `корректность работы`, `порядке оформления`, `повышения стоимости`, `маршрута путешествия`, `сравнения тарифов` returned `0.00`. Adding a mild `+0.08` boost for genitive (neutral `0.00` for valid `datv`/`ablt` complements like `письмо клиенту`, `-0.06` for bare `nomn`/`accs`, and strictly excluding pure `datv` indirect objects like `отправил клиенту ...` / `назначил коту ...`) resolved multiple RLWE errors without penalizing valid oblique complements.
5. **Conservative OOV context adjective fallback:** Productive derived adjective/participle stems (`-анн-`, `-енн-`, `-ённ-`, `-ск-`, `-чн-`, `-тн-`, `-ён-`, len ≥ 7) in `leftContextWords` only (never for candidates, never matching neologisms like `квазибрух`/`киберфлуксу`) enable agreement for OOV context participles/adjectives (`отсканированную квитанцию`, `плетёной корзины`).

---

## 3. Diagnostic Evaluation of All 12 Section 8 Phrases (Zero Hardcoding)

| # | Phrase | Before (`RussianMorphology`) | After (`RussianMorphology` + rebuilt index) | Assessment |
|---:|---|---|---|---|
| 1 | «более качественные » | Nouns `+0.24` vs `-0.18`; **`данные=0.00`** (ADJF only) | Nouns `+0.24` vs `-0.18`; **`данные=+0.20`** (substantivized NOUN) | **Improved** |
| 2 | «за обратную » | `связь/дорогу/сторону=+0.28` vs `связи/дорога=-0.22` | `связь/дорогу/сторону=+0.28` vs `связи/дорога=-0.22` | **Strong** |
| 3 | «спасибо за обратную » | `связь/дорогу/сторону=+0.28` vs `связи/дорога=-0.22` (`спасибо` missing) | `связь/дорогу/сторону=+0.28` vs `связи/дорога=-0.22` (`спасибо` covered) | **Strong** |
| 4 | «в ближайшее » | `время=+0.28`, **`будущее=0.00`**, **`воскресенье=0.00` (OOV)** | `время=+0.28`, **`будущее=+0.24`**, **`воскресенье=+0.28`** vs `времени=-0.22`, `будущего=-0.19` | **Fixed** |
| 5 | «хотел бы уточнить » | `0.00` (neutral; `детали` OOV) | `0.00` (neutral, safe — bare transitive INFN accepts multiple complements; `детали` covered; `хотел бы + INFN` gets `+0.20` vs finite `-0.18`) | **Honest neutral** |
| 6 | «давай обсудим этот » | `вопрос/проект/план=+0.24` vs `вопроса/задачу=-0.18` (`давай` OOV) | `вопрос/проект/план=+0.24` vs `вопроса/задачу=-0.18` (`давай` covered) | **Strong** |
| 7 | «можешь посмотреть » | `0.00` (neutral) | `0.00` (neutral, safe; `можешь + INFN` gets `+0.20` vs finite `-0.18`) | **Honest neutral** |
| 8 | «я отправил тебе » | `0.00` (neutral) | `0.00` (neutral, safe — dative `тебе` allows accs/infn/prep complements) | **Honest neutral** |
| 9 | «мы договорились о » | Tied `+0.08` for `встрече/проекте` AND `встречу/проект`; `деталях` OOV | **`встрече/проекте/сроках/плане/деталях=+0.14`** > `встречу/проект/план=+0.04` > `встреча/проекту=-0.14` | **Fixed** |
| 10 | «план реализации первых » | `этапов/задач/шагов=+0.24` vs `этап/задачи=-0.18` | `этапов/задач/шагов=+0.24` vs `этап/задачи=-0.18` | **Strong** |
| 11 | «нужно проверить корректность » | **`0.00` (`unknownContext`: `корректность` OOV)** | **`работы/кода/расчётов/системы=+0.10`** > `работа/работу/код/система=-0.06` (`работе/коду=0.00`) | **Fixed** |
| 12 | «давай составим подробный » | `план/отчёт/список=+0.24` vs `плана/задачу=-0.18` (`давай` OOV) | `план/отчёт/список=+0.24` vs `плана/задачу=-0.18` (`давай` covered) | **Strong** |

---

## 4. Resource, Latency & Memory Footprint (Before vs After)

Measured via `./Tests/RussianMorphology/run.sh` (10,000 lookup iterations, 5,000 agreement iterations, `RUSAGE_SELF`):

| Metric | Before (`026e999`) | After | Budget / Guard |
|---|---:|---:|---|
| Wordforms / Lemmas / Parses | 41,382 / 7,443 / 51,352 | **50,990 / 13,612 / 65,575** | +23.2% wordforms, +82.9% lemmas |
| Resource size (`morphology_ru_v1.json`) | 1.21 MB | **1.70 MB** | Compact v1 schema, zero Python at runtime |
| Load latency | 38.65 ms | **50.68 ms** | Well under 500 ms (lazy off key-event thread) |
| Lookup p50 / p95 | 0.83 µs / 1.38 µs | **0.92 µs / 1.50 µs** | Well under `< 10 µs` p95 budget |
| Agreement p50 / p95 | 4.96 µs / 5.67 µs | **5.17 µs / 5.96 µs** | Well under `< 10 µs` p95 budget |
| Standalone test Peak RSS | 14.11 MB | **18.05 MB** | +3.9 MB (+0.0 MB net delta in full app eval RSS) |
| TDD checks passing | 601 | **828** | 100% pass (including OpenCorpora XML rev 417150 test) |
