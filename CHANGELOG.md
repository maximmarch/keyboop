# Changelog

## Unreleased

- Request suggestions with a custom shortcut, cycle through up to three choices, dismiss with Escape, or pause for 15 minutes. Add optional manual-only suggestions, app-specific length, in-memory learning per app and a local missing-word pilot.
- Start a new measurement without losing previous results. Compare requests, cycles, net keystrokes saved per 100 displays, quick undo rate and p95 latency by language within one build or across builds. Add reproducible RU/EN dictionary and missing-word replays.
- Opt in on each Mac to sync the personal dictionary, non-private snippets, app dictation profiles and 12 formatting, indicator and sound settings. Preserve conflicting edits and drafts, and require local approval before expanding received snippets.
- Exercise delayed saves in the weekly summary UI test and wait for each observable result with a bounded timeout.

- Open layout correction, suggestions, dictation, snippets and privacy from Basic settings. Advanced settings now group profiles and the personal dictionary. Opening a detailed section from a shortcut preserves your preferred mode.
- Review seven days of corrections, keystrokes saved, dictated words and detected reverts. Privacy settings let you pause or clear these local counts independently of history and learning.
- Distinguish deleting a trailing space from deleting and retyping a corrected word when detecting reverts.
- Add a local personal dictionary for dictation, typing suggestions and protection from automatic corrections. Limit entries by app or active project. Use Correct and Remember on a selection to save the spelling and replace the original text.
- Stop the microphone and cancel pending starts when dictation is turned off. If the post-processing provider or server changes before a request, skip that request for the current dictation.
- Let the checkmark finish dictation in the original field. Detect partial insertions even with automatic Return off and offer the full text through history or a copy button.
- Keep expired dictations and audio out of history when the retention period increases. Mark partially recovered call audio separately from a complete transcript.
- Preserve private snippets and their fields while renaming them. Insert the previewed clipboard value even if the clipboard changes. Prevent interrupted replacements and skip pending corrections when the field or caret changes.
- Require a fresh report of a regular Chrome window before learning vocabulary. Exclude pasted and dictated text from new word contexts and merge shared vocabulary in the background.
- Preserve units, signs and repeated digits in dictated codes. Reject proofreading edits that change numeric limits, including across text chunks.
- Keep neighboring files when removing imported GGUF models. Retire verified old weights after a successful upgrade, retry failed speech model loads and restore idle unloading after short or cancelled dictations.
- Retry the original feedback attachment without resending the message. Wait for model downloads and imports before restarting for an update.
- Align Sparkle feed URL validation with the build script and restore compatibility with the macOS 13 Intel build target.
- Fix architecture checks for transcribe.cpp and llama-server with Xcode 26.6.

- Confirm dictated text and its final caret position before sending Return. Cancel pending typing corrections on focus or caret changes, preserve Space when a snippet form cannot open, and use physical keys for remote desktop corrections.
- Keep external proofreading credentials separate by server origin. Protect spelled-out quantities in Russian and English proofreading, preserve unreadable site rules, and isolate Chrome channel context.
- Keep audio saving off after a failed purge, finalize the open call segment on cooperative termination, and report a silent system track alongside the transcript. Keep the dictation timer and live text with their recording session and resolve historical clip durations in the background.
- Repair damaged local GGUF weights on reimport, retain installed speech models across catalog updates, and reclaim abandoned model staging directories. Checkpoint personal prediction during continuous typing and share one sync writer per Mac across app variants.
- Keep a prepared update available after its banner disappears, track successful checks independently of errors, and identify compatible beta releases from the appcast.

- Verify the field and expected suffix before deferred replacements. Keep modified shortcuts available to the target app. Deliver consecutive dictations in recording order and offer the finished text when the field changes.
- Isolate call capture and conversion by session, recover usable speech after microphone loss, mix media tracks when available, and handle unsupported decoders without terminating the application.
- Preserve personal files when repairing speech models, recover abandoned downloads, and protect audio attachments and personal history across interrupted writes or unavailable keys.
- Defer unattended restarts during recording and other active work, honor manual update selection before staging, and surface download, permission and shortcut errors.
- Build and verify the arm64 application on pull requests and main pushes. Replace a fixed build destination only after the new bundle passes signing checks.

