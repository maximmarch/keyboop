import AppKit
import ApplicationServices
import Carbon

/// The prediction worker only supplies a verified focused editor. Never walk sibling windows.
enum ReplyMessageReader {
    enum Host: String {
        case mail = "com.apple.mail"
        case messages = "com.apple.MobileSMS"

        case telegram = "ru.keepcoder.Telegram"
        case chatGPT = "com.openai.chat"
        case antigravity = "com.google.antigravity"
        case browser

        init?(bundleID: String?) {
            switch bundleID?.lowercased() {
            case "com.apple.ichat", "com.apple.mobilesms": self = .messages
            case "com.apple.mail": self = .mail
            case "ru.keepcoder.telegram", "com.tdesktop.telegram", "org.telegram.desktop": self = .telegram
            case "com.openai.chat", "com.openai.codex": self = .chatGPT
            case "com.google.antigravity", "com.google.antigravity-ide": self = .antigravity
            case "com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome", "com.google.chrome.beta",
                 "com.google.chrome.canary", "com.google.chrome.dev", "company.thebrowser.browser", "com.brave.browser",
                 "com.microsoft.edgemac", "org.mozilla.firefox", "org.chromium.chromium", "com.vivaldi.vivaldi": self = .browser
            default: return nil
            }
        }
    }

    struct Source {
        let node: AXUIElement
        let text: String
        var scope: String? = nil
        var imageFingerprint: Int? = nil
        var usedOCR: Bool { imageFingerprint != nil }

        func matches(_ other: Source?) -> Bool {
            guard let other else { return false }
            return CFEqual(node, other.node) && scope == other.scope && text == other.text
        }
    }

    static func read(host: Host, editor: AXUIElement, pid: pid_t, position: Int, length: Int,
                     caret: CGRect, allowOCR: Bool, allowPrivateBrowser: Bool = false, previous: Source? = nil, cancelled: @escaping () -> Bool) -> Source? {
        func active() -> Bool {
            guard !cancelled(), !IsSecureEventInputEnabled(), let app = NSWorkspace.shared.frontmostApplication else { return false }
            return app.processIdentifier == pid && Host(bundleID: app.bundleIdentifier) == host
        }
        guard active() else { return nil }
        let deadline = DispatchTime.now() + .milliseconds(160)
        func withinBudget() -> Bool { !cancelled() && DispatchTime.now() < deadline }
        let candidate: Source?
        switch host {
        case .mail:
            let role = attribute(editor, kAXRoleAttribute) as? String
            guard ["AXTextArea", "AXWebArea", "AXGroup"].contains(role ?? "") else { return nil }
            let count = min(length, ReplyMessageText.mailLimit)
            if position < count, let draft = draftText(editor, length: count),
               let quote = ReplyMessageText.mailQuote(in: draft, caret: position) {
                candidate = Source(node: editor, text: quote)
            } else {
                // A rich-text reply can expose the citation as a blockquote instead of plain text.
                let quotes = descendants(of: editor, tree: tree, while: withinBudget) { node, role in
                    if role == "AXBlockQuote" || attribute(node, kAXSubroleAttribute) as? String == "AXBlockQuote" { return .take }
                    return ["AXGroup", "AXWebArea", "AXParagraph", "AXSection"].contains(role) ? .descend : .skip
                }
                guard withinBudget(), quotes.count == 1, let quote = quotes.first, let box = frame(quote),
                      box.minY >= caret.maxY - 1 else { return nil }
                let parts = descendants(of: quote, tree: tree, while: withinBudget) { node, role in
                    if role == "AXStaticText" { return .take }
                    if attribute(node, kAXSubroleAttribute) as? String == "AXBlockQuote" { return .skip }
                    return ["AXGroup", "AXParagraph", "AXLink", "AXHeading"].contains(role) ? .descend : .skip
                }
                let value = parts.compactMap { attribute($0, kAXValueAttribute) as? String }.joined(separator: " ")
                candidate = source(node: quote, value: value, box: box, editor: editor, pid: pid,
                                   allowOCR: allowOCR && frame(editor)?.contains(box) == true, previous: previous, active: active)
            }
        case .messages:
            guard let editorBox = frame(editor), let window = element(editor, kAXWindowAttribute),
                  isMessageEditor(editor) else { return nil }
            guard let bubble = messageAbove(editorBox, in: window, tree: tree, withinBudget: withinBudget) else { return nil }
            candidate = source(node: bubble.node, value: bubble.value, box: bubble.box, editor: editor,
                               pid: pid, allowOCR: allowOCR, previous: previous, active: active)
        case .telegram, .chatGPT, .antigravity, .browser:
            guard let box = frame(editor),
                  let surface = chatSurface(host: host, editor: editor, allowPrivateBrowser: allowPrivateBrowser, withinBudget: withinBudget),
                  let bubble = surface.kind.message(lineage: surface.path, editorBox: box, viewport: surface.viewport,
                                                    tree: chatTree, withinBudget: withinBudget) else { return nil }
            var result = source(node: bubble.node, value: bubble.value, box: bubble.box, editor: editor,
                                pid: pid, allowOCR: allowOCR, previous: previous?.scope == surface.identity ? previous : nil,
                                active: active)
            result?.scope = surface.identity
            candidate = result
        }
        return active() ? candidate : nil
    }

