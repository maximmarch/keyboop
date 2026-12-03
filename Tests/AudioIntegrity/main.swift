import Foundation

func chunks(_ pcm: [Float], block: Int) -> [AudioChunk] {
    let chunker = AudioChunker()
    var result: [AudioChunk] = []
    for offset in stride(from: 0, to: pcm.count, by: block) {
        result.append(contentsOf: chunker.feed(Array(pcm[offset ..< min(offset + block, pcm.count)])))
    }
    result.append(contentsOf: chunker.flush())
    precondition(chunker.flush().isEmpty)
    return result
}

actor StubASR {
    var answers: [String?]
    init(_ answers: [String?]) { self.answers = answers }
    var seen: [Int] = []
    func next(frames: Int = 0) -> String? {
        seen.append(frames)
        return answers.isEmpty ? nil : answers.removeFirst()
    }
}

@main struct AudioIntegrityTests {
    static func main() async throws {
        if CommandLine.arguments.count == 4, CommandLine.arguments[1] == "termination-fixture" {
            try MediaTests.signalRecorder(at: URL(fileURLWithPath: CommandLine.arguments[2]),
                                         aac: CommandLine.arguments[3] == "aac")
            return
        }
        for count in [719_680, 719_999, 720_000, 720_001] {
            let input = [Float](repeating: 0.4, count: count)
            let expected = chunks(input, block: count)
            let actual = chunks(input, block: 733)
            precondition(actual == expected && actual.flatMap(\.samples) == input)
        }
        let speech = [Float](repeating: 0.4, count: 24 * 16_000)
        let pause = [Float](repeating: 0, count: 17 * 320 + 1)
        precondition(chunks(speech + pause, block: 991).flatMap(\.samples) == speech)
        precondition(chunks(pause, block: 109).isEmpty)
        let liveChunker = LivePauseChunker()
        let newWord = [Float](repeating: 0.4, count: 101)
        precondition(!liveChunker.append(speech + [Float](repeating: 0, count: 16_000)).isEmpty)
        precondition(liveChunker.append(newWord).isEmpty && liveChunker.finishTail()?.samples == newWord)
        let input = [Float](repeating: 0.4, count: 26 * 16_000)
        for (answers, expected) in [(["one","two"] as [String?], "one two" as String?),
                                     (["one",nil,nil], nil), (["one","",""], nil), ([nil,nil], nil)] {
            let stub = StubASR(answers)
            let session = LivePauseSession { _ in await stub.next() }
            session.append(input)
            let result = await session.finishAndAssemble(recording: input)
            precondition(result == expected)
        }
        let retry = StubASR(["one", nil, "two"])
        let recovered = LivePauseSession { pcm in await retry.next(frames: pcm.count) }
        recovered.append(input)
        let retried = await recovered.finishAndAssemble(recording: input)
        let intervals = await retry.seen
        precondition(retried == "one two" && intervals.count == 3)
        precondition(intervals[0] != intervals[1] && intervals[1] == intervals[2])
        try await LiveDictationTests.run()
        try await MediaTests.run()
        try await RecognitionSelectionTests.run()
        print("PASS audio coverage, split boundaries and interrupted transcription")
    }
}