- List GigaAM v4 (Russian and English) and GigaAM Multilingual v2 (21 languages) once each in Settings. Keyboop installs their weights separately and selects the CPU or Core ML package for the Mac. Existing installations continue to work. Choosing **Update** on an older package checks its replacement before removing the previous copy.
- Add stateful 640 ms streaming for both GigaAM models. Each packet reuses the encoder and decoder state, and releasing the dictation key flushes the final words. Multilingual v2 can reuse a prepared local package or build one from the official weights on Apple Silicon.
- Add a Russian + English language hint to GigaAM Multilingual v2 for mixed-language dictation, file imports and calls.
- Choose live dictation from the loaded model's capabilities. Full-context models retain completed phrases and update only the open phrase. On release they recover any final microphone samples and reuse the recognized prefix.
- Keep quiet dictation when a short phrase is followed by a long pause.
- Offer to download a catalogued speech model again when its local file is empty or truncated.
- Insert the transcript before encoding its optional audio attachment. The recording appears on its history entry once encoding and encryption finish.
- Reduce repeated recognition of overlapping audio in GigaAM live previews while preserving the first draft and the final transcript.
- Use agreement between the bundled Russian word-frequency lists to rank competing completions and suppress ambiguous suggestions.
- Exclude time spent waiting behind other speech jobs from the dictation timeout. Active recognition and post-processing still have a time limit.
- Keep the starting speech model and language for every chunk of a file import or call, including recovery after a restart. Skip waveform generation when importing without an audio attachment.
- Let users recover the readable segments of a damaged call, see which segments are missing, and retry the original recording to complete the same history entry.

- Preserve audio at file boundaries, distinguish incomplete recognition, and recover interrupted calls using a stable session identifier.
- Validate the target before deferred text insertion, release hold-to-talk when the input hook loses state, and preserve unrelated Caps Lock mappings.
- Confirm bulk history deletion, retry pending clip cleanup after restarting, and preserve unreadable snippet data for recovery.
- Move glossary exchange off the main thread, retry revocation of shared personal vocabulary, and protect numbers and negations in proofreading.
- Store external transcription post-processing credentials in Keychain, require HTTPS for remote endpoints, and keep the original transcript when a server signals truncation.
- Build the language picker from the selected ASR model. Keep private Chrome domains out of extension session storage and reject stale tab reports.
- Verify native dependency versions and include their notices in packaged builds. Development installs use a separate app path and roll back on failure. Release builds can select their own Sparkle feed and public key.

## 0.6.11 — Keyboop, local build — 2026-12-18

- Панель скрывается без анимации. В случае временного сбоя при чтении поля или позиции курсора Keyboop один раз повторяет проверку.
- Словарное или личное дополнение из одной буквы ждёт короткой паузы перед показом. Если уже набран пробел, поиск следующего слова начинается без этой паузы.
- В Hybrid Qwen3 0.6B учитывает разницу вероятностей первых двух вариантов при проверке просьб, отправки документов и договорённостей. Остальные профили сохраняют свои пороги.

## 0.6.10 — Keyboop, local build — 2026-12-18

- При автоматическом вводе словари и морфология загружаются в фоне до первого запроса.
- Пробел запускает отдельный поиск следующего слова через 65 мс вместо 120 мс, даже когда поиск дополнения предыдущего слова ещё идёт.
- В Hybrid менее уверенные варианты Qwen3 0.6B учитываются только при точном совпадении с частотным сочетанием в русском словаре и достаточном контексте.

## 0.6.9 — Keyboop, local build — 2026-12-18

- Keep next-word learning specific to the available two-word context. Let repeated, unambiguous pairs stand on their own in Hybrid without resetting existing history.
- Check a single Russian suggestion from Qwen3 0.6B against verb forms, case and vocabulary for requests and sending documents. Keep the usual checks on competing suggestions and timing.

## 0.6.8 — Keyboop, local build — 2026-12-18

- Preserve trailing punctuation during automatic SAGE corrections while typing. Keep internal corrections and explicit proofreading.
- Keep an approved first word available for Tab when the model has low confidence in a longer continuation.
- Prime short Russian next-word prompts for the built-in Qwen3 0.6B in Hybrid. Keep existing confidence thresholds and completion grammar.

## 0.6.7 — Keyboop, local build — 2026-12-18

