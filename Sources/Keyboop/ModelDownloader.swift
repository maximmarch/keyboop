import Foundation
import CryptoKit
import Darwin

/// Загрузка, верификация и каталог локальных ASR-моделей с поддержкой русского языка.
/// Сеть используется ТОЛЬКО по явному действию пользователя (скачать модель или обновить каталог).
final class ModelDownloader: NSObject, URLSessionDownloadDelegate {
    static let shared = ModelDownloader()

    /// Текущая встроенная версия `transcribe.cpp` — не предлагаем модели, требующие более новый движок.
    static let engineVersion = "0.4.2"
    static var supportsGigaAMCoreML: Bool {
        #if arch(arm64)
        if #available(macOS 15, *) { return true }
        #endif
        return false
    }
    static let recommendedOrder: [String] = {
        let suffix = supportsGigaAMCoreML ? "-coreml" : ""
        return ["gigaam-v3-e2e-rnnt", "gigaam-v4-e2e-rnnt" + suffix,
                "gigaam-multilingual-v2-e2e-rnnt" + suffix, "parakeet-tdt-0.6b-v3", "whisper-large-v3-turbo"]
    }()
    static let defaultModelId = "gigaam-v3-e2e-rnnt"
    static let defaultOnboardingModelId = "gigaam-v3-e2e-rnnt"
    private static let legacyWhisperIDs = ["large-v3-turbo", "medium", "small", "base", "tiny"]
    static let upstreamCatalogURL = URL(string: "https://raw.githubusercontent.com/cjpais/Handy/main/src-tauri/src/catalog/catalog.json")!
    private static let mirrorBase = "https://blob.handy.computer"

    struct Artifact: Codable, Equatable {
        let path: String
        let size: Int64
        let sha256: String

        var filename: String { (path as NSString).lastPathComponent }
        var installPath: String {
            guard let package = path.range(of: ".mlpackage/") else { return filename }
            return "encoder.mlpackage/" + path[package.upperBound...]
        }
    }

    struct GigaAMFiles: Codable, Equatable {
        struct CoreMLFiles: Codable, Equatable {
            let manifest: Artifact
            let weights: Artifact
        }
        let encoder: Artifact
        let advance: Artifact
        let tokenizer: Artifact
        let coreML: CoreMLFiles?

        var artifacts: [Artifact] {
            [encoder, advance, tokenizer] + (coreML.map { [$0.manifest, $0.weights] } ?? [])
        }
    }

    struct StreamingFiles: Codable, Equatable {
        let frontend: Artifact
        let encoder: Artifact
        let decoder: Artifact
        let joint: Artifact
        let tokenizer: Artifact
        let coreML: GigaAMFiles.CoreMLFiles?

        var artifacts: [Artifact] {
            [frontend, encoder, decoder, joint, tokenizer] + (coreML.map { [$0.manifest, $0.weights] } ?? [])
        }
    }

    struct StreamingPaths {
        let frontend: URL
        let encoder: URL
        let decoder: URL
        let joint: URL
        let tokenizer: URL
    }

    /// These two exports are produced on the user's Mac from the official checkpoint.
    /// Record actual sizes, since Core ML and ONNX serializers can vary by version.
    enum PreparedStream: String, Codable {
        case onnx, coreML

        var supported: Bool {
            #if arch(arm64)
            if #available(macOS 14, *) { return self == .onnx || ModelDownloader.supportsGigaAMCoreML }
            #endif
            return false
        }

        fileprivate var requiredPaths: [String] {
            let encoder = self == .onnx ? ["encoder.onnx"] : [
                "encoder.mlpackage/Manifest.json",
                "encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel",
                "encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin"
            ]
            return ["frontend.onnx", "decoder.onnx", "joint.onnx", "tokenizer.model"] + encoder
        }

        private func safeSize(of path: String, in root: URL) -> Int64? {
            let file = root.appendingPathComponent(path)
            guard file.standardizedFileURL.path == file.resolvingSymlinksInPath().path else { return nil }
            return ModelDownloader.modelFileSize(file)
        }

        private struct Receipt: Codable {
            let version: Int
            let sizes: [String: Int64]
        }


        func recordInstallation(in directory: URL) throws {
            let root = directory.standardizedFileURL.resolvingSymlinksInPath()
            var sizes = [String: Int64]()
            for path in requiredPaths {
                guard let size = safeSize(of: path, in: root) else { throw CocoaError(.fileReadCorruptFile) }
                sizes[path] = size
            }
            let receipt = try JSONEncoder().encode(Receipt(version: 1, sizes: sizes))
            try receipt.write(to: root.appendingPathComponent("stream-install.json"), options: .atomic)
        }

        func installedSize(in root: URL) -> Int64? {
            guard let size = safeSize(of: "stream-install.json", in: root), size < 16_384,
                  let data = try? Data(contentsOf: root.appendingPathComponent("stream-install.json")),
                  let receipt = try? JSONDecoder().decode(Receipt.self, from: data), receipt.version == 1,
                  receipt.sizes.count == requiredPaths.count else { return nil }
            var total: Int64 = 0
            for path in requiredPaths {
                guard let expected = receipt.sizes[path], expected > 0, expected <= Int64.max - total,
                      safeSize(of: path, in: root) == expected else { return nil }
                total += expected
            }
            return total
        }

        func paths(in root: URL) -> StreamingPaths {
            StreamingPaths(frontend: root.appendingPathComponent("frontend.onnx"),
                           encoder: root.appendingPathComponent(self == .onnx ? "encoder.onnx" : "encoder.mlpackage"),
                           decoder: root.appendingPathComponent("decoder.onnx"),
                           joint: root.appendingPathComponent("joint.onnx"),
                           tokenizer: root.appendingPathComponent("tokenizer.model"))
        }
    }

    struct Capabilities: Codable, Equatable {
        let streaming: Bool
        let translate: Bool
        let languageDetection: Bool
        let timestamps: Bool

        init(streaming: Bool = false, translate: Bool = false, languageDetection: Bool = false, timestamps: Bool = false) {
            self.streaming = streaming
            self.translate = translate
            self.languageDetection = languageDetection
            self.timestamps = timestamps
        }
    }

    struct Model: Identifiable, Codable, Equatable {
        let id: String
        let name: String
        let englishDescription: String
        let repository: String
        let revision: String
        let family: String
        let parameters: String?
        let languages: [String]
        let capabilities: Capabilities
        let quant: String
        let curated: Bool
        let minEngine: String?
        let filename: String
        let sizeBytes: Int64
        let sha256: String
        let ruErrorPercent: Double?
        let accelRtf: Double?
        let cpuRtf: Double?
        var gigaAMFiles: GigaAMFiles? = nil
        var streamingFiles: StreamingFiles? = nil
        var preparedStream: PreparedStream? = nil
        var isGigaAMStream: Bool { streamingFiles != nil || preparedStream != nil }
        var hasModelDirectory: Bool { gigaAMFiles != nil || isGigaAMStream }
        var usesCoreML: Bool { gigaAMFiles?.coreML != nil || streamingFiles?.coreML != nil || preparedStream == .coreML }

