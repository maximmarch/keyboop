import Foundation

enum SageTypingMode: String, CaseIterable {
    case automatic, confirmation, off

    var localizationKey: String { "sage.typing." + rawValue }
}

protocol SageTypingEditor {
    var isFocused: Bool { get }
    var selection: NSRange? { get }
    func select(_ range: NSRange) -> Bool
    func text(in range: NSRange) -> String?
    func replaceSelection(with text: String) -> Bool
    func collapseSelection()
}

enum SageCorrectionText {
    static let typingWindowLength = 384

    private static let sentenceBoundary = try! NSRegularExpression(pattern: #"[.!?…]+[»”"’\)\]]*\h+|\R\h*"#)

    static func typingRange(before: String, startsAtFieldStart: Bool) -> NSRange? {
        let text = before as NSString
        let endOfBody = before.trimmingCharacters(in: .whitespacesAndNewlines)
        guard endOfBody.count >= 2, before.last?.isNewline == false else { return nil }
        let trailing = before.reversed().prefix(while: \.isWhitespace)
        guard !trailing.contains(where: \.isNewline) else { return nil }
        let bodyEnd = text.length - String(trailing).utf16.count
        let start = sentenceBoundary.matches(in: before, range: NSRange(location: 0, length: text.length))
            .map { NSMaxRange($0.range) }.last { $0 < bodyEnd }
        guard let start = start ?? (startsAtFieldStart ? 0 : nil) else { return nil }
        let range = NSRange(location: start, length: text.length - start)
        guard supports(text.substring(with: range)) else { return nil }
        return range
    }

    struct TypingEdit {
        let range: NSRange
        let replacement: String

        func apply(to original: String, startingAt start: Int, in editor: SageTypingEditor) -> Bool {
            guard editor.isFocused else { return false }
            let source = original as NSString
            let change = NSRange(location: start + range.location, length: range.length)
            var caret = NSRange(location: start + source.length, length: 0)
            defer {
                // A setter can expand the selection or change it even when it reports failure.
                if editor.isFocused || (change.length > 0 && editor.selection == change) {
                    restoreCaret(caret, in: editor)
                }
            }

            guard editor.select(change), editor.selection == change, editor.isFocused else { return false }
            let expected = source.substring(with: range)
            guard range.length == 0 || editor.text(in: change)?.utf16.elementsEqual(expected.utf16) == true else {
                return false
            }

            let wrote = editor.replaceSelection(with: replacement)
            let corrected = source.replacingCharacters(in: range, with: replacement)
            let updated = NSRange(location: start, length: corrected.utf16.count)
            let verified = editor.text(in: updated)?.utf16.elementsEqual(corrected.utf16) == true
            if verified { caret.location = NSMaxRange(updated) }
            return verified || wrote
        }

        private func restoreCaret(_ caret: NSRange, in editor: SageTypingEditor) {
            _ = editor.select(caret)
            guard editor.selection != caret else { return }
            _ = editor.select(caret)
            if let selection = editor.selection, selection.length > 0, editor.isFocused {
                editor.collapseSelection()
            }
        }
    }

    /// Count word replacements in a confirmed correction. Ignore punctuation,
    /// reordered words and extra insertions. No input text leaves this call.
    static func changedWordCount(from original: String, to corrected: String) -> Int {
        func words(_ text: String) -> [Substring] {
            text.split { !$0.isLetter && !$0.isNumber }
        }
        let before = words(original), after = words(corrected)
        var remaining: [Substring: Int] = [:]
        for word in before { remaining[word, default: 0] += 1 }
        var changed = min(before.count, after.count)
        for word in after where remaining[word, default: 0] > 0 {
            remaining[word, default: 0] -= 1
            changed -= 1
        }
        return changed
    }

    // A pause is not a sentence boundary. Keep the user's ending while
    // allowing spelling and punctuation corrections inside the fragment.
    private static func preservingTypedEnding(_ original: String, answer: String) -> String {
        let marks = ".,!?…:;"
        let typed = original.trimmingCharacters(in: .whitespacesAndNewlines)
        let proposed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let ending = typed.reversed().prefix { marks.contains($0) }
        let added = proposed.reversed().prefix { marks.contains($0) }
        return proposed.dropLast(added.count).trimmingCharacters(in: .whitespaces) + String(ending.reversed())
    }

    static func typingEdit(from original: String, to answer: String, mode: SageTypingMode = .confirmation) -> TypingEdit? {
        guard mode != .off, answer.utf16.count <= typingWindowLength else { return nil }
        let proposal = mode == .automatic ? preservingTypedEnding(original, answer: answer) : answer
        guard let corrected = validated(proposal, for: original),
              preservesMeaningMarkers(original, corrected) else { return nil }
        // A typing correction should make local spelling or punctuation edits.
        let before = Array(original)
        let after = Array(corrected)
        let limit = max(2, before.count / 4)
        guard abs(before.count - after.count) <= limit,
              editDistance(before, after) <= limit else { return nil }
        let prefix = zip(before, after).prefix { $0 == $1 }.count
        let suffix = zip(before.dropFirst(prefix).reversed(), after.dropFirst(prefix).reversed())
            .prefix { $0 == $1 }.count
        let old = String(before[prefix..<(before.count - suffix)])
        let new = String(after[prefix..<(after.count - suffix)])
        guard !old.utf16.elementsEqual(new.utf16) else { return nil }
        let range = NSRange(location: String(before.prefix(prefix)).utf16.count, length: old.utf16.count)
        let overlapsProtectedText = TypographyContextAnalyzer.findProtectedRanges(in: original).contains {
            let protected = NSRange($0, in: original)
            return range.location < NSMaxRange(protected) && NSMaxRange(range) > protected.location
        }
        guard !overlapsProtectedText else { return nil }
        return TypingEdit(range: range, replacement: new)
    }

    // Dictation can be much longer than a model request. Cut on whitespace and leave
    // the original separators in place, including the exact newline sequence.
    static let dictationChunkBytes = 720
    private static let dictationToken = try! NSRegularExpression(pattern: #"\R|[^\s]+\h*|\h+"#)

    static func dictationChunks(_ text: String) -> [String] {
        let source = text as NSString
        let matches = dictationToken.matches(in: text, range: NSRange(location: 0, length: source.length))
        var result: [String] = []
        var chunk = ""
        var cursor = 0
        for match in matches {
            // A separator outside the model's alphabet is copied without being interpreted.
            if match.range.location > cursor {
                if !chunk.isEmpty { result.append(chunk); chunk = "" }
                result.append(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            }
            let token = source.substring(with: match.range)
            cursor = NSMaxRange(match.range)
            if token.contains(where: \.isNewline) || chunk.utf8.count + token.utf8.count > dictationChunkBytes {
                if !chunk.isEmpty { result.append(chunk); chunk = "" }
            }
            if token.contains(where: \.isNewline) || token.utf8.count > dictationChunkBytes {
                result.append(token)
            } else {
                chunk += token
            }
        }
        if !chunk.isEmpty { result.append(chunk) }
        if cursor < source.length { result.append(source.substring(from: cursor)) }
        return result
    }

    static func validatedDictation(_ answer: String, for original: String) -> String? {
        guard supports(original), original.utf8.count <= dictationChunkBytes,
              answer.utf8.count <= 2 * dictationChunkBytes,
              let corrected = validated(answer, for: original),
              preservesMeaningMarkers(original, corrected) else { return nil }
        let source = Array(original)
        let output = Array(corrected)
        let allowedEdits = max(2, source.count / 5)
        guard abs(source.count - output.count) <= allowedEdits,
              editDistance(source, output) <= allowedEdits else { return nil }
        return corrected
    }

    private static func editDistance(_ before: [Character], _ after: [Character]) -> Int {
        var previous = Array(0...after.count)
        var current = previous
        for (row, lhs) in before.enumerated() {
            current[0] = row + 1
            for (column, rhs) in after.enumerated() {
                current[column + 1] = min(previous[column + 1] + 1, current[column] + 1,
                                          previous[column] + (lhs == rhs ? 0 : 1))
            }
            swap(&current, &previous)
        }
        return previous[after.count]
    }

    static func supports(_ text: String) -> Bool {
        guard !containsUnsupportedCharacters(text) else { return false }
        let protected = TypographyContextAnalyzer.findProtectedRanges(in: text)
        return text.indices.contains { index in
            !protected.contains(where: { $0.contains(index) }) &&
                text[index].unicodeScalars.contains { (0x0410...0x044F).contains($0.value) || $0 == "ё" || $0 == "Ё" }
        }
    }

    static func validated(_ answer: String, for original: String) -> String? {
        let body = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !containsUnsupportedCharacters(body) else { return nil }

        let leading = original.prefix(while: \.isWhitespace)
        let trailing = original.dropFirst(leading.count).reversed().prefix(while: \.isWhitespace).reversed()
        let result = String(leading) + body + String(trailing)
        guard original.filter(\.isNewline) == result.filter(\.isNewline),
              protectedFragments(in: original) == protectedFragments(in: result),
              identifiers(in: original) == identifiers(in: result) else { return nil }
        return result
    }

    /// A general-purpose editor may rephrase prose. Protect identifiers and factual markers
    /// on the built-in proofreading preset without imposing SAGE's edit-distance limit.
    static func preservesDictationFacts(_ original: String, _ edited: String) -> Bool {
        func technicalWords(_ text: String) -> [String] {
            identifiers(in: text).filter { word in
                word.contains("_") || word.contains(where: \.isNumber) ||
                word.dropFirst().contains(where: \.isUppercase)
            }
        }
        return preservesMeaningMarkers(original, edited) &&
            protectedFragments(in: original) == protectedFragments(in: edited) &&
            technicalWords(original) == technicalWords(edited)
    }

    private static func protectedFragments(in text: String) -> [String] {
        TypographyContextAnalyzer.findProtectedRanges(in: text).map { String(text[$0]) }
    }

    // Automatic corrections keep each quantity with its sign, currency and adjacent unit.
    // An unfamiliar unit is treated conservatively as the word that follows the number.
    private static let quantityPattern = try! NSRegularExpression(
        pattern: #"""
        (?:\b(от|до|более|менее|около|свыше|минус|плюс)\b\h+)?
        (?:[+\-−–—≈<>≤≥~\p{Sc}]\h*)* \d+(?:[.,]\d+)*
        (?:\h*(?:тыс|тысяч[аи]?|млн|миллион(?:а|ов)?|млрд|миллиард(?:а|ов)?|трлн)\.?\h+)?
        (?:\h*(?:[%‰‱\p{Sc}]|°\h*\p{L}*|[\p{L}\p{No}]+(?:[/·][\p{L}\p{No}]+)*))?
        """#,
        options: [.caseInsensitive, .allowCommentsAndWhitespace])
    private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+(?:['’][\p{L}]+)*"#)
    private static let negations: Set<String> = ["не", "ни", "нет", "нельзя", "без", "никогда", "никто", "ничто", "нигде", "no", "not", "never", "without", "cannot"]

    // Keep spelled-out quantities together with their following unit. Punctuation and
    // capitalization can change freely, including in hyphenated English numerals.
    private static let numberWords: Set<String> = Set("""
        zero one two three four five six seven eight nine ten eleven twelve thirteen fourteen fifteen
        sixteen seventeen eighteen nineteen twenty thirty forty fifty sixty seventy eighty ninety
        hundred hundreds thousand thousands million millions billion billions trillion trillions
        first second third fourth fifth sixth seventh eighth ninth tenth eleventh twelfth thirteenth
        fourteenth fifteenth sixteenth seventeenth eighteenth nineteenth twentieth thirtieth fortieth
        fiftieth sixtieth seventieth eightieth ninetieth hundredth thousandth millionth billionth
        half halves quarter quarters dozen double triple once twice thrice
        ноль нуль ноля нуля нулю нулём нолём нуле один одна одно одни одну одного одной одному одним
        одних одними два две двух двум двумя три трёх трём тремя четыре четырёх четырём четырьмя
        пять шесть семь восемь девять десять сорок сорока сто ста двести двухсот двумстам двумястами
        двухстах триста трёхсот трёмстам тремястами трёхстах четыреста четырёхсот четырёмстам четырьмястами
        четырёхстах пол полтора полторы полутора оба обе обоих обеих обоим обеим обоими обеими
        половина половины половину половине половиной четверть четверти четвертью
        полчаса полдня полсуток полмесяца полгода полвека
        единожды дважды трижды четырежды вдвое втрое вчетверо
        """.replacingOccurrences(of: "ё", with: "е")
        .split(whereSeparator: \.isWhitespace).map(String.init))

    private static let inflectedNumber = try! NSRegularExpression(
        pattern: #"^(?:(?:пят|шест|сем|восем|восьм|девят|десят)(?:и|ью|ю)|(?:одиннадцат|двенадцат|тринадцат|четырнадцат|пятнадцат|шестнадцат|семнадцат|восемнадцат|девятнадцат|двадцат|тридцат)(?:ь|и|ью)|(?:пять|пяти|пятью|шесть|шести|шестью|семь|семи|семью|восемь|восьми|восемью|восьмью|девять|девяти|девятью)(?:десят|десяти|десятью|сот|стам|стами|стах)|девяност[оа]|(?:перв|втор|трет|четверт|пят|шест|седьм|восьм|девят|десят|одиннадцат|двенадцат|тринадцат|четырнадцат|пятнадцат|шестнадцат|семнадцат|восемнадцат|девятнадцат|двадцат|тридцат|сороков|сот)(?:ый|ой|ий|ья|ье|ая|ое|ую|ого|его|ому|ему|ым|им|ом|ем|ые|ие|ых|их|ыми|ими|ьего|ьему|ьей|ьем|ьим|ьих|ьими)|тысяч(?:а|и|у|е|ей|ью|ам|ами|ах)?|(?:миллион|миллиард|триллион)(?:а|у|ом|е|ы|ов|ам|ами|ах)?)$"#)

    // Shared with the pre-proofreading cleanup. Keep й distinct from и in ordinal endings.
    static func isNumberWord(_ normalized: String) -> Bool {
        numberWords.contains(normalized) ||
            inflectedNumber.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)) != nil
    }

    private static let quantityModifiers: Set<String> = [
        "от", "до", "более", "менее", "около", "свыше", "больше", "меньше", "минус", "плюс",
        "from", "to", "over", "under", "more", "less", "minus", "plus", "negative"
    ]

    private static func quantityContexts(_ words: [String], matches: [NSTextCheckingResult],
                                         in source: NSString) -> [[String]] {
        words.indices.compactMap { index in
            let word = words[index].replacingOccurrences(of: "ё", with: "е")
            let digits = word.first?.isNumber == true
            guard digits || isNumberWord(word) else { return nil }
            // Apply the same bounds to "до минус 5", "не более чем за пять" and
            // "less than five". A connector belongs here only after a modifier.
            var bound = index
            while bound > 0 {
                if quantityModifiers.contains(words[bound - 1]) {
                    bound -= 1
                } else if bound >= 2, ["чем", "than"].contains(words[bound - 1]),
                          quantityModifiers.contains(words[bound - 2]) {
                    bound -= 2
                } else if bound >= 3, ["за", "на"].contains(words[bound - 1]), words[bound - 2] == "чем",
                          quantityModifiers.contains(words[bound - 3]) {
                    bound -= 3
                } else { break }
            }
            let modifiers = words[bound..<index].joined(separator: " ")
            // The numeric pattern already preserves signs, decimals and case-sensitive units.
            if digits { return [modifiers] }
            // Word tokenization drops symbols. Read the sign immediately before the number,
            // allowing whitespace and preserving the hyphenation freedom of "twenty-one".
            let start = index > 0 ? NSMaxRange(matches[index - 1].range) : 0
            let gap = source.substring(with: NSRange(location: start, length: matches[index].range.location - start))
            let hyphenated = gap == "-" && index > 0 && isNumberWord(words[index - 1])
            let sign = hyphenated ? "" : String(gap.reversed().drop(while: \.isWhitespace)
                .prefix(while: { "+-−–—<>≤≥≈~".contains($0) }).reversed())
            return [modifiers, sign, word, index + 1 < words.count ? words[index + 1] : ""]
        }
    }

    private static func preservesMeaningMarkers(_ original: String, _ corrected: String) -> Bool {
        func markers(_ text: String) -> (quantities: [String], contexts: [[String]], negationPositions: [Int: String]) {
            let source = text as NSString
            let range = NSRange(location: 0, length: source.length)
            let quantities = quantityPattern.matches(in: text, range: range).map { match in
                // Sentence capitalization can change; the case of an SI unit cannot (МВт vs мВт).
                let raw = source.substring(with: match.range).filter { !$0.isWhitespace }
                let prefixLength = match.range(at: 1).length
                return raw.prefix(prefixLength).lowercased() + raw.dropFirst(prefixLength)
            }
            var positions: [Int: String] = [:]
            let matches = wordPattern.matches(in: text, range: range)
            let words = matches.map {
                source.substring(with: $0.range).lowercased().replacingOccurrences(of: "’", with: "'")
            }
            for (index, word) in words.enumerated() {
                if negations.contains(word) || word.hasSuffix("n't") { positions[index] = word }
                else if word.hasPrefix("не") || word.hasPrefix("ни") { positions[index] = String(word.prefix(2)) }
            }
            return (quantities, quantityContexts(words, matches: matches, in: source), positions)
        }
        let before = markers(original), after = markers(corrected)
        return before.quantities == after.quantities && before.contexts == after.contexts && before.negationPositions == after.negationPositions
    }

    // Preserve names such as Keyboop and PR, and avoid changing numeric values.
    private static let identifierPattern = try! NSRegularExpression(pattern: #"[A-Za-z][A-Za-z0-9_]*|[0-9]+(?:[.,][0-9]+)*"#)

    private static func identifiers(in text: String) -> [String] {
        identifierPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text).map { String(text[$0]) }
        }
    }

    private static func containsUnsupportedCharacters(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            $0 == "\u{FFFC}" || $0 == "\u{FFFD}" || ($0.value < 32 && ![9, 10, 13].contains($0.value))
        }
    }
}
