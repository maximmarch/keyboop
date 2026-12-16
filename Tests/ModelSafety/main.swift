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
let oldServer = "https://one.example/v1"
let newServer = "https://two.example/v1"
defaults.set(oldServer, forKey: "voicePostProcessBaseURL")
var keys = [String: String]()
var writable = false
func makeStore() -> PostProcessCredential {
    PostProcessCredential(defaults: defaults, read: { account in
        (keys[account] == nil ? errSecItemNotFound : errSecSuccess, keys[account])
    }, write: { account, value in
        guard writable else { return errSecInteractionNotAllowed }
        keys[account] = value.isEmpty ? nil : value
        return errSecSuccess
    })
}
precondition(makeStore().value(for: oldServer) == "fixture" && defaults.string(forKey: key) == "fixture")
defaults.set(newServer, forKey: "voicePostProcessBaseURL")
precondition(makeStore().value(for: newServer).isEmpty)
keys["external-server"] = "previous-keychain"
writable = true
precondition(makeStore().value(for: oldServer) == "previous-keychain")
precondition(keys["external-server"] == nil && defaults.object(forKey: key) == nil)
let sameServer = "https://ONE.example:443/other/path"
precondition(makeStore().value(for: sameServer) == "previous-keychain")
precondition(makeStore().value(for: "https://one.example:8443/v1").isEmpty)
precondition(makeStore().save("second-key", for: newServer))
writable = false
precondition(!makeStore().save("replacement", for: oldServer))
writable = true
precondition(makeStore().save("", for: sameServer) && makeStore().value(for: oldServer).isEmpty)
precondition(makeStore().value(for: newServer) == "second-key")
precondition(!makeStore().save("key", for: "http://insecure.test/v1"))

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

let directory = VoiceController.modelsDir
func checkInstalled(_ id: String, at url: URL?) {
    precondition(ModelDownloader.shared.isInstalled(id) == (url != nil))
    precondition(ModelDownloader.resolvedModelPath(for: id) == (url?.resolvingSymlinksInPath().path ?? ""))
}

