import Darwin
import Foundation

/// One preparation per instance. Downloads and conversion run in a disposable environment.
final class GigaAMStreamInstaller {
    static func bundledPackage(coreML: Bool) -> URL? {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent("gigaam-stream") else { return nil }
        let package = root.appendingPathComponent(coreML ? "prebuilt-coreml" : "prebuilt-onnx")
        return FileManager.default.fileExists(atPath: package.path) ? package : nil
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
        guard let resources = Bundle.main.resourceURL?.appendingPathComponent("gigaam-stream"),
              fm.isReadableFile(atPath: resources.appendingPathComponent("prepare.sh").path) else {
            throw Self.failure("В сборке отсутствует установщик потоковой модели.")
        }
        let names = ["frontend.onnx", coreML ? "encoder.mlpackage" : "encoder.onnx", "decoder.onnx", "joint.onnx", "tokenizer.model"]
        // A build can include a verified export inside its signed resources.
        if let bundled = Self.bundledPackage(coreML: coreML) {
            for (index, name) in names.enumerated() {
                try checkCancellation()
                try fm.copyItem(at: bundled.appendingPathComponent(name), to: staging.appendingPathComponent(name))
                progress(Double(index + 1) / Double(names.count))
            }
            return
        }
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

    private func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "Keyboop.GigaAMStreamInstaller", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
