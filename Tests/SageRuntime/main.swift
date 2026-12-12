import Foundation

// Exercise the production state machine and real Process I/O independently of the ONNX weights.
// The actual BPE implementation is exercised by Tests/SageTokenizer.
enum L10n { static func t(_ key: String) -> String { key } }
enum ModelDownloader { static func sha256(ofFileAt url: URL) -> String? { nil } }
struct SageTokenizer {
    static let maximumInputTokens = 512
    static let maximumOutputTokens = 768
    enum Failure: Error { case inputTooLong, invalidOutput }

    private static let lock = NSLock()
    private static var loads = 0
    static var loadCount: Int { lock.withLock { loads } }
    init(vocabulary: URL, merges: URL) throws { Self.lock.withLock { Self.loads += 1 } }

    func encode(_ text: String) throws -> [Int64] {
        if text == "token budget" { throw Failure.inputTooLong }
        return text.utf8.map(Int64.init)
    }

    func decode(_ ids: [Int64]) throws -> String {
        let bytes = ids.compactMap { UInt8(exactly: $0) }
        guard bytes.count == ids.count, let text = String(bytes: bytes, encoding: .utf8) else {
            throw Failure.invalidOutput
        }
        return text
    }
}

// Behave like the packaged stream helper. Reuse the test executable so repeated
// proofreading never has to launch a freshly rewritten shell script under its UI deadline.
if CommandLine.arguments.count == 4, CommandLine.arguments.last == "--stream" {
    let model = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent()
    let counter = try FileHandle(forWritingTo: model.appendingPathComponent("helper-starts"))
    try counter.seekToEnd()
    try counter.write(contentsOf: Data("started\n".utf8))
    try counter.close()
    let response = try Data(contentsOf: model.appendingPathComponent("response"))
    while readLine() != nil { try FileHandle.standardOutput.write(contentsOf: response) }
    exit(0)
}

// The child holds a real directory lease until its abrupt exit.
if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "--hold-staging" {
    let root = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
    let kind = ModelStaging.Kind(rawValue: CommandLine.arguments[3])!
    let lease = try ModelStaging(in: root, kind: kind)
    try Data([1]).write(to: lease.url.appendingPathComponent("weight"))
    try FileHandle.standardOutput.write(contentsOf: Data((lease.url.path + "\n").utf8))
    withExtendedLifetime(lease) { _ = sleep(15) }
    exit(0)
}

let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Keyboop-Sage-Tests-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: temp) }
let model = temp.appendingPathComponent("model files", isDirectory: true)
let helper = temp.appendingPathComponent("KeyboopSage")
let files = ["encoder_model.onnx", "decoder_model.onnx", "vocab.json", "merges.txt"]
let artifacts = files.map { name in
    SageRuntime.Artifact(filename: name, repository: "fixture/unused", revision: "fixture",
                         bytes: 1, sha256: "")
}

func waitFor(_ predicate: () -> Bool) {
    let deadline = Date().addingTimeInterval(5)
    while !predicate(), Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    precondition(predicate())
}