        func installedStreamingFiles(in directory: URL) -> StreamingPaths? {
            guard isGigaAMStream, let root = installedURL(in: directory) else { return nil }
            if let preparedStream { return preparedStream.paths(in: root) }
            guard let files = streamingFiles else { return nil }
            let encoder = files.coreML == nil ? files.encoder.installPath : "encoder.mlpackage"
            return StreamingPaths(frontend: root.appendingPathComponent(files.frontend.installPath),
                                  encoder: root.appendingPathComponent(encoder),
                                  decoder: root.appendingPathComponent(files.decoder.installPath),
                                  joint: root.appendingPathComponent(files.joint.installPath),
                                  tokenizer: root.appendingPathComponent(files.tokenizer.installPath))
        }

        var supportsRussianEnglishHint: Bool {
            hasModelDirectory && id.hasPrefix("gigaam-multilingual-v2-e2e-rnnt")
        }

        func gigaAMLanguageMask(for hint: String) -> UInt32 {
            func mask(_ code: String) -> UInt32? {
                guard let index = languages.firstIndex(of: code), index < 31 else { return nil }
                return UInt32(1) << (index + 1)
            }
            guard let code = VoiceRecognitionLanguage.effectiveCode(hint) else { return 1 }
            if code == VoiceRecognitionLanguage.russianEnglish {
                guard supportsRussianEnglishHint, let ru = mask("ru"), let en = mask("en") else { return 1 }
                return ru | en
            }
            return mask(code) ?? 1
        }

        var supportsRussian: Bool {
            languages.contains { $0 == "ru" || $0.hasPrefix("ru-") }
        }

        var isRussianOnly: Bool {
            languages.count == 1 && supportsRussian
        }

        var formattedSize: String {
            ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
        }

        var artifacts: [Artifact] {
            if preparedStream != nil { return [] }
            return streamingFiles?.artifacts ?? gigaAMFiles?.artifacts ?? [Artifact(path: filename, size: sizeBytes, sha256: sha256)]
        }

        func downloadURLs(for artifact: Artifact) -> [URL] {
            guard !repository.isEmpty, !revision.isEmpty, !artifact.path.isEmpty else { return [] }
            let path = "\(repository)/\(revision)/\(artifact.path)"
            let hf = URL(string: "https://huggingface.co/\(repository)/resolve/\(revision)/\(artifact.path)")
            let mirror = !hasModelDirectory ? URL(string: "\(ModelDownloader.mirrorBase)/\(path)") : nil
            return [hf, mirror].compactMap { $0 }
        }

        func installedURL(in directory: URL) -> URL? {
            if hasModelDirectory {
                guard let root = ModelDownloader.modelURL(filename, in: directory) else { return nil }
                if let preparedStream { return preparedStream.installedSize(in: root) != nil ? root : nil }
                let complete = artifacts.allSatisfy { artifact in
                    let file = root.appendingPathComponent(artifact.installPath)
                    return file.resolvingSymlinksInPath().path == file.standardizedFileURL.path
                        && ModelDownloader.modelFileSize(file) == artifact.size
                }
                return complete ? root : nil
            }
            if let file = ModelDownloader.modelURL(filename, in: directory),
               ModelDownloader.modelFileSize(file) == sizeBytes { return file }
            return ModelDownloader.legacyModelURL(for: id, in: directory, ggufSize: sizeBytes)
        }

        private var ownedPaths: Set<String> {
            var paths = Set(artifacts.map(\.installPath))
            if let preparedStream { paths.formUnion(preparedStream.requiredPaths + ["stream-install.json"]) }
            if usesCoreML {
                paths.formUnion(ModelDownloader.compiledEncoderFiles.map { "encoder.mlmodelc/" + $0 })
            }
            return paths
        }

        fileprivate func storedDirectory(in directory: URL) -> URL? {
            guard hasModelDirectory, let root = ModelDownloader.modelURL(filename, in: directory) else { return nil }
            let present = ownedPaths.contains { path in
                let file = root.appendingPathComponent(path)
                guard file.deletingLastPathComponent().resolvingSymlinksInPath().path ==
                        file.deletingLastPathComponent().standardizedFileURL.path else { return false }
                var node = stat()
                return lstat(file.path, &node) == 0 && (node.st_mode & S_IFMT) != S_IFDIR
            }
            return present ? root : nil
        }

        fileprivate func keepSidecars(from old: URL, in replacement: URL) throws {
            try ModelDownloader.preserveSidecars(from: old, into: replacement, owned: ownedPaths)
        }

        fileprivate func removeStoredPackage(in directory: URL) throws {
            guard let root = storedDirectory(in: directory) else { return }
            var parents: Set<URL> = [root]
            for path in ownedPaths {
                let file = root.appendingPathComponent(path)
                var parent = file.deletingLastPathComponent()
                guard parent.resolvingSymlinksInPath().path == parent.standardizedFileURL.path else { continue }
                // unlink can remove a known leaf or a symlink, but never recursively deletes a directory.
                if unlink(file.path) != 0 {
                    let reason = errno
                    var node = stat()
                    if ![ENOENT, ENOTDIR].contains(reason),
                       !(lstat(file.path, &node) == 0 && (node.st_mode & S_IFMT) == S_IFDIR) {
                        throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
                    }
                }
                while parent.path != root.path {
                    parents.insert(parent)
                    parent.deleteLastPathComponent()
                }
            }
            for parent in parents.sorted(by: { $0.path.count > $1.path.count }) {
                if rmdir(parent.path) != 0 && ![ENOENT, ENOTEMPTY, ENOTDIR].contains(errno) {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }

    }

    // Known compiler outputs can be regenerated; other files may belong to the user.
    static let compiledEncoderFiles: Set<String> = [
        "weights/weight.bin", "model.mil", "coremldata.bin", "analytics/coremldata.bin", "metadata.json"
    ]

    /// Copy unrelated contents into the staged tree. Fail before touching the installed
    /// package if a personal directory/file collides with the type of a required model path.
    static func preserveSidecars(from old: URL, into replacement: URL, owned: Set<String>) throws {
        let fm = FileManager.default
        func merge(_ from: URL, _ to: URL, prefix: String) throws {
            for file in try fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil) {
                let name = file.lastPathComponent
                let path = prefix + name
                let destination = to.appendingPathComponent(name)
                let type = try fm.attributesOfItem(atPath: file.path)[.type] as? FileAttributeType
                if owned.contains(path), type != .typeDirectory { continue }
                if type == .typeDirectory && owned.contains(where: { $0.hasPrefix(path + "/") }) {
                    let existed = fm.fileExists(atPath: destination.path)
                    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                    try merge(file, destination, prefix: path + "/")
                    if !existed { _ = rmdir(destination.path) }
                } else {
                    try fm.copyItem(at: file, to: destination)
                }
            }
        }
        try merge(old, replacement, prefix: "")
    }

    private struct BundledGigaAMModel: Decodable {
        let id: String
        let name: String
        let repository: String
        let revision: String
        let parameters: String
        let languages: [String]
        let files: GigaAMFiles?
        let streamingFiles: StreamingFiles?
        let preparedStream: PreparedStream?

