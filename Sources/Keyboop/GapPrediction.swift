import Foundation

/// Sparse, two-sided word prediction for a miss in the direct gap dictionary.
/// The tables contain winning n-grams only, so an absent key is never evidence for a word.
enum GapPrediction {
    static func word(in context: PredictionPhrase.InfillContext, next: NextWordIndex,
                     infill: [String: String], startsAtFieldStart: Bool) -> String? {
        let left = context.leftWord
        let right = context.rightWord
        let tokens = context.after.split(maxSplits: 2, whereSeparator: \.isWhitespace)
        guard let first = tokens.first,
              WordCompletionIndex.Language(word: left) == WordCompletionIndex.Language(word: right),
              token(first) == right else { return nil }

        let prior = context.before.split(whereSeparator: \.isWhitespace)
        guard startsAtFieldStart || prior.count > 1 else { return nil }
        let previous = (startsAtFieldStart || prior.count > 2)
            ? prior.dropLast().last.map { WordCompletionIndex.key(String($0)) } : nil
        let following = tokens.count > 1 && first.last?.isLetter == true ? token(tokens[1]) : nil
        let fromPair = previous.flatMap { next.two[$0 + " " + left] }
        let fromWord = next.one[left]

        // Prefer no insertion if either side already predicts the observed adjacency.
        guard fromPair != right, fromWord != right, fromPair != nil || fromWord != nil else { return nil }
        if let previous, infill[previous + " " + right] == left { return nil }
        if let following,
           next.two[left + " " + right] == following || infill[left + " " + following] == right { return nil }

        func supported(_ word: String) -> Bool {
            guard (2...32).contains(word.count), WordCompletionIndex.isWord(word), word != previous, word != following,
                  word != "не", word != "not", context.edit(for: word) != nil else { return false }
            if let following {
                if infill[word + " " + following] == right { return true }
                // A known continuation is also negative evidence when it contradicts the actual text.
                if let predicted = next.two[word + " " + right] { return predicted == following }
            }
            return next.two[left + " " + word] == right || (word == fromPair && next.one[word] == right)
        }
        let candidate = fromPair.flatMap { supported($0) ? $0 : nil }
        guard let fromWord, fromWord != fromPair, supported(fromWord) else { return candidate }
        // Abstain on disagreement. With only one word on the left, the candidate must explain
        // the next two words better than the first right word explains the second on its own.
        guard candidate == nil, let following, next.one[right] != following,
              next.two[fromWord + " " + right] == following else { return nil }
        return fromWord
    }

    private static func token(_ raw: Substring) -> String? {
        let word = raw.prefix(while: \.isLetter)
        let key = WordCompletionIndex.key(String(word))
        guard key.count <= 32, WordCompletionIndex.isWord(key),
              raw[word.endIndex...].allSatisfy({ WordCompletionIndex.closingPunctuation.contains($0) }) else { return nil }
        return key
    }
}
