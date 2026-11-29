import AppKit
import CryptoKit
import Darwin
import Foundation

/// One preparation per instance. Downloads and conversion run in a disposable environment.
final class GigaAMStreamInstaller {
    // Immutable data from the previously distributed offline build. Import individual
    // files so a selected package can never contribute code or unverified sidecars.
    private struct LegacyFile {
        let path: String
        let size: Int
        let sha256: String

        init(_ path: String, _ size: Int, _ sha256: String) {
            self.path = path
            self.size = size
            self.sha256 = sha256
        }
    }

    private static func legacyFiles(coreML: Bool) -> [LegacyFile] {
        let common = [
            LegacyFile("frontend.onnx", 8678641, "57a6ccdffbdd3ac10191ed1677fe1e12d72dd4bd2ac09583073eab67722e49bc"),
            LegacyFile("decoder.onnx", 8442532, "700cb6ba63077e27810a5f686c610063109684f24f72cba880beacac771a338d"),
            LegacyFile("joint.onnx", 6895188, "53cc46ca2b06e30577970cec5ac34d5c2726bd72b11f4ea65e7625300fa94770"),
            LegacyFile("tokenizer.model", 54214, "3b049685e51a893350452f31613b47f4bd7640857f53facdf32266de82df3c0a")
        ]
        if !coreML {
            return common + [LegacyFile("encoder.onnx", 780485211, "3fb58da631e31407ecc9bb97e6239866cc007e0fec85895af05aad91665a551f")]
        }
        return common + [
            LegacyFile("encoder.mlpackage/Manifest.json", 617, "43206a555f21987c797814e71ebd2d81836ff62670c14705e86e61b8ee5a610d"),
            LegacyFile("encoder.mlpackage/Data/com.apple.CoreML/model.mlmodel", 1107078, "19649f8dbbd78593efb814caea06afdb571840b758b07e716f8682c5c80b7147"),
            LegacyFile("encoder.mlpackage/Data/com.apple.CoreML/weights/weight.bin", 1541517120, "7ea79f5f7b7f2cf72e3ec227816d0a0b90af7f0a287b796b124a98e8b0a923e9")
        ]
    }

