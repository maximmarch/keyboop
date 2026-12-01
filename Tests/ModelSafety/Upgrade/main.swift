import Foundation

enum VoiceController {
    static let modelsDir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
}
func kbLog(_ message: String) {}

// Control only the asynchronous producer of model files. The downloader owns
// staging, receipt validation, promotion, cleanup, callbacks and cancellation.
final class GigaAMStreamInstaller {
    struct Request {
        let directory: URL
        let coreML: Bool
        let completion: (Result<Void, Error>) -> Void
    }
    static var requests: [Request] = []
    static func localPackage(coreML: Bool) -> URL? { nil }
    func cancel() {}
    func prepare(coreML: Bool, in staging: URL, progress: @escaping (Double) -> Void,
                 completion: @escaping (Result<Void, Error>) -> Void) {
        Self.requests.append(Request(directory: staging, coreML: coreML, completion: completion))
    }
}

let models = VoiceController.modelsDir
let fm = FileManager.default
try fm.createDirectory(at: models, withIntermediateDirectories: true)
let downloader = ModelDownloader.shared
let family = "gigaam-multilingual-v2"
let old = ModelDownloader.model(id: family + "-e2e-rnnt")!
func visibleRow() -> ModelDownloader.CatalogRow {
    ModelDownloader.catalogRows(selectedID: old.id, in: models).first { $0.id == family }!
}
func wait(for condition: () -> Bool) {
    let deadline = Date(timeIntervalSinceNow: 3)
    while !condition() && Date() < deadline {
        _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
    }
    precondition(condition(), "Downloader callback timed out")
}
func installLegacy(_ model: ModelDownloader.Model) throws {
    for file in model.artifacts {
        let target = models.appendingPathComponent(model.filename).appendingPathComponent(file.installPath)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: target)
        let handle = try FileHandle(forWritingTo: target)
        try handle.truncate(atOffset: UInt64(file.size))
        try handle.close()
    }
}
func makeOutput(for request: GigaAMStreamInstaller.Request) throws -> Int64 {
    let encoder = request.coreML ? [
        "encoder.mlpackage/Manifest.json", "encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel",
        "encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
    ] : ["encoder.onnx"]
    let names = ["frontend.onnx", "decoder.onnx", "joint.onnx", "tokenizer.model"] + encoder
    for (index, name) in names.enumerated() {
        let url = request.directory.appendingPathComponent(name)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: index + 1).write(to: url)
    }
    return Int64(names.count * (names.count + 1) / 2)
}

