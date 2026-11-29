import Foundation

/// Select one message in the pane containing the verified composer. Web views are independent roots.
enum ReplyChatSurface {
    case telegram, telegramWeb, chatGPT, antigravity, webChat

    static func website(_ url: URL) -> Self? {
        guard ["https", "http"].contains(url.scheme?.lowercased()), let host = url.host?.lowercased() else { return nil }
        switch host {
        case "chatgpt.com", "chat.openai.com": return .chatGPT
        case "web.telegram.org": return .telegramWeb
        default: return .webChat
        }
    }

    private var isTelegram: Bool { self == .telegram || self == .telegramWeb }
    private static let composerNames: Set<String> = [
        "message", "message…", "message...", "message input", "write a message", "write a message…", "type a message",
        "send a message", "message chatgpt", "ask anything", "ask anything…", "ask a follow-up", "message_input",
        "prompt-textarea", "editable-message-text", "input-message-input", "chatinputtextview", "composer-input",
        "что нового?", "message input field", "message chatgpt…", "new message", "отправьте сообщение",
        "сообщение", "сообщение…", "написать сообщение", "введите сообщение", "отправить сообщение", "спросите что-нибудь"
    ]
    private static let excluded: Set<String> = [
        "axlandmarknavigation", "axlandmarksearch", "axsearchfield", "axsecuretextfield", "axdialog",
        "navigation", "sidebar", "conversation list", "chat list", "список чатов", "search", "поиск", "terminal",
        "monaco-editor", "native-edit-context", "xterm", "xterm-helper-textarea", "code-editor"
    ]
    private static let histories: Set<String> = [
        "axapplicationlog", "log", "chat history", "message history", "conversation history", "chat messages",
        "messages", "история сообщений", "история чата", "сообщения", "chathistoryview", "message-list", "bubbles"
    ]
    private static let incoming: Set<String> = [
        "agent response", "assistant message", "assistant response", "assistant-message", "incoming message",
        "message-in", "ответ ассистента", "ответ агента", "входящее сообщение"
    ]
    private static let outgoing: Set<String> = [
        "user message", "user-message", "outgoing message", "message-out", "сообщение пользователя", "исходящее сообщение"
    ]
    private static let chatGPTHeadings: Set<String> = [
        "chatgpt said", "chatgpt сказал", "chatgpt сказал(а)", "chatgpt ответил", "chatgpt ответил(а)", "chatgpt", "assistant"
    ]
    private static let userHeadings: Set<String> = ["you said", "вы сказали", "вы написали", "you", "user"]

    private static let skipRoles: Set<String> = [
        "AXToolbar", "AXMenu", "AXMenuBar", "AXMenuItem", "AXTabGroup", "AXDrawer", "AXSheet",
        "AXTextField", "AXTextArea", "AXComboBox", "AXButton", "AXSearchField", "AXWebArea", "AXPopUpButton"
    ]
    private static let textRoles: Set<String> = ["AXStaticText", "AXText", "AXLink"]

