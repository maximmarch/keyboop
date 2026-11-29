import Foundation
import Security

enum VoiceController {
    static let modelsDir = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("models", isDirectory: true)
}
func kbLog(_ message: String) {}

let key = "voicePostProcessAPIKey"
let suite = "ru.keyboop.fixture." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
defaults.set("fixture", forKey: key)
var saved: String?
var writable = false
func makeStore() -> PostProcessCredential {
    PostProcessCredential(defaults: defaults, read: { (saved == nil ? errSecItemNotFound : errSecSuccess, saved) },
                          write: { value in
                              guard writable else { return errSecInteractionNotAllowed }
                              saved = value.isEmpty ? nil : value
                              return errSecSuccess
                          })
}
precondition(makeStore().value() == "fixture" && defaults.string(forKey: key) == "fixture")
writable = true
precondition(makeStore().value() == "fixture" && saved == "fixture" && defaults.object(forKey: key) == nil)
writable = false
precondition(!makeStore().save("replacement") && saved == "fixture")
writable = true
precondition(makeStore().save("") && saved == nil)

typealias Policy = PostProcessResponsePolicy
for address in ["https://example.org/v1", "http://localhost:11434/v1", "http://[::1]:11434/v1"] {
    precondition(Policy.makeChatCompletionsURL(from: address)?.path.hasSuffix("/chat/completions") == true)
}
for address in ["http://example.org", "http://localhost.example.org", "https://user@example.org", "file:///tmp/model"] {
    precondition(Policy.makeChatCompletionsURL(from: address) == nil)
}
func response(_ reason: String?, content: String = "fixture") throws -> Data {
    var choice: [String: Any] = ["message": ["content": content]]
    if let reason { choice["finish_reason"] = reason }
    return try JSONSerialization.data(withJSONObject: ["choices": [choice]])
}
for managed in [true, false] {
    for reason in ["length", "content_filter", "tool_calls"] {
        let data = try response(reason)
        precondition(Policy.content(in: data, managed: managed) == nil)
    }
    let stopped = try response("stop")
    let empty = try response("stop", content: " ")
    let legacy = try response(nil)
    precondition(Policy.content(in: stopped, managed: managed) == "fixture")
    precondition(Policy.content(in: empty, managed: managed) == nil)
    precondition(Policy.content(in: legacy, managed: managed) == (managed ? nil : "fixture"))
}
let catalogURL = URL(fileURLWithPath: "Sources/Keyboop/Resources/models-catalog.json")
let data = try Data(contentsOf: catalogURL)
var root = try JSONSerialization.jsonObject(with: data) as! [String: Any]
let models = root["models"] as! [[String: Any]]
var entry = models.first(where: { $0["id"] as? String == ModelDownloader.defaultModelId })!
let originalID = entry["id"] as! String
for id in [originalID, "../fixture", "path/name", "%2F", ""] {
    entry["id"] = id
    root["models"] = [entry]
    let fixture = try JSONSerialization.data(withJSONObject: root)
    precondition(ModelDownloader.decodeRussianASRModels(from: fixture)?.count == (id == originalID ? 1 : 0))
}
let outside = VoiceController.modelsDir.deletingLastPathComponent().appendingPathComponent("untouched")
try Data("fixture".utf8).write(to: outside)
try FileManager.default.createSymbolicLink(at: VoiceController.modelsDir.appendingPathComponent("link.gguf"), withDestinationURL: outside)
precondition(!ModelDownloader.shared.isInstalled("link"))
precondition(ModelDownloader.resolvedModelPath(for: "../untouched").isEmpty)
let codes = ModelDownloader.languageChoices(for: "gigaam-multilingual-v2-e2e-rnnt")
precondition(codes.count == 22 && codes.contains("fr") && codes.contains("kk"))
precondition(ModelDownloader.languageHint("fr", for: "gigaam-v4-e2e-rnnt") == "auto")
print("Model paths, language choices, credential migration, transport and response checks passed.")