// Use sparse files to exercise the exact shipped GGUF size without downloading weights.
func setSize(_ size: Int64, at url: URL) throws {
    if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.truncate(atOffset: UInt64(size))
}
let v3 = ModelDownloader.model(id: ModelDownloader.defaultModelId)!
let canonical = directory.appendingPathComponent(v3.filename)
let basename = canonical.deletingPathExtension().lastPathComponent
let legacyWhisper = directory.appendingPathComponent("ggml-small.bin")
checkInstalled(v3.id, at: nil)
let wrongFormat = directory.appendingPathComponent("ggml-\(v3.id).bin")
try Data([1]).write(to: wrongFormat)
checkInstalled(v3.id, at: nil)
func words(_ values: [UInt32]) -> Data {
    var data = Data()
    for value in values { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    return data
}
let legacyMagic = UInt32(0x67676d6c)
let emptyParameters = words([legacyMagic] + Array(repeating: 0, count: 11))
try Data(repeating: 1, count: 48).write(to: legacyWhisper)
checkInstalled("small", at: nil)
try emptyParameters.write(to: legacyWhisper)
checkInstalled("small", at: nil)
precondition(ModelDownloader.firstInstalledModelId() == nil)
// whisper.cpp small model parameters followed by its mel dimensions, filter bank,
// one vocabulary entry and one float tensor for the header-level discovery checks.
let legacyHeader = words([legacyMagic, 51865, 1500, 768, 12, 12, 448, 768, 12, 12, 80, 1, 80, 201])
try legacyHeader.write(to: legacyWhisper)
checkInstalled("small", at: nil)
var legacyFixture = legacyHeader + Data(repeating: 0, count: 80 * 201 * 4)
try (legacyFixture + Data(repeating: 0, count: 20)).write(to: legacyWhisper)
checkInstalled("small", at: nil)
legacyFixture.append(words([1, 1]) + Data("x".utf8))
legacyFixture.append(words([1, 1, 0, 1]) + Data("w".utf8) + words([0]))
try legacyFixture.write(to: wrongFormat)
checkInstalled(v3.id, at: nil)
try legacyFixture.write(to: legacyWhisper)
checkInstalled("small", at: legacyWhisper)

let custom = directory.appendingPathComponent("custom.gguf")
let ggufMagic = Data("GGUF".utf8)
let ggufHeader = ggufMagic + words([3, 1, 0, 1, 0])
let ggufV1 = ggufMagic + words([1, 1, 0, 0, 0]) + Data(repeating: 0, count: 64)
let ggufV4 = ggufMagic + words([4, 1, 0, 0, 0]) + Data(repeating: 0, count: 64)
let ggufV2Truncated = ggufMagic + words([2, 1, 0, 1, 0])
let ggufZeroTensors = ggufMagic + words([3, 0, 0, 0, 0]) + Data(repeating: 0, count: 48)
let safetensorsPayload = Data("{\"format\":\"safetensors\"}".utf8) + Data(repeating: 0, count: 64)
let invalidCustomGGUFs: [Data] = [
    Data([1]), Data(repeating: 0, count: 80), ggufHeader,
    ggufV1, ggufV4, ggufV2Truncated, ggufZeroTensors, safetensorsPayload
]
for invalid in invalidCustomGGUFs {
    try invalid.write(to: custom)
    checkInstalled("custom", at: nil)
}
// GGUF v3 with one string metadata field and one scalar float tensor.
let metadataKey = Data("general.architecture".utf8)
var gguf = ggufHeader + words([UInt32(metadataKey.count), 0]) + metadataKey
gguf.append(words([8, 7, 0]) + Data("whisper".utf8))
gguf.append(words([1, 0]) + Data("w".utf8) + words([1, 1, 0, 0, 0, 0]))
gguf.append(Data(repeating: 0, count: (32 - gguf.count % 32) % 32 + 4))
try gguf.write(to: custom)
checkInstalled("custom", at: custom)
for size in [0, 128, v3.sizeBytes - 1, v3.sizeBytes + 1] {
    try setSize(size, at: canonical)
    checkInstalled(v3.id, at: nil)
    checkInstalled(basename, at: nil)
    precondition(ModelDownloader.firstInstalledModelId() == "small")
}
try setSize(v3.sizeBytes, at: canonical)
checkInstalled(v3.id, at: canonical)
checkInstalled(basename, at: canonical)
precondition(ModelDownloader.firstInstalledModelId() == v3.id)

let alternate = directory.appendingPathComponent("\(v3.id).gguf")
try FileManager.default.moveItem(at: canonical, to: alternate)
checkInstalled(v3.id, at: alternate)
try setSize(0, at: alternate)
checkInstalled(v3.id, at: nil)
try setSize(0, at: legacyWhisper)
checkInstalled("small", at: nil)
precondition(ModelDownloader.firstInstalledModelId() == nil)
try setSize(v3.sizeBytes, at: outside)
try FileManager.default.createSymbolicLink(at: canonical, withDestinationURL: outside)
checkInstalled(v3.id, at: nil)
precondition(ModelDownloader.firstInstalledModelId() == nil)

// A refreshed catalog can name "tiny.gguf"; its basename must observe the catalog size
// in both explicit selection and legacy fallback, even when the catalog ID differs.
var aliasEntry = models.first(where: { $0["id"] as? String == originalID })!
let quant = aliasEntry["quant"] as! String
var files = aliasEntry["files"] as! [String: [String: Any]]
files[quant]!["filename"] = "tiny.gguf"
aliasEntry["files"] = files
root["models"] = [aliasEntry]
try JSONSerialization.data(withJSONObject: root).write(to: ModelDownloader.cachedCatalogURL)
ModelDownloader.invalidateCatalogCache()
let alias = directory.appendingPathComponent("tiny.gguf")
try Data([1]).write(to: alias)
checkInstalled("tiny", at: nil)
precondition(ModelDownloader.firstInstalledModelId() == nil)

try data.write(to: ModelDownloader.cachedCatalogURL)
ModelDownloader.invalidateCatalogCache()
let multilingualID = "gigaam-multilingual-v2-e2e-rnnt"
for modelID in [multilingualID] + (ModelDownloader.supportsGigaAMCoreML ? [multilingualID + "-coreml"] : []) {
    let model = ModelDownloader.model(id: modelID)!
    let choices = ModelDownloader.languageChoices(for: modelID)
    precondition(choices == ["auto", "ru-en"] + model.languages && model.languages.count == 21)
    precondition(ModelDownloader.languageHint("ru-en", for: modelID) == "ru-en")
    precondition(model.gigaAMLanguageMask(for: "ru-en") == 6)
    precondition(model.gigaAMLanguageMask(for: "auto") == 1)
    precondition(model.gigaAMLanguageMask(for: "unknown") == 1)
    precondition(model.gigaAMLanguageMask(for: "ru-RU") == 2)
    precondition(model.gigaAMLanguageMask(for: "EN_us") == 4)
    for (index, language) in model.languages.enumerated() {
        precondition(model.gigaAMLanguageMask(for: language) == UInt32(1) << (index + 1))
    }
}
let streamID = "gigaam-v4-e2e-rnnt-stream-640ms"
for kind in [ModelDownloader.PreparedStream.onnx, .coreML] where kind.supported {
    let id = multilingualID + "-stream-640ms" + (kind == .coreML ? "-coreml" : "")
    let model = ModelDownloader.model(id: id)!
    precondition(model.isGigaAMStream && model.capabilities.streaming && model.artifacts.isEmpty)
    precondition(model.gigaAMLanguageMask(for: "ru-en") == 6)
    precondition(ModelDownloader.languageChoices(for: id) == ["auto", "ru-en"] + model.languages)
    let root = directory.appendingPathComponent(id)
    let paths = kind.paths(in: root)
    var files = [paths.frontend, paths.decoder, paths.joint, paths.tokenizer]
    files += kind == .onnx ? [paths.encoder] :
        ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin"]
        .map { paths.encoder.appendingPathComponent($0) }
    for path in files {
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try setSize(64, at: path)
    }
    checkInstalled(id, at: nil)
    try kind.recordInstallation(in: root)
    checkInstalled(id, at: root)
    try setSize(63, at: paths.joint)
    checkInstalled(id, at: nil)
    try FileManager.default.removeItem(at: paths.joint)
    try FileManager.default.createSymbolicLink(at: paths.joint, withDestinationURL: paths.frontend)
    checkInstalled(id, at: nil)
    precondition((try? kind.recordInstallation(in: root)) == nil)
}
for id in [streamID] + (ModelDownloader.supportsGigaAMCoreML ? [streamID + "-coreml"] : []) {
    let model = ModelDownloader.model(id: id)!
    precondition(model.capabilities.streaming && ModelDownloader.languageChoices(for: id) == ["auto"])
    precondition(model.installedStreamingFiles(in: directory) == nil)
    let root = directory.appendingPathComponent(id)
    for asset in model.artifacts {
        let path = root.appendingPathComponent(asset.installPath)
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        try setSize(asset.size, at: path)
        let urls = model.downloadURLs(for: asset)
        precondition(urls.count == 1 && urls[0].path.contains("/resolve/\(model.revision)/"))
    }
    checkInstalled(id, at: root)
    let paths = model.installedStreamingFiles(in: directory)!
    precondition(paths.encoder.pathExtension == (model.usesCoreML ? "mlpackage" : "onnx"))
    try setSize(0, at: paths.joint)
    checkInstalled(id, at: nil)
    precondition(model.installedStreamingFiles(in: directory) == nil)
}
for model in ModelDownloader.catalog where !model.supportsRussianEnglishHint {
    precondition(!ModelDownloader.languageChoices(for: model.id).contains("ru-en"))
    precondition(ModelDownloader.languageHint("ru-en", for: model.id) == "auto")
    precondition(model.gigaAMLanguageMask(for: "ru-en") == 1)
}
precondition(ModelDownloader.languageHint("ru-en", for: "legacy-unknown") == "auto")
precondition(ModelDownloader.languageHint("fr", for: "gigaam-v4-e2e-rnnt") == "auto")
precondition(VoiceRecognitionLanguage.effectiveCode(" RU-EN ") == "ru-en")
precondition(VoiceRecognitionLanguage.effectiveCode("en-US") == "en")
precondition(VoiceRecognitionLanguage.effectiveCode("auto") == nil)
// Mixed-mode cleanup removes universal hesitations and preserves words in both languages.
precondition(VoiceTextCleaner.removeFillerWords("готово uh send", languageHint: "ru-en") == "готово send")

// Keep the layout from an older release alongside the new streaming package.
// Discovery runs against the same directory as the model picker, with no network.
let migrationDirectory = directory.appendingPathComponent("catalog-fixtures", isDirectory: true)
try FileManager.default.createDirectory(at: migrationDirectory, withIntermediateDirectories: true)
func installCatalogFixture(_ model: ModelDownloader.Model) throws {
    let root = migrationDirectory.appendingPathComponent(model.filename)
    if let kind = model.preparedStream {
        let paths = kind.paths(in: root)
        var files = [paths.frontend, paths.decoder, paths.joint, paths.tokenizer]
        files += model.usesCoreML
            ? ["Manifest.json", "Data/com.apple.CoreML/model.mlmodel", "Data/com.apple.CoreML/weights/weight.bin"]
                .map { paths.encoder.appendingPathComponent($0) }
            : [paths.encoder]
        for file in files {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try setSize(64, at: file)
        }
        try kind.recordInstallation(in: root)
    } else {
        for file in model.artifacts {
            let path = root.appendingPathComponent(file.installPath)
            try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try setSize(file.size, at: path)
        }
    }
}
let familyIDs = ["gigaam-v4", "gigaam-multilingual-v2"]
let initialRows = ModelDownloader.catalogRows(selectedID: v3.id, in: migrationDirectory)
precondition(Set(initialRows.map(\.id)).count == initialRows.count)
precondition(initialRows.contains { $0.id == v3.id })
precondition(ModelDownloader.canonicalModelID(for: v3.id) == v3.id)
precondition(ModelDownloader.canonicalModelID(for: "gigaam-v4-custom") == "gigaam-v4-custom")
precondition(ModelDownloader.languageHint("ru-en", for: "gigaam-multilingual-v2") == "ru-en")
precondition(ModelDownloader.languageHint("ru-en", for: "gigaam-v4") == "auto")
for familyID in familyIDs {
    let full = ModelDownloader.model(id: familyID + "-e2e-rnnt")!
    func row(_ selection: String) -> ModelDownloader.CatalogRow {
        let rows = ModelDownloader.catalogRows(selectedID: selection, in: migrationDirectory)
        let entries = rows.filter { $0.id == familyID || $0.id.hasPrefix(familyID + "-") }
        precondition(entries.count == 1 && entries[0].id == familyID)
        return entries[0]
    }
    let empty = row(familyID)
    precondition(empty.recommended && empty.installed == nil && empty.model.id == empty.target.id && !empty.needsUpdate)
    precondition(ModelDownloader.canonicalModelID(for: full.id) == familyID)
    precondition(ModelDownloader.runtimeModel(for: familyID, in: migrationDirectory) == nil)
    try installCatalogFixture(full)
    let old = row(full.id)
    precondition(old.installed?.id == full.id && old.model.id == full.id)
    precondition(ModelDownloader.runtimeModel(for: full.id, in: migrationDirectory)?.id == full.id)
    precondition(ModelDownloader.runtimeModel(for: familyID, in: migrationDirectory)?.id == full.id)
    let cpuID = full.id + "-stream-640ms"
    guard let cpu = ModelDownloader.model(id: cpuID) else { continue }
    precondition(old.needsUpdate && old.target.isGigaAMStream)
    precondition(old.target.usesCoreML == ModelDownloader.supportsGigaAMCoreML)
    try installCatalogFixture(cpu)
    let withCPU = row(familyID)
    precondition(withCPU.installed?.id == cpuID && withCPU.target.id == cpuID && withCPU.needsUpdate)
    precondition(row(full.id).installed?.id == full.id && row(full.id).target.id == cpuID)
    precondition(row(full.id).sizeBytes == full.sizeBytes)
    precondition(ModelDownloader.runtimeModel(for: familyID, in: migrationDirectory)?.id == cpuID)
    // An existing recording keeps the exact physical model while the weights exist.
    precondition(ModelDownloader.runtimeModel(for: full.id, in: migrationDirectory)?.id == full.id)
    if let gpu = ModelDownloader.model(id: cpuID + "-coreml") {
        try installCatalogFixture(gpu)
        let both = row(familyID)
        precondition(both.installed?.id == gpu.id && both.target.id == gpu.id && both.needsUpdate)
        precondition(ModelDownloader.runtimeModel(for: cpuID, in: migrationDirectory)?.id == cpuID)
        try FileManager.default.removeItem(at: migrationDirectory.appendingPathComponent(gpu.filename))
    }
    try FileManager.default.removeItem(at: migrationDirectory.appendingPathComponent(full.filename))
    let current = row(familyID)
    precondition(current.installed?.id == cpuID && !current.needsUpdate)
    precondition(current.sizeBytes == (cpu.preparedStream == nil ? cpu.sizeBytes : 320))
    let revisions = ModelDownloader.catalog.filter {
        ModelDownloader.canonicalModelID(for: $0.id) == familyID
    }
    precondition(revisions.allSatisfy {
        $0.revision.count == 40 && $0.revision.allSatisfy { $0.isASCII && $0.isHexDigit }
    })
}
print("Model size, fallback, paths, language choices, credential migration, transport and response checks passed.")


// A catalog refresh keeps a compatible local installation even if its entry disappears upstream.
let previous = try Data(contentsOf: catalogURL)
try ModelDownloader.publishCatalog(previous)
let removedID = "nemotron-3.5-asr-streaming-0.6b"
let oldModel = ModelDownloader.model(id: removedID)!
let oldWeights = directory.appendingPathComponent(oldModel.filename)
try setSize(oldModel.sizeBytes, at: oldWeights)
var smaller = try JSONSerialization.jsonObject(with: previous) as! [String: Any]
// Same filename and size can also represent a replacement revision. The original receipt
// keeps recognition bound to the installed revision while the download row offers the new one.
var changed = smaller
var updatedModels = changed["models"] as! [[String: Any]]
let rowIndex = updatedModels.firstIndex { $0["id"] as? String == removedID }!
var filesByQuant = updatedModels[rowIndex]["files"] as! [String: [String: Any]]
filesByQuant[oldModel.quant]!["sha256"] = String(repeating: "a", count: 64)
updatedModels[rowIndex]["files"] = filesByQuant
changed["models"] = updatedModels
try ModelDownloader.publishCatalog(JSONSerialization.data(withJSONObject: changed))
let upgrade = ModelDownloader.catalogRows(selectedID: removedID).first { $0.id == removedID }!
precondition(upgrade.needsUpdate && upgrade.installed?.sha256 == oldModel.sha256 &&
             upgrade.target.sha256 != oldModel.sha256)
smaller["models"] = (smaller["models"] as! [[String: Any]]).filter { $0["id"] as? String != removedID }
try ModelDownloader.publishCatalog(JSONSerialization.data(withJSONObject: smaller))
precondition(ModelDownloader.resolvedModelPath(for: removedID) == oldWeights.path)
precondition(ModelDownloader.catalogRows(selectedID: removedID).contains { $0.id == removedID && $0.installed != nil })
var deletedOldModel: Bool?
ModelDownloader.shared.delete(removedID) { deletedOldModel = $0 }
let deadline = Date().addingTimeInterval(4)
while deletedOldModel == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
precondition(deletedOldModel == true && !FileManager.default.fileExists(atPath: oldWeights.path))
precondition(!ModelDownloader.catalog.contains { $0.id == removedID })
