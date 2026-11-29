import Darwin
import Foundation
import CoreML
import Metal

/// Full-context GigaAM RNN-T recognition using the bundled ONNX Runtime.
/// Each instance is confined to the transcription queue except for cancellation.
final class GigaAMONNX {
    private struct API {
        typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, Int32) -> OpaquePointer?
        typealias OpenCoreML = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, Int32, Bool) -> OpaquePointer?
        typealias Close = @convention(c) (OpaquePointer) -> Void
        typealias Run = @convention(c) (OpaquePointer, UnsafePointer<Float>, Int32, Int32) -> UnsafePointer<CChar>?
        typealias Abort = @convention(c) (OpaquePointer, Bool) -> Void

        let open: Open
        let openCoreML: OpenCoreML
        let close: Close
        let run: Run
        let abort: Abort

        init?() {
            let library = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/sage/libKeyboopGigaAM.dylib")
            guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else {
                if let error = dlerror() { kbLog("GigaAM: \(String(cString: error))") }
                return nil
            }
            guard let open = dlsym(handle, "keyboop_gigaam_open"),
                  let openCoreML = dlsym(handle, "keyboop_gigaam_open_coreml"),
                  let close = dlsym(handle, "keyboop_gigaam_close"),
                  let run = dlsym(handle, "keyboop_gigaam_run"),
                  let abort = dlsym(handle, "keyboop_gigaam_abort") else {
                dlclose(handle)
                return nil
            }
            self.open = unsafeBitCast(open, to: Open.self)
            self.openCoreML = unsafeBitCast(openCoreML, to: OpenCoreML.self)
            self.close = unsafeBitCast(close, to: Close.self)
            self.run = unsafeBitCast(run, to: Run.self)
            self.abort = unsafeBitCast(abort, to: Abort.self)
        }
    }

    private static let api = API()
    private let maxSamples: Int
    let backend: String
    private let api: API
    private let handle: OpaquePointer
    private let languages: [String]

    init?(directory: String, model: ModelDownloader.Model, threads: Int, forceCPU: Bool = false) {
        guard let api = Self.api, let files = model.gigaAMFiles else { return nil }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        let advance = root.appendingPathComponent(files.advance.filename).path
        let tokenizer = root.appendingPathComponent(files.tokenizer.filename).path
        if files.coreML != nil {
            let cpuOnly = forceCPU || MTLCreateSystemDefaultDevice() == nil
            guard let loaded = Self.loadCoreML(in: root, open: { url in
                api.openCoreML(url.path, advance, tokenizer, Int32(threads), cpuOnly)
            }) else { return nil }
            self.handle = loaded
            backend = cpuOnly ? "coreml-cpu" : "coreml-cpu+gpu"
            maxSamples = 16 * 16_000
        } else {
            let encoder = root.appendingPathComponent(files.encoder.filename).path
            guard let handle = api.open(encoder, advance, tokenizer, Int32(threads)) else { return nil }
            self.handle = handle
            backend = "onnx-cpu"
            maxSamples = 20 * 16_000
        }
        self.api = api
        self.languages = model.languages
    }

    private static func loadCoreML(in root: URL, open: (URL) -> OpaquePointer?) -> OpaquePointer? {
        let fm = FileManager.default
        let package = root.appendingPathComponent("encoder.mlpackage", isDirectory: true)
        let cached = root.appendingPathComponent("encoder.mlmodelc", isDirectory: true)
        if fm.fileExists(atPath: cached.path), let handle = open(cached) { return handle }
        do {
            // The compiler returns a private temporary directory. Publish only complete results.
            let compiled = try MLModel.compileModel(at: package)
            defer { try? fm.removeItem(at: compiled) }
            if fm.fileExists(atPath: cached.path) {
                _ = try fm.replaceItemAt(cached, withItemAt: compiled)
            } else {
                try fm.moveItem(at: compiled, to: cached)
            }
        } catch {
            kbLog("GigaAM Core ML: \(error.localizedDescription)")
        }
        return fm.fileExists(atPath: cached.path) ? open(cached) : nil
    }

    deinit { api.close(handle) }

    func setAborted(_ value: Bool) { api.abort(handle, value) }

    func transcribe(samples: [Float], language: String) -> String? {
        guard !samples.isEmpty else { return "" }
        let code = language.split(separator: "-").first.map(String.init) ?? language
        // The export uses slot 0 for auto, followed by the languages in model configuration order.
        let slot = Int32(languages.firstIndex(of: code).map { $0 + 1 } ?? 0)
        return samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return "" }
            var offset = 0
            var text: [String] = []
            while offset < buffer.count {
                let end = chunkEnd(buffer, start: offset)
                guard let result = api.run(handle, base + offset, Int32(end - offset), slot) else { return nil }
                let piece = String(cString: result)
                    .replacingOccurrences(of: "▁", with: " ")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { text.append(piece) }
                offset = end
            }
            return text.joined(separator: " ")
        }
    }

    private func chunkEnd(_ samples: UnsafeBufferPointer<Float>, start: Int) -> Int {
        let remaining = samples.count - start
        guard remaining > maxSamples else { return samples.count }
        let chunks = (remaining + maxSamples - 1) / maxSamples
        let middle = start + remaining / chunks
        let low = max(middle - 8_000, samples.count - (chunks - 1) * maxSamples)
        let high = min(middle + 8_000, start + maxSamples)
        let window = 1_600
        guard low + window <= high else { return middle }
        var best = middle
        var quietest = Float.infinity
        for offset in stride(from: low, through: high - window, by: 320) {
            var energy: Float = 0
            for sample in samples[offset..<(offset + window)] where sample.isFinite {
                energy += sample * sample
            }
            if energy < quietest {
                quietest = energy
                best = offset + window / 2
            }
        }
        return best
    }
}
