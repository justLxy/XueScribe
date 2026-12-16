import Foundation
import NaturalLanguage

/// Last resort when the recognizer goes many seconds without punctuation.
/// Score boundaries in a short window, keeping the original ASR tokens intact.
final class CaptionBreaks {
    private lazy var tagger = NLTagger(tagSchemes: [.lexicalClass])
    private lazy var tokenizer: NLTokenizer = {
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.setLanguage(.simplifiedChinese)
        return tokenizer
    }()

    private static let chineseLimit = 48

    /// A Chinese character usually carries less than a whole English word here.
    /// Only look at the beginning so far-away revisions cannot move this boundary.
    static func limit(_ words: ArraySlice<String>) -> Int {
        words.prefix(18).filter { CaptionText.containsChinese($0) }.count >= 9 ? chineseLimit : 28
    }

    /// Input is either a stable prefix of live speech or one finalized sentence.
    /// Return the number to take, relative to the beginning of the slice.
    func cut(_ words: ArraySlice<String>, live: Bool) -> Int? {
        guard words.count >= 18 else { return nil }
        let limit = Self.limit(words)
        let chinese = limit == Self.chineseLimit
        let target = chinese ? 32 : 18
        let minimum = chinese ? 16 : 8
        guard live ? words.count >= target : words.count > limit else { return nil }
        let last = min(limit, words.count - (live ? 3 : minimum))
        let window = Array(words.prefix(limit + 3))
        let preferred = !live && words.count < target * 2 ? words.count / 2 : target
        let tags = chinese ? [] : lexicalClasses(window)
        let safe = chinese ? chineseBoundaries(window) : []
        var best: (index: Int, score: Int)?
        for i in minimum...last {
            let left = window[i - 1]
            let score: Int
            if Segmenter.endsClause(left) {
                score = 100
            } else if chinese {
                guard safe.contains(i) else { continue }
                let next = window[i...].prefix(4).joined()
                let previous = window[..<i].suffix(3).joined()
                if Self.transitions.contains(where: { previous.hasSuffix($0) }) { continue }
                score = Self.transitions.contains(where: { next.hasPrefix($0) }) ? 70 : 0
            } else {
                score = englishScore(window, tags, i)
            }
            // With more speech coming, wait for a clear break. Once the window
            // fills, choose the least disruptive boundary even in a long list.
            if live && words.count < limit && score < 60 { continue }
            let rank = score - abs(preferred - i) * 2
            if best == nil || rank > best!.score { best = (i, rank) }
        }
        return best?.index
    }

    private static let transitions = ["但是", "不过", "然后", "所以", "因此", "接下来", "另外", "而且", "同时", "最后", "接着", "如果", "这样", "我觉得"]

    /// NLTokenizer returns character ranges. Intersect those with caption token
    /// ends so an English term embedded in Chinese is never divided.
    private func chineseBoundaries(_ words: [String]) -> Set<Int> {
        let text = words.joined()
        tokenizer.string = text
        var ends: [Int: Int] = [:], offset = 0
        for (i, word) in words.enumerated() {
            offset += word.utf8.count
            ends[offset] = i + 1
        }
        var result: Set<Int> = []
        tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
            let end = text.utf8.distance(from: text.startIndex, to: range.upperBound)
            if let index = ends[end] { result.insert(index) }
            return true
        }
        return result
    }

    /// Map the first lexical tag of each space-delimited token, including
    /// contractions, back to its original position. Never rewrite the words.
    private func lexicalClasses(_ words: [String]) -> [NLTag?] {
        let text = words.joined(separator: " ")
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        var tags = [NLTag?](repeating: nil, count: words.count)
        var i = 0, end = words[0].utf8.count
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation]) { tag, range in
            let start = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
            while start >= end && i + 1 < words.count {
                i += 1
                end += 1 + words[i].utf8.count
            }
            if tags[i] == nil { tags[i] = tag }
            return true
        }
        return tags
    }

    private func englishScore(_ words: [String], _ tags: [NLTag?], _ i: Int) -> Int {
        let left = words[i - 1], right = words[i]
        let previous = tags[i - 1], next = tags[i], after = tags[i + 1]
        let word = right.lowercased()
        let subject = next == .pronoun && (after == .verb || right.contains("'") || right.contains("’"))
        if left == right && after == .verb && next == .noun { return 92 }
        let prior = left.lowercased()
        if prior.hasSuffix("n't") || prior.hasSuffix("n’t") || prior == word { return -90 }
        if previous == .preposition || previous == .conjunction || previous == .determiner && !subject ||
            ["not", "to", "will", "can", "would", "should", "could", "that", "where", "when"].contains(left.lowercased()) {
            return -90
        }
        if word == "but" || word == "however" || word == "so" && after != .adjective { return 85 }
        if word == "and" && (after == .pronoun || after == .adverb || after == .verb) { return 75 }
        if subject {
            // A contracted pronoun after a noun can introduce a relative
            // clause ("the best result I've seen"). Prefer a stronger break.
            if previous == .noun && (right.hasSuffix("'ve") || right.hasSuffix("’ve")) { return 5 }
            return 70
        }
        if word == "to" && after == .verb { return 45 }
        if previous == .number || previous == .adjective ||
            left.first?.isUppercase == true && right.first?.isUppercase == true { return -80 }
        if next == .conjunction { return 40 }
        if next == .determiner || next == .preposition { return 25 }
        return 0
    }
}
