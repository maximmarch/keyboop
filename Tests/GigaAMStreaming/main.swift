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
