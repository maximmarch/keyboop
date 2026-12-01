import Darwin
import Foundation
import CoreML
import Metal

/// Full-context and stateful streaming GigaAM RNN-T recognition.
/// Each instance is confined to the transcription queue except for cancellation.
final class GigaAMONNX {
    /// Each asynchronous Metal prediction owns its inputs. A late framework completion
    /// can only finish that request, even if a new utterance has already started.
    private final class Prediction {
        private final class Request {
            var task: Task<Void, Never>?
            var finished = false
            var output: MLFeatureProvider?
        }

        private let condition = NSCondition()
        private var current: Request?
        private var cancelled = false

        func setCancelled(_ value: Bool) {
            condition.lock()
            cancelled = value
            let task = value ? current?.task : nil
            if value {
                condition.broadcast()
            }
            condition.unlock()
            task?.cancel()
        }

        @available(macOS 14, *)
        func run(_ model: MLModel, inputs: MLDictionaryFeatureProvider) -> MLFeatureProvider? {
            condition.lock()
            defer { condition.unlock() }
            guard !cancelled else { return nil }
            let request = Request()
            current = request
            request.task = Task.detached {
                let output = try? await model.prediction(from: inputs)
                self.complete(request, output: output)
            }
            while !request.finished && !cancelled { condition.wait() }
            current = nil
            request.task = nil
            return cancelled ? nil : request.output
        }

        private func complete(_ request: Request, output: MLFeatureProvider?) {
            condition.lock()
            defer { condition.unlock() }
            guard current === request else { return }
            request.output = output
            request.finished = true
            condition.signal()
        }
    }

