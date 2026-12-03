import Foundation
import CryptoKit

// The state-machine suite runs as a separate executable without the AppKit app or a network.
// Its child provides the normal early-exit failure instead of loading weights.
if CommandLine.arguments.dropFirst().first == "--prediction-server-supervisor" { exit(1) }

enum L10n { static func t(_ key: String) -> String { key } }
enum ModelDownloader {
    static func sha256(ofFileAt url: URL) -> String? {
        (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
}

let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temp) }
let suite = "KeyboopTests." + UUID().uuidString
let defaults = UserDefaults(suiteName: suite)!
defer { defaults.removePersistentDomain(forName: suite) }
let manager = PredictionRuntime(defaults: defaults, directory: temp)
precondition(!manager.usesExternalServer && !manager.hasSelectedModel)
precondition(manager.selectedModelID == "qwen3-0.6b-base")
precondition(manager.connection() == nil)
manager.setEnabled(true)
precondition(manager.statusText.hasSuffix("missing") && manager.connection() == nil)
manager.usesExternalServer = true
precondition(manager.connection()?.baseURL.absoluteString == "http://127.0.0.1:18181")
manager.setEnabled(false)
precondition(manager.connection() == nil)
manager.usesExternalServer = false
let second = PredictionRuntime.models[1]
manager.selectedModelID = second.id
precondition(manager.selectedModelID == second.id)
precondition(manager.statusText.hasSuffix("disabled"))
let url = temp.appendingPathComponent(second.filename)
precondition(FileManager.default.createFile(atPath: url.path, contents: nil))
let file = try FileHandle(forWritingTo: url)
try file.truncate(atOffset: UInt64(second.bytes))
try file.close()
precondition(manager.hasSelectedModel)
manager.setEnabled(true)
let timeout = Date().addingTimeInterval(5)
while manager.statusText.contains("starting") && Date() < timeout {
    try await Task.sleep(nanoseconds: 50_000_000)
}
precondition(manager.connection() == nil)
precondition(["startFailed", "exited", "serverMissing"].contains(where: manager.statusText.contains))
manager.deleteSelected()
precondition(!manager.hasSelectedModel && manager.statusText.hasSuffix("missing"))
manager.shutdown()
precondition(manager.connection() == nil)

defaults.set(true, forKey: "predictiveLocalModelEnabled")
let reopened = PredictionRuntime(defaults: defaults, directory: temp)
precondition(!reopened.usesExternalServer && reopened.selectedModelID == second.id)
defaults.set("retired-model", forKey: "predictionModelID")
let fallback = PredictionRuntime(defaults: defaults, directory: temp)
precondition(!fallback.usesExternalServer && fallback.selectedModelID == "qwen3-0.6b-base")
defaults.set(second.id, forKey: "predictionModelID")

// Previously enabled users keep the external backend, without starting a second llama process.
defaults.removeObject(forKey: "predictionExternalServer")
let migrated = PredictionRuntime(defaults: defaults, directory: temp)
migrated.setEnabled(true)
precondition(migrated.usesExternalServer && migrated.selectedModelID == second.id)
precondition(migrated.connection()?.apiKey == nil)
migrated.shutdown()

// The same pipe EOF happens when the GUI is killed. The supervisor must reap only its owned child.
let pipe = Pipe()
let child = Process()
child.executableURL = URL(fileURLWithPath: "/bin/sleep")
child.arguments = ["8"]
DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(100)) {
    try? pipe.fileHandleForWriting.close()
}
let start = ProcessInfo.processInfo.systemUptime
let exitStatus = try PredictionRuntime.supervise(child, owner: pipe.fileHandleForReading)
precondition(exitStatus != 0 && !child.isRunning && ProcessInfo.processInfo.systemUptime - start < 4)
print("Prediction runtime: model defaults, saved selection, migration, startup failure, deletion, shutdown and parent-pipe ownership passed")


let rightNeighbors = Set(["plan", "details"])
precondition(PredictionRuntime.infillProbeVerdict(.finished("Plan"), expected: rightNeighbors) == .ready)
precondition(PredictionRuntime.infillProbeVerdict(.finished("tomorrow"), expected: rightNeighbors) == .unsuitable)
precondition(PredictionRuntime.infillProbeVerdict(.finished(nil), expected: rightNeighbors) == .unsuitable)
precondition(PredictionRuntime.infillProbeVerdict(.failed("prediction.unavailable"), expected: rightNeighbors) == .unavailable)
migrated.setInfillEnabled(true)
precondition(migrated.infillConnection() == nil && migrated.infillStatus == .unavailable)
print("Infill requires the bundled runner and a passing quality probe")