func helperScript(_ text: String) throws {
    try ("#!/bin/sh\n" + text + "\n").write(to: helper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
}

func checkFailure(_ result: Result<String, Error>, _ expected: SageRuntime.Failure) {
    guard case let .failure(error) = result else { fatalError("expected \(expected)") }
    precondition(error as? SageRuntime.Failure == expected, String(describing: error))
}

func check(_ runtime: SageRuntime, _ text: String, _ assertion: (Result<String, Error>) -> Void) {
    var result: Result<String, Error>?
    runtime.correct(text) {
        precondition(Thread.isMainThread)
        result = $0
    }
    waitFor { result != nil }
    assertion(result!)
}

precondition(SageRuntime.modelArtifacts.reduce(0, { $0 + $1.bytes }) == 263_097_087)
let unavailable = SageRuntime(directory: model, helper: helper, artifacts: artifacts)
precondition(unavailable.state == .unavailable)
check(unavailable, "тест") { checkFailure($0, .unavailable) }

try helperScript("""
    [ -f "$1" ] && [ -f "$2" ] || exit 3
    exec /bin/cat
    """)
let missing = SageRuntime(directory: model, helper: helper, artifacts: artifacts)
precondition(missing.state == .missing)
check(missing, "тест") { checkFailure($0, .missing) }

try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
for file in files { try Data([1]).write(to: model.appendingPathComponent(file)) }
let runtime = SageRuntime(directory: model, helper: helper, artifacts: artifacts, timeout: 1)
precondition(runtime.state == .ready)
check(runtime, "   \n ") { checkFailure($0, .empty) }
check(runtime, String(repeating: "я", count: 4096)) { checkFailure($0, .tooLong) }
check(runtime, "token budget") { checkFailure($0, .tooLong) }
check(runtime, "Я не знал, что ты придёшь.") {
    precondition(try! $0.get() == "Я не знал, что ты придёшь.")
}
precondition(SageTokenizer.loadCount == 1)
for (index, filename) in ["merges.txt", "vocab.json"].enumerated() {
    try Data([2]).write(to: model.appendingPathComponent(filename), options: .atomic)
    check(runtime, "Повторная проверка.") { precondition(try! $0.get() == "Повторная проверка.") }
    precondition(SageTokenizer.loadCount == index + 2)
}

try helperScript("exit 3")
check(runtime, "тест") { checkFailure($0, .inference) }
try helperScript("printf '2 unexpected\\n'")
check(runtime, "тест") { checkFailure($0, .inference) }

try helperScript("exec /bin/sleep 10")
var timed: Result<String, Error>?
runtime.correct("длинный запрос") { timed = $0 }
check(runtime, "второй запрос") { checkFailure($0, .busy) }
waitFor { timed != nil }
checkFailure(timed!, .timeout)

let typingID = UUID()
var typingResult: Result<String, Error>?
runtime.correct("проверка набранного текста", requestID: typingID) { typingResult = $0 }
runtime.cancelTypingCorrection(UUID())
check(runtime, "второй запрос") { checkFailure($0, .busy) }
runtime.cancelTypingCorrection(typingID)
waitFor { typingResult != nil }
guard case let .failure(typingError) = typingResult else { fatalError("expected typing cancellation") }
precondition((typingError as? CocoaError)?.code == .userCancelled)

var cancelled: Result<String, Error>?
runtime.correct("тест завершения") { cancelled = $0 }
runtime.shutdown()
waitFor { cancelled != nil }
guard case let .failure(error) = cancelled else { fatalError("expected cancellation") }
precondition((error as? CocoaError)?.code == .userCancelled)

var expired: Result<String, Error>?
runtime.correct("Просроченный запрос", deadline: .now()) { expired = $0 }
waitFor { expired != nil }
checkFailure(expired!, .timeout)

let dictation = "Я хачю узнать как это работает"
let correctedDictation = "Я хочу узнать, как это работает."
let tokens = correctedDictation.utf8.map(String.init).joined(separator: " ")
// The one-second deadline above exercises expiry. Proofreading uses the app's
// normal deadline, including the time to close the previous streaming helper.
let proofreading = SageRuntime(directory: model, helper: URL(fileURLWithPath: CommandLine.arguments[0]), artifacts: artifacts)
let starts = model.appendingPathComponent("helper-starts")
try Data().write(to: starts)
try Data((tokens + "\n").utf8).write(to: model.appendingPathComponent("response"))
func proofread(_ text: String, isCurrent: Bool = true, engine: SageRuntime = proofreading) -> String {
    var output: String?
    Task { @MainActor in
        output = await engine.correctDictation(text) { isCurrent }
    }
    waitFor { output != nil }
    return output!
}
precondition(proofread(dictation) == correctedDictation)
precondition(proofread(dictation + "\r\nReview PR 42.") == correctedDictation + "\r\nReview PR 42.")
try Data().write(to: starts)
let repeated = Array(repeating: dictation, count: 6)
precondition(proofread(repeated.joined(separator: "\n")) == Array(repeating: correctedDictation, count: 6).joined(separator: "\n"))
precondition(try! String(contentsOf: starts, encoding: .utf8) == "started\n")
precondition(proofread(dictation, isCurrent: false) == dictation)
precondition(proofread("Я отправлю форму № 42.") == "Я отправлю форму № 42.")
let changedLimit = "Согласовали не менее".utf8.map(String.init).joined(separator: " ")
try Data((changedLimit + "\n").utf8).write(to: model.appendingPathComponent("response"))
let splitLimit = "Согласовали не более\nпяти дней"
precondition(proofread(splitLimit) == splitLimit, "a quantity must keep its bound across chunk boundaries")
try helperScript("exit 3")
precondition(proofread(dictation, engine: runtime) == dictation)

runtime.deleteModel()
waitFor { runtime.state == .missing }
precondition(!FileManager.default.fileExists(atPath: model.path))
print("SAGE runtime: model state, process protocol, bounded inputs, timeout, shutdown and deletion passed")


for kind in [ModelStaging.Kind.sage, .gguf] {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = ["--hold-staging", temp.path, kind.rawValue]
    let output = Pipe()
    child.standardOutput = output
    try child.run()
    let owned = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        .trimmingCharacters(in: .newlines)
    guard !owned.isEmpty, child.isRunning else { fatalError("staging lease child did not start") }
    ModelStaging.reap(in: temp, kind: kind)
    guard FileManager.default.fileExists(atPath: owned) else { fatalError("live staging removed") }
    kill(child.processIdentifier, SIGKILL)
    child.waitUntilExit()
    if kind == .sage {
        let reopened = SageRuntime(directory: model, helper: helper, artifacts: artifacts)
        precondition(reopened.state == .missing)
    } else {
        ModelStaging.reap(in: temp, kind: kind)
    }
    guard !FileManager.default.fileExists(atPath: owned) else { fatalError("dead staging remained") }
}
print("Model staging preserves a live owner and reclaims interrupted SAGE and GGUF transfers.")