        var model: Model? {
            guard [files != nil, streamingFiles != nil, preparedStream != nil].filter({ $0 }).count == 1,
                  preparedStream?.supported != false else { return nil }
            let artifacts = files?.artifacts ?? streamingFiles?.artifacts ?? []
            let coreML = files?.coreML != nil || streamingFiles?.coreML != nil || preparedStream == .coreML
            guard !coreML || ModelDownloader.supportsGigaAMCoreML else { return nil }
            return Model(
                id: id, name: name, englishDescription: "",
                repository: repository, revision: revision,
                family: coreML ? "GigaAM RNN-T · Core ML" : "GigaAM RNN-T · ONNX",
                parameters: parameters, languages: languages,
                capabilities: Capabilities(streaming: streamingFiles != nil || preparedStream != nil, languageDetection: true),
                quant: coreML ? "FP16" : (preparedStream == nil ? "INT8" : ""), curated: true, minEngine: nil, filename: id,
                sizeBytes: artifacts.reduce(0) { $0 + $1.size }, sha256: "",
                ruErrorPercent: nil, accelRtf: nil, cpuRtf: nil, gigaAMFiles: files, streamingFiles: streamingFiles,
                preparedStream: preparedStream
            )
        }
    }

    // MARK: - Raw JSON Schema (compatible with Handy catalog schema v2)

    private struct RawCatalogRoot: Decodable {
        let schema: Int
        let transcribeCpp: String?
        let models: [RawCatalogModel]
        let results: [String: RawBenchmarkResult]?
    }

    private struct RawCatalogModel: Decodable {
        let id: String
        let name: String
        let description: String?
        let repository: String
        let revision: String
        let family: String
        let parameters: String?
        let languages: [String]
        let capabilities: Capabilities
        let quant: String
        let role: String
        let curated: Bool?
        let minEngine: String?
        let files: [String: RawCatalogFile]
    }

    private struct RawCatalogFile: Decodable {
        let filename: String
        let size: Int64
        let sha256: String
    }

    private struct RawBenchmarkResult: Decodable {
        let accuracy: [String: RawAccuracyCell]?
        let performance: RawPerformance?
    }

    private struct RawAccuracyCell: Decodable {
        let error: Double
    }

    private struct RawPerformance: Decodable {
        let accelerated: Double?
        let cpu: Double?
    }

    // MARK: - Catalog Loading & Filtering

    private struct CatalogSnapshot {
        let visible: [Model]
        let downloads: [String: Model]
    }

    private static var cachedCatalog: CatalogSnapshot?
    private static let catalogLock = NSLock()

