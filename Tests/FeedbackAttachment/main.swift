import Foundation

let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: dir) }
let a = dir.appendingPathComponent("A.png")
let b = dir.appendingPathComponent("B.jpg")
let original = Data("original".utf8)
try original.write(to: a)
try original.write(to: b)
var draft = FeedbackSubmission()
func choose(_ url: URL) -> Bool {
    draft.select(url, type: FeedbackAttachmentPolicy.contentType(forExtension: url.pathExtension)!, size: original.count)
}
precondition(choose(a) && draft.begin())
precondition(!draft.begin() && !choose(b) && !draft.remove() && !draft.canEdit)
let selected = draft.file!
let first = draft.sent(token: "A", bytes: selected.snapshot())!
precondition(first.bytes == original && first.type == "image/png" && first.token == "A")
precondition(!draft.remove() && draft.retry() == nil)
draft.uploadFinished(false)
precondition(draft.canRetry && draft.canRemove && !draft.canEdit)
precondition(!choose(b) && draft.file?.url == a && !draft.begin())
try Data("modified".utf8).write(to: a, options: .atomic)
precondition(selected.snapshot() == nil, "changed file must not be sent without reselection")
let second = draft.retry()!
precondition(second.bytes == original && second.type == first.type && second.token == first.token)
precondition(!draft.canRetry && draft.retry() == nil)
var cancelled = draft
cancelled.uploadFinished(false)
precondition(cancelled.remove() && cancelled.file == nil && cancelled.retry() == nil)
precondition(!cancelled.begin())
draft.uploadFinished(true)
precondition(draft.file == nil && draft.retry() == nil && !draft.begin())
print("PASS retry stays bound to the visible file, duplicate actions and cancellation are safe")

draft = FeedbackSubmission()
precondition(choose(b) && draft.begin())
draft.sendFailed()
precondition(draft.canEdit && draft.file?.url == b)
precondition(choose(a) && draft.begin() && draft.sent(token: nil, bytes: draft.file?.snapshot()) == nil)
precondition(!draft.canEdit && draft.file?.url == a && !draft.canRetry)
draft = FeedbackSubmission()
precondition(choose(b) && draft.remove() && draft.begin())
precondition(draft.sent(token: "unexpected", bytes: nil) == nil && !draft.canRetry)
print("PASS failed text submission returns to editing, missing token keeps mail fallback, new draft is clean")
