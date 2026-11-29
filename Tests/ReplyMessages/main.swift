import AppKit
import ApplicationServices

for (app, expected) in [("Mail", ReplyMessageReader.Host.mail), ("Messages", .messages)] {
    let path = "/System/Applications/" + app + ".app"
    if let bundle = Bundle(path: path) { precondition(ReplyMessageReader.Host(bundleID: bundle.bundleIdentifier) == expected) }
}
precondition(ReplyMessageReader.Host(bundleID: "com.apple.iChat") == .messages)
precondition(ReplyMessageReader.Host(bundleID: "com.apple.Safari") == .browser)
precondition(ReplyMessageReader.Host(bundleID: nil) == nil)

struct Item {
    let role: String
    var box: CGRect? = nil
    var labels: [String] = []
    var text: String? = nil
    var children: [Int] = []
}
let editor = CGRect(x: 250, y: 600, width: 600, height: 50)
let timeline = CGRect(x: 220, y: 100, width: 700, height: 490)
let left = CGRect(x: 240, y: 460, width: 190, height: 30)
var nodes = [
    Item(role: "AXWindow", children: [1, 2]),
    Item(role: "AXGroup", box: CGRect(x: 0, y: 0, width: 200, height: 680), labels: ["messages"], children: [3]),
    Item(role: "AXList", box: timeline, labels: ["сообщения"], children: [4, 5, 6, 7]),
    Item(role: "AXStaticText", text: "Other conversation"),
    Item(role: "AXStaticText", box: left.offsetBy(dx: 0, dy: -50), text: "Previous message"),
    Item(role: "AXGroup", box: left, labels: ["message"], text: "Message", children: [8]),
    Item(role: "AXStaticText", box: CGRect(x: 650, y: 510, width: 250, height: 40), text: "My outgoing message"),
    Item(role: "AXStaticText", box: CGRect(x: 500, y: 570, width: 60, height: 12), text: "Today"),
    Item(role: "AXStaticText", box: left.insetBy(dx: 5, dy: 2), text: "Project Northwind")
]
let tree = ReplyMessageReader.Tree<Int>(children: { n, reverse in
    reverse ? Array(nodes[n].children.reversed()) : nodes[n].children
}, role: { nodes[$0].role }, frame: { nodes[$0].box }, labels: { nodes[$0].labels }, value: { nodes[$0].text })
func selected() -> String? {
    ReplyMessageReader.messageAbove(editor, in: 0, tree: tree, withinBudget: { true })?.value
}
precondition(selected() == "Project Northwind")
nodes[2].box = CGRect(x: timeline.minX, y: timeline.minY, width: timeline.width, height: 550)
precondition(selected() == "Project Northwind") // floating composer overlaps the timeline
nodes[2].box = timeline
nodes[8].text = "Project Cassiopeia"
precondition(selected() == "Project Cassiopeia")
nodes[2].labels = ["conversations"]
precondition(selected() == nil)
nodes[2].labels = ["messages"]
nodes[0].children.append(9)
nodes.append(Item(role: "AXGroup", box: editor.offsetBy(dx: 0, dy: -42), labels: ["reply preview"], children: [10]))
nodes.append(Item(role: "AXStaticText", text: "Explicit reply to an earlier message"))
precondition(selected() == "Explicit reply to an earlier message")
nodes[0].children.removeLast()
nodes[5].labels = ["your imessage"]
precondition(selected() == "Previous message")
nodes[2].children = [6, 7]
precondition(selected() == nil)
nodes[2].children = [5]
nodes[5].labels = ["message received: project aurora"]
nodes[5].text = "Message received: Project Aurora"
precondition(selected() == "Project Aurora")
precondition(ReplyMessageReader.messageAbove(editor, in: 0, tree: tree, withinBudget: { false }) == nil)
let editorElement = AXUIElementCreateApplication(getpid())
let original = ReplyMessageReader.Source(node: editorElement, text: "Project Northwind")
precondition(original.matches(ReplyMessageReader.Source(node: editorElement, text: "Project Northwind")))
precondition(!original.matches(ReplyMessageReader.Source(node: editorElement, text: "Project Cassiopeia")))
precondition(!original.matches(ReplyMessageReader.Source(node: AXUIElementCreateApplication(1), text: original.text)))
precondition(!original.matches(nil))
print("Messages transcript, explicit reply, sidebar, outgoing bubble and stale-source checks passed")