    private static let bundledGigaAM: [Model] = {
        guard let url = Bundle.main.url(forResource: "gigaam-onnx-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let models = try? JSONDecoder().decode([BundledGigaAMModel].self, from: data) else { return [] }
        return models.compactMap(\.model)
    }()

    /// Каталог ASR-моделей с поддержкой русского языка.
    /// Сначала берём пользовательски обновлённый `Application Support/Keyboop/models-catalog.json`,
    /// иначе — бандловый `Resources/models-catalog.json`.
    static var catalog: [Model] { catalogSnapshot.visible }

    private static var catalogSnapshot: CatalogSnapshot {
        catalogLock.withLock {
            if let cachedCatalog { return cachedCatalog }
            let bundledIDs = Set(bundledGigaAM.map(\.id))
            let available = loadCatalogFromDiskOrBundle()
            let directory = VoiceController.modelsDir
            // A cached catalog may already have dropped an installation made by an older app.
            let installed = inventory(in: directory).filter { $0.installedURL(in: directory) != nil }
            let receipts = Dictionary(installed.map { ($0.filename, $0) }, uniquingKeysWith: { first, _ in first })
            let installedIDs = Set(installed.map(\.id))
            let current = available.compactMap { model -> Model? in
                guard model.installedURL(in: directory) != nil else { return nil }
                // A file occupying a new catalog name may match the advertised size.
                // Prefer the receipted installation until the replacement is committed.
                return receipts[model.filename] ?? (installedIDs.contains(model.id) ? nil : model)
            }
            let legacy = bundledASRModels().filter { $0.installedURL(in: directory) != nil }
            var seen = bundledIDs
            let visible = sortModels(bundledGigaAM + (current + installed + legacy + available)
                .filter { seen.insert($0.id).inserted })
            let downloads = Dictionary((bundledGigaAM + available).map { ($0.id, $0) },
                                       uniquingKeysWith: { first, _ in first })
            let loaded = CatalogSnapshot(visible: visible, downloads: downloads)
            cachedCatalog = loaded
            return loaded
        }
    }

    static var cachedCatalogURL: URL {
        VoiceController.modelsDir.deletingLastPathComponent().appendingPathComponent("models-catalog.json")
    }

    private static func loadCatalogFromDiskOrBundle() -> [Model] {
        if let data = try? Data(contentsOf: cachedCatalogURL),
           let parsed = decodeRussianASRModels(from: data), !parsed.isEmpty {
            return parsed
        }
        return bundledASRModels()
    }

    private static func bundledASRModels() -> [Model] {
        guard let url = Bundle.main.url(forResource: "models-catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url), let parsed = decodeRussianASRModels(from: data),
              !parsed.isEmpty else { return fallbackCatalog }
        return parsed
    }

    private static func inventoryDirectory(in directory: URL) -> URL {
        directory.appendingPathComponent(".asr-inventory", isDirectory: true)
    }

    // A receipt has no authority outside the same safe single-file namespace as the ASR catalog.
    private static func receiptName(for model: Model) -> String {
        SHA256.hash(data: Data(model.filename.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private static func inventory(in directory: URL) -> [Model] {
        let root = inventoryDirectory(in: directory)
        guard (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false,
              let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return [] }
        return files.sorted { $0.path < $1.path }.compactMap { file in
            guard let size = modelFileSize(file), size < 256_000,
                  let data = try? Data(contentsOf: file), let model = try? JSONDecoder().decode(Model.self, from: data),
                  !model.hasModelDirectory, validComponent(model.id), validComponent(model.filename),
                  model.filename.hasSuffix(".gguf"), model.sizeBytes > 0, model.sha256.utf8.count == 64,
                  model.sha256.allSatisfy({ $0.isASCII && $0.isHexDigit }), file.lastPathComponent == receiptName(for: model),
                  model.minEngine.map({ compareSemver($0, engineVersion) != .orderedDescending }) ?? true else { return nil }
            return model
        }
    }

    private static func remember(_ model: Model, in directory: URL) throws {
        guard !model.hasModelDirectory else { return }
        let root = inventoryDirectory(in: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard try root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else {
            throw CocoaError(.fileWriteFileExists)
        }
        let file = root.appendingPathComponent(receiptName(for: model))
        try JSONEncoder().encode(model).write(to: file, options: .atomic)
    }

    // A listing can rename a GGUF without changing its ID. A stale receipt alone does not
    // authorize deleting whatever is now at that name. Hash on the download delegate queue,
    // outside transferLock, then check the same file is still there at commit.
    private struct PreviousVersion {
        let receipt: Model
        let file: stat
        let owned: Bool

        init?(_ receipt: Model, in directory: URL) {
            guard let url = ModelDownloader.modelURL(receipt.filename, in: directory) else { return nil }
            let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var file = stat()
            guard fstat(fd, &file) == 0, file.st_mode & S_IFMT == S_IFREG else { return nil }
            self.receipt = receipt
            self.file = file
            self.owned = file.st_size == receipt.sizeBytes && ModelDownloader.sha256(of: handle) == receipt.sha256
        }

        private func matches(_ now: stat) -> Bool {
            now.st_mode & S_IFMT == S_IFREG && now.st_dev == file.st_dev && now.st_ino == file.st_ino
                && now.st_size == file.st_size && now.st_mtimespec.tv_sec == file.st_mtimespec.tv_sec
                && now.st_mtimespec.tv_nsec == file.st_mtimespec.tv_nsec
        }

        func isCurrent(in lease: ModelDirectoryLease) -> Bool {
            var now = stat()
            return fstatat(lease.fd, receipt.filename, &now, AT_SYMLINK_NOFOLLOW) == 0 && matches(now)
                && now.st_ctimespec.tv_sec == file.st_ctimespec.tv_sec
                && now.st_ctimespec.tv_nsec == file.st_ctimespec.tv_nsec
        }

        // The swap itself changes ctime. Check the displaced file before allowing
        // staging cleanup in case another writer changed the path during the swap.
        func wasSwapped(to url: URL) -> Bool {
            var now = stat()
            return lstat(url.path, &now) == 0 && matches(now)
        }

        func retire(in lease: ModelDirectoryLease, keeping names: Set<String>) {
            guard isCurrent(in: lease) else { return }
            let name = receipt.filename
            if owned && !names.contains(name.lowercased()) && unlinkat(lease.fd, name, 0) != 0 {
                kbLog("model cleanup failed for prior GGUF (errno \(errno))")
                return
            }
            // Retire the old claim even when the file now belongs to somebody else.
            let folder = openat(lease.fd, ".asr-inventory", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else { return }
            defer { close(folder) }
            _ = unlinkat(folder, ModelDownloader.receiptName(for: receipt), 0)
        }
    }

    /// Backfill installations that predate local receipts before publishing a new remote listing.
    static func publishCatalog(_ encoded: Data) throws {
        let directory = VoiceController.modelsDir
        for model in catalog where !model.hasModelDirectory && model.installedURL(in: directory) != nil {
            try remember(model, in: directory)
        }
        let dst = cachedCatalogURL
        try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.write(to: dst, options: .atomic)
        invalidateCatalogCache()
    }

    static func invalidateCatalogCache() {
        catalogLock.withLock { cachedCatalog = nil }
    }

    /// Разбирает JSON каталога (schema v2), оставляя только ASR-модели с поддержкой русского языка
    /// и совместимые с текущей версией `transcribe.cpp`.
    static func decodeRussianASRModels(from data: Data, maxEngineVersion: String = engineVersion) -> [Model]? {
        guard let root = try? JSONDecoder().decode(RawCatalogRoot.self, from: data),
              root.schema == 2 else { return nil }

        let results = root.results ?? [:]
        let filtered: [Model] = root.models.compactMap { raw in
            guard raw.role == "asr", validComponent(raw.id) else { return nil }
            guard raw.languages.contains(where: { $0 == "ru" || $0.hasPrefix("ru-") }) else { return nil }
            if let minEngine = raw.minEngine, compareSemver(minEngine, maxEngineVersion) == .orderedDescending {
                return nil
            }
            guard let file = raw.files[raw.quant] ?? raw.files["Q8_0"] ?? raw.files.values.first else {
                return nil
            }
            guard file.filename.hasSuffix(".gguf"), validComponent(file.filename),
                  file.size > 0, file.sha256.utf8.count == 64, file.sha256.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                return nil
            }
            let bench = results[raw.id]
            let ruErr = bench?.accuracy?["ru"]?.error
            return Model(
                id: raw.id,
                name: raw.name,
                englishDescription: raw.description ?? "",
                repository: raw.repository,
                revision: raw.revision,
                family: raw.family,
                parameters: raw.parameters,
                languages: raw.languages,
                capabilities: raw.capabilities,
                quant: raw.quant,
                curated: raw.curated ?? false,
                minEngine: raw.minEngine,
                filename: file.filename,
                sizeBytes: file.size,
                sha256: file.sha256.lowercased(),
                ruErrorPercent: ruErr,
                accelRtf: bench?.performance?.accelerated,
                cpuRtf: bench?.performance?.cpu
            )
        }
        return sortModels(filtered)
    }

    private static func sortModels(_ models: [Model]) -> [Model] {
        models.sorted { a, b in
            let ra = recommendedOrder.firstIndex(of: a.id)
            let rb = recommendedOrder.firstIndex(of: b.id)
            switch (ra, rb) {
            case let (ia?, ib?): return ia < ib
            case (_?, nil): return true
            case (nil, _?): return false
            default: break
            }
            if a.curated != b.curated { return a.curated && !b.curated }
            let ea = a.ruErrorPercent ?? 999
            let eb = b.ruErrorPercent ?? 999
            if abs(ea - eb) > 0.05 { return ea < eb }
            return a.sizeBytes < b.sizeBytes
        }
    }

    private static func compareSemver(_ lhs: String, _ rhs: String) -> ComparisonResult {
        func parts(_ s: String) -> [Int] {
            s.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
                .split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "+" })
                .prefix(3)
                .map { Int($0) ?? 0 }
        }
        let a = parts(lhs)
        let b = parts(rhs)
        for i in 0..<max(a.count, b.count) {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va < vb { return .orderedAscending }
            if va > vb { return .orderedDescending }
        }
        return .orderedSame
    }

    /// Аварийный минимальный каталог на случай запуска вне `.app`-бандла (например, из CLI-тестов).
    private static let fallbackCatalog: [Model] = [
        Model(
            id: "gigaam-v3-e2e-rnnt",
            name: "GigaAM v3 E2E-RNN-T",
            englishDescription: "Best for Russian dictation. English may be unreliable.",
            repository: "handy-computer/gigaam-v3-e2e-rnnt-gguf",
            revision: "f719d70812344f4d0fb8c11c0887b190501a7465",
            family: "gigaam",
            parameters: "223M",
            languages: ["ru"],
            capabilities: Capabilities(streaming: false, translate: false, languageDetection: false, timestamps: true),
            quant: "Q8_0",
            curated: true,
            minEngine: "0.2.4",
            filename: "gigaam-v3-e2e-rnnt-Q8_0.gguf",
            sizeBytes: 273724832,
            sha256: "78d63b47723b7f8d78c6113a6ef983b5a86e2a86f6c273e1f5cb6967b1c4467a",
            ruErrorPercent: 5.35,
            accelRtf: 15.02,
            cpuRtf: 7.875
        ),
        Model(
            id: "parakeet-tdt-0.6b-v3",
            name: "Parakeet TDT 0.6B v3",
            englishDescription: "Fast and accurate, great overall multilingual pick",
            repository: "handy-computer/parakeet-tdt-0.6b-v3-gguf",
            revision: "85ac09ea12fc4b1112fa76810059364bc6adc9de",
            family: "parakeet",
            parameters: "627M",
            languages: ["en", "ru"],
            capabilities: Capabilities(streaming: false, translate: false, languageDetection: true, timestamps: true),
            quant: "Q8_0",
            curated: true,
            minEngine: "0.2.4",
            filename: "parakeet-tdt-0.6b-v3-Q8_0.gguf",
            sizeBytes: 739508576,
            sha256: "5859f77944efcd8eafa23a6350731960b2b55b2203df51f319665c807d802cc7",
            ruErrorPercent: 6.54,
            accelRtf: 25.065,
            cpuRtf: 13.655
        ),
        Model(
            id: "whisper-large-v3-turbo",
            name: "Whisper Large v3 Turbo",
            englishDescription: "Accurate in many languages. Slow without a GPU",
            repository: "handy-computer/whisper-large-v3-turbo-gguf",
            revision: "5eaf945c7978e564bae5b28a5b1639dd93c2bfb1",
            family: "whisper",
            parameters: "809M",
            languages: ["ru", "en"],
            capabilities: Capabilities(streaming: false, translate: false, languageDetection: true, timestamps: true),
            quant: "Q8_0",
            curated: true,
            minEngine: "0.2.4",
            filename: "whisper-large-v3-turbo-Q8_0.gguf",
            sizeBytes: 886381760,
            sha256: "b2e30cc286bc9f3aba4db9099fc7403543497c05ce7100d0d83091ddfd25a183",
            ruErrorPercent: 5.93,
            accelRtf: 3.095,
            cpuRtf: 1.43
        ),
    ]

    /// Preferences and UI use family IDs. Downloads and inference use the exact export.
    private enum GigaAMFamily: String, CaseIterable {
        case v4 = "gigaam-v4"
        case multilingual = "gigaam-multilingual-v2"

        var title: String { self == .v4 ? "GigaAM v4" : "GigaAM Multilingual v2" }

        var packageIDs: [String] {
            let root = rawValue + "-e2e-rnnt"
            return [root + "-stream-640ms-coreml", root + "-stream-640ms", root + "-coreml", root]
        }

        var packages: [Model] {
            // Only the built-in packages have a trusted shape and are eligible for replacement.
            packageIDs.compactMap { id in bundledGigaAM.first { $0.id == id } }
        }

        func row(selectedID: String, in directory: URL) -> CatalogRow? {
            let packages = self.packages
            guard let preferred = packages.first else { return nil }
            let installed = packages.filter { $0.installedURL(in: directory) != nil }
            let current = installed.first { $0.id == selectedID } ?? installed.first
            let target = installed.first(where: \.isGigaAMStream) ??
                (preferred.isGigaAMStream ? preferred : current ?? preferred)
            let needsUpdate = current != nil && (current?.id != target.id ||
                packages.contains { $0.id != target.id && $0.storedDirectory(in: directory) != nil })
            return CatalogRow(id: rawValue, name: title, installed: current, target: target,
                              needsUpdate: needsUpdate, recommended: true, directory: directory)
        }
    }

    struct CatalogRow {
        let id: String
        let name: String
        let installed: Model?
        let target: Model
        let needsUpdate: Bool
        let recommended: Bool
        fileprivate let directory: URL

        var model: Model { installed ?? target }
        var sizeBytes: Int64? {
            if let installed, let kind = installed.preparedStream,
               let root = ModelDownloader.modelURL(installed.filename, in: directory) {
                return kind.installedSize(in: root)
            }
            return model.sizeBytes > 0 ? model.sizeBytes : nil
        }
    }

    static func canonicalModelID(for id: String) -> String {
        GigaAMFamily.allCases.first { $0.packageIDs.contains(id) }?.rawValue ?? id
    }

    static func displayName(for id: String) -> String? {
        GigaAMFamily(rawValue: canonicalModelID(for: id))?.title ?? model(id: id)?.name
    }

    static func catalogRows(selectedID: String, in directory: URL = VoiceController.modelsDir) -> [CatalogRow] {
        var seen = Set<String>()
        return catalog.compactMap { package in
            let id = canonicalModelID(for: package.id)
            guard seen.insert(id).inserted else { return nil }
            if let family = GigaAMFamily(rawValue: id) { return family.row(selectedID: selectedID, in: directory) }
            let installed = package.installedURL(in: directory) == nil ? nil : package
            let target = catalogSnapshot.downloads[id] ?? package
            return CatalogRow(id: id, name: package.name, installed: installed, target: target,
                              needsUpdate: installed != nil && target.sha256 != package.sha256,
                              recommended: recommendedOrder.contains(id),
                              directory: directory)
        }
    }

    static func runtimeModel(for id: String, in directory: URL = VoiceController.modelsDir) -> Model? {
        if let family = GigaAMFamily(rawValue: canonicalModelID(for: id)) {
            let packages = family.packages
            if let exact = packages.first(where: { $0.id == id }), exact.installedURL(in: directory) != nil {
                return exact
            }
            return packages.first { $0.installedURL(in: directory) != nil }
        }
        guard let package = model(id: id), package.installedURL(in: directory) != nil else { return nil }
        return package
    }

    static func model(id: String) -> Model? {
        if let family = GigaAMFamily(rawValue: id) { return runtimeModel(for: id) ?? family.packages.first }
        return catalog.first(where: { $0.id == id })
    }

    private static func validComponent(_ value: String) -> Bool {
        let ascii = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        guard let first = value.unicodeScalars.first, ascii.contains(first), value.utf8.count <= 255 else { return false }
        let allowed = ascii.union(CharacterSet(charactersIn: "-_."))
        return value.unicodeScalars.allSatisfy(allowed.contains)
    }

    private static func modelURL(_ name: String, in directory: URL) -> URL? {
        guard validComponent(name) else { return nil }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let url = root.appendingPathComponent(name)
        guard url.resolvingSymlinksInPath().path == url.path,
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
        return url
    }

    private static func installationURL(_ name: String, in directory: URL) throws -> URL {
        guard let url = modelURL(name, in: directory) else {
            let target = directory.appendingPathComponent(name)
            throw CocoaError(.fileWriteFileExists, userInfo: [NSURLErrorKey: target, NSFilePathErrorKey: target.path])
        }
        return url
    }

    private static func modelFileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        return size
    }

    private static func legacyModelURL(for id: String, in directory: URL, ggufSize: Int64?) -> URL? {
        guard validComponent(id) else { return nil }
        if let file = modelURL("\(id).gguf", in: directory), let size = modelFileSize(file),
           ggufSize.map({ $0 == size }) ?? hasLegacyHeader(file, size: size) { return file }
        // Only old Whisper releases used GGML. A .bin file cannot stand in for a catalogued GGUF.
        guard ggufSize == nil, let file = modelURL("ggml-\(id).bin", in: directory),
              let size = modelFileSize(file), hasLegacyHeader(file, size: size) else { return nil }
        return file
    }

    // Older or manually installed files have no expected catalog size. Verify bounded header
    // fields and enough room for the sections they declare, without reading the full weights.
    private static func hasLegacyHeader(_ file: URL, size: Int64) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 56), header.count == 56 else { return false }
        func word(_ index: Int) -> Int64 {
            header.withUnsafeBytes { Int64(Int32(littleEndian: $0.loadUnaligned(fromByteOffset: index * 4, as: Int32.self))) }
        }
        if file.pathExtension == "gguf" {
            guard header.starts(with: "GGUF".utf8), (2...3).contains(word(1)) else { return false }
            func count(at offset: Int) -> Int64 {
                header.withUnsafeBytes { Int64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: Int64.self)) }
            }
            let tensors = count(at: 8), metadata = count(at: 16), firstKeyLength = count(at: 24)
            // Each tensor descriptor needs at least 24 bytes. Each metadata field needs
            // a string length, a type and at least one value byte. Reserve a tensor data byte.
            return tensors > 0 && tensors <= (size - 25) / 24
                && metadata > 0 && metadata <= (size - 25 - tensors * 24) / 13
                && firstKeyLength > 0 && firstKeyLength <= size - 37
        }

