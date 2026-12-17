# Third-party notices

Keyboop распространяется под лицензией MIT ([LICENSE](LICENSE)). Ниже — внешние
компоненты и данные, которые входят в сборку или скачиваются приложением по
явному действию пользователя.

---

## 1. Sparkle — инфраструктура обновлений

В установленном приложении этот документ находится в `Contents/Resources`. Все пути `Licenses/…` ниже приводятся относительно этой папки. Полный текст лицензии Keyboop находится в соседнем файле `LICENSE`.

Полный текст для встроенного фреймворка Sparkle находится в `Licenses/Sparkle/LICENSE`. Он содержит условия использования Sparkle и перечисленных в нём компонентов. Версия из метаданных фреймворка записана в `Licenses/Versions.txt`. Проект — <https://sparkle-project.org>.

## 2. transcribe.cpp — движок распознавания речи

Keyboop статически линкует [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp). Версия библиотеки из заголовков сборки указана в `Licenses/Versions.txt`.

| Компонент в приложении | Версия или источник версии | Полный текст в приложении |
|---|---|---|
| transcribe.cpp | `Licenses/Versions.txt` | `Licenses/transcribe.cpp/LICENSE`, `Licenses/transcribe.cpp/THIRD-PARTY-LICENSES.md` |
| ggml, вычисления CPU и Metal | Ревизия и патчи в `Licenses/ggml/UPSTREAM` | `Licenses/ggml/LICENSE` |
| Silero VAD, сегментация | Ревизия в `Licenses/silero_vad/UPSTREAM` | `Licenses/silero_vad/LICENSE` |
| miniz, сжатие | Ревизия в `Licenses/miniz/UPSTREAM` | `Licenses/miniz/LICENSE` |
| ONNX Runtime, SAGE и GigaAM | 1.22.1 (Microsoft, исходная ревизия `89746dc1`) | `Licenses/onnxruntime/LICENSE`, `Licenses/onnxruntime/ThirdPartyNotices.txt` |
| llama.cpp, сервер генерации | b11490, либо закреплённый вариант Ollama для автономной разработки | `Licenses/llama.cpp/LICENSE` или `Licenses/llama.cpp/LLAMA_CPP_LICENSE` и дополнительные notices из того же пакета |

## 3. Каталог и веса моделей распознавания речи (скачиваются пользователем)

Веса моделей устанавливаются отдельно от приложения. Пользователь скачивает выбранные
GGUF-модели в настройках или при онбординге (из Hugging Face или зеркала `blob.handy.computer`).
Встроенный снимок каталога `Sources/Keyboop/Resources/models-catalog.json` и
опциональное онлайн-обновление списка синхронизируются с каталогом проекта
[Handy](https://github.com/cjpais/Handy) (отфильтрованы по поддержке русского
языка и совместимости с текущей версией `transcribe.cpp`).