// Exercise the real AppKit UTF-16 selection and insertion used by a native reply editor.
let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 620, height: 300))
func openReply(_ typed: String, _ original: String) {
    view.string = typed + "\n\nOn Friday, Anna wrote:\n\n" + original
    view.setSelectedRange(NSRange(location: typed.utf16.count, length: 0))
}
func quotation() -> String? { ReplyMessageText.mailQuote(in: view.string, caret: view.selectedRange().location) }
func accept(_ suffix: String, from source: String) -> WordCompletionRequest.WriteResult {
    let insertion = PredictionPhrase.accept(.visiblePhrase, suffix: suffix, visible: suffix)!.insertion
    let position = view.selectedRange().location
    return WordCompletionRequest().insert(readTarget: {
        quotation() == source ? view.selectedRange() : nil
    }, write: { range in
        view.insertText(insertion, replacementRange: range)
        return true
    }, verify: { view.selectedRange().location == position + insertion.utf16.count && quotation() == source })
}
openReply("Кож", "Проект Кассиопея ведёт Кожемякина.")
let firstQuote = quotation()!
let surname = ReplyMessageText.suffix(in: firstQuote, before: "Кож", prefix: "Кож")!
precondition(accept(surname, from: firstQuote) == .confirmed)
precondition(view.string.hasPrefix("Кожемякина \n"))
openReply("Кож", "Проект Орион ведёт Кожевников.")
precondition(accept(surname, from: firstQuote) == .skipped)
precondition(view.string.hasPrefix("Кож\n"))
openReply("Встреча ", "Встреча 25 ноября.")
let newQuote = quotation()!
let date = ReplyMessageText.suffix(in: newQuote, before: "Встреча ", prefix: "")!
precondition(accept(date, from: newQuote) == .confirmed)
precondition(view.string.hasPrefix("Встреча 25 ноября \n"))
print("AppKit reply insertion preserved the quotation and rejected a suggestion from a replaced message")

for (id, host) in [
    ("ru.keepcoder.Telegram", ReplyMessageReader.Host.telegram), ("com.tdesktop.Telegram", .telegram),
    ("com.openai.chat", .chatGPT), ("com.openai.codex", .chatGPT),
    ("com.google.antigravity", .antigravity), ("com.google.antigravity-ide", .antigravity),
    ("com.google.Chrome", .browser), ("com.apple.Safari", .browser), ("com.brave.Browser", .browser),
    ("company.thebrowser.Browser", .browser), ("org.mozilla.firefox", .browser), ("com.microsoft.edgemac", .browser)
] { precondition(ReplyMessageReader.Host(bundleID: id) == host, id) }
precondition(ReplyMessageReader.Host(bundleID: "com.apple.Terminal") == nil)
precondition(ReplyChatSurface.website(URL(string: "https://web.telegram.org/a/#123")!) == .telegramWeb)
precondition(ReplyChatSurface.website(URL(string: "https://chatgpt.com/c/one")!) == .chatGPT)
precondition(ReplyChatSurface.website(URL(string: "https://chatgpt.com.example.com/")!) == .webChat)
precondition(ReplyChatSurface.website(URL(string: "chrome://settings/")!) == nil)