if ModelDownloader.PreparedStream.onnx.supported {
    func stageChild(_ directory: URL, _ mode: String) throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        child.arguments = [directory.path, mode]
        try child.run()
        child.waitUntilExit()
        precondition(child.terminationStatus == 0)
    }
    if let mode = CommandLine.arguments.dropFirst(2).first {
        let names = try fm.contentsOfDirectory(atPath: models.path)
        if mode == "abandon" {
            downloader.download(family, progress: { _ in }, done: { _ in fatalError("unexpected completion") })
            let dir = GigaAMStreamInstaller.requests.last!.directory
            try Data([42]).write(to: dir.appendingPathComponent("partial-weights"))
            _exit(0)
        }
        if mode == "while-active" {
            precondition(names.contains { $0.hasPrefix(".download-v2-") })
            var busy: Bool?
            downloader.download(family, progress: { _ in }, done: { busy = $0 })
            wait { busy != nil }
            precondition(busy == false && GigaAMStreamInstaller.requests.isEmpty)
        } else {
            precondition(mode == "recover" && !names.contains { $0.hasPrefix(".download-v2-") })
        }
        exit(0)
    }
    let interrupted = models.deletingLastPathComponent().appendingPathComponent("interrupted")
    try stageChild(interrupted, "abandon")
    try stageChild(interrupted, "recover")
    // A blocked destination must report a reason both before downloading and at commit.
    let personal = models.deletingLastPathComponent().appendingPathComponent("personal.wav")
    let original = Data([1, 2, 3])
    try original.write(to: personal)
    let parakeet = ModelDownloader.model(id: "parakeet-tdt-0.6b-v3")!
    let blocked = models.appendingPathComponent(parakeet.filename)
    try fm.createSymbolicLink(at: blocked, withDestinationURL: personal)
    func expectDownloadError(_ id: String, whilePreparing: () throws -> Void = {}) throws {
        var callbacks: [String] = []
        downloader.download(id, progress: { _ in }, onFailure: { reason in
            precondition(!reason.isEmpty)
            callbacks.append("error")
        }, done: { ok in precondition(!ok); callbacks.append("done") })
        try whilePreparing()
        wait { callbacks == ["done", "error"] }
    }
    try expectDownloadError(parakeet.id)
    try expectDownloadError("missing-catalog-model")
    let changed = models.appendingPathComponent(visibleRow().target.filename)
    try expectDownloadError(family) {
        let preparing = GigaAMStreamInstaller.requests.last!
        _ = try makeOutput(for: preparing)
        try fm.createSymbolicLink(at: changed, withDestinationURL: personal)
        preparing.completion(.success(()))
    }
    precondition(try! Data(contentsOf: personal) == original)
    try fm.removeItem(at: blocked)
    try fm.removeItem(at: changed)
    print("PASS unsafe model destination reports failure before transfer and at commit; personal file preserved")
    try installLegacy(old)
    let other = ModelDownloader.model(id: "gigaam-v4-e2e-rnnt")!
    try installLegacy(other)
    precondition(visibleRow().installed?.id == old.id && visibleRow().needsUpdate)

    var completions: [Bool] = []
    func start() -> GigaAMStreamInstaller.Request {
        let previous = GigaAMStreamInstaller.requests.count
        downloader.download(family, progress: { _ in }, done: { completions.append($0) })
        precondition(GigaAMStreamInstaller.requests.count == previous + 1)
        return GigaAMStreamInstaller.requests.last!
    }
    let failed = start()
    try Data("partial".utf8).write(to: failed.directory.appendingPathComponent("frontend.onnx"))
    failed.completion(.failure(CocoaError(.fileReadCorruptFile)))
    wait { completions == [false] }
    precondition(!fm.fileExists(atPath: failed.directory.path))
    precondition(visibleRow().installed?.id == old.id && visibleRow().needsUpdate)

    // A converter that claims success with missing files cannot displace the working model.
    let incomplete = start()
    incomplete.completion(.success(()))
    wait { completions == [false, false] }
    precondition(visibleRow().installed?.id == old.id)

    let cancelled = start()
    _ = try makeOutput(for: cancelled)
    var removedWhilePreparing: Bool?
    downloader.delete(family) { removedWhilePreparing = $0 }
    wait { removedWhilePreparing != nil }
    precondition(removedWhilePreparing == false && visibleRow().installed?.id == old.id)
    precondition(!downloader.cancel("gigaam-v4"))
    precondition(downloader.cancel(family) && !downloader.cancel(family))
    precondition(!fm.fileExists(atPath: cancelled.directory.path))
    let retry = start()
    try stageChild(models, "while-active")
    precondition(fm.fileExists(atPath: retry.directory.path))
    cancelled.completion(.success(()))
    precondition(visibleRow().installed?.id == old.id && visibleRow().needsUpdate)
    let oldRoot = models.appendingPathComponent(old.filename)
    let note = oldRoot.appendingPathComponent("my-notes.wav")
    let noteBytes = Data([0x52, 0x49, 0x46, 0x46])
    try noteBytes.write(to: note)
    let brokenRoot = models.appendingPathComponent(visibleRow().target.filename)
    let nested = brokenRoot.appendingPathComponent("encoder.mlpackage/Data/com.apple.CoreML/personal/clip.wav")
    let top = brokenRoot.appendingPathComponent("notes.txt")
    try fm.createDirectory(at: nested.deletingLastPathComponent(), withIntermediateDirectories: true)
    try noteBytes.write(to: nested)
    try noteBytes.write(to: top)
    try Data([0]).write(to: brokenRoot.appendingPathComponent("frontend.onnx"))
    let expectedSize = try makeOutput(for: retry)
    retry.completion(.success(()))
    wait { completions.last == true }
    let updated = visibleRow()
    precondition(updated.installed?.id == updated.target.id && updated.target.isGigaAMStream && !updated.needsUpdate)
    precondition(try! Data(contentsOf: nested) == noteBytes && Data(contentsOf: top) == noteBytes)
    precondition(updated.sizeBytes == expectedSize && other.installedURL(in: models) != nil)
    let keptNote = try Data(contentsOf: note)
    let oldContents = try fm.contentsOfDirectory(atPath: oldRoot.path)
    precondition(old.installedURL(in: models) == nil && oldContents == [note.lastPathComponent] && keptNote == noteBytes)
    let after = try fm.contentsOfDirectory(atPath: models.path)
    precondition(Set(after) == [old.filename, updated.target.filename, other.filename])
    // Subsequent checks exercise cleanup of wholly model-owned directories.
    try fm.removeItem(at: note)
    try fm.removeItem(at: oldRoot)

    // A previous build may already have installed both exports. The same action
    // must retain the verified stream (including its receipt) without preparing it again.
    let receipt = models.appendingPathComponent(updated.target.filename).appendingPathComponent("stream-install.json")
    let originalReceipt = try Data(contentsOf: receipt)
    try installLegacy(old)
    let requestsBeforeCleanup = GigaAMStreamInstaller.requests.count
    precondition(visibleRow().needsUpdate)
    var cleaned: Bool?
    downloader.download(family, progress: { _ in }, done: { cleaned = $0 })
    wait { cleaned != nil }
    let retainedReceipt = try Data(contentsOf: receipt)
    precondition(cleaned == true && GigaAMStreamInstaller.requests.count == requestsBeforeCleanup)
    precondition(originalReceipt == retainedReceipt && !visibleRow().needsUpdate)
    precondition(!fm.fileExists(atPath: models.appendingPathComponent(old.filename).path))

    // An interrupted legacy download can occupy disk even though it cannot load.
    let partial = models.appendingPathComponent(old.filename)
    let oldFile = partial.appendingPathComponent(old.artifacts[0].installPath)
    try fm.createDirectory(at: oldFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data([1, 2, 3]).write(to: oldFile)
    precondition(visibleRow().installed?.id == updated.target.id && visibleRow().needsUpdate)
    cleaned = nil
    downloader.download(family, progress: { _ in }, done: { cleaned = $0 })
    wait { cleaned != nil }
    precondition(cleaned == true && !fm.fileExists(atPath: partial.path) && !visibleRow().needsUpdate)
    precondition(GigaAMStreamInstaller.requests.count == requestsBeforeCleanup)

    // Preserve a directory with unknown contents when deleting known model packages.
    try fm.createDirectory(at: partial, withIntermediateDirectories: true)
    let personalFile = partial.appendingPathComponent("my-recording.wav")
    try Data([17]).write(to: personalFile)
    let currentRoot = models.appendingPathComponent(updated.target.filename)
    let attachedNote = currentRoot.appendingPathComponent("my-notes.wav")
    try noteBytes.write(to: attachedNote)
    var deleted: Bool?
    downloader.delete(family) { deleted = $0 }
    wait { deleted != nil }
    precondition(deleted == true && visibleRow().installed == nil && other.installedURL(in: models) != nil)
    precondition(fm.fileExists(atPath: personalFile.path))
    let deletedRootContents = try fm.contentsOfDirectory(atPath: currentRoot.path)
    let keptAfterDeletion = try Data(contentsOf: attachedNote)
    precondition(Set(deletedRootContents) == ["encoder.mlpackage", top.lastPathComponent, attachedNote.lastPathComponent])
    precondition(keptAfterDeletion == noteBytes && (try! Data(contentsOf: nested)) == noteBytes)
    for suffix in ["", "-coreml", "-stream-640ms", "-stream-640ms-coreml"] {
        let formerID = old.id + suffix
        precondition(ModelDownloader.runtimeModel(for: formerID, in: models) == nil)
        precondition(ModelDownloader.resolvedModelPath(for: formerID).isEmpty)
    }
    precondition(ModelDownloader.runtimeModel(for: "gigaam-v4", in: models)?.id == other.id)
}
print("Model upgrade, retry, cancellation, installed size and family deletion checks passed.")