        // whisper.cpp stores eleven Int32 parameters followed by the mel filter dimensions.
        guard header.starts(with: [0x6c, 0x6d, 0x67, 0x67]), (1...10).allSatisfy({ word($0) > 0 }),
              word(3) == word(7), word(3) % word(4) == 0, word(7) % word(8) == 0,
              word(11) >= 0, word(12) == word(10), word(13) > 0 else { return false }
        let filterElements = word(12) * word(13)
        guard filterElements <= (size - 60) / 4 else { return false }
        let vocabOffset = 56 + filterElements * 4
        do {
            try handle.seek(toOffset: UInt64(vocabOffset))
            guard let bytes = try handle.read(upToCount: 4), bytes.count == 4 else { return false }
            let tokens = bytes.withUnsafeBytes { Int64(Int32(littleEndian: $0.loadUnaligned(as: Int32.self))) }
            // Token length words must fit, with bytes left for at least a tensor header and its data.
            return tokens > 0 && tokens <= (size - vocabOffset - 4 - 13) / 4
        } catch { return false }
    }

    private static func candidates(for id: String) -> [URL] {
        guard validComponent(id) else { return [] }
        var names = [String]()
        if let entry = model(id: id) { names.append(entry.filename) }
        names.append("\(id).gguf")
        names.append("ggml-\(id).bin")
        return names.compactMap { modelURL($0, in: VoiceController.modelsDir) }
    }