let chatWindow = CGRect(x: 0, y: 0, width: 1000, height: 720)
let replyBox = CGRect(x: 245, y: 460, width: 340, height: 55)
func chat(_ kind: ReplyChatSurface, path: [Int] = [3, 2, 0]) -> String? {
    kind.message(lineage: path, editorBox: editor, viewport: chatWindow, tree: tree, withinBudget: { true })?.value
}
func chatWindowFixture() -> [Item] {
    [
        Item(role: "AXWebArea", box: chatWindow, children: [1, 2]),
        Item(role: "AXGroup", box: CGRect(x: 0, y: 0, width: 210, height: 700), labels: ["axlandmarknavigation"], children: [8]),
        Item(role: "AXGroup", box: chatWindow, labels: ["axlandmarkmain"], children: [4, 3]),
        Item(role: "AXTextArea", box: editor, labels: ["message input"]),
        Item(role: "AXList", box: timeline, labels: ["chat history"], children: [5, 7]),
        Item(role: "AXGroup", box: replyBox, labels: ["axdocumentarticle", "agent response"], children: [6]),
        Item(role: "AXStaticText", box: replyBox, text: "Project Northwind"),
        Item(role: "AXGroup", box: replyBox.offsetBy(dx: 80, dy: 55), labels: ["user message"], children: [8]),
        Item(role: "AXStaticText", box: replyBox.offsetBy(dx: 80, dy: 55), text: "My own project")
    ]
}
nodes = chatWindowFixture()
for kind in [ReplyChatSurface.antigravity, .chatGPT, .webChat] { precondition(chat(kind) == "Project Northwind") }
nodes[4].labels = []
precondition(chat(.webChat) == nil)
nodes[3].labels = ["xterm-helper-textarea", "message input"]
precondition(chat(.antigravity) == nil)
nodes[3].labels = ["search"]
precondition(chat(.chatGPT) == nil)
nodes[3].labels = ["message input"]
nodes[6].text = "Project Cassiopeia"
precondition(chat(.chatGPT) == "Project Cassiopeia")
precondition(!ReplyMessageReader.Source(node: editorElement, text: "same", scope: "https://chatgpt.com/c/a")
    .matches(.init(node: editorElement, text: "same", scope: "https://chatgpt.com/c/b")))

nodes = chatWindowFixture()
nodes[3].labels = ["prompt-textarea"]
nodes[5].labels = ["axdocumentarticle"]
nodes[5].children = [9, 6]
nodes.append(Item(role: "AXHeading", box: replyBox, text: "ChatGPT said:"))
precondition(chat(.chatGPT) == "Project Northwind")
nodes[9].text = "Agent said"
precondition(chat(.antigravity) == "Project Northwind")
nodes[9].text = "Agent working"
precondition(chat(.antigravity) == "Project Northwind")
nodes[9].text = "Вы сказали:"
precondition(chat(.chatGPT) == nil)
nodes[9].text = "ChatGPT ответил:"
nodes[2].children = [9, 6, 3]
precondition(chat(.chatGPT) == "Project Northwind")

nodes = chatWindowFixture()
nodes[3].labels = ["editable-message-text"]
nodes[5].labels = ["message", "message-list-item"]
nodes[7].labels = ["message-list-item", "own"]
precondition(chat(.telegramWeb) == "Project Northwind")
nodes[5].labels = ["bubble", "is-in"]
nodes[7].labels = ["bubble", "is-out"]
precondition(chat(.telegramWeb) == "Project Northwind")
nodes[2].children = [4, 9]
nodes.append(Item(role: "AXGroup", box: chatWindow, labels: ["composer"], children: [10, 3]))
nodes.append(Item(role: "AXGroup", box: editor.offsetBy(dx: 0, dy: -55), labels: ["composer-reply"], children: [11]))
nodes.append(Item(role: "AXStaticText", box: editor.offsetBy(dx: 0, dy: -55), text: "Explicit older reply"))
precondition(chat(.telegramWeb, path: [3, 9, 2, 0]) == "Explicit older reply")
nodes = chatWindowFixture()
nodes[3].labels = []
nodes[5].labels = []
precondition(chat(.telegram) == "Project Northwind")
nodes[3].labels = ["axsearchfield"]
precondition(chat(.telegram) == nil)
print("Desktop chat, browser origin, author, split pane, draft, explicit reply and thread-switch checks passed")

nodes = chatWindowFixture()
nodes[3].labels = ["editable-message-text"]
nodes[4].labels = []
nodes[5].labels = ["text-content"]
nodes[7].labels = ["text-content"]
nodes[7].box = CGRect(x: 645, y: 535, width: 210, height: 32)
precondition(chat(.telegramWeb) == "Project Northwind")
nodes[5].box = CGRect(x: 245, y: 435, width: 630, height: 50)
precondition(chat(.telegramWeb) == nil) // a flat, full-width row gives no evidence of who sent it
nodes = chatWindowFixture()
nodes[2].children = [1, 3]
precondition(chat(.antigravity) == nil)
precondition(ReplyChatSurface.antigravity.message(lineage: [3, 2, 0], editorBox: editor, viewport: chatWindow,
                                                  tree: tree, withinBudget: { false }) == nil)
print("Flattened Telegram Web bubbles, sidebar isolation and budget cancellation passed")
