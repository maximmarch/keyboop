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
func waitForTransfer(_ runtime: PredictionRuntime) async throws {
    let end = ContinuousClock.now + .seconds(3)
    while runtime.isImporting && ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(20))
    }
    precondition(!runtime.isImporting, "import timed out")
}
func waitForImport(_ runtime: PredictionRuntime) async throws {
    try await waitForTransfer(runtime)
    precondition(runtime.hasSelectedModel, runtime.statusText)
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
// A stale selection must not authorize deleting a new file at the same name.
let foreignWeights = Data(header.dropLast()) + Data([7])
let savedOriginal = temp.appendingPathComponent("original-weights")
try FileManager.default.moveItem(at: managedFile, to: savedOriginal)
try foreignWeights.write(to: managedFile, options: .atomic)
restored.deleteSelected()
precondition((try? Data(contentsOf: managedFile)) == foreignWeights, "Unrelated replacement was deleted")
precondition(!restored.availableModels.contains { $0.id == sharedID }, "A rescan adopted the replacement")
restored.importModel(from: example)
try await waitForTransfer(restored)
precondition((try? Data(contentsOf: managedFile)) == foreignWeights, "An import replaced unrelated weights")
try FileManager.default.moveItem(at: managedFile, to: temp.appendingPathComponent("external-weights"))
try FileManager.default.moveItem(at: savedOriginal, to: managedFile)
restored.importModel(from: example)
try await waitForImport(restored)
for corrupted in [Data(header.dropLast()) + Data([8]), Data([0])] {
    try corrupted.write(to: managedFile)
    let repair = PredictionRuntime(purpose: .dictation, defaults: defaults, directory: temp)
    repair.importModel(from: rename)
    try await waitForImport(repair)
    let repairedData = try Data(contentsOf: managedFile)
    let savedNotes = try Data(contentsOf: sidecar)
    precondition(repairedData == header && savedNotes == Data("saved".utf8) && repair.selectedModelID == sharedID)
}
let neighbor = managedFile.deletingLastPathComponent().appendingPathComponent("Other.gguf")
try foreignWeights.write(to: neighbor)
restored.deleteSelected()
precondition(!FileManager.default.fileExists(atPath: managedFile.path))
precondition((try? Data(contentsOf: sidecar)) == Data("saved".utf8), "Removing a model deleted a sidecar")
precondition((try? Data(contentsOf: neighbor)) == foreignWeights)
precondition(reopened.availableModels.allSatisfy { $0.id != sharedID }, "The catalog adopted a different GGUF as the deleted model")
precondition(reopened.selectedModelID == PredictionRuntime.models[0].id)
precondition(restored.selectedModelID == chatModels[0].id)
precondition(FileManager.default.fileExists(atPath: example.path) && FileManager.default.fileExists(atPath: rename.path))

// A new file with the deleted model's old name is not the imported file, either.
try foreignWeights.write(to: managedFile)
let reloaded = PredictionRuntime(purpose: .dictation, defaults: defaults, directory: temp)
precondition(!reloaded.availableModels.contains { $0.id == sharedID }, "deleted filename was reclaimed on reload")
reloaded.importModel(from: example)
try await waitForTransfer(reloaded)
precondition((try? Data(contentsOf: managedFile)) == foreignWeights, "reimport replaced new owner's file")
try FileManager.default.moveItem(at: managedFile, to: temp.appendingPathComponent("not-owned.gguf"))

// A folder replaced since selection must not redirect deletion outside the library.
restored.importModel(from: example)
try await waitForImport(restored)
precondition((try? Data(contentsOf: neighbor)) == foreignWeights, "Reimport replaced another GGUF")
let originalFolder = managedFile.deletingLastPathComponent()
let displaced = temp.appendingPathComponent("displaced")
try FileManager.default.moveItem(at: originalFolder, to: displaced)
try FileManager.default.createSymbolicLink(at: originalFolder, withDestinationURL: displaced)
restored.deleteSelected()
precondition((try? Data(contentsOf: displaced.appendingPathComponent("Example.gguf"))) == header)
precondition((try? Data(contentsOf: displaced.appendingPathComponent("notes.txt"))) == Data("saved".utf8))
print("Custom model import: shared catalog, deduplication, saved selection and deletion passed")

// Stage 3.1 model admission & runtime safety checks:
// Incomplete files, wrong SHA-256, incompatible formats, wrong architecture, start failures,
// and resource failures must never block typing or disturb the selected dictation model.
do {
    let safetyDir = temp.appendingPathComponent("stage3-safety", isDirectory: true)
    try FileManager.default.createDirectory(at: safetyDir, withIntermediateDirectories: true)
    let safetySuite = "KeyboopTests.Safety." + UUID().uuidString
    let safetyDefaults = UserDefaults(suiteName: safetySuite)!
    defer { safetyDefaults.removePersistentDomain(forName: safetySuite) }

    func ggufBytes(version: UInt32, tensors: UInt64, payload: Data = Data([1])) -> Data {
        var data = Data([0x47, 0x47, 0x55, 0x46])
        withUnsafeBytes(of: version.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: tensors.littleEndian) { data.append(contentsOf: $0) }
        let kvCount: UInt64 = 0
        withUnsafeBytes(of: kvCount.littleEndian) { data.append(contentsOf: $0) }
        data.append(payload)
        return data
    }

    func ggufWithArch(_ arch: String, version: UInt32 = 3) -> Data {
        var data = Data([0x47, 0x47, 0x55, 0x46])
        var v = version.littleEndian
        let tensors: UInt64 = 1
        let kvCount: UInt64 = 1
        withUnsafeBytes(of: &v) { data.append(contentsOf: $0) }
        var tLE = tensors.littleEndian
        withUnsafeBytes(of: &tLE) { data.append(contentsOf: $0) }
        var kvLE = kvCount.littleEndian
        withUnsafeBytes(of: &kvLE) { data.append(contentsOf: $0) }
        let key = Data("general.architecture".utf8)
        var keyLen = UInt64(key.count).littleEndian
        withUnsafeBytes(of: &keyLen) { data.append(contentsOf: $0) }
        data.append(key)
        let stringType: UInt32 = 8
        var typeLE = stringType.littleEndian
        withUnsafeBytes(of: &typeLE) { data.append(contentsOf: $0) }
        let val = Data(arch.utf8)
        var valLen = UInt64(val.count).littleEndian
        withUnsafeBytes(of: &valLen) { data.append(contentsOf: $0) }
        data.append(val)
        return data
    }

    // Provision an installed dictation model in the shared directory and verify it remains untouched.
    let dictationModel = PredictionRuntime.dictationModels[2] // qwen2.5-0.5b-instruct
    let dictationWeights = safetyDir.appendingPathComponent(dictationModel.filename)
    precondition(FileManager.default.createFile(atPath: dictationWeights.path, contents: nil))
    let dictationHandle = try FileHandle(forWritingTo: dictationWeights)
    try dictationHandle.truncate(atOffset: UInt64(dictationModel.bytes))
    try dictationHandle.close()
    safetyDefaults.set(dictationModel.id, forKey: "voicePostProcessModelID")

    let safeDictation = PredictionRuntime(purpose: .dictation, defaults: safetyDefaults, directory: safetyDir)
    let safePrediction = PredictionRuntime(purpose: .prediction, defaults: safetyDefaults, directory: safetyDir)
    defer { safePrediction.shutdown(); safeDictation.shutdown() }

    func assertDictationUntouched(_ context: String) {
        precondition(safeDictation.selectedModelID == dictationModel.id, "Dictation selection changed during \(context)")
        precondition(safeDictation.hasSelectedModel, "Dictation model missing during \(context)")
        precondition(safeDictation.installedModelIDs.contains(dictationModel.id), "Dictation not installed during \(context)")
        precondition(safeDictation.statusText.hasSuffix("installed"), "Dictation status altered during \(context): \(safeDictation.statusText)")
        precondition(safetyDefaults.string(forKey: "voicePostProcessModelID") == dictationModel.id, "Dictation default changed during \(context)")
        precondition(FileManager.default.fileExists(atPath: dictationWeights.path), "Dictation file removed during \(context)")
    }

    func assertTypingUnblocked(_ runtime: PredictionRuntime, _ context: String) {
        let start = ContinuousClock.now
        let conn = runtime.connection()
        let elapsed = ContinuousClock.now - start
        precondition(conn == nil, "Unexpected active connection during \(context)")
        precondition(elapsed < .milliseconds(50), "connection() blocked for \(elapsed) during \(context)")
    }

    assertDictationUntouched("initial setup")

    // 1. Incomplete built-in file (0 bytes, 24 bytes, bytes - 1) must not load or touch dictation.
    let builtIn = PredictionRuntime.models[0]
    let builtInURL = safetyDir.appendingPathComponent(builtIn.filename)
    safePrediction.setEnabled(true)
    for truncatedSize: UInt64 in [0, 24, UInt64(builtIn.bytes - 1)] {
        if !FileManager.default.fileExists(atPath: builtInURL.path) {
            precondition(FileManager.default.createFile(atPath: builtInURL.path, contents: nil))
        }
        let h = try FileHandle(forWritingTo: builtInURL)
        try h.truncate(atOffset: truncatedSize)
        try h.close()
        precondition(!safePrediction.hasSelectedModel, "Truncated built-in (\(truncatedSize) B) reported installed")
        assertTypingUnblocked(safePrediction, "incomplete built-in \(truncatedSize) B")
        assertDictationUntouched("incomplete built-in \(truncatedSize) B")
    }
    try FileManager.default.removeItem(at: builtInURL)

    // 1b. Incomplete custom GGUF imports (< 24 bytes and exact 24-byte header with 0 payload) must fail cleanly.
    let scratchInputs = safetyDir.appendingPathComponent("inputs", isDirectory: true)
    try FileManager.default.createDirectory(at: scratchInputs, withIntermediateDirectories: true)
    let incompleteCases: [(String, Data)] = [
        ("empty.gguf", Data()),
        ("short-magic.gguf", Data("GGUF".utf8) + Data(repeating: 0, count: 8)),
        ("header-only-v2.gguf", ggufBytes(version: 2, tensors: 1, payload: Data())),
        ("header-only-v3.gguf", ggufBytes(version: 3, tensors: 1, payload: Data()))
    ]
    for (name, bytes) in incompleteCases {
        let candidate = scratchInputs.appendingPathComponent(name)
        try bytes.write(to: candidate)
        safePrediction.importModel(from: candidate)
        try await waitForTransfer(safePrediction)
        precondition(safePrediction.statusText.hasSuffix("invalidGGUF"), "Incomplete \(name) was not rejected: \(safePrediction.statusText)")
        precondition(safePrediction.selectedModelID == builtIn.id)
        assertTypingUnblocked(safePrediction, "incomplete import \(name)")
        assertDictationUntouched("incomplete import \(name)")
    }

    // 2. Incompatible formats (wrong extension, bad magic, GGUFv1, GGUFv4, 0 tensors, split GGUF, directory).
    let incompatibleCases: [(String, Data)] = [
        ("wrong-ext.bin", ggufBytes(version: 3, tensors: 1)),
        ("safetensors.safetensors", ggufBytes(version: 3, tensors: 1)),
        ("bad-magic.gguf", Data("GGML".utf8) + Data(repeating: 1, count: 32)),
        ("gguf-v1.gguf", ggufBytes(version: 1, tensors: 1)),
        ("gguf-v4.gguf", ggufBytes(version: 4, tensors: 1)),
        ("zero-tensors.gguf", ggufBytes(version: 3, tensors: 0)),
        ("split-00001-of-00002.gguf", ggufBytes(version: 3, tensors: 1))
    ]
    for (name, bytes) in incompatibleCases {
        let candidate = scratchInputs.appendingPathComponent(name)
        try bytes.write(to: candidate)
        safePrediction.importModel(from: candidate)
        try await waitForTransfer(safePrediction)
        precondition(safePrediction.statusText.hasSuffix("invalidGGUF"), "Incompatible \(name) was not rejected: \(safePrediction.statusText)")
        assertTypingUnblocked(safePrediction, "incompatible format \(name)")
        assertDictationUntouched("incompatible format \(name)")
    }
    let dirAsGGUF = scratchInputs.appendingPathComponent("folder.gguf", isDirectory: true)
    try FileManager.default.createDirectory(at: dirAsGGUF, withIntermediateDirectories: true)
    safePrediction.importModel(from: dirAsGGUF)
    try await waitForTransfer(safePrediction)
    precondition(safePrediction.statusText.hasSuffix("invalidGGUF"), "Directory .gguf was not rejected")
    assertDictationUntouched("directory .gguf import")

    // 2b. Valid GGUF v2 container (RUTO format) IS accepted as a custom model without touching dictation.
    let v2Candidate = scratchInputs.appendingPathComponent("ruto-v2-fixture.gguf")
    try ggufWithArch("llama", version: 2).write(to: v2Candidate)
    safePrediction.setEnabled(false)
    safePrediction.importModel(from: v2Candidate)
    try await waitForImport(safePrediction)
    let v2ID = safePrediction.selectedModelID
    precondition(v2ID.hasPrefix("gguf-"), "GGUF v2 fixture was not imported as custom model")
    assertDictationUntouched("GGUF v2 import")
    safePrediction.deleteSelected()
    precondition(safePrediction.selectedModelID == builtIn.id)
    assertDictationUntouched("GGUF v2 deletion")

    // 3. Wrong SHA-256: a file named like a built-in prediction or dictation model with a different digest
    // must NEVER overwrite or register as that built-in catalog model, nor touch dictation.
    let spoofedBuiltIn = scratchInputs.appendingPathComponent(builtIn.filename)
    try ggufWithArch("qwen3", version: 3).write(to: spoofedBuiltIn)
    safePrediction.importModel(from: spoofedBuiltIn)
    try await waitForImport(safePrediction)
    precondition(safePrediction.selectedModelID != builtIn.id && safePrediction.selectedModelID.hasPrefix("gguf-"),
                 "Wrong-SHA256 file masqueraded as built-in prediction model")
    precondition(!FileManager.default.fileExists(atPath: builtInURL.path),
                 "Wrong-SHA256 import wrote into built-in catalog filename")
    assertDictationUntouched("wrong SHA-256 spoofed built-in")
    safePrediction.deleteSelected()

    // 4. Wrong architecture:
    // (a) Opposite CPU architecture Mach-O binary must fail cleanly in supervise(_:owner:) without hanging.
    let wrongArchBin = scratchInputs.appendingPathComponent("wrong-arch-server")
    var machO = Data()
    let mhMagic64: UInt32 = 0xFEEDFACF
    #if arch(arm64)
    let foreignCPU: UInt32 = 0x01000007 // CPU_TYPE_X86_64
    #else
    let foreignCPU: UInt32 = 0x0100000C // CPU_TYPE_ARM64
    #endif
    for word in [mhMagic64, foreignCPU, 0, 2, 0, 0, 0, 0] as [UInt32] {
        var le = word.littleEndian
        withUnsafeBytes(of: &le) { machO.append(contentsOf: $0) }
    }
    try machO.write(to: wrongArchBin)
    precondition(chmod(wrongArchBin.path, 0o755) == 0)
    let badArchProcess = Process()
    badArchProcess.executableURL = wrongArchBin
    let badArchPipe = Pipe()
    var wrongArchFailed = false
    do {
        let code = try PredictionRuntime.supervise(badArchProcess, owner: badArchPipe.fileHandleForReading)
        wrongArchFailed = (code != 0)
    } catch {
        wrongArchFailed = true
    }
    try? badArchPipe.fileHandleForWriting.close()
    precondition(wrongArchFailed && !badArchProcess.isRunning, "Wrong-arch helper binary did not fail safely")
    assertDictationUntouched("wrong CPU arch helper")

    // (b) Unsupported GGUF model architecture + start failure: supervisor exits non-zero,
    // prediction transitions cleanly out of starting, typing is unblocked, dictation untouched.
    let unsupportedArchFile = scratchInputs.appendingPathComponent("unsupported-arch.gguf")
    try ggufWithArch("unsupported_custom_arch", version: 3).write(to: unsupportedArchFile)
    safePrediction.importModel(from: unsupportedArchFile)
    try await waitForImport(safePrediction)
    safePrediction.setEnabled(true)
    let startDeadline = Date().addingTimeInterval(5)
    while safePrediction.statusText.contains("starting") && Date() < startDeadline {
        try await Task.sleep(for: .milliseconds(25))
    }
    precondition(["startFailed", "exited", "serverMissing"].contains(where: safePrediction.statusText.contains),
                 "Start failure did not reach terminal failure state: \(safePrediction.statusText)")
    assertTypingUnblocked(safePrediction, "start failure / unsupported arch")
    assertDictationUntouched("start failure / unsupported arch")
    safePrediction.setEnabled(false)
    safePrediction.deleteSelected()

    // 5. Resource failures:
    // (a) Read-only custom-models directory fails with ioError and leaves no staging leaks or dictation impact.
    let customRoot = safetyDir.appendingPathComponent("custom-models", isDirectory: true)
    try FileManager.default.createDirectory(at: customRoot, withIntermediateDirectories: true)
    precondition(chmod(customRoot.path, 0o500) == 0)
    defer { _ = chmod(customRoot.path, 0o700) }
    safePrediction.importModel(from: v2Candidate)
    try await waitForTransfer(safePrediction)
    precondition(safePrediction.statusText.contains("ioError"), "Read-only destination did not report ioError: \(safePrediction.statusText)")
    let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: safetyDir.path)) ?? []
    precondition(leftovers.allSatisfy { !$0.hasPrefix(".import-") }, "Failed import leaked staging directory")
    assertTypingUnblocked(safePrediction, "read-only destination resource failure")
    assertDictationUntouched("read-only destination resource failure")
    precondition(chmod(customRoot.path, 0o700) == 0)

    // (b) Missing source file reports ioError cleanly.
    safePrediction.importModel(from: scratchInputs.appendingPathComponent("does-not-exist.gguf"))
    try await waitForTransfer(safePrediction)
    precondition(safePrediction.statusText.contains("ioError"), "Missing source file did not report ioError")
    assertDictationUntouched("missing source file")

    // (c) Memory pressure / suspend keeps dictation untouched.
    safePrediction.suspend()
    assertDictationUntouched("prediction suspend")

    // 6. Local loopback client safety via in-process URLProtocol (works in sandbox & CI with zero sockets):
    // expired deadline, non-loopback rejection, connection error, HTTP 500, positive/missing/malformed logprobs,
    // oversized SSE frame, stalled timeout, and mid-flight cancellation.
    final class MockPredictionProtocol: URLProtocol {
        enum Behavior {
            case connectError
            case status(Int, body: Data)
            case stall
        }
        static let lock = NSLock()
        static var behaviors: [UInt16: Behavior] = [:]
        private var cancelled = false

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let port = UInt16(request.url?.port ?? 0)
            let behavior = Self.lock.withLock { Self.behaviors[port] ?? .connectError }
            switch behavior {
            case .connectError:
                client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            case let .status(code, body):
                let response = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "text/event-stream"])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                if !body.isEmpty {
                    client?.urlProtocol(self, didLoad: body)
                }
                client?.urlProtocolDidFinishLoading(self)
            case .stall:
                let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                               headerFields: ["Content-Type": "text/event-stream"])!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            }
        }

        override func stopLoading() {
            cancelled = true
        }
    }

    let mockConfig = URLSessionConfiguration.ephemeral
    mockConfig.protocolClasses = [MockPredictionProtocol.self]
    let client = PredictiveLocalModel(configuration: mockConfig)

    func runPredict(endpoint: URL, deadline: DispatchTime, cancelAfterMs: Int? = nil) async -> [PredictiveLocalModel.Event] {
        await withCheckedContinuation { continuation in
            var events: [PredictiveLocalModel.Event] = []
            let req = WordCompletionRequest()
            if let cancelAfterMs {
                let work = DispatchWorkItem { req.cancel() }
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + .milliseconds(cancelAfterMs), execute: work)
            }
            client.predict(before: "Спасибо за обратную ", contextWord: "обратную", completing: false,
                           endpoint: endpoint, apiKey: "test-key", request: req, deadline: deadline) { event in
                events.append(event)
                switch event {
                case .finished, .failed:
                    continuation.resume(returning: events)
                case .partial:
                    break
                }
            }
        }
    }

    func mockEndpoint(_ port: UInt16, _ behavior: MockPredictionProtocol.Behavior) -> URL {
        MockPredictionProtocol.lock.withLock { MockPredictionProtocol.behaviors[port] = behavior }
        return URL(string: "http://127.0.0.1:\(port)")!
    }

    // (a) Expired deadline fails immediately with prediction.timeout without network IO.
    let expiredEvents = await runPredict(endpoint: URL(string: "http://127.0.0.1:18190")!, deadline: .now() - .milliseconds(1))
    precondition(expiredEvents == [.failed("prediction.timeout")], "Expired deadline returned \(expiredEvents)")

    // (b) Non-loopback host is rejected immediately.
    let remoteEvents = await runPredict(endpoint: URL(string: "http://192.0.2.1:18181")!, deadline: .now() + .seconds(1))
    precondition(remoteEvents == [.failed("prediction.unavailable")], "Non-loopback host returned \(remoteEvents)")

    // (c) Connection refused / crashed server yields prediction.unavailable.
    let refusedEvents = await runPredict(endpoint: mockEndpoint(18191, .connectError), deadline: .now() + .seconds(2))
    precondition(refusedEvents == [.failed("prediction.unavailable")], "Refused loopback returned \(refusedEvents)")

    // (d) HTTP 500 server error yields prediction.unavailable.
    let http500Events = await runPredict(endpoint: mockEndpoint(18192, .status(500, body: Data())), deadline: .now() + .seconds(2))
    precondition(http500Events == [.failed("prediction.unavailable")], "HTTP 500 returned \(http500Events)")

    // (e) Positive logprob (> 0) is rejected as prediction.invalidResponse.
    let badLogprobBody = Data("data: {\"content\":\" связь\",\"stop\":true,\"stop_type\":\"eos\",\"completion_probabilities\":[{\"logprob\":0.5}]}\n\n".utf8)
    let badLogprobEvents = await runPredict(endpoint: mockEndpoint(18193, .status(200, body: badLogprobBody)), deadline: .now() + .seconds(2))
    precondition(badLogprobEvents == [.failed("prediction.invalidResponse")], "Positive logprob was not rejected: \(badLogprobEvents)")

    // (f) Missing completion_probabilities is rejected as prediction.invalidResponse.
    let missingProbBody = Data("data: {\"content\":\" связь\",\"stop\":true,\"stop_type\":\"eos\"}\n\n".utf8)
    let missingProbEvents = await runPredict(endpoint: mockEndpoint(18194, .status(200, body: missingProbBody)), deadline: .now() + .seconds(2))
    precondition(missingProbEvents == [.failed("prediction.invalidResponse")], "Missing logprob was not rejected: \(missingProbEvents)")

    // (g) Oversized SSE buffer without newline (> 65,536 bytes) is rejected as prediction.invalidResponse.
    let oversizedBody = Data(repeating: 0x41, count: 70_000)
    let oversizedEvents = await runPredict(endpoint: mockEndpoint(18195, .status(200, body: oversizedBody)), deadline: .now() + .seconds(2))
    precondition(oversizedEvents == [.failed("prediction.invalidResponse")], "Oversized stream was not rejected: \(oversizedEvents)")

    // (h) Stalled stream past deadline cancels cleanly with prediction.timeout.
    let stallStart = ContinuousClock.now
    let stalledEvents = await runPredict(endpoint: mockEndpoint(18196, .stall), deadline: .now() + .milliseconds(150))
    precondition(stalledEvents == [.failed("prediction.timeout")], "Stalled stream returned \(stalledEvents)")
    precondition(ContinuousClock.now - stallStart < .milliseconds(800), "Stalled stream did not cancel near deadline")

    // (i) Mid-flight cancellation yields .finished(nil) without leaking errors or stale text.
    let cancelledEvents = await runPredict(endpoint: mockEndpoint(18197, .stall), deadline: .now() + .seconds(2), cancelAfterMs: 40)
    precondition(cancelledEvents == [.finished(nil)], "Cancelled stream returned \(cancelledEvents)")

    assertDictationUntouched("final safety verification")
    print("Stage 3.1 safety checks: incomplete file, wrong SHA-256, incompatible format, wrong arch, start failure, resource failure and dictation isolation passed")
}