- Let the bundled Qwen3 0.6B model wake on demand after a 15-second memory warning cooldown. Keep critical pressure protection.
- Prevent automatic SAGE edits from interrupting pending or visible predictions.
- Retry a pending automatic suggestion once after startup if the field, text and model are unchanged.
- Allow a two-letter Russian ending backed by both frequency dictionaries at the start of a line even if macOS accepts the prefix as a complete word.

## 0.6.6 — Keyboop, local build — 2026-12-18

- Wake the managed prediction server on uncertain Russian input after idle unload. Retain server identity and generation checks.
- Consider corroborated two-letter endings at the start of a line and use context to resolve competing word forms.
- Rank supporting Qwen3 0.6B evidence alongside next-word dictionary candidates.
- Use a caret-adjacent bubble when an inline word does not fit.

## 0.6.5 — Keyboop, local build — 2026-12-18

- Choose the Russian prediction algorithm in Models in the standard local Keyboop app. Keep the existing app identity, model library and dictionary.
- Support an opt-in local build that selects Hybrid and Qwen3 0.6B Base once for an enabled managed model. Later selections persist.
- Include the first-launch exception store fix from 0.6.4.

## 0.6.4 — Keyboop Pilot, local preview — 2026-12-18

- Fix a crash when starting the input engine after macOS grants Accessibility access. First-launch exceptions are saved before the engine starts observing preference changes.

## 0.6.3 — Keyboop Pilot, local preview — 2026-12-18

- Choose Hybrid for Russian typing in Models. Hybrid uses weighted dictionary completion and ranks next-word suggestions by context.
- Compare Qwen3 0.6B and 1.7B. Suggestion usage separates measurement periods when the model or algorithm changes.
- Keep pilot settings, prediction history, dictionary, model files and usage data separate from the main installation. The pilot uses its own app name and has no release feed.

## 0.6.2 — 2026-11-22

- Sync predictive typing glossaries and five preferences through a user-selected shared folder. Concurrent word additions merge, and deletions propagate across Macs.
- Opt in separately on each Mac to exchange learned words and short contexts.
- Keep matching predictions during fast typing and prepare the next word. See actual acceptance, undo, saved keystrokes and latency by language and build.

## 0.6.1 — 2026-11-21

### Added

- Built-in llama.cpp for dictation post-processing with downloadable Qwen2.5 Instruct models. Apple Intelligence and custom OpenAI-compatible servers remain available.
- Gemma 4 E2B IT as the default model for built-in dictation post-processing, with Russian presets for proofreading, formal writing, and lists.
- Import single-file GGUF models from either settings section. Typing and dictation can select the same installed model and share one copy of its weights.

### Changed

- Updated Russian and English descriptions for typography, snippet expansion keys, proofreading, and dictation providers.
- Documented when a custom post-processing server receives a transcript in the Privacy settings.

### Fixed

- Aligned card content, controls, and model links in Typography, Snippets, Predictive Input, and dictation proofreading. The prediction preview uses the full card width.
- SAGE restores the caret after typing corrections, including when the editor selects more text than requested. Proofreading now starts after a 450 ms pause.

## 0.6.0 — 2026-11-19

### Added

- Local Russian dictation proofreading with SAGE Distilled 95M for spelling, punctuation and grammar.
- A Models settings section for enabling features and selecting, downloading and removing Keyboop-managed speech, completion and proofreading models.
- Russian and English typing suggestions with configurable Tab acceptance, a glossary and an opt-in local typing history.
- An opt-in pilot for single-word suggestions inside a sentence using llama.cpp infill. The bundled Qwen models currently fail the quality check for this mode.

### Changed

- Adopted separate OpenCorpora and wordfreq data for Russian word completion. Calibrated the Qwen3-0.6B completion and next-word thresholds.
- Added fresh-path development builds and read-only bundle validation.

### Fixed

- Voice history commits encrypted changes before updating its list or deleting associated audio. Dictation, audio import and call recording report failed saves.
- Inline suggestions revalidate the active field, caret and text before insertion.

### Removed

- Clipboard monitoring, Paste Queue and standalone Paste Plain. Legacy clipboard entries remain encrypted and exportable as `.kbclip`.
- Manual layout conversion, translation, case change and typography commands for selected text. SAGE proofreading keeps its own explicit selection command.

[Prediction benchmarks](Tests/PredictionEval/README.md) · [Clipboard migration](docs/migrations/clipboard-transfer.md)
