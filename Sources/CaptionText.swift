import Foundation

/// Tokens for segmentation: an English word with its attached punctuation, or a
/// single Chinese character with the punctuation that follows it ("的。").
/// English-only text tokenizes exactly as a whitespace split and renders back as
/// a single-space join, so the English pipeline is unchanged. Chinese has no
/// spaces, so stability, word budgets and boundaries count characters instead.
enum CaptionText {
    static func isHan(_ c: Character) -> Bool {
        guard let scalar = c.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return true
        default: return false
        }
    }
    static let chinesePunctuation: Set<Character> = ["，", "。", "！", "？", "；", "：", "、", "（", "）", "《", "》", "〈", "〉", "【", "】", "「", "」", "『", "』", "“", "”", "‘", "’", "…", "—"]
    static let openingPunctuation: Set<Character> = ["（", "《", "〈", "【", "「", "『", "“", "‘"]
    static func isChinese(_ c: Character) -> Bool { isHan(c) || chinesePunctuation.contains(c) }
    static func containsChinese(_ text: String) -> Bool { text.contains(where: isChinese) }

    static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        for chunk in text.split(whereSeparator: \.isWhitespace) {
            guard chunk.contains(where: isChinese) else { tokens.append(String(chunk)); continue }
            var current = ""
            /// After a Chinese character or mark, a following letter starts a new token
            /// while trailing punctuation stays attached to it.
            var closed = false
            for c in chunk {
                if isHan(c) {
                    if !current.isEmpty && !current.allSatisfy(openingPunctuation.contains) { tokens.append(current); current = "" }
                    current.append(c); closed = true
                } else if openingPunctuation.contains(c) {
                    if !current.isEmpty { tokens.append(current); current = "" }
                    current.append(c); closed = false
                } else if chinesePunctuation.contains(c) {
                    current.append(c); closed = true
                } else if closed && !c.isPunctuation {
                    tokens.append(current); current = String(c); closed = false
                } else {
                    current.append(c)
                }
            }
            if !current.isEmpty { tokens.append(current) }
        }
        return tokens
    }

    static func render<S: Sequence>(_ tokens: S) -> String where S.Element == String {
        var result = ""
        for token in tokens where !token.isEmpty {
            // Chinese typography has no spaces next to Chinese text and marks;
            // English words beside Chinese keep one ("用 Python 写").
            if let last = result.last, let first = token.first,
               !(isChinese(last) && isChinese(first)) && !chinesePunctuation.contains(last)
                && !(chinesePunctuation.contains(first) && !openingPunctuation.contains(first)) {
                result.append(" ")
            }
            result += token
        }
        return result
    }

    /// True when most letters are Chinese characters; decides the translation direction.
    static func isMostlyChinese(_ text: String) -> Bool {
        var han = 0, latin = 0
        for word in tokenize(text) {
            if word.contains(where: isHan) { han += word.filter(isHan).count }
            else if word.contains(where: \.isLetter) { latin += 2 } // An English word carries about two characters' meaning.
        }
        return han > 0 && han >= latin
    }
}
