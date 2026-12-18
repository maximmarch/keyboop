import Foundation
import CryptoKit

enum L10n { static func t(_ key: String) -> String { key } }
enum ModelDownloader {
    static func sha256(ofFileAt url: URL) -> String? {
        (try? Data(contentsOf: url)).map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }
    }
}

extension PredictionRuntime {
    fileprivate func simulatePressure(_ level: DispatchSource.MemoryPressureEvent, elapsed: Int = 0) {
        queue.sync { handleMemoryPressure(level, now: .now() - .seconds(elapsed)) }
    }
}

/// Standalone, disposable home only. Uses the bundled supervisor and real GGUF.
@main
struct WakeProbe {
    static func main() async throws {
        PredictionRuntime.runSupervisorIfRequested()
        guard let scratch = ProcessInfo.processInfo.environment["KEYBOOP_PROBE_HOME"],
              URL(fileURLWithPath: scratch).resolvingSymlinksInPath().path ==
                URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path else {
            throw CocoaError(.fileWriteNoPermission)
        }
        let defaults = UserDefaults(suiteName: "KeyboopWakeProbe-" + UUID().uuidString)!
        defaults.set(false, forKey: "predictionExternalServer")
        let runtime = PredictionRuntime(defaults: defaults, idleSeconds: 2)
        defer { runtime.shutdown() }
        precondition(runtime.selectedModelID == "qwen3-0.6b-base" && runtime.hasSelectedModel)
        func wait(_ condition: () -> Bool) async throws {
            for _ in 0..<300 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw CocoaError(.executableLoad)
        }
        runtime.setEnabled(true)
        try await wait { runtime.routingSnapshot().isManagedBuiltInLocalServer }
        let first = runtime.connection()!
        try await wait { runtime.routingSnapshot().needsLocalStart }
        let idle = runtime.routingSnapshot()
        precondition(!runtime.isConnectionCurrent(first) && idle.generation != first.generation)
        runtime.simulatePressure(.warning, elapsed: 16)
        guard runtime.prepareForPrediction(ifCurrent: idle) else {
            print("FAIL automatic Qwen wake blocked after warning cooldown")
            exit(1)
        }
        try await wait { runtime.routingSnapshot().isManagedBuiltInLocalServer }
        let second = runtime.connection()!
        precondition(runtime.isConnectionCurrent(second) && second.apiKey != first.apiKey)
        var query = URLRequest(url: second.baseURL.appendingPathComponent("completion"))
        query.httpMethod = "POST"
        query.setValue("Bearer " + second.apiKey!, forHTTPHeaderField: "Authorization")
        query.setValue("application/json", forHTTPHeaderField: "Content-Type")
        query.httpBody = try JSONSerialization.data(withJSONObject: ["prompt": "Доброе ", "n_predict": 5, "temperature": 0])
        let (data, response) = try await URLSession.shared.data(for: query)
        let content = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        precondition((response as? HTTPURLResponse)?.statusCode == 200 && !(content?["content"] as? String ?? "").isEmpty)
        runtime.simulatePressure(.critical, elapsed: 16)
        precondition(!runtime.isConnectionCurrent(second))
        let blocked = runtime.routingSnapshot()
        precondition(!runtime.prepareForPrediction(ifCurrent: blocked) && runtime.connection() == nil)
        runtime.simulatePressure(.normal)
        runtime.simulatePressure(.warning)
        precondition(!runtime.prepareForPrediction(ifCurrent: runtime.routingSnapshot()))
        runtime.usesExternalServer = true
        precondition(!runtime.prepareForPrediction(ifCurrent: idle) && !runtime.isConnectionCurrent(second))
        precondition(!runtime.prepareForPrediction(ifCurrent: runtime.routingSnapshot()))
        print("PASS Qwen3 0.6B idle unload, local restart, authenticated completion and stale/external rejection")
    }
}