    static func resolvedModelPath(for id: String) -> String {
        let directory = VoiceController.modelsDir
        if GigaAMFamily(rawValue: canonicalModelID(for: id)) != nil {
            return runtimeModel(for: id, in: directory)?.installedURL(in: directory)?.path ?? ""
        }
        if let entry = model(id: id) {
            return entry.installedURL(in: directory)?.path ?? ""
        }
        // Older preferences can store the file's basename instead of the catalog ID.
        let expectedSize = catalog.first { $0.filename == "\(id).gguf" }?.sizeBytes
        return legacyModelURL(for: id, in: directory, ggufSize: expectedSize)?.path ?? ""
    }

    static func firstInstalledModelId() -> String? {
        let directory = VoiceController.modelsDir
        return catalogRows(selectedID: "", in: directory).first(where: { $0.installed != nil })?.id
            ?? legacyWhisperIDs.first { !resolvedModelPath(for: $0).isEmpty }
    }

    func isInstalled(_ id: String) -> Bool {
        !Self.resolvedModelPath(for: id).isEmpty
    }

    /// v4's bilingual encoder does not expose a language vector. Multilingual v2 does.
    static func languageChoices(for id: String) -> [String] {
        guard let model = model(id: id) else { return ["auto", "ru", "en"] }
        if model.languages.count == 1 || (model.hasModelDirectory && !model.supportsRussianEnglishHint) {
            return ["auto"]
        }
        let choices = model.supportsRussianEnglishHint ? ["auto", VoiceRecognitionLanguage.russianEnglish] : ["auto"]
        return choices + model.languages.filter { $0 != "auto" && $0 != VoiceRecognitionLanguage.russianEnglish }
    }

    static func languageHint(_ preferred: String, for id: String) -> String {
        languageChoices(for: id).contains(preferred) ? preferred : "auto"
    }

    // MARK: - Online Catalog Refresh (Explicit User Action Only)