let dictation = PredictionRuntime(purpose: .dictation, defaults: defaults, directory: temp)
let chatModels = PredictionRuntime.dictationModels
precondition(dictation.selectedModelID == "gemma-4-e2b-it" && dictation.statusText.hasSuffix("missing"))
let wrongFile = temp.appendingPathComponent("wrong.gguf")
try Data("invalid weights".utf8).write(to: wrongFile)
dictation.importModel(from: wrongFile)
let importDeadline = Date().addingTimeInterval(3)
while dictation.isImporting && Date() < importDeadline {
    try await Task.sleep(for: .milliseconds(20))
}
precondition(!dictation.isImporting && dictation.statusText.hasSuffix("invalidGGUF"))
precondition(dictation.installedModelIDs.isEmpty && FileManager.default.fileExists(atPath: wrongFile.path))
dictation.usesExternalServer = true
precondition(!dictation.usesExternalServer)
dictation.selectedModelID = second.id
precondition(dictation.selectedModelID == chatModels[0].id)
dictation.selectedModelID = chatModels[1].id
precondition(defaults.string(forKey: "voicePostProcessModelID") == chatModels[1].id)
precondition(defaults.string(forKey: "predictionModelID") == second.id)
let missingConnection = try await dictation.waitForChatConnection()
precondition(missingConnection == nil)
let chatFile = temp.appendingPathComponent(chatModels[1].filename)
precondition(FileManager.default.createFile(atPath: chatFile.path, contents: nil))
let weights = try FileHandle(forWritingTo: chatFile)
try weights.truncate(atOffset: UInt64(chatModels[1].bytes))
try weights.close()
precondition(reopened.availableModels.contains { $0.id == chatModels[1].id })

let installedDictation = PredictionRuntime(purpose: .dictation, defaults: defaults, directory: temp)
precondition(installedDictation.selectedModelID == chatModels[1].id)
precondition(installedDictation.installedModelIDs == [chatModels[1].id])
precondition(installedDictation.statusText.hasSuffix("installed"))
let unavailableConnection = try await installedDictation.waitForChatConnection()
precondition(unavailableConnection == nil && installedDictation.statusText.hasSuffix("serverMissing"))
installedDictation.deleteSelected()
precondition(installedDictation.installedModelIDs.isEmpty && installedDictation.statusText.hasSuffix("missing"))
print("Dictation runtime: independent model selection, local-only routing, readiness and deletion passed")

let example = temp.appendingPathComponent("Example.gguf")
let rename = temp.appendingPathComponent("Same weights.gguf")
// Container metadata for catalog testing. Model loading is covered by the real-weight smoke test.
let header = Data([0x47, 0x47, 0x55, 0x46, 3, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1])
try header.write(to: example)
try header.write(to: rename)
func waitForImport(_ runtime: PredictionRuntime) async throws {
    let end = ContinuousClock.now + .seconds(3)
    while runtime.isImporting && ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(20))
    }
    precondition(!runtime.isImporting && runtime.hasSelectedModel, runtime.statusText)
}
reopened.importModel(from: example)
try await waitForImport(reopened)
let sharedID = reopened.selectedModelID
precondition(sharedID.hasPrefix("gguf-") && sharedID != second.id)
precondition(installedDictation.selectedModelID == chatModels[1].id)
precondition(installedDictation.availableModels.contains { $0.id == sharedID && $0.title == "Example" })
installedDictation.importModel(from: rename)
try await waitForImport(installedDictation)
precondition(installedDictation.selectedModelID == sharedID)
precondition(installedDictation.availableModels.filter { $0.repository == nil }.count == 1)
let restored = PredictionRuntime(purpose: .dictation, defaults: defaults, directory: temp)
precondition(restored.selectedModelID == sharedID && restored.hasSelectedModel)
let managedFile = temp.appendingPathComponent("custom-models").appendingPathComponent(sharedID)
    .appendingPathComponent("Example.gguf")
let sidecar = managedFile.deletingLastPathComponent().appendingPathComponent("notes.txt")
try Data("saved".utf8).write(to: sidecar)
for corrupted in [Data(header.dropLast()) + Data([8]), Data([0])] {
    try corrupted.write(to: managedFile)
    let repair = PredictionRuntime(purpose: .dictation, defaults: defaults, directory: temp)
    repair.importModel(from: rename)
    try await waitForImport(repair)
    let repairedData = try Data(contentsOf: managedFile)
    let savedNotes = try Data(contentsOf: sidecar)
    precondition(repairedData == header && savedNotes == Data("saved".utf8) && repair.selectedModelID == sharedID)
}
restored.deleteSelected()
precondition(reopened.availableModels.allSatisfy { $0.id != sharedID })
precondition(reopened.selectedModelID == PredictionRuntime.models[0].id)
precondition(restored.selectedModelID == chatModels[0].id)
precondition(FileManager.default.fileExists(atPath: example.path) && FileManager.default.fileExists(atPath: rename.path))
print("Custom model import: shared catalog, deduplication, saved selection and deletion passed")