    private struct ChatSurface {
        let kind: ReplyChatSurface
        let path: [AXUIElement]
        let viewport: CGRect
        let identity: String?
    }

    private static func chatSurface(host: Host, editor: AXUIElement, allowPrivateBrowser: Bool, withinBudget: () -> Bool) -> ChatSurface? {
        var path = [editor]
        while path.count < 40, withinBudget(), let node = path.last {
            AXUIElementSetMessagingTimeout(node, 0.025)
            let role = attribute(node, kAXRoleAttribute) as? String
            if role == "AXWebArea" || role == "AXWindow" {
                guard let viewport = frame(node) else { return nil }
                let rawURL = role == "AXWebArea" ? attribute(node, kAXURLAttribute) : nil
                let url = (rawURL as? URL) ?? (rawURL as? String).flatMap(URL.init(string:))
                let kind: ReplyChatSurface
                switch host {
                case .browser:
                    guard role == "AXWebArea", let url, let website = ReplyChatSurface.website(url) else { return nil }
                    kind = website
                case .chatGPT, .antigravity:
                    // Embedded pages in agent apps may belong to a separate website.
                    if let url, let web = ReplyChatSurface.website(url),
                       !["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host ?? "") {
                        if host == .chatGPT && web == .chatGPT { kind = .chatGPT }
                        else { return nil }
                    } else { kind = host == .chatGPT ? .chatGPT : .antigravity }
                case .telegram: kind = .telegram
                default: return nil
                }
                let window = element(editor, kAXWindowAttribute)
                let title = window.flatMap { attribute($0, kAXTitleAttribute) as? String }
                if host == .browser, !allowPrivateBrowser, let title,
                   ["incognito", "inprivate", "private browsing", "private window", "приватн", "инкогнито", "частный доступ"]
                    .contains(where: title.lowercased().contains) { return nil }
                let visible = window.flatMap(frame).map { viewport.intersection($0) } ?? viewport
                // Hashes and paths can distinguish Telegram peers and ChatGPT threads in a reused tab.
                return ChatSurface(kind: kind, path: path, viewport: visible,
                                   identity: url?.absoluteString ?? title)
            }
            guard let parent = element(node, kAXParentAttribute), !path.contains(parent) else { return nil }
            path.append(parent)
        }
        return nil
    }

    struct Bubble<Node> {
        let node: Node
        let box: CGRect
        let value: String
    }

    // Keep the transcript selection independent of the AX transport so a reused reply field,
    // the sidebar and the outgoing side can be exercised with a deterministic window tree.
    struct Tree<Node> {
        let children: (Node, Bool) -> [Node]
        let role: (Node) -> String?
        let frame: (Node) -> CGRect?
        let labels: (Node) -> [String]
        let value: (Node) -> String?
    }