    /// Обновляет список русских ASR-моделей из upstream-каталога Handy, сохраняя отфильтрованную
    /// копию в `Application Support/Keyboop/models-catalog.json`. Запускается ТОЛЬКО по кнопке.
    func refreshCatalog(completion: @escaping (Result<Int, Error>) -> Void) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 30
        let session = URLSession(configuration: cfg)
        session.dataTask(with: Self.upstreamCatalogURL) { data, response, error in
            if let error {
                DispatchQueue.main.async { completion(.failure(error)) }
                return
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                let err = NSError(domain: "Keyboop.Catalog", code: http.statusCode,
                                  userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            guard let data,
                  let decoded = Self.decodeRussianASRModels(from: data), !decoded.isEmpty,
                  let rawRoot = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = rawRoot["models"] as? [[String: Any]] else {
                let err = NSError(domain: "Keyboop.Catalog", code: -1,
                                  userInfo: [NSLocalizedDescriptionKey: "Неверный формат каталога моделей"])
                DispatchQueue.main.async { completion(.failure(err)) }
                return
            }
            // Сохраняем в кэш только русскоязычные ASR-модели (экономим место и парсинг на старте).
            let ruIds = Set(decoded.map(\.id))
            let filteredModels = models.filter { ($0["id"] as? String).map(ruIds.contains) == true }
            var compact: [String: Any] = [
                "schema": rawRoot["schema"] ?? 2,
                "transcribeCpp": rawRoot["transcribeCpp"] ?? Self.engineVersion,
                "models": filteredModels
            ]
            if let rawResults = rawRoot["results"] as? [String: Any] {
                compact["results"] = rawResults.filter { ruIds.contains($0.key) }
            }
            do {
                let encoded = try JSONSerialization.data(withJSONObject: compact, options: [.prettyPrinted])
                try Self.publishCatalog(encoded)
                let count = Self.catalog.count
                kbLog("catalog refreshed: \(count) Russian ASR models")
                DispatchQueue.main.async { completion(.success(count)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }.resume()
    }

    // MARK: - Model Downloading

    /// Held from staging allocation through promotion and sibling cleanup. Dev and
    /// production share this directory. A process exit releases the kernel lock.
    private final class ModelDirectoryLease {
        let fd: Int32

        init(_ directory: URL) throws {
            let descriptor = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
                let reason = errno
                close(descriptor)
                throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO)
            }
            fd = descriptor
        }

        deinit { close(fd) }
    }

    private static let stagingPrefix = ".download-v2-"

    /// Legacy builds lack ownership locks. A directory created before this boot
    /// cannot belong to a running legacy transfer (each attempt creates a fresh UUID).
    private static func reapAbandonedDownloads(in directory: URL, lease: ModelDirectoryLease) {
        withExtendedLifetime(lease) {
            let fm = FileManager.default
            guard let entries = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
            var boot = timeval()
            var length = MemoryLayout.size(ofValue: boot)
            let bootTime = sysctlbyname("kern.boottime", &boot, &length, nil, 0) == 0 ? boot.tv_sec : 0
            for url in entries {
                let name = url.lastPathComponent
                guard name.hasPrefix(".download-") else { continue }
                let managed = name.hasPrefix(stagingPrefix)
                let suffix = String(name.dropFirst((managed ? stagingPrefix : ".download-").count))
                var node = stat()
                guard UUID(uuidString: suffix)?.uuidString == suffix, lstat(url.path, &node) == 0,
                      node.st_mode & S_IFMT == S_IFDIR,
                      managed || (node.st_birthtimespec.tv_sec > 0 && node.st_birthtimespec.tv_sec < bootTime) else { continue }
                do { try fm.removeItem(at: url) }
                catch { kbLog("Could not remove interrupted model transfer: \(error.localizedDescription)") }
            }
        }
    }

    private final class Transfer {
        let requestedID: String
        let model: Model
        let staging: URL
        var lease: ModelDirectoryLease?
        let artifacts: [Artifact]
        let onProgress: (Double) -> Void
        let onFailure: ((String) -> Void)?
        let onDone: (Bool) -> Void
        let installer: GigaAMStreamInstaller?
        var index = 0
        var receivedBytes: Int64 = 0
        var progress = 0.0
        var candidates: [URL]
        var task: URLSessionDownloadTask?
        var previousVersions: [PreviousVersion] = []
        var lastError: Error?

        init(id: String, model: Model, staging: URL, lease: ModelDirectoryLease, onProgress: @escaping (Double) -> Void,
             onFailure: ((String) -> Void)?, onDone: @escaping (Bool) -> Void) {
            self.requestedID = id
            self.model = model
            self.staging = staging
            self.lease = lease
            self.artifacts = model.artifacts
            self.onProgress = onProgress
            self.onFailure = onFailure
            self.onDone = onDone
            self.candidates = artifacts.first.map { model.downloadURLs(for: $0) } ?? []
            self.installer = model.preparedStream == nil ? nil : GigaAMStreamInstaller()
        }
    }

    private var session: URLSession!
    private let transferLock = NSLock()
    private var transfer: Transfer?
    var downloadingName: String? { transferLock.withLock { transfer?.requestedID } }

    override init() {
        super.init()
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 3600
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        let directory = VoiceController.modelsDir
        if let lease = try? ModelDirectoryLease(directory) {
            Self.reapAbandonedDownloads(in: directory, lease: lease)
        }
    }

    func download(_ id: String, progress: @escaping (Double) -> Void, onFailure: ((String) -> Void)? = nil,
                  done: @escaping (Bool) -> Void) {
        let directory = VoiceController.modelsDir
        let family = GigaAMFamily(rawValue: id)
        let target = family?.row(selectedID: id, in: directory)?.target ?? Self.catalogSnapshot.downloads[id]
        guard let model = target else {
            kbLog("model download unknown id: \(id)")
            DispatchQueue.main.async {
                done(false)
                onFailure?(CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: id]).localizedDescription)
            }
            return
        }
        transferLock.withLock {
            if let previous = transfer {
                previous.task?.cancel()
                previous.installer?.cancel()
                finish(previous, ok: false)
            }
            let staging = directory.appendingPathComponent(Self.stagingPrefix + UUID().uuidString, isDirectory: true)
            let lease: ModelDirectoryLease
            do {
                lease = try ModelDirectoryLease(directory)
                _ = try Self.installationURL(model.filename, in: directory)
                Self.reapAbandonedDownloads(in: directory, lease: lease)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            } catch {
                kbLog("model download staging error \(id): \(error)")
                DispatchQueue.main.async {
                    done(false)
                    onFailure?(error.localizedDescription)
                }
                return
            }
            let next = Transfer(id: id, model: model, staging: staging, lease: lease, onProgress: progress, onFailure: onFailure, onDone: done)
            transfer = next
            if family != nil, model.installedURL(in: directory) != nil {
                // Older builds could install multiple exports. Reuse the complete stream.
                DispatchQueue.global(qos: .userInitiated).async {
                    self.transferLock.withLock {
                        guard self.transfer === next else { return }
                        self.finishFamilyInstallation(next)
                    }
                }
            } else if let installer = next.installer, let kind = model.preparedStream {
                installer.prepare(coreML: model.usesCoreML, in: staging, progress: { value in
                    self.transferLock.withLock {
                        guard self.transfer === next else { return }
                        DispatchQueue.main.async { progress(value) }
                    }
                }, completion: { result in
                    self.transferLock.withLock {
                        guard self.transfer === next else { return }
                        do {
                            try result.get()
                            try kind.recordInstallation(in: staging)
                            self.install(next)
                        } catch {
                            kbLog("GigaAM stream installation: \(error.localizedDescription)")
                            self.finish(next, ok: false, error: error)
                        }
                    }
                })
            } else {
                startNextCandidate(next)
            }
        }
    }

    // These helpers run with transferLock held. Hashing happens outside the lock.
    private func startNextCandidate(_ current: Transfer) {
        guard !current.candidates.isEmpty else {
            kbLog("model download FAILED \(current.model.id): all sources exhausted")
            finish(current, ok: false, error: current.lastError ?? URLError(.resourceUnavailable))
            return
        }
        let url = current.candidates.removeFirst()
        kbLog("model download start: \(current.model.id) \(current.artifacts[current.index].filename) -> \(url.host ?? "?")")
        current.task = session.downloadTask(with: url)
        current.task?.resume()
    }

    private func failOrFallback(_ current: Transfer, _ reason: String) {
        kbLog("model download error \(current.model.id): \(reason)")
        current.lastError = NSError(domain: "Keyboop.ModelDownload", code: 1,
                                    userInfo: [NSLocalizedDescriptionKey: reason])
        startNextCandidate(current)
    }

    private func finish(_ current: Transfer, ok: Bool, notify: Bool = true, error: Error? = nil) {
        transfer = nil
        try? FileManager.default.removeItem(at: current.staging)
        current.lease = nil
        if notify {
            DispatchQueue.main.async {
                current.onDone(ok)
                if let error { current.onFailure?(error.localizedDescription) }
            }
        }
    }

    private func installGGUF(_ current: Transfer, at dest: URL) throws {
        guard let lease = current.lease else { throw CocoaError(.fileWriteUnknown) }
        let model = current.model
        let source = current.staging.appendingPathComponent(model.filename)
        let directory = VoiceController.modelsDir
        let receipts = Self.inventory(in: directory)
        let previous = current.previousVersions.first { $0.receipt.filename == model.filename }

        // Staging is on the same volume. An atomic swap leaves the old weights there until
        // the receipt is committed. Without a verified owner even an existing regular
        // file is off limits. RENAME_EXCL enforces this at the instant of the move.
        var verified = stat()
        guard lstat(source.path, &verified) == 0, verified.st_mode & S_IFMT == S_IFREG,
              verified.st_size == model.sizeBytes else { throw CocoaError(.fileReadCorruptFile) }
        if let previous {
            guard previous.owned, receipts.contains(previous.receipt), previous.isCurrent(in: lease) else {
                throw CocoaError(.fileWriteFileExists)
            }
        }
        let flags = UInt32(previous == nil ? RENAME_EXCL : RENAME_SWAP)
        guard renamex_np(source.path, dest.path, flags) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        do {
            if let previous, !previous.wasSwapped(to: source) { throw CocoaError(.fileWriteFileExists) }
            try Self.remember(model, in: directory)
        } catch {
            var now = stat()
            if lstat(dest.path, &now) == 0, now.st_dev == verified.st_dev, now.st_ino == verified.st_ino {
                if renamex_np(dest.path, source.path, flags) != 0 { kbLog("model rollback failed (errno \(errno))") }
            }
            Self.invalidateCatalogCache()
            throw error
        }
        guard !current.previousVersions.isEmpty else { return }
        let retained = Set(Self.catalogSnapshot.downloads.values.map { $0.filename.lowercased() })
        for previous in current.previousVersions where previous.receipt.filename != model.filename && receipts.contains(previous.receipt) {
            previous.retire(in: lease, keeping: retained)
        }
    }