    private let prediction = Prediction()
    private struct API {
        typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, Int32) -> OpaquePointer?
        typealias OpenCoreML = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, Int32, Bool) -> OpaquePointer?
        typealias Close = @convention(c) (OpaquePointer) -> Void
        typealias Run = @convention(c) (OpaquePointer, UnsafePointer<Float>, Int32, UInt32) -> UnsafePointer<CChar>?
        typealias Predict = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UnsafeMutableRawPointer) -> UnsafeMutableRawPointer?
        typealias SetPredictor = @convention(c) (OpaquePointer, UnsafeMutableRawPointer, Predict) -> Void
        typealias Abort = @convention(c) (OpaquePointer, Bool) -> Void

        let open: Open
        let openCoreML: OpenCoreML
        let close: Close
        let run: Run
        let setPredictor: SetPredictor
        let abort: Abort
        let stream: StreamAPI?

        init?() {
            let library = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/sage/libKeyboopGigaAM.dylib")
            guard let handle = dlopen(library.path, RTLD_NOW | RTLD_LOCAL) else {
                if let error = dlerror() { kbLog("GigaAM: \(String(cString: error))") }
                return nil
            }
            guard let open = dlsym(handle, "keyboop_gigaam_open"),
                  let openCoreML = dlsym(handle, "keyboop_gigaam_open_coreml"),
                  let close = dlsym(handle, "keyboop_gigaam_close"),
                  let run = dlsym(handle, "keyboop_gigaam_run_with_language_mask"),
                  let setPredictor = dlsym(handle, "keyboop_gigaam_set_predictor"),
                  let abort = dlsym(handle, "keyboop_gigaam_abort") else {
                dlclose(handle)
                return nil
            }
            self.open = unsafeBitCast(open, to: Open.self)
            self.openCoreML = unsafeBitCast(openCoreML, to: OpenCoreML.self)
            self.close = unsafeBitCast(close, to: Close.self)
            self.run = unsafeBitCast(run, to: Run.self)
            self.setPredictor = unsafeBitCast(setPredictor, to: SetPredictor.self)
            self.abort = unsafeBitCast(abort, to: Abort.self)
            self.stream = StreamAPI(library: handle)
        }
    }

    /// Optional, so an unavailable streaming runtime does not disable full-context recognition.
    private struct StreamAPI {
        typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafePointer<CChar>, Int32, Bool) -> OpaquePointer?
        typealias Begin = @convention(c) (OpaquePointer) -> Bool
        typealias BeginWithLanguage = @convention(c) (OpaquePointer, UInt32) -> Bool
        typealias Feed = @convention(c) (OpaquePointer, UnsafePointer<Float>, Int32) -> UnsafePointer<CChar>?
        typealias Finish = @convention(c) (OpaquePointer) -> UnsafePointer<CChar>?
        let open: Open
        let begin: Begin
        let beginWithLanguage: BeginWithLanguage?
        let feed: Feed
        let finish: Finish
        let reset: API.Close
        let close: API.Close
        let abort: API.Abort
        let setPredictor: API.SetPredictor

        init?(library: UnsafeMutableRawPointer) {
            func symbol<T>(_ suffix: String, as type: T.Type) -> T? {
                dlsym(library, "keyboop_gigaam_stream_" + suffix).map { unsafeBitCast($0, to: type) }
            }
            guard let open = symbol("open", as: Open.self), let begin = symbol("begin", as: Begin.self),
                  let feed = symbol("feed", as: Feed.self), let finish = symbol("finish", as: Finish.self),
                  let reset = symbol("reset", as: API.Close.self), let close = symbol("close", as: API.Close.self),
                  let abort = symbol("abort", as: API.Abort.self),
                  let setPredictor = symbol("set_predictor", as: API.SetPredictor.self) else { return nil }
            self.open = open
            self.begin = begin
            self.beginWithLanguage = symbol("begin_with_language_mask", as: BeginWithLanguage.self)
            self.feed = feed
            self.finish = finish
            self.reset = reset
            self.close = close
            self.abort = abort
            self.setPredictor = setPredictor
        }
    }

    private static let predict: API.Predict = { context, model, inputs in
        guard #available(macOS 14, *) else { return nil }
        let runner = Unmanaged<Prediction>.fromOpaque(context).takeUnretainedValue()
        let network = Unmanaged<MLModel>.fromOpaque(model).takeUnretainedValue()
        let features = Unmanaged<MLDictionaryFeatureProvider>.fromOpaque(inputs).takeUnretainedValue()
        guard let output = runner.run(network, inputs: features) else { return nil }
        return Unmanaged.passRetained(output as AnyObject).toOpaque()
    }

    private static let api = API()
    private var maxSamples: Int { (model.gigaAMFiles?.coreML == nil ? 20 : 16) * 16_000 }
    let backend: String
    private let api: API
    private let handle: OpaquePointer?
    private let model: ModelDownloader.Model
    private let modelDirectory: URL
    private let threads: Int32
    private let cpuOnly: Bool
    private let streamHandle: OpaquePointer?
    private let fallbackLock = NSLock()
    private var fullContextFallback: GigaAMONNX?
    private var cancelled = false
    private var lastPartial = ""

    init?(directory: String, model: ModelDownloader.Model, threads: Int, forceCPU: Bool = false) {
        guard let api = Self.api else { return nil }
        let root = URL(fileURLWithPath: directory, isDirectory: true)
        self.api = api
        self.model = model
        self.modelDirectory = root
        self.threads = Int32(threads)
        self.cpuOnly = forceCPU || MTLCreateSystemDefaultDevice() == nil
        if model.isGigaAMStream {
            handle = nil
            let isCoreML = model.usesCoreML
            let files = model.installedStreamingFiles(in: root.deletingLastPathComponent())
            if let stream = api.stream, let files, !model.supportsRussianEnglishHint || stream.beginWithLanguage != nil {
                let cpuOnly = self.cpuOnly
                func open(_ encoder: URL) -> OpaquePointer? {
                    stream.open(files.frontend.path, encoder.path, files.decoder.path, files.joint.path,
                                files.tokenizer.path, Int32(threads), cpuOnly)
                }
                streamHandle = isCoreML ? Self.loadCoreML(package: files.encoder, open: open) : open(files.encoder)
                if isCoreML, let streamHandle {
                    stream.setPredictor(streamHandle, Unmanaged.passUnretained(prediction).toOpaque(), Self.predict)
                }
            } else {
                streamHandle = nil
            }
            if streamHandle != nil {
                backend = isCoreML ? (cpuOnly ? "stream-coreml-cpu" : "stream-coreml-cpu+gpu") : "stream-onnx-cpu"
            } else {
                guard let fallback = Self.loadFallback(for: model, in: root, threads: threads, forceCPU: cpuOnly) else { return nil }
                fullContextFallback = fallback
                backend = fallback.backend
            }
            return
        }
        streamHandle = nil
        guard let files = model.gigaAMFiles else { return nil }
        let advance = root.appendingPathComponent(files.advance.filename).path
        let tokenizer = root.appendingPathComponent(files.tokenizer.filename).path
        if files.coreML != nil {
            let cpuOnly = self.cpuOnly
            guard let loaded = Self.loadCoreML(package: root.appendingPathComponent("encoder.mlpackage"), open: { url in
                api.openCoreML(url.path, advance, tokenizer, Int32(threads), cpuOnly)
            }) else { return nil }
            api.setPredictor(loaded, Unmanaged.passUnretained(prediction).toOpaque(), Self.predict)
            self.handle = loaded
            backend = cpuOnly ? "coreml-cpu" : "coreml-cpu+gpu"
        } else {
            let encoder = root.appendingPathComponent(files.encoder.filename).path
            guard let handle = api.open(encoder, advance, tokenizer, Int32(threads)) else { return nil }
            self.handle = handle
            backend = "onnx-cpu"
        }
    }

    private static func loadCoreML(package: URL, open: (URL) -> OpaquePointer?) -> OpaquePointer? {
        let fm = FileManager.default
        let cached = package.deletingPathExtension().appendingPathExtension("mlmodelc")
        if fm.fileExists(atPath: cached.path), let handle = open(cached) { return handle }
        do {
            // The compiler returns a private temporary directory. Publish only complete results.
            let compiled = try MLModel.compileModel(at: package)
            defer { try? fm.removeItem(at: compiled) }
            if fm.fileExists(atPath: cached.path) {
                let old = try fm.attributesOfItem(atPath: cached.path)
                guard old[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileWriteFileExists) }
                let generated = Set(try fm.subpathsOfDirectory(atPath: compiled.path))
                try ModelDownloader.preserveSidecars(from: cached, into: compiled,
                                                     owned: generated.union(ModelDownloader.compiledEncoderFiles))
                _ = try fm.replaceItemAt(cached, withItemAt: compiled)
            } else {
                try fm.moveItem(at: compiled, to: cached)
            }
        } catch {
            kbLog("GigaAM Core ML: \(error.localizedDescription)")
        }
        return fm.fileExists(atPath: cached.path) ? open(cached) : nil
    }

    deinit {
        if let streamHandle { api.stream?.close(streamHandle) }
        if let handle { api.close(handle) }
    }

    func setAborted(_ value: Bool) {
        if let handle { api.abort(handle, value) }
        if let streamHandle { api.stream?.abort(streamHandle, value) }
        fallbackLock.withLock {
            cancelled = value
            fullContextFallback?.setAborted(value)
        }
        prediction.setCancelled(value)
    }

    var supportsStreaming: Bool { streamHandle != nil }

    func beginStream(language: String) -> Bool {
        guard let stream = api.stream, let streamHandle else { return false }
        lastPartial = ""
        if model.supportsRussianEnglishHint {
            return stream.beginWithLanguage?(streamHandle, model.gigaAMLanguageMask(for: language)) ?? false
        }
        return stream.begin(streamHandle)
    }

    // The native session owns the cumulative text until the next call on this queue.
    private func push(_ samples: [Float]) -> UnsafePointer<CChar>? {
        guard let stream = api.stream, let streamHandle, let count = Int32(exactly: samples.count) else { return nil }
        return samples.withUnsafeBufferPointer { buffer in
            guard let data = buffer.baseAddress else { return nil }
            return stream.feed(streamHandle, data, count)
        }
    }

    func feedStream(_ samples: [Float]) -> (text: String, changed: Bool)? {
        guard !samples.isEmpty else { return ("", false) }
        guard let raw = push(samples) else { return nil }
        let text = Self.displayText(raw)
        guard text != lastPartial else { return ("", false) }
        lastPartial = text
        return (text, true)
    }

    func finishStream() -> String? {
        guard let stream = api.stream, let streamHandle, let text = stream.finish(streamHandle) else { return nil }
        return Self.displayText(text)
    }

    func resetStream() {
        if let streamHandle { api.stream?.reset(streamHandle) }
        lastPartial = ""
    }

    private static func displayText(_ text: UnsafePointer<CChar>) -> String {
        String(cString: text).replacingOccurrences(of: "▁", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func loadFallback(for model: ModelDownloader.Model, in directory: URL, threads: Int,
                                     forceCPU: Bool) -> GigaAMONNX? {
        let family = model.supportsRussianEnglishHint ? "gigaam-multilingual-v2-e2e-rnnt" : "gigaam-v4-e2e-rnnt"
        let id = family + (model.usesCoreML ? "-coreml" : "")
        guard let fallback = ModelDownloader.model(id: id), fallback.gigaAMFiles != nil,
              let url = fallback.installedURL(in: directory.deletingLastPathComponent()) else { return nil }
        kbLog("GigaAM: полный повтор через \(id)")
        return GigaAMONNX(directory: url.path, model: fallback, threads: threads, forceCPU: forceCPU)
    }

    func transcribe(samples: [Float], language: String, allowEmptyPhrase: Bool = false) -> String? {
        guard !samples.isEmpty else { return "" }
        guard let handle else {
            if beginStream(language: language) {
                defer { resetStream() }
                let result = VoiceStreamFinalizer.finish(recording: samples, acknowledged: 0,
                                                         feed: { self.push($0) != nil }, finalize: finishStream)
                if let result {
                    if allowEmptyPhrase { return result }
                    if let valid = VoiceRecognitionOutput.validated(result, samples: samples[...]) { return valid }
                }
            }
            guard !fallbackLock.withLock({ cancelled }) else { return nil }
            if fullContextFallback == nil {
                let fallback = Self.loadFallback(for: model, in: modelDirectory, threads: Int(threads), forceCPU: cpuOnly)
                fallbackLock.withLock {
                    fullContextFallback = fallback
                    fallback?.setAborted(cancelled)
                }
            }
            return fullContextFallback?.transcribe(samples: samples, language: language, allowEmptyPhrase: allowEmptyPhrase)
        }
        let mask = model.gigaAMLanguageMask(for: language)
        return samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return "" }
            var offset = 0
            var text: [String] = []
            while offset < buffer.count {
                let end = chunkEnd(buffer, start: offset)
                guard let result = api.run(handle, base + offset, Int32(end - offset), mask) else { return nil }
                let piece = Self.displayText(result)
                if allowEmptyPhrase, offset == 0, end == buffer.count { return piece }
                guard let complete = VoiceRecognitionOutput.validated(piece, samples: samples[offset..<end]) else { return nil }
                if !complete.isEmpty { text.append(complete) }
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