    private static let legacyApplications: [URL] = {
        let app = Bundle.main.bundleURL
        let besideApp = app.deletingLastPathComponent()
        // Developer builds live under build/<configuration>/Keyboop.app.
        var apps = [app, besideApp.deletingLastPathComponent().appendingPathComponent("multilingual-streaming/Keyboop.app")]
        for directory in [besideApp] + FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask]) {
            for name in ["Keyboop.app", "Keyboop Dev.app"] { apps.append(directory.appendingPathComponent(name)) }
        }
        for id in ["ru.keyboop.app", "ru.keyboop.app.dev"] {
            apps += NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).sorted { $0.path < $1.path }
        }
        var seen = Set<String>()
        return apps.map { $0.resolvingSymlinksInPath().standardizedFileURL }.filter { seen.insert($0.path).inserted }
    }()

    private static func candidatePackages(coreML: Bool) -> [URL] {
        let name = coreML ? "prebuilt-coreml" : "prebuilt-onnx"
        return legacyApplications.map { $0.appendingPathComponent("Contents/Resources/gigaam-stream/\(name)") }
    }

    private static func matchesSize(_ file: LegacyFile, in directory: URL) -> Bool {
        let url = directory.appendingPathComponent(file.path)
        guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]) else { return false }
        return values.isRegularFile == true && values.fileSize == file.size
    }

    /// Cheap enough for the settings row. The worker verifies the full copied bytes before installation.
    static func localPackage(coreML: Bool) -> URL? {
        let files = legacyFiles(coreML: coreML)
        return candidatePackages(coreML: coreML).first { dir in files.allSatisfy { matchesSize($0, in: dir) } }
    }

    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    func cancel() {
        lock.withLock {
            cancelled = true
            guard let process, process.isRunning else { return }
            // Foundation on macOS creates a process group. Stop the converter and its workers.
            let pid = process.processIdentifier
            let target = getpgid(pid) == pid ? -pid : pid
            kill(target, SIGKILL)
        }
    }

    func prepare(coreML: Bool, in staging: URL, progress: @escaping (Double) -> Void,
                 completion: @escaping (Result<Void, Error>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            completion(Result { try self.run(coreML: coreML, staging: staging, progress: progress) })
        }
    }

    private func run(coreML: Bool, staging: URL, progress: (Double) -> Void) throws {
        let fm = FileManager.default
        let files = Self.legacyFiles(coreML: coreML)
        try checkCancellation()
        for directory in Self.candidatePackages(coreML: coreML) where files.allSatisfy({ Self.matchesSize($0, in: directory) }) {
            do {
                if try importVerified(files: files, from: directory, staging: staging, progress: progress) { return }
            } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile, .fileReadNoPermission].contains(error.code) {
                // A registered copy can disappear or lose access between discovery and copying.
                try checkCancellation()
            }
        }
        guard let resources = Bundle.main.resourceURL?.appendingPathComponent("gigaam-stream"),
              fm.isReadableFile(atPath: resources.appendingPathComponent("prepare.sh").path) else {
            throw Self.failure("В сборке отсутствует установщик потоковой модели.")
        }
        let names = ["frontend.onnx", coreML ? "encoder.mlpackage" : "encoder.onnx", "decoder.onnx", "joint.onnx", "tokenizer.model"]
        // Transfer ownership covers even an application quit before this worker can unwind.
        // Its parent already exists. Never recreate a staging directory removed by cancellation.
        let work = staging.appendingPathComponent(".prepare-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [resources.appendingPathComponent("prepare.sh").path, resources.path,
                          work.path, coreML ? "coreml" : "onnx"]
        task.currentDirectoryURL = work
        // Honour the user's network configuration without inheriting Python/uv paths or indexes.
        let inherited = ProcessInfo.processInfo.environment
        let keys = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "HTTP_PROXY", "HTTPS_PROXY",
                    "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
                    "SSL_CERT_FILE", "SSL_CERT_DIR"]
        task.environment = inherited.filter { keys.contains($0.key) }
        task.environment?["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        task.environment?["TMPDIR"] = work.path
        task.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        try lock.withLock {
            guard !cancelled else { throw CancellationError() }
            try task.run()
            process = task
        }
        defer { lock.withLock { process = nil } }
        try? pipe.fileHandleForWriting.close()

        var pending = Data()
        var diagnostics = [String]()
        func consume(_ data: Data) {
            let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let prefix = "KEYBOOP_INSTALL_PROGRESS "
            let exportPrefix = "KEYBOOP_PROGRESS "
            if line.hasPrefix(prefix), let value = Double(line.dropFirst(prefix.count)), (0...1).contains(value) {
                progress(value)
            } else if line.hasPrefix(exportPrefix), let value = Double(line.dropFirst(exportPrefix.count)), (0...1).contains(value) {
                progress(0.35 + value * 0.63)
            } else if !line.isEmpty {
                diagnostics.append(String(line.suffix(500)))
                if diagnostics.count > 3 { diagnostics.removeFirst() }
            }
        }
        while true {
            let packet = pipe.fileHandleForReading.availableData
            guard !packet.isEmpty else { break }
            pending.append(packet)
            while let end = pending.firstIndex(of: 10) {
                consume(pending[..<end])
                pending.removeSubrange(...end)
            }
            if pending.count > 4096 { pending = Data(pending.suffix(4096)) }
        }
        if !pending.isEmpty { consume(pending) }
        task.waitUntilExit()
        try checkCancellation()
        guard task.terminationStatus == 0 else {
            let detail = diagnostics.joined(separator: "\n")
            throw Self.failure(detail.isEmpty ? "Подготовка модели завершилась с кодом \(task.terminationStatus)." : detail)
        }

        let output = work.appendingPathComponent("output", isDirectory: true)
        guard Set(try fm.contentsOfDirectory(atPath: output.path)) == Set(names) else {
            throw Self.failure("Неполный комплект файлов потоковой модели.")
        }
        for name in names {
            try checkCancellation()
            try fm.moveItem(at: output.appendingPathComponent(name), to: staging.appendingPathComponent(name))
        }
    }

    private func importVerified(files: [LegacyFile], from directory: URL, staging: URL,
                                progress: (Double) -> Void) throws -> Bool {
        let fm = FileManager.default
        let work = staging.resolvingSymlinksInPath().appendingPathComponent(".import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: work) }
        let total = files.reduce(0) { $0 + $1.size }
        var verified = 0
        var lastPercent = 0
        for file in files {
            try checkCancellation()
            let target = work.appendingPathComponent(file.path)
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: directory.appendingPathComponent(file.path), to: target)
            guard Self.matchesSize(file, in: work) else { return false }
            let handle = try FileHandle(forReadingFrom: target)
            defer { try? handle.close() }
            var hash = SHA256()
            while let block = try handle.read(upToCount: 4 << 20), !block.isEmpty {
                try checkCancellation()
                hash.update(data: block)
                verified += block.count
                let percent = verified * 100 / total
                if percent > lastPercent, percent < 100 {
                    lastPercent = percent
                    progress(Double(percent) / 100)
                }
            }
            guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == file.sha256 else { return false }
        }
        try checkCancellation()
        for item in try fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil) {
            try fm.moveItem(at: item, to: staging.appendingPathComponent(item.lastPathComponent))
        }
        progress(1)
        return true
    }

    private func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Keyboop.GigaAMStreamInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