Основные семейства и лицензии моделей каталога:
- **GigaAM v3** (SberDevices / Salute, GGUF-порт `handy-computer`) — **MIT**
- **GigaAM v4** и **GigaAM Multilingual v2** (ai-sage) — **MIT**. Keyboop использует ONNX- и Core ML-экспорты проекта ai-babai. Их уведомления и лицензия исходных моделей включены в `Licenses/gigaam-onnx` и `Licenses/GigaAM`. [GigaAM v4 ONNX](https://huggingface.co/ai-babai/gigaam-v4-onnx) · [GigaAM Multilingual v2 ONNX](https://huggingface.co/ai-babai/gigaam-multilingual-v2-onnx)
- Для локальной подготовки потоковой **GigaAM Multilingual v2** Keyboop получает официальные веса и код GigaAM по лицензии MIT. Изолированное окружение использует uv (MIT/Apache-2.0), PyTorch и ONNX Runtime. Для экспорта энкодера на GPU используется Core ML Tools. Совместимый пакет, ранее подготовленный на Mac, можно использовать повторно. [Веса GigaAM Multilingual v2](https://huggingface.co/ai-sage/GigaAM-Multilingual-v2) · [GigaAM](https://github.com/salute-developers/GigaAM) · [uv](https://github.com/astral-sh/uv)
- **NVIDIA Parakeet TDT / Canary** (GGUF-порт `handy-computer`) — **CC-BY-4.0**
- **NVIDIA Nemotron Streaming ASR** (GGUF-порт `handy-computer`) — **OpenMDW-1.1**
- **Whisper** (OpenAI / `handy-computer`) — **MIT / Apache-2.0**
- **Qwen3-ASR** (Alibaba / `handy-computer`) — **Apache-2.0**
- **Voxtral Realtime** (Mistral / `handy-computer`) — **Apache-2.0**
- **Orukeet** (`handy-computer`) — **CC-BY-SA-4.0**

Репозитории и версии файлов закреплены в каталогах
`Sources/Keyboop/Resources/models-catalog.json` и `Sources/Keyboop/Resources/gigaam-onnx-catalog.json`.

## 4. Языковые данные (триграммы и словари RU/EN)

Файлы `trigrams_ru.json`, `trigrams_en.json`, `words_ru.json` и `words_en.json` происходят из проекта [keyswitcher](https://github.com/graninilya/keyswitcher). Автор — Ilya Granin, 2026. Полный текст MIT находится в `Licenses/keyswitcher/LICENSE`.

## 5. Системные фреймворки Apple

Комплект macOS предоставляет AppKit, ApplicationServices, Carbon, CoreFoundation, CoreGraphics, CoreImage, CoreServices, Foundation, IOKit, QuartzCore, ServiceManagement и SwiftUI. Голосовые и языковые функции используют Accelerate, AVFAudio, AVFoundation, AudioToolbox, CoreAudio, CoreMedia, CoreML, Metal, MetalKit, NaturalLanguage, ScreenCaptureKit, Vision и FoundationModels (при наличии). Для ключей, проверки доступа и шифрования используются Security, LocalAuthentication и CryptoKit. Эти системные компоненты загружаются из macOS.

## Словари предиктивного ввода

`word_frequencies.json` содержит частоты слов из русской и английской выборок
OpenSubtitles 2018 проекта FrequencyWords (Hermit Dave). Keyboop преобразует
исходные списки в JSON и отбирает слова русского и английского алфавитов.
Производный файл распространяется под CC BY-SA 4.0.

- [FrequencyWords, снимок 525f9b5](https://github.com/hermitdave/FrequencyWords/tree/525f9b560de45753a5ea01069454e72e9aa541c6/content/2018)
- [OpenSubtitles](https://www.opensubtitles.org/), P. Lison and J. Tiedemann, “OpenSubtitles2016: Extracting Large Parallel Corpora from Movie and TV Subtitles”, LREC 2016.
- [Лицензия CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)

`next_words.json`, `next_words_weighted.json` и `infill_words.json` используют данные WM Keyboard (Wasi Master). Взяты
`{ru,en}_bigrams.txt.gz` и `{ru,en}_trigrams.txt.gz` из каталогов соответствующих языков.
Исходные таблицы основаны на Leipzig Corpora Collection (Universität Leipzig,
CC BY 4.0) и предложениях участников Tatoeba (CC BY 2.0 FR / CC0). Для `next_words.json` Keyboop
отбирает по одному продолжению и дополняет результат собственными фразами (`tools/next-word-phrases.json`).
`next_words_weighted.json` (`27 794` контекста из одного слова и `47 151` контекст из двух слов;
SHA-256 `0b1f5dc00faa3eb849ede8990c21b29ecbb71ff614cdf6f531be1846605eb032`) сохраняет до пяти
конкурирующих продолжений на ключ, их наблюдаемые частоты, суммарную частоту опубликованных
сочетаний до отсечения и признак ручного дополнения (`sharesNote: "published_combinations_only"`).
Для вставки между словами (`infill_words.json`) сравниваются частоты возможных вставок и частота
соседства двух исходных слов без вставки.

- [WM Keyboard, источники и лицензии по файлам](https://github.com/wasi-master/wmkeyboard-data/blob/663e989ac1de7505a103b2ebdbdc7aa6f4c4d9b5/data/README.md)
- [Leipzig Corpora Collection](https://wortschatz.uni-leipzig.de/en/download), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)
- [Tatoeba и авторы предложений](https://tatoeba.org/en/downloads), [CC BY 2.0 FR](https://creativecommons.org/licenses/by/2.0/fr/), [CC0](https://creativecommons.org/publicdomain/zero/1.0/)

Для воспроизведения положите оба файла `{ru,en}_50k.txt` из FrequencyWords и
четыре архива WM Keyboard в один каталог и выполните
`python3 tools/import-prediction-dictionaries.py КАТАЛОГ Sources/Keyboop/Resources`.
Импорт проверяет SHA-256 каждого исходного файла.

### Русский словарь дописывания и варианты для сравнения

`completion_dictionary_ru.json` дополняет русский словарь подсказок словоформами из
морфологического словаря русского языка OpenCorpora и частотами wordfreq Small.
Keyboop фильтрует русские словоформы wordfreq по морфологическому словарю
и преобразует веса в целые числа на миллиард слов. Для записей вне wordfreq используются пересчитанные частоты
FrequencyWords из базового ресурса. Производный JSON распространяется под
[CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

`morphology_ru_v1.json` (`41 382` словоформы, `7 443` леммы, `51 352` морфологических разбора;
SHA-256 `eccb2d762581406d7b6a146ee676fb47747076326d5386647511b7a7e715d46c`) — компактный
локальный индекс грамматических признаков русского языка (часть речи, падеж, число, род, лицо и время)
для проверки согласования словоформ без Python в рантайме. Генерируется скриптом
`tools/build-morphology-index.py` из той же закреплённой ревизии OpenCorpora `417150`
([CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/)) по словарю дописывания Keyboop.
Производный файл распространяется под [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

- [OpenCorpora, морфологический словарь русского языка](https://opencorpora.org/?page=downloads)
  и проект АОТ. Используется ревизия 417150 из
  [pymorphy3-dicts-ru 2.4.417150.4580142](https://pypi.org/project/pymorphy3-dicts-ru/2.4.417150.4580142/).
  Исходные данные под [CC BY-SA 3.0](https://creativecommons.org/licenses/by-sa/3.0/).
- wordfreq © 2022 Robyn Speer. Таблицы `small_ru.msgpack.gz` и
  `small_en.msgpack.gz` из [снимка 912caf6](https://github.com/rspeer/wordfreq/tree/912caf64b657478d1dff1138efdc078947d54bb1/wordfreq/data).
  Уведомление о данных и исходные условия приведены в
  [wordfreq NOTICE](https://github.com/rspeer/wordfreq/blob/912caf64b657478d1dff1138efdc078947d54bb1/NOTICE.md).
  Полный исходный NOTICE включён в `Licenses/wordfreq/NOTICE.md`.
  Среди источников Google Books Ngram Viewer, Leeds Internet Corpus (Centre for
  Translation Studies, University of Leeds), Wikipedia, ParaCrawl, OpenSubtitles
  через OPUS и свободно доступные списки частот SUBTLEX, Marc Brysbaert и соавторы.

В `Licenses/CreativeCommons/` вложены полные тексты CC BY-SA 4.0 для производных частотных словарей, CC BY-SA 3.0 для исходных данных OpenCorpora, CC BY 4.0 для Leipzig, CC BY 2.0 France и CC0 для исходных предложений Tatoeba. Версии и авторы отдельных словарей указаны выше. Источники текстов лицензий — [SPDX License List v3.26.0](https://github.com/spdx/license-list-data/tree/v3.26.0/text) и [Creative Commons, французский юридический текст](https://github.com/creativecommons/cc-legal-tools-data/blob/main/legacy/legalcode/by_2.0_fr.html).

Экспериментальные источники ниже загружаются отдельно для стенда сравнения.

| Исходный файл | Источник и снимок | SHA-256 |
|---|---|---|
| `ru-100k.txt` | [SymSpell, 91fe939](https://github.com/wolfgarbe/SymSpell/blob/91fe939e9c1259813ee817e95239629c5badf8ec/SymSpell.FrequencyDictionary/ru-100k.txt) | `2028262759546fdc346386369a59541d0464f48634c3103ff3f36d01518efcc6` |
| `frequency_dictionary_en_82_765.txt` | [SymSpell, 91fe939](https://github.com/wolfgarbe/SymSpell/blob/91fe939e9c1259813ee817e95239629c5badf8ec/SymSpell/frequency_dictionary_en_82_765.txt) | `c604e1121e398ae7c7fbf777f11e0a0f2fa66eda932cb9fba1321466cf3acd7b` |
| `50000-russian-words-cyrillic-only.txt` | [Leeds Internet Corpus, обработка hingston, b144235](https://github.com/hingston/russian/blob/b144235f90fc720ef310f304e31acc3825d62a1b/50000-russian-words-cyrillic-only.txt) | `57fe4356417987c1d0221f32e20b5afeaf45fb7b6c318a9f8f55fb119b81c05f` |

Русский список SymSpell основан на Google Books Ngram и Hunspell согласно
[документации Wolf Garbe](https://github.com/wolfgarbe/SymSpell/blob/91fe939e9c1259813ee817e95239629c5badf8ec/SymSpell.FrequencyDictionary/README.md).
Для английского использованы Google Books Ngram ([CC BY 3.0](https://creativecommons.org/licenses/by/3.0/))
и [SCOWL](https://wordlist.aspell.net/scowl-readme/). Условия списка Leeds
указаны в [hingston/russian LICENSE](https://github.com/hingston/russian/blob/b144235f90fc720ef310f304e31acc3825d62a1b/LICENSE.md)
([CC BY 2.5](https://creativecommons.org/licenses/by/2.5/)). В эксперименте Leeds
используется в исходном порядке. Способ проверки ранга вдохновлён Znak.

## llama.cpp — локальный движок подсказок и постобработки

Keyboop запускает [llama.cpp](https://github.com/ggml-org/llama.cpp) отдельным процессом.
Сборка использует дистрибутивы llama.cpp b11490 для macOS с проверкой SHA-256.
Полный текст лицензии MIT включён в `Contents/Resources/Licenses/llama.cpp/`.
Для автономной разработки на Apple Silicon скрипт также поддерживает закреплённый
arm64-срез llama.cpp из Ollama 0.40.16 (ревизия 6c01da627), с лицензиями из того же пакета.
Веса языковых моделей скачиваются отдельно.

Для постобработки доступны Gemma 4 от Google в GGUF от LM Studio и официальные GGUF от Qwen по лицензии Apache-2.0.
Keyboop загружает закреплённую ревизию и проверяет SHA-256 при скачивании и импорте.

- [Gemma 4 E2B IT GGUF](https://huggingface.co/lmstudio-community/gemma-4-E2B-it-GGUF)
- [Qwen2.5-1.5B-Instruct-GGUF](https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF)
- [Qwen2.5-0.5B-Instruct-GGUF](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF)

## SAGE Distilled 95M

SAGE Distilled 95M and its tokenizer are by ai-forever (MIT).
Keyboop downloads the tokenizer from the original model repository and the FP16
ONNX weights exported by krut42 (MIT). Each file is pinned to a repository
revision and verified against its SHA-256 before installation.

- [Original model and tokenizer](https://huggingface.co/ai-forever/sage-fredt5-distilled-95m)
- [FP16 ONNX export](https://huggingface.co/krut42/voice-sage95m-fp16)
- [ONNX Runtime](https://github.com/microsoft/onnxruntime) (MIT). Its native
  library and accompanying notices are included under `Contents/Helpers/sage`
  and `Contents/Resources/Licenses`.