    private func install(_ current: Transfer) {
        do {
            let dest = try Self.installationURL(current.model.filename, in: VoiceController.modelsDir)
            let files = FileManager.default
            if !current.model.hasModelDirectory {
                try installGGUF(current, at: dest)
            } else if files.fileExists(atPath: dest.path) {
                guard try files.attributesOfItem(atPath: dest.path)[.type] as? FileAttributeType == .typeDirectory else {
                    throw CocoaError(.fileWriteFileExists)
                }
                try current.model.keepSidecars(from: dest, in: current.staging)
                _ = try files.replaceItemAt(dest, withItemAt: current.staging)
            } else {
                try files.moveItem(at: current.staging, to: dest)
            }
            Self.invalidateCatalogCache()
            kbLog("model downloaded+verified: \(current.model.id)")
            finishFamilyInstallation(current)
        } catch {
            kbLog("model install error \(current.model.id): \(error)")
            finish(current, ok: false, error: error)
        }
    }

    /// Commit the verified replacement first. A crash during cleanup leaves a usable
    /// package and the same Update action can finish without repeating the transfer.
    private func finishFamilyInstallation(_ current: Transfer) {
        let directory = VoiceController.modelsDir
        if let family = GigaAMFamily(rawValue: current.requestedID) {
            guard current.model.installedURL(in: directory) != nil else {
                finish(current, ok: false, error: CocoaError(.fileReadCorruptFile))
                return
            }
            do {
                for sibling in family.packages where sibling.id != current.model.id {
                    try sibling.removeStoredPackage(in: directory)
                }
            } catch {
                kbLog("model cleanup error \(family.rawValue): \(error)")
                finish(current, ok: false, error: error)
                return
            }
        }
        finish(current, ok: true)
    }

    @discardableResult
    func cancel(_ id: String? = nil) -> Bool {
        transferLock.withLock {
            guard let current = transfer else { return false }
            if let id, Self.canonicalModelID(for: id) != Self.canonicalModelID(for: current.requestedID) { return false }
            current.task?.cancel()
            current.installer?.cancel()
            finish(current, ok: false, notify: false)
            return true
        }
    }

    private func reportProgress(_ current: Transfer, byteCount: Int64) {
        let total = current.receivedBytes + min(byteCount, current.artifacts[current.index].size)
        let progress = min(1, Double(total) / Double(current.model.sizeBytes))
        guard progress > current.progress else { return }
        current.progress = progress
        DispatchQueue.main.async { current.onProgress(progress) }
    }

    private func acceptArtifact(_ artifact: Artifact, from location: URL, for current: Transfer) {
        do {
            let destination = current.staging.appendingPathComponent(artifact.installPath)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            failOrFallback(current, error.localizedDescription)
            return
        }
        reportProgress(current, byteCount: artifact.size)
        current.receivedBytes += artifact.size
        current.index += 1
        if current.index == current.artifacts.count {
            install(current)
            return
        }
        current.candidates = current.model.downloadURLs(for: current.artifacts[current.index])
        startNextCandidate(current)
    }

    func delete(_ id: String, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let ok = self.transferLock.withLock {
                if let current = self.transfer, Self.canonicalModelID(for: id) == Self.canonicalModelID(for: current.requestedID) {
                    return false
                }
                // The active local transfer already owns this directory.
                guard let lease = self.transfer?.lease ?? (try? ModelDirectoryLease(VoiceController.modelsDir)) else { return false }
                defer { withExtendedLifetime(lease) {} }
                if let family = GigaAMFamily(rawValue: id) {
                    do {
                        for package in family.packages { try package.removeStoredPackage(in: VoiceController.modelsDir) }
                        return true
                    } catch {
                        kbLog("model delete error \(id): \(error)")
                        return false
                    }
                }
                if let package = Self.model(id: id), package.hasModelDirectory {
                    do {
                        try package.removeStoredPackage(in: VoiceController.modelsDir)
                        return true
                    } catch { return false }
                }
                let directory = VoiceController.modelsDir
                let receipts = Self.inventory(in: directory).filter { $0.id == id }
                let paths = Self.candidates(for: id) + receipts.compactMap { Self.modelURL($0.filename, in: directory) }
                guard !paths.isEmpty else { return false }
                var removed = true
                for path in Set(paths.map(\.path)) where FileManager.default.fileExists(atPath: path) {
                    do {
                        // Catalogued single-file models never own a directory at this path.
                        guard try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType == .typeRegular
                        else { removed = false; continue }
                        try FileManager.default.removeItem(atPath: path)
                        kbLog("model deleted: \(URL(fileURLWithPath: path).lastPathComponent)")
                    } catch {
                        removed = false
                        kbLog("model delete error \(id): \(error)")
                    }
                }
                if removed {
                    for model in receipts {
                        try? FileManager.default.removeItem(at: Self.inventoryDirectory(in: directory)
                            .appendingPathComponent(Self.receiptName(for: model)))
                    }
                    Self.invalidateCatalogCache()
                }
                return removed
            }
            DispatchQueue.main.async { completion(ok) }
        }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        transferLock.withLock {
            guard let current = transfer, downloadTask == current.task else { return }
            reportProgress(current, byteCount: totalBytesWritten)
        }
    }

    func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let pending = transferLock.withLock { () -> (Artifact, Model)? in
            guard let current = transfer, downloadTask == current.task else { return nil }
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                failOrFallback(current, "HTTP \(http.statusCode)")
                return nil
            }
            return (current.artifacts[current.index], current.model)
        }
        guard let (artifact, model) = pending else { return }
        let size = (try? location.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        let verified = size.map(Int64.init) == artifact.size && Self.sha256(ofFileAt: location) == artifact.sha256
        var previous: [PreviousVersion] = []
        if verified && !model.hasModelDirectory {
            let directory = VoiceController.modelsDir
            previous = Self.inventory(in: directory)
                .filter { $0.id == model.id }
                .compactMap { PreviousVersion($0, in: directory) }
        }
        transferLock.withLock {
            guard let current = transfer, downloadTask == current.task else { return }
            if verified {
                current.previousVersions = previous
                acceptArtifact(artifact, from: location, for: current)
            } else {
                failOrFallback(current, "size or SHA-256 mismatch for \(artifact.filename)")
            }
        }
    }

    static func sha256(ofFileAt url: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
        return sha256(of: fh)
    }

    private static func sha256(of fh: FileHandle) -> String? {
        var hasher = SHA256()
        do {
            while let chunk = try fh.read(upToCount: 1 << 20), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch {
            return nil
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        transferLock.withLock {
            guard let current = transfer, task == current.task else { return }
            failOrFallback(current, error.localizedDescription)
        }
    }
}
