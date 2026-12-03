import Foundation

enum PostProcessResponsePolicy {
    static let defaultBaseURL = "http://127.0.0.1:11434/v1"

    static func makeChatCompletionsURL(from rawBaseURL: String) -> URL? {
        var s = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        if !s.hasSuffix("/chat/completions") {
            s += "/chat/completions"
        }
        guard let url = URL(string: s),
              let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              scheme == "https" || (scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)) else {
            return nil
        }
        return url
    }

    static func content(in data: Data, managed: Bool) -> String? {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first,
              (first["finish_reason"] as? String == "stop" || (!managed && first["finish_reason"] == nil)),
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            return nil
        }
        return content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : content
    }
}