    func message<Node: Equatable>(lineage: [Node], editorBox: CGRect, viewport: CGRect,
                                  tree: ReplyMessageReader.Tree<Node>, withinBudget: () -> Bool) -> ReplyMessageReader.Bubble<Node>? {
        guard let editor = lineage.first, lineage.count >= 2, !viewport.isEmpty else { return nil }
        let path = lineage.map { Set(tree.labels($0)) }
        guard withinBudget(), !path.contains(where: { !$0.isDisjoint(with: Self.excluded) }) else { return nil }
        let input = path[0]
        let named = !input.isDisjoint(with: Self.composerNames) || input.contains { name in
            name.hasPrefix("ask anything") || name.hasPrefix("спросите что") || name.hasPrefix("write a message") ||
                name.hasPrefix("напишите сообщение") || name.hasPrefix("сообщение для") ||
                name.hasPrefix("message #") || name.hasPrefix("message @") || name.hasPrefix("message to ")
        }
        let editorAncestors = path.prefix(4).reduce(into: Set<String>()) { $0.formUnion($1) }
        let scopedInput = !editorAncestors.isDisjoint(with: ["composer", "composer-input", "input-message-container",
                                                              "chatinputtextview", "message-input", "prompt-textarea"])
        let nativeText = self == .telegram && tree.role(editor) == "AXTextArea"
        let richChat = (self == .chatGPT || self == .telegramWeb) && input.contains("prosemirror")
        guard named || scopedInput || nativeText || richChat else { return nil }

        // Start at the innermost common parent. This gives an explicit reply next to the
        // composer precedence over the timeline and keeps split panes independent.
        // Telegram Web may flatten the message wrappers while keeping the rendered text
        // bubble. Restrict the directional check to the composer column in that case.
        let telegramColumn = path.firstIndex(where: { !$0.isDisjoint(with: ["middlecolumn", "middle-column", "column-center"]) })
            .flatMap { tree.frame(lineage[$0]) } ?? editorBox.insetBy(dx: -42, dy: 0)
        var remaining = 220
        var exhausted = false
        typealias Bubble = ReplyMessageReader.Bubble<Node>
        func visit() -> Bool {
            guard remaining > 0, withinBudget() else { exhausted = true; return false }
            remaining -= 1
            return true
        }
        func heading(_ node: Node) -> String? {
            guard tree.role(node) == "AXHeading" else { return nil }
            let name = tree.value(node) ?? tree.children(node, false).compactMap(tree.value).joined(separator: " ")
            return name.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":"))).lowercased()
        }
        func plainText(_ nodes: [Node]) -> String {
            var parts: [String] = []
            var size = 0
            func append(_ node: Node) {
                guard size < ReplyMessageText.limit, visit(), let role = tree.role(node),
                      !Self.skipRoles.contains(role), node != editor else { return }
                if let box = tree.frame(node), !box.isEmpty,
                   box.maxX <= editorBox.minX || box.minX >= editorBox.maxX || box.minY >= editorBox.minY { return }
                if !Self.textRoles.contains(role) {
                    let labels = Set(tree.labels(node))
                    guard labels.isDisjoint(with: Self.excluded), labels.isDisjoint(with: Self.outgoing),
                          !labels.contains("own"), !labels.contains("is-out") else { return }
                }
                if Self.textRoles.contains(role), let value = tree.value(node), !value.isEmpty {
                    parts.append(value)
                    size += value.utf16.count + 1
                } else if role != "AXImage" {
                    let children = tree.children(node, false)
                    if children.isEmpty, let value = tree.value(node), !Self.incoming.contains(value.lowercased()),
                       !(value == "Message" || value == "Сообщение") {
                        parts.append(value)
                        size += value.utf16.count
                    } else {
                        for child in children { append(child) }
                    }
                }
            }
            for node in nodes { append(node) }
            return parts.joined(separator: " ")
        }

        var candidate: Bubble?
        var preview: Bubble?
        func consider(_ node: Node, content: [Node], box: CGRect, isPreview: Bool = false) {
            let above = CGRect(x: viewport.minX, y: viewport.minY, width: viewport.width,
                               height: max(0, editorBox.minY - viewport.minY))
            let visible = box.intersection(above)
            guard !visible.isEmpty,
                  visible.maxX > editorBox.minX, visible.minX < editorBox.maxX else { return }
            if !isPreview, let candidate, candidate.box.maxY >= visible.maxY { return }
            let bubble = Bubble(node: node, box: visible, value: plainText(content))
            if isPreview { preview = bubble } else { candidate = bubble }
        }
        func headingTurns(_ reverse: [Node]) {
            let authors: Set<String>
            switch self {
            case .chatGPT: authors = Self.chatGPTHeadings
            case .antigravity: authors = ["agent said", "agent working"]
            default: return
            }
            var body: Node?
            for child in reverse {
                if let name = heading(child), authors.contains(name) || Self.userHeadings.contains(name) {
                    if authors.contains(name), let body, let bounds = tree.frame(body) {
                        consider(child, content: [body], box: bounds)
                    }
                    body = nil
                } else if let role = tree.role(child), !Self.skipRoles.contains(role) {
                    // The next content sibling belongs to this heading even when the browser
                    // flattens the article. Later siblings can already belong to another turn.
                    body = child
                }
            }
        }
        func inspect(_ node: Node, history: CGRect?, depth: Int) {
            guard depth < 24, visit(), let role = tree.role(node), !Self.skipRoles.contains(role), node != editor else { return }
            let labels = Set(tree.labels(node))
            guard labels.isDisjoint(with: Self.excluded), labels.isDisjoint(with: Self.outgoing),
                  !labels.contains("is-out"), !labels.contains("own") else { return }
            let box = tree.frame(node)
            if let box, !box.isEmpty, !box.intersects(viewport) || box.maxX <= editorBox.minX ||
                box.minX >= editorBox.maxX || box.minY >= editorBox.maxY { return }
            if let candidate, let box, !box.isEmpty, box.maxY < candidate.box.maxY { return }
            let leaf = Self.textRoles.contains(role)
            var timeline = history
            if !leaf, !labels.isDisjoint(with: Self.histories), let box { timeline = box }
            if self == .telegram, history == nil, ["AXTable", "AXList", "AXScrollArea"].contains(role),
               let box, box.contains(CGPoint(x: editorBox.midX, y: box.midY)), box.midY < editorBox.minY {
                timeline = box
            }

            let isPreview = isTelegram && history == nil && !leaf &&
                !labels.isDisjoint(with: ["reply preview", "предпросмотр ответа", "composer-reply", "reply-wrapper",
                                          "replying to", "ответ на сообщение"])
            if isPreview, let box, box.maxY >= editorBox.minY - 100 {
                consider(node, content: [node], box: box, isPreview: true)
                return
            }
            let marked = !leaf && !labels.isDisjoint(with: Self.incoming)
            let telegramBubble = isTelegram && (labels.contains("message-list-item") ||
                (labels.contains("bubble") && labels.contains("is-in")))
            let alignedBubble: Bool
            if self == .telegram, leaf, let box, let timeline {
                alignedBubble = ReplyMessageReader.isIncomingBubble(box, in: timeline)
            } else if self == .telegramWeb, !labels.isDisjoint(with: ["text-content", "message-text", "translatable-message"]),
                      let box {
                alignedBubble = ReplyMessageReader.isIncomingBubble(box, in: timeline ?? telegramColumn)
            } else { alignedBubble = false }
            if let box, marked && (self != .webChat || timeline != nil) || telegramBubble || alignedBubble {
                consider(node, content: [node], box: box)
                return
            }
            guard !leaf, role != "AXImage" else { return }
            // ChatGPT and the standalone Antigravity app expose author headings above the answer.
            // Some renderers flatten the article, leaving several turns as siblings.
            let reverse = tree.children(node, true)
            headingTurns(reverse)
            for child in reverse { inspect(child, history: timeline, depth: depth + 1); if exhausted { return } }
        }

        for i in 1..<lineage.count {
            let parent = lineage[i]
            let history = path[i].isDisjoint(with: Self.histories) ? nil : tree.frame(parent)
            let siblings = tree.children(parent, true).filter { $0 != lineage[i - 1] }
            headingTurns(siblings)
            for sibling in siblings {
                inspect(sibling, history: history, depth: 0)
                if exhausted { return nil }
            }
            if let result = preview ?? candidate, withinBudget() { return result }
            if !path[i].isDisjoint(with: ["axlandmarkmain", "conversation-view", "chat-panel", "middle-column"]) { break }
        }
        return nil
    }
}
