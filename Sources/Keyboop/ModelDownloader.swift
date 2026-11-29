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

    struct Artifact: Decodable, Equatable {
        let path: String
        let size: Int64
        let sha256: String

        var filename: String { (path as NSString).lastPathComponent }
        var installPath: String {
            guard let package = path.range(of: ".mlpackage/") else { return filename }
            return "encoder.mlpackage/" + path[package.upperBound...]
        }
    }

    struct GigaAMFiles: Decodable, Equatable {
        struct CoreMLFiles: Decodable, Equatable {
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

    struct StreamingFiles: Decodable, Equatable {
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
    enum PreparedStream: String, Decodable {
        case onnx, coreML

        var supported: Bool {
            #if arch(arm64)
            if #available(macOS 14, *) { return self == .onnx || ModelDownloader.supportsGigaAMCoreML }
            #endif
            return false
        }

        private var requiredPaths: [String] {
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

    struct Model: Identifiable, Equatable {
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

        private var packageEntries: Set<String> {
            var names = Set(artifacts.map { String($0.installPath.split(separator: "/")[0]) })
            if preparedStream != nil {
                names = ["frontend.onnx", "decoder.onnx", "joint.onnx", "tokenizer.model", "stream-install.json",
                         usesCoreML ? "encoder.mlpackage" : "encoder.onnx"]
            }
            if usesCoreML { names.insert("encoder.mlmodelc") }
            return names
        }

        /// A partial export can still occupy gigabytes. Its known filenames identify
        /// model data even if a previous transfer never completed.
        fileprivate func storedDirectory(in directory: URL) -> URL? {
            guard hasModelDirectory, let root = ModelDownloader.modelURL(filename, in: directory),
                  let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
            return packageEntries.isDisjoint(with: names) ? nil : root
        }

        fileprivate func removeStoredPackage(in directory: URL) throws {
            guard let root = storedDirectory(in: directory) else { return }
            let fm = FileManager.default
            let entries = packageEntries
            for name in try fm.contentsOfDirectory(atPath: root.path) where entries.contains(name) {
                try fm.removeItem(at: root.appendingPathComponent(name))
            }
            // rmdir atomically removes only empty directories. Preserve any unrelated file.
            if rmdir(root.path) != 0, errno != ENOTEMPTY && errno != ENOENT {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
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

    private static var cachedCatalog: [Model]?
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
    static var catalog: [Model] {
        catalogLock.withLock {
            if let cachedCatalog { return cachedCatalog }
            let bundledIDs = Set(bundledGigaAM.map(\.id))
            let loaded = sortModels(bundledGigaAM + loadCatalogFromDiskOrBundle().filter { !bundledIDs.contains($0.id) })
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
        if let url = Bundle.main.url(forResource: "models-catalog", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let parsed = decodeRussianASRModels(from: data), !parsed.isEmpty {
            return parsed
        }
        return fallbackCatalog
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
            return CatalogRow(id: id, name: package.name,
                              installed: package.installedURL(in: directory) == nil ? nil : package,
                              target: package, needsUpdate: false, recommended: recommendedOrder.contains(id),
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
                let dst = Self.cachedCatalogURL
                try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                try encoded.write(to: dst, options: .atomic)
                Self.invalidateCatalogCache()
                let count = Self.catalog.count
                kbLog("catalog refreshed: \(count) Russian ASR models")
                DispatchQueue.main.async { completion(.success(count)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }.resume()
    }

    // MARK: - Model Downloading

    private final class Transfer {
        let requestedID: String
        let model: Model
        let staging: URL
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
        var lastError: Error?

        init(id: String, model: Model, staging: URL, onProgress: @escaping (Double) -> Void,
             onFailure: ((String) -> Void)?, onDone: @escaping (Bool) -> Void) {
            self.requestedID = id
            self.model = model
            self.staging = staging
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
    }

    func download(_ id: String, progress: @escaping (Double) -> Void, onFailure: ((String) -> Void)? = nil,
                  done: @escaping (Bool) -> Void) {
        let directory = VoiceController.modelsDir
        let family = GigaAMFamily(rawValue: id)
        let target = family?.row(selectedID: id, in: directory)?.target ?? Self.model(id: id)
        guard let model = target else {
            kbLog("model download unknown id: \(id)")
            DispatchQueue.main.async { done(false) }
            return
        }
        transferLock.withLock {
            if let previous = transfer {
                previous.task?.cancel()
                previous.installer?.cancel()
                finish(previous, ok: false)
            }
            let staging = VoiceController.modelsDir.appendingPathComponent(".download-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
            } catch {
                kbLog("model download staging error \(id): \(error)")
                DispatchQueue.main.async {
                    done(false)
                    onFailure?(error.localizedDescription)
                }
                return
            }
            let next = Transfer(id: id, model: model, staging: staging, onProgress: progress, onFailure: onFailure, onDone: done)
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
        if notify {
            DispatchQueue.main.async {
                current.onDone(ok)
                if let error { current.onFailure?(error.localizedDescription) }
            }
        }
    }

    private func install(_ current: Transfer) {
        guard let dest = Self.modelURL(current.model.filename, in: VoiceController.modelsDir) else {
            finish(current, ok: false)
            return
        }
        let source = !current.model.hasModelDirectory
            ? current.staging.appendingPathComponent(current.model.filename)
            : current.staging
        do {
            let files = FileManager.default
            if files.fileExists(atPath: dest.path) {
                _ = try files.replaceItemAt(dest, withItemAt: source)
            } else {
                try files.moveItem(at: source, to: dest)
            }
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
                if let family = GigaAMFamily(rawValue: id) {
                    do {
                        for package in family.packages { try package.removeStoredPackage(in: VoiceController.modelsDir) }
                        return true
                    } catch {
                        kbLog("model delete error \(id): \(error)")
                        return false
                    }
                }
                let paths = Self.candidates(for: id)
                guard !paths.isEmpty else { return false }
                var removed = true
                for path in Set(paths.map(\.path)) where FileManager.default.fileExists(atPath: path) {
                    do {
                        try FileManager.default.removeItem(atPath: path)
                        kbLog("model deleted: \(URL(fileURLWithPath: path).lastPathComponent)")
                    } catch {
                        removed = false
                        kbLog("model delete error \(id): \(error)")
                    }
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
        let artifact = transferLock.withLock { () -> Artifact? in
            guard let current = transfer, downloadTask == current.task else { return nil }
            if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                failOrFallback(current, "HTTP \(http.statusCode)")
                return nil
            }
            return current.artifacts[current.index]
        }
        guard let artifact else { return }
        let size = (try? location.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        let verified = size.map(Int64.init) == artifact.size && Self.sha256(ofFileAt: location) == artifact.sha256
        transferLock.withLock {
            guard let current = transfer, downloadTask == current.task else { return }
            if verified {
                acceptArtifact(artifact, from: location, for: current)
            } else {
                failOrFallback(current, "size or SHA-256 mismatch for \(artifact.filename)")
            }
        }
    }

    static func sha256(ofFileAt url: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? fh.close() }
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
