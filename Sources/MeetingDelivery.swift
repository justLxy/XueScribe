import Foundation

extension AnswerPrompt {
    // Keep per-turn cues out of the cached system instruction. An explicit manual
    // request (including image-only help) always takes priority over the transcript.
    static func meetingTail(_ length: String, transcript: String, manual: String?, prompts: PromptSettings = .init()) -> String {
        func joined(_ rules: String...) -> String { rules.filter { !$0.isEmpty }.joined(separator: "\n") }
        // A screenshot or typed question may hold a problem to solve in code; only the model can tell.
        guard manual == nil else { return joined(length, prompts.value(.coding)) }
        let cue: String
        let lines = transcript.split(whereSeparator: \.isNewline)
        let remote = lines.filter { $0.hasPrefix("对方：") || $0.hasPrefix("对方（识别中）：") }
        let turns = remote.suffix(3).map { String($0.drop(while: { $0 != "：" }).dropFirst()) }
        // Prefer the most recent substantive question over trailing acknowledgments.
        let question = turns.last { turn in
            if turn.contains("?") || turn.contains("？") { return true }
            return turn.range(of: #"(?i)\b(why|when|what|which|how|where|who|can you|did you|could you)\b|为什么|怎么|多少|是否|能否|请问|吗|呢"#, options: .regularExpression) != nil
        } ?? turns.last ?? ""
        let han = question.unicodeScalars.filter { (0x3400...0x9FFF).contains($0.value) }.count
        let words = question.split { !$0.isASCII || !$0.isLetter }.count
        if words >= 1 && han == 0 {
            cue = prompts.value(.english)
        } else if han >= 2 && han >= words {
            cue = prompts.value(.chinese)
        } else {
            cue = ""
        }
        let posed = remote.suffix(8).contains { $0.range(of: codingCue, options: .regularExpression) != nil }
        return joined(length, posed ? prompts.value(.coding) : "", cue, prompts.value(.liveAnswer))
    }

    /// Words that suggest the other side is posing a problem to solve in code. Every other live question
    /// goes out without the coding rule, so ordinary answers cannot be affected by it.
    private static let codingCue = #"(?i)\b(code|coding|algorithms?|implement|functions?|arrays?|(sub)?strings?|linked lists?|binary trees?|leetcode)\b|sql|代码|算法|编程|函数|数组|字符串|子串|链表|二叉树|手撕|写[个一]"#

    static let unfinished = "问题尚未说完"
    static let idle = "暂无待答问题"

    /// Only skip isolated openings with no subject. An earlier turn or even a
    /// few words before the opening may already contain the whole question.
    static func isUnfinished(_ transcript: String) -> Bool {
        let lines = transcript.split(maxSplits: 1, whereSeparator: \.isNewline)
        guard lines.count == 1, let line = lines.first,
              line.hasPrefix("对方：") || line.hasPrefix("对方（识别中）："),
              let start = line.firstIndex(of: "：") else { return false }
        let stem = line[line.index(after: start)...]
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
        switch stem {
        case "", "what happens if", "what if we", "how did you", "could you tell me about",
             "can you explain the", "what happens if we remove the",
             "如果去掉", "如果我们把", "我想问一下", "我想知道的是":
            return true
        default:
            return false
        }
    }

    // A newline is the preferred boundary. Do not treat 0.91 or a period at
    // the end of an unfinished SSE chunk as a complete sentence.
    static func firstSentenceEnd(_ text: String, finished: Bool) -> String.Index? {
        for i in text.indices {
            let c = text[i]
            let next = text.index(after: i)
            if c.isNewline { return i }
            if "。！？!?".contains(c) { return next }
            if c == ".", next < text.endIndex, text[next].isWhitespace { return next }
        }
        return finished && !text.isEmpty ? text.endIndex : nil
    }

    /// Separates code from prose so each can be shown in its own style. While a block is still
    /// arriving it has no closing fence, so everything after the opening one counts as code.
    static func parts(of answer: String) -> [AnswerPart] {
        var lines = answer.split(separator: "\n", omittingEmptySubsequences: false)
        // A fence can also arrive one backtick at a time.
        if let last = lines.last?.trimmingCharacters(in: .whitespaces), last == "`" || last == "``" { lines.removeLast() }
        var parts: [AnswerPart] = [], open: [Substring] = [], language: String?, margin = 0
        func close() {
            let text = open.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if text.contains(where: { !$0.isWhitespace }) { parts.append(AnswerPart(text: text, language: language)) }
            open = []
        }
        for line in lines {
            let mark = line.trimmingCharacters(in: .whitespaces), rest = mark.drop { $0 == "`" }
            let indent = line.prefix { $0 == " " }.count
            guard mark.count - rest.count >= 3, !rest.contains("`") else {
                // Code under a list item is indented with its fence; copied like that, Python would not run.
                open.append(language == nil ? line : line.dropFirst(min(indent, margin)))
                continue
            }
            close()
            margin = indent
            let words = rest.trimmingCharacters(in: .whitespaces)
            // Words after a closing fence still belong to the answer.
            if language == nil { language = words } else { language = nil; open.append(Substring(words)) }
        }
        close()
        return parts
    }
}

/// A stretch of an answer: prose, or the contents of a fenced code block.
struct AnswerPart: Equatable {
    let text: String
    let language: String?  // nil for prose, possibly empty for code
    var isCode: Bool { language != nil }
}
