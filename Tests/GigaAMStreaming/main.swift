import Foundation

enum VoiceController {
    static let modelsDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
}
enum VoiceDictionary {
    static let shared = VoiceDictionaryStub()
    struct VoiceDictionaryStub { func recognitionHint() -> String? { nil } }
}
func kbLog(_ message: String) { print(message) }

let modelID = "gigaam-v4-e2e-rnnt-stream-640ms"
let model = ModelDownloader.model(id: modelID)!
let path = ModelDownloader.resolvedModelPath(for: modelID)
precondition(!path.isEmpty && ModelDownloader.shared.isInstalled(modelID))
let engine = TranscribeBridge(modelPath: path, model: model, forceCPU: true)!
precondition(engine.supportsStreaming && engine.backend == "stream-onnx-cpu")

// Fewer than one acoustic frame: the backend succeeds with no tokens. The
// phrase assembler may retry this with context, while a standalone job stays strict.
let subframe = [Float](repeating: 0.1, count: 319)
precondition(engine.transcribe(samples: subframe, language: "auto", allowEmptyPhrase: true) == "")
precondition(engine.transcribe(samples: subframe, language: "auto") == nil)
engine.requestAbort()
precondition(engine.transcribe(samples: subframe, language: "auto", allowEmptyPhrase: true) == nil)
engine.clearAbort()

let pcm = (0..<47_019).map { Float(sin(Double($0) * 0.1)) }
let reference = engine.transcribe(samples: pcm, language: "auto")!
precondition(!reference.isEmpty && engine.beginStream(language: "auto"))
var partial = ""
let cut = 23_471
for start in stride(from: 0, to: cut, by: 319) {
    let update = engine.feedStream(samples: Array(pcm[start..<min(start + 319, cut)]))!
    if update.changed {
        precondition(update.text.hasPrefix(partial))
        partial = update.text
    }
}
precondition(!partial.isEmpty)
let final = VoiceStreamFinalizer.finish(recording: pcm, acknowledged: cut,
    feed: { engine.feedStream(samples: $0) != nil }, finalize: engine.finalizeStream)
precondition(final == reference)
precondition(engine.beginStream(language: "auto"))
engine.requestAbort()
precondition(engine.feedStream(samples: pcm) == nil && engine.finalizeStream() == nil)
engine.clearAbort()
precondition(engine.transcribePreview(samples: pcm, language: "auto") == reference)
print("PASS installed stream through TranscribeBridge, incremental partials, complete tail, cancellation and fresh batch retry")

let multilingualID = "gigaam-multilingual-v2-e2e-rnnt-stream-640ms"
let multilingualModel = ModelDownloader.model(id: multilingualID)!
let multilingualPath = ModelDownloader.resolvedModelPath(for: multilingualID)
precondition(!multilingualPath.isEmpty && ModelDownloader.shared.isInstalled(multilingualID))
let multilingual = TranscribeBridge(modelPath: multilingualPath, model: multilingualModel, forceCPU: true)!
precondition(multilingual.supportsStreaming && multilingual.backend == "stream-onnx-cpu")

let utterance = [Float](repeating: 0, count: 11_200)
let examples = [
    ("auto", "В проекте Keyboop, добавили живой текст. Концовк", "а!"),
    ("ru-en", "We собрали test-suite, а слово сохранили. Keybo", "op!"),
]
for (language, prefix, ending) in examples + [examples[0]] {
    let expected = prefix + ending
    precondition(multilingual.transcribe(samples: utterance, language: language) == expected)
    precondition(multilingual.beginStream(language: language))
    let warmup = multilingual.feedStream(samples: Array(utterance.prefix(10_399)))!
    precondition(!warmup.changed && warmup.text.isEmpty)
    let first = multilingual.feedStream(samples: [0])!
    precondition(first.changed && first.text == prefix)
    let pending = multilingual.feedStream(samples: [0])!
    precondition(!pending.changed && pending.text.isEmpty)
    // The last 799 samples were held by the recorder when the user released the hotkey.
    let final = VoiceStreamFinalizer.finish(recording: utterance, acknowledged: 10_401,
        feed: { multilingual.feedStream(samples: $0) != nil }, finalize: multilingual.finalizeStream)
    precondition(final == expected, "lost final subword or punctuation for \(language)")
}

// The HUD receives cumulative text on the next live update, with the previous
// unfinished word completed in place and its punctuation formatted exactly once.
precondition(multilingual.beginStream(language: "ru-en"))
let firstUpdate = multilingual.feedStream(samples: [Float](repeating: 0, count: 10_400))!
precondition(firstUpdate.changed && firstUpdate.text == examples[1].1)
let secondUpdate = multilingual.feedStream(samples: [Float](repeating: 0, count: 10_240))!
let extended = examples[1].1 + examples[1].2 + " Затем мы повторили проверку ещё раз."
precondition(secondUpdate.changed && secondUpdate.text == extended)
precondition(multilingual.finalizeStream() == extended)

precondition(multilingual.beginStream(language: "ru-en"))
precondition(multilingual.feedStream(samples: utterance)?.changed == true)
multilingual.requestAbort()
precondition(multilingual.finalizeStream() == nil)
multilingual.clearAbort()
precondition(multilingual.transcribePreview(samples: utterance, language: "auto") == examples[0].1 + examples[0].2)
print("PASS installed Multilingual v2 CPU, language-conditioned formatted live text, word endings after release, and reset")
