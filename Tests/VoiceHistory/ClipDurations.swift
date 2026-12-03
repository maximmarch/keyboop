import Foundation

func checkClipDurationReads() {
    let allowRead = DispatchSemaphore(value: 0)
    var reads = 0
    let durations = VoiceClipDurations { id in
        precondition(!Thread.isMainThread && id == "old")
        reads += 1
        precondition(allowRead.wait(timeout: .now() + 5) == .success)
        return 10
    }
    var knownValue: TimeInterval?
    durations.resolve(id: "new", known: 123) { knownValue = $0 }
    check("known clip duration displays without reading audio", knownValue == 123 && reads == 0)
    var results: [TimeInterval] = []
    for _ in 0..<2 {
        durations.resolve(id: "old", known: nil) {
            precondition(Thread.isMainThread)
            results.append($0)
        }
    }
    allowRead.signal()
    let end = Date().addingTimeInterval(5)
    while results.count < 2 && Date() < end {
        RunLoop.current.run(until: Date().addingTimeInterval(0.005))
    }
    durations.resolve(id: "old", known: nil) { results.append($0) }
    check("legacy rows read once off main across repeated searches", results == [10, 10, 10] && reads == 1)
}
