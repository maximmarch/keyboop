import Foundation

/// Only the newest quoted message is eligible; the draft and older correspondence have other authors.
enum ReplyMessageText {
    static let limit = 4096
    static let mailLimit = 12_288

    static func mailQuote(in draft: String, caret: Int) -> String? {
        // Preserve UTF-16 offsets when a rich-text editor uses CRLF or paragraph separators.
        let normalized = draft.replacingOccurrences(of: "\r\n", with: " \n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var offset = 0
        var collecting = false
        var explicitQuote = false
        var body: [String] = []
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            defer { offset += raw.utf16.count + 1 }
            let quoted = line.hasPrefix(">")
            let content = quoted ? String(line.dropFirst()).trimmingCharacters(in: .whitespaces) : line
            if isAttribution(content) || content.hasPrefix(">") {
                if collecting || offset < caret || content.hasPrefix(">") { break }
                collecting = true
                continue
            }
            if !collecting && quoted && offset >= caret { collecting = true }
            if collecting && quoted { explicitQuote = true }
            if explicitQuote && !quoted && !content.isEmpty { break }
            guard collecting else {
                if quoted { return nil }
                continue
            }
            if content == "--" || content == "Begin forwarded message:" || content == "Начало переадресованного сообщения:" { break }
            body.append(content)
        }
        return bounded(body.joined(separator: "\n"))
    }

    private static func isAttribution(_ line: String) -> Bool {
        let text = line.lowercased()
        return (text.hasPrefix("on ") && text.hasSuffix(" wrote:")) ||
            [" написал(а):", " написал:", " написала:", " пишет:"].contains(where: text.hasSuffix)
    }

    static func bounded(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard trimmed.count > limit else { return trimmed }
        let head = trimmed.prefix(limit)
        guard let boundary = head.lastIndex(where: \.isWhitespace) else { return nil }
        return String(head[..<boundary]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Use complete prose tokens, preserving the author's spelling. Ambiguous matches fall through.
    static func suffix(in message: String, before: String, prefix: String) -> String? {
        guard !PredictionReferenceIndex.isInsideCode(before) else { return nil }
        let lines = message.components(separatedBy: .newlines)
        var alternatives = Set<String>()
        if !prefix.isEmpty {
            let key = WordCompletionIndex.key(prefix)
            var inCode = false
            for line in lines {
                for token in line.split(whereSeparator: \.isWhitespace) {
                    let containsCode = token.contains("`")
                    let skip = inCode || containsCode
                    if containsCode && PredictionReferenceIndex.isInsideCode(String(token)) { inCode.toggle() }
                    guard !skip else { continue }
                    let word = clean(token)
                    guard WordCompletionIndex.isWord(WordCompletionIndex.key(word)) else { continue }
                    if WordCompletionIndex.key(word) == key { return nil }
                    if let suffix = PredictionReferenceIndex.renderSuffix(of: word, matching: prefix) {
                        alternatives.insert(suffix)
                    }
                }
            }
        } else {
            // At a word boundary echo only a named term or date after a literal matching cue.
            // E.g. “Проект Кассиопея” after “проект ”, or “25 ноября” after “25 ”.
            guard before.last == " ", before.dropLast().last?.isWhitespace == false else { return nil }
            let lastLine = before.split(whereSeparator: \.isNewline).last ?? ""
            let typed = lastLine.split(whereSeparator: \.isWhitespace).suffix(2).map { WordCompletionIndex.key(String($0)) }
            guard let cue = typed.last else { return nil }
            let previousCue: String?
            if ["в", "на", "on", "at"].contains(cue) {
                guard typed.count == 2, let previous = typed.first, WordCompletionIndex.isWord(previous) else { return nil }
                previousCue = previous
            } else {
                guard (cue.count >= 3 && WordCompletionIndex.isWord(cue)) || isDay(cue) else { return nil }
                previousCue = nil
            }
            var inCode = false
            for line in lines {
                let code = inCode || line.contains("`")
                if PredictionReferenceIndex.isInsideCode(line) { inCode.toggle() }
                guard !code else { continue }
                let words = line.split(whereSeparator: \.isWhitespace).map(clean)
                for i in words.indices.dropFirst() where WordCompletionIndex.key(words[i - 1]) == cue {
                    if let previousCue, i < 2 || WordCompletionIndex.key(words[i - 2]) != previousCue { continue }
                    let word = words[i]
                    let following = i + 1 < words.count ? words[i + 1] : ""
                    if (isDay(word) && months.contains(following.lowercased())) ||
                        (months.contains(word.lowercased()) && isDay(following)) {
                        alternatives.insert(word + " " + following)
                    } else if word.range(of: #"^(?:0?[1-9]|[12][0-9]|3[01])[./](?:0?[1-9]|1[0-2])(?:[./][0-9]{2,4})?$"#, options: .regularExpression) != nil ||
                        (WordCompletionIndex.isWord(word.lowercased()) &&
                         (word.first?.isUppercase == true || calendarWords.contains(word.lowercased()))) {
                        alternatives.insert(word)
                    }
                }
            }
        }
        return alternatives.count == 1 ? alternatives.first : nil
    }

    private static let months: Set<String> = Set("января февраля марта апреля мая июня июля августа сентября октября ноября декабря january february march april may june july august september october november december".split(separator: " ").map(String.init))
    private static let calendarWords = months.union("понедельник вторник среда среду четверг пятница пятницу суббота субботу воскресенье monday tuesday wednesday thursday friday saturday sunday".split(separator: " ").map(String.init))

    private static func isDay(_ text: String) -> Bool {
        (1...2).contains(text.count) && text.utf8.allSatisfy { (48...57).contains($0) } && Int(text).map { (1...31).contains($0) } == true
    }

    private static func clean(_ token: Substring) -> String {
        String(token).trimmingCharacters(in: CharacterSet(charactersIn:
            WordCompletionIndex.openingPunctuation + WordCompletionIndex.closingPunctuation))
    }
}