    static func messageAbove<Node>(_ editor: CGRect, in window: Node, tree: Tree<Node>,
                                   withinBudget: () -> Bool) -> Bubble<Node>? {
        var previews: [Node] = []
        let transcripts = descendants(of: window, tree: tree, while: withinBudget) { node, role in
            guard containers.contains(role) else { return .skip }
            let box = tree.frame(node)
            if let box, !box.isEmpty, (editor.midX < box.minX || editor.midX > box.maxX) { return .skip }
            let names = tree.labels(node)
            if names.contains("reply preview") || names.contains("предпросмотр ответа") {
                previews.append(node)
                return .skip
            }
            if names.contains(where: transcriptLabels.contains), let box, box.midY < editor.minY {
                // A floating composer can overlap the timeline. A window-sized generic group
                // can share its title too; only accept that shape for a named collection.
                let collection = ["AXList", "AXTable", "AXCollection", "AXLayoutArea", "AXScrollArea"].contains(role)
                if collection || box.maxY <= editor.minY + 8 { return .take }
            }
            return .descend
        }
        guard withinBudget() else { return nil }
        if !previews.isEmpty {
            guard previews.count == 1, let preview = previews.first, let box = tree.frame(preview) else { return nil }
            let nodes = descendants(of: preview, tree: tree, while: withinBudget) { _, role in
                role == "AXStaticText" ? .take : (containers.contains(role) ? .descend : .skip)
            }
            let value = nodes.compactMap(tree.value).joined(separator: " ")
            return withinBudget() ? Bubble(node: preview, box: box, value: value) : nil
        }
        guard transcripts.count == 1, let transcript = transcripts.first, let area = tree.frame(transcript) else { return nil }
        var bubbles: [Bubble<Node>] = []
        _ = descendants(of: transcript, tree: tree, while: withinBudget, newestFirst: true) { node, role in
            guard let box = tree.frame(node) else { return containers.contains(role) ? .descend : .skip }
            guard area.intersects(box), box.minY < editor.minY else { return .skip }
            let names = tree.labels(node)
            let outgoing = ["your imessage", "your text message", "ваше сообщение imessage", "ваше текстовое сообщение"]
            if names.contains(where: { label in outgoing.contains(where: label.hasPrefix) }) { return .skip }
            let received = names.contains(where: { $0.hasPrefix("message received:") || $0.hasPrefix("сообщение получено:") })
            let incoming = received || isIncomingBubble(box, in: area)
            let isText = ["AXStaticText", "AXTextArea", "AXTextField"].contains(role)
            let isBubble = received || names.contains(where: { $0.contains("balloon") || $0.contains("bubble") ||
                $0 == "message" || $0 == "сообщение" })
            if incoming && (isText || isBubble) && area.contains(box) && box.maxY <= editor.minY + 1 {
                var value = tree.value(node) ?? ""
                if ["message", "сообщение", "imessage"].contains(value.lowercased()) { value = "" }
                if received, let colon = value.firstIndex(of: ":"),
                   ["message received", "сообщение получено"].contains(value[..<colon].lowercased()) {
                    value = String(value[value.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                }
                if value.isEmpty && isBubble && containers.contains(role) {
                    let textNodes = descendants(of: node, tree: tree, while: withinBudget) { _, childRole in
                        childRole == "AXStaticText" ? .take : (containers.contains(childRole) ? .descend : .skip)
                    }
                    value = textNodes.compactMap(tree.value).joined(separator: " ")
                }
                bubbles.append(Bubble(node: node, box: box, value: value))
                return .skip
            }
            return containers.contains(role) ? .descend : .skip
        }
        guard withinBudget() else { return nil }
        return bubbles.max {
            if $0.box.maxY == $1.box.maxY { return $0.value.isEmpty && !$1.value.isEmpty }
            return $0.box.maxY < $1.box.maxY
        }
    }

    static func isIncomingBubble(_ box: CGRect, in area: CGRect) -> Bool {
        // An ambiguous full-width or centered row (for example a timestamp) has no direction.
        let leading = box.minX - area.minX
        let trailing = area.maxX - box.maxX
        return leading >= 0 && leading < area.width * 0.20 && trailing > leading + area.width * 0.12
    }

    private static let transcriptLabels: Set<String> = ["messages", "сообщения", "chat transcript", "transcriptcollectionview", "cktranscriptcollectionview"]
    private static let containers: Set<String> = ["AXGroup", "AXSplitGroup", "AXScrollArea", "AXList", "AXTable", "AXLayoutArea",
                                                  "AXRow", "AXCell", "AXCollection", "AXBrowser"]
    private static func isMessageEditor(_ editor: AXUIElement) -> Bool {
        let names = labels(editor)
        return names.contains { value in
            ["imessage", "message", "сообщение", "reply", "ответить", "message entry area", "область ввода сообщения"].contains(value) ||
                value.contains("messageentry") || value.contains("message entry") ||
                value.hasPrefix("text message") || value.hasPrefix("текстовое сообщение")
        } || (attribute(editor, kAXRoleAttribute) as? String == "AXTextArea" && names.isEmpty)
    }

    private enum Visit { case skip, descend, take }
    private static let tree = Tree<AXUIElement>(children: children, role: { node in
        AXUIElementSetMessagingTimeout(node, 0.025)
        return attribute(node, kAXRoleAttribute) as? String
    }, frame: frame, labels: labels, value: { node in
        for key in [kAXValueAttribute, kAXDescriptionAttribute, kAXTitleAttribute] {
            if let value = attribute(node, key) as? String, !value.isEmpty { return value }
        }
        return nil
    })

    private static let chatTree = Tree<AXUIElement>(children: children, role: tree.role, frame: frame, labels: { node in
        // Chromium/WebKit publish DOM classes and identifiers separately from accessible names.
        let keys = [kAXIdentifierAttribute, kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute,
                    kAXSubroleAttribute, "AXDOMIdentifier", "AXDOMClassList", "AXARIARole"]
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(node, keys as CFArray, [], &values) == .success,
              let values = values as? [Any] else { return [] }
        return values.flatMap { value -> [String] in
            if let names = value as? [String] { return names }
            if let name = value as? String { return [name] }
            return []
        }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    }, value: tree.value)

    private static func children(_ node: AXUIElement, newestFirst: Bool) -> [AXUIElement] {
        for key in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
            var total: CFIndex = 0
            guard AXUIElementGetAttributeValueCount(node, key as CFString, &total) == .success, total > 0 else { continue }
            var raw: CFArray?
            let count = min(total, 32)
            if AXUIElementCopyAttributeValues(node, key as CFString, newestFirst ? total - count : 0, count, &raw) == .success,
               let result = raw as? [AXUIElement] { return newestFirst ? Array(result.reversed()) : result }
        }
        return []
    }

    private static func descendants<Node>(of root: Node, tree: Tree<Node>, while valid: () -> Bool,
                                          newestFirst: Bool = false, visit: (Node, String) -> Visit) -> [Node] {
        var stack = Array(tree.children(root, newestFirst).reversed())
        var taken: [Node] = []
        var visited = 0
        while let node = stack.popLast(), visited < 100, valid() {
            visited += 1
            guard let role = tree.role(node) else { continue }
            switch visit(node, role) {
            case .take: taken.append(node)
            case .descend: stack.append(contentsOf: tree.children(node, newestFirst).reversed())
            case .skip: break
            }
        }
        return taken
    }

    private static func source(node: AXUIElement, value: String, box: CGRect, editor: AXUIElement, pid: pid_t,
                               allowOCR: Bool, previous: Source?, active: @escaping () -> Bool) -> Source? {
        if let text = ReplyMessageText.bounded(value) { return Source(node: node, text: text) }
        guard allowOCR, active(), let window = element(editor, kAXWindowAttribute), let windowBox = frame(window),
              let image = ReplyMessageOCR.capture(in: box, window: windowBox, pid: pid, active: active),
              let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        var hasher = Hasher()
        hasher.combine(image.width)
        hasher.combine(image.height)
        hasher.combine(bytes: UnsafeRawBufferPointer(start: bytes, count: CFDataGetLength(data)))
        let fingerprint = hasher.finalize()
        if let previous, CFEqual(previous.node, node), previous.imageFingerprint == fingerprint { return previous }
        guard active(), let text = ReplyMessageOCR.recognize(image) else { return nil }
        return Source(node: node, text: text, imageFingerprint: fingerprint)
    }

    private static func draftText(_ editor: AXUIElement, length: Int) -> String? {
        var range = CFRange(location: 0, length: length)
        var raw: CFTypeRef?
        if let span = AXValueCreate(.cfRange, &range),
           AXUIElementCopyParameterizedAttributeValue(editor, kAXStringForRangeParameterizedAttribute as CFString, span, &raw) == .success,
           let string = raw as? String { return string }
        if let string = attribute(editor, kAXValueAttribute) as? NSString {
            return string.substring(to: min(length, string.length))
        }
        // WebKit can expose only text markers for the very same composer WordCompletion verified.
        func parameter(_ name: String, _ argument: CFTypeRef) -> CFTypeRef? {
            var result: CFTypeRef?
            return AXUIElementCopyParameterizedAttributeValue(editor, name as CFString, argument, &result) == .success ? result : nil
        }
        guard let span = parameter("AXTextMarkerRangeForUIElement", editor),
              let count = parameter("AXLengthForTextMarkerRange", span) as? Int, (1...16_384).contains(count),
              let string = parameter("AXStringForTextMarkerRange", span) as? NSString, string.length == count else { return nil }
        return string.substring(to: min(length, count))
    }

    private static func labels(_ node: AXUIElement) -> [String] {
        [kAXIdentifierAttribute, kAXDescriptionAttribute, kAXTitleAttribute, kAXPlaceholderValueAttribute].compactMap {
            (attribute(node, $0) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty }
    }

    private static func element(_ node: AXUIElement, _ key: String) -> AXUIElement? {
        guard let raw = attribute(node, key), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func attribute(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var raw: CFTypeRef?
        return AXUIElementCopyAttributeValue(node, key as CFString, &raw) == .success ? raw : nil
    }

    private static func frame(_ node: AXUIElement) -> CGRect? {
        guard let p = attribute(node, kAXPositionAttribute), CFGetTypeID(p) == AXValueGetTypeID(),
              let s = attribute(node, kAXSizeAttribute), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &point), AXValueGetValue(s as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return CGRect(origin: point, size: size)
    }
}
