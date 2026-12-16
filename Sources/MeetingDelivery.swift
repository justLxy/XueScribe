import Foundation

extension AnswerPrompt {
    // Keep per-turn cues out of the cached system instruction. An explicit manual
    // request (including image-only help) always takes priority over the transcript.
    static func meetingTail(_ length: String, transcript: String, manual: String?) -> String {
        let cue: String
        if manual != nil {
            cue = "只完成本次手动要求。按用户明确指定的语言作答，未指定时遵守语言规则。只解释或总结时不代拟发言，不重复任务或字数要求。"
        } else {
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
                cue = """
                For an English meeting question, answer in ENGLISH. State the key point first. Keep crucial qualifications, units and trade-offs.
                Only claim a test was not run if explicitly documented. If unreported, say you can't confirm it. Don't invent outcomes or plans.
                Output English speech, then a line containing only 【中文翻译】, then its faithful Chinese translation. For no pending question or an incomplete one, output only the prescribed Chinese status.
                """
            } else if han >= 2 && han >= words {
                cue = "中文提问只用简体中文，不附译文。未提及是否做过的实验，只说无法确认，不要断言没做、正在做或会补做。保留关键条件。无待答问题或问题未说完时只返回对应状态。"
            } else {
                cue = languageRule
            }
        }
        return length + "\n" + cue + "\n现在请输出回答。"
    }

    static let unfinished = "问题尚未说完"
    static let idle = "暂无待答问题"

    /// Avoid answering a dangling object even when ASR has already finalized
    /// the line. Keep complete partial questions usable without waiting for silence.
    static func isUnfinished(_ transcript: String) -> Bool {
        guard let last = transcript.split(whereSeparator: \.isNewline).last,
              last.hasPrefix("对方：") || last.hasPrefix("对方（识别中）："),
              let start = last.firstIndex(of: "：") else { return false }
        let live = last.hasPrefix("对方（识别中）：")
        let text = last[last.index(after: start)...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let stem = text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        guard !stem.isEmpty else { return live }
        let incomplete = ["what happens if", "what if we", "how did you", "could you tell me about",
                          "can you explain the", "如果去掉", "如果我们把", "我想问一下", "我想知道的是"]
        if incomplete.contains(where: { stem.hasSuffix($0) }) { return true }
        if stem.hasSuffix(" the") || stem.hasSuffix(" an") { return true }
        guard live || text.hasSuffix("…") || text.hasSuffix("...") else { return false }
        return [" a", " of", " to the", " if we", " remove", "如果我们", "能不能把", "去掉这个"].contains { stem.hasSuffix($0) }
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
}
